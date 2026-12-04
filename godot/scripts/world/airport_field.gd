class_name AirportField
extends Node3D
## What makes the OpenStreetMap airports of the map look and work like airports (the pavement and its paint are
## RoadField's): runway numbers, edge / threshold / taxiway lights, aircraft parked on the aprons (the artists'
## models of assets/vehicles/sf), and the take-off position for the player's fighter.

const PARKED := ["civil_737_800", "civil_a320", "civil_atr72", "civil_erj145", "civil_citation", "civil_c172"]
const MAX_PARKED := 14

var terrain: Terrain3D
var runways: Array = []          # [{a, b (Vector2), width, ref}]
var parked := 0


func build(world: Dictionary, t: Terrain3D) -> void:
	terrain = t
	var white: Array[Vector3] = []
	var green: Array[Vector3] = []
	var red: Array[Vector3] = []
	var blue: Array[Vector3] = []
	var aprons: Array = []
	for w in world.get("aeroways", []):
		var pts := PackedVector2Array()
		for q in w.p:
			pts.append(Vector2(q[0], q[1]))
		if w.k == "runway" and pts.size() >= 2:
			var r := {"a": pts[0], "b": pts[pts.size() - 1], "width": float(w.width), "ref": String(w.get("ref") if w.get("ref") != null else "")}
			if (r.a as Vector2).distance_to(r.b) < 300.0:
				continue
			runways.append(r)
			_edges(pts, r.width * 0.5 + 1.0, 60.0, white)
			var d: Vector2 = ((r.b as Vector2) - r.a).normalized()
			var n := Vector2(-d.y, d.x)
			var k: float = -r.width * 0.5
			while k <= r.width * 0.5:
				green.append(_at(r.a + n * k, 0.5))
				red.append(_at(r.b + n * k, 0.5))
				k += 4.0
			_number(r.a, d, r.ref)
			_number(r.b, -d, r.ref)
		elif w.k in ["taxiway", "taxilane"]:
			_edges(pts, float(w.width) * 0.5 + 0.5, 40.0, blue)
		elif w.k == "apron" and pts.size() >= 3:
			aprons.append(pts)
	_lights(white, Color(1.0, 0.95, 0.8))
	_lights(green, Color(0.2, 1.0, 0.35))
	_lights(red, Color(1.0, 0.15, 0.1))
	_lights(blue, Color(0.2, 0.4, 1.0))
	_park(aprons)
	if not runways.is_empty() or parked > 0:
		print("AIRPORT pistas %d, pátios %d, aviões estacionados %d" % [runways.size(), aprons.size(), parked])


## Where a fighter lines up: at an end of the runway nearest `home` (within 8 km), looking as close to `toward` as
## the runway allows. {} when the map has no runway there.
func take_off(home: Vector3, toward: Vector3) -> Dictionary:
	var h := Vector2(home.x, home.z)
	var best := {}
	var bd := 8000.0
	for r in runways:
		var d := Geometry2D.get_closest_point_to_segment(h, r.a, r.b).distance_to(h)
		if d < bd:
			bd = d
			best = r
	if best.is_empty():
		return {}
	var a: Vector2 = best.a
	var b: Vector2 = best.b
	if (b - a).dot(Vector2(toward.x, toward.z)) < 0.0:
		a = best.b
		b = best.a
	var dir := (b - a).normalized()
	return {"start": _at(a + dir * 90.0, 0.12), "dir": Vector3(dir.x, 0, dir.y), "length": a.distance_to(b), "ref": best.ref}


func _at(p: Vector2, up: float) -> Vector3:
	var h := terrain.data.get_height(Vector3(p.x, 0, p.y))
	return Vector3(p.x, (0.0 if is_nan(h) else h) + up, p.y)


func _edges(pts: PackedVector2Array, off: float, step: float, out: Array[Vector3]) -> void:
	for i in pts.size() - 1:
		var d := pts[i + 1] - pts[i]
		var length := d.length()
		if length < 0.1:
			continue
		d /= length
		var n := Vector2(-d.y, d.x)
		var s := step * 0.5
		while s < length:
			out.append(_at(pts[i] + d * s + n * off, 0.45))
			out.append(_at(pts[i] + d * s - n * off, 0.45))
			s += step


