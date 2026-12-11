extends Node3D
## Close battle: reads the battle pack and builds the field from scratch behind a loading screen.
## Usage: Godot --path godot -- --battle <pack dir> [--shots <dir>]
## Maps are generated on the player's machine into the cache (user://packs/<id>); without --battle the most
## recently generated one opens. The map is deleted when the battle closes, unless it carries a "keep" file or the
## game runs with --keep (while working on one place, so it is not rebuilt every time).


var pack: BattlePack
var terrain: Terrain3D
var rig: CameraRig
var grass: GrassField
var _shots_dir := ""
var _start := Vector3.ZERO
var _bridge_spot := []
var combat: CombatSim
var _buildings: BuildingField
var _env: Environment               # aerial fog thins as the camera climbs (a pilot must see the ground)
var _fog0 := 0.0
var _hfog0 := 0.0
var _debug_flags: PackedStringArray = []  # --off grass,msaa,ssao,shadow,fog : profiling only


func _ready() -> void:
	var args := _args()
	var dir: String = args.get("battle", _latest_pack())
	if dir == "":
		push_error("no battle map in the cache (user://packs): generate one first")
		get_tree().quit(1)
		return
	_shots_dir = args.get("shots", "")
	_debug_flags = String(args.get("off", "")).split(",", false)
	if _debug_flags.has("msaa"):
		get_viewport().msaa_3d = Viewport.MSAA_DISABLED
	if not _debug_flags.has("fsr"):
		# FSR 2: renders at 77% and rebuilds the full picture (its own anti-aliasing, so no MSAA)
		get_viewport().msaa_3d = Viewport.MSAA_DISABLED
		get_viewport().use_taa = false
		get_viewport().scaling_3d_mode = Viewport.SCALING_3D_MODE_FSR2
		get_viewport().scaling_3d_scale = 0.77
	pack = BattlePack.open(dir)
	if pack == null:
		get_tree().quit(1)
		return
	var ls := LoadingScreen.new(pack.meta.get("name", "Batalha"))
	add_child(ls)
	var t0 := Time.get_ticks_msec()
	var times := {}

	await _step(ls, "Lendo relevo e mapas", 0.05)
	pack.load_height()
	pack.load_maps()
	times.read = Time.get_ticks_msec() - t0

	await _step(ls, "Céu, sol e atmosfera", 0.15)
	var eb := EnvironmentBuilder.new()
	eb.build(self, pack)
	var env := eb.world_env.environment
	env.ssao_enabled = env.ssao_enabled and not _debug_flags.has("ssao")
	env.fog_enabled = env.fog_enabled and not _debug_flags.has("fog")
	_env = env
	_fog0 = env.fog_density
	_hfog0 = env.fog_height_density
	eb.sun.shadow_enabled = not _debug_flags.has("shadow")

	await _step(ls, "Construindo o terreno", 0.25)
	var tb := TerrainBuilder.new()
	rig = CameraRig.new()
	rig.limit = pack.size_m * 0.5
	add_child(rig)
	terrain = tb.create(self)
	rig.terrain = terrain
	terrain.set_camera(rig.cam)
	var world := pack.load_world()
	tb.import_pack(pack, {} if _debug_flags.has("city") or _debug_flags.has("grade") else world)
	await _step(ls, "Materiais do solo", 0.55)
	tb.set_textures()
	var water := WaterField.new()
	if water.build(pack):
		add_child(water)
	else:
		water.free()
	times.terrain = Time.get_ticks_msec() - t0

	_start = _find_start()
	rig.place(_start, 35.0, 28.0)

	await _step(ls, "Estradas e construções", 0.62)
	if not _debug_flags.has("city"):
		# bridges first: their embankments change the terrain that roads and houses sit on
		var bridges := BridgeField.new()
		add_child(bridges)
		bridges.plan(world, terrain)
		print("CITY %s %d ms" % ["bridges.plan", Time.get_ticks_msec() - t0])
		var roads := RoadField.new()
		add_child(roads)
		roads.build_all(world, terrain)
		roads.visible = not _debug_flags.has("roads")
		print("CITY %s %d ms" % ["roads.build_all", Time.get_ticks_msec() - t0])
		var bmat := ShaderMaterial.new()
		bmat.shader = load("res://shaders/building.gdshader")
		bmat.set_shader_parameter("alb", load("res://assets/buildings/building_alb.png"))
		bmat.set_shader_parameter("nrm", load("res://assets/buildings/building_nrm.png"))
		var rmat := ShaderMaterial.new()
		rmat.shader = load("res://shaders/road.gdshader")
		rmat.set_shader_parameter("alb", load("res://assets/buildings/road_alb.png"))
		rmat.set_shader_parameter("nrm", load("res://assets/buildings/road_nrm.png"))
		bridges.focus = rig
		bridges.build(bmat, rmat)
		bridges.visible = not _debug_flags.has("bridges")
		print("CITY %s %d ms" % ["bridges.build", Time.get_ticks_msec() - t0])
		_bridge_spot = bridges.view_spot()
		var bld := BuildingField.new()
		add_child(bld)
		bld.use_models = not _debug_flags.has("models")
		bld.lat = pack.meta.get("lat", 0.0)
		bld.lon = pack.meta.get("lon", 0.0)
		# how well-off the region is (the web game writes it from the country's income; --wealth for tests)
		bld.wealth = float(_args().get("wealth", pack.meta.get("wealth", 0.5)))
		bld.build_all(world, terrain)
		bld.focus = rig
		bld.build_near_now(rig.global_position)
		_buildings = bld
		bld.visible = not _debug_flags.has("buildings")
		print("CITY %s %d ms" % ["bld.build_all", Time.get_ticks_msec() - t0])
		var signs := SignField.new()
		add_child(signs)
		signs.build_all(world, terrain)
		signs.visible = not _debug_flags.has("signs")
		print("CITY %s %d ms" % ["signs.build_all", Time.get_ticks_msec() - t0])
	times.city = Time.get_ticks_msec() - t0

	await _step(ls, "Vegetação", 0.7)
	grass = GrassField.new()
	add_child(grass)
	grass.setup(pack, terrain, rig)
	if _debug_flags.has("grass"):
		grass.queue_free()
	else:
		grass.build_all()
	times.grass = Time.get_ticks_msec() - t0

	await _step(ls, "Matas e árvores", 0.78)
	var trees := TreeField.new()
	add_child(trees)
	trees.setup(pack, terrain, rig)
	if not _debug_flags.has("trees"):
		trees.plant_all()
		trees.build_near_now()
	times.trees = Time.get_ticks_msec() - t0

	await _step(ls, "Tropas", 0.85)
	combat = CombatSim.new()
	add_child(combat)
	combat.buildings = _buildings
	combat.armour = _armour()
	combat.native_campaign = pack.meta.has("battle")
	# the campaign clock at this place, shown at the top and running with the battle
	combat.clock_start = float(pack.meta.get("time", {}).get("clock", -1.0))
	combat.airdrop = bool(pack.meta.get("battle", {}).get("airdrop", false))
	combat.easy_controls = String(pack.meta.get("battle", {}).get("controls", "easy")) != "hard"
	combat.flight_assist = bool(pack.meta.get("battle", {}).get("flightAssist", false))
	combat.air_rate = float(_args().get("air", "1"))
	# intelligence of each side, 0 .. 1 (--intel "0.3,0.8", else battle.json sides[i].intel, else 0.3)
	var bsides: Array = pack.meta.get("battle", {}).get("sides", [])
	for i in 2:
		if i < bsides.size() and bsides[i].get("intel") != null:
			combat.intel_level[i] = float(bsides[i].intel)
	var ia: String = _args().get("intel", "")
	if ia != "":
		var parts := ia.split(",")
		for i in mini(2, parts.size()):
			combat.intel_level[i] = clampf(float(parts[i]), 0.0, 1.0)
	var sides := _sides_from_args()
	# two armies at given places: deployment by the player first (not in the screenshot runs, nor with --deploy 0)
	var deploy: bool = not sides.is_empty() and _shots_dir == "" and _args().get("deploy", "1") != "0"
	if deploy:
		combat.setup(terrain, rig, sides[0], sides[1], world, trees, 2, true)
		rig.place(sides[0], rad_to_deg(atan2(-(sides[1] - sides[0]).x, -(sides[1] - sides[0]).z)), 900.0, 0.0)
	elif sides.is_empty():
		var site := _battle_site(world, trees)
		combat.setup(terrain, rig, site[0], site[0] + site[1] * 220.0, world, trees)
	else:
		# two armies at given places (--sides lat,lon;lat,lon), the player commands the first
		combat.setup(terrain, rig, sides[0], sides[1], world, trees, int(_args().get("forces", "4")))
		rig.place(sides[0], rad_to_deg(atan2(-(sides[1] - sides[0]).x, -(sides[1] - sides[0]).z)), 120.0, 0.0)

	var airport := AirportField.new()
	add_child(airport)
	airport.build(world, terrain)
	# the campaign's plants, ports and factories of the area: real, destructible, their damage goes back
	var site_field = preload("res://scripts/world/site_field.gd").new()
	add_child(site_field)
	site_field.build(pack, terrain)
	combat.sites = site_field
	# wildfire in the woods, and the marks earlier battles left here (craters, ruins, burned ground)
	var fire_field = preload("res://scripts/world/fire_field.gd").new()
	add_child(fire_field)
	fire_field.setup(pack, terrain, trees)
	combat.fire = fire_field
	_apply_scars(pack.meta.get("scars", {}), fire_field)
	combat.airfield = airport.take_off(combat.homes[0], combat.homes[1] - combat.homes[0])

	await _step(ls, "Preparando gráficos", 0.95)
	for i in 30:
		await get_tree().process_frame
	times.total = Time.get_ticks_msec() - t0
	print("LOAD ms ", times)
	ls.queue_free()
	if deploy:
		var dp := Deployment.new()
		add_child(dp)
		combat.budget = clampi(int(pack.meta.get("battle", {}).get("budget", _args().get("budget", "700"))), 150, 3000)
		dp.begin(combat, Deployment.build_pool(pack.meta, _args(), combat.armour))
		combat.pools = dp.pool
		var test_shot: String = _args().get("deploy_test", "")
		if test_shot != "":
			# test (--deploy_test dir): the deployment screen with one group placed by hand, then all placed, then the fight
			DirAccess.make_dir_recursive_absolute(test_shot)
			# a click on the infantry in the list, then the group dragged 150 m forward and a tank group beside it
			dp._list.select(0)
			dp._add_group(0)
			var g0: Dictionary = dp.groups[0]
			dp._move(g0, g0.at + combat.front * 150.0, g0.face, "wedge")
			dp._add_group(2)
			rig.place(g0.at, rad_to_deg(atan2(-combat.front.x, -combat.front.z)), 220.0, 0.0)
			for i in 90:
				await get_tree().process_frame
			get_viewport().get_texture().get_image().save_png(test_shot + "/40_mobilizacao.png")
			dp._auto_place(0)
			dp._refresh()
			for i in 30:
				await get_tree().process_frame
			get_viewport().get_texture().get_image().save_png(test_shot + "/41_mobilizado.png")
			dp.call_deferred("_finish")
		await dp.done
		dp.queue_free()
		combat.finish_deploy()
	var campaign_session := BattleSession.new()
	add_child(campaign_session)
	campaign_session.setup(combat, pack.meta, _args())
	combat.start()
	if deploy and not combat.commander.units().is_empty():
		combat.commander.sel = [combat.commander.units()[0]]
		combat.commander.focus_selection()
	if deploy and _args().get("deploy_test", "") != "":
		var d: String = _args().get("deploy_test", "")
		if _args().has("fly"):
			await _fly_test(d)
			get_tree().quit()
			return
		# the player's helicopters and a fighter strike sent at the enemy line, then pictures of them
		var enemy_c: Vector3 = combat.homes[1]
		for h in combat.helis:
			if h.side == 0:
				h.order_to(enemy_c + Vector3(randf_range(-300, 300), 0, randf_range(-300, 300)))
		for w in combat.wings:
			if w.side == 0:
				w.strike(enemy_c)
		# the jump: the first platoon coming down
		await get_tree().create_timer(5.0).timeout
		rig.place(combat.squads[0].home, rad_to_deg(atan2(-combat.front.x, -combat.front.z)), 160.0, -0.3)
		for i in 40:
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/43_paraquedas.png")
		for k in 3:
			await get_tree().create_timer(12.0).timeout
			var h0: Aircraft = combat.helis[0]
			rig.place(h0.global_position - Vector3(0, 30, 0), rad_to_deg(h0.rotation.y) + 180.0, 90.0, 0.0)
			for i in 20:
				await get_tree().process_frame
			get_viewport().get_texture().get_image().save_png(d + "/42_aereo_%d.png" % k)
		print("DEPLOY TEST done helis ", combat.helis.map(func(h): return h.status()), " wings ", combat.wings.map(func(w): return w.status()))
		get_tree().quit()
	if _shots_dir != "":
		_take_shots()


