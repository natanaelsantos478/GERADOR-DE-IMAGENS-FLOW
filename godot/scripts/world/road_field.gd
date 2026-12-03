class_name RoadField
extends Node3D
## Roads, sidewalks with curbs, crossings and airport surfaces from world.json, draped on the relief every ~3 m,
## one mesh per 256 m cell. Widths, surface, sidewalks and paint come from the site parameters (OSM + photo).
## Layers (tools/godot/material_arrays.py ROAD): 0 asphalt, 1 gravel, 2 dirt, 3 grass, 4 paving, 5 concrete.

const CELL := 256.0
const STEP := 3.0
const FAR := 3500.0
const LAYER := {"paved": 0, "gravel": 1, "dirt": 2, "grass": 3}
# paint flags read by road.gdshader
const F_DASH := 1
const F_SOLID := 2
const F_EDGE := 4
const F_ZEBRA := 8
const F_RUNWAY := 16
const F_TAXI := 32
const F_LANES := 64
const CURB := 0.15

var terrain: Terrain3D
var count := 0
var sidewalks := 0
var crossings := 0
var _cells := {}
var _used := {}
var _segs := []      # [a, b, width, road] of paved roads, for snapping crossings


# Streets are cut into the relief itself before the terrain is built (grade): the ground under a street and its
# sidewalks is the street's own smoothed long profile, blending back into the natural ground over GRADE_FALL. The road
# mesh then lies on that ground, so there is one ground: no terrain poking through the asphalt, tanks on the road.
const GRADE_FALL := 6.0
const GRADE_STEP := 10.0
const GRADE_SKIP := ["footway", "path", "steps", "cycleway", "bridleway", "track"]
const TILE := 256
static var paved := PackedByteArray()   # GRID x GRID, 1 where the ground is a graded street
static var paved_n := 0
static var paved_vs := 1.0
static var paved_origin := 0.0


## Under a graded street (sidewalks included)?
static func is_paved(x: float, z: float) -> bool:
	if paved_n == 0:
		return false
	var gx := int(roundf((x - paved_origin) / paved_vs))
	var gz := int(roundf((z - paved_origin) / paved_vs))
	if gx < 0 or gz < 0 or gx >= paved_n or gz >= paved_n:
		return false
	return paved[gz * paved_n + gx] == 1


static func _sample(h: PackedFloat32Array, n: int, vs: float, origin: float, p: Vector2) -> float:
	var fx := clampf((p.x - origin) / vs, 0.0, n - 1.001)
	var fz := clampf((p.y - origin) / vs, 0.0, n - 1.001)
	var x := int(fx)
	var z := int(fz)
	var tx := fx - x
	var tz := fz - z
	var i := z * n + x
	return lerpf(lerpf(h[i], h[i + 1], tx), lerpf(h[i + n], h[i + n + 1], tx), tz)


