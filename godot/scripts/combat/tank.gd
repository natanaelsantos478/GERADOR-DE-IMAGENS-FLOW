class_name Tank
extends Node3D
## A tank of one side: drives with its infantry (AI) or to the points the player orders, or under the player's
## direct control (third person). Turns the turret (or the whole hull on one-piece models), shells enemy armour first
## and infantry second, machine-guns men who come close, and when destroyed blows up, throws its turret and burns.
## Sits on the relief: height and tilt from the ground under its four corners.

const KEEP := 80.0        # an AI tank does not drive closer than this to the enemy
const SPEED := 6.0        # m/s, ordered moves and direct driving
# real tanks (assets/vehicles/sf): model id -> [length m, yaw so the gun points to +Z, name]. The model of each tank is
# the one its squad has on the strategy map (battle.json); DEFAULT only when the pack names none.
const SPECS := {
	"mbt_leopard2": [10.97, PI, "Leopard 2"], "mbt_m1abrams": [9.83, 0.0, "Abrams"],
	"mbt_challenger2": [11.55, 0.0, "Challenger 2"], "mbt_leclerc": [9.87, PI, "Leclerc"],
	"mbt_merkava": [9.04, 0.0, "Merkava"], "mbt_strv103": [9.0, 0.0, "Strv 103"],
	"mbt_t72": [9.53, PI, "T-72"], "mbt_t90": [9.63, PI, "T-90"], "mbt_type99": [11.0, 0.0, "Type 99"],
}
const DEFAULT := ["mbt_leopard2", "mbt_t72"]

var side := 0
var sim: CombatSim
var hp := 160.0
var label := "Tanque"
var ai := true                      # false: holds until the player gives an order
var goal_override := Vector3.INF    # point ordered by the player
var driver := false                 # the player drives it directly
var drive_input := Vector2.ZERO     # x steer, y throttle (direct control)
var aim_point := Vector3.INF        # where the player aims (direct control)
var fire_request := false
var _model: Node3D
var _turret: Node3D
var _gun: Node3D                    # child of the turret, pitches about the trunnion
var _muzzle_local := Vector3.ZERO   # gun tip in the gun's own space
var _hull_pitch := 0.0
var _raise := 1.0                   # +rotation.x raises the gun (-1 when the barrel runs along +Z)
var _cool := 4.0
var _mg := 2.0
var _length := 9.5
var _scan := 0.0                    # next look round for targets
var _man: Soldier
var _md := 350.0
var _foe: Tank
var _foe_seen := false
var platoon: TankPlatoon          # null or detached: the tank looks and moves on its own
var detached := false
var slot := Vector3.INF           # where the platoon wants it (AI moves)


func setup(s: int, world: CombatSim, model_id := "") -> void:
	side = s
	sim = world
	if not SPECS.has(model_id):
		model_id = DEFAULT[s]
	var spec: Array = SPECS[model_id]
	var path := "res://assets/vehicles/sf/%s.glb" % model_id
	if ResourceLoader.exists(path):
		_model = WarModel.make(path, spec[0], spec[1], Color.WHITE, true)
		_length = spec[0]
		label = spec[2]
	else:
		_model = WarModel.make("res://assets/vehicles/near_mbt.glb", 8.5, 0.0,
			Color(0.28, 0.33, 0.2) if s == 0 else Color(0.2, 0.22, 0.14))
	add_child(_model)
	_turret = _model.find_child("turret", true, false) as Node3D
	if _turret:
		_gun = _turret.find_child("gun", true, false) as Node3D
	if _gun:
		var mi := _gun as MeshInstance3D
		if mi == null:
			mi = _gun.find_child("*", true, false) as MeshInstance3D
		if mi:
			var bb := mi.get_aabb()
			var tip := bb.end.z if bb.get_center().z > 0.0 else bb.position.z
			_muzzle_local = Vector3(0, bb.get_center().y, tip)
			_raise = -1.0 if tip > 0.0 else 1.0
	_cool = randf_range(8.0, 14.0)


func alive() -> bool:
	return hp > 0.0


func order_move(p: Vector3) -> void:
	goal_override = p


## Height and tilt from the ground under the four corners (never sunk into a slope).
func settle() -> void:
	var p := global_position
	var f := Vector3(sin(rotation.y), 0, cos(rotation.y))
	var r := Vector3(f.z, 0, -f.x)
	var hl := _length * 0.4
	var hf := sim.terrain.data.get_height(p + f * hl)
	var hb := sim.terrain.data.get_height(p - f * hl)
	var hr := sim.terrain.data.get_height(p + r * 1.7)
	var hlf := sim.terrain.data.get_height(p - r * 1.7)
	var hc := sim.terrain.data.get_height(p)
	if is_nan(hf) or is_nan(hb) or is_nan(hr) or is_nan(hlf) or is_nan(hc):
		return
	global_position.y = maxf(hc, (hf + hb + hr + hlf) * 0.25)
	_model.rotation.x = -atan2(hf - hb, hl * 2.0) - _hull_pitch
	_model.rotation.z = atan2(hr - hlf, 3.4)