## Where to fight: two start points 220 m apart over open ground, with woods and houses between and around them so the
## men have something to hide behind. Returns [start, direction].
func _battle_site(world: Dictionary, trees: TreeField) -> Array:
	var probe := CoverMap.new()
	probe.build(world, trees, _start, 1300.0)
	var best := [_start, _open_direction(_start)]
	var bs := -INF
	for i in range(-6, 7):
		for j in range(-6, 7):
			var p := _start + Vector3(i * 90.0, 0, j * 90.0)
			if probe.inside_house(p):
				continue
			var d := _open_direction(p)
			var score := 0.0
			for k in range(0, 12):
				var q := p + d * (k * 20.0)
				var n := probe.near(q, 30.0).size()
				score += minf(n, 8.0) - maxf(0.0, n - 30.0) * 0.5    # some cover, not a thicket
				if probe.inside_house(q):
					score -= 3.0
			score -= p.distance_to(_start) * 0.005
			if score > bs and not is_nan(terrain.data.get_height(p)):
				bs = score
				best = [Vector3(p.x, terrain.data.get_height(p), p.z), d]
	print("SITE score ", bs, " at ", best[0])
	return best


## Direction from p with the most open meadow over 300 m (where the two squads meet).
func _open_direction(p: Vector3) -> Vector3:
	var best := Vector3.FORWARD
	var bs := -INF
	for k in 16:
		var a := k * TAU / 16.0
		var d := Vector3(sin(a), 0, -cos(a))
		var s := 0.0
		for i in range(1, 16):
			var q := p + d * i * 20.0
			var c := pack.landcover.get_pixelv(pack.map_px(pack.landcover, q.x, q.z))
			var cls := int(round(c.r * 255.0))
			s += 1.0 if cls == BattlePack.LandCover.MEADOW else (-2.0 if cls in [BattlePack.LandCover.ROAD, BattlePack.LandCover.ROOF, BattlePack.LandCover.BUILT_UP] else 0.0)
		if s > bs:
			bs = s
			best = d
	return best


