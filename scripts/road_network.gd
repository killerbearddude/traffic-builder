class_name RoadNetwork
extends RefCounted

## Road graph for the playable builder.
## Player roads are two-way ground curves. The diamond adds an elevated highway,
## a ground arterial, and four one-way ramps.

const SNAP := 5.0
const MIN_LEN := 6.0
const LANE_OFFSET := 1.85
const HEIGHT_CONNECT := 1.6
const GROUND_Y := 0.14
const DECK_Y := 6.0
const SAMPLE := 2.0

var nodes: Array = []
var edges: Array = []
var lanes: Array = []
var version: int = 0
var has_interchange: bool = false

var _next_node_id: int = 1
var _next_edge_id: int = 1


func clear() -> void:
	nodes.clear()
	edges.clear()
	lanes.clear()
	has_interchange = false
	_next_node_id = 1
	_next_edge_id = 1
	version += 1


func snapshot() -> Dictionary:
	return {
		"nodes": _copy_nodes(),
		"edges": _copy_edges(),
		"has_interchange": has_interchange,
		"next_node_id": _next_node_id,
		"next_edge_id": _next_edge_id,
	}


func restore(snap: Dictionary) -> void:
	nodes = _copy_nodes_from(snap.nodes)
	edges = _copy_edges_from(snap.edges)
	has_interchange = bool(snap.has_interchange)
	_next_node_id = int(snap.next_node_id)
	_next_edge_id = int(snap.next_edge_id)
	_rebuild_lanes()
	version += 1


func add_player_road(a: Vector3, b: Vector3) -> bool:
	return add_player_curve(make_curve(a, b, a.lerp(b, 0.5), Vector3.ZERO))


func add_player_curve(points: PackedVector3Array) -> bool:
	if points.size() < 2:
		return false
	var curve := _resample(_flatten(points), SAMPLE)
	if _polyline_length(curve) < MIN_LEN:
		return false

	var start_id := _snap_or_create(curve[0])
	var end_id := _snap_or_create(curve[curve.size() - 1])
	if start_id == end_id:
		return false
	curve[0] = _node(start_id).pos
	curve[curve.size() - 1] = _node(end_id).pos
	curve = _resample(curve, SAMPLE)

	var splits: Array = [
		{"dist": 0.0, "id": start_id},
		{"dist": _polyline_length(curve), "id": end_id},
	]
	_collect_node_splits(curve, start_id, end_id, splits)
	_collect_crossings(curve, splits)
	splits.sort_custom(func(x, y): return float(x.dist) < float(y.dist))

	var added := false
	for i in range(splits.size() - 1):
		var id_a: int = splits[i].id
		var id_b: int = splits[i + 1].id
		if id_a == id_b:
			continue
		var d0: float = splits[i].dist
		var d1: float = splits[i + 1].dist
		if d1 - d0 < MIN_LEN * 0.4:
			continue
		if _edge_between(id_a, id_b) != -1:
			continue
		var piece := _slice_polyline(curve, d0, d1)
		if piece.size() < 2:
			continue
		piece[0] = _node(id_a).pos
		piece[piece.size() - 1] = _node(id_b).pos
		_add_edge(id_a, id_b, piece, "surface", false, false)
		added = true

	if added:
		_rebuild_lanes()
		version += 1
	return added


func make_curve(start: Vector3, end: Vector3, bend: Vector3, start_dir: Vector3) -> PackedVector3Array:
	start = Vector3(start.x, GROUND_Y, start.z)
	end = Vector3(end.x, GROUND_Y, end.z)
	bend = Vector3(bend.x, GROUND_Y, bend.z)
	var control := bend * 2.0 - (start + end) * 0.5
	if start_dir.length() > 0.1:
		var dir := Vector3(start_dir.x, 0.0, start_dir.z).normalized()
		var ahead := start + dir * maxf(_flat_distance(start, end) * 0.35, 8.0)
		control = control.lerp(ahead, 0.35)
	var length := _flat_distance(start, end) + _flat_distance(start, bend) * 0.35
	var steps := clampi(int(length / (SAMPLE * 0.45)) + 2, 16, 80)
	var points := PackedVector3Array()
	for i in range(steps + 1):
		var t := float(i) / float(steps)
		points.append(_bezier(start, control, end, t))
	return points


func preview_snap(point: Vector3) -> Vector3:
	point = Vector3(point.x, GROUND_Y, point.z)
	var best := point
	var best_d := SNAP
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var pos: Vector3 = node.pos
		if absf(pos.y - GROUND_Y) > HEIGHT_CONNECT:
			continue
		var d := _flat_distance(pos, point)
		if d < best_d:
			best_d = d
			best = pos
	if best_d < SNAP:
		return best
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if not _edge_connects_at_height(edge, GROUND_Y):
			continue
		var projected: Dictionary = _project_on_polyline(point, edge.points)
		if float(projected.distance) < best_d:
			best_d = float(projected.distance)
			best = projected.point
	if best_d < SNAP:
		best.y = GROUND_Y
		return best
	return Vector3(snappedf(point.x, 1.0), GROUND_Y, snappedf(point.z, 1.0))


func start_direction(point: Vector3) -> Vector3:
	var snapped := preview_snap(point)
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var pos: Vector3 = node.pos
		if _flat_distance(pos, snapped) > 0.6:
			continue
		var edge_ids: Array = node.edges
		if edge_ids.is_empty():
			return Vector3.ZERO
		var edge: Dictionary = _edge(int(edge_ids[0]))
		var pts: PackedVector3Array = edge.points
		if int(edge.a) == int(node.id):
			return (pts[1] - pts[0]).normalized()
		return (pts[pts.size() - 2] - pts[pts.size() - 1]).normalized()
	return Vector3.ZERO