## Writes the graded streets into the height data h (n x n, vertex spacing vs, first vertex at origin on both axes).
static func grade(h: PackedFloat32Array, n: int, vs: float, origin: float, world: Dictionary) -> int:
	var t0 := Time.get_ticks_msec()
	var tiles := {}
	var smooth := int(roundf(20.0 / GRADE_STEP))
	var nroads := 0
	for r in world.get("roads", []):
		if r.tunnel or r.bridge or String(r["class"]) in GRADE_SKIP:
			continue
		var line := resample(r.p, GRADE_STEP)
		if line.size() < 2:
			continue
		var w: float = clampf(r.width, 1.5, 30.0)
		var core := w * 0.5 + vs * 0.5
		if String(r.get("sidewalk", "none")) != "none":
			core += clampf(r.get("sidewalk_w", 1.8), 1.0, 4.0)
		var ys := PackedFloat32Array()
		for q in line:
			ys.append(_sample(h, n, vs, origin, q))
		# long profile smoothed over +-20 m: bumps of the relief model are not kept on a street
		var sm := PackedFloat32Array()
		sm.resize(ys.size())
		for i in ys.size():
			var acc := 0.0
			var cnt := 0
			for k in range(maxi(0, i - smooth), mini(ys.size(), i + smooth + 1)):
				acc += ys[k]
				cnt += 1
			sm[i] = acc / cnt
		var reach := core + GRADE_FALL
		for i in line.size() - 1:
			var a := line[i]
			var b := line[i + 1]
			var seg := [a, b, sm[i], sm[i + 1], core, w]
			var lo := Vector2i(floori((minf(a.x, b.x) - reach - origin) / vs), floori((minf(a.y, b.y) - reach - origin) / vs))
			var hi := Vector2i(ceili((maxf(a.x, b.x) + reach - origin) / vs), ceili((maxf(a.y, b.y) + reach - origin) / vs))
			for ty in range(maxi(lo.y, 0) / TILE, mini(hi.y, n - 1) / TILE + 1):
				for tx in range(maxi(lo.x, 0) / TILE, mini(hi.x, n - 1) / TILE + 1):
					var tk := Vector2i(tx, ty)
					if not tiles.has(tk):
						tiles[tk] = []
					tiles[tk].append(seg)
		nroads += 1
	paved = PackedByteArray()
	paved.resize(n * n)
	paved_n = n
	paved_vs = vs
	paved_origin = origin
	var key := PackedFloat32Array()
	var tgt := PackedFloat32Array()
	key.resize(TILE * TILE)
	tgt.resize(TILE * TILE)
	var touched := 0
	for tk in tiles:
		var gx0: int = tk.x * TILE
		var gz0: int = tk.y * TILE
		key.fill(INF)
		for seg in tiles[tk]:
			var a: Vector2 = seg[0]
			var b: Vector2 = seg[1]
			var core: float = seg[4]
			# inside a street the widest street wins (key -width), outside the nearest one (key = distance)
			var inside_key: float = -1.0 - float(seg[5])
			var reach := core + GRADE_FALL
			var ab := b - a
			var l2 := maxf(ab.length_squared(), 0.0001)
			var x0 := maxi(floori((minf(a.x, b.x) - reach - origin) / vs), gx0)
			var x1 := mini(ceili((maxf(a.x, b.x) + reach - origin) / vs), mini(gx0 + TILE, n) - 1)
			var z0 := maxi(floori((minf(a.y, b.y) - reach - origin) / vs), gz0)
			var z1 := mini(ceili((maxf(a.y, b.y) + reach - origin) / vs), mini(gz0 + TILE, n) - 1)
			for gz in range(z0, z1 + 1):
				var pz := origin + gz * vs
				var row := (gz - gz0) * TILE - gx0
				for gx in range(x0, x1 + 1):
					var p := Vector2(origin + gx * vs, pz)
					var t := clampf((p - a).dot(ab) / l2, 0.0, 1.0)
					var d := p.distance_to(a + ab * t) - core
					if d > GRADE_FALL:
						continue
					var k := inside_key if d <= 0.0 else d
					var li := row + gx
					if k < key[li]:
						key[li] = k
						tgt[li] = lerpf(seg[2], seg[3], t)
		for li in TILE * TILE:
			var k := key[li]
			if k == INF:
				continue
			var gi := (gz0 + li / TILE) * n + gx0 + li % TILE
			if k < 0.0:
				h[gi] = tgt[li]
				paved[gi] = 1
			else:
				h[gi] = lerpf(tgt[li], h[gi], smoothstep(0.0, GRADE_FALL, k))
			touched += 1
	print("GRADE streets ", nroads, " vertices ", touched, " ", Time.get_ticks_msec() - t0, " ms")
	return touched


