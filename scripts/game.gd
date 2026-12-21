extends Node3D

## Playable road builder: curved roads, one diamond interchange, lane traffic.

const MAP_HALF := 110.0

var network := RoadNetwork.new()
var traffic := TrafficSim.new()

var camera: Camera3D
var road_root: Node3D
var vehicle_root: Node3D
var preview_root: Node3D

var mode: String = "road"
var playing: bool = false
var testing: bool = false
var selected_edge_id: int = -1
const SAVE_PATH := "user://traffic_builder_layout.json"

var yaw: float = 0.85
var pitch: float = -0.72
var cam_dist: float = 78.0
var cam_target: Vector3 = Vector3.ZERO
var yaw_goal: float = 0.85
var pitch_goal: float = -0.72
var dist_goal: float = 78.0
var target_goal: Vector3 = Vector3.ZERO

var road_stage: String = "idle"
var curve_start: Vector3 = Vector3.ZERO
var curve_end: Vector3 = Vector3.ZERO
var curve_bend: Vector3 = Vector3.ZERO
var start_dir: Vector3 = Vector3.ZERO
var press_point: Vector3 = Vector3.ZERO
var dragged: bool = false

var placing: bool = false
var place_center: Vector3 = Vector3.ZERO
var place_yaw: float = 0.0
var orbiting: bool = false
var panning: bool = false
var last_mouse: Vector2 = Vector2.ZERO

var hint_label: Label
var status_label: Label
var tool_label: Label
var road_button: Button
var interchange_button: Button
var delete_button: Button
var play_button: Button
var undo_button: Button
var save_button: Button
var load_button: Button

var vehicle_nodes: Dictionary = {}
var built_version: int = -1
var undo_stack: Array = []


func _ready() -> void:
	traffic.setup(network)
	_build_world()
	_build_ui()
	_refresh_roads()
	_update_camera(1.0)
	_set_status()


func _process(delta: float) -> void:
	_update_camera(delta)
	if not testing and playing:
		traffic.step(delta)
	_sync_vehicles()
	if road_stage != "idle" or placing:
		_update_preview()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		_on_mouse_button(event)
	elif event is InputEventMouseMotion:
		_on_mouse_motion(event)
	elif event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE:
			_toggle_play()
		elif event.keycode == KEY_1:
			_set_mode("road")
		elif event.keycode == KEY_2:
			_set_mode("interchange")
		elif event.keycode == KEY_3:
			_set_mode("delete")
		elif event.keycode == KEY_Z and (event.ctrl_pressed or event.meta_pressed):
			_undo()
		elif event.keycode == KEY_S and (event.ctrl_pressed or event.meta_pressed):
			api_save_layout()
		elif event.keycode == KEY_O and (event.ctrl_pressed or event.meta_pressed):
			api_load_layout()
		elif event.keycode == KEY_DELETE or event.keycode == KEY_BACKSPACE:
			if selected_edge_id != -1:
				api_delete_selected()
		elif event.keycode == KEY_ESCAPE:
			_cancel_tool()
			selected_edge_id = -1
			_refresh_roads(true)
			_set_status()


func api_add_road(a: Vector3, b: Vector3) -> bool:
	_push_undo()
	var added := network.add_player_road(a, b)
	if added:
		_after_network_change()
	else:
		undo_stack.pop_back()
	return added


func api_add_curve(start: Vector3, end: Vector3, bend: Vector3) -> bool:
	_push_undo()
	var added := network.add_player_curve(network.make_curve(start, end, bend, Vector3.ZERO))
	if added:
		_after_network_change()
	else:
		undo_stack.pop_back()
	return added


func api_place_interchange(center: Vector3, yaw_radians: float) -> bool:
	_push_undo()
	var placed := network.place_diamond(center, yaw_radians)
	if placed:
		_after_network_change()
	else:
		undo_stack.pop_back()
	return placed


func api_undo() -> bool:
	return _undo()


func api_select_road_at(point: Vector3) -> int:
	var edge_id := network.pick_edge(point)
	selected_edge_id = edge_id
	_refresh_roads(true)
	_set_status()
	return edge_id


func api_delete_road(edge_id: int) -> bool:
	if not network.has_edge(edge_id):
		return false
	_push_undo()
	var removed := network.delete_road(edge_id)
	if removed:
		if not network.has_edge(selected_edge_id):
			selected_edge_id = -1
		_after_network_change()
	else:
		undo_stack.pop_back()
	return removed


func api_delete_selected() -> bool:
	if selected_edge_id == -1:
		return false
	return api_delete_road(selected_edge_id)


func api_save_layout(path: String = SAVE_PATH) -> bool:
	var data := network.to_save_dict()
	var json := JSON.stringify(data, "\t")
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return false
	file.store_string(json)
	_set_status()
	return true


func api_load_layout(path: String = SAVE_PATH) -> bool:
	if not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var text := file.get_as_text()
	var parsed: Variant = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	_push_undo()
	if not network.from_save_dict(parsed):
		undo_stack.pop_back()
		return false
	selected_edge_id = -1
	_cancel_tool()
	_after_network_change()
	return true


func api_set_playing(on: bool) -> void:
	playing = on
	traffic.playing = on
	_set_status()


func api_step(dt: float) -> void:
	traffic.step(dt)
	_sync_vehicles()


func api_stats() -> Dictionary:
	var stats := traffic.stats()
	stats["nodes"] = network.node_count()
	stats["edges"] = network.edge_count()
	stats["components"] = network.connected_components()
	stats["has_interchange"] = network.has_interchange
	stats["playing"] = playing
	return stats


func _on_mouse_button(event: InputEventMouseButton) -> void:
	if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
		dist_goal = clampf(dist_goal - 5.0, 20.0, 160.0)
		return
	if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
		dist_goal = clampf(dist_goal + 5.0, 20.0, 160.0)
		return
	if event.button_index == MOUSE_BUTTON_RIGHT:
		orbiting = event.pressed
		last_mouse = event.position
		return
	if event.button_index == MOUSE_BUTTON_MIDDLE:
		panning = event.pressed
		last_mouse = event.position
		return
	if event.button_index != MOUSE_BUTTON_LEFT:
		return

	var hit = _ground_hit(event.position)
	if hit == null:
		return
	var point: Vector3 = network.preview_snap(hit)

	if mode == "interchange":
		if event.pressed:
			placing = true
			place_center = point
			place_yaw = 0.0
			press_point = point
		elif placing:
			placing = false
			var delta: Vector3 = point - place_center
			if Vector2(delta.x, delta.z).length() >= 6.0:
				place_yaw = atan2(delta.z, delta.x)
			api_place_interchange(place_center, place_yaw)
			_clear_preview()
		return

	if mode == "delete":
		if event.pressed:
			var edge_id := api_select_road_at(point)
			if edge_id != -1:
				api_delete_selected()
		return

	if mode != "road":
		return

	if event.pressed:
		press_point = point
		dragged = false
		if road_stage == "idle":
			road_stage = "start"
			curve_start = point
			curve_end = point
			curve_bend = point
			start_dir = network.start_direction(point)
		elif road_stage == "aim":
			curve_end = point
			curve_bend = curve_start.lerp(curve_end, 0.5)
			if curve_start.distance_to(curve_end) >= RoadNetwork.MIN_LEN:
				road_stage = "bend"
		elif road_stage == "bend":
			_commit_curve()
		_update_preview()
		return

	# Release finishes a drag by setting the end, then the player bends the curve.
	if road_stage == "start" and dragged:
		curve_end = point
		curve_bend = curve_start.lerp(curve_end, 0.5)
		if curve_start.distance_to(curve_end) >= RoadNetwork.MIN_LEN:
			road_stage = "bend"
		_update_preview()
	elif road_stage == "start" and not dragged:
		road_stage = "aim"
		_set_status()