func place_diamond(center: Vector3, yaw: float) -> bool:
	if has_interchange:
		_remove_interchange()

	center = Vector3(center.x, GROUND_Y, center.z)
	var ids := {}
	ids.west_end = _add_node(_xform(Vector3(-56, GROUND_Y, 0), center, yaw), true)
	ids.west_top = _add_node(_xform(Vector3(-36, DECK_Y, 0), center, yaw), true)
	ids.west_ramp = _add_node(_xform(Vector3(-22, DECK_Y, 0), center, yaw), true)
	ids.bridge = _add_node(_xform(Vector3(0, DECK_Y, 0), center, yaw), true)
	ids.east_ramp = _add_node(_xform(Vector3(22, DECK_Y, 0), center, yaw), true)
	ids.east_top = _add_node(_xform(Vector3(36, DECK_Y, 0), center, yaw), true)
	ids.east_end = _add_node(_xform(Vector3(56, GROUND_Y, 0), center, yaw), true)
	ids.art_north = _add_node(_xform(Vector3(0, GROUND_Y, -50), center, yaw), true)
	ids.north_junc = _add_node(_xform(Vector3(0, GROUND_Y, -20), center, yaw), true)
	ids.south_junc = _add_node(_xform(Vector3(0, GROUND_Y, 20), center, yaw), true)
	ids.art_south = _add_node(_xform(Vector3(0, GROUND_Y, 50), center, yaw), true)

	_add_sampled(ids.west_end, ids.west_top, "highway")
	_add_sampled(ids.west_top, ids.west_ramp, "highway")
	_add_sampled(ids.west_ramp, ids.bridge, "highway")
	_add_sampled(ids.bridge, ids.east_ramp, "highway")
	_add_sampled(ids.east_ramp, ids.east_top, "highway")
	_add_sampled(ids.east_top, ids.east_end, "highway")
	_add_sampled(ids.art_north, ids.north_junc, "arterial")
	_add_sampled(ids.north_junc, ids.south_junc, "arterial")
	_add_sampled(ids.south_junc, ids.art_south, "arterial")

	# Long highway taper (stay parallel to the deck), then arrive nearly perpendicular
	# to the arterial so ~90° curb returns can form.
	_add_ramp(ids.west_ramp, ids.south_junc, center, yaw, [
		Vector3(-16.0, DECK_Y, 0.45), Vector3(-11.5, 0.25, 18.8),
	])
	_add_ramp(ids.south_junc, ids.east_ramp, center, yaw, [
		Vector3(11.5, 0.25, 18.8), Vector3(16.0, DECK_Y, 0.45),
	])
	_add_ramp(ids.east_ramp, ids.north_junc, center, yaw, [
		Vector3(16.0, DECK_Y, -0.45), Vector3(11.5, 0.25, -18.8),
	])
	_add_ramp(ids.north_junc, ids.west_ramp, center, yaw, [
		Vector3(-11.5, 0.25, -18.8), Vector3(-16.0, DECK_Y, -0.45),
	])

	has_interchange = true
	_connect_nearby_player_roads()
	_rebuild_lanes()
	version += 1
	return true


func lane_pose(lane_id: int, dist: float) -> Dictionary:
	var lane: Dictionary = lanes[lane_id]
	return _sample(lane.points, lane.cum, dist)


func lane_curvature(lane_id: int, dist: float) -> float:
	var lane: Dictionary = lanes[lane_id]
	var length: float = lane.length
	var a: Dictionary = _sample(lane.points, lane.cum, clampf(dist, 0.0, length))
	var b: Dictionary = _sample(lane.points, lane.cum, clampf(dist + 4.0, 0.0, length))
	var ta: Vector3 = a.tangent
	var tb: Vector3 = b.tangent
	return ta.angle_to(tb)


func node_count() -> int:
	return nodes.size()


func edge_count() -> int:
	return edges.size()


func has_edge(edge_id: int) -> bool:
	return not _edge(edge_id).is_empty()


func pick_edge(point: Vector3, max_dist: float = 4.5) -> int:
	var best_id := -1
	var best_d := max_dist
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		var projected: Dictionary = _project_on_polyline(point, edge.points)
		var d: float = float(projected.distance)
		# Prefer the flatter distance so elevated roads are still clickable from the ground ray.
		var hit: Vector3 = projected.point
		var flat := Vector2(point.x - hit.x, point.z - hit.z).length()
		d = minf(d, flat)
		if d < best_d:
			best_d = d
			best_id = int(edge.id)
	return best_id


func delete_road(edge_id: int) -> bool:
	var edge: Dictionary = _edge(edge_id)
	if edge.is_empty():
		return false
	if bool(edge.interchange):
		_remove_interchange()
		_prune_orphan_nodes()
		_rebuild_lanes()
		version += 1
		return true
	_delete_edge(edge_id)
	_prune_orphan_nodes()
	_rebuild_lanes()
	version += 1
	return true


func to_save_dict() -> Dictionary:
	var node_rows: Array = []
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var pos: Vector3 = node.pos
		var edge_ids: Array = node.edges
		node_rows.append({
			"id": int(node.id),
			"pos": [pos.x, pos.y, pos.z],
			"edges": edge_ids.duplicate(),
			"interchange": bool(node.interchange),
		})
	var edge_rows: Array = []
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		var pts: Array = []
		var points: PackedVector3Array = edge.points
		for point in points:
			pts.append([point.x, point.y, point.z])
		edge_rows.append({
			"id": int(edge.id),
			"a": int(edge.a),
			"b": int(edge.b),
			"points": pts,
			"kind": str(edge.kind),
			"oneway": bool(edge.oneway),
			"interchange": bool(edge.interchange),
		})
	return {
		"format": 1,
		"has_interchange": has_interchange,
		"next_node_id": _next_node_id,
		"next_edge_id": _next_edge_id,
		"nodes": node_rows,
		"edges": edge_rows,
	}


func from_save_dict(data: Dictionary) -> bool:
	if data.is_empty() or not data.has("nodes") or not data.has("edges"):
		return false
	var loaded_nodes: Array = []
	for node_variant in data.nodes:
		var row: Dictionary = node_variant
		var pos_arr: Array = row.pos
		var edge_ids: Array = []
		for edge_id_variant in row.edges:
			edge_ids.append(int(edge_id_variant))
		loaded_nodes.append({
			"id": int(row.id),
			"pos": Vector3(float(pos_arr[0]), float(pos_arr[1]), float(pos_arr[2])),
			"edges": edge_ids,
			"interchange": bool(row.interchange),
		})
	var loaded_edges: Array = []
	for edge_variant in data.edges:
		var row: Dictionary = edge_variant
		var pts := PackedVector3Array()
		for point_variant in row.points:
			var point_arr: Array = point_variant
			pts.append(Vector3(float(point_arr[0]), float(point_arr[1]), float(point_arr[2])))
		loaded_edges.append({
			"id": int(row.id),
			"a": int(row.a),
			"b": int(row.b),
			"points": pts,
			"kind": str(row.kind),
			"oneway": bool(row.oneway),
			"interchange": bool(row.interchange),
		})
	nodes = loaded_nodes
	edges = loaded_edges
	has_interchange = bool(data.get("has_interchange", false))
	_next_node_id = int(data.get("next_node_id", 1))
	_next_edge_id = int(data.get("next_edge_id", 1))
	_rebuild_lanes()
	version += 1
	return true


func _prune_orphan_nodes() -> void:
	var kept: Array = []
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		if edge_ids.is_empty():
			continue
		kept.append(node)
	nodes = kept
	# Interchange flag only stays when interchange edges remain.
	var any_interchange := false
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if bool(edge.interchange):
			any_interchange = true
			break
	has_interchange = any_interchange


func connected_components() -> int:
	if nodes.is_empty():
		return 0
	var seen := {}
	var components := 0
	for node_variant in nodes:
		var node: Dictionary = node_variant
		if seen.has(node.id):
			continue
		components += 1
		var stack: Array = [node.id]
		seen[node.id] = true
		while not stack.is_empty():
			var current: int = stack.pop_back()
			var current_node: Dictionary = _node(current)
			for edge_id in current_node.edges:
				var edge: Dictionary = _edge(int(edge_id))
				var other: int = int(edge.b) if int(edge.a) == current else int(edge.a)
				if not seen.has(other):
					seen[other] = true
					stack.append(other)
	return components