func build_all(world: Dictionary, t: Terrain3D) -> void:
	terrain = t
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/road.gdshader")
	mat.set_shader_parameter("alb", load("res://assets/buildings/road_alb.png"))
	mat.set_shader_parameter("nrm", load("res://assets/buildings/road_nrm.png"))
	var roads: Array = world.get("roads", [])
	roads.sort_custom(func(a, b): return a.width < b.width)
	for r in roads:
		if r.tunnel or r.bridge or (r["class"] in ["footway", "path", "steps", "cycleway", "bridleway"] and r.width < 1.6):  # bridges: BridgeField
			continue
		_road(r)
	for n in world.get("nodes", []):
		if n.k == "zebra":
			_crossing(Vector2(n.p[0], n.p[1]))
	for a in world.get("aeroways", []):
		_aeroway(a)
	for c in _cells.keys():
		if not _used.has(c):
			continue
		var st: SurfaceTool = _cells[c]
		st.generate_tangents()
		var mi := MeshInstance3D.new()
		mi.mesh = st.commit()
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.visibility_range_end = FAR
		add_child(mi)
	print("ROADS ", count, " sidewalks ", sidewalks, " crossings ", crossings, " cells ", _cells.size())


func _st(p: Vector2) -> Array:
	var c := Vector2i(floori(p.x / CELL), floori(p.y / CELL))
	if not _cells.has(c):
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		_cells[c] = st
	return [_cells[c], c]


func _h(p: Vector2) -> float:
	return terrain.data.get_height(Vector3(p.x, 0, p.y))


static func resample(pts: Array, step: float) -> PackedVector2Array:
	var line := PackedVector2Array()
	for i in pts.size() - 1:
		var a := Vector2(pts[i][0], pts[i][1])
		var b := Vector2(pts[i + 1][0], pts[i + 1][1])
		var n := maxi(1, int(ceil(a.distance_to(b) / step)))
		for k in n:
			line.append(a.lerp(b, float(k) / n))
	line.append(Vector2(pts[pts.size() - 1][0], pts[pts.size() - 1][1]))
	return line


## A strip between two lateral offsets of a line. heights: callable(centre_y, edge_ground_y) -> y.
## UV.x = 0..1 across the strip, UV.y = metres along; UV2 = (layer, flags); COLOR.r = strip width / 20, g = lanes / 10.
func _strip(line: PackedVector2Array, off0: float, off1: float, lift: float, layer: int, flags: int, lanes: float,
		fixed_y := NAN, bridge := false) -> void:
	var sc := _st(line[0])
	var st: SurfaceTool = sc[0]
	var c: Vector2i = sc[1]
	var w := absf(off1 - off0)
	var y_a := _h(line[0])
	var y_b := _h(line[line.size() - 1])
	var along := 0.0
	var prev := []
	for i in line.size():
		var p := line[i]
		var d := (line[mini(i + 1, line.size() - 1)] - line[maxi(i - 1, 0)]).normalized()
		var nrm2 := Vector2(-d.y, d.x)
		var p0 := p + nrm2 * off0
		var p1 := p + nrm2 * off1
		var y0: float
		var y1: float
		if not is_nan(fixed_y):
			y0 = fixed_y
			y1 = fixed_y
		elif bridge:
			y0 = lerpf(y_a, y_b, float(i) / maxf(line.size() - 1, 1)) + 0.6
			y1 = y0
		else:
			var yc := _h(p)
			y0 = maxf(_h(p0), yc - 0.3)
			y1 = maxf(_h(p1), yc - 0.3)
		if is_nan(y0) or is_nan(y1):
			return
		var A := Vector3(p0.x, y0 + lift, p0.y)
		var B := Vector3(p1.x, y1 + lift, p1.y)
		if i > 0:
			along += line[i].distance_to(line[i - 1])
			_quad(st, prev[0], prev[1], B, A, prev[2], along, layer, flags, w, lanes)
			_used[c] = true
		prev = [A, B, along]


