class_name Aircraft
extends Node3D
## Helicopter (comes in, holds off, fires rockets, leaves; can be shot down and crashes) or jet (fast low pass that
## drops one bomb). One object per sortie; CombatSim launches them.
## A helicopter can also be a unit (`unit`): it waits landed at its base, flies to the point it is ordered to (by the
## player, or by the AI), fires its rockets at what it finds there, flies back, lands and rearms.
## The player can fly either one himself (`piloted`, Commander T): the jet follows the mouse (it banks and pulls
## towards where the mouse points, and pulls up by itself near the ground), the helicopter moves with WASD and turns
## with the mouse. The jets' ailerons, stabilators, canards and rudders move with the controls (AirSurfaces) and the
## helicopter's main and tail rotors turn.

var side := 0
var sim: CombatSim
var jet := false
var hp := 100.0
var _dir := Vector3.FORWARD
var _station := Vector3.ZERO
var _target := Vector3.ZERO
var _t := 0.0
var _shots := 4
var _cool := 1.0
var _bombed := false
var _rotor: MeshInstance3D
var _fall := 0.0
var _wreck := false
# unit helicopter
enum Air { LANDED, OUT, STATION, BACK }
const SHOTS := 8
const REARM := 40.0
var unit := false
var ai := false                  # the AI picks its missions (enemy side, or given back with G)
var label := "Helicóptero"
var base := Vector3.ZERO
var order_p := Vector3.INF
var state := Air.LANDED
var _rearm := 0.0
var _idle := 0.0
## model: [length m, yaw fix (the nose to +z), height m]
## the jets are bohmerang's (assets/vehicles/bohmerang): separate landing gear (hidden: retracted), cockpit, HUD
const MODELS := {"fighter_f16": [15.06, 0.0, 5.03], "fighter_su35": [21.9, 0.0, 6.23],
	"bm_f16": [15.06, -PI / 2, 4.9], "bm_su35": [21.9, -PI / 2, 5.9], "bm_mig29": [17.37, -PI / 2, 4.7],
	"bm_f15e": [19.43, -PI / 2, 5.6], "bm_f35": [15.67, -PI / 2, 4.4], "bm_su57": [20.1, -PI / 2, 4.6],
	"bm_f22": [18.9, -PI / 2, 5.1], "bm_f18": [18.3, -PI / 2, 4.9], "bm_a10": [16.3, -PI / 2, 4.5],
	"bm_rafale": [15.3, -PI / 2, 5.3], "bm_gripen": [14.1, -PI / 2, 4.5], "bm_eurofighter": [15.96, -PI / 2, 5.3],
	"bm_f14": [19.1, -PI / 2, 4.9], "bm_f4": [19.2, -PI / 2, 5.0], "bm_mirage2000": [14.4, -PI / 2, 5.2],
	"bm_su34": [23.3, -PI / 2, 6.1], "bm_mig35": [17.3, -PI / 2, 4.7], "bm_yf23": [20.6, -PI / 2, 4.3],
	"bm_f2": [15.5, -PI / 2, 4.96], "fighter_j20": [20.3, PI, 4.5], "fighter_su33": [21.2, PI, 5.9],
	"attack_heli_apache": [17.7, PI, 4.84], "attack_heli_mi24": [21.4, 0.0, 6.59]}
var size := Vector2(15, 5)            # length, height
## jets of each side, and their engines (x of the nozzles, m)
## every jet of the strategy game (assets/vehicles/sf, the same models), bohmerang's where there is one (gear up)
const JETS := {0: ["bm_f16", "bm_f15e", "bm_f35", "bm_f22", "bm_f18", "bm_f14", "bm_f4", "bm_a10",
		"fighter_f117", "fighter_harrier", "bm_eurofighter", "bm_rafale", "bm_gripen", "bm_mirage2000",
		"fighter_miragef1", "fighter_superetendard", "fighter_jaguar", "fighter_viggen", "bm_yf23", "bm_f2"],
	1: ["bm_su35", "bm_mig29", "bm_su57", "bm_mig35", "fighter_su25", "fighter_su33", "bm_su34", "fighter_su37", "fighter_mig21",
		"fighter_j20", "fighter_yak130"]}
