"""Trees of the other biomes for the Godot battle: godot/assets/trees_world (trees_world.glb, trees_world.json,
impostors/). Loaded next to godot/assets/trees (European set, preparar_arvores.py).

Only models made by artists: Poly Haven (CC0) and Sketchfab (CC-BY, credits in godot/assets/trees_world/LICENSE.md),
listed in tools/models/model_sources.json and downloaded in the cloud by tools/models/fetch_models.py
(.github/workflows/models.yml). A file may hold several plants side by side: they are split by position and
decimated to a game budget.
Usage: blender -b --factory-startup -P preparar_arvores_mundo.py -- <fetch dir> <godot/assets/trees_world>
"""
import bpy, sys, math, json, os, glob
import mathutils

A = sys.argv[sys.argv.index('--') + 1:]
SRC, OUT = os.path.abspath(A[0]), os.path.abspath(A[1])
os.makedirs(os.path.join(OUT, 'impostors'), exist_ok=True)

# Poly Haven asset -> (name prefix, species group, height m, triangle budget, how many plants to keep)
PH = {
    'island_tree_01': ('t_island_a', 'tropical', 10.0, 16000, 1),
    'island_tree_02': ('t_island_b', 'tropical', 8.5, 16000, 1),
    'island_tree_03': ('t_island_c', 'tropical', 7.0, 16000, 1),
    'searsia_burchellii': ('d_searsia', 'dry_tree', 5.5, 12000, 1),
    'searsia_lucida': ('d_lucida', 'dry_shrub', 3.0, 6000, 1),
    'wild_rooibos_bush': ('d_rooibos', 'dry_shrub', 1.4, 3000, 2),
    'quiver_tree_01': ('s_quiver_a', 'succulent', 6.0, 8000, 1),
    'quiver_tree_02': ('s_quiver_b', 'succulent', 4.0, 6000, 1),
    'pachira_aquatica_01': ('u_tropic', 'under_tropical', 2.5, 4000, 2),
    'shrub_02': ('u_green', 'under', 1.6, 3000, 2),
    'jacaranda_tree': ('t_jacaranda', 'tropical', 12.0, 18000, 1),
    'tree_small_02': ('b_small', 'broadleaf', 8.0, 14000, 1),
    'fir_sapling_medium': ('u_fir', 'under_conifer', 3.0, 3000, 1),
    'pine_sapling_medium': ('u_pine', 'under_conifer', 2.5, 3000, 1),
    'fir_sapling': ('u_fir_small', 'under_conifer', 1.2, 2000, 1),
    'othonna_cerarioides': ('d_othonna', 'dry_shrub', 1.2, 3000, 1),
    'didelta_spinosa': ('d_didelta', 'dry_shrub', 0.9, 3000, 1),
    'fern_02': ('u_fern', 'under_tropical', 1.0, 2000, 1),
}

bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
meta = {}
export_objs = []


def finish(o, name, species, height):
    """Base at the origin, scaled to the real height, recorded for export."""
    vs = [v.co for v in o.data.vertices]
    mn = mathutils.Vector([min(v[i] for v in vs) for i in range(3)])
    mx = mathutils.Vector([max(v[i] for v in vs) for i in range(3)])
    s = height / (mx.z - mn.z)
    base = mathutils.Vector(((mn.x + mx.x) / 2, (mn.y + mx.y) / 2, mn.z))
    for v in o.data.vertices:
        v.co = (v.co - base) * s
    o.location = (0, 0, 0)
    o.name = name
    tris = sum(len(p.vertices) - 2 for p in o.data.polygons)
    meta[name] = {'species': species, 'height': height, 'width': round(max(mx.x - mn.x, mx.y - mn.y) * s, 2), 'tris': tris}
    export_objs.append(o)
    print('TREE', name, species, tris, 'tris', meta[name]['width'], 'm wide')


# ---------------------------------------------------------------------------------------------- Poly Haven
def evaluated_copy(o):
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(dg))
    me.transform(o.matrix_world)
    c = bpy.data.objects.new(o.name + '_c', me)
    bpy.context.scene.collection.objects.link(c)
    return c


def join(objs):
    bpy.ops.object.select_all(action='DESELECT')
    for c in objs:
        c.select_set(True)
    bpy.context.view_layer.objects.active = objs[0]
    if len(objs) > 1:
        bpy.ops.object.join()
    return bpy.context.view_layer.objects.active


def decimate(o, budget):
    tris = sum(len(p.vertices) - 2 for p in o.data.polygons)
    if tris <= budget:
        return
    m = o.modifiers.new('dec', 'DECIMATE')
    m.ratio = budget / tris
    m.use_collapse_triangulate = True
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(dg))
    o.modifiers.clear()
    old = o.data
    o.data = me
    bpy.data.meshes.remove(old)


