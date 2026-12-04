class_name BuildingField
extends Node3D
## 3D buildings from the OSM footprints of the pack (world.json): walls extruded on the real relief,
## gable / hip / flat roofs by type and size. One mesh + one material per 256 m cell (Texture2DArray,
## windows drawn by the shader) and an occluder per cell so hidden geometry behind houses is skipped.
## Streaming with HLOD, as open-world city games do:
##  - every cell has a cheap block version (each house a plain prism at its real height, same facade shader,
##    no shadows) built at load and drawn out to FAR;
##  - the detailed version (roof shapes, occluders, shadows) is built only for the cells within DETAIL_R of the
##    camera focus, a cell per frame, and dropped again when the focus moves away. Where it exists, the block
##    version of that cell hides itself beyond the hand-over distance.

const BuildingModels := preload("res://scripts/world/building_models.gd")
const CELL := 256.0
const FAR := 6000.0
const DETAIL_R := 1100.0     # detailed cells within this distance of the focus
const HANDOVER := 1000.0     # camera distance where a detailed cell hands over to its block version

enum Wall { STONE, SANDSTONE, BRICK, PLASTER, CONCRETE, CORRUGATED }
enum Roof { SLATE = 6, TILES = 7, SHEET = 8, FLAT = 9, WHITE = 10, GREEN = 11 }

var terrain: Terrain3D
var count := 0
var tris := 0
var _cells := {}
var _density := {}
var _by_cell := {}           # cell -> [building dict] (kept so a cell can be rebuilt without a destroyed house)
var _mi := {}                # cell -> MeshInstance3D
var _oi := {}                # cell -> OccluderInstance3D
var _mat: ShaderMaterial
var destroyed := 0
var focus: Node3D            # camera focus (the rig): what is near gets the detailed version
var _hlod := {}              # cell -> MeshInstance3D (block version)
var _loaded := {}            # cell -> true while its detailed version is built (even when empty)
var models: BuildingModels   # artist models fitted to footprints (null or empty: procedural only)
var use_models := true
var lat := 0.0               # map centre: picks the building style region
var lon := 0.0
var _mm := {}                # cell -> [MultiMeshInstance3D] (fitted models / facade modules, one per mesh)
var fitted := 0
var modded := 0              # buildings dressed with facade modules
var mod_spots := []          # a corner of the first such buildings (test pictures)
const MOD_INSET := 0.5       # the core wall steps this far back behind facade modules
const PHOTO_DIR := "res://assets/buildings/telhados_foto"
var photos: Array = []       # roof pictures cut from the satellite photo: [{L, W, flat, col}], index = layer
var use_photos := true
var _photo_bins := {}        # [flat, proportion step, rich] -> photo indices (a building looks only at its own and next steps)
var wealth := 0.5            # how well-off the region is, 0..1 (battle.json "wealth"): the share of clean, well-kept roofs
const RICH_KINDS := {"house": 0.15, "detached": 0.2, "villa": 0.3, "hotel": 0.2, "office": 0.15, "commercial": 0.1,
	"retail": 0.05, "university": 0.1, "industrial": -0.25, "warehouse": -0.25, "garage": -0.2, "garages": -0.2,
	"shed": -0.3, "service": -0.15, "construction": -0.3}
const FAC_DIR := "res://assets/buildings/fachadas"
const FAC_MAX := 192             # size of the shader's per-material scale array
var facades: Array = []          # real wall materials: [{id, cat, clean, m, col}], layer = 200 + index
var use_facades := true
var _fac_bins := {}              # "cat:clean" -> material indices
const FAC_CAT := ["stone", "sandstone", "brick", "plaster", "concrete", "metal"]   # by Wall


func build_all(world: Dictionary, t: Terrain3D) -> void:
	terrain = t
	_mat = ShaderMaterial.new()
	_mat.shader = load("res://shaders/building.gdshader")
	_mat.set_shader_parameter("alb", load("res://assets/buildings/building_alb.png"))
	_mat.set_shader_parameter("nrm", load("res://assets/buildings/building_nrm.png"))
	if use_photos and ResourceLoader.exists(PHOTO_DIR + ".png") and FileAccess.file_exists(PHOTO_DIR + ".json"):
		var idx = JSON.parse_string(FileAccess.get_file_as_string(PHOTO_DIR + ".json"))
		if typeof(idx) == TYPE_ARRAY:
			photos = idx
			for i in photos.size():
				var e: Dictionary = photos[i]
				var key := Vector3i(1 if e.flat else 0, int(round(log(float(e.L) / float(e.W)) / 0.25)), 1 if e.get("rich", false) else 0)
				if not _photo_bins.has(key):
					_photo_bins[key] = []
				_photo_bins[key].append(i)
			_mat.set_shader_parameter("roof_photo", load(PHOTO_DIR + ".png"))
		print("ROOF PHOTOS ", photos.size())
	if use_facades and ResourceLoader.exists(FAC_DIR + "_alb.png") and FileAccess.file_exists(FAC_DIR + ".json"):
		var fi = JSON.parse_string(FileAccess.get_file_as_string(FAC_DIR + ".json"))
		if typeof(fi) == TYPE_ARRAY and fi.size() <= FAC_MAX:
			facades = fi
			var ms := PackedFloat32Array()
			ms.resize(FAC_MAX)
			for i in facades.size():
				var e: Dictionary = facades[i]
				var key := "%s:%d" % [e.cat, 1 if e.clean else 0]
				if not _fac_bins.has(key):
					_fac_bins[key] = []
				_fac_bins[key].append(i)
				ms[i] = float(e.m)
			_mat.set_shader_parameter("fac_alb", load(FAC_DIR + "_alb.png"))
			_mat.set_shader_parameter("fac_nrm", load(FAC_DIR + "_nrm.png"))
			_mat.set_shader_parameter("fac_m", ms)
		print("FACADES ", facades.size())
	if use_models:
		models = BuildingModels.new()
		models.region = BuildingModels.region_at(lat, lon)
		print("BUILDING MODELS ", models.cat.size(), " region ", models.region)
	var list: Array = world.get("buildings", [])
	for b in list:
		var c := _cell_of(b.p[0])
		_density[c] = _density.get(c, 0) + 1
		if not _by_cell.has(c):
			_by_cell[c] = []
		_by_cell[c].append(b)
	for c in _by_cell.keys():
		_build_hlod(c)
	print("BUILDINGS ", list.size(), " block tris ", tris, " cells ", _by_cell.size())


