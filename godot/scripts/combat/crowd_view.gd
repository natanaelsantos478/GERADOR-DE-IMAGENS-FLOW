class_name CrowdView
extends Node3D
## How a big war is drawn (the way large battle games do it): only the men nearest the camera are full animated
## figures; every other man is one copy of a still pose (standing, running, crouched, prone, dead) of his side's model,
## all copies of a pose drawn at once (MultiMesh). Far men also think and move in coarser steps (Soldier.far).

const NEAR_MAX := 220             # full figures at most
const NEAR_R := 170.0             # and only within this distance of the camera
const POSES := {"stand": "Idle", "run": "Jog_Fwd", "crouch": "Rifle_Aim_Crouch", "prone": "Prone_Aim", "dead": "Death01"}

var sim: CombatSim
var _mm := [{}, {}]               # side -> pose -> MultiMeshInstance3D
var _pick_t := 0.0
var _near := {}                   # Soldier -> true
var _chutes: MultiMeshInstance3D  # one canopy over every man coming down by parachute


func setup(s: CombatSim) -> void:
	sim = s
	var paths := ["res://assets/soldiers/nsoldier.glb", "res://assets/soldiers/nsoldier_ru.glb"]
	for side in 2:
		for pose in POSES:
			var mesh := _bake(paths[side], POSES[pose], 0.95 if pose == "dead" else 0.3)
			var mmi := MultiMeshInstance3D.new()
			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = mesh
			mm.instance_count = 0
			mm.visible_instance_count = 0
			mmi.multimesh = mm
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			add_child(mmi)
			_mm[side][pose] = mmi
	_fit()
	_chutes = MultiMeshInstance3D.new()
	var cm := MultiMesh.new()
	cm.transform_format = MultiMesh.TRANSFORM_3D
	var dome := SphereMesh.new()
	dome.radius = 3.6
	dome.height = 2.4
	dome.is_hemisphere = true
	dome.radial_segments = 16
	dome.rings = 4
	var cmat := StandardMaterial3D.new()
	cmat.albedo_color = Color(0.36, 0.38, 0.28)
	cmat.cull_mode = BaseMaterial3D.CULL_DISABLED
	dome.material = cmat
	cm.mesh = dome
	cm.instance_count = 0
	_chutes.multimesh = cm
	add_child(_chutes)
	print("CROWD poses baked ", POSES.size() * 2, " triangles a figure ", _tris(_mm[0]["stand"].multimesh.mesh))


## The model in one frame of a clip, as a still mesh in the model's own space (all its parts, their materials kept).
func _bake(path: String, clip: String, at: float) -> ArrayMesh:
	var m: Node3D = (load(path) as PackedScene).instantiate()
	add_child(m)
	var ap: Array = m.find_children("*", "AnimationPlayer", true, false)
	var sk: Array = m.find_children("*", "Skeleton3D", true, false)
	if ap.size() > 0 and sk.size() > 0:
		var player: AnimationPlayer = ap[0]
		player.add_animation_library(Soldier.LIB, Soldier._library_for((sk[0] as Node).get_parent().name))
		var name := Soldier.LIB + "/" + clip
		if player.has_animation(name):
			player.play(name)
			player.seek(player.get_animation(name).length * at, true)
			player.advance(0.0)
	var out := ArrayMesh.new()
	for mi in m.find_children("*", "MeshInstance3D", true, false):
		var src := mi as MeshInstance3D
		if src.mesh == null:
			continue
		var baked: ArrayMesh = src.bake_mesh_from_current_skeleton_pose() if src.skin != null or src.skeleton != NodePath() else null
		var mesh: Mesh = baked if baked != null and baked.get_surface_count() > 0 else src.mesh
		var xf: Transform3D = m.global_transform.affine_inverse() * src.global_transform
		for k in mesh.get_surface_count():
			var st := SurfaceTool.new()
			st.append_from(mesh, k, xf)
			st.index()
			st.commit(out)
			var mat: Material = src.get_active_material(k)
			if mat:
				out.surface_set_material(out.get_surface_count() - 1, mat)
	m.queue_free()
	return _simplify(out, 0.1)


