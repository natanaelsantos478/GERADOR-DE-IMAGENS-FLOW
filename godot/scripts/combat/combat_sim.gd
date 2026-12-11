class_name CombatSim
extends Node3D
## Small infantry fight for the close battle: two squads (player = NATO, enemy = Russia) advancing on each other,
## line of sight over the real relief, rifle bursts, mortar rounds, casualties, mouse orders and a HUD.
## Stand-in until the strategy game's tactical simulation drives the units (docs/BATALHA_GODOT.md, D2).

const PER_SQUAD := 8
const MORTAR_COOLDOWN := 30.0
const MORTAR_ROUNDS := 6
const MORTAR_RADIUS := 12.0

var terrain: Terrain3D
var fx: CombatFx
var rig: CameraRig
var squads: Array[Squad] = []
## Load limit per side: what the machine can run at once. What does not fit waits in the pool (the reserve) and comes in
## from the rear as the units on the field are lost, so a huge force never has to be on the field all at once.
var budget := 700
var pools: Array = [[], []]               # Deployment pools; entries of the campaign have a "ref"
var _reinf_t := 0.0
const KIND_COST := {"inf": 8.0, "special": 8.0, "recon": 4.0, "mbt": 6.0, "heli": 6.0, "jet": 6.0, "bomber": 6.0}
const RESERVE_KINDS := ["recon", "special", "inf", "mech", "mbt", "artillery", "mlrs", "sam", "radar", "engineer", "logistics"]
var support_units: Array[SupportUnit] = []
var native_groups: Array = []
var crater_count := 0
var destroyed_buildings := 0
var selected: Squad
var time := 0.0                    # simulation seconds (used by the AI for memory and timers)
var mortars := [MORTAR_ROUNDS, MORTAR_ROUNDS]
var _next_mortar := [8.0, 8.0]
var _hud_t := 0.0
var _hud: Label
var native_campaign := false
var airdrop := false
var easy_controls := true              # settings: every enemy marked, flight assist, missiles pick a target
var struck := {}                      # enemy unit -> sim time its health stays shown (hit by what the player fired)
const STRUCK_SECONDS := 10.0
var started := false
var commander: Commander             # the player's controls (selection, orders, map, direct control, cameras)
var many := false                    # several squads and tanks per side, armies far apart
var player_side := 0
var buildings: BuildingField         # houses that collapse under strong blasts
var sites = null                     # SiteField: the campaign's structures in the area (plants, ports, factories)
var fire = null                      # FireField: blasts among trees start fires that spread
var flight_assist := false           # jets pull up by themselves just before hitting the ground (setting)
# marks this battle leaves on the place (back to the campaign; the next battle there starts with them)
var scar_craters := []               # [x, z, radius, depth]
var scar_ruins := []                 # [x, z, radius] of houses brought down
var loading_scars := false           # true while re-applying earlier marks (they are not recorded again)
var cover := CoverMap.new()
var tanks: Array[Tank] = []
var air: Array[Aircraft] = []
var events: Array[String] = []
var _next_heli := [25.0, 40.0]
var _next_jet := [50.0, 70.0]
# turn that puts each model's nose on +Z
# tank models per side, one entry per vehicle, as the squads on the strategy map have them (battle.gd fills it)
var armour: Array = []
var yaw_fix := {"attack_heli": 0.0, "fighter_f16": 0.0, "fighter_su35": 0.0}
var air_rate := 1.0                  # sorties per side: 1 = one helicopter every 75 s and one jet every 60 s
var war := false                     # big war (many platoons): both sides attack, men think less often
var think_scale := 1.0
const GRID_CELL := 64.0
var _grid := [{}, {}]                # side -> cell -> living men (rebuilt a few times a second)
var _grid_t := -1.0
var prof := {"squads": 0.0, "tanks": 0.0, "crowd": 0.0}   # ms of the last frame (big-war log)
# what each side knows of the enemy's platoons and tank platoons: unit -> [position, time, error m]. Fed by its
# platoons' sight, its reconnaissance platoons, its aircraft overhead and its intelligence level (0 none .. 1 very good)
var intel := [{}, {}]
var intel_level := [0.3, 0.3]
const INTEL_KEEP := 90.0
var tank_platoons: Array = []
var _intel_t := 0.0
var _air_spot_t := 0.0
var _cool_mortar := MORTAR_COOLDOWN
# deployment (Deployment): the armies are placed by hand before the battle, each group with its mission
var deployed := false
var homes := [Vector3.ZERO, Vector3.ZERO]  # each side's start point
var front := Vector3.FORWARD               # from side 0 towards side 1
var helis: Array[Aircraft] = []           # unit helicopters (based on the field)
var wings: Array = []                     # AirWing: fighter flights based off the field
var airfield := {}                        # AirportField.take_off(): the player's fighters start on this runway
var crowd: CrowdView


