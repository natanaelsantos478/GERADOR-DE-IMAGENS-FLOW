class_name TreeField
extends Node3D
## Woods from the land cover: every tree of the field is placed once at load (256 m cells).
## Cells near the camera draw the 3D models (with shadows); the others draw crossed-quad impostors.
## Trees: godot/assets/trees (European set, tools/models/arvores/preparar_arvores.py) and godot/assets/trees_world
## (palms, dry and tropical plants, preparar_arvores_mundo.py). The climate of the pack picks the planting table.

const CELL := 256.0
# Level of detail per tree (not per cell): each tree is in 3D or a picture by its own distance to the camera focus.
const HEAVY_R := 70.0        # detailed models (many triangles: artist palms, jacaranda...) only this close
const LIGHT_R := 260.0       # light models in 3D up to here; every tree farther is a picture (impostor)
const SHADOW_R := 110.0      # 3D trees cast shadows only this close
const MOVE := 18.0           # a cell is sorted again when the focus moved this much since its last sorting
const NEAR := LIGHT_R + CELL * 0.75   # cells whose centre is closer than this hold trees in 3D
const HEAVY_TRIS := 6000     # a model above this is "heavy"; farther away it stays a picture (impostor)
const FAR := 7000.0

const LC := BattlePack.LandCover
# climate -> land cover class -> [[species group, spacing m, probability x confidence], ...]
const PLANTING_BY_BIOME := {
	"temperate": {
		LC.CONIFER: [["conifer", 6.0, 0.95], ["under", 14.0, 0.25], ["under_conifer", 16.0, 0.25]],
		LC.BROADLEAF: [["broadleaf", 8.0, 0.9], ["conifer", 16.0, 0.25], ["under", 9.0, 0.5]],
		LC.UNKNOWN: [["broadleaf", 30.0, 0.18], ["under", 25.0, 0.2]],
		LC.MEADOW: [["broadleaf", 90.0, 0.08]],
	},
	"boreal": {
		LC.CONIFER: [["conifer", 5.5, 0.95], ["under", 14.0, 0.2], ["under_conifer", 10.0, 0.35]],
		LC.BROADLEAF: [["conifer", 9.0, 0.6], ["broadleaf", 10.0, 0.6], ["under", 10.0, 0.4]],
		LC.UNKNOWN: [["conifer", 30.0, 0.15], ["under", 25.0, 0.2]],
		LC.MEADOW: [["conifer", 90.0, 0.06]],
	},
	"mediterranean": {
		LC.CONIFER: [["conifer", 8.0, 0.8], ["dry_shrub", 10.0, 0.4]],
		LC.BROADLEAF: [["tropical", 9.0, 0.8], ["broadleaf", 14.0, 0.3], ["cypress", 30.0, 0.2], ["dry_shrub", 9.0, 0.4]],
		LC.UNKNOWN: [["tropical", 35.0, 0.15], ["dry_shrub", 18.0, 0.3]],
		LC.MEADOW: [["tropical", 90.0, 0.06], ["dry_shrub", 40.0, 0.15]],
		LC.CROP_DRY: [["tropical", 120.0, 0.04]],
	},
	"arid": {
		# trees in a desert climate are palm groves and orchards, with scattered thorn bushes
		LC.BROADLEAF: [["palm", 7.0, 0.95], ["tropical", 22.0, 0.15], ["dry_shrub", 14.0, 0.2]],
		LC.UNKNOWN: [["dry_shrub", 30.0, 0.15], ["palm", 70.0, 0.05]],
		LC.MEADOW: [["palm", 50.0, 0.1], ["dry_shrub", 40.0, 0.12]],
		LC.CROP_GREEN: [["palm", 60.0, 0.05]],
		LC.BARE: [["dry_shrub", 70.0, 0.04], ["dry_tree", 160.0, 0.03]],
		LC.CROP_DRY: [["dry_shrub", 60.0, 0.05]],
	},
	"tropical": {
		LC.BROADLEAF: [["tropical", 7.0, 0.95], ["palm_coco", 22.0, 0.2], ["bamboo", 45.0, 0.08], ["under_tropical", 6.0, 0.6]],
		LC.UNKNOWN: [["tropical", 30.0, 0.2], ["under_tropical", 18.0, 0.3]],
		LC.MEADOW: [["tropical", 60.0, 0.1], ["dry_tree", 45.0, 0.15], ["palm_coco", 70.0, 0.08]],
		LC.CROP_GREEN: [["palm_coco", 80.0, 0.04]],
	},
	"polar": {
		LC.MEADOW: [["under", 40.0, 0.1]],
		LC.UNKNOWN: [["under", 40.0, 0.1]],
	},
}
const BUNDLES := ["res://assets/trees", "res://assets/trees_world"]
# relative weight of each model inside its group (the detailed hero models are rarer)
const WEIGHT := {"c_pine_hero": 0.35, "b_beech": 0.5}

