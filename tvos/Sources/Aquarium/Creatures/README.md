---
title: "Aquarium bottom crew: the crayfish, the progress snail, the corydoras"
created: 2026-11-11
modified: 2026-11-12
version: 1.8
author: Claude Fable 5.2
tags: [aquarium, scenekit, apple-tv, crayfish, snail, corydoras, animation, skinning]
---

# The bottom crew

The animals that live on the bottom and on the glass (round 3). Since the second pass (r3b) each animal is a hybrid:
a generated mesh (Meshy image-to-3D from a generated reference) for the masses, on the procedural skeleton and
controller. `AQ_CRAY_PROCEDURAL`, `AQ_CORY_PROCEDURAL`, `AQ_SNAIL_PROCEDURAL` build the all-procedural versions.

## Generated meshes (r3b)

`scripts/aquarium/gen_creature_assets.py gen|mesh <crayfish|cory|snail>` (reference image, then Meshy image-to-3D;
keys from the environment), `decimate_creature_mesh.py` (headless Blender: weld, decimate, fresh unwrap, bake the
albedo at 1024), `pack_creature_assets.py` (orientation into rig space, part labels, `mesh.bin` + `albedo.jpg` +
`rig.json` into `Resources/Aquarium/creatures/<name>/`; `CreatureAsset.swift` loads it). Crayfish: the generated legs
and antennae are cut away (faces outside the body's width profile, except the two largest forward components, the
claws); the carapace binds to the body bone, the abdomen in six bands blended across each joint to the six abdominal
bones, the fan to the telson and uropods, each claw rigid to one arm bone with its outer prong on a finger bone
(fitted axis, base, pivot in rig.json). The procedural legs (1.15x longer, 1.35x thicker, hips moved out with the
measured carapace width), antennae, antennules and maxillipeds stay, coloured from the shell's sampled colour.
Cory: the whole generated fish on the four spine bones. Snail: the generated shell, its aperture (the pale cream
surface, found in the bake) turned to the glass. One installer, modelled on `AquariumCast.install`:

```swift
let crew = AquariumBottomCrew.install(in: aq, scale: 1.8, seed: 0, cast: cast)   // AquariumStage does this
crew.snail?.setPlayback(progress: 0.42, playing: true, rate: 1 / 213, song: 7, at: sceneTime)
```

| Member | Default | What it is |
|---|---|---|
| `crayfish` | yes | Electric blue crayfish (Procambarus alleni), 18 cm at 1.8x: articulated, walks, forages, threatens, tail-flips, dens, hauls the retired sleeve |
| `snail` | yes | Zebra nerite climbing the inside of an end pane, seen in profile: the song's progress bar (its height) |
| `corydoras` | yes (r3b) | Five panda corys on a generated mesh, 10 cm: shuffle and dig, rest in a row, dash up for air, scatter |

`AquariumBottomCrew.defaultMembers` (or `AQ_CREW=none|crayfish,snail,cory` in the environment) picks the members.

## Files

| File | What it does |
|---|---|
| `AquariumBottomCrew.swift` | The installer, the members, `AQ_CREW`, `AQ_CRAY_COPIES` (cost measurement) |
| `CreatureMesh.swift` | Skinned-mesh kit: lofted tubes and membranes in bind pose, one or two bones per ring, one `SCNSkinner` per animal (one or two draw calls), a flat bone hierarchy set in body space each frame |
| `CrayfishModel.swift` | The crayfish's body: 80 bones, about 6.6 k triangles, vertex colour plus a fine chitin grain and normal map |
| `AquariumCrayfish.swift` | Its controller: gait and IK, appendages, the brain, the tail flip, the den, the haul |
| `CrayfishSilt.swift` | A few dozen soft sprites (premultiplied) for the flips' sand and the corys' digging |
| `AquariumSnail.swift` | The progress snail on the end pane |
| `AquariumCorydoras.swift` | The cory gang |

## The crayfish

Rig (model space: 18 cm, nose +X, up +Y, right +Z, origin mid-thorax on the hip line): carapace with rostrum and
stalked eyes, six abdominal segments with pleura (hinged dorsally, flexing ventrally), telson and two uropod fans,
chelipeds (merus, carpus, palm with the fixed finger, movable finger), four pairs of walking legs (upper, lower,
dactyl), 16-segment antennae, forked antennules, third maxillipeds.

