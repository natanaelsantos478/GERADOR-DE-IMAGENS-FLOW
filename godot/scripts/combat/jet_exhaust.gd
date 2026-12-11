class_name JetExhaust
extends Node3D
## One engine nozzle: only the jet itself. A shader flame that breathes (long slow swell + fast flicker, much longer and
## orange with the afterburner, short and blue-white at cruise, shock diamonds). No smoke: an engine leaves none.

const FLAME_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, cull_disabled, depth_draw_never, fog_disabled;
uniform vec3 inner_col : source_color = vec3(1.0, 0.95, 0.8);
uniform vec3 outer_col : source_color = vec3(1.0, 0.45, 0.12);
uniform float power = 1.0;
uniform float diamonds = 0.0;
uniform float seed = 0.0;
varying float k;
void vertex() { k = clamp(0.5 - VERTEX.y, 0.0, 1.0); }
void fragment() {
	float face = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float fade = pow(1.0 - k, 1.25);
	float core = pow(1.0 - k, 4.0) * face * face;
	float n = 0.5 + 0.5 * sin(k * 9.0 - TIME * 55.0 + seed);
	float dia = diamonds * pow(abs(sin(k * 17.0 + seed)), 7.0) * (1.0 - k) * face;
	vec3 col = mix(outer_col, inner_col, clamp(core * 1.1 + dia, 0.0, 1.0));
	float glow = fade * (0.25 + 0.5 * face) * (0.85 + 0.15 * n) + dia * 0.5;
	ALBEDO = col * glow * (0.55 + 1.3 * power);
	ALPHA = clamp(glow, 0.0, 1.0);
}
"""

static var _shader: Shader
static var _mesh: CylinderMesh

var _pivot: Node3D
var _mat: ShaderMaterial
var _t := 0.0
var _ph := 0.0
var _len := 0.5
var _burn := 0.0          # smoothed afterburner state, 0..1
var width := 0.42         # flame radius at the nozzle (m)


func _ready() -> void:
	_ph = randf() * TAU
	_t = randf() * 10.0
	if _shader == null:
		_shader = Shader.new()
		_shader.code = FLAME_SHADER
		_mesh = CylinderMesh.new()
		_mesh.top_radius = 1.0
		_mesh.bottom_radius = 0.08
		_mesh.height = 1.0
		_mesh.radial_segments = 14
		_mesh.rings = 1
		_mesh.cap_top = false
		_mesh.cap_bottom = false
	_mat = ShaderMaterial.new()
	_mat.shader = _shader
	_mat.set_shader_parameter("seed", _ph)
	_pivot = Node3D.new()
	add_child(_pivot)
	var mi := MeshInstance3D.new()
	mi.mesh = _mesh
	mi.material_override = _mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.rotation.x = PI / 2.0          # the wide end at the nozzle, the tip streaming back (-Z)
	mi.position.z = -0.5
	_pivot.add_child(mi)



## power 0..1 (throttle), afterburn: Shift held, damage 0..1 (0 = whole, 1 = on fire), speed in m/s.
func tick(dt: float, power: float, afterburn: bool, _damage: float, _speed: float) -> void:
	_t += dt
	_burn = move_toward(_burn, 1.0 if afterburn else 0.0, dt * 3.0)
	var on := power > 0.12 or afterburn
	_pivot.visible = on
	if on:
		var swell := 1.0 + 0.16 * sin(_t * 2.7 + _ph) + 0.08 * sin(_t * 6.1 + _ph * 1.7)
		var flick := 1.0 + 0.09 * sin(_t * 47.0 + _ph) + 0.06 * sin(_t * 113.0 + _ph * 2.3) + randf_range(-0.04, 0.04)
		var goal := lerpf(0.4 + 1.5 * power, 6.2, _burn) * swell * flick
		_len = lerpf(_len, goal, 1.0 - exp(-dt * 16.0))
		var w := width * lerpf(0.8, 1.15, _burn) * (0.94 + 0.06 * flick)
		_pivot.scale = Vector3(w, w, _len)
		_mat.set_shader_parameter("power", clampf(power * 0.6 + _burn * 0.9, 0.0, 1.5))
		_mat.set_shader_parameter("diamonds", lerpf(0.25, 1.0, _burn))
		_mat.set_shader_parameter("inner_col", Vector3(0.82, 0.9, 1.0).lerp(Vector3(1.0, 0.93, 0.72), _burn))
		_mat.set_shader_parameter("outer_col", Vector3(0.45, 0.6, 1.0).lerp(Vector3(1.0, 0.42, 0.1), maxf(_burn, 0.35)))
