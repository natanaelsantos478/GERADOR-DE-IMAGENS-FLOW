"""world.json for the battle pack: buildings, roads, sidewalks, markings, signs and airports from OpenStreetMap,
checked and completed with the satellite photo, with every analysed value kept in the site parameter store
(site_params.py) so the next rebuild of the same place reuses it instead of analysing again.
"""
import json, math, os, time, urllib.parse, urllib.request
import overture
import numpy as np
from PIL import Image

import hires, osm_roads, road_reader, roofs, site_params

OVERPASS = osm_roads.OVERPASS
LANE_W = {'motorway': 3.6, 'trunk': 3.5, 'primary': 3.3, 'secondary': 3.1, 'tertiary': 3.0}
URBAN_SIDEWALK = {'primary', 'secondary', 'tertiary', 'residential', 'living_street', 'unclassified', 'primary_link',
                  'secondary_link', 'tertiary_link'}
MARKED = {'motorway', 'trunk', 'primary', 'secondary', 'tertiary', 'motorway_link', 'trunk_link', 'primary_link',
          'secondary_link', 'tertiary_link', 'unclassified', 'residential'}
# paved classes read in the z19 photo (paint, width, sidewalks)
READ_CLASSES = {'motorway', 'trunk', 'primary', 'secondary', 'tertiary', 'unclassified', 'residential', 'living_street',
                'motorway_link', 'trunk_link', 'primary_link', 'secondary_link', 'tertiary_link'}
AEROWAY_W = {'runway': 45.0, 'taxiway': 23.0, 'taxilane': 15.0, 'stopway': 45.0}


def fetch_extra(cache, s, w, n, e):
    """Nodes (signs, crossings, signals) and airport ways — not in the first query."""
    if os.path.exists(cache):
        return json.load(open(cache, encoding='utf-8'))
    q = (f'[out:json][timeout:180];('
         f'node["highway"~"^(crossing|stop|give_way|traffic_signals|street_lamp|motorway_junction)$"]({s},{w},{n},{e});'
         f'node["traffic_sign"]({s},{w},{n},{e});node["crossing"]({s},{w},{n},{e});'
         f'way["aeroway"]({s},{w},{n},{e}););out tags geom;')
    last = None
    for url in OVERPASS:
        try:
            req = urllib.request.Request(url, data=urllib.parse.urlencode({'data': q}).encode(), headers={'User-Agent': 'meridiano-tools'})
            d = json.load(urllib.request.urlopen(req, timeout=240))
            json.dump(d, open(cache, 'w', encoding='utf-8'))
            return d
        except Exception as ex:
            last = ex
    # only details (signs, crossings, airports): the map is still built without them
    print('OSM details unavailable, map built without signs/crossings/airports:', last)
    return {'elements': []}


def num(v, default=None):
    try:
        return float(str(v).split()[0].replace(',', '.'))
    except (TypeError, ValueError):
        return default


def road_width(t, hw, base):
    w = num(t.get('width'))
    if w:
        return w, 'osm'
    lanes = num(t.get('lanes'))
    if lanes and hw in LANE_W:
        return lanes * LANE_W[hw] + 0.5, 'lanes'
    if lanes and hw in ('residential', 'unclassified', 'service', 'living_street'):
        return lanes * 2.9 + 0.3, 'lanes'
    if t.get('oneway') == 'yes' and hw in ('primary', 'secondary', 'tertiary', 'residential'):
        return base * 0.6, 'class'
    return base, 'class'


