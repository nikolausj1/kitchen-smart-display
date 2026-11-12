---
title: "Aquarium scene code and look-development harness"
created: 2026-11-11
modified: 2026-11-11
version: 1.3
author: Claude Opus 5.5 (claude-opus-5-5)
tags: [aquarium, scenekit, apple-tv, look-development, rendering]
---

# Aquarium scene code

The Aquarium Now Playing style (spec: `docs/designs/aquarium.md`) is a life-size planted
tank rendered natively in SceneKit. The Swift in this folder is platform neutral: the tvOS
app compiles it (the app target globs `tvos/Sources`), and the macOS tool
`aquarium-render` (`tvos/Package.swift`) compiles the same files for look development.
AppKit and UIKit only appear behind the `AQColor` / `AQImage` typealiases in
`AquariumPlatform.swift`.

Rendering ideas (water tint by distance, caustics on everything, light shafts, the surface
mirror seen from below, drifting motes, filmic tone mapping) are adapted, with permission,
from the KSK BAITS Bass Aquarium by kskbaits.

## Coordinate system

One scene unit is one centimetre, in true tank coordinates:

| Axis | Meaning | Range |
|------|---------|-------|
| origin | centre of the bottom edge of the front glass's inner face | |
| x | right | -72 ... +72 |
| y | up from the tank floor | 0 ... 81 (water to `tank.waterline`, 77) |
| z | toward the viewer; front glass inner face z = 0 | back glass z = -55 |

- `AquariumScene.waterRoot` holds everything in the water. It scales z by
  `tank.apparentDepthScale` (0.75): seen through a flat front glass from a distance, depth
  looks compressed by 1 / n (n = 1.333). Simulation code works in true cm and never sees
  the scale; just add nodes under `waterRoot`.
- `AquariumScene.airRoot` holds what is seen through air above the water (the light bar,
  the room wall), unscaled. So the back of the tank looks closer below the waterline than
  above it, as in a real tank.
- The camera is fixed on the centre line 350 cm back, about 13.2 degrees vertical field of
  view, so the 144 x 81 front glass exactly fills a 16:9 frame. It never moves.
- `sandHeight(x:z:)` gives the bed height (true cm) for resting things on the sand.

## Files

| File | What it does |
|------|--------------|
| `AquariumScene.swift` | Composes the tank, owns the camera and `update(time:)`, holds the extension slots, `Quality` presets |
| `AquariumExtensionPoints.swift` | `AquariumTankSpec`, `AquariumContext`, the component protocols, `AquariumDisturbance`, placeholder `AquariumConstantFlow` |
| `AquariumRandom.swift` | `AquariumRandom` (seeded SplitMix64, `fork(_:)` per subsystem) and `AQNoise` (CPU value noise / fbm) |
| `AquariumMedium.swift` | The water as a medium: extinction and haze per true cm, applied by a fragment modifier |
| `AquariumCaustics.swift` | 32 seeded capillary-gravity waves on the GPU: the caustic texture (key light gobo, shafts, motes) and the surface slope texture |
| `AquariumLighting.swift` | Directional key with the caustic gobo and soft shadows, the bar's area light, the underwater environment map |
| `AquariumMirror.swift` | Band-cropped planar reflections (surface underside, side panes) via a second `SCNRenderer` |
| `AquariumWater.swift` | The surface seen from below, light shafts, suspended particles |
| `AquariumTank.swift` | Side panes, back film, silicone seams, meniscus, mineral line, room wall, light bar |
| `AquariumSand.swift` | Height-field bed, procedural tileable grain (albedo + normal), detritus, contact darkening, the cross-section at the front glass |
| `AquariumLayout.swift` | `AquariumOptions` (layout A / B, background black / frosted, stone), the authored, seeded compositions |
| `AquariumAssets.swift` | Loads shipped textures from `Resources/Aquarium` (procedural fallbacks if missing) |
| `AquariumGeometryKit.swift` | 3D value noise, Catmull-Rom curves and frames, `AQMesh` (merged mesh with sway attributes) |
| `AquariumHardscapeScape.swift` | `AquariumScape`: spiderwood, rock group and cave, SDF, landing spots, moss and anubias spots |
| `AquariumPlantBed.swift` | `AquariumPlantBed`: every species as one merged mesh, cover points, drifting floaters |
| `AquariumFlow.swift` | `AquariumFilterFlow`: outflow jet, circulation cell, intake, gusts, turbulence (Swift and Metal) |
| `AquariumEquipment.swift` | Lily pipe, intake, heater, airstone and bubble column (`airPumpOn`), thermometer |
| `AquariumShaders.swift` | All shader modifiers and the compute kernel source (compiled at runtime) |
| `Sleeve/` | The album sleeve drop (see "The sleeve drop" below) |