## Detailed cells around p now (loading screen), before the first frame.
func build_near_now(p: Vector3) -> void:
	for c in _by_cell.keys():
		if _cell_centre(c).distance_to(Vector2(p.x, p.z)) < DETAIL_R:
			_build_detail(c)
	print("BUILDINGS near: artist models fitted ", fitted, ", facade modules ", modded, " of ", count)


func _process(_dt: float) -> void:
	if focus == null:
		return
	var p := Vector2(focus.global_position.x, focus.global_position.z)
	var best := Vector2i.ZERO
	var bd := INF
	for c in _by_cell.keys():
		var d := _cell_centre(c).distance_to(p)
		if d < DETAIL_R and not _loaded.has(c) and d < bd:
			bd = d
			best = c
		elif d > DETAIL_R + CELL and _loaded.has(c):
			_drop_detail(c)
	if bd < INF:
		_build_detail(best)


func _cell_centre(c: Vector2i) -> Vector2:
	return Vector2((c.x + 0.5) * CELL, (c.y + 0.5) * CELL)


func _build_detail(c: Vector2i) -> void:
	_cells.erase(c)
	for b in _by_cell[c]:
		if not b.get("_gone", false):
			_building(b)
	_commit(c)
	_loaded[c] = true
	if _hlod.has(c) and _mi.has(c):
		_hlod[c].visibility_range_begin = HANDOVER
		_hlod[c].visibility_range_begin_margin = 60.0


func _drop_detail(c: Vector2i) -> void:
	_cells.erase(c)
	_loaded.erase(c)
	for d in [_mi, _oi]:
		if d.has(c):
			d[c].queue_free()
			d.erase(c)
	_free_models(c)
	if _hlod.has(c):
		_hlod[c].visibility_range_begin = 0.0


## Block version of a cell: each house a prism on its footprint (simplified to its oriented rectangle when the
## outline is long), flat top at the eave, the facade shader with windows; no roof shapes, no shadows.
func _build_hlod(c: Vector2i) -> void:
	if _hlod.has(c):
		_hlod[c].queue_free()
		_hlod.erase(c)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_custom_format(0, SurfaceTool.CUSTOM_RGBA_FLOAT)
	var any := false
	for b in _by_cell[c]:
		if b.get("_gone", false):
			continue
		var pts := PackedVector2Array()
		for q in b.p:
			var v := Vector2(q[0], q[1])
			if pts.is_empty() or pts[pts.size() - 1].distance_to(v) > 0.3:
				pts.append(v)
		if pts.size() > 3 and pts[0].distance_to(pts[pts.size() - 1]) < 0.3:
			pts.remove_at(pts.size() - 1)
		pts = _simplify(pts)
		if pts.size() < 3:
			continue
		var area := absf(_area(pts))
		if area < 8.0:
			continue
		if pts.size() > 8:
			pts = _obb(pts)
		var centre := Vector2.ZERO
		for q in pts:
			centre += q
		centre /= pts.size()
		var lo := INF
		var hi := -INF
		for q in pts:
			var h := terrain.data.get_height(Vector3(q.x, 0, q.y))
			if is_nan(h):
				lo = NAN
				break
			lo = minf(lo, h)
			hi = maxf(hi, h)
		if is_nan(lo):
			continue
		var dense: bool = _density.get(c, 0) > 70
		var spec := _spec(b, area, dense, hash(Vector2i(int(centre.x * 10), int(centre.y * 10))))
		var base := lo - 0.6
		var top: float = hi + float(spec.height)
		var col := Color(spec.floor_h / 10.0 if spec.windows else 0.0, (hi - base) / 10.0, (top - base) / 40.0, spec.tint)
		for i in pts.size():
			var a := pts[i]
			var bb := pts[(i + 1) % pts.size()]
			var L := a.distance_to(bb)
			_quad(st, [Vector3(a.x, base, a.y), Vector3(bb.x, base, bb.y), Vector3(bb.x, top, bb.y), Vector3(a.x, top, a.y)],
				[Vector2(0, 0), Vector2(L, 0), Vector2(L, top - base), Vector2(0, top - base)], Vector2(spec.wall, L), col, _outward(a, bb, centre))
		# the top: the same satellite roof picture the detailed house gets (a far city of grey squares otherwise),
		# else the roof material of its kind
		var f := RoofBuilder.frame(pts)
		var rshape := String(b.get("roof")) if b.get("roof") != null and float(spec.height) < 20.0 else String(spec.roof)
		var ph := _roof_photo(b, rshape, f, Color(0.5, 0.5, 0.5, 0.0))
		var top_layer: float = 100.0 + ph if ph >= 0 else float(Roof.FLAT if rshape == "flat" else spec.roof_layer)
		var poly := Geometry2D.triangulate_polygon(pts)
		for k in range(0, poly.size(), 3):
			var vs := []
			var uvs := []
			for q in [pts[poly[k]], pts[poly[k + 1]], pts[poly[k + 2]]]:
				vs.append(Vector3(q.x, top, q.y))
				uvs.append(RoofBuilder.photo_uv(f, Vector3(q.x, top, q.y)) if ph >= 0 else q)
			_tri(st, vs, uvs, Vector2(top_layer, -1.0), Color(0.5, 0.5, 0.5, 0.0), Vector3.UP)
		any = true
	if not any:
		return
	st.generate_tangents()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visibility_range_end = FAR
	mi.visibility_range_end_margin = 200.0
	mi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	if _mi.has(c):
		mi.visibility_range_begin = HANDOVER
		mi.visibility_range_begin_margin = 60.0
	add_child(mi)
	_hlod[c] = mi