func _on_mouse_motion(event: InputEventMouseMotion) -> void:
	if orbiting:
		var delta: Vector2 = event.position - last_mouse
		yaw_goal -= delta.x * 0.007
		pitch_goal = clampf(pitch_goal - delta.y * 0.007, -1.35, -0.16)
		last_mouse = event.position
		return
	if panning:
		var delta: Vector2 = event.position - last_mouse
		var right := Vector3(cos(yaw), 0.0, -sin(yaw))
		var forward := Vector3(sin(yaw), 0.0, cos(yaw))
		target_goal -= right * delta.x * cam_dist * 0.0018
		target_goal += forward * delta.y * cam_dist * 0.0018
		target_goal.x = clampf(target_goal.x, -MAP_HALF, MAP_HALF)
		target_goal.z = clampf(target_goal.z, -MAP_HALF, MAP_HALF)
		last_mouse = event.position
		return

	var hit = _ground_hit(event.position)
	if hit == null:
		return
	var point: Vector3 = network.preview_snap(hit)
	if placing:
		var delta: Vector3 = point - place_center
		if Vector2(delta.x, delta.z).length() >= 6.0:
			place_yaw = atan2(delta.z, delta.x)
		_update_preview()
		return
	if road_stage == "start" or road_stage == "aim":
		if point.distance_to(press_point) > 1.5:
			dragged = true
		curve_end = point
		curve_bend = curve_start.lerp(curve_end, 0.5)
		_update_preview()
	elif road_stage == "bend":
		curve_bend = Vector3(hit.x, RoadNetwork.GROUND_Y, hit.z)
		_update_preview()


func _commit_curve() -> void:
	var points := network.make_curve(curve_start, curve_end, curve_bend, start_dir)
	_push_undo()
	if network.add_player_curve(points):
		_after_network_change()
	else:
		undo_stack.pop_back()
	_cancel_tool()


func _cancel_tool() -> void:
	road_stage = "idle"
	placing = false
	dragged = false
	_clear_preview()
	_set_status()


func _push_undo() -> void:
	undo_stack.append(network.snapshot())
	if undo_stack.size() > 24:
		undo_stack.pop_front()


func _undo() -> bool:
	if undo_stack.is_empty():
		return false
	var snap: Dictionary = undo_stack.pop_back()
	network.restore(snap)
	_cancel_tool()
	_after_network_change()
	return true


func _build_world() -> void:
	var env := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.62, 0.74, 0.86)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.78, 0.82, 0.88)
	environment.ambient_light_energy = 0.55
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.fog_enabled = true
	environment.fog_light_color = Color(0.70, 0.78, 0.88)
	environment.fog_density = 0.0018
	environment.fog_sky_affect = 0.35
	env.environment = environment
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, 40, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.35
	sun.light_color = Color(1.0, 0.97, 0.92)
	sun.shadow_blur = 1.2
	add_child(sun)

	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(MAP_HALF * 2.0, MAP_HALF * 2.0)
	plane.subdivide_width = 32
	plane.subdivide_depth = 32
	ground.mesh = plane
	var ground_mat := StandardMaterial3D.new()
	ground_mat.albedo_color = Color(0.40, 0.52, 0.34)
	ground_mat.albedo_texture = _grass_texture()
	ground_mat.roughness = 0.95
	ground_mat.uv1_scale = Vector3(12, 12, 12)
	ground.material_override = ground_mat
	add_child(ground)
	road_root = Node3D.new()
	road_root.name = "Roads"
	add_child(road_root)
	vehicle_root = Node3D.new()
	vehicle_root.name = "Vehicles"
	add_child(vehicle_root)
	preview_root = Node3D.new()
	preview_root.name = "Preview"
	add_child(preview_root)

	camera = Camera3D.new()
	camera.current = true
	camera.fov = 48.0
	add_child(camera)


func _grass_texture() -> ImageTexture:
	var size := 128
	var image := Image.create(size, size, false, Image.FORMAT_RGB8)
	for y in range(size):
		for x in range(size):
			var n1 := _hash_noise(x, y)
			var n2 := _hash_noise(x * 3 + 17, y * 3 - 9) * 0.35
			var n := clampf(0.55 + n1 * 0.18 + n2 * 0.12, 0.0, 1.0)
			var green := Color(0.32 + n * 0.10, 0.44 + n * 0.12, 0.24 + n * 0.06)
			image.set_pixel(x, y, green)
	return ImageTexture.create_from_image(image)


func _hash_noise(x: int, y: int) -> float:
	var n := (x * 374761393 + y * 668265263) & 0x7fffffff
	n = (n ^ (n >> 13)) * 1274126177
	return float(n & 0xffff) / 65535.0


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)
	var panel := PanelContainer.new()
	panel.position = Vector2(16, 16)
	panel.custom_minimum_size = Vector2(560, 210)
	layer.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	panel.add_child(box)

	var title := Label.new()
	title.text = "Traffic Builder"
	box.add_child(title)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	box.add_child(row)
	road_button = Button.new()
	road_button.text = "Draw road"
	road_button.pressed.connect(func(): _set_mode("road"))
	row.add_child(road_button)
	interchange_button = Button.new()
	interchange_button.text = "Place diamond"
	interchange_button.pressed.connect(func(): _set_mode("interchange"))
	row.add_child(interchange_button)
	delete_button = Button.new()
	delete_button.text = "Delete road"
	delete_button.pressed.connect(func(): _set_mode("delete"))
	row.add_child(delete_button)
	play_button = Button.new()
	play_button.text = "Play traffic"
	play_button.pressed.connect(_toggle_play)
	row.add_child(play_button)

	var row2 := HBoxContainer.new()
	row2.add_theme_constant_override("separation", 8)
	box.add_child(row2)
	undo_button = Button.new()
	undo_button.text = "Undo"
	undo_button.pressed.connect(_undo)
	row2.add_child(undo_button)
	save_button = Button.new()
	save_button.text = "Save"
	save_button.pressed.connect(func(): api_save_layout())
	row2.add_child(save_button)
	load_button = Button.new()
	load_button.text = "Load"
	load_button.pressed.connect(func(): api_load_layout())
	row2.add_child(load_button)

	tool_label = Label.new()
	box.add_child(tool_label)
	hint_label = Label.new()
	hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint_label.custom_minimum_size = Vector2(470, 52)
	box.add_child(hint_label)
	status_label = Label.new()
	box.add_child(status_label)


