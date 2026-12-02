class_name WaterField
extends MeshInstance3D
## Rivers and lakes: one surface mesh over the wet cells of water.bin (level per cell, NaN = dry; the pack
## builder already dug the bed below it). Colour and clarity from region.json (Claude) or the climate.

# look -> [shallow colour, deep colour, metres until the bottom disappears]
const LOOKS := {
	"clear_blue": [Color(0.22, 0.46, 0.48), Color(0.03, 0.14, 0.21), 4.0],
	"green_blue": [Color(0.24, 0.40, 0.32), Color(0.04, 0.12, 0.12), 2.5],
	"green_brown_silty": [Color(0.38, 0.40, 0.27), Color(0.09, 0.13, 0.09), 1.3],
	"brown_muddy": [Color(0.44, 0.35, 0.22), Color(0.16, 0.12, 0.07), 0.6],
	"dark_peaty": [Color(0.22, 0.17, 0.10), Color(0.03, 0.03, 0.02), 1.0],
}
const BY_BIOME := {"arid": "green_brown_silty", "tropical": "brown_muddy", "mediterranean": "green_blue",
	"temperate": "green_blue", "boreal": "dark_peaty", "polar": "clear_blue"}

var cells := 0


func build(pack: BattlePack) -> bool:
	var w = pack.meta.get("water")
	if w == null:
		return false
	var n: int = w.n
	var lv := FileAccess.get_file_as_bytes(pack.dir.path_join(w.file)).to_float32_array()
	if lv.size() != n * n:
		push_warning("water.bin has the wrong size")
		return false
	var cell := pack.span_m / n
	var half := pack.span_m * 0.5
	# corner level = mean of the wet cells around it
	var m := n + 1
	var corner := PackedFloat32Array()
	corner.resize(m * m)
	var count := PackedInt32Array()
	count.resize(m * m)
	for j in n:
		for i in n:
			var h := lv[j * n + i]
			if is_nan(h):
				continue
			for c in [j * m + i, j * m + i + 1, (j + 1) * m + i, (j + 1) * m + i + 1]:
				corner[c] += h
				count[c] += 1
	var verts := PackedVector3Array()
	var index_of := PackedInt32Array()
	index_of.resize(m * m)
	index_of.fill(-1)
	for k in m * m:
		if count[k] > 0:
			index_of[k] = verts.size()
			verts.append(Vector3(-half + (k % m) * cell, corner[k] / count[k], -half + (k / m) * cell))
	var idx := PackedInt32Array()
	for j in n:
		for i in n:
			if is_nan(lv[j * n + i]):
				continue
			var a := index_of[j * m + i]
			var b := index_of[j * m + i + 1]
			var c := index_of[(j + 1) * m + i + 1]
			var d := index_of[(j + 1) * m + i]
			idx.append_array([a, b, c, a, c, d])
			cells += 1
	if cells == 0:
		return false
	var normals := PackedVector3Array()
	normals.resize(verts.size())
	normals.fill(Vector3.UP)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = idx
	var am := ArrayMesh.new()
	am.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh = am
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	material_override = _material(pack)
	print("WATER cells ", cells, " vertices ", verts.size())
	return true


func _material(pack: BattlePack) -> ShaderMaterial:
	var look: String = BY_BIOME.get(pack.biome, "green_blue")
	var region = (JSON.parse_string(FileAccess.get_file_as_string(pack.dir.path_join("region.json"))) if FileAccess.file_exists(pack.dir.path_join("region.json")) else null)
	if region is Dictionary and region.get("water", {}).get("look", "") in LOOKS:
		look = region.water.look
	var mat := ShaderMaterial.new()
	mat.shader = load("res://shaders/water.gdshader")
	mat.set_shader_parameter("shallow", LOOKS[look][0])
	mat.set_shader_parameter("deep", LOOKS[look][1])
	mat.set_shader_parameter("clarity", LOOKS[look][2])
	for p in [["wave_a", 0.0, 4.0], ["wave_b", 0.35, 6.0]]:
		var noise := FastNoiseLite.new()
		noise.frequency = 0.012 if p[0] == "wave_a" else 0.02
		noise.seed = 11 if p[0] == "wave_a" else 29
		var tex := NoiseTexture2D.new()
		tex.width = 512
		tex.height = 512
		tex.seamless = true
		tex.as_normal_map = true
		tex.bump_strength = p[2]
		tex.noise = noise
		mat.set_shader_parameter(p[0], tex)
	print("WATER look ", look)
	return mat