func _drive_to(p: Vector3, dt: float, stop_at: float) -> bool:
	var to := p - global_position
	to.y = 0
	if to.length() <= stop_at:
		return true
	var dir := to.normalized()
	var want := atan2(dir.x, dir.z)
	rotation.y = rotate_toward(rotation.y, want, dt * 0.9)
	# drive forward only when roughly facing the way
	if absf(angle_difference(rotation.y, want)) < 0.6:
		var fwd := Vector3(sin(rotation.y), 0, cos(rotation.y))
		var q := global_position + fwd * SPEED * dt
		if sim.cover.inside_house(q + fwd * 4.0):
			rotation.y += dt * 1.2
			return false
		global_position = Vector3(q.x, global_position.y, q.z)
	return false


func _physics_process(dt: float) -> void:
	if not alive() or not sim.started:
		return
	_cool -= dt
	_mg -= dt
	if driver:
		_direct(dt)
		settle()
		return
	# the crew looks round a few times a second, not every frame (a big war has thousands of men)
	# on its own when the player orders or drives it, or when it is the platoon's last; else the platoon looks for it
	detached = platoon == null or goal_override != Vector3.INF or platoon.alive().size() <= 1 \
		or (slot != Vector3.INF and global_position.distance_to(slot) > 220.0)
	_scan -= dt
	if _scan <= 0.0 and detached:
		_scan = randf_range(0.4, 0.7)
		_foe = null
		for t in sim.tanks:
			if t.side != side and t.alive():
				if _foe == null or t.global_position.distance_to(global_position) < _foe.global_position.distance_to(global_position):
					_foe = t
		_foe_seen = _foe != null and _foe.global_position.distance_to(global_position) < 1500.0 \
			and sim.line_of_sight(global_position + Vector3(0, 2.6, 0), _foe.global_position + Vector3(0, 1.8, 0))
		_man = null
		_md = 350.0
		var near := sim.enemies_near(side, global_position, 350.0)
		near.sort_custom(func(a, b): return a.global_position.distance_squared_to(global_position) < b.global_position.distance_squared_to(global_position))
		for e in near.slice(0, 12):
			if sim.line_of_sight(global_position + Vector3(0, 2.6, 0), e.eye()):
				_md = global_position.distance_to(e.global_position)
				_man = e
				break
	if _man and not _man.alive():
		_man = null
	if _foe and not _foe.alive():
		_foe = null
		_foe_seen = false
	var foe := _foe
	var man := _man
	var md := _md if man else 350.0
	var aim := Vector3.INF
	if foe and _foe_seen:
		aim = foe.global_position
	elif man:
		aim = man.global_position
	# movement: the player's point first, otherwise (AI only) towards the enemy
	var moving := false
	if goal_override != Vector3.INF:
		moving = true
		if _drive_to(goal_override, dt, 6.0):
			goal_override = Vector3.INF
	elif ai and not detached and slot != Vector3.INF:
		if global_position.distance_to(slot) > 8.0:
			moving = true
			_drive_to(slot, dt, 8.0)
	elif ai:
		var goal := aim if aim != Vector3.INF else sim.enemy_guess(side)
		if goal != Vector3.INF and global_position.distance_to(goal) > KEEP:
			moving = true
			_drive_to(goal, dt, KEEP)
	settle()
	if aim == Vector3.INF:
		return
	var to := aim - global_position
	to.y = 0
	var turned := true
	if _turret:
		var want := atan2(to.x, to.z) - rotation.y
		_turret.rotation.y = rotate_toward(_turret.rotation.y, want, dt * 0.8)
		turned = absf(angle_difference(_turret.rotation.y, want)) < 0.08
		_lay_gun(aim + Vector3(0, 1.4, 0), dt * 0.35)
	elif not moving:
		# one-piece model (no separate turret): the whole tank turns to lay the gun
		var want := atan2(to.x, to.z)
		rotation.y = rotate_toward(rotation.y, want, dt * 0.5)
		turned = absf(angle_difference(rotation.y, want)) < 0.1
		_lay_hull(aim + Vector3(0, 1.4, 0), dt * 0.25)
	else:
		turned = absf(angle_difference(rotation.y, atan2(to.x, to.z))) < 0.15
	var muzzle := _muzzle(to)
	if _cool <= 0.0 and turned:
		_cool = randf_range(6.0, 9.0)
		sim.fx._flash(muzzle)
		sim.fx.explosion(muzzle, 0.3)
		sim.shell(self, muzzle, aim, foe if foe and aim == foe.global_position else null)
	if _mg <= 0.0 and man and md < 200.0:
		_machine_gun(muzzle, man, to)


