"""Roof library from the satellite photo: real roofs cut out of Esri World Imagery (z19, ~0.2 m/px) for the game,
which picks one per building by a rule (shape, material, proportions, colour) and stretches it onto the roof.

Only nearly rectangular footprints are cut (the footprint fills >= 92 % of its smallest enclosing rectangle), so a
picture is all roof, no ground in the corners. The picture is the rectangle turned to the building's long axis
(width = long side). Low buildings only (relief displacement of tall ones moves the roof off the footprint); a small
shift search lines the rectangle up with the roof edges in the photo.

  python tools/godot/telhados_foto.py <pack dir> <out dir> [count=480]
  python tools/godot/telhados_foto.py <lat,lon,radius m>[;<lat,lon,radius m>...] <out dir> [count] --tiles <dir> --clean [--dirt 0.22]

  python tools/godot/telhados_foto.py <marks.json> <out dir> [count] --tiles <dir> --clean

The third form takes roofs marked by hand on the z19 photo where OpenStreetMap has no outlines: marks.json is
[{"origin": [x0, y0], "px": [[x, y], ...]}, ...] (global z19 pixel of the picture's corner, then a point inside each
roof); the roof is grown from the point over its own colour and its smallest rectangle is the outline.

The second form takes the buildings from OpenStreetMap (Overpass) around each place, an equal share from each, and
keeps the photo tiles in <dir>. --clean keeps only clean roofs (no stains, moss, dirt or clutter): the set for
richer regions.

Writes <out>/<id>.jpg and <out>/index.json {id: {L, W, shape, mat, col, kind, levels, dirt}} (L, W in metres).
"""
import json, math, os, sys, time, urllib.parse, urllib.request
import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
import hires  # noqa: E402

ARGS = [a for a in sys.argv[1:] if not a.startswith('--')]
OPT = {sys.argv[i][2:]: (sys.argv[i + 1] if i + 1 < len(sys.argv) and not sys.argv[i + 1].startswith('--') else True)
       for i in range(1, len(sys.argv)) if sys.argv[i].startswith('--')}
ARGS = [a for a in ARGS if a not in OPT.values()]
SRC, OUT = ARGS[0], ARGS[1]
COUNT = int(ARGS[2]) if len(ARGS) > 2 else 480
CLEAN = bool(OPT.get('clean'))
M_PX = 0.2            # metres per pixel of the cut pictures
MAX_PX = 512
OVERPASS = ['https://overpass-api.de/api/interpreter', 'https://overpass.kumi.systems/api/interpreter',
            'https://overpass.private.coffee/api/interpreter']


def osm_places(spec):
    """Buildings around each place from Overpass, in local metres around that place, one list per place."""
    out = []
    for k, part in enumerate(spec.split(';')):
        la, lo, r = (float(v) for v in part.split(','))
        q = f'[out:json][timeout:180];way["building"](around:{r:.0f},{la},{lo});out tags geom;'
        els = None
        for tries in range(6):     # busy servers answer 429/502/504: the next mirror, then wait and go round again
            url = OVERPASS[tries % len(OVERPASS)]
            req = urllib.request.Request(url, data=urllib.parse.urlencode({'data': q}).encode(),
                                         headers={'User-Agent': 'roof-library-tool'})
            try:
                els = json.load(urllib.request.urlopen(req, timeout=240))['elements']
                break
            except Exception as ex:
                print('OVERPASS', url, ex, flush=True)
                time.sleep(10 * (tries + 1))
        if els is None:
            continue
        ml = 111132.954 - 559.822 * math.cos(2 * math.radians(la))
        mo = 111412.84 * math.cos(math.radians(la))
        bs = []
        for e in els:
            g, t = e.get('geometry') or [], e.get('tags', {})
            if len(g) < 5:
                continue
            pts = [[(v['lon'] - lo) * mo, (la - v['lat']) * ml] for v in g[:-1]]
            try:
                lv = float(t.get('building:levels', '')) if t.get('building:levels') else None
                h = float(t.get('height', '').rstrip(' m')) if t.get('height') else None
            except ValueError:
                lv, h = None, None
            bs.append({'id': f'{k}_{e["id"]}', 'p': pts, 'kind': t.get('building'), 'levels': lv, 'height': h,
                       'roof': t.get('roof:shape'), 'roof_mat': t.get('roof:material'), 'roof_col': None,
                       'site': (la, lo, ml, mo)})
        print('PLACE', part, 'buildings', len(bs), flush=True)
        out.append(bs)
    return out


