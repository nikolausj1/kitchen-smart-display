---
title: "Aquarium scene code and look-development harness"
created: 2026-11-11
modified: 2026-11-12
version: 2.7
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
| `AquariumReef.swift` | `AquariumReef`: placement, reactions, feather-duster worms, urchins, the starfish; the reef geometry shader |
| `AquariumAnemone.swift` | The procedural anemones (four species), their tissue surface and translucency fragment shaders |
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
  per animal (about 7 to 13 per layout), placed from `AquariumScape.rockAnchors`, never in front of a resting
  sleeve (`inFrontOfSleeve`) or in the cave mouth. Round 3 rebuilt the anemones, the urchin and the feather dusters
  against reef-tank photographs (`art-src/aquarium/reference/anemone/`, gitignored):
  - **Anemones** (`AquariumAnemone.swift`, `addAnemone`; species `bta_rose`, `bta_green`, `magnifica`, `sebae`):
    fully procedural (the generated columns are gone from the bundle). Bubble tips 17 to 22 cm, magnificent 21 to
    25 cm, two or three per layout (TV two). Dense crowns: 170 to 340 tentacles for a 20 cm crown (scaled by disc
    area and density), roots over the whole disc, the outer ones arching over the rim so neither the disc edge nor
    gaps show, dark toward the roots. No two tentacles alike (length, thickness, lean, curve, inflation); bubble tips
    have a true sphere bulb where the stalk widens into it, under a small nipple of another colour, with about 15
    percent bulbless fingers; the magnificent is a folded carpet of short blunt fingers over an undulating disc margin
    and a magenta column; sebae taper with violet tips over an orange column. Smooth tubes (10 sides mac, 7 TV; 9 to
    17 rings) with analytic normals from the radius profile and hemisphere caps; a knobbly column, a disc with
    radial lines and a lipped mouth. Tissue (`AQAnemoneShaders`, round 3b, judged against the photos as frosted
    glass, not rubber): the surface modifier bends the lighting normal toward the viewer (wrap lighting, no
    terminator) and keeps the true normal in `clearCoatNormal` for the fragment's rim and transmission; a paler
    core face on, saturation rising toward the silhouette, a thin crisp outline, fluorescence (emission in the
    tissue colour, independent of the light; `glow` per species, tuned against the sand under the key light),
    far-side transmission, fine pale speckle, a white-hot nipple on bubble tips (`aq_tipHot`), no specular except
    one soft sheen from a weak clear coat. Translucent shells (Mac preset, `AquariumReef.anemoneShells`,
    `AQ_REEF_SHELLS=0` off): each tentacle is an opaque core at 0.62 of the radius plus an outer shell drawn in a
    second geometry (one more draw call per anemone, alpha blend, no depth writes, rendering order 10) whose alpha
    is 0.3 face on and 0.9 at the silhouette, so the deeper core and the tentacles behind show through, softened.
    The shell is not in the mirror passes (category 1 only). The TV preset draws the opaque tube only. Bubble tips
    are a mop: roots from a tenth of the disc, inner tentacles standing, outer ones radiating out to near
    horizontal, bulbs 2.1 to 2.6 times the stalk on short stalks.
  - **Anemone motion** (`AQReefShaders.geometry`, kind 0, all in the vertex shader): the crown leans downstream in
    the local flow (`aq_flowL`) and waves run through the whole crown along the flow; each tentacle lags root to tip
    with a beat of its own, the tips hook now and then, the length is kept as they bend; the nearest pusher within
    reach (`aq_push`: local position and radius, picked on the CPU per anemone) bends them away.
  - **Closing**: a hard stimulus (a landing close by, stimulus over 0.45) shuts the anemone in about a second and
    holds it shut 2 to 4 s; a light one is a flinch. Each tentacle has its own threshold, so they go in unevenly:
    they shorten to nubs, deflate and stand out of a knobbly ball that the column and disc fold into (`aq_mouth`
    carries the disc radius and height for the ball). Reopening (`openK` 0.13 to 0.19) runs from the highest
    thresholds down: a few tentacles first, all out after 10 to 20 s.
  - **Seats**: low to mid rock facing up and toward the room, crown and disc in the camera's line of sight (a march
    through the baked hardscape field), settled into the seat until rock or sand closes round the column (on sand
    5 percent of D deeper, so no column band shows). With one sleeve in the tank at a time, the seats are chosen so
    that no landing spot's resting sleeve hides more than one anemone (per-spot sight lines to the couch); a third
    anemone is added only when it shares no spot with another. The spots are read from `landingSpots`, so new spots
    are honoured automatically.
  - **Urchin** (`addUrchin`): a banded long-spine urchin, 120 to 140 fine banded spines (crisp bands from paired
    rings), short low down, each swaying at its own rate and all leaning toward a disturbance (`aq_toward`), tube
    feet between them, a dark tubercled test with paler ambulacral rows.
  - **Feather dusters** (`addWorm`): a dense funnel of 60 to 80 radioles in two half crowns curling out at the tips,
    colour rings across the crown (`aq_wband`, `aq_wbandN` in the surface shader), fine pinnules (alpha cut), on a
    slim papery tube; they snap shut into the tube and creep back out.
  - **Starfish** (`addMeshStarfish`, `AquariumReef.starfishEnabled`): the generated mesh, 11 to 13 cm, on a stone face
    turned toward the room, draped per vertex column, in about 30 percent of layouts; matte, warmer skin since round
    3; a slow Lissajous creep and arm tips lifting in turn (`AQReefMeshShaders`).
  - **Zoanthids** (`AquariumReefZoanthids.swift`, experiment, off: `AquariumReef.zoanthidsEnabled`, `AQ_REEF_ZOAS=1`): a
    colony of button polyps that pinch shut and reopen slowly. Not in the default tank: the faces read as cartoon
    discs and the polyps stand on the rock without the connecting mat.
  - **Plant pusher cap** (round 3b, in `AQPlantShaders.geometry` and `AquariumPlantPushers`): with the 1.8x cast the
    pushers bent ribbons into hoops and folded short stems flat. The push on a vertex is now capped at
    `min(8, 0.55 * L)` cm (L: its distance up the blade from the root), the slot's spring amount is clamped to
    -0.35 ... 1.05 before use (the release overshoot), and the drag target is at most 5 cm.
  Reactions integrate at 30 Hz from `AquariumContext.disturbances` (arriving at 2 m/s plus a per-animal latency of 0.03
  to 0.28 s) and the pushers; a backwards seek replays from t = 0.
  Look development: `AQ_REEF_LOG=1` prints each animal, where it sits on the frame, the seat funnel, how many seats
  each count of spots would hide and the pass each anemone was placed in; `AQ_REEF_SPECIES=bta_rose,sebae` forces the
  species in seat order; `--zoom anemoneN,s` (also `urchinN`, `wormN`, `starfishN`) crops on a creature (add
  `AQ_OFF=dof` for a sharp close-up); `AQ_Q=reefDensity=0` in `--app-bench` measures the reef's cost.
  Gotcha: SceneKit pastes the surface and fragment modifier bodies into one function, so a local name declared in
  both fails to compile and the material draws magenta; prefix the surface's locals (`an...`, `rm...`).

