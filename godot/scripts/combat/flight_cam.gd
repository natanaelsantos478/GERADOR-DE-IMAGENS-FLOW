class_name FlightCam
extends Control
## The pilot's camera and body: a chase camera that swings on a spring instead of being nailed to the jet, a field of view
## that opens with speed and afterburner, buffeting near the speed of sound, a shock ring when it is
## crossed (with the thump and a flash), and G-load: the picture greys to a tunnel under hard pulls and reddens under
## negative G. Mach and G are shown at the bottom.

const SOUND := 343.0
const GAME_G := 0.22          # the jet turns far harder than a real one: only this share of the load is felt
const VIGNETTE := """
shader_type canvas_item;
uniform float dark = 0.0;
uniform float red = 0.0;
uniform float flash = 0.0;
void fragment() {
	vec2 uv = UV - 0.5;
	float r = length(uv * vec2(1.0, 0.8)) * 1.7;
	float tunnel = smoothstep(1.2 - dark * 1.15, 1.4 - dark * 0.55, r) * clamp(dark * 1.5, 0.0, 1.0);
	float redout = smoothstep(0.25, 1.05, r) * red;
	float a = clamp(tunnel + redout * 0.85 + flash * 0.4, 0.0, 1.0);
	vec3 c = mix(vec3(0.0), vec3(0.6, 0.02, 0.02), clamp(redout / max(a, 0.001), 0.0, 1.0));
	COLOR = vec4(mix(c, vec3(1.0), flash), a);
}
"""

var g := 1.0                  # felt load factor, smoothed
var mach := 0.0
var burn := 0.0               # smoothed afterburner state 0..1

var _t := 0.0
var _prev := Vector3.ZERO
var _have_prev := false
var _dark := 0.0
var _red := 0.0
var _flash := 0.0
var _shake := 0.0
var _supersonic := false
var _off := Vector3.ZERO
var _look := Vector3.FORWARD
var _have_off := false
var _fov := 60.0
var _mat: ShaderMaterial
var _label: Label
var _boom: AudioStreamPlayer


func setup() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var rect := ColorRect.new()
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var sh := Shader.new()
	sh.code = VIGNETTE
	_mat = ShaderMaterial.new()
	_mat.shader = sh
	rect.material = _mat
	add_child(rect)
	_label = Label.new()
	_label.add_theme_font_size_override("font_size", 20)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 6)
	_label.set_anchors_and_offsets_preset(Control.PRESET_CENTER_BOTTOM)
	_label.offset_left = -170.0
	_label.offset_right = 170.0
	_label.offset_top = -96.0
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	add_child(_label)
	_boom = AudioStreamPlayer.new()
	_boom.stream = load("res://assets/audio/explosion_large.ogg")
	_boom.pitch_scale = 0.42
	_boom.volume_db = -2.0
	add_child(_boom)
	visible = false


## The chase position: the camera keeps its place relative to the jet on a spring, so a quick turn swings the view
## round the aircraft instead of snapping it.
func chase_pos(dt: float, a: Aircraft, look: Vector3) -> Vector3:
	var want_look := look.normalized()
	if not _have_off:
		_look = want_look
	else:
		_look = _look.slerp(want_look, 1.0 - exp(-dt * 11.0)).normalized()
	var dist := 32.0 + 6.0 * burn + 5.0 * clampf((a.speed - 110.0) / 300.0, 0.0, 1.0)
	var want := -_look * dist + Vector3(0, 7.0, 0)
	if not _have_off:
		_off = want
		_have_off = true
	else:
		_off = _off.lerp(want, 1.0 - exp(-dt * 8.0))
	return a.global_position + _off


func look_point(a: Aircraft) -> Vector3:
	return a.global_position + _look * 150.0


## The horizon leans a little with the aircraft's roll.
func up_vector(a: Aircraft) -> Vector3:
	return Vector3.UP.lerp(a.global_basis.y, 0.3).normalized()


