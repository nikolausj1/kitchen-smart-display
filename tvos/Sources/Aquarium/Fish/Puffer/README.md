---
title: "Aquarium fish: the puffer"
created: 2026-11-11
modified: 2026-11-11
version: 1.1
author: Claude Opus 5.5 (claude-opus-5-5)
tags: [aquarium, scenekit, apple-tv, fish, puffer, animation, look-development]
---

# The puffer

A young Mbu-style freshwater puffer, 20 cm, the personality of the tank (spec:
`docs/designs/aquarium.md`, "The cast"). It shares the fish rig's model space, outline, ring
body, asset loader, plate sampling and water materials (`../README.md`), and has its own motor,
swim shader, eyes, brain and inflation, because a puffer does not swim like other fish: the body
stays nearly still while the fins work.

## Files

| File | What it does |
|------|--------------|
| `PufferSpecies.swift` | `FishSpecies.puffer` (the shared slots) and `PufferSpec` (fins, eyes, inflation ellipsoid, hover dynamics, fin rates, puff interval, preferred bands) |
| `PufferShader.swift` | The geometry modifier (fin poses, inflation, spine and rear-only burst wave), the skin surface (velvet, stretch paling, belly spines), the cornea glint |
| `PufferSkin.swift` | Method A skin painted in code; method B photo projection; method D photo skin baked into the mesh's UV atlas; the flank patch; fin, eye and eye-roughness textures |
| `PufferModel.swift` | `PufferBuild` (A, B, C, D), `PufferTemplate` (geometry and materials per build), `PufferUniforms` |
| `PufferMotor.swift` | `PufferCommand`, `PufferEye`, `PufferMotor`: the hover gait, fins from demanded force, tail burst, inflation sequence, independent eyes |
| `AquariumPuffer.swift` | The component and its brain: acts, points of interest, interest API, disturbances, puff scheduling |

Assets: `python3 scripts/aquarium/pack_puffer.py` runs the shared pack and then adds what this body
needs: `skin_side.png`, `skin_top.png`, `skin_front.png` (the plates with the painted eyes filled
in, the side view's pectoral and the top view's edge-on dorsal replaced with skin from beside
them), the front plate mapping and the eye positions under `"puffer"` in `fish.json`, and the mesh
regrouped (the shared heuristic called the lower lip a fin). Run it instead of
`pack_fish_assets.py puffer`, or the extras are lost.

## Using it

```swift
let p = AquariumPuffer(scene: aq, methods: [.meshPhoto])!       // D; or .procedural, .photo, .mesh
aq.addAnimals(p)
p.interestSources.append { school.positions.map { ($0, 0.3) } }   // moving things to watch
p.addInterest(sleeveLandingPoint, salience: 1, duration: 20)        // a point that matters a while
```

Disturbances arrive through `aq.disturb(_:)` like the tetras'. `spec.puffInterval` (default 150 to
480 s, random spacing) sets the unprompted puffs; `forcedPuffs` forces them for look development.

Render tool (same flags as the tetra, see `../README.md`):

```sh
swift build -c release --package-path tvos --scratch-path /tmp/smartdisplay-aq-puffer-spm
R=/tmp/smartdisplay-aq-puffer-spm/release/aquarium-render
$R --clip 0 20 --size 1920x1080 --layout A --background black --fish puffer:D --out puffer.mp4
AQ_OFF=dof $R --clip 0 20 --size 1920x1080 --fish puffer:D --zoom puffer,4 --out close.mp4
AQ_OFF=dof AQ_PUFFER_APPROACH_YAW=-0.9 $R --clip 0 24 --fish puffer:D --puffer-approach 0,36,-8 --puff 7 --zoom puffer,3.5 --out puff.mp4
AQ_LINEUP_YAW=-1.45 AQ_OFF=dof $R --still 3 --fish puffer:ABCD --lineup --zoom 0.5,0.535,2 --out lineup.png
$R --clip 0 20 --fish puffer:D --fish tetra:B --out mixed.mp4      # it watches passing tetras
```

