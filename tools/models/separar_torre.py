"""Splits the turret off a tank model so the game can turn it: the glb gets two meshes, "hull" and "turret".

The cut is a line drawn on the tank's side picture under the turret's lower edge (CUT: points along the hull's
long axis, metres, and height above the ground). Every face whose centre is above the line turns, gun included;
everything under it is the hull. Behind the turret the line goes up out of reach, so the hull's rear (racks, rear
antenna) stays. The turret's turning axis is the middle of its walls just above the line, the gun left out.

Usage: blender -b --factory-startup -P separar_torre.py -- <in.glb> <out.glb> [<check picture.png>]
"""
import bpy, bmesh, sys, os, math
from mathutils import Vector, Matrix

# (along the long axis in m, height in m), from the side pictures; the gun end is the +along end except on the
# Abrams (its gun points to -along)
CUT = {
    'mbt_leopard2': [(-6, 9), (-4.40, 9), (-4.39, 1.95), (-4.28, 1.93), (-1.73, 1.82), (0.0, 1.70), (1.44, 1.78), (6, 1.78)],
    'mbt_m1abrams': [(-6, 1.70), (-1.37, 1.70), (-0.65, 1.66), (1.95, 1.61), (2.60, 1.70), (2.92, 1.85), (4.09, 1.87),
                     (4.10, 9), (6, 9)],
    'mbt_t72': [(-6, 9), (-3.36, 9), (-3.35, 1.51), (6, 1.51)],
    'mbt_t90': [(-6, 9), (-3.23, 9), (-3.22, 1.42), (0.32, 1.42), (0.45, 1.47), (6, 1.47)],
    'mbt_challenger2': [(-6, 1.72), (3.0, 1.72), (3.1, 1.95), (4.0, 1.95), (4.01, 9), (6, 9)],
    'mbt_leclerc': [(-6, 9), (-3.6, 9), (-3.59, 1.66), (-0.2, 1.66), (0.0, 1.55), (6, 1.55)],
    'mbt_merkava': [(-6, 1.95), (-1.6, 1.95), (-1.0, 1.84), (6, 1.84)],
    'mbt_type99': [(-6, 1.63), (3.25, 1.63), (3.26, 9), (6, 9)],
}

# half width of the turret across the hull where the hull's own side armour rises above the line
ACROSS = {'mbt_leopard2': 1.9, 'mbt_t90': 1.35}

# the gun: (trunnion along, trunnion height, half width, half height, muzzle direction along). Turret faces past
# the trunnion towards the muzzle inside that box become "gun", a child of "turret" that pitches about the trunnion.
GUN = {
    'mbt_leopard2': (0.93, 2.08, 0.45, 0.42, 1),
    'mbt_m1abrams': (-1.30, 2.11, 0.45, 0.42, -1),
    'mbt_t72': (0.19, 1.69, 0.40, 0.38, 1),
    'mbt_t90': (0.19, 1.64, 0.40, 0.38, 1),
    'mbt_challenger2': (-1.30, 2.01, 0.45, 0.30, -1),
    'mbt_leclerc': (1.25, 1.87, 0.40, 0.30, 1),
    'mbt_merkava': (-1.30, 2.18, 0.30, 0.22, -1),
    'mbt_type99': (-0.45, 1.98, 0.40, 0.30, -1),
}

# how far the turret reaches towards the muzzle (m along); past it only the gun turns, the hull's front deck stays
FRONT = {'mbt_t72': 1.9, 'mbt_t90': 1.9, 'mbt_leclerc': 1.5}

A = sys.argv[sys.argv.index('--') + 1:]
SRC, DST = A[0], A[1]
PIC = A[2] if len(A) > 2 else None
MID = os.path.splitext(os.path.basename(SRC))[0]
line = CUT[MID]

bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=SRC)
obs = [o for o in bpy.context.scene.objects if o.type == 'MESH']
for o in bpy.context.scene.objects:
    o.select_set(o.type == 'MESH')
bpy.context.view_layer.objects.active = obs[0]
if len(obs) > 1:
    bpy.ops.object.join()
ob = bpy.context.view_layer.objects.active
if ob.parent:
    mw = ob.matrix_world.copy()
    ob.parent = None
    ob.matrix_world = mw
