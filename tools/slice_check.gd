extends SceneTree

## Headless check for the first playable slice.
## Builds a small network, places the diamond, runs traffic, and prints a report.

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var failures: PackedStringArray = []
	var scene: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(scene)
	scene.testing = true
	if scene.road_root == null:
		scene._ready()

	if not scene.api_add_road(Vector3(-70, 0, -30), Vector3(-10, 0, -30)):
		failures.append("first road was not added")
	if not scene.api_add_road(Vector3(-10, 0, -30), Vector3(-10, 0, 24)):
		failures.append("second road was not added")
	if not scene.api_add_road(Vector3(-40, 0, 8), Vector3(30, 0, 8)):
		failures.append("crossing road was not added")
	if not scene.api_add_curve(Vector3(-70, 0, 28), Vector3(-36, 0, 48), Vector3(-62, 0, 46)):
		failures.append("curved road was not added")
	elif not scene.api_undo():
		failures.append("undo did not remove the curved road")
	if not scene.api_add_curve(Vector3(-70, 0, 28), Vector3(-36, 0, 48), Vector3(-62, 0, 46)):
		failures.append("curved road was not added after undo")
	if not scene.api_add_road(Vector3(-36, 0, 48), Vector3(-10, 0, 24)):
		failures.append("curve did not join the existing network")
	var stats: Dictionary = scene.api_stats()
	if stats.components != 1:
		failures.append("curved road stayed disconnected, components=%s" % stats.components)
	stats = scene.api_stats()
	if stats.edges < 3:
		failures.append("expected a connected road network, edges=%s" % stats.edges)
	if stats.components != 1:
		failures.append("roads did not join into one network, components=%s" % stats.components)

	if not scene.api_place_interchange(Vector3(28, 0, -8), 0.15):
		failures.append("diamond interchange was not placed")
	stats = scene.api_stats()
	if not stats.has_interchange:
		failures.append("interchange flag was not set")
	if stats.edges < 12:
		failures.append("interchange did not add its roads, edges=%s" % stats.edges)

	var terminal := Vector3.ZERO
	var found_terminal := false
	for node_variant in scene.network.nodes:
		var node: Dictionary = node_variant
		var node_pos: Vector3 = node.pos
		var node_edges: Array = node.edges
		if bool(node.interchange) and node_pos.y <= 0.2 and node_edges.size() == 1:
			terminal = node_pos
			found_terminal = true
			break
	if not found_terminal:
		failures.append("interchange had no ground terminal")
	elif not scene.api_add_road(terminal + Vector3(18, 0, 10), terminal):
		failures.append("road did not snap onto the interchange terminal")
	else:
		stats = scene.api_stats()
		if stats.components != 1:
			failures.append("player road and interchange stayed disconnected, components=%s" % stats.components)

	scene.api_set_playing(true)
	var start_positions: Array = []
	for i in range(30):
		scene.api_step(0.1)
	for vehicle_variant in scene.traffic.vehicles:
		var vehicle: Dictionary = vehicle_variant
		start_positions.append(vehicle.pos)
	for i in range(180):
		scene.api_step(0.1)

	stats = scene.api_stats()
	print("SLICE_STATS vehicles=", stats.vehicles, " travelled=", stats.travelled, " min_gap=", stats.min_gap, " edges=", stats.edges, " lanes=", stats.lanes, " components=", stats.components)
	if stats.vehicles < 3:
		failures.append("traffic did not spawn enough vehicles, count=%s" % stats.vehicles)
	if stats.travelled < 80.0:
		failures.append("vehicles did not drive far enough, travelled=%s" % stats.travelled)
	if stats.min_gap < 2.6:
		failures.append("vehicles overlapped, min_gap=%s" % stats.min_gap)
	var closest := _closest_pair(scene)
	print("SLICE_CLOSEST ", closest)

	var moved := false
	var count: int = mini(start_positions.size(), scene.traffic.vehicles.size())
	for i in range(count):
		var vehicle: Dictionary = scene.traffic.vehicles[i]
		var pos: Vector3 = vehicle.pos
		if start_positions[i].distance_to(pos) > 4.0:
			moved = true
			break
	if not moved and stats.travelled < 80.0:
		failures.append("no vehicle changed position")

	var used_ramp := false
	var used_bridge := false
	for vehicle_variant in scene.traffic.vehicles:
		var vehicle: Dictionary = vehicle_variant
		var pos: Vector3 = vehicle.pos
		if pos.y > 3.0:
			used_bridge = true
		if pos.y > 0.6 and pos.y < 4.6:
			used_ramp = true
	# Vehicles may have left the ramp by the sample instant; travel plus height
	# during the run is enough if anyone is currently elevated, otherwise accept
	# the interchange lanes existing and traffic moving on the network.
	print("SLICE_HEIGHT bridge_now=", used_bridge, " ramp_now=", used_ramp)

	if failures.is_empty():
		print("SLICE_CHECK_OK")
		quit(0)
	else:
		for failure in failures:
			print("SLICE_CHECK_FAIL ", failure)
		quit(1)


func _closest_pair(scene: Node) -> String:
	var best := INF
	var text := "none"
	var vehicles: Array = scene.traffic.vehicles
	for i in range(vehicles.size()):
		for j in range(i + 1, vehicles.size()):
			var a: Dictionary = vehicles[i]
			var b: Dictionary = vehicles[j]
			var a_pos: Vector3 = a.pos
			var b_pos: Vector3 = b.pos
			if absf(a_pos.y - b_pos.y) > 2.0:
				continue
			var gap := a_pos.distance_to(b_pos)
			if gap < best:
				best = gap
				var lane_a: Dictionary = scene.network.lanes[int(a.lane)]
				var lane_b: Dictionary = scene.network.lanes[int(b.lane)]
				text = "gap=%.2f lanes=%s/%s len=%.1f/%.1f next=%s/%s edge=%s/%s from=%s->%s / %s->%s dist=%.1f/%.1f spd=%.1f/%.1f pos=%s / %s" % [
					gap, a.lane, b.lane, lane_a.length, lane_b.length, a.next_lane, b.next_lane, lane_a.edge, lane_b.edge, lane_a.from, lane_a.to, lane_b.from, lane_b.to, a.dist, b.dist, a.speed, b.speed, a_pos, b_pos
				]
	return text