func apply(dt: float, a: Aircraft, cam: Camera3D) -> void:
	dt = clampf(dt, 0.001, 0.1)
	visible = true
	_t += dt
	mach = a.speed / SOUND
	burn = move_toward(burn, 1.0 if a.burner else 0.0, dt * 2.5)
	# load factor from how the velocity changes, along the aircraft's own up
	var vel := a.global_basis.z * a.speed
	var raw := 1.0
	if _have_prev:
		raw = ((vel - _prev) / dt + Vector3(0, 9.8, 0)).dot(a.global_basis.y) / 9.8
	_prev = vel
	_have_prev = true
	var felt := 1.0 + (clampf(raw, -60.0, 60.0) - 1.0) * GAME_G
	g = lerpf(g, clampf(felt, -5.0, 11.0), 1.0 - exp(-dt * 3.5))
	if g > 5.0:
		_dark += dt * (g - 5.0) * 0.3
	else:
		_dark -= dt * 0.45
	if g < -1.0:
		_red += dt * (-1.0 - g) * 0.45
	else:
		_red -= dt * 0.6
	_dark = clampf(_dark, 0.0, 1.0)
	_red = clampf(_red, 0.0, 1.0)
	# the speed of sound
	var transonic := smoothstep(0.82, 1.0, mach) * (1.0 - smoothstep(1.02, 1.3, mach))
	if mach >= 1.0 and not _supersonic:
		_supersonic = true
		_boom_event(a)
	elif mach < 0.96 and _supersonic:
		_supersonic = false
	_flash = move_toward(_flash, 0.0, dt * 2.2)
	_shake = move_toward(_shake, 0.0, dt * 1.4)
	_mat.set_shader_parameter("dark", _dark)
	_mat.set_shader_parameter("red", _red)
	_mat.set_shader_parameter("flash", _flash)
	# field of view opens with speed
	var fov := 60.0 + 9.0 * clampf((a.speed - 110.0) / 300.0, 0.0, 1.0) + 5.0 * burn + 3.0 * transonic - (3.0 if a.brake else 0.0) - 4.0 * _dark
	_fov = lerpf(_fov, fov, 1.0 - exp(-dt * 3.5))
	cam.fov = _fov
	# buffet: engine, transonic, hard turns, and the thump itself
	var amp := 0.012 + 0.06 * transonic + 0.035 * burn + 0.012 * maxf(0.0, g - 3.0) + _shake
	var n1 := sin(_t * 31.0) + 0.6 * sin(_t * 53.0 + 1.3)
	var n2 := sin(_t * 37.0 + 0.7) + 0.6 * sin(_t * 61.0)
	cam.global_position += cam.global_basis.x * n1 * amp * 0.1 + cam.global_basis.y * n2 * amp * 0.1
	cam.rotate_object_local(Vector3.BACK, n1 * amp * 0.008)
	cam.rotate_object_local(Vector3.RIGHT, n2 * amp * 0.006)
	_label.text = "MACH %.2f      %.1f G" % [mach, g]
	_label.add_theme_color_override("font_color", Color(1.0, 0.55, 0.35) if absf(g) > 6.0 else (Color(1.0, 0.95, 0.7) if mach >= 1.0 else Color.WHITE))


## Crossing Mach 1: thump, flash, shake and an expanding shock ring.
func _boom_event(a: Aircraft) -> void:
	_shake = 1.0
	_flash = 0.7
	_boom.play()
	var ring := MeshInstance3D.new()
	var t := TorusMesh.new()
	t.inner_radius = 0.9
	t.outer_radius = 1.0
	t.rings = 28
	t.ring_segments = 6
	ring.mesh = t
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.albedo_color = Color(1, 1, 1, 0.8)
	ring.material_override = m
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	var parent := a.get_parent()
	parent.add_child(ring)
	var axis := a.global_basis.z.normalized()
	ring.global_transform = Transform3D(Basis(Quaternion(Vector3.UP, axis)), a.global_position - axis * 6.0)
	ring.scale = Vector3.ONE * 4.0
	var tw := ring.create_tween().set_parallel(true)
	tw.tween_property(ring, "scale", Vector3.ONE * 90.0, 1.2).set_ease(Tween.EASE_OUT)
	tw.tween_property(m, "albedo_color:a", 0.0, 1.2)
	tw.chain().tween_callback(ring.queue_free)


## Out of the aircraft: everything off, the spring forgets the last flight.
func clear() -> void:
	visible = false
	_have_off = false
	_have_prev = false
	_dark = 0.0
	_red = 0.0
	_flash = 0.0
	_shake = 0.0
	_supersonic = false
	g = 1.0
	burn = 0.0
	_fov = 60.0
