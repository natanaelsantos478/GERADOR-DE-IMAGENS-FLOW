class_name Deployment
extends Node
## Before the battle: the troops each side has at this place (from the strategy game's battle.json, sides[i].squads
## and support.airstrike; for tests from the command line) and the player's deployment of them. The player picks a
## kind of troops, how many, the formation and the mission and clicks it in the list: the group (real men, tanks,
## aircraft) sticks to the mouse and follows it inside the own area until a click on the field sets it down; a click on
## a placed group picks it up again (Z / X turn it, right click takes it back, Esc lets go). The held group has a
## blue outline. The enemy deploys by itself. "Iniciar batalha" ends the deployment (signal `done`);
## the infantry then comes down by parachute on the places chosen (CombatSim.start).

signal done

const KIND_NAMES := {"inf":"Infantaria", "special":"Forças especiais", "recon":"Reconhecimento", "mbt":"Blindados", "heli":"Helicópteros de ataque", "jet":"Caças", "bomber":"Bombardeiros", "mech":"Mecanizada", "engineer":"Engenharia", "logistics":"Logística", "artillery":"Artilharia", "mlrs":"Lançadores de foguetes", "sam":"Antiaérea", "radar":"Radar", "drone_recon":"Drone de reconhecimento", "drone_kamikaze":"Drone de ataque", "transport_heli":"Helicóptero de transporte", "air_transport":"Transporte aéreo"}
const FORMS := [["block", "Bloco"], ["line", "Linha"], ["column", "Coluna"], ["wedge", "Cunha"], ["scatter", "Dispersa"]]
const MISSIONS := [["attack", "Ataque (a IA comanda)"], ["defend", "Defesa (segura a posição)"], ["reserve", "Reserva (aguarda ordem)"], ["recon", "Reconhecimento"]]
const ZONE_W := 1300.0        # half width of a side's deployment area, across the front
const ZONE_D := 550.0         # half depth, along the front

var sim: CombatSim
var pool := [[], []]          # side -> [{name, kind, count, used, models}]
var _placed := [0.0, 0.0]      # weighted load placed by the automatic deployment of each side
var groups: Array = []        # placed groups of the player: {e, made, at, face, form, mission}
var _picked = null           # the group held / last touched
var _drag := false            # the picked group follows the mouse
var _drag_off := Vector3.ZERO
var _press_at := Vector2.ZERO
var _lit = null               # the group drawn with the outline (the one held)
var _cur := -1
var _face := 0.0              # turn of the group from the front direction (rad)
var _zone_mesh: MeshInstance3D
var _ui: CanvasLayer
var _list: ItemList
var _qty: SpinBox
var _form: OptionButton
var _mission: OptionButton
var _last_air := false
var _summary: Label
var _hint: Label


## The troops of both sides at this place: battle.json when the strategy game wrote it, else the command line
## (--forces platoons, --armour tanks, --helis, --jets; defaults for a big test war).
static func build_pool(meta: Dictionary, args: Dictionary, armour: Array) -> Array:
	var out := [[], []]
	var sides: Array = meta.get("battle", {}).get("sides", [])
	var flag := ["EUA", "Rússia"]
	for i in 2:
		if i < sides.size() and not sides[i].get("squads", []).is_empty():
			for sq in sides[i].squads:
				var kind := ""
				kind = String(sq.get("kind", ""))
				if kind == "infantry": kind = "inf"
				if kind == "attackHeli": kind = "heli"
				if kind not in ["inf", "special", "recon", "mbt", "heli", "jet", "bomber"] and not SupportUnit.SPECS.has(kind): kind = ""
				if kind == "":
					continue
				var models: Array = sq.get("models", [])
				if models.is_empty() and sq.get("modelId", "") != "":
					models = [sq.modelId]
				out[i].append({"name": String(sq.get("name", KIND_NAMES.get(kind, kind).capitalize())), "kind": kind,
					"count": maxi(1, int(sq.get("count", 1))), "used": 0, "models": models, "ref":sq.get("ref", ""), "morale":sq.get("morale", 1.0), "ammo":sq.get("ammo", 1.0), "intelligence":sq.get("intelligence", 0.3), "airdrop":bool(sq.get("airdrop", false))})
			var air := int(sides[i].get("support", {}).get("airstrike", 0))
			if air > 0:
				out[i].append({"name": "Caças " + flag[i], "kind": "jet", "count": air, "used": 0, "models": []})
			continue
		var forces := int(args.get("forces", "120"))
		var tanks := int(args.get("armour", "24"))
		var models: Array = armour[i] if armour.size() == 2 and not armour[i].is_empty() else \
			(["mbt_leopard2", "mbt_m1abrams", "mbt_challenger2", "mbt_leclerc"] if i == 0 else ["mbt_t72", "mbt_t90"])
		out[i].append({"name": "Infantaria " + flag[i], "kind": "inf", "count": forces, "used": 0, "models": []})
		out[i].append({"name": "Reconhecimento " + flag[i], "kind": "recon", "count": maxi(2, forces / 10), "used": 0, "models": []})
		out[i].append({"name": "Carros " + flag[i], "kind": "mbt", "count": tanks, "used": 0, "models": models})
		out[i].append({"name": ("AH-64 " if i == 0 else "Ka-52 ") + flag[i], "kind": "heli", "count": int(args.get("helis", "8")), "used": 0, "models": []})
		out[i].append({"name": ("F-16 " if i == 0 else "Su-35 ") + flag[i], "kind": "jet", "count": int(args.get("jets", "8")), "used": 0, "models": []})
	return out


