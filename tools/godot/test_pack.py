"""Builds a test battle pack (relief only) for the Godot battle, from Terrarium z14 tiles.

The real pack builder lives in the web game (docs/BATALHA_GODOT.md, F2); this one only feeds F1.
Usage: python tools/godot/test_pack.py <pack id> <lat> <lon> [name] [--keep]
Every map is generated into the game's cache, never into the project: <cache>/packs/<pack id>/ (battle.json,
height.bin float32 LE row-major, row 0 = north edge, +X east, +Z south, ...). Raw downloads go to <cache>/raw and
learned per-place parameters to <cache>/sites; both are deleted when the map is built. The game deletes the map
itself when it closes. --keep (while working on one place) keeps the downloads and marks the map to be kept.
<cache> = the Godot user folder of the game (MERIDIANO_CACHE overrides).
"""
import io, json, math, os, shutil, sys, time, urllib.request
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import osm_roads
import world_builder
import worldcover
import region_ai
from PIL import Image

SIZE_M, BORDER_M, N, Z = 10000.0, 500.0, 2049, 14


def cache_root():
    """Same folder as Godot's user:// for the project "Meridiano Batalha"."""
    if os.environ.get('MERIDIANO_CACHE'):
        return os.environ['MERIDIANO_CACHE']
    if sys.platform == 'win32':
        base = os.environ['APPDATA']
    elif sys.platform == 'darwin':
        base = os.path.expanduser('~/Library/Application Support')
    else:
        base = os.environ.get('XDG_DATA_HOME', os.path.expanduser('~/.local/share'))
    return os.path.join(base, 'Godot', 'app_userdata', 'Meridiano Batalha')
URL = 'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{z}/{x}/{y}.png'


def fetch(url, tries=5):
    """One map tile, retried with growing pauses: the tile servers drop or stall some requests under load (a single
    stalled tile used to abort the whole battle). None when it never comes."""
    req = urllib.request.Request(url, headers={'User-Agent': 'meridiano-tools'})
    for k in range(tries):
        try:
            return urllib.request.urlopen(req, timeout=20).read()
        except Exception:
            if k < tries - 1:
                time.sleep(min(8.0, 1.0 * 2 ** k))
    return None


def tile_xy(lat, lon):
    n = 2 ** Z
    x = (lon + 180) / 360 * n
    y = (1 - np.arcsinh(np.tan(np.radians(lat))) / math.pi) / 2 * n
    return x, y


def color(dst, lat0, lon0, span, m_lat, m_lon, n=4096, z=15):
    """Satellite photo (ESRI World Imagery z15, ~3 m) resampled to the local grid: macro colour of fields and woods."""
    url = 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}'
    half = span / 2
    t = np.linspace(-half, half, n)
    X, Zs = np.meshgrid(t, t)
    lat, lon = lat0 - Zs / m_lat, lon0 + X / m_lon
    k = 2 ** z
    px = (lon + 180) / 360 * k * 256
    py = (1 - np.arcsinh(np.tan(np.radians(lat))) / np.pi) / 2 * k * 256
    x0, y0 = int(px.min()) // 256, int(py.min()) // 256
    x1, y1 = int(px.max()) // 256, int(py.max()) // 256
    mos = np.zeros(((y1 - y0 + 1) * 256, (x1 - x0 + 1) * 256, 3), np.uint8)
    def get(k):
        tx, ty = k
        data = fetch(url.format(z=z, x=tx, y=ty))
        try:
            return k, np.asarray(Image.open(io.BytesIO(data)).convert('RGB')) if data else None
        except Exception:
            return k, None
    keys = [(tx, ty) for ty in range(y0, y1 + 1) for tx in range(x0, x1 + 1)]
    missing = []
    with ThreadPoolExecutor(12) as ex:          # ~225 tiles: in parallel, a few seconds
        for (tx, ty), img in ex.map(get, keys):
            if img is None:
                missing.append((tx, ty))
                continue
            mos[(ty - y0) * 256:(ty - y0 + 1) * 256, (tx - x0) * 256:(tx - x0 + 1) * 256] = img
    # the photo only tints the ground: a tile that never came takes the average colour of the rest (or a neutral
    # field colour when the server is down), and the battle is built anyway
    if missing:
        got = len(keys) - len(missing)
        mean = (mos.reshape(-1, 3).sum(0) / max(1, got * 256 * 256)).astype(np.uint8) if got else np.array([96, 104, 72], np.uint8)
        for tx, ty in missing:
            mos[(ty - y0) * 256:(ty - y0 + 1) * 256, (tx - x0) * 256:(tx - x0 + 1) * 256] = mean
        print('SATELLITE missing', len(missing), 'of', len(keys), 'tiles: filled with the average colour', flush=True)
    u = np.clip(px - x0 * 256, 0, mos.shape[1] - 1.001)
    v = np.clip(py - y0 * 256, 0, mos.shape[0] - 1.001)
    iu, iv = u.astype(int), v.astype(int)
    fu, fv = (u - iu)[..., None], (v - iv)[..., None]
    m = mos.astype(np.float32)
    img = (m[iv, iu] * (1 - fu) * (1 - fv) + m[iv, iu + 1] * fu * (1 - fv)
           + m[iv + 1, iu] * (1 - fu) * fv + m[iv + 1, iu + 1] * fu * fv)
    Image.fromarray(img.clip(0, 255).astype(np.uint8)).save(dst, quality=88)