def markings(tiles, latlon, width):
    """Paint on a paved road from the z18 photo: centre line (solid / dashed / none) and edge lines.
    Perpendicular brightness profiles every 2 m; a paint line is a narrow strip >= 0.1 brighter than the road."""
    mpp = tiles.m_per_px(latlon[0][0])
    pts = [tiles.px(a, b) for a, b in latlon]
    centre, edge, n = [], [], 0
    step = 2.0 / mpp
    for (x0, y0), (x1, y1) in zip(pts[:-1], pts[1:]):
        L = math.hypot(x1 - x0, y1 - y0)
        if L < 1:
            continue
        dx, dy = (x1 - x0) / L, (y1 - y0) / L
        nx, ny = -dy, dx
        k = 0.5 * step
        while k < L:
            cx, cy = x0 + dx * k, y0 + dy * k
            offs = np.linspace(-width / 2, width / 2, max(7, int(width / mpp) + 1)) / mpp
            c = tiles.sample(cx + nx * offs, cy + ny * offs)
            k += step
            if np.isnan(c[:, 0]).any():
                continue
            v = c.mean(1)
            base = np.median(v)
            # OSM lines and the photo can be 1-2 m apart: look for the narrowest bright strip within +-1.6 m of the
            # centre, measured against its own neighbours 0.8 m away (local contrast, robust to shadows)
            mid = len(v) // 2
            r = max(1, int(1.6 / mpp))
            g = max(1, int(0.8 / mpp))
            best = 0.0
            for i in range(max(g, mid - r), min(len(v) - g, mid + r + 1)):
                best = max(best, v[i] - 0.5 * (v[i - g] + v[i + g]))
            centre.append(best if v[mid - r:mid + r + 1].max() - base > 0.06 else 0.0)
            edge.append(max(v[1:3].max(), v[-3:-1].max()) - base)
            n += 1
    if n < 6:
        return None
    c = np.array(centre)
    painted = (c > 0.08).mean()
    # dashed paint: on/off runs along the road; solid: on almost everywhere
    runs = int(np.abs(np.diff((c > 0.08).astype(int))).sum())
    if painted > 0.65:
        ctype = 'solid'
    elif painted > 0.2 and runs >= 3:
        ctype = 'dashed'
    else:
        ctype = 'none'
    e = (np.array(edge) > 0.1).mean()
    return {'centre': ctype, 'edge': bool(e > 0.45), 'painted': round(float(painted), 2), 'samples': n}