func begin(s: CombatSim, p: Array) -> void:
	sim = s
	pool = p
	sim.commander.visible_ui(false)
	sim.commander.set_process_unhandled_input(false)
	_auto_place(1)
	_build_ui()
	_build_marks()
	_refresh()
	_mark()


func _avail(e: Dictionary) -> int:
	return int(e.count) - int(e.used)


# ---------------------------------------------------------------------------------------------- the area
func _zone_dir(side: int) -> Vector3:
	return sim.front if side == 0 else -sim.front


func inside(side: int, p: Vector3) -> bool:
	var f := _zone_dir(side)
	var r := f.cross(Vector3.UP).normalized()
	var d: Vector3 = p - sim.homes[side]
	return absf(d.dot(r)) <= ZONE_W and absf(d.dot(f)) <= ZONE_D


func _build_marks() -> void:
	# the own area: an outline over the ground
	var im := ImmediateMesh.new()
	var f := _zone_dir(0)
	var r := f.cross(Vector3.UP).normalized()
	var c: Vector3 = sim.homes[0]
	var corners := [c - r * ZONE_W - f * ZONE_D, c + r * ZONE_W - f * ZONE_D, c + r * ZONE_W + f * ZONE_D, c - r * ZONE_W + f * ZONE_D]
	im.surface_begin(Mesh.PRIMITIVE_LINE_STRIP)
	for k in 4:
		var a: Vector3 = corners[k]
		var b: Vector3 = corners[(k + 1) % 4]
		var n := int(a.distance_to(b) / 20.0)
		for j in n:
			var q := a.lerp(b, float(j) / n)
			q.y = sim.terrain.data.get_height(q) + 2.0
			im.surface_set_color(Color(0.3, 0.7, 1.0))
			im.surface_add_vertex(q)
	var q0: Vector3 = corners[0]
	q0.y = sim.terrain.data.get_height(q0) + 2.0
	im.surface_add_vertex(q0)
	im.surface_end()
	_zone_mesh = MeshInstance3D.new()
	_zone_mesh.mesh = im
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.vertex_color_use_as_albedo = true
	m.no_depth_test = true
	_zone_mesh.material_override = m
	sim.add_child(_zone_mesh)


