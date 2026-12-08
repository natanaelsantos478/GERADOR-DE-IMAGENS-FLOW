class_name AirMissile
extends Node3D
## A missile or rocket fired from an aircraft, on bohmerang's models (Missile & Bomb Collection): it speeds up, leaves
## a smoke trail and, when guided, homes on its target (a tank) with a limited turn rate; unguided it flies at the
## point. On impact: an explosion, damage to the tanks near and the blast for the men.
## Also the aircraft cannon's tracer (`tracer`), bright enough to be seen from the air.

const PATH := "res://assets/vehicles/bohmerang/missiles.glb"
## kind: [node name in the collection, length m, top speed m/s, turn rate rad/s, damage, blast radius]
const KINDS := {
	"sam": ["AGM-114 Hellfire_15", 2.2, 400.0, 2.0, 90.0, 10.0],
	"maverick": ["AGM-65 Maverick_4", 2.5, 330.0, 1.4, 140.0, 10.0],
	"kh29": ["Kh-29_2", 3.9, 330.0, 1.2, 160.0, 12.0],
	"hellfire": ["AGM-114 Hellfire_15", 1.6, 260.0, 2.2, 120.0, 7.0],
	"rocket": ["TY-90_13", 1.4, 280.0, 0.0, 60.0, 7.0],
}
# the collection's meshes lie along -y (nose) in their own frame: turned so the nose is +z
const FRAME := Basis(Vector3(1, 0, 0), Vector3(0, 0, -1), Vector3(0, 1, 0))
static var _meshes := {}
static var _tracer_mat: StandardMaterial3D
static var _tracer_mesh: BoxMesh
static var _enemy_mat: StandardMaterial3D
static var _flame_mat: StandardMaterial3D

var sim: CombatSim
var side := 0
var target: Node3D                   # homes on it while it lives (guided)
var aim := Vector3.INF               # or flies at this point
var vel := Vector3.ZERO
var top := 300.0
var turn := 0.0
var power := 100.0
var radius := 8.0
var _life := 0.0
var by_player := false              # fired by the player's own aircraft: what it hits shows its health
var _trail: GPUParticles3D


static func fire(world: CombatSim, s: int, kind: String, at: Vector3, dir: Vector3, speed: float, tgt: Node3D, point: Vector3) -> AirMissile:
	var k: Array = KINDS[kind]
	var m := AirMissile.new()
	m.sim = world
	m.side = s
	m.target = tgt
	m.aim = point
	m.top = k[2]
	m.turn = k[3]
	m.power = k[4]
	m.radius = k[5]
	m.vel = dir.normalized() * maxf(speed, 60.0)
	world.add_child(m)
	m.global_position = at
	m._build(kind)
	return m


func _build(kind: String) -> void:
	var k: Array = KINDS[kind]
	var mi := MeshInstance3D.new()
	var mesh := _mesh(k[0])
	if mesh:
		var box := mesh.get_aabb()
		var s := float(k[1]) / maxf(box.size.y, 0.001)
		var b := FRAME.scaled(Vector3.ONE * s)
		mi.mesh = mesh
		mi.transform = Transform3D(b, -(b * box.get_center()))
	add_child(mi)
	if _flame_mat == null:
		_flame_mat = StandardMaterial3D.new()
		_flame_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_flame_mat.albedo_color = Color(1.0, 0.75, 0.35)
		_flame_mat.emission_enabled = true
		_flame_mat.emission = Color(1.0, 0.6, 0.25)
		_flame_mat.emission_energy_multiplier = 6.0
	var fl := MeshInstance3D.new()
	var sm := SphereMesh.new()
	sm.radius = 0.25 * float(k[1]) / 2.5
	sm.height = sm.radius * 4.0
	fl.mesh = sm
	fl.material_override = _flame_mat
	fl.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	fl.position = Vector3(0, 0, -float(k[1]) * 0.55)
	add_child(fl)
	var light := OmniLight3D.new()
	light.light_color = Color(1.0, 0.65, 0.3)
	light.light_energy = 2.0
	light.omni_range = 12.0
	light.position = fl.position
	add_child(light)
	_trail = CombatFx._spawn(self, Vector3(0, 0, -float(k[1]) * 0.6), "smoke", {"amount": 60, "life": 2.5,
		"scale": Vector2(0.8, 1.2), "grow": 3.0, "colour": Color(0.85, 0.85, 0.85, 0.55), "speed": Vector2(0.2, 0.8),
		"spread": 180.0, "gravity": Vector3(0, 0.3, 0), "variant": true, "fade_in": false, "loop": true})
	_trail.explosiveness = 0.0
	_trail.randomness = 0.0
	_trail.visibility_aabb = AABB(Vector3(-400, -400, -400), Vector3(800, 800, 800))
	look_at(global_position + vel, Vector3.UP)
	rotate_object_local(Vector3.UP, PI)               # look_at points -z at the target; the nose is +z


