shader_type spatial;
// Roads, sidewalks, curbs, crossings and airport surfaces. UV = (0..1 across, metres along);
// UV2 = (layer, paint flags); COLOR.r = strip width / 100, COLOR.g = lanes / 10, COLOR.b = way length / 5000.
// flags: 1 dashed centre, 2 solid centre, 4 edge lines, 8 zebra, 16 runway, 32 taxiway, 64 lane dividers.
// Paint follows Belgian / Vienna-convention road markings: white, 15 cm lines, 3 m dash / 9 m gap on roads.

uniform sampler2DArray alb : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2DArray nrm : filter_linear_mipmap_anisotropic, repeat_enable;

varying flat float v_layer;
varying flat int v_flags;
varying flat float v_width;
varying flat float v_lanes;
varying flat float v_length;
varying vec2 v_world;

float hash(vec2 p) {
	return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(i), hash(i + vec2(1.0, 0.0)), f.x), mix(hash(i + vec2(0.0, 1.0)), hash(i + vec2(1.0, 1.0)), f.x), f.y);
}

// 1 inside |d| < half, soft over one pixel
float band(float d, float half_w) {
	float e = max(fwidth(d), 0.001);
	return 1.0 - smoothstep(half_w - e, half_w + e, abs(d));
}

void vertex() {
	v_layer = UV2.x;
	v_flags = int(UV2.y + 0.5);
	v_width = COLOR.r * 100.0;
	v_lanes = COLOR.g * 10.0;
	v_length = COLOR.b * 5000.0;
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
	// The terrain is drawn with coarser triangles the farther it is (clipmap LODs), so between its vertices it rises
	// above the street lying on the exact ground. Pull the road toward the camera along the view ray: same place on
	// screen, only nearer in depth, a few cm close by and about 1.5 m at 600 m.
	vec4 vp = MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	float d = length(vp.xyz);
	vp.xyz *= max(1.0 - (0.04 + d * 0.0025) / max(d, 0.001), 0.5);
	POSITION = PROJECTION_MATRIX * vp;
}

