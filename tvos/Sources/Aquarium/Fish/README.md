---
title: "Aquarium fish: the shared rig and the cardinal tetra"
created: 2026-11-11
modified: 2026-11-22
version: 3.3
author: Claude Opus 5.5 (claude-opus-5-5); round 3 midwater: Claude Fable 5.2
tags: [aquarium, scenekit, apple-tv, fish, animation, look-development]
---

# Aquarium fish

The fish system for the Aquarium Now Playing style (spec: `docs/designs/aquarium.md`, "The
cast", "Fish: how they are made", "Behaviour"). One species-neutral rig (swim deformation,
locomotion, small life, a minimal brain) and the cardinal tetra built three ways for the
Phase 0 bake-off. Fish construction and swim formulas are adapted, with permission, from the
KSK BAITS Bass Aquarium by kskbaits (`docs/designs/aquarium-ksk-notes.md` sections 2 to 6).

## Files

| File | What it does |
|------|--------------|
| `FishSpecies.swift` | `FishSpecies` (every number a species needs), `FishMethod` (A, B, C), `FishGait`, fin and pectoral specs; `FishSpecies.cardinalTetra` |
| `FishAssets.swift` | `AquariumFishAssets` (settable `baseURL`, loads `fish.json`, plates, `mesh.bin`), `FishOutline` (monotone cubic outline) |
| `FishSwimShader.swift` | The geometry shader modifier (the swim), the skin surface modifier (iridescent stripe, silver), the fin surface and translucent fragment modifiers, `FishSwimUniforms` |
| `FishGeometry.swift` | Ring body from the outline, fin grids, pectoral fans, eyes; `FishMeshBuilder` |
| `FishSkinPainter.swift` | Method A: the tetra skin painted in code (zones, stripe, scales, normal map), rayed fin textures, the eye |
| `FishPhotoSkin.swift` | Method B: side and top plates baked onto the ring body's UVs; plate textures for fins |
| `FishModel.swift` | `FishTemplate`: geometry and materials per species and method; per-fish instances |
| `FishLocomotion.swift` | `FishMotor`: thrust, drag, turning, gaits, the C-start, pectorals, fins, breathing, eyes; `FishIntent` |
| `FishSchool.swift` | `AquariumFishSchool` (an `AquariumAnimals` component): the brain, disturbances, `react(to:)` |
| `FishScull.swift` | The `.scull` gait (`FishMotor.stepScull`), `FishScullSpec`, `FishScullState`, `FishSpecies.angelfish`, `FishSpecies.named` |
| `FishScullShader.swift` | Angelfish shader pieces: tall soft median fins, ventral filament pendulum, the membrane fin surface, the silver sheen skin surface |
| `AngelfishModel.swift` | `FishTemplate.makeScull`: the angelfish three ways; `AngelfishPainter` (method A skin, fin atlas, eye; method B photo fin alpha), ventral ribbons |
| `AngelfishPair.swift` | `AquariumAngelfishPair` (an `AquariumAnimals` component): the pair's brain, startle to cover and the cautious return, posturing, chasing a loitering tetra |
| `AquariumCast.swift` | `AquariumCast.install(in:scale:seed:)`: the standard cast (25 tetras, the angelfish pair, the puffer) at 1.5x, default builds, wired together (round 2) |
| `FishSociety.swift` | `FishSociety`, `FishBody`: how the species see each other; `AquariumScene.pushPlants` (round 2) |
| `FishPathGrid.swift` | A 5 cm free-water grid and a breadth-first path round wood, rock and sleeves, for the puffer when its straight way is shut (round 3) |
| `AquariumCommunity.swift` | Round 4: `AquariumCommunity` (the roster as data), `AquariumPopulation` (back-of-tank traffic), `FishVisit`, `FishShade` (the murk), `AquariumVisitorGroup` |
| `FishNet.swift` | Round 4: `FishNetView` (the net's hoop and bag as a moving obstacle: distance, approach, escape), `FishNetWatch` (the big fish), `FishNetCatch` (the caught tetra's stages) |
| `FishProfiler.swift` | Per-section CPU cost of the cast (brain, motor, apply per species), on with `AQ_STATS=1` or `--react-check` (round 2) |
| `Pleco/AquariumPleco.swift` | The bristlenose pleco on the front glass (round 3): cling, creep, let go, swim to glass or stone, startle, a solid for the other fish |
| `Pleco/PlecoShader.swift` | Its geometry modifier: body wave and bend, fin sculling, the oral disc's rasp, gill openings and throat, the CLING clamp onto the belly plane |
| `Gourami/GouramiSpecies.swift` | `FishSpecies.pearlGourami` (round 3), built through `FishTemplate.makeScull` like the angelfish |
| `Gourami/AquariumGouramiPair.swift` | The pearl gourami pair (round 3): upper water and plants, feelers reaching and touching, air gulps at the meniscus, startle and slow return |
| `Eyes/FishGaze.swift` | Round 4: `FishGaze` (two independent eyes: saccades, fixation on interests, counter-rotation), `FishLookField` (the tank's interests each frame) |
| `Eyes/FishEyePainter.swift` | Round 4: `FishEyeLook` and the built eye's texture (pupil, iris ring, rim) |
| `RummyNose/`, `Harlequin/`, `TigerBarb/`, `ZebraDanio/`, `Ram/`, `ClownLoach/`, `Discus/` | Round 4: one `FishSpecies` each (gait, school shape, band, darts, eye) |
| `Community/AquariumCommunity.swift` | Round 4: named communities (`presets`) and `install`, used by `AquariumCast.install(community:)` |

Assets: `tvos/Resources/Aquarium/fish/<species>/`, made by
`python3 scripts/aquarium/pack_fish_assets.py [species]` from `art-src/aquarium/fish/<species>/`
(the puffer: `pack_puffer.py`). The tetra ships a decimated mesh: first
`Blender -b --factory-startup --python scripts/aquarium/decimate_fish_mesh.py -- art-src/aquarium/fish/tetra/mesh/obj 0.14 1024`
(see "Round 2" below), then the pack script picks up `fish_lod.obj` and its re-baked maps.

## Using it

```swift
AquariumFishAssets.baseURL = folderHoldingSpeciesFolders   // the app: its bundle's Aquarium/fish
let cast = AquariumCast.install(in: aq, scale: 1.5, seed: 0)   // the whole cast, the way the app should do it
aq.disturb(AquariumDisturbance(position: p, strength: 1, time: t))   // every species picks it up
```

One species by hand (look development): build it from a scaled species and give the components one
`FishSociety` so they see each other:

```swift
let school = AquariumFishSchool(scene: aq, species: FishSpecies.cardinalTetra.scaled(by: 1.5), methods: [.mesh], count: 25)!
school.society = society
aq.addAnimals(school)
```

The school also picks up every new entry in `context.disturbances`, so the sleeve only needs
`aq.disturb(_:)`. `methods` is cycled over the fish (`[.procedural, .photo, .mesh]` gives the
mixed school). `obstacle` takes the hardscape's signed distance once it exists.

Render tool (look development):

```sh
swift build -c release --package-path tvos --scratch-path /tmp/smartdisplay-aq-fish-spm
R=/tmp/smartdisplay-aq-fish-spm/release/aquarium-render
$R --clip 0 15 --size 1920x1080 --fish tetra:B --out school.mp4            # product view
AQ_OFF=dof $R --clip 0 12 --size 1920x1080 --fish tetra:C --zoom follow,5 --out close.mp4
$R --still 3 --fish tetra:ABC --lineup --zoom 0.5,0.53,9 --out lineup.png  # A B C side by side
$R --clip 0 15 --fish tetra:B --disturb 6,2,46,-12,1 --out startle.mp4
```

| Flag or variable | Meaning |
|------------------|---------|
| `--cast` | the standard cast through `AquariumCast.install` (round 2) |
| `--cast-scale k` | size of every species relative to life (default 1.5; tetras included since round 2) |
| `--test-stems row\|grove` | synthetic firm plant stems (drawn as dark rods) the fish must weave round; the real ones come from `AquariumScene.stemObstacles` |
| `--zoom tetraN,s`, `angelN,s`, `puffer,s` | the crop follows that tetra, that angelfish, or the puffer |
| `AQ_STATS=1` | also prints the fish cost per section after a clip (`FishProfiler`) |
| `--fish tetra:A`, `:B`, `:C`, `:D`, `:ABCD` | build method(s); several letters cycle over the fish; default C |
| `--fish-count N`, `--fish-assets dir` | school size (25); asset folder (default `tvos/Resources/Aquarium/fish`) |
| `--lineup` | one fish per method pinned side by side, swimming in place (a treadmill) |
| `--zoom cx,cy,scale` / `follow,scale` / `fishN,scale` | a crop of the 4K frame (the camera never moves; only its projection narrows); fixed, following the school, or following fish N. Use `AQ_OFF=dof`: depth of field is computed for the full frame and turns to mush when cropped |
| `--disturb t,x,y,z,strength` | `aq.disturb` at time t (repeatable) |
| `AQ_FISH_MODE=travel\|mill\|pause` | hold the school in one mode |
| `AQ_FISH_HIDE=pecs,fins,eyes,body` | hide parts (material name prefixes) |
| `AQ_FISH_LOG=file.csv` | fish 0 per frame: t, speed, drive, amplitude, beat Hz, yaw rate, bend, x, y, z |
| `AQ_LINEUP_YAW=rad` | heading of the line-up |
| `AQ_DEBUGCAM=top`, `AQ_DEBUGCAM_SCALE=cm` | kinematics only: an orthographic camera straight down on the school (to see the body wave and the C-starts) |

## Round 2 (branch `aq2/fish`)

Justin's calls after Phase 0: the generated mesh for every species, every fish at least 1.5x life size,
and "do all the things that make it look less fake".

### The cast and the scale

- `AquariumCast.install(in:scale:seed:tetraCount:...)` builds the 25 tetras, the angelfish pair and the
  puffer, adds them to the scene (big fish first) and gives them one `FishSociety`. `seed: 0` keeps the
  scene's own random streams; other values fork new ones. `AquariumCast.defaultMethods` holds the builds:
  tetra C, angelfish C, puffer D. `defaultScale` is 1.5.
- `FishSpecies.scaled(by:)` and `PufferSpec.scaled(by:)` make a bigger fish dynamically similar (Froude
  scaling), so it reads as a bigger fish and not a sped-up small one: length x k, speeds in body lengths per
  second / sqrt(k) (so cm/s x sqrt(k)), tail, fin and breathing rates / sqrt(k), accelerations in body
  lengths per second squared / k, glide and slip times x sqrt(k), turn rates / sqrt(k), quadratic drag / k.
  `timeScale` (sqrt k) stretches the motor's fixed timings (C-start stages, flicks, saccade waits, yawns,
  the puffer's gulps); `sizeScale` scales the brains' absolute margins (glass, floor, reach, refuge
  clearance). School spacing, separation and avoidance look-ahead are in body lengths and follow by
  themselves; reaction reach grows with sqrt(k).

### The tetra on the mesh (C versus D)

- The Meshy tetra is 31 k triangles; 25 of them were 0.77 M triangles a pass, drawn again by the shadow
  and three mirror passes. `scripts/aquarium/decimate_fish_mesh.py` (Blender, background) welds it (the
  export is split at every atlas seam), decimates it symmetrically to 4.3 k triangles, unwraps it afresh
  and bakes the full mesh's albedo and ORM onto the new atlas with Cycles. Decimating through Meshy's
  atlas directly tore it (pale and dark cracks across the flank). The baked tangent-space normal map did
  not match the app's tangents and shaded in blotches, so the pack script derives a fine relief normal from
  the albedo instead (scales, lateral line). 25 tetras are now 108 k triangles.
- Method D (`FishMethod.meshPhoto`, `FishPhotoSkin.photoOnMesh`): the photo plates re-projected onto the
  mesh, the puffer's recipe. Compared at 1.5x in the tank and up close, C won: the photo on the mesh
  smears the photo's fins into the belly as red streaks and bands near the throat, and C's own atlas
  already has two differently painted flanks. D stays available (`--fish tetra:D`).

### Less fake

- **Stems.** `FishObstacleField` now probes the plants' stems (`AquariumScene.stemObstacles`, through
  `FishStemIndex`, a 10 cm grid rebuilt when the list changes): firm stems (softness < 0.85) bend the
  wanted direction like wood does, softer ones are approached closer, and stems with softness < 0.3 are
  also a hard limit after each step. Leaves (softness >= 0.85) are not obstacles: every fish appends an
  `AquariumPlantPusher` (radius about half its length, its velocity) to `AquariumScene.plantPushers` each
  update so they part. Tested with `--test-stems` while the plants on this branch publish none.
