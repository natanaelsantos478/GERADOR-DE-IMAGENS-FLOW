shader_type spatial;
// All buildings of a cell in one mesh/material. Materials come from one Texture2DArray; windows, sills and
// floors are drawn here from the wall size, so no texture per building is needed.
// UV  = metres (walls: u along the wall, v up from the foundation; roofs: metres on the roof plane)
// UV2 = (layer, wall length m)
// COLOR = (unused on walls / photo roof colour, -, -, tint = per-building seed)
// CUSTOM0 (float) = (foundation m, eave above foundation m, floor height m (0 = no windows), -): no clamp, so
// towers of 400 m keep their windows to the top (COLOR is stored 8-bit and clamped to 1)

uniform sampler2DArray alb : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray nrm : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tex_m = 2.5;  // metres per texture repeat
// real roofs cut out of the satellite photo (layer = UV2.x - 100), stretched over the roof's rectangle: UV 0..1
uniform sampler2DArray roof_photo : source_color, filter_linear_mipmap_anisotropic;
// real wall materials (layer = UV2.x - 200): colour + AO, normal + roughness, metres one repeat covers
uniform sampler2DArray fac_alb : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray fac_nrm : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float fac_m[192];

varying flat float v_layer;
varying flat float v_len;
varying flat vec4 v_c;
varying flat vec4 v_cu;

