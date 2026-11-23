---
title: "Aquarium scene code and look-development harness"
created: 2026-11-11
modified: 2026-11-22
version: 2.17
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
  view, so the 144 x 81 front glass exactly fills a 16:9 frame. It never moves. Round 4: the view is 7 percent
  wider (`AquariumOptions.framing`), so the glass edges, the bottom pane and a sliver of the cabinet show.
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
| `AquariumTank.swift` | Side panes, back film, silicone seams, meniscus, mineral line, room wall, light bar; round 4 the shell seen round the water (glass edges, bottom pane, mat, cabinet) and the wall light |
| `AquariumGlassFilm.swift` | Round 4: what is on the glass (algae state the cleaners graze, clinging bubbles, water lines, dried spots, splash droplets) |
| `AquariumTreasureChest.swift` | Round 4: the treasure chest prop (per tank preset) |
| `AquariumSand.swift` | The substrate (round 4: fine river gravel): height-field bed, baked pebble tile drawn with parallax occlusion, macro mulm/algae/contact texture, loose pebbles and debris, the cross-section at the front glass |
| `AquariumLayout.swift` | `AquariumOptions` (layout A to E, background black / frosted, stone), `AquariumLayoutChoice.random(seed:)`, compositions A and B |
| `AquariumLayoutsMore.swift` | Round 2 compositions C (iwagumi), D (wood arch), E (slope and ledge) |
| `AquariumAssets.swift` | Loads shipped textures from `Resources/Aquarium` (procedural fallbacks if missing) |
| `AquariumGeometryKit.swift` | 3D value noise, Catmull-Rom curves and frames, `AQMesh` (merged mesh with sway attributes) |
| `AquariumHardscapeScape.swift` | `AquariumScape`: spiderwood, rock group and cave, SDF, landing spots, moss and anubias spots |
| `AquariumPlantBed.swift` | `AquariumPlantBed`: every species as one merged mesh, cover points, stem obstacles, drifting floaters; owns the reef |
| `AquariumPlantShaders.swift` | Plant sway (length-tuned, travelling gusts) with the pushers, procedural leaf detail, backlit translucency |
| `AquariumPlantPearls.swift` | Pearling: oxygen bubbles that swell on stem tops and ribbons, let go and rise, all in the vertex shader (round 4) |
| `AquariumPlantPushers.swift` | The pusher springs (`AquariumPlantInteraction.setPushers`): slots, damped springs, plant-top map |
| `AquariumReef.swift` | `AquariumReef`: placement, reactions, feather-duster worms, urchins, the starfish; the reef geometry shader |
| `AquariumAnemone.swift` | The procedural anemones (four species), their tissue surface and translucency fragment shaders |
| `AquariumReefMeshes.swift` | `AQReefMeshLibrary` (the generated reef meshes in `Resources/Aquarium/reef/`), the starfish shader and material |
| `AquariumFlow.swift` | `AquariumFilterFlow`: outflow jet, circulation cell, intake, gusts, turbulence (Swift and Metal) |
| `AquariumEquipment.swift` | Lily pipe, intake, heater, the bubbler (airstone, airline, stream, plume; `airPumpOn`), thermometer |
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
| `disturbances` | `AquariumDisturbance` | Position, strength, time; kept 90 s. Round 4: `glassTap` is set for a knock on the glass (`tapGlass(side:strength:)`, `AquariumTapGlass.swift`); readers call `let d = d.felt(at: animalPosition)` in their per-animal loop so the whole tank flinches away from the struck pane |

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

## Round 4: clean edges and smooth playback (edges)

The owner on the TV (65 inch, couch, round 3 at 1080p with FXAA): "jagged edges on seaweed and album covers look
bad", "mostly smooth, some stutter".

**Where the jaggies came from.** (1) Geometry edges with FXAA only: the album's long straight edges against the dark
water stepped and crawled as the sleeve fell and settled; FXAA cannot hold a slowly moving, nearly axis-aligned line.
(2) Sub-pixel geometry: vallisneria ribbons edge-on, stem leaves, fin filaments broke into dashes that flickered;
FXAA cannot rebuild what never hit a pixel centre. (3) The mirror passes: the side panes' reflections of the plants
were rendered at half width with no anti-aliasing and magnified 2x by the band crop: blocky stair-steps, the worst
thing on screen near the ends. (4) Smaller: the sleeve's waterline clip and the scanned leaves' alpha cut are
`discard` edges (per pixel, MSAA does not smooth them; SceneKit has no alpha to coverage). The cover art itself
was fine: mipmapped, trilinear, anisotropic 8.

**What changed.**
- `Quality.appleTV`: MSAA 4x at 1080p, no FXAA, a dither pass (`Quality.dither`), mirrors 1440 wide with MSAA 4x
  (`Quality.mirrorSamples`, memoryless targets on Apple GPUs).
- `AquariumFXAA.technique(device:fxaa:)`: FXAA + dither, or dither alone. The dither (static interleaved gradient
  noise, +-1 code value in sRGB) breaks up the banding in the dark water gradient; the dither-only pass also adds a
  very slight colour fringe toward the corners (0.6 px each way at the corners), what the thick front glass gives a
  photo of a tank. The technique's COLOR is the tone-mapped picture (checked: the mean is unchanged).
- The frame governor has 9 tiers (integration): preset, mirrors 1/3, shafts and shadows, mirrors 1/4 and crew, fewer
  fish (`AquariumScene.populationBudget` 0.5: the schools drift down to half their range through the doors), MSAA 4x to
  2x, FXAA only, 900p, 720p. Anti-aliasing goes before resolution. Far over budget (under 22 fps) it steps two tiers.
  The tier is saved (`aquarium.governorTier`) once it has held a minute and read at the next launch; with nothing
  saved, today's Apple TV (`AppleTV14,1` or older) starts at "MSAA down" and probes up after two minutes. The app applies tiers 4 to 7 on the view
  (`AquariumHost.setViewTier`: `antialiasingMode`, the post pass, `contentScaleFactor`).