func setup(t: Terrain3D, camera_rig: CameraRig, start: Vector3, toward: Vector3, world := {}, trees: TreeField = null, forces := 1, deploy := false) -> void:
	many = forces > 1 or deploy
	cover.build(world, trees, start.lerp(toward, 0.5), maxf(450.0, start.distance_to(toward) * 0.5 + 350.0) if many else 450.0)
	print("COVER trees ", cover.trees, " houses ", cover._houses.size())
	terrain = t
	rig = camera_rig
	fx = CombatFx.new()
	add_child(fx)
	fx.camera = rig.cam
	var dir := (toward - start)
	dir.y = 0
	dir = dir.normalized()
	var enemy_pos := toward if many else start + dir * 220.0
	enemy_pos.y = terrain.data.get_height(enemy_pos)
	var right := dir.cross(Vector3.UP).normalized()
	homes = [start, enemy_pos]
	front = dir
	if deploy:
		# nothing on the field yet: Deployment places both armies, then finish_deploy()
		deployed = true
		crowd = CrowdView.new()
		add_child(crowd)
		crowd.setup(self)
		_build_hud()
		commander = Commander.new()
		add_child(commander)
		commander.setup(self)
		return
	if many:
		# a front of up to 24 platoons side by side, 45 m apart, the rest in ranks 55 m behind
		war = forces > 12
		think_scale = 1.8 if war else 1.0
		var cols := mini(forces, 24)
		for i in forces:
			var off := (i % cols - (cols - 1) * 0.5) * 45.0
			var back := (i / cols) * 55.0
			squads.append(_spawn(0, "%dº Pelotão EUA" % (i + 1), "res://assets/soldiers/nsoldier.glb", start + right * off - dir * back, dir))
		for i in forces:
			var off := (i % cols - (cols - 1) * 0.5) * 45.0
			var back := (i / cols) * 55.0
			squads.append(_spawn(1, "Pelotão russo %d" % (i + 1), "res://assets/soldiers/nsoldier_ru.glb", enemy_pos - right * off + dir * back, -dir))
	else:
		squads.append(_spawn(0, "1º Pelotão OTAN", "res://assets/soldiers/nsoldier.glb", start - dir * 10.0, dir))
		squads.append(_spawn(1, "Pelotão russo", "res://assets/soldiers/nsoldier_ru.glb", enemy_pos, -dir))
	if many:
		# one platoon in ten is reconnaissance (at least one a side), and a battery of mortars for the army
		var every := maxi(2, mini(10, forces))
		for k in squads.size():
			if (k % forces) % every == every / 2:
				squads[k].recon = true
				squads[k].name = ("Reconhecimento EUA %d" if squads[k].side == 0 else "Reconhecimento russo %d") % (k % forces + 1)
		mortars = [MORTAR_ROUNDS * maxi(1, forces / 3), MORTAR_ROUNDS * maxi(1, forces / 3)]
		_cool_mortar = MORTAR_COOLDOWN / maxf(1.0, forces / 8.0)
	if war:
		Engine.max_physics_steps_per_frame = 3      # a slow frame must not pile up simulation steps
		Engine.physics_ticks_per_second = 30         # half the simulation steps: thousands of men need no more
		crowd = CrowdView.new()
		add_child(crowd)
		crowd.setup(self)
	selected = squads[0]
	for i in 2:
		var models: Array = armour[i] if armour.size() == 2 and not armour[i].is_empty() else ["", ""].slice(0, 2 if many else 1)
		for k in models.size():
			var tk := Tank.new()
			add_child(tk)
			tk.setup(i, self, models[k])
			var f: Vector3 = dir if i == 0 else -dir
			var side_off := (30.0 if k == 0 else -30.0) if many else 24.0
			var back := 35.0 if many else 10.0
			if models.size() > 2:
				# armour in rows of up to 20, 40 m apart, behind the infantry
				var tc := mini(models.size(), 20)
				side_off = (k % tc - (tc - 1) * 0.5) * 40.0
				back = (35.0 if models.size() <= 20 else 0.0) + (k / tc) * 35.0 + (((forces - 1) / 24) * 55.0 + 40.0 if war else 0.0)
			var at: Vector3 = (start if i == 0 else enemy_pos) + f.cross(Vector3.UP) * side_off - f * back
			at.y = terrain.data.get_height(at)
			tk.global_position = at
			tk.rotation.y = atan2(f.x, f.z)
			tk.ai = war or not (many and i == player_side)     # the player's tanks wait for orders (in a big war both attack)
			tanks.append(tk)
		# tanks fight in platoons of up to four; a tank goes on its own when ordered alone, driven, lost or the last
		var mine := tanks.filter(func(v): return v.side == i)
		for k in range(0, mine.size(), 4):
			var tp := TankPlatoon.new()
			tp.side = i
			tp.sim = self
			tp.name = ("%dº Pelotão de carros" if i == 0 else "Pelotão de carros russo %d") % (k / 4 + 1)
			for v in mine.slice(k, k + 4):
				tp.tanks.append(v)
				v.platoon = tp
			tank_platoons.append(tp)
	_build_hud()
	commander = Commander.new()
	add_child(commander)
	commander.setup(self)


## Unit positions of a group: n units around `at`, facing `facing`, `spacing` metres apart.
## line: side by side; column: one behind the other; wedge: a V pointing forward; block: rows and files; scatter.
func formation_slots(n: int, at: Vector3, facing: Vector3, form: String, spacing: float) -> Array:
	facing.y = 0
	facing = facing.normalized()
	var right := facing.cross(Vector3.UP).normalized()
	var out := []
	var cols := ceili(sqrt(float(n)))
	var rng := RandomNumberGenerator.new()
	rng.seed = hash(at)
	for i in n:
		var x := 0.0
		var z := 0.0
		match form:
			"line":
				x = (i - (n - 1) * 0.5) * spacing
			"column":
				z = -(i - (n - 1) * 0.5) * spacing
			"wedge":
				var row := (i + 1) / 2
				x = (-1.0 if i % 2 == 1 else 1.0) * row * spacing * 0.8
				z = -row * spacing * 0.7
			"block":
				x = (i % cols - (cols - 1) * 0.5) * spacing
				z = -(i / cols) * spacing * 0.8
			_:
				x = rng.randf_range(-1.0, 1.0) * spacing * sqrt(float(n)) * 0.7
				z = rng.randf_range(-1.0, 1.0) * spacing * sqrt(float(n)) * 0.5
		var p := at + right * x + facing * z
		p.y = terrain.data.get_height(p)
		out.append(p)
	return out


const SPACING := {"inf": 45.0, "special": 45.0, "recon": 60.0, "mbt": 35.0, "heli": 40.0, "jet": 0.0, "bomber": 0.0}


