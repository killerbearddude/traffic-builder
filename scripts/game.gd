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
			# Deck stops short of acute merges so the asphalt taper/pad forms the
			# visible merge silhouette (constant-width deck reads as a hard step).
			var deck_start := 0.35
			var deck_end := 0.35
			# Deep deck inset so the asphalt taper pad owns the merge silhouette
			# (constant-width deck edge was the hard corner + pale strip).
			var deck_len := _polyline_length(points)
			if _node_has_acute_corner(_node_of(int(edge.a))):
				deck_start = minf(28.0, deck_len * 0.48)
			if _node_has_acute_corner(_node_of(int(edge.b))):
				deck_end = minf(28.0, deck_len * 0.48)
			var deck_pts := _trim_polyline(points, deck_start, deck_end)
			# If trim collapses a short segment, keep a tiny mid-stub — never the
			# full constant-width deck that reads as a hard merge step.
			if deck_pts.size() < 2 and deck_len > 4.0:
				deck_pts = _trim_polyline(points, deck_len * 0.35, deck_len * 0.35)
			if deck_pts.size() >= 2:
				road_root.add_child(_deck(deck_pts))
			else:
				road_root.add_child(_deck(points))
			var raw: PackedVector3Array = edge.points
			if raw[0].y > 3.5:
				road_root.add_child(_pillar(raw[0]))
			if raw[raw.size() - 1].y > 3.5:
				road_root.add_child(_pillar(raw[raw.size() - 1]))
			# Rails omitted: in review shots they read as pale hairlines along the
			# shoulder and fight acute merge curb continuity.
	for node_variant in network.nodes:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		if edge_ids.size() >= 2:
			road_root.add_child(_junction(node))
	_set_status()


func _road_mesh(edge: Dictionary, selected: bool = false) -> Node3D:
	var root := Node3D.new()
	# Through non-owners yield entirely — the owner draws one continuous strip across
	# the join. Double-draw was the outer curb step / pavement seam on White-Queen.
	if _is_through_yield_edge(edge):
		return root
	# Ribbons stop at the junction mouth; one merged junction polygon owns the join.
	var asphalt_pts: PackedVector3Array = _visual_edge_points(edge, false)
	var curb_pts: PackedVector3Array = _visual_edge_points(edge, true)
	var mark_pts: PackedVector3Array = _visual_edge_points(edge, true, 4.5)
	if asphalt_pts.size() < 2:
		return root
	var oneway: bool = edge.oneway
	var asphalt_w := 4.6 if oneway else 7.4
	var shoulder_w := 6.0 if oneway else 9.4
	var asphalt := Color(0.30, 0.42, 0.52) if selected else Color(0.13, 0.135, 0.14)
	# Narrow left/right edge curbs via offset strips (never wrap across the pavement).
	# Skip curb on ramps — tips at acute gores become cream stubs / floating arcs.
	# Highway at acute merges: skip curb entirely — inset curb was the pale deck strip.
	var skip_curb := bool(edge.oneway) or str(edge.kind) == "ramp"
	if str(edge.kind) == "highway" and (
		_node_has_acute_corner(_node_of(int(edge.a))) or _node_has_acute_corner(_node_of(int(edge.b)))
	):
		skip_curb = true
	var curb_color := Color(0.40, 0.38, 0.34)
	var curb_w := (shoulder_w - asphalt_w) * 0.5
	var curb_off := (asphalt_w + curb_w) * 0.5
	# One continuous through-centerline for collinear joins (owner only).
	var through_pts: PackedVector3Array = _through_curb_centerline(edge)
	if not skip_curb:
		var curb_path: PackedVector3Array = through_pts if through_pts.size() >= 2 else curb_pts
		if curb_path.size() >= 2:
			var skip_polys: Array = _acute_gore_skip_polys(edge)
			for side_sign in [1.0, -1.0]:
				var curb_mi := _mesh_instance(
					_shoulder_strip(
						curb_path, curb_off * side_sign, curb_w, 0.03, skip_polys,
						false, false, 0.0
					),
					curb_color, 0.92
				)
				if curb_mi.material_override != null:
					curb_mi.material_override.cull_mode = BaseMaterial3D.CULL_DISABLED
				root.add_child(curb_mi)
		# Ortho corner curbs are junction-owned (`_junction` curb ring).
		# Outer acute returns on surface + arterial (diamond ramp mouths).
		var kind := str(edge.kind)
		if kind == "surface" or kind == "arterial":
			_add_outer_acute_returns(root, edge, curb_off, curb_w, curb_color)
	# Collinear through-joins: constant-width strip avoids mitre wedges at residual kinks.
	# Ramps: taper asphalt width into acute merges so the join reads as a merge lane.
	var use_simple := _is_collinear_through(_node_of(int(edge.a))) or _is_collinear_through(_node_of(int(edge.b)))
	if bool(edge.oneway) or str(edge.kind) == "ramp":
		var taper_a := _node_has_acute_corner(_node_of(int(edge.a)))
		var taper_b := _node_has_acute_corner(_node_of(int(edge.b)))
		root.add_child(_mesh_instance(
			_ribbon_tapered(asphalt_pts, asphalt_w, 0.0, taper_a, taper_b), asphalt, 0.88
		))
	elif use_simple and through_pts.size() >= 2 and str(edge.kind) != "highway":
		# Same centerline as curb so pavement edge and curb stay one continuous join.
		# Never extend highway asphalt — that z-fights the elevated deck into hatched slabs.
		# Prefer asphalt mouth insets at far ends so pavement meets the junction pad.
		var asphalt_through := _through_asphalt_centerline(edge)
		var strip := asphalt_through if asphalt_through.size() >= 2 else through_pts
		root.add_child(_mesh_instance(_ribbon_simple(strip, asphalt_w, 0.0), asphalt, 0.88))
	elif str(edge.kind) == "highway" and (
		_node_has_acute_corner(_node_of(int(edge.a))) or _node_has_acute_corner(_node_of(int(edge.b)))
	):
		# Taper highway asphalt into acute merges so the silhouette matches the pad.
		var ht_a := _node_has_acute_corner(_node_of(int(edge.a)))
		var ht_b := _node_has_acute_corner(_node_of(int(edge.b)))
		root.add_child(_mesh_instance(
			_ribbon_tapered(asphalt_pts, asphalt_w, 0.0, ht_a, ht_b), asphalt, 0.88
		))
	elif use_simple:
		root.add_child(_mesh_instance(_ribbon_simple(asphalt_pts, asphalt_w, 0.0), asphalt, 0.88))
	else:
		root.add_child(_mesh_instance(_ribbon(asphalt_pts, asphalt_w, 0.0), asphalt, 0.88))
	# White edge lines flare into multi-way mouths and read as X / V trash — skip them there.
	# Ramps: skip all surface markings (stray white strokes at acute merges).
	var skip_marks := bool(edge.oneway) or str(edge.kind) == "ramp"
	var skip_edge_lines := skip_marks
	skip_edge_lines = skip_edge_lines or _node_degree(int(edge.a)) >= 3 or _node_degree(int(edge.b)) >= 3
	skip_edge_lines = skip_edge_lines or _node_has_acute_corner(_node_of(int(edge.a))) or _node_has_acute_corner(_node_of(int(edge.b)))
	skip_edge_lines = skip_edge_lines or _is_collinear_through(_node_of(int(edge.a))) or _is_collinear_through(_node_of(int(edge.b)))
	if mark_pts.size() >= 2 and _polyline_length(mark_pts) > 4.0 and not skip_marks:
		if not skip_edge_lines:
			var edge_off := asphalt_w * 0.5 - 0.2
			root.add_child(_mesh_instance(_edge_line(mark_pts, edge_off, 0.14, 0.034), Color(0.93, 0.93, 0.90), 0.4, true))
			root.add_child(_mesh_instance(_edge_line(mark_pts, -edge_off, 0.14, 0.034), Color(0.93, 0.93, 0.90), 0.4, true))
		if not skip_edge_lines:
			if oneway:
				root.add_child(_mesh_instance(_dashed(mark_pts, 0.11, 0.04), Color(0.93, 0.93, 0.90), 0.4, true))
			else:
				root.add_child(_mesh_instance(_dashed(mark_pts, 0.13, 0.04), Color(0.94, 0.80, 0.18), 0.4, true))
		elif not (_is_collinear_through(_node_of(int(edge.a))) or _is_collinear_through(_node_of(int(edge.b)))):
			# Keep center dashes on multi-way arms; skip only white edge lines there.
			if oneway:
				root.add_child(_mesh_instance(_dashed(mark_pts, 0.11, 0.04), Color(0.93, 0.93, 0.90), 0.4, true))
			else:
				root.add_child(_mesh_instance(_dashed(mark_pts, 0.13, 0.04), Color(0.94, 0.80, 0.18), 0.4, true))
	return root


func _is_through_yield_edge(edge: Dictionary) -> bool:
	# Surface/arterial non-owners at a collinear through-join draw nothing — the
	# owner meshes the full concatenated strip. Highways keep per-edge decks.
	if str(edge.kind) == "highway":
		return false
	var a_node: Dictionary = _node_of(int(edge.a))
	var b_node: Dictionary = _node_of(int(edge.b))
	var own_a := _is_collinear_through(a_node) and _owns_through_curb(a_node, int(edge.id))
	var own_b := _is_collinear_through(b_node) and _owns_through_curb(b_node, int(edge.id))
	var skip_a := _is_collinear_through(a_node) and not _owns_through_curb(a_node, int(edge.id))
	var skip_b := _is_collinear_through(b_node) and not _owns_through_curb(b_node, int(edge.id))
	return (skip_a or skip_b) and not own_a and not own_b


func _through_strip_endpoints(edge: Dictionary) -> Dictionary:
	# Geometric start/end nodes of the owner's concatenated through strip.
	var start_node := int(edge.a)
	var end_node := int(edge.b)
	var start_eid := int(edge.id)
	var end_eid := int(edge.id)
	var a_node: Dictionary = _node_of(start_node)
	var b_node: Dictionary = _node_of(end_node)
	if _is_collinear_through(a_node) and _owns_through_curb(a_node, int(edge.id)):
		var other_a := _neighbor_through_edge(edge, true)
		if not other_a.is_empty():
			start_node = int(other_a.b) if int(other_a.a) == int(edge.a) else int(other_a.a)
			start_eid = int(other_a.id)
	if _is_collinear_through(b_node) and _owns_through_curb(b_node, int(edge.id)):
		var other_b := _neighbor_through_edge(edge, false)
		if not other_b.is_empty():
			end_node = int(other_b.b) if int(other_b.a) == int(edge.b) else int(other_b.a)
			end_eid = int(other_b.id)
	return {
		"start_node": start_node,
		"end_node": end_node,
		"start_eid": start_eid,
		"end_eid": end_eid,
	}


func _neighbor_through_edge(edge: Dictionary, at_start: bool) -> Dictionary:
	var node_id := int(edge.a) if at_start else int(edge.b)
	var node: Dictionary = _node_of(node_id)
	for eid in node.edges:
		if int(eid) != int(edge.id):
			return _edge_of(int(eid))
	return {}