# Ground materials, same order as godot/scripts/world/ground_materials.gd (pictures: ground_textures.py)
GROUND = ['grass', 'grass_dirt', 'forest_floor', 'dirt', 'rock', 'gravel', 'sand', 'asphalt',
          'snow', 'ice', 'dune_sand', 'cracked_earth', 'dry_grass', 'red_soil', 'tundra', 'leaf_litter', 'mud', 'scree',
          'rock_layered', 'rock_dark', 'riverbed',
          'snow_wind', 'snow_smooth', 'sand_pale', 'sand_ripple', 'grass_bright', 'grass_dark', 'rock_red', 'rock_moss',
          'dirt_ochre']
(GRASS, GRASS_DIRT, FOREST, DIRT, ROCK, GRAVEL, SAND, ASPHALT, SNOW_M, ICE, DUNE, CRACKED, DRY_GRASS, RED_SOIL, TUNDRA,
 LEAVES, MUD, SCREE, ROCK_LAYERED, ROCK_DARK, RIVERBED, SNOW_WIND, SNOW_SMOOTH, SAND_PALE, SAND_RIPPLE, GRASS_BRIGHT,
 GRASS_DARK, ROCK_RED, ROCK_MOSS, DIRT_OCHRE) = range(len(GROUND))
# families: where the table below says the first material, the satellite colour of the area picks one of these
FAMILY = {
    SNOW_M: [SNOW_M, SNOW_WIND, SNOW_SMOOTH, ICE],
    SAND: [SAND, DUNE, SAND_PALE, SAND_RIPPLE],
    GRASS: [GRASS, GRASS_BRIGHT, GRASS_DARK],
    ROCK: [ROCK, ROCK_LAYERED, ROCK_DARK, ROCK_RED, ROCK_MOSS],
    DIRT: [DIRT, DIRT_OCHRE, RED_SOIL],
    DRY_GRASS: [DRY_GRASS, CRACKED],
}


def blur(a, r):
    """Box blur (separable, edge-clamped) used for local means and soft masks."""
    k = 2 * r + 1
    for ax in (0, 1):
        p = np.pad(a, [(r + 1, r) if i == ax else (0, 0) for i in range(a.ndim)], mode='edge')
        c = np.cumsum(p, axis=ax, dtype=np.float64)
        a = ((np.take(c, range(k, c.shape[ax]), axis=ax) - np.take(c, range(0, c.shape[ax] - k), axis=ax)) / k).astype(np.float32)
    return a


# Land cover read from the satellite colour (vegetation type, paved, water...). landcover.png: R class, G confidence,
# B raw ESA WorldCover class (10 tree, 40 crop, 60 bare...; biome / vegetation choice in the game).
LC_NAMES = ['unknown', 'meadow', 'crop_green', 'crop_dry', 'bare_soil', 'broadleaf', 'conifer', 'built_up', 'roof', 'water', 'rock', 'road', 'snow']
UNKNOWN, MEADOW, CROP_GREEN, CROP_DRY, BARE, BROADLEAF, CONIFER, BUILTUP, ROOF, WATER, ROCKY, ROAD, SNOW = range(len(LC_NAMES))
# class -> (base material, overlay material, mean blend, blend noise amplitude)
MATERIAL_OF = {
    UNKNOWN: (GRASS_DIRT, DIRT, 0.3, 0.6), MEADOW: (GRASS, GRASS_DIRT, 0.2, 0.8), CROP_GREEN: (GRASS, DIRT, 0.25, 0.3),
    CROP_DRY: (DRY_GRASS, DIRT, 0.2, 0.4), BARE: (DIRT, FOREST, 0.2, 0.4), BROADLEAF: (FOREST, DIRT, 0.2, 0.5),
    CONIFER: (FOREST, DIRT, 0.1, 0.3), BUILTUP: (GRASS_DIRT, GRAVEL, 0.2, 0.5), ROOF: (GRAVEL, ASPHALT, 0.4, 0.4), ROAD: (ASPHALT, GRAVEL, 0.25, 0.5),
    WATER: (RIVERBED, MUD, 0.3, 0.4), ROCKY: (ROCK, SCREE, 0.3, 0.6), SNOW: (SNOW_M, ROCK, 0.12, 0.35),
}