## Puts n units of a pool entry on the field (Deployment). mission: attack, defend, reserve, recon.
## Returns what it made (squads, tanks, helicopters or one AirWing) so the group can be taken back.
func spawn_group(side: int, entry: Dictionary, n: int, at: Vector3, facing: Vector3, form: String, mission: String) -> Array:
	var made := []
	var kind: String = entry.kind
	var slots := formation_slots(n, at, facing, form, SPACING.get(kind, 40.0))
	var first: int = entry.used
	match kind:
		"inf", "special", "recon":
			var model := "res://assets/soldiers/nsoldier.glb" if side == 0 else "res://assets/soldiers/nsoldier_ru.glb"
			for i in n:
				var sq := _spawn(side, "%s %d" % [entry.name, first + i + 1], model, slots[i], facing)
				sq.mission = mission
				sq.intelligence = float(entry.get("intelligence", 0.3))
				sq.recon = kind in ["recon", "special"] or mission == "recon"
				sq.set_meta("airdrop", bool(entry.get("airdrop", false)))     # came by plane: starts the battle jumping
				for man in sq.members:
					man.morale = float(entry.get("morale", 1.0))
					man.courage = man.morale
					man.reserve = int(120 * clampf(float(entry.get("ammo", 1.0)), 0.0, 1.0))
				squads.append(sq)
				made.append(sq)
		"mbt":
			var models: Array = entry.get("models", [])
			var group: Array[Tank] = []
			for i in n:
				var tk := Tank.new()
				add_child(tk)
				tk.setup(side, self, String(models[(first + i) % models.size()]) if not models.is_empty() else "")
				tk.global_position = slots[i]
				tk.rotation.y = atan2(facing.x, facing.z)
				tk.ai = mission == "attack" or mission == "recon"
				tanks.append(tk)
				group.append(tk)
				made.append(tk)
			for k in range(0, group.size(), 4):
				var tp := TankPlatoon.new()
				tp.side = side
				tp.sim = self
				tp.name = "%s %d" % [entry.name, (first + k) / 4 + 1]
				for v in group.slice(k, k + 4):
					tp.tanks.append(v)
					v.platoon = tp
				tank_platoons.append(tp)
		"heli":
			for i in n:
				var h := Aircraft.new()
				add_child(h)
				h.setup_unit(side, self, slots[i], facing)
				h.label = "%s %d" % [entry.name, first + i + 1]
				h.ai = mission == "attack" or mission == "recon"
				helis.append(h)
				air.append(h)
				made.append(h)
		"jet", "bomber":
			var w := AirWing.new()
			w.side = side
			w.sim = self
			w.name = entry.name
			w.model_key = "bomber_b1b" if kind == "bomber" and side == 0 else ("bomber_tu95" if kind == "bomber" else "")
			w.count = n
			w.set_meta("initial_count", n)
			w.ready = n
			w.home = at
			w.from_dir = -facing
			w.ai = mission == "attack" or mission == "recon"
			wings.append(w)
			made.append(w)
		_:
			if SupportUnit.SPECS.has(kind):
				for i in n:
					var unit := SupportUnit.new()
					add_child(unit)
					unit.setup(side, self, entry, slots[i])
					unit.ai = side != player_side or mission in ["attack", "recon"]
					if kind == "drone_recon": unit.goal = homes[0].lerp(homes[1], 0.5)
					support_units.append(unit)
					made.append(unit)
	if entry.has("ref"):
		native_groups.append({"entry":entry, "made":made, "side":side})
		for unit in made: unit.set_meta("campaign_ref", entry.ref)
	entry.used = first + n
	return made


## Moves a placed group to new unit positions (Deployment: dragging, turning, another formation).
func place_group(made: Array, slots: Array, facing: Vector3) -> void:
	var right := facing.cross(Vector3.UP).normalized()
	var yaw := atan2(facing.x, facing.z)
	for i in made.size():
		var u = made[i]
		var p: Vector3 = slots[mini(i, slots.size() - 1)]
		if u is Squad:
			u.home = p
			for k in u.members.size():
				var q: Vector3 = p + right * ((k - (PER_SQUAD - 1) * 0.5) * 4.0)
				q.y = terrain.data.get_height(q)
				u.members[k].global_position = q
				u.members[k].rotation.y = yaw
		elif u is SupportUnit:
			u.home = p
			u.global_position = p
		elif u is Tank:
			u.global_position = p
			u.rotation.y = yaw
			u.settle()
		elif u is Aircraft:
			u.base = p
			u.global_position = p
			u.rotation.y = yaw
		elif u is AirWing:
			u.home = p
			u.from_dir = -facing
	_grid_t = -1.0


func set_group_mission(made: Array, mission: String) -> void:
	for u in made:
		if u is Squad:
			u.mission = mission
			u.recon = u.recon or mission == "recon"
		elif u is Tank:
			u.ai = mission == "attack" or mission == "recon"
		elif u is Aircraft or u is AirWing or u is SupportUnit:
			u.ai = mission == "attack" or mission == "recon"


## Takes a placed group off the field again (Deployment: undo).
func remove_group(entry: Dictionary, made: Array) -> void:
	native_groups = native_groups.filter(func(g): return g.made != made)
	var n := 0
	for u in made:
		if u is Squad:
			for m in u.members:
				m.queue_free()
			squads.erase(u)
			n += 1
		elif u is SupportUnit:
			support_units.erase(u)
			u.queue_free()
			n += 1
		elif u is Tank:
			tanks.erase(u)
			if u.platoon:
				u.platoon.tanks.erase(u)
				if u.platoon.tanks.is_empty():
					tank_platoons.erase(u.platoon)
			u.queue_free()
			n += 1
		elif u is Aircraft:
			helis.erase(u)
			air.erase(u)
			u.queue_free()
			n += 1
		elif u is AirWing:
			wings.erase(u)
			n += u.count
	entry.used = maxi(0, int(entry.used) - n)
	_grid_t = -1.0


## After the deployment: how heavy the battle is (big war above 24 platoons), mortars for the size of each army.
func finish_deploy() -> void:
	var per := [0, 0]
	for sq in squads:
		per[sq.side] += 1
	war = squads.size() > 24
	think_scale = 1.8 if war else 1.0
	if war:
		Engine.max_physics_steps_per_frame = 3
		Engine.physics_ticks_per_second = 30
	for i in 2:
		mortars[i] = MORTAR_ROUNDS * maxi(1, per[i] / 3)
	_cool_mortar = MORTAR_COOLDOWN / maxf(1.0, maxf(per[0], per[1]) / 8.0)
	for sq in squads:
		if sq.side == player_side:
			selected = sq
			break
	_grid_t = -1.0


