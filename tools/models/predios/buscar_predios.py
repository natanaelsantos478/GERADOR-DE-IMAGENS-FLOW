"""Finds and downloads artist-made building and house models on Sketchfab (run by .github/workflows/buildings.yml).

  SKETCHFAB_TOKEN=... COUNT=320 python tools/models/predios/buscar_predios.py <out dir>

Search API: downloadable models, licence CC Attribution or CC0 only, most liked first, searches per region and
kind (STYLES: the building style of each part of the world) up to a quota each. Scenes, interiors, kits, ruins and toy styles are left out by name. Writes <out>/<id>.glb and
<out>/list.json ({id: {uid, kind, title, author, url, license, license_url, faces}}).
"""
import io, json, os, re, sys, time, urllib.parse, urllib.request, zipfile

OUT = sys.argv[1]
TOKEN = os.environ.get('SKETCHFAB_TOKEN', '')
COUNT = int(os.environ.get('COUNT', '320') or 320)
UA = {'User-Agent': 'meridiano-models'}

# region -> kind -> (quota, search phrases). Building style follows the country: the game picks the models of the
# map's region (building_models.gd), so each region gets its own houses, blocks, shops and churches.
STYLES = {
    'north_america': {
        'house': (30, ['american house', 'suburban house', 'farmhouse', 'wooden house', 'ranch house', 'victorian house', 'craftsman house']),
        'townhouse': (15, ['brownstone', 'townhouse', 'row house', 'new york townhouse']),
        'apartment': (20, ['new york apartment building', 'apartment building', 'tenement building', 'brick apartment building']),
        'office': (15, ['office building', 'bank building', 'commercial building', 'glass office building']),
        'skyscraper': (20, ['skyscraper', 'new york building', 'high rise building', 'manhattan building']),
        'shop': (12, ['gas station', 'store building', 'diner', 'convenience store', 'strip mall']),
        'warehouse': (12, ['warehouse', 'factory building', 'barn', 'industrial building']),
        'civic': (8, ['church', 'school building', 'fire station', 'police station'])},
    'western_europe': {
        'house': (22, ['european house', 'english cottage', 'german house', 'french house', 'dutch house', 'half timbered house']),
        'townhouse': (14, ['terraced house', 'european townhouse', 'london townhouse', 'belgian house']),
        'apartment': (16, ['european apartment building', 'paris building', 'haussmann', 'berlin building', 'london building']),
        'office': (6, ['london office building', 'european office building']),
        'shop': (8, ['european shop', 'corner shop', 'bakery building', 'pub building']),
        'civic': (6, ['european church', 'town hall', 'european school building'])},
    'eastern_europe': {
        'house': (14, ['russian house', 'wooden russian house', 'dacha', 'izba', 'ukrainian house']),
        'apartment': (18, ['soviet apartment', 'khrushchevka', 'panel building', 'soviet building', 'russian apartment building']),
        'civic': (5, ['orthodox church', 'soviet school']),
        'warehouse': (4, ['soviet factory', 'soviet garage']),
        'shop': (4, ['soviet shop', 'kiosk', 'russian store'])},
    'mediterranean': {
        'house': (14, ['mediterranean house', 'greek house', 'spanish house', 'italian house', 'portuguese house']),
        'apartment': (8, ['italian building', 'spanish building', 'lisbon building']),
        'civic': (4, ['mediterranean church', 'italian church'])},
    'middle_east': {
        'house': (18, ['arabic house', 'middle east house', 'iraq house', 'syria house', 'mud brick house', 'desert house', 'afghan house']),
        'apartment': (14, ['middle east building', 'arabic building', 'syria building', 'concrete apartment building', 'residential building middle east']),
        'civic': (6, ['mosque', 'minaret']),
        'shop': (6, ['arabic shop', 'middle east shop', 'market building'])},
    'africa': {
        'house': (12, ['african house', 'african hut', 'mud house', 'rondavel', 'kenya house']),
        'apartment': (4, ['african building', 'lagos building']),
        'shop': (4, ['african shop', 'kiosk africa']),
        'civic': (4, ['african mosque', 'african church'])},
    'south_asia': {
        'house': (8, ['indian house', 'pakistan house', 'nepal house']),
        'apartment': (6, ['indian building', 'mumbai building']),
        'shop': (3, ['indian shop']),
        'civic': (3, ['hindu temple'])},
    'east_asia': {
        'house': (12, ['japanese house', 'chinese house', 'korean house']),
        'apartment': (12, ['hong kong building', 'chinese apartment', 'japanese apartment', 'korean apartment']),
        'office': (4, ['tokyo office building', 'chinese office building']),
        'shop': (6, ['japanese shop', 'chinese shop', 'korean shop']),
        'civic': (5, ['japanese temple', 'chinese temple', 'pagoda']),
        'skyscraper': (6, ['asian skyscraper', 'tokyo skyscraper', 'shanghai tower'])},
    'latin_america': {
        'house': (30, ['brazilian house', 'favela house', 'casa brasileira', 'colombian house', 'mexican house',
                       'latin american house', 'colonial house', 'argentine house', 'peruvian house', 'chilean house',
                       'cuban house', 'casa colonial']),
        'townhouse': (8, ['sobrado', 'colonial townhouse', 'casa de vila']),
        'apartment': (16, ['brazil building', 'sao paulo building', 'rio de janeiro building', 'predio', 'edificio',
                           'latin american building', 'bogota building', 'mexico city building', 'buenos aires building']),
        'office': (6, ['sao paulo office building', 'latin american office building']),
        'shop': (8, ['brazilian shop', 'mercado', 'latin american shop', 'bodega', 'padaria']),
        'civic': (6, ['colonial church', 'igreja', 'brazilian church', 'mexican church', 'iglesia']),
        'warehouse': (3, ['galpao', 'brazilian warehouse'])},
}
MAX_FACES = {'house': 150000, 'townhouse': 150000, 'apartment': 250000, 'office': 250000, 'skyscraper': 300000,
             'shop': 150000, 'warehouse': 150000, 'civic': 250000}