# Hierarchy: ESA WorldCover (what covers the ground) + climate (which kind) decide WHICH classes can exist at a
# pixel; the colour reading only chooses among those. No conifer in a desert, no cactus at the pole.
# WorldCover class -> classes the colour may pick there (trees are narrowed further by the climate below)
ESA_ALLOWS = {
    10: (BROADLEAF, CONIFER, MEADOW), 20: (MEADOW, BARE, CROP_DRY), 30: (MEADOW, CROP_DRY, BARE),
    40: (CROP_GREEN, CROP_DRY, BARE, MEADOW), 50: (BUILTUP, ROOF, MEADOW, BROADLEAF, CONIFER, BARE),
    60: (BARE, ROCKY, CROP_DRY, SNOW), 70: (SNOW, ROCKY, BARE), 80: (WATER, BARE, MEADOW), 90: (MEADOW, WATER),
    95: (BROADLEAF, WATER), 100: (MEADOW, ROCKY, BARE, SNOW),
}
# class used where the colour cannot decide
ESA_FALLBACK = {10: BROADLEAF, 20: MEADOW, 30: MEADOW, 40: CROP_GREEN, 50: BUILTUP, 60: BARE, 70: SNOW, 80: WATER,
                90: MEADOW, 95: BROADLEAF, 100: MEADOW}
# climate group -> tree classes that grow there (BROADLEAF stands for palms/acacias in arid and tropical biomes;
# the game picks the models by biome)
TREES_OF = {'tropical': (BROADLEAF,), 'arid': (BROADLEAF,), 'mediterranean': (BROADLEAF, CONIFER),
            'temperate': (BROADLEAF, CONIFER), 'boreal': (CONIFER, BROADLEAF), 'polar': ()}


def landcover(sat, slope, tex, esa=None, biome='temperate', frost=False):
    """Per-pixel class with a confidence 0..1. Each rule scores how far inside its colour range the pixel is;
    the best score wins only if it is clear (>= 0.35) and ahead of the runner-up, otherwise UNKNOWN.
    Thresholds measured on hand-checked boxes of the Esri z15 photo (Ardennes, summer): meadow v 0.26-0.35,
    forest v 0.17-0.23 with r < 0.16, dry crop g-r < 0, town saturation < 0.2 and fine texture > 0.05.
    Green crops cannot be told from meadow by colour: inside WorldCover cropland they are crops."""
    f = np.stack([blur(sat[..., i], 1) for i in range(3)], -1)
    r, g, b = f[..., 0], f[..., 1], f[..., 2]
    v = f.max(-1)
    s = (v - f.min(-1)) / np.maximum(v, 1e-3)
    gr = g - r
    exg = (2 * g - r - b) / np.maximum(r + g + b, 1e-3)
    ramp = lambda x, a, b_: np.clip((x - a) / (b_ - a), 0, 1)
    # Self-calibration: the woods/meadow brightness steps were measured in the Ardennes (woods v ~0.20, open
    # green ~0.30). Here they are mapped onto this place's own woods and open fields as WorldCover marks them,
    # so "too dark a green = woods" means darker than the local fields, whatever the light, season or crop.
    vv, rr = v, r
    if esa is not None:
        tree, open_ = (esa == 10), (esa == 30) | (esa == 40)
        if tree.mean() > 0.01 and open_.mean() > 0.01:
            vt, vo = float(np.median(v[tree])), float(np.median(v[open_]))
            if vo - vt > 0.015:
                k = 0.10 / (vo - vt)
                vv = 0.20 + (v - vt) * k
                rr = 0.15 + (r - float(np.median(r[tree]))) * k
                print(f'COLOUR calibrated: woods v {vt:.3f}, open {vo:.3f} (Ardennes 0.20 / 0.30)')
    veg = ramp(exg, 0.12, 0.22) * ramp(gr, 0.02, 0.05)
    sc = np.zeros((len(LC_NAMES),) + v.shape, np.float32)
    sc[MEADOW] = veg * ramp(vv, 0.235, 0.28)
    sc[CONIFER] = veg * (1 - ramp(vv, 0.185, 0.215)) * (1 - ramp(rr, 0.14, 0.18))
    sc[BROADLEAF] = veg * (1 - ramp(vv, 0.23, 0.265)) * ramp(vv, 0.185, 0.21) * (1 - ramp(rr, 0.16, 0.2))
    if esa is not None:
        # green crops look like meadow from above: inside WorldCover cropland, living green is a crop
        sc[CROP_GREEN] = veg * (esa == 40) * 1.05
    sc[CROP_DRY] = ramp(-gr, -0.01, 0.02) * ramp(v, 0.31, 0.37) * (1 - ramp(tex, 0.035, 0.05)) * ramp(s, 0.15, 0.22)
    sc[BARE] = ramp(r - b, 0.04, 0.08) * ramp(-gr, -0.01, 0.02) * ramp(v, 0.16, 0.2) * (1 - ramp(v, 0.31, 0.37))
    # built-up only by its fine texture (roofs, streets, cars): grey field rims are not paved; roads come from OSM
    sc[BUILTUP] = ramp(tex, 0.04, 0.06) * (1 - 0.7 * veg) * (1 - ramp(s, 0.22, 0.32))
    sc[ROOF] = ramp(r - g, 0.04, 0.08) * ramp(s, 0.25, 0.35) * ramp(tex, 0.03, 0.05)
    sc[WATER] = ramp(b - g, 0.0, 0.03) * ramp(b - r, 0.03, 0.06) * (1 - ramp(v, 0.3, 0.36)) * ramp(s, 0.28, 0.38)  # dark grey roofs are not water
    sc[ROCKY] = ramp(slope, 30, 38)
    # snow does not hold on faces steeper than ~50 degrees: bare rock there, as on real high mountains
    sc[SNOW] = ramp(v, 0.6, 0.72) * (1 - ramp(s, 0.12, 0.22)) * 1.2 * (1 - ramp(slope, 40, 55))
    # allowed classes per pixel: WorldCover class narrowed by the climate (no data -> everything but foreign trees)
    trees = TREES_OF.get(biome, (BROADLEAF, CONIFER))
    allowed = np.ones((len(LC_NAMES),) + v.shape, bool)
    for c in (BROADLEAF, CONIFER):
        if c not in trees:
            allowed[c] = False
    if esa is not None:
        for k, cls in ESA_ALLOWS.items():
            sel = esa == k
            allowed[:, sel] = False
            for c in cls:
                if c not in (BROADLEAF, CONIFER) or c in trees:
                    allowed[c, sel] = True
    allowed[ROCKY] |= slope > 30           # steep faces are rock whatever the map says
    sc[ROCKY] = np.maximum(sc[ROCKY], ramp(slope, 42, 55) * 1.5)
    # snow only on permanent ice (WorldCover) or where winters freeze; never on white roofs or salt flats of hot places
    if not frost:
        allowed[SNOW] &= (esa == 70) if esa is not None else False
    if esa is not None:
        allowed[SNOW] &= esa != 50
    # soft majority over ~16 m so isolated pixels follow their neighbours, then the mask again (no leaking)
    sc = np.stack([blur(x, 1) for x in sc * allowed]) * allowed
    order = np.sort(sc, axis=0)
    best, second = order[-1], order[-2]
    lc = sc.argmax(0).astype(np.uint8)
    conf = np.clip(best * (0.5 + 0.5 * ramp(best - second, 0.0, 0.25)), 0, 1)
    lc[best < 0.35] = UNKNOWN
    conf[lc == UNKNOWN] = 0
    if esa is not None:
        # where the colour cannot decide, WorldCover fills in with a modest confidence
        fb = np.zeros(256, np.uint8)
        for k, c in ESA_FALLBACK.items():
            fb[k] = c if c not in (BROADLEAF, CONIFER) or c in trees else (trees[0] if trees else MEADOW)
        fill = (lc == UNKNOWN) & (fb[esa] != UNKNOWN)
        lc[fill], conf[fill] = fb[esa][fill], 0.45
    return lc, conf


