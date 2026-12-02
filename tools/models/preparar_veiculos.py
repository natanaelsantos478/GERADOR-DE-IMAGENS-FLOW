"""Vehicles for the Godot battle from Sketchfab GLBs (CC-BY / CC0, credits in godot/assets/vehicles/LICENSE.md):
one file per vehicle in godot/assets/vehicles/sf/<id>.glb, real size, base on the ground, nose towards -Z,
triangles reduced to a game budget, textures at most 1024 px.

Sources: tools/models/model_sources.json, downloaded in the cloud by tools/models/fetch_models.py
(.github/workflows/models.yml).
Usage: blender -b --factory-startup -P preparar_veiculos.py -- <fetch dir> <godot/assets/vehicles/sf>
The longest horizontal extent of each model is scaled to SIZE[id] (length, or span for flying wings).
"""
import bpy, sys, os, json, math
import mathutils

A = sys.argv[sys.argv.index('--') + 1:]
SRC, OUT = os.path.abspath(A[0]), os.path.abspath(A[1])
os.makedirs(OUT, exist_ok=True)

# real longest horizontal size in metres (length; span when the span is larger)
SIZE = {
    'mbt_t72': 9.5, 'mbt_t90': 9.6, 'mbt_leopard2': 10.9, 'mbt_m1abrams': 9.8, 'mbt_challenger2': 11.5,
    'mbt_leclerc': 9.9, 'mbt_merkava': 9.0, 'mbt_strv103': 9.0, 'mbt_type99': 11.0,
    'ifv_bmp2': 6.7, 'ifv_bradley': 6.5, 'ifv_puma': 7.6, 'apc_btr80': 7.7, 'apc_boxer': 7.9, 'apc_fennek': 5.7,
    'spg_2s1': 7.3, 'spg_2s3': 7.8, 'spg_m109': 9.1, 'spg_pzh2000': 11.7, 'mlrs_m270': 6.9, 'mlrs_iskander': 13.1,
    'mlrs_tos1': 9.5, 'sam_pantsir': 10.0, 'sam_s300': 13.0, 'sam_tor': 7.5, 'sam_tunguska': 7.9, 'radar': 9.0,
    'truck': 7.0, 'missile': 5.1,
    'attack_heli_apache': 17.7, 'attack_heli_ka50': 16.0, 'attack_heli_mi24': 21.4, 'attack_heli_tiger': 15.8,
    'transport_heli_ch47': 30.1, 'transport_heli_ka27': 15.9, 'transport_heli_uh60': 19.8, 'transport_heli_v22': 25.8,
    'fighter_a10': 17.5, 'fighter_eurofighter': 15.96, 'fighter_f117': 20.1, 'fighter_f14': 19.1, 'fighter_f16': 15.06,
    'fighter_f18': 18.3, 'fighter_f22': 18.9, 'fighter_f35': 15.7, 'fighter_f4': 19.2, 'fighter_gripen': 14.1,
    'fighter_harrier': 14.1, 'fighter_j20': 20.3, 'fighter_jaguar': 16.8, 'fighter_mig21': 14.5,
    'fighter_mirage2000': 14.4, 'fighter_miragef1': 15.3, 'fighter_rafale': 15.3, 'fighter_su25': 15.5,
    'fighter_su33': 21.2, 'fighter_su34': 23.3, 'fighter_su35': 21.9, 'fighter_su37': 22.2, 'fighter_su57': 20.1, 'fighter_superetendard': 14.3,
    'fighter_viggen': 16.4, 'fighter_yak130': 11.5,
    'bomber_b1b': 44.5, 'bomber_b2': 52.4, 'bomber_b52': 56.4, 'bomber_tu160': 54.1, 'bomber_tu22': 42.5,
    'bomber_tu95': 50.1, 'drone_mq9': 20.1, 'drone_tb2': 12.0,
    'transport_a400m': 45.1, 'transport_an225': 88.4, 'transport_c130': 40.4, 'transport_c160': 40.0,
    'transport_c17': 53.0, 'transport_c212': 20.3, 'transport_il76': 50.5, 'transport_kc135': 41.5,
    'civil_737_800': 39.5, 'civil_747_400': 70.7, 'civil_787_8': 60.1, 'civil_a320': 37.6, 'civil_a340_600': 75.4,
    'civil_atr72': 27.2, 'civil_c172': 11.0, 'civil_citation': 15.9, 'civil_crj200': 26.8, 'civil_erj145': 29.9,
    'civil_tu134': 37.1, 'civil_tu154': 48.0,
    'destroyer_arleigh_burke': 155.0, 'destroyer_cg47': 173.0, 'frigate_perry': 138.0, 'carrier_nimitz': 333.0,
    'submarine_virginia': 115.0, 'cargo_ship': 300.0,
}


