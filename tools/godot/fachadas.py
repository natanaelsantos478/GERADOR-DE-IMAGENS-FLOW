"""Facade library: real wall materials (Poly Haven and ambientCG, CC0) for the building walls of the battle.

The game keeps choosing the kind of wall per building (stone, sandstone, brick, plaster, concrete, sheet metal); this
library gives each kind many real materials, clean and worn, plus cladding for well-off and commercial buildings and
whole glass office fronts (ambientCG "Facade", windows included) for towers. Each material keeps its real size.

  python tools/godot/fachadas.py <download dir> <godot dir>/assets/buildings/fachadas

Downloads the 1K maps into <download dir> (outside the project) and writes <dst>_alb.png (RGB colour, A ambient
occlusion) and <dst>_nrm.png (RGB OpenGL normal, A roughness), 512 px per material in one column (Texture2DArray),
their .import files and <dst>.json [{id, cat, clean, m}] in layer order (m = metres one texture repeat covers).
"""
import io, json, os, sys, urllib.request, zipfile
from concurrent.futures import ThreadPoolExecutor
import numpy as np
from PIL import Image

DL, DST = sys.argv[1], sys.argv[2]
S = 512
UA = {'User-Agent': 'Mozilla/5.0 meridiano-tools'}

# (id, kind, clean) - kind: plaster, brick, concrete, cladding, sandstone, stone, metal, glass
P = 'plaster'
LIST = [(i, P, True) for i in ('beige_wall_001', 'beige_wall_002', 'blue_plaster_wall', 'grey_plaster', 'grey_plaster_02',
        'grey_plaster_03', 'painted_plaster_wall', 'patterned_clay_plaster', 'plaster_grey_04', 'plastered_wall',
        'plastered_wall_02', 'plastered_wall_03', 'plastered_wall_04', 'plastered_wall_05', 'white_plaster_02',
        'white_stucco', 'white_stucco_02', 'yellow_plaster', 'clay_plaster')] + \
    [(i, P, False) for i in ('blue_plaster_weathered', 'damaged_plaster', 'peeling_painted_wall', 'red_plaster_weathered',
        'rough_plaster_03', 'rough_plaster_broken', 'white_plaster_rough_01', 'white_plaster_rough_02',
        'white_rough_plaster', 'worn_cracked_plaster', 'worn_mossy_plasterwall', 'worn_plaster_wall',
        'red_brick_plaster_patch_02', 'rough_plaster_brick', 'rough_plaster_brick_02', 'rough_plaster_brick_04',
        'rough_plasterbrick_05', 'wall_bricks_plaster')] + \
    [(i, 'brick', True) for i in ('brick_4', 'brick_wall_003', 'brick_wall_07', 'brick_wall_09', 'brick_wall_10',
        'brick_wall_11', 'brick_wall_12', 'large_red_bricks', 'painted_brick', 'red_brick', 'red_bricks_04',
        'stacked_brick_wall', 'white_bricks', 'white_sandstone_bricks', 'whitewashed_brick', 'yellow_brick',
        'yellow_bricks', 'dark_brick_wall', 'brown_brick_02')] + \
    [(i, 'brick', False) for i in ('brick_wall_001', 'brick_wall_005', 'brick_wall_006', 'brick_wall_02', 'brick_wall_04',
        'brick_wall_08', 'brick_wall_13', 'mixed_brick_wall', 'painted_worn_brick', 'random_bricks_thick',
        'red_brick_03', 'red_bricks_02', 'slumped_mortar_brick', 'worn_brick_wall')] + \
    [(i, 'concrete', True) for i in ('concrete', 'concrete_slab_wall', 'concrete_slab_wall_02', 'concrete_wall_001',
        'concrete_wall_004', 'concrete_wall_007', 'concrete_wall_008', 'concrete_wall_009', 'precast_concrete_wall',
        'preconcrete_wall_001', 'ribbed_block_wall', 'ribbed_concrete_wall', 't_concrete_wall_002',
        'patterned_concrete_wall', 'concrete_block_wall', 'concrete_layers')] + \
    [(i, 'concrete', False) for i in ('concrete_wall_005', 'concrete_wall_006', 'cracked_concrete_wall',
        'hacked_concrete', 'concrete_block_wall_02')] + \
    [(i, 'cladding', True) for i in ('concrete_panels', 'concrete_tile_facade', 'granite_tile_03', 'marble_01',
        'rectangular_facade_tiles', 'rectangular_facade_tiles_02', 'rounded_square_tiled_wall', 'square_tiled_wall', 'stone_tile_wall')] + \
    [(i, 'sandstone', True) for i in ('large_sandstone_blocks', 'sandstone_blocks_08', 'sandstone_brick_wall_01',
        'sandstone_blocks_05', 'white_sandstone_blocks_02', 'red_sandstone_wall')] + \
    [(i, 'sandstone', False) for i in ('large_sandstone_blocks_01', 'old_sandstone_02', 'sandstone_blocks_04')] + \
    [(i, 'stone', True) for i in ('medieval_blocks_03', 'stone_block_wall', 'stone_brick_wall_001', 'stone_wall_04',
        'stone_wall_05')] + \
    [(i, 'stone', False) for i in ('old_stone_wall', 'rustic_stone_wall', 'rustic_stone_wall_02', 'stone_wall')] + \
    [(i, 'metal', True) for i in ('box_profile_metal_sheet', 'corrugated_iron', 'corrugated_iron_02', 'factory_wall')] + \
    [(i, 'metal', False) for i in ('corrugated_iron_03', 'rusty_metal_02')] + \
    [(i, 'glass', True) for i in ('Facade018A', 'Facade001', 'Facade006', 'Facade019A', 'Facade020A', 'Facade005',
        'Facade014', 'Facade012')]