# ground under the vegetation where the climate differs from the temperate default
MATERIAL_BIOME = {
    'arid': {BROADLEAF: (GRASS_DIRT, DIRT, 0.45, 0.5), MEADOW: (GRASS_DIRT, SAND, 0.3, 0.6), UNKNOWN: (SAND, DRY_GRASS, 0.3, 0.5),
             BUILTUP: (DIRT, SAND, 0.3, 0.5), BARE: (SAND, ROCK, 0.15, 0.4), CROP_DRY: (DRY_GRASS, SAND, 0.3, 0.4),
             ROCKY: (ROCK, SCREE, 0.35, 0.6)},
    'mediterranean': {BROADLEAF: (GRASS_DIRT, LEAVES, 0.35, 0.5), UNKNOWN: (DIRT, DRY_GRASS, 0.3, 0.5),
                      CROP_DRY: (DRY_GRASS, DIRT, 0.25, 0.4), BARE: (DIRT, ROCK, 0.25, 0.5)},
    'tropical': {BROADLEAF: (LEAVES, DIRT, 0.35, 0.5), BARE: (DIRT, MUD, 0.25, 0.5), UNKNOWN: (DIRT, GRASS, 0.35, 0.6),
                 CROP_DRY: (DRY_GRASS, DIRT, 0.3, 0.4), WATER: (MUD, RIVERBED, 0.3, 0.4)},
    'boreal': {MEADOW: (GRASS, TUNDRA, 0.3, 0.6), UNKNOWN: (TUNDRA, SCREE, 0.3, 0.5), BARE: (SCREE, ROCK, 0.3, 0.6),
               CROP_DRY: (DRY_GRASS, SCREE, 0.3, 0.5)},
    'polar': {MEADOW: (TUNDRA, GRASS_DIRT, 0.3, 0.6), UNKNOWN: (SCREE, TUNDRA, 0.3, 0.5), BARE: (SCREE, ROCK, 0.35, 0.6),
              CROP_DRY: (TUNDRA, SCREE, 0.3, 0.5)},
}