## Extension points

Set these on `AquariumScene` before the first update; each lives in its own file.

| Slot | Protocol | Notes |
|------|----------|-------|
| `hardscape` | `AquariumHardscape` | Driftwood, rock group, cave; `distance(to:)` for avoidance and landing. Default: `AquariumScape` |
| `plants` | `AquariumPlants` | Stems, swords, carpet, moss, floaters; `coverPoints` for hiding |
| `flowField` | `AquariumFlowField` | `flow(at:time:)` in cm/s; must be cheap. Default `AquariumConstantFlow` |
| `addAnimals(_:)` | `AquariumAnimals` | One component per species or group |
| `sleeve` | `AquariumSleeve` | Raises startles with `disturb(_:)` |
| `disturbances` | `AquariumDisturbance` | Position, strength, time; kept 90 s |

With `options.scape` on (the default) the scene installs the aquascape itself: `scene.scape`
(`AquariumScape`, also `hardscape`), `scene.plantBed` (also `plants`), `scene.flowField`
(`AquariumFilterFlow`) and `scene.equipment` (`airPumpOn`, the play state). Layout and backdrop are
build options: `AquariumScene(device:..., options: AquariumOptions())` with `.layout = .a | .b`,
`.background = .black | .frosted`, `.stone = .dragon | .seiryu` (default dragon for A, seiryu for B).

### Hardscape API (for sleeves and fish)

- `distance(to:)`: signed distance in cm, positive outside, trilinear from a 1.5 cm grid baked at build
  (cheap, every fish every frame). `exactDistance(to:)` evaluates the live capsules and rock radial
  tables (contact tests). `normal(at:)`: SDF gradient.
- `landingSpots: [AquariumLandingSpot]`, resolved at build against the real geometry by tipping a 31.4 cm
  sleeve back from upright until it touches: `name`, `kind` (`.leanOnRock`, `.leanOnWood`, `.woodFork`,
  `.openSand`), `base` (middle of the bottom edge), `yaw` (face normal about +y, 0 = front glass),
  `faceNormal`, `leanAngle` (degrees from horizontal, 0 = flat), `support` and `supportNormal` (the
  touching point), `surface` ("rock 4", "wood 3", "sand"). Layout A: "lean on rock", "lean on wood",
  "wedge in the wood fork", "open sand"; layout B adds "open sand right".
- `cave`: mouth (on the sand), inside point, width and height (about 13 x 10 cm, the crayfish den).

### Flow field API

`AquariumFilterFlow.flow(at:time:)` in cm/s (true cm). Tunables: `outflow`, `outflowDirection`,
`outflowSpeed` (16), `jetWidth`, `intake`, `intakeStrength`, `circulation` (2.6), `turbulence` (0.9),
`strength` (0 stops the filter; volume could drive it). The GPU copy (`metalSource(tank:)`, uniforms
`aq_flowA...D` from `setUniforms(on:time:)`) is the same maths; plants sample it per vertex.

Every component gets an `AquariumContext` (time, dt, tank, flow, disturbances, sand height).
Updates must be deterministic: functions of (seed, time), or state integrated with fixed
steps; never the wall clock or unseeded randomness. Use `scene.random.fork("name")`.

Rules for new materials and nodes:

- Call `scene.applyWater(to:)` on every opaque material under water (tint and haze).
- The mirrors render only nodes in `AquariumScene.reflectedCategory`. Components get it when
  attached; call `scene.markReflected(_:)` for nodes added later.
- Do not put a fragment shader modifier on an `SCNFloor` (it switches the reflection off),
  and do not declare the same `#pragma arguments` name in two entry points of one material
  (SceneKit fails to compile it and draws magenta).
- Multi-line Swift string literals drop their final newline: join shader pieces with "\n".

## Building and running the render tool

