class_name TrafficSim
extends RefCounted

## Simple lane traffic. Vehicles follow one lane, keep a gap to the car ahead,
## and take turns through at-grade junctions. Bridge traffic ignores ground
## traffic because the height difference is large.

const CAR_LEN := 4.6
const MAX_SPEED := 13.5
const RAMP_SPEED := 8.5
const MAX_VEHICLES := 28
const SPAWN_EVERY := 0.8
const STOP_GAP := 8.0
const CLEAR_GAP := 6.5
const BLEND_DIST := 5.5

var network: RoadNetwork
var vehicles: Array = []
var playing: bool = false

var _spawn_timer: float = 0.0
var _next_id: int = 1
var _holders: Dictionary = {}
var _rng := RandomNumberGenerator.new()


func setup(road_network: RoadNetwork) -> void:
	network = road_network
	_rng.randomize()
	reset()


func reset() -> void:
	vehicles.clear()
	_holders.clear()
	_spawn_timer = 0.2
	_next_id = 1


func step(dt: float) -> void:
	if network == null or network.lanes.is_empty():
		return
	if playing:
		_spawn_timer -= dt
		if _spawn_timer <= 0.0 and vehicles.size() < MAX_VEHICLES:
			_spawn()
			_spawn_timer = SPAWN_EVERY
	_choose_next_lanes()
	_update_speeds(dt)
	_move(dt)
	_release_finished_holders()


func stats() -> Dictionary:
	var moved := 0.0
	var min_gap := INF
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		moved += float(vehicle.travelled)
	for i in range(vehicles.size()):
		for j in range(i + 1, vehicles.size()):
			var a: Dictionary = vehicles[i]
			var b: Dictionary = vehicles[j]
			var a_pos: Vector3 = a.pos
			var b_pos: Vector3 = b.pos
			if absf(a_pos.y - b_pos.y) > 2.0:
				continue
			min_gap = minf(min_gap, a_pos.distance_to(b_pos))
	return {
		"vehicles": vehicles.size(),
		"travelled": moved,
		"min_gap": min_gap if vehicles.size() >= 2 else INF,
		"lanes": network.lanes.size() if network else 0,
	}


func _spawn() -> void:
	var candidates: Array = []
	for lane_variant in network.lanes:
		var lane: Dictionary = lane_variant
		if float(lane.length) < 12.0:
			continue
		if _lane_clear_at_start(int(lane.id)) and _spawn_point_clear(int(lane.id)):
			candidates.append(lane.id)
	if candidates.is_empty():
		return
	var lane_id: int = candidates[_rng.randi_range(0, candidates.size() - 1)]
	var pose: Dictionary = network.lane_pose(lane_id, 0.4)
	var spawn_pos: Vector3 = pose.pos
	var spawn_tangent: Vector3 = pose.tangent
	vehicles.append({
		"id": _next_id,
		"lane": lane_id,
		"dist": 0.4,
		"speed": 6.0,
		"next_lane": -1,
		"holding": -1,
		"travelled": 0.0,
		"pos": spawn_pos,
		"tangent": spawn_tangent,
		"blend": 0.0,
		"blend_from": spawn_pos,
		"blend_tangent": spawn_tangent,
		"color": Color.from_hsv(_rng.randf(), 0.55, 0.92),
	})
	_next_id += 1


func _spawn_point_clear(lane_id: int) -> bool:
	var pose: Dictionary = network.lane_pose(lane_id, 0.4)
	var pos: Vector3 = pose.pos
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		var other_pos: Vector3 = vehicle.pos
		if absf(other_pos.y - pos.y) <= 2.0 and pos.distance_to(other_pos) < 8.0:
			return false
	return true


func _lane_clear_at_start(lane_id: int) -> bool:
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		if int(vehicle.lane) == lane_id and float(vehicle.dist) < 12.0:
			return false
	return true


func _choose_next_lanes() -> void:
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		if int(vehicle.next_lane) != -1:
			continue
		var lane: Dictionary = network.lanes[int(vehicle.lane)]
		if float(lane.length) - float(vehicle.dist) > 16.0:
			continue
		vehicle.next_lane = _pick_next(lane)


func _pick_next(lane: Dictionary) -> int:
	var options: Array = lane.next
	if options.is_empty():
		return -1
	var best: int = options[0]
	var best_score := -INF
	var pose: Dictionary = network.lane_pose(int(lane.id), float(lane.length))
	var forward: Vector3 = pose.tangent
	for option_variant in options:
		var option_id: int = option_variant
		var option: Dictionary = network.lanes[option_id]
		var out_pose: Dictionary = network.lane_pose(option_id, minf(4.0, float(option.length)))
		var out_tangent: Vector3 = out_pose.tangent
		var score: float = forward.dot(out_tangent) + _rng.randf() * 0.35
		if score > best_score:
			best_score = score
			best = option_id
	# Keep some turning so ramps and the arterial actually get used.
	if options.size() > 1 and _rng.randf() < 0.38:
		return int(options[_rng.randi_range(0, options.size() - 1)])
	return best


