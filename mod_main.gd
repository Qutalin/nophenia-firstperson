extends Node

const DEBUG_PATH := "user://firstperson_debug.txt"
const TOGGLE_KEY := KEY_F10
const EYE_HEIGHT := 0.075
const EYE_FORWARD := -0.02
const TURN_SMOOTHING := 0.07
const HIDE_IN_FP := ["head", "hair_loops", "hair_ribbon", "ribbon", "angel_wings", "scarf", "HeadItems", "Hat", "Hat red", "Glasses red", "Glasses round"]
const FP_HIDDEN_LAYER := 2
const HEAD_YAW_LIMIT_DEG := 54.0
const SIZE_PREFIX := "DO:SIZE:"
const SIZE_MIN := 0.1
const SIZE_MAX := 10.0
const SIZE_INTERVAL := 0.35
const SIZE_RESEND := 3.0
const HEAD_SEND_INTERVAL := 0.1

var _first_person := false
var _nia: Node = null
var _cam: Camera3D = null
var _saved: Dictionary = {}
var _body_yaw := 0.0
var _body_yaw_ready := false
var _cam_layers := 1
var _head_turn := 0.0
var _head_sent := 999.0
var _head_timer := 0.0
var _remote_heads: Dictionary = {}
var _remote_sizes: Dictionary = {}
var _size_hooked := {}
var _size_timer := 0.0
var _size_resend := 0.0
var _size_last_sent := Vector3(-1.0, -1.0, -1.0)
var _chsize_present := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 500
	_dbg("mod loaded, F10 toggles view")


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo and key.keycode == TOGGLE_KEY:
			_toggle()
			get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	_size_tick(delta)
	if not _first_person:
		return
	var nia := _find_nia()
	if nia == null:
		return
	if nia != _nia or not is_instance_valid(_nia):
		_nia = nia
		_capture_saved(nia)
		_body_yaw_ready = false
		_dbg("new stage captured")
	if _cam == null or not is_instance_valid(_cam):
		_cam = _make_camera(nia)
	_hide_head_parts(nia, true)
	_update_camera(nia, delta)
	_send_head_tick(delta)


func _toggle() -> void:
	var nia := _find_nia()
	if nia == null:
		_dbg("toggle failed: nia not found")
		return
	if not _first_person:
		_first_person = true
		_nia = nia
		_capture_saved(nia)
		_body_yaw_ready = false
		_cam = _make_camera(nia)
		_hide_head_parts(nia, true)
		_head_sent = 999.0
		_dbg("first person ON")
	else:
		_first_person = false
		_hide_head_parts(nia, false)
		_reset_head_turn(nia)
		_send_head_zero()
		if _cam and is_instance_valid(_cam):
			_cam.queue_free()
		_cam = null
		_restore(nia)
		_saved.clear()
		_nia = null
		_body_yaw_ready = false
		_dbg("first person OFF")


func _send_head_zero() -> void:
	var ps := _player_sync()
	if ps != null:
		ps.call("send_action", "HEAD:0")
	_head_sent = 0.0


func _reset_head_turn(nia: Node) -> void:
	var skel := nia.get_node_or_null("chara/Armature/Skeleton3D") as Skeleton3D
	if skel == null:
		return
	var idx := skel.find_bone("Head")
	if idx >= 0:
		skel.reset_bone_pose(idx)


func _make_camera(nia: Node) -> Camera3D:
	var view := nia.get_node_or_null("cam_box/cam_arm/cam_arm_fix/view") as Camera3D
	var cam := Camera3D.new()
	cam.name = "fp_camera"
	cam.top_level = true
	if view:
		cam.fov = view.fov
		cam.near = view.near
		cam.far = view.far
		cam.cull_mask = view.cull_mask
	_cam_layers = cam.cull_mask
	cam.cull_mask = _cam_layers & ~(1 << (FP_HIDDEN_LAYER - 1))
	get_tree().root.add_child(cam)
	cam.current = true
	return cam


