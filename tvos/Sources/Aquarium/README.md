---
title: "Aquarium scene code and look-development harness"
created: 2026-11-11
modified: 2026-11-11
version: 1.5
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
| `AquariumLayout.swift` | `AquariumOptions` (layout A to E, background black / frosted, stone), `AquariumLayoutChoice.random(seed:)`, compositions A and B |
| `AquariumLayoutsMore.swift` | Round 2 compositions C (iwagumi), D (wood arch), E (slope and ledge) |
| `AquariumAssets.swift` | Loads shipped textures from `Resources/Aquarium` (procedural fallbacks if missing) |
| `AquariumGeometryKit.swift` | 3D value noise, Catmull-Rom curves and frames, `AQMesh` (merged mesh with sway attributes) |
| `AquariumHardscapeScape.swift` | `AquariumScape`: spiderwood, rock group and cave, SDF, landing spots, moss and anubias spots |
| `AquariumPlantBed.swift` | `AquariumPlantBed`: every species as one merged mesh, cover points, stem obstacles, drifting floaters; owns the reef |
| `AquariumPlantShaders.swift` | Plant sway (length-tuned, travelling gusts) with the pushers, procedural leaf detail, backlit translucency |
| `AquariumPlantPushers.swift` | The pusher springs (`AquariumPlantInteraction.setPushers`): slots, damped springs, plant-top map |
| `AquariumReef.swift` | `AquariumReef`: hybrid anemones, feather-duster worms, urchins, the starfish; placement, reactions, shaders |
| `AquariumReefMeshes.swift` | `AQReefMeshLibrary` (the generated reef meshes in `Resources/Aquarium/reef/`), the starfish shader and material |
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
build options: `AquariumScene(device:..., options: AquariumOptions())` with `.layout = .a ... .e`,
`.background = .black` (default) `| .frosted`, `.stone = .dragon | .seiryu` (default dragon for A and E, seiryu for B,
C and D). `AquariumLayoutChoice.random(seed:)` picks from `openSandPool` (A, C, D, E: open sand front and centre,
three lean spots); call it per launch or with the day number. B stays selectable, outside the pool.

### Layouts

| Layout | Character | Lean spots (47 cm sleeve) |
|---|---|---|
| A | Spiderwood left, dragon-stone cave group right | wood (left), rock (centre), flank stone (right); the wood fork is gone |
| B | Central island of seiryu and wood, open sand both sides | rock, wood fork (two leans; not in the pool) |
| C | Iwagumi: three seiryu stones in a hairgrass carpet, a sand path up the middle | main stone, centre stone, right stone |
| D | Wood arch over a stone, a stone at each foot, stems framed by the arch | left foot stone, stone under the arch, right foot stone |
| E | Bed banked up to a slab ledge with the cave (back left), a stone spire, a leaning log | spire, centre stone, stone at the log's foot |

Spots in C, D and E are spread left, centre (about 12 cm deeper) and right so three 47 cm sleeves stand at once; the
build warns if two spots' sleeves would cut through each other.

### Hardscape API (for sleeves and fish)

- `distance(to:)`: signed distance in cm, positive outside, trilinear from a 1.5 cm grid baked at build
  (cheap, every fish every frame). `exactDistance(to:)` evaluates the live capsules and rock radial
  tables (contact tests). `normal(at:)`: SDF gradient.
- `landingSpots: [AquariumLandingSpot]`, resolved at build against the real geometry by tipping a 47 cm (1.5x)
  sleeve back from upright until it touches, the base moved until the lean is 70 to 77 degrees and the touch is
  within 26 cm of the bottom edge (so a 31.4 or 41 cm sleeve touches the same point); twigs and anubias are never
  grown in a spot's column, plants keep their reach out of the footprint and the column in front of the cover
  (the carpet runs under it, trimmed to 2 cm): `name`, `kind` (`.leanOnRock`, `.leanOnWood`, `.woodFork`,
  `.openSand`), `base` (middle of the bottom edge), `yaw` (face normal about +y, 0 = front glass),
  `faceNormal`, `leanAngle` (degrees from horizontal, 0 = flat), `support` and `supportNormal` (the
  touching point), `surface` ("rock 4", "wood 3", "sand"). Every layout also has an "open sand" spot (B two).