- **Flanks.** `FishPhotoSkin.flankWarp`: on photo skins (B, D, the puffer's D) the left flank samples the
  photo through a gentle warp (a few millimetres of the real fish) with its own fine mottle, and the right
  flank gets a weaker mottle of its own.
- **Angelfish fins.** The membrane surface gives dark pigment a smoky grey where light comes through, a
  sheen where its rays catch the light from above and a faint rim, so the black parts read against dark
  water. The fins' sideways flex is capped below the gap to the caudal and, behind the body, follows the
  caudal's flex, so in a hard turn the dorsal tip no longer swings through the tail.
- **The puff** (`PufferMotor.stepPuff`, `PufferShader`): three or four gulps, each opening the mouth and
  jumping the body a size (each smaller than the last), a little forward lurch with each; the stretched
  skin rises in small bumps each carrying a pale prickle (staggered, jittered cells shared by the geometry
  and the surface, more on the belly and lower flanks), the belly goes tight and creamy white; the fins
  stick out about 65 degrees and paddle frantically in irregular flurries; the ball bobs, rolls and turns
  helplessly (noise and the flurries tip it about); then the water goes out in three or four spurts, each a
  quick release with the mouth open and a jolt backwards, then a pause, then the shake.
- **Recovery.** Tetras: boldness spread wider (fear fades in 3 to 18 s) and each fish schools mostly with
  fish about as frightened as itself, so bold scouts go to look first, then small groups, then stragglers
  (review log, drop at 4 s: 2 fish within 25 cm of the sleeve at 16 s, 6 at 25 s, 11 at 30 s, 18 at 35 s, then they drift off again). Angelfish: hide 8 to 13 s (was 12
  to 20), longer and quicker creeping legs, fewer retreats, faster calming; they are back to normal life
  within 30 to 45 s.
- **Between species** (`FishSociety`): tetras part round the angelfish and the puffer (personal space
  grows in front of a moving big fish and round a puffed puffer) and bolt, with a C-start, from a fish
  coming at them fast. The angelfish keep clear of the puffer, posture to each other now and then (squared
  up, heads dipping, a shimmy), and chase off a tetra that loiters in front of one for a couple of seconds
  (a short rush with real tail beats, then back). The puffer watches and follows tetras and angelfish.
- **Idle life.** Tetras hover facing into the current and shuffle, peck at stems and the sand (an approach,
  one to three lunges with the mouth open, back to the school), yawn now and then (jaw wide, gill covers
  flared, fins spread, a snap shut), and rarely scratch (a dive to the sand, a roll onto one flank and a
  flick along it). The angelfish and the puffer yawn too. Gill covers, mouths, eye saccades (built eyes)
  and the pectorals' constant adjustment were already there.
- **Motion blur.** Not attempted: the C-start lasts 3 to 5 frames at 30 fps and a per-fish smear risked
  looking cheap; the time went into the list above instead.

### Cost

`FishProfiler` per scene update (M1 Pro, `--react-check`, 30 updates a second, layout A):

| Case | Brains | Motors | Apply (poses, uniforms, pushers) | Total |
|------|--------|--------|----------------------------------|-------|
| Before (Phase 0 code: tetras B life size, angelfish C and puffer D at 1.5x) | 0.07 ms | 0.07 ms | 0.73 ms | 0.87 ms |
| After, the cast at 1.5x, calm | 0.12 ms | 0.06 ms | 0.64 ms | 0.81 ms |
| After, with 26 firm stems | 0.17 ms | 0.07 ms | 0.48 ms | 0.72 ms |
| After, with a sleeve drop (60 s) | 0.24 ms | 0.09 ms | 0.70 ms | 1.02 ms |

Measured while rendering 1080p clips it reads 2 ms (the render competes for the caches). The fish were
never the 16 to 25 ms scene update: with only the puffer in the tank the update is the same, so that time
is elsewhere (plants, sleeve, SceneKit's own work). The biggest fish cost is setting SceneKit uniforms
(about a microsecond each): materials now get only the uniforms their shaders read
(`FishUniformMask`), which cut the tetras' share from 0.55 to 0.35 to 0.45 ms. Flow sampling moved from
120 to 30 Hz, the neighbour search allocates nothing, and the hardscape normal is only worked out when a
probe is near a surface. On the A15 expect roughly twice these numbers: well under the 3 ms budget.

### Known limits (round 2)

- The decimated tetra has a re-baked atlas at 1024 px and an albedo-derived relief instead of Meshy's
  normal map; up close (15x crop) it is a little softer than the 31 k mesh.
- Tetras on the mesh have painted eyes: no saccades (the angelfish and the puffer have built eyes).
- The puffed puffer's pectorals point toward the camera in a three-quarter view and read as thin dark
  slivers; the belly underside still shows soft banding; prickles are a cell pattern, regular up close.
- Species coupling runs at the frame rate (each component reads the others' last published bodies), so
  it is not exactly reproducible across frame rates, like the fish and sleeve coupling before it.
- No motion blur.
- The puffer and the angelfish pair still drift into the same patch of water too often (the pair's give-room push
  is gentle and the puffer likes to watch them); in a 30 s clip they overlap on screen for several seconds.

## Model space and the swim shader

Every fish, however it is built, is in one model space: nose +X, total length 1, x in
[-0.5, 0.5], up +Y, the fish's right side +Z, `s = 0.5 - x` from the nose (0) to the tail tip
(1). The node is scaled by the length in cm and placed under `waterRoot` in true cm.

`FishSwimShader.geometry(constants, part:, tangent:)` makes one program per species, part and
method. Per vertex: (1) the part's own pose (pectoral swing about its hinge, eye turn, median
fin fold and flutter, gill cover and jaw); (2) the spine, a circular arc of curvature
`bend.x` about `pivot` (exact in length, so no stretch: the turning bend and the C-start are
the same term); (3) the travelling wave `A (e0 + (1 - e0) s^2) sin(k s - phase)`, the caudal
lagging by `wave.w`, each section rotated by the local slope. Normals and tangents are
rotated with it.

Uniforms (`FishSwimUniforms`, all float4): `fs_wave` (phase, amplitude, 2 pi / wavelength,
caudal lag), `fs_bend` (curvature, head lift, flutter phase, fin erection), `fs_fins` (right
and left pectoral angle, breath, gape), `fs_life` (eye yaw, eye pitch, spare, spare), plus
`fs_flash` read by the skin surface. They are set per fish on its own material copies:
values set on an `SCNGeometry` only bind to modifiers installed on the geometry itself, not
to its materials' modifiers (found the hard way: the fish swam rigid). Copies share textures
and programs. Do not reuse these argument names in a second entry point of one material
(SceneKit then draws magenta); the surface modifiers use `fs_iridGlow`, `fs_silver`,
`fs_flash`, `fs_backlit`.

Part codes (`FishShaderPart`): `body`, `medianFin` (dorsal, adipose, anal, caudal, pelvic),
`pectoral`, `eye`. Each part is its own geometry element and material.

## Locomotion (FishMotor)

- The phase is integrated: `phase += 2 pi f h` with `f = beatF0 + beatF1 * drive`. Speed is
  never set: thrust `K * drive * (0.5 + sin^2 phase)` (two pulses per beat), forward drag
  `v / glideTau + quadDrag v |v|`, sideways slip dies with `slipTau`. So a kick accelerates,
  a coast decays, and the body straightens while coasting.
- Gaits: `burstCoast` kicks when speed falls below a random fraction of the wanted speed (or
  when a turn is needed: fish turn on the kick), beats 1 to 2.5 times, then coasts.
  `steady` holds drive at the level that balances drag. `hover` and `bottomHop` are hooks
  (below).
- Turning: the yaw-rate cap depends on the gait (`turnBeat`, `turnCoast`, `turnHover`); the
  spine bends by the path curvature in body lengths, `-yawRate * L / max(v, 1.3 L)`; the fish
  banks into fast turns.
- C-start (`startle(awayYaw:strength:)`): stage 1 (60 ms) bends into a C and turns the head
  away, stage 2 (90 ms) reverses the bend and throws the fish forward to `escapeSpeedBL`, then
  a hard burst-and-coast flight; it rolls (the flash) and `fs_flash` lights the stripe.
- Small life: pectorals folded in a burst, open in a coast (more when braking), sculling in a
  hover with irregular flicks; median fins fold when bursting; gill and jaw breathing faster
  with exertion; eye saccades every 0.35 to 2 s that lead turns.
- Everything is stepped at a fixed 1/120 s from t = 0 by the school (a seek backwards
  re-simulates), from forks of `scene.random`. Same seed and time, same frame.

## Brain (AquariumFishSchool)

School modes travel, mill, pause (hover), chosen by the seeded generator. Per fish: boids over
the 7 nearest neighbours within `schoolRadiusBL` (alignment outweighs cohesion), separation,
weak goal seeking, a smooth personal wander, look-ahead glass, floor and surface avoidance,
the species depth band, and individual darts. `react(to:)`: fish within `25 + 60 * strength`
cm C-start away after 12 to 42 ms plus distance / 320 cm/s (the startle ripples through the
school); the alarm then tightens and speeds the school, pushes it away and down, and decays
with a 9 s time constant so the school regroups and calms. The full state machine (graze,
rest, hide, peek, emerge, recovery order across species) is the next phase; it should replace
`think(_:)` and keep `react(to:)`.

## Reaction to the sleeve (integration)

The tetras: each fish keeps a personal fear that fades with its own time constant (4.5 to 13 s), so bold fish rejoin
first and the school comes back strung out; while frightened they hold toward a refuge on the far side of the tank,
low and back; once the school's alarm is down they drift over to look at what fell in. In the real tank they keep
away for 12 to 25 s and are back around the sleeve 20 to 35 s after the drop. The angelfish hide 12 to 20 s (scaled
by fear) before peeking and creeping back, so they return after the tetras. The puffer watches a falling sleeve, goes
to inspect a new one 2.5 to 4.5 s after it comes to rest (first, before the others), and a close landing sometimes
makes it puff (`puffOnStartle`).

## Notes for the puffer and the angelfish

Reuse as is: `FishMotor` (thrust, drag, turning, C-start), the swim shader, `FishTemplate`
method C (the Meshy mesh, split by `pack_fish_assets.py` into body, median fins and pectorals),
method B's plate bake, `AquariumFishSchool` with `count: 1` or 2 (or write a thin component
around `FishMotor` with your own brain).

1. Assets: `python3 scripts/aquarium/pack_fish_assets.py puffer` (or `angelfish`). Check
   `fish.json` `mesh.groups` and `mesh.hinge`: the pectoral split is a heuristic tuned on the
   tetra (wide, low, behind the gills). For the puffer the reported rest angle is 2.22 rad
   (pointing forward), so look at the split with `AQ_FISH_HIDE=pecs` and adjust the test in
   `build_mesh()` if needed. The angelfish outline includes some fin base (silver on grey).
2. Species: add `FishSpecies.puffer` / `.angelfish` next to `cardinalTetra`: length, `eye`,
   `gillS`, `mouthS`, `pectoral` (hinge in s, h, |z|), fin specs for methods A and B, wave
   numbers (body-caudal fish: smaller `tailAmp`, longer `wavelength`, lower `beatF0/F1`),
   `thrustBL`, `glideTau` (a puffer has huge drag: short glide), turn caps, depth band, and
   `gait = .hover`.
3. Hover-sculling (both): the hook is `case .hover` in `FishMotor.step`. Today it brakes, sculls
   toward the intent direction and keeps a tiny body wave. Extend it: thrust from the pectorals
   and the dorsal and anal fins, not the tail (`drive` near 0, so the body stays still); the
   pectoral sculling amplitude and rate from the wanted speed (`pecHz`, the `sculR/L` lines); a
   yaw from pectoral asymmetry. For the angelfish add dorsal and anal undulation: the
   median-fin branch of the shader already has a flutter term (`fs_bend.z`, `edge`); make it a
   travelling wave along the fin base with its own amplitude (use the spare `fs_life.z/w`).
4. Tall fins (angelfish): `FishShaderConstants.dorsalBase/analBase` drive the fold; the
   angelfish's fins are most of its height, so fold less (`0.55` and `0.45` in the median-fin
   branch become species constants) and keep `erect` high in hover. Long trailing filaments
   (ventrals) want their own part with a lagging sway.
5. Inflation (puffer): add a uniform (use `fs_life.z` for inflate 0...1) and a body-part term
   in the shader: push vertices out along the section's radial direction toward a sphere,
   `p.yz = mix(p.yz, normalize(p.yz) * R(s), inflate)` with `R(s)` a sphere profile, fins left
   at the surface; skin stretch is free with method B (the plate stretches); spines can be a
   normal-map channel that strengthens with `inflate`. Drag and buoyancy change while inflated:
   raise `quadDrag`, add an upward drift in `FishMotor`. The trigger lives in the brain (unprompted
   every several minutes, or from `react(to:)` close by).
6. Eyes that track (puffer): `fs_life.x/y` turn built eyes (methods A and B). Method C eyes are
   painted on the mesh, so for a tracking puffer either add built eyes over the mesh (copy
   `FishGeometry.eyes` into the C branch, hide the painted ones with a decal) or use B.
7. Materials: `FishTemplate.skinMaterial` applies the water medium, caustics come from the key
   light's gobo, shadows from the key light, mirrors from the category bit set by `addAnimals`.

## Costs (M1 Pro, Mac render tool)

25 tetras, 4K, 4x MSAA, average of 60 frames (render plus readback, `AQ_BENCH=60`):

| Case | All tank effects | Lean (`AQ_OFF=mirrors,surface,shafts,ao,dof`) |
|------|------------------|-----------------------------------------------|
| No fish | 43.5 ms | 26.7 ms |
| A, procedural | 71.7 ms (+28) | 43.2 ms (+16.5) |
| B, photo skin | 54.4 ms (+11) | 33.7 ms (+7) |
| C, Meshy mesh | 56.0 ms (+12.5) | 32.6 ms (+6) |

The fish are drawn again by the three mirror passes and the shadow pass. A costs most because
it has eight elements per fish (body, eyes, five fins, pectorals: 200 draws per pass); merging
its fins into one atlas would bring it to B's cost. 1080p clip frames ran at 0.05 to 0.06 s
including JPEG encode. The simulation (fixed 1/120 s steps, O(n^2) neighbour search at 30 Hz)
is a small part of the per-frame update.

