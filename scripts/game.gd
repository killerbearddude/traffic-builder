extends Node3D

## First playable slice: draw roads, place one diamond interchange, run traffic.

const MAP_HALF := 110.0

var network := RoadNetwork.new()
var traffic := TrafficSim.new()

var camera: Camera3D
var road_root: Node3D
var vehicle_root: Node3D
var preview_mesh: MeshInstance3D
var ghost_root: Node3D

var mode: String = "road"
var playing: bool = false
var testing: bool = false

var yaw: float = 0.85
var pitch: float = -0.72
var cam_dist: float = 78.0
var cam_target: Vector3 = Vector3.ZERO

var drawing: bool = false
var drag_start: Vector3 = Vector3.ZERO
var drag_current: Vector3 = Vector3.ZERO
var placing: bool = false
var place_center: Vector3 = Vector3.ZERO
var place_yaw: float = 0.0
var orbiting: bool = false
var panning: bool = false
var last_mouse: Vector2 = Vector2.ZERO

var hint_label: Label
var status_label: Label
var road_button: Button
var interchange_button: Button
var play_button: Button

var vehicle_nodes: Dictionary = {}
var built_version: int = -1


func _ready() -> void:
	traffic.setup(network)
	_build_world()
	_build_ui()
	_refresh_roads()
	_update_camera()
	_set_status()


func _process(delta: float) -> void:
	_update_camera()
	if not testing and playing:
		traffic.step(delta)
	_sync_vehicles()
	if drawing or placing:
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
		elif event.keycode == KEY_ESCAPE:
			drawing = false
			placing = false
			_clear_preview()


func api_add_road(a: Vector3, b: Vector3) -> bool:
	var added := network.add_player_road(a, b)
	if added:
		_after_network_change()
	return added


func api_place_interchange(center: Vector3, yaw_radians: float) -> bool:
	var placed := network.place_diamond(center, yaw_radians)
	if placed:
		_after_network_change()
	return placed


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
		cam_dist = clampf(cam_dist - 4.0, 22.0, 160.0)
		return
	if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
		cam_dist = clampf(cam_dist + 4.0, 22.0, 160.0)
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
	var point: Vector3 = hit
	if event.pressed:
		if mode == "road":
			drawing = true
			drag_start = point
			drag_current = point
		elif mode == "interchange":
			placing = true
			place_center = point
			place_yaw = 0.0
			drag_start = point
		_update_preview()
	else:
		if drawing:
			drawing = false
			drag_current = point
			if network.add_player_road(drag_start, drag_current):
				_after_network_change()
			_clear_preview()
		elif placing:
			placing = false
			var delta: Vector3 = point - place_center
			if Vector2(delta.x, delta.z).length() >= 6.0:
				place_yaw = atan2(delta.z, delta.x)
			network.place_diamond(place_center, place_yaw)
			_after_network_change()
			_clear_preview()


func _on_mouse_motion(event: InputEventMouseMotion) -> void:
	if orbiting:
		var delta: Vector2 = event.position - last_mouse
		yaw -= delta.x * 0.008
		pitch = clampf(pitch - delta.y * 0.008, -1.35, -0.18)
		last_mouse = event.position
		return
	if panning or (orbiting and Input.is_key_pressed(KEY_SHIFT)):
		var delta: Vector2 = event.position - last_mouse
		var right := Vector3(cos(yaw), 0.0, -sin(yaw))
		var forward := Vector3(sin(yaw), 0.0, cos(yaw))
		cam_target -= right * delta.x * cam_dist * 0.002
		cam_target += forward * delta.y * cam_dist * 0.002
		cam_target.x = clampf(cam_target.x, -MAP_HALF, MAP_HALF)
		cam_target.z = clampf(cam_target.z, -MAP_HALF, MAP_HALF)
		last_mouse = event.position
		return
	if drawing or placing:
		var hit = _ground_hit(event.position)
		if hit == null:
			return
		var point: Vector3 = hit
		if drawing:
			drag_current = point
		elif placing:
			var delta: Vector3 = point - place_center
			if Vector2(delta.x, delta.z).length() >= 6.0:
				place_yaw = atan2(delta.z, delta.x)
		_update_preview()


