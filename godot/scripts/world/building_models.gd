extends RefCounted
## Artist-made building and house models (godot/assets/buildings_models, built in the cloud by
## .github/workflows/buildings.yml) fitted to OSM footprints:
##  - style follows the map's region (models of that part of the world first, then its neighbours);
##  - the building keeps the exact OSM outline: a whole model goes only on a rectangular footprint, only a model
##    that fills its own rectangle, scaled exactly to that rectangle (and to the real height when known), within
##    limits that keep its windows and doors believable;
##  - every other footprint (L / T / courtyard / curved outlines, odd sizes) is built from a model's facade
##    modules (tools/models/predios/modulos.py): its bays repeated along each wall of the exact outline, its
##    storeys stacked to the exact height, on the procedural core and roof.

const DIR := "res://assets/buildings_models/"
const STRETCH := 0.28        # footprint stretch allowed per axis (±28 %)
const SKEW := 0.2            # extra stretch of one axis against the other (keeps proportions)
const MIN_RECT := 0.93       # footprint fill of its oriented rectangle (L / T / courtyard shapes keep the procedural)
const MODEL_FILL := 0.9      # the model must cover its own rectangle seen from above (no recesses, no L shapes)

# where a region has no model of a kind, its neighbours in style lend theirs (never a far-off style)
const NEAR := {
	"north_america": ["western_europe"],
	"western_europe": ["mediterranean", "north_america"],
	"eastern_europe": ["western_europe"],
	"mediterranean": ["western_europe", "middle_east"],
	"middle_east": ["africa", "mediterranean", "south_asia"],
	"africa": ["middle_east"],
	"south_asia": ["middle_east"],
	"east_asia": [],
	"latin_america": ["mediterranean"],
}
# modern towers, offices and sheds look alike everywhere: any region may lend them last
const GLOBAL_KINDS := ["skyscraper", "office", "warehouse"]

var cat := {}                # id -> {kind, region, w, d, h, fill, roof}
var by_kind := {}            # "region/kind" -> [id] (whole models: fill their rectangle)
var all_by_kind := {}        # "region/kind" -> [id] (every model: facade modules)
var region := "north_america"
var _mesh := {}              # id -> {node name: Mesh} ("whole", "A_g", ...)


func _init() -> void:
	var f := DIR + "catalog.json"
	if not FileAccess.file_exists(f):
		return
	var d = JSON.parse_string(FileAccess.get_file_as_string(f))
	if not d is Dictionary:
		return
	for id in d.keys():
		var m: Dictionary = d[id]
		cat[id] = m
		var k: String = String(m.get("region", "north_america")) + "/" + String(m.kind)
		if not all_by_kind.has(k):
			all_by_kind[k] = []
		all_by_kind[k].append(id)
		# whole models only where they fill their rectangle; every model lends its facade modules
		if float(m.get("fill", 0.0)) < MODEL_FILL:
			continue
		if not by_kind.has(k):
			by_kind[k] = []
		by_kind[k].append(id)


## Building style region of a place (rough boxes by latitude / longitude, as the map packs carry no country).
static func region_at(lat: float, lon: float) -> String:
	if lon < -30.0:
		return "north_america" if lat > 30.0 or (lat > 24.0 and lon < -100.0) else "latin_america"
	if lat > 35.0 and lon < 20.0:
		return "mediterranean" if lat < 44.0 and lon > -10.0 else "western_europe"
	if lat > 44.0 and lon < 180.0 and lon >= 20.0:
		return "eastern_europe"
	if lat > 36.0 and lat <= 44.0 and lon >= 20.0 and lon < 30.0:
		return "mediterranean"
	if lat > 36.0 and lon >= 50.0 and lon < 90.0:
		return "eastern_europe"       # Caucasus / Central Asia: Soviet blocks and houses
	if lat > 12.0 and lat <= 44.0 and lon >= -17.0 and lon < 63.0:
		return "middle_east"           # North Africa, Levant, Arabia, Iran
	if lat <= 15.0 and lon >= -20.0 and lon < 52.0:
		return "africa"
	if lon >= 60.0 and lon < 92.0:
		return "south_asia"
	if lon >= 92.0 and lat > -12.0:
		return "east_asia"
	return "western_europe"         # Australia, New Zealand


## Model ids of a kind for this region: its own, then its neighbours', then (modern kinds) any region.
func ids(kind: String) -> Array:
	var own: Array = by_kind.get(region + "/" + kind, [])
	if not own.is_empty():
		return own
	for r in NEAR.get(region, []):
		var near: Array = by_kind.get(r + "/" + kind, [])
		if not near.is_empty():
			return near
	if kind in GLOBAL_KINDS:
		var all := []
		for k in by_kind.keys():
			if k.ends_with("/" + kind):
				all.append_array(by_kind[k])
		return all
	return []


func empty() -> bool:
	return cat.is_empty()


## The whole model.
func mesh(id: String) -> Mesh:
	var p := _parts_of(id)
	if p.has("whole"):
		return p["whole"]
	return p.values()[0] if not p.is_empty() else null


## One facade module of a model ("A_g", "A_m", "A_t", "A_d", "B_g", ...), null when it has none.
func part(id: String, name: String) -> Mesh:
	return _parts_of(id).get(name)


func _parts_of(id: String) -> Dictionary:
	if _mesh.has(id):
		return _mesh[id]
	var out := {}
	var ps := load(DIR + id + ".glb") as PackedScene
	if ps != null:
		var scene := ps.instantiate()
		_collect(scene, out)
		scene.free()
	_mesh[id] = out
	return out


static func _collect(n: Node, out: Dictionary) -> void:
	if n is MeshInstance3D and n.mesh != null:
		out[String(n.name).get_slice(".", 0)] = n.mesh
	for ch in n.get_children():
		_collect(ch, out)


## A model whose facade modules suit a building of these kinds, storey height and footprint area (best few take
## turns by seed). Returns its id or "".
func modules_for(kinds: Array, floor_h: float, area: float, seed: int) -> String:
	var cands := []
	for k in kinds:
		for id in ids_any(k):
			var m: Dictionary = cat[id]
			var mod = m.get("mod")
			if not mod is Dictionary or mod.is_empty():
				continue
			var side: Dictionary = mod.get("A", mod.get("B", {}))
			var fl := float(side.get("floor", 0.0))
			var score := kinds.find(k) * 0.25
			if fl > 0.0:
				score += absf(log(fl / maxf(floor_h, 2.0)))
			if k in ["house", "townhouse", "shop"]:
				score += absf(log(float(m.w) * float(m.d) / maxf(area, 10.0))) * 0.3
			cands.append([score, id])
	if cands.is_empty():
		return ""
	cands.sort_custom(func(a, b): return a[0] < b[0])
	return cands[absi(seed) % mini(cands.size(), 4)][1]


## Like ids(), but also the models that do not fill their rectangle (their facades are still good modules).
func ids_any(kind: String) -> Array:
	var own: Array = all_by_kind.get(region + "/" + kind, [])
	if not own.is_empty():
		return own
	for r in NEAR.get(region, []):
		var near: Array = all_by_kind.get(r + "/" + kind, [])
		if not near.is_empty():
			return near
	if kind in GLOBAL_KINDS:
		var all := []
		for k in all_by_kind.keys():
			if k.ends_with("/" + kind):
				all.append_array(all_by_kind[k])
		return all
	return []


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
		for id in ids(k):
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
