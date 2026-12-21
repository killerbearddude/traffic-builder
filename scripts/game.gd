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
	environment.background_color = Color(0.55, 0.68, 0.78)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.70, 0.74, 0.78)
	environment.ambient_light_energy = 0.72
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	env.environment = environment
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-50, 36, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.2
	add_child(sun)

	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(MAP_HALF * 2.0, MAP_HALF * 2.0)
	ground.mesh = plane
	var ground_mat := StandardMaterial3D.new()
	ground_mat.albedo_color = Color(0.34, 0.43, 0.32)
	ground_mat.roughness = 0.96
	ground.material_override = ground_mat
	add_child(ground)
	add_child(_make_grid())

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


func _make_grid() -> MeshInstance3D:
	var mesh_instance := MeshInstance3D.new()
	var immediate := ImmediateMesh.new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(0.27, 0.33, 0.26)
	immediate.surface_begin(Mesh.PRIMITIVE_LINES, material)
	var step := 10.0
	var x := -MAP_HALF
	while x <= MAP_HALF:
		immediate.surface_add_vertex(Vector3(x, 0.03, -MAP_HALF))
		immediate.surface_add_vertex(Vector3(x, 0.03, MAP_HALF))
		x += step
	var z := -MAP_HALF
	while z <= MAP_HALF:
		immediate.surface_add_vertex(Vector3(-MAP_HALF, 0.03, z))
		immediate.surface_add_vertex(Vector3(MAP_HALF, 0.03, z))
		z += step
	immediate.surface_end()
	mesh_instance.mesh = immediate
	return mesh_instance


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
		var points: PackedVector3Array = edge.points
		if str(edge.kind) == "highway":
			road_root.add_child(_deck(points))
			if points[0].y > 3.5:
				road_root.add_child(_pillar(points[0]))
			if points[points.size() - 1].y > 3.5:
				road_root.add_child(_pillar(points[points.size() - 1]))
			if points[0].y > 4.5 and points[points.size() - 1].y > 4.5:
				road_root.add_child(_rails(points))
	for node_variant in network.nodes:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		if edge_ids.size() >= 3:
			road_root.add_child(_junction(node))
	_set_status()


func _road_mesh(edge: Dictionary, selected: bool = false) -> Node3D:
	var root := Node3D.new()
	var points: PackedVector3Array = edge.points
	var oneway: bool = edge.oneway
	var asphalt_w := 4.6 if oneway else 7.4
	var shoulder_w := 6.0 if oneway else 9.4
	var asphalt := Color(0.28, 0.42, 0.55) if selected else Color(0.15, 0.16, 0.17)
	root.add_child(_mesh_instance(_ribbon(points, shoulder_w, -0.03), Color(0.42, 0.40, 0.36), 0.95))
	root.add_child(_mesh_instance(_ribbon(points, asphalt_w, 0.0), asphalt, 0.82))
	var edge_off := asphalt_w * 0.5 - 0.22
	root.add_child(_mesh_instance(_edge_line(points, edge_off, 0.18, 0.045), Color(0.92, 0.92, 0.88), 0.4, true))
	root.add_child(_mesh_instance(_edge_line(points, -edge_off, 0.18, 0.045), Color(0.92, 0.92, 0.88), 0.4, true))
	if oneway:
		root.add_child(_mesh_instance(_dashed(points, 0.12, 0.04), Color(0.92, 0.92, 0.88), 0.4, true))
	else:
		root.add_child(_mesh_instance(_dashed(points, 0.14, 0.04), Color(0.93, 0.78, 0.22), 0.4, true))
	return root


func _junction(node: Dictionary) -> MeshInstance3D:
	var pos: Vector3 = node.pos
	var radius := 5.0
	var edge_ids: Array = node.edges
	for edge_id in edge_ids:
		var edge: Dictionary = _edge_of(int(edge_id))
		if bool(edge.oneway):
			radius = maxf(radius, 3.4)
	var mesh := CylinderMesh.new()
	mesh.top_radius = radius
	mesh.bottom_radius = radius
	mesh.height = 0.08
	mesh.radial_segments = 20
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.position = Vector3(pos.x, pos.y + 0.01, pos.z)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.16, 0.17, 0.18)
	material.roughness = 0.84
	instance.material_override = material
	return instance


func _edge_of(edge_id: int) -> Dictionary:
	for edge_variant in network.edges:
		var edge: Dictionary = edge_variant
		if int(edge.id) == edge_id:
			return edge
	return {}


func _deck(points: PackedVector3Array) -> MeshInstance3D:
	var instance := _mesh_instance(_ribbon(points, 8.6, -0.55), Color(0.38, 0.39, 0.40), 0.9)
	return instance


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
	var rights := _rights(points)
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		if a.distance_to(b) < 0.0001:
			continue
		var ra: Vector3 = rights[i] * half
		var rb: Vector3 = rights[i + 1] * half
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
		var right := Vector3(-flat.z, 0.0, flat.x)
		rights.append(right)
	return rights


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
	root.add_child(_box(Vector3(1.75, 0.55, 4.3), Vector3(0, 0.48, 0), color))
	root.add_child(_box(Vector3(1.55, 0.48, 2.0), Vector3(0, 0.95, -0.15), color.darkened(0.18)))
	root.add_child(_box(Vector3(1.45, 0.28, 0.9), Vector3(0, 0.82, 1.15), Color(0.55, 0.72, 0.82)))
	var wheel_color := Color(0.08, 0.08, 0.09)
	for xz in [Vector2(-0.78, 1.35), Vector2(0.78, 1.35), Vector2(-0.78, -1.35), Vector2(0.78, -1.35)]:
		var wheel := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.32
		cyl.bottom_radius = 0.32
		cyl.height = 0.28
		wheel.mesh = cyl
		wheel.rotation_degrees = Vector3(0, 0, 90)
		wheel.position = Vector3(xz.x, 0.32, xz.y)
		var material := StandardMaterial3D.new()
		material.albedo_color = wheel_color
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
