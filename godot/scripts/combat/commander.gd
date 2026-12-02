class_name Commander
extends Node3D
## The player's side of the battle:
##  - command view: click selects a squad or tank (Ctrl adds), 1-9 pick a unit, Ctrl+A all; right button moves the
##    selection (hold to see the arrow, Shift = walk); G gives squads back to the AI;
##  - arrows on the ground show where every unit of the player is going (selected ones in green);
##  - map (M): small in the corner or large; left click on it moves the camera, right click orders the selection;
##  - direct control (T): third person behind a tank (W/S drive, A/D turn, mouse aims, click fires) or a soldier
##    (WASD walks, mouse looks, click shoots at the man under the cross); T or Esc returns;
##  - cinematic camera (C): turns around the action and cuts between shots by itself; C or Esc returns.

enum Mode { COMMAND, DIRECT, CINEMA }

var sim: CombatSim
var rig: CameraRig
var mode := Mode.COMMAND
var sel: Array = []                 # selected units: Squad or Tank
var _rings: Array[Decal] = []
var _arrows: MeshInstance3D
var _imesh: ImmediateMesh
var _rmb := false
var _map: MapView
var _map_big := false
var _layer: CanvasLayer
var _cross: Label
var _bar: UnitBar                   # unit cards along the bottom, with the order buttons
var _banners: Banners               # flags over the units in the 3D view
var _banner_hits: Array = []        # [Rect2, unit] of the flags drawn this frame (click to select)
var walk := false                   # orders are given walking instead of running
# direct control
var _tank: Tank
var _man: Soldier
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
	_bar = UnitBar.new()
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
	_layout_map()
	var own := units()
	if not own.is_empty():
		sel = [own[0]]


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
	return out


func _pos(u) -> Vector3:
	return u.centre() if u is Squad else u.global_position


func _name(u) -> String:
	return u.name if u is Squad else "%s (tanque)" % u.label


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
	if not (e is InputEventMouseButton):
		return
	if e.button_index == MOUSE_BUTTON_RIGHT:
		_rmb = e.pressed
		if not e.pressed:
			var hit = sim._ground_under_mouse(e.position)
			if hit != null:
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


## Move the selection to p, in a line across the way (35 m between units).
func order(p: Vector3, run := true) -> void:
	sel = sel.filter(func(u): return (u is Squad and not u.alive().is_empty()) or (u is Tank and u.alive()))
	if sel.is_empty():
		return
	var c := Vector3.ZERO
	for u in sel:
		c += _pos(u)
	c /= sel.size()
	var dir := p - c
	dir.y = 0
	dir = dir.normalized() if dir.length() > 1.0 else Vector3.FORWARD
	var right := dir.cross(Vector3.UP).normalized()
	for i in sel.size():
		var q := p + right * ((i - (sel.size() - 1) * 0.5) * 35.0)
		q.y = sim.terrain.data.get_height(q)
		if sel[i] is Squad:
			sel[i].order_move(q, run)
		else:
			sel[i].order_move(q)


# ---------------------------------------------------------------------------------------- direct control
func _take_control() -> void:
	if sel.is_empty():
		return
	var u = sel[0]
	if u is Tank:
		_tank = u
		_tank.driver = true
		_yaw = _tank.rotation.y
	else:
		var a: Array = u.alive()
		if a.is_empty():
			return
		_man = a[0]
		_yaw = _man.rotation.y
	_set_mode(Mode.DIRECT)


func _release_control() -> void:
	if _tank:
		_tank.driver = false
		_tank.drive_input = Vector2.ZERO
	_tank = null
	_man = null
	_set_mode(Mode.COMMAND)


func _direct_input(e: InputEvent) -> void:
	if e is InputEventKey and e.pressed and (e.keycode == KEY_T or e.keycode == KEY_ESCAPE):
		_release_control()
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
	if not _man.alive() or _man._cool > 0.0 or _man.mag <= 0:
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
	else:
		sim.fx._flash(_man.eye() + d)
		_man._cool = 0.4


func _direct(dt: float) -> void:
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
	_banners.visible = m == Mode.COMMAND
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
	elif mode == Mode.CINEMA:
		_cinema(dt)
	_draw_rings()
	_draw_arrows()
	_map.queue_redraw()
	_bar.queue_redraw()
	_banners.queue_redraw()


func _draw_rings() -> void:
	sel = sel.filter(func(u): return is_instance_valid(u) and ((u is Squad and not u.alive().is_empty()) or (u is Tank and u.alive())))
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
		if u is Squad and u.mode == Squad.Mode.PLAYER:
			to = u.objective
		elif u is Tank and u.goal_override != Vector3.INF:
			to = u.goal_override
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
	_bar.size = Vector2(bw, UnitBar.H)
	_bar.position = Vector2(16.0, vp.y - UnitBar.H - 16.0)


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
	return clampf(u.hp / 160.0, 0.0, 1.0)