func start() -> void:
	started = true
	if deployed:
		# each group does what it was deployed for: attack goes straight at the enemy line (the AI fights it), defence
		# and reserve hold their ground until the player orders them, reconnaissance goes forward and watches
		var c := [homes[0], homes[1]]
		var n := [0, 0]
		var acc := [Vector3.ZERO, Vector3.ZERO]
		for sq in squads:
			acc[sq.side] += sq.centre()
			n[sq.side] += 1
		for k in 2:
			if n[k] > 0:
				c[k] = acc[k] / n[k]
		# the infantry that came by plane jumps (or all of it, --airdrop / battle.airdrop): every man comes down by
		# parachute on his place, a platoon after the other
		var order_k := 0
		for sq in squads:
			if not (airdrop or bool(sq.get_meta("airdrop", false))): continue
			var wave := float(order_k % 40) * 4.0
			order_k += 1
			for m in sq.members:
				m.jump(140.0 + wave + randf_range(0.0, 25.0))
		for sq in squads:
			if sq.mission == "defend" or sq.mission == "reserve":
				sq.order_move(sq.centre(), true, true)
			else:
				var shift: Vector3 = c[1 - sq.side] - c[sq.side]
				sq.order_move(sq.centre() + shift * 0.9, true, false)
		return
	if war:
		# big war: both armies attack across the whole front, each platoon straight ahead at the enemy line
		var c := [Vector3.ZERO, Vector3.ZERO]
		var n := [0, 0]
		for sq in squads:
			c[sq.side] += sq.centre()
			n[sq.side] += 1
		for k in 2:
			c[k] /= maxf(n[k], 1)
		for sq in squads:
			var shift: Vector3 = c[1 - sq.side] - c[sq.side]
			sq.order_move(sq.centre() + shift * 0.9, true, false)
		return
	if many:
		# the AI army marches on the player's; the player's units wait for orders
		var target := Vector3.ZERO
		var n := 0
		for sq in squads:
			if sq.side == player_side:
				target += sq.centre()
				n += 1
		target /= maxf(n, 1)
		for sq in squads:
			if sq.side != player_side:
				sq.order_move(target + (sq.centre() - target).normalized() * 120.0, true, false)
			else:
				sq.order_move(sq.centre(), true, true)      # holds where it stands until ordered
		return
	# both advance towards each other; they stop and fight when they see the enemy
	squads[0].order_move(squads[1].centre().lerp(squads[0].centre(), 0.45), true, false)
	squads[1].order_move(squads[0].centre().lerp(squads[1].centre(), 0.55), true, false)


func _spawn(side: int, label: String, model: String, at: Vector3, facing: Vector3) -> Squad:
	var s := Squad.new()
	s.side = side
	s.name = label
	s.sim = self
	s.home = at
	var right := facing.cross(Vector3.UP).normalized()
	for i in PER_SQUAD:
		var u := Soldier.new()
		add_child(u)
		u.squad = s
		u.setup(model, side, terrain, fx)
		u.team = i % 2
		u.role = Soldier.Role.LEADER if i == 0 else (Soldier.Role.GUNNER if i == 1 else Soldier.Role.RIFLE)
		u.courage = randf_range(0.7, 1.0)
		u.morale = u.courage
		var p := at + right * ((i - (PER_SQUAD - 1) * 0.5) * 4.0) + facing * randf_range(-2.0, 2.0)
		p.y = terrain.data.get_height(p)
		u.global_position = p
		u.rotation.y = atan2(facing.x, facing.z)
		if i == 2 or i == 3:
			u.rockets = 2
		s.members.append(u)
	return s


## Living enemies of `side` within r of p (a grid of the men, rebuilt every 0.25 s).
func enemies_near(side: int, p: Vector3, r: float) -> Array[Soldier]:
	if time - _grid_t > 0.25 or _grid_t < 0.0 or time < _grid_t:
		_grid_t = time
		_grid = [{}, {}]
		for sq in squads:
			var g: Dictionary = _grid[sq.side]
			for m in sq.members:
				if m.alive():
					var c := Vector2i(floori(m.global_position.x / GRID_CELL), floori(m.global_position.z / GRID_CELL))
					if not g.has(c):
						g[c] = []
					g[c].append(m)
	var out: Array[Soldier] = []
	var g: Dictionary = _grid[1 - side]
	var c0 := Vector2i(floori(p.x / GRID_CELL), floori(p.z / GRID_CELL))
	var n := ceili(r / GRID_CELL)
	var r2 := r * r
	for j in range(-n, n + 1):
		for i in range(-n, n + 1):
			var cell = g.get(Vector2i(c0.x + i, c0.y + j))
			if cell == null:
				continue
			for m in cell:
				if m.alive() and (m.global_position - p).length_squared() <= r2:
					out.append(m)
	return out


func enemies_of(side: int) -> Array[Soldier]:
	var out: Array[Soldier] = []
	for s in squads:
		if s.side != side:
			out.append_array(s.alive())
	return out


## Line of sight over the relief (16 samples between the two eyes).
func line_of_sight(a: Vector3, b: Vector3) -> bool:
	if cover.house_between(a, b) and a.y < terrain.data.get_height(a) + 6.0:
		return false
	for k in range(1, 16):
		var p := a.lerp(b, k / 16.0)
		var h := terrain.data.get_height(p)
		if not is_nan(h) and h > p.y:
			return false
	return true


func on_casualty(_s: Squad) -> void:
	_update_hud()


## Where the enemy probably is (a squad that knows nothing walks towards the other side's centre): INF if none.
func enemy_guess(side: int) -> Vector3:
	var c := Vector3.ZERO
	var n := 0
	for s in squads:
		if s.side != side and not s.alive().is_empty():
			c += s.centre()
			n += 1
	return c / n if n > 0 else Vector3.INF