# ---------------------------------------------------------------------------------------------- panel
func _build_ui() -> void:
	_ui = CanvasLayer.new()
	add_child(_ui)
	var panel := PanelContainer.new()
	panel.position = Vector2(12, 12)
	panel.custom_minimum_size = Vector2(380, 0)
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.035, 0.065, 0.1, 0.96)
	sb.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", sb)
	_ui.add_child(panel)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 8)
	panel.add_child(v)
	var title := Label.new()
	title.text = "Mobilização"
	title.add_theme_font_size_override("font_size", 22)
	v.add_child(title)
	var sub := Label.new()
	sub.text = "Tropas disponíveis no local"
	sub.add_theme_color_override("font_color", Color(0.75, 0.8, 0.85))
	v.add_child(sub)
	_list = ItemList.new()
	_list.custom_minimum_size = Vector2(356, 240)
	_list.allow_search = false
	_list.item_selected.connect(_on_pick)
	_list.item_clicked.connect(func(i, _at, button): if button == MOUSE_BUTTON_LEFT: _add_group(i))
	v.add_child(_list)
	_qty = SpinBox.new()
	_qty.min_value = 1
	_qty.max_value = 1
	v.add_child(_row("Quantidade", _qty))
	_form = OptionButton.new()
	for f in FORMS:
		_form.add_item(f[1])
	_form.item_selected.connect(func(_x): _reform())
	v.add_child(_row("Formação", _form))
	_mission = OptionButton.new()
	for m in MISSIONS:
		_mission.add_item(m[1])
	_mission.item_selected.connect(func(_x): _remission())
	v.add_child(_row("Missão", _mission))
	_hint = Label.new()
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.custom_minimum_size = Vector2(356, 0)
	_hint.add_theme_font_size_override("font_size", 13)
	_hint.add_theme_color_override("font_color", Color(0.8, 0.85, 0.9))
	_hint.text = "Clique numa tropa da lista: ela fica presa ao mouse. Clique no campo, dentro da área azul, para colocá-la. Clique num grupo colocado para pegá-lo de novo · Z / X: girar · botão direito: retirar · Esc: soltar · WASD, roda e botão do meio: câmera"
	v.add_child(_hint)
	var b1 := Button.new()
	b1.text = "Posicionar o resto automaticamente"
	b1.pressed.connect(func(): _auto_place(0); _refresh())
	v.add_child(b1)
	var b2 := Button.new()
	b2.text = "Retirar tudo"
	b2.pressed.connect(_clear)
	v.add_child(b2)
	_summary = Label.new()
	_summary.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_summary.custom_minimum_size = Vector2(356, 0)
	v.add_child(_summary)
	var go := Button.new()
	go.text = "INICIAR BATALHA"
	go.custom_minimum_size = Vector2(0, 44)
	go.add_theme_font_size_override("font_size", 18)
	go.pressed.connect(_finish)
	v.add_child(go)


func _row(label: String, c: Control) -> HBoxContainer:
	var h := HBoxContainer.new()
	var l := Label.new()
	l.text = label
	l.custom_minimum_size = Vector2(110, 0)
	h.add_child(l)
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	h.add_child(c)
	return h


func _refresh() -> void:
	var keep := _cur
	_list.clear()
	for e in pool[0]:
		_list.add_item("%s — %s   %d / %d" % [e.name, KIND_NAMES[e.kind], _avail(e), e.count])
	if keep >= 0 and keep < pool[0].size():
		_list.select(keep)
		_on_pick(keep)
	var total := 0
	var placed := 0
	for entry in pool[0]:
		total += int(entry.count)
		placed += int(entry.used)
	_summary.text = "%d de %d grupos e veículos posicionados. Os demais permanecem em reserva." % [placed, total]



func _on_pick(i: int) -> void:
	_cur = i
	var e: Dictionary = pool[0][i]
	# aircraft wait for the player's orders unless he hands them to the AI; ground troops attack by default
	var air: bool = e.kind in ["heli", "jet", "bomber", "transport_heli", "air_transport", "drone_recon", "drone_kamikaze"]
	if air != _last_air:
		_last_air = air
		_mission.select(2 if air else 0)
	var a := _avail(e)
	_qty.max_value = maxi(1, a)
	if _qty.value > a or _qty.value < 1:
		_qty.value = mini(a, 12 if e.kind in ["inf", "recon"] else 4)
	_qty.editable = a > 0