var pack: BattlePack
var terrain: Terrain3D
var focus: Node3D
var names: Array[String] = []
var meta := {}
var meshes: Array[Mesh] = []
var groups := {}             # species group ("conifer", "palm", ...) -> [indices], with weights
var _dir := {}               # tree name -> bundle folder (impostor pictures)
var planting := {}
var cells := {}              # Vector2i -> {idx: PackedInt32Array, xf: Array[Transform3D]}
var _near := {}              # Vector2i -> {tier: 1 light 3D / 2 all 3D, list: Array[MultiMeshInstance3D]}
var _heavy := {}             # model index -> true when heavy
var _far := {}               # Vector2i -> MultiMeshInstance3D
var _fbuf := {}              # Vector2i -> PackedFloat32Array: the cell's full picture buffer (16 floats per tree)
var _imp_mesh: ArrayMesh
var _imp_mat: ShaderMaterial
var count := 0


func setup(p: BattlePack, t: Terrain3D, f: Node3D) -> void:
	pack = p
	terrain = t
	focus = f
	planting = PLANTING_BY_BIOME.get(pack.biome, PLANTING_BY_BIOME["temperate"]).duplicate(true)
	_add_regional_trees()
	for b in BUNDLES:
		var file: String = b.path_join(b.get_file() + ".json")
		if FileAccess.file_exists(file):
			_load_bundle(b, file)
	_build_impostor_material()


# tree kinds named in region.json (Claude's region description) -> species group of the model bundles
const REGION_KIND := {"date_palm": "palm", "coconut_palm": "palm_coco", "fan_palm": "palm", "acacia": "dry_tree",
	"eucalyptus": "eucalyptus", "cypress": "cypress", "cactus": "cactus", "bamboo": "bamboo",
	"conifer_spruce_fir": "conifer", "conifer_pine": "conifer", "olive": "tropical", "sycamore_fig": "tropical",
	"tropical_broadleaf": "tropical", "broadleaf_deciduous": "broadleaf", "dry_shrub": "dry_shrub"}


## Species the region description names but the climate table lacks (cactus in the Sonoran desert, eucalyptus in
## Australia...) are planted in the woods and open land in proportion to their share.
func _add_regional_trees() -> void:
	var region = (JSON.parse_string(FileAccess.get_file_as_string(pack.dir.path_join("region.json"))) if FileAccess.file_exists(pack.dir.path_join("region.json")) else null)
	if not (region is Dictionary):
		return
	for t in region.get("vegetation", {}).get("trees", []):
		var g: String = REGION_KIND.get(t.get("kind", ""), "")
		var share: float = t.get("share", 0.0)
		if g == "" or share < 0.05:
			continue
		for cls in [LC.BROADLEAF, LC.MEADOW, LC.UNKNOWN]:
			var rules: Array = planting.get(cls, [])
			if rules.any(func(r): return r[0] == g):
				continue
			rules.append([g, (9.0 if cls == LC.BROADLEAF else 50.0) / sqrt(share), clampf(share, 0.1, 0.9)])
			planting[cls] = rules


