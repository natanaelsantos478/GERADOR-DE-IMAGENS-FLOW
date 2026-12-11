class_name Commander
extends Node3D
## The player's side of the battle:
##  - command view: click selects a squad or tank (Ctrl adds), 1-9 pick a unit, Ctrl+A all; right button moves the
##    selection (hold to see the arrow, Shift = walk); G gives squads back to the AI;
##  - arrows on the ground show where every unit of the player is going (selected ones in green);
##  - map (M): small in the corner or large; left click on it moves the camera, right click orders the selection;
##  - direct control (T): third person behind a tank (W/S drive, A/D turn, mouse aims, click fires) or a soldier
##    (WASD walks, mouse looks, click shoots at the man under the cross); T or Esc returns;
##    or at the controls of a helicopter or of one jet of a fighter flight (see Aircraft: the mouse aims, V switches
##    between the view from behind and the cockpit);
##  - cinematic camera (C): turns around the action and cuts between shots by itself; C or Esc returns.
##  - aircraft: a helicopter card flies to the point of the right click and attacks there (then flies back to rearm);
##    a fighter flight card sends one jet to bomb the point; G gives them to the AI.

enum Mode { COMMAND, DIRECT, CINEMA }

var sim: CombatSim
var rig: CameraRig
var mode := Mode.COMMAND
var sel: Array = []                 # selected units: Squad, Tank, Aircraft (helicopter) or AirWing
var _rings: Array[Decal] = []
var _arrows: MeshInstance3D
var _imesh: ImmediateMesh
var _rmb := false
var _map: MapView
var _map_big := false
var _layer: CanvasLayer
var _fcam: FlightCam
var _cross: Label
var _bar: BattleUnitBar                   # unit cards along the bottom, with the order buttons
var _banners: Banners               # flags over the units in the 3D view
var _banner_hits: Array = []        # [Rect2, unit] of the flags drawn this frame (click to select)
var command_mode := "move"
var _selection_start := Vector2.INF
var _selection_end := Vector2.INF
var walk := false                   # orders are given walking instead of running
var _chase := {}                    # own unit -> [enemy unit it was sent after, where it was last sent]
var _chase_t := 0.0
# direct control
var _tank: Tank
var _man: Soldier
var _air: Aircraft                  # flown by the player
var _piloting := false
var _cockpit := false               # first person in the aircraft
var _apitch := 0.0
var _info: Label
var _nose: Label
var _ccip: Label
var _lock: Label
var _warn: HitView                   # "you are being hit, from there"
var _shooter: Label
var _dead := 0.0                     # seconds watching the aircraft that was just lost
var _dead_at := Vector3.ZERO
var _dead_dir := Vector3.BACK
var _wreck_t := 0.0
var _yaw := 0.0
var _pitch := 0.15
# cinema
var _shot_t := 0.0
var _shot := 0
var _subject: Node3D
var _orbit := 0.0
var _cam_pos := Vector3.ZERO
var _cam_look := Vector3.ZERO


func setup(s: CombatSim) -> void:
	sim = s
	rig = s.rig
	_imesh = ImmediateMesh.new()
	_arrows = MeshInstance3D.new()
	_arrows.mesh = _imesh
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.no_depth_test = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	_arrows.material_override = m
	_arrows.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_arrows)
	_layer = CanvasLayer.new()
	add_child(_layer)
	_banners = Banners.new()
	_banners.commander = self
	_layer.add_child(_banners)
	_bar = BattleUnitBar.new()
	_bar.commander = self
	_layer.add_child(_bar)
	_map = MapView.new()
	_map.commander = self
	_layer.add_child(_map)
	_map.build_picture(sim.get_parent().pack)
	_cross = Label.new()
	_cross.text = "+"
	_cross.add_theme_font_size_override("font_size", 28)
	_cross.visible = false
	_layer.add_child(_cross)
	_info = Label.new()
	_info.add_theme_font_size_override("font_size", 15)
	_info.add_theme_color_override("font_outline_color", Color.BLACK)
	_info.add_theme_constant_override("outline_size", 4)
	_info.position = Vector2(16, 16)
	_info.visible = false
	_layer.add_child(_info)
	_warn = HitView.new()
	_warn.set_anchors_preset(Control.PRESET_FULL_RECT)
	_warn.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_warn.visible = false
	_layer.add_child(_warn)
	_fcam = FlightCam.new()
	_layer.add_child(_fcam)
	_fcam.setup()
	_shooter = _marker("▼ atirador", 18)
	_shooter.add_theme_color_override("font_color", Color(1.0, 0.25, 0.2))
	_nose = _marker("o", 26)
	_ccip = _marker("[ ]", 22)
	_lock = _marker("◇", 34)
	_lock.add_theme_color_override("font_color", Color(1.0, 0.3, 0.25))
	_layout_map()
	get_viewport().size_changed.connect(_layout_map)
	var own := units()
	if not own.is_empty():
		sel = [own[0]]


func _marker(t: String, size: int) -> Label:
	var l := Label.new()
	l.text = t
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", Color(0.55, 1.0, 0.55))
	l.add_theme_color_override("font_outline_color", Color.BLACK)
	l.add_theme_constant_override("outline_size", 3)
	l.visible = false
	_layer.add_child(l)
	return l


func visible_ui(on: bool) -> void:
	_layer.visible = on
	_arrows.visible = on
	for r in _rings:
		r.visible = on and r.visible


## The player's living units: squads first, then tanks.
func units() -> Array:
	var out := []
	for s in sim.squads:
		if s.side == sim.player_side and not s.alive().is_empty():
			out.append(s)
	for t in sim.tanks:
		if t.side == sim.player_side and t.alive():
			out.append(t)
	for h in sim.helis:
		if is_instance_valid(h) and h.side == sim.player_side and h.hp > 0.0:
			out.append(h)
	for unit in sim.support_units:
		if unit.side == sim.player_side and unit.alive(): out.append(unit)
	for w in sim.wings:
		if w.side == sim.player_side and w.alive():
			out.append(w)
	return out


func _pos(u) -> Vector3:
	if u is Squad:
		return u.centre()
	if u is AirWing:
		return u.home
	return u.global_position


func _name(u) -> String:
	if u is Squad or u is AirWing:
		return u.name
	if u is Aircraft or u is SupportUnit:
		return u.label
	return "%s (tanque)" % u.label


