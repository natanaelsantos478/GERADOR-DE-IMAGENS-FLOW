"""Finds and downloads artist-made building and house models on Sketchfab (run by .github/workflows/buildings.yml).

  SKETCHFAB_TOKEN=... COUNT=320 python tools/models/predios/buscar_predios.py <out dir>

Search API: downloadable models, licence CC Attribution or CC0 only, most liked first, one search per building
kind (house, townhouse, apartment, office, skyscraper, shop, warehouse, church, regional styles) up to a quota
per kind. Scenes, interiors, kits, ruins and toy styles are left out by name. Writes <out>/<id>.glb and
<out>/list.json ({id: {uid, kind, title, author, url, license, license_url, faces}}).
"""
import io, json, os, re, sys, time, urllib.parse, urllib.request, zipfile

OUT = sys.argv[1]
TOKEN = os.environ.get('SKETCHFAB_TOKEN', '')
COUNT = int(os.environ.get('COUNT', '320') or 320)
UA = {'User-Agent': 'meridiano-models'}

# kind -> (quota, search phrases, max faces)
KINDS = {
    'house':      (80, ['house', 'family house', 'suburban house', 'cottage', 'farmhouse', 'wooden house', 'brick house', 'villa'], 150000),
    'townhouse':  (30, ['townhouse', 'row house', 'brownstone', 'terraced house'], 150000),
    'apartment':  (45, ['apartment building', 'residential building', 'block of flats', 'tenement building'], 250000),
    'office':     (30, ['office building', 'commercial building', 'bank building'], 250000),
    'skyscraper': (30, ['skyscraper', 'high rise building', 'tower building'], 300000),
    'shop':       (25, ['shop building', 'store building', 'gas station', 'restaurant building'], 150000),
    'warehouse':  (20, ['warehouse', 'factory building', 'industrial building', 'hangar'], 150000),
    'civic':      (15, ['church', 'mosque', 'school building', 'town hall'], 250000),
    'regional':   (45, ['adobe house', 'mud brick house', 'arabic house', 'middle east building', 'japanese house',
                        'chinese house', 'soviet apartment', 'khrushchevka', 'favela house', 'african hut',
                        'mediterranean house', 'european old building', 'latin american house'], 200000),
}
SKIP = re.compile(r'interior|room|kitchen|bedroom|bathroom|scene|diorama|\bcity\b|\btown\b(?! hall)|village|street|'
                  r'\bkit\b|pack|collection|ruin|destroy|abandon|lego|minecraft|voxel|cartoon|toon|stylized|stylised|'
                  r'chibi|low ?poly|lowpoly|game ?asset ?set|map|level|district|neighbo|miniature|toy|dollhouse|'
                  r'sketch|wip|test|floor ?plan|blueprint|furniture|hallway|corridor|stair|bench|box|shelv|lamp|light|'
                  r'statue|sofa|chair|table|plant|shield|boat|ship|car|truck|robot|sci-?fi|fantasy|medieval|witch|'
                  r'tree ?house|gothic|post-?apoc|apocalyp|war.?damag|damaged|bombed|isometric|pixel|abound|entry|wedding|'
                  r'zombie|horror|haunted|prop|weapon|'
                  # rips of commercial games: not the uploader's to licence
                  r'silent hill|pubg|gta|fortnite|call of duty|cod|halo|fallout|skyrim|zelda|pok[eé]mon|minecraft|'
                  r'resident evil|counter.?strike|cs:?go|dust ?2|half.?life|battlefield|rust|ripped|rip', re.I)
# the name must say it is a building of some kind
KEEP = re.compile(r'house|home|cottage|villa|bungalow|cabin|hut|farm|barn|building|tower|skyscraper|high.?rise|'
                  r'apartment|flat|block|tenement|condo|brownstone|townhouse|terrace|row ?house|khrushchev|panel|'
                  r'office|bank|hotel|shop|store|market|restaurant|caf[eé]|bar|pub|gas station|petrol|'
                  r'warehouse|factory|industrial|hangar|depot|plant|mill|church|chapel|cathedral|mosque|temple|'
                  r'school|hall|station|library|museum|hospital|dacha|izba|adobe|riad|minka|machiya|favela|'
                  r'casa|maison|haus|dom', re.I)