## A side learns where an enemy unit (platoon or tank platoon) is, with an error in metres. A worse report does not
## replace a recent better one.
func spot(side: int, unit, pos: Vector3, err: float) -> void:
	var old = intel[side].get(unit)
	if old != null and float(old[2]) < err and time - float(old[1]) < 15.0:
		return
	intel[side][unit] = [pos, time, err]


## The enemy unit a platoon should go for from its side's picture: near, well located, fresh, not too strong.
## [position, error] or [] when the side knows of nothing.
func best_known(sq: Squad) -> Array:
	var c := sq.centre()
	var best := []
	var bs := INF
	for u in intel[sq.side].keys():
		var k: Array = intel[sq.side][u]
		var age := time - float(k[1])
		var dead: bool = (u is Squad and u.alive().is_empty()) or (u is TankPlatoon and u.alive().is_empty())
		if dead or age > INTEL_KEEP:
			intel[sq.side].erase(u)
			continue
		var strong := float(u.alive().size()) / 8.0 if u is Squad else 1.5
		var s := c.distance_to(k[0]) * (0.7 + 0.3 * strong) + age * 4.0 + float(k[2])
		if s < bs:
			bs = s
			best = [k[0], k[2]]
	return best


## Intelligence of each side (every 20 s some enemy units turn up, roughly placed: the better the intelligence, the
## more and the more exactly) and aircraft overhead reporting what they fly over (every second).
func _intel(dt: float) -> void:
	_intel_t -= dt
	if _intel_t <= 0.0 and not native_campaign:
		_intel_t = 20.0
		for side in 2:
			var lv: float = intel_level[side]
			var err := lerpf(350.0, 30.0, lv)
			for u in squads + tank_platoons:
				if u.side != side and not u.alive().is_empty() and randf() < lv * 0.35:
					var off := Vector3(randf_range(-1, 1), 0, randf_range(-1, 1)) * err
					spot(side, u, u.centre() + off, err)
	_air_spot_t -= dt
	if _air_spot_t <= 0.0:
		_air_spot_t = 1.0
		for a in air:
			if not is_instance_valid(a) or not a.flying():
				continue
			var reach := 700.0 if a.jet else 500.0
			for u in squads + tank_platoons:
				if u.side == a.side or u.alive().is_empty():
					continue
				var c: Vector3 = u.centre()
				if Vector2(c.x - a.global_position.x, c.z - a.global_position.z).length() < reach:
					spot(a.side, u, c, 40.0 if a.jet else 15.0)


func log_event(t: String) -> void:
	events.append("%.0f s: %s" % [time, t])
	print("EVENTO ", events[-1])


## Damage to men around a burst (cover halves it).
func blast(p: Vector3, radius: float, power: float) -> void:
	for unit in support_units:
		var distance := unit.global_position.distance_to(p)
		if unit.alive() and distance < radius: unit.damage(power * (1.0 - distance / radius))
	for sq in squads:
		for m in sq.alive():
			var d := m.global_position.distance_to(p)
			if d < radius:
				var k := 1.0 - d / radius
				if m.stance == Soldier.Stance.PRONE:
					k *= 0.7
				if cover.score(m.global_position, p - m.global_position) > 0.0:
					k *= 0.4
				var dir := (m.global_position - p + Vector3(0.0, 0.6, 0.0)).normalized()
				m.hit(power * k, dir * (k * 400.0), true)
	if power >= 80.0:
		# tank shells, artillery, mortar rounds, rockets and bombs dig a real hole (bigger the stronger the blast)
		crater(p, radius * 0.3, pow(power / 110.0, 2.0) * 0.9)
	if power >= 80.0 and fire:
		# shells and bombs falling among trees set them alight
		fire.ignite_near(p, radius * 0.35)
	if power >= 80.0 and sites:
		# plants, ports and factories wear down blast by blast; a wrecked one goes up in a big explosion
		for ruin in sites.damage_near(p, radius, power):
			fx.explosion(ruin[0] + Vector3(0, 6.0, 0), 3.0)
			log_event("estrutura destruída")
	if power >= 100.0:
		# and the heavier ones bring down the houses they land on
		if buildings:
			for heap in buildings.destroy_near(p, radius * 0.25):
				destroyed_buildings += 1
				if scar_ruins.size() < 600:
					scar_ruins.append([snappedf(heap[0].x, 0.1), snappedf(heap[0].z, 0.1), snappedf(heap[1], 0.1)])
				fx.explosion(heap[0] + Vector3(0, 3.0, 0), 1.6)
				cover.remove_house_at(heap[0])
				cover.add(heap[0], heap[1], 1.0)
				log_event("prédio desabou")


## Lowers the relief into a bowl of radius r and the given depth, with a raised rim of thrown earth.
## Units and vehicles stand on the new ground at once (they read the heights).
func crater(p: Vector3, r: float, depth: float) -> void:
	if not loading_scars:
		crater_count += 1
		if scar_craters.size() < 1200:
			scar_craters.append([snappedf(p.x, 0.1), snappedf(p.z, 0.1), snappedf(r, 0.01), snappedf(depth, 0.01)])
	var sp: float = terrain.vertex_spacing
	r = maxf(r, sp * 1.6)
	var n := int(ceil(r * 1.5 / sp)) + 1
	var cx := roundf(p.x / sp) * sp
	var cz := roundf(p.z / sp) * sp
	for j in range(-n, n + 1):
		for i in range(-n, n + 1):
			var q := Vector3(cx + i * sp, 0.0, cz + j * sp)
			var d := Vector2(q.x - p.x, q.z - p.z).length()
			var h := terrain.data.get_height(q)
			if is_nan(h):
				continue
			if d < r:
				var k := 1.0 - (d / r) * (d / r)
				terrain.data.set_height(q, h - depth * k)
			elif d < r * 1.5:
				terrain.data.set_height(q, h + depth * 0.18 * (1.0 - (d - r) / (r * 0.5)))
	# the ground is sent to the GPU once a frame however many shells land in it (a barrage stays smooth)
	_craters_dirty = true