func _update_camera(nia: Node, delta: float) -> void:
	if _cam == null:
		return
	var cam_box := nia.get_node_or_null("cam_box") as Node3D
	if cam_box == null:
		return
	var chara := nia.get_node_or_null("chara") as Node3D
	var head_turn := 0.0
	if chara:
		if not _body_yaw_ready:
			_body_yaw = cam_box.rotation.y
			chara.rotation.y = _body_yaw
			_body_yaw_ready = true
		var limit := deg_to_rad(HEAD_YAW_LIMIT_DEG)
		var diff := wrapf(cam_box.rotation.y - _body_yaw, -PI, PI)
		var weight := 1.0 - exp(-delta / TURN_SMOOTHING)
		var moving := false
		if nia is CharacterBody3D:
			var vel: Vector3 = (nia as CharacterBody3D).velocity
			moving = Vector2(vel.x, vel.z).length() > 0.1
		if moving:
			_body_yaw = lerp_angle(_body_yaw, cam_box.rotation.y, weight)
		elif absf(diff) > limit:
			_body_yaw = lerp_angle(_body_yaw, cam_box.rotation.y - signf(diff) * limit, weight)
		chara.rotation.y = _body_yaw
		head_turn = clampf(wrapf(cam_box.rotation.y - _body_yaw, -PI, PI), -limit, limit)
	_head_turn = head_turn
	var basis := cam_box.global_transform.basis
	var head := _head_position(nia)
	if head == Vector3.ZERO:
		head = nia.global_position + Vector3.UP * 1.35
	var height_scale := 1.0
	var width_scale := 1.0
	if chara:
		height_scale = absf(chara.scale.y)
		width_scale = maxf(absf(chara.scale.x), absf(chara.scale.z))
	if height_scale < 0.01:
		height_scale = 1.0
	if width_scale < 0.01:
		width_scale = 1.0
	var pos := head + basis.y * (EYE_HEIGHT * height_scale) + basis.z * (EYE_FORWARD * width_scale)
	_cam.global_transform = Transform3D(basis, pos)
	_cam.current = true


func _head_position(nia: Node) -> Vector3:
	var skel := nia.get_node_or_null("chara/Armature/Skeleton3D") as Skeleton3D
	if skel == null:
		return Vector3.ZERO
	var idx := skel.find_bone("Head")
	if idx < 0:
		return Vector3.ZERO
	return skel.global_transform * skel.get_bone_global_pose(idx).origin


func _send_head_tick(delta: float) -> void:
	_head_timer += delta
	if _head_timer < HEAD_SEND_INTERVAL:
		return
	_head_timer = 0.0
	var deg := rad_to_deg(_head_turn)
	if absf(deg - _head_sent) < 0.5:
		return
	var ps := _player_sync()
	if ps == null:
		return
	_head_sent = deg
	ps.call("send_action", "HEAD:%.1f" % deg)


func _player_sync() -> Node:
	var mp := get_tree().get_first_node_in_group("mp")
	if mp == null:
		return null
	var client = mp.get("client")
	if not (client is Node):
		return null
	return (client as Node).get_node_or_null("PlayerSync")


func _apply_remote_heads() -> void:
	if _remote_heads.is_empty():
		return
	var mp := get_tree().get_first_node_in_group("mp")
	if mp == null:
		return
	var client = mp.get("client")
	if not (client is Node):
		return
	var manager: Node = (client as Node).get_node_or_null("PuppetManager")
	if manager == null:
		return
	for player_id in _remote_heads.keys():
		var target: float = float(_remote_heads[player_id])
		var puppet = manager.call("get_puppet", player_id)
		if puppet == null or not is_instance_valid(puppet):
			continue
		var nia = puppet.get("nia_instance")
		if nia == null or not is_instance_valid(nia):
			continue
		var skel := nia.get_node_or_null("chara/Armature/Skeleton3D") as Skeleton3D
		if skel == null:
			continue
		var idx := skel.find_bone("Head")
		if idx < 0:
			continue
		if not skel.has_meta("fp_head_base"):
			skel.set_meta("fp_head_base", skel.get_bone_global_pose(idx).basis)
		var base: Basis = skel.get_meta("fp_head_base")
		var nb := _head_rotated(skel, base, target)
		var pose := skel.get_bone_global_pose(idx)
		skel.set_bone_global_pose(idx, Transform3D(nb, pose.origin))


