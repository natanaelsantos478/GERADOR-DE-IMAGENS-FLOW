class_name CombatFx
extends Node3D
## Gunfire and explosions: muzzle flash (light + sprite), tracers, dust at impacts, 3D sound delayed by the speed of
## sound, explosions with a flipbook fireball, lingering smoke, a dust ring, flying earth and a crater decal.
## Sprites are artists' flipbooks / variant atlases from assets/fx (Unity Labs + Kenney, CC0, see LICENSES.md).
## Materials, meshes and process materials are shared (static cache), so each effect is only a GPUParticles3D node.

const SOUND_SPEED := 343.0
const TRACER_SPEED := 800.0
const FX_DIR := "res://assets/fx/"
## key -> [texture, h_frames, v_frames, additive, shaded, proximity fade]
const SHEETS := {
	"boom": ["explosion02_5x5.png", 5, 5, false, false, true],
	"flame": ["flame02_16x4.png", 16, 4, false, false, false],
	"smoke": ["kenney_black_smoke_4x4.png", 4, 4, false, true, true],
	"puff": ["kenney_white_puff_4x4.png", 4, 4, false, true, true],
	"chunk": ["", 1, 1, false, true, false],
}

static var _mats := {}
static var _meshes := {}
static var _procs := {}
static var _soft_tex: Texture2D

var camera: Camera3D
var shake := 0.0
var _rifle: AudioStream
var _boom_s: AudioStream
var _boom_l: AudioStream
var _flash_mats: Array[StandardMaterial3D] = []
var _flash_mesh: QuadMesh
var _tracer_mat: StandardMaterial3D
var _soft: Texture2D   # also used by callers of WarModel.burn
var _crater_tex: Texture2D
var _lights: Array[OmniLight3D] = []
var _boom_light: OmniLight3D
var _boom_tw: Tween
var _audio: Array[AudioStreamPlayer3D] = []
var _li := 0
var _ai := 0


func _ready() -> void:
	_rifle = load("res://assets/audio/rifle_burst.ogg")
	_boom_s = load("res://assets/audio/explosion_small.ogg")
	_boom_l = load("res://assets/audio/explosion_large.ogg")
	# Muzzle flash: one shared quad, one material per frame of Kenney's flash atlas (3x3), picked at random.
	var flash_tex: Texture2D = load(FX_DIR + "kenney_flash_3x3.png")
	for i in 9:
		var m := StandardMaterial3D.new()
		m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
		m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		m.billboard_mode = BaseMaterial3D.BILLBOARD_ENABLED
		m.albedo_color = Color(1.0, 0.8, 0.5)
		m.albedo_texture = flash_tex
		m.uv1_scale = Vector3(1.0 / 3.0, 1.0 / 3.0, 1.0)
		m.uv1_offset = Vector3((i % 3) / 3.0, floorf(i / 3.0) / 3.0, 0.0)
		_flash_mats.append(m)
	_flash_mesh = QuadMesh.new()
	_flash_mesh.size = Vector2(0.7, 0.7)
	_tracer_mat = StandardMaterial3D.new()
	_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_tracer_mat.albedo_color = Color(1.0, 0.55, 0.2)
	_tracer_mat.emission_enabled = true
	_tracer_mat.emission = Color(1.0, 0.5, 0.15)
	_tracer_mat.emission_energy_multiplier = 6.0
	_soft = soft()
	_crater_tex = _make_crater()
	for i in 6:
		var l := OmniLight3D.new()
		l.light_color = Color(1.0, 0.7, 0.35)
		l.omni_range = 7.0
		l.visible = false
		add_child(l)
		_lights.append(l)
	_boom_light = OmniLight3D.new()
	_boom_light.light_color = Color(1.0, 0.6, 0.3)
	_boom_light.visible = false
	add_child(_boom_light)
	for i in 24:
		var a := AudioStreamPlayer3D.new()
		a.unit_size = 25.0
		a.max_distance = 2500.0
		a.attenuation_filter_cutoff_hz = 6000.0
		add_child(a)
		_audio.append(a)


func _process(dt: float) -> void:
	if camera and shake > 0.0:
		shake = maxf(0.0, shake - dt * 1.5)
		camera.h_offset = randf_range(-1, 1) * shake * 0.25
		camera.v_offset = randf_range(-1, 1) * shake * 0.25