# ------------------------------------------------------------------------------------------------- input
func _unhandled_input(e: InputEvent) -> void:
	if mode == Mode.DIRECT:
		_direct_input(e)
		return
	if mode == Mode.CINEMA:
		if e is InputEventKey and e.pressed and (e.keycode == KEY_C or e.keycode == KEY_ESCAPE):
			_set_mode(Mode.COMMAND)
		return
	if e is InputEventKey and e.pressed and not e.echo:
		var own := units()
		if e.keycode >= KEY_1 and e.keycode <= KEY_9:
			var i: int = e.keycode - KEY_1
			if i < own.size():
				_pick(own[i], e.ctrl_pressed)
				rig.position = _pos(own[i])
		elif e.keycode == KEY_A and e.ctrl_pressed:
			sel = own.duplicate()
		elif e.keycode == KEY_G:
			give_back()
		elif e.keycode == KEY_T:
			_take_control()
		elif e.keycode == KEY_C:
			_set_mode(Mode.CINEMA)
		elif e.keycode == KEY_M:
			_map_big = not _map_big
			_layout_map()
		return
	if e is InputEventKey and e.pressed and e.keycode == KEY_F:
		focus_selection()
		return
	if e is InputEventMouseMotion and _selection_start != Vector2.INF:
		_selection_end = e.position
		_banners.queue_redraw()
	if not (e is InputEventMouseButton):
		return
	if e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			_selection_start = e.position
			_selection_end = e.position
		elif _selection_start != Vector2.INF:
			if _selection_start.distance_to(e.position) > 12.0:
				var area := Rect2(_selection_start, e.position - _selection_start).abs()
				if not e.ctrl_pressed: sel.clear()
				for unit in units():
					var world_pos := _pos(unit)
					if not rig.cam.is_position_behind(world_pos) and area.has_point(rig.cam.unproject_position(world_pos)) and not sel.has(unit): sel.append(unit)
			_selection_start = Vector2.INF
			_selection_end = Vector2.INF
	if e.button_index == MOUSE_BUTTON_RIGHT:
		_rmb = e.pressed
		if not e.pressed:
			var hit = sim._ground_under_mouse(e.position)
			var foe = _enemy_at(e.position, hit)
			if foe != null:
				attack_unit(foe, not (walk or Input.is_key_pressed(KEY_SHIFT)))
			elif hit != null:
				order(hit, not (walk or Input.is_key_pressed(KEY_SHIFT)))
		return
	if e.button_index == MOUSE_BUTTON_LEFT and e.pressed:
		for bh in _banner_hits:
			if (bh[0] as Rect2).has_point(e.position):
				_pick(bh[1], e.ctrl_pressed)
				if e.double_click:
					rig.position = _pos(bh[1])
				return
		var hit = sim._ground_under_mouse(e.position)
		if hit == null:
			return
		var best = null
		var bd := 30.0
		for u in units():
			var d := _pos(u).distance_to(hit)
			if d < bd:
				bd = d
				best = u
		if best != null:
			_pick(best, e.ctrl_pressed)


func _pick(u, add: bool) -> void:
	if add:
		if sel.has(u):
			sel.erase(u)
		else:
			sel.append(u)
	else:
		sel = [u]


## The enemy unit (one the player can see marked) under the mouse: its mark on screen or within 35 m of the click.
func _enemy_at(screen: Vector2, hit):
	var best = null
	var bd := 40.0
	for contact in known_contacts():
		var p: Vector3 = contact[1]
		if rig.cam.is_position_behind(p):
			continue
		var d := minf(rig.cam.unproject_position(p).distance_to(screen), rig.cam.unproject_position(p + Vector3(0, 9, 0)).distance_to(screen))
		if hit != null:
			d = minf(d, (hit as Vector3).distance_to(p) * 1.15)
		if d < bd:
			bd = d
			best = contact[0]
	return best


## Range at which a unit sent after an enemy stops closing in and fights it.
static func _reach(u) -> float:
	return 450.0 if u is Tank else 120.0


## Right click on an enemy: the ground units selected go after that unit (wherever it moves) and fight it once in
## range, instead of walking to the spot where it stood; aircraft and support attack it where it is.
func attack_unit(foe, run := true) -> void:
	sel = sel.filter(func(u): return _ok(u))
	if sel.is_empty():
		return
	var at := _pos(foe)
	for u in sel:
		if u is Squad or u is Tank:
			_chase[u] = [foe, Vector3.INF, run]
		elif u is Aircraft:
			u.ai = false
			u.order_to(at)
		elif u is SupportUnit:
			u.ai = false
			u.order_attack(at)
		elif u is AirWing:
			if u.strike(at):
				sim.log_event("ataque aéreo pedido (%s)" % u.name)
	sim.log_event("atacar %s" % _name(foe))
	_follow_chases(true)


## Keeps each chase going: re-aims at where the enemy is now, stops at fighting range (squads then fight on their
## own, tanks fire at it), and ends when either side of it is gone.
func _follow_chases(now := false) -> void:
	if _chase.is_empty():
		return
	for u in _chase.keys():
		var c: Array = _chase[u]
		var foe = c[0]
		if not _ok(u) or not is_instance_valid(foe) or health(foe) <= 0.0:
			_chase.erase(u)
			if _ok(u) and u is Squad:
				u.release()              # the target is gone: the squad looks for the next fight by itself
			continue
		var me := _pos(u)
		var at := _pos(foe)
		sim.spot(u.side, foe, at, 8.0)  # the unit keeps it in sight while it goes after it
		var flat := Vector3(at.x - me.x, 0, at.z - me.z)
		if flat.length() <= _reach(u):
			if u is Squad and u.mode == Squad.Mode.PLAYER:
				u.release()              # in range: fight it (cover, fire, flank) instead of standing in the open
			elif u is Tank:
				u.goal_override = Vector3.INF
			c[1] = Vector3.INF
			continue
		# out of range: close in to just inside it, re-ordered only when the enemy has moved
		var stop := at - flat.normalized() * _reach(u) * 0.7
		stop.y = sim.terrain.data.get_height(stop)
		if now or c[1] == Vector3.INF or (c[1] as Vector3).distance_to(stop) > 20.0:
			c[1] = stop
			if u is Squad:
				u.order_move(stop, c[2])
			else:
				u.order_move(stop)