- **Gait.** Metachronal: a wave runs from the back pair to the front on each side, the sides half a cycle apart,
  duty factor 0.72 (at most two feet in the air). A planted foot keeps its world position; a swinging foot is aimed
  at where its rest spot will be at touchdown and set on the ground found under it (`ground(x, z)`: the sand, or the
  top of a low stone from the hardscape SDF). Two-bone IK per leg (knee up and out), the dactyl to the foot, feet
  clamped inside the front glass. The body rides on the planted feet (height, pitch, roll), surging with the power
  strokes. When it stops, the gait runs on until every foot is planted near its rest spot.
- **Appendages.** Claws FK (carried low, raised and spread and opened in threat, held together in a flip, lowered
  to grip), lifted until the finger tips clear the sand. Antennae are follow-the-leader chains (each segment keeps
  its heading through the water, pulled toward its parent; stiff at the base, whippy at the tip; a gentle outward
  curl; flow and sand), their bases swept on slow rhythms and by mode. Antennules flick, maxillipeds flutter, the
  abdomen breathes.
- **Brain** (`AQ_CRAY_LOG=1` prints every change): forage (walk, stop, pick at the sand with the first walking legs
  and lift to the mouth), pause, threat (faces a big fish within 20 cm of its head, or a tetra within 7, claws up;
  habituates after 9 s for 25 to 45 s), unwedging (backs off and turns if it has not moved for 2 s while trying),
  flip (a disturbance with enough fear: 3 to 6 flips of 0.22 to 0.29 s, thrust tail first and a little up, curling
  in the first third, legs tucked, a silt puff at each, heavy drag and negative buoyancy), flee (walks home: the
  cave if the layout has one, else a sand spot the camera cannot see; hides where it is after 22 s), den (backs into
  the cave mouth facing out), emerge (after 32 to 50 s and 18 s of calm: short creeping legs and long stops).