func _set_mode(next_mode: String) -> void:
	mode = next_mode
	_cancel_tool()
	if mode != "delete":
		selected_edge_id = -1
		_refresh_roads(true)
	_set_status()


func _toggle_play() -> void:
	api_set_playing(not playing)


func _after_network_change() -> void:
	traffic.reset()
	traffic.playing = playing
	_refresh_roads(true)
	_sync_vehicles()
	_set_status()


func _refresh_roads(force: bool = false) -> void:
	if not force and built_version == network.version:
		return
	built_version = network.version
	for child in road_root.get_children():
		child.queue_free()
	for edge_variant in network.edges:
		var edge: Dictionary = edge_variant
		road_root.add_child(_road_mesh(edge, int(edge.id) == selected_edge_id))
		var points: PackedVector3Array = _visual_edge_points(edge, false)
		if str(edge.kind) == "highway" and points.size() >= 2:
			road_root.add_child(_deck(points))
			var raw: PackedVector3Array = edge.points
			if raw[0].y > 3.5:
				road_root.add_child(_pillar(raw[0]))
			if raw[raw.size() - 1].y > 3.5:
				road_root.add_child(_pillar(raw[raw.size() - 1]))
			if raw[0].y > 4.5 and raw[raw.size() - 1].y > 4.5:
				road_root.add_child(_rails(points))
	for node_variant in network.nodes:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		if edge_ids.size() >= 2:
			road_root.add_child(_junction(node))
	_set_status()


func _road_mesh(edge: Dictionary, selected: bool = false) -> Node3D:
	var root := Node3D.new()
	# Continuous asphalt through the join; curb/marks stop at the rounded corner mouths.
	var asphalt_pts: PackedVector3Array = _visual_edge_points(edge, false)
	var curb_pts: PackedVector3Array = _visual_edge_points(edge, true)
	if asphalt_pts.size() < 2:
		return root
	var oneway: bool = edge.oneway
	var asphalt_w := 4.6 if oneway else 7.4
	var shoulder_w := 6.0 if oneway else 9.4
	var asphalt := Color(0.30, 0.42, 0.52) if selected else Color(0.13, 0.135, 0.14)
	if curb_pts.size() >= 2:
		root.add_child(_mesh_instance(_ribbon(curb_pts, shoulder_w, -0.025), Color(0.40, 0.38, 0.34), 0.92))
	root.add_child(_mesh_instance(_ribbon(asphalt_pts, asphalt_w, 0.0), asphalt, 0.88))
	if curb_pts.size() >= 2:
		var edge_off := asphalt_w * 0.5 - 0.2
		root.add_child(_mesh_instance(_edge_line(curb_pts, edge_off, 0.14, 0.032), Color(0.93, 0.93, 0.90), 0.4, true))
		root.add_child(_mesh_instance(_edge_line(curb_pts, -edge_off, 0.14, 0.032), Color(0.93, 0.93, 0.90), 0.4, true))
		# Lane marks stop before the intersection clear area — no X through the box.
		if oneway:
			root.add_child(_mesh_instance(_dashed(curb_pts, 0.11, 0.038), Color(0.93, 0.93, 0.90), 0.4, true))
		else:
			root.add_child(_mesh_instance(_dashed(curb_pts, 0.13, 0.038), Color(0.94, 0.80, 0.18), 0.4, true))
	return root


func _visual_edge_points(edge: Dictionary, for_curb: bool) -> PackedVector3Array:
	var points: PackedVector3Array = edge.points
	if points.size() < 2:
		return points
	var start_inset := _join_inset_for_node(int(edge.a), int(edge.id), for_curb)
	var end_inset := _join_inset_for_node(int(edge.b), int(edge.id), for_curb)
	return _trim_polyline(points, start_inset, end_inset)


func _join_inset_for_node(node_id: int, edge_id: int, for_curb: bool) -> float:
	var node: Dictionary = _node_of(node_id)
	if node.is_empty():
		return 0.0
	var edge_ids: Array = node.edges
	if edge_ids.size() < 2:
		return 0.0
	if _is_collinear_through(node):
		return 0.05
	# Asphalt overlaps for a continuous sheet; curb/marks stop at the curb-return mouth.
	if not for_curb:
		return 0.2
	return _curb_mouth_inset(node, edge_id)


func _curb_mouth_inset(node: Dictionary, edge_id: int) -> float:
	# Mouth = crossing half-width + curb radius so corners can be widely rounded.
	var cross := _crossing_half_width(node, edge_id)
	var radius := _curb_radius_for_dirs(_approach_dirs(node))
	return cross + radius


func _crossing_half_width(node: Dictionary, self_edge_id: int = -1) -> float:
	var widest := 2.2
	var edge_ids: Array = node.edges
	for edge_id in edge_ids:
		if self_edge_id != -1 and int(edge_id) == self_edge_id:
			continue
		var edge: Dictionary = _edge_of(int(edge_id))
		if edge.is_empty():
			continue
		var half := 2.3 if bool(edge.oneway) else 3.7
		if str(edge.kind) == "highway":
			half = 3.7
		widest = maxf(widest, half)
	if widest <= 2.2:
		for edge_id in edge_ids:
			var edge2: Dictionary = _edge_of(int(edge_id))
			if edge2.is_empty():
				continue
			var half2 := 2.3 if bool(edge2.oneway) else 3.7
			widest = maxf(widest, half2)
	return widest


func _approach_dirs(node: Dictionary) -> Array:
	# Lightweight direction list — no inset — used for radius / collinear checks.
	var dirs: Array = []
	var edge_ids: Array = node.edges
	for edge_id in edge_ids:
		var edge: Dictionary = _edge_of(int(edge_id))
		if edge.is_empty():
			continue
		var points: PackedVector3Array = edge.points
		if points.size() < 2:
			continue
		var outward: Vector3
		if int(edge.a) == int(node.id):
			outward = points[mini(1, points.size() - 1)] - points[0]
		else:
			outward = points[maxi(points.size() - 2, 0)] - points[points.size() - 1]
		var flat := Vector3(outward.x, 0.0, outward.z)
		if flat.length() < 0.0001:
			continue
		flat = flat.normalized()
		dirs.append({"dir": flat, "angle": atan2(flat.z, flat.x)})
	dirs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.angle) < float(b.angle))
	return dirs