def family_variants(sat, base, m):
    """Inside each family (snow, sand, grass, rock, dirt...) pick per ~100 m area the picture whose colour is
    closest to the satellite colour there: pale or red sand, fresh or wind-blown snow, dark or bright grass."""
    gdir = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'godot', 'assets', 'ground')
    mean = {}
    for k in {x for f in FAMILY.values() for x in f}:
        a = np.asarray(Image.open(os.path.join(gdir, GROUND[k] + '_alb_ht.png')).convert('RGB').resize((32, 32)), np.float32) / 255
        mean[k] = a.reshape(-1, 3).mean(0)
    q = 256                                  # decide on a 43 m grid, smoothed, then upsample
    c = np.asarray(Image.fromarray((sat * 255).astype(np.uint8)).resize((q, q), Image.BOX), np.float32) / 255
    c = np.stack([blur(c[..., i], 1) for i in range(3)], -1)
    lum = c.mean(-1, keepdims=True) + 1e-3
    out = base.copy()
    for root, vs in FAMILY.items():
        sel = base == root
        if not sel.any():
            continue
        cost = []
        for k in vs:
            t = mean[k]
            tl = t.mean() + 1e-3
            # colour hue (chromaticity) matters most, brightness second
            cost.append(np.abs(c / lum - t / tl).sum(-1) * 2.0 + np.abs(np.log(lum[..., 0] / tl)) * 0.6)
        # smooth costs at 1024 plus organic noise, so variant borders are irregular patches, never grid squares
        r = 1024
        up = np.stack([np.asarray(Image.fromarray(c_.astype(np.float32)).resize((r, r), Image.BICUBIC)) for c_ in cost])
        rng = np.random.default_rng(len(vs))
        for i in range(len(vs)):
            nz = blur(rng.random((r, r), np.float32), 6)
            up[i] += (nz - nz.mean()) / (nz.std() + 1e-6) * 0.08
        pick = np.argmin(up, 0).astype(np.uint8)
        big = np.asarray(Image.fromarray(pick).resize((m, m), Image.NEAREST))
        out[sel] = np.array(vs, np.uint8)[big[sel]]
    return out


def materials(out, lc, road, bld, m=4096, biome='temperate', sat=None):
    """cover.png at the terrain resolution (m x m): base material, overlay material, blend.
    Inside a class: its own two materials with noise. At class borders the neighbour's material is blended in
    over ~6 m with a noisy edge, so borders are soft and irregular instead of 5 m pixel steps."""
    mat_table = {**MATERIAL_OF, **MATERIAL_BIOME.get(biome, {})}
    rng = np.random.default_rng(7)
    noise = blur(rng.random((m, m), np.float32), 8)
    noise = (noise - noise.min()) / (np.ptp(noise) + 1e-6)
    fine = blur(rng.random((m, m), np.float32), 2)
    fine = (fine - fine.min()) / (np.ptp(fine) + 1e-6)
    big = np.asarray(Image.fromarray(lc).resize((m, m), Image.NEAREST))
    mat_of = np.zeros(256, np.uint8)
    for c, (b0, _o, _k, _b) in mat_table.items():
        mat_of[c] = b0
    base_mat = mat_of[big]
    if sat is not None:
        # family variant per area before the edge weights: borders between variants blend like class borders
        base_mat = family_variants(sat, base_mat, m)
    ids = np.unique(base_mat)
    w = np.zeros((len(ids), m, m), np.float16)
    for i, k in enumerate(ids):
        w[i] = blur(blur((base_mat == k).astype(np.float32), 2), 2) + 0.35 * (fine - 0.5) * (base_mat == k)
    order = np.argsort(w, axis=0)
    i1, i2 = order[-1], order[-2]
    w1 = np.take_along_axis(w, i1[None], 0)[0].astype(np.float32)
    w2 = np.take_along_axis(w, i2[None], 0)[0].astype(np.float32)
    del w, order
    base = ids[i1]
    edge_over = ids[i2]
    edge = np.clip(w2 / np.maximum(w1 + w2, 1e-3), 0, 0.5)
    over = np.zeros((m, m), np.uint8)
    blend = np.zeros((m, m), np.float32)
    for c, (b0, o0, k, b1) in mat_table.items():
        sel = big == c
        over[sel] = o0
        blend[sel] = np.clip(k + b1 * (noise[sel] - 0.5), 0, 1)
    at_edge = edge > 0.08
    over[at_edge] = edge_over[at_edge]
    blend[at_edge] = edge[at_edge] * 2 * 0.5 + 0.0
    base = base.astype(np.uint8)
    if sat is not None:
        over = family_variants(sat, over, m)
    # OSM roads by surface, building footprints (3D houses arrive in F3)
    surf_mat = np.array([0, ASPHALT, GRAVEL, DIRT, GRASS_DIRT], np.uint8)
    on = road > 0
    over[on], blend[on] = base[on], 0.12
    base[on] = surf_mat[road[on]]
    on = bld > 0
    base[on], over[on], blend[on] = GRAVEL, ASPHALT, 0.5
    rgb = np.dstack([base, over, (blend * 255).astype(np.uint8)])
    Image.fromarray(rgb, 'RGB').save(os.path.join(out, 'cover.png'), optimize=True)


