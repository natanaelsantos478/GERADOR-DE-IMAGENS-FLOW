class_name GroundMaterials
extends RefCounted
## Terrain3D texture list. Order is the material id used in cover.png (tools/godot/test_pack.py).
## Textures: ambientCG CC0, packed albedo+height / normal(GL)+roughness, 1024 px.

const LIST := [
	# name, file stem, metres per texture repeat, detiling rotation
	["grass", "grass", 3.0, 0.35],
	["grass_dirt", "grass_dirt", 4.0, 0.35],
	["forest_floor", "forest_floor", 3.0, 0.4],
	["dirt", "dirt", 4.0, 0.3],
	["rock", "rock", 6.0, 0.25],
	["gravel", "gravel", 2.5, 0.3],
	["sand", "sand", 4.0, 0.3],
	["asphalt", "asphalt", 5.0, 0.15],
	# other climates (tools/godot/ground_textures.py)
	["snow", "snow", 6.0, 0.3],
	["ice", "ice", 8.0, 0.3],
	["dune_sand", "dune_sand", 6.0, 0.3],
	["cracked_earth", "cracked_earth", 5.0, 0.3],
	["dry_grass", "dry_grass", 4.0, 0.35],
	["red_soil", "red_soil", 4.0, 0.3],
	["tundra", "tundra", 4.0, 0.35],
	["leaf_litter", "leaf_litter", 3.0, 0.4],
	["mud", "mud", 4.0, 0.3],
	["scree", "scree", 4.0, 0.3],
	["rock_layered", "rock_layered", 8.0, 0.25],
	["rock_dark", "rock_dark", 7.0, 0.25],
	["riverbed", "riverbed", 3.0, 0.3],
	# variants of a family, chosen per area by the satellite colour
	["snow_wind", "snow_wind", 6.0, 0.3],
	["snow_smooth", "snow_smooth", 8.0, 0.3],
	["sand_pale", "sand_pale", 5.0, 0.3],
	["sand_ripple", "sand_ripple", 5.0, 0.3],
	["grass_bright", "grass_bright", 3.0, 0.35],
	["grass_dark", "grass_dark", 3.0, 0.35],
	["rock_red", "rock_red", 7.0, 0.25],
	["rock_moss", "rock_moss", 6.0, 0.25],
	["dirt_ochre", "dirt_ochre", 4.0, 0.3],
]


static func build(assets: Terrain3DAssets) -> void:
	for i in LIST.size():
		var e: Array = LIST[i]
		var t := Terrain3DTextureAsset.new()
		t.name = e[0]
		t.id = i
		t.albedo_texture = load("res://assets/ground/%s_alb_ht.png" % e[1])
		t.normal_texture = load("res://assets/ground/%s_nrm_rgh.png" % e[1])
		t.uv_scale = 1.0 / float(e[2])
		t.detiling_rotation = e[3]
		t.detiling_shift = 0.25
		t.normal_depth = 1.0
		t.ao_strength = 0.6
		if e[0] == "forest_floor":
			# under the canopy: moss and shade, so gaps between crowns read as wood, not bare earth
			t.albedo_color = Color(0.5, 0.62, 0.4)
		assets.set_texture_asset(i, t)