## Move the selection to p, in a line across the way (35 m between units).
func order(p: Vector3, run := true) -> void:
	sel = sel.filter(func(u): return _ok(u))
	if sel.is_empty():
		return
	for u in sel:
		_chase.erase(u)                 # a plain move order ends a chase
	# aircraft go to the point itself: a helicopter attacks there, a fighter flight sends one jet to bomb it
	for u in sel:
		if u is Aircraft:
			u.ai = false
			u.order_to(p)
		elif u is SupportUnit:
			u.ai = false
			if command_mode == "attack": u.order_attack(p)
			else: u.order_move(p)
		elif u is AirWing:
			if u.strike(p):
				sim.log_event("ataque aéreo pedido (%s)" % u.name)
	var ground := sel.filter(func(u): return u is Squad or u is Tank)
	if ground.is_empty():
		return
	var c := Vector3.ZERO
	for u in ground:
		c += _pos(u)
	c /= ground.size()
	var dir := p - c
	dir.y = 0
	dir = dir.normalized() if dir.length() > 1.0 else Vector3.FORWARD
	var right := dir.cross(Vector3.UP).normalized()
	for i in ground.size():
		var q := p + right * ((i - (ground.size() - 1) * 0.5) * 35.0)
		q.y = sim.terrain.data.get_height(q)
		if ground[i] is Squad:
			ground[i].order_move(q, run)
		else:
			ground[i].order_move(q)


# ---------------------------------------------------------------------------------------- direct control
func _take_control() -> void:
	if sel.is_empty():
		return
	var u = sel[0]
	if u is Tank:
		_tank = u
		_tank.driver = true
		_yaw = _tank.rotation.y
	elif u is Squad:
		var a: Array = u.alive()
		if a.is_empty():
			return
		_man = a[0]
		_yaw = _man.rotation.y
	elif u is Aircraft and u.hp > 0.0:
		_air = u
	elif u is AirWing:
		_air = u.launch_pilot()
		if _air == null:
			sim.log_event("nenhum caça pronto em %s" % u.name)
			return
	else:
		return
	if _air:
		_piloting = true
		_air.take_pilot()
		_yaw = atan2(_air.global_basis.z.x, _air.global_basis.z.z)
		_apitch = 0.0
		rig.cam.fov = 65.0
	_set_mode(Mode.DIRECT)


func _release_control() -> void:
	if _tank:
		_tank.driver = false
		_tank.drive_input = Vector2.ZERO
	if _piloting:
		_piloting = false
		if is_instance_valid(_air):
			_air.release_pilot()
		_air = null
		rig.cam.fov = 55.0
		_fcam.clear()
	_dead = 0.0
	_wreck_t = 0.0
	for l in [_info, _nose, _ccip, _lock, _warn, _shooter]:
		l.visible = false
	_tank = null
	_man = null
	_set_mode(Mode.COMMAND)


func _direct_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and (e.keycode == KEY_T or e.keycode == KEY_ESCAPE):
		_release_control()
		return
	# the map works at the controls too (bigger in the middle, or back in the corner)
	if e is InputEventKey and e.pressed and not e.echo and e.keycode == KEY_M:
		_map_big = not _map_big
		_layout_map()
		return
	if _piloting:
		if _dead > 0.0:
			return
		if e is InputEventMouseMotion:
			_yaw -= e.relative.x * 0.0025
			_apitch = clampf(_apitch - e.relative.y * 0.0025, -1.3, 1.3)
		elif e is InputEventKey and e.pressed and not e.echo:
			if e.keycode == KEY_V:
				_cockpit = not _cockpit
			elif e.keycode == KEY_SPACE and is_instance_valid(_air) and _air.jet:
				_air.drop_bomb()
			elif e.keycode == KEY_F and is_instance_valid(_air):
				_air.fire_missile()
		elif e is InputEventMouseButton and e.pressed and is_instance_valid(_air):
			if e.button_index == MOUSE_BUTTON_LEFT and not _air.jet:
				_air.fire_rocket(_aim_point())
			elif e.button_index == MOUSE_BUTTON_RIGHT and _air.jet:
				_air.fire_missile()
			elif e.button_index == MOUSE_BUTTON_WHEEL_UP and _air.jet:
				_air.throttle = minf(1.0, _air.throttle + 0.1)
			elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN and _air.jet:
				_air.throttle = maxf(0.0, _air.throttle - 0.1)
		return
	if e is InputEventMouseMotion:
		_yaw -= e.relative.x * 0.003
		_pitch = clampf(_pitch + e.relative.y * 0.002, -0.35, 0.8)
	elif e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT:
		if _tank:
			_tank.fire_request = true
		elif _man:
			_man_shoot()


func _aim_point() -> Vector3:
	var vp := get_viewport().get_visible_rect().size
	var hit = sim._ground_under_mouse(vp * 0.5)
	return hit if hit != null else Vector3.INF


func _man_shoot() -> void:
	if not _man.alive() or _man._cool > 0.0: return
	if _man.mag <= 0:
		if _man.reserve > 0:
			var amount := mini(Soldier.MAG, _man.reserve)
			_man.reserve -= amount
			_man.mag = amount
			_man._cool = 2.6
		return
	var cam := rig.cam
	var o := cam.global_position
	var d := -cam.global_transform.basis.z
	var best: Soldier = null
	var ba := 0.12                     # ~7 degrees around the cross
	for e in sim.enemies_of(_man.side):
		var to := (e.eye() - o).normalized()
		var ang := acos(clampf(to.dot(d), -1.0, 1.0))
		if ang < ba and sim.line_of_sight(_man.eye(), e.eye()):
			ba = ang
			best = e
	if best:
		_man.enemy = best
		_man._fire(1.4)
		sim.mark_struck(best)
	else:
		sim.fx._flash(_man.eye() + d)
		_man._cool = 0.4


func _direct(dt: float) -> void:
	if _piloting:
		_fly(dt)
		return
	var cam := rig.cam
	var target: Node3D = _tank if _tank else _man
	if target == null or not is_instance_valid(target) or (_tank and not _tank.alive()) or (_man and not _man.alive()):
		_release_control()
		return
	var fwd := Vector3(sin(_yaw), 0, cos(_yaw))
	var right := Vector3(fwd.z, 0, -fwd.x)
	var w := float(Input.is_key_pressed(KEY_W)) - float(Input.is_key_pressed(KEY_S))
	var sd := float(Input.is_key_pressed(KEY_D)) - float(Input.is_key_pressed(KEY_A))
	var back := 16.0 if _tank else 3.6
	var up := 6.0 if _tank else 1.9
	if _tank:
		_tank.drive_input = Vector2(sd, w)
		_tank.aim_point = _aim_point()
		fwd = Vector3(sin(_yaw), 0, cos(_yaw))
	elif _man:
		var mv := fwd * w - right * sd
		if mv.length() > 0.1:
			_man.move_to(_man.global_position + mv.normalized() * 4.0, not Input.is_key_pressed(KEY_SHIFT), true)
	var pos := target.global_position - fwd * back + Vector3(0, up, 0) - right * (0.0 if _tank else -0.8)
	var g := sim.terrain.data.get_height(pos)
	if not is_nan(g):
		pos.y = maxf(pos.y, g + 1.2)
	cam.global_position = cam.global_position.lerp(pos, 1.0 - exp(-12.0 * dt))
	var look := target.global_position + Vector3(0, up * 0.6, 0) + fwd * 30.0 - Vector3(0, _pitch * 30.0, 0)
	cam.look_at(look, Vector3.UP)
	_cross.visible = true
	var vp := get_viewport().get_visible_rect().size
	_cross.position = vp * 0.5 - Vector2(8, 18)


