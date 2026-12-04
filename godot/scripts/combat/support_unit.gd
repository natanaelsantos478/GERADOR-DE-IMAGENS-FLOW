class_name SupportUnit
extends Node3D
## Tactical capabilities share campaign references; reconnaissance reports contacts, never grants damage.
const SPECS := {
 "artillery": ["Artilharia", 8000.0, 9.0, 24, 150.0],
 "mlrs": ["Foguetes", 10000.0, 18.0, 18, 130.0],
 "sam": ["Defesa antiaérea", 2600.0, 5.0, 12, 90.0],
 "radar": ["Radar", 4500.0, 0.0, 0, 0.0],
 "drone_recon": ["Drone de reconhecimento", 2400.0, 0.0, 0, 0.0],
 "drone_kamikaze": ["Drone de ataque", 1800.0, 0.0, 1, 150.0],
 "mech": ["Infantaria mecanizada", 650.0, 2.0, 120, 28.0],
 "engineer": ["Engenharia", 400.0, 3.0, 30, 18.0],
 "logistics": ["Logística", 500.0, 0.0, 0, 0.0],
 "transport_heli": ["Helicóptero de transporte", 1300.0, 0.0, 0, 0.0],
 "air_transport": ["Transporte aéreo", 1800.0, 0.0, 0, 0.0]
}
var side := 0
var sim: CombatSim
var kind := ""
var label := ""
var hp := 100.0
var ammo := 0
var goal := Vector3.INF
var ai := false
var home := Vector3.ZERO
var intelligence := 0.3
var _cool := 2.0
var _scan := 0.0
var _manual_target := Vector3.INF
var _dish: Node3D
var _shots := 0
var _spent := false

func setup(s: int, world: CombatSim, entry: Dictionary, at: Vector3) -> void:
 side = s
 sim = world
 kind = entry.kind
 label = String(entry.name)
 home = at
 intelligence = float(entry.get("intelligence", 0.3))
 ammo = int(SPECS[kind][3]) if SPECS.has(kind) else 0
 global_position = at
 _build_model()

func airborne() -> bool:
 return kind.begins_with("drone") or kind in ["transport_heli", "air_transport"]

func alive() -> bool:
 return hp > 0.0

func status() -> String:
 if hp <= 0.0: return "destruído"
 if kind == "radar": return "vigilância aérea · 4,5 km"
 if kind == "drone_recon": return "observação · sem armamento"
 if kind == "logistics": return "reabastecimento próximo"
 return "munição %d" % ammo if int(SPECS.get(kind, ["", 0, 0, 0])[3]) > 0 else "apoio"

func order_move(p: Vector3) -> void:
 goal = p
 _manual_target = Vector3.INF

func order_attack(p: Vector3) -> void:
 if kind in ["artillery", "mlrs"]: _manual_target = p
 else: goal = p

func _build_model() -> void:
 var colour := Color(0.18, 0.28, 0.22) if side == 0 else Color(0.35, 0.3, 0.2)
 var models := {"artillery":"spg_m109", "mlrs":"mlrs_m270", "sam":"sam_pantsir", "radar":"radar", "mech":"ifv_bradley", "engineer":"truck", "logistics":"truck", "drone_recon":"drone_mq9", "drone_kamikaze":"drone_tb2", "transport_heli":"transport_heli_uh60", "air_transport":"transport_c130"}
 var key: String = models.get(kind, "truck")
 var path := "res://assets/vehicles/sf/%s.glb" % key
 if ResourceLoader.exists(path):
  var length := Aircraft._sf_size(key)
  var model := WarModel.make(path, length, 0.0, colour, true)
  add_child(model)
  return
 if airborne():
  _box(Vector3(0, 0.6, 0), Vector3(0.8, 0.6, 2.4), colour)
  _box(Vector3(0, 0.6, 0), Vector3(4.2, 0.15, 0.7), colour)
  _box(Vector3(0, 1, -0.9), Vector3(1.5, 0.15, 0.5), colour)
 else:
  _box(Vector3(0, 1.2, 0), Vector3(2.7, 1.6, 6.0), colour)
  for x in [-1.45, 1.45]:
   for z in [-1.8, 1.8]:
    var wheel := MeshInstance3D.new()
    var cylinder := CylinderMesh.new()
    cylinder.top_radius = 0.6
    cylinder.bottom_radius = 0.6
    cylinder.height = 0.4
    wheel.mesh = cylinder
    wheel.rotation.z = PI / 2
    wheel.position = Vector3(x, 0.6, z)
    var mat := StandardMaterial3D.new()
    mat.albedo_color = Color(0.04, 0.045, 0.05)
    wheel.material_override = mat
    add_child(wheel)
  if kind == "radar":
   _dish = Node3D.new()
   add_child(_dish)
   var panel := _box(Vector3(0, 3.0, 0), Vector3(3.2, 1.8, 0.2), Color(0.32, 0.38, 0.37))
   remove_child(panel)
   _dish.add_child(panel)
  elif kind in ["artillery", "mlrs", "sam", "mech"]:
   _box(Vector3(0, 2.2, 1.5), Vector3(0.4, 0.4, 5.5) if kind == "artillery" else Vector3(1.7, 0.8, 2.8), colour.lightened(0.08))

