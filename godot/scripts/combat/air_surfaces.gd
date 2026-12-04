class_name AirSurfaces
extends RefCounted
## Moving parts on the artists' aircraft models, which come as one merged mesh: the triangles of each part (aileron,
## stabilator, rudder, main and tail rotor) are clipped out of the mesh along its region and hinge line and become a
## child mesh that turns about the hinge or the rotor hub. Nothing is modelled: the pieces are the artist's own
## geometry, with its materials and texture coordinates.
##
## Coordinates are in the mesh's own box, 0..1 on each axis: x across, y up, z along the mesh.
##  - "x", "y", "z": the region (z defaults to the whole length);
##  - "hinge": [[xa, za], [xb, zb]] a control surface hinged on that line (xa < xb); only what lies behind it (lower z),
##    within "depth", belongs to the part; it turns about the line;
##  - "pivot_z": an all-moving surface (stabilator) turning about x at that z;
##  - "fin": a rudder hinged on the vertical line at that z;
##  - "spin": "y" or "x", a rotor turning about its hub "hub" ([x, z], or [] for the middle of the piece).
## Roles: gear (a piece of landing gear, does not turn), aileron_r / aileron_l (r = the side at low x), elev_r / elev_l, rudder, rotor, tail.

const TABLE := {
	"fighter_f16": [
		{"role": "aileron_r", "x": [0.03, 0.36], "y": [0.33, 0.43], "hinge": [[0.03, 0.34], [0.36, 0.34]], "depth": 0.07},
		{"role": "aileron_l", "x": [0.64, 0.97], "y": [0.33, 0.43], "hinge": [[0.64, 0.34], [0.97, 0.34]], "depth": 0.07},
		{"role": "elev_r", "x": [0.16, 0.415], "y": [0.27, 0.37], "z": [0.0, 0.2], "pivot_z": 0.1},
		{"role": "elev_l", "x": [0.585, 0.84], "y": [0.27, 0.37], "z": [0.0, 0.2], "pivot_z": 0.1},
		{"role": "rudder", "x": [0.47, 0.53], "y": [0.6, 1.0], "z": [0.0, 0.045], "fin": 0.045},
	],
	"fighter_su35": [
		{"role": "aileron_r", "x": [0.02, 0.31], "y": [0.36, 0.45], "hinge": [[0.02, 0.265], [0.31, 0.315]], "depth": 0.07},
		{"role": "aileron_l", "x": [0.69, 0.98], "y": [0.36, 0.45], "hinge": [[0.69, 0.315], [0.98, 0.265]], "depth": 0.07},
		{"role": "elev_r", "x": [0.14, 0.33], "y": [0.29, 0.36], "z": [0.05, 0.21], "pivot_z": 0.14},
		{"role": "elev_l", "x": [0.67, 0.86], "y": [0.29, 0.36], "z": [0.05, 0.21], "pivot_z": 0.14},
		{"role": "rudder", "x": [0.33, 0.38], "y": [0.62, 1.0], "z": [0.13, 0.195], "fin": 0.195},
		{"role": "rudder", "x": [0.62, 0.67], "y": [0.62, 1.0], "z": [0.13, 0.195], "fin": 0.195},
	],
	"bm_f16": [
		{"role": "aileron_r", "x": [0.03, 0.36], "y": [0.33, 0.43], "hinge": [[0.03, 0.34], [0.36, 0.34]], "depth": 0.07},
		{"role": "aileron_l", "x": [0.64, 0.97], "y": [0.33, 0.43], "hinge": [[0.64, 0.34], [0.97, 0.34]], "depth": 0.07},
		{"role": "elev_r", "x": [0.16, 0.415], "y": [0.27, 0.37], "z": [0.0, 0.2], "pivot_z": 0.1},
		{"role": "elev_l", "x": [0.585, 0.84], "y": [0.27, 0.37], "z": [0.0, 0.2], "pivot_z": 0.1},
		{"role": "rudder", "x": [0.47, 0.53], "y": [0.6, 1.0], "z": [0.0, 0.045], "fin": 0.045},
	],
	"bm_su35": [
		{"role": "aileron_r", "x": [0.02, 0.31], "y": [0.36, 0.45], "hinge": [[0.02, 0.265], [0.31, 0.315]], "depth": 0.07},
		{"role": "aileron_l", "x": [0.69, 0.98], "y": [0.36, 0.45], "hinge": [[0.69, 0.315], [0.98, 0.265]], "depth": 0.07},
		{"role": "elev_r", "x": [0.14, 0.33], "y": [0.29, 0.36], "z": [0.05, 0.21], "pivot_z": 0.14},
		{"role": "elev_l", "x": [0.67, 0.86], "y": [0.29, 0.36], "z": [0.05, 0.21], "pivot_z": 0.14},
		{"role": "rudder", "x": [0.33, 0.38], "y": [0.62, 1.0], "z": [0.13, 0.195], "fin": 0.195},
		{"role": "rudder", "x": [0.62, 0.67], "y": [0.62, 1.0], "z": [0.13, 0.195], "fin": 0.195},
	],
	# fixed landing gear baked into the mesh: cut out like a tank turret, hidden while flying
	"fighter_harrier": [
		{"role": "gear", "x": [0.43, 0.57], "y": [0.0, 0.245], "z": [0.33, 0.47]},
		{"role": "gear", "x": [0.43, 0.57], "y": [0.0, 0.285], "z": [0.6, 0.73]},
		{"role": "gear", "x": [0.18, 0.27], "y": [0.0, 0.39], "z": [0.0, 1.0]},
		{"role": "gear", "x": [0.73, 0.82], "y": [0.0, 0.39], "z": [0.0, 1.0]},
	],
	"fighter_jaguar": [
		{"role": "gear", "x": [0.27, 0.43], "y": [0.0, 0.28], "z": [0.31, 0.46]},
		{"role": "gear", "x": [0.57, 0.73], "y": [0.0, 0.28], "z": [0.31, 0.46]},
		{"role": "gear", "x": [0.4, 0.6], "y": [0.0, 0.265], "z": [0.65, 0.8]},
	],
	"fighter_miragef1": [
		{"role": "gear", "x": [0.31, 0.44], "y": [0.0, 0.29], "z": [0.33, 0.47]},
		{"role": "gear", "x": [0.56, 0.69], "y": [0.0, 0.29], "z": [0.33, 0.47]},
		{"role": "gear", "x": [0.45, 0.55], "y": [0.0, 0.27], "z": [0.65, 0.74]},
	],
	"fighter_viggen": [
		{"role": "gear", "x": [0.2, 0.28], "y": [0.0, 0.41], "z": [0.0, 1.0]},
		{"role": "gear", "x": [0.72, 0.8], "y": [0.0, 0.41], "z": [0.0, 1.0]},
		{"role": "gear", "x": [0.28, 0.72], "y": [0.0, 0.2], "z": [0.0, 1.0]},
		{"role": "gear", "x": [0.28, 0.72], "y": [0.2, 0.325], "z": [0.0, 0.66]},
		{"role": "gear", "x": [0.5, 0.57], "y": [0.325, 0.42], "z": [0.05, 0.25]},
	],
	"fighter_j20": [
		{"role": "gear", "x": [0.3, 0.385], "y": [0.0, 0.43], "z": [0.53, 0.71]},
		{"role": "gear", "x": [0.615, 0.7], "y": [0.0, 0.43], "z": [0.53, 0.71]},
		{"role": "gear", "x": [0.385, 0.615], "y": [0.0, 0.262], "z": [0.53, 0.71]},
		{"role": "gear", "x": [0.42, 0.58], "y": [0.0, 0.265], "z": [0.28, 0.42]},
	],
	"fighter_su25": [
		{"role": "gear", "x": [0.34, 0.66], "y": [0.0, 0.232], "z": [0.42, 0.58]},
		{"role": "gear", "x": [0.42, 0.6], "y": [0.0, 0.242], "z": [0.66, 0.77]},
	],
	"fighter_su37": [
		{"role": "gear", "x": [0.325, 0.39], "y": [0.0, 0.29], "z": [0.35, 0.46]},
		{"role": "gear", "x": [0.61, 0.675], "y": [0.0, 0.29], "z": [0.35, 0.46]},
		{"role": "gear", "x": [0.462, 0.538], "y": [0.0, 0.285], "z": [0.6, 0.7]},
	],
	"fighter_mig21": [
		{"role": "gear", "x": [0.0, 1.0], "y": [0.0, 0.02], "z": [0.0, 1.0]},
		{"role": "gear", "x": [0.27, 0.43], "y": [0.15, 0.47], "z": [0.49, 0.64]},
		{"role": "gear", "x": [0.63, 0.78], "y": [0.15, 0.47], "z": [0.49, 0.64]},
		{"role": "gear", "x": [0.43, 0.6], "y": [0.15, 0.37], "z": [0.75, 0.87]},
	],
	"attack_heli_apache": [
		{"role": "rotor", "x": [0.0, 1.0], "y": [0.655, 0.82], "z": [0.0, 0.86], "spin": "y", "hub": [0.499, 0.396]},
		{"role": "tail", "x": [0.425, 0.469], "y": [0.45, 0.85], "z": [0.89, 1.0], "spin": "x", "hub": []},
	],
	"attack_heli_mi24": [
		{"role": "rotor", "x": [0.0, 1.0], "y": [0.655, 0.8], "z": [0.15, 1.0], "spin": "y", "hub": [0.488, 0.635]},
		{"role": "tail", "x": [0.505, 0.56], "y": [0.45, 1.0], "z": [0.0, 0.12], "spin": "x", "hub": []},
	],
}