func _head_rotated(skel: Skeleton3D, basis: Basis, angle: float) -> Basis:
	var axis := skel.global_transform.basis.inverse() * Vector3.UP
	if axis.length_squared() < 0.000000000001:
		return basis
	return Basis(axis.normalized(), angle) * basis


func _size_tick(delta: float) -> void:
	_hook_size_clients()
	_apply_remote_heads()
	_chsize_present = _find_chsize() != null
	if not _chsize_present:
		_size_timer += delta
		_size_resend += delta
		if _size_timer >= SIZE_INTERVAL:
			_size_timer = 0.0
			var force := _size_resend >= SIZE_RESEND
			if force:
				_size_resend = 0.0
			_broadcast_size(force)
	if _chsize_present:
		return
	for player_id in _remote_sizes.keys():
		_apply_size_to_puppet(player_id, _remote_sizes[player_id])


func _find_chsize() -> Node:
	var ml := get_tree().root.get_node_or_null("ModLoader")
	if ml == null:
		return null
	for c in ml.get_children():
		if str(c.name).begins_with("local-chsize"):
			return c
	return null


func _hook_size_clients() -> void:
	for node in get_tree().root.find_children("*", "Node", true, false):
		if not node.has_signal("player_message"):
			continue
		if _size_hooked.has(node):
			continue
		node.player_message.connect(_on_size_message)
		_size_hooked[node] = true


func _on_size_message(player_id: int, message: String, _player_name: String) -> void:
	if message.begins_with("DO:HEAD:"):
		_remote_heads[player_id] = deg_to_rad(message.substr(8).to_float())
		return
	if not message.begins_with(SIZE_PREFIX):
		return
	var parts := message.substr(SIZE_PREFIX.length()).split(",")
	if parts.size() < 3:
		return
	var size := Vector3(
		clampf(parts[0].to_float(), SIZE_MIN, SIZE_MAX),
		clampf(parts[1].to_float(), SIZE_MIN, SIZE_MAX),
		clampf(parts[2].to_float(), SIZE_MIN, SIZE_MAX)
	)
	_remote_sizes[player_id] = size
	if _chsize_present:
		return
	_apply_size_to_puppet(player_id, size)


func _broadcast_size(force: bool) -> void:
	var player := get_tree().get_first_node_in_group("player")
	if player == null:
		return
	var chara := player.get_node_or_null("chara") as Node3D
	if chara == null:
		return
	var size := chara.scale
	if not force and size.distance_to(_size_last_sent) < 0.01:
		return
	var mp := get_tree().get_first_node_in_group("mp")
	if mp == null:
		return
	var client = mp.get("client")
	if not (client is Node):
		return
	var ps: Node = (client as Node).get_node_or_null("PlayerSync")
	if ps == null or not ps.has_method("send_action"):
		return
	_size_last_sent = size
	ps.call("send_action", "SIZE:%.3f,%.3f,%.3f" % [size.x, size.y, size.z])