func _key(k: Key) -> float:
	return 1.0 if Input.is_key_pressed(k) else 0.0


## At the controls of an aircraft: the camera looks where the mouse points (behind the aircraft, or from the cockpit
## with V); the jet steers itself towards that direction, the helicopter turns to it.
func _fly(dt: float) -> void:
	if _dead > 0.0 or not is_instance_valid(_air) or _air.hp <= 0.0:
		_fcam.clear()
		_death_view(dt)
		return
	var a := _air
	_dead_at = a.global_position
	_hit_warning(a)
	var cam := rig.cam
	var look := Vector3(sin(_yaw) * cos(_apitch), sin(_apitch), cos(_yaw) * cos(_apitch))
	a.pilot_aim = look
	if a.jet:
		a.pilot_in = Vector3(_key(KEY_D) - _key(KEY_A), _key(KEY_W) - _key(KEY_S), _key(KEY_E) - _key(KEY_Q))
		a.gun_held = Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
		a.burner = Input.is_key_pressed(KEY_SHIFT)
		a.brake = Input.is_key_pressed(KEY_CTRL)
	else:
		a.pilot_yaw = _yaw
		a.pilot_in = Vector3(_key(KEY_D) - _key(KEY_A), _key(KEY_SPACE) - _key(KEY_CTRL), _key(KEY_W) - _key(KEY_S))
		a.gun_held = Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
	if _cockpit:
		if a.jet:
			var eye := a.eye if a.eye != Vector3.INF else Vector3(0, a.size.y * 0.62, a.size.x * 0.27)
			cam.global_transform = Transform3D(a.global_basis * Basis(Vector3.UP, PI), a.global_position + a.global_basis * eye)
		else:
			cam.global_position = a.global_position + a.global_basis * Vector3(0, a.size.y * 0.3, a.size.x * 0.5 + 0.4)     # the gunner's sight at the nose
			cam.look_at(cam.global_position + look, Vector3.UP)
	else:
		var p := a.global_position - look * (32.0 if a.jet else 22.0) + Vector3(0, 7.0 if a.jet else 5.0, 0)
		var aim_pt := a.global_position + look * 150.0
		var cam_up := Vector3.UP
		if a.jet:
			p = _fcam.chase_pos(dt, a, look)         # the view swings on a spring round the jet
			aim_pt = _fcam.look_point(a)
			cam_up = _fcam.up_vector(a)
		var g := sim.terrain.data.get_height(p)
		if not is_nan(g):
			p.y = maxf(p.y, g + 2.0)
		cam.global_position = p if a.jet else cam.global_position.lerp(p, 1.0 - exp(-10.0 * dt))
		cam.look_at(aim_pt, cam_up)
	if a.jet:
		_fcam.apply(dt, a, cam)                      # field of view, buffet, Mach and G effects
	# sights: + where the mouse aims, o where the nose points, [ ] where a bomb would fall
	_put(_cross, a.global_position + look * 1500.0, Vector2(8, 18))
	_put(_nose, a.global_position + a.global_basis.z * 1500.0 if a.jet else Vector3.INF, Vector2(7, 18))
	_put(_ccip, a.bomb_point()[0] if a.jet and a.bombs > 0 else Vector3.INF, Vector2(12, 15))
	_put(_lock, a.lock.global_position + Vector3(0, 2, 0) if a.lock and is_instance_valid(a.lock) else Vector3.INF, Vector2(12, 24))
	var alt := a.global_position.y - a._ground(a.global_position)
	var locked := "ALVO TRAVADO" if a.lock and is_instance_valid(a.lock) else "sem alvo (o míssil vai no +)"
	if a.jet:
		var eng := "PÓS-COMBUSTÃO" if a.burner else ("FREIO AERODINÂMICO" if a.brake else "motor %d%%" % (a.throttle * 100))
		_info.text = "%s  ·  %d km/h  ·  altura %d m  ·  %s\ncanhão %d  ·  mísseis %d  ·  bombas %d  ·  %s\n" % [Aircraft.NAMES.get(a.model_key, "Caça"), a.speed * 3.6, alt, eng, maxi(a.rounds, 0), a.missiles, a.bombs, locked] \
			+ "Mouse: para onde o avião vai   W/S ou roda: motor   Shift: pós-combustão   Ctrl: freio   A/D: rolar   Q/E: leme\n" \
			+ "Clique esq.: canhão   Clique dir. ou F: míssil (trava no inimigo perto do +)   Espaço: bomba (cai no [ ])   V: cabine   T/Esc: sair"
	else:
		_info.text = "%s  ·  %d km/h  ·  altura %d m  ·  casco %d%%\ncanhão %d  ·  foguetes %d  ·  mísseis %d  ·  %s\n" % [a.label, a.speed * 3.6, alt, maxi(int(a.hp), 0), maxi(a.rounds, 0), a._shots, a.missiles, locked] \
			+ "WASD: mover   Espaço/Ctrl: subir/descer   Mouse: virar e mirar\n" \
			+ "Clique esq.: foguete   Clique dir.: canhão   F: míssil guiado   V: cabine   T/Esc: sair (volta à base)"
	if a.jet and a.rolling:
		_info.text = "NA PISTA %s  ·  %d km/h  ·  motor %d%%\nSegure W (ou Shift) para acelerar   A/D: direção   Ctrl: freio\nAcima de 270 km/h aponte o mouse para cima para decolar" % [sim.airfield.get("ref", ""), a.speed * 3.6, a.throttle * 100]
	_info.position = Vector2(16, get_viewport().get_visible_rect().size.y - 110.0)
	_info.visible = true


