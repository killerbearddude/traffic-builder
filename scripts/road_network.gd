class_name RoadNetwork
extends RefCounted

## Road graph for the first playable slice.
## Player roads are two-way and stay on the ground. The diamond interchange
## adds an elevated highway, a ground arterial, and four one-way ramps.

const SNAP := 4.5
const MIN_LEN := 6.0
const LANE_OFFSET := 1.9
const HEIGHT_CONNECT := 1.6
const GROUND_Y := 0.12
const DECK_Y := 5.2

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


func add_player_road(a: Vector3, b: Vector3) -> bool:
	a = Vector3(a.x, GROUND_Y, a.z)
	b = Vector3(b.x, GROUND_Y, b.z)
	if _flat_distance(a, b) < MIN_LEN:
		return false

	var start_id := _snap_or_create(a)
	var end_id := _snap_or_create(b)
	if start_id == end_id:
		return false

	var start_pos: Vector3 = _node(start_id).pos
	var end_pos: Vector3 = _node(end_id).pos
	var splits: Array = [{"t": 0.0, "id": start_id}, {"t": 1.0, "id": end_id}]

	for node in nodes:
		if node.id == start_id or node.id == end_id:
			continue
		if absf(node.pos.y - GROUND_Y) > HEIGHT_CONNECT:
			continue
		var node_t := _segment_parameter(node.pos, start_pos, end_pos)
		if node_t <= 0.02 or node_t >= 0.98:
			continue
		var projected := start_pos.lerp(end_pos, node_t)
		if _flat_distance(node.pos, projected) <= 1.25:
			splits.append({"t": node_t, "id": node.id})

	var edge_ids: Array = []
	for edge in edges:
		edge_ids.append(edge.id)
	for edge_id in edge_ids:
		var edge: Dictionary = _edge(edge_id)
		if edge.is_empty() or not _edge_connects_at_height(edge, GROUND_Y):
			continue
		var hit = _segment_hit(start_pos, end_pos, edge.points[0], edge.points[edge.points.size() - 1])
		if hit == null:
			continue
		var point: Vector3 = hit.point
		point.y = GROUND_Y
		if _flat_distance(point, start_pos) < 1.0 or _flat_distance(point, end_pos) < 1.0:
			continue
		var node_id := _split_edge_at(edge.id, point)
		splits.append({"t": hit.t, "id": node_id})

	splits.sort_custom(func(x, y): return x.t < y.t)

	var added := false
	for i in range(splits.size() - 1):
		var id_a: int = splits[i].id
		var id_b: int = splits[i + 1].id
		if id_a == id_b:
			continue
		if _flat_distance(_node(id_a).pos, _node(id_b).pos) < MIN_LEN * 0.45:
			continue
		if _edge_between(id_a, id_b) != -1:
			continue
		_add_edge(id_a, id_b, _straight(_node(id_a).pos, _node(id_b).pos), "surface", false, false)
		added = true

	if added:
		_rebuild_lanes()
		version += 1
	return added