- `inSleeveVolume(_:margin:)`, `inFrontOfSleeve(_:margin:)`: whether a point is in a resting sleeve's footprint or
  column, or in front of its plane (what plants and decor ask).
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
`--layout random:N` (the seeded pool pick), `--pusher t0,t1,x0,y0,z0,x1,y1,z1,radius` (a synthetic plant pusher on a
straight line, repeatable: the plants part and the reef reacts as they will to fish and sleeves), `--sleeve-side cm`
(the physics sleeve for `--sleeve-check`: 31.4 today, 41 is 1.3x, 47 is 1.5x).
`AQ_STATS=1` prints triangles and draw calls; `AQ_PUMP_OFF=t` switches the air pump off at scene time t;
`AQ_PUSH_DEBUG=1` prints the first pusher slot each frame.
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

## Aquascape cost (M1 Pro, 4K, 4x MSAA, everything on, no fish)

| Layout | Triangles | Main-pass draw calls | Reef |
|---|---|---|---|
| A | 1.77 M (Phase 0: 1.64 M; reef 85 k, hardscape 0.41 M) | 62 (+29 shadow, +51 per mirror pass) | 2 anemones, 6 worms |
| B | 1.71 M | 56 | 2 anemones, 1 worm |
| C | 1.62 M (`--quality tv`: 1.11 M) | 54 | 4 anemones (140 k) |
| D | 1.24 M | 62 | 2 anemones, 7 worms, urchin |
| E | 1.35 M | 61 | 3 anemones, 5 worms |

The round 2 additions cost at most 8 percent more triangles (layout A; the anemone mops are most of it, about 35 k
each, halved at TV density); the new layouts are lighter than A (fewer
level 6 stones, less wood). Frame times could not be measured cleanly in round 2 (three other workers were rendering
on the same GPU); the minimum of four interleaved 10-frame runs was 174 ms for A against 191 ms for the Phase 0
build in the same conditions, 100 to 126 ms for C, D and E, 102 ms for C at `--quality tv`: no measurable regression,
but repeat on a quiet machine. Plant build 0.2 to 0.3 s (it was quadratic in the number of instances: 2.8 s for C's
carpet before the fix). TV levers added: `Quality.plantPushers` (slots in the plant shader), `Quality.reefDensity`.

Plants sway in the vertex shader; each species is one merged mesh (one draw call). For the A15 the
first levers are rock detail (level 6 icospheres are 82 k triangles each), plant density, and leaving
plants out of the mirror passes.

## Plants that react, and the living decor (round 2)

- **Pushers.** `AquariumScene.plantPushers` (fish, sleeves) reach `AquariumPlantBed.setPushers` each frame.
  `AquariumPlantPushers` keeps up to `Quality.plantPushers` slots (8 mac, 4 TV), each two damped springs: how far
  the leaves are held aside (in fast, nearly critically damped; out slow and underdamped, so they swing back past
  rest once) and a drag along the body's motion (a fast pass flicks them). Only pushers among plants count (a 3 cm
  map of plant tops); the biggest and fastest win the slots. The plant vertex shader bends every vertex near a
  slot away from it, mostly sideways and up or down (what the viewer sees), capped at 14 cm.
- **Stem obstacles.** `stemObstacles`: every stem clump (softness 0.35), ribbon clump (0.85), sword (0.6), crypt
  (0.7), and the reef animals (anemones 0.2, worms 0.3, urchins 0).
- **Leaf detail.** `AQPlantShaders`: the ribbons, stem leaves and carpet carry their uv into a surface modifier
  (veins, a lighter midrib, mottling, a varying wet roughness; damaged ribbons, `uv.x >= 2`, get algae blotches and
  dark pinhole spots). Only the scanned leaves keep a discard (alpha cut): a discard switches off early depth
  rejection for the whole mesh.