## The centre of a graded street near p (paved a few metres around), INF when none within 600 m.
func _street_near(p: Vector3) -> Vector3:
	for r in range(0, 600, 6):
		for k in maxi(1, r / 3):
			var a := TAU * k / maxi(1, r / 3)
			var q := Vector3(p.x + cos(a) * r, 0, p.z + sin(a) * r)
			var ok := true
			for o in [Vector2(8, 0), Vector2(-8, 0), Vector2(0, 8), Vector2(0, -8)]:
				if not RoadField.is_paved(q.x + o.x, q.z + o.y):
					ok = false
					break
			if ok:
				q.y = terrain.data.get_height(q)
				return q
	return Vector3.INF


func _step(ls: LoadingScreen, text: String, p: float) -> void:
	ls.show_step(text, p)
	await get_tree().process_frame
	await get_tree().process_frame


## Tank models of each side, one per vehicle, from the squads the strategy game wrote into battle.json
## (TacticalBattleInput, docs/BATALHA_GODOT.md §3): a squad of kind "mbt" brings "models" (one id per vehicle,
## resolved by the strategy map exactly as it shows them) or a single "modelId" for all its vehicles.
## --tanks "mbt_a,mbt_b;mbt_c" sets them by hand for tests.
func _armour() -> Array:
	var out := [[], []]
	var arg: String = _args().get("tanks", "")
	# --armour N: N tanks a side, the side's real models in turn (big war tests)
	var count := int(_args().get("armour", "0"))
	if count > 0:
		var kinds := [["mbt_leopard2", "mbt_m1abrams", "mbt_challenger2", "mbt_leclerc"], ["mbt_t72", "mbt_t90"]]
		for i in 2:
			for k in count:
				out[i].append(kinds[i][k % kinds[i].size()])
		return out
	if arg != "":
		var halves := arg.split(";")
		for i in mini(2, halves.size()):
			out[i] = Array(halves[i].split(",", false))
		return out
	var sides: Array = pack.meta.get("battle", {}).get("sides", [])
	for i in mini(2, sides.size()):
		for sq in sides[i].get("squads", []):
			if sq.get("kind", "") != "mbt":
				continue
			var n := int(sq.get("count", 1))
			var models: Array = sq.get("models", [])
			for k in n:
				out[i].append(String(models[k]) if k < models.size() else String(sq.get("modelId", "")))
	return out


func _args() -> Dictionary:
	var out := {}
	var a := OS.get_cmdline_user_args()
	for i in a.size():
		if a[i].begins_with("--") and i + 1 < a.size():
			out[a[i].substr(2)] = a[i + 1]
	return out


## Open countryside for the first view: meadow all around, no town (buildings only arrive in F3), woods in sight.
func _find_start() -> Vector3:
	var lc := pack.landcover
	var best := Vector3.ZERO
	var best_score := -INF
	for gz in range(-16, 17):
		for gx in range(-16, 17):
			var p := Vector3(gx * 280.0, 0, gz * 280.0)
			var meadow := 0.0
			var paved := 0.0
			var wood := 0.0
			for k in 64:
				var a := k * 2.39996
				var r := 25.0 + 12.0 * sqrt(k)
				var c := lc.get_pixelv(pack.map_px(lc, p.x + cos(a) * r, p.z + sin(a) * r))
				var cls := int(round(c.r * 255.0))
				if cls == BattlePack.LandCover.MEADOW:
					meadow += c.g
				elif cls == BattlePack.LandCover.BUILT_UP or cls == BattlePack.LandCover.ROOF or cls == BattlePack.LandCover.ROAD:
					paved += 1.0
				elif cls == BattlePack.LandCover.BROADLEAF or cls == BattlePack.LandCover.CONIFER:
					wood += 1.0
			var score := meadow - 3.0 * paved + minf(wood, 12.0) * 0.6 - p.length() * 0.0005
			if score > best_score:
				best_score = score
				best = p
	best.y = terrain.data.get_height(best)
	return best