func _box(at: Vector3, dimensions: Vector3, colour: Color) -> MeshInstance3D:
 var node := MeshInstance3D.new()
 var mesh := BoxMesh.new()
 mesh.size = dimensions
 node.mesh = mesh
 var mat := StandardMaterial3D.new()
 mat.albedo_color = colour
 mat.roughness = 0.85
 node.material_override = mat
 node.position = at
 add_child(node)
 return node

func _physics_process(dt: float) -> void:
 if hp <= 0.0 or not sim.started: return
 if _dish: _dish.rotation.y += dt * 1.5
 _cool -= dt
 _scan -= dt
 var ground := sim.terrain.data.get_height(global_position)
 if is_nan(ground): return
 var height := 120.0 if kind.begins_with("drone") else (75.0 if airborne() else 0.0)
 if kind != "drone_kamikaze" or goal == Vector3.INF:
  global_position.y = lerpf(global_position.y, ground + height, minf(dt * 0.8, 1.0)) if airborne() else ground
 if goal != Vector3.INF and kind != "drone_kamikaze":
  var to := goal - global_position
  to.y = 0
  var speed := 28.0 if airborne() else 7.0
  if to.length() > 8.0:
   global_position += to.normalized() * minf(speed * dt, to.length())
   rotation.y = lerp_angle(rotation.y, atan2(to.x, to.z), minf(dt * 2.0, 1.0))
  elif kind != "drone_kamikaze":
   goal = Vector3.INF
 if _scan <= 0.0:
  _scan = 0.75
  _observe()
  if kind == "sam": _air_defence()
  elif kind == "logistics": _resupply()
 if kind in ["artillery", "mlrs"] and ammo > 0 and _cool <= 0.0: _indirect()
 elif kind == "drone_kamikaze" and ammo > 0: _suicide(dt)
 elif kind in ["mech", "engineer"] and ammo > 0 and _cool <= 0.0: _direct_fire()

func _observe() -> void:
 var range_m := 4500.0 if kind == "radar" else (2400.0 if kind == "drone_recon" else 500.0)
 range_m *= 0.8 + intelligence * 0.5
 var eye := global_position + Vector3(0, 3, 0)
 if kind == "radar":
  for aircraft in sim.air:
   if is_instance_valid(aircraft) and aircraft.side != side and aircraft.hp > 0.0 and eye.distance_to(aircraft.global_position) < range_m:
    sim.intel[side][aircraft] = [aircraft.global_position, sim.time, 20.0]
  for unit in sim.support_units:
   if unit.side != side and unit.alive() and unit.airborne() and eye.distance_to(unit.global_position) < range_m:
    sim.intel[side][unit] = [unit.global_position, sim.time, 15.0]
  return
 for squad in sim.squads:
  if squad.side != side and not squad.alive().is_empty():
   var p := squad.centre()
   if eye.distance_to(p) < range_m and sim.line_of_sight(eye, p + Vector3(0, 1.5, 0)):
    sim.intel[side][squad] = [p, sim.time, 5.0 if kind == "drone_recon" else 20.0]
 for unit in sim.support_units:
  if unit.side != side and unit.alive() and eye.distance_to(unit.global_position) < range_m and sim.line_of_sight(eye, unit.global_position + Vector3(0, 1.5, 0)):
   sim.intel[side][unit] = [unit.global_position, sim.time, 8.0]
 for tank in sim.tanks:
  if tank.side != side and tank.alive() and eye.distance_to(tank.global_position) < range_m and sim.line_of_sight(eye, tank.global_position + Vector3(0, 2, 0)):
   sim.intel[side][tank] = [tank.global_position, sim.time, 8.0]