## Tank cannon: against armour a direct hit or miss, against men a high-explosive burst.
func shell(from: Tank, muzzle: Vector3, aim: Vector3, foe: Tank) -> void:
	var p := aim + Vector3(randf_range(-4, 4), 0, randf_range(-4, 4))
	var hit_armour := foe != null and randf() < 0.5
	if hit_armour:
		p = foe.global_position
	p.y = terrain.data.get_height(p)
	fx._tracer(muzzle, p + Vector3(0, 1.0, 0))
	get_tree().create_timer(muzzle.distance_to(p) / 500.0 + 0.15).timeout.connect(func():
		fx.explosion(p + Vector3(0, 1.2 if hit_armour else 0.0, 0), 1.2)
		if is_instance_valid(from) and from.driver:
			mark_struck_near(p, 8.0, from.side)
			if hit_armour: mark_struck(foe)
		if hit_armour:
			foe.damage(randf_range(35.0, 55.0))
		blast(p, 8.0, 110.0))


## A unit (or the squad of a soldier) hit by something the player fired himself: its health shows for a while.
func mark_struck(u) -> void:
	if u is Soldier:
		u = u.squad
	if u != null and is_instance_valid(u):
		struck[u] = time + STRUCK_SECONDS


## Everything of the other side within r of p, hit by a shot the player fired.
func mark_struck_near(p: Vector3, r: float, by_side: int) -> void:
	for u in enemy_units(by_side):
		if u is Squad:
			for m in u.alive():
				if m.global_position.distance_to(p) < r + 2.0:
					mark_struck(u)
					break
		elif u.global_position.distance_to(p) < r + 4.0:
			mark_struck(u)


## The other side's units still fighting: squads, tanks, vehicles and aircraft in the air.
func enemy_units(of_side: int) -> Array:
	var out := []
	for s in squads:
		if s.side != of_side and not s.alive().is_empty(): out.append(s)
	for t in tanks:
		if t.side != of_side and t.alive(): out.append(t)
	for u in support_units:
		if u.side != of_side and u.alive(): out.append(u)
	for a in air + helis:
		if is_instance_valid(a) and a.side != of_side and a.hp > 0.0 and a.flying(): out.append(a)
	return out


## What a missile can home on: each enemy unit as one node (a squad by its soldier nearest the middle).
func lock_candidates(of_side: int) -> Array:
	var out := []
	for u in enemy_units(of_side):
		if u is Squad:
			var c: Vector3 = u.centre()
			var best: Soldier = null
			for m in u.alive():
				if best == null or m.global_position.distance_squared_to(c) < best.global_position.distance_squared_to(c): best = m
			if best: out.append(best)
		else:
			out.append(u)
	return out


## The anti-tank man fires at enemy armour or a hovering helicopter in range and in sight.
func fire_rocket(u: Soldier) -> bool:
	if time < 15.0 or randf() > 0.15:             # takes a moment to get the launcher on target
		return false
	var target: Node3D = null
	for t in tanks:
		if t.side != u.side and t.alive() and u.global_position.distance_to(t.global_position) < 230.0:
			target = t
	for a in air:
		if is_instance_valid(a) and a.side != u.side and not a.jet and a.flying() and u.global_position.distance_to(a.global_position) < 230.0:
			target = a
	if target == null or not line_of_sight(u.eye() + Vector3(0, 0.5, 0), target.global_position + Vector3(0, 2.0, 0)):
		return false
	var from := u.eye()
	var to := target.global_position + Vector3(0, 1.5, 0)
	fx._flash(from)
	fx._tracer(from, to)
	var chance := 0.65 if target is Tank else 0.35
	var delay := from.distance_to(to) / 150.0
	get_tree().create_timer(delay).timeout.connect(func():
		if not is_instance_valid(target):
			return
		if randf() < chance:
			fx.explosion(target.global_position + Vector3(0, 1.5, 0), 1.1)
			target.damage(randf_range(40.0, 65.0))
		else:
			var q := to + Vector3(randf_range(-8, 8), 0, randf_range(-8, 8))
			q.y = terrain.data.get_height(q)
			fx.explosion(q, 0.7))
	return true


## Where a unit helicopter or a fighter flight of the AI should strike: the enemy unit its side knows best from p
## (near and well located), INF if it knows of none.
func air_task(side: int, p: Vector3) -> Vector3:
	var best := Vector3.INF
	var bs := INF
	for u in intel[side].keys():
		var k: Array = intel[side][u]
		if time - float(k[1]) > 40.0:
			continue
		var s := p.distance_to(k[0]) + float(k[2]) * 5.0 + (time - float(k[1])) * 10.0 - (400.0 if u is TankPlatoon else 0.0)
		if s < bs:
			bs = s
			best = k[0]
	return best


## What a unit helicopter shoots at around the point it was sent to: enemy armour first, then men.
func air_target_near(side: int, p: Vector3, r: float) -> Vector3:
	var best := Vector3.INF
	var bd := r
	for t in tanks:
		if t.side != side and t.alive():
			var d := t.global_position.distance_to(p)
			if d < bd:
				bd = d
				best = t.global_position
	if best != Vector3.INF:
		return best
	var men := enemies_near(side, p, r)
	return men.pick_random().global_position if not men.is_empty() else Vector3.INF


## What a helicopter shoots at: enemy tank, else the enemy infantry.
func air_target(side: int) -> Vector3:
	for t in tanks:
		if t.side != side and t.alive():
			return t.global_position
	for s in squads:
		if s.side != side and not s.alive().is_empty():
			return s.alive().pick_random().global_position
	return Vector3.INF


func air_rocket(from: Aircraft, muzzle: Vector3, aim: Vector3) -> void:
	var p := aim + Vector3(randf_range(-7, 7), 0, randf_range(-7, 7))
	p.y = terrain.data.get_height(p)
	AirMissile.fire(self, from.side, "rocket", muzzle, p - muzzle, 120.0, null, p)


func bomb(p: Vector3, by_player := false, by_side := 0) -> void:
	if by_player:
		mark_struck_near(p, 20.0, by_side)
	fx.explosion(p, 3.0)
	for t in tanks:
		if t.alive() and t.global_position.distance_to(p) < 14.0:
			t.damage(100.0)
	blast(p, 20.0, 160.0)
	log_event("bomba")