```sh
swift build -c release --package-path tvos --scratch-path /tmp/smartdisplay-aquarium-spm
R=/tmp/smartdisplay-aquarium-spm/release/aquarium-render

$R --still 5 --out tank.png                                 # 3840x2160 PNG
$R --still 20 --out tank.png --size 1920x1080 --seed 7
$R --clip 0 12 --fps 30 --size 1920x1080 --out clip.mp4     # frames + ffmpeg (libx264, crf 20)
```

Options: `--waterline <cm>`, `--quality mac|tv`, `--aa 1|4`, `--crf N`, `--keep-frames <dir>`,
`--layout A|B`, `--background black|frosted`, `--stone dragon|seiryu`, `--bare` (no aquascape).
`AQ_STATS=1` prints triangles and draw calls; `AQ_PUMP_OFF=t` switches the air pump off at scene time t.
Debug environment: `AQ_OFF=shafts,particles,mirrors,surface,gobo,ao,dof` switches effects off,
`AQ_BENCH=N` averages N frames for timing, `AQ_DUMP_CAUSTIC=file.png` writes the caustic
texture, `AQ_EXP=...` holds ad hoc experiments (see `main.swift`).

It runs headless (SCNRenderer on the default Metal device, no window). Keep the scratch path
outside the synced tree. The tvOS side builds with the usual `xcodegen generate` and
`xcodebuild ... -sdk appletvsimulator`.

## Render times (M1 Pro, macOS)

| Case | Time |
|------|------|
| 4K still, 4x MSAA, all effects (render + readback) | about 45 to 55 ms |
| same, without mirrors, surface mirror, shafts, AO, DOF | about 27 ms |
| 4K frame in a clip, including PNG encode | 0.29 s |
| 1080p clip frame, including PNG encode | 0.09 s |
| scene build (textures, pipelines) | 0.2 to 0.9 s |

Effect costs measured by switching each off (4K, noisy): shafts about 9 ms (ten full-height
additive sheets: fill rate), SSAO about 5 ms, the two side mirrors about 3 ms, depth of field
about 3 ms, the surface mirror about 2 ms, caustic compute plus gobo about 1 ms, particles about
1 ms. For the A15 (`Quality.appleTV`): fewer shaft sheets or a half-resolution pass, SSAO and
DOF off, mirrors refreshed every other frame at half width, 512 caustic texture, and probably
a render scale below native 4K. Measure on the device early in Phase 1.

## Aquascape cost (M1 Pro, 4K, 4x MSAA, everything on, layout A)

| | |
|---|---|
| triangles | 1.63 M (plants 1.14 M, hardscape 0.41 M, equipment 4 k); `--quality tv` (plant density 0.5): 1.14 M |
| draw calls | 53 main pass, +21 shadow, +42 per mirror pass (3 mirrors) |
| frame | about 65 ms per 4K snapshot incl. readback and the CPU bubble and mote sims, vs about 48 ms for the bare tank; 36 ms at 1080p |
| build | hardscape 0.3 s (incl. SDF bake), plants 0.25 to 0.45 s |

Plants sway in the vertex shader; each species is one merged mesh (one draw call). For the A15 the
first levers are rock detail (level 6 icospheres are 82 k triangles each), plant density, and leaving
plants out of the mirror passes.

## Known limits

- The sand grain texture is generated on the CPU at scene build (1024 x 1024 Voronoi): fast in
  release, slow in a debug build. Bake it to `tvos/Resources/Aquarium/` if startup matters.
- Motes, bubbles and floaters are simulated on the CPU in fixed steps from t = 0; a still at a late time
  re-simulates from the start (cheap), a backwards seek resets.
- Bubble, mote and floater geometry is rebuilt per frame (small); move to MTLBuffer-backed sources if it
  shows up on the device.
- The mirror passes render inside `update(time:)`; in the app call it from the SCNView
  delegate's update callback on the render thread.

## The sleeve drop (`Sleeve/`)

`AquariumSleeveDrop` (an `AquariumSleeve`) drops the song's 12 inch sleeve into the tank: `drop(track, at:, arrival:)`
schedules one (art prepared at once), `place(track)` puts one at rest with no drop (first appearance). Arrivals
`lean`, `stack` (up to three, like a crate) and `knock` (the old sleeve pivots over its lower corner and falls flat
to the side, is buried by silt and removed), chosen by the track hash when not forced. Since the integration
(branch `aq/integrate`) it lands on the real hardscape: `AquariumScape` adopts `AquariumSleeveLandingSpots` and
hands over its resolved spots; a bare tank (`--bare`) gets `AquariumOpenSandGround` (sand only).

