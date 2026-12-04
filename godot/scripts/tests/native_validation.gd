extends SceneTree
## Integration validation against a generated real battle pack. Screenshots remain in the provided temporary folder.
var failures := []
var checks := {}
var battle: Node3D
var output := ""
func _initialize() -> void:
 call_deferred("_run")
func verify(name: String, value: bool) -> void:
 checks[name] = value
 if not value: failures.append(name)
 print("CHECK ", name, " ", value)
func _run() -> void:
 for i in OS.get_cmdline_user_args().size():
  if OS.get_cmdline_user_args()[i] == "--validation-output": output = OS.get_cmdline_user_args()[i+1]
 battle = load("res://scenes/battle.tscn").instantiate()
 root.add_child(battle)
 var deployment: Deployment
 var deadline := Time.get_ticks_msec() + 240000
 while Time.get_ticks_msec() < deadline:
  for node in battle.get_children():
   if node is Deployment: deployment = node
  if deployment: break
  await process_frame
 if not deployment:
  verify("scene_loaded", false)
  _done()
  return
 deployment._auto_place(0)
 for i in 15: await process_frame
 if output != "": root.get_texture().get_image().save_png(output.path_join("deployment.png"))
 deployment._finish()
 for i in 25: await process_frame
 var sim: CombatSim = battle.combat
 verify("all_campaign_types_on_field", sim.support_units.size() > 20 and sim.wings.size() >= 2 and sim.helis.size() >= 2)
 var wanted := {}
 for side in battle.pack.meta.battle.sides:
  for entry in side.squads: wanted[entry.ref] = int(entry.count)
 var actual := {}
 for group in sim.native_groups:
  for unit in group.made:
   actual[group.entry.ref] = int(actual.get(group.entry.ref, 0)) + (unit.count if unit is AirWing else 1)
 verify("all_campaign_quantities_match", actual == wanted)
 verify("roster_reaches_every_unit", sim.commander._bar._cards.size() == sim.commander.units().size())
 sim.commander.rig.place(sim.homes[0], rad_to_deg(sim.commander.rig.yaw), 600.0)
 for i in 12: await process_frame
 if output != "": root.get_texture().get_image().save_png(output.path_join("controls.png"))
 var infantry: Soldier = sim.squads[0].members[0]
 var target: Soldier
 for sq in sim.squads:
  if sq.side != infantry.side: target = sq.members[0]; break
 infantry.para = 0
 target.para = 0
 target.global_position = infantry.global_position + Vector3(40, 0, 0)
 target.global_position.y = sim.terrain.data.get_height(target.global_position)
 infantry.enemy = target
 infantry.role = Soldier.Role.RIFLE
 infantry.suppression = 0
 infantry.mag = Soldier.MAG
 infantry._fire(1.0)
 verify("rapid_close_fire", infantry._cool >= 0.4 and infantry._cool <= 0.7 and infantry.mag < Soldier.MAG)
 var before_hp := target.hp
 infantry._resolve_round(target, 1.0, Vector3.RIGHT, false, 40)
 verify("bullet_can_damage", target.hp < before_hp)
 var wing: AirWing = sim.wings[0]
 wing.start_at_airport = false
 var jet := wing.launch_pilot()
 verify("jet_without_airport", jet != null and jet.jet and not jet.rolling and jet.global_position.y > sim.terrain.data.get_height(jet.global_position) + 100)
 var jet_count := wing.count
 jet.damage(200)
 verify("jets_take_damage_and_debit_squadron", jet.hp <= 0 and wing.count == jet_count - 1)
 var heli: Aircraft = sim.helis[0]
 heli.set_physics_process(false)
 heli.global_position.y = sim.terrain.data.get_height(heli.global_position) + 70
 heli.damage(200)
 var top := heli.global_position.y
 for i in 150:
  if heli._wreck: break
  heli._falling(0.1)
 verify("helicopter_falls_to_ground_once", heli._wreck and heli.global_position.y < top and absf(heli.global_position.y - sim.terrain.data.get_height(heli.global_position)) < 2.0)
 var p := Vector3.ZERO
 var original := sim.terrain.data.get_height(p)
 sim.crater(p, 10.0, 2.0)
 verify("crater_deforms_real_height", sim.terrain.data.get_height(p) < original - 1.5)
 var radar: SupportUnit
 var gun: SupportUnit
 var drone: SupportUnit
 var suicide: SupportUnit
 for unit in sim.support_units:
  if unit.side != 0: continue
  if unit.kind == "radar": radar = unit
  if unit.kind == "artillery": gun = unit
  if unit.kind == "drone_recon": drone = unit
  if unit.kind == "drone_kamikaze": suicide = unit
 verify("distinct_recon_and_attack_drones", drone != null and suicide != null and drone.ammo == 0 and suicide.ammo == 1)
 var enemy_air := sim.helis.filter(func(a): return a.side == 1)[0] as Aircraft
 enemy_air.global_position = radar.global_position + Vector3(300, 100, 0)
 radar._observe()
 verify("radar_observes_aircraft", sim.intel[0].has(enemy_air))
 var ammo := gun.ammo
 gun.order_attack(Vector3.ZERO)
 gun._cool = 0
 gun._indirect()
 verify("artillery_spends_ammunition", gun.ammo == ammo - 1 and gun._shots == 1)
 var session := BattleSession.new()
 battle.add_child(session)
 session.sim = sim
 session.meta = battle.pack.meta
 session.session = "native-validation"
 session.result_path = output.path_join("result.json")
 session._write("finished", 0, "Validação automatizada")
 var result = JSON.parse_string(FileAccess.get_file_as_string(session.result_path))
 verify("complete_result_with_original_refs", result is Dictionary and result.squads.size() == wanted.size())
 _done()
func _done() -> void:
 if output != "":
  var file := FileAccess.open(output.path_join("validation.json"), FileAccess.WRITE)
  file.store_string(JSON.stringify({"checks":checks,"failures":failures}))
  file.close()
 print("NATIVE_VALIDATION ", JSON.stringify(checks))
 quit(0 if failures.is_empty() else 1)

