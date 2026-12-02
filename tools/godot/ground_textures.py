"""Ground textures for Terrain3D (ambientCG, CC0, 1K): godot/assets/ground/<stem>_alb_ht.png (albedo x AO, height in
alpha) and <stem>_nrm_rgh.png (OpenGL normal, roughness in alpha). The order of GroundMaterials.LIST in Godot is
the material id written by the pack builder; this list only says where each picture comes from.

  python tools/godot/ground_textures.py <godot dir> <download cache dir>
Existing pictures are kept (pass --force to rebuild them).
"""
import io, os, sys, urllib.request, zipfile
import numpy as np
from PIL import Image

SOURCES = {
    # temperate set
    'grass': 'Grass004', 'grass_dirt': 'Ground037', 'forest_floor': 'Ground048', 'dirt': 'Ground015',
    'rock': 'Rock030', 'gravel': 'Gravel022', 'sand': 'Ground054', 'asphalt': 'Asphalt026C',
    # other climates
    'snow': 'Snow006', 'ice': 'Snow014', 'dune_sand': 'Ground080', 'cracked_earth': 'Ground031',
    'dry_grass': 'Ground102', 'red_soil': 'Ground026', 'tundra': 'Ground068', 'leaf_litter': 'Ground077',
    'mud': 'Ground036', 'scree': 'Ground110', 'rock_layered': 'Rock051', 'rock_dark': 'Rock035',
    'riverbed': 'Rocks022',
    # variants inside a family: the satellite colour picks one per area (fresh / wind-blown snow, pale / red sand...)
    'snow_wind': 'Snow010A', 'snow_smooth': 'Snow004', 'sand_pale': 'Ground093C', 'sand_ripple': 'Ground097',
    'grass_bright': 'Grass005', 'grass_dark': 'Grass002', 'rock_red': 'Rock061', 'rock_moss': 'Rock064',
    'dirt_ochre': 'Ground105',
}
N = 1024
IMPORT = """[remap]

importer="texture"
type="CompressedTexture2D"

[deps]

source_file="res://assets/ground/{name}"

[params]

compress/mode=2
compress/high_quality=true
compress/lossy_quality=0.7
compress/hdr_compression=1
compress/normal_map=2
compress/channel_pack=0
mipmaps/generate=true
mipmaps/limit=-1
roughness/mode=0
process/fix_alpha_border=true
process/premult_alpha=false
process/normal_map_invert_y=false
process/hdr_as_srgb=false
process/size_limit=0
detect_3d/compress_to=0
"""


def fetch(asset, cache):
    d = os.path.join(cache, asset)
    if not os.path.isdir(d):
        url = f'https://ambientcg.com/get?file={asset}_1K-JPG.zip'
        req = urllib.request.Request(url, headers={'User-Agent': 'meridiano-tools'})
        z = zipfile.ZipFile(io.BytesIO(urllib.request.urlopen(req, timeout=180).read()))
        os.makedirs(d)
        for n in z.namelist():
            if n.endswith('.jpg'):
                open(os.path.join(d, os.path.basename(n)), 'wb').write(z.read(n))

    def load(kind, mode):
        f = [x for x in os.listdir(d) if x.endswith(f'_{kind}.jpg')]
        if not f:
            return None
        return np.asarray(Image.open(os.path.join(d, f[0])).convert(mode).resize((N, N), Image.LANCZOS), np.float32)
    return load


def pack(stem, asset, cache, out):
    load = fetch(asset, cache)
    c = load('Color', 'RGB')
    ao = load('AmbientOcclusion', 'L')
    ht = load('Displacement', 'L')
    nm = load('NormalGL', 'RGB')
    r = load('Roughness', 'L')
    ao = np.full((N, N), 255.0, np.float32) if ao is None else ao
    ht = np.full((N, N), 128.0, np.float32) if ht is None else ht
    r = np.full((N, N), 200.0, np.float32) if r is None else r
    # spread the height to the full range: Terrain3D blends materials by it
    ht = (ht - ht.min()) / max(float(np.ptp(ht)), 1.0) * 253 + 2
    alb = np.dstack([c * (0.6 + 0.4 * ao[..., None] / 255), ht])
    nrm = np.dstack([nm, r])
    for kind, arr in (('alb_ht', alb), ('nrm_rgh', nrm)):
        fn = f'{stem}_{kind}.png'
        Image.fromarray(arr.clip(0, 255).astype(np.uint8), 'RGBA').save(os.path.join(out, fn), optimize=True)
        if not os.path.exists(os.path.join(out, fn + '.import')):
            open(os.path.join(out, fn + '.import'), 'w').write(IMPORT.format(name=fn))
    print('GROUND', stem, asset)


if __name__ == '__main__':
    godot, cache = sys.argv[1], sys.argv[2]
    force = '--force' in sys.argv
    out = os.path.join(godot, 'assets', 'ground')
    os.makedirs(cache, exist_ok=True)
    for stem, asset in SOURCES.items():
        if force or not os.path.exists(os.path.join(out, f'{stem}_alb_ht.png')):
            pack(stem, asset, cache, out)