| Flag or variable | Meaning |
|------------------|---------|
| `--fish puffer:A`, `:B`, `:C`, `:D`, `:ABCD` | build(s); several letters only with `--lineup` (one puffer otherwise) |
| `--fish` repeated | several species in one tank |
| `--puff t` | force a puff at scene time t (repeatable) |
| `--puff-interval a,b` | unprompted puff spacing (s) |
| `--puffer-start x,y,z`, `--puffer-approach x,y,z` | where it starts; start by swimming slowly to a point and looking out through the glass |
| `AQ_PUFFER_APPROACH_YAW=rad` | the heading it holds at that point (-1.57 faces the glass, -0.9 is a 3/4 view) |
| `--zoom puffer,scale` | the crop follows the puffer |
| `AQ_FISH_HIDE=body,fins,pecs,eye,cornea,patch` | hide parts (material name prefixes) |
| `AQ_FISH_LOG=file.csv` | per frame: t, speed, yaw rate, inflate, x, y, z, right pectoral amplitude, median amplitude, act |
| `AQ_PUFFER_FREQ`, `AQ_PUFFER_LINEW` | method A's maze frequency and line width (look development) |

## The four builds

- **A, procedural**: the ring body from the measured outline, the skin painted in code (the maze
  is the zero set of warped 3D noise on the surface point, its width held even through the noise
  gradient, so no seam and no stretch; dark lines on gold on the flanks, gold lines on dark on the
  back, spots on the peduncle, a pale belly, pale lids, a pale beak), painted fins.
- **B, photo skin**: the same body with the side, top and front plates projected by the surface's
  3D normal and blended (side where it faces sideways, top where it faces up, front on the face
  only); the belly samples the photo's belly away from its soft edge, so the round body does not
  smear. The photo's own dorsal, anal and caudal fins.
- **C, Meshy mesh**: its PBR maps and median fins. Its pectorals are rigid slabs, so they are
  replaced by the procedural fans; the opening at their root is covered by a patch of B's skin on
  the ring body's flank, tucked just under the mesh so it only shows through the hole.
- **D, hybrid**: the mesh (its beak, lips, nostrils and eye sockets) with the photo skin
  re-projected onto it and baked into its own UV atlas at build (0.5 s): every body triangle is
  rasterised in UV space with its interpolated position and normal, the mesh's own texture kept
  on the lips and round its eye, the atlas padding grown from the baked texels. The photo caudal,
  painted dorsal and anal (the photo's would bring a strip of belly where the mesh sits inside
  the outline). This is the recommended build.

All four have the built eyes, the procedural pectoral fans, the shader's fin motion and inflation,
the water medium, caustics from the key light's gobo, shadows and the mirrors (`addAnimals` marks
the node reflected; the instances copy the mask).

## Motion

- **Hover gait** (`PufferMotor`): the brain gives a place and a heading; a controller asks for an
  acceleration and a yaw acceleration in the body frame; the fins can give a lot forward, less
  backward, little sideways, enough vertically, and turn the fish on the spot well. Drag is
  anisotropic and short (a blunt body stops fast). The fins' beat pulses the thrust. Small smooth
  water pushes make it correct its station all the time.
- **Fins follow the demanded force**, never a loop: dorsal and anal flap together to one side,
  the wave running back along them (forward thrust: amplitude 0.12 to 0.6 rad, 1.6 to 6.5 Hz);
  pectorals fan constantly with a ripple running down the fan and the membrane lagging at the
  edge (harder for backing, braking, rising; the outside fin of a turn harder; swung out when
  braking); the caudal is folded and a little curled to one side when idle, opens with speed,
  steers as a rudder in a moving turn and beats only in a burst (the body wave is on the rear
  third only).
- **Eyes**: two `PufferEye`s, each its own element and material (so each gets its own
  `fs_life.xy`), with saccades (about 40 ms), fixation with a fresh saccade when the target drifts
  off, independent roaming when not fixating, a forward range of 1 rad (it can look ahead with
  both eyes). The eyeball turns under a clear cornea (an unlit additive cap with a glint from the
  light bar) in a ring of skin.
- **Brain**: cruise along the front glass at mid height (stopping to look), hold station and look,
  face the glass, inspect a point of interest (the cave, the landing spots on rock and wood, the
  wood, open sand, the bubble column, the glass itself) from a body length off, nose down if it
  is low, with pecks, then back off; explore mid-water; follow an interest; between acts often a
  turn on the spot or a little backing. A close disturbance: back off from it (or a tail burst away
  if it is behind), watch it, sometimes puff.