## The footprint's oriented bounding rectangle (4 corners).
static func _obb(p: PackedVector2Array) -> PackedVector2Array:
	var best := INF
	var out := p
	for i in p.size():
		var d := (p[(i + 1) % p.size()] - p[i]).normalized()
		if d.length() < 0.5:
			continue
		var n := Vector2(-d.y, d.x)
		var a0 := INF
		var a1 := -INF
		var b0 := INF
		var b1 := -INF
		for q in p:
			a0 = minf(a0, q.dot(d))
			a1 = maxf(a1, q.dot(d))
			b0 = minf(b0, q.dot(n))
			b1 = maxf(b1, q.dot(n))
		var ar := (a1 - a0) * (b1 - b0)
		if ar < best:
			best = ar
			out = PackedVector2Array([d * a0 + n * b0, d * a1 + n * b0, d * a1 + n * b1, d * a0 + n * b1])
	return out


## One mesh and one occluder for the cell's houses (replaces what the cell had).
func _commit(c: Vector2i) -> void:
	if _mi.has(c):
		_mi[c].queue_free()
		_mi.erase(c)
	if _oi.has(c):
		_oi[c].queue_free()
		_oi.erase(c)
	_free_models(c)
	if not _cells.has(c):
		return
	var cell: Dictionary = _cells[c]
	_commit_models(c, cell)
	var st: SurfaceTool = cell.st
	st.generate_tangents()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat
	mi.visibility_range_end = HANDOVER
	mi.visibility_range_end_margin = 60.0
	mi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	add_child(mi)
	_mi[c] = mi
	if cell.occ_i.size() > 0:
		var occ := ArrayOccluder3D.new()
		occ.set_arrays(cell.occ_v, cell.occ_i)
		var oi := OccluderInstance3D.new()
		oi.occluder = occ
		add_child(oi)
		_oi[c] = oi


func _free_models(c: Vector2i) -> void:
	for mmi in _mm.get(c, []):
		mmi.queue_free()
	_mm.erase(c)


## The cell's fitted models: one MultiMesh per model, shown up to the hand-over like the detailed mesh.
func _commit_models(c: Vector2i, cell: Dictionary) -> void:
	var placed: Dictionary = cell.get("models", {})
	if placed.is_empty():
		return
	var list := []
	for id in placed.keys():
		var xs: Array = placed[id]
		var mesh: Mesh = models.part(id.get_slice("|", 0), id.get_slice("|", 1)) if "|" in id else models.mesh(id)
		if mesh == null:
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.mesh = mesh
		mm.instance_count = xs.size()
		for i in xs.size():
			mm.set_instance_transform(i, xs[i])
		var mmi := MultiMeshInstance3D.new()
		mmi.multimesh = mm
		mmi.visibility_range_end = HANDOVER
		mmi.visibility_range_end_margin = 60.0
		mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
		add_child(mmi)
		list.append(mmi)
	_mm[c] = list


## Houses whose footprint comes within r of p collapse: their cell is rebuilt without them and a heap of rubble
## takes their place. Returns the rubble heaps as [centre, radius, height].
func destroy_near(p: Vector3, r: float) -> Array:
	var out := []
	var touched := {}
	var c0 := Vector2i(floori(p.x / CELL), floori(p.z / CELL))
	for dy in range(-1, 2):
		for dx in range(-1, 2):
			var c := c0 + Vector2i(dx, dy)
			for b in _by_cell.get(c, []):
				if b.get("_gone", false):
					continue
				var mn := Vector2(INF, INF)
				var mx := Vector2(-INF, -INF)
				for q in b.p:
					mn = mn.min(Vector2(q[0], q[1]))
					mx = mx.max(Vector2(q[0], q[1]))
				var nearest := Vector2(clampf(p.x, mn.x, mx.x), clampf(p.z, mn.y, mx.y))
				if nearest.distance_to(Vector2(p.x, p.z)) > r:
					continue
				b["_gone"] = true
				destroyed += 1
				touched[c] = true
				var centre := (mn + mx) * 0.5
				var size := (mx - mn).length() * 0.5
				var lv: float = b.get("levels") if b.get("levels") != null else 2.0
				var h := clampf(lv * 0.9, 1.5, 6.0)
				out.append([Vector3(centre.x, 0, centre.y), size, h])
	for c in touched.keys():
		if _loaded.has(c):
			_build_detail(c)
		_build_hlod(c)
	for heap in out:
		_rubble(heap[0], heap[1], heap[2])
	return out