func _apply_size_to_puppet(player_id: int, size: Vector3) -> void:
	var mp := get_tree().get_first_node_in_group("mp")
	if mp == null:
		return
	var client = mp.get("client")
	if not (client is Node):
		return
	var manager: Node = (client as Node).get_node_or_null("PuppetManager")
	if manager == null:
		return
	var puppet = manager.call("get_puppet", player_id)
	if puppet == null or not is_instance_valid(puppet):
		return
	var nia = puppet.get("nia_instance")
	if nia == null or not is_instance_valid(nia):
		return
	var chara := nia.get_node_or_null("chara") as Node3D
	if chara == null:
		return
	if not chara.scale.is_equal_approx(size):
		chara.scale = size
	var col := nia.get_node_or_null("collider") as CollisionShape3D
	if col == null or not (col.shape is CapsuleShape3D):
		return
	if not col.has_meta("size_base"):
		col.set_meta("size_base_h", (col.shape as CapsuleShape3D).height)
		col.set_meta("size_base_r", (col.shape as CapsuleShape3D).radius)
		col.set_meta("size_base_y", col.position.y)
		col.set_meta("size_base", true)
	var h: float = float(col.get_meta("size_base_h")) * size.y
	var r: float = min(float(col.get_meta("size_base_r")) * min(size.x, size.z), h * 0.5)
	if not is_equal_approx((col.shape as CapsuleShape3D).height, h) or not is_equal_approx((col.shape as CapsuleShape3D).radius, r):
		var shape := col.shape.duplicate() as CapsuleShape3D
		shape.height = h
		shape.radius = r
		col.shape = shape
	col.position.y = float(col.get_meta("size_base_y")) * size.y


func _capture_saved(nia: Node) -> void:
	_saved.clear()
	var arm := nia.get_node_or_null("cam_box/cam_arm") as SpringArm3D
	if arm:
		_saved["arm_length"] = arm.spring_length
	var fix := nia.get_node_or_null("cam_box/cam_arm/cam_arm_fix") as Node3D
	if fix:
		_saved["fix_z"] = fix.position.z
	_saved["meshes"] = {}
	for mesh_name in HIDE_IN_FP:
		var mi := _find_named(nia, mesh_name)
		if mi:
			var layer := 1
			if mi is VisualInstance3D:
				layer = (mi as VisualInstance3D).layers
			_saved["meshes"][mesh_name] = {"visible": mi.visible, "layers": layer}


func _find_named(root: Node, target: String) -> Node3D:
	if root is Node3D and str(root.name) == target:
		return root
	for c in root.get_children():
		var found := _find_named(c, target)
		if found != null:
			return found
	return null


func _hide_head_parts(nia: Node, hide: bool) -> void:
	var meshes: Dictionary = _saved.get("meshes", {})
	for mesh_name in HIDE_IN_FP:
		var mi := _find_named(nia, mesh_name)
		if mi == null:
			continue
		var saved: Dictionary = meshes.get(mesh_name, {})
		if hide:
			if mi is VisualInstance3D:
				var vi := mi as VisualInstance3D
				vi.layers = 1 << (FP_HIDDEN_LAYER - 1)
		else:
			if mi is VisualInstance3D and saved.has("layers"):
				(mi as VisualInstance3D).layers = int(saved["layers"])
			mi.visible = bool(saved.get("visible", mi.visible))


func _restore(nia: Node) -> void:
	var arm := nia.get_node_or_null("cam_box/cam_arm") as SpringArm3D
	if arm and _saved.has("arm_length"):
		arm.spring_length = _saved["arm_length"]
	var fix := nia.get_node_or_null("cam_box/cam_arm/cam_arm_fix") as Node3D
	if fix and _saved.has("fix_z"):
		fix.position.z = _saved["fix_z"]
	var view := nia.get_node_or_null("cam_box/cam_arm/cam_arm_fix/view") as Camera3D
	if view:
		view.current = true


func _find_nia() -> Node:
	return _search(get_tree().root)


func _search(node: Node) -> Node:
	if node is CharacterBody3D and node.get_node_or_null("cam_box") != null and node.get_node_or_null("chara") != null:
		return node
	for child in node.get_children():
		var found := _search(child)
		if found != null:
			return found
	return null


func _dbg(text: String) -> void:
	ModLoaderLog.info(text, "firstperson")
	var f := FileAccess.open(DEBUG_PATH, FileAccess.READ_WRITE)
	if f == null:
		f = FileAccess.open(DEBUG_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_line(Time.get_datetime_string_from_system() + "  " + text)
	f.close()