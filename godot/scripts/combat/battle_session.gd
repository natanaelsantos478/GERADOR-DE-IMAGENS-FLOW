class_name BattleSession
extends Node
## Owns campaign result delivery. A closed window is an interruption, never a fabricated win.
var sim: CombatSim
var meta := {}
var session := ""
var result_path := ""
var finished := false
var _clock := 0.0
var _score := [0.0, 0.0]
var _status: Label
var _panel: CanvasLayer
var _return: Button
var _reason := ""
var _winner := -1

func setup(world: CombatSim, data: Dictionary, args: Dictionary) -> void:
 sim = world
 meta = data
 session = String(args.get("session", ""))
 result_path = String(args.get("result", ""))
 if session == "": return
 if sim._hud: sim._hud.hide()
 get_tree().auto_accept_quit = false
 _panel = CanvasLayer.new()
 _panel.layer = 30
 add_child(_panel)
 var box := HBoxContainer.new()
 box.position = Vector2(22, 18)
 box.add_theme_constant_override("separation", 16)
 _panel.add_child(box)
 _status = Label.new()
 _status.add_theme_font_size_override("font_size", 18)
 _status.add_theme_color_override("font_outline_color", Color.BLACK)
 _status.add_theme_constant_override("outline_size", 6)
 box.add_child(_status)
 var pause := Button.new()
 pause.text = "Pausar / retomar"
 pause.pressed.connect(func(): get_tree().paused = not get_tree().paused)
 box.add_child(pause)
 _return = Button.new()
 _return.text = "Retirar e voltar à campanha"
 _return.pressed.connect(func(): _finish(1, "Retirada da força do jogador"))
 box.add_child(_return)
 process_mode = Node.PROCESS_MODE_ALWAYS
 _write("interrupted", -1, "Batalha ainda não concluída")

func _notification(what: int) -> void:
 if what == NOTIFICATION_WM_CLOSE_REQUEST and session != "":
  if not finished: _write("interrupted", -1, "Janela fechada antes da conclusão")
  get_tree().quit()

func _process(dt: float) -> void:
 if _panel: _panel.visible = sim.commander.mode == Commander.Mode.COMMAND
 if session == "" or not sim.started or get_tree().paused or finished: return
 _clock += dt
 if _clock < 1.0: return
 var elapsed := _clock
 _clock = 0.0
 var forces := [0.0, 0.0]
 var original := [0.0, 0.0]
 for group in sim.native_groups:
  var size: int = group.made.size()
  for unit in group.made:
   forces[int(group.side)] += _health(unit)
  original[int(group.side)] += float(size)
 var centre: Vector3 = sim.homes[0].lerp(sim.homes[1], 0.5)
 var holding := [false, false]
 for squad in sim.squads:
  if not squad.alive().is_empty() and squad.centre().distance_to(centre) < 240.0: holding[squad.side] = true
 for tank in sim.tanks:
  if tank.alive() and tank.global_position.distance_to(centre) < 240.0: holding[tank.side] = true
 for side in 2:
  if holding[side] and not holding[1-side]: _score[side] += elapsed
 _status.text = "COMANDO  •  %02d:%02d  •  Objetivo %d / %d" % [int(sim.time) / 60, int(sim.time) % 60, int(_score[0]), int(_score[1])]
 if sim.time > 20.0:
  if original[0] > 0.0 and forces[0] / original[0] < 0.08: _finish(1, "Força do jogador neutralizada")
  elif original[1] > 0.0 and forces[1] / original[1] < 0.08: _finish(0, "Força inimiga neutralizada")
  elif absf(_score[0] - _score[1]) >= 100.0: _finish(0 if _score[0] > _score[1] else 1, "Controle do objetivo")
  elif sim.time >= 1800.0: _finish(0 if forces[0] > forces[1] * 1.1 else (1 if forces[1] > forces[0] * 1.1 else -1), "Limite de tempo")

func _health(unit) -> float:
 if not is_instance_valid(unit): return 0.0
 if unit is Squad: return float(unit.alive().size()) / maxf(1.0, float(unit.members.size()))
 if unit is AirWing: return float(unit.count) / maxf(1.0, float(unit.get_meta("initial_count", unit.count)))
 return clampf(unit.hp / (160.0 if unit is Tank else 100.0), 0.0, 1.0)

func _finish(winner: int, reason: String) -> void:
 if finished: return
 finished = true
 _winner = winner
 _reason = reason
 _write("finished", winner, reason)
 get_tree().paused = false
 get_tree().quit()

func _write(outcome: String, winner: int, reason: String) -> void:
 if result_path == "": return
 var rows := []
 var battle: Dictionary = meta.get("battle", {})
 for side in battle.get("sides", []):
  for entry in side.get("squads", []):
   var count: int = int(entry.count)
   var used := 0
   var survivors := 0.0
   var morale := 0.0
   var groups := 0
   for group in sim.native_groups:
    if String(group.entry.get("ref", "")) != String(entry.ref): continue
    for unit in group.made:
     var n: int = int(unit.get_meta("initial_count", 1)) if unit is AirWing else 1
     used += n
     survivors += _health(unit) * n
     if unit is Squad: morale += unit.average("morale")
     else: morale += float(entry.get("morale", 1.0))
     groups += 1
   survivors += maxi(0, count - used)
   rows.append({"ref":entry.ref, "strength":clampf(survivors / maxf(1.0, count), 0.0, 1.0), "morale":clampf(morale / groups if groups > 0 else float(entry.get("morale", 1.0)), 0.0, 1.0), "fatigue":clampf(sim.time / 3600.0, 0.0, 1.0)})
 var result := {"version":1,"session":session,"strategicBattleId":battle.get("strategicBattleId",""),"outcome":outcome,"winner":winner,"reason":reason,"squads":rows,"collateral":minf(1.0,float(sim.destroyed_buildings)/maxf(1.0,float(meta.get("buildingCount",1)))),"durationSeconds":sim.time,"craterCount":sim.crater_count,"destroyedBuildings":sim.destroyed_buildings}
 var temp := result_path + ".tmp"
 var file := FileAccess.open(temp, FileAccess.WRITE)
 if file == null:
  push_error("Não foi possível salvar o resultado da batalha")
  return
 file.store_string(JSON.stringify(result))
 file.close()
 DirAccess.rename_absolute(temp, result_path)