# bohmerang's jets ("bm_" keys) lie nose +x, up -z in their mesh: turned into the frame above before cutting
const BM_FRAME := Basis(Vector3(0, 0, 1), Vector3(-1, 0, 0), Vector3(0, -1, 0))

static var _cache := {}            # key -> {"body": ArrayMesh, "pieces": [[ArrayMesh, pivot, role, axis]]}


## Cuts the parts of `model` (a WarModel root) and returns [[MeshInstance3D, role, axis], ...]; axis is the local
## axis the piece turns about. The cut is made once per model and reused.
static func build(model: Node3D, key: String) -> Array:
	var out := []
	if not TABLE.has(key):
		return out
	var mis := model.find_children("*", "MeshInstance3D", true, false)
	if mis.is_empty():
		return out
	var mi: MeshInstance3D = mis[0]
	if not _cache.has(key):
		var t0 := Time.get_ticks_msec()
		_cache[key] = _cut(mi.mesh, key)
		print("AirSurfaces %s: %d partes em %d ms" % [key, _cache[key].pieces.size(), Time.get_ticks_msec() - t0])
	var c: Dictionary = _cache[key]
	mi.mesh = c.body
	mi.transform = mi.transform * Transform3D(_frame(key).inverse(), Vector3.ZERO)
	for pc in c.pieces:
		var pm := MeshInstance3D.new()
		pm.mesh = pc[0]
		pm.material_override = mi.material_override
		pm.position = pc[1]
		mi.add_child(pm)
		out.append([pm, pc[2], pc[3]])
	return out


