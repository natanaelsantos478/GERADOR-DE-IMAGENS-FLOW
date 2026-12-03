"""Packs the roof pictures cut by telhados_foto.py into the game's roof library: one Texture2DArray sheet (256 px
per roof, 16 per row, each picture stretched to the square; the game stretches it back onto the roof) and its index.

  python tools/godot/telhados_atlas.py <godot dir>/assets/buildings/telhados_foto <cut dir> [<cut dir>:rich ...]

A directory marked :rich holds the clean roofs of well-off places (telhados_foto.py --clean); the game gives them to
more of the buildings the richer the region is. At most 1024 roofs (the sheet is at most 16384 px tall).
Writes <dst>.png, <dst>.png.import (2D array, 16 x rows slices) and <dst>.json [{id, L, W, flat, rich, col}] in
layer order.
"""
import json, math, os, sys
import numpy as np
from PIL import Image

DST = sys.argv[1]
S, COLS = 256, 16
idx, path, rich = {}, {}, {}
for arg in sys.argv[2:]:
    d, _, mark = arg.rpartition(':') if arg.endswith(':rich') else (arg, '', '')
    for i, e in json.load(open(os.path.join(d, 'index.json'))).items():
        idx[i], path[i], rich[i] = e, os.path.join(d, i + '.jpg'), mark == 'rich'
ids = list(idx)[:1024]
rows = math.ceil(len(ids) / COLS)
sheet = Image.new('RGB', (COLS * S, rows * S), (128, 128, 128))
out = []
for n, i in enumerate(ids):
    im = Image.open(path[i]).convert('RGB')
    col = (np.asarray(im, np.float32) / 255).reshape(-1, 3).mean(0)
    sheet.paste(im.resize((S, S), Image.LANCZOS), ((n % COLS) * S, (n // COLS) * S))
    e = idx[i]
    out.append({'id': i, 'L': e['L'], 'W': e['W'], 'flat': e['shape'] == 'flat', 'rich': rich[i], 'col': [round(float(c), 3) for c in col]})
# the last row filled with copies, so every slice holds a roof (only the listed ones are ever picked)
for n in range(len(ids), rows * COLS):
    sheet.paste(Image.open(path[ids[n % len(ids)]]).convert('RGB').resize((S, S)),
                ((n % COLS) * S, (n // COLS) * S))
sheet.save(DST + '.png', optimize=True)
json.dump(out, open(DST + '.json', 'w'), separators=(',', ':'))
open(DST + '.png.import', 'w').write('[remap]\n\nimporter="2d_array_texture"\ntype="CompressedTexture2DArray"\n\n[params]\n\n'
    'compress/mode=2\ncompress/high_quality=false\ncompress/lossy_quality=0.7\ncompress/hdr_compression=1\n'
    'compress/channel_pack=0\nmipmaps/generate=true\nmipmaps/limit=-1\n'
    f'slices/horizontal={COLS}\nslices/vertical={rows}\n')
print('ATLAS', len(ids), 'roofs', sum(rich[i] for i in ids), 'rich', sheet.size)
