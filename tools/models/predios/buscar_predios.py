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
        'house': (25, ['american house', 'suburban house', 'farmhouse', 'wooden house']),
        'townhouse': (10, ['brownstone', 'townhouse', 'row house']),
        'apartment': (15, ['new york apartment building', 'apartment building', 'tenement building']),
        'office': (12, ['office building', 'bank building', 'commercial building']),
        'skyscraper': (15, ['skyscraper', 'new york building', 'high rise building']),
        'shop': (8, ['gas station', 'store building', 'diner']),
        'warehouse': (10, ['warehouse', 'factory building', 'barn']),
        'civic': (5, ['church', 'school building'])},
    'western_europe': {
        'house': (18, ['european house', 'english cottage', 'german house', 'french house']),
        'townhouse': (10, ['terraced house', 'european townhouse', 'dutch house']),
        'apartment': (12, ['european apartment building', 'paris building', 'haussmann']),
        'office': (5, ['london office building', 'european office building']),
        'shop': (6, ['european shop', 'corner shop']),
        'civic': (4, ['european church', 'town hall'])},
    'eastern_europe': {
        'house': (12, ['russian house', 'wooden russian house', 'dacha', 'izba']),
        'apartment': (14, ['soviet apartment', 'khrushchevka', 'panel building', 'soviet building']),
        'civic': (4, ['orthodox church']),
        'warehouse': (3, ['soviet factory']),
        'shop': (2, ['soviet shop', 'kiosk'])},
    'mediterranean': {
        'house': (12, ['mediterranean house', 'greek house', 'spanish house', 'italian house']),
        'apartment': (5, ['italian building', 'spanish building']),
        'civic': (3, ['mediterranean church'])},
    'middle_east': {
        'house': (14, ['arabic house', 'middle east house', 'iraq house', 'syria house', 'mud brick house']),
        'apartment': (10, ['middle east building', 'arabic building', 'syria building']),
        'civic': (5, ['mosque']),
        'shop': (6, ['arabic shop', 'middle east shop', 'market building'])},
    'africa': {
        'house': (10, ['african house', 'african hut', 'mud house', 'rondavel']),
        'shop': (2, ['african shop']),
        'civic': (3, ['african mosque', 'african church'])},
    'south_asia': {
        'house': (6, ['indian house', 'pakistan house', 'afghan house']),
        'apartment': (4, ['indian building']),
        'civic': (2, ['hindu temple'])},
    'east_asia': {
        'house': (10, ['japanese house', 'chinese house', 'korean house']),
        'apartment': (8, ['hong kong building', 'chinese apartment', 'japanese apartment']),
        'shop': (5, ['japanese shop', 'chinese shop']),
        'civic': (4, ['japanese temple', 'chinese temple', 'pagoda']),
        'skyscraper': (3, ['asian skyscraper'])},
    'latin_america': {
        'house': (12, ['latin american house', 'mexican house', 'favela house', 'brazilian house', 'colonial house']),
        'apartment': (5, ['latin american building', 'brazil building']),
        'civic': (3, ['colonial church'])},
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
    (r'mexic|brazil|favela|latin|argentin|peru|colomb|cuba|colonial', 'latin_america'),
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
                  r'\bmud\b|dutch', re.I)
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


def main():
    os.makedirs(OUT, exist_ok=True)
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