# ------------------------------------------------------------------------------------------------- cutting
# A vertex is an Array: [position, normal, uv, uv2, color]; null where the mesh has none.

static func _cut(mesh: Mesh, key: String) -> Dictionary:
	var fx := Transform3D(_frame(key), Vector3.ZERO)
	var box := fx * mesh.get_aabb()
	var parts: Array = TABLE[key]
	# the planes bounding each part (inside: n.dot(p) >= d)
	var planes := []
	for p in parts:
		var pl := []
		var z: Array = p.get("z", [0.0, 1.0])
		var lo := box.position + box.size * Vector3(p.x[0], p.y[0], z[0])
		var hi := box.position + box.size * Vector3(p.x[1], p.y[1], z[1])
		for ax in 3:
			var n := Vector3.ZERO
			n[ax] = 1.0
			pl.append([n, lo[ax]])
			pl.append([-n, -hi[ax]])
		if p.has("hinge"):
			var hl := _hinge(p, box)
			var u: Vector3 = (hl[1] - hl[0]).normalized()
			var back := Vector3(u.z, 0, -u.x)                 # perpendicular, towards low z
			if back.z > 0.0:
				back = -back
			pl.append([back, back.dot(hl[0])])
			pl.append([-back, -back.dot(hl[0]) - float(p.depth) * box.size.z])
		planes.append(pl)
	var body := ArrayMesh.new()
	var pieces_s := []                 # per part: [[polygons, attribute arrays, material, had tangents], ...]
	for p in parts:
		pieces_s.append([])
	for s in mesh.get_surface_count():
		var a := mesh.surface_get_arrays(s)
		var mat := mesh.surface_get_material(s)
		var v: PackedVector3Array = fx * (a[Mesh.ARRAY_VERTEX] as PackedVector3Array)
		if a[Mesh.ARRAY_NORMAL] != null:
			a[Mesh.ARRAY_NORMAL] = fx * (a[Mesh.ARRAY_NORMAL] as PackedVector3Array)
		var cols := [a[Mesh.ARRAY_NORMAL], a[Mesh.ARRAY_TEX_UV], a[Mesh.ARRAY_TEX_UV2], a[Mesh.ARRAY_COLOR]]
		var tan: bool = a[Mesh.ARRAY_TANGENT] != null
		var idx: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array(range(v.size()))
		var keep := []
		var got := []
		for p in parts:
			got.append([])
		for t in range(0, idx.size(), 3):
			var poly := []
			for k in 3:
				var i := idx[t + k]
				poly.append([v[i], _at(cols[0], i), _at(cols[1], i), _at(cols[2], i), _at(cols[3], i)])
			var placed := false
			for k in planes.size():
				if not _touches(poly, planes[k]):
					continue
				var res := _clip(poly, planes[k])
				if res[0].size() >= 3:
					got[k].append(res[0])
				keep.append_array(res[1])
				placed = true
				break
			if not placed:
				keep.append(poly)
		_add(body, keep, cols, mat, Vector3.ZERO, tan)
		for k in parts.size():
			if not got[k].is_empty():
				pieces_s[k].append([got[k], cols, mat, tan])
	var pieces := []
	for k in parts.size():
		if pieces_s[k].is_empty():
			continue
		var p: Dictionary = parts[k]
		var pivot := _pivot(p, pieces_s[k], box)
		var axis := Vector3.RIGHT
		if p.has("hinge"):
			var hl := _hinge(p, box)
			axis = (hl[1] - hl[0]).normalized()
		elif p.has("fin") or p.get("spin", "") == "y":
			axis = Vector3.UP
		var m := ArrayMesh.new()
		for ps in pieces_s[k]:
			_add(m, ps[0], ps[1], ps[2], pivot, ps[3])
		pieces.append([m, pivot, p.role, axis])
	return {"body": body, "pieces": pieces}