## A burst of `rounds` from shooter to target: flash per round, one tracer, dust where the rounds land.
func shot(shooter: Soldier, target: Soldier, rounds: int) -> void:
	var muzzle := shooter.eye() + (target.eye() - shooter.eye()).normalized() * 0.7 - Vector3(0, 0.15, 0)
	for k in rounds:
		get_tree().create_timer(k * 0.09).timeout.connect(_flash.bind(muzzle))
	_tracer(muzzle, target.eye() + Vector3(randf_range(-1, 1), randf_range(-0.6, 0.3), randf_range(-1, 1)))
	for k in rounds:
		var miss := target.global_position + Vector3(randf_range(-2.5, 2.5), 0, randf_range(-2.5, 2.5))
		var delay := muzzle.distance_to(miss) / TRACER_SPEED + k * 0.09
		get_tree().create_timer(delay).timeout.connect(_dust.bind(miss, 0.35))
	_sound(_rifle, muzzle, randf_range(0.9, 1.1), -4.0)


## Suppressive burst at a spot (no visible target): flashes, one tracer, dust around the spot.
func shot_area(shooter: Soldier, at: Vector3, rounds: int) -> void:
	var muzzle := shooter.eye() + (at + Vector3(0, 1.0, 0) - shooter.eye()).normalized() * 0.7 - Vector3(0, 0.15, 0)
	for k in rounds:
		get_tree().create_timer(k * 0.09).timeout.connect(_flash.bind(muzzle))
	_tracer(muzzle, at + Vector3(randf_range(-4, 4), randf_range(0.5, 1.5), randf_range(-4, 4)))
	for k in rounds:
		var miss := at + Vector3(randf_range(-5, 5), 0, randf_range(-5, 5))
		get_tree().create_timer(muzzle.distance_to(miss) / TRACER_SPEED + k * 0.09).timeout.connect(_dust.bind(miss, 0.35))
	_sound(_rifle, muzzle, randf_range(0.85, 1.0), -3.0)


func _flash(p: Vector3) -> void:
	var l := _lights[_li]
	_li = (_li + 1) % _lights.size()
	l.global_position = p
	l.light_energy = 2.5
	l.visible = true
	var q := MeshInstance3D.new()
	q.mesh = _flash_mesh
	q.material_override = _flash_mats[randi() % _flash_mats.size()]
	q.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(q)
	q.global_position = p
	q.scale = Vector3.ONE * randf_range(0.8, 1.25)
	get_tree().create_timer(0.05).timeout.connect(func():
		l.visible = false
		q.queue_free())


func _tracer(a: Vector3, b: Vector3) -> void:
	var t := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = Vector3(0.05, 0.05, 2.0)
	t.mesh = bm
	t.material_override = _tracer_mat
	t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(t)
	t.global_position = a
	t.look_at(b, Vector3.UP)
	var tw := create_tween()
	tw.tween_property(t, "global_position", b, a.distance_to(b) / TRACER_SPEED)
	tw.tween_callback(t.queue_free)


## Bullet impact: two or three of Kenney's puffs (random variant), tinted earth.
func _dust(p: Vector3, size: float) -> void:
	_spawn(self, p + Vector3(0, 0.3, 0), "puff", {"amount": 3, "life": 1.4, "scale": Vector2(2.2, 3.4) * size,
		"grow": 1.8, "colour": Color(0.55, 0.47, 0.37, 0.75), "speed": Vector2(0.5, 2.0), "spread": 40.0,
		"gravity": Vector3(0, -0.6, 0), "variant": true})