func _collect_node_splits(curve: PackedVector3Array, start_id: int, end_id: int, splits: Array) -> void:
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var node_id: int = node.id
		if node_id == start_id or node_id == end_id:
			continue
		var pos: Vector3 = node.pos
		if absf(pos.y - GROUND_Y) > HEIGHT_CONNECT:
			continue
		var projected: Dictionary = _project_on_polyline(pos, curve)
		if float(projected.distance) <= 1.35:
			var dist := _distance_along(curve, projected.point)
			var total := _polyline_length(curve)
			if dist > 1.0 and dist < total - 1.0:
				splits.append({"dist": dist, "id": node_id})


func _collect_crossings(curve: PackedVector3Array, splits: Array) -> void:
	var edge_ids: Array = []
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		edge_ids.append(edge.id)
	for edge_id_variant in edge_ids:
		var edge: Dictionary = _edge(int(edge_id_variant))
		if edge.is_empty() or not _edge_connects_at_height(edge, GROUND_Y):
			continue
		var existing: PackedVector3Array = edge.points
		for i in range(curve.size() - 1):
			for j in range(existing.size() - 1):
				var hit = _segment_hit(curve[i], curve[i + 1], existing[j], existing[j + 1])
				if hit == null:
					continue
				var point: Vector3 = hit.point
				point.y = GROUND_Y
				if _flat_distance(point, curve[0]) < 1.0 or _flat_distance(point, curve[curve.size() - 1]) < 1.0:
					continue
				var already := false
				for split_variant in splits:
					var split: Dictionary = split_variant
					var split_node: Dictionary = _node(int(split.id))
					if not split_node.is_empty() and _flat_distance(split_node.pos, point) < 0.8:
						already = true
						break
				if already:
					continue
				var node_id := _split_edge_at(int(edge.id), point)
				var dist := _distance_along(curve, point)
				splits.append({"dist": dist, "id": node_id})


func _connect_nearby_player_roads() -> void:
	var terminals: Array = []
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var pos: Vector3 = node.pos
		if bool(node.interchange) and pos.y <= GROUND_Y + 0.2 and _is_terminal(int(node.id)):
			terminals.append(node.id)
	var player_nodes: Array = []
	for node_variant in nodes:
		var node: Dictionary = node_variant
		if not bool(node.interchange):
			player_nodes.append(node.id)
	for terminal_variant in terminals:
		var terminal_id: int = terminal_variant
		var terminal: Dictionary = _node(terminal_id)
		var terminal_pos: Vector3 = terminal.pos
		for player_variant in player_nodes:
			var player_id: int = player_variant
			if _node_index(player_id) == -1:
				continue
			var player: Dictionary = _node(player_id)
			var player_pos: Vector3 = player.pos
			if _flat_distance(terminal_pos, player_pos) <= SNAP and absf(terminal_pos.y - player_pos.y) <= HEIGHT_CONNECT:
				_merge_nodes(terminal_id, player_id)


func _is_terminal(node_id: int) -> bool:
	var node: Dictionary = _node(node_id)
	var edge_ids: Array = node.edges
	return edge_ids.size() <= 1


func _remove_interchange() -> void:
	var kept_edges: Array = []
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if bool(edge.interchange):
			_unlink_edge(edge)
		else:
			kept_edges.append(edge)
	edges = kept_edges
	var kept_nodes: Array = []
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		if edge_ids.is_empty() and bool(node.interchange):
			continue
		if edge_ids.is_empty():
			continue
		if not bool(node.interchange) or edge_ids.size() > 0:
			node.interchange = bool(node.interchange) and edge_ids.size() > 0
		kept_nodes.append(node)
	nodes = kept_nodes
	has_interchange = false


func _unlink_edge(edge: Dictionary) -> void:
	var a := _node(int(edge.a))
	var b := _node(int(edge.b))
	if not a.is_empty():
		var a_edges: Array = a.edges
		a_edges.erase(edge.id)
	if not b.is_empty():
		var b_edges: Array = b.edges
		b_edges.erase(edge.id)


func _merge_nodes(keep_id: int, drop_id: int) -> void:
	if keep_id == drop_id:
		return
	var drop: Dictionary = _node(drop_id)
	if drop.is_empty():
		return
	var moving: Array = drop.edges.duplicate()
	var keep_pos: Vector3 = _node(keep_id).pos
	for edge_id_variant in moving:
		var edge: Dictionary = _edge(int(edge_id_variant))
		var points: PackedVector3Array = edge.points
		if int(edge.a) == drop_id:
			edge.a = keep_id
			points[0] = keep_pos
			edge.points = points
		if int(edge.b) == drop_id:
			edge.b = keep_id
			points[points.size() - 1] = keep_pos
			edge.points = points
		if int(edge.a) == int(edge.b):
			_delete_edge(int(edge.id))
			continue
		var keep_edges: Array = _node(keep_id).edges
		if not keep_edges.has(edge.id):
			keep_edges.append(edge.id)
	drop.edges = []
	_remove_node(drop_id)


func _snap_or_create(point: Vector3) -> int:
	var best_node := -1
	var best_node_d := SNAP
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var pos: Vector3 = node.pos
		if absf(pos.y - point.y) > HEIGHT_CONNECT:
			continue
		var d := _flat_distance(pos, point)
		if d < best_node_d:
			best_node_d = d
			best_node = int(node.id)
	if best_node != -1:
		return best_node

	var best_edge := -1
	var best_edge_d := SNAP
	var best_point := point
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if not _edge_connects_at_height(edge, point.y):
			continue
		var projected: Dictionary = _project_on_polyline(point, edge.points)
		if float(projected.distance) < best_edge_d:
			best_edge_d = float(projected.distance)
			best_edge = int(edge.id)
			best_point = projected.point
	if best_edge != -1:
		best_point.y = GROUND_Y
		return _split_edge_at(best_edge, best_point)

	var snapped := Vector3(snappedf(point.x, 1.0), GROUND_Y, snappedf(point.z, 1.0))
	return _add_node(snapped, false)


func _split_edge_at(edge_id: int, point: Vector3) -> int:
	var edge: Dictionary = _edge(edge_id)
	if edge.is_empty():
		return _add_node(point, false)
	var points: PackedVector3Array = edge.points
	if _flat_distance(point, _node(int(edge.a)).pos) <= 0.8:
		return int(edge.a)
	if _flat_distance(point, _node(int(edge.b)).pos) <= 0.8:
		return int(edge.b)

	var node_id := _add_node(point, bool(edge.interchange))
	var left := PackedVector3Array()
	var right := PackedVector3Array()
	var split_index := -1
	for i in range(1, points.size() - 1):
		if _flat_distance(point, points[i]) <= 0.45:
			split_index = i
			break
	if split_index != -1:
		for i in range(split_index + 1):
			left.append(points[i])
		left[left.size() - 1] = point
		right.append(point)
		for i in range(split_index + 1, points.size()):
			right.append(points[i])
	else:
		var placed := false
		left.append(points[0])
		for i in range(points.size() - 1):
			var a: Vector3 = points[i]
			var b: Vector3 = points[i + 1]
			if not placed and _flat_distance(_project_on_segment(point, a, b), point) <= 0.7:
				if _flat_distance(point, a) > 0.2 and _flat_distance(point, b) > 0.2:
					left.append(point)
					right.append(point)
					placed = true
			if placed:
				right.append(b)
			else:
				left.append(b)
		if not placed:
			# Keep both halves on the original polyline instead of leaving the far side attached.
			var nearest := 1
			var nearest_d := INF
			for i in range(1, points.size() - 1):
				var d := _flat_distance(point, points[i])
				if d < nearest_d:
					nearest_d = d
					nearest = i
			left = PackedVector3Array()
			right = PackedVector3Array()
			for i in range(nearest + 1):
				left.append(points[i])
			left[left.size() - 1] = point
			right.append(point)
			for i in range(nearest + 1, points.size()):
				right.append(points[i])

	var kind: String = edge.kind
	var oneway: bool = edge.oneway
	var interchange: bool = edge.interchange
	var a_id: int = edge.a
	var b_id: int = edge.b
	_delete_edge(edge_id)
	_add_edge(a_id, node_id, left, kind, oneway, interchange)
	_add_edge(node_id, b_id, right, kind, oneway, interchange)
	return node_id


