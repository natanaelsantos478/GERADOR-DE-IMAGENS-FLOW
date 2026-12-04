class_name AirWing
extends RefCounted
## A flight of fighter-bombers based off the field: each order sends one jet on a low pass that drops its bomb on the
## point; the jet is back and ready again REARM seconds later. The AI side (or a wing given back with G) strikes the
## enemy units its side knows of by itself.

const REARM := 90.0

var model_key := ""
var side := 0
var sim: CombatSim
var name := "Caças"
var count := 1
var ready := 1
var start_at_airport := false
var ai := false
var home := Vector3.ZERO            # where the wing is shown on the field (its marker)
var from_dir := Vector3.BACK        # the jets come in from the own rear
var _back: Array[float] = []        # times jets get ready again
var _ai_t := 0.0


func alive() -> bool:
	return count > 0


func strike(p: Vector3) -> bool:
	if ready <= 0:
		return false
	ready -= 1
	_back.append(sim.time + REARM)
	var aircraft := sim._launch(side, true, p, from_dir, model_key)
	aircraft.wing = self
	return true


## One jet of the flight for the player to fly (Commander T); null if none is ready.
func launch_pilot() -> Aircraft:
	if ready <= 0:
		return null
	ready -= 1
	_back.append(sim.time + REARM)
	var a := Aircraft.new()
	sim.add_child(a)
	a.pick_key = model_key
	if start_at_airport and side == sim.player_side and not sim.airfield.is_empty():
		a.setup_runway_jet(side, sim, sim.airfield)
	else:
		a.setup_pilot_jet(side, sim, home, -from_dir.normalized())
	a.wing = self
	sim.air.append(a)
	sim.log_event("caça pilotado (%s)" % name)
	return a


func status() -> String:
	var s := "%d de %d prontos" % [ready, count]
	if not _back.is_empty():
		s += " · próximo em %d s" % ceili(_back.min() - sim.time)
	return s + (" · IA" if ai else "")


func think(_dt: float) -> void:
	for i in range(_back.size() - 1, -1, -1):
		if sim.time >= _back[i]:
			_back.remove_at(i)
			ready = mini(ready + 1, count)
	if ai and ready > 0 and sim.time >= _ai_t:
		_ai_t = sim.time + 60.0 / maxf(sim.air_rate, 0.1) * randf_range(0.6, 1.2) / maxf(1.0, count / 2.0)
		var k := sim.air_task(side, home)
		if k != Vector3.INF:
			strike(k)


func lose_aircraft() -> void:
	count = maxi(0, count - 1)
	if not _back.is_empty(): _back.pop_front()
	ready = mini(ready, count)
