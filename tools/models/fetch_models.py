"""Downloads the model sources listed in tools/models/model_sources.json (run by .github/workflows/models.yml).

  SKETCHFAB_TOKEN=... python tools/models/fetch_models.py <out dir>
Writes <out>/sketchfab/<id>.glb, <out>/polyhaven/<asset>/*.gltf (+ files) and <out>/credits.json.
Sketchfab: official Download API with the account's API token (Settings > Password & API), paced to its limits.
"""
import json, os, sys, time, urllib.request
from concurrent.futures import ThreadPoolExecutor

OUT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = json.load(open(os.path.join(HERE, 'model_sources.json'), encoding='utf-8'))
TOKEN = os.environ.get('SKETCHFAB_TOKEN', '')
ONLY = {x.strip() for x in os.environ.get('ONLY', '').split(',') if x.strip()}   # build just these ids
TREES = os.environ.get('TREES', 'true') == 'true'
UA = {'User-Agent': 'meridiano-models'}


def get(url, headers=None, tries=6):
    for k in range(tries):
        try:
            return urllib.request.urlopen(urllib.request.Request(url, headers={**UA, **(headers or {})}), timeout=600).read()
        except urllib.error.HTTPError as ex:
            if ex.code == 429 and k < tries - 1:
                time.sleep(60 * (k + 1))
                continue
            raise
        except Exception:
            if k == tries - 1:
                raise
            time.sleep(10)


def sketchfab():
    os.makedirs(os.path.join(OUT, 'sketchfab'), exist_ok=True)
    items = {**(SRC['sketchfab']['trees'] if TREES else {}), **SRC['sketchfab']['vehicles']}
    if ONLY:
        items = {k: v for k, v in items.items() if k in ONLY}
    credits, done = {}, {}
    for k, e in items.items():
        uid = e['uid']
        dst = os.path.join(OUT, 'sketchfab', k + '.glb')
        info = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}'))
        lic = info.get('license') or {}
        credits[k] = {'title': info.get('name'), 'author': (info.get('user') or {}).get('displayName') or (info.get('user') or {}).get('username'),
                      'url': info.get('viewerUrl'), 'license': lic.get('label'), 'license_url': lic.get('url')}
        if uid in done:                       # same model used for two ids
            open(dst, 'wb').write(open(done[uid], 'rb').read())
            continue
        try:
            d = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}/download', {'Authorization': f'Token {TOKEN}'}))
            url = (d.get('glb') or {}).get('url') or (d.get('gltf') or {}).get('url')
            data = get(url)
            open(dst, 'wb').write(data)
            done[uid] = dst
            print('SKETCHFAB', k, len(data) // 1024, 'KB', flush=True)
        except Exception as ex:
            print('SKETCHFAB FAIL', k, ex, flush=True)
            credits.pop(k)
        time.sleep(4)
    return credits


def polyhaven():
    jobs = []
    for n in SRC['polyhaven']:
        g = json.loads(get(f'https://api.polyhaven.com/files/{n}'))['gltf']['1k']['gltf']
        jobs.append((os.path.join(OUT, 'polyhaven', n, os.path.basename(g['url'])), g['url']))
        for rel, v in g.get('include', {}).items():
            jobs.append((os.path.join(OUT, 'polyhaven', n, rel), v['url']))

    def dl(j):
        p, u = j
        os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, 'wb').write(get(u))
    with ThreadPoolExecutor(12) as ex:
        list(ex.map(dl, jobs))
    print('POLYHAVEN', len(SRC['polyhaven']), 'assets', flush=True)


if __name__ == '__main__':
    if not TOKEN:
        sys.exit('SKETCHFAB_TOKEN is not set')
    if TREES:
        polyhaven()
    credits = sketchfab()
    json.dump(credits, open(os.path.join(OUT, 'credits.json'), 'w'), indent=1, ensure_ascii=False)
    print('DONE', len(credits), 'Sketchfab models')