func _add_sampled(a_id: int, b_id: int, kind: String) -> void:
	var a: Vector3 = _node(a_id).pos
	var b: Vector3 = _node(b_id).pos
	_add_edge(a_id, b_id, _resample(_straight(a, b), SAMPLE), kind, false, true)


func _add_ramp(a_id: int, b_id: int, center: Vector3, yaw: float, handles: Array) -> void:
	# Cubic from node to node with two local-space handles for a smooth tapering curve.
	var start: Vector3 = _node(a_id).pos
	var finish: Vector3 = _node(b_id).pos
	var h1: Vector3 = _xform(handles[0], center, yaw)
	var h2: Vector3 = _xform(handles[1], center, yaw)
	var points := PackedVector3Array()
	var steps := 48
	for i in range(steps + 1):
		var t := float(i) / float(steps)
		points.append(_bezier_cubic(start, h1, h2, finish, t))
	_add_edge(a_id, b_id, points, "ramp", true, true)


func _add_node(pos: Vector3, interchange: bool) -> int:
	var node := {
		"id": _next_node_id,
		"pos": pos,
		"edges": [],
		"interchange": interchange,
	}
	_next_node_id += 1
	nodes.append(node)
	return int(node.id)


func _add_edge(a_id: int, b_id: int, points: PackedVector3Array, kind: String, oneway: bool, interchange: bool) -> int:
	var edge := {
		"id": _next_edge_id,
		"a": a_id,
		"b": b_id,
		"points": points,
		"kind": kind,
		"oneway": oneway,
		"interchange": interchange,
	}
	_next_edge_id += 1
	edges.append(edge)
	var a_edges: Array = _node(a_id).edges
	var b_edges: Array = _node(b_id).edges
	a_edges.append(edge.id)
	b_edges.append(edge.id)
	return int(edge.id)


func _delete_edge(edge_id: int) -> void:
	for i in range(edges.size()):
		var edge: Dictionary = edges[i]
		if int(edge.id) == edge_id:
			_unlink_edge(edge)
			edges.remove_at(i)
			return


func _remove_node(node_id: int) -> void:
	for i in range(nodes.size()):
		var node: Dictionary = nodes[i]
		if int(node.id) == node_id:
			nodes.remove_at(i)
			return


func _rebuild_lanes() -> void:
	_smooth_path_kinks()
	lanes.clear()
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if bool(edge.oneway):
			_append_lane(edge, true, 0.0)
		else:
			_append_lane(edge, true, LANE_OFFSET)
			_append_lane(edge, false, LANE_OFFSET)
	for lane_variant in lanes:
		var lane: Dictionary = lane_variant
		lane.next = _outgoing(lane)


func _smooth_path_kinks() -> void:
	# Soften deg-2 centerline kinks (curve end tangent ≠ next road) so ribbons look continuous.
	for node_variant in nodes:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		if edge_ids.size() != 2:
			continue
		var e0: Dictionary = _edge(int(edge_ids[0]))
		var e1: Dictionary = _edge(int(edge_ids[1]))
		if e0.is_empty() or e1.is_empty():
			continue
		if bool(e0.interchange) or bool(e1.interchange):
			continue
		var t0 := _tangent_out(e0, int(node.id))
		var t1 := _tangent_out(e1, int(node.id))
		if t0.length() < 0.001 or t1.length() < 0.001:
			continue
		# Path continues as -t0 into t1; measure the bend.
		var path_dot := (-t0).dot(t1)
		# Soften through-kinks including the review curve connector. Skip real L
		# corners (path_dot ~ 0) — those must keep their turn.
		var s0 := _end_straightness(e0, int(node.id))
		var s1 := _end_straightness(e1, int(node.id))
		if path_dot < 0.55:
			continue
		# Still re-blend when the tip is aligned but a body kink remains just behind.
		if path_dot >= 0.99995 and s0 > 0.995 and s1 > 0.995:
			continue
		# Prefer the straighter / more axis-aligned approach as the through-axis.
		# Never bend a near-axis arm onto a diagonal — that folded polylines and
		# painted cream X curb strokes across the pavement.
		var axis0 := 1.0 - minf(absf(t0.x), absf(t0.z))
		var axis1 := 1.0 - minf(absf(t1.x), absf(t1.z))
		var score0 := s0 + 0.35 * axis0
		var score1 := s1 + 0.35 * axis1
		var path_dir: Vector3
		var bend0 := true
		var bend1 := true
		# Curve→connector (neither arm axis-locked): share one through-axis and soften
		# BOTH tips so the curb has no hard corner at the join.
		if axis0 < 0.8 and axis1 < 0.8 and path_dot > 0.85:
			path_dir = (-t0 + t1)
			if path_dir.length() < 0.001:
				path_dir = t1
			else:
				path_dir = path_dir.normalized()
			bend0 = true
			bend1 = true
		elif score0 >= score1:
			path_dir = -t0
			bend0 = false
		else:
			path_dir = t1
			bend1 = false
		# Only bend an arm when aim stays nearly aligned with travel into the node.
		if bend0 and path_dir.dot(-t0) < 0.75:
			bend0 = false
		if bend1 and (-path_dir).dot(-t1) < 0.75:
			bend1 = false
		# Longer blend on near-collinear joins so the bent arm does not re-kink
		# where the cubic meets the untouched body.
		var blend := 40.0 if path_dot < 0.85 else (38.0 if path_dot < 0.97 else 36.0)
		# Curve→connector: even longer shared blend so offset curbs stay tangent.
		if axis0 < 0.8 and axis1 < 0.8 and path_dot > 0.85:
			blend = 56.0
		if bend0:
			_blend_edge_end(e0, int(node.id), path_dir, blend)
			_pin_edge_end_tangent(e0, int(node.id), path_dir, 28.0)
		else:
			_pin_edge_end_tangent(e0, int(node.id), -t0, 2.0)
		if bend1:
			_blend_edge_end(e1, int(node.id), -path_dir, blend)
			_pin_edge_end_tangent(e1, int(node.id), -path_dir, 28.0)
		else:
			_pin_edge_end_tangent(e1, int(node.id), -t1, 2.0)
	_smooth_polyline_body_kinks()
	_ease_collinear_tip_curvature()
	_chaikin_collinear_tips()
	_unify_collinear_through_splines()


