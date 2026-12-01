"""Overture Maps buildings (ODbL / CDLA, global): footprints traced by Microsoft and Google from imagery fill the
towns where OpenStreetMap is sparse (in many countries it maps only a few percent of the buildings).

Overture already contains the OSM buildings, so only features whose sources do not include OpenStreetMap are
returned, as OSM-like elements the world builder treats like any other building (tags: building, height,
building:levels, roof:shape when Overture knows them). Cached as JSON next to the OSM cache.
Needs `pip install overturemaps` (pyarrow, shapely).
"""
import json, os, time


def fetch(cache, s, w, n, e):
    if os.path.exists(cache):
        with open(cache, encoding='utf-8') as f:
            return json.load(f)
    try:
        from overturemaps import core
        import shapely
    except ImportError:
        print('OVERTURE skipped: pip install overturemaps')
        return []
    t0 = time.time()
    reader = core.record_batch_reader('building', (w, s, e, n), stac=True)
    if reader is None:
        return []
    out = []
    for batch in reader:
        cols = batch.to_pydict()
        for i, geom in enumerate(cols['geometry']):
            src = cols['sources'][i] or []
            if any((x or {}).get('dataset') == 'OpenStreetMap' for x in src):
                continue
            g = shapely.from_wkb(geom)
            if g.geom_type == 'MultiPolygon':
                g = max(g.geoms, key=lambda p: p.area)
            if g.geom_type != 'Polygon':
                continue
            ring = list(g.exterior.coords)
            tags = {'building': cols.get('class', [None] * len(cols['geometry']))[i] or 'yes',
                    'source': (src[0] or {}).get('dataset', 'overture') if src else 'overture'}
            if cols.get('height') and cols['height'][i]:
                tags['height'] = str(round(cols['height'][i], 1))
            if cols.get('num_floors') and cols['num_floors'][i]:
                tags['building:levels'] = str(cols['num_floors'][i])
            if cols.get('roof_shape') and cols['roof_shape'][i]:
                tags['roof:shape'] = cols['roof_shape'][i]
            out.append({'type': 'way', 'id': 9_000_000_000_000 + len(out), 'tags': tags,
                        'geometry': [{'lat': round(la, 7), 'lon': round(lo, 7)} for lo, la in ring[:-1]]})
    with open(cache, 'w', encoding='utf-8') as f:
        json.dump(out, f)
    print(f'OVERTURE buildings {len(out)} (not in OSM) {time.time() - t0:.0f}s')
    return out