bpy.ops.object.transform_apply(location=True, rotation=True, scale=True)

me = ob.data
xs = [v.co.x for v in me.vertices]
ys = [v.co.y for v in me.vertices]
along_y = (max(ys) - min(ys)) >= (max(xs) - min(xs))
cx, cy = (min(xs) + max(xs)) / 2, (min(ys) + max(ys)) / 2


def along(p):
    return (p.y - cy) if along_y else (p.x - cx)


def across(p):
    return (p.x - cx) if along_y else (p.y - cy)


def cut_at(a):
    for (a0, z0), (a1, z1) in zip(line, line[1:]):
        if a0 <= a <= a1:
            return z0 + (z1 - z0) * (a - a0) / max(a1 - a0, 1e-6)
    return line[0][1] if a < line[0][0] else line[-1][1]


# turning axis: turret walls in a 40 cm band above the line, off the centre line (the gun runs along the middle)
band = [v.co for v in me.vertices if cut_at(along(v.co)) < v.co.z < cut_at(along(v.co)) + 0.4 and abs(across(v.co)) > 0.6]
al = sorted(along(v) for v in band)
la = sorted(across(v) for v in band)
a_mid = (al[int(len(al) * 0.1)] + al[int(len(al) * 0.9)]) / 2
c_mid = (la[int(len(la) * 0.1)] + la[int(len(la) * 0.9)]) / 2
z_piv = cut_at(a_mid)
piv = Vector((cx + c_mid, cy + a_mid, z_piv)) if along_y else Vector((cx + a_mid, cy + c_mid, z_piv))

tur = ob.copy()
tur.data = ob.data.copy()
bpy.context.collection.objects.link(tur)
n_all = len(me.polygons)
n_tur = 0
for o, keep_turret in ((ob, False), (tur, True)):
    bm = bmesh.new()
    bm.from_mesh(o.data)
    gone = []
    for f in bm.faces:
        c = f.calc_center_median()
        up = c.z > cut_at(along(c)) and abs(across(c)) < ACROSS.get(MID, 99.0)
        g_al, g_z, g_w, g_h, g_dir = GUN[MID]
        in_gun = (along(c) - g_al) * g_dir > 0 and abs(across(c)) < g_w + 0.1 and abs(c.z - g_z) < g_h
        # flat deck just over the line, or a big flat floor plate low in the turret, is hull: it would show
        # through the deck as the turret turns
        low = c.z - cut_at(along(c))
        if up and not in_gun and (((f.normal.z > 0.95 or MID == 'mbt_t90') and abs(f.normal.z) > 0.95 and low < 0.06) or
                                  (f.normal.z > 0.95 and low < 0.25 and f.calc_area() > 0.25)):
            up = False
        if up and along(c) * g_dir > FRONT.get(MID, 99.0) and not in_gun:
            up = False
        if up != keep_turret:
            gone.append(f)
    if keep_turret:
        n_tur = len(bm.faces) - len(gone)
    bmesh.ops.delete(bm, geom=gone, context='FACES')
    bm.to_mesh(o.data)
    bm.free()
ob.name = 'hull'
tur.name = 'turret'

# the gun out of the turret, before the turret is moved to its axis
g_al, g_z, g_w, g_h, g_dir = GUN[MID]

# a model delivered with its turret traversed (Merkava): the barrel's far part says by how much; the turret is
# turned back so that the gun lies along the hull at rest
for _ in range(3):
    far = [f.center.copy() for f in tur.data.polygons
           if (along(f.center) - g_al) * g_dir > 2.0 and abs(f.center.z - g_z) < g_h]
    if not far:
        break
    m = sum(far, Vector()) / len(far) - piv
    have = math.atan2(m.y, m.x)
    want = math.atan2(g_dir, 0.0) if along_y else math.atan2(0.0, g_dir)
    turn = (want - have + math.pi) % (2 * math.pi) - math.pi
    if abs(turn) < math.radians(0.5):
        break
    tur.data.transform(Matrix.Translation(piv) @ Matrix.Rotation(turn, 4, 'Z') @ Matrix.Translation(-piv))
    print('TURRET %s turned back %.1f degrees' % (MID, math.degrees(turn)), flush=True)