func _unify_collinear_through_splines() -> void:
	# Final pass: rebuild one cubic across each near-collinear deg-2 join and
	# write the halves back onto both edges so asphalt/curb share one shape.
	for node_variant in nodes:
		var node: Dictionary = node_variant
		if node.edges.size() != 2:
			continue
		var e0: Dictionary = _edge(int(node.edges[0]))
		var e1: Dictionary = _edge(int(node.edges[1]))
		if e0.is_empty() or e1.is_empty():
			continue
		if bool(e0.interchange) or bool(e1.interchange):
			continue
		if bool(e0.oneway) or bool(e1.oneway):
			continue
		if str(e0.kind) == "highway" or str(e1.kind) == "highway":
			continue
		var t0 := _tangent_out(e0, int(node.id))
		var t1 := _tangent_out(e1, int(node.id))
		if t0.length() < 0.001 or t1.length() < 0.001:
			continue
		if (-t0).dot(t1) < 0.88:
			continue
		_splice_shared_through_cubic(e0, e1, int(node.id), 48.0)


func _splice_shared_through_cubic(
	e0: Dictionary, e1: Dictionary, node_id: int, half_window: float
) -> void:
	# Walk away from the node on each edge, then replace the window with one cubic.
	var side0 := _edge_points_away(e0, node_id)
	var side1 := _edge_points_away(e1, node_id)
	if side0.size() < 3 or side1.size() < 3:
		return
	var cut0 := _cut_away_prefix(side0, half_window)
	var cut1 := _cut_away_prefix(side1, half_window)
	if cut0.size() < 2 or cut1.size() < 2:
		return
	var a: Vector3 = cut0[cut0.size() - 1]
	var b: Vector3 = cut1[cut1.size() - 1]
	var node_pos: Vector3 = _node(node_id).pos
	var span: float = a.distance_to(b)
	if span < 4.0:
		return
	# Handles: leave a toward node_pos, arrive at b from node_pos.
	var to_node_a: Vector3 = node_pos - a
	to_node_a.y = 0.0
	var from_node_b: Vector3 = b - node_pos
	from_node_b.y = 0.0
	if to_node_a.length() < 0.001 or from_node_b.length() < 0.001:
		return
	to_node_a = to_node_a.normalized()
	from_node_b = from_node_b.normalized()
	var h1: Vector3 = a + to_node_a * (span * 0.35)
	var h2: Vector3 = b - from_node_b * (span * 0.35)
	h1.y = a.y
	h2.y = b.y
	var steps := maxi(20, int(span / 0.7))
	var mid := PackedVector3Array()
	for s in range(steps + 1):
		var u := float(s) / float(steps)
		var omu := 1.0 - u
		var p: Vector3 = (
			a * (omu * omu * omu)
			+ h1 * (3.0 * omu * omu * u)
			+ h2 * (3.0 * omu * u * u)
			+ b * (u * u * u)
		)
		p.y = lerpf(a.y, b.y, u)
		mid.append(p)
	for i in range(mid.size() - 1):
		var step: Vector3 = mid[i + 1] - mid[i]
		step.y = 0.0
		if step.length() < 0.0001:
			continue
		var expect: Vector3 = b - a
		expect.y = 0.0
		if expect.length() > 0.001 and step.normalized().dot(expect.normalized()) < -0.15:
			return
	var closest_i := 0
	var closest_d := INF
	for i in range(mid.size()):
		var d: float = Vector3(mid[i].x - node_pos.x, 0.0, mid[i].z - node_pos.z).length()
		if d < closest_d:
			closest_d = d
			closest_i = i
	# Keep the cubic point — do NOT snap to node_pos (that re-introduced a curb
	# step when the cubic apex missed the stored node).
	var join_pt: Vector3 = mid[closest_i]
	join_pt.y = node_pos.y
	var mid0 := PackedVector3Array()  # a → join
	for i in range(closest_i + 1):
		mid0.append(mid[i])
	mid0[mid0.size() - 1] = join_pt
	var mid1 := PackedVector3Array()  # join → b
	mid1.append(join_pt)
	for i in range(closest_i + 1, mid.size()):
		mid1.append(mid[i])
	_write_edge_through_half(e0, node_id, cut0, mid0, true)
	_write_edge_through_half(e1, node_id, cut1, mid1, false)
	# Slide the graph node onto the cubic so lanes/junctions match the curb.
	var nref: Dictionary = _node(node_id)
	if not nref.is_empty():
		nref.pos = join_pt


func _edge_points_away(edge: Dictionary, node_id: int) -> PackedVector3Array:
	# Points ordered node → far.
	var pts: PackedVector3Array = edge.points
	if int(edge.a) == node_id:
		return pts
	var rev := PackedVector3Array()
	for i in range(pts.size() - 1, -1, -1):
		rev.append(pts[i])
	return rev


func _cut_away_prefix(away: PackedVector3Array, keep_near_len: float) -> PackedVector3Array:
	# away is node→far. Skip the first keep_near_len meters; return far→…→cut
	# so the last point is the cut nearest the node window.
	if away.size() < 3:
		return PackedVector3Array()
	var remaining := keep_near_len
	var cut_i := 0
	for i in range(away.size() - 1):
		var seg: float = away[i].distance_to(away[i + 1])
		remaining -= seg
		cut_i = i + 1
		if remaining <= 0.0:
			break
	if cut_i >= away.size() - 1:
		return PackedVector3Array()
	var body := PackedVector3Array()
	for i in range(away.size() - 1, cut_i - 1, -1):
		body.append(away[i])
	return body


func _write_edge_through_half(
	edge: Dictionary,
	node_id: int,
	far_to_cut: PackedVector3Array,
	cubic_half: PackedVector3Array,
	cubic_is_cut_to_node: bool
) -> void:
	# Build node→far, then store in edge.a/b order.
	var node_to_far := PackedVector3Array()
	if cubic_is_cut_to_node:
		# cubic_half: cut→…→node. Reverse to node→cut.
		for i in range(cubic_half.size() - 1, -1, -1):
			node_to_far.append(cubic_half[i])
	else:
		# cubic_half: node→…→cut.
		for p in cubic_half:
			node_to_far.append(p)
	# Append cut→far from far_to_cut (far→…→cut) reversed, skip cut.
	for i in range(far_to_cut.size() - 2, -1, -1):
		node_to_far.append(far_to_cut[i])
	if node_to_far.size() < 3:
		return
	node_to_far[0] = _node(node_id).pos
	var rebuilt: PackedVector3Array
	if int(edge.a) == node_id:
		rebuilt = _resample(node_to_far, SAMPLE)
	else:
		var far_to_node := PackedVector3Array()
		for i in range(node_to_far.size() - 1, -1, -1):
			far_to_node.append(node_to_far[i])
		rebuilt = _resample(far_to_node, SAMPLE)
	if rebuilt.size() >= 3:
		edge.points = rebuilt