## A low irregular heap of broken concrete where a house stood.
func _rubble(at: Vector3, radius: float, height: float) -> void:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(at)
	var ring := 10
	var base_h := terrain.data.get_height(at)
	var top := Vector3(at.x, base_h + height, at.z)
	var pts := []
	for k in ring:
		var a := TAU * k / ring
		var rr := radius * rng.randf_range(0.7, 1.05)
		var q := Vector3(at.x + cos(a) * rr, 0, at.z + sin(a) * rr)
		q.y = terrain.data.get_height(q) - 0.2
		var mid := q.lerp(top, 0.5) + Vector3(rng.randf_range(-1, 1), rng.randf_range(-0.6, 0.6) * height * 0.3, rng.randf_range(-1, 1))
		pts.append([q, mid])
	for k in ring:
		var a0: Array = pts[k]
		var a1: Array = pts[(k + 1) % ring]
		for tri in [[a0[0], a1[0], a1[1]], [a0[0], a1[1], a0[1]], [a0[1], a1[1], top]]:
			var n: Vector3 = (tri[1] - tri[0]).cross(tri[2] - tri[0]).normalized()
			if n.y < 0:
				n = -n
				tri = [tri[0], tri[2], tri[1]]
			for v in tri:
				st.set_normal(n)
				st.set_uv(Vector2(v.x, v.z) * 0.25)
				st.set_uv2(Vector2(13.0, -1.0))          # layer 13: raw concrete, no windows
				st.set_color(Color(0.62, 0.6, 0.57))
				st.add_vertex(v)
	st.generate_tangents()
	var mi := MeshInstance3D.new()
	mi.mesh = st.commit()
	mi.material_override = _mat
	add_child(mi)


func _cell_of(p: Array) -> Vector2i:
	return Vector2i(floori(p[0] / CELL), floori(p[1] / CELL))


func _cell(c: Vector2i) -> Dictionary:
	if not _cells.has(c):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		st.set_custom_format(0, SurfaceTool.CUSTOM_RGBA_FLOAT)
		_cells[c] = {"st": st, "occ_v": PackedVector3Array(), "occ_i": PackedInt32Array()}
	return _cells[c]