static func _mesh(node_name: String) -> Mesh:
	if _meshes.has(node_name):
		return _meshes[node_name]
	var out: Mesh = null
	if ResourceLoader.exists(PATH):
		var sc: Node = (load(PATH) as PackedScene).instantiate()
		var n := sc.find_child(node_name, true, false)
		if n:
			for c in n.find_children("*", "MeshInstance3D", true, false):
				out = (c as MeshInstance3D).mesh
				break
		sc.free()
	_meshes[node_name] = out
	return out


func _physics_process(dt: float) -> void:
	_life += dt
	var to := Vector3.INF
	if target and is_instance_valid(target) and (not target.has_method("alive") or target.alive()):
		to = target.global_position + Vector3(0, 1.2, 0)
	elif aim != Vector3.INF:
		to = aim
	var spd := minf(top, vel.length() + 160.0 * dt)
	var dir := vel.normalized()
	if to != Vector3.INF and turn > 0.0 and _life > 0.25:
		var want := (to - global_position).normalized()
		var ang := dir.angle_to(want)
		if ang > 0.0001:
			var ax := dir.cross(want)
			if ax.length() > 0.0001:
				dir = dir.rotated(ax.normalized(), minf(ang, turn * dt))
	elif turn <= 0.0:
		dir = (dir + Vector3(0, -9.8 * dt / maxf(spd, 1.0), 0)).normalized()     # a rocket drops a little
	vel = dir * spd
	var step := vel * dt
	var from := global_position
	global_position += step
	if vel.length() > 1.0:
		look_at(global_position + vel, Vector3.UP)
		rotate_object_local(Vector3.UP, PI)
	# hits: the target (passed near it this step), or the ground
	if to != Vector3.INF and target and is_instance_valid(target):
		var seg := Geometry3D.get_closest_point_to_segment(to, from, global_position)
		if seg.distance_to(to) < 3.0:
			_hit(seg)
			return
	var g := sim.terrain.data.get_height(global_position)
	if not is_nan(g) and global_position.y <= g:
		_hit(Vector3(global_position.x, g, global_position.z))
		return
	if _life > 14.0:
		_hit(global_position)


func _hit(p: Vector3) -> void:
	if by_player:
		if is_instance_valid(target): sim.mark_struck(target)
		sim.mark_struck_near(p, radius, side)
	if is_instance_valid(target) and (target is Aircraft or target is SupportUnit): target.damage(power, global_position)
	sim.fx.explosion(p, 0.8 + power / 120.0)
	for t in sim.tanks:
		if t.side != side and t.alive():
			var d: float = t.global_position.distance_to(p)
			if d < radius:
				t.damage(power * (1.0 - d / radius * 0.6))
	sim.blast(p, radius, power)
	# the trail stays behind and thins out
	if _trail:
		var keep := _trail.global_transform
		remove_child(_trail)
		sim.add_child(_trail)
		_trail.global_transform = keep
		_trail.emitting = false
		get_tree().create_timer(_trail.lifetime + 0.2).timeout.connect(_trail.queue_free)
	queue_free()


## A cannon round's tracer: a long glowing streak from a to b at 1000 m/s.
static func tracer(parent: Node3D, a: Vector3, b: Vector3, incoming := false, speed := 1000.0) -> void:
	if _tracer_mat == null:
		_tracer_mat = StandardMaterial3D.new()
		_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_tracer_mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		_tracer_mat.albedo_color = Color(1.0, 0.7, 0.3)
		_tracer_mat.emission_enabled = true
		_tracer_mat.emission = Color(1.0, 0.6, 0.2)
		_tracer_mat.emission_energy_multiplier = 8.0
		_tracer_mesh = BoxMesh.new()
		_tracer_mesh.size = Vector3(0.22, 0.22, 9.0)
	var t := MeshInstance3D.new()
	t.mesh = _tracer_mesh
	if incoming and _enemy_mat == null:                 # fire coming at an aircraft: red, easy to trace back
		_enemy_mat = _tracer_mat.duplicate()
		_enemy_mat.albedo_color = Color(1.0, 0.2, 0.1)
		_enemy_mat.emission = Color(1.0, 0.12, 0.05)
	t.material_override = _enemy_mat if incoming else _tracer_mat
	if incoming:
		t.scale = Vector3(2.0, 2.0, 1.4)
	t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	parent.add_child(t)
	t.global_position = a
	if a.distance_to(b) > 0.1:
		t.look_at(b, Vector3.UP if absf((b - a).normalized().y) < 0.99 else Vector3.RIGHT)
	var tw := t.create_tween()
	tw.tween_property(t, "global_position", b, a.distance_to(b) / speed)
	tw.tween_callback(t.queue_free)