OK_LICENCES = ('CC Attribution', 'CC0 Public Domain', 'Public Domain')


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


def search(q, max_faces, want):
    """Most liked downloadable CC-BY / CC0 models for q: [(uid, name, faces)]."""
    out = []
    url = 'https://api.sketchfab.com/v3/search?' + urllib.parse.urlencode({
        'type': 'models', 'q': q, 'downloadable': 'true', 'sort_by': '-likeCount', 'count': 24,
        'max_face_count': max_faces, 'license': 'by', 'archives_flavours': 'false', 'categories': 'architecture'})
    for lic in ('by', 'cc0'):
        u = url.replace('license=by', 'license=' + lic)
        pages = 0
        while u and pages < 6 and len(out) < want * 3:
            d = json.loads(get(u, {'Authorization': f'Token {TOKEN}'}))
            for r in d.get('results', []):
                faces = int(r.get('faceCount') or 0)
                name = r.get('name', '')
                if 300 <= faces <= max_faces and KEEP.search(name) and not SKIP.search(name):
                    out.append((r['uid'], r.get('name', ''), faces))
            u = d.get('next')
            pages += 1
            time.sleep(1.5)
    return out


def download(uid, dst):
    d = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}/download', {'Authorization': f'Token {TOKEN}'}))
    if (d.get('glb') or {}).get('url'):
        open(dst, 'wb').write(get(d['glb']['url']))
        return True
    if (d.get('gltf') or {}).get('url'):
        # a zip with scene.gltf + bin + textures: kept in a folder, the .gltf path is written beside
        z = zipfile.ZipFile(io.BytesIO(get(d['gltf']['url'])))
        folder = dst[:-4] + '_gltf'
        z.extractall(folder)
        for root, _, files in os.walk(folder):
            for f in files:
                if f.endswith('.gltf'):
                    open(dst[:-4] + '.path', 'w').write(os.path.join(root, f))
                    return True
    return False


def main():
    os.makedirs(OUT, exist_ok=True)
    scale = COUNT / sum(k[0] for k in KINDS.values())
    picked, seen = {}, set()
    for kind, (quota, phrases, max_faces) in KINDS.items():
        want = max(1, round(quota * scale))
        cands = []
        for q in phrases:
            for c in search(q, max_faces, want):
                if c[0] not in seen:
                    seen.add(c[0])
                    cands.append(c)
        # alternate between the phrases' results so a kind is not all one phrase
        got = 0
        for uid, name, faces in cands:
            if got >= want:
                break
            info = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}'))
            lic = (info.get('license') or {})
            if not any(lic.get('label', '').startswith(x) for x in OK_LICENCES) or 'NonCommercial' in lic.get('label', ''):
                continue
            mid = f'{kind}_{got + 1:03d}'
            dst = os.path.join(OUT, mid + '.glb')
            try:
                if not download(uid, dst):
                    continue
            except Exception as ex:
                print('FAIL', mid, uid, ex, flush=True)
                continue
            picked[mid] = {'uid': uid, 'kind': kind, 'title': info.get('name'),
                           'author': (info.get('user') or {}).get('displayName') or (info.get('user') or {}).get('username'),
                           'url': info.get('viewerUrl'), 'license': lic.get('label'), 'license_url': lic.get('url'), 'faces': faces}
            got += 1
            print('GOT', mid, faces, 'faces', name[:60], flush=True)
            time.sleep(4)
        print('KIND', kind, got, '/', want, flush=True)
    json.dump(picked, open(os.path.join(OUT, 'list.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print('TOTAL', len(picked), flush=True)


if __name__ == '__main__':
    main()