const ENGINES := {"bm_f16": [0.0], "bm_f35": [0.0], "bm_su35": [-0.75, 0.75], "bm_f15e": [-0.65, 0.65],
	"bm_mig29": [-0.8, 0.8], "bm_su57": [-1.0, 1.0], "bm_f22": [-0.6, 0.6], "bm_f18": [-0.5, 0.5], "bm_f14": [-0.9, 0.9],
	"bm_f4": [-0.5, 0.5], "bm_a10": [], "bm_eurofighter": [-0.45, 0.45], "bm_rafale": [-0.45, 0.45], "bm_gripen": [0.0],
	"bm_mirage2000": [0.0], "bm_su34": [-0.75, 0.75], "bm_mig35": [-0.8, 0.8], "bm_yf23": [-0.9, 0.9], "bm_f2": [0.0], "fighter_f22": [-0.6, 0.6], "fighter_f18": [-0.5, 0.5],
	"fighter_f14": [-0.9, 0.9], "fighter_f4": [-0.5, 0.5], "fighter_a10": [], "fighter_f117": [], "fighter_harrier": [],
	"fighter_eurofighter": [-0.45, 0.45], "fighter_rafale": [-0.45, 0.45], "fighter_jaguar": [-0.4, 0.4],
	"fighter_superetendard": [], "fighter_su25": [], "fighter_su33": [-0.75, 0.75], "fighter_su34": [-0.75, 0.75],
	"fighter_su37": [-0.75, 0.75], "fighter_j20": [-0.6, 0.6], "fighter_yak130": []}
const NAMES := {"bm_f16": "F-16", "bm_f35": "F-35", "bm_f15e": "F-15E", "bm_su35": "Su-35", "bm_mig29": "MiG-29", "bm_su57": "Su-57",
	"bm_f22": "F-22", "bm_f18": "F/A-18F", "bm_a10": "A-10", "bm_rafale": "Rafale", "bm_gripen": "Gripen",
	"bm_eurofighter": "Eurofighter", "bm_f14": "F-14", "bm_f4": "F-4", "bm_mirage2000": "Mirage 2000", "bm_su34": "Su-34", "bm_mig35": "MiG-35", "bm_yf23": "YF-23", "bm_f2": "F-2",
	"fighter_f16": "F-16", "fighter_su35": "Su-35", "fighter_f22": "F-22", "fighter_f18": "F/A-18", "fighter_f14": "F-14",
	"fighter_f4": "F-4", "fighter_a10": "A-10", "fighter_f117": "F-117", "fighter_harrier": "Harrier",
	"fighter_eurofighter": "Eurofighter", "fighter_rafale": "Rafale", "fighter_gripen": "Gripen",
	"fighter_mirage2000": "Mirage 2000", "fighter_miragef1": "Mirage F1", "fighter_superetendard": "Super Étendard",
	"fighter_jaguar": "Jaguar", "fighter_viggen": "Viggen", "fighter_su25": "Su-25", "fighter_su33": "Su-33",
	"fighter_su34": "Su-34", "fighter_su37": "Su-37", "fighter_mig21": "MiG-21", "fighter_j20": "J-20", "fighter_yak130": "Yak-130"}
static var _sf_sizes := {}
var model_key := ""
var pick_key := ""                    # set before setup to force a model (tests)
var eye := Vector3.INF               # the pilot's eye (cockpit view), local
# flown by the player
var piloted := false
var _lock_t := 0.0
var pilot_aim := Vector3.FORWARD     # world direction the mouse points to
var pilot_yaw := 0.0                 # helicopter: heading wanted
var pilot_in := Vector3.ZERO         # jet: roll, throttle, rudder keys; helicopter: right, up, forward
var gun_held := false
var throttle := 0.6
var speed := 0.0
var vel := Vector3.ZERO
var bombs := 0
var missiles := 0
var missile_kind := "maverick"
var rounds := 0                      # cannon
var burner := false                  # afterburner (Shift)
var brake := false                   # air brake (Ctrl)
var lock: Node3D                     # the tank a missile would home on
var _mcool := 0.0
var _glow: Array = []                # afterburner light
var _exhaust: Array = []             # JetExhaust nodes, one per nozzle
var wing: AirWing                    # the flight a piloted jet belongs to
var _ctl := Vector3.ZERO             # smoothed pitch, roll, yaw (-1..1): moves the control surfaces
var _surf: Array = []                # [MeshInstance3D, role, axis]
var _blades: Array = []              # [rotor node, local spin axis, speed factor]
var _gun_t := 0.0
var hit_from := Vector3.INF            # where the last fire that hit it came from, and when (ms)
var hit_ms := -100000
var _gear_on: Array = []              # shown with the landing gear down
var _gear_off: Array = []             # shown with it up (closed doors)
var gear_down := false
var rolling := false                 # on the runway, before lift-off
var _gone := false                   # a jet the player left: flies off and is gone


