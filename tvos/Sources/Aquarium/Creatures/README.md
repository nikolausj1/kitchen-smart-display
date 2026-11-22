---
title: "Aquarium bottom crew: the crayfish, the progress snail, the corydoras"
created: 2026-11-11
modified: 2026-11-21
version: 1.9
author: Claude Fable 5.2
tags: [aquarium, scenekit, apple-tv, crayfish, snail, corydoras, octopus, jellyfish, cuttlefish, nudibranch, animation, skinning]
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

## Soft bodies (round 4, `softbody`)

Four animals built by string key. All procedural (no generated meshes, no textures, no shipped assets).

| Key | Component | File | What it is |
|---|---|---|---|
| `octopus` | `AquariumOctopus` | `AquariumOctopus.swift` | Small red-orange octopus, mantle 7 cm, arms 15.5 to 18 cm, lives in a den |
| `moon_jelly` (also `jelly`) | `AquariumJellies(kind: .moon)` | `AquariumJellies.swift` | Moon jellies, bell 8 to 14 cm, 8 to 14 in a tank |
| `sea_nettle` | `AquariumJellies(kind: .nettle)` | `AquariumJellies.swift` | Pacific sea nettle, amber bell, 30 cm tentacles, long spiral oral arms |
| `cuttlefish` | `AquariumCuttlefish` | `AquariumCuttlefish.swift` | Cuttlefish, mantle about 14 cm, hovers, skin displays, hunts a shrimp |
| `nudibranch` | `AquariumNudibranchs` | `AquariumNudibranchs.swift` | Sea slugs, 4 to 5 cm, three colour forms, crawl over rock |

### Registering as community members

`AquariumSoftBodies.builders[key]` is `(AquariumScene, count, seed) -> AquariumAnimals?`. It builds the animal,
adds it with `scene.addAnimals` and returns it. `AquariumSoftBodies.build(key, count:in:seed:)` wraps it.
`AquariumStage.assemble` already calls it for every member of a preset's community whose key it knows (`jelly` maps to
`moon_jelly`). To register a soft body in the fish worker's roster, map the key to the builder:

```swift
for (key, build) in AquariumSoftBodies.builders {
    AquariumCast.speciesBuilders[key] = { scene, count, seed in build(scene, count, seed) }   // shape as the roster needs
}
```

The keys are in `AquariumCommunityAdapter.known` and `nonFish` (a tank of soft bodies only does not install the fish
cast). Look development: `AQ_SOFT=octopus,moon_jelly:12` (environment) or the render tool's `--soft`.

### The octopus

- **Model.** One skinned mesh, one draw call (plus two eye nodes): 4 body bones and 12 per arm (100). Arms are smooth
  tubes, 23 rings each (one per chain point and one between, blended), flattened below, tapering from 0.85 cm; the
  chain's segments shorten toward the tip so a curled tip has points. A web joins the arm bases. Eyes sit on raised
  bumps; each eye node is re-oriented every frame so the horizontal slit pupil stays level.
- **Skin** (surface shader): two staggered rows of pale suckers under every arm, sized with the arm, with a domed
  normal; settled deep red, alarmed pale, mottled when out, dark waves passing, papillae bumps. The controller eases
  these per mode (`aq_oskin`, `aq_owave`).
- **Arms.** Each arm is a 12-point chain, fixed 60 Hz steps: drag, weight (lying arms settle on what is under them),
  pull toward a target pose with a travelling wave, then exact segment lengths from the root (a planted tip is solved
  from both ends), then out of the sand, stone (SDF), glass and album, and off the other arms. Tasks: lie, trail,
  reach and plant, pull, explore, coil, touch, bundle (jet), umbrella (parachute), tuck (den).
- **Brain** (`AQ_OCTO_LOG=1`): den (45 to 110 s, one arm tip out of the mouth, eyes at the opening) -> peek -> 1 to 3
  stops (the album, an animal, a rock top, open sand; goals at least 16 cm away) -> home. A startle or the net within
  32 cm: jet mantle first with the arms bundled, then the parachute and a pale flee home. In the den a startle only
  pulls it deeper.