func _curb_radius_for_dirs(dirs: Array) -> float:
	if dirs.size() < 2:
		return 2.8
	# Size the curb mouth for the hungriest corner at this node (acute merges need the longest taper).
	var need := 2.8
	for i in range(dirs.size()):
		var a: Vector3 = dirs[i].dir
		var b: Vector3 = dirs[(i + 1) % dirs.size()].dir
		var d := a.dot(b)
		if d < -0.78:
			continue
		if d > 0.15:
			need = maxf(need, 6.5)
		elif d > -0.35:
			need = maxf(need, 3.6)
		else:
			need = maxf(need, 3.0)
	return need


func _is_collinear_through(node: Dictionary) -> bool:
	var dirs := _approach_dirs(node)
	if dirs.size() != 2:
		return false
	var a: Vector3 = dirs[0].dir
	var b: Vector3 = dirs[1].dir
	return a.dot(b) < -0.78


func _junction(node: Dictionary) -> Node3D:
	var root := Node3D.new()
	var pos: Vector3 = node.pos
	var approaches := _junction_approaches(node)
	if approaches.size() < 2:
		return root
	if approaches.size() == 2 and float(approaches[0].dir.dot(approaches[1].dir)) < -0.78:
		return root
	var asphalt_color := Color(0.13, 0.135, 0.14)
	var shoulder_color := Color(0.40, 0.38, 0.34)
	# Tiny center seal so overlapping ribbons cannot leave a pin-hole of grass.
	if approaches.size() >= 3:
		var seal_r := 1.6
		for approach in approaches:
			seal_r = maxf(seal_r, float(approach.asphalt_half) * 0.45)
		root.add_child(_mesh_instance(_disk(pos, seal_r, pos.y + 0.001), asphalt_color, 0.88))
	for i in range(approaches.size()):
		var approach: Dictionary = approaches[i]
		var next: Dictionary = approaches[(i + 1) % approaches.size()]
		if float(approach.dir.dot(next.dir)) < -0.78:
			continue
		_add_corner_fillet(root, pos, approach, next, asphalt_color, shoulder_color)
	return root


func _junction_approaches(node: Dictionary) -> Array:
	var approaches: Array = []
	var edge_ids: Array = node.edges
	var radius := _curb_radius_for_dirs(_approach_dirs(node))
	for edge_id in edge_ids:
		var edge: Dictionary = _edge_of(int(edge_id))
		if edge.is_empty():
			continue
		var points: PackedVector3Array = edge.points
		if points.size() < 2:
			continue
		var outward: Vector3
		if int(edge.a) == int(node.id):
			outward = points[mini(1, points.size() - 1)] - points[0]
		else:
			outward = points[maxi(points.size() - 2, 0)] - points[points.size() - 1]
		var flat := Vector3(outward.x, 0.0, outward.z)
		if flat.length() < 0.0001:
			continue
		flat = flat.normalized()
		var oneway: bool = edge.oneway
		var asphalt_half := 2.3 if oneway else 3.7
		var shoulder_half := 3.0 if oneway else 4.7
		if str(edge.kind) == "highway":
			asphalt_half = 3.7
			shoulder_half = 4.8
		var right := Vector3(-flat.z, 0.0, flat.x)
		var inset := _crossing_half_width(node, int(edge.id)) + radius
		approaches.append({
			"edge_id": int(edge.id),
			"dir": flat,
			"right": right,
			"oneway": oneway,
			"asphalt_half": asphalt_half,
			"shoulder_half": shoulder_half,
			"inset": inset,
			"angle": atan2(flat.z, flat.x),
		})
	approaches.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.angle) < float(b.angle))
	return approaches


func _add_corner_fillet(root: Node3D, center: Vector3, approach: Dictionary, next: Dictionary, asphalt_color: Color, shoulder_color: Color) -> void:
	var a_half: float = float(approach.asphalt_half)
	var s_half: float = float(approach.shoulder_half)
	var next_a: float = float(next.asphalt_half)
	var next_s: float = float(next.shoulder_half)
	var fillet_r := _fillet_radius(approach, next, a_half, next_a)
	var a_arc := _curb_fillet_arc(center, approach, next, a_half, next_a, fillet_r, 18)
	var s_arc := _curb_fillet_arc(center, approach, next, s_half, next_s, fillet_r + (s_half - a_half), 18)
	if a_arc.is_empty():
		return
	var mouth_in_a := maxf(float(approach.inset), a_half + fillet_r)
	var mouth_in_b := maxf(float(next.inset), next_a + fillet_r)
	var mouth_a: Vector3 = center + approach.dir * mouth_in_a
	var mouth_b: Vector3 = center + next.dir * mouth_in_b
	var a_right: Vector3 = mouth_a + approach.right * a_half
	var b_left: Vector3 = mouth_b - next.right * next_a
	var s_right: Vector3 = mouth_a + approach.right * s_half
	var s_left: Vector3 = mouth_b - next.right * next_s
	a_right.y = center.y
	b_left.y = center.y
	s_right.y = center.y
	s_left.y = center.y
	# Shallow asphalt pocket along the curb return — center continuity comes from road ribbons.
	var bisector: Vector3 = (approach.dir as Vector3) + (next.dir as Vector3)
	if bisector.length() < 0.001:
		bisector = approach.right as Vector3
	else:
		bisector = bisector.normalized()
	var chord: Vector3 = (a_right + b_left) * 0.5
	var inner: Vector3 = chord - bisector * 0.9
	inner.y = center.y
	var asphalt_poly := PackedVector3Array()
	asphalt_poly.append(a_right)
	for p in a_arc:
		var pt: Vector3 = p
		pt.y = center.y
		asphalt_poly.append(pt)
	asphalt_poly.append(b_left)
	asphalt_poly.append(inner)
	root.add_child(_mesh_instance(_filled_polygon(asphalt_poly, center.y + 0.002), asphalt_color, 0.88))
	# Open paired rim between asphalt arc and shoulder arc — no wrap-around wedges.
	if not s_arc.is_empty():
		var inner_rim := PackedVector3Array()
		inner_rim.append(a_right)
		for p in a_arc:
			var pt2: Vector3 = p
			pt2.y = center.y
			inner_rim.append(pt2)
		inner_rim.append(b_left)
		var outer_rim := PackedVector3Array()
		outer_rim.append(s_right)
		for p in s_arc:
			var pt3: Vector3 = p
			pt3.y = center.y
			outer_rim.append(pt3)
		outer_rim.append(s_left)
		if outer_rim.size() == inner_rim.size():
			root.add_child(_mesh_instance(_border_strip_paired(inner_rim, outer_rim, center.y + 0.001), shoulder_color, 0.92))
	var edge_pts := PackedVector3Array()
	edge_pts.append(a_right)
	for p in a_arc:
		var pt4: Vector3 = p
		pt4.y = center.y
		edge_pts.append(pt4)
	edge_pts.append(b_left)
	root.add_child(_mesh_instance(_smooth_edge_strip(edge_pts, 0.09, center.y + 0.03), Color(0.93, 0.93, 0.90), 0.4, true))


