extends SceneTree

## Build the White-Queen review network and save overview + junction close-up PNGs.

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var scene: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(scene)
	if scene.road_root == null:
		scene._ready()
	scene.testing = true
	scene.api_add_road(Vector3(-70, 0, -30), Vector3(-10, 0, -30))
	scene.api_add_road(Vector3(-10, 0, -30), Vector3(-10, 0, 24))
	scene.api_add_road(Vector3(-40, 0, 8), Vector3(30, 0, 8))
	scene.api_add_curve(Vector3(-70, 0, 28), Vector3(-36, 0, 48), Vector3(-62, 0, 46))
	scene.api_add_road(Vector3(-36, 0, 48), Vector3(-10, 0, 24))
	scene.api_place_interchange(Vector3(28, 0, -8), 0.15)
	scene.api_set_playing(true)
	for i in range(120):
		scene.api_step(0.1)

	scene.yaw = 0.85
	scene.pitch = -0.95
	scene.cam_dist = 95.0
	scene.cam_target = Vector3(-5, 0, 5)
	scene.yaw_goal = scene.yaw
	scene.pitch_goal = scene.pitch
	scene.dist_goal = scene.cam_dist
	scene.target_goal = scene.cam_target
	scene._update_camera(1.0)
	for i in range(6):
		await process_frame
	var overview: Image = get_root().get_viewport().get_texture().get_image()
	var overview_path := "user://review_network.png"
	var err := overview.save_png(overview_path)

	# Close-up of the main ground crossing (yaw 0 so diamond stays out of frame).
	scene.cam_target = Vector3(-10, 0, 8)
	scene.target_goal = scene.cam_target
	scene.cam_dist = 38.0
	scene.dist_goal = scene.cam_dist
	scene.yaw = 0.0
	scene.yaw_goal = scene.yaw
	scene.pitch = -1.05
	scene.pitch_goal = scene.pitch
	scene._update_camera(1.0)
	for i in range(6):
		await process_frame
	var closeup: Image = get_root().get_viewport().get_texture().get_image()
	var close_path := "user://review_junction_closeup.png"
	var err2 := closeup.save_png(close_path)

	# Close-up of diamond ramp joins.
	scene.cam_target = Vector3(28, 1.5, -8)
	scene.target_goal = scene.cam_target
	scene.cam_dist = 42.0
	scene.dist_goal = scene.cam_dist
	scene.yaw = 0.4
	scene.yaw_goal = scene.yaw
	scene._update_camera(1.0)
	for i in range(6):
		await process_frame
	var diamond: Image = get_root().get_viewport().get_texture().get_image()
	var diamond_path := "user://review_diamond_closeup.png"
	var err3 := diamond.save_png(diamond_path)

	# Close-up of left curve→road join.
	scene.cam_target = Vector3(-40, 0, 46)
	scene.target_goal = scene.cam_target
	scene.cam_dist = 22.0
	scene.dist_goal = scene.cam_dist
	scene.yaw = -0.35
	scene.yaw_goal = scene.yaw
	scene.pitch = -1.15
	scene.pitch_goal = scene.pitch
	scene._update_camera(1.0)
	for i in range(6):
		await process_frame
	var left: Image = get_root().get_viewport().get_texture().get_image()
	var left_path := "user://review_left_curve.png"
	var err4 := left.save_png(left_path)

	print("CAPTURE_OK ", ProjectSettings.globalize_path(overview_path), " ", err)
	print("CAPTURE_CLOSE ", ProjectSettings.globalize_path(close_path), " ", err2)
	print("CAPTURE_DIAMOND ", ProjectSettings.globalize_path(diamond_path), " ", err3)
	print("CAPTURE_LEFT ", ProjectSettings.globalize_path(left_path), " ", err4)
	quit(0 if err == OK and err2 == OK and err3 == OK and err4 == OK else 1)