## The same mesh with about `ratio` of its triangles (mesh simplification of the engine's importer): enough for a man
## seen from more than 170 m.
func _simplify(src: ArrayMesh, ratio: float) -> ArrayMesh:
	var im := ImporterMesh.new()
	for k in src.get_surface_count():
		var arr := src.surface_get_arrays(k)
		arr[Mesh.ARRAY_BONES] = null
		arr[Mesh.ARRAY_WEIGHTS] = null
		im.add_surface(Mesh.PRIMITIVE_TRIANGLES, arr, [], {}, src.surface_get_material(k))
	im.generate_lods(25.0, 60.0, [])
	var out := ArrayMesh.new()
	for k in im.get_surface_count():
		var arr := im.get_surface_arrays(k)
		var full: int = (arr[Mesh.ARRAY_INDEX] as PackedInt32Array).size()
		var pick: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		for l in im.get_surface_lod_count(k):
			var idx := im.get_surface_lod_indices(k, l)
			pick = idx
			if idx.size() <= full * ratio:
				break
		arr[Mesh.ARRAY_INDEX] = pick
		out.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arr)
		out.surface_set_material(k, im.get_surface_material(k))
	return out


static func _tris(m: Mesh) -> int:
	var n := 0
	for k in m.get_surface_count():
		var a := m.surface_get_arrays(k)
		n += (a[Mesh.ARRAY_INDEX] as PackedInt32Array).size() / 3 if a[Mesh.ARRAY_INDEX] != null else (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size() / 3
	return n


## Room for every man of a side in any pose; only the used part is drawn (visible_instance_count). Grows as the
## armies are deployed.
func _fit() -> void:
	var men := [0, 0]
	for sq in sim.squads:
		men[sq.side] += sq.members.size()
	for side in 2:
		for pose in POSES:
			var mm: MultiMesh = _mm[side][pose].multimesh
			if mm.instance_count < men[side]:
				mm.instance_count = men[side] + 256


func _process(dt: float) -> void:
	if sim == null or sim.fx.camera == null:
		return
	var cam := sim.fx.camera.global_position
	var t0 := Time.get_ticks_usec()
	_pick_t -= dt
	if _pick_t <= 0.0:
		_pick_t = 0.25
		_fit()
		# the nearest men (alive or dead) within NEAR_R get their full figure
		var cand := []
		for sq in sim.squads:
			for m in sq.members:
				var d2 := m.global_position.distance_squared_to(cam)
				if d2 < NEAR_R * NEAR_R:
					cand.append([d2, m])
		cand.sort_custom(func(a, b): return a[0] < b[0])
		var keep := {}
		for k in mini(cand.size(), NEAR_MAX):
			keep[cand[k][1]] = true
		for sq in sim.squads:
			for m in sq.members:
				if is_instance_valid(m):
					m.set_far(not keep.has(m))
		_near = keep
	# every far man: one copy of the pose he is in (room first: groups may have been deployed since the last pick)
	_fit()
	var used := [{}, {}]
	for side in 2:
		for pose in POSES:
			used[side][pose] = 0
	for sq in sim.squads:
		var side: int = sq.side
		var u: Dictionary = used[side]
		var mms: Dictionary = _mm[side]
		for m in sq.members:
			if _near.has(m):
				continue
			var pose := m.pose_name()
			var n: int = u[pose]
			(mms[pose].multimesh as MultiMesh).set_instance_transform(n, m.global_transform * m.model_transform())
			u[pose] = n + 1
	for side in 2:
		for pose in POSES:
			_mm[side][pose].multimesh.visible_instance_count = used[side][pose]
	# canopies
	var falling := []
	for sq in sim.squads:
		for m in sq.members:
			if m.para > 0.0 and m.alive():
				falling.append(m.global_position + Vector3(0, 6.5, 0))
	var cmm := _chutes.multimesh
	if cmm.instance_count < falling.size():
		cmm.instance_count = falling.size() + 256
	for k in falling.size():
		cmm.set_instance_transform(k, Transform3D(Basis(), falling[k]))
	cmm.visible_instance_count = falling.size()
	sim.prof.crowd = maxf(sim.prof.crowd * 0.9, (Time.get_ticks_usec() - t0) / 1000.0)