func _lights(at: Array[Vector3], colour: Color) -> void:
	if at.is_empty():
		return
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.albedo_color = colour
	m.emission_enabled = true
	m.emission = colour
	m.emission_energy_multiplier = 4.0
	var s := SphereMesh.new()
	s.radius = 0.32
	s.height = 0.64
	s.radial_segments = 6
	s.rings = 3
	s.material = m
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = s
	mm.instance_count = at.size()
	for i in at.size():
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY, at[i]))
	var mi := MultiMeshInstance3D.new()
	mi.multimesh = mm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.visibility_range_end = 6000.0
	add_child(mi)


## The runway number at a threshold: its magnetic-free bearing / 10, read by who lands there (d points down the runway).
func _number(threshold: Vector2, d: Vector2, ref: String) -> void:
	var deg := fposmod(rad_to_deg(atan2(d.x, -d.y)), 360.0)
	var num := int(roundf(deg / 10.0))
	var text := "%02d" % (36 if num == 0 else num)
	var best := 90.0
	for part in ref.split("/", false):
		var diff := absf(wrapf(part.to_int() * 10.0 - deg, -180.0, 180.0))
		if part.to_int() > 0 and diff < best:
			best = diff
			text = part.strip_edges()
	var l := Label3D.new()
	l.text = text
	l.font_size = 192
	l.pixel_size = 0.085
	l.outline_size = 0
	l.modulate = Color(0.66, 0.66, 0.63)
	l.shaded = true
	l.double_sided = false
	add_child(l)
	l.global_transform = Transform3D(Basis(Vector3.UP, atan2(-d.x, -d.y)) * Basis(Vector3.RIGHT, -PI / 2), _at(threshold + d * 82.0, 0.3))


## Aircraft on the aprons in neat rows: fuselage square to the runway, wingtip to wingtip along it, every model whole
## inside the apron (nose, tail and both wingtips), never on a taxiway, a runway or the grass.
func _park(aprons: Array) -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var d := Vector2(1, 0)
	if not runways.is_empty():
		d = ((runways[0].b as Vector2) - runways[0].a).normalized()
	var n := Vector2(-d.y, d.x)
	var yaw := atan2(-d.y, d.x)                     # noses square to the runway (along n)
	var clear: Array = []                           # runway centre lines: keep 90 m off them
	for r in runways:
		clear.append([r.a, r.b, float(r.width) * 0.5 + 45.0])
	for pts in aprons:
		if parked >= MAX_PARKED:
			break
		var u0 := INF
		var u1 := -INF
		var v0 := INF
		var v1 := -INF
		for q in pts:
			u0 = minf(u0, (q as Vector2).dot(d))
			u1 = maxf(u1, (q as Vector2).dot(d))
			v0 = minf(v0, (q as Vector2).dot(n))
			v1 = maxf(v1, (q as Vector2).dot(n))
		var key: String = PARKED[rng.randi() % PARKED.size()]
		var size := minf(Aircraft._sf_size(key), 40.0)
		var span := size * 0.95
		var v := v0 + size * 0.5 + 6.0
		while v <= v1 - size * 0.5 - 6.0 and parked < MAX_PARKED:
			var u := u0 + span * 0.5 + 6.0
			while u <= u1 - span * 0.5 - 6.0 and parked < MAX_PARKED:
				var p := d * u + n * v
				if _fits(p, d * (span * 0.5 + 4.0), n * (size * 0.5 + 4.0), pts, clear):
					var path := "res://assets/vehicles/sf/%s.glb" % key
					if ResourceLoader.exists(path):
						var mdl := WarModel.make(path, size, 0.0, Color.WHITE, true)
						add_child(mdl)
						mdl.global_position = _at(p, 0.1)
						mdl.rotation.y = yaw
						parked += 1
						u += span + 12.0
						key = PARKED[rng.randi() % PARKED.size()]
						size = minf(Aircraft._sf_size(key), 40.0)
						span = size * 0.95
						continue
				u += 10.0
			v += 40.0 + 30.0


## The whole footprint (centre, four corners, the middle of each side) inside the apron and off the runways.
func _fits(p: Vector2, half_w: Vector2, half_l: Vector2, pts: PackedVector2Array, clear: Array) -> bool:
	for o in [Vector2.ZERO, half_w + half_l, half_w - half_l, -half_w + half_l, -half_w - half_l, half_w, -half_w, half_l, -half_l]:
		var q: Vector2 = p + o
		if not Geometry2D.is_point_in_polygon(q, pts):
			return false
		for c in clear:
			if Geometry2D.get_closest_point_to_segment(q, c[0], c[1]).distance_to(q) < c[2]:
				return false
	return true