func _through_raw_centerline(edge: Dictionary) -> PackedVector3Array:
	# Shared untrimmed through-path for curb AND asphalt (same shape — mismatched
	# independent Chaikin was a White-Queen curb/shoulder step).
	if str(edge.kind) == "highway":
		return PackedVector3Array()
	var a_node: Dictionary = _node_of(int(edge.a))
	var b_node: Dictionary = _node_of(int(edge.b))
	var own_a := _is_collinear_through(a_node) and _owns_through_curb(a_node, int(edge.id))
	var own_b := _is_collinear_through(b_node) and _owns_through_curb(b_node, int(edge.id))
	var skip_a := _is_collinear_through(a_node) and not _owns_through_curb(a_node, int(edge.id))
	var skip_b := _is_collinear_through(b_node) and not _owns_through_curb(b_node, int(edge.id))
	if (skip_a or skip_b) and not own_a and not own_b:
		return PackedVector3Array()
	if not own_a and not own_b:
		return PackedVector3Array()
	var pts: PackedVector3Array = edge.points
	if pts.size() < 2:
		return PackedVector3Array()
	var out := PackedVector3Array()
	if own_a:
		var pref := _neighbor_through_extension(edge, true, -1.0)
		for i in range(pref.size()):
			out.append(pref[i])
	if out.size() == 0:
		for p in pts:
			out.append(p)
	else:
		for i in range(1, pts.size()):
			out.append(pts[i])
	if own_b:
		var suf := _neighbor_through_extension(edge, false, -1.0)
		for i in range(1, suf.size()):
			out.append(suf[i])
	# Long cubic across the join, then heavy smooth so BOTH shoulders stay continuous.
	# Wider window + extra laplacian kills the residual lower-curb step on the
	# White-Queen curve→connector join that survived a 40m cubic alone.
	if own_a:
		out = _respline_through_window(out, a_node.pos, 56.0)
	if own_b:
		out = _respline_through_window(out, b_node.pos, 56.0)
	out = _laplacian_polyline(out, 22)
	out = _chaikin_polyline(out, 5)
	out = _laplacian_polyline(out, 8)
	return out


func _through_curb_centerline(edge: Dictionary) -> PackedVector3Array:
	# Owner strip trimmed with curb mouth insets at the geometric far ends.
	if str(edge.kind) == "highway":
		return _visual_edge_points(edge, true)
	var a_node: Dictionary = _node_of(int(edge.a))
	var b_node: Dictionary = _node_of(int(edge.b))
	var own_a := _is_collinear_through(a_node) and _owns_through_curb(a_node, int(edge.id))
	var own_b := _is_collinear_through(b_node) and _owns_through_curb(b_node, int(edge.id))
	var skip_a := _is_collinear_through(a_node) and not _owns_through_curb(a_node, int(edge.id))
	var skip_b := _is_collinear_through(b_node) and not _owns_through_curb(b_node, int(edge.id))
	if (skip_a or skip_b) and not own_a and not own_b:
		return PackedVector3Array()
	var out: PackedVector3Array = _through_raw_centerline(edge)
	if out.size() < 2:
		if own_a or own_b:
			return PackedVector3Array()
		return _visual_edge_points(edge, true)
	var ends: Dictionary = _through_strip_endpoints(edge)
	var start_inset := (
		_join_inset_for_node(int(ends.start_node), int(ends.start_eid), true)
		if own_a else _through_curb_inset(edge, true)
	)
	var end_inset := (
		_join_inset_for_node(int(ends.end_node), int(ends.end_eid), true)
		if own_b else _through_curb_inset(edge, false)
	)
	var trimmed := _trim_polyline(out, start_inset, end_inset)
	if trimmed.size() < 2:
		if own_a or own_b:
			return PackedVector3Array()
		return _visual_edge_points(edge, true)
	return trimmed


func _respline_through_window(
	pts: PackedVector3Array, join_pos: Vector3, half_window: float
) -> PackedVector3Array:
	# Replace ±half_window around join_pos with a cubic matching body tangents.
	if pts.size() < 6:
		return pts
	var best_i := 0
	var best_d := INF
	for i in range(pts.size()):
		var d: float = Vector3(pts[i].x - join_pos.x, 0.0, pts[i].z - join_pos.z).length()
		if d < best_d:
			best_d = d
			best_i = i
	if best_d > 4.0:
		return pts
	# Walk outward to cut points ~half_window from the join.
	var start_i := best_i
	var remaining := half_window
	while start_i > 0 and remaining > 0.0:
		var seg: float = pts[start_i].distance_to(pts[start_i - 1])
		remaining -= seg
		start_i -= 1
		if remaining <= 0.0:
			break
	var end_i := best_i
	remaining = half_window
	while end_i < pts.size() - 1 and remaining > 0.0:
		var seg2: float = pts[end_i].distance_to(pts[end_i + 1])
		remaining -= seg2
		end_i += 1
		if remaining <= 0.0:
			break
	if end_i - start_i < 4:
		return pts
	var p0: Vector3 = pts[start_i]
	var p3: Vector3 = pts[end_i]
	var t0: Vector3 = pts[mini(start_i + 1, pts.size() - 1)] - pts[maxi(start_i - 1, 0)]
	if start_i + 2 < pts.size():
		t0 = pts[start_i + 1] - p0
	var t1: Vector3 = p3 - pts[maxi(end_i - 1, 0)]
	if end_i - 2 >= 0:
		t1 = p3 - pts[end_i - 1]
	t0.y = 0.0
	t1.y = 0.0
	if t0.length() < 0.001 or t1.length() < 0.001:
		return pts
	t0 = t0.normalized()
	t1 = t1.normalized()
	var span: float = p0.distance_to(p3)
	var h1: Vector3 = p0 + t0 * (span * 0.38)
	var h2: Vector3 = p3 - t1 * (span * 0.38)
	h1.y = p0.y
	h2.y = p3.y
	var steps := maxi(16, int(span / 0.75))
	var mid := PackedVector3Array()
	for s in range(steps + 1):
		var u := float(s) / float(steps)
		var omu := 1.0 - u
		var p: Vector3 = (
			p0 * (omu * omu * omu)
			+ h1 * (3.0 * omu * omu * u)
			+ h2 * (3.0 * omu * u * u)
			+ p3 * (u * u * u)
		)
		p.y = lerpf(p0.y, p3.y, u)
		mid.append(p)
	# Reject bow-tie / reversal blends — they paint cream X strokes.
	for i in range(mid.size() - 1):
		var step: Vector3 = mid[i + 1] - mid[i]
		step.y = 0.0
		if step.length() < 0.0001:
			continue
		var expect: Vector3 = (p3 - p0)
		expect.y = 0.0
		if expect.length() > 0.001 and step.normalized().dot(expect.normalized()) < -0.2:
			return pts
	var rebuilt := PackedVector3Array()
	for i in range(start_i):
		rebuilt.append(pts[i])
	for i in range(mid.size()):
		if rebuilt.size() > 0 and rebuilt[rebuilt.size() - 1].distance_to(mid[i]) < 0.02:
			continue
		rebuilt.append(mid[i])
	for i in range(end_i + 1, pts.size()):
		if rebuilt.size() > 0 and rebuilt[rebuilt.size() - 1].distance_to(pts[i]) < 0.02:
			continue
		rebuilt.append(pts[i])
	return rebuilt if rebuilt.size() >= 4 else pts


func _laplacian_polyline(pts: PackedVector3Array, passes: int) -> PackedVector3Array:
	if pts.size() < 4:
		return pts
	var cur: PackedVector3Array = pts
	for _p in range(passes):
		var nxt := PackedVector3Array()
		nxt.append(cur[0])
		for i in range(1, cur.size() - 1):
			var smoothed: Vector3 = (cur[i - 1] + cur[i + 1]) * 0.5
			smoothed.y = cur[i].y
			nxt.append(cur[i].lerp(smoothed, 0.65))
		nxt.append(cur[cur.size() - 1])
		cur = nxt
	return cur


func _through_asphalt_centerline(edge: Dictionary) -> PackedVector3Array:
	# Same raw through-path as curb; asphalt mouth insets only at far ends.
	if str(edge.kind) == "highway" or _is_through_yield_edge(edge):
		return PackedVector3Array()
	var a_node: Dictionary = _node_of(int(edge.a))
	var b_node: Dictionary = _node_of(int(edge.b))
	var own_a := _is_collinear_through(a_node) and _owns_through_curb(a_node, int(edge.id))
	var own_b := _is_collinear_through(b_node) and _owns_through_curb(b_node, int(edge.id))
	if not own_a and not own_b:
		return PackedVector3Array()
	var out: PackedVector3Array = _through_raw_centerline(edge)
	if out.size() < 2:
		return PackedVector3Array()
	var ends: Dictionary = _through_strip_endpoints(edge)
	var start_inset := (
		_join_inset_for_node(int(ends.start_node), int(ends.start_eid), false)
		if own_a else _join_inset_for_node(int(edge.a), int(edge.id), false)
	)
	var end_inset := (
		_join_inset_for_node(int(ends.end_node), int(ends.end_eid), false)
		if own_b else _join_inset_for_node(int(edge.b), int(edge.id), false)
	)
	var trimmed := _trim_polyline(out, start_inset, end_inset)
	return trimmed if trimmed.size() >= 2 else PackedVector3Array()


func _chaikin_polyline(pts: PackedVector3Array, passes: int) -> PackedVector3Array:
	if pts.size() < 3:
		return pts
	var cur: PackedVector3Array = pts
	for _p in range(passes):
		var nxt := PackedVector3Array()
		nxt.append(cur[0])
		for i in range(cur.size() - 1):
			var a: Vector3 = cur[i]
			var b: Vector3 = cur[i + 1]
			var q := a.lerp(b, 0.25)
			var r := a.lerp(b, 0.75)
			q.y = a.y
			r.y = b.y
			nxt.append(q)
			nxt.append(r)
		nxt.append(cur[cur.size() - 1])
		cur = nxt
	return cur


func _offset_then_smooth(points: PackedVector3Array, offset: float, do_smooth: bool) -> PackedVector3Array:
	if points.size() < 2:
		return points
	var rights: Array = _stable_rights(points)
	var out := PackedVector3Array()
	for i in range(points.size()):
		var p: Vector3 = points[i]
		var r: Vector3 = rights[i]
		var q: Vector3 = p + r * offset
		q.y = p.y
		out.append(q)
	if do_smooth and out.size() >= 4:
		out = _chaikin_polyline(out, 3)
	return out


func _owns_through_curb(node: Dictionary, edge_id: int) -> bool:
	var best := edge_id
	for eid in node.edges:
		best = mini(best, int(eid))
	return best == edge_id


func _through_curb_inset(edge: Dictionary, at_start: bool) -> float:
	var node_id := int(edge.a) if at_start else int(edge.b)
	var node: Dictionary = _node_of(node_id)
	if node.is_empty() or node.edges.size() < 2:
		return 0.0
	if _is_collinear_through(node):
		if _owns_through_curb(node, int(edge.id)):
			return -1.0
		return 8.0  # non-owner fully yields the through strip
	# Ortho: arm curb tip at the junction corner-arc tangent.
	if _node_wants_ortho_fillets(node):
		var ah := _asphalt_half_for_node(node)
		var sh := _shoulder_half_for_node(node)
		var return_r := 3.0
		var curb_span := sh - ah
		var asphalt_r := clampf(return_r - curb_span, 1.6, 2.5)
		var shoulder_r := asphalt_r + curb_span
		return maxf(sh - shoulder_r, 0.35)
	if _node_has_acute_corner(node):
		# Pull ALL curbs back at merges — tips were pale blobs on arterial/highway.
		return _crossing_half_width(node, int(edge.id)) + 3.6
	if node.edges.size() >= 2:
		return _crossing_half_width(node, int(edge.id)) + 0.15
	return 0.0