func _fillet_radius(approach: Dictionary, next: Dictionary, a_half: float, next_a: float) -> float:
	var dot := float(approach.dir.dot(next.dir))
	var base := minf(a_half, next_a)
	if dot > 0.15:
		return clampf(base * 1.55, 4.2, 6.5)  # long merge taper
	if dot > -0.35:
		return clampf(base * 0.95, 2.8, 4.2)
	return clampf(base * 0.85, 2.6, 3.6)  # wide intersection corner


func _curb_fillet_arc(center: Vector3, approach: Dictionary, next: Dictionary, half: float, next_half: float, radius: float, steps: int) -> PackedVector3Array:
	var dir_a: Vector3 = approach.dir
	var dir_b: Vector3 = next.dir
	var right_a: Vector3 = approach.right
	var right_b: Vector3 = next.right
	# Mouth sits at crossing width + this corner's fillet so the return matches the curb radius.
	var mouth_in_a := maxf(float(approach.inset), half + radius)
	var mouth_in_b := maxf(float(next.inset), next_half + radius)
	var mouth_a: Vector3 = center + dir_a * mouth_in_a
	var mouth_b: Vector3 = center + dir_b * mouth_in_b
	var start: Vector3 = mouth_a + right_a * half
	var end: Vector3 = mouth_b - right_b * next_half
	var bisector := dir_a + dir_b
	if bisector.length() < 0.001:
		bisector = right_a
	else:
		bisector = bisector.normalized()
	# Prefer a circular curb return; fall back to a smooth exterior bezier for awkward acute merges.
	var p1: Vector3 = start + right_a * radius
	var p2: Vector3 = end - right_b * radius
	var hit: Variant = _intersect_xz(p1, dir_a, p2, dir_b)
	if hit != null:
		var fillet_c: Vector3 = hit as Vector3
		fillet_c.y = center.y
		var r0 := Vector2(start.x - fillet_c.x, start.z - fillet_c.z).length()
		var r1 := Vector2(end.x - fillet_c.x, end.z - fillet_c.z).length()
		if r0 >= 0.25 and r1 >= 0.25:
			var a0 := atan2(start.z - fillet_c.z, start.x - fillet_c.x)
			var a1 := atan2(end.z - fillet_c.z, end.x - fillet_c.x)
			var delta := a1 - a0
			while delta > PI:
				delta -= TAU
			while delta < -PI:
				delta += TAU
			if absf(delta) >= 0.08:
				var mid := fillet_c + Vector3(cos(a0 + delta * 0.5), 0.0, sin(a0 + delta * 0.5)) * ((r0 + r1) * 0.5)
				var mid_out := Vector3(mid.x - center.x, 0.0, mid.z - center.z)
				if mid_out.dot(bisector) < 0.0:
					delta = delta - TAU if delta > 0.0 else delta + TAU
					mid = fillet_c + Vector3(cos(a0 + delta * 0.5), 0.0, sin(a0 + delta * 0.5)) * ((r0 + r1) * 0.5)
					mid_out = Vector3(mid.x - center.x, 0.0, mid.z - center.z)
				if mid_out.dot(bisector) >= 0.0 and absf(delta) <= PI * 1.05:
					var arc := PackedVector3Array()
					for step in range(1, steps):
						var t := float(step) / float(steps)
						var ang := a0 + delta * t
						var rad := lerpf(r0, r1, t)
						arc.append(Vector3(fillet_c.x + cos(ang) * rad, center.y, fillet_c.z + sin(ang) * rad))
					return arc
	# Bezier taper through the grass wedge (handles acute ramp merges cleanly).
	var ctrl: Vector3 = (start + end) * 0.5 + bisector * radius
	ctrl.y = center.y
	var bezier_arc := PackedVector3Array()
	for step in range(1, steps):
		var u := float(step) / float(steps)
		var omu := 1.0 - u
		var pt := start * (omu * omu) + ctrl * (2.0 * omu * u) + end * (u * u)
		pt.y = center.y
		bezier_arc.append(pt)
	return bezier_arc


func _intersect_xz(p1: Vector3, d1: Vector3, p2: Vector3, d2: Vector3) -> Variant:
	var a := Vector2(d1.x, d1.z)
	var b := Vector2(d2.x, d2.z)
	var denom := a.x * b.y - a.y * b.x
	if absf(denom) < 0.00001:
		return null
	var w := Vector2(p2.x - p1.x, p2.z - p1.z)
	var t := (w.x * b.y - w.y * b.x) / denom
	return Vector3(p1.x + d1.x * t, p1.y, p1.z + d1.z * t)