# ---------------------------------------------------------------------------------------------- placing
## A click in the list: the group goes on the field at once, where the camera looks (or in the middle of the area),
## a little apart from the groups already there; the player then drags it where he wants it.
func _add_group(i: int) -> void:
	_on_pick(i)
	var e: Dictionary = pool[0][i]
	if _avail(e) <= 0:
		return
	var at: Vector3 = sim.rig.position
	if not inside(0, at):
		at = sim.homes[0]
	var face := sim.front
	var form: String = FORMS[_form.selected][0]
	var n := mini(int(_qty.value), _avail(e))
	# a free spot: step sideways until the group fits in the area and keeps clear of the others
	var r := face.cross(Vector3.UP).normalized()
	var tries := [0.0, 1.0, -1.0, 2.0, -2.0, 3.0, -3.0, 4.0, -4.0]
	for t in tries:
		var q: Vector3 = at + r * t * 260.0
		var ok := _fits(e, n, q, face, form)
		for g in groups:
			ok = ok and (g.at as Vector3).distance_to(q) > 200.0
		if ok:
			at = q
			break
	at.y = sim.terrain.data.get_height(at)
	var mission: String = MISSIONS[_mission.selected][0]
	if e.kind == "recon":
		mission = "recon"
	var made := sim.spawn_group(0, e, n, at, face, form, mission)
	_picked = {"e": e, "made": made, "at": at, "face": face, "form": form, "mission": mission}
	groups.append(_picked)
	# it sticks to the mouse until a click on the field sets it down
	_drag = true
	_drag_off = Vector3.ZERO
	_press_at = get_viewport().get_mouse_position()
	_refresh()
	_mark()


func _slots_for(e: Dictionary, n: int, at: Vector3, face: Vector3, form: String) -> Array:
	if e.kind in ["jet", "bomber"]:
		return [at]
	return sim.formation_slots(n, at, face, form, CombatSim.SPACING.get(e.kind, 40.0))


func _fits(e: Dictionary, n: int, at: Vector3, face: Vector3, form: String) -> bool:
	for q in _slots_for(e, n, at, face, form):
		if not inside(0, q):
			return false
	return true


func _count(g: Dictionary) -> int:
	return (g.made[0] as AirWing).count if g.e.kind in ["jet", "bomber"] else g.made.size()


## The group to a new place / turn / formation, if it stays inside the area.
func _move(g: Dictionary, at: Vector3, face: Vector3, form: String) -> bool:
	if not _fits(g.e, _count(g), at, face, form):
		return false
	at.y = sim.terrain.data.get_height(at)
	g.at = at
	g.face = face
	g.form = form
	sim.place_group(g.made, _slots_for(g.e, _count(g), at, face, form), face)
	_mark()
	return true


func _reform() -> void:
	if _picked != null:
		_move(_picked, _picked.at, _picked.face, FORMS[_form.selected][0])


func _remission() -> void:
	if _picked == null:
		return
	_picked.mission = MISSIONS[_mission.selected][0]
	sim.set_group_mission(_picked.made, _picked.mission)


## Only the group being chosen (held on the mouse) has the blue outline on its models; set down, it has none.
func _mark() -> void:
	var want = _picked if _drag and _picked != null and groups.has(_picked) else null
	if _lit != null and _lit != want and groups.has(_lit):
		_paint(_lit, null)
	_lit = want
	if want != null:
		_paint(want, sim.side_outline(0))


func _paint(g: Dictionary, mat: Material) -> void:
	for n in CombatSim.group_nodes(g.made):
		CombatSim.set_outline(n, mat)


## The held group stays where it is now.
func _drop() -> void:
	_drag = false
	_mark()


func _unit_pos(u) -> Vector3:
	if u is Squad:
		return u.centre()
	if u is AirWing:
		return u.home
	return u.global_position


## The placed group under a ground point (one of its units within 35 m), or null.
func _group_at(p: Vector3):
	var best = null
	var bd := 35.0
	for g in groups:
		for u in g.made:
			var d := _unit_pos(u).distance_to(p)
			if d < bd:
				bd = d
				best = g
	return best


func _unhandled_input(e: InputEvent) -> void:
	if _ui == null:
		return
	if e is InputEventMouseMotion and _drag and _picked != null:
		var hit = sim._ground_under_mouse(get_viewport().get_mouse_position())
		if hit != null:
			_move(_picked, hit + _drag_off, _picked.face, _picked.form)
	elif e is InputEventKey and e.pressed and (e.keycode == KEY_Z or e.keycode == KEY_X) and _picked != null:
		var face: Vector3 = Basis(Vector3.UP, deg_to_rad(15.0) * (1.0 if e.keycode == KEY_Z else -1.0)) * _picked.face
		_move(_picked, _picked.at, face, _picked.form)
	elif e is InputEventKey and e.pressed and e.keycode == KEY_ESCAPE and _drag:
		_drop()
	elif e is InputEventMouseButton and e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			if _drag:
				# held: this click sets it down here
				_drop()
				get_viewport().set_input_as_handled()
				return
			var hit = sim._ground_under_mouse(get_viewport().get_mouse_position())
			if hit == null:
				return
			var g = _group_at(hit)
			if g != null:
				# picked up: it follows the mouse until the next click
				_picked = g
				_drag = true
				_drag_off = (g.at as Vector3) - hit
				_drag_off.y = 0
				_press_at = e.position
				_form.select(FORMS.map(func(f): return f[0]).find(g.form))
				_mission.select(MISSIONS.map(func(m): return m[0]).find(g.mission))
				_mark()
		elif _drag and e.position.distance_to(_press_at) > 8.0:
			# dragged with the button down: set down where it is let go
			_drop()
	elif e is InputEventMouseButton and e.pressed and e.button_index == MOUSE_BUTTON_RIGHT:
		if _drag and _picked != null:
			_drag = false
			_remove(_picked)
		else:
			_take_back()