func _quad(st: SurfaceTool, a0: Vector3, b0: Vector3, b1: Vector3, a1: Vector3, v0: float, v1: float,
		layer: int, flags: int, w: float, lanes: float) -> void:
	var n := (b0 - a0).cross(a1 - a0).normalized()
	if n.y < 0.0:
		n = -n
	var vs := [a0, b0, b1, a0, b1, a1]
	var uvs := [Vector2(0, v0), Vector2(1, v0), Vector2(1, v1), Vector2(0, v0), Vector2(1, v1), Vector2(0, v1)]
	for tri in [[0, 1, 2], [3, 4, 5]]:
		var a: Vector3 = vs[tri[0]]
		var o := [0, 1, 2] if (vs[tri[1]] - a).cross(vs[tri[2]] - a).dot(n) < 0.0 else [0, 2, 1]
		for k in o:
			st.set_normal(n)
			st.set_uv(uvs[tri[k]])
			st.set_uv2(Vector2(layer, flags))
			st.set_color(Color(w / 20.0, lanes / 10.0, 0, 0))
			st.add_vertex(vs[tri[k]])


func _road(r: Dictionary) -> void:
	var line := resample(r.p, STEP)
	if line.size() < 2:
		return
	var w: float = clampf(r.width, 1.5, 30.0)
	var layer: int = LAYER.get(r.surface, 0)
	var flags := 0
	if layer == 0:
		if r.get("centre") == "dashed":
			flags |= F_DASH
		elif r.get("centre") == "solid":
			flags |= F_SOLID
		if r.get("edge", false):
			flags |= F_EDGE
		var lanes = r.get("lanes")
		if lanes != null and lanes >= 2 and r.get("oneway", false):
			flags |= F_LANES
	var lanes_n: float = r.get("lanes") if r.get("lanes") != null else 0.0
	var lift := 0.04 + w * 0.002      # on the graded ground; wider roads slightly above narrower ones at junctions
	_strip(line, -w * 0.5, w * 0.5, lift, layer, flags, lanes_n, NAN, r.bridge)
	if layer == 0:
		for i in line.size() - 1:
			_segs.append([line[i], line[i + 1], w])
			_grid_add(_segs.size() - 1, line[i], line[i + 1])
	# sidewalks: paving 15 cm above the road with a concrete curb face
	var side: String = r.get("sidewalk", "none")
	if side != "none" and not r.bridge:
		var sw: float = clampf(r.get("sidewalk_w", 1.8), 1.0, 4.0)
		for s in ([-1.0, 1.0] if side == "both" else ([1.0] if side == "left" else [-1.0])):
			var e: float = s * w * 0.5
			_strip(line, e, e + s * sw, lift + CURB, 4, 0, 0.0)
			_curb(line, e, lift, s)
			sidewalks += 1
	count += 1


## Vertical curb face along the road edge, from road level up to the sidewalk.
func _curb(line: PackedVector2Array, off: float, lift: float, s: float) -> void:
	var sc := _st(line[0])
	var st: SurfaceTool = sc[0]
	var along := 0.0
	var prev := []
	for i in line.size():
		var p := line[i]
		var d := (line[mini(i + 1, line.size() - 1)] - line[maxi(i - 1, 0)]).normalized()
		var q := p + Vector2(-d.y, d.x) * off
		var y := maxf(_h(q), _h(p) - 0.3)
		if is_nan(y):
			return
		var lo := Vector3(q.x, y + lift - 0.05, q.y)
		var hi := Vector3(q.x, y + lift + CURB, q.y)
		if i > 0:
			along += line[i].distance_to(line[i - 1])
			var n := Vector3(-d.y, 0, d.x) * -s
			var vs := [prev[0], lo, hi, prev[0], hi, prev[1]]
			var uvs := [Vector2(0, prev[2]), Vector2(0, along), Vector2(1, along), Vector2(0, prev[2]), Vector2(1, along), Vector2(1, prev[2])]
			for tri in [[0, 1, 2], [3, 4, 5]]:
				var a: Vector3 = vs[tri[0]]
				var o := [0, 1, 2] if (vs[tri[1]] - a).cross(vs[tri[2]] - a).dot(n) < 0.0 else [0, 2, 1]
				for k in o:
					st.set_normal(n)
					st.set_uv(uvs[tri[k]])
					st.set_uv2(Vector2(5, 0))
					st.set_color(Color(0.01, 0, 0, 0))
					st.add_vertex(vs[tri[k]])
		prev = [lo, hi, along]


