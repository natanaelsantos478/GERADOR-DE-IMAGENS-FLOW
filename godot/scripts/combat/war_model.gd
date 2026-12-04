class_name WarModel
## Shared helpers for vehicles and aircraft: load a model at a real size, paint it, burn it.


## The model scaled so its longest horizontal side is `length`, centred, standing on y = 0, turned by `yaw_fix` so that
## +Z is its nose. Textured models (Sketchfab, assets/vehicles/sf) keep their own materials: pass keep_materials.
static func make(path: String, length: float, yaw_fix: float, tint: Color, keep_materials := false) -> Node3D:
	var inner: Node3D = (load(path) as PackedScene).instantiate()
	var box := _bounds(inner, Transform3D.IDENTITY)
	var s := length / maxf(box.size.x, box.size.z)
	var mid := box.get_center()
	inner.transform = Transform3D(Basis(Vector3.UP, yaw_fix).scaled(Vector3.ONE * s), Vector3.ZERO) \
		* Transform3D(Basis.IDENTITY, Vector3(-mid.x, -box.position.y, -mid.z)) * inner.transform
	var root := Node3D.new()
	root.add_child(inner)
	if not keep_materials:
		paint(root, tint)
	return root


static func _bounds(n: Node, xf: Transform3D) -> AABB:
	var here := xf
	if n is Node3D:
		here = xf * (n as Node3D).transform
	var out := AABB()
	var first := true
	if n is MeshInstance3D and (n as MeshInstance3D).mesh:
		out = here * (n as MeshInstance3D).mesh.get_aabb()
		first = false
	for c in n.get_children():
		var b := _bounds(c, here)
		if b.size != Vector3.ZERO:
			out = b if first else out.merge(b)
			first = false
	return out


static func paint(n: Node, tint: Color) -> void:
	var m := StandardMaterial3D.new()
	m.albedo_color = tint
	m.roughness = 0.8
	m.metallic = 0.15
	for mi in n.find_children("*", "MeshInstance3D", true, false):
		(mi as MeshInstance3D).material_override = m


## Fire and a black smoke column that keep going on a wreck: Unity Labs' Flame02 flipbook (looping, a few overlapping
## sprites at random phases) under Kenney smoke puffs. Shares CombatFx's cached materials. `_soft` is unused (old API).
static func burn(parent: Node3D, _soft: Texture2D, at: Vector3) -> void:
	CombatFx._spawn(parent, at + Vector3(0, 1.6, 0), "flame", {"amount": 4, "life": 1.6, "scale": Vector2(4.0, 5.5),
		"colour": Color(1, 1, 1, 0.95), "speed": Vector2(0.2, 0.6), "spread": 10.0, "gravity": Vector3(0, 0.5, 0),
		"radius": 0.7, "anim": 1.0, "fade_in": true, "fade_at": 0.7, "loop": true})
	CombatFx._spawn(parent, at + Vector3(0, 2.0, 0), "smoke", {"amount": 18, "life": 9.0, "scale": Vector2(2.5, 3.5),
		"grow": 3.0, "colour": Color(0.1, 0.1, 0.1, 0.8), "speed": Vector2(1.8, 3.0), "spread": 12.0,
		"gravity": Vector3(0.4, 0.4, 0), "radius": 0.8, "variant": true, "fade_in": true, "loop": true})