func _building(b: Dictionary) -> void:
	var pts := PackedVector2Array()
	for p in b.p:
		var v := Vector2(p[0], p[1])
		if pts.is_empty() or pts[pts.size() - 1].distance_to(v) > 0.3:
			pts.append(v)
	if pts.size() > 3 and pts[0].distance_to(pts[pts.size() - 1]) < 0.3:
		pts.remove_at(pts.size() - 1)
	pts = _simplify(pts)
	if pts.size() < 3:
		return
	var area := absf(_area(pts))
	if area < 8.0:
		return
	var centre := Vector2.ZERO
	for p in pts:
		centre += p
	centre /= pts.size()
	var lo := INF
	var hi := -INF
	for p in pts:
		var h := terrain.data.get_height(Vector3(p.x, 0, p.y))
		if is_nan(h):
			return
		lo = minf(lo, h)
		hi = maxf(hi, h)
	var c := _cell_of(b.p[0])         # the cell the house is listed in (streaming builds by that list)
	var dense: bool = _density.get(c, 0) > 70
	var spec := _spec(b, area, dense, hash(Vector2i(int(centre.x * 10), int(centre.y * 10))))
	var base := lo - 0.6
	var eave: float = hi + float(spec.height)
	var found: float = hi - base
	var rect := _rectangle(pts)
	# roof shape and material from the site parameters (OSM tag or photo analysis), else the type rules
	var roof: String = b.get("roof", spec.roof) if b.get("roof") != null else spec.roof
	var framed := ["gable", "shed", "butterfly", "w", "barrel", "sawtooth", "mansard"]
	if roof in framed and rect < 0.8:
		roof = "hip" if area < 320.0 else "flat"
	if roof in ["hip", "pyramid"] and area >= 450.0:
		roof = "flat"
	if float(spec.height) >= 12.0 and spec.roof == "flat":
		roof = "flat"
	var mat: String = String(b.get("roof_mat", "")) if b.get("roof_mat") != null else ""
	var trust_photo := float(spec.height) < 20.0 and not (mat == "green" and dense)
	if not trust_photo:
		mat = ""
	var layer: int = {"slate": Roof.SLATE, "tiles": Roof.TILES, "metal": Roof.SHEET, "flat_grey": Roof.FLAT,
		"white": Roof.WHITE, "green": Roof.GREEN}.get(mat, spec.roof_layer)
	var top: float = eave + (0.6 if roof == "flat" else 0.0)
	var cell := _cell(c)
	if _fit_model(b, pts, area, spec, lo, hi, cell):
		count += 1
		return
	# facade modules of an artist model on the walls they suit; the core wall steps back behind them
	var inset := _fit_modules(b, pts, area, spec, lo, eave, cell)
	var st: SurfaceTool = cell.st
	var col := Color(spec.floor_h / 10.0 if spec.windows else 0.0, found / 10.0, (eave - base) / 40.0, spec.tint)
	# walls
	for i in pts.size():
		var a := pts[i]
		var bb := pts[(i + 1) % pts.size()]
		var n := _outward(a, bb, centre)
		var L := a.distance_to(bb)
		var A0 := Vector3(a.x, base, a.y)
		var B0 := Vector3(bb.x, base, bb.y)
		var A1 := Vector3(a.x, top, a.y)
		var B1 := Vector3(bb.x, top, bb.y)
		_occluder(cell, [A0, B0, B1, A1], area)
		if inset.has(i):
			var back: Vector2 = -inset[i] * MOD_INSET
			# the core keeps its foundation at the outline up to the modules' bottom
			var zf := lo - 0.05
			_quad(st, [A0, B0, Vector3(bb.x, zf, bb.y), Vector3(a.x, zf, a.y)], [Vector2(0, 0), Vector2(L, 0), Vector2(L, zf - base), Vector2(0, zf - base)], Vector2(spec.wall, L), col, n)
			var a2 := a + back
			var b2 := bb + back
			A0 = Vector3(a2.x, zf, a2.y)
			B0 = Vector3(b2.x, zf, b2.y)
			A1 = Vector3(a2.x, top, a2.y)
			B1 = Vector3(b2.x, top, b2.y)
		_quad(st, [A0, B0, B1, A1], [Vector2(0, 0), Vector2(L, 0), Vector2(L, top - base), Vector2(0, top - base)], Vector2(spec.wall, L), col, n)
	# roof colour seen on the photo (tints the texture), alpha 1 marks a known colour
	var rc = b.get("roof_col")
	var roof_col := Color(rc[0], rc[1], rc[2], 1.0) if rc != null and mat != "" and trust_photo else Color(0.5, 0.5, 0.5, 0.0)
	var rb := RoofBuilder.new()
	rb.bf = self
	rb.st = st
	rb.roof_layer = layer
	rb.wall_layer = spec.wall
	rb.roof_col = roof_col
	rb.wall_col = Color(0, col.g, col.b, col.a)
	rb.base = base
	var f := RoofBuilder.frame(pts)
	rb.frame_f = f
	rb.photo = _roof_photo(b, roof, f, roof_col)
	var pitch: float = spec.pitch
	match roof:
		"gable":
			rb.gable(f, eave, pitch)
		"shed":
			rb.shed(f, eave, minf(pitch, 15.0))
		"butterfly":
			rb.butterfly(f, eave, 12.0, 1)
		"w":
			rb.butterfly(f, eave, 14.0, 2)
		"barrel", "dome":
			rb.barrel(f, eave)
		"sawtooth":
			rb.sawtooth(f, eave)
		"mansard":
			rb.mansard(f, eave)
		"hip", "pyramid":
			if rect >= 0.8:
				rb.hip(f, eave, pitch)
			else:
				var apex := Vector3(centre.x, eave + clampf(sqrt(area) * 0.35, 1.5, 6.0), centre.y)
				for i in pts.size():
					var a := pts[i]
					var bb := pts[(i + 1) % pts.size()]
					var A := Vector3(a.x, eave, a.y)
					var B := Vector3(bb.x, eave, bb.y)
					var nrm := (B - A).cross(apex - A).normalized()
					if nrm.y < 0.0:
						nrm = -nrm
					var L := a.distance_to(bb)
					if rb.photo >= 0:
						_tri(st, [A, B, apex], [RoofBuilder.photo_uv(f, A), RoofBuilder.photo_uv(f, B), RoofBuilder.photo_uv(f, apex)], Vector2(100 + rb.photo, -1.0), roof_col, nrm)
					else:
						_tri(st, [A, B, apex], [Vector2(0, 0), Vector2(L, 0), Vector2(L * 0.5, A.distance_to(apex))], Vector2(layer, -1.0), roof_col, nrm)
		_:
			# flat (laje): white membrane / green / gravel-bitumen inside a 60 cm parapet
			if layer in [Roof.SLATE, Roof.TILES]:
				layer = Roof.FLAT
			var poly := Geometry2D.triangulate_polygon(pts)
			for k in range(0, poly.size(), 3):
				var vs := []
				var uvs := []
				for q in [pts[poly[k]], pts[poly[k + 1]], pts[poly[k + 2]]]:
					vs.append(Vector3(q.x, eave + 0.05, q.y))
					uvs.append(RoofBuilder.photo_uv(f, vs[-1]) if rb.photo >= 0 else q)
				_tri(st, vs, uvs, Vector2(100 + rb.photo if rb.photo >= 0 else layer, -1.0), roof_col, Vector3.UP)
	count += 1