## Red frame and an arrow towards whoever hit the aircraft, and a mark on him, for a moment after each hit.
func _hit_warning(a: Aircraft) -> void:
	var age := (Time.get_ticks_msec() - a.hit_ms) / 1000.0
	_warn.visible = age < 2.5
	if not _warn.visible:
		_shooter.visible = false
		return
	var rel := rig.cam.global_basis.inverse() * (a.hit_from - a.global_position)
	_warn.angle = atan2(rel.x, -rel.z)
	_warn.strength = clampf(1.0 - age / 2.5, 0.0, 1.0)
	var sides := ["à frente", "à frente, à direita", "à direita", "atrás, à direita", "atrás", "atrás, à esquerda", "à esquerda", "à frente, à esquerda"]
	_warn.text = "ATINGIDO · tiros de infantaria %s, a %d m · casco %d%%" % [sides[posmod(roundi(_warn.angle / (PI / 4.0)), 8)],
		a.hit_from.distance_to(a.global_position), maxi(int(a.hp), 0)]
	_warn.queue_redraw()
	_put(_shooter, a.hit_from, Vector2(40, 22))


## The aircraft is lost: the camera stands off and follows it down, says what happened, and returns by itself
## 3 s after the wreck is on the ground (T or Esc: at once).
func _death_view(dt: float) -> void:
	var alive_node := is_instance_valid(_air)
	if _dead == 0.0:
		_dead_dir = -Vector3(sin(_yaw), 0, cos(_yaw))
		for l in [_info, _nose, _ccip, _lock, _shooter, _cross]:
			l.visible = false
	_dead += dt
	var at := _air.global_position if alive_node else _dead_at
	if not alive_node or _air._wreck:
		_wreck_t += dt
	var cam := rig.cam
	var p := at + _dead_dir * 55.0 + Vector3(0, 22.0, 0)
	var g := sim.terrain.data.get_height(p)
	if not is_nan(g):
		p.y = maxf(p.y, g + 6.0)
	cam.global_position = p if _dead <= dt else cam.global_position.lerp(p, 1.0 - exp(-4.0 * dt))
	cam.look_at(at, Vector3.UP)
	_warn.visible = true
	_warn.strength = 0.0
	var heli := alive_node and not _air.jet
	_warn.text = ("ABATIDO por tiros de infantaria" if heli and _air.hit_from != Vector3.INF else "AERONAVE PERDIDA · bateu no chão") \
		+ "   (T ou Esc: voltar)"
	_warn.queue_redraw()
	if _wreck_t > 3.0 or _dead > 20.0:
		_release_control()
		rig.place(at, rad_to_deg(atan2(_dead_dir.x, _dead_dir.z)), 120.0, -0.5)


class HitView extends Control:
	var angle := 0.0
	var strength := 0.0
	var text := ""

	func _draw() -> void:
		var f := ThemeDB.fallback_font
		if strength > 0.0:
			var c := size * 0.5
			var red := Color(1.0, 0.12, 0.08, 0.35 + 0.6 * strength)
			draw_rect(Rect2(Vector2.ZERO, size), Color(1.0, 0.05, 0.0, 0.5 * strength), false, 18.0)
			var d := Vector2(sin(angle), -cos(angle))
			var r := minf(size.x, size.y) * 0.3
			draw_arc(c, r, d.angle() - 0.35, d.angle() + 0.35, 24, red, 10.0)
			var tip := c + d * (r + 34.0)
			var n := Vector2(-d.y, d.x)
			draw_colored_polygon(PackedVector2Array([tip, c + d * (r + 10.0) + n * 18.0, c + d * (r + 10.0) - n * 18.0]), red)
		var w := f.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, 22).x
		var at := Vector2((size.x - w) * 0.5, size.y * 0.16)
		draw_string_outline(f, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, 6, Color.BLACK)
		draw_string(f, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1, 22, Color(1.0, 0.45, 0.38))


func _put(l: Label, p: Vector3, half: Vector2) -> void:
	var cam := rig.cam
	l.visible = p != Vector3.INF and not cam.is_position_behind(p)
	if l.visible:
		l.position = cam.unproject_position(p) - half


# -------------------------------------------------------------------------------------------- cinema
func _set_mode(m: Mode) -> void:
	mode = m
	var free_cam := m == Mode.COMMAND
	rig.set_process(free_cam)
	rig.set_process_unhandled_input(free_cam)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if m == Mode.DIRECT else Input.MOUSE_MODE_VISIBLE
	_cross.visible = m == Mode.DIRECT
	_map.visible = m != Mode.CINEMA
	_bar.visible = m == Mode.COMMAND
	_banners.visible = m != Mode.CINEMA          # at the controls too: enemy marks and the health of what was hit
	sim._hud.visible = m != Mode.CINEMA
	if m == Mode.CINEMA:
		_shot_t = 0.0
		_cam_pos = rig.cam.global_position
		_cam_look = rig.position
	if free_cam:
		rig._apply()
	sim._update_hud()


func _pick_subject() -> Node3D:
	var pool := []
	for t in sim.tanks:
		if t.alive():
			pool.append([t, 2.0])
	for s in sim.squads:
		var a: Array = s.alive()
		if a.is_empty():
			continue
		var w := 3.0 if s.mode == Squad.Mode.FIREFIGHT or s.mode == Squad.Mode.FLANK else 1.0
		pool.append([a[randi() % a.size()], w])
	if pool.is_empty():
		return null
	var tot := 0.0
	for p in pool:
		tot += p[1]
	var r := randf() * tot
	for p in pool:
		r -= p[1]
		if r <= 0.0:
			return p[0]
	return pool[0][0]


func _cinema(dt: float) -> void:
	_shot_t -= dt
	if _shot_t <= 0.0 or _subject == null or not is_instance_valid(_subject):
		_shot_t = randf_range(6.0, 9.0)
		_shot = (_shot + 1 + randi() % 3) % 4
		_subject = _pick_subject()
		_orbit = randf() * TAU
		if _subject:
			# cut: jump straight to the new framing
			_cam_pos = _cinema_eye(_subject.global_position, 0.0)
			_cam_look = _subject.global_position
	if _subject == null:
		return
	_orbit += dt * (0.18 if _shot == 0 else 0.05)
	var at := _subject.global_position
	var eye := _cinema_eye(at, dt)
	_cam_pos = _cam_pos.lerp(eye, 1.0 - exp(-3.0 * dt))
	_cam_look = _cam_look.lerp(at + Vector3(0, 1.5, 0), 1.0 - exp(-4.0 * dt))
	var cam := rig.cam
	cam.global_position = _cam_pos
	cam.look_at(_cam_look, Vector3.UP)