func _build_world() -> void:
	var env := WorldEnvironment.new()
	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = Color(0.57, 0.70, 0.80)
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.72, 0.76, 0.80)
	environment.ambient_light_energy = 0.7
	env.environment = environment
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48, 40, 0)
	sun.shadow_enabled = true
	sun.light_energy = 1.15
	add_child(sun)

	var ground := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(MAP_HALF * 2.0, MAP_HALF * 2.0)
	ground.mesh = plane
	var ground_mat := StandardMaterial3D.new()
	ground_mat.albedo_color = Color(0.36, 0.45, 0.34)
	ground_mat.roughness = 0.95
	ground.material_override = ground_mat
	add_child(ground)

	add_child(_make_grid())

	road_root = Node3D.new()
	road_root.name = "Roads"
	add_child(road_root)

	vehicle_root = Node3D.new()
	vehicle_root.name = "Vehicles"
	add_child(vehicle_root)

	preview_mesh = MeshInstance3D.new()
	preview_mesh.name = "Preview"
	add_child(preview_mesh)

	ghost_root = Node3D.new()
	ghost_root.name = "Ghost"
	add_child(ghost_root)

	camera = Camera3D.new()
	camera.current = true
	camera.fov = 50.0
	add_child(camera)


func _make_grid() -> MeshInstance3D:
	var mesh_instance := MeshInstance3D.new()
	var immediate := ImmediateMesh.new()
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(0.28, 0.34, 0.27)
	immediate.surface_begin(Mesh.PRIMITIVE_LINES, material)
	var step := 10.0
	var extent := MAP_HALF
	var x := -extent
	while x <= extent:
		immediate.surface_add_vertex(Vector3(x, 0.03, -extent))
		immediate.surface_add_vertex(Vector3(x, 0.03, extent))
		x += step
	var z := -extent
	while z <= extent:
		immediate.surface_add_vertex(Vector3(-extent, 0.03, z))
		immediate.surface_add_vertex(Vector3(extent, 0.03, z))
		z += step
	immediate.surface_end()
	mesh_instance.mesh = immediate
	return mesh_instance


func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)

	var panel := PanelContainer.new()
	panel.position = Vector2(16, 16)
	panel.custom_minimum_size = Vector2(430, 0)
	layer.add_child(panel)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 8)
	panel.add_child(box)

	var title := Label.new()
	title.text = "Traffic Builder — first slice"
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

	play_button = Button.new()
	play_button.text = "Play traffic"
	play_button.pressed.connect(_toggle_play)
	row.add_child(play_button)

	hint_label = Label.new()
	hint_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	hint_label.custom_minimum_size = Vector2(400, 0)
	hint_label.text = "Drag on the map to draw a road. Roads snap and join into a network. Place diamond: click, drag to aim the highway, release. Right-drag orbits, middle-drag pans, wheel zooms. Space plays or pauses."
	box.add_child(hint_label)

	status_label = Label.new()
	box.add_child(status_label)


func _set_mode(next_mode: String) -> void:
	mode = next_mode
	drawing = false
	placing = false
	_clear_preview()
	_set_status()


func _toggle_play() -> void:
	api_set_playing(not playing)


func _after_network_change() -> void:
	traffic.reset()
	traffic.playing = playing
	_refresh_roads()
	_sync_vehicles()
	_set_status()


func _refresh_roads() -> void:
	if built_version == network.version:
		return
	built_version = network.version
	for child in road_root.get_children():
		child.queue_free()
	for edge_variant in network.edges:
		var edge: Dictionary = edge_variant
		var points: PackedVector3Array = edge.points
		road_root.add_child(_road_mesh(edge))
		if edge.kind == "highway" and points[0].y > 3.0 and points[points.size() - 1].y > 3.0:
			road_root.add_child(_pillar(points[0]))
			road_root.add_child(_pillar(points[points.size() - 1]))
	_set_status()


