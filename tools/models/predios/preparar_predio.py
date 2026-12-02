"""Prepares one downloaded building model for the game (Blender, one fresh session per model):

  blender -b --factory-startup -P tools/models/predios/preparar_predio.py -- <src .glb|.path> <out dir> <id> <kind>

- one mesh, transforms applied, non-mesh objects dropped;
- ground plates and terrain bases removed (flat loose parts as wide as the model);
- turned so the longest side of the footprint runs along X (minimum-area rectangle of the convex hull);
- origin at the centre of the base, scale in metres (kept if plausible for the kind, else set to its typical height);
- triangles reduced to the kind's budget, textures to 512 px;
- facade modules cut from both long sides (modulos.py), in the same .glb beside the whole model ("whole");
- writes <out>/<id>.glb and <out>/<id>.json: footprint w x d, height h, fill (share of the w x d rectangle covered
  from above), floors, roof (flat / pitched), tris, size (small / medium / large), mod (module measures).
"""
import bpy, bmesh, json, math, os, sys
from mathutils import Matrix, Vector, geometry
from mathutils.bvhtree import BVHTree

argv = sys.argv[sys.argv.index('--') + 1:]
SRC, OUT, MID, KIND = argv[:4]
TYPICAL_H = {'house': 7.5, 'townhouse': 12.0, 'apartment': 24.0, 'office': 35.0, 'skyscraper': 150.0, 'shop': 6.0,
             'warehouse': 9.0, 'civic': 18.0, 'regional': 7.0}
BUDGET = {'house': 6000, 'townhouse': 8000, 'apartment': 12000, 'office': 12000, 'skyscraper': 15000, 'shop': 6000,
          'warehouse': 6000, 'civic': 12000, 'regional': 6000}


def fail(msg):
    print('SKIP', MID, msg, flush=True)
    sys.exit(0)


bpy.ops.wm.read_factory_settings(use_empty=True)
path = open(SRC).read().strip() if SRC.endswith('.path') else SRC
try:
    bpy.ops.import_scene.gltf(filepath=path)
except Exception as ex:
    fail(f'import {ex}')

meshes = [o for o in bpy.context.scene.objects if o.type == 'MESH']
if not meshes:
    fail('no mesh')
bpy.ops.object.select_all(action='DESELECT')
for o in meshes:
    o.select_set(True)
bpy.context.view_layer.objects.active = meshes[0]
bpy.ops.object.parent_clear(type='CLEAR_KEEP_TRANSFORM')
for o in list(bpy.context.scene.objects):
    if o.type != 'MESH':
        bpy.data.objects.remove(o, do_unlink=True)
bpy.ops.object.select_all(action='SELECT')
bpy.context.view_layer.objects.active = meshes[0]
bpy.ops.object.make_single_user(object=True, obdata=True)
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)
if len(meshes) > 1:
    bpy.ops.object.join()
ob = bpy.context.view_layer.objects.active

# ground plates / terrain: loose parts that are flat (under 3 % of the height) and cover most of the footprint
bm = bmesh.new()
bm.from_mesh(ob.data)
bm.verts.ensure_lookup_table()
allz = [v.co.z for v in bm.verts]
H0 = max(allz) - min(allz)
xs = [v.co.x for v in bm.verts]
ys = [v.co.y for v in bm.verts]
A0 = (max(xs) - min(xs)) * (max(ys) - min(ys))
seen = set()
drop = []
for v in bm.verts:
    if v.index in seen:
        continue
    part, stack = [], [v]
    seen.add(v.index)
    while stack:
        a = stack.pop()
        part.append(a)
        for e in a.link_edges:
            b = e.other_vert(a)
            if b.index not in seen:
                seen.add(b.index)
                stack.append(b)
    pz = [p.co.z for p in part]
    px = [p.co.x for p in part]
    py = [p.co.y for p in part]
    if max(pz) - min(pz) < 0.03 * H0 and (max(px) - min(px)) * (max(py) - min(py)) > 0.6 * A0 and min(pz) <= min(allz) + 0.05 * H0:
        drop.extend(part)
if drop and len(drop) < len(bm.verts) * 0.9:
    bmesh.ops.delete(bm, geom=list(set(drop)), context='VERTS')
bm.to_mesh(ob.data)
bm.free()
if len(ob.data.vertices) < 8:
    fail('empty after ground removal')

# longest footprint side along X: minimum-area rectangle over the convex hull edges
pts = [Vector((v.co.x, v.co.y)) for v in ob.data.vertices]
hull = [pts[i] for i in geometry.convex_hull_2d(pts)]
best, ang, wide = float('inf'), 0.0, True
for i in range(len(hull)):
    d = hull[(i + 1) % len(hull)] - hull[i]
    if d.length < 1e-6:
        continue
    a = math.atan2(d.y, d.x)
    c, s = math.cos(-a), math.sin(-a)
    rx = [p.x * c - p.y * s for p in hull]
    ry = [p.x * s + p.y * c for p in hull]
    area = (max(rx) - min(rx)) * (max(ry) - min(ry))
    if area < best:
        best, ang = area, a
        wide = (max(rx) - min(rx)) >= (max(ry) - min(ry))