## Known limits

- Method B bakes the photo's pectoral fin into the flank (a faint pink smear behind the gill);
  the two flanks are one photo, the left one warped and mottled differently (round 2).
- Method C fins are closed slabs drawn translucent, so the anal and pelvic fins can look
  doubled up close; its eyes cannot track.
- Avoidance (since the integration) is `FishObstacleField` (`FishAvoidance.swift`), shared by all three brains:
  probes along the wanted way slide a fish along wood, rock and sleeves (the scape's baked SDF and gradient; the
  sleeves as boxes from `AquariumScene.movingObstacles`), a falling sleeve is probed ahead of time and the water
  column under it kept clear, and a hard limit puts a fish that still got inside its body radius back out. Since
  round 2 the plants' firm stems are obstacles too (see "Round 2").
- Method A's pectoral fans still show a faint pale arc on the lower flank when seen near edge on
  (overlapping translucent layers); B and C fade theirs.
- `--zoom` crops are look development only: depth of field must be off (`AQ_OFF=dof`) and the
  mirrors are sampled at their full-frame resolution.
- The brain is the minimal Phase 0 one (see above).

## The angelfish (branch `aq/angel`)

A pair of freshwater angelfish (Pterophyllum scalare), 13 cm long and about 15 cm tall with the
fins, built three ways like the tetra:

```sh
swift build -c release --package-path tvos --scratch-path /tmp/smartdisplay-aq-angel-spm
R=/tmp/smartdisplay-aq-angel-spm/release/aquarium-render
$R --clip 8 20 --size 1920x1080 --layout A --background black --fish angelfish:C --out pair.mp4
AQ_OFF=dof $R --clip 8 20 --size 1920x1080 --layout A --background black --fish angelfish:B --zoom follow,3 --out close.mp4
AQ_OFF=dof $R --still 3.2 --size 1920x1080 --fish angelfish:ABC --lineup --zoom fish1,6.5 --out lineup.png
$R --clip 0 30 --size 1920x1080 --fish angelfish:C --disturb 6,-12,74,-20,1 --out startle.mp4
```

`--fish angelfish:A|B|C|ABC` builds `AquariumAngelfishPair` (two fish; `--fish-count N` for more,
methods cycled). `AQ_LINEUP_TURN=1` makes the line-up turn to and fro (body bend, fins trailing);
`AQ_ANGEL_MESH_EYES=painted` drops method C's built eyes; `AQ_ANGEL_DEBUG=1` prints the tall-plant
cover points. `AQ_FISH_LOG` rows carry, after the usual nine columns: fin flex, sweep, ripple
amplitude, pitch lag, the four filament angles, both pectoral angles, pitch, and the brain's act.

- **Methods.** A: the ring body from a hand-read disc outline, skin painted in code (silver, fine
  scales, the eye bar, mid-body bar, rear bar, a faint fourth bar and the tail-base bar, the golden
  brow), rayed fins in one atlas (one draw call) with opaque scaled fin bases. B: the ring body
  with the photo plates baked on; dorsal, anal and caudal cut from the side photo (the cut-out is
  opaque, so translucency is derived from it: pale membrane lets light through, dark streaks are
  dense). C: the Meshy mesh in four groups (body, median fins, pectorals, ventral filaments),
  translucent flexible fins, the splayed filaments pulled in toward the midline, built eyes laid
  over the painted ones (the bake's eyes read dead). A and B get procedural ventral filaments.
- **The scull gait** (`FishScull.swift`): thrust from the pectorals and median fins, a limited push
  toward the wanted velocity that pulses with the alternating pectoral strokes; the body stays
  still (the tail wave is a passive flutter plus steering flicks); the drag of a tall disc
  (broadside motion dies in 0.2 s, a glide lasts seconds, it brakes gently so glides run out);
  turning on the spot at an acceleration-limited yaw rate with the tail bent as a rudder; slow
  pitch toward the wanted climb plus the brain's tilt; `scull.dartRequest` gives a few real tail
  beats with the fins folded, then a long glide.
- **Soft parts** as damped springs driven by the body's own accelerations: the tall fins' sideways
  flex in turns (tips trail), their sweep back with speed and acceleration (forward when braking),
  the dorsal and anal tips lagging opposite ways in a pitch, the fold in a dart; a ripple travels
  along the dorsal and anal fins from front to trailing edge (phase in `fs_life.w`), strongest on
  the trailing half, with the membrane normal tilted so the light runs along it; the ventral
  filaments as a two-link pendulum in two planes (the tip lags the root).
- **Shader slots**: `fs_life.w` is the median-fin ripple phase (`fs_life.z` is left to the puffer);
  two more float4 arguments, `fs_scull` (fin flex, sweep, ripple amplitude, pitch lag) and
  `fs_vent` (filament angles), exist only in sculling species' programs and are set by
  `AquariumAngelfishPair` on the fish's material copies. A new part code `ventral = 5`.
- **Surfaces**: `silverSurface` (guanine sheen: the flank brightens where its reflection points up
  at the bright water, so the highlight slides over the body as the fish turns; a faint thin-film
  tint at grazing angles; the black bars stay matte) and `membraneSurface` (tall membranes lit from
  above glow softly, pale rays more than dark pigment).
- **Brain** (`AngelfishPair.swift`): the leader hovers with a slow tilt and a wandering heading,
  glides to a spot in front of the central stem groups or in open mid-water, faces its partner,
  pecks at a leaf on the front of a clump (a nudge in and back, mouth open); the partner keeps
  beside and a little behind, faces the leader, pecks on its own clock; now and then one darts.
  A disturbance in reach: each darts (after 80 to 200 ms plus distance) to the tall-plant cover
  point that is far from the danger and not past it, hides facing out, then peeks, creeps back in
  short slow legs, sometimes retreats into the plants again, and resumes normal life near home.

Costs (M1 Pro, 4K, 4x MSAA, layout A, best of three runs of 60 frames, `AQ_BENCH=60`): no fish
65.3 ms, the pair A 67.1, B 66.7, C 67.6 ms with all effects (about +1.5 to +2.5 ms); lean
(`AQ_OFF=mirrors,surface,shafts,ao,dof`) 43.7 against 45.3, 49.1 and 47.9 ms. The pair is in the
noise of the plant-heavy frame: five elements per fish (A: body, eyes, fin atlas, pectorals,
ventrals; B the same with the photo fin plate; C: body, fins, pectorals, ventrals, built eyes), and
C is about 30 k triangles per fish. Build: 0.3 to 0.8 s (A paints a 1024 x 1024 skin on the CPU).

Ranking after look development (`_review/aquarium/phase0/angelfish/`): **C** first (the Meshy mesh
has the right thin disc, real rays and streaks in the tall fins, and with built eyes and the
filaments pulled in it reads as a real angelfish up close), **B** second (the photo body is
convincing; the fins cut from the photo are softer and greyer than C's and the ring body's tail
end shows a smeared stub up close), **A** last (clean but toy-like: the painted silver reads as
porcelain and the bars are too regular). No hybrid was clearly better.

Known limits (angelfish):

- Method B bakes the photo's pectoral fin onto the flank (a brownish smudge behind the gill), and
  the ring body's collapsed tail end smears the last texture column.
- Method C keeps Meshy's spiky pectoral rays and a few bristle-like spikes along the fin bases; the
  pectorals are drawn at 10 % opacity to hide them.
- Against the black film and dark water the black parts of the tall fins nearly vanish (as in a
  real tank); the fins read mostly by their pale rays.
- Fin flex and ripple are model-space displacements on a sheet: no self-collision, and in a very
  hard turn the dorsal tip can pass through the caudal plane.
- Hardscape avoidance is look-ahead only; the pair can brush the driftwood. Hiding points are the
  plant bed's cover points, mostly at the back and the sides, so a hidden fish is truly hidden.

## Round 2 integration: the big fish share the tank

- **Room on the TV.** `FishSociety.screen(_:)` projects a point onto the front glass as the fixed camera sees it (350 cm
  back, depth compressed to 0.75). Two fish whose screen discs overlap read as one blob however far apart they are in
  depth, so the puffer and the angelfish keep apart in that plane: the angelfish push up or aside out of the puffer's
  disc (`screenPush`, 3x, margin 8 cm), `pickSpot` refuses goals over the puffer on screen, and the puffer moves a goal
  that would put it on top of an angelfish and leaves a station an angelfish has sat over for 1.5 s.
- **Different water.** The angelfish own the upper water (`depthBand` 34 to 64 cm), the puffer keeps low
  (`PufferSpec.heightBand` 12 to 38 cm), still mostly along the front glass.
- **Measured** (`--react-check 180 --cast`, three drops, seconds of screen overlap per 60 s, before / after):
  A 48.3 / 10.0, C 11.8 / 5.6, D 14.6 / 9.9, E 37.9 / 25.2. E is still too high (a long hover with the pair over the
  puffer near the ledge).
- **Inspections end.** `AquariumPuffer.inspectCap` (13 s, going there included): at most 8 s to reach the stand, the
  study takes what is left, then it backs off, swims to the other half of the tank, and leaves that point alone for 40
  to 90 s; a sleeve becomes an ordinary point (weight 0.35) it may come back to. A cruise goal it cannot reach (a sleeve
  in the way) is given up after 2.5 s stalled, and no station is ever placed inside or against a sleeve. The longest
  stay within 20 cm of a new sleeve went from 21 to 38 s per drop to 2 to 19 s, with one 37 s case left in layout C
  (it cruises along the glass in front of the sleeve rather than inspecting it).
- `--react-check` prints both numbers (`big fish:` and `puffer:` lines).

## Round 3 (branch `aq3/midwater`): the cast at 1.8x, the pleco and the pearl gouramis

### Room for the big fish at 1.8x

At 1.8x two 23 cm angelfish and a 36 cm puffer placed at random in the 144 x 81 cm picture overlap on screen about
45 percent of the time, so the old pushes could not keep them apart. Measured with `--react-check 180 --cast` (a
resting 47 cm sleeve, three lean drops at 10, 70 and 130 s), the first runs showed why: both species were being carried
up and onto the front glass, and parked there.

- **The causes found and fixed.** (1) The avoidance probes (`FishObstacleField.steer`) counted plant stems with an
  upward normal over their tips and used a reach that grows with the fish (28 cm at 1.8x): the stem field acted as a
  floor 25 cm above the plants and every planted tank pushed the fish out against the surface and the glass. Now the
  reach is a clearance (at most 6 cm + 0.35 L), the push scales with how hard the fish wants to go, and stems are probed
  separately, at a short range and sideways only. (2) The filter current drifted the slow, dynamically similar 1.8x fish
  for tens of centimetres between brain updates: a hovering angelfish now gets a quarter of the drift (all of it in a
  dart), the puffer a third (all of it puffed). (3) The puffer's route-around put goals 1.2 L ahead, 30 cm outside the
  front glass, and a goal inside a stone parked it on top of the stone; goals are now clamped to its water and chosen in
  open water (`freeGoal`). (4) The angelfish partner's "beside the leader" spot was out through the glass whenever the
  leader faced along it.
- **Territories.** `FishSociety.angelSide(at:)`: the pair owns one half of the picture and the upper water (band 44 to
  64 cm, the top 3 cm and the front 0.85 L out of bounds), the puffer the other half and the lower water (12 to 27 cm, off
  the glass: front band -32 to -14 cm at 1.8x). The halves swap every 330 s (the puffer passes along the bottom while the
  pair cross above). Hiding places are scored against the puffer's screen position too.
- **Give way** (`FishSociety.giveWay`): an angelfish whose screen disc meets the puffer's swims out of it at once (up or
  aside), the puffer moves down or aside, with the way checked for stones and sleeves (else along the glass, else it
  leaves it to the angelfish), and a way out flattened by a ceiling or the floor goes sideways. A chosen way out is held
  for 1.5 to 3 s (re-deciding every think made it dither on the spot). **Deadlock breaker:** 3 s on the other's disc
  whatever the rules did, and each leaves for the far side of its own half.
- **Stuck and wedged.** A stalled puffer first swims out the roomiest way (`FishObstacleField.escapeDirection`, for the
  wood arch of layout D), then takes a new goal; a fish truly wedged between a sleeve and a stone slips out along the
  roomiest way without collisions for a second and a half.
- **Measured** (`--react-check 180 --cast --seed S --sleeve-seed S`, a resting 47 cm sleeve and three lean drops;
  seconds of big-fish screen overlap per 60 s for seeds 1 / 3 / 5, the mean in brackets; the "before" is
  `feature/aquarium` at 1.8x, built from a copy):

  | Layout | Before (1.8x) | After |
  |---|---|---|
  | A | 16.5 / 44.0 / 10.8 (23.8) | 6.3 / 4.9 / 2.9 (4.7) |
  | C | 14.6 / 29.6 / 29.3 (24.5) | 8.7 / 17.5 / 3.5 (9.9) |
  | D | 39.5 / 33.4 / 18.5 (30.5) | 24.4 / 12.2 / 3.1 (13.2) |
  | E | 24.7 / 20.8 / 38.8 (28.1) | 2.5 / 6.6 / 11.9 (7.0) |

  Single runs are chaotic (a small change elsewhere moves one 20 to 50 s episode in or out of a run, so a figure can
  double between builds); the bad runs left are mostly layout D: after a puff (a puffed puffer floats up, as a real one
  does) it is caught under the wood arch in the middle of the picture while the pair hovers above it. The puffer now plans
  a way round shut paths (`FishPathGrid`, a breadth-first search on a 5 cm free-water grid, used only when the straight
  way is blocked; 0.014 ms a frame) and lives lower (12 to 27 cm), the pair higher (44 to 61 cm).
  Under 8 s on every layout and seed is NOT reached (A and E are under it on average, C and D are not).

