# Traffic Builder

Godot 4 traffic game. The player builds roads and interchanges. This repository currently contains the first playable slice only.

Owner: Daniel Harris

## Open and run

1. Install [Godot 4.8](https://godotengine.org/download/archive/4.8-stable/) or another current Godot 4.x editor.
2. Open the Godot Project Manager and import the folder that contains `project.godot`.
3. Press Play.

The project uses the Compatibility renderer so it can run without a high-end GPU.

## What this slice does

- A small flat 3D map with an orbit, pan, and zoom camera.
- Draw road: drag on the ground. Nearby ends snap together, and a road drawn across another road splits it so the pieces join into one network.
- Place diamond: the one interchange in this slice. Click to set the center, drag to aim the highway, then release. The diamond is a grade-separated crossing: an elevated two-way highway, a ground arterial underneath, and four one-way ramps.
- Play traffic: simple cars spawn, follow lanes, keep a gap from the car ahead, and take turns through junctions. They can drive the player roads and the diamond, including the bridge and ramps.
- The map starts empty and paused so the road layout can be built first.

## Controls

| Action | Control |
| --- | --- |
| Draw a road | Draw road, then left-drag on the map |
| Place the diamond | Place diamond, left-click, drag to aim, release |
| Play or pause traffic | Play traffic, or Space |
| Orbit camera | Right-drag |
| Pan camera | Middle-drag |
| Zoom | Mouse wheel |
| Cancel a drag | Escape |

## Verify

With Godot on the `PATH`:

```bash
godot --headless --path . --script res://tools/slice_check.gd
```

A passing run prints `SLICE_CHECK_OK`.

## Limits

This is not a city simulation. There is no economy, zoning, save system, or multiplayer. Roads are straight segments. Traffic uses lane following and junction yielding, not a full driver model. Only one diamond interchange can be placed; placing another replaces the first. Art is generated meshes and primitives.
