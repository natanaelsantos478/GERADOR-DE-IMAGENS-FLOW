class_name TerrainBuilder
extends RefCounted
## Builds the Terrain3D node from the pack: relief, ground materials per pixel and the colour map.

const GRID := 4096          # terrain vertices per side (pack relief is upsampled to this)
const REGION := 1024        # Terrain3D region size in vertices -> 4 x 4 regions

var terrain: Terrain3D


func create(parent: Node3D) -> Terrain3D:
	terrain = Terrain3D.new()
	terrain.name = "Terrain"
	if terrain.get("free_editor_textures") != null: terrain.set("free_editor_textures", false)
	terrain.region_size = REGION
	terrain.collision_mode = 1  # dynamic, around the camera
	# wide enough that men and wrecks far from the camera never fall through the ground
	if terrain.get("collision_radius") != null:
		terrain.set("collision_radius", 512)
	# extra render layer 20 = "ground only": decals (selection ring, craters) use it so they never paint trees or houses
	terrain.render_layers = 1 | (1 << 19)
	terrain.material = Terrain3DMaterial.new()
	terrain.assets = Terrain3DAssets.new()
	terrain.material.world_background = 0  # nothing outside the field
	terrain.material.auto_shader_enabled = false
	parent.add_child(terrain)
	return terrain


func import_pack(pack: BattlePack, world := {}) -> void:
	terrain.vertex_spacing = pack.span_m / GRID
	var h := pack.height.duplicate() as Image
	h.resize(GRID, GRID, Image.INTERPOLATE_CUBIC)
	var half := pack.span_m * 0.5
	RoadField.paved_n = 0
	if not world.is_empty():
		# streets cut into the relief: one ground under roads, sidewalks, grass and tanks
		var hd := h.get_data().to_float32_array()
		RoadField.grade(hd, GRID, terrain.vertex_spacing, -half, world)
		h = Image.create_from_data(GRID, GRID, false, Image.FORMAT_RF, hd.to_byte_array())
	var ctrl := _control_map(pack.cover)
	var col := pack.tint.duplicate() as Image
	col.resize(GRID, GRID, Image.INTERPOLATE_BILINEAR)
	terrain.data.import_images([h, ctrl, col], Vector3(-half, 0.0, -half), 0.0, 1.0)


func set_textures() -> void:
	GroundMaterials.build(terrain.assets)
	terrain.material.set_shader_param("blend_sharpness", 0.75)


## cover.png (base id, overlay id, blend) -> Terrain3D control map (uint32 bits stored in a float image).
func _control_map(cover: Image) -> Image:
	var n := cover.get_width()
	var src := cover.get_data()
	var lut := PackedFloat32Array()
	lut.resize(32 * 32 * 256)
	for b in 32:
		for o in 32:
			for bl in 256:
				var bits: int = Terrain3DUtil.enc_base(b) | Terrain3DUtil.enc_overlay(o) | Terrain3DUtil.enc_blend(bl)
				lut[(b * 32 + o) * 256 + bl] = Terrain3DUtil.as_float(bits)
	var out := PackedFloat32Array()
	out.resize(GRID * GRID)
	var step := float(n) / GRID
	for y in GRID:
		var row := int(y * step) * n
		var o_row := y * GRID
		for x in GRID:
			var i := (row + int(x * step)) * 3
			out[o_row + x] = lut[((src[i] & 31) * 32 + (src[i + 1] & 31)) * 256 + src[i + 2]]
	return Image.create_from_data(GRID, GRID, false, Image.FORMAT_RF, out.to_byte_array())