func _neighbor_through_extension(edge: Dictionary, at_start: bool, length: float) -> PackedVector3Array:
	# length < 0 → consume the entire neighbor edge (no handoff seam).
	var other: Dictionary = _neighbor_through_edge(edge, at_start)
	if other.is_empty():
		return PackedVector3Array()
	var node_id := int(edge.a) if at_start else int(edge.b)
	var opts: PackedVector3Array = other.points
	if opts.size() < 2:
		return PackedVector3Array()
	var full := length < 0.0
	var remaining := 1.0e9 if full else length
	# Walk away from the shared node along the neighbor.
	var from_start := int(other.a) == node_id
	var chain := PackedVector3Array()
	if from_start:
		chain.append(opts[0])
		for i in range(opts.size() - 1):
			var a: Vector3 = opts[i]
			var b: Vector3 = opts[i + 1]
			var seg := a.distance_to(b)
			if seg < 0.0001:
				continue
			if not full and remaining <= seg:
				chain.append(a.lerp(b, remaining / seg))
				break
			chain.append(b)
			remaining -= seg
	else:
		chain.append(opts[opts.size() - 1])
		for i in range(opts.size() - 1, 0, -1):
			var a2: Vector3 = opts[i]
			var b2: Vector3 = opts[i - 1]
			var seg2 := a2.distance_to(b2)
			if seg2 < 0.0001:
				continue
			if not full and remaining <= seg2:
				chain.append(a2.lerp(b2, remaining / seg2))
				break
			chain.append(b2)
			remaining -= seg2
	# Orientation: when prepending at our start, chain should run toward our edge
	# (neighbor far → node). When appending at our end, chain should run away
	# (node → neighbor far). from_start walk already goes node→far.
	if at_start:
		# Need far→node for prepend.
		var rev := PackedVector3Array()
		for i in range(chain.size() - 1, -1, -1):
			rev.append(chain[i])
		return rev
	return chain


func _curb_line_with_ortho_arcs(
	edge: Dictionary, centerline: PackedVector3Array, offset: float, is_right_side: bool
) -> PackedVector3Array:
	# Offset the centerline into a curb polyline; on the outward-right side, splice
	# each owned ortho corner arc into the same polyline (one continuous curb).
	if centerline.size() < 2:
		return PackedVector3Array()
	var rights: Array = _stable_rights(centerline)
	var line := PackedVector3Array()
	for i in range(centerline.size()):
		var q: Vector3 = centerline[i] + rights[i] * offset
		q.y = centerline[i].y
		line.append(q)
	if not is_right_side:
		return line
	var curb_off := absf(offset)
	var curb_w := 1.0
	for at_start in [true, false]:
		var data: Variant = _ortho_corner_annulus_data(edge, curb_off, curb_w, at_start)
		if data == null:
			continue
		var arc: PackedVector3Array = _ortho_arc_points(data)
		if arc.size() < 2:
			continue
		if at_start:
			# Arc is tip_a→tip_b; at start tip_a meets line[0]. Prepend tip_b→tip_a.
			var pref := PackedVector3Array()
			for i in range(arc.size() - 1, -1, -1):
				pref.append(arc[i])
			var merged := PackedVector3Array()
			for p in pref:
				merged.append(p)
			for i in range(1, line.size()):
				merged.append(line[i])
			line = merged
		else:
			var merged2 := PackedVector3Array()
			for i in range(line.size()):
				merged2.append(line[i])
			for i in range(1, arc.size()):
				merged2.append(arc[i])
			line = merged2
	return line


func _ortho_arc_points(data: Dictionary) -> PackedVector3Array:
	var fc: Vector2 = data.fc
	var a0: float = float(data.a0)
	var delta: float = float(data.delta)
	var r_in: float = float(data.r_in)
	var r_out: float = float(data.r_out)
	var y: float = float(data.y)
	var mid_r := (r_in + r_out) * 0.5
	var steps := 20
	var arc := PackedVector3Array()
	for s_i in range(steps + 1):
		var u := float(s_i) / float(steps)
		var ang := a0 + delta * u
		var p := fc + Vector2(cos(ang), sin(ang)) * mid_r
		arc.append(Vector3(p.x, y, p.y))
	return arc


func _add_road_corner_returns(
	root: Node3D, edge: Dictionary, curb_off: float, curb_w: float, curb_color: Color
) -> void:
	# Filled quarter-annulus in the grass corner (not a ribbon with blunt end caps —
	# those were the White-Queen crossing tabs).
	for at_start in [true, false]:
		var data: Variant = _ortho_corner_annulus_data(edge, curb_off, curb_w, at_start)
		if data == null:
			continue
		var rim := _mesh_instance(_filled_annulus_mesh(data), curb_color, 0.92)
		rim.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if rim.material_override != null:
			rim.material_override.cull_mode = BaseMaterial3D.CULL_DISABLED
		root.add_child(rim)


func _filled_annulus_mesh(data: Dictionary) -> ArrayMesh:
	# Solid quarter-ring between r_in and r_out — no rectangular tip faces.
	var fc: Vector2 = data.fc
	var a0: float = float(data.a0)
	var delta: float = float(data.delta)
	var r_in: float = float(data.r_in)
	var r_out: float = float(data.r_out)
	var y: float = float(data.y)
	var steps := 20
	var poly := PackedVector2Array()
	for s_i in range(steps + 1):
		var u := float(s_i) / float(steps)
		var ang := a0 + delta * u
		poly.append(fc + Vector2(cos(ang), sin(ang)) * r_out)
	for s_i in range(steps + 1):
		var u2 := float(s_i) / float(steps)
		var ang2 := a0 + delta * (1.0 - u2)
		poly.append(fc + Vector2(cos(ang2), sin(ang2)) * r_in)
	return _filled_polygon_2d(poly, y + 0.03)


func _add_outer_acute_returns(
	root: Node3D, edge: Dictionary, curb_off: float, curb_w: float, curb_color: Color
) -> void:
	# At acute merges, round only the wide outer corners (never the gore).
	for at_start in [true, false]:
		var data: Variant = _outer_acute_annulus_data(edge, curb_off, curb_w, at_start)
		if data == null:
			continue
		var rim := _mesh_instance(_filled_annulus_mesh(data), curb_color, 0.92)
		rim.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if rim.material_override != null:
			rim.material_override.cull_mode = BaseMaterial3D.CULL_DISABLED
		root.add_child(rim)


func _outer_acute_annulus_data(
	edge: Dictionary, curb_off: float, curb_w: float, at_start: bool
) -> Variant:
	var node_id := int(edge.a) if at_start else int(edge.b)
	var node: Dictionary = _node_of(node_id)
	if node.is_empty() or not _node_has_acute_corner(node):
		return null
	var approaches := _junction_approaches(node)
	if approaches.size() < 2:
		return null
	var idx := -1
	for i in range(approaches.size()):
		if int(approaches[i].edge_id) == int(edge.id):
			idx = i
			break
	if idx < 0:
		return null
	var ap: Dictionary = approaches[idx]
	# Prefer the neighbor that forms a wide outer corner with this approach.
	var best_j := -1
	var best_dot := 1.0
	for j in range(approaches.size()):
		if j == idx:
			continue
		var d: float = float(ap.dir.dot(approaches[j].dir))
		# Outer / near-orthogonal-or-obtuse; skip the acute gore pair (d > 0.55).
		if d > 0.35:
			continue
		if d < best_dot:
			best_dot = d
			best_j = j
	if best_j < 0:
		return null
	var next: Dictionary = approaches[best_j]
	# Own the corner from the outward-right side when next is CCW from ap.
	var cross: float = float(ap.dir.x) * float(next.dir.z) - float(ap.dir.z) * float(next.dir.x)
	if cross < 0.0:
		return null
	var ah := float(ap.asphalt_half)
	# Larger outer fillet on arterial/ramp mouths so joins read rounded, not pinched.
	var return_r := 4.2
	var asphalt_r := clampf(return_r - 1.1, 1.4, 3.0)
	var inset := maxf(ah - asphalt_r, 0.6)
	var c := Vector2(node.pos.x, node.pos.z)
	var dir := Vector2(ap.dir.x, ap.dir.z).normalized()
	var right := Vector2(ap.right.x, ap.right.z).normalized()
	var next_dir := Vector2(next.dir.x, next.dir.z).normalized()
	var next_right := Vector2(next.right.x, next.right.z).normalized()
	var tip_a := c + dir * inset + right * curb_off
	var tip_b := c + next_dir * inset - next_right * curb_off
	var fc := c + dir * inset + right * inset
	var mid_r := tip_a.distance_to(fc)
	if mid_r < 0.9:
		return null
	var half := curb_w * 0.5
	var r_in := maxf(mid_r - half, asphalt_r)
	var r_out := mid_r + half
	var v0 := tip_a - fc
	var v1 := tip_b - fc
	if v0.length() < 0.05 or v1.length() < 0.05:
		return null
	var a0 := atan2(v0.y, v0.x)
	var a1 := atan2(v1.y, v1.x)
	var delta := a1 - a0
	while delta > PI:
		delta -= TAU
	while delta < -PI:
		delta += TAU
	var mid_ang := a0 + delta * 0.5
	var mid_pt := fc + Vector2(cos(mid_ang), sin(mid_ang)) * mid_r
	if (mid_pt - c).length() < (tip_a - c).length() * 0.9:
		delta = delta - TAU if delta > 0.0 else delta + TAU
	if absf(delta) < 0.25 or absf(delta) > PI * 0.85:
		return null
	var mid_check := fc + Vector2(cos(a0 + delta * 0.5), sin(a0 + delta * 0.5)) * mid_r
	# Reject arcs that land in the gore / over pavement (pale blobs).
	if (mid_check - c).length() < ah * 1.55:
		return null
	# Also reject if either tip sits inside the asphalt mouth.
	if (tip_a - c).length() < ah * 1.2 or (tip_b - c).length() < ah * 1.2:
		return null
	# Reject skinny wedges — those read as cream tabs / blobs at ramp ends.
	if absf(delta) < 0.35:
		return null
	return {
		"fc": fc,
		"a0": a0,
		"delta": delta,
		"r_in": r_in,
		"r_out": r_out,
		"y": node.pos.y,
	}


func _ortho_corner_annulus_data(
	edge: Dictionary, curb_off: float, curb_w: float, at_start: bool
) -> Variant:
	var node_id := int(edge.a) if at_start else int(edge.b)
	var node: Dictionary = _node_of(node_id)
	if not _node_wants_axis_fillets(node):
		return null
	var approaches := _junction_approaches(node)
	if approaches.size() < 2:
		return null
	var idx := -1
	for i in range(approaches.size()):
		if int(approaches[i].edge_id) == int(edge.id):
			idx = i
			break
	if idx < 0:
		return null
	# Only emit from the outward-right side of this approach (one owner per corner).
	var ap: Dictionary = approaches[idx]
	var next: Dictionary = approaches[(idx + 1) % approaches.size()]
	var ah := _asphalt_half_for_node(node)
	# 6fdabee-style quarter fillet — proven rounded corners (tabs handled by
	# tapering arm curbs to zero before this tip).
	var return_r := 3.2
	var asphalt_r := clampf(return_r - 1.05, 1.6, 2.6)
	var inset := maxf(ah - asphalt_r, 0.4) + 0.15
	var c := Vector2(node.pos.x, node.pos.z)
	var dir := Vector2(ap.dir.x, ap.dir.z).normalized()
	var right := Vector2(ap.right.x, ap.right.z).normalized()
	var next_dir := Vector2(next.dir.x, next.dir.z).normalized()
	var next_right := Vector2(next.right.x, next.right.z).normalized()
	var tip_a := c + dir * inset + right * curb_off
	var tip_b := c + next_dir * inset - next_right * curb_off
	var fc := c + dir * (inset - 0.15) + right * (inset - 0.15)
	var mid_r := tip_a.distance_to(fc)
	if mid_r < 1.0:
		return null
	var half := curb_w * 0.5
	var r_in := maxf(mid_r - half, asphalt_r)
	var r_out := mid_r + half
	var v0 := tip_a - fc
	var v1 := tip_b - fc
	if v0.length() < 0.05 or v1.length() < 0.05:
		return null
	var a0 := atan2(v0.y, v0.x)
	var a1 := atan2(v1.y, v1.x)
	var delta := a1 - a0
	while delta > PI:
		delta -= TAU
	while delta < -PI:
		delta += TAU
	var mid_ang := a0 + delta * 0.5
	var mid_pt := fc + Vector2(cos(mid_ang), sin(mid_ang)) * mid_r
	if (mid_pt - c).length() < (tip_a - c).length() * 0.92:
		delta = delta - TAU if delta > 0.0 else delta + TAU
	if absf(delta) < 0.2 or absf(delta) > PI * 0.75:
		return null
	var mid_check := fc + Vector2(cos(a0 + delta * 0.5), sin(a0 + delta * 0.5)) * mid_r
	if absf(mid_check.x - c.x) < ah * 0.85 and absf(mid_check.y - c.y) < ah * 0.85:
		return null
	return {
		"fc": fc,
		"a0": a0,
		"delta": delta,
		"r_in": r_in,
		"r_out": r_out,
		"y": node.pos.y,
	}