func setup(s: int, world: CombatSim, is_jet: bool, target: Vector3, from_dir: Vector3) -> void:
	side = s
	sim = world
	jet = is_jet
	_target = target
	_dir = -from_dir.normalized()
	var tint := Color(0.3, 0.34, 0.3) if s == 0 else Color(0.26, 0.28, 0.2)
	# the artists' textured models (assets/vehicles/sf), with their moving parts cut out (AirSurfaces)
	var key: String = "attack_heli_apache" if s == 0 else "attack_heli_mi24"
	if jet:
		var opts := (JETS[s] as Array).filter(func(k): return ResourceLoader.exists(_path(k)))
		key = opts.pick_random() if not opts.is_empty() else ("fighter_f16" if s == 0 else "fighter_su35")
	if pick_key != "":
		key = pick_key
	model_key = key
	var spec: Array = MODELS[key] if MODELS.has(key) else [_sf_size(key), 0.0, 5.0]
	size = Vector2(spec[0], spec[2])
	var mdl := WarModel.make(_path(key), spec[0], spec[1], tint, true)
	add_child(mdl)
	if jet:
		_dress_jet(mdl)
	var parts := AirSurfaces.build(mdl, key)
	if jet:
		_surf = parts
		for pc in parts:
			if pc[1] == "gear":
				_gear_on.append(pc[0])
		set_gear(false)
		global_position = target - _dir * 900.0 + Vector3(0, 75, 0)
	else:
		for pc in parts:
			_blades.append([pc[0], pc[2], 1.7 if pc[1] == "tail" else 1.0])
		_station = target - _dir * 170.0 + Vector3(0, 35, 0)
		global_position = _station - _dir * 600.0 + Vector3(0, 20, 0)
	if not jet and _blades.is_empty():
		_rotor = MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = Vector3(13.0, 0.04, 0.35)
		_rotor.mesh = bm
		var m := StandardMaterial3D.new()
		m.albedo_color = Color(0.05, 0.05, 0.05, 0.7)
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_rotor.material_override = m
		add_child(_rotor)
		_rotor.position = Vector3(0, 4.3, 0)
	rotation.y = atan2(_dir.x, _dir.z)


## A unit helicopter landed at its base (at, on the ground), nose along facing.
## The length of an sf model (vehicles.json).
static func _sf_size(key: String) -> float:
	if _sf_sizes.is_empty():
		var f := FileAccess.open("res://assets/vehicles/sf/vehicles.json", FileAccess.READ)
		if f:
			_sf_sizes = JSON.parse_string(f.get_as_text())
	var e = _sf_sizes.get(key)
	return float(e.size_m) if e is Dictionary else 15.0


func _path(key: String) -> String:
	if key.begins_with("bm_"):
		return "res://assets/vehicles/bohmerang/%s.glb" % key.substr(3)
	return "res://assets/vehicles/sf/%s.glb" % key


## Landing gear up (the "landingOn" parts hidden), the pilot's eye behind the HUD, afterburner flames at the nozzles.
func set_gear(down: bool) -> void:
	gear_down = down
	for n in _gear_on:
		(n as Node3D).visible = down
	for n in _gear_off:
		(n as Node3D).visible = not down


func _dress_jet(mdl: Node3D) -> void:
	for n in mdl.find_children("*", "Node3D", true, false):
		var low := String(n.name).to_lower()
		if low.contains("landingon") or low.contains("gearon") or low.contains("landinglight") or low.contains("landingopen"):
			_gear_on.append(n)
		elif low.contains("landingoff") or low.contains("gearoff") or low.contains("landingclosed"):
			_gear_off.append(n)
	var box := WarModel._bounds(mdl, mdl.transform)
	size.y = box.size.y
	for n in mdl.find_children("*", "Node3D", true, false):
		if not String(n.name).to_lower().contains("hud"):
			continue
		var mis := n.find_children("*", "MeshInstance3D", true, false)
		if n is MeshInstance3D:
			mis.append(n)
		if mis.is_empty():
			continue
		var mi: MeshInstance3D = mis[0]
		var xf := Transform3D.IDENTITY
		var p: Node = mi
		while p != self and p != null:
			xf = (p as Node3D).transform * xf
			p = p.get_parent()
		eye = xf * mi.mesh.get_aabb().get_center() + Vector3(0, 0.08, -0.75)
		break
	for x in ENGINES.get(model_key, [0.0]):
		var ex := JetExhaust.new()
		ex.position = Vector3(x, box.position.y + box.size.y * 0.33, box.position.z - 0.2)
		ex.width = 0.42 if ENGINES.get(model_key, [0.0]).size() == 1 else 0.36
		add_child(ex)
		_exhaust.append(ex)
	var l := OmniLight3D.new()
	l.light_color = Color(1.0, 0.6, 0.3)
	l.light_energy = 3.0
	l.omni_range = 18.0
	l.position = Vector3(0, box.position.y + box.size.y * 0.33, box.position.z - 2.0)
	l.visible = false
	add_child(l)
	_glow.append(l)


func setup_unit(s: int, world: CombatSim, at: Vector3, facing: Vector3) -> void:
	setup(s, world, false, at + facing * 100.0, -facing)
	unit = true
	_shots = SHOTS
	base = at
	global_position = at
	rotation.y = atan2(facing.x, facing.z)