### Reef cost (round 3, M1 Pro)

| Layout | Round 2 reef (tris, animals) | Round 3 mac | Round 3 `--quality tv` |
|---|---|---|---|
| A | 52 k, 3 anemones 6 worms | 174 k, 3 anemones 7 worms | 62 k, 2 anemones 4 worms 2 urchins starfish |
| C | 54 k, 3 anemones 7 worms 2 urchins | 118 k, 2 anemones 9 worms 2 urchins | 66 k |
| D | 53 k, 3 anemones 7 worms | 130 k, 2 anemones 8 worms 2 urchins | 73 k |
| E | 43 k, 2 anemones 8 worms urchin starfish | 136 k, 2 anemones 9 worms 2 urchins | 63 k |

(Counts with `--cast`, the 47 cm sleeve's spots.) An anemone is 30 to 60 k triangles on the Mac and 12 to 25 k at TV
density, an urchin about 10 k, a feather duster 1.5 to 2.5 k. Still one draw call per animal. GPU, `--app-bench`
Apple TV preset at 1080p with the heavy effects off for a lower noise floor (`AQ_OFF=shafts,particles,mirrors,gobo,
surface,bloom --nofish`), reef on minus reef off, p50 of three interleaved runs: about 0.3 to 0.5 ms (round 2's reef
0.2 to 0.3 ms in the same runs); in the full TV preset the difference is inside the noise (plus or minus 0.5 ms). The
reef's CPU (its share of the plants update) is about 0.05 ms, unchanged. Measured while three other workers rendered
on the same machine (load averages 60 to 450): repeat on a quiet machine. Shipped reef assets 1.0 MB (the starfish
only; was 3.6 MB).

## Round 2 integration (one scene, cost)

- **One assembly.** `App/AquariumStage.assemble(device:tank:config:)` builds the product scene: the layout picked by
  `AquariumLayoutChoice.random(seed:)` over the open-sand pool (`AquariumStageConfig.layoutSeed`, default the scene
  seed; the app passes the day), black, `AquariumOptions.sleeveScale` (1.3) for the scape and the sleeve alike,
  `AquariumCast.install(scale: 1.5)` and the sleeve drop. The app, `--app-bench` and the render tool's `--cast` all go
  through it; without `--layout` the render tool uses the same seeded pick.
- **Live mode** (`AquariumStageConfig.live`, the app): `AquariumScene.live` plus `liveCommandQueue` (the SCNView's
  queue, set from the render callback): the caustic compute and the mirror passes are queued ahead of the frame instead
  of waiting for the GPU; the sleeve prepares and plans off the render thread (see the sleeve section); at build every
  material is compiled for the mirror renderers (`AquariumScene.prepare`). Offline everything waits, deterministic.
- **Mirrors** refresh staggered (`refreshPhase`): the surface on one frame, the side panes on the other.
- **FXAA** (`AquariumFXAA`, an `SCNTechnique` with runtime Metal): the TV preset's `Quality.fxaa` hint; the app puts it
  on the view when there is no MSAA. +0.4 ms at 1080p against +1.1 ms for MSAA 2x (M1 Pro).
- **Profiler.** `AQ_STATS=1` times every part of `update(time:)` (`AquariumScene.profileReport`, `worstReport`); the
  render tool prints it after stills and clips, the bench prints the worst single update with its parts.

Update cost on the M1 Pro (quiet machine):

| | update | where it goes |
|---|---|---|
| render tool, Mac quality 4K, at rest (offline, waits for the GPU) | 18.7 ms | caustics 6.7 and mirrors 9.6 (both GPU waits), plants and reef 0.5, fish 0.7, commit 0.9, sleeve 0.1, water 0.1 |
| the same during a fall | 28.7 ms | caustics 11.4, mirrors 10.3 (waits), sleeve 4.6 (600 Hz plate), the rest as above |
| app bench, TV preset 1080p, live, no drop | 4.6 ms mean | caustics compute 2.0, fish 0.75, plants 0.36, the rest 1.5; worst frame 6 to 14 ms when the side mirrors encode |
| app bench, TV preset 1080p, live, during a drop | 5.1 to 5.4 ms mean | worst single update 11 to 15 ms at the landing (contact physics about 6 ms plus a mirror encode); before: 1.2 s inside the update and 0.25 s in `drop()` |

GPU main pass, TV preset: 5.3 ms at 1080p (5.5 during a drop), 7.3 ms at 1440p (7.6); SceneKit encode 5.2 to 6.4 ms.
The tetras are 108k triangles and 75 of the 157 draw calls (three elements per fish); fish CPU is 0.75 ms.

## Round 3 integration (one tank, the frame governor)

- **Sleeves versus animals.** `AquariumMovingObstacle.animal` marks an animal's box (the crayfish, through
  `AquariumScene.animalObstacles`). `AquariumScene.sleeveObstacles` is `movingObstacles` without them, refreshed right
  after the sleeve's update. Everything that means "the album" reads it: the puffer (inspection, territories, album
  rule, path grid), the pleco (cover outlines, stations), the crayfish's own sleeve tests, the render tool's checks.
  Plain steering (`FishAvoidance`, the corydoras) still reads `movingObstacles`, so fish swim round the crayfish.
- **`FishSociety.bottom`**: the crayfish publishes its body each update, so it counts among the big bodies the tetras
  give room to, and its threat display also faces the gouramis.
- **The haul against the real sleeve.** The render tool hands the crayfish the real `AquariumSleeveDrop` hauling (the
  mock only with `--mock-retired-sleeve`). Integration rules: the destination is never toward the album on show (the
  newest sleeve that is not the retired one: never closer to it, never across it), else the crayfish leaves the board
  to bury. While it drags, eight points round the towed board are checked against the hardscape; a rim point that was
  clear when it took hold and runs into stone makes it let go (the dragged board does not collide). A drag to a tank end
  passes `outOfView: false` (a 47 cm board at the end glass is still in view; it buries there). With one album in view
  the haul is rare: in 26 seeded runs over A, C, D, E (sleeve seeds 1 to 8) none passed the rule (the end away from the album is too close to
  stand in, or a stone is in the way). `AQ_HAUL_ANY_WAY=1` skips the rule, for filming the haul only.
- **Flee on E.** Two wedges on the way home and the crayfish hides where it is (the slope to E's ledge den held it,
  backing off every 2 s for up to 22 s).