## Mortar / shell / bomb: one short light, the Explosion02 flipbook (fireball turning into black smoke), smoke that
## lingers, a dust ring, flying earth and a crater; damage handled by CombatSim. `size` 0.3 = tank-gun muzzle blast.
func explosion(p: Vector3, size := 1.0) -> void:
	var s := size
	_boom_light.global_position = p + Vector3(0, 2, 0)
	_boom_light.omni_range = 35.0 * s
	_boom_light.light_energy = 10.0
	_boom_light.visible = true
	if _boom_tw:
		_boom_tw.kill()
	_boom_tw = create_tween()
	_boom_tw.tween_property(_boom_light, "light_energy", 0.0, 0.3)
	_boom_tw.tween_callback(_boom_light.hide)
	# the fireball fills only ~40 % of each flipbook cell, hence the big quads
	_spawn(self, p + Vector3(0, 2.4 * s, 0), "boom", {"amount": 1 if s < 0.6 else 3, "life": 1.6 + 0.5 * s,
		"scale": Vector2(6.5, 8.5) * s, "colour": Color(1, 1, 1, 1), "speed": Vector2(0.5, 2.0) * s, "spread": 70.0,
		"gravity": Vector3(0, 1.0, 0), "radius": 1.4 * s, "anim": 1.0, "fade_at": 0.8})
	if s < 0.6:
		_spawn(self, p, "puff", {"amount": 3, "life": 3.0, "scale": Vector2(2.0, 3.0), "grow": 2.0,
			"colour": Color(0.7, 0.68, 0.64, 0.7), "speed": Vector2(0.5, 1.5), "spread": 60.0,
			"gravity": Vector3(0.2, 0.3, 0), "variant": true, "fade_in": true})
	else:
		_spawn(self, p + Vector3(0, 3.0 * s, 0), "smoke", {"amount": mini(5 + int(3 * s), 12), "life": 8.0 + 2.0 * s,
			"scale": Vector2(3.5, 5.0) * s, "grow": 2.4, "colour": Color(0.32, 0.3, 0.28, 0.95),
			"speed": Vector2(1.2, 3.2) * sqrt(s), "spread": 30.0, "gravity": Vector3(0.35, 0.3, 0), "radius": 1.5 * s,
			"variant": true, "fade_in": true, "fade_at": 0.45})
		_spawn(self, p + Vector3(0, 0.8, 0), "puff", {"amount": 7, "life": 4.0, "scale": Vector2(2.5, 3.5) * s,
			"grow": 2.0, "colour": Color(0.66, 0.57, 0.45, 0.95), "speed": Vector2(5.0, 10.0) * sqrt(s), "spread": 88.0,
			"gravity": Vector3(0, -0.6, 0), "damping": 4.0, "variant": true, "fade_at": 0.4})
		_spawn(self, p, "chunk", {"amount": mini(14 + int(10 * s), 40), "life": 1.8, "scale": Vector2(0.25, 0.45) * s,
			"colour": Color(0.25, 0.2, 0.15, 1.0), "speed": Vector2(8.0, 20.0), "spread": 45.0,
			"gravity": Vector3(0, -9.8, 0), "fade_at": 0.85})
		var d := Decal.new()
		d.texture_albedo = _crater_tex
		d.size = Vector3(5.0, 3.0, 5.0) * s
		d.cull_mask = 1 << 19   # ground only
		add_child(d)
		d.global_position = p
	var delay := 0.0 if camera == null else camera.global_position.distance_to(p) / SOUND_SPEED
	get_tree().create_timer(delay).timeout.connect(_sound.bind(_boom_l if s > 1.2 else _boom_s, p, randf_range(0.85, 1.05), 4.0))
	if camera:
		shake = maxf(shake, clampf(1.0 - camera.global_position.distance_to(p) / 200.0, 0.0, 1.0) * s)


## A GPUParticles3D from one of the SHEETS. Options: amount, life, scale (Vector2 metres), colour, speed (Vector2),
## spread, gravity, dir, radius, damping, grow (end/start size), anim (flipbook plays this many times per life),
## variant (random still frame of an atlas), fade_in, fade_at (when the fade-out starts), loop (keep emitting).
## Process materials are cached by their options, so repeated effects build nothing new.
static func _spawn(parent: Node3D, at: Vector3, key: String, o: Dictionary) -> GPUParticles3D:
	var gp := GPUParticles3D.new()
	var loop: bool = o.get("loop", false)
	gp.amount = o.amount
	gp.lifetime = o.life
	gp.one_shot = not loop
	gp.explosiveness = 0.0 if loop else 0.9
	gp.randomness = 0.3 if loop else 0.0
	gp.process_material = _proc(o)
	gp.draw_pass_1 = _mesh(key)
	gp.draw_order = GPUParticles3D.DRAW_ORDER_VIEW_DEPTH
	gp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	gp.visibility_aabb = AABB(Vector3(-25, -5, -25), Vector3(50, 60, 50))
	parent.add_child(gp)
	if loop:
		gp.position = at   # wreck fires sit on (and are freed with) their vehicle
	else:
		gp.global_position = at
	gp.emitting = true
	if not loop:
		gp.finished.connect(gp.queue_free)
	return gp


