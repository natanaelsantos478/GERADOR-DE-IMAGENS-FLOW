// Rivers and lakes: colour by the water thickness under each pixel (shallow banks show the bed, deep water
// its own colour), two drifting wave normal maps, sky reflection by Fresnel (PBR specular), foam at the shore.
shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_back, diffuse_burley, specular_schlick_ggx;

uniform vec3 shallow : source_color = vec3(0.24, 0.40, 0.32);
uniform vec3 deep : source_color = vec3(0.04, 0.12, 0.12);
uniform float clarity = 2.0;          // metres of water until the bottom disappears
uniform sampler2D wave_a : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D wave_b : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap;

varying vec3 wpos;

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = wpos.xz;
	vec3 na = texture(wave_a, p * 0.011 + TIME * vec2(0.0035, 0.0022)).rgb;
	vec3 nb = texture(wave_b, p * 0.037 + TIME * vec2(-0.0050, 0.0031)).rgb;
	vec3 n = normalize(mix(na, nb, 0.45) * 2.0 - 1.0);
	// calmer far away (no shimmering noise at the horizon)
	float dist = length(VERTEX);
	float calm = clamp(dist / 2500.0, 0.0, 0.85);
	NORMAL_MAP = mix(n, vec3(0.0, 0.0, 1.0), calm) * 0.5 + 0.5;
	NORMAL_MAP_DEPTH = 0.7;

	// thickness of water between this surface and the bed behind it
	float d = texture(depth_tex, SCREEN_UV).r;
	vec4 bed = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, d, 1.0);
	bed.xyz /= bed.w;
	float thick = max(VERTEX.z - bed.z, 0.0);
	float t = 1.0 - exp(-thick / clarity);

	// the bed seen through shallow water, slightly bent by the waves
	vec2 bent = SCREEN_UV + n.xy * 0.012 * (1.0 - t) * (1.0 - calm);
	vec3 below = textureLod(screen_tex, bent, 0.0).rgb;
	vec3 body = mix(below * mix(vec3(1.0), shallow * 1.8, 0.6), deep, t);
	body = mix(body, shallow, 0.25 * (1.0 - t));

	// thin foam line where the water meets the bank
	float foam = 0.5 * (1.0 - smoothstep(0.0, 0.18, thick)) * smoothstep(0.45, 0.8, na.r + nb.g * 0.5) * (1.0 - calm);

	ALBEDO = mix(body, vec3(0.85, 0.86, 0.82), foam * 0.6);
	ROUGHNESS = mix(0.035, 0.45, foam);
	METALLIC = 0.0;
	SPECULAR = 0.6;
	// no water under the surface (the mesh cells are 21 m squares): fade out instead of a glassy square
	ALPHA = clamp(mix(0.82, 1.0, t) + foam, 0.0, 1.0) * smoothstep(0.02, 0.25, thick);
}