## Fly to p and attack there.
func order_to(p: Vector3) -> void:
	if hp <= 0.0:
		return
	order_p = p
	_idle = 0.0
	if state == Air.LANDED or state == Air.BACK:
		state = Air.OUT if _shots > 0 else state


func flying() -> bool:
	return hp > 0.0 and not _wreck and not (unit and state == Air.LANDED)


func status() -> String:
	if hp <= 0.0:
		return "abatido"
	if piloted:
		return "pilotado (%d foguetes, %d mísseis)" % [_shots, missiles] if not jet else "pilotado"
	match state:
		Air.LANDED:
			return "rearmando" if _shots < SHOTS else ("IA" if ai else "na base")
		Air.OUT:
			return "a caminho"
		Air.STATION:
			return "atacando (%d)" % _shots
	return "voltando"


func _unit_process(dt: float) -> void:
	_spin(dt, 31.0 if state != Air.LANDED else 4.0)
	var ground := sim.terrain.data.get_height(global_position)
	if is_nan(ground):
		ground = global_position.y
	match state:
		Air.LANDED:
			_rearm -= dt
			if _rearm <= 0.0 and _shots < SHOTS:
				_shots = SHOTS
			hp = minf(100.0, hp + dt * 0.3)
			if ai and _shots >= SHOTS and order_p == Vector3.INF:
				var k := sim.air_task(side, global_position)
				if k != Vector3.INF:
					order_to(k)
			if order_p != Vector3.INF and _shots > 0:
				state = Air.OUT
			return
		Air.OUT, Air.STATION:
			# hold off 150 m short of the point, 35 m up, on the side of the own lines
			var back := base - order_p
			back.y = 0
			back = back.normalized() * 150.0 if back.length() > 1.0 else Vector3.ZERO
			var st := order_p + back
			st.y = maxf(sim.terrain.data.get_height(st), order_p.y) + 35.0
			if state == Air.OUT:
				_fly_to(st, dt, 65.0, order_p)
				if global_position.distance_to(st) < 30.0:
					state = Air.STATION
				return
			_fly_to(st + Vector3(sin(_t * 0.5) * 12.0, sin(_t * 1.3) * 1.5, 0), dt, 20.0, order_p)
			_cool -= dt
			if _cool <= 0.0:
				_cool = 2.5
				var aim := sim.air_target_near(side, order_p, 600.0)
				if aim != Vector3.INF:
					_idle = 0.0
					_shots -= 1
					_target = aim
					var muzzle := global_position + (aim - global_position).normalized() * 6.0
					sim.fx._flash(muzzle)
					sim.air_rocket(self, muzzle, aim)
				else:
					_idle += 2.5
			if _shots <= 0 or (ai and _idle > 30.0):
				state = Air.BACK
		Air.BACK:
			var over := Vector3(base.x, maxf(base.y, ground) + 40.0, base.z)
			var flat := Vector2(global_position.x - base.x, global_position.z - base.z).length()
			if flat > 15.0:
				_fly_to(over, dt, 65.0, over)
			else:
				global_position.y = move_toward(global_position.y, base.y, dt * 6.0)
				rotation.x = lerpf(rotation.x, 0.0, dt * 2.0)
				if global_position.y <= base.y + 0.2:
					global_position = base
					state = Air.LANDED
					_rearm = REARM
					order_p = Vector3.INF


func _fly_to(goal: Vector3, dt: float, top: float, look_at_p: Vector3) -> void:
	var g := sim.terrain.data.get_height(global_position)
	if not is_nan(g):
		goal.y = maxf(goal.y, g + 25.0)            # never into a hill on the way
	var to := goal - global_position
	var speed := minf(top, to.length() * 1.5)
	global_position += to.normalized() * speed * dt if to.length() > 0.01 else Vector3.ZERO
	var look := to if to.length() > 40.0 else look_at_p - global_position
	rotation.y = lerp_angle(rotation.y, atan2(look.x, look.z), dt * 1.5)
	rotation.x = lerpf(rotation.x, clampf(speed / 45.0, 0.0, 1.0) * 0.2, dt * 2.0)