func _cinema_eye(at: Vector3, _dt: float) -> Vector3:
	var dir := Vector3(sin(_orbit), 0, cos(_orbit))
	var eye: Vector3
	match _shot:
		0: eye = at + dir * 45.0 + Vector3(0, 14.0, 0)          # slow orbit
		1: eye = at + dir * 22.0 + Vector3(0, 1.4, 0)           # low, from the grass
		2: eye = at + dir * 260.0 + Vector3(0, 180.0, 0)        # high over the field
		_:
			# behind the subject, as if following it
			var f := Vector3(sin(_subject.rotation.y), 0, cos(_subject.rotation.y))
			eye = at - f * 14.0 + Vector3(0, 4.0, 0)
	var g := sim.terrain.data.get_height(eye)
	if not is_nan(g):
		eye.y = maxf(eye.y, g + 1.2)
	return eye


# ------------------------------------------------------------------------------ rings, arrows, HUD, map
func _process(dt: float) -> void:
	if mode == Mode.DIRECT:
		_direct(dt)
		if _man and Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT): _man_shoot()
	elif mode == Mode.CINEMA:
		_cinema(dt)
	_chase_t -= dt
	if _chase_t <= 0.0:
		_chase_t = 0.5
		_follow_chases()
	_draw_rings()
	_draw_arrows()
	_map.queue_redraw()
	_bar.queue_redraw()
	_banners.queue_redraw()


var _lit_sel: Array = []


## The units chosen get the outline around their models (blue: own, red: enemy); it goes when they are let go.
func _outline_selection() -> void:
	for u in _lit_sel:
		if is_instance_valid(u) and not sel.has(u):
			for n in CombatSim.group_nodes([u]):
				CombatSim.set_outline(n, null)
	for u in sel:
		if not _lit_sel.has(u):
			for n in CombatSim.group_nodes([u]):
				CombatSim.set_outline(n, sim.side_outline(u.side))
		elif u is Squad:
			for m in u.members:
				if not m.alive():
					CombatSim.set_outline(m, null)
	_lit_sel = sel.duplicate()


func _draw_rings() -> void:
	sel = sel.filter(func(u): return _ok(u))
	_outline_selection()
	while _rings.size() < sel.size():
		var r := Decal.new()
		r.texture_albedo = CombatSim.ring_texture()
		r.modulate = Color(0.35, 1.0, 0.45, 0.85)
		r.cull_mask = 1 << 19   # ground only
		add_child(r)
		_rings.append(r)
	for i in _rings.size():
		var r: Decal = _rings[i]
		r.visible = i < sel.size() and mode != Mode.CINEMA and _layer.visible
		if r.visible:
			var big: bool = sel[i] is Squad
			r.size = Vector3(26.0, 20.0, 26.0) if big else Vector3(14.0, 12.0, 14.0)
			r.global_position = _pos(sel[i]) + Vector3(0, 2.0, 0)


func _draw_arrows() -> void:
	_imesh.clear_surfaces()
	if mode == Mode.CINEMA or not _layer.visible:
		return
	var width := clampf(rig.dist / 40.0, 1.0, 10.0)
	_imesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	var drew := false
	for u in units():
		var to := Vector3.INF
		if _chase.has(u) and is_instance_valid(_chase[u][0]):
			# sent after an enemy: a red arrow to that enemy, wherever it is now
			_arrow(_pos(u), _pos(_chase[u][0]), width, Color(1.0, 0.2, 0.15, 0.9 if sel.has(u) else 0.6))
			drew = true
			continue
		if u is Squad and u.mode == Squad.Mode.PLAYER:
			to = u.objective
		elif u is Tank and u.goal_override != Vector3.INF:
			to = u.goal_override
		elif u is Aircraft and u.order_p != Vector3.INF:
			to = u.order_p
		if to == Vector3.INF or _pos(u).distance_to(to) < 8.0:
			continue
		var col := Color(0.35, 1.0, 0.45, 0.8) if sel.has(u) else Color(1, 1, 1, 0.5)
		_arrow(_pos(u), to, width, col)
		drew = true
	if _rmb and not sel.is_empty():
		var hit = sim._ground_under_mouse(get_viewport().get_mouse_position())
		if hit != null:
			var c := Vector3.ZERO
			for u in sel:
				c += _pos(u)
			_arrow(c / sel.size(), hit, width, Color(1.0, 0.85, 0.2, 0.85))
			drew = true
	if not drew:
		# an empty surface is not allowed: one invisible triangle
		for k in 3:
			_imesh.surface_set_color(Color(0, 0, 0, 0))
			_imesh.surface_add_vertex(Vector3.ZERO)
	_imesh.surface_end()


## Ribbon over the relief from a to b with an arrow head.
func _arrow(a: Vector3, b: Vector3, w: float, col: Color) -> void:
	var flat := b - a
	flat.y = 0
	var L := flat.length()
	if L < 1.0:
		return
	var dir := flat / L
	var side := Vector3(dir.z, 0, -dir.x) * w * 0.5
	var head := minf(w * 4.0, L * 0.4)
	var steps := clampi(int((L - head) / 8.0), 1, 200)
	var prev := Vector3.INF
	for k in steps + 1:
		var p := a + dir * ((L - head) * k / steps)
		p.y = _ground(p) + 0.6
		if prev != Vector3.INF:
			_quad(prev - side, prev + side, p + side, p - side, col)
		prev = p
	var tip := b
	tip.y = _ground(tip) + 0.6
	_imesh.surface_set_color(col)
	_imesh.surface_add_vertex(prev - side * 2.2)
	_imesh.surface_add_vertex(prev + side * 2.2)
	_imesh.surface_add_vertex(tip)


func _quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, col: Color) -> void:
	for v in [a, b, c, a, c, d]:
		_imesh.surface_set_color(col)
		_imesh.surface_add_vertex(v)


func _ground(p: Vector3) -> float:
	var h := sim.terrain.data.get_height(p)
	return 0.0 if is_nan(h) else h


func _layout_map() -> void:
	var vp := get_viewport().get_visible_rect().size
	var s := minf(vp.x, vp.y) * 0.82 if _map_big else 240.0
	_map.size = Vector2(s, s)
	_map.position = Vector2((vp.x - s) * 0.5, (vp.y - s) * 0.5) if _map_big else Vector2(vp.x - s - 16.0, vp.y - s - 16.0)
	_banners.size = vp
	var bw := vp.x - (240.0 + 48.0)
	_bar.size = Vector2(bw, BattleUnitBar.H)
	_bar.position = Vector2(16.0, vp.y - BattleUnitBar.H - 16.0)