func _radial_annulus_mesh(data: Dictionary) -> ArrayMesh:
	# Arc-centerline curb ribbon. Extend past both tips along the arc so ends
	# feather under the arm-curb taper; blunt full-width end caps were the
	# White-Queen crossing "tabs".
	var fc: Vector2 = data.fc
	var a0: float = float(data.a0)
	var delta: float = float(data.delta)
	var r_in: float = float(data.r_in)
	var r_out: float = float(data.r_out)
	var y: float = float(data.y)
	var mid_r := (r_in + r_out) * 0.5
	var curb_w := maxf(r_out - r_in, 0.35)
	# ~1.4m past each tip along the arc (radians ≈ s / r).
	var extend := clampf(1.4 / maxf(mid_r, 0.5), 0.08, 0.35)
	var sign := 1.0 if delta >= 0.0 else -1.0
	var a_lo := a0 - extend * sign
	var a_hi := a0 + delta + extend * sign
	var span := a_hi - a_lo
	var steps := 28
	var arc := PackedVector3Array()
	for s_i in range(steps + 1):
		var u := float(s_i) / float(steps)
		var ang := a_lo + span * u
		var p := fc + Vector2(cos(ang), sin(ang)) * mid_r
		arc.append(Vector3(p.x, y, p.y))
	var taper_len := maxf(curb_w * 2.4, 1.7)
	return _edge_line_tapered(arc, 0.0, curb_w, 0.03, [], true, true, taper_len)


func _node_degree(node_id: int) -> int:
	var node: Dictionary = _node_of(node_id)
	if node.is_empty():
		return 0
	return int(node.edges.size())


func _visual_edge_points(edge: Dictionary, for_curb: bool, extra_inset: float = 0.0) -> PackedVector3Array:
	var points: PackedVector3Array = edge.points
	if points.size() < 2:
		return points
	var start_inset := _join_inset_for_node(int(edge.a), int(edge.id), for_curb) + extra_inset
	var end_inset := _join_inset_for_node(int(edge.b), int(edge.id), for_curb) + extra_inset
	var trimmed := _trim_polyline(points, start_inset, end_inset)
	return _square_polyline_ends(trimmed, edge, for_curb, extra_inset)


func _join_inset_for_node(node_id: int, edge_id: int, for_curb: bool) -> float:
	var node: Dictionary = _node_of(node_id)
	if node.is_empty():
		return 0.0
	var edge_ids: Array = node.edges
	if edge_ids.size() < 2:
		return 0.0
	if _is_collinear_through(node):
		# Through-strip ownership lives in `_through_curb_centerline`. Non-owner must
		# clear the owner's long extension (≥48) or the handoff creates a curb step.
		if for_curb:
			return -0.55 if _owns_through_curb(node, edge_id) else 8.0
		return -2.0 if _owns_through_curb(node, edge_id) else 50.0
	var mouth := _crossing_half_width(node, edge_id)
	var acute := _node_has_acute_corner(node)
	if acute:
		# Ribbons own acute merges: overlap asphalt hard. All curbs stop before the
		# gore so tips cannot become pale blobs; outer returns own the rounds.
		if for_curb:
			return mouth + 2.8
		return -2.4
	# Orthogonal: asphalt overlaps the pad; curb tip at corner-arc tangent.
	if _node_wants_ortho_fillets(node):
		var ah := _asphalt_half_for_node(node)
		var sh := _shoulder_half_for_node(node)
		var return_r := 3.0
		var curb_span := sh - ah
		var asphalt_r := clampf(return_r - curb_span, 1.6, 2.5)
		var shoulder_r := asphalt_r + curb_span
		var tip := maxf(sh - shoulder_r, 0.35)
		return tip if for_curb else maxf(ah - asphalt_r, 0.2) - 0.45
	if for_curb:
		return mouth + 0.15
	return -1.1


func _node_wants_ortho_fillets(node: Dictionary) -> bool:
	# Road-owned curb wraps only on axis-aligned ortho (review crossing). Rotated
	# diamond arterials keep rounded asphalt pads without curb-wrap experiments.
	return _node_wants_axis_fillets(node)


func _node_wants_axis_fillets(node: Dictionary) -> bool:
	if node.is_empty() or _node_has_acute_corner(node):
		return false
	var approaches := _junction_approaches(node)
	if not _approaches_are_orthogonal(approaches):
		return false
	for approach_variant in approaches:
		var d := Vector2(approach_variant.dir.x, approach_variant.dir.z).normalized()
		if absf(d.x) > 0.25 and absf(d.y) > 0.25:
			return false
	return true


func _junction_frame(approaches: Array) -> Dictionary:
	# Local e0/e1 frame for rounded pads on rotated orthogonal junctions.
	var e0 := Vector2()
	var e1 := Vector2()
	for approach_variant in approaches:
		var d := Vector2(approach_variant.dir.x, approach_variant.dir.z).normalized()
		if e0.length() < 0.1:
			e0 = d
			continue
		if absf(d.dot(e0)) < 0.35:
			e1 = d
			break
	if e1.length() < 0.1:
		e1 = Vector2(-e0.y, e0.x)
	e0 = e0.normalized()
	e1 = (e1 - e0 * e1.dot(e0))
	if e1.length() < 0.1:
		e1 = Vector2(-e0.y, e0.x)
	else:
		e1 = e1.normalized()
	if e0.x * e1.y - e0.y * e1.x < 0.0:
		e1 = -e1
	return {"e0": e0, "e1": e1}


func _shoulder_half_for_node(node: Dictionary) -> float:
	var widest := 4.7
	for edge_id in node.edges:
		var edge: Dictionary = _edge_of(int(edge_id))
		if edge.is_empty():
			continue
		var half := 3.0 if bool(edge.oneway) else 4.7
		if str(edge.kind) == "highway":
			half = 4.8
		widest = maxf(widest, half)
	return widest


func _asphalt_half_for_node(node: Dictionary) -> float:
	var widest := 3.7
	for edge_id in node.edges:
		var edge: Dictionary = _edge_of(int(edge_id))
		if edge.is_empty():
			continue
		var half := 2.3 if bool(edge.oneway) else 3.7
		if str(edge.kind) == "highway":
			half = 3.7
		widest = maxf(widest, half)
	return widest


func _node_has_acute_corner(node: Dictionary) -> bool:
	# Sharp ramp gores (~parallel edges) OR any interchange ramp onto arterial/highway.
	var dirs := _approach_dirs(node)
	if dirs.size() < 2:
		return false
	for i in range(dirs.size()):
		if float(dirs[i].dir.dot(dirs[(i + 1) % dirs.size()].dir)) > 0.55:
			return true
	# Arterial/highway + ramp joins are often ~60–80° (dot < 0.55) but still need
	# taper pads and rounded returns — otherwise curb tips become pale blobs.
	if _node_is_ramp_merge(node):
		return true
	return false


func _node_is_ramp_merge(node: Dictionary) -> bool:
	if node.is_empty() or node.edges.size() < 3:
		return false
	var has_ramp := false
	var has_main := false
	for eid in node.edges:
		var edge: Dictionary = _edge_of(int(eid))
		if edge.is_empty():
			continue
		var kind := str(edge.kind)
		if kind == "ramp" or bool(edge.oneway):
			has_ramp = true
		if kind == "highway" or kind == "arterial" or kind == "surface":
			has_main = true
	return has_ramp and has_main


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
	# Modest radii only — large values read as circular pavement blobs.
	if dirs.size() < 2:
		return 2.2
	var need := 2.2
	for i in range(dirs.size()):
		var a: Vector3 = dirs[i].dir
		var b: Vector3 = dirs[(i + 1) % dirs.size()].dir
		var d := a.dot(b)
		if d < -0.78:
			continue
		if d > 0.2:
			need = maxf(need, 3.2)  # acute merge taper
		elif d > -0.4:
			need = maxf(need, 2.6)
		else:
			need = maxf(need, 2.3)
	return need


func _is_collinear_through(node: Dictionary) -> bool:
	var dirs := _approach_dirs(node)
	if dirs.size() != 2:
		return false
	var a: Vector3 = dirs[0].dir
	var b: Vector3 = dirs[1].dir
	return a.dot(b) < -0.78


func _junction(node: Dictionary) -> Node3D:
	# Continuous asphalt: rounded outline for orthogonal joins.
	# Acute ramp merges use a convex pad + ribbon overlap (arc fans read as trash).
	var root := Node3D.new()
	var pos: Vector3 = node.pos
	var approaches := _junction_approaches(node)
	if approaches.size() < 2:
		return root
	if approaches.size() == 2 and float(approaches[0].dir.dot(approaches[1].dir)) < -0.78:
		return root
	var asphalt_color := Color(0.13, 0.135, 0.14)
	if _node_has_acute_corner(node):
		var pad := _acute_merge_pad_2d(pos, approaches)
		if pad.size() >= 3 and not Geometry2D.triangulate_polygon(pad).is_empty():
			# Same lift/material as road ribbons so the taper does not read as a lighter slab.
			var pad_mesh := _mesh_instance(_filled_polygon_2d(pad, pos.y + 0.001), asphalt_color, 0.88)
			pad_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			root.add_child(pad_mesh)
		return root
	var asphalt_half := 3.7
	var shoulder_half := 4.7
	for approach_variant in approaches:
		var ap: Dictionary = approach_variant
		asphalt_half = maxf(asphalt_half, float(ap.asphalt_half))
		shoulder_half = maxf(shoulder_half, float(ap.shoulder_half))
	# Orthogonal: rounded asphalt pad + four grass-corner curb ribbons.
	# (A closed curb loop across the mouths cut cream across every lane.)
	if _approaches_are_orthogonal(approaches):
		var return_r := 3.0
		var curb_span := shoulder_half - asphalt_half
		var asphalt_r := clampf(return_r - curb_span, 1.6, 2.5)
		var shoulder_r := asphalt_r + curb_span
		var frame: Dictionary = _junction_frame(approaches)
		var asphalt_outline := _rounded_box_ccw(
			Vector2(pos.x, pos.z), frame.e0, frame.e1, asphalt_half, asphalt_r
		)
		var pad := _mesh_instance(_filled_polygon_2d(asphalt_outline, pos.y + 0.008), asphalt_color, 0.88)
		pad.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(pad)
		if _node_wants_axis_fillets(node):
			_add_curb_ring_oriented(
				root, pos, frame.e0, frame.e1,
				asphalt_half, shoulder_half, asphalt_r, shoulder_r
			)
		return root
	# Other: ribbon overlap. No cream fans.
	return root


