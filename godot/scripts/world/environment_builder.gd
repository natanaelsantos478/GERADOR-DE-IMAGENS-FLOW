class_name EnvironmentBuilder
extends RefCounted
## Sky, sun at the real position for the place/date/hour, aerial fog and post-processing.

## Photographic skies (Poly Haven, CC0, assets/sky): [sun u, sun v, sun elevation in degrees] found in each panorama. The one
## whose sun is nearest to the real elevation is used, turned so that its sun stands where the real sun is.
const SKIES := {
	"sky_00d": [0.601, 0.4807, 3.5], "sky_06d": [0.5995, 0.4675, 5.8], "sky_18d": [0.5996, 0.398, 18.4],
	"sky_43d": [0.6005, 0.2615, 42.9], "sky_night": [0.6256, 0.4426, 10.3],
}

var sun: DirectionalLight3D
var world_env: WorldEnvironment


func build(parent: Node3D, pack: BattlePack) -> void:
	sun = DirectionalLight3D.new()
	sun.name = "Sun"
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = 700.0
	sun.directional_shadow_split_1 = 0.03
	sun.directional_shadow_split_2 = 0.12
	sun.directional_shadow_split_3 = 0.4
	sun.directional_shadow_blend_splits = true
	sun.shadow_bias = 0.04
	sun.shadow_normal_bias = 1.2
	sun.light_energy = 1.7
	sun.light_angular_distance = 0.53
	sun.light_specular = 1.6
	parent.add_child(sun)
	var hour := pack.hour()
	var ua := OS.get_cmdline_user_args()
	for i in ua.size() - 1:
		if ua[i] == "--hour":
			hour = float(ua[i + 1])      # tests: any time of day
	var d := sun_direction(pack.latitude(), pack.day_of_year(), hour)
	sun.look_at_from_position(Vector3.ZERO, -d, Vector3.UP if absf(d.y) < 0.99 else Vector3.FORWARD)
	var night := d.y < -0.04
	if night:
		sun.look_at_from_position(Vector3.ZERO, d, Vector3.UP)
		sun.light_energy = 0.22
	sun.light_color = Color(1.0, 0.96, 0.9).lerp(Color(1.0, 0.72, 0.5), clampf(1.0 - d.y / 0.35, 0.0, 1.0))

	var photo := _photo_sky(d, night)
	var sky_mat := PhysicalSkyMaterial.new()
	sky_mat.rayleigh_coefficient = 2.2
	sky_mat.mie_coefficient = 0.009
	sky_mat.sun_disk_scale = 1.6
	sky_mat.mie_eccentricity = 0.78
	sky_mat.turbidity = 8.0
	sky_mat.ground_color = Color(0.25, 0.27, 0.22)
	sky_mat.energy_multiplier = 1.0
	var sky := Sky.new()
	sky.sky_material = photo if photo != null else sky_mat
	sky.radiance_size = Sky.RADIANCE_SIZE_1024     # sharper sun glints on paint, glass and wet ground

	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.sky = sky
	if photo != null:
		env.sky_rotation = Vector3(0.0, _sky_turn, 0.0)
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 1.0
	env.ambient_light_energy = 0.9
	if night:
		env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
		env.ambient_light_color = Color(0.24, 0.32, 0.46)
		env.ambient_light_energy = 0.65
	env.reflected_light_source = Environment.REFLECTION_SOURCE_SKY
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 1.15
	env.tonemap_white = 6.0
	# screen-space reflections: wet roads, water, canopies and the aircraft's paint pick up what is around them
	env.ssr_enabled = true
	env.ssr_max_steps = 64
	env.ssr_fade_in = 0.2
	env.ssr_fade_out = 2.0
	env.ssr_depth_tolerance = 0.3
	env.ssao_enabled = true
	env.ssao_radius = 1.5
	env.ssao_intensity = 1.6
	env.ssao_detail = 0.5
	env.glow_enabled = true
	env.glow_intensity = 0.55
	env.glow_strength = 1.1
	env.glow_bloom = 0.06
	env.glow_hdr_threshold = 1.0
	env.glow_hdr_scale = 2.5
	# aerial perspective: the field fades into the sky colour, the edge of the 10 km square never shows
	var fog: Dictionary = pack.meta.get("weather", {})
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_light_color = Color(0.68, 0.76, 0.86)
	env.fog_light_energy = 1.0
	env.fog_sun_scatter = 0.25
	env.fog_density = 0.00022 + 0.0006 * float(fog.get("fog", 0.15))
	env.fog_aerial_perspective = 0.75
	env.fog_sky_affect = 0.35
	env.fog_height = float(pack.meta.height.min) + 40.0
	env.fog_height_density = 0.004
	env.adjustment_enabled = true
	env.adjustment_contrast = 1.1
	env.adjustment_saturation = 1.08
	world_env = WorldEnvironment.new()
	world_env.name = "WorldEnvironment"
	world_env.environment = env
	parent.add_child(world_env)


var _sky_turn := 0.0


## The panorama whose sun is nearest to the real elevation, or null (the physical sky is the fallback).
func _photo_sky(d: Vector3, night: bool) -> PanoramaSkyMaterial:
	var elev := rad_to_deg(asin(clampf(d.y, -1.0, 1.0)))
	var key := "sky_night"
	if not night:
		var best := 1e9
		for k in SKIES:
			if k == "sky_night":
				continue
			var diff := absf(float(SKIES[k][2]) - elev)
			if diff < best:
				best = diff
				key = k
	var path := "res://assets/sky/%s.hdr" % key
	if not ResourceLoader.exists(path):
		return null
	var m := PanoramaSkyMaterial.new()
	m.panorama = load(path)
	# Godot's panorama faces +Z at u = 0.5 and sky_rotation turns the sky the other way (measured): the sun of the picture
	# stands at az_pan + 180 degrees minus the rotation, in the north = -Z convention of sun_direction()
	var az_pan := (float(SKIES[key][0]) - 0.5) * TAU
	var az_real := atan2(d.x, -d.z) if not night else az_pan + PI
	_sky_turn = wrapf(az_pan + PI - az_real, -PI, PI)
	return m


## Unit vector pointing to the sun (+X east, -Z north, +Y up), from latitude, day of year and local solar hour.
static func sun_direction(lat_deg: float, doy: int, hour: float) -> Vector3:
	var lat := deg_to_rad(lat_deg)
	var dec := deg_to_rad(23.44) * sin(TAU * (284.0 + doy) / 365.0)
	var ha := deg_to_rad(15.0 * (hour - 12.0))
	var el := asin(sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(ha))
	var az := atan2(-sin(ha), tan(dec) * cos(lat) - sin(lat) * cos(ha))  # from north, clockwise
	return Vector3(sin(az) * cos(el), sin(el), -cos(az) * cos(el)).normalized()