func _chaikin_collinear_tips() -> void:
	# Extra Chaikin on near-collinear tips so offset curbs lose the hard corner.
	for node_variant in nodes:
		var node: Dictionary = node_variant
		if node.edges.size() != 2:
			continue
		var e0: Dictionary = _edge(int(node.edges[0]))
		var e1: Dictionary = _edge(int(node.edges[1]))
		if e0.is_empty() or e1.is_empty():
			continue
		if bool(e0.interchange) or bool(e1.interchange):
			continue
		if bool(e0.oneway) or bool(e1.oneway):
			continue
		if str(e0.kind) == "highway" or str(e1.kind) == "highway":
			continue
		var t0 := _tangent_out(e0, int(node.id))
		var t1 := _tangent_out(e1, int(node.id))
		if t0.length() < 0.001 or t1.length() < 0.001:
			continue
		if (-t0).dot(t1) < 0.85:
			continue
		_chaikin_tip(e0, int(node.id), 32.0, 4)
		_chaikin_tip(e1, int(node.id), 32.0, 4)


func _chaikin_tip(edge: Dictionary, node_id: int, tip_len: float, passes: int) -> void:
	var pts: PackedVector3Array = edge.points
	if pts.size() < 6:
		return
	var at_start := int(edge.a) == node_id
	# Extract tip region, Chaikin it, splice back.
	var tip := PackedVector3Array()
	var body := PackedVector3Array()
	var remaining := tip_len
	if at_start:
		tip.append(pts[0])
		var cut_i := 1
		for i in range(pts.size() - 1):
			var seg := pts[i].distance_to(pts[i + 1])
			tip.append(pts[i + 1])
			cut_i = i + 1
			remaining -= seg
			if remaining <= 0.0:
				break
		for i in range(cut_i, pts.size()):
			body.append(pts[i])
	else:
		tip.append(pts[pts.size() - 1])
		var cut_j := pts.size() - 2
		for i in range(pts.size() - 1, 0, -1):
			var seg2 := pts[i].distance_to(pts[i - 1])
			tip.append(pts[i - 1])
			cut_j = i - 1
			remaining -= seg2
			if remaining <= 0.0:
				break
		for i in range(cut_j + 1):
			body.append(pts[i])
		# tip is node→…→far; reverse to far→node for end splice later
	if tip.size() < 4:
		return
	for _p in range(passes):
		var nxt := PackedVector3Array()
		nxt.append(tip[0])
		for i in range(tip.size() - 1):
			var a: Vector3 = tip[i]
			var b: Vector3 = tip[i + 1]
			var q := a.lerp(b, 0.25)
			var r := a.lerp(b, 0.75)
			q.y = a.y
			r.y = b.y
			nxt.append(q)
			nxt.append(r)
		nxt.append(tip[tip.size() - 1])
		tip = nxt
	# Re-pin exact node tip.
	var node_pos: Vector3 = _node(node_id).pos
	var rebuilt := PackedVector3Array()
	if at_start:
		tip[0] = node_pos
		for p in tip:
			rebuilt.append(p)
		for i in range(1, body.size()):
			rebuilt.append(body[i])
	else:
		# tip was built node→far; reverse to far→node
		tip[0] = node_pos
		for i in range(body.size() - 1):
			rebuilt.append(body[i])
		for i in range(tip.size() - 1, -1, -1):
			rebuilt.append(tip[i])
		rebuilt[rebuilt.size() - 1] = node_pos
	if rebuilt.size() < 3:
		return
	edge.points = _resample(rebuilt, SAMPLE)


func _ease_collinear_tip_curvature() -> void:
	# Spread residual curvature into a longer tip so curb offsets do not hard-corner.
	for node_variant in nodes:
		var node: Dictionary = node_variant
		if node.edges.size() != 2:
			continue
		var e0: Dictionary = _edge(int(node.edges[0]))
		var e1: Dictionary = _edge(int(node.edges[1]))
		if e0.is_empty() or e1.is_empty():
			continue
		if bool(e0.interchange) or bool(e1.interchange):
			continue
		var t0 := _tangent_out(e0, int(node.id))
		var t1 := _tangent_out(e1, int(node.id))
		if t0.length() < 0.001 or t1.length() < 0.001:
			continue
		if (-t0).dot(t1) < 0.85:
			continue
		_laplacian_tip(e0, int(node.id), 44.0, 14)
		_laplacian_tip(e1, int(node.id), 44.0, 14)


func _laplacian_tip(edge: Dictionary, node_id: int, tip_len: float, passes: int) -> void:
	var pts: PackedVector3Array = edge.points
	if pts.size() < 6:
		return
	var at_start := int(edge.a) == node_id
	for _p in range(passes):
		var next_pts: PackedVector3Array = pts.duplicate()
		var remaining: float = tip_len
		if at_start:
			for i in range(1, pts.size() - 1):
				if remaining <= 0.0:
					break
				var prev: Vector3 = pts[i - 1]
				var cur: Vector3 = pts[i]
				var nxt: Vector3 = pts[i + 1]
				var mid: Vector3 = (prev + nxt) * 0.5
				mid.y = cur.y
				next_pts[i] = cur.lerp(mid, 0.55)
				remaining -= cur.distance_to(nxt)
		else:
			for i in range(pts.size() - 2, 0, -1):
				if remaining <= 0.0:
					break
				var prev2: Vector3 = pts[i - 1]
				var cur2: Vector3 = pts[i]
				var nxt2: Vector3 = pts[i + 1]
				var mid2: Vector3 = (prev2 + nxt2) * 0.5
				mid2.y = cur2.y
				next_pts[i] = cur2.lerp(mid2, 0.55)
				remaining -= cur2.distance_to(prev2)
		pts = next_pts
	# Keep the exact node tip pinned.
	if at_start:
		pts[0] = _node(node_id).pos
	else:
		pts[pts.size() - 1] = _node(node_id).pos
	edge.points = _resample(pts, SAMPLE)


func _smooth_polyline_body_kinks() -> void:
	# Soften leftover sharp corners in surface polylines (cubic splice kinks).
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if bool(edge.interchange) or bool(edge.oneway) or str(edge.kind) == "ramp":
			continue
		var pts: PackedVector3Array = edge.points
		if pts.size() < 5:
			continue
		var changed: bool = false
		for _pass in range(4):
			for i in range(2, pts.size() - 2):
				var prev: Vector3 = pts[i] - pts[i - 1]
				var next: Vector3 = pts[i + 1] - pts[i]
				var a := Vector3(prev.x, 0.0, prev.z)
				var b := Vector3(next.x, 0.0, next.z)
				if a.length() < 0.001 or b.length() < 0.001:
					continue
				a = a.normalized()
				b = b.normalized()
				if a.dot(b) >= 0.985:
					continue
				# Pull the corner toward the chord; keep height.
				var smoothed: Vector3 = (pts[i - 1] + pts[i + 1]) * 0.5
				smoothed.y = pts[i].y
				pts[i] = pts[i].lerp(smoothed, 0.7)
				changed = true
		if changed:
			edge.points = _resample(pts, SAMPLE)


func _tangent_out(edge: Dictionary, node_id: int) -> Vector3:
	var pts: PackedVector3Array = edge.points
	if pts.size() < 2:
		return Vector3.ZERO
	var outward: Vector3
	if int(edge.a) == node_id:
		outward = pts[mini(1, pts.size() - 1)] - pts[0]
	else:
		outward = pts[maxi(pts.size() - 2, 0)] - pts[pts.size() - 1]
	var flat := Vector3(outward.x, 0.0, outward.z)
	if flat.length() < 0.0001:
		return Vector3.ZERO
	return flat.normalized()