def cover(out, sat_file, H, span, road, bld, geo=None, biome='temperate', frost=False, n=2048):
    """F1 only: ground class from the satellite colour + slope (F2 takes the classes from OSM land use).
    cover.png: R base material, G overlay material, B overlay blend 0..255. tint.png: colour map (<= 1, alpha = roughness)."""
    full = Image.open(sat_file).convert('RGB')
    fv = np.asarray(full, np.float32).mean(-1) / 255
    tex = np.sqrt(np.maximum(blur(fv * fv, 2) - blur(fv, 2) ** 2, 0))  # fine texture (~3 m): roofs, streets, cars
    tex = np.asarray(Image.fromarray(tex).resize((n, n), Image.BOX), np.float32)
    sat = np.asarray(full.resize((n, n), Image.BOX), np.float32) / 255
    h = np.asarray(Image.fromarray(H).resize((n, n), Image.BILINEAR), np.float32)
    gy, gx = np.gradient(h, span / (n - 1))
    slope = np.degrees(np.arctan(np.hypot(gx, gy)))
    esa = None
    if geo is not None:
        # ESA WorldCover on the same grid (row 0 = north), ~4 s of range requests
        lat0, lon0, m_lat, m_lon = geo
        t = (np.arange(n) + 0.5) / n * span - span / 2
        X, Zs = np.meshgrid(t, t)
        try:
            esa = worldcover.read(lat0 - Zs / m_lat, lon0 + X / m_lon)
        except Exception as ex:
            print('WorldCover unavailable, colour only:', ex)
    lc, conf = landcover(sat, slope, tex, esa, biome, frost)
    k = road.shape[0] // n
    road_n = road.reshape(n, k, n, k).max(axis=(1, 3))
    bld_n = bld.reshape(n, k, n, k).max(axis=(1, 3))
    lc[road_n > 0], conf[road_n > 0] = ROAD, 1.0
    lc[bld_n > 0], conf[bld_n > 0] = ROOF, 1.0
    Image.fromarray(np.dstack([lc, (conf * 255).astype(np.uint8), esa if esa is not None else np.zeros_like(lc)]), 'RGB').save(
        os.path.join(out, 'landcover.png'), optimize=True)
    materials(out, lc, road, bld, biome=biome, sat=sat)
    # colour map: satellite relative to its local mean, mild, never brighter than 1
    lum = sat.mean(-1, keepdims=True)
    rel = sat / np.maximum(blur(lum[..., 0], 40)[..., None], 0.02)
    tint = np.clip(0.93 * (1 + 0.35 * (rel - 1)), 0.6, 1.0)
    # alpha 128 = neutral roughness in Terrain3D's colour map
    rgba = np.dstack([(tint * 255).astype(np.uint8), np.full((n, n), 128, np.uint8)])
    Image.fromarray(rgba, 'RGBA').save(os.path.join(out, 'tint.png'), optimize=True)
    counts = np.bincount(lc.ravel(), minlength=len(LC_NAMES)) / lc.size
    print('landcover', {k: round(float(c), 3) for k, c in zip(LC_NAMES, counts)}, 'sure', round(float((conf > 0.6).mean()), 3))
    return lc, conf, esa


def water(out, H, lc, span, n=512, depth=3.0):
    """Rivers and lakes: the relief there is the water surface (DEMs see the water, not the bed).
    Water level per ~21 m cell (lowest ground of its water pixels, so it follows the river's fall and never
    floats above a sloping bank), the bed dug `depth` m below it with soft banks; water.bin holds the level per
    cell of an n x n grid (float32, NaN = dry).
    Returns the carved relief."""
    m = H.shape[0]
    wm = np.asarray(Image.fromarray((lc == WATER).astype(np.uint8) * 255).resize((m, m), Image.BILINEAR), np.float32) / 255
    if wm.mean() < 0.0005:
        return H, None
    # level per 21 m cell = lowest ground among its water pixels (the DEM sees the surface; a mean over the
    # surroundings would float the water above sloping banks in the mountains)
    k = (m - 1) // n
    hw = np.where(wm > 0.5, H, np.inf)[:n * k, :n * k].reshape(n, k, n, k)
    frac = (wm > 0.5)[:n * k, :n * k].reshape(n, k, n, k).mean(axis=(1, 3))
    lv = hw.min(axis=(1, 3))
    wet = (frac > 0.2) & np.isfinite(lv)
    grid = np.where(wet, lv, np.nan).astype('<f4')
    # dig the bed under the water, soft banks
    level = np.asarray(Image.fromarray(np.where(wet, lv, 0).astype(np.float32)).resize((m, m), Image.NEAREST))
    wet_big = np.asarray(Image.fromarray(wet.astype(np.uint8) * 255).resize((m, m), Image.NEAREST)) > 0
    soft = np.clip(blur(blur(wm, 2), 2) * 1.6 - 0.3, 0, 1)
    target = np.where(wet_big, np.minimum(level, H), H) - depth * soft
    Hc = np.where(soft > 0, np.minimum(H, target), H).astype(np.float32)
    grid.tofile(os.path.join(out, 'water.bin'))
    print('WATER', round(float(wm.mean()), 4), 'of the field, level', round(float(np.nanmin(grid)), 1), '..', round(float(np.nanmax(grid)), 1), 'm')
    return Hc, {'file': 'water.bin', 'n': n, 'depth': depth}