func place_diamond(center: Vector3, yaw: float) -> bool:
	if has_interchange:
		_remove_interchange()

	center = Vector3(center.x, GROUND_Y, center.z)
	var ids := {}
	ids.west_end = _add_node(_xform(Vector3(-52, GROUND_Y, 0), center, yaw), true)
	ids.west_top = _add_node(_xform(Vector3(-34, DECK_Y, 0), center, yaw), true)
	ids.west_ramp = _add_node(_xform(Vector3(-22, DECK_Y, 0), center, yaw), true)
	ids.bridge = _add_node(_xform(Vector3(0, DECK_Y, 0), center, yaw), true)
	ids.east_ramp = _add_node(_xform(Vector3(22, DECK_Y, 0), center, yaw), true)
	ids.east_top = _add_node(_xform(Vector3(34, DECK_Y, 0), center, yaw), true)
	ids.east_end = _add_node(_xform(Vector3(52, GROUND_Y, 0), center, yaw), true)
	ids.art_north = _add_node(_xform(Vector3(0, GROUND_Y, -46), center, yaw), true)
	ids.north_junc = _add_node(_xform(Vector3(0, GROUND_Y, -18), center, yaw), true)
	ids.south_junc = _add_node(_xform(Vector3(0, GROUND_Y, 18), center, yaw), true)
	ids.art_south = _add_node(_xform(Vector3(0, GROUND_Y, 46), center, yaw), true)

	_add_poly(ids.west_end, ids.west_top, "highway", false)
	_add_poly(ids.west_top, ids.west_ramp, "highway", false)
	_add_poly(ids.west_ramp, ids.bridge, "highway", false)
	_add_poly(ids.bridge, ids.east_ramp, "highway", false)
	_add_poly(ids.east_ramp, ids.east_top, "highway", false)
	_add_poly(ids.east_top, ids.east_end, "highway", false)

	_add_poly(ids.art_north, ids.north_junc, "arterial", false)
	_add_poly(ids.north_junc, ids.south_junc, "arterial", false)
	_add_poly(ids.south_junc, ids.art_south, "arterial", false)

	# Right-hand diamond: eastbound uses the +Z side, westbound the -Z side.
	_add_ramp(ids.west_ramp, ids.south_junc, center, yaw, Vector3(-22, DECK_Y, 3.2), Vector3(-10, 2.4, 12), Vector3(-3.5, GROUND_Y, 18))
	_add_ramp(ids.south_junc, ids.east_ramp, center, yaw, Vector3(3.5, GROUND_Y, 18), Vector3(10, 2.4, 12), Vector3(22, DECK_Y, 3.2))
	_add_ramp(ids.east_ramp, ids.north_junc, center, yaw, Vector3(22, DECK_Y, -3.2), Vector3(10, 2.4, -12), Vector3(3.5, GROUND_Y, -18))
	_add_ramp(ids.north_junc, ids.west_ramp, center, yaw, Vector3(-3.5, GROUND_Y, -18), Vector3(-10, 2.4, -12), Vector3(-22, DECK_Y, -3.2))

	has_interchange = true
	_connect_nearby_player_roads()
	_rebuild_lanes()
	version += 1
	return true


func lane_pose(lane_id: int, dist: float) -> Dictionary:
	var lane: Dictionary = lanes[lane_id]
	return _sample(lane.points, lane.cum, dist)


func node_count() -> int:
	return nodes.size()


func edge_count() -> int:
	return edges.size()


func connected_components() -> int:
	if nodes.is_empty():
		return 0
	var seen := {}
	var components := 0
	for node in nodes:
		if seen.has(node.id):
			continue
		components += 1
		var stack: Array = [node.id]
		seen[node.id] = true
		while not stack.is_empty():
			var current: int = stack.pop_back()
			for edge_id in _node(current).edges:
				var edge: Dictionary = _edge(edge_id)
				var other: int = edge.b if edge.a == current else edge.a
				if not seen.has(other):
					seen[other] = true
					stack.append(other)
	return components


func _connect_nearby_player_roads() -> void:
	var terminals: Array = []
	for node in nodes:
		if node.interchange and node.pos.y <= GROUND_Y + 0.2 and _is_terminal(node.id):
			terminals.append(node.id)
	var player_nodes: Array = []
	for node in nodes:
		if not node.interchange:
			player_nodes.append(node.id)
	for terminal_id in terminals:
		var terminal: Dictionary = _node(terminal_id)
		for player_id in player_nodes:
			if _node_index(player_id) == -1:
				continue
			var player: Dictionary = _node(player_id)
			if _flat_distance(terminal.pos, player.pos) <= SNAP and absf(terminal.pos.y - player.pos.y) <= HEIGHT_CONNECT:
				_merge_nodes(terminal_id, player_id)