func _take_shots() -> void:
	DirAccess.make_dir_recursive_absolute(_shots_dir)
	var vp := get_viewport().get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp, true)
	var town := Vector3(0, 0, 0)
	town.y = terrain.data.get_height(town)
	var views := [["01_chao", _start, 35.0, 9.0, 0.05], ["02_perto", _start, 35.0, 30.0, 0.0], ["03_medio", _start, 120.0, 180.0, 0.0],
		["04_alto", _start, 200.0, 1200.0, 0.0], ["05_rua", town, 60.0, 14.0, 0.05], ["06_cidade", town, 150.0, 350.0, 0.0]]
	if not _bridge_spot.is_empty():
		views.append(["08_ponte", _bridge_spot[0], 70.0, 45.0, 0.0])
		views.append(["09_ponte_baixo", _bridge_spot[0], 160.0, 14.0, -0.08])
	# the relief: the highest point of the field, seen from the start and from far above
	var small := pack.height.duplicate() as Image
	small.resize(256, 256, Image.INTERPOLATE_BILINEAR)
	var best := Vector2i.ZERO
	for y in 256:
		for x in 256:
			if small.get_pixel(x, y).r > small.get_pixel(best.x, best.y).r:
				best = Vector2i(x, y)
	var peak := Vector3((best.x + 0.5) / 256.0 * pack.span_m - pack.span_m * 0.5, 0, (best.y + 0.5) / 256.0 * pack.span_m - pack.span_m * 0.5)
	peak.y = terrain.data.get_height(peak)
	var to_peak := rad_to_deg(atan2(-(peak - _start).x, -(peak - _start).z))
	views.append(["15_montanha_chao", _start, to_peak, 25.0, -0.12])
	views.append(["16_montanha", peak, to_peak, 3500.0, 0.0])
	views.append(["17_montanha_lado", peak, to_peak + 90.0, 2500.0, 0.0])
	# buildings dressed with artist facade modules (views=buildings: only these)
	var mod_views := []
	if _buildings != null:
		var spots: Array = _buildings.mod_spots
		for i in mini(4, spots.size()):
			var q: Vector3 = spots[(i * spots.size()) / 4]
			mod_views.append(["18_modulos_%d" % i, q, 30.0 + i * 80.0, 55.0, 0.02])
			mod_views.append(["19_modulos_rua_%d" % i, q, 210.0 + i * 80.0, 22.0, 0.08])
	views.append_array(mod_views)
	# a street corner with paint, a crossing and signs
	for n in pack.load_world().get("nodes", []):
		if n.k == "zebra":
			var q := Vector3(n.p[0], 0, n.p[1])
			q.y = terrain.data.get_height(q)
			views.append(["07_cruzamento", q, 30.0, 16.0, 0.08])
			break
	# the fight first: close to the NATO squad, then from the side between the lines, then over the enemy
	var only_combat: bool = _args().get("views", "") == "combat"
	var c0 := combat.squads[0].centre()
	var c1 := combat.squads[1].centre()
	var yaw := rad_to_deg(atan2(-(c1 - c0).x, -(c1 - c0).z))
	var mid := c0.lerp(c1, 0.5)
	var combat_views := [["10_combate", c0, yaw, 16.0, 0.02, 360], ["11_tiroteio", mid, yaw + 90.0, 70.0, 0.0, 300],
		["12_morteiro", c1, yaw + 180.0, 45.0, 0.0, 300],
		["13_mira", c0, yaw, 7.0, 0.12, 120], ["14_caidos", c0, yaw + 40.0, 9.0, 0.3, 60]]
	var only_rag: bool = _args().get("views", "") == "ragdoll"
	var only_ai: bool = _args().get("views", "") == "ai"
	var only_film: bool = _args().get("views", "") in ["film", "tour", "action"]
	views = [] if (only_rag or only_ai or only_film) else (combat_views if only_combat else combat_views + views)
	if _args().get("views", "") == "buildings":
		views = mod_views
	# the satellite roof pictures and the facade materials (views=roofs): low blocks from above, closer, from the street
	if _args().get("views", "") == "roofs":
		views = []
		var low := []
		for b in pack.load_world().get("buildings", []):
			var lv = b.get("levels")
			if (2 if lv == null else int(lv)) <= 5 and b["p"].size() >= 4:
				low.append(b["p"][0])
		for i in mini(4, low.size()):
			var p0: Array = low[(i * low.size()) / 4 + low.size() / 8]
			var q := Vector3(p0[0], 0.0, p0[1])
			q.y = terrain.data.get_height(q)
			views.append(["30_telhados_cima_%d" % i, q, 30.0 + i * 70.0, 160.0, 0.35])
			views.append(["31_telhados_perto_%d" % i, q, 30.0 + i * 70.0, 60.0, 0.2])
			views.append(["32_fachadas_%d" % i, q, 30.0 + i * 70.0, 28.0, 0.04])
	# towers (views=towers): the tallest blocks of the map, from mid height, for the glass office fronts
	if _args().get("views", "") == "towers":
		views = []
		var tall := []
		for b in pack.load_world().get("buildings", []):
			if b.get("height") != null and float(b.height) > 50.0 and float(b.height) < 160.0 and b["p"].size() >= 4:
				tall.append(b["p"][0])
		for i in mini(8, tall.size()):
			var p0: Array = tall[(i * tall.size()) / 8 + tall.size() / 16]
			var q := Vector3(p0[0], 0.0, p0[1])
			q.y = terrain.data.get_height(q) + 25.0
			views.append(["33_torres_%d" % i, q, 20.0 + i * 45.0, 140.0, 0.0])
	# the ground (views=ground): a tank parked on a graded street, from low and close, from the side and from above
	if _args().get("views", "") == "ground":
		views = []
		var st := _street_near(combat.squads[0].centre())
		if st != Vector3.INF:
			views = [["20_rua_tanque", st, 20.0, 9.0, 0.06], ["21_rua_tanque_lado", st, 110.0, 6.0, 0.1],
				["22_rua_perto", st, 200.0, 4.0, 0.25], ["23_rua_alto", st, 20.0, 45.0, 0.0]]
		# and a city street east of the park
		var av := _street_near(combat.squads[0].centre() + Vector3(900, 0, 300))
		if av != Vector3.INF:
			views.append_array([["24_avenida_tanque", av, 20.0, 9.0, 0.06], ["25_avenida_lado", av, 110.0, 6.0, 0.1],
				["26_avenida_alto", av, 20.0, 45.0, 0.0]])
		if st != Vector3.INF:
			# the turret turned 70 degrees off the hull
			views.append(["27_torre_girada", st, 60.0, 11.0, 0.1])
	for v in views:
		if String(v[0]).begins_with("2") and not combat.tanks.is_empty():
			var tk: Tank = combat.tanks[0]
			tk.ai = false
			tk.goal_override = Vector3.INF
			tk.global_position = v[1]
			tk.settle()
			var tur := tk.find_child("turret", true, false) as Node3D
			if tur:
				tk.set_physics_process(v[0] != "27_torre_girada")
				tur.rotation.y = deg_to_rad(70.0) if v[0] == "27_torre_girada" else 0.0
				if tk._gun:
					tk._gun.rotation.x = deg_to_rad(14.0) * tk._raise if v[0] == "27_torre_girada" else 0.0
		if v[0] == "11_tiroteio":
			v[1] = combat.squads[0].centre().lerp(combat.squads[1].centre(), 0.5)
		elif v[0] == "12_morteiro":
			v[1] = combat.squads[1].centre()
		elif v[0] == "13_mira":
			v[1] = combat.squads[0].centre()
		elif v[0] == "14_caidos":
			# the first fallen soldier of either squad (ragdoll check); the centre of the NATO squad if nobody fell
			var spot: Vector3 = combat.squads[0].centre()
			for sq in combat.squads:
				for m in sq.members:
					if not m.alive():
						spot = m.global_position
						break
			v[1] = spot
		rig.place(v[1], v[2], v[3], v[4])
		for i in (v[5] if v.size() > 5 else 90):
			await get_tree().process_frame
		var gpu := 0.0
		var cpu := 0.0
		var t := Time.get_ticks_usec()
		for i in 30:
			await get_tree().process_frame
			gpu += RenderingServer.viewport_get_measured_render_time_gpu(vp)
			cpu += RenderingServer.viewport_get_measured_render_time_cpu(vp)
		var frame_ms := (Time.get_ticks_usec() - t) / 30000.0
		var img := get_viewport().get_texture().get_image()
		img.save_png(_shots_dir.path_join("%s.png" % v[0]))
		print("SHOT %s frame %.1f ms gpu %.1f ms render-cpu %.1f ms draws %d prims %d" % [v[0], frame_ms, gpu / 30.0, cpu / 30.0,
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME),
			RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)])
		if _debug_flags.has("dump"):
			_dump_heavy(v[0])
	if only_rag or _args().get("views", "") == "combat":
		await _ragdoll_test()
	if only_ai:
		await _ai_test()
	if _args().get("views", "") == "tour":
		await _tour()
	elif _args().get("views", "") == "action":
		await _action()
	elif only_film:
		await _film()
	get_tree().quit()


## Ragdoll check: a mortar shell lands 3 m beside the NATO squad; pictures right after, at 1.2 s and at 3.5 s, and a report
## of how many physical bodies each fallen soldier got and how far they moved (a body with 0 bodies just freezes).
func _ragdoll_test() -> void:
	var sq = combat.squads[0]
	var mem: Array = sq.alive()
	var centre: Vector3 = sq.centre()
	var impact := centre + Vector3(3.0, 0.0, 0.0)
	impact.y = terrain.data.get_height(impact)
	rig.place(centre, 90.0, 16.0, 0.25)
	for i in 30:
		await get_tree().process_frame
	combat._impact(impact)
	var t0 := Time.get_ticks_msec()
	var start := {}
	for mk in [["15_ragdoll_a", 0.25], ["15_ragdoll_b", 1.2], ["15_ragdoll_c", 3.5]]:
		while (Time.get_ticks_msec() - t0) / 1000.0 < mk[1]:
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(_shots_dir.path_join("%s.png" % mk[0]))
		for m in mem:
			if m.alive():
				continue
			var pelvis = m._skeleton.find_child("PB_pelvis", true, false) if m._skeleton else null
			if pelvis == null:
				continue
			if not start.has(m):
				start[m] = pelvis.global_position
			print("RAGDOLL %s t=%.2f soldier %d pelvis %.2f %.2f %.2f moved %.2f m" % [mk[0], mk[1], m.get_instance_id() % 1000, pelvis.global_position.x - impact.x, pelvis.global_position.y - impact.y, pelvis.global_position.z - impact.z, pelvis.global_position.distance_to(start[m])])
	var dead := 0
	for m in mem:
		if not m.alive():
			dead += 1
			print("RAGDOLL bodies for soldier %d: %d" % [m.get_instance_id() % 1000, m._skeleton.find_children("PB_*", "PhysicalBone3D", true, false).size() if m._skeleton else -1])
	print("RAGDOLL dead %d of %d" % [dead, mem.size()])