def budget(k):
    if k.startswith(('carrier', 'destroyer', 'frigate', 'cargo', 'submarine')):
        return 60000
    if k.startswith(('mbt', 'ifv', 'apc', 'spg', 'sam', 'mlrs')):
        return 50000
    return 35000


SOURCES = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'model_sources.json'), encoding='utf-8'))
ONLY = {x.strip() for x in os.environ.get('ONLY', '').split(',') if x.strip()}
meta_path = os.path.join(OUT, 'vehicles.json')
meta = json.load(open(meta_path)) if ONLY and os.path.exists(meta_path) else {}
for k in sorted(SOURCES['sketchfab']['vehicles']):
    if ONLY and k not in ONLY:
        continue
    path = os.path.join(SRC, 'sketchfab', k + '.glb')
    if k not in SIZE or not os.path.exists(path):
        print('MISSING', k)
        continue
    bpy.ops.wm.read_factory_settings(use_empty=True)
    try:
        bpy.ops.import_scene.gltf(filepath=path)
    except Exception as ex:
        print('FAIL import', k, ex)
        continue
    dg = bpy.context.evaluated_depsgraph_get()
    meshes = [o for o in bpy.data.objects if o.type == 'MESH']
    if not meshes:
        print('FAIL no mesh', k)
        continue
    # one mesh in world space (animations, rigs and empties dropped)
    parts = []
    for o in meshes:
        me = bpy.data.meshes.new_from_object(o.evaluated_get(dg))
        me.transform(o.matrix_world)
        c = bpy.data.objects.new(o.name + '_w', me)
        bpy.context.scene.collection.objects.link(c)
        parts.append(c)
    for o in list(bpy.data.objects):
        if o not in parts:
            bpy.data.objects.remove(o, do_unlink=True)
    bpy.ops.object.select_all(action='DESELECT')
    for c in parts:
        c.select_set(True)
    bpy.context.view_layer.objects.active = parts[0]
    if len(parts) > 1:
        bpy.ops.object.join()
    o = bpy.context.view_layer.objects.active
    o.name = k
    vs = [v.co for v in o.data.vertices]
    mn = mathutils.Vector([min(v[i] for v in vs) for i in range(3)])
    mx = mathutils.Vector([max(v[i] for v in vs) for i in range(3)])
    ext = mx - mn
    s = SIZE[k] / max(ext.x, ext.y)
    base = mathutils.Vector(((mn.x + mx.x) / 2, (mn.y + mx.y) / 2, mn.z))
    # the long axis along Y (Blender) = Z in Godot; the game turns it by a per-model yaw if the nose is backwards
    rot = mathutils.Matrix.Rotation(math.radians(90), 4, 'Z') if ext.x > ext.y and not k.startswith(('bomber_b2',)) else mathutils.Matrix.Identity(4)
    for v in o.data.vertices:
        v.co = rot @ ((v.co - base) * s)
    tris = sum(len(p.vertices) - 2 for p in o.data.polygons)
    b = budget(k)
    if tris > b:
        m = o.modifiers.new('dec', 'DECIMATE')
        m.ratio = b / tris
        me = bpy.data.meshes.new_from_object(o.evaluated_get(bpy.context.evaluated_depsgraph_get()))
        o.modifiers.clear()
        o.data = me
    for img in bpy.data.images:
        if img.size[0] > 1024 or img.size[1] > 1024:
            img.scale(min(img.size[0], 1024), min(img.size[1], 1024))
    after = sum(len(p.vertices) - 2 for p in o.data.polygons)
    bpy.ops.object.select_all(action='DESELECT')
    o.select_set(True)
    bpy.ops.export_scene.gltf(filepath=os.path.join(OUT, k + '.glb'), use_selection=True, export_format='GLB',
                              export_image_format='JPEG', export_jpeg_quality=85, export_apply=True)
    meta[k] = {'size_m': SIZE[k], 'tris': after, 'source_tris': tris}
    print('VEHICLE', k, tris, '->', after, 'tris')
with open(os.path.join(OUT, 'vehicles.json'), 'w') as fh:
    json.dump(meta, fh, indent=1)
print('DONE', len(meta))
