"""Writes the licence/credit files of the cloud-built models from <fetch dir>/credits.json.

  python tools/models/write_credits.py <fetch dir> <repo root>
"""
import json, os, sys

FETCH, REPO = sys.argv[1], sys.argv[2]
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = json.load(open(os.path.join(HERE, 'model_sources.json'), encoding='utf-8'))
# credits of every model ever built are kept in the repository and merged with this run's
store = os.path.join(REPO, 'tools', 'models', 'model_credits.json')
credits = json.load(open(store, encoding='utf-8')) if os.path.exists(store) else {}
credits.update(json.load(open(os.path.join(FETCH, 'credits.json'), encoding='utf-8')))
json.dump(dict(sorted(credits.items())), open(store, 'w', encoding='utf-8'), indent=1, ensure_ascii=False)


def table(ids):
    rows = ['| Model in the game | Source | Author | Licence |', '|---|---|---|---|']
    for k in ids:
        c = credits.get(k)
        if c:
            rows.append(f"| {k} | [{c['title']}]({c['url']}) | {c['author']} | [{c['license']}]({c['license_url']}) |")
    return '\n'.join(rows)


veh = os.path.join(REPO, 'godot', 'assets', 'vehicles', 'sf', 'LICENSE.md')
os.makedirs(os.path.dirname(veh), exist_ok=True)
open(veh, 'w', encoding='utf-8').write(
    '# Vehicles (Sketchfab)\n\nDownloaded and converted in the cloud by `.github/workflows/models.yml` '
    '(`tools/models/fetch_models.py`, `tools/models/preparar_veiculos.py`). Changes: merged into one mesh, rescaled to '
    'the real size, re-centred, triangles reduced, textures limited to 1024 px. Credit required (CC BY):\n\n'
    + table(sorted(SRC['sketchfab']['vehicles'])) + '\n')
trees = os.path.join(REPO, 'godot', 'assets', 'trees_world', 'LICENSE.md')
open(trees, 'w', encoding='utf-8').write(
    '# Trees of other climates\n\nDownloaded and converted in the cloud by `.github/workflows/models.yml` '
    '(`tools/models/fetch_models.py`, `tools/models/arvores/preparar_arvores_mundo.py`). Changes: split per plant, '
    'rescaled to real height, triangles reduced, far-view pictures rendered.\n\n'
    '## Sketchfab (credit required, CC BY)\n\n' + table(sorted(SRC['sketchfab']['trees'])) + '\n\n'
    '## Poly Haven (CC0)\n\n' + ', '.join(f'[{n}](https://polyhaven.com/a/{n})' for n in SRC['polyhaven']) + '\n')
print('credits written')