func _physics_process(dt: float) -> void:
	if _wreck:
		return
	_t += dt
	if jet:
		_exhaust_tick(dt)
	if hp <= 0.0:
		_falling(dt)
		return
	if jet:
		if piloted:
			_pilot_jet(dt)
			return
		if _gone:                               # left by the player: climbs away
			rotate_object_local(Vector3.RIGHT, -0.25 * dt)
			global_position += global_basis.z * maxf(speed, 150.0) * dt
			if _t > 20.0:
				queue_free()
			return
		global_position += _dir * 130.0 * dt
		if not _bombed and (_target - global_position).dot(_dir) < 130.0:
			_bombed = true
			var p := _target + Vector3(randf_range(-10, 10), 0, randf_range(-10, 10))
			p.y = sim.terrain.data.get_height(p)
			get_tree().create_timer(1.2).timeout.connect(sim.bomb.bind(p))
		if _t > 16.0:
			queue_free()
		return
	if piloted:
		_pilot_heli(dt)
		return
	if unit:
		_unit_process(dt)
		return
	_spin(dt, 31.0)
	var leaving := _shots <= 0 or _t > 45.0
	var goal := _station - _dir * 900.0 + Vector3(0, 30, 0) if leaving else _station + Vector3(sin(_t * 0.5) * 12.0, sin(_t * 1.3) * 1.5, 0)
	var to := goal - global_position
	var speed := minf(38.0, to.length())
	global_position += to.normalized() * speed * dt
	var look := to if leaving else _target - global_position
	rotation.y = lerp_angle(rotation.y, atan2(look.x, look.z), dt * 1.5)
	rotation.x = lerpf(rotation.x, clampf(speed / 38.0, 0.0, 1.0) * 0.2, dt * 2.0)
	if leaving:
		if to.length() < 40.0:
			queue_free()
		return
	_cool -= dt
	if _cool <= 0.0 and to.length() < 25.0:
		_cool = 2.5
		_shots -= 1
		var aim := sim.air_target(side)
		if aim != Vector3.INF:
			_target = aim
			var muzzle := global_position + (aim - global_position).normalized() * 6.0
			sim.fx._flash(muzzle)
			sim.air_rocket(self, muzzle, aim)


func damage(d: float, from := Vector3.INF) -> void:
	if hp <= 0.0:
		return
	hp -= d
	if from != Vector3.INF:
		hit_from = from
		hit_ms = Time.get_ticks_msec()
	if hp <= 0.0:
		if wing: wing.lose_aircraft()
		sim.fx.explosion(global_position, 0.4)
		WarModel.burn(self, sim.fx._soft, Vector3(0, 2.5, 0))
		sim.log_event("%s abatido" % ("Caça" if jet else label))


# ------------------------------------------------------------------------------------------ flown by the player
## A jet of a flight, launched for the player: comes in 300 m over the own field heading for the enemy, 2 bombs.
func setup_pilot_jet(s: int, world: CombatSim, at: Vector3, facing: Vector3) -> void:
	setup(s, world, true, at + facing * 1000.0, -facing)
	var g := _ground(at)
	global_position = at - facing * 500.0 + Vector3(0, maxf(g, at.y) + 300.0 - at.y, 0)
	global_basis = Basis(Vector3.UP, atan2(facing.x, facing.z))
	speed = 170.0
	bombs = 2
	missiles = 4
	missile_kind = "maverick" if s == 0 else "kh29"
	rounds = 510
	pilot_aim = facing
	piloted = true


## The player's jet lined up on a runway, engine idle, landing gear down.
func setup_runway_jet(s: int, world: CombatSim, field: Dictionary) -> void:
	var dir: Vector3 = field.dir
	setup_pilot_jet(s, world, field.start, dir)
	set_gear(true)
	rolling = true
	speed = 0.0
	throttle = 0.0
	global_basis = Basis(Vector3.UP, atan2(dir.x, dir.z))
	global_position = Vector3(field.start.x, _ground(field.start) + _stand(), field.start.z)


## Height of the model's origin over the pavement when it stands on its wheels (the MiG-21 file has a floor plane
## under the wheels).
func _stand() -> float:
	return -1.15 if model_key == "fighter_mig21" else 0.12


## Take-off roll: W / Shift power, A / D steer, Ctrl brakes; from 270 km/h the mouse pointed up lifts it off.
func _roll_runway(dt: float) -> void:
	throttle = clampf(throttle + pilot_in.y * 0.5 * dt, 0.0, 1.0)
	var want_v := 150.0 if burner else 120.0 * throttle
	var acc := 18.0 if burner else 11.0
	if brake:
		want_v = 0.0
		acc = 22.0
	speed = move_toward(speed, want_v, acc * dt)
	rotate_y(-pilot_in.x * 0.35 * dt * clampf(speed / 25.0, 0.0, 1.0))
	global_position += global_basis.z * speed * dt
	global_position.y = _ground(global_position) + _stand()
	_ctl = _ctl.lerp(Vector3(clampf(pilot_aim.y * 3.0, 0.0, 1.0) if speed > 55.0 else 0.0, 0.0, pilot_in.x), 1.0 - exp(-6.0 * dt))
	_move_surfaces()
	_set_flames()
	if (speed > 75.0 and pilot_aim.y > 0.04) or speed > 135.0:
		rolling = false
		global_position.y += 1.0
		rotate_object_local(Vector3.RIGHT, -0.12)
		sim.log_event("decolou (%s)" % NAMES.get(model_key, "caça"))


