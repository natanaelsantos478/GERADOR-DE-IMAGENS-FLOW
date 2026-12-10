extends Node3D
## Wildfire in the woods of the battle: a strong blast among trees sets them alight and the fire walks from tree to
## tree, more with the wind and in a dry climate, less under rain. A tree burns for half a minute to a minute, then
## is gone and leaves the ground blackened. What burned goes back to the campaign (result) and comes back with the
## next battle there (apply_burned). Flames and smoke: the fx flipbooks of assets/fx (used as they are).

const FLAME := "res://assets/fx/flame02_16x4.png"
const SMOKE := "res://assets/fx/kenney_black_smoke_4x4.png"
const MAX_BURNING := 140
const STEP := 0.5               # seconds between spreading rounds
const REACH := 9.0              # metres a fire jumps to the next tree
const CELL := 25.0              # burned ground is recorded in 25 m cells
# chance a burning tree lights a neighbour per round, by climate (dry country burns fast)
const DRY := {"arid": 0.30, "mediterranean": 0.28, "temperate": 0.16, "boreal": 0.18, "tropical": 0.10, "polar": 0.04}

var trees                       # TreeField
var terrain: Terrain3D
var burning: Array = []         # [{pos, left, flame, smoke, light}]
var burned := {}                # Vector2i (25 m cell) -> true
var _lit := {}                  # tree position key -> true (burning or burned: not lit twice)
var _wind := Vector2.ZERO
var _spread := 0.15
var _t := 0.0
var _rng := RandomNumberGenerator.new()
var _flame_tex: Texture2D
var _smoke_tex: Texture2D
var _scorch_tex: Texture2D


func setup(pack: BattlePack, t: Terrain3D, tree_field) -> void:
	terrain = t
	trees = tree_field
	_rng.seed = hash(pack.meta.get("session", "fire"))
	var a := _rng.randf() * TAU
	_wind = Vector2(cos(a), sin(a))
	var rain := float(pack.meta.get("weather", {}).get("rain", 0.0))
	_spread = float(DRY.get(pack.biome, 0.15)) * (1.0 - 0.75 * clampf(rain, 0.0, 1.0))
	_flame_tex = load(FLAME) if ResourceLoader.exists(FLAME) else null
	_smoke_tex = load(SMOKE) if ResourceLoader.exists(SMOKE) else null
	var g := Gradient.new()
	g.set_color(0, Color(0.03, 0.025, 0.02, 0.85))
	g.set_color(1, Color(0.05, 0.04, 0.03, 0.0))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 64
	gt.height = 64
	_scorch_tex = gt


static func _key(p: Vector3) -> Vector2i:
	return Vector2i(roundi(p.x * 2.0), roundi(p.z * 2.0))


## A blast at p: the trees within r catch fire with some chance (the stronger the drier).
func ignite_near(p: Vector3, r: float) -> void:
	if trees == null:
		return
	for o in trees.trees_near(p, maxf(r, 4.0)):
		if _rng.randf() < 0.35 + _spread:
			_light(o)


func _light(o: Vector3) -> void:
	var k := _key(o)
	if _lit.has(k) or burning.size() >= MAX_BURNING:
		return
	_lit[k] = true
	var e := {"pos": o, "left": _rng.randf_range(35.0, 70.0), "flame": null, "smoke": null, "light": null}
	if _flame_tex:
		var f := Sprite3D.new()
		f.texture = _flame_tex
		f.hframes = 16
		f.vframes = 4
		f.billboard = BaseMaterial3D.BILLBOARD_FIXED_Y
		f.shaded = false
		f.pixel_size = 0.09
		f.modulate = Color(1.4, 1.1, 0.8)
		f.position = o + Vector3(0, 4.0, 0)
		f.frame = _rng.randi() % 64
		add_child(f)
		e.flame = f
	if _smoke_tex:
		var s := Sprite3D.new()
		s.texture = _smoke_tex
		s.hframes = 4
		s.vframes = 4
		s.billboard = BaseMaterial3D.BILLBOARD_ENABLED
		s.pixel_size = 0.12
		s.modulate = Color(0.25, 0.23, 0.22, 0.75)
		s.position = o + Vector3(_wind.x * 4.0, 14.0, _wind.y * 4.0)
		add_child(s)
		e.smoke = s
	if burning.size() < 16:
		var l := OmniLight3D.new()
		l.light_color = Color(1.0, 0.55, 0.2)
		l.light_energy = 3.0
		l.omni_range = 22.0
		l.position = o + Vector3(0, 3.0, 0)
		add_child(l)
		e.light = l
	burning.append(e)


func _process(dt: float) -> void:
	if burning.is_empty():
		return
	for e in burning:
		if e.flame:
			e.flame.frame = (e.flame.frame + 1) % 64
		if e.smoke and Engine.get_process_frames() % 4 == 0:
			e.smoke.frame = (e.smoke.frame + 1) % 16
		if e.light:
			e.light.light_energy = 2.4 + _rng.randf() * 1.4
	_t += dt
	if _t < STEP:
		return
	var step := _t
	_t = 0.0
	var done := []
	for e in burning:
		e.left -= step
		# the fire jumps to the trees around, mostly downwind
		for o in trees.trees_near(e.pos, REACH):
			if _lit.has(_key(o)):
				continue
			var d := Vector2(o.x - e.pos.x, o.z - e.pos.z)
			var down := 1.0 + 1.5 * maxf(0.0, d.normalized().dot(_wind))
			if _rng.randf() < _spread * down * step:
				_light(o)
		if e.left <= 0.0:
			done.append(e)
	for e in done:
		burning.erase(e)
		_burn_out(e.pos)
		for n in [e.flame, e.smoke, e.light]:
			if n:
				n.queue_free()


## A tree burned down: it is gone and the ground around it is black.
func _burn_out(p: Vector3) -> void:
	trees.remove_near(p, 1.5)
	_scorch(p, 9.0)
	burned[Vector2i(floori(p.x / CELL), floori(p.z / CELL))] = true


func _scorch(p: Vector3, size: float) -> void:
	var d := Decal.new()
	d.texture_albedo = _scorch_tex
	d.size = Vector3(size, 8.0, size)
	d.position = Vector3(p.x, terrain.data.get_height(p) if terrain else p.y, p.z)
	d.rotation.y = _rng.randf() * TAU
	add_child(d)


## The burned ground of this battle: [x, z, radius] per 25 m cell.
func result() -> Array:
	var out := []
	for c in burned.keys():
		out.append([(c.x + 0.5) * CELL, (c.y + 0.5) * CELL, CELL * 0.7])
	return out


## Ground burned in earlier battles here: no trees left, blackened.
func apply_burned(list: Array) -> void:
	for b in list:
		var p := Vector3(float(b[0]), 0.0, float(b[1]))
		var r := float(b[2])
		if trees:
			trees.remove_near(p, r)
		_scorch(p, r * 2.2)
		burned[Vector2i(floori(p.x / CELL), floori(p.z / CELL))] = true