## The roof picture for a building, by rule: a flat roof gets a flat one, a pitched roof a pitched one; then the closest
## proportions (long / short side), size and, when the photo of this roof gave its colour, the closest colour. One of
## the five best by the building's id, so a row of equal houses does not repeat one picture. -1: none fits.
## Clean or worn: the richer the region (wealth), the more buildings get a clean roof from well-off places; houses,
## hotels and offices more often, sheds, garages and industry less. Which ones, is fixed by the building's id.
func _roof_photo(b: Dictionary, roof: String, f: Array, roof_col: Color) -> int:
	if photos.is_empty() or f.is_empty():
		return -1
	var flat := roof == "flat"
	var L: float = f[3] * 2.0
	var W: float = maxf(f[4] * 2.0, 1.0)
	var best := []
	var step := int(round(log(L / W) / 0.25))
	var w := clampf(wealth + float(RICH_KINDS.get(String(b.get("kind", "yes")), 0.0)), 0.0, 1.0)
	var rich := float(absi(hash(str(b.get("id", 0)) + "r")) % 1000) / 1000.0 < w
	var near := []
	for sv in ([1, 0] if rich else [0, 1]):
		for d in [0, -1, 1, -2, 2]:
			near.append_array(_photo_bins.get(Vector3i(1 if flat else 0, step + d, sv), []))
			if near.size() >= 12:
				break
		if not near.is_empty():
			break
	for i in near:
		var e: Dictionary = photos[i]
		# a picture stretched over more than twice its own size is only a blur: a big block keeps its own roof
		if L > float(e.L) * 2.0 or W > float(e.W) * 2.0:
			continue
		var sc :=absf(log((L / W) / (float(e.L) / float(e.W)))) * 2.0 + absf(log(L / float(e.L))) * 0.6
		if roof_col.a > 0.5:
			var c: Array = e.col
			sc += Vector3(roof_col.r - c[0], roof_col.g - c[1], roof_col.b - c[2]).length() * 3.0
		best.append([sc, i])
	if best.is_empty():
		return -1
	best.sort_custom(func(x, y): return x[0] < y[0])
	var k := absi(hash(b.get("id", 0))) % mini(5, best.size())
	return best[k][1]


## An artist model in place of the procedural house when one fits the footprint (see BuildingModels).
func _fit_model(b: Dictionary, pts: PackedVector2Array, area: float, spec: Dictionary, lo: float, hi: float, cell: Dictionary) -> bool:
	if models == null or models.empty() or not spec.windows or hi - lo > 2.5 or _rectangle(pts) < BuildingModels.MIN_RECT:
		return false
	var real: bool = b.get("height") != null or (b.get("levels") != null and float(b.get("levels")) >= 2.0)
	var h: float = float(spec.height)
	var fr: Array = BuildingModels.frame(_obb(pts))
	var kinds: Array = BuildingModels.kinds_for(String(b.get("kind", "yes")), h, area)
	var seed := hash(Vector2i(int(fr[0].x * 10), int(fr[0].y * 10)))
	var f: Dictionary = models.fit(kinds, fr[0], fr[1], fr[2], fr[3], h, real, lo - 0.25, seed)
	if f.is_empty():
		return false
	if not cell.has("models"):
		cell["models"] = {}
	if not cell.models.has(f.id):
		cell.models[f.id] = []
	cell.models[f.id].append(f.xform)
	fitted += 1
	return true


## Facade modules (BuildingModels.modules_for) along the walls of the exact outline: on each wall the model's bay
## repeated a whole number of times and stretched a little to its length, storeys stacked from the ground to the
## eave (the exact height). Long walls get the model's main facade (A, the entrance in the middle of the longest
## one), short walls its other side (B). Returns {wall index: outward normal} for the walls that got modules.
func _fit_modules(b: Dictionary, pts: PackedVector2Array, area: float, spec: Dictionary, lo: float, eave: float, cell: Dictionary) -> Dictionary:
	var out := {}
	if models == null or models.empty() or not spec.windows:
		return out
	# from the lowest ground of the outline (the street side on a slope); the uphill side buries its foot
	var z0 := lo - 0.05
	var H := eave - z0
	if H < 2.5:
		return out
	var kinds: Array = BuildingModels.kinds_for(String(b.get("kind", "yes")), float(spec.height), area)
	var id := models.modules_for(kinds, float(spec.floor_h), area, hash(Vector2i(int(pts[0].x * 10), int(pts[0].y * 10))))
	if id == "":
		return out
	var mod: Dictionary = models.cat[id].mod
	var ccw := _area(pts) > 0.0
	var longest := 0.0
	for i in pts.size():
		longest = maxf(longest, pts[i].distance_to(pts[(i + 1) % pts.size()]))
	for i in pts.size():
		var a := pts[i]
		var bb := pts[(i + 1) % pts.size()]
		var L := a.distance_to(bb)
		if L < 1.5:
			continue
		var side := "A" if (L >= longest * 0.5 and mod.has("A")) or not mod.has("B") else "B"
		if not mod.has(side) or models.part(id, side + "_g") == null:
			continue
		var P: Dictionary = mod[side].parts
		var bay := float(P.g[0])
		var n := maxi(1, roundi(L / bay))
		var sx := L / (n * bay)
		var g := float(P.g[1])
		var f := float(P.m[1]) if P.has("m") and models.part(id, side + "_m") != null else 0.0
		var t := float(P.t[1]) if P.has("t") and models.part(id, side + "_t") != null else 0.0
		var k := maxi(0, roundi((H - g - t) / f)) if f > 0.0 else 0
		var sy := H / (g + k * f + t)
		# a bay or storey stretched beyond this would no longer look like the model: plain wall there
		if sx < 0.7 or sx > 1.45 or sy < 0.7 or sy > 1.45:
			continue
		var d := (bb - a) / L
		var nrm := Vector2(d.y, -d.x) if ccw else Vector2(-d.y, d.x)
		var start := a
		# module axes: X along the wall, Y up, +Z out; walk the wall the way that keeps them right-handed
		if Vector3(d.x, 0, d.y).cross(Vector3.UP).dot(Vector3(nrm.x, 0, nrm.y)) < 0.0:
			start = bb
			d = -d
		var basis := Basis(Vector3(d.x, 0, d.y) * sx, Vector3(0, sy, 0), Vector3(nrm.x, 0, nrm.y))
		var door := side == "A" and is_equal_approx(L, longest) and P.has("d") and models.part(id, "A_d") != null
		for j in n:
			var o := start + d * (j * bay * sx)
			var y := z0
			_put(cell, id + "|" + (side + "_d" if door and j == n / 2 else side + "_g"), Transform3D(basis, Vector3(o.x, y, o.y)))
			y += g * sy
			for _s in k:
				_put(cell, id + "|" + side + "_m", Transform3D(basis, Vector3(o.x, y, o.y)))
				y += f * sy
			if t > 0.0:
				_put(cell, id + "|" + side + "_t", Transform3D(basis, Vector3(o.x, y, o.y)))
		out[i] = nrm
	if not out.is_empty():
		modded += 1
		if mod_spots.size() < 64:
			mod_spots.append(Vector3(pts[0].x, z0, pts[0].y))
	return out