static func _proc(o: Dictionary) -> ParticleProcessMaterial:
	var h := o.hash()
	if _procs.has(h):
		return _procs[h]
	var pm := ParticleProcessMaterial.new()
	pm.direction = o.get("dir", Vector3.UP)
	pm.spread = o.get("spread", 30.0)
	pm.initial_velocity_min = o.speed.x
	pm.initial_velocity_max = o.speed.y
	pm.gravity = o.get("gravity", Vector3.ZERO)
	var damp: float = o.get("damping", 1.0)
	pm.damping_min = damp * 0.5
	pm.damping_max = damp
	pm.scale_min = o.scale.x
	pm.scale_max = o.scale.y
	pm.angle_min = -180.0
	pm.angle_max = 180.0
	if o.has("radius"):
		pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
		pm.emission_sphere_radius = o.radius
	if o.has("grow"):
		var c := Curve.new()
		c.max_value = maxf(1.0, o.grow)
		c.add_point(Vector2(0, 1.0))
		c.add_point(Vector2(1, o.grow), 0.0, 0.0)
		var ct := CurveTexture.new()
		ct.curve = c
		pm.scale_curve = ct
	if o.has("anim"):
		pm.anim_speed_min = o.anim
		pm.anim_speed_max = o.anim
	elif o.get("variant", false):
		pm.anim_offset_min = 0.0
		pm.anim_offset_max = 0.999
	var col: Color = o.colour
	var clear := Color(col.r, col.g, col.b, 0.0)
	var g := Gradient.new()
	g.set_color(0, clear if o.get("fade_in", false) else col)
	g.set_color(1, clear)
	if o.get("fade_in", false):
		g.add_point(0.12, col)
	g.add_point(o.get("fade_at", 0.55), col)
	var gt := GradientTexture1D.new()
	gt.gradient = g
	pm.color_ramp = gt
	_procs[h] = pm
	return pm


static func _mesh(key: String) -> QuadMesh:
	if _meshes.has(key):
		return _meshes[key]
	var spec: Array = SHEETS[key]
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_PER_PIXEL if spec[4] else BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD if spec[3] else BaseMaterial3D.BLEND_MODE_MIX
	m.billboard_mode = BaseMaterial3D.BILLBOARD_PARTICLES
	m.billboard_keep_scale = true   # per-particle scale (scale_min/max, scale_curve) sizes the 1 m quad
	m.vertex_color_use_as_albedo = true
	m.albedo_texture = soft() if spec[0] == "" else load(FX_DIR + spec[0])
	m.particles_anim_h_frames = spec[1]
	m.particles_anim_v_frames = spec[2]
	m.particles_anim_loop = key == "flame"
	if spec[5]:
		m.proximity_fade_enabled = true
		m.proximity_fade_distance = 1.5
	if spec[4]:
		m.roughness = 1.0
		m.disable_receive_shadows = true
	var q := QuadMesh.new()
	var tex: Texture2D = m.albedo_texture
	var cell := Vector2(tex.get_width() / float(spec[1]), tex.get_height() / float(spec[2]))
	q.size = Vector2(cell.x / cell.y, 1.0) if cell.y > cell.x else Vector2(1.0, cell.y / cell.x)
	q.material = m
	_mats[key] = m
	_meshes[key] = q
	return q


## Round soft dot for debris chunks (and the old WarModel.burn signature).
static func soft() -> Texture2D:
	if _soft_tex:
		return _soft_tex
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1))
	g.set_color(1, Color(1, 1, 1, 0))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(1.0, 0.5)
	gt.width = 64
	gt.height = 64
	_soft_tex = gt
	return gt


func _sound(stream: AudioStream, p: Vector3, pitch: float, db: float) -> void:
	var a := _audio[_ai]
	_ai = (_ai + 1) % _audio.size()
	a.stream = stream
	a.global_position = p
	a.pitch_scale = pitch
	a.volume_db = db
	a.play()


## Dark scorched ring with a lighter centre of thrown earth.
static func _make_crater() -> Texture2D:
	var n := 128
	var img := Image.create_empty(n, n, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = 5
	for y in n:
		for x in n:
			var d := Vector2(x - n / 2.0, y - n / 2.0).length() / (n / 2.0)
			var jitter := rng.randf_range(-0.08, 0.08)
			var a := clampf(1.0 - (d + jitter), 0.0, 1.0)
			var c := Color(0.08, 0.07, 0.06).lerp(Color(0.28, 0.22, 0.16), clampf(1.0 - d * 1.8, 0, 1))
			img.set_pixel(x, y, Color(c.r, c.g, c.b, pow(a, 0.6)))
	return ImageTexture.create_from_image(img)