## Sorties, and rifle / machine-gun fire at helicopters.
func _air_war() -> void:
	air = air.filter(func(a): return is_instance_valid(a))
	for side in 2:
		if time < _next_heli[side] and time < _next_jet[side]:
			continue
		# a living platoon of each side, at random along the front: the sortie supports one, strikes the other
		var mine := squads.filter(func(q): return q.side == side and not q.alive().is_empty())
		var theirs := squads.filter(func(q): return q.side != side and not q.alive().is_empty())
		if mine.is_empty() or theirs.is_empty():
			continue
		var own: Squad = mine.pick_random()
		var foe: Squad = theirs.pick_random()
		var back := own.home - foe.home
		back.y = 0
		if back.length() < 1.0:
			back = Vector3(1, 0, 0)
		if time >= _next_heli[side]:
			_next_heli[side] = time + 75.0 / air_rate * randf_range(0.7, 1.3)
			_launch(side, false, foe.centre(), back)
		if time >= _next_jet[side]:
			_next_jet[side] = time + 60.0 / air_rate * randf_range(0.7, 1.3)
			var near_own := false                     # not on top of the own men
			for q in mine:
				near_own = near_own or q.centre().distance_to(foe.centre()) < 60.0
			if not near_own:
				_launch(side, true, foe.centre(), back)


func _launch(side: int, jet: bool, target: Vector3, from: Vector3, model_key := "") -> Aircraft:
	var a := Aircraft.new()
	add_child(a)
	a.pick_key = model_key
	a.setup(side, self, jet, target, from)
	air.append(a)
	log_event("%s da %s" % ["caça" if jet else "helicóptero", "OTAN" if side == 0 else "Rússia"])
	return a


## A squad asks for mortar fire on a spot: refused if no rounds, in cooldown, or own men are within 40 m of it.
func request_fire(squad: Squad, pos: Vector3) -> bool:
	var side := squad.side
	if mortars[side] <= 0 or time < _next_mortar[side]:
		return false
	for m in squad.alive():
		if m.global_position.distance_to(pos) < 40.0:
			return false
	mortars[side] -= 1
	_next_mortar[side] = time + _cool_mortar
	var p := pos + Vector3(randf_range(-12, 12), 0, randf_range(-12, 12))
	p.y = terrain.data.get_height(p)
	get_tree().create_timer(4.0).timeout.connect(_impact.bind(p))     # flight time
	return true


static func unit_cost(kind: String) -> float:
	return KIND_COST.get(kind, 4.0)


## Weighted load a side has on the field now: soldiers alive, vehicles and aircraft standing.
func field_load(side: int) -> float:
	var l := 0.0
	for g in native_groups:
		if int(g.side) != side:
			continue
		var c := unit_cost(String(g.entry.kind))
		for u in g.made:
			if not is_instance_valid(u):
				continue
			if u is Squad:
				l += c * float(u.alive().size()) / maxf(1.0, float(u.members.size()))
			else:
				l += c
	return l


## Every few seconds: a side under 65 % of its budget brings the next groups of its reserve in at its rear edge.
func _reinforce(dt: float) -> void:
	_reinf_t += dt
	if _reinf_t < 4.0:
		return
	_reinf_t = 0.0
	for side in 2:
		var l := field_load(side)
		if l > budget * 0.65:
			continue
		var f := front if side == 0 else -front
		var r := f.cross(Vector3.UP).normalized()
		var c: Vector3 = homes[side] - f * 420.0
		var row := 0
		for kind in RESERVE_KINDS:
			for e in pools[side]:
				if e.kind != kind or not e.has("ref"):
					continue
				while int(e.count) - int(e.used) > 0 and l < budget:
					var n := mini(int(e.count) - int(e.used), 12 if kind in ["inf", "recon", "special"] else 6)
					var at := c + r * (float(row % 7) - 3.0) * 70.0 - f * float(row / 7) * 50.0
					spawn_group(side, e, n, at, f, "line", "attack")
					l += unit_cost(kind) * n
					row += 1


func _physics_process(dt: float) -> void:
	if not started:
		return
	time += dt
	_reinforce(dt)
	var t0 := Time.get_ticks_usec()
	for sq in squads:
		sq.think(dt)
	var t1 := Time.get_ticks_usec()
	for tp in tank_platoons:
		tp.think(dt)
	prof.squads = maxf(prof.squads * 0.9, (t1 - t0) / 1000.0)
	prof.tanks = maxf(prof.tanks * 0.9, (Time.get_ticks_usec() - t1) / 1000.0)
	_intel(dt)
	air = air.filter(func(a): return is_instance_valid(a))
	if deployed:
		for w in wings:
			w.think(dt)
	else:
		_air_war()
	for a in air:
		if not is_instance_valid(a) or a.jet or not a.flying():
			continue
		for e in enemies_near(a.side, a.global_position, 250.0):
			if randf() < dt * 0.04:
				_ground_fire(e.eye(), a)
	_hud_t -= dt
	if _hud_t <= 0.0:
		_hud_t = 1.0
		_update_hud()
	if many and int(time / 10.0) != int((time - dt) / 10.0):
		var men := [0, 0]
		for sq in squads:
			men[sq.side] += sq.alive().size()
		var tk := [0, 0]
		for t in tanks:
			if t.alive():
				tk[t.side] += 1
		print("GUERRA %.0f s  fps %d  homens EUA %d / russos %d  tanques %d / %d  no ar %d  conhecidos %d / %d" % [time,
			Engine.get_frames_per_second(), men[0], men[1], tk[0], tk[1], air.size(), intel[0].size(), intel[1].size()])
		print("  pico: pelotões %.1f ms  carros %.1f ms  multidão %.1f ms" % [prof.squads, prof.tanks, prof.crowd])
		print("  TEMPO process %.1f ms  physics %.1f ms  draw calls %d  objetos %d  prims %dk" % [
			Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0, Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
			Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME), Performance.get_monitor(Performance.RENDER_TOTAL_OBJECTS_IN_FRAME),
			Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000])


