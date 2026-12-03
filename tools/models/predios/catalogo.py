"""Joins the prepared buildings into the game catalogue and the credits (run by .github/workflows/buildings.yml).

  python tools/models/predios/catalogo.py <download dir with list.json> <built dir> <repo root>

Writes <built>/catalog.json: {id: {kind, region, w, d, h, fill, floors, roof, tris}} for every model that was built, and merges
their authors and licences into tools/models/model_credits.json (CC Attribution requires the credit).
"""
import json, os, sys

SRC, BUILT, ROOT = sys.argv[1:4]
lst = json.load(open(os.path.join(SRC, 'list.json'), encoding='utf-8'))
cat = {}
for mid in sorted(lst):
    meta = os.path.join(BUILT, mid + '.json')
    if not (os.path.exists(meta) and os.path.exists(os.path.join(BUILT, mid + '.glb'))):
        continue
    try:
        m = json.load(open(meta))
    except ValueError:
        # Blender cut off by its time limit while writing: the model is left out, the others go on
        print('BROKEN', mid, flush=True)
        os.remove(meta)
        os.remove(os.path.join(BUILT, mid + '.glb'))
        continue
    os.remove(meta)
    m['region'] = lst[mid].get('region', 'north_america')
    cat[mid] = m
json.dump(cat, open(os.path.join(BUILT, 'catalog.json'), 'w', encoding='utf-8'), indent=1)

cred_path = os.path.join(ROOT, 'tools', 'models', 'model_credits.json')
cred = json.load(open(cred_path, encoding='utf-8')) if os.path.exists(cred_path) else {}
cred = {k: v for k, v in cred.items() if not k.startswith('building:')}
for mid in cat:
    e = lst[mid]
    cred['building:' + mid] = {k: e.get(k) for k in ('title', 'author', 'url', 'license', 'license_url')}
json.dump(cred, open(cred_path, 'w', encoding='utf-8'), ensure_ascii=False, indent=1)

lines = ['Building and house models: Sketchfab, licences CC Attribution 4.0 / CC0. Each model, its author and',
         'licence are listed in tools/models/model_credits.json under "building:<id>".', '']
for mid in cat:
    e = lst[mid]
    lines.append(f"{mid}: \"{e.get('title')}\" by {e.get('author')} ({e.get('license')}) {e.get('url')}")
open(os.path.join(BUILT, 'LICENSE.txt'), 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
kinds = {}
for m in cat.values():
    k = m['region'] + '/' + m['kind']
    kinds[k] = kinds.get(k, 0) + 1
print('CATALOG', len(cat), 'of', len(lst), kinds)
