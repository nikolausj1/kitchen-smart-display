---
title: "Aquarium fish: the shared rig and the cardinal tetra"
created: 2026-11-11
modified: 2026-11-11
version: 1.2
author: Claude Opus 5.5 (claude-opus-5-5)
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
| `AngelfishPair.swift` | `AquariumAngelfishPair` (an `AquariumAnimals` component): the pair's brain, startle to cover and the cautious return |

Assets: `tvos/Resources/Aquarium/fish/<species>/`, made by
`python3 scripts/aquarium/pack_fish_assets.py [species]` from `art-src/aquarium/fish/<species>/`.
Only the tetra is packed and committed; run the script for your species.

## Using it

```swift
AquariumFishAssets.baseURL = folderHoldingSpeciesFolders   // the app: its bundle's Aquarium/fish
let school = AquariumFishSchool(scene: aq, species: .cardinalTetra, methods: [.photo], count: 25)!
aq.addAnimals(school)
school.react(to: AquariumDisturbance(position: p, strength: 1, time: t))   // or just aq.disturb(...)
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
| `--fish tetra:A`, `:B`, `:C`, `:ABC` | build method(s); several letters cycle over the fish |
| `--fish-count N`, `--fish-assets dir` | school size (25); asset folder (default `tvos/Resources/Aquarium/fish`) |
| `--lineup` | one fish per method pinned side by side, swimming in place (a treadmill) |
| `--zoom cx,cy,scale` / `follow,scale` / `fishN,scale` | a crop of the 4K frame (the camera never moves; only its projection narrows); fixed, following the school, or following fish N. Use `AQ_OFF=dof`: depth of field is computed for the full frame and turns to mush when cropped |
| `--disturb t,x,y,z,strength` | `aq.disturb` at time t (repeatable) |
| `AQ_FISH_MODE=travel\|mill\|pause` | hold the school in one mode |
| `AQ_FISH_HIDE=pecs,fins,eyes,body` | hide parts (material name prefixes) |
| `AQ_FISH_LOG=file.csv` | fish 0 per frame: t, speed, drive, amplitude, beat Hz, yaw rate, bend, x, y, z |
| `AQ_LINEUP_YAW=rad` | heading of the line-up |
| `AQ_DEBUGCAM=top`, `AQ_DEBUGCAM_SCALE=cm` | kinematics only: an orthographic camera straight down on the school (to see the body wave and the C-starts) |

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

- Method B bakes the photo's pectoral fin into the flank (a faint pink smear behind the gill)
  and both flanks are the same photo, mirrored.
- Method C fins are closed slabs drawn translucent, so the anal and pelvic fins can look
  doubled up close; its eyes cannot track.
- Avoidance (since the integration) is `FishObstacleField` (`FishAvoidance.swift`), shared by all three brains:
  probes along the wanted way slide a fish along wood, rock and sleeves (the scape's baked SDF and gradient; the
  sleeves as boxes from `AquariumScene.movingObstacles`), a falling sleeve is probed ahead of time and the water
  column under it kept clear, and a hard limit puts a fish that still got inside its body radius back out. Plant
  stems are not obstacles (fish pass through them, as the builders left it).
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