### The bristlenose pleco (`Pleco/`)

Generated mesh: three OpenAI plates (side, top and a ventral view with the oral disc; `gen_fish_assets.py gen pleco
side|top|bottom`), Meshy multi-image-to-3D (31 k triangles), decimated to 6.2 k (`decimate_fish_mesh.py ... 0.2 1024`),
then the ventral plate projected onto every down-facing texel of the new atlas (`pleco_belly_bake.py`; Meshy had painted
the belly as more spotted back), packed by `pack_pleco.py` (`mesh.bin`, `albedo.jpg`, `pleco.json` with the measured
belly plane, oral disc and gill landmarks). One node, one draw call, 0.7 MB.

- **On the glass.** The belly plane sits on `glassZ` (-0.12 cm, a hair inside the inner face); while it clings the shader
  lays every vertex below the belly plane onto it (the curled pectorals and pelvics lie flat, the lips flatten, nothing
  pokes through the glass) and turns those normals toward the glass. It creeps 1 to 3 cm x sqrt(scale) at a time with a
  tail stroke, turning away from the sand band, the middle and the side frames; between creeps the oral disc rasps (the
  lips spread and close at 2.4 Hz / sqrt(scale), the tooth combs lift off the glass) and the gill openings and throat pump.
- **Where.** Glass spots in the side thirds only (|x| 44 to 66 cm), never covering a resting sleeve on the TV, and the
  whole fish at least 13 cm above the sand line (the snail's progress bar runs along the bottom). Stone and wood spots are
  found at build by sphere-tracing the hardscape field: facing up or toward the room, low, flat under the body, out of the
  sleeves' spots and clear of anemones, worms, urchins and stem clumps.
- **Moving on.** Every 45 to 120 s it lets go (a wriggle, the body lifts, the nose swings to the way), swims a cubic path
  lifted over wood, stone and sleeves with a real travelling body wave, and settles belly down on the new surface (the
  disc grips, the fins flatten). Mostly a near patch of glass; a stone within 70 cm a third of the time.
- **Startle.** A disturbance within reach: far, it clamps down and keeps still (no creeping, no rasping) for 6 to 12 s;
  close (55 percent of the reach), it lets go and darts (2.6 BL/s) to a low stone face away from it, stays 25 to 50 s, and
  only then goes back to the glass.
- **For the others.** It publishes itself in `FishSociety.plecos` (part of `big`) and as a solid capsule
  (`FishSociety.solids`, `resolveSolids`): tetras had slipped between it and the glass and were drawn over its belly.
- Flags: `--pleco-glass x,y` (pin it there), `--pleco-move t` (let go at t, repeatable), `--no-pleco` (hide it),
  `--zoom pleco,s`; `AQ_CAST_OFF=pleco` / `AQ_CAST_ON=pleco` (any build), `AquariumCast.plecoInDefaultCast`.

### The pearl gourami pair (`Gourami/`)

One OpenAI side plate (the top plate came back as another side view, so the top view was taken from the Meshy model's
own turnaround), Meshy image-to-3D, decimated to 7.7 k (ratio 0.25), packed by `pack_fish_assets.py gourami` with its own
split measured on the mesh: the feelers are everything below the chin line ahead of s = 0.22 (their own group, the
angelfish's filament pendulum), the median fins are the cells where the body is nowhere thicker than a membrane (the
outline-based split put patches of flank in the translucent group). Built through `FishTemplate.makeScull` with
`FishSpecies.pearlGourami` (11 cm, `AquariumCast.gouramiScale` 1.4, so 15.4 cm: the midwater is busy at 1.8x), painted
eyes (`FishScullSpec.meshBuiltEyes = false`: its red-brown eye reads well), denser fins (`meshFinOpacity` 0.8) and a
gentler relief (`meshNormalIntensity` 0.22; 0.7 read as hammered foil).

- **Life.** Slow glides between the plant tops and the water under the surface (band 50 to 72 cm), hovering, the feelers
  wandering on their own (`FishScullState.ventReach`, `ventSide`, new); now and then it slows in front of a leaf, the
  wood or its partner and the feelers swing forward onto it. Every 70 to 180 s one rises quickly, nose up, until the
  mouth (never the back or the dorsal) reaches the meniscus, gulps (a small ripple ring on the surface) and dives back
  nose first.
- **Startle.** Darts into tall cover away from the danger, hides 12 to 20 s, creeps back in short legs, feelers reaching
  ahead. Gives way to the angelfish and the puffer on screen and in the tank.
- Flags: `--zoom gourami0,s` / `gourami1,s`; `AQ_CAST_OFF=gourami`, `AquariumCast.gouramiInDefaultCast`,
  `AquariumCast.gouramiScale`.

### Cost (round 3)

`--app-bench --quality appletv --size 1920x1080`, `AQ_REPEAT=2`, three interleaved runs per case, the best GPU p50 and the
mean update (M1 Pro shared with three other render jobs: GPU figures are noisy, update figures steady):

| Case | GPU main pass p50 | Update mean | Fish CPU |
|---|---|---|---|
| Neither (`AQ_CAST_OFF=pleco,gourami`) | 5.09 ms | 4.83 ms | 0.66 ms |
| + pleco (6.2 k tris, 1 draw) | 5.37 ms | 4.87 ms | 0.67 ms |
| + gouramis (15.4 k tris, 8 draws) | 5.34 ms | 4.91 ms | 0.73 ms |
| Both (the default cast) | 5.23 ms | 4.91 ms | 0.73 ms |

So about +0.15 to +0.3 ms GPU and +0.08 ms update for both, inside the 0.8 / 0.5 ms allowance. Assets added: pleco
0.7 MB, gourami 6.1 MB.

### Known limits (round 3)

- Overlap of the big fish is down but not under 8 s per 60 s on every layout and seed (see the report); layout D's arch.
- Pleco: the mesh's snout bristles and the disc are soft at a 10x crop; the eyes are painted (seen only from the side,
  on a stone); on a curved stone a fin edge can dip a few millimetres into the rock (the clamp is a plane).
