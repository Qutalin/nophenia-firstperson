extends Node

const DEBUG_PATH := "user://firstperson_debug.txt"
const TOGGLE_KEY := KEY_F10
const EYE_HEIGHT := 0.075
const EYE_FORWARD := -0.02
const TURN_SMOOTHING := 0.18
const HIDE_IN_FP := ["head", "hair_loops", "hair_ribbon", "ribbon", "angel_wings", "scarf"]

var _first_person := false
var _nia: Node = null
var _cam: Camera3D = null
var _saved: Dictionary = {}
var _body_yaw := 0.0
var _body_yaw_ready := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	process_priority = 100
	_dbg("mod loaded, F10 toggles view")


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and not key.echo and key.keycode == TOGGLE_KEY:
			_toggle()
			get_viewport().set_input_as_handled()


func _process(delta: float) -> void:
	if not _first_person:
		return
	var nia := _find_nia()
	if nia == null:
		return
	if nia != _nia or not is_instance_valid(_nia):
		_nia = nia
		_capture_saved(nia)
		_hide_head_parts(nia, true)
		_body_yaw_ready = false
		_dbg("new stage captured")
	if _cam == null or not is_instance_valid(_cam):
		_cam = _make_camera(nia)
	_update_camera(nia, delta)


func _toggle() -> void:
	var nia := _find_nia()
	if nia == null:
		_dbg("toggle failed: nia not found")
		return
	if not _first_person:
		_first_person = true
		_nia = nia
		_capture_saved(nia)
		_hide_head_parts(nia, true)
		_body_yaw_ready = false
		_cam = _make_camera(nia)
		_dbg("first person ON")
	else:
		_first_person = false
		_hide_head_parts(nia, false)
		if _cam and is_instance_valid(_cam):
			_cam.queue_free()
		_cam = null
		_restore(nia)
		_saved.clear()
		_nia = null
		_body_yaw_ready = false
		_dbg("first person OFF")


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
	if chara:
		if not _body_yaw_ready:
			_body_yaw = chara.rotation.y
			_body_yaw_ready = true
		var weight := 1.0 - exp(-delta / TURN_SMOOTHING)
		_body_yaw = lerp_angle(_body_yaw, cam_box.rotation.y, weight)
		chara.rotation.y = _body_yaw
	var basis := cam_box.global_transform.basis
	var head := _head_position(nia)
	if head == Vector3.ZERO:
		head = nia.global_position + Vector3.UP * 1.35
	var pos := head + basis.y * EYE_HEIGHT + basis.z * EYE_FORWARD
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
		var mi := nia.get_node_or_null("chara/Armature/Skeleton3D/" + mesh_name) as Node3D
		if mi:
			_saved["meshes"][mesh_name] = mi.visible


func _hide_head_parts(nia: Node, hide: bool) -> void:
	var meshes: Dictionary = _saved.get("meshes", {})
	for mesh_name in HIDE_IN_FP:
		var mi := nia.get_node_or_null("chara/Armature/Skeleton3D/" + mesh_name) as Node3D
		if mi == null:
			continue
		if hide:
			mi.visible = false
		else:
			mi.visible = bool(meshes.get(mesh_name, mi.visible))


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