# a place named in the title wins over the search phrase (a "[France]" shop found by "corner shop")
NAME_REGION = [
    (r'france|paris|belgi|nivelles|mons\b|london|england|english|brit|ireland|cork|german|dutch|amsterdam|'
     r'netherland|swiss|austria|scandinav|swed|norw|danish|denmark|bordeaux|angers|troyes', 'western_europe'),
    (r'russia|soviet|ussr|ukrain|khrushch|panel|belarus|poland|polish|czech|karelia|orthodox|dacha|izba', 'eastern_europe'),
    (r'italy|italian|spain|spanish|greece|greek|portug|mediterr|croatia|malta', 'mediterranean'),
    (r'arab|middle.?east|iraq|syria|iran|persian|saudi|dubai|qatar|yemen|morocc|egypt|jordan|leban|mosque|adobe', 'middle_east'),
    (r'japan|china|chinese|korea|hong.?kong|taiwan|pagoda|asian|tokyo|shanghai|singapore', 'east_asia'),
    (r'india|pakistan|afghan|nepal|bangla|hindu', 'south_asia'),
    (r'mexic|brazil|brasil|favela|latin|argentin|peru|colomb|bogot|medell|cuba|havana|chile|venezuel|'
     r'bolivia|ecuador|urugua|paragua|guatemala|s[aã]o paulo|\brio\b|pr[eé]dio|edif[ií]cio|sobrado|'
     r'igreja|iglesia|colonial', 'latin_america'),
    (r'africa|kenya|nigeria|ethiop|congo|rondavel|\bhut\b', 'africa'),
    (r'new.?york|america|usa\b|atlanta|chicago|brownstone|suburban|diner|flatiron|chrysler', 'north_america'),
]


