extends RefCounted
## Artist-made building and house models (godot/assets/buildings_models, built in the cloud by
## .github/workflows/buildings.yml) fitted to OSM footprints: the model whose kind, footprint and height come
## closest is turned along the footprint's long side and stretched to it, within limits that keep its windows
## and doors believable. Footprints no model fits keep the procedural building.

const DIR := "res://assets/buildings_models/"
const STRETCH := 0.28        # footprint stretch allowed per axis (±28 %)
const SKEW := 0.2            # extra stretch of one axis against the other (keeps proportions)
const MIN_RECT := 0.82       # footprint fill of its oriented rectangle (L / T / courtyard shapes keep the procedural)

var cat := {}                # id -> {kind, w, d, h, roof}
var by_kind := {}            # kind -> [id]
var _mesh := {}              # id -> Mesh (null when it failed to load)


func _init() -> void:
	var f := DIR + "catalog.json"
	if not FileAccess.file_exists(f):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(f))
	if not d is Dictionary:
		return
	cat = d
	for id in cat.keys():
		var k: String = cat[id].kind
		if not by_kind.has(k):
			by_kind[k] = []
		by_kind[k].append(id)


func empty() -> bool:
	return cat.is_empty()


func mesh(id: String) -> Mesh:
	if _mesh.has(id):
		return _mesh[id]
	var m: Mesh = null
	var ps := load(DIR + id + ".glb") as PackedScene
	if ps != null:
		var scene := ps.instantiate()
		var mi := _first_mesh(scene)
		if mi != null:
			m = mi.mesh
		scene.free()
	_mesh[id] = m
	return m


static func _first_mesh(n: Node) -> MeshInstance3D:
	if n is MeshInstance3D:
		return n
	for ch in n.get_children():
		var r := _first_mesh(ch)
		if r != null:
			return r
	return null


## Model kinds for an OSM building of this type and height (best first).
static func kinds_for(osm: String, h: float, area: float) -> Array:
	if h >= 70.0:
		return ["skyscraper"]
	if h >= 30.0:
		return ["office", "skyscraper"] if osm in ["office", "commercial"] else ["apartment", "office", "skyscraper"]
	match osm:
		"house", "detached", "semidetached_house", "bungalow", "cabin", "farm", "residential":
			return ["house"] if area < 400.0 else ["apartment", "townhouse"]
		"terrace":
			return ["townhouse"]
		"apartments", "dormitory":
			return ["townhouse", "apartment"] if h < 16.0 else ["apartment"]
		"commercial", "office", "bank", "hotel":
			return ["shop"] if h < 9.0 else ["office", "apartment"]
		"retail", "supermarket", "kiosk", "restaurant", "fuel":
			return ["shop"]
		"industrial", "warehouse", "manufacture", "hangar", "storage_tank":
			return ["warehouse"]
		"church", "chapel", "cathedral", "mosque", "temple", "school", "public", "civic", "townhall", "hospital":
			return ["civic"]
	if h < 10.0:
		return ["house"] if area < 300.0 else ["shop", "warehouse"]
	if h < 22.0:
		return ["townhouse", "apartment"]
	return ["apartment", "office"]


## The best model for an oriented footprint rectangle: long side L along dir, short side W, centre c, height h
## (real = from OSM height / levels, else a guess the model may override). Returns {id, xform} or {}.
func fit(kinds: Array, c: Vector2, dir: Vector2, L: float, W: float, h: float, real: bool, y: float, seed: int) -> Dictionary:
	var cands := []
	for k in kinds:
		for id in by_kind.get(k, []):
			var m: Dictionary = cat[id]
			var sx := L / maxf(float(m.w), 0.1)
			var sz := W / maxf(float(m.d), 0.1)
			if absf(log(sx)) > STRETCH * 1.15 or absf(log(sz)) > STRETCH * 1.15 or absf(log(sx / sz)) > SKEW:
				continue
			var sy := 1.0
			if real:
				sy = h / maxf(float(m.h), 0.1)
				if absf(log(sy)) > 0.35:
					continue
			elif float(m.h) < h * 0.6 or float(m.h) > h * 1.9:
				continue
			else:
				# a guessed height: keep the model's own storeys, only follow the footprint a little
				sy = clampf(sqrt(sx * sz), 0.85, 1.15)
			var score := absf(log(sx)) + absf(log(sz)) + absf(log(sy)) * 0.6 + kinds.find(k) * 0.15
			cands.append([score, id, Vector3(sx, sy, sz)])
	if cands.is_empty():
		return {}
	cands.sort_custom(func(a, b): return a[0] < b[0])
	# the few closest fits take turns, so a street of alike footprints does not repeat one model
	var pick: Array = cands[absi(seed) % mini(cands.size(), 4)]
	if mesh(pick[1]) == null:
		return {}
	var a := atan2(-dir.y, dir.x) + (PI if (seed >> 4) & 1 else 0.0)
	var basis := Basis(Vector3.UP, a) * Basis.from_scale(pick[2])
	return {"id": pick[1], "xform": Transform3D(basis, Vector3(c.x, y, c.y))}


## Oriented rectangle of a footprint: [centre, long-side direction, long side, short side].
static func frame(obb: PackedVector2Array) -> Array:
	var e0 := obb[1] - obb[0]
	var e1 := obb[3] - obb[0]
	var c := (obb[0] + obb[2]) * 0.5
	if e0.length() >= e1.length():
		return [c, e0.normalized(), e0.length(), e1.length()]
	return [c, e1.normalized(), e1.length(), e0.length()]
