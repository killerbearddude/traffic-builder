# Traffic Builder

Godot 4 road and traffic builder. This repository contains a playable builder slice, not a full city game.

Owner: Daniel Harris

## Open and run

1. Install [Godot 4.8](https://godotengine.org/download/archive/4.8-stable/) or another current Godot 4.x editor.
2. Open the Godot Project Manager and import the folder that contains `project.godot`.
3. Press Play.

The project uses the Compatibility renderer so it can run without a high-end GPU.

## What this slice does

- A small flat 3D map with a smoothed orbit, pan, and zoom camera.
- Draw road: click or drag to set the start and end, then move the mouse to curve the road and click to build. A preview stays up until the road is committed. Ends snap to existing roads and nodes, and a road drawn across another road splits it so the network stays connected.
- Roads have shoulders, lane width, edge lines, and a dashed center line. Junctions get a simple paved pad where three or more roads meet.
- Place diamond: the one interchange in this slice. Click to set the center, drag to aim the highway, then release. The diamond is grade-separated: an elevated two-way highway, a ground arterial underneath, and four curved one-way ramps. Highway ends slope down so player roads can snap on.
- Play traffic: cars follow lanes and curves, keep spacing, slow for turns and junctions, and use the ramps and bridge.
- Delete road: click a road to remove that segment. Clicking any diamond piece removes the whole interchange. Undo brings it back.
- Save and Load store the road layout so a built network can be restored later.
- Undo removes the last build, delete, or load change.

## Controls

| Action | Control |
| --- | --- |
| Draw a curved road | Draw road, click or drag the ends, move to curve, click to build |
| Place the diamond | Place diamond, left-click, drag to aim, release |
| Delete a road | Delete road, then click the road (or Delete/Backspace after selecting) |
| Save layout | Save, or Ctrl+S |
| Load layout | Load, or Ctrl+O |
| Undo | Undo, or Ctrl+Z |
| Play or pause traffic | Play traffic, or Space |
| Orbit camera | Right-drag |
| Pan camera | Middle-drag |
| Zoom | Mouse wheel |
| Cancel a draw | Escape |

## Verify

With Godot on the `PATH`:

```bash
godot --headless --path . --script res://tools/slice_check.gd
```

A passing run prints `SLICE_CHECK_OK`.

## Limits

This is not a city simulation. There is no economy, zoning, or multiplayer. Curves are single bends, not freeform splines. Junctions use a paved pad rather than modeled curb returns. Traffic follows lanes and yields at junctions; it is not a full driver model. Only one diamond interchange can be placed; placing another replaces the first. Layout save/load covers the road network, not a full city save. Art is generated meshes.