func _add_corner_fillets_oriented(
	root: Node3D, pos: Vector3, approaches: Array,
	asphalt_half: float, shoulder_half: float, radius: float
) -> void:
	# Corner fillets in the local frame of two near-orthogonal approach axes.
	var c := Vector2(pos.x, pos.z)
	var e0 := Vector2()
	var e1 := Vector2()
	for approach_variant in approaches:
		var d := Vector2(approach_variant.dir.x, approach_variant.dir.z).normalized()
		if e0.length() < 0.1:
			e0 = d
			continue
		if absf(d.dot(e0)) < 0.35:
			e1 = d
			break
	if e1.length() < 0.1:
		e1 = Vector2(-e0.y, e0.x)
	e0 = e0.normalized()
	e1 = (e1 - e0 * e1.dot(e0))
	if e1.length() < 0.1:
		e1 = Vector2(-e0.y, e0.x)
	else:
		e1 = e1.normalized()
	if e0.x * e1.y - e0.y * e1.x < 0.0:
		e1 = -e1
	var curb_w := shoulder_half - asphalt_half
	var r_s := clampf(radius + curb_w, 2.2, shoulder_half * 0.92)
	var mid_r := r_s - curb_w * 0.5
	var inset := shoulder_half - r_s
	var shoulder_color := Color(0.40, 0.38, 0.34)
	var corners: Array = [
		{"fc": c + e0 * inset - e1 * inset, "a0": -PI * 0.5, "a1": 0.0},
		{"fc": c + e0 * inset + e1 * inset, "a0": 0.0, "a1": PI * 0.5},
		{"fc": c - e0 * inset + e1 * inset, "a0": PI * 0.5, "a1": PI},
		{"fc": c - e0 * inset - e1 * inset, "a0": PI, "a1": PI * 1.5},
	]
	var steps := 12
	for corner_variant in corners:
		var corner: Dictionary = corner_variant
		var fc: Vector2 = corner.fc
		var mid := PackedVector3Array()
		for s_i in range(steps + 1):
			var t := float(s_i) / float(steps)
			var ang := lerpf(float(corner.a0), float(corner.a1), t)
			var local := Vector2(cos(ang), sin(ang)) * mid_r
			var p := fc + e0 * local.x + e1 * local.y
			mid.append(Vector3(p.x, pos.y, p.y))
		var rim := _mesh_instance(_ribbon(mid, curb_w, -0.02), shoulder_color, 0.92)
		rim.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		root.add_child(rim)


func _add_curb_ring(
	root: Node3D, pos: Vector3,
	asphalt_half: float, shoulder_half: float,
	asphalt_r: float, shoulder_r: float
) -> void:
	_add_curb_ring_oriented(
		root, pos, Vector2(1, 0), Vector2(0, 1),
		asphalt_half, shoulder_half, asphalt_r, shoulder_r
	)


func _add_curb_ring_oriented(
	root: Node3D, pos: Vector3, e0: Vector2, e1: Vector2,
	asphalt_half: float, shoulder_half: float,
	asphalt_r: float, shoulder_r: float
) -> void:
	# Curb as a constant-width ribbon along the outer shoulder arc — NOT a filled
	# quarter-annulus (radial end faces of the fill read as blunt tabs).
	var c := Vector2(pos.x, pos.z)
	var t := shoulder_half - shoulder_r
	var mid_r := (asphalt_r + shoulder_r) * 0.5
	var curb_w := maxf(shoulder_r - asphalt_r, 0.35)
	var steps := 20
	# Slight tip feather under arm curbs; large extends fanned into wedges.
	var extend := 0.1
	var taper_tips := true
	var corners: Array = [
		{"s0": 1.0, "s1": -1.0, "a0": -PI * 0.5, "a1": 0.0},
		{"s0": 1.0, "s1": 1.0, "a0": 0.0, "a1": PI * 0.5},
		{"s0": -1.0, "s1": 1.0, "a0": PI * 0.5, "a1": PI},
		{"s0": -1.0, "s1": -1.0, "a0": PI, "a1": PI * 1.5},
	]
	var curb_color := Color(0.40, 0.38, 0.34)
	for corner_variant in corners:
		var corner: Dictionary = corner_variant
		var s0 := float(corner.s0)
		var s1 := float(corner.s1)
		var fc := c + e0 * (s0 * t) + e1 * (s1 * t)
		var a0 := float(corner.a0) - extend
		var a1 := float(corner.a1) + extend
		var arc := PackedVector3Array()
		for s_i in range(steps + 1):
			var u := float(s_i) / float(steps)
			var ang := lerpf(a0, a1, u)
			var local := Vector2(cos(ang), sin(ang)) * mid_r
			var p := fc + e0 * local.x + e1 * local.y
			arc.append(Vector3(p.x, pos.y, p.y))
		var rim := _mesh_instance(
			_edge_line_tapered(
				arc, 0.0, curb_w, 0.03, [],
				taper_tips, taper_tips, maxf(curb_w * 1.6, 1.2)
			),
			curb_color, 0.92
		)
		rim.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if rim.material_override != null:
			rim.material_override.cull_mode = BaseMaterial3D.CULL_DISABLED
		root.add_child(rim)


func _add_corner_fillets(root: Node3D, pos: Vector3, asphalt_half: float, shoulder_half: float, radius: float) -> void:
	_add_curb_ring(root, pos, asphalt_half, shoulder_half, minf(radius, asphalt_half * 0.65), radius)


func _approaches_are_orthogonal(approaches: Array) -> bool:
	if approaches.size() < 3:
		return false
	for i in range(approaches.size()):
		var a: Vector3 = approaches[i].dir
		var b: Vector3 = approaches[(i + 1) % approaches.size()].dir
		var d := absf(a.dot(b))
		# Accept near-90° or near-180° (through) pairs; reject acute gores.
		if d > 0.35 and d < 0.78:
			return false
	return true


func _rounded_rect_outline_2d(center: Vector3, approaches: Array, half: float, radius: float) -> PackedVector2Array:
	# Prefer world-axis rounded rect when approaches are axis-aligned (review network).
	# Otherwise build the same shape in the local e0/e1 frame.
	var c := Vector2(center.x, center.z)
	var r := clampf(radius, 1.2, half * 0.85)
	var ext := half
	var e0 := Vector2(1.0, 0.0)
	var e1 := Vector2(0.0, 1.0)
	var axis_aligned := true
	for approach_variant in approaches:
		var approach: Dictionary = approach_variant
		var d := Vector2(approach.dir.x, approach.dir.z).normalized()
		if absf(d.x) > 0.25 and absf(d.y) > 0.25:
			axis_aligned = false
			break
	if not axis_aligned:
		e0 = Vector2()
		e1 = Vector2()
		for approach_variant2 in approaches:
			var d2 := Vector2(approach_variant2.dir.x, approach_variant2.dir.z).normalized()
			if e0.length() < 0.1:
				e0 = d2
				continue
			if absf(d2.dot(e0)) < 0.35:
				e1 = d2
				break
		if e1.length() < 0.1:
			e1 = Vector2(-e0.y, e0.x)
		e0 = e0.normalized()
		e1 = (e1 - e0 * e1.dot(e0))
		if e1.length() < 0.1:
			e1 = Vector2(-e0.y, e0.x)
		else:
			e1 = e1.normalized()
		if e0.x * e1.y - e0.y * e1.x < 0.0:
			e1 = -e1
	return _rounded_box_ccw(c, e0, e1, ext, r)


func _rounded_box_ccw(c: Vector2, e0: Vector2, e1: Vector2, ext: float, r: float) -> PackedVector2Array:
	# Standard CCW rounded box: straight edges + quarter arcs.
	# Corner order: SE → NE → NW → SW in the (e0, e1) frame.
	var outline := PackedVector2Array()
	var steps := 10
	var rr := clampf(r, 0.4, ext * 0.95)
	var corners: Array = [
		{"fc": c + e0 * (ext - rr) - e1 * (ext - rr), "a0": -PI * 0.5, "a1": 0.0},
		{"fc": c + e0 * (ext - rr) + e1 * (ext - rr), "a0": 0.0, "a1": PI * 0.5},
		{"fc": c - e0 * (ext - rr) + e1 * (ext - rr), "a0": PI * 0.5, "a1": PI},
		{"fc": c - e0 * (ext - rr) - e1 * (ext - rr), "a0": PI, "a1": PI * 1.5},
	]
	for i in range(4):
		var corner: Dictionary = corners[i]
		var fc: Vector2 = corner.fc
		var local_a0: float = float(corner.a0)
		var local_a1: float = float(corner.a1)
		for s_i in range(steps + 1):
			var t := float(s_i) / float(steps)
			var ang := lerpf(local_a0, local_a1, t)
			var local := Vector2(cos(ang), sin(ang)) * rr
			outline.append(fc + e0 * local.x + e1 * local.y)
		# Straight edge from this corner's end to the next corner's start.
		var next: Dictionary = corners[(i + 1) % 4]
		var next_fc: Vector2 = next.fc
		var next_a0: float = float(next.a0)
		var end_pt := fc + e0 * cos(local_a1) * rr + e1 * sin(local_a1) * rr
		var next_start := next_fc + e0 * cos(next_a0) * rr + e1 * sin(next_a0) * rr
		var straight_steps := 4
		for s_i in range(1, straight_steps + 1):
			var u := float(s_i) / float(straight_steps)
			outline.append(end_pt.lerp(next_start, u))
	return outline