def region_of(name, default):
    for rx, reg in NAME_REGION:
        if re.search(rx, name, re.I):
            return reg
    return default


SKIP = re.compile(r'interior|\broom|kitchen|bedroom|bathroom|scene|diorama|\bcity\b|\btown\b(?! hall)|village|street|'
                  r'\bkit\b|\bpack\b|collection|ruin|destroy|abandon|lego|minecraft|voxel|cartoon|\btoon|stylized|'
                  r'stylised|chibi|low ?poly|lowpoly|game ?asset ?set|\bmap\b|\blevel\b|district|neighbo|miniature|'
                  r'\btoy\b|dollhouse|sketch|\bwip\b|\btest|floor ?plan|blueprint|furniture|hallway|corridor|stair|'
                  r'bench|\bbox|shelv|\blamp|\blights?\b|statue|sofa|chair|table|\bplant\b|shield|\bboat|\bship\b|'
                  r'\bcar\b|truck|robot|sci-?fi|fantasy|medieval|witch|tree ?house|gothic|post-?apoc|apocalyp|'
                  r'war.?damag|damaged|bombed|isometric|pixel|abound|\bentry|wedding|zombie|horror|haunted|\bprops?\b|'
                  r'weapon|'
                  # fantasy, sci-fi, toy-like and period pieces: the battle maps are today's real places
                  r'castle|palace|fortress|fairy|fairytale|magic|wizard|elf|elven|dwarf|hobbit|goblin|orcs?|'
                  r'dragon|cyberpunk|futuristic|steampunk|dieselpunk|alien|planet|space|spaceship|tavern|dungeon|'
                  r'viking|ancient|roman|romano|egypt|pharaoh|terem|mushroom|candy|gingerbread|cute|kawaii|'
                  r'anime|cozy|oasis|lucky|techno|neon|mystic|enchant|potion|cursed|spooky|halloween|christmas|'
                  r'santa|snow ?globe|floating|sky ?island|bunker|base|outpost|colony|mech|hologram|'
                  # parts and unfinished or retro pieces: a sign, a wall, a counter, a roof alone, a concept
                  r'signs?|wall|counter|roof|psx|ps1|retro|concept|assignment|construction|'
                  # rips of commercial games: not the uploader's to licence
                  r'silent hill|pubg|\bgta\b|fortnite|call of duty|\bcod\b|\bhalo\b|fallout|skyrim|zelda|pok[eé]mon|'
                  r'resident evil|counter.?strike|cs:?go|dust ?2|half.?life|battlefield|\brust\b|ripped|\brip\b', re.I)
# the uploader's tags: only what marks a model as not of the real world (common tags such as "city" or "props"
# appear on good models too)
FANTASY = re.compile(r'fantasy|sci-?fi|medieval|witch|stylized|stylised|cartoon|toon|voxel|low ?poly|lowpoly|'
                     r'post-?apoc|apocalyp|zombie|horror|castle|fairy|magic|wizard|elf|elven|dwarf|hobbit|goblin|'
                     r'dragon|cyberpunk|futuristic|steampunk|alien|spaceship|dungeon|viking|ancient|mushroom|candy|'
                     r'cute|kawaii|anime|halloween|christmas|chibi|isometric|diorama|lego|minecraft|'
                     r'silent hill|pubg|gta|fortnite|fallout|skyrim|zelda', re.I)