# glass fronts whose size ambientCG does not give: by the storeys they show (~3.4 m each)
SIZE = {'Facade001': 34.0, 'Facade006': 34.0, 'Facade005': 24.0, 'Facade014': 80.0, 'Facade012': 100.0}


def fetch(url):
    return urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=120).read()


def get(item):
    """The colour, normal, roughness and AO maps of one material (cached in DL) and its real size in metres."""
    mid = item[0]
    d = os.path.join(DL, mid)
    os.makedirs(d, exist_ok=True)
    meta = os.path.join(d, 'meta.json')
    if os.path.exists(meta):
        return json.load(open(meta))
    maps = {}
    try:
        if mid[0].isupper():      # ambientCG
            info = json.loads(fetch(f'https://ambientcg.com/api/v2/full_json?id={mid}&include=dimensionsData'))
            a = info['foundAssets'][0]
            z = zipfile.ZipFile(io.BytesIO(fetch(f'https://ambientcg.com/get?file={mid}_1K-JPG.zip')))
            for n in z.namelist():
                for key, tag in (('col', '_Color.'), ('nrm', '_NormalGL.'), ('rough', '_Roughness.'), ('ao', '_AmbientOcclusion.')):
                    if tag in n:
                        open(os.path.join(d, key + '.jpg'), 'wb').write(z.read(n))
                        maps[key] = key + '.jpg'
            size = float(a.get('dimensionX') or 300) / 100.0     # cm
        else:                     # Poly Haven
            f = json.loads(fetch(f'https://api.polyhaven.com/files/{mid}'))
            info = json.loads(fetch(f'https://api.polyhaven.com/info/{mid}'))
            for key, name in (('col', 'Diffuse'), ('nrm', 'nor_gl'), ('rough', 'Rough'), ('ao', 'AO')):
                if name in f and '1k' in f[name]:
                    e = f[name]['1k'].get('jpg') or f[name]['1k'].get('png')
                    ext = e['url'].rsplit('.', 1)[-1]
                    open(os.path.join(d, key + '.' + ext), 'wb').write(fetch(e['url']))
                    maps[key] = key + '.' + ext
            size = float((info.get('dimensions') or [3000])[0]) / 1000.0    # mm
    except Exception as ex:
        print('FAIL', mid, ex, flush=True)
        return None
    if 'col' not in maps:
        print('NO COLOUR', mid, flush=True)
        return None
    m = {'maps': maps, 'size': round(size, 2)}
    json.dump(m, open(meta, 'w'))
    return m


with ThreadPoolExecutor(8) as ex:
    got = list(ex.map(get, LIST))


def load(d, name, mode, default):
    if name is None:
        return Image.new(mode, (S, S), default)
    return Image.open(os.path.join(d, name)).convert(mode).resize((S, S), Image.LANCZOS)


out, alb, nrm = [], [], []
for (mid, cat, clean), m in zip(LIST, got):
    if m is None:
        continue
    d = os.path.join(DL, mid)
    mp = m['maps']
    col = load(d, mp.get('col'), 'RGB', 0)
    ao = load(d, mp.get('ao'), 'L', 255)
    nm = load(d, mp.get('nrm'), 'RGB', (128, 128, 255))
    ro = load(d, mp.get('rough'), 'L', 200)
    alb.append(Image.merge('RGBA', (*col.split(), ao)))
    nrm.append(Image.merge('RGBA', (*nm.split(), ro)))
    # the colour of the whole material (picks by colour later, and a check of the sheet)
    c = np.asarray(col, np.float32).reshape(-1, 3).mean(0) / 255
    out.append({'id': mid, 'cat': cat, 'clean': clean, 'm': SIZE.get(mid, m['size']), 'col': [round(float(v), 3) for v in c]})
n = len(out)
for imgs, suffix in ((alb, '_alb'), (nrm, '_nrm')):
    sheet = Image.new('RGBA', (S, S * n))
    for k, im in enumerate(imgs):
        sheet.paste(im, (0, k * S))
    sheet.save(DST + suffix + '.png', optimize=True)
    srgb = 'true' if suffix == '_alb' else 'false'
    open(DST + suffix + '.png.import', 'w').write(
        '[remap]\n\nimporter="2d_array_texture"\ntype="CompressedTexture2DArray"\n\n[params]\n\n'
        f'compress/mode=2\ncompress/high_quality=false\ncompress/lossy_quality=0.7\ncompress/hdr_compression=1\n'
        f'compress/channel_pack=0\nmipmaps/generate=true\nmipmaps/limit=-1\nslices/horizontal=1\nslices/vertical={n}\n')
json.dump(out, open(DST + '.json', 'w'), separators=(',', ':'))
cats = {}
for e in out:
    k = e['cat'] + (' limpa' if e['clean'] else ' gasta')
    cats[k] = cats.get(k, 0) + 1
print('FACADES', n, 'of', len(LIST), cats)