func _filleted_junction_outline_2d(center: Vector3, approaches: Array, half: float, radius: float) -> PackedVector2Array:
	# Rounded junction: mouth chords with circular fillets at exterior corners.
	# Tangent points sit on each mouth line (inset from the sharp corner by r) — never
	# pulled toward the node center (that collapsed the pad into a bow-tie).
	var outline := PackedVector2Array()
	var c := Vector2(center.x, center.z)
	var n: int = approaches.size()
	var r := clampf(radius, 1.2, half * 0.85)
	for i in range(n):
		var approach: Dictionary = approaches[i]
		var next: Dictionary = approaches[(i + 1) % n]
		var dir := Vector2(approach.dir.x, approach.dir.z).normalized()
		var right := Vector2(approach.right.x, approach.right.z).normalized()
		var next_dir := Vector2(next.dir.x, next.dir.z).normalized()
		var next_right := Vector2(next.right.x, next.right.z).normalized()
		# Use half-width extent from center so axis-aligned crosses become a rounded square.
		var extent := half
		var mouth := c + dir * extent
		var next_mouth := c + next_dir * extent
		var sharp_a := mouth + right * half
		var sharp_b := next_mouth - next_right * half
		var sharp: Vector2 = sharp_a
		var hit_sharp: Variant = _intersect_2d(sharp_a, dir, sharp_b, next_dir)
		if hit_sharp != null:
			sharp = hit_sharp as Vector2
		else:
			sharp = (sharp_a + sharp_b) * 0.5
		# Tangent points: from the sharp corner, walk back along each outer edge by r.
		var tan_a := sharp - dir * r
		# Project onto mouth line so the chord stays on the mouth.
		tan_a = mouth + right * clampf((tan_a - mouth).dot(right), -half + 0.05, half - 0.05)
		var tan_b := sharp - next_dir * r
		tan_b = next_mouth - next_right * clampf((next_mouth - tan_b).dot(next_right), -half + 0.05, half - 0.05)
		# Mouth chord: previous arc ended near this mouth's left; add left→tan_a.
		var left_pt := mouth - right * (half - r)
		outline.append(left_pt)
		if left_pt.distance_to(tan_a) > 0.08:
			outline.append(tan_a)
		# Fillet center = sharp corner offset inward by r along both normals.
		var fc := sharp - right * r + next_right * r
		# Prefer exact intersection of offset edge lines when available.
		var hit_fc: Variant = _intersect_2d(tan_a - right * r, dir, tan_b + next_right * r, next_dir)
		if hit_fc != null:
			fc = hit_fc as Vector2
		var v0 := tan_a - fc
		var v1 := tan_b - fc
		var r0 := v0.length()
		var r1 := v1.length()
		if r0 > 0.1 and r1 > 0.1:
			var a0 := atan2(v0.y, v0.x)
			var a1 := atan2(v1.y, v1.x)
			var delta := a1 - a0
			while delta > PI:
				delta -= TAU
			while delta < -PI:
				delta += TAU
			# Pick the arc that stays outside the junction (away from center).
			var mid := fc + Vector2(cos(a0 + delta * 0.5), sin(a0 + delta * 0.5)) * ((r0 + r1) * 0.5)
			if (mid - c).length() < (sharp - c).length() * 0.92:
				delta = delta - TAU if delta > 0.0 else delta + TAU
			if absf(delta) > PI:
				delta = delta - TAU if delta > 0.0 else delta + TAU
			if absf(delta) >= 0.08 and absf(delta) <= PI + 0.15:
				var steps := 12
				for s in range(1, steps + 1):
					var t := float(s) / float(steps)
					var ang := a0 + delta * t
					outline.append(fc + Vector2(cos(ang), sin(ang)) * lerpf(r0, r1, t))
				continue
		# Convex bezier fallback between tangents.
		var outward := (sharp - c)
		if outward.length() > 0.001:
			outward = outward.normalized()
		else:
			outward = right
		var ctrl := (tan_a + tan_b) * 0.5 + outward * clampf(r * 0.35, 0.6, 2.2)
		for s2 in range(1, 11):
			var u := float(s2) / 10.0
			var omu := 1.0 - u
			outline.append(tan_a * (omu * omu) + ctrl * (2.0 * omu * u) + tan_b * (u * u))
	return outline


func _acute_merge_pad_2d(center: Vector3, approaches: Array) -> PackedVector2Array:
	# Slim gore taper between the most-acute approach pair only (not a fat convex hull
	# of every arm — that read as slabs when ramps ran parallel to the highway).
	var c := Vector2(center.x, center.z)
	var best_i := -1
	var best_j := -1
	var best_dot := -1.0
	for i in range(approaches.size()):
		for j in range(i + 1, approaches.size()):
			var d: float = float(approaches[i].dir.dot(approaches[j].dir))
			if d > best_dot:
				best_dot = d
				best_i = i
				best_j = j
	if best_i < 0 or best_dot < 0.2:
		var pts := PackedVector2Array()
		for approach_variant in approaches:
			var approach: Dictionary = approach_variant
			var dir := Vector2(approach.dir.x, approach.dir.z)
			var right := Vector2(approach.right.x, approach.right.z)
			var half: float = float(approach.asphalt_half)
			var mouth := c + dir * maxf(float(approach.inset) * 0.85, 1.6)
			pts.append(mouth - right * half)
			pts.append(mouth + right * half)
		var hull: PackedVector2Array = Geometry2D.convex_hull(pts)
		return hull if hull.size() >= 3 else pts
	var a: Dictionary = approaches[best_i]
	var b: Dictionary = approaches[best_j]
	var a_dir := Vector2(a.dir.x, a.dir.z).normalized()
	var b_dir := Vector2(b.dir.x, b.dir.z).normalized()
	var a_right := Vector2(a.right.x, a.right.z).normalized()
	var b_right := Vector2(b.right.x, b.right.z).normalized()
	var a_half: float = float(a.asphalt_half)
	var b_half: float = float(b.asphalt_half)
	var a_in := a_right
	if a_right.dot(b_dir) < 0.0:
		a_in = -a_right
	var b_in := b_right
	if b_right.dot(a_dir) < 0.0:
		b_in = -b_right
	# Long CS-style merge taper kept inside both half-widths.
	var taper_len := 42.0
	var steps := 32
	var left := PackedVector2Array()
	var right_side := PackedVector2Array()
	for s_i in range(steps + 1):
		var u := float(s_i) / float(steps)
		# Slow start, long thin tip — reads as a merge lane, not a hard gore wedge.
		var ease := u * u * (3.0 - 2.0 * u)
		ease = 1.0 - pow(1.0 - ease, 1.55)
		var w_scale := lerpf(0.98, 0.02, ease)
		var along := u * taper_len
		left.append(c + a_dir * along + a_in * (a_half * w_scale))
		right_side.append(c + b_dir * along + b_in * (b_half * w_scale))
	var poly := PackedVector2Array()
	poly.append(c + a_dir * 0.5 - a_in * a_half * 0.98)
	poly.append(c + b_dir * 0.5 - b_in * b_half * 0.98)
	for p in left:
		poly.append(p)
	for i in range(right_side.size() - 1, -1, -1):
		poly.append(right_side[i])
	if Geometry2D.triangulate_polygon(poly).is_empty():
		var hull2: PackedVector2Array = Geometry2D.convex_hull(poly)
		return hull2 if hull2.size() >= 3 else poly
	return poly


func _junction_approaches(node: Dictionary) -> Array:
	var approaches: Array = []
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
		var oneway: bool = edge.oneway
		var asphalt_half := 2.3 if oneway else 3.7
		var shoulder_half := 3.0 if oneway else 4.7
		if str(edge.kind) == "highway":
			asphalt_half = 3.7
			shoulder_half = 4.8
		var right := Vector3(-flat.z, 0.0, flat.x)
		approaches.append({
			"edge_id": int(edge.id),
			"dir": flat,
			"right": right,
			"oneway": oneway,
			"asphalt_half": asphalt_half,
			"shoulder_half": shoulder_half,
			"inset": _crossing_half_width(node, int(edge.id)),
			"angle": atan2(flat.z, flat.x),
		})
	approaches.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.angle) < float(b.angle))
	return approaches


func _outline_from_corner_pieces(corners: Array) -> PackedVector2Array:
	var outline := PackedVector2Array()
	for piece_variant in corners:
		var piece: Dictionary = piece_variant
		var left: Vector2 = piece.left
		var right_pt: Vector2 = piece.right
		var arc: PackedVector2Array = piece.arc
		outline.append(left)
		if arc.size() >= 2:
			for j in range(arc.size()):
				outline.append(arc[j])
		else:
			outline.append(right_pt)
	return outline


func _junction_corner_pieces(center: Vector3, approaches: Array) -> Array:
	var pieces: Array = []
	var c := Vector2(center.x, center.z)
	var n := approaches.size()
	var raw: Array = []
	for i in range(n):
		var approach: Dictionary = approaches[i]
		var next: Dictionary = approaches[(i + 1) % n]
		var a_half: float = float(approach.asphalt_half)
		var n_half: float = float(next.asphalt_half)
		var s_half: float = float(approach.shoulder_half)
		var ns_half: float = float(next.shoulder_half)
		var dir := Vector2(approach.dir.x, approach.dir.z)
		var right := Vector2(approach.right.x, approach.right.z)
		var next_dir := Vector2(next.dir.x, next.dir.z)
		var next_right := Vector2(next.right.x, next.right.z)
		var mouth := c + dir * float(approach.inset)
		var next_mouth := c + next_dir * float(next.inset)
		var left := mouth - right * a_half
		var right_pt := mouth + right * a_half
		var next_left := next_mouth - next_right * n_half
		var dot := dir.dot(next_dir)
		var arc := PackedVector2Array()
		var shoulder_arc := PackedVector2Array()
		var curb_return := false
		if dot >= -0.78 and dot <= 0.55:
			# Near-parallel ramp gores (>0.55) skip arcs; those nodes use the convex merge pad.
			var radius := _corner_arc_radius(dot, a_half, n_half)
			arc = _corner_arc_2d(c, right_pt, next_left, dir, right, next_dir, next_right, radius, 20)
			# Curb returns only for near-orthogonal corners. Wider opens made cream fan strips.
			curb_return = dot < 0.12 and dot > -0.55 and arc.size() >= 2
			if curb_return:
				shoulder_arc = _corner_arc_2d(
					c, mouth + right * s_half, next_mouth - next_right * ns_half,
					dir, right, next_dir, next_right, radius + (s_half - a_half), 20
				)
		raw.append({"left": left, "right": right_pt, "arc": arc, "shoulder_arc": shoulder_arc, "curb_return": curb_return})
	for i in range(n):
		var prev: Dictionary = raw[(i - 1 + n) % n]
		var cur: Dictionary = raw[i]
		var left2: Vector2 = cur.left
		var right2: Vector2 = cur.right
		var prev_arc: PackedVector2Array = prev.arc
		var cur_arc: PackedVector2Array = cur.arc
		if prev_arc.size() >= 2:
			left2 = prev_arc[prev_arc.size() - 1]
		if cur_arc.size() >= 2:
			right2 = cur_arc[0]
		pieces.append({
			"left": left2, "right": right2, "arc": cur_arc,
			"shoulder_arc": cur.shoulder_arc, "curb_return": bool(cur.curb_return),
		})
	return pieces


func _corner_arc_radius(dot: float, half: float, next_half: float) -> float:
	var base := minf(half, next_half)
	if dot > 0.25:
		return clampf(base * 1.15, 3.2, 5.2)
	if dot > -0.35:
		return clampf(base * 1.05, 3.2, 4.4)  # ~90° — readable curb return
	return clampf(base * 0.85, 2.8, 3.8)