| File | What it does |
|------|--------------|
| `AquariumSleeveLanding.swift` | `AquariumLandingSpot` (the one spot type: radians, `AquariumLandingKind`), `AquariumSleeveLandingSpots`, `AquariumSleeveGround`, `AquariumOpenSandGround` for a bare tank |
| `AquariumSleevePhysics.swift` | Falling-plate dynamics (Kirchhoff added mass, anisotropic drag, lift, rotational lift, centre of pressure), contacts, sleep, resting-pose solver |
| `AquariumSleeveDrop.swift` | The component: release planning by exact prediction, glide steering, entry, landing, knock, burial, events, sand dents |
| `AquariumSleeveModel.swift` | Mesh (rounded worn edges, warp), cover / back / rim / shrink-wrap textures, materials |
| `AquariumSleeveSticker.swift` | The hype sticker: four styles, fitted title, die-cut geometry |
| `AquariumSleeveParticles.swift` | Bubbles, grains, detritus (sprites) and the silt cloud (raymarched volume puffs), via SCNProgram |
| `AquariumSleeveShaders.swift` | Metal library for the particle programs; modifiers for the sleeve and the dented sand |

Foundation hooks it uses: `AquariumCaustics.ripples` (rings in the caustics and surface normals),
`AquariumSand.heightOffset` (dents), `AquariumScene.movingObstacles` (it publishes every sleeve in the water as
a box each update, before the animals move: the fish avoid them and the puffer inspects new ones),
`AquariumScene.sleeveCategory` and `AquariumLighting.keyClean`.

How it looks and behaves since the integration:

- **Lit by a gobo-free key.** A directional gobo is constant down a steep face, so on a near-vertical card it
  laid straight streaks into the specular that no surface modifier can remove. The sleeves (category
  `AquariumScene.sleeveCategory`, set by `markSleeve`) are lit by `keyClean` (same light, no gobo, its own 2048
  shadow map); the surface modifier adds a soft caustic dapple, decorrelated with height (`sl_causMode` 3).
- **Printed card behind film.** The board is fully rough (a glossier base laid a grey sheen over dark covers);
  the albedo gets a soft shoulder (`x / (1 + 0.62 x)`, a touch more saturation) so a pale cover keeps its art;
  the shrink wrap is a low even clear coat with a few broad, soft wrinkles; the glinting air chips are gone (one
  or two loose pockets at the edges remain, faint).
- **Readable at rest.** `planLean` refuses poses where wood, a twig (exact field) or an anubias sits in front of
  the cover or pokes through it (`coverHidden`), and only falls back to such a pose when no spot has a clean one.
  Plants are not collided: the scape keeps them clear of the landing footprints, and a sword or crypt leaf in
  front may overlap a cover softly.
- **Entry.** Three rings along the edge that hit plus two slower rings (surface mirror and caustics), a burst of
  650 bubbles with a broad spread of sizes (fine ones linger), the trailing cavity's string. The part of the
  sleeve still above the water is a second copy in `airRoot` (true depth, no haze), the water copy clipped at the
  waterline (`sl_clip`).
- **Silt.** The impact sends a low, fast front of flattened puffs rolling along the bed (ellipsoids that round out
  over two seconds, smooth noise first, lobes later); the taller billow is emitted 0.3 to 0.8 s later as the front
  slows. Puffs never cross the glass.
- **Knock.** Free contact simulation could not make the old sleeve fall reliably (bed and support friction held it
  up on some seeds), so its fall is choreographed: an accelerating pivot over its lower corner onto open sand to
  the side, a small bounce, a landing puff; it collides as a static body meanwhile.

Render tool flags: `--drop cover.png@t` (repeat), `--title`, `--artist`, `--arrival lean|stack|knock` (repeat, in order),
`--resting cover.png`, `--sleeve-seed N`, `--sleeve-log`, `--sleeve-check <s>` (physics only, prints outcomes).
Clips now pipe raw frames to ffmpeg (no frame files); stills ending in `.jpg` are JPEG quality 0.92.
Debug environment: `AQ_OFF=silt`, `AQ_SLEEVE_TRACE=1`, `AQ_SLEEVE_PHYS=name=value,...` (tunables),
`AQ_SLEEVE_EXP=nocoat,nopocket,rough1,divideonly,hardcaustic,blinn,lambert`, `AQ_PLACE_AWAKE=1`.

