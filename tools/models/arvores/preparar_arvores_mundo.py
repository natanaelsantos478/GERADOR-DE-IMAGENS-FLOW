"""Trees of the other biomes for the Godot battle: godot/assets/trees_world (trees_world.glb, trees_world.json,
impostors/). Loaded next to godot/assets/trees (European set, preparar_arvores.py).

Palms are generated here (no free palm model of game quality exists): trunk with leaf-base texture, fronds as
folded strips with a generated leaflet texture. The rest comes from Poly Haven (CC0, no login):
  python: see `PH` below for the asset names; download the 1k glTF of each into <src>/<name>/.
Each Poly Haven file may hold several plants side by side: they are split by position and decimated to a game budget.
Usage: blender -b --factory-startup -P preparar_arvores_mundo.py -- <src dir with the Poly Haven folders> <godot/assets/trees_world>
"""
import bpy, bmesh, sys, math, json, os, random, glob
import mathutils
import numpy as np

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
    'fir_tree_01': ('c_fir', 'conifer', 26.0, 20000, 1),
    'pine_tree_01': ('c_pine', 'conifer', 22.0, 20000, 1),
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


# ---------------------------------------------------------------------------------------------------- palms
def image(name, arr):
    h, w = arr.shape[:2]
    img = bpy.data.images.new(name, w, h, alpha=True)
    img.pixels.foreach_set(np.ascontiguousarray(arr[::-1], np.float32).ravel())
    img.pack()
    return img


def frond_image(name, base, tip, seed):
    """Pinnate frond, u along the frond (0 = base), v across (rachis at 0.5): leaflets in a V, tapering."""
    rng = np.random.default_rng(seed)
    W, H = 512, 256
    u = np.linspace(0, 1, W)[None, :]
    v = np.linspace(0, 1, H)[:, None]
    a = np.abs(v - 0.5) * 2
    env = 0.98 * np.sin(np.pi * np.clip((u - 0.06) / 0.94, 0, 1)) ** 0.55
    stripe = np.mod(u * 70 - a * 9 + rng.random() * 0.3, 1.0)
    leaf = (stripe < 0.42 + 0.1 * a) & (a < env) & (u > 0.07)
    # a few leaflets missing or torn
    torn = np.mod(np.floor(u * 70 - a * 9), 7) == rng.integers(0, 7)
    leaf &= ~(torn & (a > 0.5 * env))
    rachis = a < (0.035 * (1 - u) + 0.01)
    col = np.array(base)[None, None] * (1 - u[..., None]) + np.array(tip)[None, None] * u[..., None]
    shade = 0.82 + 0.25 * stripe[..., None] - 0.1 * a[..., None]
    rgb = np.where(rachis[..., None], np.array(base) * 0.85 + 0.08, col * shade)
    alpha = (leaf | rachis).astype(np.float32)
    return image(name, np.dstack([np.clip(rgb, 0, 1), alpha]))


def bark_image(name, kind):
    W, H = 256, 512
    u = np.linspace(0, 1, W)[None, :]
    v = np.linspace(0, 1, H)[:, None]
    if kind == 'date':      # diamond leaf-base pattern
        d = np.abs(np.mod(v * 40 + u * 6, 1.0) - 0.5) + np.abs(np.mod(v * 40 - u * 6, 1.0) - 0.5)
        k = 0.55 + 0.45 * np.clip(d * 1.6, 0, 1)
        rgb = np.dstack([0.42 * k, 0.34 * k, 0.24 * k])
    else:                   # coconut: smooth grey with rings
        ring = 0.85 + 0.15 * np.cos(v * 2 * np.pi * 60) ** 8
        k = np.broadcast_to(ring, (H, W))
        rgb = np.dstack([0.52 * k, 0.49 * k, 0.44 * k])
    return image(name, np.dstack([rgb, np.ones((H, W))]))


def material(name, img, alpha):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    bsdf = nt.nodes['Principled BSDF']
    tex = nt.nodes.new('ShaderNodeTexImage')
    tex.image = img
    nt.links.new(tex.outputs['Color'], bsdf.inputs['Base Color'])
    if alpha:
        nt.links.new(tex.outputs['Alpha'], bsdf.inputs['Alpha'])
    bsdf.inputs['Roughness'].default_value = 0.8
    return m