- **The snail** crawls 2.4 cm above the sand line (was 3.6), so less of a resting cover's lower edge is behind it.
- **`--app-bench --layout A..E`** benches one layout instead of the seeded pick.
- **Crayfish and the album.** Forage goals are never in front of the album on show (out past the art's edge first; a
  far goal from a cramped corner instead of picking on one spot for minutes). `--react-check` prints an
  `album (bottom and glass)` line: seconds per minute the crayfish, the pleco and the snail sit in front of the art
  (crayfish 0 on A, D, E and 10 on C after a flee into the open; pleco under 0.5; snail 9 to 16, see Known limits).
- **The reef's keep-out discs** (`AquariumReef.keepOut`: anemones 8 cm, urchins 7, feather dusters 3): the corydoras
  walk round them, no shrimp perch is inside one.
- **Memory.** Fixed. The footprint grew by about 30 MB a song (924 MB to 1958 MB over 30 songs on the M1 Pro). The
  cause: SceneKit keeps every `CGImage` it is given as material contents alive after the material and node are gone
  (`leaks` showed each dead sleeve's front, back, rim, coat, normal and sticker images as root leaks, 11 to 18 MB for a
  sticker alone). A sleeve's images now go in as Metal textures this library owns (`AQSleeveTexture` in
  `Sleeve/AquariumSleeveModel.swift`), which a material only retains. Measured after the fix, a new song every 8 s:
  1015 to 1065 MB from song 4 to song 37, flat, and `leaks` reports none. The picture is the same to within 6/255
  (`AQ_SLEEVE_CGIMAGE=1` goes back to images to compare). One quirk kept on purpose: SceneKit colour-matches the
  linear-tagged normal maps from `AQBitmap.dataImage` into sRGB bytes, and the sleeve's look was tuned on that, so
  `AQSleeveTexture` applies the same curve to the two normal maps. A buried sleeve still lets go of its model and cover.
  To check: `AQ_DROP_EVERY=8 aquarium-render --app-bench --layout A --at 1 --frames 9000` prints the footprint every
  30 s. The bench drains an autorelease pool per frame, as the app's render thread does (without it SceneKit's
  per-frame geometry data piles up and looks like a leak).

## Tanks, moods and the remote swipe (round 4)

`App/AquariumTankPresets.swift`. A tank preset is a whole tank: `AquariumTankPreset` (name, one-line blurb, layout,
stone, backdrop, community, mood, seed). `cfg.apply(preset)` configures `AquariumStageConfig`; `assemble` then installs
the community through `AquariumCommunityAdapter` and makes `stage.mood` (`AquariumMoodController`).

| Tank | Layout | Stone / backdrop | Mood | Community (data) |
|---|---|---|---|---|
| Cardinal Stream | A | dragon / black | Midday | the round 3 cast |
| Stone Garden | C | seiryu / black | Overcast | 40 cardinals, 18 rummynose, 4 otocinclus, cories, shrimp |
| Driftwood Arch | D | seiryu / black | Late Afternoon | angelfish, gouramis, 18 cardinals, pleco, crayfish |
| Twilight Ledge | E | dragon / black | Dusk | puffer, 14 cardinals, pleco, crayfish, cories |
| Moon Pool | C | dragon / black | Moonlight | 30 cardinals, angelfish, shrimp |
| Bright Water | D | seiryu / frosted | Midday | 28 cardinals, 16 harlequins, gouramis, pleco, cories |
| Amber Cave | A | seiryu / black | Late Afternoon | puffer, angelfish, 16 cardinals, crayfish, shrimp |
| Rainy Slope | E | seiryu / black | Overcast | gouramis, 22 cardinals, cories, pleco, shrimp |

- **Community** (`AquariumTankCommunity`): species identifiers with counts. Today's adapter honours the tetra count,
  the pleco, the gouramis and the bottom crew (the snail is always in: it is the progress bar). It cannot leave out
  the angelfish pair or the puffer (`AquariumCast.install` always adds them) and ignores species it does not know
  (`rummynose_tetra`, `otocinclus`, `harlequin_rasbora`). INTEGRATION: replace `AquariumCommunityAdapter`'s body with
  the data-driven cast and align the identifiers; `AquariumCommunityAdapter.unsupported` lists what is not honoured.
- **Moods** (`AquariumMood`, five: Midday, Late Afternoon, Overcast, Dusk, Moonlight): multipliers on the round 3
  look. Key colour, strength and tilt (slanting shadows), shadow softness, the bar, the surround (strength and a
  tint, the tinted image cached per process), shafts, caustic contrast, the water's in-scatter (strength and tint,
  pushed to every material that uses `aq_haze`), exposure, saturation. Light-independent terms follow the light
  too: the leaves' backlit glow (`aq_trans`), reef fluorescence (`aq_glow`), the sand's emission, the fish's
  `fs_backlit` / `fs_sheen` / `fs_iridGlow`. The album has its own key (`keyClean`): near white (`sleeveTint`) and
  never below `sleeveFloor`, so the cover reads in its own colours at night. `AquariumMood.mix` blends;
  `controller.set(mood, seconds:)` animates. `fishActivity` (1 day, 0.3 moonlight) is published on
  `AquariumScene.fishActivity` for the fish to slow down and rest low (not read by any fish yet: integration).
- **The tank light** (`controller.level`, 0 off ... 1 on): `dim(to:seconds:)` eases it down, `lightUp()` strikes it
  like a fluorescent tube (pre-glow, two flickers, on, a dip, settle: 1.3 s). Off is near black with a trace of
  room light. The controller does nothing on a frame where nothing changed.
- **A new tank for a swap**: `AquariumStage.assembleForSwap(device:config:preset:arrival:)` builds it off the render
  thread: the current song's sleeve placed at rest synchronously (not dropped again), the snail settled at the
  song's progress with its grazed track behind it, 4 s of life simulated at 10 Hz so the fish have left their start
  positions, the light off. `stage.swapClock` is the scene time it was warmed to; the director carries on from it.
- **Memory**: `AquariumLighting`'s surround was a new `CGImage` per scene (never freed by SceneKit); it is now cached
  per process. `--swap-bench 20` (TV preset, 1080p, rendering every frame): every retired stage, its `SCNScene` and
  its `AquariumScene` are freed (weak references all nil). Footprint after each swap: 1093 MB after the first tank,
  climbing to about 1470 MB over the first eight (one of each tank; the second build of a tank is 1.5 to 2 s against
  3.5 to 4.5 s, so per-tank assets are cached somewhere in the fish or scape code), then flat at 1490 to 1590 MB for
  the next twelve. At rest after 20 swaps the process is 1.2 GB (1.0 GB after 3), with about 220 MB of that free
  malloc space; `leaks` finds nothing but three 112-byte blocks. Peak during a swap: 1.8 GB (two tanks alive).
  The app's first version compiled the new tank with `SCNView.prepare`: the view's renderer keeps what it prepared
  for every scene, about 45 MB per change, without end (simulator: 435 to 1350 MB over 18 changes; Mac bench with
  `AQ_SWAP_PREPARE=1`: 1364, 1740, 1996 MB at the end of each cycle of eight). It now compiles on a throwaway
  `SCNRenderer` on the build thread (`AquariumHost.compile`; bench `AQ_SWAP_PREPARE=2`: 1427, 1479, 1516 MB, flat).
  Every stage the app lets go is tracked weakly and the log prints how many are still alive after each change
  ("let-go stages still alive": always 0 in the simulator runs). Even so, one SCNView carried across changes crept
  in the simulator (with the throwaway compile: 278, 457 after eight changes, 756 after twelve). Each new tank now
  goes on a fresh SCNView (`AquariumHost.makeView`, `viewGeneration`); the same 14-change run reads 271, 415 after
  eight, then 475, 413, 434, 502, 504, 541 MB (simulator footprint, Release, demo songs held so only tank changes
  happen). Still a slow rise of about 15 MB a change in the second cycle: watch it on the device with the HUD.

