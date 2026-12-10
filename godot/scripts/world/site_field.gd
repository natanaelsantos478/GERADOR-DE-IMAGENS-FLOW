extends Node3D
## The campaign's structures standing in the battle area (battle.json "sites": power plants, ports, factories, bases):
## the game's models (artists' parts, pack/sites/<model>.glb) at their real place and size, sitting on the relief.
## Strong blasts wear them down; a wrecked one sinks into a blackened, broken heap. What they lost goes back to the
## campaign with the result (`result()`), so the plant or factory stays damaged after the battle.

const WRECK := 0.25            # health at or below which a structure is a ruin
const HP_PER_M := 5.0          # blast power a structure absorbs per metre of footprint (a 500 m plant: ~20 artillery hits)

var terrain: Terrain3D
var sites: Array = []          # [{ref, name, size, health, start, node, pos, wrecked}]
var _scenes := {}              # model -> PackedScene-like root (Node3D) loaded once


func build(pack: BattlePack, t: Terrain3D) -> void:
	terrain = t
	for s in pack.meta.get("sites", []):
		var root := _instance(pack.dir.path_join("sites").path_join("%s.glb" % s.model), s.model)
		if root == null:
			continue
		var pos := Vector3(float(s.x), 0.0, float(s.z))
		pos.y = terrain.data.get_height(pos)
		if is_nan(pos.y):
			continue
		add_child(root)
		_fit(root, float(s.size))
		root.position = pos
		# a dam lies across its river: the model's long axis (+Z) follows the flow (bearing clockwise from north;
		# local +X east, +Z south)
		root.rotation.y = deg_to_rad(180.0 - float(s.heading)) if s.has("heading") else float(hash(s.ref) % 360) * PI / 180.0
		var e := {"ref": s.ref, "name": s.get("name", ""), "size": float(s.size), "health": float(s.health), "start": float(s.health),
			"node": root, "pos": pos, "wrecked": false}
		sites.append(e)
		if e.health <= WRECK:
			_wreck(e, false)
	print("SITES ", sites.size())


## Loads a model once (glTF at run time) and returns a fresh copy.
func _instance(path: String, model: String) -> Node3D:
	if not _scenes.has(model):
		var proto: Node3D = null
		if FileAccess.file_exists(path):
			var doc := GLTFDocument.new()
			var state := GLTFState.new()
			if doc.append_from_file(path, state) == OK:
				proto = doc.generate_scene(state) as Node3D
		_scenes[model] = proto
	var p: Node3D = _scenes[model]
	return p.duplicate() if p != null else null


## Scales the model so its largest dimension spans `size` metres (the same rule as the globe's models).
func _fit(root: Node3D, size: float) -> void:
	var box := AABB()
	var first := true
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		var m := mi as MeshInstance3D
		var b := m.get_aabb()
		b = (root.global_transform.affine_inverse() * m.global_transform) * b if m.is_inside_tree() else m.transform * b
		box = b if first else box.merge(b)
		first = false
	var wide := maxf(box.size.y, maxf(box.size.x, box.size.z))
	if wide > 0.01:
		root.scale = Vector3.ONE * (size / wide)


## Blast at p: structures within reach lose health; returns those that just became ruins ([position, radius]).
func damage_near(p: Vector3, radius: float, power: float) -> Array:
	var out := []
	for e in sites:
		if e.wrecked:
			continue
		var reach: float = e.size * 0.5 + radius
		var d := Vector2(p.x - e.pos.x, p.z - e.pos.z).length()
		if d > reach:
			continue
		var k := 1.0 - d / reach
		e.health = maxf(0.0, e.health - power * k / (e.size * HP_PER_M))
		if e.health <= WRECK:
			_wreck(e, true)
			out.append([e.pos, e.size * 0.5])
	return out


## A ruin: the model squashed down and tilted, blackened by fire.
func _wreck(e: Dictionary, now: bool) -> void:
	e.wrecked = true
	var root: Node3D = e.node
	root.scale = Vector3(root.scale.x, root.scale.y * 0.3, root.scale.z)
	root.rotate_object_local(Vector3.RIGHT, deg_to_rad(4.0 + float(hash(e.ref) % 5)))
	var soot := StandardMaterial3D.new()
	soot.albedo_color = Color(0.09, 0.08, 0.07, 0.78)
	soot.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	soot.roughness = 1.0
	for mi in root.find_children("*", "MeshInstance3D", true, false):
		(mi as MeshInstance3D).material_overlay = soot
	if now:
		print("SITE DESTROYED ", e.ref, " ", e.name)


## Damage each structure took in this battle (0..1 of its health), for the campaign.
func result() -> Array:
	var out := []
	for e in sites:
		var lost: float = e.start - e.health
		if lost > 0.001:
			out.append({"ref": e.ref, "damage": snappedf(lost, 0.001)})
	return out


## Positions of the structures still standing (tests, camera).
func standing() -> Array:
	return sites.filter(func(e): return not e.wrecked).map(func(e): return e.pos)
