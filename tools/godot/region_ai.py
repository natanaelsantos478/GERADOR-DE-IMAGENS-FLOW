"""Region description by Claude (vision): one call per battle site, during pack building (never in the game).

Input: three overview images of the 11 km field (satellite photo, shaded relief, land-cover map with OSM roads and
buildings) and the facts already measured (climate, WorldCover shares, OSM counts, heights).
Output (region.json in the pack): ~20 lines of plain specification text plus the same content as fields the game
uses directly (tree and crop kinds, building style, road surfaces, water look, ground colours).

Needs `pip install anthropic` and credentials in the environment (ANTHROPIC_API_KEY, or an `ant auth login`
profile). Without them the pack is built as before and region.json is simply absent.
"""
import base64, io, json, os
import numpy as np
from PIL import Image

MODEL = 'claude-opus-5-5'
TREES = ['date_palm', 'coconut_palm', 'fan_palm', 'acacia', 'eucalyptus', 'sycamore_fig', 'olive', 'cypress',
         'stone_pine', 'broadleaf_deciduous', 'tropical_broadleaf', 'conifer_spruce_fir', 'conifer_pine', 'birch',
         'poplar', 'mangrove', 'baobab', 'casuarina', 'bamboo', 'cactus', 'dry_shrub', 'green_shrub']
CROPS = ['sugarcane', 'wheat', 'maize', 'rice_paddy', 'cotton', 'clover_fodder', 'vegetables', 'orchard', 'vineyard',
         'olive_grove', 'date_grove', 'banana', 'pasture', 'soy', 'tea', 'coffee', 'none']
BUILD = ['mudbrick_flat', 'concrete_flat_unfinished', 'concrete_flat_painted', 'stone_old_town', 'brick_pitched',
         'timber_pitched', 'stucco_tile_roof', 'informal_shacks', 'modern_highrise', 'industrial_sheds']
SURF = ['asphalt', 'concrete', 'cobble', 'gravel', 'dirt', 'sand']
WATER = ['clear_blue', 'green_blue', 'green_brown_silty', 'brown_muddy', 'dark_peaty', 'none']

S = lambda **p: {'type': 'object', 'properties': p, 'required': list(p), 'additionalProperties': False}
enum = lambda vals: {'type': 'string', 'enum': vals}
arr = lambda item: {'type': 'array', 'items': item}
num, txt, boo = {'type': 'number'}, {'type': 'string'}, {'type': 'boolean'}
SCHEMA = S(
    description=txt,                               # ~20 lines of specification text
    relief=S(kind=enum(['flat', 'rolling', 'hilly', 'mountainous', 'escarpment_valley']), notes=txt),
    water=S(present=boo, look=enum(WATER), banks=enum(['natural_reeds', 'natural_bare', 'embanked_earth',
                                                       'stone_quay', 'none']), notes=txt),
    vegetation=S(trees=arr(S(kind=enum(TREES), share=num, where=txt)), crops=arr(S(kind=enum(CROPS), share=num)),
                 field_size_m=num, irrigation_canals=boo),
    buildings=S(style=arr(S(kind=enum(BUILD), share=num)), typical_floors=num, wall_colours=arr(txt),
                roof=enum(['flat', 'flat_with_rooftop_clutter', 'pitched_tile', 'pitched_slate', 'pitched_metal',
                           'mixed']), density=enum(['sparse', 'village', 'dense_town', 'city'])),
    roads=S(main=enum(SURF), minor=enum(SURF), sidewalks=boo, notes=txt),
    ground=S(bare_soil=enum(['sand', 'silt', 'clay', 'rock', 'gravel', 'loam']), soil_colour=txt, notes=txt),
)

PROMPT = """You are preparing a 3D battlefield of a real place for a strategy game. The images show the same
11 x 11 km square, north up, centre = battle centre: (1) satellite photo, (2) shaded relief with the height range
below, (3) land-cover map (green tones vegetation, violet crops, red built-up, blue water, grey bare) with OSM roads
(white) and buildings (black).

Measured facts:
{facts}

Describe what a ground observer would see, so the game can pick 3D models, textures and rules. Use your knowledge
of this region (its farming, building traditions, local trees) together with what the images show; where they
disagree, trust the images. `description`: about 20 short lines, each one concrete fact (e.g. "Nile ~700 m wide,
silty green-brown water, banks with reeds and date palms"). Shares are fractions 0..1 of their group.
soil_colour and wall_colours as #rrggbb."""