## Right click: the placed group under the click goes back to the pool.
func _take_back() -> void:
	var hit = sim._ground_under_mouse(get_viewport().get_mouse_position())
	if hit == null:
		return
	var g = _group_at(hit)
	if g == null:
		return
	_remove(g)


func _remove(g: Dictionary) -> void:
	sim.remove_group(g.e, g.made)
	groups.erase(g)
	if _picked == g:
		_picked = null
	_refresh()
	_mark()


func _clear() -> void:
	for g in groups:
		sim.remove_group(g.e, g.made)
	groups.clear()
	_picked = null
	_refresh()
	_mark()


## Everything still in the pool of a side onto its area: reconnaissance ahead, infantry in lines of up to 24 platoons,
## armour behind, aircraft at the back. The enemy always deploys this way.
func _auto_place(side: int) -> void:
	var f := _zone_dir(side)
	var r := f.cross(Vector3.UP).normalized()
	var c: Vector3 = sim.homes[side]
	var row := 0
	for kind in ["recon", "special", "inf", "mech", "mbt", "artillery", "mlrs", "sam", "radar", "engineer", "logistics", "drone_recon", "drone_kamikaze", "heli", "transport_heli", "jet", "bomber", "air_transport"]:
		for e in pool[side]:
			if e.kind != kind:
				continue
			while _avail(e) > 0:
				var n := mini(_avail(e), 24 if kind in ["inf", "recon"] else (20 if kind == "mbt" else _avail(e)))
				if kind not in ["heli", "jet", "bomber"] and e.has("ref"):
					# only what the machine can run goes out now; the rest stays in the pool as the reserve
					n = mini(n, int((sim.budget - _placed[side]) / CombatSim.unit_cost(kind)))
					if n <= 0:
						break
					_placed[side] += CombatSim.unit_cost(kind) * n
				var at: Vector3
				var form := "line"
				var mission := "attack"
				match kind:
					"recon":
						at = c + f * ZONE_D * 0.8
						form = "scatter"
						mission = "recon"
					"inf", "special":
						at = c + f * (ZONE_D * 0.55 - row * 70.0)
						row += 1
					"mbt":
						at = c - f * (ZONE_D * 0.1 + row * 40.0)
						row += 1
					"heli":
						at = c - f * ZONE_D * 0.8 - r * 200.0
						form = "block"
						mission = "attack" if side != 0 else "reserve"     # the player's aircraft wait for his orders
					"jet", "bomber":
						at = c - f * ZONE_D * 0.9 + r * 200.0
						mission = "attack" if side != 0 else "reserve"
					_:
						at = c - f * minf(ZONE_D * 0.75, row * 45.0) + r * float((row % 5) - 2) * 110.0
						row += 1
						form = "block"
						mission = "attack" if side != 0 else "reserve"
				at.y = sim.terrain.data.get_height(at)
				var made := sim.spawn_group(side, e, n, at, f, form, mission)
				if side == 0:
					groups.append({"e": e, "made": made, "at": at, "face": f, "form": form, "mission": mission})


	if side == 0 and is_instance_valid(_list): _refresh()


func _finish() -> void:
	if groups.is_empty():
		_hint.text = "Posicione pelo menos um grupo antes de iniciar."
		return
	_drag = false
	_picked = null
	_mark()
	_ui.queue_free()
	_ui = null
	_zone_mesh.queue_free()
	sim.commander.visible_ui(true)
	sim.commander.set_process_unhandled_input(true)
	sim.commander.sel = []
	done.emit()