def build(out, sat_file, lat0, lon0, span, m_lat, m_lon, cache_dir, store_dir, analyse=True, read_radius=1500.0, arid=None):
    """read_radius: the photo is analysed in detail (roofs, road paint) only this close to the battle centre;
    beyond it rules decide. Keeps a first visit to a new place well under a minute."""
    half = span / 2
    s_, n_ = lat0 - half / m_lat, lat0 + half / m_lat
    w_, e_ = lon0 - half / m_lon, lon0 + half / m_lon
    data = osm_roads.fetch(os.path.join(cache_dir, f'osm_{lat0:.4f}_{lon0:.4f}.json'), s_, w_, n_, e_)
    # The complete OpenFreeMap tile coverage is a real OSM source. Do not block playing on optional Overpass details.
    if data.get('source', '').startswith('OpenFreeMap'):
        extra = {'elements': []}
    else:
        try:
            data = dict(data, elements=data['elements'] + overture.fetch(
                os.path.join(cache_dir, f'overture_{lat0:.4f}_{lon0:.4f}.json'), s_, w_, n_, e_))
        except Exception as error:
            print('Overture unavailable; retaining real OSM buildings:', error, flush=True)
        extra = fetch_extra(os.path.join(cache_dir, f'osm_extra_{lat0:.4f}_{lon0:.4f}.json'), s_, w_, n_, e_)
    sat = np.asarray(Image.open(sat_file).convert('RGB'), np.float32) / 255
    sn = sat.shape[0]
    tiles = hires.Tiles(cache_dir)
    store = site_params.Store(store_dir)
    loc = lambda la, lo: ((lo - lon0) * m_lon, (lat0 - la) * m_lat)
    to_sat = lambda x, z: ((x / span + 0.5) * sn, (z / span + 0.5) * sn)
    rnd = lambda pts: [[round(x, 2), round(z, 2)] for x, z in pts]
    t0 = time.time()

    # Roofs: no high-resolution photos any more (too heavy for a load). Material from the colour of the ordinary
    # satellite photo already downloaded (sat, ~3 m) inside the footprint; shape from OSM tags or rules.
    # Dry climates (Köppen B, or desert colour when no climate is given) default to flat concrete roofs, as built there.
    g = sat[..., 1] - np.maximum(sat[..., 0], sat[..., 2])
    if arid is None:   # no climate given: guess from the photo colour
        arid = bool(float((g > 0.02).mean()) < 0.25 and float(sat.mean()) > 0.42)

    # z19 photo reading of the paved roads within read_radius of the battle centre (parallel prefetch)
    tiles19 = hires.Tiles(cache_dir, z=19)
    to_ll = lambda X, Z: (lat0 - np.asarray(Z) / m_lat, lon0 + np.asarray(X) / m_lon)
    if analyse:
        keys = set()
        for el in data['elements']:
            t = el.get('tags', {})
            if t.get('highway') not in READ_CLASSES or len(el.get('geometry', [])) < 2:
                continue
            pts = [loc(p['lat'], p['lon']) for p in el['geometry']]
            if min(math.hypot(x, z) for x, z in pts) >= read_radius:
                continue
            for (x0, z0), (x1, z1) in zip(pts[:-1], pts[1:]):
                n = max(1, int(math.hypot(x1 - x0, z1 - z0) / 10))
                for k in range(n + 1):
                    x, z = x0 + (x1 - x0) * k / n, z0 + (z1 - z0) * k / n
                    for dx in (-12, 0, 12):
                        for dz in (-12, 0, 12):
                            la, lo = to_ll(x + dx, z + dz)
                            gx = (lo + 180) / 360 * tiles19.n * 256
                            gy = (1 - math.asinh(math.tan(math.radians(la))) / math.pi) / 2 * tiles19.n * 256
                            keys.add((int(gx // 256), int(gy // 256)))
        got = tiles19.prefetch(keys, workers=24)
        print(f'READ tiles z19 {len(keys)} (downloaded {got}) {time.time() - t0:.0f}s')

    buildings, roads = [], []
    stat = {'roof_src': {}, 'roof_shape': {}, 'roof_mat': {}, 'marking': {}, 'sidewalk': 0, 'read': 0, 'read_used': 0}
    bump = lambda k, v: stat[k].__setitem__(v, stat[k].get(v, 0) + 1)
    # buildings ---------------------------------------------------------------
    centres = []
    for el in data['elements']:
        t = el.get('tags', {})
        if 'building' not in t or len(el.get('geometry', [])) < 3:
            continue
        ll = [(p['lat'], p['lon']) for p in el['geometry']]
        pts = [loc(a, b) for a, b in ll]
        h = site_params.geom_hash(pts)
        cla, clo = ll[0]
        prm = store.get('b', el['id'], cla, clo, h)
        if prm is None:
            area = abs(sum(pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1] for i in range(len(pts)))) / 2
            an = _roof_colour(sat, to_sat, pts, arid) if area >= 25 else None
            rect = rectangularity(pts)
            shape, mat, src = roofs.decide(an, t.get('roof:shape'), area, rect, t['building'], 3.0)
            if t.get('roof:colour') in ('white', '#ffffff'):
                mat = 'white'
            prm = {'roof': shape, 'mat': mat, 'src': src, 'col': an['color'] if an else None}
            store.put('b', el['id'], cla, clo, h, prm)
        # climate rule applied after the cache (cached decisions predate it and stay valid elsewhere)
        if arid and not t.get('roof:shape') and prm['roof'] in ('gable', 'hip', 'pyramid'):
            prm = dict(prm, roof='flat', src='rule:arid')
        bump('roof_src', prm['src']); bump('roof_shape', prm['roof']); bump('roof_mat', prm['mat'])
        buildings.append({'id': el['id'], 'p': rnd(pts), 'kind': t['building'], 'levels': num(t.get('building:levels')),
                          'height': num(t.get('height')), 'min_level': num(t.get('building:min_level')),
                          'roof': prm['roof'], 'roof_mat': prm['mat'], 'roof_col': prm['col'], 'roof_src': prm['src'],
                          'roof_levels': num(t.get('roof:levels')), 'roof_dir': t.get('roof:orientation')})
        centres.append(np.mean(pts, 0))
    centres = np.array(centres) if centres else np.zeros((0, 2))
    grid = {}
    for i, c in enumerate(centres):
        grid.setdefault((int(c[0] // 50), int(c[1] // 50)), []).append(i)

    def built_up(x, z):
        n = 0
        for gx in (-1, 0, 1):
            for gz in (-1, 0, 1):
                n += len(grid.get((int(x // 50) + gx, int(z // 50) + gz), []))
        return n >= 6

    # roads -------------------------------------------------------------------
    for el in data['elements']:
        t = el.get('tags', {})
        hw = t.get('highway')
        if hw not in osm_roads.CLASS or len(el.get('geometry', [])) < 2 or osm_roads.underground(t):
            continue
        ll = [(p['lat'], p['lon']) for p in el['geometry']]
        pts = [loc(a, b) for a, b in ll]
        h = site_params.geom_hash(pts)
        base_w, default = osm_roads.CLASS[hw]
        prm = store.get('r', el['id'], ll[0][0], ll[0][1], h)
        if prm is None:
            tagged = osm_roads.tag_surface(t)
            photo, conf, _ = osm_roads.photo_surface(sat, [to_sat(x, z) for x, z in pts])
            if tagged:
                surface, src = tagged, 'osm'
            elif default:
                surface, src = default, 'class'
            elif photo and conf >= 0.5:
                surface, src = photo, 'photo'
            else:
                surface, src = ('dirt' if hw in ('track', 'path', 'bridleway') else 'paved'), 'guess'
            width, wsrc = road_width(t, hw, base_w)
            mk = None
            if False:   # z18 paint reading replaced by the z19 road reader below (and too heavy for a load)
                mk = markings(tiles, ll, width)
            prm = {'surface': surface, 'src': src, 'w': round(width, 2), 'wsrc': wsrc, 'mk': mk}
            store.put('r', el['id'], ll[0][0], ll[0][1], h, prm)
        # photo reading (z19) of paved roads near the battle centre: width, axis, paint lines, sidewalks
        if (analyse and 'read' not in prm and prm['surface'] == 'paved' and hw in READ_CLASSES
                and min(math.hypot(x, z) for x, z in pts) < read_radius):
            rgb, a_, s_ = road_reader.strip(tiles19, pts, prm['w'], to_ll)
            prm['read'] = road_reader.analyse(rgb, a_, prm['w']) if rgb is not None else None
            store.put('r', el['id'], ll[0][0], ll[0][1], h, prm)
            stat['read'] += 1
        rd = prm.get('read')
        if rd and rd.get('conf', 0) >= 0.5 and 0.6 * prm['w'] - 1 <= rd['w'] <= 1.6 * prm['w'] + 1:
            # what the photo shows wins over the OSM rules
            width_r = rd['w']
            axis_r = rd['axis']
            near = lambda o: [l for l in rd['lines'] if abs(l['o'] - o) < 0.9]
            cl = near(rd['axis'])
            centre_r = cl[0]['k'] if cl else 'none'
            dash = (cl[0]['p'], cl[0]['d']) if cl and cl[0]['k'] == 'dashed' else None
            edge_r = bool(near(rd['axis'] + rd['w'] / 2 - 0.4) or near(rd['axis'] - rd['w'] / 2 + 0.4))
            swl = rd['side'].get('left', {}).get('w', 0.0)
            swr = rd['side'].get('right', {}).get('w', 0.0)
            stat['read_used'] += 1
        else:
            rd = None
        # sidewalks: OSM tag, otherwise urban streets in built-up areas
        sw = t.get('sidewalk') or t.get('sidewalk:both')
        mid = pts[len(pts) // 2]
        if sw in ('both', 'left', 'right', 'no', 'none', 'separate'):
            side = {'both': 'both', 'left': 'left', 'right': 'right'}.get(sw, 'none')
        elif hw in URBAN_SIDEWALK and prm['surface'] == 'paved' and built_up(*mid):
            side = 'both'
        else:
            side = 'none'
        if side != 'none':
            stat['sidewalk'] += 1
        mk = prm['mk']
        centre = mk['centre'] if mk else ('dashed' if hw in ('primary', 'secondary', 'tertiary', 'trunk') and t.get('oneway') != 'yes' else 'none')
        if hw in ('motorway', 'trunk') and centre == 'none':
            centre = 'dashed'   # lane divider on every carriageway (Belgian code); paint too thin for the z18 photo
        edge = (bool(mk['edge']) if mk else False) or hw in ('motorway', 'trunk', 'motorway_link', 'trunk_link')
        width_out, axis_out, dash_out = prm['w'], 0.0, None
        swl_out = swr_out = num(t.get('sidewalk:width'), 1.8)
        if rd:
            width_out, axis_out, centre, edge, dash_out = width_r, axis_r, centre_r, edge_r, dash
            swl_out, swr_out = swl, swr
            side = 'both' if swl and swr else ('left' if swl else ('right' if swr else 'none'))
        bump('marking', ('photo:' + centre) if rd else ('rule:' + centre))
        roads.append({'id': el['id'], 'p': rnd(pts), 'class': hw, 'width': width_out, 'axis': axis_out,
                      'surface': prm['surface'], 'source': prm['src'], 'lanes': num(t.get('lanes')),
                      'oneway': t.get('oneway') == 'yes', 'sidewalk': side, 'sidewalk_w': swl_out,
                      'sidewalk_wl': swl_out, 'sidewalk_wr': swr_out, 'centre': centre, 'dash': dash_out,
                      'edge': edge, 'read': bool(rd), 'maxspeed': num(t.get('maxspeed')), 'bridge': t.get('bridge') == 'yes',
                      'tunnel': t.get('tunnel') == 'yes', 'name': t.get('name')})

    # nodes: crossings, signals, signs ------------------------------------------
    nodes = []
    for el in extra['elements']:
        if el['type'] != 'node':
            continue
        t = el.get('tags', {})
        x, z = loc(el['lat'], el['lon'])
        kind = None
        if t.get('highway') == 'crossing' or 'crossing' in t:
            c = t.get('crossing', 'marked')
            kind = 'zebra' if c in ('zebra', 'marked', 'uncontrolled', 'traffic_signals') or t.get('crossing_ref') == 'zebra' else None
            if c == 'traffic_signals':
                nodes.append({'k': 'signals', 'p': [round(x, 2), round(z, 2)]})
        elif t.get('highway') in ('stop', 'give_way', 'traffic_signals', 'street_lamp'):
            kind = {'traffic_signals': 'signals', 'street_lamp': 'lamp'}.get(t['highway'], t['highway'])
        elif 'traffic_sign' in t:
            kind = 'sign:' + t['traffic_sign']
        if kind:
            nodes.append({'k': kind, 'p': [round(x, 2), round(z, 2)], 'dir': t.get('direction')})

    # airports ----------------------------------------------------------------
    aero = []
    for el in extra['elements']:
        t = el.get('tags', {})
        a = t.get('aeroway')
        if el['type'] != 'way' or not a or len(el.get('geometry', [])) < 2:
            continue
        pts = [loc(p['lat'], p['lon']) for p in el['geometry']]
        aero.append({'k': a, 'p': rnd(pts), 'width': num(t.get('width'), AEROWAY_W.get(a, 20.0)), 'ref': t.get('ref'),
                     'surface': t.get('surface', 'asphalt')})

    with open(os.path.join(out, 'world.json'), 'w', encoding='utf-8') as f:
        json.dump({'roads': roads, 'buildings': buildings, 'nodes': nodes, 'aeroways': aero,
                   'source': 'OpenStreetMap contributors (ODbL); roof and marking analysis on Esri World Imagery'}, f)
    saved = store.save()
    print('WORLD', json.dumps({'buildings': len(buildings), 'roads': len(roads), 'nodes': len(nodes), 'aeroways': len(aero),
                               'params_reused': store.hits, 'params_new': store.misses, 'param_files_written': saved,
                               **stat, 'seconds': round(time.time() - t0)}, ensure_ascii=False))
    return roads, buildings


def rectangularity(pts):
    p = np.array(pts)
    area = abs(np.sum(p[:, 0] * np.roll(p[:, 1], -1) - np.roll(p[:, 0], -1) * p[:, 1])) / 2
    best = math.inf
    for i in range(len(p)):
        d = p[(i + 1) % len(p)] - p[i]
        L = np.hypot(*d)
        if L < 1e-3:
            continue
        d = d / L
        n = np.array([-d[1], d[0]])
        a, b = p @ d, p @ n
        best = min(best, np.ptp(a) * np.ptp(b))
    return float(area / best) if best > 0 else 0.0


def _roof_colour(sat, to_sat, pts, arid):
    """Roof material from the mean colour of the ordinary satellite photo inside the footprint (no extra download)."""
    xs, ys = zip(*[to_sat(x, z) for x, z in pts])
    h, w = sat.shape[:2]
    x0, x1 = max(0, int(min(xs))), min(w - 1, int(max(xs)) + 1)
    y0, y1 = max(0, int(min(ys))), min(h - 1, int(max(ys)) + 1)
    if x1 <= x0 or y1 <= y0:
        return None
    c = sat[y0:y1 + 1, x0:x1 + 1].reshape(-1, 3).mean(0)
    r, g, b = float(c[0]), float(c[1]), float(c[2])
    v = max(r, g, b)
    sv = (v - min(r, g, b)) / max(v, 1e-3)
    if v > 0.72 and sv < 0.15:
        mat = 'white'
    elif r > g + 0.06 and sv > 0.22:
        mat = 'tiles'
    elif g > r + 0.03 and g > b:
        mat = 'green'
    elif v < 0.3:
        mat = 'flat_grey' if arid else 'slate'
    else:
        mat = 'flat_grey' if arid or sv < 0.12 else 'metal'
    return {'material': mat, 'split': 0.0, 'curv': 0.0, 'period_px': 0.0, 'color': [round(r, 3), round(g, 3), round(b, 3)]}