static func _frame(key: String) -> Basis:
	return BM_FRAME if key.begins_with("bm_") else Basis.IDENTITY


static func _hinge(p: Dictionary, box: AABB) -> Array:
	var a := box.position + box.size * Vector3(p.hinge[0][0], 0, p.hinge[0][1])
	var b := box.position + box.size * Vector3(p.hinge[1][0], 0, p.hinge[1][1])
	a.y = 0.0
	b.y = 0.0
	return [a, b]


static func _at(arr, i: int):
	return null if arr == null else arr[i]


static func _pivot(p: Dictionary, polys_s: Array, box: AABB) -> Vector3:
	var mn := Vector3.INF
	var mx := -Vector3.INF
	for ps in polys_s:
		for poly in ps[0]:
			for q in poly:
				mn = mn.min(q[0])
				mx = mx.max(q[0])
	var c := (mn + mx) * 0.5
	if p.has("hinge"):
		var hl := _hinge(p, box)
		var t := clampf((c.x - hl[0].x) / maxf(hl[1].x - hl[0].x, 0.0001), 0.0, 1.0)
		var h: Vector3 = (hl[0] as Vector3).lerp(hl[1], t)
		return Vector3(h.x, c.y, h.z)
	if p.has("pivot_z"):
		return Vector3(c.x, c.y, box.position.z + box.size.z * float(p.pivot_z))
	if p.has("fin"):
		return Vector3(c.x, c.y, box.position.z + box.size.z * float(p.fin))
	if p.has("hub") and (p.hub as Array).size() == 2:
		return Vector3(box.position.x + box.size.x * float(p.hub[0]), c.y, box.position.z + box.size.z * float(p.hub[1]))
	return c