## AI check (`--views ai`): the two squads fight by themselves, sped up. Prints a status line every 10 s of simulation
## (mode, losses, morale, tasks, contacts, distance) and a summary; takes a picture the first time each tactic shows up.
func _ai_test() -> void:
	seed(20260524)
	Engine.time_scale = 3.0
	var snaps := {}
	var t0: float = combat.time
	var closest := 1e9
	var first_contact := -1.0
	var first_loss := -1.0
	var last_print := -99.0
	var limit := 240.0
	# --dist N: start the fight with the squads N metres apart (tests the close tactics: flank, assault)
	var dist_arg := float(_args().get("dist", 0.0))
	if dist_arg > 0.0:
		var a0: Squad = combat.squads[0]
		var b0: Squad = combat.squads[1]
		var dir0 := b0.centre() - a0.centre()
		dir0.y = 0.0
		var shift := dir0.length() - dist_arg
		dir0 = dir0.normalized()
		for m in b0.members:
			var p0 := m.global_position - dir0 * shift
			p0.y = terrain.data.get_height(p0)
			m.global_position = p0
	while combat.time - t0 < limit:
		await get_tree().process_frame
		var a: Squad = combat.squads[0]
		var b: Squad = combat.squads[1]
		if a.alive().is_empty() or b.alive().is_empty():
			break
		var dist := a.centre().distance_to(b.centre())
		closest = minf(closest, dist)
		var t: float = combat.time - t0
		if first_contact < 0.0 and (a.has_contact() or b.has_contact()):
			first_contact = t
		if first_loss < 0.0 and (a.alive().size() < a.members.size() or b.alive().size() < b.members.size()):
			first_loss = t
		if t - last_print >= 10.0:
			last_print = t
			var line := "AI t=%3.0f dist=%4.0f" % [t, dist]
			for s: Squad in [a, b]:
				var tasks := {}
				var cover := 0
				var ammo := 0
				for m in s.alive():
					tasks[Soldier.Task.keys()[m.task]] = int(tasks.get(Soldier.Task.keys()[m.task], 0)) + 1
					cover += 1 if m.in_cover else 0
					ammo += m.mag + m.reserve
				line += " | %s %d/%d %s moral %.2f cob %d mun %d %s" % [("OTAN" if s.side == 0 else "RUS"), s.alive().size(), s.members.size(), Squad.MODE_NAMES[s.mode], s.average("morale"), cover, ammo, str(tasks)]
			print(line)
		# one picture the first time each tactic appears
		for s: Squad in [a, b]:
			var bounding := false
			var watching := false
			for m in s.alive():
				bounding = bounding or m.task == Soldier.Task.BOUND
				watching = watching or m.task == Soldier.Task.OVERWATCH
			var ev := ""
			if bounding and watching and t > 9.0 and not snaps.has("bounds"):
				ev = "bounds"
			elif s.mode == Squad.Mode.FLANK and not snaps.has("flank"):
				ev = "flank"
			elif s.mode == Squad.Mode.WITHDRAW and not snaps.has("withdraw"):
				ev = "withdraw"
			if ev != "":
				snaps[ev] = true
				var other: Squad = b if s == a else a
				var yaw := rad_to_deg(atan2(-(other.centre() - s.centre()).x, -(other.centre() - s.centre()).z))
				rig.place(s.centre(), yaw + 90.0, 30.0, 0.25)
				for i in 20:
					await get_tree().process_frame
				get_viewport().get_texture().get_image().save_png(_shots_dir.path_join("20_%s.png" % ev))
				print("AI foto 20_%s t=%.0f squad=%s" % [ev, t, s.name])
	Engine.time_scale = 1.0
	var a2: Squad = combat.squads[0]
	var b2: Squad = combat.squads[1]
	var focus: Squad = a2 if not a2.alive().is_empty() else b2
	rig.place(focus.centre(), 90.0, 28.0, 0.3)
	for i in 30:
		await get_tree().process_frame
	get_viewport().get_texture().get_image().save_png(_shots_dir.path_join("20_fim.png"))
	print("AI RESUMO duração=%.0f s primeiro contato=%.0f s primeira baixa=%.0f s menor distância=%.0f m" % [combat.time - t0, first_contact, first_loss, closest])
	for s: Squad in [a2, b2]:
		print("AI RESUMO %s vivos %d/%d moral %.2f modos %s stats %s" % [s.name, s.alive().size(), s.members.size(), s.average("morale"), str(s.modes_seen.keys()), str(s.stats)])
	print("AI RESUMO morteiros restantes %s animações ausentes %s" % [str(combat.mortars), str(Soldier.missing.keys())])


## Recording (`--views film` with `--write-movie file.avi --fixed-fps 30`): the squads fight in real time while the camera
## follows the middle of the action, orbiting slowly. `--dist N` sets the starting distance, `--secs N` the length.
func _film() -> void:
	seed(20260524)
	var dist_arg := float(_args().get("dist", 160.0))
	var a0: Squad = combat.squads[0]
	var b0: Squad = combat.squads[1]
	var dir0 := b0.centre() - a0.centre()
	dir0.y = 0.0
	var shift := dir0.length() - dist_arg
	dir0 = dir0.normalized()
	for m in b0.members:
		var p0 := m.global_position - dir0 * shift
		p0.y = terrain.data.get_height(p0)
		m.global_position = p0
	var secs := float(_args().get("secs", 60.0))
	var t0: float = combat.time
	var yaw := rad_to_deg(atan2(-dir0.x, -dir0.z)) + 90.0
	while combat.time - t0 < secs:
		await get_tree().process_frame
		var t: float = combat.time - t0
		# the camera swings slowly from one squad to the other, close to the men, seen from the side
		var k := 0.5 - 0.42 * cos(t * 0.1)
		var mid := combat.squads[0].centre().lerp(combat.squads[1].centre(), k)
		rig.place(mid, yaw + 15.0 * sin(t * 0.08), 26.0, 0.1)


## Map tour (`--views tour` with `--write-movie`): the camera glides at eye level from the start meadow through the town,
## past the crossing and the bridge. `--secs N` is the length of each leg.
func _tour() -> void:
	var pts: Array[Vector3] = [_start]
	pts.append(Vector3(0, 0, 0))
	for n in pack.load_world().get("nodes", []):
		if n.k == "zebra":
			pts.append(Vector3(n.p[0], 0, n.p[1]))
			break
	if not _bridge_spot.is_empty():
		pts.append(_bridge_spot[0])
	pts.append(_start + Vector3(120, 0, -80))
	var leg := float(_args().get("secs", 12.0))
	for i in pts.size() - 1:
		var a := pts[i]
		var b := pts[i + 1]
		var h := b - a
		h.y = 0.0
		var yaw := rad_to_deg(atan2(-h.x, -h.z))
		var t := 0.0
		while t < leg:
			await get_tree().process_frame
			t += get_process_delta_time()
			var k := smoothstep(0.0, 1.0, t / leg)
			rig.place(a.lerp(b, k), yaw, 14.0 + 10.0 * sin(k * PI), 0.06)