# the name must say it is a building of some kind
KEEP = re.compile(r'house|home|cottage|villa|bungalow|cabin|\bhut\b|farm|barn|building|tower|skyscraper|high.?rise|'
                  r'apartment|\bflats?\b|\bblock\b|tenement|condo|brownstone|townhouse|terrace|row ?house|khrushch|'
                  r'panel|office|\bbank\b|hotel|\bshop|\bstore\b|market|restaurant|caf[eé]|\bbar\b|\bpub\b|'
                  r'gas station|petrol|warehouse|factory|industrial|hangar|depot|\bmill\b|church|chapel|cathedral|'
                  r'mosque|temple|school|\bhall\b|station|library|museum|hospital|dacha|izba|adobe|riad|minka|'
                  r'machiya|favela|\bcasa\b|maison|\bhaus\b|\bdom\b|diner|kiosk|haussmann|pagoda|hanok|rondavel|'
                  r'\bmud\b|dutch|pr[eé]dio|edif[ií]cio|sobrado|igreja|iglesia|mercado|padaria|bodega|galp[aã]o|'
                  r'\btienda|\bloja\b|vivienda|residen', re.I)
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
                # the uploader's tags tell what the name does not ("fantasy", "stylized", "scifi")
                tags = ' '.join(t.get('name', '') for t in r.get('tags', []))
                if 300 <= faces <= max_faces and KEEP.search(name) and not SKIP.search(name) and not FANTASY.search(tags):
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


APPROVED = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'aprovados.json')


# Files already fetched are kept between runs (GitHub cache) so a run only downloads what is new: Sketchfab allows an
# account a limited number of downloads, and the first refusal (429) stops the downloads for the rest of the run.
# Several accounts may be given (SKETCHFAB_TOKEN, SKETCHFAB_TOKEN2, SKETCHFAB_TOKEN3): a refused one hands over to the next.
RAW = os.environ.get('RAW') or os.path.join(OUT, 'raw')
TOKENS = [t for t in (os.environ.get(k, '') for k in ('SKETCHFAB_TOKEN', 'SKETCHFAB_TOKEN2', 'SKETCHFAB_TOKEN3')) if t]
blocked = False


def cached(uid):
    """Path of the cached model file of uid (glb, or the .gltf inside its folder), or None."""
    if os.path.exists(os.path.join(RAW, uid + '.glb')):
        return os.path.join(RAW, uid + '.glb')
    for root, _, files in os.walk(os.path.join(RAW, uid + '_gltf')):
        for f in files:
            if f.endswith('.gltf'):
                return os.path.join(root, f)
    return None


def fetch(uid, region, kind, picked):
    """Licence check and download of one model; True when it was added to picked."""
    global blocked
    os.makedirs(RAW, exist_ok=True)
    meta = os.path.join(RAW, uid + '.json')
    if os.path.exists(meta):
        info = json.load(open(meta, encoding='utf-8'))
    else:
        if blocked:
            return False
        try:
            info = None
            while info is None:
                try:
                    info = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}',
                                          {'Authorization': f'Token {TOKENS[0]}'}, tries=2))
                except urllib.error.HTTPError as ex:
                    if ex.code != 429 or len(TOKENS) < 2:
                        raise
                    TOKENS.pop(0)
                    print('ACCOUNT refused, next account', flush=True)
        except Exception as ex:
            if getattr(ex, 'code', 0) == 429:
                blocked = True
                print('BLOCKED: request allowance used up, going on with the models already fetched', flush=True)
            else:
                print('FAIL', uid, ex, flush=True)
            return False
    lic = (info.get('license') or {})
    if not any(lic.get('label', '').startswith(x) for x in OK_LICENCES) or 'NonCommercial' in lic.get('label', ''):
        return False
    src = cached(uid)
    if not src:
        if blocked:
            return False
        try:
            # no waiting on a refusal: the download allowance comes back hours later, not minutes
            while True:
                try:
                    d = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}/download',
                                       {'Authorization': f'Token {TOKENS[0]}'}, tries=1))
                    break
                except urllib.error.HTTPError as ex:
                    if ex.code != 429 or len(TOKENS) < 2:
                        raise
                    TOKENS.pop(0)
                    print('ACCOUNT refused, next account', flush=True)
            if (d.get('glb') or {}).get('url'):
                open(os.path.join(RAW, uid + '.glb'), 'wb').write(get(d['glb']['url']))
            elif (d.get('gltf') or {}).get('url'):
                zipfile.ZipFile(io.BytesIO(get(d['gltf']['url']))).extractall(os.path.join(RAW, uid + '_gltf'))
        except Exception as ex:
            if getattr(ex, 'code', 0) == 429:
                blocked = True
                print('BLOCKED: download allowance used up, going on with the models already fetched', flush=True)
            else:
                print('FAIL', uid, ex, flush=True)
            return False
        src = cached(uid)
        if not src:
            return False
        json.dump(info, open(meta, 'w', encoding='utf-8'))
        print('GOT', uid, (info.get('name') or '')[:60], flush=True)
        time.sleep(3)
    n = sum(1 for e in picked.values() if e['region'] == region and e['kind'] == kind) + 1
    mid = f'{region}_{kind}_{n:03d}'
    open(os.path.join(OUT, mid + '.path'), 'w').write(src)
    picked[mid] = {'uid': uid, 'kind': kind, 'region': region, 'title': info.get('name'),
                   'author': (info.get('user') or {}).get('displayName') or (info.get('user') or {}).get('username'),
                   'url': info.get('viewerUrl'), 'license': lic.get('label'), 'license_url': lic.get('url'),
                   'faces': info.get('faceCount')}
    return True