func _set_flames() -> void:
	for g in _glow:
		g.visible = burner
		if g is OmniLight3D:
			g.light_energy = 3.0 * randf_range(0.8, 1.15)


## Called every physics frame of a jet: flame length follows the throttle, smoke trails, damage turns it black and fire.
func _exhaust_tick(dt: float) -> void:
	if _exhaust.is_empty():
		return
	var power := throttle if piloted else 0.75
	var dmg := clampf(1.0 - hp / 100.0, 0.0, 1.0)
	if hp <= 0.0:
		dmg = 1.0
	for e in _exhaust:
		(e as JetExhaust).tick(dt, power, burner, dmg, maxf(speed, 130.0) if not piloted else speed)


func take_pilot() -> void:
	piloted = true
	gun_held = false
	if jet:
		return
	if rounds <= 0:
		rounds = 600
		missiles = 4
		missile_kind = "hellfire"
	order_p = Vector3.INF
	pilot_yaw = rotation.y
	vel = Vector3.ZERO
	state = Air.OUT                         # in the air (flying() is true)


## The player lets go: the helicopter flies back to its base (lands and rearms), the jet climbs away.
func release_pilot() -> void:
	piloted = false
	gun_held = false
	lock = null
	if jet:
		if rolling:                          # left on the runway: back to the flight
			queue_free()
			return
		set_gear(false)
		_gone = true
		_t = 0.0
		return
	order_p = Vector3.INF
	state = Air.BACK


func _ground(p: Vector3) -> float:
	var g := sim.terrain.data.get_height(p)
	return -10000.0 if is_nan(g) else g


func _spin(dt: float, rate: float) -> void:
	if _rotor:
		_rotor.rotation.y += dt * rate
	for b in _blades:
		(b[0] as Node3D).rotate_object_local(b[1], dt * rate * b[2])


## Mouse-aim flight: the jet rolls so that the point the mouse aims at is over its canopy and pulls towards it
## (never upside down); with the aim ahead it levels the wings. Near the ground it pulls up by itself.
func _pilot_jet(dt: float) -> void:
	if rolling:
		_roll_runway(dt)
		return
	var b := global_basis
	var loc := b.inverse() * pilot_aim.normalized()          # x: left, y: up, z: ahead
	var ang := acos(clampf(loc.z, -1.0, 1.0))
	var bank := -asin(clampf((-b.x).y, -1.0, 1.0))           # + = banked to the right
	var want := atan2(-loc.x, absf(loc.y) + 0.0001)
	var roll_err := lerpf(-bank, want, clampf((ang - 0.04) / 0.3, 0.0, 1.0))
	if absf(bank) > 1.35:
		roll_err = -signf(bank) * 0.6
	var roll := clampf(roll_err * 2.5 + pilot_in.x, -1.0, 1.0)
	var pitch := clampf(atan2(loc.y, maxf(loc.z, 0.05)) * 4.0, -1.0, 1.0)
	var yaw := clampf(atan2(-loc.x, maxf(loc.z, 0.05)) * 3.0 + pilot_in.z, -1.0, 1.0)
	# flight assist (its own setting, off by default): a last-moment rescue only — with the ground under a second
	# ahead of the nose and the jet low, it levels the wings and pulls up. Dives to aim at the ground are the pilot's.
	var pull := false
	var look := 0 if gear_down or not sim.flight_assist else 5      # not on the climb-out
	for i in range(0, look):
		var q := global_position + b.z * speed * (i * 0.25)
		if q.y < _ground(q) + 10.0 + i * 2.0 and global_position.y < _ground(global_position) + 80.0:
			pull = true
			break
	if gear_down:
		pitch = maxf(pitch, 0.25 if b.z.y < 0.12 else 0.0)
		roll = clampf(-bank * 2.0, -1.0, 1.0)
	if pull and (b.z.y < 0.35 or global_position.y < _ground(global_position) + 18.0):
		roll = clampf(-bank * 3.0, -1.0, 1.0)
		pitch = 1.0 if absf(bank) < 0.9 else 0.2
	_ctl = _ctl.lerp(Vector3(pitch, roll, yaw), 1.0 - exp(-6.0 * dt))
	var auth := clampf(speed / 150.0, 0.5, 1.2) * (1.5 if pull else 1.0)
	rotate_object_local(Vector3.RIGHT, -_ctl.x * 1.1 * auth * dt)
	rotate_object_local(Vector3.BACK, _ctl.y * 2.6 * auth * dt)
	rotate_object_local(Vector3.UP, -_ctl.z * 0.35 * auth * dt)
	orthonormalize()
	throttle = clampf(throttle + pilot_in.y * 0.5 * dt, 0.0, 1.0)
	var want_v := lerpf(110.0, 300.0, throttle)
	var acc := 25.0
	if burner:
		want_v = 410.0
		acc = 45.0
	if brake:
		want_v = 85.0
		acc = 60.0
	speed = move_toward(speed, want_v, acc * dt) - global_basis.z.y * 9.8 * dt
	speed = maxf(speed, 75.0)
	global_position += global_basis.z * speed * dt
	_set_flames()
	if gear_down:
		global_position.y = maxf(global_position.y, _ground(global_position) + _stand() + 0.5)
		if global_position.y > _ground(global_position) + 30.0:
			set_gear(false)
	_move_surfaces()
	_update_lock()
	_mcool -= dt
	_gun(dt, global_basis.z)
	if not gear_down and global_position.y < _ground(global_position) + 1.0:
		_crash()