### Round 4b: places, water, night

- **Environments** (`AquariumLayoutsEnvironments.swift`, layouts F, G, H; preset-only, not in the random pool). All
  three keep the open sand front and centre and stand on D's three proven lean stones; the rest is a different place:
  F blackwater creek (a tangle of roots and fallen branches from both sides and across the back, a root lying on the
  sand at the front, crypts and moss only), G river rock (about 40 water-worn cobbles, low detail, in banks behind
  and beside the open sand, almost no plants), H jungle (stems and ribbons packed down both sides, across the back
  and forward to the glass, a narrow clearing for the album). Per the owner's 23:30 note, roots and leaves may stand
  partly in front of an album. `--sleeve-check` (47 cm sleeve, one already standing, seeds 1 to 10): F, G and H
  lean, glide and dive 10 of 10 readable, before and after the foreground root and plants (F and H rechecked).
- **Water** (`AquariumWaterStyle`, a preset field): extinction per channel, in-scatter per channel, particles, filter
  flow, surface drift. Clear, Slightly Green, Tea-Stained (amber, the far side brown), Faintly Milky (the day after a
  water change), River (clear, pump x2.4, broken surface). Applied once by the mood controller (`aq_sigma` and
  `aq_haze` on every medium material, the particle gain, `AquariumFilterFlow`, `AquariumCaustics.drift`).
- **Moods**: new Blackwater (dim amber dapple) and Bright (iwagumi). Dusk moved to rose and violet, apart from the
  golden afternoon. Moonlight: the album lit dimly by the room (white key at 0.2, no tint), the fish's sheen and
  backlit glow fall with the square of the light, stronger caustic shimmer on the bed, exposure lower.
  `AquariumScene.fishActivity` has a written contract (see its comment): 0.25 at moonlight means rest low and still.
- **Tanks now**: Cardinal Stream (A, midday), Blackwater Creek (F, tea), Stone Garden (C iwagumi, bright), Jungle
  (H, afternoon, green), River Rock (G, river), Twilight Ledge (E, dusk), Moon Pool (C dragon, moonlight), Bright
  Water (D frosted, milky). Adjacent tanks in swipe order are the least alike.
- **Day cycle** (optional, `aquarium.followClock`, Settings "Tank Light"): the preset's mood by day, late afternoon
  from 16:00, dusk from 19:00, moonlight 21:00 to 6:00, each change blended over ten minutes.

### Round 4c: a reef, a jellyfish tank, leaf litter