func _corner_arc_2d(
	center: Vector2, edge_a: Vector2, edge_b: Vector2,
	dir: Vector2, right: Vector2, next_dir: Vector2, next_right: Vector2,
	radius: float, steps: int
) -> PackedVector2Array:
	var arc := PackedVector2Array()
	var rn := right.normalized()
	var nrn := next_right.normalized()
	if edge_a.distance_to(edge_b) < 0.35:
		var r := clampf(radius, 2.4, 3.8)
		var t_a := edge_a - rn * r
		var t_b := edge_b + nrn * r
		var left_a := Vector2(-rn.y, rn.x)
		var fc := t_a + left_a * r
		var a0 := atan2((t_a - fc).y, (t_a - fc).x)
		var a1 := atan2((t_b - fc).y, (t_b - fc).x)
		var delta := a1 - a0
		while delta > PI:
			delta -= TAU
		while delta < -PI:
			delta += TAU
		var mid := fc + Vector2(cos(a0 + delta * 0.5), sin(a0 + delta * 0.5)) * r
		if (mid - center).length() < (edge_a - center).length() - 0.01:
			delta = delta - TAU if delta > 0.0 else delta + TAU
		if absf(delta) >= 0.1 and absf(delta) <= PI * 0.75:
			for step in range(steps + 1):
				var t := float(step) / float(steps)
				var ang := a0 + delta * t
				arc.append(fc + Vector2(cos(ang), sin(ang)) * r)
			return arc
	var offset_a := edge_a + rn * radius
	var offset_b := edge_b - nrn * radius
	var hit: Variant = _intersect_2d(offset_a, dir, offset_b, next_dir)
	if hit != null:
		var fc2: Vector2 = hit as Vector2
		var v0 := edge_a - fc2
		var v1 := edge_b - fc2
		var r0 := v0.length()
		var r1 := v1.length()
		var outward := (edge_a + edge_b) * 0.5 - center
		if r0 > 0.15 and r1 > 0.15 and maxf(r0, r1) < radius * 1.75:
			var a0b := atan2(v0.y, v0.x)
			var a1b := atan2(v1.y, v1.x)
			var deltab := a1b - a0b
			while deltab > PI:
				deltab -= TAU
			while deltab < -PI:
				deltab += TAU
			var mid2 := fc2 + Vector2(cos(a0b + deltab * 0.5), sin(a0b + deltab * 0.5)) * ((r0 + r1) * 0.5)
			if (mid2 - center).dot(outward) < 0.0:
				deltab = deltab - TAU if deltab > 0.0 else deltab + TAU
			if absf(deltab) >= 0.08 and absf(deltab) <= PI * 0.95:
				for step2 in range(steps + 1):
					var t2 := float(step2) / float(steps)
					var ang2 := a0b + deltab * t2
					arc.append(fc2 + Vector2(cos(ang2), sin(ang2)) * lerpf(r0, r1, t2))
				return arc
	var bisector := dir + next_dir
	if bisector.length() < 0.001:
		bisector = rn
	else:
		bisector = bisector.normalized()
	var span := edge_a.distance_to(edge_b)
	# No spiked cubic tips — acute corners never reach here when the junction
	# uses the convex merge pad. Fall through to a mild bezier bulge.
	var bulge := clampf(minf(radius * 0.6, span * 0.45), 1.0, 3.4)
	var ctrl := (edge_a + edge_b) * 0.5 + bisector * bulge
	for step4 in range(steps + 1):
		var u2 := float(step4) / float(steps)
		var omu := 1.0 - u2
		arc.append(edge_a * (omu * omu) + ctrl * (2.0 * omu * u2) + edge_b * (u2 * u2))
	return arc


func _intersect_2d(p1: Vector2, d1: Vector2, p2: Vector2, d2: Vector2) -> Variant:
	var denom := d1.x * d2.y - d1.y * d2.x
	if absf(denom) < 0.00001:
		return null
	var w := p2 - p1
	var t := (w.x * d2.y - w.y * d2.x) / denom
	return p1 + d1 * t


func _merge_pad_shoulder(pad: PackedVector2Array, y: float) -> MeshInstance3D:
	# Trace the outer (grass-side) half of the merge pad as a curb ribbon so the
	# taper has a continuous shoulder instead of a bare asphalt knife-edge.
	if pad.size() < 4:
		return null
	var c := Vector2()
	for p in pad:
		c += p
	c /= float(pad.size())
	# Keep only vertices farther from center than the median — the outer rim.
	var dists: Array = []
	for p2 in pad:
		dists.append(p2.distance_to(c))
	dists.sort()
	var med: float = float(dists[dists.size() / 2])
	var rim := PackedVector3Array()
	for p3 in pad:
		if p3.distance_to(c) >= med * 0.92:
			rim.append(Vector3(p3.x, y, p3.y))
	if rim.size() < 3:
		return null
	# Order rim by angle around center for a coherent polyline.
	var keyed: Array = []
	for r in rim:
		keyed.append({"a": atan2(r.z - c.y, r.x - c.x), "p": r})
	keyed.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a.a) < float(b.a))
	var ordered := PackedVector3Array()
	for k in keyed:
		ordered.append(k.p)
	# Use only the longest contiguous arc (skip closing the full loop — that
	# painted a cream ring). Take the half farthest from the node mouth.
	var half_n := maxi(ordered.size() / 2, 3)
	var best := PackedVector3Array()
	var best_len := 0.0
	for start in range(ordered.size()):
		var cand := PackedVector3Array()
		for j in range(half_n):
			cand.append(ordered[(start + j) % ordered.size()])
		var L := _polyline_length(cand)
		if L > best_len:
			best_len = L
			best = cand
	if best.size() < 3:
		return null
	var mi := _mesh_instance(
		_edge_line_tapered(best, 0.0, 0.85, 0.0, [], true, true, 2.0),
		Color(0.40, 0.38, 0.34), 0.92
	)
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	if mi.material_override != null:
		mi.material_override.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mi


func _filled_polygon_2d(points: PackedVector2Array, y: float) -> ArrayMesh:
	var pts := PackedVector3Array()
	for p in points:
		pts.append(Vector3(p.x, y, p.y))
	return _filled_polygon(pts, y)


func _square_polyline_ends(points: PackedVector3Array, edge: Dictionary, for_curb: bool, extra_inset: float = 0.0) -> PackedVector3Array:
	if points.size() < 2:
		return points
	var out := points.duplicate()
	out = _square_one_end(out, int(edge.a), int(edge.id), true, for_curb, extra_inset)
	out = _square_one_end(out, int(edge.b), int(edge.id), false, for_curb, extra_inset)
	return out


func _square_one_end(points: PackedVector3Array, node_id: int, edge_id: int, at_start: bool, for_curb: bool, extra_inset: float = 0.0) -> PackedVector3Array:
	# Cap the ribbon at the mouth without inserting a reverse support segment.
	# A backtracking support→mouth tip flips `_rights` / `_offset` side and breaks curbs.
	var node: Dictionary = _node_of(node_id)
	if node.is_empty() or node.edges.size() < 2:
		return points
	if _is_collinear_through(node):
		return points
	var inset := _join_inset_for_node(node_id, edge_id, for_curb) + extra_inset
	if inset <= 0.001:
		return points
	var edge: Dictionary = _edge_of(edge_id)
	var pts: PackedVector3Array = edge.points
	if pts.size() < 2:
		return points
	var outward: Vector3
	if int(edge.a) == node_id:
		outward = pts[mini(1, pts.size() - 1)] - pts[0]
	else:
		outward = pts[maxi(pts.size() - 2, 0)] - pts[pts.size() - 1]
	var flat := Vector3(outward.x, 0.0, outward.z)
	if flat.length() < 0.0001:
		return points
	flat = flat.normalized()
	var mouth: Vector3 = node.pos + flat * inset
	mouth.y = points[0].y if at_start else points[points.size() - 1].y
	var out := PackedVector3Array()
	if at_start:
		out.append(mouth)
		for i in range(points.size()):
			var p: Vector3 = points[i]
			if Vector3(p.x - node.pos.x, 0.0, p.z - node.pos.z).dot(flat) <= inset + 0.05:
				continue
			out.append(p)
	else:
		for i in range(points.size()):
			var p2: Vector3 = points[i]
			if Vector3(p2.x - node.pos.x, 0.0, p2.z - node.pos.z).dot(flat) <= inset + 0.05:
				continue
			out.append(p2)
		out.append(mouth)
	return out if out.size() >= 2 else points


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
	# Same albedo as road asphalt — a lighter deck read as the pale strip along
	# White-Queen highway merges where the deck edge peeked past the ramp.
	return _mesh_instance(_ribbon(points, 7.6, -0.55), Color(0.13, 0.135, 0.14), 0.88)


func _rails(points: PackedVector3Array) -> Node3D:
	var root := Node3D.new()
	# Darker rails so they do not read as cream/white shoulder hairlines in review shots.
	var rail_c := Color(0.42, 0.43, 0.44)
	root.add_child(_mesh_instance(_ribbon(_offset(points, 4.3), 0.12, 0.55), rail_c, 0.55))
	root.add_child(_mesh_instance(_ribbon(_offset(points, -4.3), 0.12, 0.55), rail_c, 0.55))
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


func _trim_polyline(points: PackedVector3Array, start_inset: float, end_inset: float) -> PackedVector3Array:
	# Positive inset shortens toward the middle; negative inset extends past the tip
	# along the end tangent so collinear joins can overlap and hide residual seams.
	if points.size() < 2:
		return points
	var total := _polyline_length(points)
	var out := points
	if start_inset > 0.001:
		var keep_start := clampf(start_inset, 0.0, total * 0.45)
		out = _cut_polyline_start(out, keep_start)
	elif start_inset < -0.001:
		out = _extend_polyline_start(out, -start_inset)
	if end_inset > 0.001:
		var keep_end := clampf(end_inset, 0.0, _polyline_length(out) * 0.45)
		out = _cut_polyline_end(out, keep_end)
	elif end_inset < -0.001:
		out = _extend_polyline_end(out, -end_inset)
	if out.size() < 2:
		return points
	return out


func _extend_polyline_start(points: PackedVector3Array, extra: float) -> PackedVector3Array:
	if points.size() < 2 or extra <= 0.001:
		return points
	var d := points[0] - points[1]
	var flat := Vector3(d.x, 0.0, d.z)
	if flat.length() < 0.0001:
		return points
	flat = flat.normalized()
	var out := PackedVector3Array()
	var steps := maxi(1, int(ceil(extra / 1.0)))
	for i in range(steps, 0, -1):
		var p: Vector3 = points[0] + flat * (extra * float(i) / float(steps))
		p.y = points[0].y
		out.append(p)
	for p2 in points:
		out.append(p2)
	return out


func _extend_polyline_end(points: PackedVector3Array, extra: float) -> PackedVector3Array:
	if points.size() < 2 or extra <= 0.001:
		return points
	var d := points[points.size() - 1] - points[points.size() - 2]
	var flat := Vector3(d.x, 0.0, d.z)
	if flat.length() < 0.0001:
		return points
	flat = flat.normalized()
	var out := points.duplicate()
	var steps := maxi(1, int(ceil(extra / 1.0)))
	for i in range(1, steps + 1):
		var p: Vector3 = points[points.size() - 1] + flat * (extra * float(i) / float(steps))
		p.y = points[points.size() - 1].y
		out.append(p)
	return out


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


func _acute_gore_skip_polys(edge: Dictionary) -> Array:
	# Gore pads at acute ends — curb segments whose midpoint lands here are skipped
	# so the outer shoulder can stay continuous without cream across the deck.
	# Grow slightly so curb stubs do not poke onto the merge asphalt.
	var polys: Array = []
	for at_start in [true, false]:
		var node: Dictionary = _node_of(int(edge.a) if at_start else int(edge.b))
		if node.is_empty() or not _node_has_acute_corner(node):
			continue
		var approaches := _junction_approaches(node)
		var pad := _acute_merge_pad_2d(node.pos, approaches)
		if pad.size() < 3:
			continue
		var grown: Array = Geometry2D.offset_polygon(pad, 2.4, Geometry2D.JOIN_ROUND)
		if grown.size() == 1 and grown[0].size() >= 3:
			polys.append(grown[0])
		else:
			polys.append(pad)
	return polys


func _point_in_poly2(pt: Vector2, poly: PackedVector2Array) -> bool:
	return Geometry2D.is_point_in_polygon(pt, poly)


func _stable_rights(points: PackedVector3Array) -> Array:
	# Continuity-preserving rights: never flip handedness mid-polyline (that notches curbs).
	var rights: Array = _rights(points)
	if rights.is_empty():
		return rights
	for i in range(1, rights.size()):
		var prev: Vector3 = rights[i - 1]
		var cur: Vector3 = rights[i]
		if cur.dot(prev) < 0.0:
			cur = -cur
		if cur.dot(prev) < 0.55:
			cur = (prev * 0.65 + cur * 0.35)
			if cur.length() > 0.001:
				cur = cur.normalized()
			else:
				cur = prev
		rights[i] = cur
	return rights