## Adds polygons as one surface of m, moved by -off; the attributes the source surface has are kept.
static func _add(m: ArrayMesh, polys: Array, cols: Array, mat: Material, off: Vector3, tangents: bool) -> void:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var col := PackedColorArray()
	for poly in polys:
		for i in range(1, poly.size() - 1):
			for q in [poly[0], poly[i], poly[i + 1]]:
				v.append(q[0] - off)
				if cols[0] != null:
					n.append(q[1])
				if cols[1] != null:
					uv.append(q[2])
				if cols[2] != null:
					uv2.append(q[3])
				if cols[3] != null:
					col.append(q[4])
	if v.is_empty():
		return
	var a := []
	a.resize(Mesh.ARRAY_MAX)
	a[Mesh.ARRAY_VERTEX] = v
	if cols[0] != null:
		a[Mesh.ARRAY_NORMAL] = n
	if cols[1] != null:
		a[Mesh.ARRAY_TEX_UV] = uv
	if cols[2] != null:
		a[Mesh.ARRAY_TEX_UV2] = uv2
	if cols[3] != null:
		a[Mesh.ARRAY_COLOR] = col
	if tangents and cols[0] != null and cols[1] != null:
		var st := SurfaceTool.new()
		st.create_from_arrays(a)
		st.generate_tangents()
		a = st.commit_to_arrays()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, a)
	m.surface_set_material(m.get_surface_count() - 1, mat)


static func _touches(poly: Array, planes: Array) -> bool:
	for pl in planes:
		var any := false
		for q in poly:
			if (pl[0] as Vector3).dot(q[0]) >= pl[1]:
				any = true
				break
		if not any:
			return false
	return true


## Splits a polygon by the part's planes: [inside polygon, [outside polygons]].
static func _clip(poly: Array, planes: Array) -> Array:
	var outs := []
	var cur := poly
	for pl in planes:
		if cur.size() < 3:
			return [[], outs]
		var r := _split(cur, pl[0], pl[1])
		if r[1].size() >= 3:
			outs.append(r[1])
		cur = r[0]
	return [cur, outs]


static func _split(poly: Array, n: Vector3, d: float) -> Array:
	var inside := []
	var outside := []
	var c := poly.size()
	for i in c:
		var a: Array = poly[i]
		var b: Array = poly[(i + 1) % c]
		var da: float = n.dot(a[0]) - d
		var db: float = n.dot(b[0]) - d
		if da >= 0.0:
			inside.append(a)
		else:
			outside.append(a)
		if (da >= 0.0) != (db >= 0.0):
			var m := _mix(a, b, da / (da - db))
			inside.append(m)
			outside.append(m)
	return [inside, outside]


static func _mix(a: Array, b: Array, t: float) -> Array:
	var out := [(a[0] as Vector3).lerp(b[0], t), null, null, null, null]
	if a[1] != null:
		out[1] = (a[1] as Vector3).lerp(b[1], t).normalized()
	if a[2] != null:
		out[2] = (a[2] as Vector2).lerp(b[2], t)
	if a[3] != null:
		out[3] = (a[3] as Vector2).lerp(b[3], t)
	if a[4] != null:
		out[4] = (a[4] as Color).lerp(b[4], t)
	return out