rot = -ang + (0.0 if wide else math.pi / 2)
ob.data.transform(Matrix.Rotation(rot, 4, 'Z'))

# origin at the centre of the base, metres
co = [v.co for v in ob.data.vertices]
mn = Vector((min(c.x for c in co), min(c.y for c in co), min(c.z for c in co)))
mx = Vector((max(c.x for c in co), max(c.y for c in co), max(c.z for c in co)))
ob.data.transform(Matrix.Translation(Vector((-(mn.x + mx.x) / 2, -(mn.y + mx.y) / 2, -mn.z))))
size = mx - mn
th = TYPICAL_H[KIND]
k = 1.0 if th * 0.35 <= size.z <= th * 3.0 else th / max(size.z, 1e-6)
if k != 1.0:
    ob.data.transform(Matrix.Scale(k, 4))
    size *= k
if size.x < 2.0 or size.z < 2.0 or size.x / max(size.z, 0.01) > 30:
    fail(f'odd size {size}')

# footprint fill: share of the bounding rectangle the building covers seen from above (rays on a 32 x 32 grid).
# The game puts a whole model only on a rectangular footprint and only a model that fills its rectangle, so the
# walls fall on the real outline (an L-shaped model would leave a corner of the footprint empty).
tree = BVHTree.FromPolygons([v.co.copy() for v in ob.data.vertices], [list(p.vertices) for p in ob.data.polygons])
hit = 0
N = 32
for i in range(N):
    for j in range(N):
        x = (i + 0.5) / N * size.x - size.x / 2
        y = (j + 0.5) / N * size.y - size.y / 2
        loc, nrm, idx, dist = tree.ray_cast(Vector((x, y, size.z + 1.0)), Vector((0, 0, -1)))
        if loc is not None and loc.z > 0.3:
            hit += 1
fill = hit / (N * N)

# triangle budget
tris = sum(len(p.vertices) - 2 for p in ob.data.polygons)
if tris > BUDGET[KIND]:
    m = ob.modifiers.new('dec', 'DECIMATE')
    m.ratio = BUDGET[KIND] / tris
    bpy.ops.object.modifier_apply(modifier=m.name)
    tris = sum(len(p.vertices) - 2 for p in ob.data.polygons)

# textures at most 512 px
for img in bpy.data.images:
    if img.size[0] > 512 or img.size[1] > 512:
        f = 512 / max(img.size)
        img.scale(max(1, int(img.size[0] * f)), max(1, int(img.size[1] * f)))

# roof: flat when most of the upward-facing area sits near the top
up_top = up_all = 0.0
for p in ob.data.polygons:
    if p.normal.z > 0.7:
        up_all += p.area
        if p.center.z > size.z * 0.85:
            up_top += p.area
roof = 'flat' if up_all > 0 and up_top / up_all > 0.5 else 'pitched'

# facade modules (modulos.py): the same file carries the whole model ("whole") and its pieces ("A_g", "A_m", ...)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import modulos
ob.name = 'whole'
try:
    mods, mod_meta = modulos.extract(ob, size, roof)
except Exception as ex:
    print('MODULES FAIL', MID, repr(ex), flush=True)
    mods, mod_meta = [], {}

os.makedirs(OUT, exist_ok=True)
bpy.ops.object.select_all(action='SELECT')
glb = os.path.join(OUT, MID + '.glb')
try:
    bpy.ops.export_scene.gltf(filepath=glb, export_format='GLB', use_selection=True, export_apply=True,
                              export_image_format='JPEG', export_image_quality=80, export_yup=True)
except TypeError:
    bpy.ops.export_scene.gltf(filepath=glb, export_format='GLB', use_selection=True, export_apply=True,
                              export_image_format='JPEG', export_yup=True)
meta = {'kind': KIND, 'w': round(size.x, 2), 'd': round(size.y, 2), 'h': round(size.z, 2),
        'fill': round(fill, 3), 'floors': max(1, round(size.z / 3.2)), 'roof': roof, 'tris': tris, 'rescaled': k != 1.0,
        # house size by footprint: small (< 90 m²), medium (< 220 m²), large
        'size': 'small' if size.x * size.y < 90 else ('medium' if size.x * size.y < 220 else 'large'),
        'mod': mod_meta}
json.dump(meta, open(os.path.join(OUT, MID + '.json'), 'w'))
print('BUILDING', MID, json.dumps(meta), flush=True)