- SceneKit compiles every pipeline again for a sample count it has not drawn with (1.4 s freeze measured at the
  governor's first MSAA step). The host now draws three frames each with FXAA, MSAA 2x and the preset while the tank
  is still hidden, then fades in (`warmAntialiasing`). The bench does the same (`AQ_NO_AA_WARM=1` to see the stall).
- Mirrors: the side panes refresh on different frames (surface phase 0, left 1, right 2 when the interval allows),
  and live, a due refresh waits one frame when the update has already spent `mirrorBudgetMs` (4 ms; half of it for
  a second pass in the same frame; never deferred twice in a row; `AQ_MIRROR_BUDGET`). The mirror matrices go to
  the shaders only when they change (the camera never moves), not every frame.
- **The first-song freeze.** The biggest single hitch was in the mirror passes when the first sleeve entered the
  reflections: 200 to 400 ms of pipeline compiling inside an update, every run. SceneKit's compiled pipelines turned
  out to be per command queue: the build-time prepare ran on the mirrors' queue, the live passes on the view's, so
  nothing carried over. Live, the mirrors now render on their own queue (one shared by all of them) into three
  rotating targets (the shaders get the last finished one, so the main pass never reads a texture being written),
  and at build each mirror draws the whole tank once in its own pass (`AquariumSurfaceMirror.warm`; the band crop
  used to cull the sleeve primer). `AQ_MIRROR_VIEWQ=1` restores the old way for comparison. Measured: the song-entry
  hitches (223 and 204 ms in the same run) gone, the window's worst update 9.5 ms.
- **Warm-up registry** (`AquariumScene.registerWarmup(node)`): anything not in the scene at load but drawn later
  (a puffed puffer, the net, a splash, a new effect) registers a node at build. The scene parks a clone, shrunk, a
  hair under the sand for the first 90 updates, so the view and the mirrors really draw it (real lights, shadows and
  sample count), and `prepare(rootNode)` and the host's `view.prepare` see it too. Other workers: register your
  late-appearing nodes here.

**Anti-aliasing cost** (M1 Pro, `.appleTV` preset, layout C with a resting sleeve, 1080p, main pass, paired A/B
deltas, `AQ_FXAA=0 AQ_AB=1`; the machine was shared with six other render jobs, GPU 60 to 70 percent busy before
each run, so absolute numbers are high; the 4x column is four times the delta, what `AQ_GPU_X=4` emulates):

| option | GPU delta 1x | at 4x load | edges in motion |
|---|---|---|---|
| none (baseline 6.5 ms) | 0 | 0 | stair-steps everywhere |
| FXAA (round 3) | +0.16 ms | +0.6 ms | album edges crawl, thin blades dash |
| MSAA 2x | +0.9 ms | +3.7 ms | good, a little step left on the album |
| MSAA 2x + FXAA | +1.1 ms | +4.3 ms | good |
| **MSAA 4x (TV preset)** | **+2.3 ms** | **+9.2 ms** | clean, blades continuous |
| MSAA 4x + FXAA | +2.7 ms | +10.6 ms | clean, a touch softer |
| 1440p drawable, FXAA | +2.4 ms | +9.7 ms | steppier than MSAA 4x after the TV's upscale |
| 1440p, MSAA 2x | +4.0 ms | +15.8 ms | clean |
| 1440p, MSAA 4x | +5.7 ms | +22.6 ms | clean |
| 4K drawable | +8.6 ms | +34 ms | clean, over budget |
| dither pass | about +0.05 ms | +0.2 ms | |
| mirror passes MSAA 4x, 1440 wide | not measurable over the noise (p50 1.2 to 2.0 ms per pass either way) | | reflections clean |

Captures: `_review/aquarium/round4/edges/` (torture clips: the glide drop and a stem-plant patch, round 3 left,
round 4 right, 4x zoom of the panel as the TV shows it; couch-size stills and 3x close-ups).

The torture test: `aquarium-render --app-bench --layout C --drop 4 --arrival glide --at 14 --frames 300
--present 3840x2160 --crop 1000,560,960,540 --zoomk 2 --clip out.mp4` (with `AQ_LIVE=0` it is deterministic).
`--present` resamples to the panel (bilinear, as the TV's compositor), `--crop` and `--zoomk` enlarge with hard
pixels. `--aa N`, `AQ_FXAA=0|1`, `AQ_POST=none` pick the variant. `--app-bench` now defaults to the preset's MSAA.

**Stutter, 5 minute bench** (`AQ_DROP_EVERY=20 aquarium-render --app-bench --layout C --at 302 --frames 9000`, a new
song every 20 s, 15 songs, live, frame by frame; the Mac was shared with six other workers, so these are noisy and
pessimistic. "Before" is this build switched back to round 3's settings: FXAA, 960 mirrors without MSAA, no mirror
budget, mirrors on the view's queue for the first-song compile):

| | before (round 3 settings) | after |
|---|---|---|
| worst update in the window | 233 ms (mirrors 214 ms) | 31 ms (a landing: sleeve 15, equipment 5, mirrors 4) |
| first song's entry into the reflections | 389 ms (mirror compile) | no hitch (none over 50 ms in 5 minutes) |
| update p95 / mean | 40 / 16.6 ms | 11.6 / 8.3 ms |
| main pass GPU p95 / max | 44 / 270 ms | 14.5 / 86 ms |
| governor MSAA step | 1.4 s freeze (compile) | warmed while hidden |

The one remaining long update is the scene's very first live update (about 0.4 s of mirror compiling), which the
app runs in its build task before the tank is on screen. The targets (no frame over 33 ms under `AQ_GPU_X=4`, update
worst under 8 ms) could not be judged tonight: with the GPU 60 to 70 percent busy from other jobs, even 1x missed
vsyncs and the vsync-emulating governor test (`AQ_GOVERNOR=300`, now with `AQ_DROP_EVERY` and a worst-frame report)
fell to 13 fps at every tier. Rerun it on an idle Mac. The update's worst frames are landings (sleeve contact
physics, the sleeve stream's) and mirror passes.

**Memory (round 4).** The Apple TV 4K has 4 GB, and the Mac ran out of memory once tonight. `AQ_MEMREPORT=1` in
`--app-bench` lists what the scene holds (textures counted once by size, geometry by component). Found and cut:

| | before | after | how |
|---|---|---|---|
| fish textures (2048 maps on the puffer and angelfish) | 231 MB of textures | 167 MB | `Quality.maxTextureSize` 1024 on the TV preset: every shipped texture decodes through `AquariumAssets.decode`, filtered down to 1024 (no visible change at 1080p, checked at 2x zoom). Mac preset unchanged |
| three mirror `SCNRenderer`s | each held its own GPU copy of the scene (mirrors off: -220 MB) | one shared renderer and queue | `AquariumSurfaceMirror(shared:)` |
| footprint after frames, `.appleTV`, layout C, a sleeve on show (Mac, noisy +-50 MB) | 1061 MB | 913 MB | |

Biggest holders now (Mac bench, `.appleTV`): textures 167 MB on the GPU (SceneKit also keeps the decoded CPU copy
of every `CGImage`: about as much again), geometry 78 MB (plants 40, hardscape 17, tetras 5.5) plus the renderer
copies, each sleeve 31 MB (a 2448 x 1497 cover, 20 MB, and two 1024 maps; two sleeves while one retires), the
main targets (1080p MSAA 4x: about 66 MB colour + 33 MB depth unless tvOS keeps them memoryless, plus the resolve,
bloom chain and three drawables, about 60 MB), mirrors about 10 MB (three rotating band textures each; their
MSAA and depth targets are memoryless), caustics 3 MB.

Memory budget for the integration (footprint on the Mac bench at `.appleTV`; the TV app should stay under about
1.5 GB so the system never ends it):

| item | budget |
|---|---|
| this branch, everything on, one sleeve on show | 913 MB measured |
| new plants (textures at most 1024, ASTC or shared atlases where possible) | 120 MB |
| new gravel and substrate | 40 MB |
| new species | 60 MB |
| net and splash | 20 MB |
| headroom (second sleeve, silt, transient build of a song) | 300 MB |
| total | about 1.45 GB |

Still to cut (other streams' files): the sleeve's 2448 x 1497 cover texture (1280 wide is plenty at 1080p: -15 MB
per sleeve), and decoded `CGImage` contents in general (SceneKit keeps a CPU copy; `MTLTexture` contents, as the
sleeve does with `AQSleeveTexture`, keep only the GPU copy, and ASTC would quarter them). The fish worker's 2048
sources could ship at 1024.


**Only the TV can confirm.** Whether SceneKit on tvOS keeps the view's MSAA targets memoryless (on the Mac they are
not, so the Mac's +2.3 ms may overstate it); that `SCNView` applies MSAA when a technique (the dither pass) is set
(the HUD's MSAA line says what the host asked for, look at the album's edge); the A15's real cost (the governor
steps to 2x if 4x does not hold); how long the anti-aliasing warm-up adds before the fade-in (6.6 s on the shared
Mac, mostly waiting for the shared Metal compiler; probably 1 to 2 s on an idle device); whether the Frame TV's own
processing sharpens the edges back up (its picture mode should be Movie or Filmmaker, sharpness 0).

**Still open.** Scanned-leaf cut-outs and the sleeve's waterline clip are `discard` edges: SceneKit has no alpha
to coverage, so they keep per-pixel steps (the cut-outs could go to sharpened-alpha blending, plants' call). The
angelfish's fin filaments are sub-pixel geometry and dash in every option; they should be widened to a pixel and
faded (fish's call). Fin edges with hard texture alpha step too.
## Round 4: gravel substrate (the `gravel` stream)

The owner chose fine natural river gravel over sand ("the sand looks very fake still").

- **The tile.** `scripts/aquarium/gen_gravel.py` packs about 3000 rounded, lumpy pebbles (2 to 5 mm, max-composited
  so they overlap and interlock, voids deep) into a seamless 10 cm tile at 1024 px, in mixed wet-stone colours (tan,
  cream, grey, blue-grey, rust, brown, a few dark, granite speckle, veins, milky quartz), muted 20 percent. Outputs in
  `tvos/Resources/Aquarium/textures/`: `gravel_albedo.jpg`, `gravel_normal.jpg`, `gravel_hao.jpg` (height, AO,
  roughness), 1.9 MB together. Loaded once as Metal textures (`MTKTextureLoader`, mipmapped).
- **The bed shader** (`AquariumSand.gravelSurface`, surface modifier): parallax occlusion over a 3.6 mm relief with
  two layers of the tile (B larger, turned 37 degrees) height-blended stone by stone by a low-frequency mask, so no
  repeat can be followed; the march samples one mip level and runs only where the relief moves the picture by more
  than about a pixel. A macro texture (0.5 cm grid, built at scene build) adds mulm in hollows, corners and along the
  back (in the voids), a faint algae tint on stone crowns, colour drift and contact shade. The sleeve's dents
  modifier is merged after it (`AquariumSand.mergeSurface`, called from `AquariumSandDents.install`).
- **The front cross-section**: the same stones seen side-on through the glass, darker lower down, voids deep, the top
  edge broken by the stones (discard). It must be opaque (`blendMode = .replace`): SceneKit treated it as transparent
  and the bed behind showed through its top as a pale haze band.
- **The surface**: the round 3 height field is kept exactly (the sleeve planner's lean poses are sensitive to it;
  `--sleeve-check` lean and glide on A, C, D, E land on the same spots as before), plus gravel heaped 0.15 to 0.4 cm
  against the foot of every stone and root (`contacts`). A few loose pebbles at stone feet, leaf fragments and an
  empty snail shell (`sand.scatter`).
- **Silt off gravel** (colour and count parameters in `Sleeve/`): a thinner, grey-brown puff (380 x k fine instead of
  620), 45 x k heavier grains on short hops, grey mulm deposit film, darker bed bounce; the crayfish's puffs grey-brown.
- **Quality.** `Quality.gravelParallaxSteps` / `gravelParallaxReach`: Mac 14 steps over the whole bed, `.appleTV` 8
  steps on the front 15 cm only. `AQ_GRAVEL_POM=N` overrides the steps (0: normal-mapped only).
- **The snail** moved to an end pane, see `Creatures/README.md`.
- **Bed styles by tank** (`AquariumSand.BedStyle`, `style(for: layout)`, set in `AquariumScene`): gravel everywhere but
  the reef (I: fine coral sand, the same tile drawn at 0.5 to 1.5 mm grains with no parallax, soft ripple marks
  about 4 cm apart in the drawn bed only, shell fragments and coral rubble, a faint warm-grey drift and no mulm or
  algae, shade slightly blue and lifted), the jellyfish tank (J: a plain matte black floor, no scatter) and the
  blackwater creek (F: dark fine sand under the leaf litter). The front strip follows the style. The presets'
  `substrate` tint still applies on top. `--preset` stills now load the shipped assets (they ran before
  `AquariumAssets.searchPaths` was set).
## Vegetation (round 4)

The owner's round 3 verdict was "looks very fake still" and "jagged edges". What changed, by species:

- **Vallisneria.** A plant is a mother crown plus one to three daughter crowns on a runner, each a flat fan of
  tape leaves. About a third of the leaves stop well short of the surface; the rest bow over in a wide arc 3 to 7
  cm under it and trail flat along the surface with the filter current (no more sharp elbows). Olive colour,
  young leaves lighter, old ones yellowing to a brown or melted tip, algae film on some, inner leaves of a crown
  in its shade (baked). About one plant in three has a broken old leaf lying on the substrate beside it. Every
  leaf walks its path before it is built: if it would enter a resting sleeve's volume it is stood up and
  trailed backward, else dropped, so no ribbon crosses a cover.
- **Stem plants.** Rotala and Ludwigia rebuilt from "plastic pine sprigs": longer internodes, fewer stems per
  spot, bare lower stems and missing leaves, low leaves held out and drooping, top leaves turned up, muted
  pink-bronze and copper tips, darker real-leaf albedo, pinnate veins and darker margins in the surface shader,
  the bush darker toward its base.
- **Planted around the stones.** Crypts and small swords tucked at the back and sides of every stone's foot
  (never in front of a cover or in the open sand), and up to three Java ferns on sloping stone faces (rhizome on
  the rock, narrow wavy dark leaves; the sword scan narrowed, so no new draw call).
- **Carpet.** Hairgrass is no longer a lawn: drifts that are thickest near stones and wood and break up toward
  the open front, fuller tufts.
- **Colour and light.** All plants are Lambert (no specular): under water a leaf reflects about 0.2 percent at
  normal incidence, and the PBR sheen washed every upturned leaf grey-white. A plant grade in
  `AQPlantShaders.fragment` (`aq_grade`: saturation 0.88, shaded-side blue 0.55, depth darkening 1.0) makes the side
  turned from the light darker and bluer and the low canopy darker. Swords, anubias and floaters toned to olive.
  `AQ_PL_LM=pbr` brings the old lighting model back for comparison.
- **Edges.** The sword, crypt and anubias scans are edge padded (leaf colour runs under the transparent border, so
  edges and mips never fringe dark) and the alpha cut is 0.1 (was 0.4): the mesh already follows each leaf's
  outline, so the cut only drops empty corners and the scan's soft rim stays. Ribbons and stem leaves are
  outline geometry with no cutout at all, so with the scene's multisampling their edges are antialiased.
- **Pearling.** `AquariumPlantPearls`: 50 pearls (`pearlCount`, scaled by density) tied to stem tops and
  mid-ribbons, each on its own 7 to 22 s cycle in the vertex shader, drifting with the shared flow. One draw call. `AQ_PEARLS=0` switches them off.
- **Round 4b (lead review).** Vallisneria at true jungle-val width (0.95 to 1.9 cm) so it reads as tapes, not
  string, with stronger transmitted glow toward the surface (`aq_trans` 0.55 / 0.40 / 0.09, depth term 0.35 to
  1.3); each wall zone is three or four separate stands of different height and density (`vallisGroups`), thinned
  less on the TV preset (0.8). A leaf that would cross a cover or lean within 14 cm of the front glass is dropped
  (no more lone arcs). Stem bushes 3 to 5 stems per spot (3 to 4 on the TV), cupped and tip-curled leaves, leaf
  undersides 22 percent darker. Swords 18 to 25 leaves of 16 to 24 cm, a sword feature in layout C, crypts 11 to
  17 leaves, anubias 9 to 14. Java fern has its own generated leaf scan (`textures/javafern_rgba.png`,
  gpt-image-1.5, edge padded; source in `art-src/aquarium/plants-gen/`), 9 to 15 leaves, up to three on stones
  and three on the wood. The generated sword leaf looked illustrated and lost to the round 2 scan. Hairgrass
  fewer, 1.5x longer, lighter.
- **Round 4c.** Motion: a Vallisneria tape is no longer a rigid swing. A wave about 24 cm long runs up each
  tape and along its trailing part at about 8 cm/s, neighbours out of phase, and the tape rolls slowly about its
  midrib (vertex shader, `amp > 2`). Tapes are darker and algae-dusted low, blotchy along the length, glow less
  lime. Thin leaves (stems, val, grass) use a lighting modifier (`AQPlantShaders.lighting`) that compresses the
  key light's caustic hot spots before they light the leaf (`aq_causticCap` 1.9; `AQ_PL_CAP=0` switches it off),
  so stem leaves stay green in a hot spot; it divides only by values of at least 1, so no undefined pixels.
  Layout C has a midground (low stem groups, crypts, side val). The owner (23:30) asked that plants may stand in
  front of a cover's corners and edges: `AquariumPlantBed.coverKeep` (-9 cm) keeps only the middle of a resting
  cover clear, ribbons are no longer dropped for crossing a cover (only for leaning within 14 cm of the front
  glass), grass grows round a cover's foot. On the TV preset scanned leaves are built 4 across from every other
  outline row. Hairgrass checked on the `aq4/gravel` branch (throwaway merge): lighter at the foot.
- **Pushers per plant part (round 4c, the owner: fish "warping the visual").** Before, every vertex was pushed by
  its own distance to the body, so a bush bulged like a lens. Now a stem, rosette or tuft (`amp < 2`) is
  measured once, at the point of its own axis level with the body (horizontal distance), and bends as a
  cantilever from its root with its own stiffness, so it moves as one object and leaf shapes never smear. Only
  stems the body touches part (within 0.95 of its radius). Each stem reacts to where the body was 0.05 to 0.35 s
  earlier (from the body's velocity, recovered from the drag spring: drag x 8), a neighbour gets a weak, later
  knock (0.18, within 1.3 radii), and while a slot lets go each stem rings at its own 1.1 to 2 Hz. Leaves flutter
  on a pushed stem. Tapes keep per-vertex bending with a per-leaf stiffness. Only two uniforms per slot: a third
  one turned every plant magenta on the Mac preset (8 slots, too many shader arguments).
- **Also in 4c.** Tapes turn into the surface over 5 to 10 cm and float without roll or bob (they creased against
  the surface clamp); a vein bump (midrib ridge, parallel veins, faded where finer than a pixel); rounded tips.
  Swords darker and each leaf its own olive; backlit glow less lime; stem tops lighter near the light. Checked at
  the 73 cm waterline (`--waterline 73`).
- **Round 4d (night of the 13th).** Pusher slots are never stolen while they still move plants (a school of 60
  saturating the 8 slots no longer pops stems back; a newcomer waits for a free or settled slot). Tapes ease into
  the surface over 8 to 11 cm. Each stem has its own leaf size, tone and lean and the heights spread wider, so a
  bush separates into stems from the couch. Hairgrass lighter for the gravel. Layouts F and G planted (crypt beds,
  tape stands, a sword, low stems). Seagrass for the seahorses (critters' file, small marked edit): the plant
  fragment with the water medium and backlit transmission, tape palette, wider blades with a twist.
- **Round 4e (early on the 13th).** Pusher check by frame differencing (3 s at 30 fps, layout C bush crop): no
  pops (worst frame change 1.3x its neighbours' median, for a 14-fish school and single pushers alike); peak tip
  displacement by design: tetra (r 1.6) 1.4 to 2.8 cm, angelfish (r 4) 3.4 to 7 cm, the album (r about 16) the 8 cm
  cap times the stem's stiffness. Floating rafts: duckweed specks, bigger frogbit leaves on the surface with
  little transmission (dark from below), 3 to 10 cm roots, hard walls; amount per preset (`AquariumOptions.
  floatingPlants`: Jungle 2, Blackwater Creek 1.7, none in River Rock, Jellyfish, Stone Garden). The tape twist
  unwinds over the whole bend (no bow-ties). H's side walls thinned into stands. Stem leaves: crease and edge-on
  darkening. One or two leaves break off, flutter down over a minute, lie and decay.
- **Not done.** No hue-keeping highlight shoulder: tried, it made bright specks that depth of field bloomed into
  green discs. Leaves are single-sided cards with no thickness; no generated leaf textures this round (procedural
  detail and the round 2 scans were judged enough).

Motion is unchanged in kind (length-tuned sway with phase lag up the leaf, travelling gusts, the pushers with
their caps and the spring overshoot); the new geometry uses it as before.

| Layout | Plant triangles round 3 (mac / tv) | round 4b (mac / tv) | Draw calls round 3 (mac / tv) | round 4b (mac / tv) |
|---|---|---|---|---|
| A | 1.58 M / 0.71 M | 1.25 M / 0.52 M | 32 / 25 | 32 / 24 |
| C | 1.13 M / 0.51 M | 1.10 M / 0.47 M | 27 / 21 | 29 / 25 |
| D | 1.05 M / 0.51 M | 1.00 M / 0.49 M | 30 / 23 | 30 / 27 |
| E | 0.93 M / 0.44 M | 0.80 M / 0.31 M | 29 / 24 | 31 / 27 |

(Plant counts include the reef, which is built by the plant bed.) App bench, TV preset 1080p, layout C, quietest
of several runs on a shared machine: GPU 6.8 ms before, 6.3 ms after; update 5.0 ms before, 5.6 after (noise; the
plants' own share 0.28 to 0.30 ms before, 0.31 to 0.34 ms after).
## Tanks, moods and the remote swipe (round 4)

`App/AquariumTankPresets.swift`. A tank preset is a whole tank: `AquariumTankPreset` (name, one-line blurb, layout,
stone, backdrop, community, mood, seed). `cfg.apply(preset)` configures `AquariumStageConfig`; `assemble` then installs
the community through `AquariumCommunityAdapter` and makes `stage.mood` (`AquariumMoodController`).

| Tank | Layout | Stone / backdrop | Mood | Community (data) |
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

### Round 4e and 4f: reef detail, twelve tanks

- Reef: live-rock shader appended to the rock material in marine tanks (bare cream and tan, coralline blotches,
  pits, dark undersides; darkened under Actinic so the glowing animals carry the Night Reef), white coral sand and the
  strip under the glass recoloured in the gravel shader (black in the jelly tank), more zoanthid mats and feather
  dusters, orange and purple bubble tips, a domed toadstool, stronger coral glow, purple sea fans
  (`AquariumReefFans.swift`, the whole fan rocks about its foot), a brighter Reef mood. The octopus cave moved 12 cm
  left (out from behind the album); `scene.openSandPatch` (layout field `openSandPatch`, front left, 12 cm) is kept
  open for the garden eels and the seagrass. Sleeve check I: lean 10, glide 7, dive 10 of 10 (all physically at
  rest; the misses are art partly covered, allowed since the owner's 23:30 note).
- River Rock: the album only in the middle (`authoredSpotsOnly` includes G), cobbles down both sides to the glass, no
  plants round the stones (`AquariumComposition.rockPlants`). Sleeve check G: 10 of 10.
- New presets: Night Reef (layout I, Actinic, `reefbig`), Mangrove (layout D, `archers`, `config.canopy`: roots
  through the surface and overhanging leaves in the air strip, `AquariumLeafLitter.mangroveCanopy`).
- Moods: Low Sun (Twilight Ledge: deep amber key from one side, long shafts), Canopy (Jungle, denser: plant counts
  x1.35). Cardinal Stream uses the `southamerican` community. Jellyfish asks for 14 jellies. The jelly backlight drifts
  blue, violet, teal (`scn_frame.time` in its shader).
- Render tool: `AQ_HIDE=name,...` hides nodes, `AQ_DUMP_MODS=name` prints a node's shader modifier keys.

Render tool: `--preset NAME|all [--mood NAME|all] [--at s] [--level 0..1] --out dir/` (stills),
`--swap-clip "From,To" --out clip.mp4` (2.5 s of the first tank, dim, swap, strike, 5 s of the new one),
`--swap-bench N` (the memory table above). `--quality tv` (default, FXAA as the app) or `mac`.

Cost (M1 Pro, `--app-bench --layout C`, p50 GPU ms, shared machine with other workers' jobs: noisy). "sand" is the
round 3 material (`AQ_GRAVEL_OFF=1`).

| Case | sand | gravel | gravel, no parallax |
|---|---|---|---|
| `.appleTV` 1080p, heavy effects off, no fish (2 runs) | 3.76, 3.73 | 4.04, 4.08 | 4.06, 4.01 |
| `.appleTV` 1080p, full | 5.27, 5.35 | 5.55, 5.67 | |
| Mac 4K, heavy effects off, no fish | 21.8, 21.2 | 23.5, 31.7 | 22.9, 28.9 |

About +0.3 ms GPU on the TV preset (the texture taps, not the parallax, which the TV preset limits to the front 15 cm);
update unchanged (0.8 ms with the heavy effects off, 5.1 to 5.3 ms full, both cases).

## Round 4: the tank as an object, the bubbler, grime, the chest (the `extras` stream)

The owner: "zoom out just a little bit so we can see the thickness of the glass around the sides in the bottom",
"add a water bubbler ... to see some of the current", "a little algae or having the tank be a little bit dirty", and
"a treasure chest that opens randomly and lets out a burst of bubbles".

**Framing** (`AquariumOptions.framing`, default 1.07; `AQ_FRAMING=1` is the old edge-to-edge framing). The frame's
height at the front glass over the tank's height. Same lens position, a field of view 7 percent wider, so the
perspective and the side panes' angle are unchanged and the album and fish are 7 percent smaller on screen. The
mirror bands are in the main camera's NDC, so `bandCenter` and `bandHalf` divide by it (the snail on the side pane,
the side reflections and the surface strip line up as before; checked on A and C). What the wider frame shows, all in
`AquariumTank.buildShell()` (air root, constant-lit shaders, opaque, cut out with `discard` where ragged):
- each end: the side pane seen end on through the front pane's edge, deep green, the polished arris and light piped
  down from the top (brightest at the top), a faint internal reflection, a step in tone at the waterline; the black
  silicone bead squeezed out inside the corner (the four corner fillets are black silicone now);
- the bottom pane's cut edge (green, the gravel above it as a dim brown mottle by total reflection), its arrises,
  the black levelling mat, a sliver of a near-black cabinet top and front;
- the front pane's top edge, a thin line; the room wall darker beside and below the tank.
- The side panes (`AquariumTank.sidePaneFragment`): deeper green toward the back, a faint second reflection from the
  outer face, piped light glowing at the front and back edges.
Gotcha: a shader modifier that outputs alpha below 1 on a material without `#pragma transparent` came out pure
white; and `pow(x, 2.0)` with a negative x is NaN in Metal (white): square by multiplying.

**The glass film** (`AquariumGlassFilm.swift`): one plane a hair inside the front glass and one inside each end
pane, one fragment shader each, alpha blended, not in the mirror passes: the algae (below), small air bubbles
clinging under the waterline (more near the top and the ends), two old water lines above the meniscus, sparse dried
spots above the waterline. `AQ_FILM_OFF=1` and `AQ_SHELL_OFF=1` switch the film and the shell off.

More on the glass and the room: the meniscus on the end panes too (the waterline reads all round), splash droplets
on the glass under the bar after a splash or while the net comes out (they dry over a minute or two; `AQ_GLASS_WET`
to look at them), a very faint window-shaped sheen of the room high on the left of the front pane, and a soft pool of
the bar's light on the wall above the tank with the surface's caustics thrown up onto it (`AquariumTank.addWallLight`,
dark beside the tank). Running drips: a few drops slide down the wet glass to the waterline, a wet trail behind them.
The Settings screen has a "Glass Algae" row (Clean, Light, Lived-in, Grubby; local only, `aquarium.algaeMax`).

**Grime** (`AquariumGlassAlgae`, `scene.glassAlgae`): three grids (front, left, right; 0.5 cm cells) of density
that grow toward a patchy target over days of running time (time constant `growthHours` 30; a quarter of the time the app is closed counts): stronger in the corners, along the
gravel line and just under the surface, lighter in the middle of the front (where a magnet cleaner would go).
Uploaded into r8 `MTLTexture`s in place (at most four times a second), never a rebuilt image. Cleaners graze it
through `AquariumGlassGrazer` (`glassGrazePoints`: position and radius): the snail (end pane, its track over each
song stays clean and slowly greens over), the pleco while it rasps on the front glass (`AquariumPleco.glassRaspPoint`),
the shrimp near the glass; any component may adopt it (the scene scans `animals`, `TimedAnimals` forwards). A
cleaning day every 3 to 6 days (wall clock, live) fades it back to nearly clean over 90 s, so the level cycles from clean to the ceiling and the grazed tracks show on the dirtier days (`startCleaningDay(at:)`;
offline `AQ_ALGAE_CLEAN=t`). Live it persists locally (`UserDefaults` `aquarium.glassAlgae.v1`, about 60 KB; never the
hub) and keeps growing while the app is closed (up to a week). The ceiling is a setting, `UserDefaults`
`aquarium.algaeMax` (default 0.7, reached only late in a cycle; `AQ_ALGAE_MAX`). Offline it starts from a seeded age
(`AQ_ALGAE_AGE` hours, default 24). The film follows the tank light (the key's intensity over the build's).

**The bubbler** (`AquariumEquipment`): a blue-grey porous stone half sunk in the gravel at the back, placed by
`AquariumEquipment.chooseAirstone` (the layouts had it behind the album: now the back spot with the fewest landing
spots in front of it, clear of the heater and pipes and with the column seen past the wood; `AQ_AIRSTONE=x,z`), the
airline along the back under the gravel to a free back corner, up it on suction cups and over the rim. The stream:
about 80 bubbles a second (scaled to the budget), mostly 2 to 6 mm (round 4b: drawn as rings with a bright crescent
and a dark rim, premultiplied alpha, so they survive the MSAA resolve and the haze), starting smaller, growing about 30 percent as they
rise and speeding to their terminal speed (small ones slow, 2 mm and up 23 to 28 cm/s), zigzagging and spiralling,
the larger ones flattening and the largest rocking as caps; each its own sideways slip so the column opens into a
cone; from the couch the column reads through a misty streak of large soft additive puffs riding it (the unresolved
fine bubbles of a real stream); stream bubbles that touch merge (volume kept); at the surface they sit a moment and burst into a small ring,
over an agitated, glittering patch, with faint ripples in the caustics (at most a few of the kernel's eight ring
slots). Thirty percent are fines (0.3 to 0.5 mm) that rise at 2 to 4 cm/s, so the filter current carries them off
sideways through the plants, round the stones; under wood and stone overhangs (`scape.distance` and `normal`) and on
plant stems (`stemObstacles`) they are caught, gather and let go. The plume it drags up is in the flow field
(`AquariumFilterFlow.plume`, `plumeVelocity`: a rising core widening with height, water drawn in low down and
spreading under the surface; it follows the play state), so motes, micro-bubbles and the fish feel it; the GPU flow
the plants and pearls sway in bakes the stone's position at build (`bakedPlume`, 60 percent of full speed) and leans
them into it. Published for other code: `equipment.bubbleColumn` (`AquariumFlowFeature`: base, top, radius, speed),
for fish that play in it (integration: no fish reads it yet). Play state: full stream while music plays, a thin
trickle when paused (`pausedLevel` 0.07). Drawn as camera-facing quads written straight into one of three rotating
Metal buffers with a draw range (no geometry rebuilt per frame), one draw call. `Quality.bubbleBudget` 700 Mac, 480
`.appleTV`. `releaseBurst(at:count:sizes:spread:)` lets other props add bubbles (the chest does).

**The treasure chest** (`AquariumTreasureChest.swift`, `AquariumTankPreset.treasureChest`: on in Blackwater Creek,
Twilight Ledge and Bright Water; `AQ_CHEST=1|0` overrides, `AQ_CHEST_AT=t` forces the first opening): a weathered
plank chest 16 cm wide with dark brass bands, corner brackets, lock plate and hasp, a barrel lid of slats on a hinge,
settled 2.4 cm into the gravel at a slight tilt toward the back or a side, algae and silt baked onto what faces up,
a heap of gold coins and a string of pearls inside. Placed on open gravel toward the back and a side, clear of the
hardscape, the album's spots, the bubbler, the reef and the plant stems. Fixed 30 Hz steps from t = 0: shut; air
gathers (the lid lifts a hair, a few bubbles leak at the seam); it creaks open (0.55 s, a little overshoot) and a
burst of 55 bubbles of mixed sizes (0.4 to 8 mm) goes into the bubbler's system (they rise, merge and burst at the
surface like the stream's), a disturbance startles nearby fish, the coins glint; after 1.2 to 2.4 s the lid drops
shut and puffs silt. Openings every 40 to 150 s (seeded, never on a beat). Published: `scene.treasureChest`,
`lastBurst` (curious fish may come to look: no fish reads it yet), `perch` (lid top and normal, for the crayfish or
the octopus), and its box as an `animalObstacles` entry every update. Round 4b: drawn 1.25x (20 cm). Placement is
for being seen: rays from the camera to six points on the chest, blocked by stone, wood or plant stems, choose a spot
on open gravel in the middle distance, away from the albums' spots; the hard rules are only solid ones (the chest's
own box clear of stone and wood, of every resting album's board volume plus 6 cm in front of its foot, of stems, the
bubbler, the pipes and the glass). With three or more landing spots it may claim one (`AquariumScape.removeLandingSpot`).
Once placed it is solid: `AquariumScape.addPropBox` puts its box into `distance`, `exactDistance` and `contactDistance`,
so fish steer round it and sleeves land on and lean against it.

## Known limits

- The snail on the front glass passes in front of the album's bottom edge for about a third of each song.

- The gravel tile is baked offline (`scripts/aquarium/gen_gravel.py`); the old procedural sand is only the fallback
  when the textures are missing (`AQ_GRAVEL_OFF=1` forces it).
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
| `AquariumSleeveDrop.swift` | The component: arrival choice, the scored pose planner and spot scan, release planning by exact prediction, glide steering, entry, landing, knock, the gate that holds a new drop until the net is clear, splashes, plant pushers, events, sand dents |
| `AquariumNet.swift` | Round 4: the green net (hoop, handle, verlet bag, weave), its choreography and variations, the album in the bag, drops in the air |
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

### The tongs (2026-11-22): the default exit

Justin, 2026-11-22: a pair of long green aquarium tongs, held by a person who is never seen, takes the old album out.
`Sleeve/AquariumSleeveTongs.swift` (the visit, the album's dynamics, the checks, the trace) and
`Sleeve/AquariumTongsModel.swift` (the look). `AquariumSleeveExit.tongs` is the default (`Tongs` in Settings, Album
Exit); a `pull` stored by an earlier build is cleared once (`aquarium.sleeveExit.tongsMigrated`). The pull and the net
stay selectable.

**The tool** (round 2). Long-reach scissor tongs: two straight arms of dark emerald moulded plastic, 1.9 cm wide and
6 mm thick, faceted (bevelled edges, a moulded ridge down the outer face that catches one hard highlight line), running
118 cm from the jaws to a pivot that is always above the frame (no rivet is ever drawn); the last 6 cm (the jaw section
and two ribbed pads, 2 x 3 cm, swivelling to lie on the board) pale grey; the tips open 7 cm. Under water lit like the
album, by the key without its caustic gobo (the gobo striped the arms), at the tank key's level with most of its tint
taken out (green times Night Reef's blue was black). Drawn twice (a copy in the water with the haze and apparent depth, clipped below the
waterline, and one in the air above it), four nodes each: eight draw calls. The meshes are raw geometry sources (an
`SCNBox` with chamfers drew nothing in this scene). Parked as a speck in the sand between visits.

**The visit.** In through the open strip in front of the light bar on a curved path with the jaws opening, a small
splash and bubbles at the tips; down to the album's top edge 25 to 40 percent in from the seeded corner, one pad in
front of the cover and one behind the board, a small overshoot along the arms and back; the jaws close in a quarter
second (they centre on the board) and the board rocks; a beat; the hand draws the edge toward the room and up (the
weight comes on, the foot drags out of the gravel with silt and grains, the trapped air escapes where it lay); the lift
at 26 to 35 cm/s with a hand's unevenness, slower while the album breaks the surface, the tongs sagging a little as the
wet board comes out; out of the top of the frame, tool and album together, in front of the bar. The hand is a
spring-damped follower of its target with a slow drift and a faint tremor. Seeded per song (`AquariumSleeveTongs.choose`):
side, quick (0.82 to 0.94 of the timing, 31 to 35 cm/s) or careful (1.05 to 1.18, 26 to 30 cm/s), and about one visit
in seven a slip (the board slides out of the jaws as the weight comes on and falls back onto its foot; the jaws snap
shut on nothing, reopen, take a fresh grip and lift).

**The album** is a passive rigid plate hung from the grip point (a ball joint at the jaws): gravity less buoyancy per
sample, the inertia of the moving grip, broadside drag and added mass in the water (so its swing there is slow and
heavily damped, and the upward flow trails the lower edge), the edge ploughing in-plane, light damping in the pads, the
hand's slow twist about the vertical; then contacts as impulses on its spin against the gravel, stone, wood and glass
(Coulomb friction: the foot drags). In the air it is a lightly damped pendulum (about 1.1 s); gripped off centre it
hangs corner-down.

**Planned off the render thread, then replayed.** `begin` takes the album's pose and a copy of the bed's dents (under
0.15 ms on the render thread); a background queue simulates the whole visit at 120 Hz exactly as it will run and checks every step:
tool (pads and arms) against glass, gravel, stone and wood, the bar (`Fixture.laneBack`), firm reef bodies and the host
anemone's body; the open pads never into the board; the album never more than 3.5 mm into stone, wood or glass or 8 mm
into the gravel (ploughing); the lift steers forward into the lane near the bar and off the glass. The first grip that
passes is recorded and replayed (the album's pose is set from the record each step). Order: the top edge (the seeded
point, then 0.15 to 0.5 from either corner), then the upper part of either side edge; a flat album by its edges, the
highest first; for each, eight arm directions, the last ones leaning well toward the room (in under a branch). Only if
none passes does the pull take it (logged as an INVARIANT and counted in `--sleeve-check`'s `invariants:` line).
Planning took 13 to 360 ms off the frame in the simulator; the tongs appear when it is done (the album rests,
`pending`). The lift draws the grip toward the room on a planned ease (round 2: chasing the board's centre ran away and
left the board tilted with its foot behind its rest), corrections capped at a hand's pace, and steers away from reef
bodies and from stone and wood. A slip lifts the board about 5 cm before it drops back with silt.

**Published.** `AquariumScene.net` (the jaws as a small hoop while they come in, the album as the hoop once held), the
jaws and the arms' wet length in `movingObstacles`, two plant pushers, splashes. `clearForDrop`: the old album has left
the frame, plus 0.6 s.

Flags: `AQ_TONGS_SIDE=1|-1`, `AQ_TONGS_STYLE=quick|careful`, `AQ_TONGS_SLIP=1|0`, `AQ_TONGS_TRACE=1` (the jaws and the
album four times a second, every planning try, and per visit a line `tongs invariants:` with moved-early, faster,
grip-gap (and its max), tool-solid, album-solid, bar, in-view-at-end; measured on what is published),
`AQ_TONGS_LOG=<path>` (the tongs' lines also appended to a file: the simulator's stdout is not always kept).

### The net (round 4): the old album leaves in a green aquarium net

Justin, 2026-11-12: "can we have the old album be removed via a green fish tank net". The net, every time. Round 3's
retirement (the old sleeve toppled face down, dulled and was buried; the crayfish could haul it) is gone: `retire`,
the topple, the burial and the haul are deleted. `AquariumSleeveHauling` stays as a stub whose `retiredSleeve` is always
nil, and `AquariumCrayfish.haulsRetiredSleeve` is off.

**Look pass 2 (lead review, 23:10).** From the couch the first pass read as a shiny green blob. Now: the hoop is a 5 mm
coated wire inside a matte green fabric binding (about 9 mm, the tape the mesh is sewn into), the handle a 9 mm twisted
double wire, both a mid green with a rim from the tank light so the rectangle and the line up through the surface read
against the dark water; the mesh is lambert (matte, no sheen), a diamond-knotted weave (no thread runs round the bag, so
the narrowing bottom shows no concentric rows), denser and darker; the bag is a limp pocket narrowing to a point, its
shape memory in the water weak (0.45, 0.2 while it holds the album), so it streams behind the hoop instead of holding a
balloon shape. The album's face starts to turn away as it is taken (the turn runs from the take to 1.1 s into the lift,
not over the whole lift), and the hanging album swings as a damped pendulum (about 0.55 s period) kicked by the hoop's
accelerations. Visits are shorter: song start to the new album's entry 3.1 to 9.4 s, mean 5.7 (120 runs; the slip style
was trimmed 0.3 s after that run). The gate also lets the new album go once the old one is most of the way up (lowest
corner within 22 cm of the surface) and 38 cm to the side.

**Variety over the best view (owner, 23:30: "Don't be afraid to allow fish or layout to be in front of the album").**
`weakSpots` is empty and glide is back on A; the random term in the pose score is 3.5 (was 1.2, `variety`,
`AQ_SLEEVE_VARIETY`); a pose with up to 18 of 49 art rays meeting stone, wood or anubias is allowed at a small cost
(`partlyHiddenAllow`, `partlyHiddenCost` 0.8) instead of 50; a twig through the board is still refused. Measured: the
spots now spread (A: rock 19, wood 9, flank stone 2 of 30; C, D, E similar), all at rest, but no partly hidden landing
came up in 24 lean runs: the existing candidates (set back at most 12 cm, a clear fall corridor) rarely sit behind
anything. Real variety (wedged, behind plants, flatter) needs new candidates, not just cheaper ones: next pass.
`--sleeve-check` lines add `partly-hidden`.

**The sticker peels off (round 4, Justin 00:15: "Stickers peel off over a long song and a fish carries one away").**
`AquariumStickerPeel.swift`. On about 60 percent of songs, 2.5 to 4 minutes after the album comes to rest (seeded per
song; `AQ_STICKER_PEEL=s` forces it s seconds after rest), the sticker's farthest corner lifts and curls away from the
board, the peel front creeps across over about 20 s, it hangs by its last edge flapping in the flow for 6 to 14 s,
then comes free and drifts as a thin flexible sheet (a 7 x 5 verlet grid with bending springs, the flow field plus a
flutter, slightly heavier than water) until it settles on the bed, where it stops costing anything. The die-cut outline
and its print (the sleeve's own `MTLTexture`, double-sided) are drawn through the grid. While loose it is published as
`AquariumScene.looseSticker` (`AquariumLooseSticker`: position, orientation, size, resting, grip, `claimedBy`,
`carriedTo`): a fish that sets `claimedBy` and writes `carriedTo` each frame holds it by `grip` and it trails behind
like a flag; it is removed when the carrier reaches the back glass. The next landing's silt covers one lying on the bed
(removed); one still peeling when the net comes tears free and stays. Render tool: `--mock-sticker-fish`.

**Stutter (integrator, 00:15).** Net visits on the merged tank showed 47 to 67 ms sleeve updates. Cause: when a sleeve
came to rest it eased itself off a stone the baked field had let it sink into, in one update, with a loop of full cover
checks (up to 12 x 841 exact distance samples plus 49 rays); the at-rest check also ran the full test up to twice a
frame. Now the ease is one 15 x 15 twig test per update, the rest check runs at most once per 0.4 s and once per update
with coarser samples, and the bubbles and silt step at 60 Hz. Worst sleeve update on C: 24 to 78 ms before, 4.6 ms after
(app bench, `.appleTV`, a song every 9 s, per 30 Hz frame). `AQ_SLEEVE_HITCH` splits splashes and ease, pending,
solver, post, bubbles and the net.

**Pass 3 (after the gravel merge).**
- **Imperfect landings** (owner 23:30): about one landing in three (seeded; `AQ_SLEEVE_IMPERFECT=1|0`) is not the
  textbook lean: shallow (52 to 62 degrees, slid out a little) or steep (80 to 86), turned 11 to 35 degrees off the
  glass, set 4 to 16 cm deeper among the plants, none of the composition penalties, and a pose with up to 18 of 49 art
  rays behind stone, wood or anubias preferred. It arrives by the same fall steering and contacts, so it slides and
  settles into it. If such a pose has no way down the textbook lean is planned instead (layout J has one stone). The
  net takes it from any of these (checked on A to J). About one imperfect landing in three is flat instead
  (`AQ_SLEEVE_FLAT=1|0`): it misses the stones and ends nearly flat on the gravel, face up, tipped 2 to 5 degrees to the
  room, square to the glass in the middle depth band (47 cm of clear bed are needed: in practice the bare floor of J and
  open stretches; elsewhere it leans as above). The net lifts a flat one by its far edge. Not done yet: wedged between
  stones, against the side glass.
- The album now stops a few degrees short of upright in the net, its face still tipped to the light (square upright
  under the overhead bar it went nearly black).
- **Host anemone** (layout I): no pose rests on or brushes `scene.hostAnemone` (its radius plus 3 cm).
- **Stutter on F and H**: the silt step was the unexplained share (up to 22 ms on F): the flow field is costly on the
  dense layouts. The particles, the silt and the loose sticker now read the flow from a coarse cache (8 cm cells,
  refreshed a few cells per update, filled at build), the silt steps at 30 Hz, the particle quads are written by index,
  and the bag's hardscape test is skipped for points far from wood and stone. Worst sleeve update, app bench, `.appleTV`,
  a song every 9 s, per 30 Hz frame: F 15.1 to 6.1 ms (one 11.2 ms frame at the first landing: the contacts), H 11.3 to
  6.4 ms. The landing contacts (600 Hz against the baked field) remain the largest single cost.
- **Warm-up**: the net (wire, binding, bag primers with the vertex colour of the real bag, drops), a sleeve and its air
  copy, the particles and the silt are registered with `scene.registerWarmup`.
- **Look**: seams down the bag's sides (vertex colour, darker); the face starts to turn once the album is upright and
  the turn runs through 1.5 s of the lift (smoother, and no second of the cover square to the room).

**QA fixes (cycle 2).**
- **D11, the album carried from hook to exit**: it hangs from just below its top edge, high in the bag, so its top stays
  at the hoop; the hoop is still in view when the album's top edge reaches the surface; slow through the surface and a
  steady climb out (26 to 34 cm/s, no last dash); the visit ends only once the album has left the frame (the hoop keeps
  rising), and the hanging foot trails away from the glass. After a slip the album is re-tipped (it used to snap back
  into the bag). `--sleeve-check` prints an `invariants:` line: net faults (the album's grip more than 14 cm from the
  bag's pocket once it hangs free, or the visit ending with the album in view) and albums removed in view; run over
  layouts A to K x clean, careful, miss, slip, imperfect and the catch plans: 0 removed in view.
- **D12**: the air copy of a sleeve is not drawn above the tank's top rim (`sl_ceiling`): a new album comes down from
  behind the rim and the light bar, through the air strip, into the water.
- **D8**: the silt, bubbles, grains and drops follow the tank's mood each update (the key's strength, the surround's
  level, the water's haze; the silt's lit side and ambient scaled by the light level) and the silt takes the bed's
  tint (coral sand on I, the jelly tank's dark floor, gravel). `AQ_MOOD_DEBUG=1` prints the levels.
- **D15**: the bag's water medium adds the haze in proportion to the mesh's coverage (it was an opaque dark blue sheet
  in the Jellyfish and Moon Pool tanks).
- `AquariumSandClaims` (protocol, in `AquariumExtensionPoints.swift`): patches of bed claimed by animals (the garden
  eels, the seagrass); no album rests on them. The critters can adopt it with a one-line extension.

**The net** (`AquariumNet.swift`). A 25 x 19 cm rectangular hoop of plastic-coated twisted wire (the tube's section has
two lobes that turn once a centimetre, so the coating catches a spiral of highlights), a short neck, and a twisted
handle 150 cm long that pivots about a hand above the tank (never seen) on the net's side, so it stays steep and leaves
the top of the frame. The bag is a verlet cloth, 24 points round x 6 rings plus an apex, hung from the hoop with a
little slack: in the water it is nearly weightless and dragged hard (it trails the hoop and billows), in the air it hangs
and swings. It collides with the album (it drapes over the part in the bag), a caught fish (it bulges and shakes), the
sand, the glass, and wood and stone (the baked field, every other step). In the water the knit keeps loosely to its
shape behind the hoop (a soft pull toward the rest shape, weaker toward the bottom and while it holds the album), so the
bag is where the contract's frame says it is. It is drawn refined twice over (a four-point
subdivision), so folds are curves. The mesh is a knitted 2 mm weave in a 128 px tile, mipmapped and anisotropic: at couch
size an even translucent green with no moire, close up the threads; it closes up toward grazing (folds and the outline
read darker, as a real net does). Hoop, handle and bag are drawn twice like the sleeve crossing the surface: a copy in
the water clipped below the waterline (apparent depth, haze) and a copy in the air clipped above it, so the handle breaks
at the waterline. Between visits the net is parked as a speck in the sand (not hidden), so its pipelines stay compiled.

**The visit** (a person tidying a tank). In through the surface beside the album (a splash, a few bubbles dragged
down, rings where the handle cuts the surface while it moves); across to the album's top edge with a hand's ease, a
small overshoot and a correction, a slow drift and a tremor; the rim hooks the top edge and pulls it off its lean to just
past upright (as far as the glass allows); over the edge so it goes into the bag; a little work to seat it; then up.
The album is twice the hoop's width: it hangs by the corner region in the bag, tilted (taken off centre), its face
turning away from the room as the handle turns (about 120 degrees through the net's side), the bag draped over the
corner. Silt puffs where it leaves the gravel (and where it falls back, in the slip variation). Through the surface:
one splash as the top edge comes out, water streaming off the lower edges, and a bigger one as the last of it leaves;
drips from the album and the bag once out, each drop that falls back sometimes a small ring. Then out of the top of the
frame. Seeded per song (`AquariumNet.choose`): from the left or the right, and one of

| style | share | what happens | visit to the new drop |
|---|---|---|---|
| `clean` | 34 percent | quick, one hook, one lift (0.82 of the timing) | about 6 to 8 s |
| `careful` | 28 percent | slower, a wider approach, a steadier lift (1.28) | about 10 to 13 s |
| `miss` | 20 percent | the first pull slips off the edge, the album rocks and settles back, the net backs off and hooks again | about 9 to 12 s |
| `slip` | 18 percent | on the first lift the album slides back out of the bag onto its stone, the net settles its grip and goes again | about 11 to 13 s |

**One album in view.** The new sleeve is planned when its song starts, while the old one still stands (so it goes to
another spot), and held until the net is clear: the old one's face turned away (`clearForDrop`) and either the album out
of the water (its lowest corner within 6 cm of the surface, the hoop clear) or the album 55 cm and the hoop 50 cm to the
side of where the new one comes down (a 25 s fallback). Measured, `--sleeve-check 38`, a
resting sleeve and a drop at 3 s, 4 layouts x 3 arrivals x 10 seeds (120 runs): every new sleeve readable at rest; the
new one breaks the surface 0.2 s before to 4.1 s after the old face turned away, and lands 1.1 s or more after it; from
the song's start to the new entry 5.1 to 15.3 s (mean 10.0). (Rerun after the leap pause and the album-based gate.)

| style | A | C | D | E |
|---|---|---|---|---|
| lean | 10 | 10 | 10 | 10 |
| glide | 10 | 10 | 10 | 10 |
| dive | 10 | 10 | 10 | 10 |

(Glide is now 10 of 10 on A too; it stays excluded there until the integration run confirms it.)

**Skips.** A drop due while a newer one is due too is cancelled (its art let go): never two nets, never two albums.
A net in the tank always finishes its visit; a sleeve still falling when the next song starts is taken once it rests.
Checked: four drops 1.2 s apart during a visit (three cancelled, the last drops once the net is clear); a skip while the
first sleeve is still falling (taken when it rests, the third song drops after). The first song (no old album) has no net.

**Fish in the net.** The net publishes `AquariumScene.net` every frame of a visit (phase, hoop pose, opening, bag depth,
velocity, `catchPlan`, `releaseTime`; nil otherwise) and the hoop as a moving obstacle and two plant pushers. The catch
plan is seeded per song: none 42 percent, nearMiss 32, wriggleFree 16, leapFromNet 10. `releaseTime` is under water for
wriggleFree (1 s into the lift); for leapFromNet the lift pauses about a second with the hoop just above the surface, in
frame (a person pausing when a fish starts flapping), and `releaseTime` is 0.25 s into that pause; it is kept current while a hold
slows the visit. It reads `AquariumScene.netCaughtFish`: in the bag, the cloth bulges round the fish (radius 0.32 of its `length`), sags
under its weight (more out of the water) and jerks at each flap (a kick every 0.08 to 0.2 s, sized by `thrash` and
`length`, so a gourami or a puffed puffer moves the bag more), and a thrashing fish holds the lift (the visit runs at 0.3 speed, at most about 1.3 s in all). Splashes:
`AquariumScene.splashes` is consumed and emptied every update (rings in the surface and the caustics, bubbles below for
what went in, drops above, a crown for strong ones); the net appends its own for the hoop and the album. The render tool's
`--mock-net-fish` is a stand-in fish acting out the plan, for filming the net's side alone.

**Cost** (M1 Pro shared with six other render jobs, load average about 20; app bench, `.appleTV`, layout C, live, a
visit in the window; per 30 Hz bench frame, so twice the per-frame cost at 60 Hz): net step mean 0.30 ms (p95 0.7), its
visuals 0.18 ms (p95 0.5), worst single net frame 4.5 ms (noise). Rerun on a quieter machine (load 10, after the
restart): step 0.18 ms, visuals 0.10 ms, worst net frame 0.40 ms (the whole sleeve update that frame 2.1 ms).
Memory, `AQ_DROP_EVERY=8 --app-bench --layout A --at 1 --frames 9000` (34 songs, most skipped by the next one while the
net works): footprint 1192 MB at song 4, 1188 to 1200 MB to song 34, 1074 MB at the end. Flat. The cloth runs
at 60 Hz with 3 iterations; the choreography at 120 Hz.

Flags: `AQ_NET_STYLE=clean|careful|miss|slip`, `AQ_NET_SIDE=1|-1`, `AQ_NET_CATCH=none|nearMiss|wriggleFree|leapFromNet`
(override the seeded choice), `AQ_NET_TRACE=1` (the hoop and the album four times a second), `--mock-net-fish`.
`--sleeve-check` lines of a netted sleeve add `netted=` (when the net took it) and `hidden=` (face away for good, or out).
`AQ_SLEEVE_HITCH` now splits out the net's step and visuals.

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

### Albumlook (overnight, 2026-11-22): the album in the tank's light, in the air, wet, bedded

- **In the tank's light.** The album keeps its own gobo-free key (`keyClean`, near white, floored so a cover read at
  night), but its printed albedo is multiplied by `sl_light`, the scene key's colour and level over `keyClean`'s
  (read from the two lights every update, times `AQ_SLEEVE_LIGHT`, default 0.50, never under a fifth in brightness):
  Night Reef's album takes its blue night, a dim tank's album is dim, and white art is no brighter than the lit bed.
  The fall from the top edge to the foot is stronger (0.62 at the bed, was 0.80), and `sl_bedY` is the sand under
  the FOOT (dent included), not under the centre.
- **Caustics.** The live caustic texture, looked up down the light's slant (as `FishSkinLight`), its bright filaments
  only (level 0 to 3 against level 3), added as emission scaled by the key's level (`AQ_SLEEVE_CAUSADD`, 0.30). Two
  texture taps per album fragment; `-debug.aqSleeveCaustics 0` / `AQ_SLEEVE_CAUSTICS=0` drops them.
- **The part in the air** (`AQSleeveShaders.sleeveAirFragment` on every material of the air copy): no SceneKit light
  (the key and the bar are the light under the water, and the bar hangs behind the board), lit as the tank's other
  things in the air (`AquariumTank.airLitFragment`): the room (`AQ_SLEEVE_AIRROOM`, 1.0), the lit water glowing up
  from just below, the fixture's spill only where the top edge and the back face it (`aq_fixLight`, computed as
  `pushFixtureLight` does). So the room-side face is far darker than the part under water (Night Reef: a silhouette
  with a lit top edge against the bar), crisp, no haze, caustics or tint. An album that has been under water is wet
  in the air: a glossier film and thin streaks of water running down it at about 3 cm/s. The water copy draws the
  meniscus across the join: a thin silvery line just under the waterline, wavering.
- **Wet.** The soak creeps in from the edges: a ragged front at 11 cm x sqrt(wet), wet now linear over 60 s (a couple
  of centimetres within the first seconds), the soaked card 0.55 as bright and a touch richer, a faint tide line. The
  board is drawn bowed a few millimetres (its paper back swells against the laminated front, the edges come
  forward); the physics keeps the build's warp (`physicsWarp`), so falls, plans and landings are unchanged.
- **Clinging air.** 180 bubbles (was 900 specks), 0.5 to 3.4 mm, in loose clusters, drawn as domes lying on the face
  (sprite type 0.25: foreshortened with the board, shrinking with distance). They let go at 0.09 / stick a second at
  rest (stick log-uniform 0.5 to 2.6; 4 percent 5 to 9), faster in the shear of the fall: few are left 10 to 15 s
  after the landing, the last within about a minute. Before, 5 percent were stuck for good.
- **The foot.** Within the last few millimetres above the sand the board takes the bed's colour (`fx.uniforms.silt`),
  grainy and ragged, matte; the contact shade in front of the foot is wider (1.05 of its width, was 0.7). The open
  edge's gap between the sheets is a hairline of shadow (it drew a dark line down the whole right edge).
- `-debug.aqSleeveLook 0` / `AQ_SLEEVE_LOOK=0`: all of the above off (the old look).
- **Round 2 (lead review).** Air part: the tank's own light thrown up off the surface and bed (`sl_airUp`, the key's
  colour and level times `AQ_SLEEVE_AIRUP` 0.6, cubed down in a dim tank), so the print keeps its hue in the air in a
  bright tank and is near a silhouette in Night Reef; running water is a faint vertical darkening with a rare glint.
  Brightness: `sl_light` gain (`AQ_SLEEVE_LIGHT`, 0.75) with a soft shoulder (`sl_ceil` = `AQ_SLEEVE_CEIL`, 0.21 x the bed's luminance x the
  light): tones below half the ceiling pass, highlights roll off, so white card sits below the lit bed. Soak: a wide,
  blotchy front (about 9 cm across, at most 8 percent), done within about 80 s, then evenly about 15 percent darker.
  Caustics: the key's gobo texture at the same (x, z), straight down (continuous with the bed, stretched down a steep
  face), bright filaments only, at most 10 percent added on a face steeper than 60 degrees; the old height-decorrelated
  dapple is off. Poses: never steeper than 77 degrees planned, the gentle pose of dives and glides turned 15 to 21
  degrees (it was within 6: the square rests), a +15 score for anything under 10 degrees off the glass or within 12 of
  upright, the early rests refuse such a pose (`restPoseOK`), and every rest is printed (`Aquarium: album N rests`).
  The two wavy lines across the part in the air are the dried water lines on the FRONT glass (`AquariumGlassFilm`,
  1.25 and 2.6 cm above the waterline): nearer than the board, so drawn over it correctly.
- **A beat in view before the drop (round 2, item F; off by default since round 6).** The release is planned 2.5 cm closer to the water (lowest
  edge about 3.5 cm above it, was 8) and let go gently (12 to 28 cm/s down, was 25 to 55); the board is then held at
  its exact release pose for 0.5 to 0.8 s (seeded per song, `#hold`), swaying a few millimetres as in a hand (the
  sway fades to zero at the moment it is let go), asleep, so no physics runs; then the planned release state is
  restored and it falls as predicted. `AQ_SLEEVE_HOLD=0` drops the hold. It is in `AquariumScene.movingObstacles`
  from its first frame in view (held or falling to the water, not only once in it), `falling = true`, velocity zero
  while held. The app prints `Aquarium: album N held x s above the water before it is let go`.
- **Round 3.** Every board that lands is put to rest at the latest 12 s after it touched the bed (some stayed awake
  on the steering at 600 Hz for a whole song); `Aquarium: sleeve contacts N sub-steps/s` is printed every 10 s. The
  planned turn is at least 0.30 rad (imperfect 0.32). The sticker takes no shoulder (its white type and red ground
  both came out at the ceiling: a dark blot), only a plain gain putting its white at 2.4 times the board's ceiling.
  The plant clear zones (`AquariumScape.inSleeveVolume`,
  `clearZones`, the rosette check in `AquariumPlantBed`) reach as far back as a board leaning 55 degrees, 3 cm wider.
- **Round 4.** Back to print gain 0.75 and shoulder 0.21 (round 3's 0.58 and 0.15 flattened the covers); the sticker
  keeps its plain gain and is drawn opaque (its geometry is die-cut; in the blended pass the clinging bubbles over it
  left a dark disc for the first second). The ease off the hardscape at rest now slides a board whose hit is in its
  lower half forward along its face (standing it up about its foot barely moved a low rock tip), up to 80 steps; the
  12 s forced rest only freezes a board that is clear. Every rest prints `deepest penetration X mm (mid-plane)` and
  the least clearance in front of the cover (`logClearance`).
- **Round 5.** Rock through the board: the drawn rock stands up to a centimetre proud of the distance field the
  contacts and the pose solver use; they now keep 1.1 cm off it (`AquariumSleeveDrop.rockPad`, `AQ_SLEEVE_ROCKPAD`),
  and the rest log samples both faces 29 x 29. The board is drawn 8 mm thick (`drawnHalfThick`). The sticker takes the
  board's light with a shoulder 2.4 times higher (a plain gain blackened it in the shade, mid-drop). The silt film on
  a standing board covers only the last few centimetres; the carpet is cleared under a leaning board's footprint
  (`AquariumScape.clearZones(includeLeans: false)`); the contact shade is wider and darker behind the board. Landing:
  a fist-sized silt puff where the first corner strikes (`AquariumSilt.puff`), the edge roll halved, and a drawn-only
  damped rock of the board about its foot after it rests (2.2 degrees, about 1.5 s).
- **Round 6.** The held beat is off by default (`AQ_SLEEVE_HOLD=1` turns it and its low release on; the default
  release is the pre-round-2 one). A face turned down from the key gets a fill from the bed (it went black, a board
  coming in back-first). The exits' silt puffs are short (their 15 to 25 s haze sat at the new album's foot). The
  contact shade wins over the silt deposit in the dent texture (the deposit cancelled it) and is wider and darker
  behind the board. A falling board is published to the fish 3 cm thicker on each face.
- **Round 7: never onto a big animal.** The plan snapshots the animals 8 to 60 cm long (`bigAnimalSnapshot`) and a
  pose whose rest slab or way down holds one within 10 cm costs 12 or more (`bigAnimalRoom`), so it goes to another
  spot when there is one. At release, when the fish worker's gate (`FishAlbumFear.corridorClear`) has waited 4 s, the
  spot is banned for this song (with the old album's spot) and the drop is planned again off the render thread, up to
  twice, then it goes regardless. Logged: `gate wait begins`, `re-planned (n)`, `let go regardless`.
- **Round 8.** `weakSpots[.d]` holds the stone under the driftwood arch again: the arch wood over a board there leaves
  the tongs no grip (the invisible pull took it); it is taken only when no other spot is free.
- **The pale disc.** The record's ring in the wrap's normal map caught the bright surround in the clear coat as a pale
  disc that popped in for a frame or two while the board rocked (gone with `AQ_SLEEVE_EXP=nocoat`); the coat's
  roughness is now at least 0.45 (a broad soft sheen).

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
`debug.aquariumFPS 60`, `debug.aquariumAA 2`, `debug.aquariumFXAA NO`, `debug.aquariumDither NO`, `debug.aquariumTier 0...7`.

`Quality.appleTV` (round 4): drawable 1920 x 1080 (`renderScale` 0.5; the TV upscales), 30 fps, MSAA 4x with a
dither pass (no FXAA; the governor steps to 2x, then FXAA, before the drawable shrinks), no SSAO or depth of field,
8 shaft sheets, 240 motes, mirrors 1440 wide with MSAA 4x refreshed every other frame, 512 caustics, half the
plants, key shadow 2048 with 8 taps. `antialiasing`, `fxaa`, `dither`, `renderScale` and `framesPerSecond` are hints the host view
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