def palm(name, kind, height, seed):
    rng = random.Random(seed)
    bm = bmesh.new()
    uvl = bm.loops.layers.uv.new()
    # trunk: lean and curve, tapering
    lean = mathutils.Vector((rng.uniform(-1, 1), rng.uniform(-1, 1), 0)).normalized()
    bend = (0.04 if kind == 'date' else 0.16) * height
    r0, r1 = (0.32, 0.26) if kind == 'date' else (0.2, 0.15)
    rings, sides = 14, 10
    trunk_h = height - (1.2 if kind == 'date' else 1.5)
    rows = []
    for i in range(rings + 1):
        t = i / rings
        c = lean * bend * t * t + mathutils.Vector((0, 0, trunk_h * t))
        r = r0 + (r1 - r0) * t + (0.1 if (kind == 'coco' and i == 0) else 0)
        rows.append([bm.verts.new(c + mathutils.Vector((math.cos(a) * r, math.sin(a) * r, 0)))
                     for a in [2 * math.pi * k / sides for k in range(sides)]])
    for i in range(rings):
        for k in range(sides):
            f = bm.faces.new([rows[i][k], rows[i][(k + 1) % sides], rows[i + 1][(k + 1) % sides], rows[i + 1][k]])
            f.material_index = 0
            for lp, (uu, vv) in zip(f.loops, [(k / sides, i / rings), ((k + 1) / sides, i / rings),
                                              ((k + 1) / sides, (i + 1) / rings), (k / sides, (i + 1) / rings)]):
                lp[uvl].uv = (uu, vv * height / 3)
    top = lean * bend + mathutils.Vector((0, 0, trunk_h))
    # crown: fronds from upright (young) to drooping (old); date palms keep a skirt of dead fronds
    n = 30 if kind == 'date' else 22
    length = 4.2 if kind == 'date' else 5.2
    fronds = [(rng.uniform(0, 2 * math.pi), math.radians(rng.uniform(-35, 70)), 1) for _ in range(n)]
    if kind == 'date':
        fronds += [(rng.uniform(0, 2 * math.pi), math.radians(rng.uniform(-80, -55)), 2) for _ in range(9)]
    for az, el, mat in fronds:
        L = length * rng.uniform(0.8, 1.1) * (0.8 if mat == 2 else 1.0)
        d = mathutils.Vector((math.cos(az), math.sin(az), 0))
        side = mathutils.Vector((0, 0, 1)).cross(d).normalized()
        droop = (0.35 if kind == 'date' else 0.55) * (1 - max(el, 0) / 1.3)
        W = 1.0 if kind == 'date' else 1.3
        prev = None
        seg = 10
        for s in range(seg + 1):
            t = s / seg
            p = top + (d * math.cos(el) * t + mathutils.Vector((0, 0, math.sin(el) * t - droop * t * t))) * L
            up = mathutils.Vector((0, 0, 1))
            row = [bm.verts.new(p + side * W / 2 + up * 0.18 * W), bm.verts.new(p), bm.verts.new(p - side * W / 2 + up * 0.18 * W)]
            if prev:
                for k, (va, vb) in enumerate([(0, 1), (1, 2)]):
                    f = bm.faces.new([prev[va], prev[vb], row[vb], row[va]])
                    f.material_index = mat
                    vs_ = [va / 2, vb / 2]
                    for lp, (uu, vv) in zip(f.loops, [((s - 1) / seg, vs_[0]), ((s - 1) / seg, vs_[1]), (t, vs_[1]), (t, vs_[0])]):
                        lp[uvl].uv = (uu, vv)
            prev = row
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    o = bpy.data.objects.new(name, me)
    scene.collection.objects.link(o)
    green = ((0.28, 0.36, 0.22), (0.42, 0.50, 0.30)) if kind == 'date' else ((0.25, 0.40, 0.12), (0.45, 0.58, 0.22))
    me.materials.append(material(name + '_bark', bark_image(name + '_bark', kind), False))
    me.materials.append(material(name + '_frond', frond_image(name + '_frond', green[0], green[1], seed), True))
    if kind == 'date':
        me.materials.append(material(name + '_dry', frond_image(name + '_dry', (0.45, 0.36, 0.22), (0.58, 0.48, 0.32), seed + 1), True))
    finish(o, name, 'palm' if kind == 'date' else 'palm_coco', height)


palm('p_date', 'date', 14.0, 3)
palm('p_date_b', 'date', 11.0, 5)
palm('p_date_young', 'date', 6.5, 8)
palm('p_coco', 'coco', 17.0, 13)
palm('p_coco_b', 'coco', 13.0, 21)



# ---------------------------------------------------------------------------------------------- Poly Haven
def evaluated_copy(o):
    dg = bpy.context.evaluated_depsgraph_get()
    me = bpy.data.meshes.new_from_object(o.evaluated_get(dg))
    me.transform(o.matrix_world)
    c = bpy.data.objects.new(o.name + '_c', me)
    scene.collection.objects.link(c)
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


for asset, (prefix, species, height, budget, keep) in PH.items():
    files = glob.glob(os.path.join(SRC, asset, '*.gltf'))
    if not files:
        print('MISSING', asset)
        continue
    before = set(bpy.data.objects)
    bpy.ops.import_scene.gltf(filepath=files[0])
    new = [o for o in bpy.data.objects if o not in before]
    meshes = [evaluated_copy(o) for o in new if o.type == 'MESH']
    for o in new:
        bpy.data.objects.remove(o, do_unlink=True)
    # plants side by side: group parts whose x ranges overlap
    boxes = []
    for c in meshes:
        xs = [v.co.x for v in c.data.vertices]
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

for img in bpy.data.images:
    if max(img.size) > 1024:
        img.scale(img.size[0] // 2, img.size[1] // 2)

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
scene.render.engine = 'BLENDER_EEVEE'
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
with open(os.path.join(OUT, 'trees_world.json'), 'w') as f:
    json.dump(meta, f, indent=1)
print('DONE', len(export_objs))