- Gourami: the feelers are the mesh's own threads, a little short and thick next to the reference; the anal fin's
  boundary with the flank shows a stepped edge at a 9x crop; plants pushed by a gourami at the surface can fold into odd
  loops (the plant shader's pushers near the floating leaves).
- Spiny eel: not attempted (the stretch item).

## Round 3, second pass (`aq3/midwater`): the fish up close, the album rule, the return

### The puffer up close (`PufferModel.swift`, `PufferShader.swift`)

- **No cut-out behind the gill.** Round 2 cut the mesh's pectoral stub out of the body and hid the hole with a patch of
  photo skin under the surface; at 1.8x the cut read as a pale, torn, see-through patch with jagged triangle edges. Now
  the stub (and the mesh's own pectoral group, which closes the hole) is pressed onto the ring outline's flank with a soft
  falloff, and the photo-on-mesh bake paints the pressed shape as flank. `AQ_PUFFER_STUB=cut` restores the old way.
- **No torn flap under the tail.** The mesh's anal-fin root left a crumpled sheet near the midline under the rear belly
  (triangles facing up on a convex underside, or standing out past the flank): removed; the median-fin roots above and
  below the outline are pressed onto it.
- **Fins.** D now draws painted, rayed membranes with soft alpha edges for the dorsal, the anal and the caudal (the
  photo plate's anal fin brought a saw-toothed white strip of belly, its caudal a square of flank); the caudal's root
  starts inside the peduncle and is denser there. The pectoral fans grow from the mesh's own flank (the ring outline is
  thinner than the mesh: the fans had been inside the body, seen only through the old cut-out); they still fan and
  scull as before.
- **Skin, not glaze.** The mesh's glossy roughness map and the clear coat made a hard white hot spot on the back:
  roughness 0.64, clear coat 0.05 (roughness 0.6), a broad soft sheen.
- **Puffed.** The prickle bumps and their pale tips are gentler (at 1.8x they read as a perforated ball).
- **Proportions.** The generated mesh drawn 0.92 long and 1.05 deep and wide (it read long, like a trout, at 1.8x); the
  brain and the motor keep the nominal length. Dynamic scaling does not stretch it (lengths scale uniformly).
- Checked, unchanged: the built eyes (dark pupil, bright iris ring, cornea glint) turn to what it watches; mouth and gill
  breathing run as in round 2.

### The gourami up close

- **Feelers.** One long fine thread per side, grown from the throat: procedural ventrals (`FishScullSpec.meshProceduralVentrals`,
  `ventralBend`, `ventralZ0`, `ventralTint`), driven by the angelfish's two-link pendulum and the gourami's reaching
  (`ventReach`, `ventSide`). The mesh's own threads (four, loose below the chin) are no longer drawn, nor the generated
  pelvic stubs. A small pale stub of the mesh still shows at the root (I could not find which triangles draw it).
- **Fins.** `pack_fish_assets.py` now bakes `mesh_fin_albedo.png` for the gourami and the angelfish: the albedo with an
  alpha that fades to zero over the outer 1.8 percent of a length inside a smoothed side-view outline of the whole fish
  (the saw teeth of the generated rims fall outside it, and where a fin meets the body there is no edge), the atlas
  padding filled from the nearest fin texel. The gourami's fins are drawn in the body's own silvery skin
  (`FishScullSpec.meshFinSkin`), so the notch where the fin was split from the flank no longer shows.

### The angelfish up close

The same soft-edged fin texture on its translucent membranes (the rims were saw-toothed at 1.8x). The trailing caudal
streamers fade out with the rim. Still visible: small triangular teeth where the body group meets the dorsal and anal
roots, and the pectorals' spiky rays head-on.

### The album rule (`FishSociety.artExit`, `artRect`, `lowArtWidth`)

The cover art is the focus of the show: no large fish hovers across its face. `artExit` projects a resting sleeve's real
box (its eight corners, whatever its lean and yaw; a sleeve lying flat has no art to the room) onto the TV and, for a fish
in front of it whose screen disc reaches into the rectangle, gives the shortest way out (left, right or over the top,
only ways the fish can take: under its ceiling, inside the side walls).

- **Puffer:** a new sleeve is inspected from beside the art's edge (on the side toward the middle, below its top), for
  2.5 to 4 s, then it moves on; no goal of its is ever behind or across the art (`freeGoal`); if it finds itself in front
  of the art for a second it leaves past the nearest edge (by a planned way if the straight one is shut), and after 3 s
  it slips out along the board (a sleeve that came down in front of it traps it against the glass). When the album
  stands in the puffer's half, the territories swap (`FishSociety.artFlip`).
- **Angelfish and gouramis:** out of the art's way at once, and no spot picked across it.
- **Measured** (`album:` line of `--react-check`, seconds per 60 s a large fish is at least 4 cm into the art): with one
  standing sleeve (the product after the sleeve worker's change) A 1.8 / 4.2, C 0.6 / 0.0, D 0.2 / 0.0, E 0.0 / 0.0
  (seeds 1 / 3). With three standing sleeves (the old stress case) the lower half of the picture is nearly all art and the
  figure rises to 10 to 40 s on C, D and E (the angelfish's whole band is within a disc of a sleeve top).

### The return after a drop (tetras)

School alarm decays in 6 s (was 9), the refuge holds the school only while it is above 0.45, the flee radius is 70 cm (it
was 70 x the size scale: the whole tank at 1.8x), the boldness spread is wider (fear time constants 2.2 to 18 s), and a fish
over its fright goes to look on its own while others still hide (a scout creeps up and stops short). Layout E, drop at
10 s (landing 12 s): the first two scouts within 25 cm of the sleeve 12 s after the landing, 9 to 12 fish by 24 to 27 s,
then normal life spreads them out again; the angelfish and the gouramis come back later.

## Round 4 (branch `aq4/fishlife`): smaller fish, back-of-tank traffic, the net

Justin: "make the fish smaller (1.3?) and have more and more variety (fish can go to the back of the tank and disappear
and new ones can come from the back of the tank, naturally)", and for the net: "Bonus if a fish gets caught in it".

### 1.3x

`AquariumCast.defaultScale` 1.3 (was 1.8), `gouramiScale` 1.3. Most margins were already in body lengths or `sizeScale`
and follow by themselves (school spacing, separation, plant pushers, path grid clearance, give-way discs). Retuned by
hand: the pair's band 40 to 64 cm (was 44), the puffer's 12 to 31 cm (was 27), the tetras' refuge 22 to 40 cm across
(was 28 to 48: the smaller fish are slower in cm/s and came back late), a scout on its way back swims 1.35x faster,
and the school stays at the spot it came to look at for 12 s. The bottom crew follows `defaultScale` too (the stage
passes `castScale`), so the crayfish, corys and shrimp are also 1.3/1.8 of their round 3 size.

### Back-of-tank traffic (`AquariumCommunity.swift`)

- `AquariumCommunity`: a named list of members (species key, how many exist, how many may be in view, dwell seconds,
  group size, screen weight, presence), a screen budget and a floor. `.standard`: 42 tetras (20 to 36 in view, in and
  out 4 to 9 at a time), the angelfish pair (in or out as a pair, 75 percent of the time in), the puffer (70 percent),
  the gourami pair (60 percent), the pleco (resident). `.everyone` is the round 3 tank.
- `AquariumCast.install(community:)` builds every member (counts from the community) and adds `AquariumPopulation`
  last. `AquariumStageConfig.community` passes it through; `AquariumCast.defaultCommunity` is what the app uses.
  New species: register `AquariumCast.speciesBuilders["key"] = { scene, scale, label, count in ... }` and add a member
  with that key; a component that adopts `AquariumVisitorGroup` takes part in the traffic.
- The manager runs once a second, from its own seeded stream and the scene state only (deterministic, re-runs on a
  seek). Each member's wanted number in view is re-rolled every dwell; every 6 to 16 s the member furthest from its
  number moves: a few tetras peel off toward the back, or a school of 4 to 9 comes out of it, or a big fish leaves or
  comes forward. Never above the budget, never below the floor, no arrivals for 14 s after anything disturbs the
  tank (a sleeve landing), none while the net is in.
- `FishVisit` in every brain: a leaving fish swims to a door at the back glass (in its water, clear of the hardscape,
  toward the sides), keeps swimming along the glass there, and the murk closes over it with depth; arriving fish start
  in the murk at a door and swim in while it clears. Away fish are hidden, not simulated, and not seen by the others.
- `FishShade`: darkens the fish's own material copies (multiply, a uniform, no shader change) to a third, where with
  the medium's haze in front it is about the tone of the back of the tank, then thins the last of it out (node
  opacity from murk 0.62). Dimming all the way to black (first pass) left a black silhouette in front of lit plants.
- Flags: `AQ_POP_LOG=1` prints each event, `AQ_POP_FAST=k` makes the traffic k times faster (to film it),
  `AQ_COMMUNITY=everyone`; `--react-check` prints `in view: tetra 25/42, angelfish 2/2, ...`.

### How integration adds a species (no code per species in the traffic)

1. The species worker's component (any `AquariumAnimals`) gets a builder, registered once before the cast is built
   (for example in `AquariumStage.assemble`, or a static initializer in the species' own file):

   ```swift
   AquariumCast.speciesBuilders["rummynose"] = { scene, scale, label, count in
       AquariumFishSchool(scene: scene, species: FishSpecies.rummynose.scaled(by: scale), methods: [.mesh],
                          count: count, center: SIMD3(0, 40, -30), label: label)
   }
   ```

2. One roster line in each community that should have it (`AquariumCommunity.swift`, or the swipe preset's own
   community):

   ```swift
   Member(species: "rummynose", role: .schooler, count: 40, countLean: 28, band: 30...56, boldness: 0.6)
   ```

   `role` (`schooler`, `pair`, `loner`, `bottom`, `resident`) brings the defaults: how many in view, how long a visit
   lasts, how many come or go at once, its water. `band` is where its doors at the back are and where it heads in;
   `boldness` sets how long it stays out of sight after a sleeve lands or the net comes (6 to 26 s) and how far forward
   it comes; `netCatchable` 0 keeps it out of the net; `weight` is its size on screen against the community's budget;
   `countLean` is its count on the Apple TV preset.
3. Traffic: a component built on `AquariumFishSchool` takes part as it is (it adopts `AquariumVisitorGroup`; its
   society is set by the cast). Any other component joins by adopting `AquariumVisitorGroup` (four methods) and embedding
   a `FishVisit` and a `FishShade` per fish, the way `AquariumGouramiPair` does (about 40 lines: see the "Round 4:
   visits" extension at the end of each brain). A component that does not adopt it simply lives in view all the time.
4. The net: every component that wants its fish to flee the net calls `FishNetWatch.firstSight` (its own
   `react(to:)`) and `FishNetWatch.turnAway` in its brain (see `AquariumGouramiPair.think`).

Ready-made communities (`AquariumCommunity.named`, `AQ_COMMUNITY=name` in the render tool): `planted` (the default:
110 tetras, 64 to 96 in view, the big fish coming and going), `shoal` (the biggest school, little else), `centrepiece`
(the big fish nearly always in view, a smaller school), `quiet` (a small school and the gouramis, long visits),
`everyone` (the round 3 tank, no traffic).

### The net (`FishNet.swift`, the tetra school's net section; contract in `AquariumExtensionPoints.swift`)

- Every species notices the net the first time any of it is in the water (their own `react(to:)` with a disturbance
  at the hoop: tetras C-start and shelter, the big fish dart to cover). While it is in, the hoop and bag are a moving
  obstacle: tetras get a push off its line (more when it is coming at them) and a C-start when it closes within about
  2 body lengths; the big fish turn away from 1.5 L + 22 cm; no tetra is ever inside the hoop or the bag (hard limit).
- One tetra plays the net's `catchPlan`: `nearMiss` (it drifts unaware into the hoop's way, is brushed and bolts);
  `wriggleFree` (drawn into the bag as the mouth reaches it, thrashes in bursts, squirts over the rim 0.8 s before
  `releaseTime`); `leapFromNet` (stays in the bag as it is lifted, then once it has been out of the water for half a
  second it flips out, flies a ballistic arc, enters nose first with an `AquariumSplash`, and dives). Above the
  waterline its node moves under `airRoot` (true depth, like the sleeve's air copy). A small exit splash when the bag
  lifts it out. `scene.netCaughtFish` is published from the moment it is drawn (and for 0.7 s after a near miss).
  Afterwards: two C-starts (fast breathing from the exertion), fear 1 with a 20 to 32 s fade, so it hides and is last back.
- Render tool: `--mock-net plan,t0` (plan `none|nearMiss|wriggleFree|leapFromNet`, repeatable) drives a fake net
  (`Tools/aquarium-render/MockNet.swift`: down at the left, a sweep right at mid height, up and out, with a plain green
  hoop and bag); `AQ_NET_LOG=1` prints the caught fish and the splashes.

### Measured

`--react-check 140 --cast --layout L --seed S --sleeve-seed S`, two lean drops (10 s and 75 s), 16 landings over layouts
A, C, E and seeds 1, 3, 5, 7 (base: `feature/aquarium` at 1.8x):

| | Base (1.8x) | Round 4 (1.3x) |
|---|---|---|
| First 2 tetras within 25 cm of the sleeve after landing, mean | 2.7 s | 4.6 s |
| 9 tetras within 25 cm, median (mean) | 12.5 s (14.4) | 13 s (15.1) |
| Large fish across the cover art, s per 60 s (A / C / E seed 1) | 2.5 / 2.8 / 0.0 | 0.0 / 1.5 / 0.0 |
| Puffer and an angelfish overlap on screen, s per 60 s (A / C / E seed 1) | 4.6 / 16.8 / 7.9 | 0.0 / 0.5 / 0.0 |

Single runs are chaotic (one landing went to 54 s, another to 0 s). Cost, `--app-bench --layout C --quality appletv
--size 1920x1080`, two interleaved runs: fish update 0.98 to 1.16 ms before, 1.14 ms after; GPU p50 5.4 / 6.1 ms before,
5.2 / 6.3 ms after (noise). Away fish cost nothing; up to 36 tetras in view cost about what 25 did at 1.8x.

### Known limits (round 4)

- The murk's last third is an opacity fade; against a lit plant at the back a dim shape thins out rather than swims
  out of sight behind something.
- The leap is mostly above the top of the picture with the mock's fast lift (4 cm of air shows above the waterline);
  what reads is the fish dropping in and diving. It depends on how slowly the real net lifts.
- The caught fish is kinematic in the bag (a wobble around a spot, yaw twists, a hard tail beat); it does not push
  the bag (the net worker reads `netCaughtFish.thrash` for that).
- Only tetras are caught. The pair and the gouramis come and go as pairs; a member with a partner cannot be split.

### Second pass (lead review: the tank read empty, the exit read as a ghost)

- **A full school.** `planted` builds 110 cardinals (64 to 96 in view) on the Mac preset and 60 (35 to 52 in view) on
  the Apple TV preset (`Member.countLean`; the lean preset is detected by its plant density). Structure: a loose shoal
  when calm (separation 1.25 body lengths, down to 0.7 alarmed), polarized and tight when alarmed; three sub-groups that
  head for their own side of the school's goal, 15 to 30 cm apart, the offsets swelling and shrinking over minutes (the
  shoal splits and rejoins; alarmed, it schools as one); each fish keeps its own height in the school (7 cm x size
  spread), so the school has volume.
- **Communities as data with roles** (see "How integration adds a species" above): `schooler`, `pair`, `loner`,
  `bottom`, `resident` bring the defaults; `band`, `boldness`, `netCatchable`, `weight`, `countLean` per member. Four
  ready-made communities.
- **The murk exit.** Doors are chosen with the black film behind them: candidates at the back glass are scored
  against the stems, grass blades and clumps standing behind or beside them at that height. A leaving fish heads
  straight back first (tail-on), dims to a quarter, shrinks to 58 percent into the haze (reads as distance), and only
  the last fifth thins out, when it is small, dark and in front of black.
- **Catches.** The caught fish sags to the lowest part of the bag as the net turns and lifts (its weight), wobbling
  with its thrash. The leap starts as soon as the bag is out of the water (0.12 s), with two or three tumbles. The arc is
  kept to 6 to 10 cm: from this camera everything more than about 2 cm above the waterline is behind the tank's top
  frame and light bar, so a 15 to 20 cm arc was invisible; what reads is the fish thrashing at the surface in the bag,
  gone for a quarter second, and re-entering nose first with the splash. The puffer can be the catch (about half the visits that plan one, when it is within 75 cm of the hoop as the
  net comes in; `FishSociety.netClaim` decides between the components): it is drawn into the bag, puffs up there, and
  either bumbles out over the rim (wriggleFree) or is tipped out once the bag is up and falls in as a ball, with a
  splash, and bobs at the surface, rolling, until the puff lets go. `--mock-net plan,t0,R` runs the mock net's path
  from the right (where the puffer usually is).
- **The puffer tours.** Territories are off at 1.3x (`AquariumPuffer.territories`; give-way and the album rule stay),
  and every 25 to 45 s it sets off for a goal at least 45 cm across the tank.

Measured, second pass (same 8 runs as above, 16 landings; the "1.3x" column of the table above is the first pass):

| | Round 3 base (1.8x) | First pass | Second pass |
|---|---|---|---|
| First 2 tetras back near the sleeve (mean) | 2.7 s | 4.6 s | 3.1 s |
| 9 tetras back (median) | 12.5 s | 13 s | 8 s |

Cost (`--app-bench --layout C --quality appletv --size 1920x1080`, through the slot wrapper, shared machine, noisy):

| Case | GPU p50 | Update mean | Fish update |
|---|---|---|---|
| `AQ_COMMUNITY=everyone` (30 tetras, the round 3 tank) | 6.2 ms | 5.6 ms | 1.05 ms |
| `planted`, Apple TV count 80 (tried) | 8.0 ms | 7.0 ms | 1.80 ms |
| `planted`, Apple TV count 60 (shipped) | 7.6 ms | 5.8 ms | 1.35 ms |

Each extra tetra in view costs about 0.065 ms GPU (drawn again by the shadow and three mirror passes). If the TV
needs room, lower `countLean`, or leave the tetras out of the mirror passes.

## Round 4 (branch `aq4/species`): eyes that move, seven new species

Justin: "make the fish smaller (1.3?) and have more and more variety", "fish eyes should move, right?". All numbers
below are at 1.3x (the `fishlife` stream's new default).

### Eyes

- **Built eyes on every mesh fish.** A generated mesh has its eye painted on, so it cannot look anywhere.
  `scripts/aquarium/measure_mesh_eye.py` finds the painted pupil on the packed mesh and writes `mesh.eye` (s, h, skin z,
  eye radius) to `fish.json`; `FishTemplate.make` (method C) and `makeScull` lay a dome over it: a little wider than
  the painted eye, sunk so 45 percent of its depth stands out (`FishSpecies.eyeScale`, `eyeBulge`), only the cap that can
  show built (192 triangles an eye). Its texture (`FishEyeLook`, per species) is a black pupil, a bright inner iris ring,
  the iris darkening to its rim, fine radial streaks, an upper-iris tint (red in the rummy-nose and the ram, blue-green in
  the cardinal). Now on: cardinal tetra, gourami (its hand-placed eye of round 3 had sat off the head; the measured one
  sits on the painted eye), the seven new species. The angelfish keeps its round 3 built eyes, the puffer its own.
  `AQ_FISH_EYES=painted` turns them off (the old painted eyes).
- **Each eye on its own** (`FishGaze`, stepped with the motor at 120 Hz, its own random stream). Saccades: a jump of
  about 40 ms every 0.6 to 2.2 s (times the species' time scale; faster when alarmed), then it holds. Interests: at a
  saccade an eye may fixate the most striking thing on its side from `FishLookField` (the net at `scene.net` and a fish
  caught in it, a falling sleeve, a resting sleeve, a fresh disturbance, or now and then a neighbour or a big fish going
  by) and follows it with small corrective jumps for 0.7 to 5 s. Counter-rotation: while the body turns, the eye turns
  85 percent the other way in its socket, so the gaze holds on the world; out of travel (back 0.28, forward 0.4 rad) it
  snaps forward into the turn. The shader gets each eye's yaw and pitch in a new uniform `fs_eye` (right yaw, right
  pitch, left yaw, left pitch), read only by the eye part's program (`FishUniformMask.eye`).
- **The glint.** The eye material gets a surface modifier (`FishTemplate.eyeGlint`): a tight highlight from the lights
  above and a little in front, worked out from the surface normal. A spinning sphere's normal at a fixed point does not
  change, so the glint stays put while the pupil slides under it. That is what reads from the couch.
- **The puffer** (its own `PufferEye`): now counter-rotates too, roams wider and more often (each eye on its own, 0.35 to
  1.9 s between jumps), and with nothing given by its brain each eye locks on the most striking interest on its side
  (the net, a falling sleeve, a splash).
- Food on the bottom: there is no food in the tank yet, so nothing to look at there.

### The new species

One generated side plate each (OpenAI, medium), Meshy image-to-3D from it, decimated twice in Blender (3.6 k triangles at
1024 px, and 1.4 k at 512 px for the TV), packed mesh-only (`pack_fish_assets.py` `MESH_ONLY`: no plates shipped, fins
split by the mesh's thickness, soft fin rims from the texture alpha). Each is a `FishSpecies` built through
`FishTemplate.make` and swum by `AquariumFishSchool`, exactly the cardinal tetra's path (the discus through `makeScull`,
the angelfish's, with the scull gait kept inside the school).

| Species | Life / at 1.3x | Suggested count | Water | Gait and signature |
|---|---|---|---|---|
| Rummy-nose tetra | 4.5 / 5.9 cm | 12 to 14 | 10 to 30 cm | the tightest school: close spacing (0.85 BL), strong alignment, steady quick cruising, almost never darts off |
| Harlequin rasbora | 4.5 / 5.9 cm | 10 to 14 | 22 to 46 cm | a loose slow shoal near the plants, hanging in the current, turning on its own clock |
| Tiger barb | 6 / 7.8 cm | 6 to 7 | 14 to 44 cm | nippy: hard kicks, long coasts, quick turns, a fish flicking off every 1.5 to 5 s at 3x cruise |
| Zebra danio | 4.5 / 5.9 cm | 7 to 8 | 58 to 73 cm | the fastest: racing under the surface end to end, short coasts, frequent darts |
| German blue ram | 5 / 6.5 cm | 2 | 7 to 18 cm | hovers low, short glides, stops and picks at the sand (the school's peck errand) |
| Clown loach | 10 / 13 cm | 3 | 3 to 12 cm | a little gang on the sand, a longer, eel-like body wave, lies over on a flank now and then |
| Discus | 15 / 19.5 cm | 2 to 3 | 26 to 52 cm | slow and regal: pectoral rowing, still body, long glides, turning on the spot |

Not shipped: the glowlight tetra (generated and packed, left out for the asset budget; it reads like a smaller rummy-nose).
Betta, kuhli loach, swordtails: not attempted (long flowing fins want procedural fins).

### For the data-driven roster (`fishlife`: `AquariumCast.speciesBuilders[key]`, one `AquariumCommunity` line each)

Every species builds the same way: `AquariumFishSchool(scene: aq, species: FishSpecies.<name>.scaled(by: k), methods:
[.mesh], count: n, center: c, label: "fish.<key>")` (built for you by `AquariumCommunity.schoolBuilders()`, registered in `AquariumCast.speciesBuilders`). It publishes its
bodies in `FishSociety.schools[key]` (the tetras still in `tetras`). Bands are absolute tank heights in cm (not scaled).

| key | `FishSpecies` | social | count | band (cm) | cruise (BL/s, life) | speed class | boldness 0...1 | bottom | notes |
|---|---|---|---|---|---|---|---|---|---|
| `rummynose` | `.rummyNose` | schooler (tight) | 12 to 14 | 10 to 30 | 2.0 | medium-fast | 0.4 | no | darts rarely (18 to 45 s) |
| `harlequin` | `.harlequin` | schooler (loose shoal) | 10 to 14 | 22 to 46 | 1.15 | slow | 0.5 | no | near plants |
| `tigerbarb` | `.tigerBarb` | schooler (restless) | 6 to 7 | 14 to 44 | 1.7 | fast, darting | 0.9 | no | darts every 1.5 to 5 s; keep away from long fins |
| `zebradanio` | `.zebraDanio` | schooler (loose) | 7 to 8 | 58 to 73 | 2.7 | fastest | 0.8 | no | surface |
| `ram` | `.germanBlueRam` | pair | 2 | 7 to 18 | 0.8 | slow, hovering | 0.5 | near bottom | pecks the sand |
| `clownloach` | `.clownLoach` | small group (trio) | 3 | 3 to 12 | 0.95 | medium | 0.6 | yes | eel-like wave, lies on a flank |
| `discus` | `.discus` | small group / pair | 2 to 3 | 26 to 52 | 0.35 | slowest (scull gait) | 0.3 | no | big fish (19.5 cm at 1.3x): treat like the angelfish for room and the album rule |
| `hatchet` | `.hatchetfish` | schooler (surface) | 7 to 8 | 74 to 78 (pressed to the waterline) | 0.7 | still hangs, sudden bursts | 0.5 | no | the only fish at the meniscus; darts 3 to 10 s at 3.2x |
| `kuhli` | `.kuhliLoach` | small loose group | 3 to 4 | 2 to 7 | 0.45 | slow wriggle | 0.2 | yes | anguilliform wave; often out of sight behind stones (as a real one) |
| `bluetang` | `.blueTang` | loner (saltwater) | 1 | 18 to 62 | 1.3 | fast constant cruiser | 0.6 | no | reef presets only; long sweeping arcs, darts every 6 to 14 s |
| `clownfish` | `.clownfish` via `AquariumClownfishPair` (own brain) | pair, hosts an anemone | 2 | around the host | 0.6 | slow waddle, short darts | 0.4 | no | reef presets only; reads `AquariumClownfishPair.hostProvider` (wire `{ $0.hostAnemone }`), else the first reef anemone |
| `lionfish` | `AquariumLionfish` (own brain, procedural rays) | loner (saltwater) | 1 | 10 to 45 | 0.18 | slow drift, lunge | 0.9 | no | `reefbig` preset; it would eat clownfish and small fish: never with them in a real tank |
| `mandarin` | `.mandarin` | loner or pair (saltwater) | 1 to 2 | 3 to 14 | 0.5 | hop, stop, peck | 0.4 | near bottom | 2048 atlas (1024 on the TV level) |
| `archerfish` | `AquariumArcherfish` (own brain, the shot) | small group | 2 to 3 | at the surface | 0.6 | cruising tilted up | 0.6 | no | preset `archers`; `AQ_ARCHER_SHOT=t` forces the first shot |

### Communities (species stream, superseded at integration by `AquariumCommunity.named`, see "Round 4 integration")

| Name | Species (count) |
|---|---|
| `amazon` | cardinal tetra 25, rummy-nose 14, discus 3, angelfish 2, pleco 1, corydoras 6 |
| `asian` | harlequin 14, zebra danio 8, clown loach 3, pearl gourami 2, pleco 1 |
| `barbs` | tiger barb 7, zebra danio 8, clown loach 3, pleco 1, corydoras 6 (no long fins: barbs nip them) |
| `gentle` | cardinal tetra 20, harlequin 12, ram 2, angelfish 2, pleco 1, corydoras 6 |
| `showcase` | cardinal 18, rummy-nose 12, harlequin 10, ram 2, clown loach 3, discus 2, gourami 2, pleco 1 (busier than a real tank) |

`install` adds only the round 4 members; the older species stay the cast's own. The Mbu puffer would eat every small fish
here; in a real tank it lives alone.

### Flags

| Flag | Meaning |
|---|---|
| `AQ_COMMUNITY=name`, `AQ_SPECIES=rummynose:14,ram:2` | add a community to the cast (any build; `AquariumCast.install(community:)`, `AquariumCast.defaultCommunity`) |
| `--fish rummynose:C` (and the other ids) | one species by hand in the render tool (the discus through the angelfish pair) |
| `--zoom rummynose3,8` | follow a fish of a community school (with `--cast`) |
| `AQ_FISH_EYES=painted` | no built eyes on mesh fish |
| `Quality.fishLOD` | 1 on `.appleTV`: the species' `mesh.tv` (1.4 k triangles, 512 atlas, no normal or ORM map) |

### Cost (round 4)

`--app-bench --layout C` (the `.appleTV` preset, 1080p, the cast at its default scale), three interleaved runs per case on a
machine shared with six other workers: GPU figures are very noisy (best p50 shown), the fish share of the update steadier.

| Case | GPU p50 (best of 3) | Update mean (range) | Fish CPU (range) |
|---|---|---|---|
| Painted eyes, no community (`AQ_FISH_EYES=painted`) | 7.25 ms | 8.65 to 10.76 ms | 1.51 to 1.71 ms |
| Built moving eyes | 6.26 ms | 5.99 to 8.87 ms | 1.06 to 1.72 ms |
| + `gentle` (harlequin 12, ram 2) | 5.92 ms | 7.64 to 11.11 ms | 1.47 to 2.34 ms |
| + `showcase` (29 more fish, five species) | 7.95 ms | 8.65 to 9.53 ms | 1.89 to 2.03 ms |

So the eyes are inside the noise (the gaze is a few multiplies per eye per step; the domes are 96 triangles each on the TV,
one more draw per fish). A community costs about 12 microseconds of update per fish on this Mac (about 0.35 ms for 29
fish; expect 3 to 4 times that on the A15) and four draws per fish per pass (body, fins, pectorals, eyes), drawn again by
the shadow and the mirrors: on the TV keep the round 4 additions to two or three species and 20 to 30 fish.

| Species | Triangles (Mac / TV, eyes included) | Atlas (Mac / TV) | Bundle |
|---|---|---|---|
| rummy-nose | 3978 / 1539 | 1024 JPEG + 512 normal + 512 fin alpha / 512 JPEG | 1.46 MB |
| harlequin | 4072 / 1574 | same | 1.47 MB |
| tiger barb | 4084 / 1580 | same | 1.52 MB |
| zebra danio | 4091 / 1581 | same | 1.43 MB |
| ram | 3999 / 1546 | same | 1.67 MB |
| clown loach | 4095 / 1583 | same | 1.38 MB |
| discus | 4007 / 1550 | 1024 JPEG + 512 normal + 1024 fin alpha / 512 JPEG | 3.16 MB |

12.1 MB added in all (the TV level is about 0.14 MB of it per species). Spend: 8 image calls (16 candidates, medium) about
$1, 8 Meshy tasks 240 credits about $4.80.

### Known limits (round 4)

- Gourami: the pale forked stub at the feeler root is still there. It is not in the fin, pectoral or feeler groups and no
  body triangle in the front half hangs below y -0.03, so it is part of the body group at the throat; next step: find it
  by UV in the atlas and paint it to the throat colour.
- Angelfish streamers fading and the small teeth where its fins meet the body, and the pleco's painted eyes: not done.
- Eyes inside a black band (tiger barb, ram, clown loach) were placed by hand from the finder's debug image.
- Schools of different species overlap freely (each school sees only itself and the big fish); the rummy-nose school is
  tighter than the cardinal's but loosens in the "mill" mode of the shared school brain.
- The TV level draws its fins from the body atlas (no soft fin alpha): rims are hard at a close crop, fine from the couch.

## Round 4 integration (fishlife as fish integrator): the species stream merged

- `aq4/species` merged: seven species (`rummynose`, `harlequin`, `tigerbarb`, `zebradanio`, `ram`, `clownloach`,
  `discus`), built eyes and the gaze (`Eyes/`, `FishLookField`), `Quality.fishLOD`, and their four touches in
  `FishSchool.swift` (per-species dart rate and speed, `society.schools[id]`, scull uniforms and gait, `big(excluding:)`).
  Their `AquariumCommunity` enum and preset lists are folded into the community system: each species has a builder in
  `AquariumCast.speciesBuilders` (from `AquariumCommunity.schoolBuilders()`) and one roster line per community, so they
  come and go through the doors, flee the net and the sleeve, and small ones (under 9 cm) can be the net's catch.
- **Schools see each other.** Every school treats the other schools (the tetras and every community species, the
  discus excepted: it is a big fish) as soft obstacles within 2.2 body lengths, the smaller fish giving way more; when
  calm, a little alignment with near fish of another kind (loose mixed shoaling); alarmed, each keeps to its own kind.
  A whole school far away is skipped by its centroid.
- **`Quality.appleTVPreset`**: the TV preset is flagged explicitly (was inferred from the plant density). On it every
  school is left out of the mirror passes and each member builds its `countLean`.
- **The leap** scales with the air in view: from the camera's top edge at the fish's depth (or the tank's top rim,
  less 1.5 cm) down to the waterline, apex 75 percent of that (2 to 20 cm). Lower the waterline and the leap shows.
- **The album rule is soft** (Justin, 23:30: "Don't be afraid to allow fish or layout to be in front of the album").
  Goals across the cover are allowed again; a big fish in front of it is only moved off outside its linger window
  (`FishSociety.mayLinger`: about 70 percent of each 70 to 110 s cycle it may stay), so it can cross, pause and linger
  but not park for most of a song. `FishSociety.artRuleStrict = true` restores the round 3 rule.

### The communities (`AquariumCommunity.named`; the swipe presets use these names)

Counts are Mac / Apple TV preset. Species keys: `tetra`, `rummynose`, `harlequin`, `tigerbarb`, `zebradanio`, `ram`,
`clownloach`, `discus`, `angelfish`, `puffer`, `gourami`, `pleco` (corydoras are the bottom crew's, always there).

| Name | Members | Fish update, TV preset |
|---|---|---|
| `southamerican` (default) | cardinals 70 / 44, rummy-noses 36 / 24, hatchetfish 10 / 8, discus 3, angelfish 2, rams 2, pleco | 1.9 to 2.1 ms (busy machine) |
| `asian` | harlequins 64 / 44, zebra danios 20 / 14, clown loaches 3, kuhli loaches 4, gouramis 2, pleco | 1.32 ms |
| `barbs` | tiger barbs 16 / 12, zebra danios 20 / 14, harlequins 40 / 28, clown loaches 3, pleco | 1.15 ms |
| `bigschool` (alias `shoal`) | cardinals 140 / 60, gouramis 2 (rarely), pleco | about 1.9 ms (2.25 at 70, 2.54 at 90) |
| `centrepiece` | the puffer, zebra danios 16 / 12, rummy-noses 18 / 14, pleco | 0.76 ms |
| `quiet` | harlequins 30 / 22, rams 2, gouramis 2, hatchetfish 8 / 6, a betta when built, pleco | 0.58 to 0.67 ms |
| `reef` | the clownfish pair (host role, in its anemone), the blue tang | small |
| `planted` | the first pass tank: cardinals 110 / 80, angelfish, puffer, gouramis, pleco | 1.74 ms |
| `everyone` | the round 3 tank, no traffic | 1.05 to 1.16 ms |

Measured with `--app-bench --layout C --quality appletv --size 1920x1080` through the slot wrapper while other workers
were rendering (noisy). The most expensive are `southamerican` and `bigschool` (about 1.9 ms). GPU p50 on a busy machine:
`everyone` 8.5 ms, `southamerican` 9.4 to 10 ms, `bigschool` 10.6 ms (on a quiet machine `everyone` read 6.2 ms, so
expect about 7.7 and 8.6 ms).
## Round 4, second pass (`aq4/species`)

- **The TV level has soft fin rims.** `pack_fish_assets.py` bakes `mesh_tv_fin.png` (512, RGBA, alpha fading over the
  rim) for every community species from the TV mesh's own atlas; `FishTemplate.make` and `makeScull` use it
  (`fish.json` `mesh.tv.finAlbedo`). The discus now builds its TV mesh too (`makeScull` reads `mesh.tv`). Capture:
  `tv_level_rummynose_mac_left_tv_right.jpg`.
- **Angelfish streamers.** Its fin alpha is baked with a lighter outline smoothing (`smooth 0.003`, `thresh 0.45`,
  `fade 0.01`): the thin trailing caudal and dorsal streamers stay. The small teeth where its fins meet the body: not
  fixed.
- **Gourami feeler root.** The procedural feelers no longer start in a wide pale membrane (`FishScullSpec.ventralRootFlare`
  0.12, was 0.88). A forked pale stub of the generated mesh remains at the root: it belongs partly to the body group and
  partly to the fin group (`AQ_SCULL_DROP=g0` and `g1` each remove part of it), and cutting it by height either missed
  or opened a hole in the belly. Not fixed.
- **Pleco eyes** (`Pleco/PlecoEyes.swift`): two domes laid over the painted eyes, found from above on its mesh (s 0.205,
  |z| 0.062), looking up and out, each jumping on its own (quicker while it is wary), with the shared cornea glint.
  It clings belly to the glass, so they show only when it sits on a stone or swims side on (not seen in a capture yet).
  Corydoras: not done (they live in `Creatures/`, another stream).
- **Puffer close-up**: `eyes_puffer_closeup.mp4`, the head in a three-quarter view, both eyes swivelling on their own.
- **Two more species**: the marbled hatchetfish (a deep-keeled school that hangs at the waterline, the water nobody else
  used) and the kuhli loach (a banded worm-thin loach with a whole-body anguilliform wave, low on the sand). Both in the
  roster table above and in `presets` (`amazon` and `gentle` get hatchetfish, `asian` gets kuhlis). Not done: betta
  (long fins want procedural fins), swordtails, glowlight (reads as a smaller cardinal from the couch).

| Species | Triangles (Mac / TV, without eyes) | Bundle |
|---|---|---|
| hatchetfish | 3683 / 1381 | 1.94 MB |
| kuhli loach | 3733 / 1399 | 2.01 MB |

All nine community species with their TV fin textures: 19.3 MB (rummy-nose 1.92, harlequin 1.93, tiger barb 2.02, zebra
danio 1.90, ram 2.13, clown loach 1.80, discus 3.68, hatchetfish 1.94, kuhli 2.01 MB). Spend in the second pass: two
image calls and two Meshy tasks, about $1.40 (round 4 in all about $7.20).
- **A gourami can be the catch** (about a third of the visits the puffer does not take, when it is within 60 cm of the
  hoop as the net comes in): drawn in, it sags and thrashes in the bag, then squirts out under water (wriggleFree) or
  flips out once the bag clears the water, arcs (from the air in view) and dives back with a splash, then hides.
- **Waterline.** Every band near the surface follows the tank's waterline (the integrator lowered it to 73 cm): the
  doors and arrival points (`AquariumPopulation.inWater`) and the school species' own depth band at build time.
- **Open roster.** A `loner` slot for the betta is in `quiet` (skipped until `FishSpecies.named("betta")` exists).

## Round 4, third pass (`aq4/species`)

### The puffer (owner: "the eyes ... need to move around like it's looking around", "when it puffs up ... actual little spikes")

- **Spines** (`PufferModel.spines`, `spineMaterial`, a term in the body program of `PufferShader`): about 400 short
  spines over the body (not the snout, the eyes or the tail), each a thin three-sided spike whose base sits just under
  the skin at a body vertex. Tips carry uv.y 4, bases 3, the length in uv.x (longer on the belly). Deflated they are
  collapsed under the skin; from 45 percent inflation they rise along the swollen surface's normal, raked back, and
  stand straight out from 80 percent; they fold back as it deflates. A darker root, a pale tip with a soft highlight.
  1.2 k triangles, one draw. `AQ_PUFFER_SPINES=off` leaves them out.
- **Eyes**: a bigger pupil and a wider, brighter gold iris ring (`PufferSkin.eye`), the eyeball 10 percent larger
  (`PufferSpec.eyeRadius` 0.03). Each eye jumps to a clearly different place (at least 0.45 rad away), holds it 1.2 to 3.6 s
  while creeping a little, then jumps again; the two eyes are independent and counter-rotate as the body turns.
- Clips (TV level): `puffer_spines_inflate_deflate_closeup.mp4`, `puffer_spines_inflate_deflate_couch.mp4`,
  `eyes_puffer_closeup.mp4`.

### Saltwater (owner: "a really big one that host clown fish", "maybe add a blue tang")

- **Clownfish pair** (`Clownfish/`): ocellaris, 8 cm (female 1.12x, male 0.9x). `AquariumClownfishPair`, an own brain on
  `FishMotor`: nestles just above and down among the host's tentacles, turning on the spot nose to the anemone (the
  pectoral waddle), darts out one or two body lengths every 8 to 25 s and back; the female sits on the outer side toward
  the nearest other fish; a disturbance within reach, the net within 60 cm or a falling album sends both down into the
  tentacles for 6 to 18 s. Host: `AquariumClownfishPair.hostProvider` (integration: `{ $0.hostAnemone }`, the reef
  worker's property), else the first anemone of `AquariumReef` (radius 7 cm).
- **Blue tang** (`BlueTang/`): 15 cm, AquariumFishSchool of one, nearly steady gait, high cruise and wander, long darts:
  it sweeps the tank. Not done: tilting on its side to graze rock.
- Preset `reef` = clownfish 2, blue tang 1 (`AquariumCommunity.install` builds the pair when the list names `clownfish`).
  `--zoom clownfish0,s` follows one.

### Individuals (owner: every school was clones)

- Each fish draws its own colouring from its seed (`Eyes/FishLook.swift`): hue, saturation, brightness and pattern
  contrast deltas; males brighter, females plainer for the ram, tiger barb, gourami, zebra danio and harlequin; the odd
  washed-out or very dark individual. Fright (the brain's urgency, a C-start) washes the colours out within about a
  second (paler, greyer, flatter); they come back over tens of seconds. One float4 uniform `fs_look` read by the skin,
  fin, silver and membrane surfaces (`FishLookShader.inject`), no extra textures. Size: the species' `lengthSpread`
  (0.1 for the rummy-nose, so a few juveniles).
- Not done: deeper or slimmer bodies, nipped fins and scars, display colours.

### Feeding time (`AquariumFood.swift`)

A pinch of 26 to 35 flakes and 5 to 7 pellets lands at the surface near the front (three tiny splash dimples). Flakes
float with the surface current and soak 3 to 18 s, then flutter down at 0.7 to 2.2 cm/s, tipping and side-slipping;
pellets go under in 1 to 2 s and sink at 4 to 5 cm/s. School fish go for the bits in their own water (never below
their band), the bold within a second, the shy after a few; a fish takes a bit only by reaching it with its mouth,
opens its mouth, swallows for 1.5 to 4 s before the next, and now and then spits a flake out and takes it again.
Bottom fish (a band starting under 10 cm: rams, loaches, kuhlis) take what sinks under 14 cm or lies on the sand. The
eyes look at the food (`FishLookField.extraPoints`). Schedule: every 25 to 40 minutes of scene time, never while the net
is in, never within 20 s of a disturbance (a sleeve landing). `--feed t` (render tool), `AQ_FEED=t1,t2`,
`AQ_FEED_LOG=1`. In the South American tank nothing reaches the sand yet (the rams take it on the way down).
Bottom crew hookup (not mine): `AquariumFood.current?.nearest(to:within:where:)` and `eat(_:)`.
### More species (owner's picks after midnight)

- **Lionfish** (`Lionfish/AquariumLionfish.swift`, key `lionfish`, marine): body from the generated mesh (generated with
  its fins folded); 15 pectoral rays a side and 13 dorsal spines are separate procedural ribbons (no alpha cards), each
  with its own irregular maroon and cream bands, a translucent root and a solid tip; their pose is built in the vertex
  shader from one uniform (`lf_fan`: flutter phase, spread, forward swing): the fan opens like wings, the rays arc and
  their tips curl, a slow flutter travels across the fan; the spines rake back and sway with a lag. Brain: drifts nose
  down by the rocks; when a small fish is within 45 cm it herds it (fans spread wide and swung forward, slow approach),
  then a lightning lunge with the mouth open past where the fish was (a miss, and a startle for the others), then a
  long rest. 1.1 k triangles of rays.
- **Mandarin dragonet** (`Mandarin/`, key `mandarin`, marine): the plate generated at high quality, a 2048 atlas (1024 on the
  TV level); short hops with a fast pectoral flutter, stops dead, pecks (the school's peck errand), low over rock and sand.
- **Archerfish** (`Archerfish/AquariumArcherfish.swift`, key `archerfish`): cruises under the surface tilted up. Every
  70 to 160 s a small insect lands on the underside of the frame 3.5 to 5.5 cm over the water; the nearest fish lines up
  under it, holds still nose up, spits (a chain of bright droplets along the arc, about 0.2 s, a small splash where the
  jet leaves the water), the insect falls (gravity), splashes (`AquariumSplash`), and all of them race for it.

### Feeding time (`AquariumFood.swift`)

A pinch of 26 to 35 flakes and 5 to 7 pellets lands at the surface near the front (three tiny splash dimples). Flakes
float with the surface current and soak 3 to 18 s, then flutter down at 0.7 to 2.2 cm/s, tipping and side-slipping;
pellets go under in 1 to 2 s and sink at 4 to 5 cm/s. School fish go for the bits in their own water (never below
their band), the bold within a second, the shy after a few; a fish takes a bit only by reaching it with its mouth,
opens its mouth, swallows for 1.5 to 4 s before the next, and now and then spits a flake out and takes it again.
Bottom fish (a band starting under 10 cm: rams, loaches, kuhlis) take what sinks under 14 cm or lies on the sand. The
eyes look at the food (`FishLookField.extraPoints`). Schedule: every 25 to 40 minutes of scene time, never while the net
is in, never within 20 s of a disturbance (a sleeve landing). `--feed t` (render tool), `AQ_FEED=t1,t2`,
`AQ_FEED_LOG=1`. In the South American tank nothing reaches the sand yet (the rams take it on the way down).
Bottom crew hookup (not mine): `AquariumFood.current?.nearest(to:within:where:)` and `eat(_:)`.

## Round 4, the night shift (fishlife): the owner's list

- **Shed level** (`AquariumPopulation.shed`, 0 to 1, for the frame governor; `cast.population?.shed`): every schooling
  member's wanted number in view is cut by up to 60 percent and the big visitors leave first from 0.7; fish go out
  through the back doors at three times the event rate, never popped; set it back and they return the same way.
  `AQ_SHED=v`. Measured on `southamerican` at 1: 49 of 56 cardinals in view down to 19 within a minute and a half. The
  Apple TV counts are kept at today's budget (explicit `countLean`) until the species worker's school batching lands;
  `AquariumCommunity.leanFraction` (0.8) is the default for a member without one.
- **Feeding, finished.** More food (30 to 40 flakes, 8 to 12 pellets); small fish (under 6 cm) take flakes only; each
  school eats its share (about one bite per five fish) and is full, so a good part reaches the sand; bits that land on
  a stone stay there. The puffer goes for pellets and crunches one (mouth working 1 to 2 s). Corydoras hop to food on the
  sand and eat it, shrimp swim to it and pick it up, the crayfish walks to it and takes it with the claws (marked small
  edits in `Creatures/AquariumCorydoras.swift`, `AquariumShrimp.swift`, `AquariumCrayfish.swift`). Measured (layout E,
  South American): of 42 bits, 13 still sinking at 66 s, 5 to 8 on the sand at 100 to 115 s, then taken by the crew.
- **Aggression** (`FishSociety.nips`): tiger barbs chase a group mate or go for the trailing fins of an angelfish or a
  gourami (every 10 to 35 s, a 1 to 2 s chase, a nip on contact); rams hold the patch they settled on and charge a small
  fish that comes into it, and every 70 to 150 s the two lock lips and push; the angelfish charge any small fish
  loitering in front of them (the community species too); the puffer snaps at a fish right under its nose. The fish
  nipped bolts with a C-start, is frightened (pales: the species worker's stress paling reads the fear) and keeps away.
- **Solid world.** Nose and tail of every school fish kept out of stones, wood, glass and sand every step (not only the
  centre); a centre found inside a stone is stepped out along the field; big school fish (the discus) and the
  angelfish pair never overlap; a fish wedged for 2.5 s while trying to swim slips out along the roomiest way for 1.2 s.
  `scene.animalObstacles` (the chest, the critters) are part of `movingObstacles`, which every fish already treats as
  solid. `aquarium-render --fish-solid-check s` counts body-point penetrations (layout C, South American, 180 s: the
  rummy-noses' 12,390 body-point frames in stones and 16,061 under the sand down to 1,066 and 840; layout A down to tens).
- **Night** (`scene.fishActivity` under 0.5): school fish slow down, stop darting, loosen, settle into the lower third of
  the water and hang nearly still on the pectorals; the big fish slow and sink; the puffer rests low. A startle still
  wakes them (fear and alarm override). `AQ_FISH_ACTIVITY=0.25` in the render tool.
- **The sticker** (`scene.looseSticker`): the boldest calm small fish within 70 cm swims to the edge (`grip`), bites it,
  sets `claimedBy` and writes `carriedTo` (its mouth) every frame, swims off fast with it to a door at the back glass
  (the sleeve code removes the sticker when it gets there) while one or two of its school chase its tail for a few
  seconds. One carrier in the tank at a time (`FishSociety.stickerClaim`).
- **Arrivals from behind plants**: an arriving fish comes out from behind a plant clump at the back when its water has
  one (starting only a little dimmed), else out of the murk at a black door. Doors are never under the sand.
- **Grazers** (`AquariumFishSchool.grazers`: the blue tang, the mandarin) pick at the rock, tilting their flank to it.
- **The discus group** follows its goal more strongly, so it no longer sits in one corner.
- **More members, no core change.** `reef` (clownfish as `host`, blue tang, mandarin), `reefbig` (lionfish, tang,
  mandarin pair), `archers` (archerfish, hatchetfish, cardinals). Any component that wants the fish society adopts
  `FishSocial`; the octopus, jellies and the rest join by key with a builder and a roster line. A tap on the glass goes
  through `scene.disturb(...)`.

## Draw calls (species stream, after midnight)

SceneKit's encode CPU had grown from 6 ms a frame (round 3) to 19 to 22 ms on the Mac with the community tanks: every
school fish was 3 to 4 draws per pass (body, fins, pectorals, eyes). Two steps, both on by default:

1. **A fish is two draws** (`FishTemplate.make`, method C). The built eyes join the body's element and the body material
   paints them in the shader (`FishTemplate.mergedEyeSurface`: pupil, iris ring, rim, cornea glint, the plain geometric
   normal); the pectorals join the median fins' element (`mergedPecSurface`, a constant opacity). The second part's
   vertices carry u + 2 (every map repeats, so it samples the same texel) and `FishSwimShader.geometry(c, part:, alt:,
   tangent:)` picks the pose block per vertex. `AQ_FISH_MERGE=0` restores the four elements.
2. **A school is two draws** (`FishBatch.swift`, used by `AquariumFishSchool` when it has one build method and no
   line-up). One geometry holds N copies of the fish; copy i carries u + 4 i, from which the shaders recover the fish
   index. Each fish's state is 11 RGBA float texels of a small MTLTexture filled once a frame and read in the vertex and
   surface stages (`fs_data`): wave, bend, fins, life, eye gaze, colour and stress, orientation, place and size, murk and
   flash, and for sculling species the tall fins' springs and the filaments. A fish that is away has size 0; the murk
   at the doors shrinks and dims it as `FishShade` did. The school's per-fish nodes stay out of the scene (its brain and
   API are unchanged); a fish caught by the net leaves the batch (slot zeroed) and is drawn by its own node until the net
   lets it go. `AQ_FISH_BATCH=0` restores a node per fish.

| `--app-bench --layout C`, TV preset (one run each, other workers busy) | Draws, main pass | Encode p50 | Fish CPU | GPU p50 |
|---|---|---|---|---|
| southamerican, four elements a fish | 484 | 20.3 ms | | 9.5 ms |
| southamerican, two elements | 333 | 12.8 ms | 2.2 ms | 9.9 ms |
| southamerican, batched | 183 (143 at t 40) | 2.9 ms | 1.0 ms | 6.0 ms |
| bigschool, two elements | 380 | 15.6 ms | 2.7 ms | 10.8 ms |
| bigschool, batched | 168 | 2.6 ms | 1.3 ms | 6.2 ms |

Not batched: the angelfish and gourami pairs (own components, about 5 draws a fish), the puffer, the single species
with own brains (lionfish, archerfish, betta, clownfish), line-ups. Translucent fins of one school are drawn in index
order without sorting (they are faint; no artefact seen).

## The betta (`Betta/AquariumBetta.swift`, key `betta`)

One male veiltail. Remade 2026-11-21 (aqm/betta): the whole fish is one generated mesh with its long fins spread
(`scripts/aquarium/README.md`, "Betta"), the fins split by the packer and drawn with their own soft-edged alpha (the
angelfish route); the procedural fin sheets are gone. The fins move like cloth: each fin vertex carries its distance from
its root on the body outline (a vertex colour computed at load), and the vertex shader delays the body's own swim wave by
that distance, sends a ripple out to the free edge, trails the edges in turns and sweeps them back with speed (springs on
the CPU), and spreads (flare) or folds and hangs (droop) them. The skin keeps the bake's royal blue with a
structural-colour lobe (its own surface: the shared tetra-stripe detector darkened it to a dark metal). Brain: slow steady
cruising legs between the plant tops and the upper water that keep clear of the album, hovers on the pectorals, a flare at
its reflection in a side glass, trips to the surface for air (nose just touching), short rests on a leaf; a watchdog moves
it on when it lingers; it makes way for bigger fish. Look development: `AQ_LINEUP_BETTA`, `AQ_BETTA_PATH`,
`AQ_BETTA_FLARE` (see the file).
### After the school batching (species worker, two draws per school)

With the batch merged, the Apple TV counts are 80 percent of the Mac's again (`leanFraction`, no per-member
`countLean`). `--app-bench --layout C --quality appletv`, busy machine: `southamerican` GPU p50 8.1 to 8.3 ms, fish
update 1.5 ms; `bigschool` 9.5 ms, 1.75 ms; `asian` 7.6 ms, 1.24 ms; `everyone` (the round 3 tank) 8.6 ms, 1.0 ms. The
schools now cost about what the round 3 tank did in draw time.

## Last pass (species stream, before 04:30)

- **Blue tang** (`BlueTang/AquariumBlueTang.swift`, the `bluetang` builder): its own brain (as a school of one it
  hovered in a top corner): long legs end to end at new heights and depths; every 25 to 60 s it grazes the rock tilted on
  its side with its mouth working; at night (`scene.fishActivity` < 0.5) it lies wedged low against the rock.
- **Lionfish**: 24 cm life size, fans held open (spread 0.88 at rest), brighter bands with a little emission (they read
  under the actinic mood), lives in open water in front of the reef, pushed out of the rock along the field's gradient,
  clamped inside the tank. On layout I it is in view the whole minute.
- **Pairs' draw calls**: the angelfish's and gourami's built eyes join the body element (painted in the shader, as the
  schools): one draw less a fish. `AQ_FISH_MERGE=0` restores.
- **Breathing**: gill covers pump a little wider (they ride the batch's `fs_fins` texel; resting rate, faster with
  exertion after a fright or a chase, the jaw with it; yawns as before).
- Not done: nipped fins and scars; the angelfish's teeth where fins meet the body; the gourami stub's forked shape.
### Night shift, verified

- Sticker (layout E, `AQ_STICKER_PEEL=5`, `AQ_STICKER_LOG=1`): a cardinal goes for it at 50 s and gives up as it drifts
  away (63 cm); a rummy-nose goes for it at 75 s, takes it at 84 s on the gravel by the front right, and carries it
  back: (50, 12, -14) to (19, 24, -41) in 8 s with the sticker trailing about 12 cm behind (the sleeve code's drag).
  The fish leaves its own water to reach a sticker on the gravel and bites from a short reach.
- The puffer crunches a pellet in `centrepiece` 7 s after the pinch lands (`food: the puffer crunches a pellet`).
- Solid check after the fixes, 180 s each, South American: C 1,066 / 840 body-point frames (one rummy-nose in a pocket
  under the left ledge before the wedge rescue frees it), A, E, F, G, H, J under 50 per kind (most of them the first
  frames at the spawn points); the discus no longer touches the gravel; the angelfish's length is off the glass.
- Night (`AQ_FISH_ACTIVITY=0.25`): the cardinals and rummy-noses settle low and loose; the discus and angelfish go
  below their daytime band; bottom fish keep theirs.

### Last hour: staging, play, the tail of feeding

- **Staged nips (tiger barbs).** One event per school at a time, 20 to 35 s apart, only in open water at the front
  (z above -32 cm, inside the side panes): the aggressor holds still and flares (fins up, its stripe lit), makes a run-up
  of one to four body lengths, darts at 4.2 cruise and makes contact with the victim's tail; the victim C-starts (the
  flank flashes) and bolts, the aggressor chases it for a second, then both settle. Layout E, `barbs`, 120 s: four
  flares, four nips, 1.3 to 4 s from flare to contact (`AQ_AGGRO_LOG=1`). Rams swim out to open sand 12 cm behind the
  front glass to lock lips.
- **Play.** Small fish ride the bubbler's column (`equipment.bubbleColumn`): in low, lifted by the plume, peel off
  near the top, and four times in ten come round again; one rider at a time, every 12 to 30 s. When the chest opens
  (`scene.treasureChest.lidAngle`) the bold ones come to look from a few body lengths; its burst (`lastBurst`)
  scatters whoever is within 30 cm.
- **Never born in a stone.** A school fish's start point is lifted out of the hardscape before it swims (the rummy-nose
  wedged under layout C's left ledge had spawned there).
- **Feeding's tail.** Flakes sink at 2.4 to 4 cm/s after soaking (the last ones are down 15 to 30 s after the frenzy),
  pellets after 1.5 to 4 s at the surface; more pellets, and the puffer goes for them faster and chews for less time.

## Albumfish: how the animals react to the album coming and going (`FishAlbumFear.swift`)

One shared helper every brain reads. Per frame the first brain to ask refreshes it from what the sleeve code already
publishes; per animal it keeps a small `FishAlbumFearState` (fear, flee direction, freeze, berth, the curious visit).

- **Contract for whoever moves the album** (the sleeve, the exit tool, the net): every board and tool in the water in
  `AquariumScene.movingObstacles` (read through `sleeveObstacles`) with its `velocity` and `falling = true` while it
  moves; any disturbance raised through `disturb(_:)` or `splashes` with no `glassTap` and strength >= 0.5 is an album
  event (entry 1.0, landing ~0.75, lift-out ~0.7). Events within 1.2 s and 45 cm are one event. Nothing else is needed.
- **Startle**: within `startleRadius` (scaled by the event's violence) a C-start and a burst away, after a latency
  that grows with distance; out to twice that a turn or twitch. Scaled by a per-fish jitter and the tank's habituation
  (an event under a minute after the last one reacts less: about 0.7 with a song every 20 s, 1 after three minutes).
- **Berth**: each moving board's swept box over the next 0.6 s is kept `berth + L/2` (more for a fast board) away,
  sideways across its path, bent off the glass.
- **Return**: the fear fades on `returnTime / 3`; the school's own fear (staggered by boldness) follows it. Curious
  kinds visit the new board 2 to 10 s after it rests. Bottom styles (`freeze`, `tuck`) stop instead of bolting.
- **Hooks**: FishMotor brains hold a `FishAlbumFearBank("species")` and call `bank.apply(scene, &intent, &motor, i)`
  before `motor.step`; the puffer uses `applyTarget`; cory, pleco, shrimp and crayfish use `read`.
- **Switches**: `AQ_ALBUM_FEAR=0` measures but changes nothing; `AQ_ALBUM_FEAR_TRACE=1` prints one line per song
  change on stderr (peak flee BL/s, seconds back to normal and frames touched by a moving board, per kind).
- **Cost**: nothing in a quiet tank but one lookup per animal; during a song change about 4 box distances per animal
  per board at 30 Hz (Bright Water: about 130 animals, 1 to 2 boards: about 1 k box distances a frame, under 0.1 ms).