void fragment() {
	float w = max(v_width, 0.2);
	float x = (UV.x - 0.5) * w;          // metres from the centre line
	float along = UV.y;
	float across = abs(UV.x - 0.5) * 2.0;
	bool runway = (v_flags & 16) != 0;
	bool asphalt = v_layer < 0.5;
	// world-space coordinates: strips that cross or join show one continuous surface
	float scale = asphalt ? 2.2 : (v_layer > 3.5 && v_layer < 4.5 ? 2.0 : 3.0);
	vec2 uv = v_world / scale;
	vec4 a = texture(alb, vec3(uv, v_layer));
	vec4 n = texture(nrm, vec3(uv, v_layer));
	// a second, rotated and larger sample, blended in patches, hides the repetition
	vec2 uv2 = mat2(vec2(0.80, 0.60), vec2(-0.60, 0.80)) * uv * 0.43 + vec2(0.37, 0.11);
	float mixing = smoothstep(0.35, 0.65, noise(v_world * 0.11));
	a = mix(a, texture(alb, vec3(uv2, v_layer)), mixing * 0.6);
	vec3 col = a.rgb;
	float rough = n.a;
	float big = noise(v_world * 0.045) * 0.6 + noise(v_world * 0.21) * 0.4;
	float grain = noise(v_world * 7.0);
	if (asphalt) {
		col = vec3(dot(col, vec3(0.3, 0.59, 0.11))) * vec3(0.58, 0.575, 0.57);
		col *= 0.80 + 0.40 * big;
		rough = mix(0.86, 0.96, grain);
		// repair patches: rectangles of newer, darker asphalt
		vec2 cell = floor(vec2(x / 2.6, along / 7.0));
		vec2 inside = fract(vec2(x / 2.6, along / 7.0));
		if (!runway && hash(cell) > 0.93 && inside.x > 0.1 && inside.x < 0.9 && inside.y > 0.15 && inside.y < 0.85)
			col *= 0.82;
		// sealed cracks: thin dark wandering lines, only in some stretches
		float c = abs(noise(v_world * 0.55 + noise(v_world * 1.7) * 0.9) - 0.5);
		col *= mix(1.0, 0.62, (1.0 - smoothstep(0.004, 0.016, c)) * smoothstep(0.45, 0.75, noise(v_world * 0.07 + 31.0)));
		if (!runway && (v_flags & 32) == 0 && w > 4.5) {
			// tyre paths and the oil line between them, per lane
			float lanes = v_lanes >= 1.0 ? v_lanes : max(1.0, floor(w / 3.2 + 0.2));
			float lane = w / lanes;
			float lx = mod(x + w * 0.5, lane) - lane * 0.5;
			col *= 1.0 - 0.16 * (1.0 - smoothstep(0.15, 0.55, abs(abs(lx) - 0.85)));
			col *= 1.0 - 0.14 * (1.0 - smoothstep(0.0, 0.4, abs(lx))) * big;
		}
		// dust gathered against the edges of the streets
		if ((v_flags & 48) == 0)
			col = mix(col, vec3(0.19, 0.145, 0.10), smoothstep(0.78, 0.98, across) * 0.55 * (0.4 + big));
	} else if (v_layer > 3.5 && v_layer < 4.5) {
		// sidewalk: cast concrete in 1.5 m panels, each a little different, with open joints and stains
		col = vec3(dot(col, vec3(0.3, 0.59, 0.11))) * vec3(0.66, 0.645, 0.615);
		vec2 panel = vec2(x / 1.5 + 0.5, along / 1.5);
		col *= 0.84 + 0.22 * hash(floor(panel) + floor(v_world / 60.0));
		col *= 0.82 + 0.34 * big;
		col *= 1.0 - 0.45 * max(band(fract(panel.x) - 0.5, 0.008), band(fract(panel.y) - 0.5, 0.008));
		col *= mix(1.0, 0.72, smoothstep(0.72, 0.9, noise(v_world * 1.3)));
		rough = 0.93;
	} else if (v_layer > 4.5) {
		col *= vec3(0.78) * (0.80 + 0.34 * big);
		if (w > 4.0) {
			// pavement slabs of aprons and concrete runways: 5 m joints
			vec2 slab = v_world / 5.0;
			col *= 0.90 + 0.16 * hash(floor(slab));
			col *= 1.0 - 0.4 * max(band(fract(slab.x) - 0.5, 0.004), band(fract(slab.y) - 0.5, 0.004));
			col *= mix(1.0, 0.7, smoothstep(0.7, 0.92, noise(v_world * 0.35)));
		} else {
			col *= 1.0 - 0.5 * band(fract(along) - 0.5, 0.008);     // kerb stones, 1 m each
		}
		rough = 0.9;
	} else {
		// unpaved: two wheel ruts, grass in the middle
		float wheel = smoothstep(0.15, 0.3, abs(across - 0.55));
		col = mix(col, col * vec3(0.75, 0.9, 0.6), wheel * 0.4);
		col *= 0.85 + 0.3 * big;
	}

	float paint = 0.0;
	vec3 paint_col = vec3(0.58, 0.58, 0.55);
	float dash = step(fract(along / 12.0), 0.25);
	if ((v_flags & 1) != 0) paint = max(paint, band(x, 0.075) * dash);
	if ((v_flags & 2) != 0) paint = max(paint, band(x, 0.075));
	if ((v_flags & 4) != 0) paint = max(paint, band(abs(x) - (w * 0.5 - 0.35), 0.07));
	if ((v_flags & 64) != 0 && v_lanes >= 2.0) {
		float lane = w / v_lanes;
		float lx = mod(x + w * 0.5 + lane * 0.5, lane) - lane * 0.5;
		if (abs(x) < w * 0.5 - 0.5) paint = max(paint, band(lx, 0.075) * dash);
	}
	if ((v_flags & 8) != 0) {
		// zebra: 50 cm white bars along the road direction, every metre, 0.5 m kept clear at the kerbs
		paint = band(fract(x) - 0.25, 0.25) * step(abs(x), w * 0.5 - 0.3);
	}
	if (runway) {
		float len = v_length > 100.0 ? v_length : 100000.0;
		float end = min(along, len - along);          // metres from the nearer threshold
		float ax = abs(x);
		// tyre rubber in the touchdown zones
		float zone = smoothstep(90.0, 260.0, end) * (1.0 - smoothstep(420.0, 750.0, end));
		float streak = noise(vec2(x * 2.4, along * 0.06)) * 0.65 + noise(vec2(x * 7.0, along * 0.2)) * 0.35;
		float rubber = zone * (1.0 - smoothstep(4.0, 11.0, abs(ax - 4.5))) * smoothstep(0.3, 0.75, streak);
		col = mix(col, vec3(0.012), rubber * 0.85);
		rough = mix(rough, 0.7, rubber);
		paint = max(paint, band(ax - (w * 0.5 - 1.0), 0.45));                                  // side stripes
		if (end > 110.0) paint = max(paint, band(x, 0.45) * step(fract(along / 50.0), 0.6));   // centre line
		if (end > 6.0 && end < 36.0 && ax > 1.8 && ax < w * 0.5 - 3.0)                         // threshold bars
			paint = max(paint, band(mod(ax - 1.8, 3.6) - 0.9, 0.9));
		if (len > 900.0) {
			if (end > 300.0 && end < 345.0) paint = max(paint, band(ax - 9.0, 3.0));            // aiming point
			bool zone_bars = (end > 150.0 && end < 172.5) || (end > 450.0 && end < 472.5) || (end > 600.0 && end < 622.5);
			if (zone_bars) paint = max(paint, band(mod(ax, 3.0) - 1.5, 0.75) * step(6.0, ax) * step(ax, 12.0));
		}
		paint *= 1.0 - rubber * 0.8;
	}
	if ((v_flags & 32) != 0) {
		paint = band(x, 0.08);
		paint_col = vec3(0.62, 0.43, 0.03);    // taxiway centre line: yellow
	}
	if (paint > 0.001) {
		// worn paint: the asphalt grain shows through and some spots are rubbed off
		float wear = smoothstep(0.25, 0.85, noise(v_world * 1.9) * 0.55 + grain * 0.45);
		float cover = paint * (0.92 - 0.45 * wear);
		col = mix(col, paint_col * (0.85 + 0.3 * big), cover);
		rough = mix(rough, 0.6, cover);
	}
	// edges break up into the verge along a ragged world-space line (roads only; sidewalks, curbs, crossings stay sharp)
	if (v_layer < 3.5 && (v_flags & 56) == 0) {
		float ragged = noise(v_world * 2.3) * 0.7 + noise(v_world * 9.0) * 0.3;
		float from_edge = (1.0 - across) * w * 0.5;
		if (from_edge < ragged * 0.22) discard;
	}
	ALBEDO = col;
	NORMAL_MAP = n.rgb;
	NORMAL_MAP_DEPTH = asphalt ? 0.55 : 0.8;
	ROUGHNESS = rough;
	SPECULAR = 0.25;
	AO = a.a;
}