## A burst from the ground at a helicopter: red tracers that can be followed back to whoever fires.
func _ground_fire(from: Vector3, a: Aircraft) -> void:
	for k in 5:
		get_tree().create_timer(k * 0.08).timeout.connect(func():
			if is_instance_valid(a):
				fx._flash(from)
				var off := Vector3(randf_range(-2, 2), randf_range(-1.5, 1.5), randf_range(-2, 2))
				AirMissile.tracer(self, from, a.global_position + Vector3(0, 1.5, 0) + off, true, 450.0))
	a.damage(randf_range(4.0, 12.0), from)


func _impact(p: Vector3) -> void:
	fx.explosion(p, 1.0)
	for t in tanks:
		if t.alive() and t.global_position.distance_to(p) < 5.0:
			t.damage(35.0)
	blast(p, MORTAR_RADIUS, 140.0)
	cover.add(p, 2.0, 0.5)                          # the crater


## Ray-march from the camera over the relief.
func _ground_under_mouse(mp: Vector2):
	var cam := rig.cam
	var o := cam.project_ray_origin(mp)
	var d := cam.project_ray_normal(mp)
	var t := 0.0
	while t < 6000.0:
		var p := o + d * t
		var h := terrain.data.get_height(p)
		if not is_nan(h) and p.y <= h:
			return Vector3(p.x, h, p.z)
		t += maxf(1.0, t * 0.01)
	return null


func _build_hud() -> void:
	var cl := CanvasLayer.new()
	add_child(cl)
	_hud = Label.new()
	_hud.position = Vector2(16, 12)
	_hud.add_theme_font_size_override("font_size", 18)
	_hud.add_theme_color_override("font_outline_color", Color(0, 0, 0))
	_hud.add_theme_constant_override("outline_size", 5)
	cl.add_child(_hud)
	_update_hud()


func _update_hud() -> void:
	if _hud == null:
		return
	var t := commander.hud_text() if commander else ""
	if clock_start >= 0.0:
		t = clock_text(clock_start + time / 3600.0) + "\n" + t
	_hud.text = t


# ---------------------------------------------------------------------------------------------- clock
## Campaign clock at the battle's place (hours since 2026-01-01 00:00, already in local time), as the campaign shows it.
var clock_start := -1.0
const MONTHS := ["jan.", "fev.", "mar.", "abr.", "mai.", "jun.", "jul.", "ago.", "set.", "out.", "nov.", "dez."]
static func clock_text(hours: float) -> String:
	var d := Time.get_datetime_dict_from_unix_time(1767225600 + int(floor(hours * 60.0)) * 60)
	return "%d de %s de %d, %02d:%02d" % [d.day, MONTHS[d.month - 1], d.year, d.hour, d.minute]


# ---------------------------------------------------------------------------------------------- outline
## A thin line around the 3D model itself, only while it is being chosen: the group held in the deployment and the
## units selected in the battle (blue: the player's, red: the enemy's). One extra pass of each model's meshes, pushed
## out a fixed number of pixels, so it stays visible far away and costs little.
const OUTLINE_FRIEND := Color(0.25, 0.62, 1.0)
const OUTLINE_ENEMY := Color(1.0, 0.22, 0.18)
const OUTLINE_SHADER := "shader_type spatial;
render_mode unshaded, cull_front, shadows_disabled, fog_disabled, depth_draw_opaque;
uniform vec4 color : source_color = vec4(0.25, 0.62, 1.0, 1.0);
uniform float width = 1.6;
void vertex() {
	vec4 clip = PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	vec2 dir = (PROJECTION_MATRIX * vec4((MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz, 0.0)).xy;
	float l = length(dir);
	if (l > 1e-5) { clip.xy += dir / l * width * 2.0 / VIEWPORT_SIZE * clip.w; }
	POSITION = clip;
}
void fragment() { ALBEDO = color.rgb; }"
static var _outline_shader: Shader
static var _outline_mats := {}


static func outline_mat(c: Color) -> ShaderMaterial:
	var key := c.to_html()
	if not _outline_mats.has(key):
		if _outline_shader == null:
			_outline_shader = Shader.new()
			_outline_shader.code = OUTLINE_SHADER
		var m := ShaderMaterial.new()
		m.shader = _outline_shader
		m.set_shader_parameter("color", c)
		_outline_mats[key] = m
	return _outline_mats[key]


func side_outline(side: int) -> ShaderMaterial:
	return outline_mat(OUTLINE_FRIEND if side == player_side else OUTLINE_ENEMY)


## Sets (or with null clears) the outline on a unit's meshes; see-through parts (rotor discs, glass) are skipped.
static func set_outline(node: Node, mat: Material) -> void:
	for mi in node.find_children("*", "MeshInstance3D", true, false):
		var o := (mi as MeshInstance3D).material_override
		if o is BaseMaterial3D and (o as BaseMaterial3D).transparency != BaseMaterial3D.TRANSPARENCY_DISABLED:
			continue
		(mi as MeshInstance3D).material_overlay = mat


## Units of a placed group as nodes that carry models (a squad's men; a wing has no model on the ground).
static func group_nodes(made: Array) -> Array:
	var out := []
	for u in made:
		if u is Squad:
			out.append_array(u.members)
		elif u is Node3D:
			out.append(u)
	return out


var _craters_dirty := false


func _process(_dt: float) -> void:
	if _craters_dirty:
		_craters_dirty = false
		terrain.data.update_maps(Terrain3DRegion.TYPE_HEIGHT, false)


## Thin soft ring for the selection decal.
static func ring_texture() -> Texture2D:
	var n := 256
	var img := Image.create_empty(n, n, false, Image.FORMAT_RGBA8)
	for y in n:
		for x in n:
			var d := Vector2(x - n / 2.0 + 0.5, y - n / 2.0 + 0.5).length() / (n / 2.0)
			var a := clampf(1.0 - absf(d - 0.9) / 0.05, 0.0, 1.0)
			img.set_pixel(x, y, Color(1, 1, 1, a))
	return ImageTexture.create_from_image(img)