func _move_surfaces() -> void:
	for sf in _surf:
		var a := 0.0
		match sf[1]:
			"aileron_r": a = _ctl.y * 0.35
			"aileron_l": a = -_ctl.y * 0.35
			"elev_r": a = _ctl.x * 0.3 + _ctl.y * 0.1
			"elev_l": a = _ctl.x * 0.3 - _ctl.y * 0.1
			"canard_r", "canard_l": a = -_ctl.x * 0.25
			"rudder": a = _ctl.z * 0.35
		(sf[0] as Node3D).basis = Basis(sf[2], a)


## Arcade helicopter: WASD moves it along the heading the mouse sets, Space / Ctrl climb and sink; it noses down
## and banks with its speed.
func _pilot_heli(dt: float) -> void:
	_spin(dt, 31.0)
	_cool -= dt
	rotation.y = lerp_angle(rotation.y, pilot_yaw, 1.0 - exp(-3.0 * dt))
	var f := Vector3(sin(pilot_yaw), 0, cos(pilot_yaw))
	var r := Vector3(-f.z, 0, f.x)
	var want := (f * pilot_in.z + r * pilot_in.x).limit_length(1.0) * 70.0
	want.y = pilot_in.y * 14.0
	vel = vel.move_toward(want, 22.0 * dt)
	global_position += vel * dt
	var g := _ground(global_position)
	if global_position.y < g + 2.5:
		global_position.y = g + 2.5
		vel.y = maxf(vel.y, 0.0)
	global_position.y = minf(global_position.y, g + 500.0)
	var hf := Vector3(sin(rotation.y), 0, cos(rotation.y))
	var hr := Vector3(-hf.z, 0, hf.x)
	var k := 1.0 - exp(-3.0 * dt)
	rotation.x = lerpf(rotation.x, clampf(vel.dot(hf) / 70.0, -1.0, 1.0) * 0.22, k)
	rotation.z = lerpf(rotation.z, clampf(vel.dot(hr) / 70.0, -1.0, 1.0) * 0.3, k)
	speed = vel.length()
	_update_lock()
	_mcool -= dt
	_gun(dt, pilot_aim.normalized())


## A rocket at the point (helicopter, left click).
func fire_rocket(aim: Vector3) -> void:
	if _shots <= 0 or _cool > 0.0 or aim == Vector3.INF:
		return
	_cool = 0.35
	# a twin pod leaves as a pair: one rocket from each wing, together (a single one when only one is left)
	var pair := 2 if _shots >= 2 else 1
	_shots -= pair
	var dir := (aim - global_position).normalized()
	for k in pair:
		var side_off := global_basis.x * (0.0 if pair == 1 else (1.6 if k == 0 else -1.6))
		var muzzle := global_position + side_off + dir * 4.0
		sim.fx._flash(muzzle)
		var r := AirMissile.fire(sim, side, "rocket", muzzle, aim - muzzle, 120.0, null, aim + Vector3(randf_range(-4, 4), 0, randf_range(-4, 4)))
		r.by_player = piloted


## A guided missile (jet: right click; helicopter: F) at the locked tank, or at the ground where the mouse aims.
func fire_missile() -> bool:
	if missiles <= 0 or _mcool > 0.0:
		return false
	var dir := global_basis.z if jet else pilot_aim.normalized()
	var aim := Vector3.INF
	var tgt: Node3D = lock if lock and is_instance_valid(lock) else null
	if tgt == null and piloted and sim.easy_controls:
		tgt = _pick_target(pilot_aim.normalized(), 0.45)       # easy: the enemy nearest the aim, even off the cross
	if tgt == null:
		aim = _ray_ground(global_position, pilot_aim.normalized(), 8000.0)
		if aim == Vector3.INF:
			return false
	missiles -= 1
	_mcool = 0.8
	var side_off := global_basis.x * (2.0 if missiles % 2 == 0 else -2.0) - global_basis.y * 0.6
	var m := AirMissile.fire(sim, side, missile_kind, global_position + side_off, dir, speed if jet else 40.0, tgt, aim)
	m.by_player = piloted
	return true


