class_name TankPlatoon
extends RefCounted
## Up to four tanks that fight as one unit (Total War style): the platoon looks for targets and shares them out, and
## moves in line abreast towards the enemy unit its side knows best, keeping its distance. A tank leaves the platoon
## and acts alone while the player orders or drives it, when it is the last one, or when it lost its place (Tank).

const SPACING := 30.0       # metres between tanks in line abreast
const KEEP := 260.0         # the platoon stops this far from the enemy and fights from there

var side := 0
var name := ""
var sim: CombatSim
var tanks: Array[Tank] = []
var _think_t := randf_range(0.0, 0.6)
var _goal := Vector3.INF


func alive() -> Array[Tank]:
	var out: Array[Tank] = []
	for t in tanks:
		if t.alive():
			out.append(t)
	return out


func centre() -> Vector3:
	var a := alive()
	if a.is_empty():
		return Vector3.ZERO
	var c := Vector3.ZERO
	for t in a:
		c += t.global_position
	return c / a.size()


func think(dt: float) -> void:
	_think_t -= dt
	if _think_t > 0.0:
		return
	_think_t = 0.6
	var a := alive().filter(func(t): return not t.detached)
	if a.is_empty():
		return
	var c := centre()
	var eye := c + Vector3(0, 2.6, 0)
	# enemy armour in sight (nearest first, a few sight lines), shared out one per tank
	var foes := []
	for t in sim.tanks:
		if t.side != side and t.alive() and t.global_position.distance_to(c) < 1500.0:
			foes.append(t)
	foes.sort_custom(func(p, q): return p.global_position.distance_squared_to(c) < q.global_position.distance_squared_to(c))
	var seen_tanks := []
	for t in foes.slice(0, 6):
		if sim.line_of_sight(eye, t.global_position + Vector3(0, 1.8, 0)):
			seen_tanks.append(t)
			sim.spot(side, t.platoon if t.platoon else t, t.global_position, 10.0)
	# enemy men in machine-gun reach that the platoon sees
	var men := sim.enemies_near(side, c, 350.0)
	men.sort_custom(func(p, q): return p.global_position.distance_squared_to(c) < q.global_position.distance_squared_to(c))
	var seen_men := []
	for m in men.slice(0, 10):
		if sim.line_of_sight(eye, m.eye()):
			seen_men.append(m)
			if seen_men.size() >= a.size():
				break
	for i in a.size():
		var tk: Tank = a[i]
		tk._foe = seen_tanks[i % seen_tanks.size()] if not seen_tanks.is_empty() else null
		tk._foe_seen = tk._foe != null
		tk._man = seen_men[i % seen_men.size()] if not seen_men.is_empty() else null
		tk._md = tk.global_position.distance_to(tk._man.global_position) if tk._man else 350.0
	# where to: the enemy unit the side knows best, else the enemy army; stop at KEEP from it
	var target := Vector3.INF
	if not seen_tanks.is_empty():
		target = seen_tanks[0].global_position
	elif not seen_men.is_empty():
		target = seen_men[0].global_position
	else:
		var best := INF
		for u in sim.intel[side].keys():
			var k: Array = sim.intel[side][u]
			var s := c.distance_to(k[0]) + (sim.time - float(k[1])) * 4.0 + float(k[2])
			if s < best:
				best = s
				target = k[0]
		if target == Vector3.INF:
			target = sim.enemy_guess(side)
	if target == Vector3.INF:
		return
	var dir := target - c
	dir.y = 0
	var dist := dir.length()
	if dist < 1.0:
		return
	dir /= dist
	var at := c if dist <= KEEP else c + dir * minf(dist - KEEP, 120.0)
	var right := dir.cross(Vector3.UP).normalized()
	for i in a.size():
		var p := at + right * (i - (a.size() - 1) * 0.5) * SPACING
		p.y = sim.terrain.data.get_height(p)
		a[i].slot = p