- **Coral Reef** (layout I): live rock built into an arch over a cave on the left (the octopus den: `scene.octopusDen`,
  the scape's cave), a stacked ledge on the right, a back wall of rock, rubble; D's three lean stones in live rock;
  no plants or floaters (`AquariumComposition.marine`). The reef places seven anemones (`reefAnemones`; TV density
  about six) on taller, deeper rock than the freshwater layouts allow, and FIRST a 27 cm magnificent host anemone in
  the best seat that holds it (`reefHost`), published as `scene.hostAnemone` (crown centre and radius) for the
  clownfish. Zoanthid colonies are on in marine layouts. Water `Marine`: very clear and blue, white coral sand (the
  bed tinted and lifted through `AquariumWaterStyle.substrate`) and a coralline tint on the rock (`rockTint`). Moods
  `Reef` (crisp blue-white, strong shimmer) and `Actinic` (blue only, fluorescence x2.4: a new mood field).
- **Jellyfish** (layout J): open water, a bare dark floor (substrate tint), one smooth stone left for the album to
  lean on and the open floor. Water `Open Water` (deep blue haze, few particles, a slow current), mood `Jelly`.
  Members `jelly` 9 (the softbody worker's); a community with no fish installs no cast (the snail still comes).
- **Leaf litter** (`AquariumLeafLitter.swift`): about 500 fallen leaves on the blackwater creek bed, vertex-coloured
  polygons (no images), one draw call; the tea water also darkens the bed.
- Sleeve check (47 cm, one standing, seeds 1 to 10): I and J lean, glide and dive 10 of 10.
- Swipe order: Cardinal Stream, Blackwater Creek, Coral Reef, Stone Garden, Jungle, Jellyfish, River Rock, Twilight
  Ledge, Moon Pool, Bright Water. Community data for the reef: `clownfish` 2, `bluetang` 1, `chromis` 8, `octopus` 1
  (`AquariumCommunityAdapter.nonFish`), shrimp; today's adapter still adds the angelfish pair and the puffer.

### Round 4d: the reef as the showpiece, a real iwagumi

- **Corals on the anemone body** (`AnemoneLook`: `stalkH` the disc's height on its column, `discR` its radius,
  `pulse` a period): `toadstool` (a cream leather coral, a stalk flaring into a wide cap of short polyps), `xenia`
  (lilac feathery polyps that half close and open out of phase, `Creature.pulse`), `gsp` (a purple mat with a lawn of
  fluorescent green star polyps), `mushroom` (flat orange discs), and `bta_cream` (cream bubble tip, purple tips).
  Not built: a sea fan and hard branching coral.
- **Reef placement** (marine layouts): 20 creatures asked for (TV density about 18) in a mixed order of anemones
  and corals, crowded closer (`free` at 0.3 D), seats from up to 1500 anchors, the host first in the seat nearest
  `reefHostAt`. Measured: 18 placed on the TV preset (443 k triangles in the reef; Mac 1.4 M: heavy, TV first).
- **Layout I rebuilt**: stacked live rock (a run of `y`-placed pieces climbs on the two before it) into a left peak
  over the octopus cave and a higher right peak with a shelf, broad low back pieces, rubble; the host anemone (30
  cm magnificent) on its own low rock front right of the sand channel; the album stands only in the channel
  (centre rock or open sand; `AquariumSleeveDrop.authoredSpotsOnly` turns off the scanned extra lean spots there).
  No equipment in view in marine tanks. Sleeve check I: lean, glide, dive 10 of 10.
- **No freshwater fish in marine communities**: the adapter installs the cast only for the freshwater keys it knows.
- **Jellyfish tank**: equipment and the front gravel strip hidden, a backlight panel (`jelly.backlight`, a shader
  gradient, no image) brightest at the centre and black at the edges and floor, less haze.
- **Iwagumi** (layout K, now "Stone Garden"): C's three stone positions with a bolder main stone and a family of
  smaller ones, hairgrass over the whole bed, nothing tall. Sleeve check K: 10 of 10.
- Leaf litter: rougher, darker (less golden under the warm caustics). `--preset-clip NAME --seconds 20` films a tank.

Render tool: `--preset NAME|all [--mood NAME|all] [--at s] [--level 0..1] --out dir/` (stills),
`--swap-clip "From,To" --out clip.mp4` (2.5 s of the first tank, dim, swap, strike, 5 s of the new one),
`--swap-bench N` (the memory table above). `--quality tv` (default, FXAA as the app) or `mac`.

## Known limits

- The snail on the front glass passes in front of the album's bottom edge for about a third of each song.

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
schedules one (art prepared at once), `place(track)` is the first appearance: offline (the render tool's `--resting`) it
puts one at rest; live (the app) it now drops it in properly a moment after the tank fades in (round 3: it used to pop in
at rest when its art was ready; `placeAtRestLive` restores that). It lands on
the real hardscape: `AquariumScape` adopts `AquariumSleeveLandingSpots` and hands over its resolved spots; a bare
tank (`--bare`) gets `AquariumOpenSandGround` (sand only).

**Size.** `AquariumSleevePhysics.scale` (default 1.5 since round 3, about 47 cm; a real jacket is 31.4 cm) is the one knob: mesh,
sticker, contacts, mass (excess mass grows with the area, so it falls like the real one) and the steering gains
(`forceGain`) all follow. One source of truth (round 2 integration): `AquariumOptions.sleeveScale` (default
`AquariumSleevePhysics.defaultScale`, 1.3) is set before the scene is built; the scape resolves its landing spots, plant
clear zones, `inSleeveVolume` and `inFrontOfSleeve` for `AquariumScape.sleeveSide` = 31.4 x that scale, and
`AquariumSleeveDrop` with no physics given builds its sleeves at the same scale (it warns if they differ). The render
tool's `--sleeve-scale` and `--sleeve-side` set the scene's option.

| File | What it does |
|------|--------------|
| `AquariumSleeveLanding.swift` | `AquariumLandingSpot` (the one spot type: radians, `AquariumLandingKind`), `AquariumSleeveLandingSpots`, `AquariumSleeveGround`, `AquariumOpenSandGround` for a bare tank |
| `AquariumSleevePhysics.swift` | Falling-plate dynamics (Kirchhoff added mass, anisotropic drag, lift, rotational lift, centre of pressure), contacts, sleep, resting-pose solver, the scale knob |
| `AquariumSleeveDrop.swift` | The component: arrival choice, the scored pose planner and spot scan, release planning by exact prediction, glide steering, entry, landing, knock and retirement, burial, plant pushers, events, sand dents |
| `AquariumSleeveModel.swift` | Mesh (rounded worn edges, warp), cover / back / rim / shrink-wrap textures, materials, wet darkening |
| `AquariumSleeveSticker.swift` | The hype sticker: four styles, fitted title, die-cut geometry (scales with the sleeve) |
| `AquariumSleeveParticles.swift` | Bubbles, grains, detritus (sprites) and the silt (`AquariumSilt`, particle sprites), via SCNProgram |
| `AquariumSleeveShaders.swift` | Metal library for the particle programs; modifiers for the sleeve and the dented sand |

Foundation hooks it uses: `AquariumCaustics.ripples`, `AquariumSand.heightOffset` (dents),
`AquariumScene.movingObstacles` (every sleeve in the water as a box, before the animals move),
`AquariumScene.plantPushers` (five pushers per sleeve in the water each update: the centre and the middles of the four
quarters, radius 0.62 of the half side plus 2 cm, the board's velocity there; zero velocity at rest),
`AquariumScene.sleeveCategory` and `AquariumLighting.keyClean`.

### Arrivals

Chosen per song from a hash of title and artist: lean 3, glide 2, dive 2, minus the layout's exclusions (round 3).
Stack and knock are retired (one album in view, below); tumble is out of the mix (a 47 cm board 4 mm thick has a
dimensionless moment of inertia near 5e-4, deep in the fluttering regime of falling plates, Field et al., Nature 1997: it
rocks and glides, it never turns over). Fork, stack, knock and tumble still run when forced (`--arrival`); stack and knock
then lean. The old spot counts as taken while its sleeve goes, so the spot changes from song to song.

| Arrival | What happens |
|---|---|
| `lean` | Flutters down and leans on a rock or the wood, cover to the glass |
| `stack` | Leans in front of the front-most standing sleeve, shifted and turned a little (a crate of up to three) |
| `knock` | Forced only for now. Strikes the front-most standing sleeve, which is guided (contacts on, no animation) aside and down toward a propped pose (23 to 40 degrees) against the hardscape; the newcomer leans where it stood. Not reliable yet: a propped pose exists on about 1 seed in 10 on layouts A and B, and when it does the guided slide stalls on friction and can end behind (even through) the newcomer. If either pose fails it stacks |
| `glide` | Let go 21 to 30 cm off to the side with a wide falling-leaf swing (0.55 to 0.72 rad, 2.3 to 2.9 s): it swoops across in arcs and ends leaning |
| `tumble` | Let go cover-down: it turns over on the way down and ends leaning |
| `dive` | Let go steep (72 to 81 degrees) and facing the room, a light corner roll: it slices down fast, lands hard (a big silt burst) and rocks onto its edge |
| `fork` | Forced only (`--arrival fork`): comes down through the driftwood to lean at the foot of its fork. Not drawn by the hash: the way down passes close to branches |

**Per layout mix, round 3** (47 cm sleeve, a sleeve already standing that retires, 10 seeds a cell, readable at rest;
anything under 10 of 10 is excluded on that layout, `AquariumSleeveDrop.excludedArrivals`; `weakSpots` leaves out A's wood
and E's centre stone while another spot is free: at 47 cm the board beds a few degrees flatter and deeper there and a twig
crosses the art, or it never settles). Round 2's 41 cm table is in `docs/designs/aquarium.md`.

| style | A | C | D | E |
|---|---|---|---|---|
| lean | 10 | 10 | 10 | 10 |
| glide | 9 (out) | 10 | 10 | 10 |
| dive | 10 | 10 | 10 | 10 |
| tumble (round 3a run; out everywhere) | 9 | 6 | 7 | 7 |

(Round 3c final run, 2026-11-12: turned lean poses on every layout, flat release and pitch flutter, gentle dive and
glide poses, the ease-off at rest. Round 3b had glide 9 on C instead.)

### One album in view (round 3)

At most one readable cover in the tank. When a new sleeve breaks the surface every other sleeve still standing (or still
falling, after a quick skip) goes (`retire`): its foot slips 2.5 cm toward the side with room, and it topples over FACE
DOWN beside its spot, away from the new sleeve's pose (`planTopple`, `stepTopple`). The final pose is solved, not hoped
for: a low lean (6 to 15 degrees) against the hardscape at the front, turned face down (the same volume, so it rests on
what it touches), or flat and square to the glass (turned at all, 47 cm does not fit the tank's depth lying flat);
candidates on both sides are scored by how deep the swing would cut into wood, stone, sand or glass, how much stone lies
under a flat one, how flat they lie, how far they travel and how much of the back the room sees, and must hide the face
from the camera and stay clear of the new pose. (Steeper leans on a stone were allowed at first: the board's back was then
a grey slab as big as the new album; lying low it is a sliver at this camera height.) The swing itself is a rigid turn on a gravity-like schedule (a slip, a slow start, accelerating,
then capped as by drag), a slap of silt squeezed out from under the edges near the bed when it lands, and a damped rock
of about a second; then it lies flat and is buried. The print dulls to dark soaked card only as the face turns away
(`sl_dull`, no fade on a cover still in view), and from then the burial's sand creeps in from the edges (`sl_silt` with
the edge term) while it sinks straight down, only until a stone under it stops it (then it stays, covered, until the next
sleeve lands); `burialTime` 22 s (was 70); anything older lying flat is hurried under.

Measured (`--sleeve-check`, a resting sleeve and a drop, 4 layouts x 3 arrivals x 10 seeds): the old sleeve starts to
go at the step the new one touches the water (0.03 to 0.11 s after its release), its face is turned away 1.6 s later,
which is 0.1 to 2.6 s before the new sleeve lands in every run. Rapid skips (three drops 1.2 s apart): each earlier one
retires at the next entry, mid-air if it is still falling. Why not the lead's slipping foot: the spots' bases are 6 to 30
cm from the front glass with stone right behind, so a leaning board can neither slide out (the glass stops the foot) nor
topple forward flat (47 cm needs the whole depth of the tank); and a board whose foot slips falls face up. A first try
with the contacts doing the fall and a hand on the attitude (`AQ_TOPPLE_PHYS=1`) ended on edge or face to the glass; the
solved, kinematic swing is the reliable version. Known faults: the swing can pass through the edge of a stone for a few
frames, and a flat board can lie over a stone's foot (hidden at this camera height, but not physical).

**Hauling** (`AquariumSleeveHauling`, the crayfish): `retiredSleeve` is the newest face-down sleeve not held and under
92 percent buried; `beginHaul` levels it and takes it out of the burial; `haul(id:grip:velocity:)` each update: the rim
point nearest the first grip is held, the board trails like a towed sheet (its lever turns toward the line to the grip,
faster when pulled harder), the held edge lifts 1.5 to 5 cm, the far edge rests on (just in) the sand, ploughs a furrow
(dents every few steps under the far edge and corners, sand heaped beside), sheds silt sideways and grains, pushes the
plants (the pushers follow it), and the glass stops it. `endHaul(outOfView: true)` removes it; false drops it flat where
it is and the burial resumes where it had got to. Render tool: `--haul t0,x0,z0,x1,z1,speed` (a scripted grip in tugs,
let go in view).

### Round 3b: the arrival in the water (lead review, 2026-11-12)

- **Not a billboard.** The planner turns every lean 10 to 21 degrees off the glass toward the middle of the tank (`toward`,
  `turn`), leans it 14 to 26 degrees back from upright (64 to 76 from the floor), sets it back from the glass where the support
  allows (a foot in front of z = -11 costs 0.35 a cm) and prefers off-centre (within 22 cm of the middle costs 0.12 a cm), with a
  penalty under 0.15 rad of turn. Readability is still the exact ray test (cover and sticker to the room).
- **Flutter.** A 47 cm board with a record in it flutters slowly: the pendulum-like estimate 2 pi sqrt(L / g'), g' about
  265 cm/s2, gives about 2.6 s (period now 2.2 to 2.8 s, was 1.4 to 2), with the glide angle pitching and the board turning
  about the vertical as it rocks (`steerFall`), so the face foreshortens. The attitude hand still comes in from 48 cm above
  the pose, but the attitude it leads to is itself the fluttering one (swing, pitch and turn fade out only over the last
  14 to 34 cm). Bringing the hand in later (34 cm) was tried: some lean releases then arrived up to 90 degrees off and
  ended behind the stone.
- **Dive and glide** keep round 3a's gentle resting pose (turn within 0.1 rad, no set-back): turned and set back, a dive's
  hard landing bedded the board into the stone's edge. The planner's last four tries per spot are gentle too, and if no
  spot has a pose it plans again with gentle poses, then with the weak spots, so a song never fails to arrive. A board
  that settles with the exact stone surface through it (the contacts use the baked field) is eased off along its normal,
  0.25 to 3 cm, at the moment it comes to rest.
- **The print in the water.** No saturation boost, the wet laminate's albedo gain 0.70 (`AQ_SLEEVE_PRINT`), the soft caustic
  dapple at about stone strength (0.55, `AQ_SLEEVE_CAUS`, was 0.30), the clear coat's sheen only toward grazing (Fresnel), the
  record ring under the wrap no longer a bright hoop (pocket gain 0.07, wrap normal 0.3), darker toward the bed, and a contact
  shade on the sand in the crease at the foot (`AquariumSandDents.shadeLine`, the dent texture's g channel below zero).
  Measured: the cover had been about twice the sand's brightness beside it; most of that was direct light (a Lambert test
  still gave 87 percent), the near bar light on a face 30 cm under it, not the environment map.
- **Silt.** Coarse sand is 70 x k fine grains on short hops gone in about a second (was 440 big grainy sprites, the dark
  speckle); the fine cloud is 620 x k sprites riding further (parcel decay 0.8 to 1.6 s), hugging the bed (lift mostly 0.5 to
  3.5 cm), billowing and thinning over 15 to 25 s; its underside only a little darker than its top.

### Round 3c (lead review, 2026-11-12)

- **End stones (D's feet, E's spire and log).** A turned board only touched them turned away from the middle, so the
  planner now tries both turns (toward the middle on even tries, away on odd) with a longer reach (22 cm). D and E now rest
  turned like A and C; E's cave and D's reef group stay in view. No stones were moved or added.
- **The fall shows its edge.** A lean is let go nearly flat (pitch 0.22 to 0.55 rad, was 0.45 to 1.2), glides flatter
  (minimum glide 26 degrees, was 40) and pitches up into its lean only over the last 20 cm (was 12); the flutter is a seeded
  mix of pitch about the horizontal axis (up to about 0.8 rad at the ends of a swing) and roll in the picture plane. The
  board is 5.5 mm (was 4).
- **Entry.** Bubbles are no longer identical circles: big ones are flattened caps that rock, middle sizes squash as they
  zigzag, every bubble its own brightness, caps with a thicker, brighter upper rim; the entry ripples are harder (0.05,
  was 0.032), so the caustics jump.
- A covered board left resting on a stone goes 1.2 s after the next landing (inside its cloud), not at the landing itself.

### Resting poses

- **Scored planner.** Every candidate lean (each allowed spot, 14 leans, yaws and bases each) is solved against the
  hardscape and scored: readable (nothing between the art and the camera, no twig through the board), a clear fall
  corridor (the pose lifted to the surface and drawn forward must not meet a branch), clear of the other sleeves,
  inside the glass, near 73 degrees (it settles a few degrees flatter than planned). The best wins, with a small
  random term for variety.
- **Spot scan.** At the first drop the planner also scans the front of the hardscape (bases every 4 cm across the
  tank, three facings) for extra lean spots that are readable with a clear corridor, and keeps up to six (named
  "found: rock 4 x 34"). Authored spots are preferred (a 1 point penalty on found ones). This is what makes any
  layout work with any sleeve size; it costs about 0.3 to 0.7 s once.
- **Exact contact check.** `solveLean` samples the back face every 2 cm and refines against the exact surface
  (the baked 1.5 cm grid let rock bumps sit inside the board).
- **The way down is checked.** Each candidate release is predicted (as before) and now also checked against the
  hardscape: the predicted plate's room from wood and stone (twigs included) above its last 10 cm, and its attitude
  error on arrival. A release whose path comes within 2.5 cm, or arrives more than 20 degrees off, is penalised; if the
  best one still comes within 1 cm or 30 degrees, that spot is banned and the drop planned again (twice at most). This
  removed the sleeves that hung in layout D's arch or slid behind C's centre stone.
- **Found spots keep their distance.** A scanned spot must leave a whole sleeve's width to every authored spot and to
  the other found ones (half a sleeve let a found spot take the places of two authored ones).
- **Steering reads as water.** The position hand in the last 18 cm and after touchdown is a soft spring under heavy
  damping, capped at 10 percent of the plate's weight in water before touchdown and 15 percent after. A braced, nearly
  still plate already standing readable (63 degrees or steeper, facing the room) is put to rest where it is instead of
  being righted toward the plan for seconds.
- **Hold until settled.** The steering no longer lets go the moment the plate is braced (on a rounded rock or a soft
  foot it then slid out to 50 degrees): it holds until the plate sleeps, and a braced, slow plate within 5 degrees
  of the planned attitude is put to sleep.

### Silt (`AquariumSilt`)

Many small soft sprites instead of a few raymarched puffs. Coarse sand (440 x strength) rides the jet of water the
plate squeezes out along the bed (a parcel velocity decaying over 0.3 to 0.65 s) and falls out of it at 2.5 to
6.5 cm/s: back on the sand within a second or two, a little deposit each. Fine silt (180 x strength, some lifted to
5 to 11 cm) rides further and higher, then hangs: carried by the flow field, stirred by curl noise (three octaves,
14 to 39 cm and 6 cm, divergence free so it folds into wisps), each sprite growing and thinning, gone in 8 to 14 s.
A jet that reaches the front glass turns and spreads along it. Sprites are stretched along their screen motion and
broken up by the 3D noise texture; coarse ones grainier. CPU at 60 Hz (flow sampled every sixth step per particle),
at most 2400 particles, one draw call.

### Small realism

- Wet darkening: the board soaks over about 70 s after entry (rim 30 percent darker, back 16, front behind the wrap 7).
- Air trapped in the jacket escapes from its open (right) edge as a stream of small bubbles for the first seconds.
- Board warp, rounded worn edges and a silt film on the lower edge at rest (unchanged).
- Round 3: the cover sits in the scene's light: a steep face is darker toward the bed (less of the bright surface is in
  view low down) and in the crease where it meets the sand (`sl_bedY`, weighted by how upright the face is).
- Round 3: a sleeve at rest stops being righted once it stands readable, touching its support, within 4 cm and 10
  degrees of the plan with nothing across the art (the slow push toward the plan read as a hand and kept the 600 Hz
  contacts running for 5 to 6 s).

### Flags and cost

Render tool flags: `--drop cover.png@t` (repeat), `--title`, `--artist`, `--arrival lean|stack|knock|dive|glide|tumble|fork`
(repeat, in order), `--resting cover.png`, `--sleeve-seed N`, `--sleeve-scale 1.3`, `--sleeve-log`, `--sleeve-check <s>`
(physics only; prints each sleeve with `readable=yes|NO`, its spot and `FALLBACK`). Debug environment: `AQ_OFF=silt`,
`AQ_SLEEVE_TRACE=1`, `AQ_SLEEVE_PHYS=name=value,...` (now also `scale`), `AQ_SLEEVE_PROF=1` (CPU per part, printed by
`--sleeve-check`), `AQ_SILT_X=N` (draw the silt N times, for GPU cost checks), `AQ_SLEEVE_HIDDEN=1` (why a pose is
unreadable), `AQ_SLEEVE_EXP=...`, `AQ_PLACE_AWAKE=1`. Round 3: `--haul t0,x0,z0,x1,z1,speed`, `AQ_SLEEVE_HITCH=ms`
(print every sleeve update slower than that, split), `AQ_SLEEVE_FLATSCAN=1` (where a sleeve could lie flat on clear
sand), `AQ_TOPPLE_PHYS=1` (the contact-driven retire, for comparison); `--sleeve-check` lines of a retired sleeve add
`retired=` and `hidden=` (when its face turned away for good). App bench: `AQ_BENCH_WORST=N` (the N slowest updates in
the window with their parts).

Cost (M1 Pro, macOS; the machine was shared with three other render jobs, so GPU timings are noisy):

| | |
|---|---|
| silt GPU, 1080p, its peak (0.2 to 1.5 s after landing, about 1000 particles) | 0.2 to 0.7 ms (measured by drawing it 21 times, `AQ_SILT_X=21`, against once: +4 ms minimum, +14 ms mean; a single copy is lost in the noise). The old raymarched puffs added up to 18 ms at 4K |
| silt CPU | about 48 ms per 10 s of simulated silt, under 0.1 ms a frame (60 Hz step, flow sampled every sixth step) plus the quad rebuild |
| planning a drop | 0.5 to 1.2 s at the moment of the drop (release prediction plus the scored planner); the spot scan adds 0.3 to 0.7 s once |
| contact physics | 600 Hz sub-steps while in contact, about 0.3 ms each; the hold now lasts until the plate sleeps in its pose (usually 1 to 3 s after landing, up to about 9 s) |

The Apple TV is several times slower: expect the silt near 1 to 3 ms at 1080p at its peak; measure on the device.

**Round 3 cost work.** A sample of the landing showed the contacts dominated by three things, now fixed: the sand dent
(`AquariumSandDents.dig`, an exp per cell per touching sample per sub-step: now a tabulated kernel, every fourth step),
the ground lookup (a protocol cast on every query: now resolved once) and the thin-twig loop in
`AquariumScape.contactDistance` (every twig for every query near the hardscape: now binned in 4 cm cells, same result).
The dent texture uploads only the rectangle that changed. The biggest single stall was not the physics: when no sleeve
was in the mirror passes SceneKit dropped their compiled sleeve pipelines, and the next sleeve to appear stalled the
mirrors 0.3 to 0.8 s at its entry (live); the primer now stays, shrunk under the sand, and the air copy is prepared off
the render thread and left out of the mirrors. The entry's bubble step looked the plate's flow up once per attached
bubble and built an array of plates per bubble; now once per plate (the entry frame's sleeve update 12.9 to 3.1 ms).

App bench, TV preset, 1080p, live, a lean drop at 5 s, window 5 to 25 s (`--drop 5 --at 25 --frames 600`, `AQ_REPEAT=4`),
paired runs of the round 2 build and this one, late evening with other render jobs on the GPU (load average 16 to 36,
GPU 77 to 95 percent busy before each run; GPU numbers are noise-bound):

| | round 2 build | round 3 |
|---|---|---|
| update mean | 6.5 to 7.0 ms | 6.0 to 6.1 ms |
| update p95 | 11.2 to 11.4 ms | 8.3 to 8.6 ms |
| update max | 198 to 317 ms (the mirror stall at entry, 4 runs of 5) | 18 to 28 ms (mirror passes, not the sleeve) |
| sleeve share of the update | 1.2 ms | 0.7 ms |
| worst single sleeve update | not instrumented (round 2 report: 11 to 15 ms at the landing) | 6.5 ms at the landing, 3.1 ms at the entry |
| GPU main pass mean | 5.5 to 8.2 ms | 6.2 to 10.3 ms (same within the noise in the quietest pair: 6.0 against 6.2) |

`--sleeve-check` outcomes: the table under Arrivals (round 2 integration). The check scenes build without a Metal
device (no caustics or mirrors to wait on): about 2.5 s for a 24 s drop.

**Silt colour (round 2 integration).** It read as grey smoke over dark covers. Now: the bed's warm tan (coarse a little
darker than fine), each grain varying, a fine speckle fixed to each sprite, the cool ambient from above taken as
brightness only, the tank light and its caustics on top, and the densest part at the bed (opacity 1.3x at the bed down
to 0.55x 9 cm up). Same sprites, same count. The silt stays out of the mirror passes.

**Live mode (`AquariumScene.live`, set by `AquariumStageConfig.live` in the app).** `drop()` returns at once: the art,
mesh, sticker and materials are built on a serial background queue (and compiled for the mirror renderers and the view,
`AquariumScene.prepare`), the drop is planned there too against a copy of the sleeves as they were at the drop time,
with the sleeve's own random stream, and the update lets it go when it is ready (a fraction of a second to a second
after its time). `place()` likewise (the first sleeve appears when ready). The spot scan runs once at scene build. A
sleeve lying under the sand for the first 3 s and one invisible sprite per particle program get every pipeline
compiled before the first song. Offline (the render tool) everything stays in the update, synchronous and deterministic.

## In the app

Backdrop `FramedBackdrop.aquarium` (raw value 10; 9 is reserved for Music Videos) with the music mat on Framed:
the remote's centre button cycles to it, the Settings row and the hub dashboard list it. Code outside this folder
lives in `tvos/Sources/AquariumApp/` (app only); the one shared piece is `App/AquariumStage.swift`.

| Piece | What it does |
|------|--------------|
| `App/AquariumStage.swift` | `AquariumStage.assemble(device:config:)`: THE scene assembly (layout, black background, cast at 1.5x, sleeve component), with TODOs for the three round 2 hooks (seeded open-sand layouts, `AquariumCast.install`, sleeve scale). The seed is `daySeed()` (20261111): same tank all day. Timing wrappers for the bench |
| `AquariumApp/AquariumView.swift` | `AquariumView` (SwiftUI), `AquariumHost` (owns the `SCNView`, builds once off the main thread, warms the first update there, `prepare`s, then fades in from black), `AquariumDirector` (the SCNView delegate: applies queued commands and calls `update(time:)` on the render thread from a monotonic clock, each step capped at 0.1 s), the HUD |
| `AquariumApp/AquariumModel.swift` | `AquariumModel`: SonosState to commands. New track: art prefetched (1024 px, cap 2 s), skips settle 0.8 s, one drop. Playing: pump on; paused or stopped: pump off; stopped: no drops. First appearance sends `place` (since round 3 the sleeve component drops it in once ready, live). Commands that queued while the scene built collapse into one `place`. `progress(at:)` is the snail hook. `AquariumDemoSequence`: fake tracks from `Resources/Aquarium/demo` |

Switches (UserDefaults, so `-key value` launch arguments work too): `debug.aquariumHUD YES` (fps, ms per frame,
update ms, render CPU ms, drawable, build report, memory), `debug.aquariumDemo YES` (no Sonos needed;
`debug.aquariumDemoInterval` seconds per track), `debug.aquariumQuality mac`, `debug.aquariumScale 0.5`,
`debug.aquariumFPS 60`, `debug.aquariumAA 2`.

**Changing tanks from the remote (round 4).** While the Aquarium is on show (Music view, Framed mat, Aquarium
backdrop), a left or right SWIPE on the Siri Remote's touch surface goes to the previous or next tank
(`RootView`: two `UISwipeGestureRecognizer`s on the window, indirect touches only, enabled only while the Aquarium
shows). A CLICK on the left or right of the clickpad (or the second remote's ring) still skips the track, as on
every other view; because tvOS can also turn a swipe into a move command, those left/right moves wait 0.3 s and
are dropped if a swipe was recognized within 0.7 s. A centre click within 0.4 s after a swipe is ignored (a thumb
pressing as the swipe lands must not cycle the backdrop away), and a swipe within 0.4 s after a centre click is
ignored. The host builds the new tank on a background task while the current one runs, compiles it on a
throwaway renderer (not `SCNView.prepare`, which kept memory per tank), then the
director dims the light (0.9 s), swaps the scene on the view while it is dark, and strikes the new light (1.3 s).
One change at a time: swipes during it move the wanted tank and the latest wins (an in-flight build that is no
longer wanted is dropped). If `os_proc_available_memory` is under 900 MB the change goes the slow way (dim, free
the old tank, build in the dark, light up) so two tanks are never alive at once. A name card (the tank's name and
blurb, Now Playing type, top left) shows on the swipe and fades two seconds after the light is up. Local to this TV,
never the hub: `aquarium.tank` (the chosen name; unset: a different tank each day), `aquarium.autoTank` (0 off,
1 every 5 songs, 2 every hour), both also Settings rows ("Aquarium Tank", "Change Tank").
`debug.aquariumTankCycle s` (and `debug.aquariumTankBurst YES`) sends synthetic swipes, for the simulator.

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