func _load_bundle(b: String, file: String) -> void:
	var bmeta: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(file))
	var scene: Node = (load(b.path_join(b.get_file() + ".glb")) as PackedScene).instantiate()
	for n in bmeta.keys():
		meta[n] = bmeta[n]
		_dir[n] = b
		var mi := scene.find_child(n, true, false) as MeshInstance3D
		if mi == null:
			push_warning("tree model missing: " + n)
			meta.erase(n)
			continue
		var m := mi.mesh.duplicate() as Mesh
		for s in m.get_surface_count():
			var mat := m.surface_get_material(s)
			if mat is StandardMaterial3D:
				mat = mat.duplicate()
				# leaves: alpha cut-out (never sorted blending); trunks and other opaque parts stay opaque
				if mat.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
					mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
					mat.alpha_scissor_threshold = 0.45
				mat.cull_mode = BaseMaterial3D.CULL_DISABLED
				# trees close to the camera dissolve (pixel dither), so the view is never blocked by a canopy
				mat.distance_fade_mode = BaseMaterial3D.DISTANCE_FADE_PIXEL_DITHER
				mat.distance_fade_min_distance = 4.0
				mat.distance_fade_max_distance = 14.0
				mat.roughness = 0.9
				m.surface_set_material(s, mat)
		names.append(n)
		meshes.append(m)
		var g: String = meta[n].species
		if not groups.has(g):
			groups[g] = []
		groups[g].append(names.size() - 1)
	scene.free()


## Place every tree of the field (loading screen).
func plant_all() -> void:
	var lc := pack.landcover.get_data()
	var n := pack.landcover.get_width()
	var half := pack.size_m * 0.5 + pack.border_m * 0.6
	var rng := RandomNumberGenerator.new()
	for cls in planting.keys():
		for rule in planting[cls]:
			var group: Array = groups.get(rule[0], [])
			if group.is_empty():
				continue
			var spacing: float = rule[1]
			var prob: float = rule[2]
			rng.seed = hash([cls, rule[0]])
			var steps := int(2.0 * half / spacing)
			for j in steps:
				var z := -half + (j + 0.5) * spacing
				var v := clampi(int((z / pack.span_m + 0.5) * n), 0, n - 1)
				for i in steps:
					var x := -half + (i + rng.randf()) * spacing
					var zz := z + (rng.randf() - 0.5) * spacing
					var u := clampi(int((x / pack.span_m + 0.5) * n), 0, n - 1)
					var k := (v * n + u) * 3
					if lc[k] != cls:
						continue
					if rng.randf() > prob * (0.4 + 0.6 * lc[k + 1] / 255.0):
						continue
					_add(group[_pick(group, rng)], x, zz, rng)
	print("TREES ", count, " in ", cells.size(), " cells")
	# heavy models first in every cell: the far pictures can then show only them (visible_instance_count)
	for i in names.size():
		if int(meta[names[i]].get("tris", 0)) > HEAVY_TRIS:
			_heavy[i] = true
	for c in cells.keys():
		var cell: Dictionary = cells[c]
		var hi := PackedInt32Array()
		var lo := PackedInt32Array()
		for k in cell.idx.size():
			(hi if _heavy.has(cell.idx[k]) else lo).append(k)
		var idx := PackedInt32Array()
		var xf := []
		for k in hi + lo:
			idx.append(cell.idx[k])
			xf.append(cell.xf[k])
		cells[c] = {"idx": idx, "xf": xf, "h": hi.size()}
	for c in cells.keys():
		_build_far(c)


func _pick(group: Array, rng: RandomNumberGenerator) -> int:
	var total := 0.0
	for idx in group:
		total += WEIGHT.get(names[idx], 1.0)
	var r := rng.randf() * total
	for k in group.size():
		r -= WEIGHT.get(names[group[k]], 1.0)
		if r <= 0.0:
			return k
	return group.size() - 1


func _add(idx: int, x: float, z: float, rng: RandomNumberGenerator) -> void:
	var y := terrain.data.get_height(Vector3(x, 0, z))
	if is_nan(y):
		return
	var s := rng.randf_range(0.8, 1.15)
	var xf := Transform3D(Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3(s, s * rng.randf_range(0.9, 1.1), s)), Vector3(x, y - 0.15, z))
	var c := Vector2i(floori(x / CELL), floori(z / CELL))
	if not cells.has(c):
		cells[c] = {"idx": PackedInt32Array(), "xf": []}
	cells[c].idx.append(idx)
	cells[c].xf.append(xf)
	count += 1