def main():
    os.makedirs(OUT, exist_ok=True)
    if os.path.exists(APPROVED):
        # the reviewed list: every model was looked at on its picture before it was approved
        picked = {}
        for uid, e in json.load(open(APPROVED, encoding='utf-8')).items():
            fetch(uid, e['region'], e['kind'], picked)
        json.dump(picked, open(os.path.join(OUT, 'list.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
        print('TOTAL', len(picked), 'of', len(json.load(open(APPROVED, encoding='utf-8'))),
              '(the rest on a later run)' if blocked else '', flush=True)
        return
    total = sum(q for kinds in STYLES.values() for q, _ in kinds.values())
    scale = COUNT / total
    picked, seen = {}, set()
    for region, kinds in STYLES.items():
        for kind, (quota, phrases) in kinds.items():
            want = max(1, round(quota * scale))
            cands = []
            for q in phrases:
                for c in search(q, MAX_FACES[kind], want):
                    if c[0] not in seen:
                        seen.add(c[0])
                        cands.append(c)
            got = 0
            for uid, name, faces in cands:
                if got >= want:
                    break
                reg = region_of(name, region)
                info = json.loads(get(f'https://api.sketchfab.com/v3/models/{uid}'))
                lic = (info.get('license') or {})
                if not any(lic.get('label', '').startswith(x) for x in OK_LICENCES) or 'NonCommercial' in lic.get('label', ''):
                    continue
                n = sum(1 for e in picked.values() if e['region'] == reg and e['kind'] == kind) + 1
                mid = f'{reg}_{kind}_{n:03d}'
                dst = os.path.join(OUT, mid + '.glb')
                try:
                    if not download(uid, dst):
                        continue
                except Exception as ex:
                    print('FAIL', mid, uid, ex, flush=True)
                    continue
                picked[mid] = {'uid': uid, 'kind': kind, 'region': reg, 'title': info.get('name'),
                               'author': (info.get('user') or {}).get('displayName') or (info.get('user') or {}).get('username'),
                               'url': info.get('viewerUrl'), 'license': lic.get('label'), 'license_url': lic.get('url'),
                               'faces': faces}
                got += 1
                print('GOT', mid, faces, 'faces', name[:60], flush=True)
                time.sleep(4)
            print('KIND', region, kind, got, '/', want, flush=True)
    json.dump(picked, open(os.path.join(OUT, 'list.json'), 'w', encoding='utf-8'), ensure_ascii=False, indent=1)
    print('TOTAL', len(picked), flush=True)


if __name__ == '__main__':
    main()