## Gun elevation towards a point: -8 to +20 degrees about the trunnion, the breech stays in the turret.
func _lay_gun(target: Vector3, step: float) -> void:
	if not _gun:
		return
	var piv := _gun.global_position
	var d := target - piv
	var flat := Vector2(d.x, d.z).length()
	var want := clampf(atan2(d.y, maxf(flat, 1.0)), deg_to_rad(-8.0), deg_to_rad(20.0))
	_gun.rotation.x = rotate_toward(_gun.rotation.x, want * _raise, step)


## Where the shell leaves: the gun's tip when the model has a gun, otherwise a point ahead of the turret.
func _muzzle(dir: Vector3) -> Vector3:
	if _gun:
		return _gun.global_transform * _muzzle_local
	return global_position + dir.normalized() * 5.0 + Vector3(0, 2.4, 0)


func _machine_gun(muzzle: Vector3, man: Soldier, to: Vector3) -> void:
	_mg = randf_range(1.5, 3.0)
	sim.fx._flash(muzzle)
	sim.fx._tracer(muzzle, man.eye())
	for e in sim.enemies_near(side, man.global_position, 5.0):
		if true:
			if randf() < 0.08 * (0.35 if e.in_cover else 1.0):
				e.hit(0.0, to.normalized() * 30.0)
			else:
				e.near_miss(null, 0.3)


## Direct control by the player: W/S throttle, A/D steer, the gun follows the mouse point, click fires.
func _direct(dt: float) -> void:
	rotation.y -= drive_input.x * 0.9 * dt
	if drive_input.y != 0.0:
		var fwd := Vector3(sin(rotation.y), 0, cos(rotation.y))
		var q := global_position + fwd * SPEED * drive_input.y * dt
		if not sim.cover.inside_house(q + fwd * signf(drive_input.y) * 4.0):
			global_position = Vector3(q.x, global_position.y, q.z)
	if aim_point == Vector3.INF:
		return
	var to := aim_point - global_position
	to.y = 0
	if _turret:
		_turret.rotation.y = rotate_toward(_turret.rotation.y, atan2(to.x, to.z) - rotation.y, dt * 1.2)
		_lay_gun(aim_point, dt * 0.6)
	if fire_request and _cool <= 0.0:
		fire_request = false
		_cool = 4.0
		var dir := to.normalized() if _turret else Vector3(sin(rotation.y), 0, cos(rotation.y))
		var muzzle := _muzzle(dir)
		var foe: Tank = null
		for t in sim.tanks:
			if t.side != side and t.alive() and t.global_position.distance_to(aim_point) < 6.0:
				foe = t
		sim.fx._flash(muzzle)
		sim.fx.explosion(muzzle, 0.3)
		sim.shell(self, muzzle, aim_point if _turret else global_position + dir * global_position.distance_to(aim_point), foe)
	fire_request = false


func damage(d: float) -> void:
	if not alive():
		return
	hp -= d
	if hp > 0.0:
		return
	driver = false
	var at := global_position
	sim.fx.explosion(at + Vector3(0, 1.5, 0), 2.2)
	WarModel.paint(_model, Color(0.035, 0.03, 0.028))
	WarModel.burn(self, sim.fx._soft, Vector3(0, 2.0, 0))
	if _turret:                                    # the turret jumps off its ring
		var y := _turret.position.y
		var tw := create_tween().set_parallel()
		tw.tween_property(_turret, "position:y", y + 3.5, 0.45).set_ease(Tween.EASE_OUT)
		tw.tween_property(_turret, "rotation:z", 0.6, 0.9)
		tw.chain().tween_property(_turret, "position:y", y + 0.1, 0.5).set_ease(Tween.EASE_IN)
	for k in 5:
		sim.cover.add(at + Vector3(sin(rotation.y), 0, cos(rotation.y)) * (k - 2) * 1.6, 1.7, 1.0)
	sim.blast(at, 10.0, 90.0)
	sim.log_event("%s destruído (%s)" % [label, "EUA" if side == 0 else "Rússia"])


func _lay_hull(target: Vector3, step: float) -> void:
	if _turret or not _model:
		return
	var d := target - (global_position + Vector3(0, 2.0, 0))
	var want := clampf(atan2(d.y, maxf(Vector2(d.x, d.z).length(), 1.0)), deg_to_rad(-10.0), deg_to_rad(12.0))
	_hull_pitch = rotate_toward(_hull_pitch, want, step)