func _cell_dist(c: Vector2i, p: Vector2) -> float:
	return Vector2((c.x + 0.5) * CELL, (c.y + 0.5) * CELL).distance_to(p)


func _process(_dt: float) -> void:
	if focus == null:
		return
	var p := Vector2(focus.global_position.x, focus.global_position.z)
	# nearest cells first, a few per frame: no hitch when the camera jumps
	var todo := []
	for c in cells.keys():
		var near := _cell_dist(c, p) < NEAR
		if near:
			if not _near.has(c) or (_near[c].at as Vector2).distance_to(p) > MOVE:
				todo.append(c)
		elif _near.has(c):
			_sort(c, p, false)
	todo.sort_custom(func(x, y): return _cell_dist(x, p) < _cell_dist(y, p))
	for k in mini(todo.size(), 3):
		_sort(todo[k], p, true)


func build_near_now() -> void:
	var p := Vector2(focus.global_position.x, focus.global_position.z)
	for c in cells.keys():
		if _cell_dist(c, p) < NEAR:
			_sort(c, p, true)


## Split the cell's trees: heavy models in 3D within HEAVY_R, light ones within LIGHT_R, the rest pictures.
## near = false gives the whole cell back to the pictures.
func _sort(c: Vector2i, p: Vector2, near: bool) -> void:
	if _near.has(c):
		for mi in _near[c].list:
			mi.queue_free()
		_near.erase(c)
	var far: MultiMeshInstance3D = _far.get(c)
	var full: PackedFloat32Array = _fbuf.get(c, PackedFloat32Array())
	if not near:
		if far:
			far.multimesh.instance_count = full.size() / 16
			far.multimesh.buffer = full
			far.visible = true
		return
	var cell: Dictionary = cells[c]
	var per := {}            # [model, shadow] -> [Transform3D]
	var pics := PackedFloat32Array()
	for k in cell.idx.size():
		var idx: int = cell.idx[k]
		var xf: Transform3D = cell.xf[k]
		var d := Vector2(xf.origin.x, xf.origin.z).distance_to(p)
		if d < (HEAVY_R if _heavy.has(idx) else LIGHT_R):
			var key := Vector2i(idx, 1 if d < SHADOW_R else 0)
			if not per.has(key):
				per[key] = []
			per[key].append(xf)
		else:
			pics.append_array(full.slice(k * 16, k * 16 + 16))
	var list := []
	for key in per.keys():
		var xs: Array = per[key]
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = meshes[key.x]
		mm.instance_count = xs.size()
		for k in xs.size():
			mm.set_instance_transform(k, xs[k])
		var mi := MultiMeshInstance3D.new()
		mi.multimesh = mm
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if key.y == 1 else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(mi)
		list.append(mi)
	_near[c] = {"at": p, "list": list}
	if far:
		far.multimesh.instance_count = pics.size() / 16
		if pics.size() > 0:
			far.multimesh.buffer = pics
		far.visible = pics.size() > 0