func hud_text() -> String:
	var men := sim.enemies_of(sim.player_side).size()
	var enemy_tanks := 0
	for tk in sim.tanks:
		if tk.side != sim.player_side and tk.alive():
			enemy_tanks += 1
	var t := "Inimigo: %d soldados, %d tanques" % [men, enemy_tanks]
	if mode == Mode.DIRECT:
		t += "\nCONTROLE DIRETO · W/S/A/D mover · mouse mirar · clique atirar · T ou Esc sair"
	return t


## Unit health 0..1: men standing in a squad, hull points of a tank.
func health(u) -> float:
	if u is Squad:
		return float(u.alive().size()) / maxf(1.0, float(u.members.size()))
	if u is AirWing:
		return float(u.ready) / maxf(1.0, float(u.count))
	if u is Aircraft or u is SupportUnit:
			return clampf(u.hp / 100.0, 0.0, 1.0)
	return clampf(u.hp / 160.0, 0.0, 1.0)


func _ok(u) -> bool:
	if u is AirWing:
		return u.alive()
	if u is Squad:
		return not u.alive().is_empty()
	return is_instance_valid(u) and ((u is Tank and u.alive()) or ((u is Aircraft or u is SupportUnit) and u.hp > 0.0))


func give_back() -> void:
	for u in sel:
		_chase.erase(u)
		if u is Squad:
			u.release()
		elif u is Tank:
			u.ai = true
			u.goal_override = Vector3.INF
		elif u is Aircraft or u is AirWing or u is SupportUnit:
			u.ai = true


## Map of the field: land cover colours, the player's units, enemies the player's men can see near them,
## the camera's spot. Left click moves the camera, right click orders the selection.
class MapView:
	extends Control

	var commander: Commander
	var _tex: Texture2D
	var _span := 11000.0

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP

	func build_picture(pack: BattlePack) -> void:
		_span = pack.span_m
		var lc := pack.landcover
		var n := 512
		var img := Image.create_empty(n, n, false, Image.FORMAT_RGB8)
		var src := lc.duplicate() as Image
		src.resize(n, n, Image.INTERPOLATE_NEAREST)
		var col := {0: Color(0.55, 0.55, 0.45), 1: Color(0.45, 0.62, 0.32), 2: Color(0.5, 0.66, 0.3), 3: Color(0.78, 0.72, 0.5),
			4: Color(0.7, 0.6, 0.45), 5: Color(0.2, 0.42, 0.18), 6: Color(0.14, 0.32, 0.16), 7: Color(0.62, 0.6, 0.58),
			8: Color(0.75, 0.55, 0.5), 9: Color(0.25, 0.45, 0.75), 10: Color(0.55, 0.52, 0.5), 11: Color(0.3, 0.3, 0.3), 12: Color(0.95, 0.95, 0.97)}
		for y in n:
			for x in n:
				img.set_pixel(x, y, col.get(int(src.get_pixel(x, y).r8), Color(0.5, 0.5, 0.5)))
		_tex = ImageTexture.create_from_image(img)

	func _to_map(p: Vector3) -> Vector2:
		return Vector2((p.x / _span + 0.5) * size.x, (p.z / _span + 0.5) * size.y)

	func _to_world(m: Vector2) -> Vector3:
		var p := Vector3((m.x / size.x - 0.5) * _span, 0.0, (m.y / size.y - 0.5) * _span)
		p.y = commander.sim.terrain.data.get_height(p)
		return p

	func _gui_input(e: InputEvent) -> void:
		if e is InputEventMouseButton and e.pressed:
			var p := _to_world(e.position)
			if e.button_index == MOUSE_BUTTON_LEFT:
				commander.rig.position = p
			elif e.button_index == MOUSE_BUTTON_RIGHT:
				commander.order(p, not (commander.walk or Input.is_key_pressed(KEY_SHIFT)))
			accept_event()

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0, 0, 0, 0.6))
		if _tex:
			draw_texture_rect(_tex, Rect2(Vector2(2, 2), size - Vector2(4, 4)), false)
		var sim := commander.sim
		var own := commander.units()
		for u in own:
			var p := _to_map(commander._pos(u))
			var c := Color(0.3, 1.0, 0.4) if commander.sel.has(u) else Color(0.3, 0.6, 1.0)
			if u is Tank:
				draw_rect(Rect2(p - Vector2(4, 4), Vector2(8, 8)), c)
			else:
				draw_circle(p, 4.0, c)
		for contact in commander.known_contacts():
			draw_circle(_to_map(contact[1]), 4.0, Color(1.0, 0.25, 0.2))
		# what the player drives (jet, helicopter, tank, soldier): a yellow arrow pointing where it heads
		var me: Node3D = null
		if commander._piloting and is_instance_valid(commander._air):
			me = commander._air
		elif commander._tank and is_instance_valid(commander._tank):
			me = commander._tank
		elif commander._man and is_instance_valid(commander._man):
			me = commander._man
		if me:
			var mp := _to_map(me.global_position)
			var f := me.global_basis.z
			var d := Vector2(f.x, f.z).normalized() if Vector2(f.x, f.z).length() > 0.01 else Vector2(0, -1)
			var side := Vector2(-d.y, d.x)
			draw_colored_polygon(PackedVector2Array([mp + d * 10.0, mp - d * 6.0 + side * 6.0, mp - d * 3.0, mp - d * 6.0 - side * 6.0]), Color(1.0, 0.85, 0.2))
		else:
			var cp := _to_map(commander.rig.position)
			draw_arc(cp, 6.0, 0, TAU, 16, Color(1, 1, 1), 1.5)
		draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.5), false, 1.0)