func _known_target() -> Vector3:
 var best := Vector3.INF
 var distance := float(SPECS.get(kind, ["", 1000])[1])
 for unit in sim.intel[side]:
  var contact: Array = sim.intel[side][unit]
  if sim.time - float(contact[1]) > 12.0: continue
  var p: Vector3 = contact[0]
  if global_position.distance_to(p) < distance:
   distance = global_position.distance_to(p)
   best = p
 return best

func _indirect() -> void:
 var target := _manual_target if _manual_target != Vector3.INF else (_known_target() if ai else Vector3.INF)
 if target == Vector3.INF or global_position.distance_to(target) > float(SPECS[kind][1]): return
 var count := mini(ammo, 4 if kind == "mlrs" else 1)
 ammo -= count
 _cool = float(SPECS[kind][2])
 for i in count:
  var p := target + Vector3(randf_range(-16, 16), 0, randf_range(-16, 16))
  p.y = sim.terrain.data.get_height(p)
  if is_nan(p.y): continue
  var flight := maxf(1.5, global_position.distance_to(p) / 300.0) + i * 0.25
  sim.fx._flash(global_position + Vector3(0, 2.6, 3))
  sim.get_tree().create_timer(flight).timeout.connect(_impact.bind(p))
 _shots += count

func _impact(p: Vector3) -> void:
 sim.fx.explosion(p, 1.8 if kind == "artillery" else 1.6)
 sim.blast(p, 16.0, float(SPECS[kind][4]))
 for tank in sim.tanks:
  if tank.alive() and tank.global_position.distance_to(p) < 12.0: tank.damage(60.0)
 sim.log_event("impacto de " + String(SPECS[kind][0]).to_lower())

func _air_defence() -> void:
 if ammo <= 0 or _cool > 0.0: return
 var targets: Array = sim.air.duplicate()
 targets.append_array(sim.support_units.filter(func(u): return u.airborne()))
 for aircraft in targets:
  if not is_instance_valid(aircraft) or aircraft.side == side or aircraft.hp <= 0.0: continue
  if global_position.distance_to(aircraft.global_position) > 2600.0: continue
  if not sim.line_of_sight(global_position + Vector3(0, 3, 0), aircraft.global_position): continue
  ammo -= 1
  _cool = 5.0
  var muzzle := global_position + Vector3(0, 3.0, 0)
  AirMissile.fire(sim, side, "sam", muzzle, (aircraft.global_position - muzzle).normalized(), 80.0, aircraft, Vector3.INF)
  break

func _air_hit(aircraft) -> void:
 if is_instance_valid(aircraft) and aircraft.hp > 0.0: aircraft.damage(80.0, global_position)

func _suicide(dt: float) -> void:
 if goal == Vector3.INF:
  if ai: goal = _known_target()
  return
 var target := goal
 target.y = sim.terrain.data.get_height(target) + 1.0
 var to := target - global_position
 global_position += to.normalized() * minf(48.0 * dt, to.length())
 if to.length() < 5.0:
  ammo = 0
  _spent = true
  sim.fx.explosion(target, 1.6)
  sim.blast(target, 12.0, 150.0)
  for tank in sim.tanks:
   if tank.alive() and tank.global_position.distance_to(target) < 8.0: tank.damage(140.0)
  damage(200.0)

func _direct_fire() -> void:
 var enemy := sim.enemies_near(side, global_position, 350.0)
 if enemy.is_empty(): return
 var man: Soldier = enemy[0]
 if not sim.line_of_sight(global_position + Vector3(0, 2, 0), man.eye()): return
 ammo -= 1
 _cool = 2.0
 sim.fx._tracer(global_position + Vector3(0, 2, 0), man.eye())
 if randf() < 0.4: man.hit(25.0, Vector3.ZERO, true)

func _resupply() -> void:
 if _cool > 0.0: return
 _cool = 10.0
 for squad in sim.squads:
  if squad.side == side and squad.centre().distance_to(global_position) < 100.0:
   for man in squad.alive(): man.reserve = mini(man.reserve + 5, 120)
 for unit in sim.support_units:
  if unit.side == side and unit != self and unit.global_position.distance_to(global_position) < 100.0 and SPECS.has(unit.kind):
   unit.ammo = mini(unit.ammo + 1, int(SPECS[unit.kind][3]))

func damage(amount: float, _from := Vector3.INF) -> void:
 if hp <= 0.0: return
 hp = maxf(0.0, hp - amount)
 if hp <= 0.0:
  sim.fx.explosion(global_position, 0.8)
  WarModel.paint(self, Color(0.05, 0.05, 0.045))
  if airborne(): global_position.y = sim.terrain.data.get_height(global_position)