def _png_b64(img, size=1024):
    im = img.convert('RGB')
    im.thumbnail((size, size))
    buf = io.BytesIO()
    im.save(buf, 'JPEG', quality=85)
    return base64.standard_b64encode(buf.getvalue()).decode()


def _hillshade(H):
    gy, gx = np.gradient(H.astype(np.float32), 11000.0 / H.shape[0])
    sl = np.pi / 2 - np.arctan(np.hypot(gx, gy) * 3)
    asp = np.arctan2(-gx, gy)
    az, alt = np.radians(315), np.radians(45)
    sh = np.sin(alt) * np.sin(sl) + np.cos(alt) * np.cos(sl) * np.cos(az - asp)
    h = (H - H.min()) / max(float(np.ptp(H)), 1)
    rgb = np.dstack([0.55 + 0.45 * h, 0.75 - 0.2 * h, 0.5 - 0.2 * h]) * np.clip(sh, 0, 1)[..., None]
    return Image.fromarray((np.clip(rgb, 0, 1) * 255).astype(np.uint8))


ESA_RGB = {10: (0, 100, 0), 20: (255, 187, 34), 30: (255, 255, 76), 40: (240, 150, 255), 50: (250, 0, 0),
           60: (180, 180, 180), 70: (240, 240, 240), 80: (0, 100, 200), 90: (0, 150, 160), 95: (0, 207, 117),
           100: (250, 230, 160)}


def _map(esa, road, bld, n=1024):
    rgb = np.full(esa.shape + (3,), 255, np.uint8)
    for k, c in ESA_RGB.items():
        rgb[esa == k] = c
    im = Image.fromarray(rgb).resize((n, n), Image.NEAREST)
    a = np.asarray(im).copy()
    r = np.asarray(Image.fromarray((road > 0).astype(np.uint8) * 255).resize((n, n), Image.BOX)) > 40
    b = np.asarray(Image.fromarray((bld > 0).astype(np.uint8) * 255).resize((n, n), Image.BOX)) > 40
    a[r] = 255
    a[b] = 0
    return Image.fromarray(a)


def describe(out, sat_file, H, esa, road, bld, facts):
    """Writes out/region.json and returns it, or None when the API is not available."""
    try:
        import anthropic
    except ImportError:
        print('REGION AI skipped: pip install anthropic')
        return None
    imgs = [_png_b64(Image.open(sat_file)), _png_b64(_hillshade(H)),
            _png_b64(_map(esa if esa is not None else np.zeros(road.shape, np.uint8), road, bld))]
    content = [{'type': 'image', 'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': d}} for d in imgs]
    content.append({'type': 'text', 'text': PROMPT.format(facts=json.dumps(facts, ensure_ascii=False, indent=1))})
    try:
        client = anthropic.Anthropic()
        resp = client.beta.messages.create(
            model=MODEL, max_tokens=16000,
            thinking={'type': 'adaptive'}, output_config={'effort': 'medium', 'format': {'type': 'json_schema', 'schema': SCHEMA}},
            betas=['server-side-fallback-2026-07-01'], fallbacks='default',   # a refused call is rerun on another model
            messages=[{'role': 'user', 'content': content}],
        )
    except anthropic.AuthenticationError:
        print('REGION AI skipped: no Anthropic credentials (set ANTHROPIC_API_KEY or run `ant auth login`)')
        return None
    except anthropic.APIConnectionError as ex:
        print('REGION AI skipped: no connection', ex)
        return None
    except anthropic.APIStatusError as ex:
        print('REGION AI failed:', ex.status_code, ex.message)
        return None
    except TypeError as ex:      # the client found no credentials at all
        print('REGION AI skipped:', ex)
        return None
    if resp.stop_reason != 'end_turn':
        print('REGION AI stopped:', resp.stop_reason)
        return None
    data = json.loads(next(b.text for b in resp.content if b.type == 'text'))
    data['model'] = resp.model
    with open(os.path.join(out, 'region.json'), 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
    print('REGION AI', resp.usage.input_tokens, 'in', resp.usage.output_tokens, 'out')
    print(data['description'])
    return data