## The enemy (soldiers, tank, vehicle or aircraft) closest to where the mouse aims (within 10 degrees, 7 km): what a
## missile will home on.
func _update_lock() -> void:
	_lock_t -= get_physics_process_delta_time()
	if _lock_t > 0.0 and (lock == null or is_instance_valid(lock)):
		return
	_lock_t = 0.1
	lock = _pick_target(pilot_aim.normalized(), 0.18)


func _pick_target(d: Vector3, cone: float) -> Node3D:
	var best: Node3D = null
	var best_a := cone
	for n in sim.lock_candidates(side):
		var to: Vector3 = n.global_position - global_position
		var l := to.length()
		if l > 7000.0 or l < 150.0:
			continue
		var a := d.angle_to(to / l)
		if a < best_a:
			best_a = a
			best = n
	return best


func _ray_ground(from: Vector3, dir: Vector3, far: float) -> Vector3:
	var d := 20.0
	while d < far:
		var q := from + dir * d
		var g := _ground(q)
		if q.y <= g:
			return Vector3(q.x, g, q.z)
		d += maxf(10.0, d * 0.01)
	return Vector3.INF


## Where a bomb let go now would fall, and after how long: [point, seconds] (the jet's bomb sight).
func bomb_point() -> Array:
	var p := global_position
	var v := global_basis.z * speed
	var t := 0.0
	while t < 40.0:
		v.y -= 9.8 * 0.1
		p += v * 0.1
		t += 0.1
		var g := _ground(p)
		if p.y <= g:
			p.y = g
			return [p, t]
	return [Vector3.INF, 0.0]


func drop_bomb() -> void:
	if bombs <= 0:
		return
	var bp := bomb_point()
	if bp[0] == Vector3.INF:
		return
	bombs -= 1
	get_tree().create_timer(bp[1]).timeout.connect(sim.bomb.bind(bp[0], piloted, side))


## Cannon: a burst along dir while the button is held; rounds hitting the ground hurt men and light vehicles near.
func _gun(dt: float, dir: Vector3) -> void:
	_gun_t -= dt
	if not gun_held or _gun_t > 0.0 or rounds <= 0:
		return
	_gun_t = 0.06
	rounds -= 3
	var muzzle := global_position + dir * (size.x * 0.5 + 1.0)
	if _gun_t >= 0.0:
		sim.fx._flash(muzzle)
	var hit := Vector3.INF
	var d := 20.0
	while d < 2500.0:
		var q := muzzle + dir * d
		if q.y <= _ground(q):
			hit = q
			hit.y = _ground(q)
			break
		d += 12.0
	var spread := Vector3(randf_range(-1, 1), 0, randf_range(-1, 1)) * (1.5 + d * 0.003)
	if hit == Vector3.INF:
		AirMissile.tracer(sim, muzzle, muzzle + dir * 1800.0)
		return
	hit += spread
	AirMissile.tracer(sim, muzzle, hit)
	var late := muzzle.distance_to(hit) / 1000.0
	var mine := piloted
	get_tree().create_timer(late).timeout.connect(func():
		if mine: sim.mark_struck_near(hit, 6.0, side)
		sim.fx._dust(hit, 1.4)
		sim.fx._flash(hit + Vector3(0, 0.5, 0))
		sim.blast(hit, 5.0, 30.0))
	for t in sim.tanks:
		if t.alive() and t.side != side and t.global_position.distance_to(hit) < 6.0:
			t.damage(3.0)


func _crash() -> void:
	if _wreck: return
	if hp > 0.0 and wing: wing.lose_aircraft()
	hp = 0.0
	piloted = false
	_wreck = true
	global_position.y = _ground(global_position)
	sim.fx.explosion(global_position, 2.4)
	sim.blast(global_position, 14.0, 120.0)
	WarModel.paint(self, Color(0.035, 0.03, 0.028))
	WarModel.burn(self, sim.fx._soft, Vector3(0, 1.5, 0))
	sim.log_event("%s caiu" % ("caça" if jet else "helicóptero"))


func _falling(dt: float) -> void:
	_fall += 9.8 * dt
	var horizontal := global_basis.z
	horizontal.y = 0.0
	global_position += horizontal.normalized() * (minf(speed, 100.0) if jet else 7.0) * dt
	global_position.y -= _fall * dt
	rotation.y += (1.5 if jet else 3.0) * dt
	rotation.z = lerpf(rotation.z, 0.7, minf(dt, 1.0))
	_spin(dt, maxf(1.0, 25.0 - _fall))
	if global_position.y <= _ground(global_position) + 0.5: _crash()