func _update_speeds(dt: float) -> void:
	var by_lane := _vehicles_by_lane()
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		var lane: Dictionary = network.lanes[int(vehicle.lane)]
		var limit: float = RAMP_SPEED if bool(lane.oneway) else MAX_SPEED
		var curve: float = network.lane_curvature(int(vehicle.lane), float(vehicle.dist))
		if curve > 0.08:
			limit = minf(limit, lerpf(limit, 5.5, clampf(curve / 0.7, 0.0, 1.0)))
		var target: float = limit
		var remaining: float = float(lane.length) - float(vehicle.dist)

		var leader: Dictionary = _leader(vehicle, by_lane)
		if not leader.is_empty():
			var gap: float = float(leader.gap) - CAR_LEN
			if gap < 1.4:
				target = 0.0
			elif gap < 12.0:
				target = minf(target, float(leader.speed) * clampf(gap / 10.0, 0.0, 1.0))

		if remaining < 16.0 and _needs_control(int(lane.to)):
			target = minf(target, 6.0)
		if _must_yield(vehicle, remaining):
			var stop_at: float = maxf(float(lane.length) - STOP_GAP, float(lane.length) * 0.45)
			if float(vehicle.dist) >= stop_at - 0.4:
				target = 0.0
			else:
				target = minf(target, 3.0)

		var proximity: float = _proximity_limit(vehicle)
		target = minf(target, proximity)
		if _blocked_by_neighbor(vehicle):
			target = 0.0

		var speed: float = vehicle.speed
		if speed < target:
			vehicle.speed = minf(target, speed + 5.5 * dt)
		else:
			vehicle.speed = maxf(target, speed - 11.0 * dt)


func _must_yield(vehicle: Dictionary, remaining: float) -> bool:
	if remaining > STOP_GAP + 1.5:
		return false
	var lane: Dictionary = network.lanes[int(vehicle.lane)]
	var node_id: int = lane.to
	if not _needs_control(node_id):
		return false
	if int(vehicle.holding) == node_id:
		return false
	if _holders.has(node_id) and int(_holders[node_id]) != int(vehicle.id):
		return true
	# Reserve when close enough and the exit lane has room.
	if remaining <= STOP_GAP + 0.8:
		if int(vehicle.next_lane) != -1 and not _exit_clear(int(vehicle.next_lane)):
			return true
		_holders[node_id] = vehicle.id
		vehicle.holding = node_id
		return false
	return false


func _needs_control(node_id: int) -> bool:
	var edges := {}
	for lane_variant in network.lanes:
		var lane: Dictionary = lane_variant
		if int(lane.to) == node_id or int(lane.from) == node_id:
			edges[lane.edge] = true
	# A straight continuation does not stop. Junctions, merges, and ramp ends do.
	return edges.size() != 2


func _exit_clear(lane_id: int) -> bool:
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		if int(vehicle.lane) == lane_id and float(vehicle.dist) < CAR_LEN + 2.0:
			return false
	return true


func _leader(vehicle: Dictionary, by_lane: Dictionary) -> Dictionary:
	var lane: Dictionary = network.lanes[int(vehicle.lane)]
	var best := {}
	var best_gap := INF
	if by_lane.has(vehicle.lane):
		for other_variant in by_lane[vehicle.lane]:
			var other: Dictionary = other_variant
			if int(other.id) == int(vehicle.id):
				continue
			if float(other.dist) > float(vehicle.dist):
				var gap: float = float(other.dist) - float(vehicle.dist)
				if gap < best_gap:
					best_gap = gap
					best = {"gap": gap, "speed": other.speed}
	if int(vehicle.next_lane) != -1 and by_lane.has(vehicle.next_lane):
		var remaining: float = float(lane.length) - float(vehicle.dist)
		for other_variant in by_lane[vehicle.next_lane]:
			var other: Dictionary = other_variant
			var gap: float = remaining + float(other.dist)
			if gap < best_gap:
				best_gap = gap
				best = {"gap": gap, "speed": other.speed}
	return best


func _proximity_limit(vehicle: Dictionary) -> float:
	var limit := MAX_SPEED
	var forward: Vector3 = vehicle.tangent
	var pos: Vector3 = vehicle.pos
	for other_variant in vehicles:
		var other: Dictionary = other_variant
		if int(other.id) == int(vehicle.id):
			continue
		var other_pos: Vector3 = other.pos
		if absf(other_pos.y - pos.y) > 2.0:
			continue
		var rel: Vector3 = other_pos - pos
		var along: float = rel.dot(forward)
		var lateral: float = (rel - forward * along).length()
		if along > -0.4 and along < 8.5 and lateral < 2.3:
			limit = minf(limit, 0.0 if along < 4.6 else float(other.speed) * 0.35)
	return limit