func _end_straightness(edge: Dictionary, node_id: int) -> float:
	# 1 = last ~20m already collinear with the tip tangent; 0 = sharply bent tip.
	var pts: PackedVector3Array = edge.points
	if pts.size() < 3:
		return 0.0
	var tip := _tangent_out(edge, node_id)
	if tip.length() < 0.001:
		return 0.0
	var at_start := int(edge.a) == node_id
	var remaining := 20.0
	var dots := 0.0
	var count := 0
	if at_start:
		for i in range(pts.size() - 1):
			var d: Vector3 = pts[i + 1] - pts[i]
			var flat := Vector3(d.x, 0.0, d.z)
			var seg := flat.length()
			if seg < 0.0001:
				continue
			flat /= seg
			dots += flat.dot(tip)
			count += 1
			remaining -= seg
			if remaining <= 0.0:
				break
	else:
		for i in range(pts.size() - 1, 0, -1):
			var d2: Vector3 = pts[i - 1] - pts[i]
			var flat2 := Vector3(d2.x, 0.0, d2.z)
			var seg2 := flat2.length()
			if seg2 < 0.0001:
				continue
			flat2 /= seg2
			dots += flat2.dot(tip)
			count += 1
			remaining -= seg2
			if remaining <= 0.0:
				break
	if count == 0:
		return 0.0
	return clampf(dots / float(count), 0.0, 1.0)


func _pin_edge_end_tangent(edge: Dictionary, node_id: int, aim_out: Vector3, pin_len: float) -> void:
	# Force the node-side tip onto the shared axis. `aim_out` matches `_blend_edge_end`:
	# travel into the node along aim_out, so the edge lies on node - aim_out * d.
	var pts: PackedVector3Array = edge.points
	if pts.size() < 3:
		return
	var aim := Vector3(aim_out.x, 0.0, aim_out.z)
	if aim.length() < 0.001:
		return
	aim = aim.normalized()
	var at_start := int(edge.a) == node_id
	var node_pos: Vector3 = _node(node_id).pos
	var pin_n := maxi(2, int(ceil(pin_len / maxf(SAMPLE, 0.5))))
	if at_start:
		for i in range(mini(pin_n, pts.size())):
			var d := float(i) * SAMPLE
			var p := node_pos - aim * d
			p.y = node_pos.y
			pts[i] = p
	else:
		for i in range(mini(pin_n, pts.size())):
			var idx := pts.size() - 1 - i
			var d2 := float(i) * SAMPLE
			var p2 := node_pos - aim * d2
			p2.y = node_pos.y
			pts[idx] = p2
	edge.points = pts


func _blend_edge_end(edge: Dictionary, node_id: int, aim_out: Vector3, blend_len: float) -> void:
	# Rebuild the last blend_len meters into a cubic that leaves toward aim_out.
	var pts: PackedVector3Array = edge.points
	if pts.size() < 3:
		return
	var at_start := int(edge.a) == node_id
	var node_pos: Vector3 = _node(node_id).pos
	var aim := Vector3(aim_out.x, 0.0, aim_out.z).normalized()
	if aim.length() < 0.001:
		return
	# Aim must nearly agree with travel into the node; otherwise the cubic folds.
	var into := -_tangent_out(edge, node_id)
	if into.length() > 0.001 and aim.dot(into) < 0.82:
		return
	var cut := _cut_polyline_before_end(pts, blend_len, at_start)
	if cut.size() < 2:
		return
	var far: Vector3 = cut[0] if at_start else cut[cut.size() - 1]
	var h1: Vector3 = far.lerp(node_pos, 0.45)
	var h2: Vector3 = node_pos - aim * (blend_len * 0.35)
	h1.y = node_pos.y
	h2.y = node_pos.y
	var blend := PackedVector3Array()
	var steps := 10
	for i in range(steps + 1):
		var t := float(i) / float(steps)
		blend.append(_bezier_cubic(far, h1, h2, node_pos, t))
	# Reject blends that reverse along the approach (bow-tie → cream X curbs).
	for i in range(blend.size() - 1):
		var step: Vector3 = blend[i + 1] - blend[i]
		var flat := Vector3(step.x, 0.0, step.z)
		if flat.length() < 0.0001:
			continue
		if flat.normalized().dot(aim) < -0.15:
			return
	var rebuilt := PackedVector3Array()
	if at_start:
		for i in range(blend.size() - 1, -1, -1):
			rebuilt.append(blend[i])
		for i in range(1, cut.size()):
			rebuilt.append(cut[i])
	else:
		for i in range(cut.size() - 1):
			rebuilt.append(cut[i])
		for i in range(blend.size()):
			rebuilt.append(blend[i])
	if rebuilt.size() >= 2:
		edge.points = _resample(rebuilt, SAMPLE)


func _cut_polyline_before_end(points: PackedVector3Array, keep_end: float, from_start: bool) -> PackedVector3Array:
	# Return the polyline with `keep_end` meters removed from the node side.
	if from_start:
		return _cut_polyline_start_net(points, keep_end)
	return _cut_polyline_end_net(points, keep_end)


func _cut_polyline_start_net(points: PackedVector3Array, inset: float) -> PackedVector3Array:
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


func _cut_polyline_end_net(points: PackedVector3Array, inset: float) -> PackedVector3Array:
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


func _append_lane(edge: Dictionary, forward: bool, offset: float) -> void:
	var points: PackedVector3Array = edge.points.duplicate()
	if not forward:
		points.reverse()
	if offset > 0.0:
		points = _offset_right(points, offset)
	var cum := _cumulative(points)
	lanes.append({
		"id": lanes.size(),
		"edge": edge.id,
		"forward": forward,
		"points": points,
		"cum": cum,
		"length": cum[cum.size() - 1],
		"from": edge.a if forward else edge.b,
		"to": edge.b if forward else edge.a,
		"oneway": edge.oneway,
		"next": [],
	})


func _outgoing(lane: Dictionary) -> Array:
	var straight: Array = []
	var reverse: Array = []
	for other_variant in lanes:
		var other: Dictionary = other_variant
		if int(other.from) != int(lane.to):
			continue
		if int(other.edge) == int(lane.edge) and bool(other.forward) != bool(lane.forward):
			reverse.append(other.id)
		else:
			straight.append(other.id)
	if straight.is_empty():
		return reverse
	return straight


func _edge_connects_at_height(edge: Dictionary, y: float) -> bool:
	var points: PackedVector3Array = edge.points
	var mid: Vector3 = points[points.size() / 2]
	return absf(mid.y - y) <= HEIGHT_CONNECT and absf(points[0].y - y) <= HEIGHT_CONNECT + 0.4


func _edge_between(a_id: int, b_id: int) -> int:
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if (int(edge.a) == a_id and int(edge.b) == b_id) or (int(edge.a) == b_id and int(edge.b) == a_id):
			return int(edge.id)
	return -1


func _node(node_id: int) -> Dictionary:
	for node_variant in nodes:
		var node: Dictionary = node_variant
		if int(node.id) == node_id:
			return node
	return {}