## Action recording (`--views action [--epic 1] [--secs N]`): the camera "director". With --epic it starts high over the
## map and dives; then it cuts between the two squads, the tanks and whatever flies.
func _action() -> void:
	seed(int(_args().get("seed", 20260524)))
	var secs := float(_args().get("secs", 75.0))
	var epic: bool = String(_args().get("epic", "")) != ""
	var lead := 20.0 if epic else 0.0
	var a0: Squad = combat.squads[0]
	var b0: Squad = combat.squads[1]
	var dir0 := b0.centre() - a0.centre()
	var yaw := rad_to_deg(atan2(-dir0.x, -dir0.z)) + 75.0
	if epic:
		combat.process_mode = Node.PROCESS_MODE_DISABLED
	# clean picture: no HUD, no selection ring, and the camera is only moved from here
	combat._hud.visible = false
	combat.commander.visible_ui(false)
	rig.set_process(false)
	var air_t := 0.0
	var clk := 0.0
	var focus := a0.centre()
	var d := 30.0
	var shot := -1
	var last_a := focus
	var last_b := b0.centre()
	while clk < secs:
		await get_tree().process_frame
		clk += get_process_delta_time()
		if not a0.alive().is_empty():
			last_a = a0.centre()
		if not b0.alive().is_empty():
			last_b = b0.centre()
		var mid := last_a.lerp(last_b, 0.5)
		if epic and clk < lead:
			var d0 := 1750.0 if clk < lead - 8.0 else exp(lerpf(log(1750.0), log(70.0), smoothstep(lead - 8.0, lead, clk)))
			rig.place((mid + Vector3(900, 0, -600)).lerp(mid, smoothstep(0.0, lead, clk)), yaw - 50.0 + clk * 2.5, d0, 0.0)
			continue
		combat.process_mode = Node.PROCESS_MODE_INHERIT
		var t := clk - lead
		# 7 s per shot: squad, squad, tank, between the lines, other tank, aircraft overhead...
		var n := int(t / 7.0)
		var kind := n % 6
		var target := mid
		var want := 40.0
		var turn := yaw
		var tilt := 0.06
		match kind:
			0:
				target = last_a
				want = 22.0
			1:
				target = last_b
				want = 22.0
				turn = yaw + 40.0
			2:
				target = combat.tanks[0].global_position
				want = 28.0
				turn = yaw - 40.0
			3:
				target = mid
				want = 110.0
				tilt = 0.1
			4:
				target = combat.tanks[1].global_position
				want = 30.0
				turn = yaw + 120.0
			5:
				target = last_a.lerp(last_b, 0.3)
				want = 75.0
				tilt = -0.12
		for air in combat.air:                          # a helicopter on station steals the shot
			if is_instance_valid(air) and not air.jet and kind == 5 and air.global_position.distance_to(mid) < 300.0:
				target = Vector3(air.global_position.x, 0, air.global_position.z)
				want = 90.0
		if n != shot:
			shot = n
			focus = target
			d = want * 1.25
		focus = focus.lerp(target, 0.04)
		d = lerpf(d, want, 0.015)
		rig.place(focus, turn + fmod(t, 7.0) * 2.0, d, tilt)
		# aircraft take the picture while they are close: seen from beside and a little below
		var flyer: Aircraft = null
		for air in combat.air:
			if is_instance_valid(air) and air.global_position.distance_to(mid) < 330.0:
				if flyer == null or air.jet:
					flyer = air
		air_t = air_t + get_process_delta_time() if flyer else 0.0
		if flyer and air_t < 6.0:
			var ap := flyer.global_position
			var side_v := flyer.global_transform.basis.x.normalized()
			var eye := ap + side_v * 28.0 + flyer.global_transform.basis.z.normalized() * 14.0 + Vector3(0, 4.0, 0)
			rig.cam.global_position = eye
			rig.cam.look_at(ap + Vector3(0, 1.0, 0))


## Most recently generated map in the cache, or "" when there is none.
func _latest_pack() -> String:
	var root := OS.get_user_data_dir().path_join("packs")
	var best := ""
	var best_t := -1
	for d in DirAccess.get_directories_at(root):
		var f := root.path_join(d).path_join("battle.json")
		if FileAccess.file_exists(f) and FileAccess.get_modified_time(f) > best_t:
			best_t = FileAccess.get_modified_time(f)
			best = root.path_join(d)
	return best


func _exit_tree() -> void:
	_discard_map()


## Deletes this battle's map from the cache (only maps inside user://packs, never a folder given from elsewhere).
func _discard_map() -> void:
	if pack == null or OS.get_cmdline_user_args().has("--keep"):
		return
	var root := OS.get_user_data_dir().path_join("packs").replace("\\", "/").to_lower()
	var d := pack.dir.replace("\\", "/").simplify_path()
	if not d.to_lower().begins_with(root + "/") or FileAccess.file_exists(d.path_join("keep")):
		return
	for f in DirAccess.get_files_at(d):
		DirAccess.remove_absolute(d.path_join(f))
	DirAccess.remove_absolute(d)
	print("MAP deleted from the cache: ", d.get_file())


## --sides "lat,lon;lat,lon": the two armies' places in local metres (on the ground), or [] when not given.
func _sides_from_args() -> Array:
	var battle: Dictionary = pack.meta.get("battle", {})
	var supplied: Array = battle.get("sides", [])
	if supplied.size() == 2:
		var lat0: float = pack.meta.lat
		var lon0: float = pack.meta.lon
		var metres_lon := 111412.84 * cos(deg_to_rad(lat0))
		var result := []
		for side in supplied:
			var ll: Array = side.get("position", [lon0, lat0])
			result.append(Vector3((float(ll[0]) - lon0) * metres_lon, 0, (lat0 - float(ll[1])) * 111132.954))
		var direction: Vector3 = result[1] - result[0]
		if direction.length() < 100.0: direction = Vector3(1, 0, 0)
		else: direction = direction.normalized()
		for i in 2:
			result[i] = direction * (-1500.0 if i == 0 else 1500.0)
			result[i].y = terrain.data.get_height(result[i])
		return result
	var a: String = _args().get("sides", "")
	if a == "":
		return []
	var lat0: float = pack.meta.get("lat", 0.0)
	var lon0: float = pack.meta.get("lon", 0.0)
	var m_lat := 111132.954 - 559.822 * cos(2.0 * deg_to_rad(lat0))
	var m_lon := 111412.84 * cos(deg_to_rad(lat0))
	var out := []
	for part in a.split(";"):
		var ll := part.split(",")
		var p := Vector3((float(ll[1]) - lon0) * m_lon, 0.0, (lat0 - float(ll[0])) * m_lat)
		p.y = terrain.data.get_height(p)
		out.append(p)
	return out