func _shoulder_strip(
	points: PackedVector3Array,
	offset: float,
	width: float,
	lift: float,
	skip_polys: Array,
	taper_start: bool,
	taper_end: bool,
	taper_len: float
) -> ArrayMesh:
	# Curb as a constant-offset strip from the road centerline. Avoids building an
	# offset polyline (inner curves collapse and lose the whole shoulder).
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if points.size() < 2:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	var rights: Array = _stable_rights(points)
	var half0 := width * 0.5
	var total := _polyline_length(points)
	var tlen := minf(taper_len, total * 0.35) if taper_len > 0.01 else 0.0
	var cum := 0.0
	var sign := 1.0 if offset >= 0.0 else -1.0
	var mag := absf(offset)
	for i in range(points.size() - 1):
		var ra: Vector3 = rights[i]
		var rb: Vector3 = rights[i + 1]
		# Never drop segments on through-curves — skipped inner segs read as a
		# shoulder that stops short of the join on White-Queen.
		var ra_use: Vector3 = ra
		var rb_use: Vector3 = rb
		if ra_use.dot(rb_use) < 0.0:
			rb_use = -rb_use
		if ra_use.dot(rb_use) < 0.15:
			rb_use = (ra_use * 0.7 + rb_use * 0.3)
			if rb_use.length() > 0.001:
				rb_use = rb_use.normalized()
			else:
				rb_use = ra_use
		var seg := points[i].distance_to(points[i + 1])
		var dist_a := cum
		var dist_b := cum + seg
		cum = dist_b
		var scale_a := 1.0
		var scale_b := 1.0
		if tlen > 0.01 and taper_start:
			scale_a = clampf(dist_a / tlen, 0.0, 1.0)
			scale_b = clampf(dist_b / tlen, 0.0, 1.0)
		if tlen > 0.01 and taper_end:
			scale_a = minf(scale_a, clampf((total - dist_a) / tlen, 0.0, 1.0))
			scale_b = minf(scale_b, clampf((total - dist_b) / tlen, 0.0, 1.0))
		if scale_a < 0.04 and scale_b < 0.04:
			continue
		var ha := half0 * scale_a
		var hb := half0 * scale_b
		var a_in: Vector3 = points[i] + ra_use * (mag - ha) * sign
		var a_out: Vector3 = points[i] + ra_use * (mag + ha) * sign
		var b_in: Vector3 = points[i + 1] + rb_use * (mag - hb) * sign
		var b_out: Vector3 = points[i + 1] + rb_use * (mag + hb) * sign
		a_in.y = points[i].y
		a_out.y = points[i].y
		b_in.y = points[i + 1].y
		b_out.y = points[i + 1].y
		if skip_polys.size() > 0:
			var mid := (a_in + b_out) * 0.5
			var mid2 := Vector2(mid.x, mid.z)
			var hit := false
			for poly_variant in skip_polys:
				var poly: PackedVector2Array = poly_variant
				if _point_in_poly2(mid2, poly):
					hit = true
					break
			if hit:
				continue
		var lift_v := Vector3(0, lift, 0)
		# Keep +Y facing winding for BOTH shoulders. Negative offset reverses
		# in/out along `right` and would otherwise backface-cull the whole curb.
		if sign >= 0.0:
			st.add_vertex(a_in + lift_v)
			st.add_vertex(b_in + lift_v)
			st.add_vertex(b_out + lift_v)
			st.add_vertex(a_in + lift_v)
			st.add_vertex(b_out + lift_v)
			st.add_vertex(a_out + lift_v)
		else:
			st.add_vertex(a_out + lift_v)
			st.add_vertex(b_out + lift_v)
			st.add_vertex(b_in + lift_v)
			st.add_vertex(a_out + lift_v)
			st.add_vertex(b_in + lift_v)
			st.add_vertex(a_in + lift_v)
	st.generate_normals()
	return st.commit()


func _edge_line(
	points: PackedVector3Array, offset: float, width: float, lift: float, skip_polys: Array = []
) -> ArrayMesh:
	return _edge_line_tapered(points, offset, width, lift, skip_polys, false, false, 0.0)


func _edge_line_tapered(
	points: PackedVector3Array,
	offset: float,
	width: float,
	lift: float,
	skip_polys: Array,
	taper_start: bool,
	taper_end: bool,
	taper_len: float
) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if points.size() < 2:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	var rights: Array = _stable_rights(points)
	var half0 := width * 0.5
	var total := _polyline_length(points)
	var tlen := minf(taper_len, total * 0.35) if taper_len > 0.01 else 0.0
	var cum := 0.0
	for i in range(points.size() - 1):
		var right_a: Vector3 = rights[i]
		var right_b: Vector3 = rights[i + 1]
		# Skip only true collapses — stable rights already prevent most flips.
		if right_a.dot(right_b) < 0.05:
			continue
		var a: Vector3 = points[i] + right_a * offset
		var b: Vector3 = points[i + 1] + right_b * offset
		a.y = points[i].y
		b.y = points[i + 1].y
		var mid := (a + b) * 0.5
		var center := (points[i] + points[i + 1]) * 0.5
		if absf(offset) > 0.01:
			if Vector3(mid.x - center.x, 0.0, mid.z - center.z).length() < absf(offset) * 0.35:
				continue
		# Skip curb painted across acute gore asphalt (and a margin around it).
		if skip_polys.size() > 0:
			var mid2 := Vector2(mid.x, mid.z)
			var a2 := Vector2(a.x, a.z)
			var b2 := Vector2(b.x, b.z)
			var hit := false
			for poly_variant in skip_polys:
				var poly: PackedVector2Array = poly_variant
				if _point_in_poly2(mid2, poly) or _point_in_poly2(a2, poly) or _point_in_poly2(b2, poly):
					hit = true
					break
			if hit:
				continue
		var seg := points[i].distance_to(points[i + 1])
		var dist_a := cum
		var dist_b := cum + seg
		cum = dist_b
		var scale_a := 1.0
		var scale_b := 1.0
		if tlen > 0.01 and taper_start:
			scale_a = clampf(dist_a / tlen, 0.0, 1.0)
			scale_b = clampf(dist_b / tlen, 0.0, 1.0)
		if tlen > 0.01 and taper_end:
			scale_a = minf(scale_a, clampf((total - dist_a) / tlen, 0.0, 1.0))
			scale_b = minf(scale_b, clampf((total - dist_b) / tlen, 0.0, 1.0))
		# Drop vanishing tip segments — a zero-width stub still reads as a tab.
		if scale_a < 0.04 and scale_b < 0.04:
			continue
		var ha := half0 * scale_a
		var hb := half0 * scale_b
		var lift_v := Vector3(0, lift, 0)
		st.add_vertex(a - right_a * ha + lift_v)
		st.add_vertex(b - right_b * hb + lift_v)
		st.add_vertex(b + right_b * hb + lift_v)
		st.add_vertex(a - right_a * ha + lift_v)
		st.add_vertex(b + right_b * hb + lift_v)
		st.add_vertex(a + right_a * ha + lift_v)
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


func _ribbon_simple(points: PackedVector3Array, width: float, lift: float) -> ArrayMesh:
	# Constant-width strip using stable tangent rights so asphalt edges match curb
	# offsets (mismatched rights read as curb steps on through-joins).
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half := width * 0.5
	var rights: Array = _stable_rights(points)
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		if a.distance_to(b) < 0.0001:
			continue
		var ra: Vector3 = rights[i] * half
		var rb: Vector3 = rights[i + 1] * half
		var lift_v := Vector3(0, lift, 0)
		st.add_vertex(a - ra + lift_v)
		st.add_vertex(b - rb + lift_v)
		st.add_vertex(b + rb + lift_v)
		st.add_vertex(a - ra + lift_v)
		st.add_vertex(b + rb + lift_v)
		st.add_vertex(a + ra + lift_v)
	st.generate_normals()
	return st.commit()


func _ribbon_tapered(
	points: PackedVector3Array, width: float, lift: float, taper_start: bool, taper_end: bool
) -> ArrayMesh:
	# One-sided CS merge taper: outer edge stays near full half-width; gore-side
	# edge collapses so the silhouette reads as a merge lane (not a pinched tip).
	return _ribbon_tapered_sided(points, width, lift, taper_start, taper_end, 0.0)


func _ribbon_tapered_sided(
	points: PackedVector3Array,
	width: float,
	lift: float,
	taper_start: bool,
	taper_end: bool,
	gore_sign: float
) -> ArrayMesh:
	# gore_sign: +1 taper the +right edge, -1 taper the -right edge, 0 = auto
	# (pick the side that moves toward the peer approach at each tapered end).
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if points.size() < 2:
		st.add_vertex(Vector3.ZERO)
		st.add_vertex(Vector3.RIGHT * 0.01)
		st.add_vertex(Vector3.FORWARD * 0.01)
		st.generate_normals()
		return st.commit()
	var total := _polyline_length(points)
	var taper_len := minf(44.0, total * 0.78)
	var rights: Array = _stable_rights(points)
	var half0 := width * 0.5
	var cum := 0.0
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var seg := a.distance_to(b)
		if seg < 0.0001:
			continue
		var dist_a := cum
		var dist_b := cum + seg
		cum = dist_b
		var thin_a := 1.0
		var thin_b := 1.0
		if taper_start and taper_len > 0.1:
			var ua := clampf(dist_a / taper_len, 0.0, 1.0)
			var ub := clampf(dist_b / taper_len, 0.0, 1.0)
			thin_a = minf(thin_a, maxf(0.04, pow(ua, 1.35) * ua * (3.0 - 2.0 * ua)))
			thin_b = minf(thin_b, maxf(0.04, pow(ub, 1.35) * ub * (3.0 - 2.0 * ub)))
		if taper_end and taper_len > 0.1:
			var ua2 := clampf((total - dist_a) / taper_len, 0.0, 1.0)
			var ub2 := clampf((total - dist_b) / taper_len, 0.0, 1.0)
			thin_a = minf(thin_a, maxf(0.04, pow(ua2, 1.35) * ua2 * (3.0 - 2.0 * ua2)))
			thin_b = minf(thin_b, maxf(0.04, pow(ub2, 1.35) * ub2 * (3.0 - 2.0 * ub2)))
		# One-sided: keep outer half near full; collapse gore half.
		var g := gore_sign
		if absf(g) < 0.1:
			g = 1.0  # default +right as gore; pad covers the true gore wedge
		var left_scale_a := thin_a if g < 0.0 else lerpf(thin_a, 1.0, 0.82)
		var right_scale_a := thin_a if g > 0.0 else lerpf(thin_a, 1.0, 0.82)
		var left_scale_b := thin_b if g < 0.0 else lerpf(thin_b, 1.0, 0.82)
		var right_scale_b := thin_b if g > 0.0 else lerpf(thin_b, 1.0, 0.82)
		var ra_l: Vector3 = rights[i] * half0 * left_scale_a
		var ra_r: Vector3 = rights[i] * half0 * right_scale_a
		var rb_l: Vector3 = rights[i + 1] * half0 * left_scale_b
		var rb_r: Vector3 = rights[i + 1] * half0 * right_scale_b
		var lift_v := Vector3(0, lift, 0)
		st.add_vertex(a - ra_l + lift_v)
		st.add_vertex(b - rb_l + lift_v)
		st.add_vertex(b + rb_r + lift_v)
		st.add_vertex(a - ra_l + lift_v)
		st.add_vertex(b + rb_r + lift_v)
		st.add_vertex(a + ra_r + lift_v)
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
					if absf(denom) > 0.25:
						# Keep miters short — long spikes read as triangular leftovers at merges.
						scale = clampf(1.0 / denom, 0.7, 1.45)
					right = miter * scale
		if i == 0 or i == points.size() - 1:
			right = _tangent_right(points, i)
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