func _put(cell: Dictionary, key: String, xf: Transform3D) -> void:
	if not cell.has("models"):
		cell["models"] = {}
	if not cell.models.has(key):
		cell.models[key] = []
	cell.models[key].append(xf)


## Height, roof and materials from the OSM type, size and how dense the neighbourhood is; the kind of wall then
## becomes one real material of the facade library (see _facade).
func _spec(b: Dictionary, area: float, dense: bool, h: int) -> Dictionary:
	var s := _spec_kind(b, area, dense, h)
	if not facades.is_empty():
		_facade(b, s)
	return s


## The real wall material for a building of this kind of wall. Clean or worn by how well-off the region is (wealth,
## with houses, hotels and offices more often clean, sheds and industry less); well-off shops, offices and hotels of
## plaster or concrete are sometimes clad in tiles or stone; some towers get a whole glass office front (windows
## included, so the shader draws none). Fixed per building by its id.
func _facade(b: Dictionary, s: Dictionary) -> void:
	var w0: int = s.wall
	if w0 < 0 or w0 >= FAC_CAT.size():
		return
	var cat: String = FAC_CAT[w0]
	var kind := String(b.get("kind", "yes"))
	var id := str(b.get("id", 0))
	var roll := func(salt: String) -> float: return float(absi(hash(id + salt)) % 1000) / 1000.0
	var w := clampf(wealth + float(RICH_KINDS.get(kind, 0.0)), 0.0, 1.0)
	var clean: bool = roll.call("f") < w
	var commercial := kind in ["office", "commercial", "retail", "hotel", "bank"]
	if cat in ["plaster", "concrete"]:
		if float(s.height) > 40.0 and (commercial or kind == "yes") and roll.call("g") < 0.15 + 0.35 * w:
			cat = "glass"
		elif clean and commercial and roll.call("c") < 0.35:
			cat = "cladding"
	var list: Array = _fac_bins.get("%s:%d" % [cat, 1 if clean else 0], [])
	if list.is_empty():
		list = _fac_bins.get("%s:%d" % [cat, 0 if clean else 1], [])
	if list.is_empty():
		return
	s.wall = 200 + int(list[absi(hash(id + "m")) % list.size()])
	if cat == "glass":
		s.windows = false