void vertex() {
	v_layer = UV2.x;
	v_len = UV2.y;
	v_c = COLOR;
	v_cu = CUSTOM0;
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = fract(sin(dot(i, vec2(127.1, 311.7))) * 43758.5453);
	float b = fract(sin(dot(i + vec2(1.0, 0.0), vec2(127.1, 311.7))) * 43758.5453);
	float c = fract(sin(dot(i + vec2(0.0, 1.0), vec2(127.1, 311.7))) * 43758.5453);
	float d = fract(sin(dot(i + vec2(1.0, 1.0), vec2(127.1, 311.7))) * 43758.5453);
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float rnd(vec3 k) {
	return fract(sin(dot(k, vec3(12.9898, 78.233, 37.719))) * 43758.5453);
}

// Interior mapping: behind each window a room (bay wide, floor high, 3.5 m deep) is ray-traced in the shader,
// so the glass shows a back wall, side walls, floor and ceiling with parallax, at no geometry cost.
// x: metres from the window centre along the wall; fy: metres above this floor; view/normal in view space.
vec3 interior(float x, float fy, float bay, float fh, float floor_i, vec3 view, vec3 normal, mat4 inv_view, float u, float y0, float y1) {
	vec3 d = (inv_view * vec4(-view, 0.0)).xyz;
	vec3 n = normalize((inv_view * vec4(normal, 0.0)).xyz);
	vec3 t = normalize(cross(vec3(0.0, 1.0, 0.0), n));
	vec3 r = vec3(dot(d, t), d.y, -dot(d, n));
	r.z = max(r.z, 0.02);
	float depth = 3.5;
	float hw = bay * 0.5;
	float tx = ((r.x > 0.0 ? hw : -hw) - x) / (abs(r.x) > 1e-4 ? r.x : 1e-4);
	float ty = ((r.y > 0.0 ? fh : 0.0) - fy) / (abs(r.y) > 1e-4 ? r.y : 1e-4);
	float tz = depth / r.z;
	float tt = min(min(tx, ty), tz);
	vec3 hit = vec3(x, fy, 0.0) + r * tt;
	float room = rnd(vec3(floor(u / bay), floor_i, bay));
	vec3 wall = mix(vec3(0.78, 0.72, 0.62), vec3(0.62, 0.68, 0.72), step(0.55, room));
	vec3 c;
	if (tt == tz) {
		c = wall;
		// furniture: a darker band low on the back wall, a picture or shelf on some rooms
		if (hit.y < 0.9 && abs(hit.x) < hw * 0.7) c *= 0.55;
		if (room > 0.7 && hit.y > 1.3 && hit.y < 1.9 && abs(hit.x) < 0.35) c = vec3(0.25, 0.3, 0.35);
	} else if (tt == ty) {
		c = r.y > 0.0 ? vec3(0.86) : mix(vec3(0.36, 0.25, 0.16), vec3(0.42, 0.4, 0.38), step(0.5, room));
	} else {
		c = wall * 0.78;
	}
	// light falls off into the room; some rooms are lit (warm), most are in shade
	c *= mix(1.0, 0.45, clamp(hit.z / depth, 0.0, 1.0));
	c *= room < 0.12 ? 0.9 : 0.32;
	if (room < 0.12) c *= vec3(1.15, 1.0, 0.8);
	// blinds pulled part way down on some windows
	float blind = rnd(vec3(floor(u / bay), floor_i, 7.0));
	if (blind < 0.3 && fy > y1 - (y1 - y0) * (0.25 + blind * 1.5)) c = vec3(0.7, 0.68, 0.62) * 0.75;
	return c;
}

void fragment() {
	// walls: each building its own texture scale and offset, so neighbours never line up the same pattern
	float seed = v_c.a;
	bool roof = v_len < 0.0;
	vec2 tuv = roof ? UV / tex_m : (UV + vec2(seed * 37.0, seed * 11.0)) / (tex_m * mix(0.8, 1.45, fract(seed * 3.31)));
	vec3 t = vec3(tuv, v_layer);
	vec4 a;
	vec4 n;
	bool fac = v_layer > 199.5;
	if (fac) {
		// real material at its real size (a little variation per building), each building its own offset
		int k = int(v_layer - 200.0 + 0.5);
		vec2 fuv = (UV + vec2(seed * 37.0, seed * 11.0)) / (fac_m[k] * mix(0.92, 1.08, fract(seed * 3.31)));
		a = texture(fac_alb, vec3(fuv, float(k)));
		n = texture(fac_nrm, vec3(fuv, float(k)));
	} else {
		a = texture(alb, t);
		n = texture(nrm, t);
	}
	float tint = v_c.a;
	vec3 col = a.rgb * mix(0.82, 1.12, tint);
	if (!roof) {
		// warm / cool cast per building and large soft stains (weathering): breaks the tiling over big facades
		col *= mix(vec3(1.06, 0.98, 0.9), vec3(0.93, 0.98, 1.05), fract(seed * 9.71));
		float stain = vnoise(UV * vec2(0.09, 0.05) + seed * 17.0) * 0.6 + vnoise(UV * 0.31 + seed * 5.0) * 0.4;
		col *= fac ? mix(0.9, 1.05, stain) : mix(0.8, 1.1, stain);
	}
	if (roof) {
		if (v_layer > 8.5 && v_layer < 9.5) col *= 0.62;            // laje: gravel / bitumen
		if (v_layer > 9.5 && v_layer < 10.5) col = min(a.rgb * 1.25, vec3(0.92));  // white membrane
		if (v_layer > 10.5 && v_layer < 11.5) col = a.rgb * vec3(0.7, 0.85, 0.55);    // green roof (sedum)
		// colour measured on the photo of this very roof: keep the texture detail, take the real hue/brightness
		if (v_c.a > 0.5) {
			float lum = max(dot(a.rgb, vec3(0.3, 0.59, 0.11)), 0.04);
			vec3 photo = v_c.rgb * 1.15;
			col = mix(col, photo * (lum / 0.38), 0.55);
		}
		if (v_layer > 99.5) {
			col = texture(roof_photo, vec3(UV, v_layer - 100.0)).rgb * 1.04;
			n = vec4(0.5, 0.5, 1.0, 0.85);
		}
		tint = 0.5;
	}
	float rough = n.a;
	float spec = 0.4;
	vec3 nm = n.rgb;
	float ao = a.a;

	float fh = roof ? 0.0 : v_cu.z;
	if (fh > 0.5) {
		float found = v_cu.x;
		float eave = v_cu.y;
		float y = UV.y - found;
		// facade style per building: 0 punched windows, 1 wide windows, 2 ribbon windows, 3 glass curtain wall
		int style = int(floor(fract(seed * 13.7) * 3.0));
		if (eave > 45.0 && fract(seed * 5.13) < 0.55) style = 3;
		if (y > 0.2 && y < eave - 0.35) {
			float bays = max(1.0, floor(v_len / mix(2.3, 3.6, fract(seed * 7.31))));
			float bay = v_len / bays;
			float x = mod(UV.x, bay) - bay * 0.5;
			float fy = mod(y, fh);
			float floor_i = floor(y / fh);
			// ground floor of some bays: a door instead of a window
			float h = fract(sin(dot(vec2(floor(UV.x / bay), v_len), vec2(12.9898, 78.233))) * 43758.5453);
			bool door = floor_i < 0.5 && h < 0.18 && style < 3;
			float w = 0.6;
			float y0 = 0.95;
			float y1 = 2.3;
			if (style == 1) { w = bay * 0.36; y0 = 0.8; y1 = 2.45; }
			if (style == 2) { w = bay * 0.5 + 0.01; y0 = 0.95; y1 = 2.35; }
			if (style == 3) { w = bay * 0.5 + 0.01; y0 = 0.06; y1 = fh - 0.06; }
			if (door) { w = 0.55; y0 = 0.0; y1 = 2.2; }
			float frame = style >= 2 ? 0.035 : 0.07;
			bool inside = abs(x) < w && fy > y0 && fy < y1;
			bool glass = abs(x) < w - frame && fy > y0 + frame && fy < y1 - frame;
			bool sill = !door && abs(x) < w + 0.08 && fy > y0 - 0.1 && fy < y0;
			if (sill) {
				col = vec3(0.62, 0.6, 0.56);
				nm = vec3(0.5, 0.5, 1.0);
				rough = 0.7;
			}
			if (inside) {
				ao *= 0.8;
				if (glass && !door) {
					// glass: dark, glossy -> reflects the real sky; glazing bars in a cross
					bool bar = style < 2 ? (abs(x) < 0.025 || abs(fy - (y0 + y1) * 0.5) < 0.025)
						: (abs(abs(x) - bay * 0.5) < 0.05);
					vec3 room = interior(x, fy, bay, fh, floor_i, VIEW, NORMAL, INV_VIEW_MATRIX, UV.x, y0, y1);
					vec3 glass_c = room;
					if (style == 3) {
						// tinted reflective curtain wall: the room shows faintly through the tint
						vec3 tint_c = mix(vec3(0.16, 0.22, 0.28), vec3(0.22, 0.24, 0.22), fract(seed * 2.7));
						glass_c = mix(room * 0.6, tint_c, 0.6);
					}
					vec3 bar_c = style == 3 ? vec3(0.32, 0.34, 0.36) : vec3(0.85);
					col = bar ? bar_c : glass_c;
					rough = bar ? 0.5 : (style == 3 ? 0.03 : 0.05);
					spec = bar ? 0.4 : (style == 3 ? 0.9 : 0.75);
					nm = vec3(0.5, 0.5, 1.0);
				} else if (glass && door) {
					col = vec3(0.22, 0.13, 0.08) * (0.8 + 0.2 * h * 5.0);
					rough = 0.6;
					nm = vec3(0.5, 0.5, 1.0);
				} else {
					col = style == 3 ? vec3(0.32, 0.34, 0.36) : vec3(0.86, 0.85, 0.82);   // frame / mullion
					rough = 0.55;
					nm = vec3(0.5, 0.5, 1.0);
				}
			}
			// ribbon windows and curtain walls: a slab edge at every floor
			if (style >= 2 && fy < 0.06) {
				col = style == 3 ? vec3(0.3, 0.32, 0.34) : col * 0.8;
			}
		}
		// darker plinth below the ground floor
		if (UV.y < found + 0.35) {
			col *= 0.7;
		}
	}
	ALBEDO = col;
	NORMAL_MAP = nm;
	ROUGHNESS = rough;
	SPECULAR = spec;
	AO = ao;
	AO_LIGHT_AFFECT = 0.3;
}