## Unit cards along the bottom of the screen (as in Total War): one card per unit with its number key, kind,
## strength (men standing or hull) and morale; click selects (Ctrl adds), double click goes to the unit.
## Above the cards, the order buttons.
class Banners:
	extends Control

	var commander: Commander

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		commander._banner_hits.clear()
		if commander._selection_start != Vector2.INF and commander._selection_end != Vector2.INF:
			var rect := Rect2(commander._selection_start, commander._selection_end - commander._selection_start).abs()
			draw_rect(rect, Color(0.3, 0.7, 1.0, 0.12))
			draw_rect(rect, Color(0.4, 0.8, 1.0, 0.85), false, 1.5)
		var cam := commander.rig.cam
		var f := ThemeDB.fallback_font
		var sim := commander.sim
		var marked := {}
		# enemies: a red mark; the ones hit by what the player fired also show their health (and those not otherwise
		# marked, e.g. with hard controls, get the mark while their health shows)
		for contact in commander.known_contacts():
			marked[contact[0]] = true
			var hit: bool = sim.struck.has(contact[0]) and float(sim.struck[contact[0]]) > sim.time
			_enemy(cam, f, contact[1], commander.health(contact[0]) if hit else -1.0)
		for u in sim.struck.keys():
			if not is_instance_valid(u) or float(sim.struck[u]) <= sim.time or commander.health(u) <= 0.0:
				sim.struck.erase(u)
			elif not marked.has(u):
				_enemy(cam, f, commander._pos(u), commander.health(u))
		if commander.mode != Commander.Mode.COMMAND:
			return
		var own := commander.units()
		var eyes := []
		for i in own.size():
			var u = own[i]
			eyes.append(commander._pos(u))
			var on: bool = commander.sel.has(u)
			var col := Color(0.3, 0.9, 0.4) if on else Color(0.25, 0.5, 0.95)
			var r = _flag(cam, f, commander._pos(u) + Vector3(0, 9.0 if u is Squad else 6.0, 0), str(i + 1) if i < 9 else "", col, commander.health(u))
			if r != null:
				commander._banner_hits.append([r, u])

	## A red mark over an enemy unit (a down-pointing triangle); with hp >= 0 its health bar and percentage above it.
	func _enemy(cam: Camera3D, f: Font, p: Vector3, hp: float) -> void:
		p += Vector3(0, 9, 0)
		if cam.is_position_behind(p):
			return
		var d := cam.global_position.distance_to(p)
		if d > 9000.0:
			return
		var s := cam.unproject_position(p)
		if not Rect2(Vector2.ZERO, size).has_point(s):
			return
		var k := clampf(1.3 - d / 3000.0, 0.7, 1.0)
		var w := 9.0 * k
		var tri := PackedVector2Array([s, s + Vector2(-w, -w * 1.6), s + Vector2(w, -w * 1.6)])
		draw_colored_polygon(tri, Color(1.0, 0.15, 0.1, 0.95))
		draw_polyline(PackedVector2Array([tri[0], tri[1], tri[2], tri[0]]), Color(0, 0, 0, 0.85), 1.5)
		if hp < 0.0:
			return
		var bw := 46.0 * k
		var r := Rect2(s + Vector2(-bw * 0.5, -w * 1.6 - 9.0), Vector2(bw, 5.0))
		draw_rect(r.grow(1.0), Color(0, 0, 0, 0.85))
		draw_rect(Rect2(r.position, Vector2(bw * clampf(hp, 0.0, 1.0), 5.0)), Color(0.35, 0.9, 0.4).lerp(Color(0.95, 0.2, 0.15), 1.0 - hp))
		var txt := "%d%%" % roundi(hp * 100.0)
		draw_string_outline(f, r.position + Vector2(bw + 4.0, 6.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, int(13 * k), 4, Color.BLACK)
		draw_string(f, r.position + Vector2(bw + 4.0, 6.0), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, int(13 * k), Color(1, 0.85, 0.8))

	func _flag(cam: Camera3D, f: Font, p: Vector3, txt: String, col: Color, hp: float):
		if cam.is_position_behind(p):
			return null
		var d := cam.global_position.distance_to(p)
		if d > 6000.0:
			return null
		var s := cam.unproject_position(p)
		if not Rect2(Vector2.ZERO, size).has_point(s):
			return null
		var k := clampf(1.3 - d / 3000.0, 0.65, 1.0)
		var w := 26.0 * k
		var h := 20.0 * k
		draw_line(s, s - Vector2(0, h + 10.0 * k), Color(0, 0, 0, 0.8), 2.0)
		var r := Rect2(s - Vector2(0, h + 10.0 * k), Vector2(w, h))
		draw_rect(r, col)
		draw_rect(r, Color(0, 0, 0, 0.8), false, 1.0)
		if txt != "":
			draw_string(f, r.position + Vector2(7 * k, h - 5 * k), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, int(15 * k), Color(1, 1, 1))
		if hp >= 0.0:
			draw_rect(Rect2(r.position + Vector2(0, h + 1), Vector2(w, 3)), Color(0, 0, 0, 0.8))
			draw_rect(Rect2(r.position + Vector2(0, h + 1), Vector2(w * hp, 3)), Color(0.35, 0.9, 0.4).lerp(Color(0.95, 0.25, 0.2), 1.0 - hp))
		return r.grow(4.0)


func focus_selection() -> void:
	if sel.is_empty(): return
	var centre := Vector3.ZERO
	for unit in sel: centre += _pos(unit)
	centre /= sel.size()
	rig.place(centre, rad_to_deg(rig.yaw), clampf(float(sel.size()) * 30.0 + 140.0, 160.0, 900.0))

func issue_action(action: String) -> void:
	match action:
		"runway":
			for unit in sel:
				if unit is AirWing: unit.start_at_airport = not unit.start_at_airport and not sim.airfield.is_empty()
			sim.log_event("Decolagem em pista alternada; sem pista, entrada em voo")
		"all": sel = units().duplicate()
		"move", "attack": command_mode = action
		"focus": focus_selection()
		"take": _take_control()
		"ai": give_back()
		"map":
			_map_big = not _map_big
			_layout_map()
		"hold":
			for unit in sel:
				_chase.erase(unit)
				if unit is Squad:
					unit.player_order = true
					unit.mode = Squad.Mode.HOLD
					for man in unit.alive(): man.set_task(Soldier.Task.OVERWATCH)
				elif unit is Tank:
					unit.ai = false
					unit.goal_override = Vector3.INF
				elif unit is SupportUnit:
					unit.ai = false
					unit.goal = Vector3.INF
		"retreat": order(sim.homes[sim.player_side], true)


func known_contacts() -> Array:
	var contacts := []
	if sim.easy_controls:                # easy controls: every enemy unit is marked, seen or not
		for unit in sim.enemy_units(sim.player_side):
			contacts.append([unit, _pos(unit)])
		return contacts
	for unit in sim.intel[sim.player_side]:
		if not is_instance_valid(unit): continue
		var report: Array = sim.intel[sim.player_side][unit]
		if sim.time - float(report[1]) <= 30.0: contacts.append([unit, report[0]])
	return contacts