func _ok(u) -> bool:
	return is_instance_valid(u) and ((u is Squad and not u.alive().is_empty()) or (u is Tank and u.alive()))


func give_back() -> void:
	for u in sel:
		if u is Squad:
			u.release()
		elif u is Tank:
			u.ai = true
			u.goal_override = Vector3.INF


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
		# enemies seen: within 700 m of one of the player's men or tanks
		var eyes := []
		for u in own:
			eyes.append(commander._pos(u))
		for s in sim.squads:
			if s.side == sim.player_side or s.alive().is_empty():
				continue
			var c := s.centre()
			for e in eyes:
				if e.distance_to(c) < 700.0:
					draw_circle(_to_map(c), 4.0, Color(1.0, 0.25, 0.2))
					break
		for t in sim.tanks:
			if t.side == sim.player_side or not t.alive():
				continue
			for e in eyes:
				if e.distance_to(t.global_position) < 900.0:
					var p := _to_map(t.global_position)
					draw_rect(Rect2(p - Vector2(4, 4), Vector2(8, 8)), Color(1.0, 0.25, 0.2))
					break
		var cp := _to_map(commander.rig.position)
		draw_arc(cp, 6.0, 0, TAU, 16, Color(1, 1, 1), 1.5)
		draw_rect(Rect2(Vector2.ZERO, size), Color(1, 1, 1, 0.5), false, 1.0)