def marked_places(path):
    """Outlines grown from hand-marked points on the photo (see the usage note), one list per picture."""
    out = []
    for k, g in enumerate(json.load(open(path))):
        x0, y0 = g['origin']
        n = 2 ** 19 * 256
        lon0 = (x0 + 512) / n * 360 - 180
        lat0 = math.degrees(math.atan(math.sinh(math.pi * (1 - 2 * (y0 + 512) / n))))
        ml = 111132.954 - 559.822 * math.cos(2 * math.radians(lat0))
        mo = 111412.84 * math.cos(math.radians(lat0))
        T = hires.Tiles(OPT['tiles'], z=19)
        ks = [(tx, ty) for tx in range(x0 // 256 - 1, (x0 + 1024) // 256 + 2) for ty in range(y0 // 256 - 1, (y0 + 1024) // 256 + 2)]
        T.prefetch(ks, workers=16)
        bx, by = ks[0]
        img = np.zeros(((ks[-1][1] - by + 1) * 256, (ks[-1][0] - bx + 1) * 256, 3), np.float32)
        for tx, ty in ks:
            t = T.tile(tx, ty)
            if t is not None:
                img[(ty - by) * 256:(ty - by + 1) * 256, (tx - bx) * 256:(tx - bx + 1) * 256] = t
        lum = img.mean(2, keepdims=True) + 1e-3
        chroma = img / lum                       # colour without light: the sunlit and shaded slopes match
        bs = []
        for j, (px, py) in enumerate(g['px']):
            gx, gy = x0 + px - bx * 256, y0 + py - by * 256
            seed = chroma[gy - 2:gy + 3, gx - 2:gx + 3].reshape(-1, 3).mean(0)
            sl = lum[gy - 2:gy + 3, gx - 2:gx + 3].mean()
            r = 90                                # at most ~25 m from the mark
            win = chroma[gy - r:gy + r, gx - r:gx + r]
            ok = (np.abs(win - seed).sum(2) < 0.22) & (lum[gy - r:gy + r, gx - r:gx + r, 0] > sl * 0.45)
            # grow from the mark over the matching pixels (4-neighbours)
            reg = np.zeros_like(ok)
            reg[r, r] = True
            for _ in range(200):
                nx = reg.copy()
                nx[1:] |= reg[:-1]; nx[:-1] |= reg[1:]; nx[:, 1:] |= reg[:, :-1]; nx[:, :-1] |= reg[:, 1:]
                nx &= ok
                if (nx == reg).all():
                    break
                reg = nx
            ys, xs = np.nonzero(reg)
            if len(xs) < 150:
                continue
            # the roof's main body: along its principal axes, without the last few % of each side (wings, eaves, a
            # strip of garden the growth leaked into)
            pts = np.stack([xs, ys], 1).astype(float)
            c = pts.mean(0)
            ev = np.linalg.eigh(np.cov((pts - c).T))[1]
            u, v = ev[:, 1], ev[:, 0]
            pu, pv = (pts - c) @ u, (pts - c) @ v
            u0, u1 = np.percentile(pu, [6, 94])
            v0, v1 = np.percentile(pv, [6, 94])
            box = np.array([c + u * a_ + v * b_ for a_, b_ in ((u0, v0), (u1, v0), (u1, v1), (u0, v1))])
            fx = (gx - r + box[:, 0] + bx * 256) / n * 360 - 180
            fy = np.degrees(np.arctan(np.sinh(np.pi * (1 - 2 * (gy - r + box[:, 1] + by * 256) / n))))
            p = [[(a_ - lon0) * mo, (lat0 - b_) * ml] for a_, b_ in zip(fx, fy)]
            bs.append({'id': f'm{k}_{j}', 'p': p, 'kind': 'house', 'levels': None, 'height': None, 'roof': None,
                       'roof_mat': None, 'roof_col': None, 'site': (lat0, lon0, ml, mo)})
        print('MARKED', k, len(g['px']), 'roofs', len(bs), flush=True)
        out.append(bs)
    return out




def rect_of(p):
    """Smallest enclosing rectangle: centre, long axis unit vector, long side, short side, fill ratio."""
    a = np.asarray(p, float)
    x, y = a[:, 0], a[:, 1]
    area = 0.5 * abs(np.dot(x, np.roll(y, 1)) - np.dot(y, np.roll(x, 1)))
    best = None
    for k in range(len(a)):
        e = a[(k + 1) % len(a)] - a[k]
        n = np.hypot(*e)
        if n < 0.5:
            continue
        u = e / n
        v = np.array([-u[1], u[0]])
        pu, pv = a @ u, a @ v
        r = (pu.max() - pu.min()) * (pv.max() - pv.min())
        if best is None or r < best[0]:
            c = u * (pu.max() + pu.min()) / 2 + v * (pv.max() + pv.min()) / 2
            best = (r, c, u, v, pu.max() - pu.min(), pv.max() - pv.min())
    if best is None or best[0] <= 0:
        return None
    r, c, u, v, lu, lv = best
    if lv > lu:
        u, v, lu, lv = v, -u, lv, lu
    return c, u, v, lu, lv, area / r, area


def to_px(x, zs, site):
    """Local metres (x east, zs south) around a site -> global z19 pixels (vectorised)."""
    la, lo, ml, mo = site
    lat = la - zs / ml
    lon = lo + x / mo
    gx = (lon + 180) / 360 * tiles.n * 256
    gy = (1 - np.arcsinh(np.tan(np.radians(lat))) / np.pi) / 2 * tiles.n * 256
    return gx, gy


def mosaic(gx, gy, pad=24):
    x0, y0 = int(gx.min()) - pad, int(gy.min()) - pad
    x1, y1 = int(gx.max()) + pad, int(gy.max()) + pad
    tx0, ty0, tx1, ty1 = x0 // 256, y0 // 256, x1 // 256, y1 // 256
    if (tx1 - tx0 + 1) * (ty1 - ty0 + 1) > 16:
        return None
    img = np.zeros(((ty1 - ty0 + 1) * 256, (tx1 - tx0 + 1) * 256, 3), np.float32)
    for ty in range(ty0, ty1 + 1):
        for tx in range(tx0, tx1 + 1):
            t = tiles.tile(tx, ty)
            if t is None:
                return None
            img[(ty - ty0) * 256:(ty - ty0 + 1) * 256, (tx - tx0) * 256:(tx - tx0 + 1) * 256] = t
    return img, tx0 * 256, ty0 * 256


def sample(img, px, py):
    h, w = img.shape[:2]
    px = np.clip(px, 0, w - 1.001)
    py = np.clip(py, 0, h - 1.001)
    x0, y0 = px.astype(int), py.astype(int)
    fx, fy = (px - x0)[..., None], (py - y0)[..., None]
    a = img[y0, x0] * (1 - fx) + img[y0, x0 + 1] * fx
    b = img[y0 + 1, x0] * (1 - fx) + img[y0 + 1, x0 + 1] * fx
    return a * (1 - fy) + b * fy


def cut(b):
    r = rect_of(b['p'])
    if r is None:
        return None
    c, u, v, lu, lv, fill, area = r
    wpx = min(MAX_PX, max(16, int(round(lu / M_PX))))
    hpx = min(MAX_PX, max(16, int(round(lv / M_PX))))
    s = (np.arange(wpx) + 0.5) / wpx - 0.5
    t = (np.arange(hpx) + 0.5) / hpx - 0.5
    S, T = np.meshgrid(s * lu, t * lv)
    X = c[0] + S * u[0] + T * v[0]
    Z = c[1] + S * u[1] + T * v[1]
    gx, gy = to_px(X, Z, b['site'])
    m = mosaic(gx, gy)
    if m is None:
        return None
    img, ox, oy = m
    gx, gy = gx - ox, gy - oy
    # line the rectangle up with the roof edges: the shift that puts the most photo edge under the outline
    g = np.zeros(img.shape[:2], np.float32)
    lum = img.mean(2)
    g[1:-1, 1:-1] = np.hypot(lum[1:-1, 2:] - lum[1:-1, :-2], lum[2:, 1:-1] - lum[:-2, 1:-1])
    edge = np.zeros((hpx, wpx), bool)
    edge[[0, -1], :] = True
    edge[:, [0, -1]] = True
    ex, ey = gx[edge], gy[edge]
    best, sh = -1.0, (0.0, 0.0)
    for dy in range(-10, 11):
        for dx in range(-10, 11):
            sc = g[np.clip((ey + dy).astype(int), 0, g.shape[0] - 1), np.clip((ex + dx).astype(int), 0, g.shape[1] - 1)].mean()
            if sc > best:
                best, sh = sc, (dx, dy)
    pic = sample(img, gx + sh[0], gy + sh[1])
    # trees over the roof or a deep shadow across it: not a usable roof picture
    r_, g_, b_ = pic[..., 0], pic[..., 1], pic[..., 2]
    if ((g_ > r_ * 1.08) & (g_ > b_ * 1.05)).mean() > 0.2 or (pic.mean(2) < 0.13).mean() > 0.3:
        return None
    return Image.fromarray((np.clip(pic, 0, 1) * 255).astype(np.uint8)), lu, lv, fill, area, best


if os.path.isdir(SRC):
    meta = json.load(open(os.path.join(SRC, 'battle.json'), encoding='utf-8'))
    world = json.load(open(os.path.join(SRC, 'world.json'), encoding='utf-8'))
    lat0 = meta['lat']
    site0 = (lat0, meta['lon'], 111132.954 - 559.822 * math.cos(2 * math.radians(lat0)),
             111412.84 * math.cos(math.radians(lat0)))
    for b in world['buildings']:
        b['site'] = site0
    places = [world['buildings']]
    cache = os.path.join(os.path.dirname(os.path.dirname(os.path.normpath(SRC))), 'raw')
elif SRC.endswith('.json'):
    places = marked_places(SRC)
    cache = OPT['tiles']
else:
    places = osm_places(SRC)
    cache = OPT['tiles']
tiles = hires.Tiles(cache, z=19)


def grade(pic):
    """(dirt, pitched) of a cut roof picture (rows across the short side). Dirt: the share of the roof that stands out
    from its own plane (stains, moss, tar patches, clutter, debris), plus fine grain; the two halves either side of the
    ridge line are judged apart, so a sunlit and a shaded slope are not dirt. Pitched: the halves differ in light."""
    lum = pic.mean(2)
    h, w = lum.shape
    m = max(2, int(min(h, w) * 0.08))
    halves = [lum[m:h // 2 - 1, m:w - m], lum[h // 2 + 1:h - m, m:w - m]]
    halves = [x for x in halves if x.size > 20]
    if not halves:
        return 9.0, False
    k = 7
    c = np.pad(lum, k // 2, mode='edge').cumsum(0).cumsum(1)
    c = np.pad(c, ((1, 0), (1, 0)))
    blur = (c[k:, k:] - c[:-k, k:] - c[k:, :-k] + c[:-k, :-k]) / (k * k)
    grain = float(np.abs(lum - blur)[m:h - m, m:w - m].mean())
    stain = float(np.mean([(np.abs(x - np.median(x)) > 0.12).mean() for x in halves]))
    a, b = halves[0].mean(), halves[-1].mean()
    pitched = abs(a - b) / max(1e-3, (a + b) / 2) > 0.16
    return stain + grain * 4.0, pitched


# candidates: low, nearly rectangular, a sensible size; spread over the places, the map and roof shapes and materials
rng = np.random.default_rng(7)
order = []
for bs in places:
    groups = {}
    for b in bs:
        if len(b['p']) < 4 or len(b['p']) > 14:
            continue
        lv = b.get('levels') or 2
        if lv > 5 or (b.get('height') or 0) > 18:
            continue
        r = rect_of(b['p'])
        if r is None:
            continue
        _, _, _, lu, lw, fill, area = r
        if fill < 0.92 or not (80 <= area <= 3000) or lw < 6:
            continue
        key = (b.get('roof') or 'flat', b.get('roof_mat') or '?', min(3, int(lu / lw)))
        groups.setdefault(key, []).append(b)
    for k in groups:
        rng.shuffle(groups[k])
    part = []
    while len(part) < COUNT * 6 // len(places) and any(groups.values()):
        for k in sorted(groups, key=lambda k: -len(groups[k])):
            if groups[k]:
                part.append(groups[k].pop())
    print('candidates', sum(len(g) for g in groups.values()) + len(part), 'queued', len(part), flush=True)
    order.append(part)
# the places in turn, so each gives an equal share
order = [b for t in zip(*[o + [None] * (max(map(len, order)) - len(o)) for o in order]) for b in t if b is not None]
os.makedirs(OUT, exist_ok=True)
ip = os.path.join(OUT, 'index.json')
index = json.load(open(ip)) if os.path.exists(ip) else {}   # a stopped run goes on where it was


def need(b):
    a = np.asarray(b['p'], float)
    gx, gy = to_px(a[:, 0], a[:, 1], b['site'])
    return [(tx, ty) for tx in range(int(gx.min() - 40) // 256, int(gx.max() + 40) // 256 + 1)
            for ty in range(int(gy.min() - 40) // 256, int(gy.max() + 40) // 256 + 1)]


done_ids = set(index)
for k, b in enumerate(order):
    if len(index) >= COUNT:
        break
    if str(b['id']) in done_ids:
        continue
    if k % 40 == 0:
        # the photo tiles of the next 40 buildings in parallel
        tiles.prefetch([t for bb in order[k:k + 40] for t in need(bb)], workers=16)
    res = cut(b)
    if res is None:
        continue
    pic, lu, lw, fill, area, edge = res
    if edge < 0.03:          # no roof edge found in the photo (trees over it, blur): skip
        continue
    dirt, pitched = grade(np.asarray(pic, np.float32) / 255)
    # hand-marked roofs: chosen by eye, so no dirt limit (the slopes of a hip roof differ in light), but the box must
    # be roof, not the garden or the pool beside it
    if b['id'][:1] == 'm':
        q = np.asarray(pic, np.float32)
        if ((q[..., 1] > q[..., 0] * 1.05) & (q[..., 1] > q[..., 2])).mean() > 0.12 or (q[..., 2] > q[..., 0] * 1.15).mean() > 0.04                 or dirt > 0.6:
            continue
    # clean set: little dirt, and a real picture (not burnt out to white by the sun on a white membrane)
    elif CLEAN and (dirt > float(OPT.get('dirt', 0.22)) or (np.asarray(pic).mean(2) > 247).mean() > 0.4):
        continue
    bid = str(b['id'])
    pic.save(os.path.join(OUT, bid + '.jpg'), quality=88)
    index[bid] = {'L': round(lu, 2), 'W': round(lw, 2), 'shape': b.get('roof') or ('gabled' if pitched else 'flat'), 'mat': b.get('roof_mat'),
                  'col': b.get('roof_col'), 'kind': b.get('kind'), 'levels': b.get('levels'), 'dirt': round(dirt, 3)}
    if len(index) % 50 == 0:
        print('CUT', len(index), flush=True)
        json.dump(index, open(ip, 'w'), indent=0)
json.dump(index, open(os.path.join(OUT, 'index.json'), 'w'), indent=0)
print('ROOFS', len(index), flush=True)