## Zebra crossing at an OSM crossing node: stripes across the nearest paved road, 4 m wide.
func _crossing(p: Vector2) -> void:
	var best := INF
	var seg := []
	for i in _grid_near(p, 6.0):
		var s: Array = _segs[i]
		var q := Geometry2D.get_closest_point_to_segment(p, s[0], s[1])
		var d := q.distance_to(p)
		if d < best:
			best = d
			seg = [q, (s[1] - s[0]).normalized(), s[2]]
	if best > 6.0 or seg.is_empty():
		return
	var q: Vector2 = seg[0]
	var d: Vector2 = seg[1]
	var w: float = seg[2]
	var n := Vector2(-d.y, d.x)
	var line := PackedVector2Array([q - n * w * 0.5, q + n * w * 0.5])
	_strip(line, -2.0, 2.0, 0.04 + w * 0.002 + 0.015, 0, F_ZEBRA, 0.0)
	crossings += 1


func _aeroway(a: Dictionary) -> void:
	var k: String = a.k
	if k in ["runway", "taxiway", "taxilane", "stopway"]:
		var line := resample(a.p, 6.0)
		var w: float = a.width
		var flags := F_RUNWAY if k == "runway" else F_TAXI
		_strip(line, -w * 0.5, w * 0.5, 0.12, 5 if String(a.surface) == "concrete" else 0, flags, 0.0)
	elif k == "apron" and a.p.size() >= 3:
		var pts := PackedVector2Array()
		for q in a.p:
			pts.append(Vector2(q[0], q[1]))
		var tri := Geometry2D.triangulate_polygon(pts)
		var sc := _st(pts[0])
		var st: SurfaceTool = sc[0]
		for i in range(0, tri.size(), 3):
			for j in [0, 2, 1]:
				var q := pts[tri[i + j]]
				st.set_normal(Vector3.UP)
				st.set_uv(q / 20.0)
				st.set_uv2(Vector2(5, 0))
				st.set_color(Color(0.05, 0, 0, 0))
				st.add_vertex(Vector3(q.x, _h(q) + 0.1, q.y))
		_used[sc[1]] = true


const SEG_CELL := 32.0
var _seg_grid := {}          # Vector2i -> [segment index]: nearest-road lookups stay fast in big cities


func _grid_add(i: int, a: Vector2, b: Vector2) -> void:
	var lo := Vector2i(floori(minf(a.x, b.x) / SEG_CELL), floori(minf(a.y, b.y) / SEG_CELL))
	var hi := Vector2i(floori(maxf(a.x, b.x) / SEG_CELL), floori(maxf(a.y, b.y) / SEG_CELL))
	for y in range(lo.y, hi.y + 1):
		for x in range(lo.x, hi.x + 1):
			var c := Vector2i(x, y)
			if not _seg_grid.has(c):
				_seg_grid[c] = []
			_seg_grid[c].append(i)


## Indices of the segments that may lie within r of p.
func _grid_near(p: Vector2, r: float) -> Array:
	var out := {}
	var lo := Vector2i(floori((p.x - r) / SEG_CELL), floori((p.y - r) / SEG_CELL))
	var hi := Vector2i(floori((p.x + r) / SEG_CELL), floori((p.y + r) / SEG_CELL))
	for y in range(lo.y, hi.y + 1):
		for x in range(lo.x, hi.x + 1):
			for i in _seg_grid.get(Vector2i(x, y), []):
				out[i] = true
	return out.keys()