gun = tur.copy()
gun.data = tur.data.copy()
bpy.context.collection.objects.link(gun)
n_gun = 0
for o, keep_gun in ((tur, False), (gun, True)):
    bm = bmesh.new()
    bm.from_mesh(o.data)
    gone = []
    for f in bm.faces:
        c = f.calc_center_median()
        is_gun = (along(c) - g_al) * g_dir > 0 and abs(across(c) - c_mid) < g_w and abs(c.z - g_z) < g_h
        if is_gun != keep_gun:
            gone.append(f)
    if keep_gun:
        n_gun = len(bm.faces) - len(gone)
    bmesh.ops.delete(bm, geom=gone, context='FACES')
    bm.to_mesh(o.data)
    bm.free()
gun.name = 'gun'
trun = Vector((cx + c_mid, cy + g_al, g_z)) if along_y else Vector((cx + g_al, cy + c_mid, g_z))

tur.data.transform(Matrix.Translation(-piv))
tur.location = piv
tur.rotation_mode = 'XYZ'
gun.data.transform(Matrix.Translation(-trun))
gun.parent = tur
gun.location = trun - piv
gun.rotation_mode = 'XYZ'
print('TURRET %s axis %.2f %.2f %.2f faces %d/%d gun %d' % (MID, piv.x, piv.y, piv.z, n_tur, n_all, n_gun), flush=True)

if PIC:
    # the turret in red, turned 40 degrees: a wrong axis or a piece left behind shows at once
    red = bpy.data.materials.new('chk_red')
    red.diffuse_color = (0.9, 0.1, 0.1, 1)
    grey = bpy.data.materials.new('chk_grey')
    grey.diffuse_color = (0.6, 0.6, 0.6, 1)
    blue = bpy.data.materials.new('chk_blue')
    blue.diffuse_color = (0.1, 0.3, 0.95, 1)
    keep = {}
    for o, m in ((ob, grey), (tur, red), (gun, blue)):
        keep[o.name] = [s.material for s in o.material_slots]
        for s in o.material_slots:
            s.material = m
    sc = bpy.context.scene
    sc.render.engine = 'BLENDER_WORKBENCH'
    sc.display.shading.color_type = 'MATERIAL'
    sc.render.resolution_x, sc.render.resolution_y = 900, 600
    cam = bpy.data.objects.new('cam', bpy.data.cameras.new('cam'))
    sc.collection.objects.link(cam)
    sc.camera = cam
    L = max(max(xs) - min(xs), max(ys) - min(ys))
    side = Vector((cx + L * 1.6, cy, 1.5)) if along_y else Vector((cx, cy - L * 1.6, 1.5))
    for name, loc, turn, up in (('lado', Vector((cx + L * 1.2, cy - L * 0.9, L * 0.55)), 40, 10),
                                ('reto', Vector((cx + L * 1.2, cy - L * 0.9, L * 0.55)), 0, 0),
                                ('eleva', side, 0, 18),
                                ('abaixa', side, 0, -8),
                                ('cima', Vector((cx + 0.01, cy, L * 1.6)), 40, 0)):
        cam.location = loc
        d = Vector((cx, cy, 1.0)) - loc
        cam.rotation_euler = d.to_track_quat('-Z', 'Y').to_euler()
        tur.rotation_euler.z = math.radians(turn)
        if along_y:
            gun.rotation_euler.x = math.radians(up) * g_dir
        else:
            gun.rotation_euler.y = -math.radians(up) * g_dir
        sc.render.filepath = PIC.replace('.png', '_%s.png' % name)
        bpy.ops.render.render(write_still=True)
    tur.rotation_euler.z = 0.0
    gun.rotation_euler = (0.0, 0.0, 0.0)
    for o in (ob, tur, gun):
        for s, m in zip(o.material_slots, keep[o.name]):
            s.material = m

for o in bpy.context.scene.objects:
    o.select_set(o.name in ('hull', 'turret', 'gun'))
bpy.ops.export_scene.gltf(filepath=DST, use_selection=True, export_format='GLB', export_image_format='AUTO',
                          export_apply=True)