def terrarium(lat, lon):
    """Fallback relief: Terrarium z14 (SRTM 90 m in most of the world), bicubic."""
    tx, ty = tile_xy(lat, lon)
    px, py = tx * 256 - 0.5, ty * 256 - 0.5
    x0, y0 = int(np.floor(px.min())) - 2, int(np.floor(py.min())) - 2
    x1, y1 = int(np.ceil(px.max())) + 3, int(np.ceil(py.max())) + 3
    mosaic = np.zeros((y1 - y0, x1 - x0), np.float32)
    def get_dem(k):
        tx_, ty_ = k
        data = fetch(URL.format(z=Z, x=tx_, y=ty_), tries=6)
        if data is None:
            return k, None
        return k, np.asarray(Image.open(io.BytesIO(data)).convert('RGB'), np.float32)
    dem_keys = [(tx_, ty_) for ty_ in range(y0 // 256, y1 // 256 + 1) for tx_ in range(x0 // 256, x1 // 256 + 1)]
    with ThreadPoolExecutor(8) as ex:
        dem = list(ex.map(get_dem, dem_keys))
    lost = [k for k, a in dem if a is None]
    if len(lost) == len(dem):
        raise RuntimeError('Sem conexão com o servidor de relevo (elevation-tiles-prod): verifique a internet e tente de novo')
    if lost:
        # a missing relief tile is filled flat at the average height of the rest instead of aborting the battle
        print('RELIEF missing', len(lost), 'of', len(dem), 'tiles: filled flat', flush=True)
        ok = [a for _, a in dem if a is not None]
        flat = float(np.mean([np.median(a[..., 0] * 256 + a[..., 1] + a[..., 2] / 256 - 32768) for a in ok]))
        v = flat + 32768
        tile = np.zeros((256, 256, 3), np.float32)
        tile[..., 0], tile[..., 1], tile[..., 2] = v // 256, np.floor(v % 256), (v % 1) * 256
        dem = [(k, tile if a is None else a) for k, a in dem]
    for (tx_, ty_), a in dem:
        h = a[..., 0] * 256 + a[..., 1] + a[..., 2] / 256 - 32768
        sx, sy = tx_ * 256 - x0, ty_ * 256 - y0
        dx0, dy0 = max(sx, 0), max(sy, 0)
        dx1, dy1 = min(sx + 256, mosaic.shape[1]), min(sy + 256, mosaic.shape[0])
        if dx1 > dx0 and dy1 > dy0:
            mosaic[dy0:dy1, dx0:dx1] = h[dy0 - sy:dy1 - sy, dx0 - sx:dx1 - sx]
    # Terrarium has corrupt rows (e.g. two rows ~125 m too low at exactly 50°N, z14 tile 8452/5556):
    # replace pixels far from their 5x5 median.
    p = np.pad(mosaic, 2, mode='edge')
    med = np.median(np.stack([p[j:j + mosaic.shape[0], i:i + mosaic.shape[1]] for j in range(5) for i in range(5)]), axis=0)
    bad = np.abs(mosaic - med) > 25
    mosaic[bad] = med[bad]
    print('despiked', int(bad.sum()), 'px')
    # Catmull-Rom bicubic sampling
    u, v = px - x0, py - y0
    iu, iv = np.floor(u).astype(int), np.floor(v).astype(int)
    fu, fv = u - iu, v - iv

    def w(f):
        return [((-f + 2) * f - 1) * f / 2, ((3 * f - 5) * f * f + 2) / 2, ((-3 * f + 4) * f + 1) * f / 2, (f - 1) * f * f / 2]
    wu, wv = w(fu), w(fv)
    H = np.zeros_like(u, dtype=np.float32)
    for j in range(4):
        row = np.zeros_like(H)
        for i in range(4):
            row += wu[i] * mosaic[iv + j - 1, iu + i - 1]
        H += wv[j] * row
    return H


def main(out, lat0, lon0, name):
    span = SIZE_M + 2 * BORDER_M
    half = span / 2
    m_lat = 111132.954 - 559.822 * math.cos(2 * math.radians(lat0))
    m_lon = 111412.84 * math.cos(math.radians(lat0))
    # local grid -> lat/lon -> fractional tile pixel
    t = np.linspace(-half, half, N)
    X, Zs = np.meshgrid(t, t)
    lat = lat0 - Zs / m_lat
    lon = lon0 + X / m_lon
    try:
        H = worldcover.dem(lat, lon)
        src_dem = 'Copernicus GLO-30 DEM (30 m), (c) DLR/Airbus, provided under COPERNICUS by the European Union and ESA'
        print('DEM Copernicus GLO-30')
    except Exception as ex:
        print('DEM Copernicus unavailable, Terrarium instead:', ex)
        H = terrarium(lat, lon)
        src_dem = 'Terrarium / Mapzen elevation on AWS Open Data (z14)'
    # rock detail below the 30 m posts, only on slopes (flat ground, towns and fields stay as measured)
    gy, gx = np.gradient(H, span / (N - 1))
    slope = np.degrees(np.arctan(np.hypot(gx, gy)))
    rng = np.random.default_rng(int(abs(lat0 * 1000 + lon0 * 7)))
    def octave(r):
        x = blur(rng.random(H.shape, np.float32) - 0.5, r)
        return x / (x.std() + 1e-6)
    # ~6, 15 and 30 m bumps of 0.6, 1.5 and 3 m on steep ground
    detail = octave(2) * 0.6 + octave(5) * 1.5 + octave(11) * 3.0
    H = (H + detail * np.clip((slope - 15) / 30, 0, 1)).astype(np.float32)
    os.makedirs(out, exist_ok=True)
    H.astype('<f4').tofile(os.path.join(out, 'height.bin'))
    print('PROGRESS 0.16 Baixando imagem de satélite', flush=True)
    # the raw satellite mosaic is only an intermediate: cached outside the pack
    sat = os.path.join(cache_root(), 'raw', f'sat_{lat0:.4f}_{lon0:.4f}.jpg')
    if not os.path.exists(sat):
        os.makedirs(os.path.dirname(sat), exist_ok=True)
        color(sat, lat0, lon0, span, m_lat, m_lon)
    try:
        clim = worldcover.climate(lat0, lon0)
    except Exception as ex:
        print('climate unavailable, assuming temperate:', ex)
        clim = {'koppen': '', 'group': 'temperate'}
    print('CLIMATE', clim)
    print('PROGRESS 0.28 Construindo vias e edifícios reais', flush=True)
    roads, buildings = world_builder.build(out, sat, lat0, lon0, span, m_lat, m_lon, cache_dir=os.path.dirname(sat),
                                           store_dir=os.path.join(cache_root(), 'sites'),
                                           arid=clim['group'] == 'arid')
    print('PROGRESS 0.64 Classificando solo e vegetação', flush=True)
    road, bld = osm_roads.rasterize(roads, buildings, span)
    lc, _conf, esa = cover(out, sat, H, span, road, bld, geo=(lat0, lon0, m_lat, m_lon), biome=clim['group'],
                           frost=clim.get('t_cold', 0) < 0 or clim['group'] in ('polar', 'boreal'))
    print('PROGRESS 0.85 Preparando rios e relevo final', flush=True)
    H, water_meta = water(out, H, lc, span)
    H.astype('<f4').tofile(os.path.join(out, 'height.bin'))
    # region description by Claude (vision), cached in the pack: skipped without the anthropic package or credentials
    if os.environ.get('MERIDIANO_ENABLE_REGION_AI') == '1' and not os.path.exists(os.path.join(out, 'region.json')):
        esa_share = {} if esa is None else {k: round(float((esa == k).mean()), 3) for k in np.unique(esa).tolist()}
        lc_share = np.bincount(lc.ravel(), minlength=len(LC_NAMES)) / lc.size
        kinds = {}
        for r in roads:
            k = f"{r.get('class')}/{r.get('surface')}"
            kinds[k] = kinds.get(k, 0) + 1
        facts = {'place': name, 'lat': lat0, 'lon': lon0, 'climate': clim,
                 'height_m': [round(float(H.min())), round(float(H.max()))],
                 'worldcover_share (10 tree, 20 shrub, 30 grass, 40 crop, 50 built, 60 bare, 80 water)': esa_share,
                 'colour_landcover_share': {k: round(float(v), 3) for k, v in zip(LC_NAMES, lc_share) if v > 0.002},
                 'osm_buildings': len(buildings), 'osm_roads_by_kind': dict(sorted(kinds.items(), key=lambda x: -x[1])[:12])}
        region_ai.describe(out, sat, H, esa, road, bld, facts)
    meta = {
        'version': 1, 'name': name, 'lat': lat0, 'lon': lon0, 'sizeM': SIZE_M, 'borderM': BORDER_M,
        'height': {'file': 'height.bin', 'n': N, 'spanM': span, 'min': float(H.min()), 'max': float(H.max())},
        'climate': clim, 'water': water_meta, 'time': {'hour': 15.5, 'dayOfYear': 250}, 'weather': {'cloud': 0.35, 'fog': 0.15},
        'cover': {'file': 'cover.png', 'n': 4096}, 'landcover': {'file': 'landcover.png', 'n': 2048}, 'tint': {'file': 'tint.png', 'n': 2048},
        'sources': [src_dem, 'Esri World Imagery (z15)', 'ESA WorldCover 2021 v200 (CC-BY 4.0)', 'Open-Meteo / ERA5 climate (CC-BY 4.0)'],
    }
    with open(os.path.join(out, 'battle.json'), 'w', encoding='utf-8') as f:
        json.dump(meta, f, indent=1)
    print(name, 'height', round(float(H.min()), 1), '..', round(float(H.max()), 1), 'm')


if __name__ == '__main__':
    keep = '--keep' in sys.argv
    args = [a for a in sys.argv[1:] if a != '--keep']
    out = os.path.join(cache_root(), 'packs', args[0])
    try:
        main(out, float(args[1]), float(args[2]), args[3] if len(args) > 3 else args[0])
    except BaseException:
        # a failed build leaves nothing behind: no half map, no downloads
        if not keep:
            shutil.rmtree(out, ignore_errors=True)
            for d in ('raw', 'sites'):
                shutil.rmtree(os.path.join(cache_root(), d), ignore_errors=True)
        raise
    if keep:
        # the game keeps a map with this marker when it closes
        open(os.path.join(out, 'keep'), 'w').close()
    else:
        for d in ('raw', 'sites'):
            shutil.rmtree(os.path.join(cache_root(), d), ignore_errors=True)
        print('downloads deleted (map is deleted by the game when it closes)')