func _blocked_by_neighbor(vehicle: Dictionary) -> bool:
	var pos: Vector3 = vehicle.pos
	for other_variant in vehicles:
		var other: Dictionary = other_variant
		if int(other.id) == int(vehicle.id):
			continue
		var other_pos: Vector3 = other.pos
		if absf(other_pos.y - pos.y) > 2.0:
			continue
		if pos.distance_to(other_pos) < 3.3 and int(vehicle.id) > int(other.id):
			return true
	return false


func _move(dt: float) -> void:
	var finished: Array = []
	var order: Array = vehicles.duplicate()
	order.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return int(a.id) < int(b.id))
	for vehicle_variant in order:
		var vehicle: Dictionary = vehicle_variant
		var lane: Dictionary = network.lanes[int(vehicle.lane)]
		var step_dist: float = float(vehicle.speed) * dt
		var next_lane_id: int = int(vehicle.lane)
		var next_dist: float = float(vehicle.dist) + step_dist
		var leaving := false
		if next_dist >= float(lane.length):
			var overflow: float = next_dist - float(lane.length)
			if int(vehicle.next_lane) == -1:
				vehicle.next_lane = _pick_next(lane)
			if int(vehicle.next_lane) == -1:
				finished.append(vehicle.id)
				continue
			next_lane_id = int(vehicle.next_lane)
			var next_lane: Dictionary = network.lanes[next_lane_id]
			next_dist = clampf(overflow, 0.0, float(next_lane.length))
			leaving = true
		var pose: Dictionary = network.lane_pose(next_lane_id, next_dist)
		var pose_pos: Vector3 = pose.pos
		if _position_blocked(vehicle, pose_pos):
			vehicle.speed = 0.0
			continue
		vehicle.dist = float(vehicle.dist) + step_dist
		vehicle.travelled = float(vehicle.travelled) + step_dist
		if leaving:
			vehicle.blend_from = vehicle.pos
			vehicle.blend_tangent = vehicle.tangent
			vehicle.blend = BLEND_DIST
			vehicle.lane = next_lane_id
			vehicle.next_lane = -1
			vehicle.dist = next_dist
		var pose_tangent: Vector3 = pose.tangent
		var blend: float = float(vehicle.blend)
		if blend > 0.0 and not leaving:
			var t: float = 1.0 - clampf(blend / BLEND_DIST, 0.0, 1.0)
			var from_pos: Vector3 = vehicle.blend_from
			var from_tangent: Vector3 = vehicle.blend_tangent
			pose_pos = from_pos.lerp(pose_pos, t)
			pose_tangent = from_tangent.lerp(pose_tangent, t).normalized()
			vehicle.blend = maxf(blend - step_dist, 0.0)
		elif leaving:
			pose_pos = vehicle.pos
			pose_tangent = vehicle.tangent
		vehicle.pos = pose_pos
		vehicle.tangent = pose_tangent
	if not finished.is_empty():
		vehicles = vehicles.filter(func(v: Dictionary) -> bool: return not finished.has(v.id))


func _position_blocked(vehicle: Dictionary, next_pos: Vector3) -> bool:
	for other_variant in vehicles:
		var other: Dictionary = other_variant
		if int(other.id) == int(vehicle.id):
			continue
		var other_pos: Vector3 = other.pos
		if absf(other_pos.y - next_pos.y) > 2.0:
			continue
		var current_pos: Vector3 = vehicle.pos
		var now_gap := current_pos.distance_to(other_pos)
		var next_gap := next_pos.distance_to(other_pos)
		if next_gap < 3.45 and next_gap <= now_gap + 0.01:
			return true
	return false


func _release_finished_holders() -> void:
	var live := {}
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		live[vehicle.id] = vehicle
		if int(vehicle.holding) == -1:
			continue
		var lane: Dictionary = network.lanes[int(vehicle.lane)]
		if int(lane.from) == int(vehicle.holding) and float(vehicle.dist) >= CLEAR_GAP:
			_holders.erase(vehicle.holding)
			vehicle.holding = -1
		elif int(lane.to) == int(vehicle.holding):
			pass
		elif int(lane.from) != int(vehicle.holding):
			_holders.erase(vehicle.holding)
			vehicle.holding = -1
	var stale: Array = []
	for node_id in _holders.keys():
		if not live.has(_holders[node_id]):
			stale.append(node_id)
	for node_id in stale:
		_holders.erase(node_id)


func _vehicles_by_lane() -> Dictionary:
	var by_lane := {}
	for vehicle_variant in vehicles:
		var vehicle: Dictionary = vehicle_variant
		if not by_lane.has(vehicle.lane):
			by_lane[vehicle.lane] = []
		by_lane[vehicle.lane].append(vehicle)
	return by_lane