def process(path, prefix, species, height, budget, keep):
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=path)
    new = [o for o in bpy.data.objects if o not in before]
    meshes = [evaluated_copy(o) for o in new if o.type == 'MESH']
    for o in new:
        bpy.data.objects.remove(o, do_unlink=True)
    # plants side by side: group parts whose x ranges overlap
    boxes = []
    for c in meshes:
        xs = [v.co.x for v in c.data.vertices]
        if xs:
            boxes.append([min(xs), max(xs), [c]])
    boxes.sort(key=lambda b: b[0])
    groups = []
    for b in boxes:
        if groups and b[0] < groups[-1][1] - 0.02:
            groups[-1][1] = max(groups[-1][1], b[1])
            groups[-1][2] += b[2]
        else:
            groups.append(b)
    # keep the biggest plants
    groups.sort(key=lambda g: -(g[1] - g[0]))
    for k, g in enumerate(groups):
        if k >= keep:
            for c in g[2]:
                bpy.data.objects.remove(c, do_unlink=True)
            continue
        o = join(g[2])
        decimate(o, budget)
        name = prefix if keep == 1 else f'{prefix}_{chr(97 + k)}'
        finish(o, name, species, height * (1.0 if k == 0 else 0.85))


TMP = os.path.join(OUT, '_parts')
os.makedirs(TMP, exist_ok=True)


def one_source(path, *args):
    """Each source in a fresh Blender session, its trees saved to small files: memory stays low."""
    bpy.ops.wm.read_factory_settings(use_empty=True)
    export_objs.clear()
    process(path, *args)
    for img in bpy.data.images:
        if max(img.size) > 1024:
            img.scale(max(img.size[0] // 2, 1), max(img.size[1] // 2, 1))
    for t in export_objs:
        bpy.ops.object.select_all(action='DESELECT')
        t.select_set(True)
        bpy.ops.export_scene.gltf(filepath=os.path.join(TMP, t.name + '.glb'), use_selection=True,
                                  export_format='GLB', export_image_format='AUTO', export_apply=True)


for asset, (prefix, species, height, budget, keep) in PH.items():
    files = glob.glob(os.path.join(SRC, 'polyhaven', asset, '*.gltf'))
    if not files:
        print('MISSING', asset)
        continue
    one_source(files[0], prefix, species, height, budget, keep)

SOURCES = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'model_sources.json'), encoding='utf-8'))
for k, e in SOURCES['sketchfab']['trees'].items():
    f = os.path.join(SRC, 'sketchfab', k + '.glb')
    if not os.path.exists(f):
        print('MISSING', k)
        continue
    one_source(f, 'sf_' + k[len('tree_'):], e['species'], e['height'], e['tris'], e['keep'])

# all the small trees in one scene for the combined file and the far-view pictures
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
export_objs.clear()
for name in meta:
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=os.path.join(TMP, name + '.glb'))
    new = [o for o in bpy.data.objects if o not in before and o.type == 'MESH']
    o = new[0]
    o.name = name
    o.parent = None
    o.location = (0, 0, 0)
    export_objs.append(o)

# ---------------------------------------------------------------------------------------- export + impostors
for i, t in enumerate(export_objs):
    t.location = (i * 40.0, 0, 0)
bpy.ops.object.select_all(action='DESELECT')
for t in export_objs:
    t.select_set(True)
bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, 'trees_world.glb'), use_selection=True, export_format='GLB',
                          export_image_format='AUTO', export_apply=True)
for t in export_objs:
    t.location = (0, 0, 0)

# impostors: orthographic side view (256 x 512) and crown from above (256 x 256), as preparar_arvores.py
# Cycles on the CPU: works on cloud machines without a GPU
scene.render.engine = 'CYCLES'
scene.cycles.device = 'CPU'
scene.cycles.samples = 24
scene.cycles.use_denoising = False
scene.render.film_transparent = True
scene.render.image_settings.file_format = 'PNG'
scene.render.image_settings.color_mode = 'RGBA'
w = bpy.data.worlds.new('w')
w.color = (0.55, 0.6, 0.65)
scene.world = w
cam = bpy.data.objects.new('cam', bpy.data.cameras.new('cam'))
scene.collection.objects.link(cam)
scene.camera = cam
cam.data.type = 'ORTHO'
cam.data.clip_end = 500
sun = bpy.data.objects.new('sun', bpy.data.lights.new('sun', 'SUN'))
sun.data.energy = 3.0
sun.rotation_euler = (math.radians(55), 0, math.radians(20))
scene.collection.objects.link(sun)
for t in export_objs:
    for o in export_objs:
        o.hide_render = o is not t
    m = meta[t.name]
    span = max(m['width'], m['height'] / 2.0) * 1.02
    scene.render.resolution_x, scene.render.resolution_y = 256, 512
    cam.rotation_euler = (math.radians(90), 0, 0)
    cam.data.ortho_scale = span * 2.0
    cam.location = (0, -200, span)
    m['imp_w'] = span
    m['imp_h'] = span * 2.0
    scene.render.filepath = os.path.join(OUT, 'impostors', t.name + '.png')
    bpy.ops.render.render(write_still=True)
    scene.render.resolution_x, scene.render.resolution_y = 256, 256
    cam.data.ortho_scale = span
    cam.location = (0, 0, m['height'] + 50)
    cam.rotation_euler = (0, 0, 0)
    scene.render.filepath = os.path.join(OUT, 'impostors', t.name + '_top.png')
    bpy.ops.render.render(write_still=True)
    m['top_y'] = round(min(0.62 * m['height'], m['height'] - 1.0) / m['imp_h'], 3)
import shutil
shutil.rmtree(TMP, ignore_errors=True)
with open(os.path.join(OUT, 'trees_world.json'), 'w') as f:
    json.dump(meta, f, indent=1)
print('DONE', len(export_objs))
