shader_type spatial;
// All buildings of a cell in one mesh/material. Materials come from one Texture2DArray; windows, sills and
// floors are drawn here from the wall size, so no texture per building is needed.
// UV  = metres (walls: u along the wall, v up from the foundation; roofs: metres on the roof plane)
// UV2 = (layer, wall length m)
// COLOR = (floor height m / 10 (0 = no windows), foundation m / 10, eave above foundation m / 40, tint)

uniform sampler2DArray alb : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray nrm : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tex_m = 2.5;  // metres per texture repeat

varying flat float v_layer;
varying flat float v_len;
varying flat vec4 v_c;

void vertex() {
	v_layer = UV2.x;
	v_len = UV2.y;
	v_c = COLOR;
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
	vec3 t = vec3(UV / tex_m, v_layer);
	vec4 a = texture(alb, t);
	vec4 n = texture(nrm, t);
	float tint = v_c.a;
	vec3 col = a.rgb * mix(0.82, 1.12, tint);
	bool roof = v_len < 0.0;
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
		tint = 0.5;
	}
	float rough = n.a;
	float spec = 0.4;
	vec3 nm = n.rgb;
	float ao = a.a;

	float fh = roof ? 0.0 : v_c.r * 10.0;
	if (fh > 0.5) {
		float found = v_c.g * 10.0;
		float eave = v_c.b * 40.0;
		float y = UV.y - found;
		if (y > 0.2 && y < eave - 0.35) {
			float bays = max(1.0, floor(v_len / 2.7));
			float bay = v_len / bays;
			float x = mod(UV.x, bay) - bay * 0.5;
			float fy = mod(y, fh);
			float floor_i = floor(y / fh);
			// ground floor of some bays: a door instead of a window
			float h = fract(sin(dot(vec2(floor(UV.x / bay), v_len), vec2(12.9898, 78.233))) * 43758.5453);
			bool door = floor_i < 0.5 && h < 0.18;
			float w = door ? 0.55 : 0.6;
			float y0 = door ? 0.0 : 0.95;
			float y1 = door ? 2.2 : 2.3;
			float frame = 0.07;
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
					bool bar = abs(x) < 0.025 || abs(fy - (y0 + y1) * 0.5) < 0.025;
					col = bar ? vec3(0.85) : interior(x, fy, bay, fh, floor_i, VIEW, NORMAL, INV_VIEW_MATRIX, UV.x, y0, y1);
					rough = bar ? 0.6 : 0.05;
					spec = bar ? 0.4 : 0.75;
					nm = vec3(0.5, 0.5, 1.0);
				} else if (glass && door) {
					col = vec3(0.22, 0.13, 0.08) * (0.8 + 0.2 * h * 5.0);
					rough = 0.6;
					nm = vec3(0.5, 0.5, 1.0);
				} else {
					col = vec3(0.86, 0.85, 0.82);   // frame
					rough = 0.55;
					nm = vec3(0.5, 0.5, 1.0);
				}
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