func _edge(edge_id: int) -> Dictionary:
	for edge_variant in edges:
		var edge: Dictionary = edge_variant
		if int(edge.id) == edge_id:
			return edge
	return {}


func _node_index(node_id: int) -> int:
	for i in range(nodes.size()):
		var node: Dictionary = nodes[i]
		if int(node.id) == node_id:
			return i
	return -1


func _copy_nodes() -> Array:
	return _copy_nodes_from(nodes)


func _copy_edges() -> Array:
	return _copy_edges_from(edges)


func _copy_nodes_from(source: Array) -> Array:
	var out: Array = []
	for node_variant in source:
		var node: Dictionary = node_variant
		var edge_ids: Array = node.edges
		out.append({
			"id": node.id,
			"pos": node.pos,
			"edges": edge_ids.duplicate(),
			"interchange": node.interchange,
		})
	return out


func _copy_edges_from(source: Array) -> Array:
	var out: Array = []
	for edge_variant in source:
		var edge: Dictionary = edge_variant
		var points: PackedVector3Array = edge.points
		out.append({
			"id": edge.id,
			"a": edge.a,
			"b": edge.b,
			"points": points.duplicate(),
			"kind": edge.kind,
			"oneway": edge.oneway,
			"interchange": edge.interchange,
		})
	return out


func _flatten(points: PackedVector3Array) -> PackedVector3Array:
	var out := PackedVector3Array()
	for point in points:
		out.append(Vector3(point.x, GROUND_Y, point.z))
	return out


func _straight(a: Vector3, b: Vector3) -> PackedVector3Array:
	var points := PackedVector3Array()
	points.append(a)
	points.append(b)
	return points


func _resample(points: PackedVector3Array, spacing: float) -> PackedVector3Array:
	if points.size() < 2:
		return points
	var cum := _cumulative(points)
	var total: float = cum[cum.size() - 1]
	var out := PackedVector3Array()
	out.append(points[0])
	var dist := spacing
	while dist < total - 0.05:
		var sample: Dictionary = _sample(points, cum, dist)
		out.append(sample.pos)
		dist += spacing
	out.append(points[points.size() - 1])
	return out


func _polyline_length(points: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(1, points.size()):
		total += points[i - 1].distance_to(points[i])
	return total


func _distance_along(points: PackedVector3Array, point: Vector3) -> float:
	var best_d := INF
	var best_along := 0.0
	var walked := 0.0
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		var projected := _project_on_segment(point, a, b)
		var d := _flat_distance(point, projected)
		if d < best_d:
			best_d = d
			best_along = walked + a.distance_to(projected)
		walked += a.distance_to(b)
	return best_along


func _slice_polyline(points: PackedVector3Array, d0: float, d1: float) -> PackedVector3Array:
	var cum := _cumulative(points)
	var out := PackedVector3Array()
	var start: Dictionary = _sample(points, cum, d0)
	out.append(start.pos)
	for i in range(points.size()):
		if cum[i] > d0 + 0.05 and cum[i] < d1 - 0.05:
			out.append(points[i])
	var finish: Dictionary = _sample(points, cum, d1)
	out.append(finish.pos)
	return out


func _cumulative(points: PackedVector3Array) -> PackedFloat32Array:
	var cum := PackedFloat32Array()
	cum.append(0.0)
	var total := 0.0
	for i in range(1, points.size()):
		total += points[i - 1].distance_to(points[i])
		cum.append(total)
	return cum


func _sample(points: PackedVector3Array, cum: PackedFloat32Array, dist: float) -> Dictionary:
	var length: float = cum[cum.size() - 1]
	dist = clampf(dist, 0.0, length)
	for i in range(1, points.size()):
		if dist <= cum[i] or i == points.size() - 1:
			var span: float = maxf(cum[i] - cum[i - 1], 0.0001)
			var t := (dist - cum[i - 1]) / span
			var pos: Vector3 = points[i - 1].lerp(points[i], t)
			var tangent: Vector3 = points[i] - points[i - 1]
			if tangent.length() < 0.0001:
				tangent = Vector3.FORWARD
			return {"pos": pos, "tangent": tangent.normalized()}
	return {"pos": points[points.size() - 1], "tangent": Vector3.FORWARD}


func _offset_right(points: PackedVector3Array, offset: float) -> PackedVector3Array:
	var out := PackedVector3Array()
	for i in range(points.size()):
		var tangent: Vector3
		if i == 0:
			tangent = points[1] - points[0]
		elif i == points.size() - 1:
			tangent = points[i] - points[i - 1]
		else:
			tangent = points[i + 1] - points[i - 1]
		var flat := Vector3(tangent.x, 0.0, tangent.z)
		if flat.length() < 0.0001:
			flat = Vector3.RIGHT
		flat = flat.normalized()
		var right := Vector3(-flat.z, 0.0, flat.x)
		var lifted: Vector3 = points[i] + right * offset
		lifted.y = points[i].y
		out.append(lifted)
	return out


func _project_on_polyline(point: Vector3, points: PackedVector3Array) -> Dictionary:
	var best_d := INF
	var best_p: Vector3 = points[0]
	for i in range(points.size() - 1):
		var projected := _project_on_segment(point, points[i], points[i + 1])
		var d := _flat_distance(point, projected)
		if d < best_d:
			best_d = d
			best_p = projected
	return {"distance": best_d, "point": best_p}


func _project_on_segment(point: Vector3, a: Vector3, b: Vector3) -> Vector3:
	var ab := Vector3(b.x - a.x, 0.0, b.z - a.z)
	var ap := Vector3(point.x - a.x, 0.0, point.z - a.z)
	var denom := ab.length_squared()
	var t := 0.0 if denom < 0.0001 else clampf(ap.dot(ab) / denom, 0.0, 1.0)
	return a.lerp(b, t)


func _point_on_segment(point: Vector3, a: Vector3, b: Vector3) -> bool:
	var projected := _project_on_segment(point, a, b)
	return _flat_distance(projected, point) <= 0.7 and _flat_distance(point, a) > 0.35 and _flat_distance(point, b) > 0.35


func _segment_hit(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> Variant:
	var r := Vector2(b.x - a.x, b.z - a.z)
	var s := Vector2(d.x - c.x, d.z - c.z)
	var denom := r.cross(s)
	if absf(denom) < 0.0001:
		return null
	var qp := Vector2(c.x - a.x, c.z - a.z)
	var t := qp.cross(s) / denom
	var u := qp.cross(r) / denom
	if t < -0.001 or t > 1.001 or u < -0.001 or u > 1.001:
		return null
	var point := Vector3(a.x + r.x * t, GROUND_Y, a.z + r.y * t)
	return {"t": t, "point": point}


func _bezier(a: Vector3, b: Vector3, c: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return a * u * u + b * 2.0 * u * t + c * t * t


func _bezier_cubic(a: Vector3, b: Vector3, c: Vector3, d: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return a * u * u * u + b * 3.0 * u * u * t + c * 3.0 * u * t * t + d * t * t * t


func _xform(local: Vector3, center: Vector3, yaw: float) -> Vector3:
	var c := cos(yaw)
	var s := sin(yaw)
	return Vector3(
		center.x + local.x * c - local.z * s,
		local.y,
		center.z + local.x * s + local.z * c
	)


func _flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()