- **Den.** `AquariumOctopus.denProvider` if set (the reef's den), else the layout's cave (unless the crayfish lives
  there), else the most enclosed crevice in the hardscape that can still be seen, else a back corner.
- **Society.** A soft box in `animalObstacles` (none while in the den), a plant pusher.
- Flags: `AQ_OCTO_START=den|peek|crawl|sit`, `AQ_OCTO_GOAL=album|animal|rock|sand`, `AQ_OCTO_NOWEB=1`.

### The jellies

- One geometry per kind, shared by every jelly (geometry copies share the buffers; each has its own material copy for
  its pulse). Two draw calls per jelly: the shell, gonads and oral arms as triangles; the fine tentacles as lines.
- The pulse is in the vertex shader: each vertex knows where it hangs on the bell (s), the bell contracts by scaling
  each ring about the axis, fast in and slow out, a wave from apex to rim, the margin flaring as it relaxes. Tentacles
  and oral arms follow the rim with a lag along their length and trail behind the motion.
- Additive thin-shell shading (order independent, no popping): clear face on, bright edge on, the radial canals, the
  ring canal and the four horseshoe gonads through it. `tint` and `glow` are for the mood.
- They are kept out of the key light's category (`excludeFromLights`): SceneKit otherwise darkens additive constant
  materials with its shadow term (dark ghosts of the oral arms).
- Motion (fixed 60 Hz): thrust in each contraction, drag, slight negative buoyancy, a slow kreisel current, the axis
  wandering (gentle tumbling), soft bumps off glass, floor, the album and each other; they steer away from the net.

### The cuttlefish and the nudibranchs

- Cuttlefish: one rigid mesh, its soft parts in the vertex shader (the fin wave, the arms' sway and raise, the
  tentacle strike), two eye nodes with the W pupil kept level. Skin weights (pale, mottle, zebra, passing cloud) switch
  in about a quarter of a second. Modes: hover, cruise, inspect (the album; first arms raised), hunt (a shrimp, the
  cloud display, a strike that startles the shrimp), retreat (startles, the net). `AQ_CUTTLE_LOG=1`.
- Nudibranchs: one mesh and draw call each, crawling at 0.3 to 0.55 cm/s on the hardscape's surface (SDF), the
  rhinophores and gill plume moving in the vertex shader.

### Mischief (octopus)

- **Props.** Two shells (a conch, a clam half) and four pebbles lie within about 25 cm of the den. On an outing it may
  fetch one (a front arm reaches and curls round it), carry it tucked under the web and set it down at a midden by its
  doorway. If a crayfish or a shrimp is within 25 cm of a prop, it takes that one (theft). A startle drops the prop.
- **The album.** When the standing album is the goal, half the time it climbs the face (9 s) and clings to a top corner,
  three arms draped over the top edge, the rest spread over the cover, 18 to 32 s, mottled. The net or a startle sends
  it jetting off. `AquariumOctopus.coverColour` (a closure returning the cover's mean linear colour) turns on the
  camouflage toward the cover; nil today (the sleeve does not publish its colour).

### Level of detail

`AquariumSoftBodies.detail` (or `AQ_SOFT_LOD=0`): 0 builds the cheaper meshes (bells 13 x 32 instead of 20 x 48, 80
fringe tentacles instead of 160, 7 sides round the octopus's arms instead of 10). The default is full detail.

### Cost (M1 Pro, `--app-bench --quality appletv --size 1920x1080 --layout C`, three other workers loading the GPU)

| | Triangles | Draw calls (main) | Update |
|---|---|---|---|
| Octopus | about 7.5 k + props 3 k | 1 skinned + 2 eyes + 6 props | +0.3 to 0.45 ms (after caching the ground probes; was +0.6) |
| Moon jellies x12 | about 6 k each | 2 each (shell, lines) | +0.1 to 0.2 ms |
| Sea nettles x3 | about 5 k each | 2 each | under 0.1 ms |
| Cuttlefish | 3.5 k | 1 + 2 eyes | within noise |
| Nudibranchs x3 | about 2 k each | 1 each | within noise |

GPU: two identical baseline runs read 13.0 and 9.2 ms p50, so per-animal GPU cost could not be resolved. Repeat on a
quiet Mac.

### Status and known limits

- Octopus: the skin is procedural (no papillae geometry, bumps are normal-mapped); the web reads as a flat skirt in
  some poses; crawling is a glide with arm cycles rather than true arm-driven locomotion; the climb is a scripted path
  up the face.
- Jellies: the oral arms are vanes (no true volume); tentacles are 1 px lines (sub-pixel at couch size, as in life).
- Cuttlefish: not convincing yet (a long banded body with a doll's eye, the fin reads poorly). It is in no preset; the
  key works for look development.
- Nudibranchs: simple but read well in close-up; the gill plume is coarse.

### Render tool

`--soft octopus,moon_jelly:12,sea_nettle:3,cuttlefish,nudibranch:3`, `--zoom octopus,s | jellyN,s | nettleN,s |
nudiN,s | cuttlefish,s`. The jellyfish tank: `--preset-clip Jellyfish --seconds 15`.
## Round 4: the critters (seahorses, garden eels, the mantis shrimp)

The owner picked these from a list of ideas, each for one behaviour. They live in the marine tank (Coral Reef preset,
`seahorse` 3, `gardeneel` 8, `mantis` 1). The axolotl (`axolotl`, freshwater) is built but not in any preset yet.

Registration: `AquariumCritters.register()` (called at the top of `AquariumStage.assemble`) puts one builder per key
into `AquariumCast.speciesBuilders`. The stage then calls `AquariumCritters.install(in:scale:community:society:skip:)`
with the preset's roster (`config.tankCommunity`) and skips any key the cast already built from a community line.
To build one directly: `AquariumCritters.build("seahorse", count: 3, in: aq, scale: 1.8, society: cast.society)`.
`AQ_CRITTERS=seahorse:3,gardeneel:8` (or the render tool's `--critters`) adds species to any install.

| File | What it does |
|---|---|
| `CritterKit/CritterWorld.swift` | Shared queries: ground, `resolve` (push a sphere out of bed, stone, glass, album, net, other animals' boxes), `threat`, `publish` (soft obstacle for the fish), claims (critters keep off each other's ground), `CritterEye` |
| `CritterKit/AquariumCritters.swift` | The installer by key, `register()`, the seagrass spot search |
| `Seahorse/AquariumSeahorse.swift` | Generated body (trunk, head, 14 tail bones), procedural dorsal fin flutter, pectorals, swivelling eyes |
| `Seahorse/AquariumSeagrass.swift` | Turtle-grass clumps (skinned ribbons) the seahorses hold |
| `GardenEel/AquariumGardenEels.swift` | The colony: procedural spotted eels on 14-bone chains, burrow mouths |
| `Mantis/AquariumMantisShrimp.swift` | Generated body (carapace, 4 abdomen bands, fan), procedural eyes on stalks, legs, clubs, antennal scales; burrow, shell, flash, bubble |
| `Axolotl/AquariumAxolotl.swift` | Work in progress (not in a preset): generated body on a 10-bone spine, procedural gills and legs |

Behaviour in brief:

- **Seahorse.** The tail path is a curve from the tail root into a helix round the holdfast (a blade point that moves
  with the blade); the body hangs on a spring above it and sways with the flow. It lets go after 25 to 75 s (the
  helix unwinds as it leaves), drifts upright on its fin to another blade, and wraps again on arrival. Neighbours
  greet (face, brighten, quiver); 45 percent of greetings link tails round a shared drifting point for 14 to 22 s.
  Fear (net, album, a big fish, a startle) pulls it in to its holdfast, turns it away and darkens it; knocked more than
  1.25 tail lengths from its blade, it lets go and hurries to the nearest. `AQ_SEAHORSE_LOG`.
- **Garden eels.** Up to 17 cm out, a question-mark curl into the current, a wave up the body. A threat near one
  (fish within about 9 cm of its head, the album, the net, a fast animal, a startle) sends it down; neighbours follow by
  distance (32 cm/s wave). Back after 3.5 to 7 s, a peek with the head only, then a slow rise; a neighbour waits while
  one peeks. One with the album or anything solid over its burrow stays down. `AQ_EEL_LOG`.
- **Mantis.** In the burrow only the eye stalks show. Out: forage, tidy the doorway (claw sweeps, silt puffs), strike
  at its shell or the glass (cock, strike, flash, a bubble, a small disturbance), flee home from big threats. `AQ_MANTIS_LOG`.

Placement: when the reef publishes `scene.openSandPatch` (the reef worker's front-left patch, 12 cm), the eel colony
fills it (6 eels there) and one seagrass clump goes beside it; it is read by reflection (`critterOpenSandPatch`), so the
critters build without it and fall back to their own open-sand search. `AquariumCritters.sandClaims` lists what they
took, for the sleeve planner.

Render tool: `--tank "Coral Reef"` builds the whole preset stage; `--critters key:n,...`; `--zoom seahorseN,s |
eelN,s | mantis0,s | axolotl0,s`.

### Cost (round 4 critters, `--app-bench --preset "Coral Reef" --quality appletv --size 1920x1080 --at 20 --frames 240`)

M1 Pro, 5 heavy jobs from other workers running at the same time, so the GPU numbers are noise (the run with the
critters came out faster). `AQ_CRITTERS_OFF=1` builds none of them.

| | Without | With | Difference |
|---|---|---|---|
| Update, mean (ms) | 3.33 | 4.19 | +0.86 (the animals' share 0.17 to 0.41) |
| Encode, mean (ms) | 3.71 | 4.84 | +1.1 (about 220 bone transforms committed each frame) |
| GPU p50 (ms) | 8.35 | 7.39 | noise |
| Worst update after 1 s (ms) | 24.7 | 64.4 | one hitch at t 2.2, during the warm-up window |

| Animal | Triangles (TV) | Draw calls (main) | Bones |
|---|---|---|---|
| Seahorse (each, x3) | about 9 k (generated 8.2 k, lofted tail, fins) + 2 eye spheres | 2 + 2 eyes | 25 |
| Seagrass (all clumps) | about 1.5 k | 1 | 7 per blade, 12 to 18 blades |
| Garden eel (each, x8) | about 0.5 k | 1 | 14 |
| Mantis | 5.7 k generated + about 3 k limbs, eyes, shell, rubble | about 16 (rubble stones are separate nodes) | 22 |

The TV level of detail: fewer rings and sides on the eels and the seahorse tail, coarser eye spheres, no seahorse or eel
shadows. Cheaper still if needed: merge the mantis rubble into one geometry, and fold the eels into two skinned meshes.

## Critters 2 (2026-11-21, outside-review pass)

An outside reviewer scored the crayfish 3/10 ("a blue disc with eight thin, evenly splayed legs ... a spider") and the
corydoras 5/10 ("pale grey smudges ... slide through the crayfish's legs").

- **Crayfish, the spider look.** Causes: the walking legs were 1.15x long with the feet in a wide even ring (4.9 to 5.8
  cm past the hip) and the knees arched straight up; it spent the clip head-on in the cave mouth (every faint
  disturbance reset its 18 s calm clock, so it never left); and the rigid claws' "lift out of the sand" loop turned the
  wrong way (`-pitch` lowers), so a claw touching the gravel spun round under the body to lie back along the tail. Fixes:
  legs 0.9x, feet in a fore-and-aft row close beside the body, knees out to the side; claw pitch sign fixed and clamped;
  only a felt disturbance resets the calm clock, a distant one is a 1.5 s claws-up freeze instead of a run home, a close
  one hides it 10 to 18 s (was 32 to 50) and it leaves after 8 s of calm (a knock keeps the fright clock); it starts and
  emerges side-on, stops turn it side-on or three-quarter to the glass (`sideOnYawRate`), and it settles in the den
  turned 0.45 to 0.65 rad off square.
- **Crayfish and corydoras.** The carapace box it publishes is as wide as the legs reach (4.6 cm a side); corydoras
  veer from the crayfish's boxes (`animalD`) and never hop into them; its antennae slide over the corydoras and it steps
  round them (`AquariumCrayfish.corys`, set by the installer).
- **Corydoras skin.** The baked albedo: plates sharpened, the pale body warmed, the black marks deepened (the old one is
  in git history).