## Profiling (`--off dump`): the pieces with the most triangles in the camera's view, by owner node.
func _dump_heavy(view: String) -> void:
	var cam := get_viewport().get_camera_3d()
	var planes := cam.get_frustum()
	var by := {}
	for g in get_tree().root.find_children("*", "GeometryInstance3D", true, false):
		var gi := g as GeometryInstance3D
		if not gi.is_visible_in_tree():
			continue
		var tris := 0
		var aabb := AABB()
		if gi is MeshInstance3D and (gi as MeshInstance3D).mesh:
			tris = _mesh_tris((gi as MeshInstance3D).mesh)
			aabb = gi.global_transform * (gi as MeshInstance3D).mesh.get_aabb()
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh and (gi as MultiMeshInstance3D).multimesh.mesh:
			var mm := (gi as MultiMeshInstance3D).multimesh
			var n := mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
			tris = _mesh_tris(mm.mesh) * n
			aabb = gi.global_transform * gi.get_aabb()
		else:
			continue
		if gi.visibility_range_end > 0.0 and aabb.get_center().distance_to(cam.global_position) - aabb.size.length() * 0.5 > gi.visibility_range_end:
			continue
		var inside := true
		for pl in planes:
			var far := aabb.position + Vector3(aabb.size.x if pl.normal.x < 0 else 0.0, aabb.size.y if pl.normal.y < 0 else 0.0, aabb.size.z if pl.normal.z < 0 else 0.0)
			if pl.distance_to(far) > 0.0:
				inside = false
				break
		if not inside:
			continue
		var owner_name := String(gi.get_parent().name) + "/" + gi.get_class()
		if not by.has(owner_name):
			by[owner_name] = [0, 0, 0]
		by[owner_name][0] += tris
		by[owner_name][1] += 1
		by[owner_name][2] = maxi(by[owner_name][2], tris)
	var keys := by.keys()
	keys.sort_custom(func(a, b): return by[a][0] > by[b][0])
	for k in keys.slice(0, 8):
		print("DUMP %s %s tris %d nodes %d biggest %d" % [view, k, by[k][0], by[k][1], by[k][2]])