func _filled_polygon(points: PackedVector3Array, y: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if points.size() < 3:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	var flat := PackedVector2Array()
	for point in points:
		flat.append(Vector2(point.x, point.z))
	var indices: PackedInt32Array = Geometry2D.triangulate_polygon(flat)
	if indices.is_empty():
		# Fallback fan if the outline is awkward.
		var center := Vector3.ZERO
		for point in points:
			center += Vector3(point.x, y, point.z)
		center /= float(points.size())
		for i in range(points.size()):
			var a: Vector3 = points[i]
			var b: Vector3 = points[(i + 1) % points.size()]
			st.add_vertex(center)
			st.add_vertex(Vector3(a.x, y, a.z))
			st.add_vertex(Vector3(b.x, y, b.z))
	else:
		for i in range(0, indices.size(), 3):
			for k in range(3):
				var p: Vector2 = flat[indices[i + k]]
				st.add_vertex(Vector3(p.x, y, p.y))
	st.generate_normals()
	return st.commit()


func _border_strip_paired(inner: PackedVector3Array, outer: PackedVector3Array, y: float) -> ArrayMesh:
	# Open paired strip — never wrap the last point back to the first (that made fillet wedges).
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var count: int = mini(inner.size(), outer.size())
	if count < 2:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	for i in range(count - 1):
		var i0: Vector3 = inner[i]
		var i1: Vector3 = inner[i + 1]
		var o0: Vector3 = outer[i]
		var o1: Vector3 = outer[i + 1]
		var a := Vector3(i0.x, y, i0.z)
		var b := Vector3(i1.x, y, i1.z)
		var c := Vector3(o0.x, y, o0.z)
		var dpt := Vector3(o1.x, y, o1.z)
		st.add_vertex(a)
		st.add_vertex(c)
		st.add_vertex(dpt)
		st.add_vertex(a)
		st.add_vertex(dpt)
		st.add_vertex(b)
	st.generate_normals()
	return st.commit()


func _polyline_strip(points: PackedVector3Array, width: float, y: float, closed: bool) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if points.size() < 2:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	var half := width * 0.5
	var count := points.size() if closed else points.size() - 1
	for i in range(count):
		var a: Vector3 = points[i]
		var b: Vector3 = points[(i + 1) % points.size()]
		var tangent := Vector3(b.x - a.x, 0.0, b.z - a.z)
		if tangent.length() < 0.0001:
			continue
		tangent = tangent.normalized()
		var right := Vector3(-tangent.z, 0.0, tangent.x) * half
		var a0 := Vector3(a.x, y, a.z) - right
		var a1 := Vector3(a.x, y, a.z) + right
		var b0 := Vector3(b.x, y, b.z) - right
		var b1 := Vector3(b.x, y, b.z) + right
		st.add_vertex(a0)
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(a0)
		st.add_vertex(b1)
		st.add_vertex(a1)
	st.generate_normals()
	return st.commit()


func _smooth_edge_strip(points: PackedVector3Array, width: float, y: float) -> ArrayMesh:
	# Shared miter offsets per vertex so curb arcs stay a single smooth ribbon.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if points.size() < 2:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	var half := width * 0.5
	var lefts := PackedVector3Array()
	var rights := PackedVector3Array()
	for i in range(points.size()):
		var prev_i := maxi(i - 1, 0)
		var next_i := mini(i + 1, points.size() - 1)
		var prev: Vector3 = points[prev_i]
		var cur: Vector3 = points[i]
		var nxt: Vector3 = points[next_i]
		var t1 := Vector3(cur.x - prev.x, 0.0, cur.z - prev.z)
		var t2 := Vector3(nxt.x - cur.x, 0.0, nxt.z - cur.z)
		if t1.length() < 0.0001:
			t1 = t2
		if t2.length() < 0.0001:
			t2 = t1
		t1 = t1.normalized()
		t2 = t2.normalized()
		var r1 := Vector3(-t1.z, 0.0, t1.x)
		var r2 := Vector3(-t2.z, 0.0, t2.x)
		var right := (r1 + r2)
		if right.length() < 0.0001:
			right = r2
		right = right.normalized() * half
		lefts.append(Vector3(cur.x, y, cur.z) - right)
		rights.append(Vector3(cur.x, y, cur.z) + right)
	for i in range(points.size() - 1):
		st.add_vertex(lefts[i])
		st.add_vertex(lefts[i + 1])
		st.add_vertex(rights[i + 1])
		st.add_vertex(lefts[i])
		st.add_vertex(rights[i + 1])
		st.add_vertex(rights[i])
	st.generate_normals()
	return st.commit()


func _edge_of(edge_id: int) -> Dictionary:
	for edge_variant in network.edges:
		var edge: Dictionary = edge_variant
		if int(edge.id) == edge_id:
			return edge
	return {}


func _node_of(node_id: int) -> Dictionary:
	for node_variant in network.nodes:
		var node: Dictionary = node_variant
		if int(node.id) == node_id:
			return node
	return {}


func _deck(points: PackedVector3Array) -> MeshInstance3D:
	return _mesh_instance(_ribbon(points, 8.6, -0.55), Color(0.38, 0.39, 0.40), 0.9)


func _rails(points: PackedVector3Array) -> Node3D:
	var root := Node3D.new()
	root.add_child(_mesh_instance(_ribbon(_offset(points, 4.3), 0.16, 0.55), Color(0.75, 0.76, 0.74), 0.5))
	root.add_child(_mesh_instance(_ribbon(_offset(points, -4.3), 0.16, 0.55), Color(0.75, 0.76, 0.74), 0.5))
	return root


func _pillar(at: Vector3) -> MeshInstance3D:
	var pillar := MeshInstance3D.new()
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.55
	cylinder.bottom_radius = 0.7
	cylinder.height = maxf(at.y - 0.15, 1.0)
	pillar.mesh = cylinder
	pillar.position = Vector3(at.x, cylinder.height * 0.5, at.z)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.58, 0.58, 0.56)
	pillar.material_override = material
	return pillar


func _disk(center: Vector3, radius: float, y: float) -> ArrayMesh:
	var pts := PackedVector3Array()
	var steps := 20
	for i in range(steps):
		var ang := TAU * float(i) / float(steps)
		pts.append(Vector3(center.x + cos(ang) * radius, y, center.z + sin(ang) * radius))
	return _filled_polygon(pts, y)


func _mesh_instance(mesh: ArrayMesh, color: Color, roughness: float, unshaded: bool = false) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	if unshaded:
		material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	instance.material_override = material
	return instance


func _trim_polyline(points: PackedVector3Array, start_inset: float, end_inset: float) -> PackedVector3Array:
	if points.size() < 2:
		return points
	var total := _polyline_length(points)
	var keep_start := clampf(start_inset, 0.0, total * 0.45)
	var keep_end := clampf(end_inset, 0.0, total * 0.45)
	if keep_start + keep_end >= total - 0.4:
		# Extremely short visual segment: keep a tiny middle so the edge still renders.
		var mid := points[0].lerp(points[points.size() - 1], 0.5)
		var dir := points[points.size() - 1] - points[0]
		if dir.length() < 0.001:
			dir = Vector3.RIGHT
		dir = dir.normalized() * 0.35
		return PackedVector3Array([mid - dir, mid + dir])
	var trimmed := _cut_polyline_start(points, keep_start)
	trimmed = _cut_polyline_end(trimmed, keep_end)
	return trimmed


func _cut_polyline_start(points: PackedVector3Array, inset: float) -> PackedVector3Array:
	if inset <= 0.001:
		return points
	var remaining := inset
	var out := PackedVector3Array()
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var seg := a.distance_to(b)
		if seg < 0.0001:
			continue
		if remaining > seg:
			remaining -= seg
			continue
		var t := remaining / seg
		out.append(a.lerp(b, t))
		for j in range(i + 1, points.size()):
			out.append(points[j])
		return out
	return points