Integration flags: `--fish` repeats for all three species (`--fish tetra:B --fish angelfish:C --fish puffer:D`),
`--cast-scale 1.5` scales the angelfish and the puffer (not the tetras), `--react-check <s>` steps the scene without
rendering and prints once a second how far each species is from the sleeve, and the closest any fish got to wood,
rock or a sleeve. Stills with a drop step the scene at 15 Hz up to the still's time (fish and sleeve interact frame
by frame).

Cost (M1 Pro, 4K, 4x MSAA, real tank layout A): the silt at its peak now adds about 6 to 9 ms (at most 56 puffs, 7
march steps, one noise fetch deep inside; the sleeve branch measured about 25 ms with 66 puffs and 10 steps); the
drop physics is a fixed 600 Hz step, about 0.3 ms per sub-step while in contact; the release planner runs about 0.5
to 1 s of prediction at the moment of the drop (do it when the next track is known, before it starts).

## In the app

Backdrop `FramedBackdrop.aquarium` (raw value 10; 9 is reserved for Music Videos) with the music mat on Framed:
the remote's centre button cycles to it, the Settings row and the hub dashboard list it. Code outside this folder
lives in `tvos/Sources/AquariumApp/` (app only); the one shared piece is `App/AquariumStage.swift`.

| Piece | What it does |
|------|--------------|
| `App/AquariumStage.swift` | `AquariumStage.assemble(device:config:)`: THE scene assembly (layout, black background, cast at 1.5x, sleeve component), with TODOs for the three round 2 hooks (seeded open-sand layouts, `AquariumCast.install`, sleeve scale). The seed is `daySeed()` (20261111): same tank all day. Timing wrappers for the bench |
| `AquariumApp/AquariumView.swift` | `AquariumView` (SwiftUI), `AquariumHost` (owns the `SCNView`, builds once off the main thread, warms the first update there, `prepare`s, then fades in from black), `AquariumDirector` (the SCNView delegate: applies queued commands and calls `update(time:)` on the render thread from a monotonic clock, each step capped at 0.1 s), the HUD |
| `AquariumApp/AquariumModel.swift` | `AquariumModel`: SonosState to commands. New track: art prefetched (1024 px, cap 2 s), skips settle 0.8 s, one drop. Playing: pump on; paused or stopped: pump off; stopped: no drops. First appearance places the current sleeve resting. Commands that queued while the scene built collapse into one `place`. `progress(at:)` is the snail hook. `AquariumDemoSequence`: fake tracks from `Resources/Aquarium/demo` |

Switches (UserDefaults, so `-key value` launch arguments work too): `debug.aquariumHUD YES` (fps, ms per frame,
update ms, render CPU ms, drawable, build report, memory), `debug.aquariumDemo YES` (no Sonos needed;
`debug.aquariumDemoInterval` seconds per track), `debug.aquariumQuality mac`, `debug.aquariumScale 0.5`,
`debug.aquariumFPS 60`, `debug.aquariumAA 2`.

`Quality.appleTV` (round 2): drawable 1920 x 1080 (`renderScale` 0.5; the TV upscales; try 2/3 with
`-debug.aquariumScale 0.667` if the HUD shows headroom), 30 fps, no MSAA, no SSAO or depth of field, 8 shaft
sheets, 240 motes, mirrors 960 wide refreshed every other frame, 512 caustics, half the
plants, key shadow 2048 with 8 taps. `antialiasing`, `renderScale` and `framesPerSecond` are hints the host view
reads. The old preset is `Quality.appleTVRound1` (`--quality tv1` in the bench).

Bench: `aquarium-render --app-bench --quality appletv|tv1|mac --size 2560x1440 [--aa N] [--drop 9] [--still x.jpg
--upscale 3840x2160]` builds exactly what the app builds and prints GPU ms (main pass command buffer), update ms
with its split, SceneKit encode ms, build time and footprint. `AQ_REPEAT=4` keeps the GPU clocked up;
`AQ_AB=1` measures paired main-pass costs of every effect on the live scene; `AQ_STATS=1` adds triangles by
component. The GPU numbers are only meaningful on an otherwise idle Mac (check `ioreg -r -d 1 -c IOAccelerator`
for "Device Utilization").