- **The reef** (`AquariumReef`, owned by the plant bed, `Quality.reefDensity` 1 mac, 0.75 TV): one node and draw call
  per animal (about 7 to 12 per layout), placed from `AquariumScape.rockAnchors`, never in front of a resting
  sleeve (`inFrontOfSleeve`) or in the cave mouth. Since round 3 (`AquariumReefMeshes.swift`):
  - **Anemones** (`addAnemone`, styles `bta_rose`, `bta_green`, `magnifica`): 17 to 25 cm across, two to four per
    layout. Seats: rock facing up and toward the room, the crown in the camera's line of sight (a march through the
    baked hardscape field from the crown to the camera; z is divided by `apparentDepthScale` for the camera's true
    position), behind a resting cover only as a last choice, settled 0.6 to 3.6 cm into the seat until rock or sand
    closes round the column on eight of ten sides. Hybrid: the bubble tips' column is the generated mesh
    (`AQReefMeshLibrary`, cut at the disc by `pack_reef_assets.py`, narrowed a fifth); the oral disc and the 135 to
    150 tentacles are procedural (8 sides, six rings and a rounded cap, S-curve, bulbs, a bias toward world up so a
    tilted disc still opens upward); the procedural parts sample the white strip (u > 0.925) of the baked texture
    and carry their colour per vertex, so one material. The magnificent's column is procedural (red). Retraction
    (`mesh` flag): target `min(1, memory * 2.2)`, in at rate 5.5, out at `openK` 0.22 to 0.3 (about 8 to 12 s).
  - **Starfish** (`addMeshStarfish`, `AquariumReef.starfishEnabled`): the generated mesh, 11 to 13 cm, on a stone face
    turned toward the room (flat to 1.3 cm on a 4.5 cm ring, stone under the ring), draped per vertex column onto the
    stone at build, about a 30 percent roll per layout; `update` moves it on a slow Lissajous (1.2 cm, periods four to
    six minutes) and turns it a little; `AQReefMeshShaders` lifts the arm tips in turn.
  - **Worms and urchins** as before (worm tubes darker and papery since round 3).
  Reactions integrate at 30 Hz from `AquariumContext.disturbances` (arriving at 2 m/s plus a per-animal latency of 0.03
  to 0.28 s) and the pushers; a backwards seek replays from t = 0. Geometry shader uniforms: `aq_state` (retraction,
  time, phase, breathing rate), `aq_flowL` (local flow), `aq_mouth` (worms), `aq_toward` (urchins), `aq_shape`
  (starfish). `AQ_REEF_LOG=1` prints each animal, where it sits on the frame (for `--zoom`), the seat funnels and the
  starfish roll; `AQ_REEF_ANEMONE=procedural` builds every anemone without the generated column (the comparison).
  Gotcha: SceneKit pastes the surface and fragment modifier bodies into one function, so a local name declared in
  both (`sat` here) fails to compile and the material draws magenta; prefix the surface's locals.

### Reef cost (round 3, M1 Pro, 4K, `AQ_STATS=1`)

| Layout | Reef before (tris, animals) | Reef after, mac | Reef after, `--quality tv` | Main-pass draws after (before) |
|---|---|---|---|---|
| A | 85 k, 2 anemones 6 worms | 52 k, 3 anemones 6 worms | 29 k, 2 anemones 4 worms 2 urchins | 63 (62) |
| C | 140 k, 4 anemones | 54 k, 3 anemones 7 worms 2 urchins | 30 k | 62 (54) |
| D | 80 k, 2 anemones 7 worms urchin | 53 k, 3 anemones 7 worms | 30 k | 62 (62) |
| E | 121 k, 3 anemones 5 worms | 43 k, 2 anemones 8 worms urchin starfish | 28 k | 65 (61) |

An anemone is about 15 to 17 k triangles on the Mac and 11 to 13 k at TV density (the column 1 to 2 k), the starfish
5 k; every animal one draw call (plus its shadow and mirror passes). Shipped reef assets 3.6 MB (two columns and the
starfish: mesh, 1024 albedo, normal and roughness each).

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