## Unit cards along the bottom of the screen (as in Total War): one card per unit with its number key, kind,
## strength (men standing or hull) and morale; click selects (Ctrl adds), double click goes to the unit.
## Above the cards, the order buttons.
class UnitBar:
	extends Control

	const H := 150.0
	const CARD := Vector2(118, 104)
	const BTN_H := 30.0
	var commander: Commander
	var _cards: Array = []      # [Rect2, unit]
	var _buttons: Array = []    # [Rect2, id, label, on]

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_STOP

	func _has_point(p: Vector2) -> bool:
		for c in _cards:
			if (c[0] as Rect2).has_point(p):
				return true
		for b in _buttons:
			if (b[0] as Rect2).has_point(p):
				return true
		return false

	func _gui_input(e: InputEvent) -> void:
		if not (e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_LEFT):
			return
		for b in _buttons:
			if (b[0] as Rect2).has_point(e.position):
				_press(b[1])
				accept_event()
				return
		for c in _cards:
			if (c[0] as Rect2).has_point(e.position):
				commander._pick(c[1], e.ctrl_pressed)
				if e.double_click:
					commander.rig.position = commander._pos(c[1])
				accept_event()
				return

	func _press(id: String) -> void:
		match id:
			"all":
				commander.sel = commander.units().duplicate()
			"run":
				commander.walk = false
			"walk":
				commander.walk = true
			"ai":
				commander.give_back()
			"take":
				commander._take_control()
			"cine":
				commander._set_mode(Commander.Mode.CINEMA)
			"map":
				commander._map_big = not commander._map_big
				commander._layout_map()

	func _draw() -> void:
		var f := ThemeDB.fallback_font
		var own := commander.units()
		_cards.clear()
		_buttons.clear()
		# order buttons
		var defs := [["all", "Todas (Ctrl+A)", false], ["run", "Correr", not commander.walk], ["walk", "Andar (Shift)", commander.walk],
			["ai", "Devolver à IA (G)", false], ["take", "Controlar (T)", false], ["cine", "Câmera cinema (C)", false],
			["map", "Mapa (M)", commander._map_big]]
		var x := 0.0
		for d in defs:
			var w := f.get_string_size(d[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 15).x + 22.0
			var r := Rect2(x, 0, w, BTN_H)
			draw_rect(r, Color(0.16, 0.42, 0.22, 0.92) if d[2] else Color(0.08, 0.09, 0.1, 0.82))
			draw_rect(r, Color(1, 1, 1, 0.35), false, 1.0)
			draw_string(f, Vector2(x + 11, 21), d[1], HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color(1, 1, 1))
			_buttons.append([r, d[0]])
			x += w + 6.0
		# hint for the right button
		var hint := "Botão direito no chão ou no mapa: mover a seleção" if not commander.sel.is_empty() else "Clique num cartão ou numa bandeira para selecionar"
		draw_string(f, Vector2(x + 8, 21), hint, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(1, 1, 1, 0.85))
		# cards
		var y := BTN_H + 10.0
		x = 0.0
		for i in own.size():
			if x + CARD.x > size.x:
				break
			var u = own[i]
			var r := Rect2(x, y, CARD.x, CARD.y)
			_cards.append([r, u])
			_card(f, r, u, i, commander.sel.has(u))
			x += CARD.x + 6.0

	func _card(f: Font, r: Rect2, u, i: int, on: bool) -> void:
		draw_rect(r, Color(0.13, 0.2, 0.14, 0.92) if on else Color(0.07, 0.08, 0.09, 0.85))
		draw_rect(r, Color(0.4, 1.0, 0.5) if on else Color(1, 1, 1, 0.3), false, 2.0 if on else 1.0)
		var o := r.position
		# number key and kind
		if i < 9:
			draw_string(f, o + Vector2(7, 18), str(i + 1), HORIZONTAL_ALIGNMENT_LEFT, -1, 16, Color(1, 0.9, 0.4))
		var hp := commander.health(u)
		if u is Squad:
			# one dot per man: standing in white, fallen in dark red
			var men: Array = u.members
			var cols := 8
			for k in men.size():
				var c := Vector2(30 + (k % cols) * 10, 12 + (k / cols) * 10)
				var up: bool = is_instance_valid(men[k]) and men[k].alive()
				draw_circle(o + c, 3.5, Color(0.92, 0.95, 0.9) if up else Color(0.45, 0.12, 0.1))
			var nm: String = u.name
			draw_string(f, o + Vector2(7, 60), nm, HORIZONTAL_ALIGNMENT_LEFT, CARD.x - 12, 13, Color(1, 1, 1))
			draw_string(f, o + Vector2(7, 76), Squad.MODE_NAMES[u.mode], HORIZONTAL_ALIGNMENT_LEFT, CARD.x - 12, 12, Color(0.75, 0.85, 1.0))
			_bar(o + Vector2(7, 84), CARD.x - 14, hp, Color(0.35, 0.9, 0.4).lerp(Color(0.95, 0.25, 0.2), 1.0 - hp))
			_bar(o + Vector2(7, 93), CARD.x - 14, u.average("morale"), Color(0.35, 0.6, 1.0))
		else:
			# tank seen from above: hull, turret and gun
			var c := o + Vector2(CARD.x * 0.5 + 8, 26)
			var col := Color(0.8, 0.85, 0.75)
			draw_rect(Rect2(c - Vector2(24, 11), Vector2(48, 22)), col)
			draw_rect(Rect2(c - Vector2(24, 11), Vector2(48, 4)), col.darkened(0.4))
			draw_rect(Rect2(c + Vector2(-24, 7), Vector2(48, 4)), col.darkened(0.4))
			draw_circle(c, 8.0, col.darkened(0.2))
			draw_line(c, c + Vector2(30, 0), col.darkened(0.2), 3.0)
			draw_string(f, o + Vector2(7, 60), u.label, HORIZONTAL_ALIGNMENT_LEFT, CARD.x - 12, 13, Color(1, 1, 1))
			var st := "ordem do jogador" if u.goal_override != Vector3.INF else ("IA" if u.ai else "aguarda ordem")
			draw_string(f, o + Vector2(7, 76), st, HORIZONTAL_ALIGNMENT_LEFT, CARD.x - 12, 12, Color(0.75, 0.85, 1.0))
			_bar(o + Vector2(7, 84), CARD.x - 14, hp, Color(0.35, 0.9, 0.4).lerp(Color(0.95, 0.25, 0.2), 1.0 - hp))

	func _bar(p: Vector2, w: float, v: float, col: Color) -> void:
		draw_rect(Rect2(p, Vector2(w, 6)), Color(0, 0, 0, 0.7))
		draw_rect(Rect2(p, Vector2(w * clampf(v, 0.0, 1.0), 6)), col)


## Flags over the units in the 3D view: the player's with their number (green when selected) and a strength bar,
## enemies the player's men can see in red. Clicking a flag selects the unit (handled by the commander).
class Banners:
	extends Control

	var commander: Commander

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		commander._banner_hits.clear()
		var cam := commander.rig.cam
		var f := ThemeDB.fallback_font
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
		var sim := commander.sim
		for s in sim.squads:
			if s.side == sim.player_side or s.alive().is_empty():
				continue
			var c: Vector3 = s.centre()
			for e in eyes:
				if e.distance_to(c) < 700.0:
					_flag(cam, f, c + Vector3(0, 9.0, 0), "", Color(0.9, 0.2, 0.15), -1.0)
					break
		for t in sim.tanks:
			if t.side == sim.player_side or not t.alive():
				continue
			for e in eyes:
				if e.distance_to(t.global_position) < 900.0:
					_flag(cam, f, t.global_position + Vector3(0, 6.0, 0), "", Color(0.9, 0.2, 0.15), -1.0)
					break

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