## Positions of the trees within r of p (the fire spreads through them).
func trees_near(p: Vector3, r: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	var c0 := Vector2i(floori((p.x - r) / CELL), floori((p.z - r) / CELL))
	var c1 := Vector2i(floori((p.x + r) / CELL), floori((p.z + r) / CELL))
	for cx in range(c0.x, c1.x + 1):
		for cz in range(c0.y, c1.y + 1):
			var c := Vector2i(cx, cz)
			if not cells.has(c):
				continue
			for xf in cells[c].xf:
				var o: Vector3 = (xf as Transform3D).origin
				if Vector2(o.x - p.x, o.z - p.z).length() <= r:
					out.append(o)
	return out


## Removes the trees within r of p (burned, blown down) and redraws their cells; returns how many went.
func remove_near(p: Vector3, r: float) -> int:
	var gone := 0
	var c0 := Vector2i(floori((p.x - r) / CELL), floori((p.z - r) / CELL))
	var c1 := Vector2i(floori((p.x + r) / CELL), floori((p.z + r) / CELL))
	for cx in range(c0.x, c1.x + 1):
		for cz in range(c0.y, c1.y + 1):
			var c := Vector2i(cx, cz)
			if not cells.has(c):
				continue
			var cell: Dictionary = cells[c]
			var idx := PackedInt32Array()
			var xfs := []
			for k in cell.idx.size():
				var o: Vector3 = (cell.xf[k] as Transform3D).origin
				if Vector2(o.x - p.x, o.z - p.z).length() <= r:
					gone += 1
					continue
				idx.append(cell.idx[k])
				xfs.append(cell.xf[k])
			if idx.size() == cell.idx.size():
				continue
			count -= cell.idx.size() - idx.size()
			cell.idx = idx
			cell.xf = xfs
			if _far.has(c):
				(_far[c] as Node).queue_free()
				_far.erase(c)
			if idx.size() > 0:
				_build_far(c)
			if _near.has(c):
				_sort(c, _near[c].at, true)
	return gone


func _build_far(c: Vector2i) -> void:
	var cell: Dictionary = cells[c]
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.mesh = _imp_mesh
	mm.instance_count = cell.idx.size()
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(c)
	for k in cell.idx.size():
		var idx: int = cell.idx[k]
		var m: Dictionary = meta[names[idx]]
		var xf: Transform3D = cell.xf[k]
		var b := xf.basis.scaled(Vector3(m.imp_w, m.imp_h, m.imp_w))
		mm.set_instance_transform(k, Transform3D(b, xf.origin))
		mm.set_instance_custom_data(k, Color(idx, rng.randf_range(0.85, 1.05), m.get("top_y", 0.3), 0))
	_fbuf[c] = mm.buffer
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.material_override = _imp_mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visibility_range_end = FAR
	add_child(mi)
	_far[c] = mi


func _build_impostor_material() -> void:
	# one 256 x 768 column per tree: side picture (512) above, crown from above (256) below
	var w := 256
	var h := 512
	var atlas := Image.create_empty(w * names.size(), h + w, false, Image.FORMAT_RGBA8)
	for i in names.size():
		for part in [["", Vector2i(w, h), 0], ["_top", Vector2i(w, w), h]]:
			var img := (load(_dir[names[i]].path_join("impostors/%s%s.png" % [names[i], part[0]])) as Texture2D).get_image()
			if img.is_compressed():
				img.decompress()
			img.convert(Image.FORMAT_RGBA8)
			if img.get_size() != part[1]:
				img.resize(part[1].x, part[1].y)
			atlas.blit_rect(img, Rect2i(Vector2i.ZERO, part[1]), Vector2i(i * w, part[2]))
	atlas.generate_mipmaps()
	_imp_mat = ShaderMaterial.new()
	_imp_mat.shader = load("res://shaders/tree_impostor.gdshader")
	_imp_mat.set_shader_parameter("atlas", ImageTexture.create_from_image(atlas))
	_imp_mat.set_shader_parameter("count", float(names.size()))
	# two crossed unit quads + one horizontal (crown from above; the shader lifts it to the crown height)
	# UV.y 0..1 over the side picture, 1..1.5 over the top picture (atlas column is 1.5 x 512 tall)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var quads := []
	for a in [0.0, PI * 0.5]:
		var d := Vector3(cos(a), 0, sin(a)) * 0.5
		quads.append([Vector3(-sin(a), 0, cos(a)), [[-d, Vector2(0, 1)], [d, Vector2(1, 1)], [d + Vector3.UP, Vector2(1, 0)], [-d + Vector3.UP, Vector2(0, 0)]]])
	quads.append([Vector3.UP, [[Vector3(-0.5, 0, -0.5), Vector2(0, 1.0)], [Vector3(0.5, 0, -0.5), Vector2(1, 1.0)], [Vector3(0.5, 0, 0.5), Vector2(1, 1.5)], [Vector3(-0.5, 0, 0.5), Vector2(0, 1.5)]]])
	for q in quads:
		for tri in [[0, 1, 2], [0, 2, 3]]:
			for k in tri:
				st.set_normal(q[0])
				st.set_uv(q[1][k][1])
				st.add_vertex(q[1][k][0])
	_imp_mesh = st.commit()