static func _mesh_tris(m: Mesh) -> int:
	var t := 0
	for s in m.get_surface_count():
		var a := m.surface_get_arrays(s)
		var idx = a[Mesh.ARRAY_INDEX]
		t += (idx.size() if idx != null and idx.size() > 0 else (a[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()) / 3
	return t


## Test (--deploy_test dir --fly 1): the player flies a jet of his flight (turns, cockpit, bomb) and a helicopter.
func _fly_test(d: String) -> void:
	var cmd: Commander = combat.commander
	var shot := func(n: String):
		for i in 3:
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/" + n + ".png")
	var near := func(a: Aircraft, off: Vector3, n: String):
		cmd.set_process(false)
		for i in 3:
			rig.cam.global_position = a.global_position + a.global_basis * off
			rig.cam.look_at(a.global_position, Vector3.UP)
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/" + n + ".png")
		cmd.set_process(true)
	await get_tree().create_timer(2.0).timeout
	# every jet model side by side, nose towards the camera's right, then a close look at the bohmerang ones
	cmd.set_process(false)
	var keys: Array = Aircraft.JETS[0] + Aircraft.JETS[1]
	var row := []
	var base: Vector3 = combat.homes[0] + Vector3(0, 400, 0)
	for i in keys.size():
		var a := Aircraft.new()
		a.pick_key = keys[i]
		combat.add_child(a)
		a.setup(0, combat, true, base, Vector3.BACK)
		a.set_physics_process(false)
		a.global_position = base + Vector3((i % 7) * 32.0, -(i / 7) * 16.0, 0)
		a.global_basis = Basis(Vector3.UP, PI / 2)       # nose +x
		row.append(a)
	var view := func(at: Vector3, look: Vector3, n: String):
		rig.set_process(false)
		for i in 4:
			rig.cam.global_position = at
			rig.cam.look_at(look, Vector3.UP)
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/" + n + ".png")
	await view.call(base + Vector3(96, 10, 170), base + Vector3(96, -24, 0), "52_jatos_todos")
	for a in row:
		await view.call(a.global_position + Vector3(5, 5, 20), a.global_position, "53_jato_%s" % a.model_key)
	rig.set_process(true)
	print("FLY models ", row.map(func(a): return "%s %.1fx%.1f eye %s surf %d" % [a.model_key, a.size.x, a.size.y, a.eye, a._surf.size()]))
	for a in row:
		a.queue_free()
	cmd.set_process(true)
	var w: AirWing = combat.wings.filter(func(x): return x.side == 0)[0]
	cmd.sel = [w]
	if not combat.airfield.is_empty():
		await _takeoff_test(d, w)
		return
	cmd._take_control()
	var j: Aircraft = cmd._air
	await get_tree().create_timer(2.0).timeout
	await shot.call("44_caca_reto")
	cmd._yaw += 1.2                                        # the mouse swings right and up: the jet banks and pulls
	cmd._apitch = 0.25
	await get_tree().create_timer(0.6).timeout
	await shot.call("45_caca_curva")
	await near.call(j, Vector3(-13, 7, -5), "46_superficies")
	j.burner = true
	await get_tree().create_timer(2.5).timeout
	await near.call(j, Vector3(4, 2.5, -18), "47_escape_pos")
	j.burner = false
	await get_tree().create_timer(2.5).timeout
	await near.call(j, Vector3(4, 2.5, -18), "48_escape_cruzeiro")
	await near.call(j, Vector3(-120, 14, -140), "49_rastro")
	j.hp = 30.0
	await get_tree().create_timer(3.0).timeout
	await near.call(j, Vector3(-120, 14, -140), "49b_rastro_dano")
	j.hp = 100.0
	j.speed = 352.0
	await get_tree().create_timer(0.35).timeout
	await shot.call("49c_mach1")
	j.speed = 330.0
	await get_tree().create_timer(0.2).timeout
	await near.call(j, Vector3(-60, 8, -70), "49d_cone_transonico")
	var sun_l := get_node_or_null("Sun") as DirectionalLight3D
	if sun_l:
		cmd.set_process(false)
		var sd := sun_l.global_basis.z
		for i in 4:
			rig.cam.global_position = j.global_position + Vector3(0, 6, 0)
			rig.cam.look_at(rig.cam.global_position + sd * 100.0, Vector3.UP)
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/50_sol_alinhado.png")
		for i in 4:
			rig.cam.global_position = j.global_position + Vector3(0, 6, 0)
			rig.cam.look_at(rig.cam.global_position + Vector3(-sd.z, 0.35, sd.x) * 100.0, Vector3.UP)
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/51_ceu_lado.png")
		cmd.set_process(true)
	print("FLY jet speed %.0f alt %.0f ctl %s surf %d" % [j.speed, j.global_position.y - j._ground(j.global_position), j._ctl, j._surf.size()])
	await get_tree().create_timer(3.0).timeout
	cmd._cockpit = true
	await get_tree().create_timer(0.5).timeout
	await shot.call("47_caca_cabine")
	cmd._cockpit = false
	cmd._yaw = atan2(combat.front.x, combat.front.z)
	cmd._apitch = -0.35
	await get_tree().create_timer(4.0).timeout
	j.drop_bomb()
	await shot.call("48_caca_mira_bomba")
	j.gun_held = true
	var fired: bool = j.fire_missile()
	await get_tree().create_timer(0.5).timeout
	await shot.call("54_canhao_missil")
	print("FLY missile fired %s lock %s rounds %d" % [fired, j.lock, j.rounds])
	j.gun_held = false
	print("FLY jet bombs %d speed %.0f alt %.0f" % [j.bombs, j.speed, j.global_position.y - j._ground(j.global_position)])
	await get_tree().create_timer(6.0).timeout
	cmd._release_control()
	var h: Aircraft = combat.helis.filter(func(x): return x.side == 0)[0]
	cmd.sel = [h]
	cmd._take_control()
	var press := func(k: Key, on: bool):
		var e := InputEventKey.new()
		e.keycode = k
		e.physical_keycode = k
		e.pressed = on
		Input.parse_input_event(e)
	press.call(KEY_SPACE, true)
	await get_tree().create_timer(2.5).timeout
	press.call(KEY_SPACE, false)
	press.call(KEY_W, true)
	await get_tree().create_timer(4.0).timeout
	await shot.call("49_heli_voando")
	await near.call(h, Vector3(8, 3, 12), "50_heli_rotor")
	press.call(KEY_W, false)
	cmd._cockpit = true
	cmd._apitch = -0.2
	await get_tree().create_timer(1.0).timeout
	h.fire_rocket(cmd._aim_point())
	await shot.call("51_heli_cabine")
	print("FLY heli speed %.0f alt %.0f shots %d status %s" % [h.speed, h.global_position.y - h._ground(h.global_position), h._shots, h.status()])
	cmd._release_control()
	await get_tree().create_timer(2.0).timeout
	print("FLY after release heli ", h.status(), " wing ", w.status())


## Test on a map with a runway: line up, roll, lift off, gear up; pictures of the apron and the runway; then a
## helicopter is shot down to see the hit warning and the death camera, and a bomb to see its crater.
func _takeoff_test(d: String, w: AirWing) -> void:
	var cmd: Commander = combat.commander
	var f: Dictionary = combat.airfield
	var save := func(n: String):
		for i in 3:
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/" + n + ".png")
	var view := func(at: Vector3, look: Vector3, n: String):
		cmd.set_process(false)
		rig.set_process(false)
		for i in 5:
			rig.cam.global_position = at
			rig.cam.look_at(look, Vector3.UP)
			await get_tree().process_frame
		get_viewport().get_texture().get_image().save_png(d + "/" + n + ".png")
		cmd.set_process(true)
		rig.set_process(true)
	print("TAKEOFF pista ", f.ref, " ", f.length, " m em ", f.start)
	var side_v: Vector3 = (f.dir as Vector3).cross(Vector3.UP)
	await view.call(f.start - f.dir * 220.0 + Vector3(0, 90, 0), f.start + f.dir * 150.0, "60_cabeceira")
	await view.call(f.start + f.dir * f.length * 0.45 + Vector3(0, 700, 0) + side_v * 500.0, f.start + f.dir * f.length * 0.45, "61_aeroporto_alto")
	var ap: Array = get_children().filter(func(n): return n is AirportField)
	for n in ap[0].get_children():
		if n is Node3D and not (n is MultiMeshInstance3D) and not (n is Label3D):
			await view.call(n.global_position + Vector3(60, 28, 60), n.global_position, "62_patio")
			break
	cmd._take_control()
	var j: Aircraft = cmd._air
	await get_tree().create_timer(1.0).timeout
	await save.call("63_na_pista")
	await view.call(j.global_position + j.global_basis * Vector3(18, 3, 4), j.global_position + Vector3(0, 2, 0), "64_trem_baixado")
	var press := func(k: Key, on: bool):
		var e := InputEventKey.new()
		e.keycode = k
		e.physical_keycode = k
		e.pressed = on
		Input.parse_input_event(e)
	press.call(KEY_SHIFT, true)
	await get_tree().create_timer(4.0).timeout
	await save.call("65_rolando")
	print("TAKEOFF rolando %.0f m/s rolling %s" % [j.speed, j.rolling])
	await get_tree().create_timer(2.0).timeout
	cmd._apitch = 0.25
	await get_tree().create_timer(1.2).timeout
	await save.call("66_decolou")
	await get_tree().create_timer(5.0).timeout
	press.call(KEY_SHIFT, false)
	await save.call("67_trem_recolhido")
	print("TAKEOFF alt %.0f gear %s rolling %s hp %.0f" % [j.global_position.y - j._ground(j.global_position), j.gear_down, j.rolling, j.hp])
	cmd._release_control()
	# helicopter hit from the ground, then shot down
	var h: Aircraft = combat.helis.filter(func(x): return x.side == 0)[0]
	cmd.sel = [h]
	cmd._take_control()
	press.call(KEY_SPACE, true)
	await get_tree().create_timer(3.0).timeout
	press.call(KEY_SPACE, false)
	combat._ground_fire(h.global_position + Vector3(90, -h.global_position.y + h._ground(h.global_position) + 2.0, 40), h)
	await get_tree().create_timer(0.25).timeout
	await save.call("68_atingido")
	h.damage(1000.0, h.global_position + Vector3(80, -30, 0))
	await get_tree().create_timer(1.2).timeout
	await save.call("69_abatido")
	await get_tree().create_timer(2.0).timeout
	await save.call("70_caindo")
	# a bomb crater
	var p: Vector3 = f.start + f.dir * 200.0 + side_v * 140.0
	p.y = terrain.data.get_height(p)
	var before := p.y
	combat.bomb(p)
	await get_tree().create_timer(14.0).timeout
	print("CRATERA funda %.2f m" % [before - terrain.data.get_height(p)])
	await view.call(p + Vector3(22, 20, 22), p, "71_cratera")


## Marks earlier battles left on this place: the holes are dug again, the houses that fell are rubble, the burned
## woods are bare and black.
func _apply_scars(scars: Dictionary, fire_field) -> void:
	if scars.is_empty():
		return
	combat.loading_scars = true
	for c in scars.get("craters", []):
		var p := Vector3(float(c[0]), 0.0, float(c[1]))
		p.y = terrain.data.get_height(p)
		if not is_nan(p.y):
			combat.crater(p, float(c[2]), float(c[3]))
	if _buildings:
		for r in scars.get("ruins", []):
			var q := Vector3(float(r[0]), 0.0, float(r[1]))
			q.y = terrain.data.get_height(q)
			_buildings.destroy_near(q, maxf(2.0, float(r[2]) * 0.5))
	fire_field.apply_burned(scars.get("burned", []))
	combat.loading_scars = false
	print("SCARS craters %d ruins %d burned %d" % [scars.get("craters", []).size(), scars.get("ruins", []).size(), scars.get("burned", []).size()])


## The ground stays visible from the air: the haze tuned for eyes on the ground thins out as the camera climbs
## (to a third at 1.5 km above the ground), the low ground fog fades sooner.
func _process(_dt: float) -> void:
	if _env == null or rig == null or rig.cam == null or terrain == null:
		return
	var p := rig.cam.global_position
	var g := terrain.data.get_height(p)
	var h := p.y - (0.0 if is_nan(g) else g)
	var k := clampf((h - 120.0) / 1400.0, 0.0, 1.0)
	_env.fog_density = _fog0 * lerpf(1.0, 0.33, k)
	_env.fog_height_density = _hfog0 * lerpf(1.0, 0.15, k)