- **Inflation, round 2** (see `../README.md` "Round 2"): gulp by gulp with the mouth, prickled bumps and
  a tight white belly, frantic fin flurries, an awkward bob and roll, a staged deflation in spurts with the
  water jolting it backwards; the flank patch inflates a hair proud of the mesh (`inflateBias`); the left
  flank of the D skin is warped differently (`FishPhotoSkin.flankWarp`); `PufferSpec.scaled(by:)`; the
  puffer publishes itself to `FishSociety` (others give it room, more when puffed) and watches tetras and
  angelfish through it; it pushes the leaves aside and yawns now and then.
- **Inflation** (Phase 0, superseded in detail above, `fs_life.z`, 0...1): three gulps over about a second, the body pushed out toward
  an ellipsoid (belly and flanks most, the head a little, the peduncle not at all), fins and eyes
  carried out with the skin, the skin paling and going glossy as it stretches, tiny spines rising
  on the belly (a normal and colour pattern in the surface modifier), the fins sticking out and
  paddling fast to little effect; buoyant, heavily damped, bobbing and rolling gently for 4.5 to
  8.5 s; water out in spurts over 4 to 6.5 s; a shake back into shape.

## Costs (M1 Pro, Mac render tool, one puffer, 4K, 4x MSAA)

Average of 3 interleaved runs of 90 frames (`AQ_BENCH=90`), render plus readback, the puffer in
view at the front glass. The machine was shared with other renders (load 6 to 10), so treat the
deltas as about 1.5 to 2 ms, not to the tenth.

| Case | All tank effects | Lean (`AQ_OFF=mirrors,surface,shafts,ao,dof`) |
|------|------------------|-----------------------------------------------|
| No fish | 65.3 ms | 41.9 ms |
| A, procedural | 66.9 ms (+1.6) | 43.7 ms (+1.8) |
| B, photo skin | 67.0 ms (+1.8) | 43.7 ms (+1.8) |
| C, Meshy mesh | 66.8 ms (+1.5) | 44.1 ms (+2.2) |
| D, hybrid | 66.9 ms (+1.6) | 44.0 ms (+2.1) |

Seven or eight draws per pass (body, fins, pectorals, two eyes, two corneas; C and D add the
flank patch, D the photo caudal), drawn again by the three mirrors and the shadow pass. A and B
are 6.3 k vertices, C and D 29.5 k. Build: A 0.35 s (skin painting), B 0.5 s, C 0.25 s, D 0.7 s
(the UV-space bake). The simulation is under 0.1 ms per frame.

## Shared files touched

- `tvos/Tools/aquarium-render/main.swift`: `--fish` repeatable and `puffer:...`, `--puff`,
  `--puff-interval`, `--puffer-start`, `--puffer-approach`, `--zoom puffer,s`, the puffer in
  `AQ_FISH_LOG` and the update timing; the puffer watches tetras when both are present.
- `tvos/Package.swift`: excludes this README.
- Nothing else shared: `FishMotor`'s `case .hover` is untouched (the tetras' pause mode uses it),
  `FishSwimShader`, `FishMethod`, `FishTemplate` and the pack script are unchanged. `fs_life.w` is
  free for the angelfish (the puffer's shader is its own program; its `fs_life` layout matches).

## Known limits

- The pectoral fans can read as pale, slightly crumpled membranes for a frame when seen flat on;
  there is no motion blur on their fast beat.
- D: a small pale flap of the mesh's anal-fin root stays under the belly in front of the anal fin
  (the trim keeps the belly whole); the belly underside of B and D shows soft banding (no plate
  sees the belly from below).
- Both flanks come from one photo; since round 2 the left one is warped and mottled differently.
- The inflated body has prickled bumps since round 2, but no creases at the fin bases; up close the
  prickle cells read a little regular.
- A: the maze fragments in places and the colours are flatter than the photo.
- The cornea glint comes from a fixed direction (the light bar), not the real key light.
- Plants are not obstacles (it passes through stems); hardscape is avoided through the SDF.
- Pecks open the beak but kick up nothing; it does not yet nose sleeves or chase the snail (the
  interest API is there for them).