- **Society.** It reads `FishSociety` (fish do not see it there: that list is the midwater worker's); the fish steer
  round it through `AquariumScene.animalObstacles` (a moving box, merged into `movingObstacles` after the sleeve's
  update; a tiny upward velocity keeps it out of the puffer's new-sleeve list); the puffer watches it
  (`interestSources`); it pushes the plants.

### The haul (`AquariumSleeveHauling`)

Round 4: inert. The old album now leaves in the green net (`Sleeve/AquariumNet.swift`), so there is never a retired
sleeve: the sleeve's `retiredSleeve` is always nil and `AquariumCrayfish.haulsRetiredSleeve` is off. The code below is
kept for now.

Per retired sleeve id, seeded: `haulChance` 0.5 (`forceHaul` for look development), after `haulDelay` 14 to 26 s
of calm, while foraging and the sleeve is less than 0.6 buried. It picks a destination (hidden sand behind the
hardscape with a clear run, else the nearer tank end), then the sleeve edge facing it with room to stand behind; it
walks there (over the flat sleeve if it must), faces the sleeve, lowers and opens the claw, closes it,
`beginHaul(id:)`, then walks backwards in tugs (heave 0.7 s, pause, leaning back and bracing), steering its tail
toward the destination, calling `haul(id:grip:velocity:)` every update with the right claw's tip. While held the
sleeve is not listed, so it follows the board as a towed body from where it took hold. It lets go
(`endHaul(id:outOfView:)`) when the estimated centre is hidden from the camera or at the destination (out of view
if that was hidden sand), when it cannot back further, or after 90 s; once per sleeve. A new disturbance mid-haul:
it lets go and flees. Protocol nil, or the sleeve gone before it takes hold: it gives up and forages.

Mock for testing: the render tool's `--mock-retired-sleeve t` (`Tools/aquarium-render/MockSleeve.swift`) lays a
dusty square face down from time t and implements the protocol; `--force-haul` skips the dice.

## The snail

Round 4: the snail lives on one END pane (left by default, `AQ_SNAIL_SIDE=right`), 8.5 cm behind the front glass
with a lazy meander. The camera sees that pane edge-on, so the snail is seen in side profile: the zebra shell standing
off the glass (the generated shell, flattened to three quarters of its depth), the side of the foot (a pale skirt round
the sole, `skirtGeometry`), the snout, two two-segment tentacles angled forward and out from the glass with black eyes
at their bases. It draws in the main pass only (no shadow, no mirrors). The front-glass algae film and grazed track
are gone (with them the per-move CGImage rebuild).

- **Progress.** Height on the pane: `y = start + (end - start) * progress` from just above the gravel (`yMin`) to just
  under the waterline (`yMax`), about 60 cm, so about 0.25 cm/s over a four-minute song. Extrapolated at `rate`
  between calls while playing; speed eases toward the target, capped at 1.4 cm/s (a seek: it hurries and catches up),
  never a teleport. Paused: stops and half withdraws. `progress == nil` (radio): wanders up and down slowly.
- **New song**: it sets off from where it is toward the far end (up-songs and down-songs alternate). It turns round on
  the glass first (0.45 rad/s, through facing the front glass, about 7 s), slowing while it is not aligned.
- **Motion.** The glide pulses with the foot's waves (speed x (1 + 0.5 sin), about 0.7 Hz at a cruise), the body
  stretches 3.5 percent with each pulse, the shell lurches a little with it and sways slowly. Tentacles sweep and
  curl; a disturbance over 0.3 clamps it down for 0.4 + 4.5 x strength s; a weaker one, or a fish passing within
  about 4 cm of the head (`society`, checked 5 times a second), flicks the tentacles back for a few seconds.

In the app: `AquariumModel.ingest` sends `.playback(progress, playing, rate, songSerial)` on every poll;
`AquariumDirector` applies the last one per frame on the render thread to `stage.bottomCrew?.snail`.

## The corydoras

Five skinned fish (body plus a translucent fin element each: ten draw calls), four spine bones with a travelling
wave, pectorals that spread when stopped, a dorsal that lays back in a dash. Gang: a patch that drifts every 25 to
45 s, each fish with its own offset and separation; hops of 3 to 8 cm with tail beats then 0.8 to 2.6 s nose down in
the sand with small puffs; every 110 to 200 s the gang rests in a row for 16 to 28 s; each fish dashes to the
surface every 60 to 150 s (a second follows a third of the time); a disturbance scatters them low and fast, they
hide 2 to 12 s and come back first. The generated body replaced the procedural one in r3b (the procedural build stays behind
`AQ_CORY_PROCEDURAL`); its fins are part of the body mesh and bend with the spine only.

## Round 3c

- **Shrimp** (`AquariumShrimp.swift`, member `.shrimp`, on by default): five Amano shrimp, the generated glassy body
  (dotted flank line from the bake) on a carapace bone and three abdominal bones, procedural legs (five pairs, the
  front two picking alternately down and to the mouth), feelers and antennules, 50 percent transparent. Perches are
  upward-facing wood and stone in view, at least 4 cm above the sand, 7 cm clear of stem obstacles (the anemones).
  Pick, shuffle, hover-swim arcs between perches, a backward flick on a startle (abdomen curl, a dart tail first), a
  sink and a swim back. `--zoom shrimpN,s`, `AQ_SHRIMP_LOG`, `AQ_SHRIMP_PROCEDURAL`.
- **Snail film**: a narrow patchy band only (the crawling height plus or minus 3.6 cm, soft edges), multiply-blended:
  it can only tint and darken what is behind it, so it vanishes over dark rock and plants and shows as a faint
  green-brown over lit sand. Outside the band the glass is clean. The grazed track is clean glass, crisp behind the
  snail and softening (about 45 percent of the film back) toward the far end of the track. `AQ_SNAIL_FILM=0` turns it
  off, larger values strengthen it.

## Round 4: a solid world for the bottom crew

The owner: the crayfish's claws went into the sand, through the album and some rocks; "these animals can't pass
through each other or the environment".

- **Crayfish** (`solid3D`, `pushOut`, `holdOutOfSolids`): stone, wood, the albums (`sleeveObstacles`, standing or
  lying), the anemones and urchins (keep-out domes) and the glass are solid. Walking probes cover the body, tail, the
  claws' reach and the leg shoulders, and slide along whatever they meet; a low stone or slope (foothold within 3 cm)
  is climbed, not pushed against (layout E's wedging). After every step the body is held out of solids in every mode
  (flip, den). Feet: targets beside stone or album faces step aside, a foot under an overhang finds the floor
  (`ground` comes down out of a cave roof), picking and tucked feet obey the same, a swinging foot passes over the
  gravel. Knees that would poke into a leaning album fold out low. Claws: the arm lifts and folds in until tip and
  mid point clear the bed and every solid (not the sleeve it is hauling). Antennae slide along every solid. The tail
  fan never digs in (the body rides up). The net coming close: a tail-flip away from the hoop. A pick turns the
  gravel over with a tiny puff.
- **Corydoras** (`solidify`): snout, middle and tail pushed out of stone, wood, albums, the crayfish's box and the
  glass; the pitch keeps snout and tail on the gravel, never in it (the snout wins on a ridge). Air dashes every 45
  to 110 s per fish (first within a minute), the gulp sends a small surface splash (`scene.splashes`).
- **Shrimp** (`holdOut`): held clear of stone, wood, albums and glass.
- **`--solid-check s`** (render tool): steps the scene without rendering and counts limb probes deeper than 1.5 mm in
  the bed, stone or wood, an album or the glass, per animal, with the worst and the probes that hit most.

Measured (`--cast --cast-scale 1.3 --resting ... --drop ...@30 --solid-check 180`, 5401 frames):

| Layout | crayfish before | crayfish after | corydoras before | corydoras after | shrimp after | snail after |
|---|---|---|---|---|---|---|
| A | 8331 probes, 3191 frames | 27 probes, 23 frames | 12874, 5040 frames | 27, 26 frames | 0 | 0 |
| C | | 445, 269 frames | | 33, 26 frames | 0 | 0 |
| D | | 15, 13 frames | | 6, 5 frames | 0 | 2 (0.24 cm, an album over the pane) |
| E | | 7, 7 frames | | 222, 216 frames (0.8 cm, snouts at the front bank) | 2 | 0 |

What was left after the first pass: a crayfish point 3 cm into the front glass on C and its feet in the den's stone
(fixed: it stops short of the den's back, feet pushed out harder, a last-resort clamp of head, claws' reach, sides and
tail fan inside the glass), cory snouts on E's bank (fixed: the snout wins over the tail, the fish rises on a bank).

### Round 4, second pass (after the integration merge: every layout, the net, the crew against each other)

- The net (`scene.net`) is solid to the whole crew: `AquariumBottomCrew.netDistance` (the hoop's rim as a 0.4 cm wire,
  the bag's mesh as a thin wall behind it). The crayfish tail-flips from the hoop; corydoras dart away from it.
- Corydoras dart out sideways from under a falling album (`movingObstacles` with `falling`, looked 0.6 s ahead).
- Shrimp keep off the crayfish (its box in `movingObstacles`).
- The freshwater crew (crayfish, corydoras, shrimp) is never installed in the reef (I) or the jellyfish tank (J),
  whatever the caller asks (`AquariumBottomCrew.marineOrBare`); the progress snail stays (marine nerites exist, and it
  is the progress bar). Presets already choose the crew from their community keys (`AquariumCommunityAdapter`:
  `crayfish`, `corydoras`, `shrimp`; the snail always); this guard covers `--layout I/J` without a preset.
- `--solid-check` also tests corydoras and shrimp against the crayfish's box, and everything against the net.

`--cast --cast-scale 1.3 --resting cover --drop cover@30 --mock-net none,60 --mock-net nearMiss,120,R
--solid-check 180` (5401 frames; penetrating probes / frames with any; worst depth):

| Layout | crayfish | corydoras | shrimp | snail |
|---|---|---|---|---|
| A | 4 / 4 (0.24 cm stone) | 1 / 1 | 4 / 4 (0.27 net) | 0 |
| C | 0 | 7 / 7 (0.85 bed) | 3 / 3 (0.21 net) | 0 |
| D | 0 | 2 / 2 (0.45 album) | 2 / 2 | 0 |
| E | 118 / 33 (0.30, feet in the net's bag) | 4 / 4 | 23 / 15 (0.29 net) | 0 |
| F root tangle | 0 | 1 / 1 | 12 / 8 (0.30 net) | 0 |
| G cobbles | 15 / 13 (0.57 album) | 2 / 2 | 15 / 14 | 0 |
| H jungle | 1 / 1 | 7 / 7 (0.57 bed) | 0 | 0 |
| K iwagumi | 12 / 12 (0.93 stone) | 8 / 8 (0.43 bed) | 1 / 1 | 0 |
| I reef | not installed | not installed | not installed | 0 |
| J jellies | not installed | not installed | not installed | 0 |

(Final run at 03:15, after the three-box crayfish and the squeeze fix.) Known: the crayfish's box is a coarse stand-in for its body (10 x 2.2 x 4.5 cm half sizes at 1x), so corydoras
"in the box" beside it are often not touching the animal itself. D, F and K were re-run after the corydoras learned
to slide out sideways from under a lying album (D was 237 / 233, F 184 / 178).

### Round 4, second pass: looks, food, the tapped glass, the snail

- **Crayfish looks.** Its generated albedo is repainted from the mesh (`scripts/aquarium/bake_crayfish_albedo.py`:
  every texel of the UV atlas gets its 3D position and part label by rasterising the mesh in UV space): the claws go
  blue-black toward the fingertips, pale blue-white membranes with an orange tinge at the claw's base and the
  finger's hinge, fine pale speckle on claws and carapace with a few dark pits, a dark overlap band at the front of
  each tail plate and a pale rear rim. The procedural legs' joint colour is pale with an orange tinge. The round 3
  albedo stays in `art-src/aquarium/creatures/crayfish_albedo_r3.jpg`. Vertex colours on the generated shell did not
  show, which is why this is in the texture. Shell: rougher, a thinner wet film.
- **Food** (`AquariumFood.current`, the fish worker's): corydoras and shrimp already went for bits on the bottom. The
  crayfish now smells them across the tank (110 cm x k), walks up until the morsel lies under its mouthparts, picks
  with the leg on the morsel's side and eats it as the leg reaches the mouth (`pickT` 0.6), then picks again.
- **Tapping the glass** (`AquariumDisturbance.felt(at:)`): crayfish, corydoras and shrimp already read it. The snail
  now feels a knock through its own pane and clamps down.
- **The snail** is easier to find from the couch: a lighter shell (its bands clearer against the dark pane), a faint
  glow and a small sharp glint. The film and trail are off by default (`AQ_SNAIL_FILM=1`): the pane is seen edge-on.

### Round 4, third pass: claws, morsels, the crayfish's shape, draws

- The crayfish publishes three boxes (carapace, tail, the claws' reach) instead of one coarse box: K's corydoras
  "inside the crayfish" went from 26 to 0. It turns to a morsel it can see beside it, creeps up, eats one per lift to
  the mouth (`crayfish t= ... ate a morsel` in `AQ_CRAY_LOG`). Its two claws live apart (independent sweeps, alternate
  lifts, one now and then probing down onto the gravel).
- E's last residue (crayfish feet and shrimp touching the net's bag, about 0.3 cm for a few frames at t=64) is the net
  moving after the crew in the frame; `netDistance(..., ahead:)` lets readers look a frame ahead.
- Draw calls (`AQ_STATS=1` prints them; main pass / shadow / per mirror pass):

| Animal | main | shadow | per mirror | triangles |
|---|---|---|---|---|
| crayfish (one skinned mesh, shell + limbs materials) | 2 | 2 | 2 | 15.4 k |
| corydoras (5 fish, one skinned mesh each) | 5 | 5 | 5 | 25 k |
| shrimp (5, shell texture + procedural limbs each) | 10 | 0 | 10 | 27.7 k |
| snail (foot, skirt, shell, snout, two feelers each one mesh with its eye; mouth hidden) | 6 (was 15) | 0 | 0 | 9.3 k |

  Not merged yet: the five corydoras could share one skinned mesh (one skinner over 5 x the bones) and the shrimp's two
  materials could become one (the limbs' vertex colours over a white patch of the shell texture), 4 + 5 draws fewer
  per pass. Resting and foraging corydoras now lie level (pitch clamped to -0.45..0.22; nose-up only in the air dash).

## Render tool flags

`--crew` (the crew without the cast), `--crew-members crayfish,snail,cory`, `--zoom crayfish,s | snail,s | cory,s`,
`--mock-retired-sleeve t` (repeat), `--force-haul`, `--song-length s`, `--song-start t` (repeat: new songs),
`--pause a,b` (repeat). `--react-check` now feeds `--disturb` and ignores animal boxes when it looks for the sleeve.
Environment: `AQ_CRAY_LOG`, `AQ_CRAY_START=x,z,yaw`, `AQ_CRAY_FREEZE=1`, `AQ_SNAIL_LOG`, `AQ_SNAIL_FILM=k`,
`AQ_CORY_LOG`, `AQ_CREW`, `AQ_CRAY_COPIES=N`.

## Cost (M1 Pro, `--app-bench --quality appletv --size 1920x1080`, shared GPU)

| | Triangles | Main-pass draws (+shadow, +per mirror) | Update |
|---|---|---|---|
| Crayfish | 6.6 k | 1 (+1, +1) | about 0.05 ms in the animals plus about 0.09 ms of SceneKit commit (80 bone transforms) |
| Snail and film | 5.4 k | 13 (main only) | under 0.05 ms; the film texture rebuild is a few hundredths of a ms when it happens |
| Corydoras (flag) | 8.4 k | 10 (+10, +10) | about 0.03 to 0.05 ms |

GPU: ten extra crayfish (`AQ_CRAY_COPIES=11`) moved the main-pass p50 by 0.02 to 0.39 ms in a quiet window, so
under 0.05 ms each; the other three workers kept the GPU at 50 to 65 percent busy for most of the night and single
measurements swung by 3 ms, so the per-animal GPU numbers are bounds, not measurements. Repeat on a quiet Mac.

## Cost after r3b (`--app-bench --quality appletv --size 1920x1080`, GPU 63 percent busy with other jobs)

All three on: main-pass GPU p50 5.20 to 5.27 ms without the crew, 5.47 with it (+0.2 to 0.27 ms); update +0.05 to
0.4 ms (the animals' share +0.14 to 0.16 ms). Triangles: crayfish 15.2 k, corys 25 k (5 x 5 k), snail and film 7.9 k.
Shipped assets: crayfish 1.2 MB, cory and snail under 0.5 MB each.

## Known limits

- The crayfish is procedural: smooth tubes with a vertex-colour mottle and a fine grain; no setae, no tubercles
  beyond a little noise on the claws, the pleura read as separate tiles up close. No swimmerets.
- Walking turns are pivots of the whole body; no sideways crab-walk; climbing is limited to low stone (the ground
  probe and a 1.7 cm body clearance from the SDF); it can wedge between stones (it backs off and tries elsewhere).
- Threat displays are rare because the fish keep to midwater. Since the round 3 integration the crayfish is in
  `FishSociety.bottom` (the tetras give it room) and its display also faces the gouramis.
- The haul with a 47 cm flat sleeve reads weakly at couch distance (a flat board is a sliver from this camera); the
  sleeve side (furrow, lift at the held edge, silt) is the sleeve worker's.
- The snail's track in the film is very faint at couch distance; the snail's position is the readable bar. Songs
  shorter than about a minute outrun its top speed (it lags, then catches up).
- `animalObstacles` puts the crayfish's box into `movingObstacles`; since the integration it is flagged
  (`AquariumMovingObstacle.animal`) and everything that means "the album" reads `AquariumScene.sleeveObstacles`.
- Integration (round 3): the haul never drags the old board toward the album on show, so with one album in view it is
  rare; the crayfish forages away from the front of the cover; corydoras walk round the reef's keep-out discs and no
  shrimp perches on an anemone, urchin or feather duster (`AquariumReef.keepOut`); the snail crawls 2.4 cm above the
  sand line. See the main README, "Round 3 integration".