func _is_terminal(node_id: int) -> bool:
	var node: Dictionary = _node(node_id)
	# Highway and arterial ends are the only ground interchange nodes with one edge
	# before player roads attach. Junctions have more edges, so skip those.
	return node.edges.size() <= 1


func _remove_interchange() -> void:
	var kept_edges: Array = []
	for edge in edges:
		if edge.interchange:
			_unlink_edge(edge)
		else:
			kept_edges.append(edge)
	edges = kept_edges
	var kept_nodes: Array = []
	for node in nodes:
		if node.edges.is_empty() and node.interchange:
			continue
		node.interchange = false if node.edges.is_empty() else node.interchange
		if node.edges.is_empty():
			continue
		kept_nodes.append(node)
	nodes = kept_nodes
	has_interchange = false


func _unlink_edge(edge: Dictionary) -> void:
	var a := _node(edge.a)
	var b := _node(edge.b)
	if not a.is_empty():
		a.edges.erase(edge.id)
	if not b.is_empty():
		b.edges.erase(edge.id)


func _merge_nodes(keep_id: int, drop_id: int) -> void:
	if keep_id == drop_id:
		return
	var drop: Dictionary = _node(drop_id)
	if drop.is_empty():
		return
	var moving: Array = drop.edges.duplicate()
	for edge_id in moving:
		var edge: Dictionary = _edge(edge_id)
		if edge.a == drop_id:
			edge.a = keep_id
			edge.points[0] = _node(keep_id).pos
		if edge.b == drop_id:
			edge.b = keep_id
			edge.points[edge.points.size() - 1] = _node(keep_id).pos
		if edge.a == edge.b:
			_delete_edge(edge_id)
			continue
		if not _node(keep_id).edges.has(edge_id):
			_node(keep_id).edges.append(edge_id)
	drop.edges.clear()
	_remove_node(drop_id)


func _snap_or_create(point: Vector3) -> int:
	var best_node := -1
	var best_node_d := SNAP
	for node in nodes:
		if absf(node.pos.y - point.y) > HEIGHT_CONNECT:
			continue
		var d := _flat_distance(node.pos, point)
		if d < best_node_d:
			best_node_d = d
			best_node = node.id
	if best_node != -1:
		return best_node

	var best_edge := -1
	var best_edge_d := SNAP
	var best_point := point
	for edge in edges:
		if not _edge_connects_at_height(edge, point.y):
			continue
		var projected := _project_on_polyline(point, edge.points)
		if projected.distance < best_edge_d:
			best_edge_d = projected.distance
			best_edge = edge.id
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
	if _flat_distance(point, _node(edge.a).pos) <= 0.8:
		return edge.a
	if _flat_distance(point, _node(edge.b).pos) <= 0.8:
		return edge.b

	var node_id := _add_node(point, edge.interchange)
	var left := PackedVector3Array()
	var right := PackedVector3Array()
	var placed := false
	left.append(edge.points[0])
	for i in range(edge.points.size() - 1):
		var a: Vector3 = edge.points[i]
		var b: Vector3 = edge.points[i + 1]
		if not placed and _point_on_segment(point, a, b):
			left.append(point)
			right.append(point)
			placed = true
		if placed:
			right.append(b)
		else:
			left.append(b)
	if not placed:
		left.append(point)
		right.append(point)
		right.append(edge.points[edge.points.size() - 1])

	var kind: String = edge.kind
	var oneway: bool = edge.oneway
	var interchange: bool = edge.interchange
	var a_id: int = edge.a
	var b_id: int = edge.b
	_delete_edge(edge_id)
	_add_edge(a_id, node_id, left, kind, oneway, interchange)
	_add_edge(node_id, b_id, right, kind, oneway, interchange)
	return node_id


func _add_poly(a_id: int, b_id: int, kind: String, oneway: bool) -> void:
	_add_edge(a_id, b_id, _straight(_node(a_id).pos, _node(b_id).pos), kind, oneway, true)