func _spec_kind(b: Dictionary, area: float, dense: bool, h: int) -> Dictionary:
	var r := func(k: int) -> float: return float((h >> k) & 255) / 255.0
	var kind: String = b.get("kind", "yes")
	var levels = b.get("levels")
	var s := {"windows": true, "floor_h": 2.9, "pitch": 42.0, "roof": "gable", "tint": r.call(0),
		"wall": Wall.PLASTER, "roof_layer": Roof.SLATE if r.call(8) < 0.8 else Roof.TILES}
	var rw: float = r.call(16)
	s.wall = Wall.STONE if rw < 0.3 else (Wall.SANDSTONE if rw < 0.45 else (Wall.BRICK if rw < 0.65 else Wall.PLASTER))
	var lv := 2.0
	# the real height (OSM height, or levels) wins over every rule: city blocks and towers keep their size
	var real_h = b.get("height")
	if real_h == null and levels != null and float(levels) >= 5.0:
		real_h = float(levels) * 3.3
	if real_h != null and float(real_h) >= 12.0 and not kind in ["industrial", "warehouse", "manufacture", "church", "cathedral"]:
		var hm := clampf(float(real_h), 12.0, 600.0)
		s.floor_h = 3.4
		s.roof = "flat"
		s.roof_layer = Roof.FLAT
		# mid-rise: brick and stone fronts; high-rise: concrete and rendered fronts
		if hm < 45.0:
			s.wall = Wall.BRICK if rw < 0.5 else (Wall.STONE if rw < 0.7 else Wall.PLASTER)
		else:
			s.wall = Wall.CONCRETE if rw < 0.6 else Wall.PLASTER
		s.height = hm
		return s
	if kind in ["shed", "garage", "garages", "hut", "carport", "roof"] or area < 35.0:
		s.merge({"windows": false, "wall": Wall.CORRUGATED if r.call(4) < 0.5 else Wall.CONCRETE,
			"roof_layer": Roof.SHEET, "pitch": 18.0}, true)
		s.height = 2.7
		return s
	if kind in ["industrial", "warehouse", "manufacture"] or (area > 1500.0 and not dense):
		s.merge({"windows": false, "wall": Wall.CORRUGATED if r.call(4) < 0.6 else Wall.CONCRETE,
			"roof": "flat", "roof_layer": Roof.SHEET if r.call(12) < 0.5 else Roof.FLAT}, true)
		s.height = 8.0 + r.call(20) * 3.0
		return s
	if kind in ["farm_auxiliary", "barn", "cowshed", "stable"] or (not dense and area > 300.0):
		s.merge({"windows": false, "wall": Wall.CORRUGATED if r.call(4) < 0.5 else Wall.STONE,
			"roof_layer": Roof.SHEET if r.call(12) < 0.6 else Roof.SLATE, "pitch": 22.0}, true)
		s.height = 6.0
		return s
	if kind in ["church", "chapel", "cathedral"]:
		s.merge({"wall": Wall.STONE, "roof_layer": Roof.SLATE, "pitch": 50.0, "windows": false}, true)
		s.height = 9.0 if kind == "chapel" else 14.0
		return s
	if kind in ["apartments", "school", "hospital", "office", "commercial", "retail", "hotel", "public", "civic"]:
		lv = 3.0 if kind in ["school", "retail"] else 4.0
		s.floor_h = 3.2
		s.roof = "flat" if area > 400.0 else "gable"
		if r.call(4) < 0.4:
			s.wall = Wall.CONCRETE
	elif dense:
		lv = 3.0
	if levels != null:
		lv = clampf(float(levels), 1.0, 120.0)
	elif real_h != null:
		lv = clampf(float(real_h) / s.floor_h, 1.0, 4.0)
	s.height = lv * s.floor_h + 0.3
	return s


func _quad(st: SurfaceTool, v: Array, uv: Array, uv2: Vector2, col: Color, n: Vector3) -> void:
	_tri(st, [v[0], v[1], v[2]], [uv[0], uv[1], uv[2]], uv2, col, n)
	_tri(st, [v[0], v[2], v[3]], [uv[0], uv[2], uv[3]], uv2, col, n)


func _tri(st: SurfaceTool, v: Array, uv: Array, uv2: Vector2, col: Color, n: Vector3) -> void:
	# front faces clockwise as seen from the normal side (Godot convention)
	var order := [0, 1, 2]
	if (v[1] - v[0]).cross(v[2] - v[0]).dot(n) > 0.0:
		order = [0, 2, 1]
	for k in order:
		st.set_normal(n)
		st.set_uv(uv[k])
		st.set_uv2(uv2)
		st.set_color(col)
		# real foundation / eave / floor height in metres for the facade shader (float, not clamped)
		st.set_custom(0, Color(col.g * 10.0, col.b * 40.0, col.r * 10.0, 0.0))
		st.add_vertex(v[k])
	tris += 1


func _occluder(cell: Dictionary, q: Array, area: float) -> void:
	if area < 40.0:
		return
	var i0: int = cell.occ_v.size()
	for v in q:
		cell.occ_v.append(v)
	cell.occ_i.append_array(PackedInt32Array([i0, i0 + 1, i0 + 2, i0, i0 + 2, i0 + 3]))


static func _outward(a: Vector2, b: Vector2, centre: Vector2) -> Vector3:
	var d := (b - a).normalized()
	var n := Vector2(d.y, -d.x)
	if n.dot((a + b) * 0.5 - centre) < 0.0:
		n = -n
	return Vector3(n.x, 0, n.y)


static func _area(p: PackedVector2Array) -> float:
	var s := 0.0
	for i in p.size():
		var a := p[i]
		var b := p[(i + 1) % p.size()]
		s += a.x * b.y - b.x * a.y
	return s * 0.5


## Drops nearly collinear vertices (OSM footprints often have them).
static func _simplify(p: PackedVector2Array) -> PackedVector2Array:
	var out := p
	var changed := true
	while changed and out.size() > 3:
		changed = false
		for i in out.size():
			var a := out[(i - 1 + out.size()) % out.size()]
			var b := out[i]
			var c := out[(i + 1) % out.size()]
			if absf((b - a).normalized().cross((c - b).normalized())) < 0.06:
				out.remove_at(i)
				changed = true
				break
	return out


## Area / oriented-bounding-box area (1 = perfect rectangle).
static func _rectangle(p: PackedVector2Array) -> float:
	var best := INF
	for i in p.size():
		var d := (p[(i + 1) % p.size()] - p[i]).normalized()
		var n := Vector2(-d.y, d.x)
		var a0 := INF
		var a1 := -INF
		var b0 := INF
		var b1 := -INF
		for q in p:
			a0 = minf(a0, q.dot(d))
			a1 = maxf(a1, q.dot(d))
			b0 = minf(b0, q.dot(n))
			b1 = maxf(b1, q.dot(n))
		best = minf(best, (a1 - a0) * (b1 - b0))
	return absf(_area(p)) / maxf(best, 0.01)