func _road_mesh(edge: Dictionary) -> MeshInstance3D:
	var oneway: bool = edge.oneway
	var points: PackedVector3Array = edge.points
	var width: float = 4.4 if oneway else 8.2
	var color := Color(0.16, 0.17, 0.18)
	if edge.kind == "ramp":
		color = Color(0.20, 0.19, 0.17)
	elif edge.kind == "highway":
		color = Color(0.14, 0.15, 0.17)
	var instance := MeshInstance3D.new()
	instance.mesh = _ribbon(points, width, 0.0)
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 0.85
	instance.material_override = material

	var markings := MeshInstance3D.new()
	markings.mesh = _ribbon(points, 0.18 if oneway else 0.16, 0.04)
	var mark_mat := StandardMaterial3D.new()
	mark_mat.albedo_color = Color(0.92, 0.82, 0.28) if not oneway else Color(0.9, 0.9, 0.88)
	mark_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	markings.material_override = mark_mat
	instance.add_child(markings)
	return instance


func _pillar(at: Vector3) -> MeshInstance3D:
	var pillar := MeshInstance3D.new()
	var cylinder := CylinderMesh.new()
	cylinder.top_radius = 0.45
	cylinder.bottom_radius = 0.55
	cylinder.height = maxf(at.y - 0.2, 1.0)
	pillar.mesh = cylinder
	pillar.position = Vector3(at.x, cylinder.height * 0.5, at.z)
	var material := StandardMaterial3D.new()
	material.albedo_color = Color(0.62, 0.62, 0.60)
	pillar.material_override = material
	return pillar


func _ribbon(points: PackedVector3Array, width: float, lift: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := width * 0.5
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var tangent := Vector3(b.x - a.x, 0.0, b.z - a.z)
		if tangent.length() < 0.0001:
			continue
		tangent = tangent.normalized()
		var right := Vector3(-tangent.z, 0.0, tangent.x) * half
		var a0 := a - right + Vector3(0, lift, 0)
		var a1 := a + right + Vector3(0, lift, 0)
		var b0 := b - right + Vector3(0, lift, 0)
		var b1 := b + right + Vector3(0, lift, 0)
		st.add_vertex(a0)
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(a0)
		st.add_vertex(b1)
		st.add_vertex(a1)
	st.generate_normals()
	return st.commit()


func _update_preview() -> void:
	_clear_preview()
	if drawing:
		var points := PackedVector3Array()
		points.append(drag_start + Vector3(0, 0.08, 0))
		points.append(drag_current + Vector3(0, 0.08, 0))
		preview_mesh.mesh = _ribbon(points, 8.2, 0.0)
		var material := StandardMaterial3D.new()
		material.albedo_color = Color(0.85, 0.75, 0.25, 0.7)
		material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		preview_mesh.material_override = material
	elif placing:
		var preview := RoadNetwork.new()
		preview.place_diamond(place_center, place_yaw)
		for edge_variant in preview.edges:
			var edge: Dictionary = edge_variant
			var ghost := _road_mesh(edge)
			ghost_root.add_child(ghost)


func _clear_preview() -> void:
	preview_mesh.mesh = null
	for child in ghost_root.get_children():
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
		var node: MeshInstance3D
		if vehicle_nodes.has(vehicle_id):
			node = vehicle_nodes[vehicle_id]
		else:
			node = _make_vehicle(color)
			vehicle_root.add_child(node)
			vehicle_nodes[vehicle_id] = node
		node.position = pos + Vector3(0, 0.7, 0)
		var look: Vector3 = pos + tangent
		if node.position.distance_to(look) > 0.05:
			node.look_at(look + Vector3(0, 0.7, 0), Vector3.UP)
	var stale: Array = []
	for id in vehicle_nodes.keys():
		if not live.has(id):
			stale.append(id)
	for id in stale:
		vehicle_nodes[id].queue_free()
		vehicle_nodes.erase(id)
	_set_status()


func _make_vehicle(color: Color) -> MeshInstance3D:
	var node := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(1.7, 1.2, 4.2)
	node.mesh = box
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	node.material_override = material
	return node


func _update_camera() -> void:
	if camera == null:
		return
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
	var mode_text := "Draw road" if mode == "road" else "Place diamond"
	var play_text := "Playing" if playing else "Paused"
	status_label.text = "%s · %s · roads %d · vehicles %d" % [
		mode_text, play_text, network.edge_count(), traffic.vehicles.size()
	]
	if play_button:
		play_button.text = "Pause traffic" if playing else "Play traffic"
	if road_button:
		road_button.disabled = mode == "road"
	if interchange_button:
		interchange_button.disabled = mode == "interchange"