func _add_ramp(a_id: int, b_id: int, center: Vector3, yaw: float, c0: Vector3, c1: Vector3, c2: Vector3) -> void:
	var points := PackedVector3Array()
	points.append(_node(a_id).pos)
	for i in range(1, 8):
		var t := float(i) / 8.0
		var p := _bezier(c0, c1, c2, t)
		points.append(_xform(p, center, yaw))
	points.append(_node(b_id).pos)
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
	return node.id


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
	_node(a_id).edges.append(edge.id)
	_node(b_id).edges.append(edge.id)
	return edge.id


func _delete_edge(edge_id: int) -> void:
	for i in range(edges.size()):
		if edges[i].id == edge_id:
			_unlink_edge(edges[i])
			edges.remove_at(i)
			return


func _remove_node(node_id: int) -> void:
	for i in range(nodes.size()):
		if nodes[i].id == node_id:
			nodes.remove_at(i)
			return


func _rebuild_lanes() -> void:
	lanes.clear()
	for edge in edges:
		if edge.oneway:
			_append_lane(edge, true, 0.0)
		else:
			_append_lane(edge, true, LANE_OFFSET)
			_append_lane(edge, false, LANE_OFFSET)
	for lane in lanes:
		lane.next = _outgoing(lane)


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
	for other in lanes:
		if other.from != lane.to:
			continue
		if other.edge == lane.edge and other.forward != lane.forward:
			reverse.append(other.id)
		else:
			straight.append(other.id)
	if straight.is_empty():
		return reverse
	return straight


func _edge_connects_at_height(edge: Dictionary, y: float) -> bool:
	var mid: Vector3 = edge.points[edge.points.size() / 2]
	return absf(mid.y - y) <= HEIGHT_CONNECT and absf(edge.points[0].y - y) <= HEIGHT_CONNECT + 0.4


func _edge_between(a_id: int, b_id: int) -> int:
	for edge in edges:
		if (edge.a == a_id and edge.b == b_id) or (edge.a == b_id and edge.b == a_id):
			return edge.id
	return -1


func _node(node_id: int) -> Dictionary:
	for node in nodes:
		if node.id == node_id:
			return node
	return {}


func _edge(edge_id: int) -> Dictionary:
	for edge in edges:
		if edge.id == edge_id:
			return edge
	return {}


func _node_index(node_id: int) -> int:
	for i in range(nodes.size()):
		if nodes[i].id == node_id:
			return i
	return -1


func _straight(a: Vector3, b: Vector3) -> PackedVector3Array:
	var points := PackedVector3Array()
	points.append(a)
	points.append(b)
	return points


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
		out.append(points[i] + right * offset)
	return out


func _project_on_polyline(point: Vector3, points: PackedVector3Array) -> Dictionary:
	var best_d := INF
	var best_p := points[0]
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
	return _flat_distance(projected, point) <= 0.6 and _flat_distance(point, a) > 0.4 and _flat_distance(point, b) > 0.4


func _segment_parameter(point: Vector3, a: Vector3, b: Vector3) -> float:
	var ab := Vector2(b.x - a.x, b.z - a.z)
	var ap := Vector2(point.x - a.x, point.z - a.z)
	var denom := ab.length_squared()
	if denom < 0.0001:
		return 0.0
	return ap.dot(ab) / denom


func _segment_hit(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> Variant:
	var r := Vector2(b.x - a.x, b.z - a.z)
	var s := Vector2(d.x - c.x, d.z - c.z)
	var denom := r.cross(s)
	if absf(denom) < 0.0001:
		return null
	var qp := Vector2(c.x - a.x, c.z - a.z)
	var t := qp.cross(s) / denom
	var u := qp.cross(r) / denom
	if t <= 0.02 or t >= 0.98 or u <= 0.02 or u >= 0.98:
		return null
	var point := Vector3(a.x + r.x * t, GROUND_Y, a.z + r.y * t)
	return {"t": t, "point": point}


func _bezier(a: Vector3, b: Vector3, c: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return a * u * u + b * 2.0 * u * t + c * t * t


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