func _cut_polyline_end(points: PackedVector3Array, inset: float) -> PackedVector3Array:
	if inset <= 0.001:
		return points
	var remaining := inset
	var out := PackedVector3Array()
	for i in range(points.size() - 1, 0, -1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i - 1]
		var seg := a.distance_to(b)
		if seg < 0.0001:
			continue
		if remaining > seg:
			remaining -= seg
			continue
		var t := remaining / seg
		for j in range(0, i):
			out.append(points[j])
		out.append(a.lerp(b, t))
		return out
	return points


func _polyline_length(points: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(points.size() - 1):
		total += points[i].distance_to(points[i + 1])
	return total


func _edge_line(points: PackedVector3Array, offset: float, width: float, lift: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var rights := _rights(points)
	var half := width * 0.5
	for i in range(points.size() - 1):
		var right_a: Vector3 = rights[i]
		var right_b: Vector3 = rights[i + 1]
		var a: Vector3 = points[i] + right_a * offset
		var b: Vector3 = points[i + 1] + right_b * offset
		a.y = points[i].y
		b.y = points[i + 1].y
		var lift_v := Vector3(0, lift, 0)
		st.add_vertex(a - right_a * half + lift_v)
		st.add_vertex(b - right_b * half + lift_v)
		st.add_vertex(b + right_b * half + lift_v)
		st.add_vertex(a - right_a * half + lift_v)
		st.add_vertex(b + right_b * half + lift_v)
		st.add_vertex(a + right_a * half + lift_v)
	st.generate_normals()
	return st.commit()


func _ribbon(points: PackedVector3Array, width: float, lift: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := width * 0.5
	var rights := _mitred_rights(points, half)
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		if a.distance_to(b) < 0.0001:
			continue
		var ra: Vector3 = rights[i]
		var rb: Vector3 = rights[i + 1]
		var lift_v := Vector3(0, lift, 0)
		var a0 := a - ra + lift_v
		var a1 := a + ra + lift_v
		var b0 := b - rb + lift_v
		var b1 := b + rb + lift_v
		st.add_vertex(a0)
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(a0)
		st.add_vertex(b1)
		st.add_vertex(a1)
	st.generate_normals()
	return st.commit()


func _rights(points: PackedVector3Array) -> Array:
	var rights: Array = []
	for i in range(points.size()):
		rights.append(_tangent_right(points, i))
	return rights


func _mitred_rights(points: PackedVector3Array, half_width: float) -> Array:
	# Average adjacent segment normals and clamp miters so sharp bends stay continuous.
	var rights: Array = []
	for i in range(points.size()):
		var right := _tangent_right(points, i)
		if i > 0 and i < points.size() - 1:
			var prev := points[i] - points[i - 1]
			var next := points[i + 1] - points[i]
			var prev_flat := Vector3(prev.x, 0.0, prev.z)
			var next_flat := Vector3(next.x, 0.0, next.z)
			if prev_flat.length() > 0.0001 and next_flat.length() > 0.0001:
				prev_flat = prev_flat.normalized()
				next_flat = next_flat.normalized()
				var r0 := Vector3(-prev_flat.z, 0.0, prev_flat.x)
				var r1 := Vector3(-next_flat.z, 0.0, next_flat.x)
				var miter := r0 + r1
				if miter.length() > 0.0001:
					miter = miter.normalized()
					var denom := miter.dot(r1)
					var scale := 1.0
					if absf(denom) > 0.2:
						scale = clampf(1.0 / denom, 0.65, 2.4)
					right = miter * scale
		rights.append(right * half_width)
	return rights


func _tangent_right(points: PackedVector3Array, i: int) -> Vector3:
	var tangent: Vector3
	if i == 0:
		tangent = points[mini(1, points.size() - 1)] - points[0]
	elif i == points.size() - 1:
		tangent = points[i] - points[i - 1]
	else:
		tangent = points[i + 1] - points[i - 1]
	var flat := Vector3(tangent.x, 0.0, tangent.z)
	if flat.length() < 0.0001:
		flat = Vector3.RIGHT
	flat = flat.normalized()
	return Vector3(-flat.z, 0.0, flat.x)


func _dashed(points: PackedVector3Array, width: float, lift: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var wrote := false
	var half := width * 0.5
	var draw := true
	var budget := 2.4
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var seg := a.distance_to(b)
		var cursor := 0.0
		while cursor < seg - 0.01:
			var step := minf(budget, seg - cursor)
			if draw and step > 0.15:
				var p0 := a.lerp(b, cursor / maxf(seg, 0.001))
				var p1 := a.lerp(b, (cursor + step) / maxf(seg, 0.001))
				var tangent := Vector3(b.x - a.x, 0.0, b.z - a.z)
				if tangent.length() > 0.0001:
					tangent = tangent.normalized()
					var right := Vector3(-tangent.z, 0.0, tangent.x) * half
					var lift_v := Vector3(0, lift, 0)
					st.add_vertex(p0 - right + lift_v)
					st.add_vertex(p1 - right + lift_v)
					st.add_vertex(p1 + right + lift_v)
					st.add_vertex(p0 - right + lift_v)
					st.add_vertex(p1 + right + lift_v)
					st.add_vertex(p0 + right + lift_v)
					wrote = true
			cursor += step
			budget -= step
			if budget <= 0.01:
				draw = not draw
				budget = 2.4 if draw else 1.8
	if not wrote:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
	st.generate_normals()
	return st.commit()


func _offset(points: PackedVector3Array, offset: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	var rights := _rights(points)
	for i in range(points.size()):
		var right: Vector3 = rights[i]
		var p: Vector3 = points[i] + right * offset
		p.y = points[i].y
		out.append(p)
	return out


func _update_preview() -> void:
	_clear_preview()
	if placing:
		var preview := RoadNetwork.new()
		preview.place_diamond(place_center, place_yaw)
		for edge_variant in preview.edges:
			var edge: Dictionary = edge_variant
			var ghost := _road_mesh(edge)
			preview_root.add_child(ghost)
		return
	if road_stage == "idle":
		return
	var points := network.make_curve(curve_start, curve_end, curve_bend, start_dir)
	var ghost := _road_mesh({"points": points, "oneway": false, "kind": "surface"})
	preview_root.add_child(ghost)
	preview_root.add_child(_marker(curve_start))
	if road_stage != "start":
		preview_root.add_child(_marker(curve_end))


func _marker(at: Vector3) -> MeshInstance3D:
	var marker := MeshInstance3D.new()
	var sphere := SphereMesh.new()
	sphere.radius = 0.7
	sphere.height = 1.4
	marker.mesh = sphere
	marker.position = at + Vector3(0, 0.8, 0)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.95, 0.78, 0.2)
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	marker.material_override = material
	return marker


func _clear_preview() -> void:
	for child in preview_root.get_children():
		child.queue_free()


func _sync_vehicles() -> void:
	var live := {}
	for vehicle_variant in traffic.vehicles:
		var vehicle: Dictionary = vehicle_variant
		var vehicle_id: int = vehicle.id
		var pos: Vector3 = vehicle.pos
		var tangent: Vector3 = vehicle.tangent
		var color: Color = vehicle.color
		live[vehicle_id] = true
		var node: Node3D
		if vehicle_nodes.has(vehicle_id):
			node = vehicle_nodes[vehicle_id]
		else:
			node = _make_vehicle(color)
			vehicle_root.add_child(node)
			vehicle_nodes[vehicle_id] = node
		node.position = pos + Vector3(0, 0.02, 0)
		_orient(node, tangent)
	var stale: Array = []
	for id in vehicle_nodes.keys():
		if not live.has(id):
			stale.append(id)
	for id in stale:
		vehicle_nodes[id].queue_free()
		vehicle_nodes.erase(id)
	_set_status()


func _make_vehicle(color: Color) -> Node3D:
	var root := Node3D.new()
	var body := color
	var cabin := color.darkened(0.12)
	var glass := Color(0.35, 0.48, 0.58, 1.0)
	var dark := Color(0.08, 0.08, 0.09)
	# Lower body, hood, cabin, and glass so cars read as vehicles rather than toy blocks.
	root.add_child(_box(Vector3(1.85, 0.52, 4.4), Vector3(0, 0.46, 0.05), body))
	root.add_child(_box(Vector3(1.78, 0.22, 1.35), Vector3(0, 0.72, 1.15), body.lightened(0.04)))
	root.add_child(_box(Vector3(1.7, 0.55, 2.15), Vector3(0, 0.98, -0.2), cabin))
	root.add_child(_box(Vector3(1.55, 0.36, 0.95), Vector3(0, 1.05, 0.75), glass))
	root.add_child(_box(Vector3(1.5, 0.32, 0.7), Vector3(0, 1.02, -1.05), glass.darkened(0.08)))
	root.add_child(_box(Vector3(1.7, 0.12, 0.18), Vector3(0, 0.55, 2.15), Color(0.92, 0.92, 0.88)))
	root.add_child(_box(Vector3(0.35, 0.14, 0.12), Vector3(-0.55, 0.55, 2.18), Color(1.0, 0.92, 0.65)))
	root.add_child(_box(Vector3(0.35, 0.14, 0.12), Vector3(0.55, 0.55, 2.18), Color(1.0, 0.92, 0.65)))
	root.add_child(_box(Vector3(0.35, 0.16, 0.1), Vector3(-0.55, 0.58, -2.15), Color(0.75, 0.12, 0.1)))
	root.add_child(_box(Vector3(0.35, 0.16, 0.1), Vector3(0.55, 0.58, -2.15), Color(0.75, 0.12, 0.1)))
	for xz in [Vector2(-0.82, 1.4), Vector2(0.82, 1.4), Vector2(-0.82, -1.35), Vector2(0.82, -1.35)]:
		var wheel := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.34
		cyl.bottom_radius = 0.34
		cyl.height = 0.3
		wheel.mesh = cyl
		wheel.rotation_degrees = Vector3(0, 0, 90)
		wheel.position = Vector3(xz.x, 0.34, xz.y)
		var material := StandardMaterial3D.new()
		material.albedo_color = dark
		material.roughness = 0.7
		wheel.material_override = material
		root.add_child(wheel)
	return root


func _box(size: Vector3, at: Vector3, color: Color) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	instance.mesh = box
	instance.position = at
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.45
	instance.material_override = material
	return instance


func _orient(node: Node3D, tangent: Vector3) -> void:
	var forward := tangent.normalized()
	if forward.length() < 0.001:
		return
	var up := Vector3.UP
	if absf(forward.dot(up)) > 0.98:
		up = Vector3.RIGHT
	# Vehicle mesh faces +Z, so the basis Z axis follows the driving direction.
	var z := forward
	var x := up.cross(z).normalized()
	var y := z.cross(x).normalized()
	node.basis = Basis(x, y, z)


func _update_camera(delta: float) -> void:
	if camera == null:
		return
	var blend := 1.0 if delta >= 0.99 else clampf(delta * 10.0, 0.0, 1.0)
	yaw = lerp_angle(yaw, yaw_goal, blend)
	pitch = lerpf(pitch, pitch_goal, blend)
	cam_dist = lerpf(cam_dist, dist_goal, blend)
	cam_target = cam_target.lerp(target_goal, blend)
	var offset := Vector3(
		sin(yaw) * cos(pitch),
		-sin(pitch),
		cos(yaw) * cos(pitch)
	) * cam_dist
	camera.position = cam_target + offset
	camera.look_at(cam_target, Vector3.UP)


func _ground_hit(screen: Vector2) -> Variant:
	var origin := camera.project_ray_origin(screen)
	var direction := camera.project_ray_normal(screen)
	if absf(direction.y) < 0.0001:
		return null
	var t := (RoadNetwork.GROUND_Y - origin.y) / direction.y
	if t < 0.0:
		return null
	var hit := origin + direction * t
	if absf(hit.x) > MAP_HALF or absf(hit.z) > MAP_HALF:
		return null
	return Vector3(hit.x, RoadNetwork.GROUND_Y, hit.z)


func _set_status() -> void:
	if status_label == null:
		return
	var mode_text := "Draw road"
	if mode == "interchange":
		mode_text = "Place diamond"
	elif mode == "delete":
		mode_text = "Delete road"
	var play_text := "Playing" if playing else "Paused"
	var stage_text := "Ready"
	if mode == "road":
		if road_stage == "start" or road_stage == "aim":
			stage_text = "Set the end of the road"
		elif road_stage == "bend":
			stage_text = "Move to curve, then click to build"
	elif placing:
		stage_text = "Drag to aim the highway, release to place"
	elif mode == "delete":
		stage_text = "Click a road to remove it"
	tool_label.text = "Tool: %s · %s" % [mode_text, stage_text]
	hint_label.text = "Draw road: click or drag ends, curve, click to build. Delete road: click a road (diamond pieces remove the whole diamond). Save/Load keep the layout. Undo restores the last change. Right-drag orbits, middle-drag pans, wheel zooms."
	status_label.text = "%s · roads %d · vehicles %d · undo %d%s" % [
		play_text,
		network.edge_count(),
		traffic.vehicles.size(),
		undo_stack.size(),
		(" · selected %d" % selected_edge_id) if selected_edge_id != -1 else "",
	]
	if play_button:
		play_button.text = "Pause traffic" if playing else "Play traffic"
	if road_button:
		road_button.disabled = mode == "road"
	if interchange_button:
		interchange_button.disabled = mode == "interchange"
	if delete_button:
		delete_button.disabled = mode == "delete"
	if undo_button:
		undo_button.disabled = undo_stack.is_empty()
