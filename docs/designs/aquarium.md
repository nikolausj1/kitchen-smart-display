---
title: "Aquarium - A Living Tank Now Playing"
created: 2026-11-11
modified: 2026-11-13
version: 2.0
author: Claude Fable 5.2 (claude-fable-5-2)
tags: [design, apple-tv, music, now-playing, aquarium, scenekit]
---

# Aquarium - A Living Tank Now Playing

## Purpose

A Now Playing style that turns the living room TV into an aquarium. The front glass
of the TV is the front glass of the tank; depth, light and motion make the fish look
like they are in the TV. When a new song starts, the album's 12 inch sleeve drops into
the water, flutters down, hits the bottom and kicks up silt. The fish notice, scatter
and hide, then regain their confidence and come back out. The sleeve is the cover of
the song that is playing.

The bar Justin set (2026-11-11): people should be impressed that it looks and behaves
like real fish and real water. Visuals, motion, lighting, physics, everything.

Status: **DESIGN, decided 2026-11-11. Look development starting. Nothing built.**
Apple TV only for now. Branch `feature/aquarium` (worktree
`.claude/worktrees/aquarium`).

## References and permission

- **KSK BAITS Bass Aquarium** (https://ksk-baits-bass-aquarium.pages.dev/), a single
  HTML file on Three.js r160: procedural fish (rings swept along a spine, widths from
  side and top outlines of the real species, a travelling wave for the swim, skins
  painted on a canvas, translucent rayed fins, a hinged jaw), behaviours rather than
  animations, live day / night and weather. **This is the fidelity target.** The author
  gave permission to adapt it: "Yes you can have permission... have fun" (relayed by
  Justin, 2026-11-11). Credit him in the source and in this doc. A reference copy of
  the page is kept gitignored at `art-src/aquarium/reference/ksk-bass-aquarium.html`.
- **Reef Tank for Roku** (https://github.com/paulrobello/roku-fishtank, MIT): 2D
  rigged sprites, so no art or code transfers, but the design does: a behaviour state
  machine per species (cruise, dart, graze, hide, school, weave behind rockwork), a
  boids school, seeded randomness, everything tunable from config, day / night from
  real solar times.
- The camera does not pan. Fixed view, straight through the glass.

## Decisions (2026-11-11)

| # | Decision |
|---|----------|
| 1 | **Apple TV only**, native. tvOS has no web view, so the Three.js reference cannot run there; it is rebuilt in **SceneKit** (works on the app's tvOS 17 target; procedural geometry, shader modifiers, particles, physics). |
| 2 | **Planted tropical tank to start**, and not a fish store: fun things people like to see. Other tanks (reef, bass) may follow as variants. |
| 3 | **Life-size.** The TV is a 65 inch Samsung Frame: 143.9 x 80.9 cm of glass. The tank is 144 wide, 81 tall, about 55 deep (about 640 litres). One scene unit is one centimetre. A 12 inch sleeve is 31.4 cm, 22% of the screen width. |
| 4 | **The sleeve is the song's cover**, dropped in at song start. Sleeves leave by physical means only, never a fade. Variety in how they land and how old ones go (see "The sleeve"). |
| 5 | **Song title and artist: a hype sticker on the sleeve** (the record-store sticker on the shrink wrap). |
| 6 | **Progress: a snail** crossing the front glass over the length of the song. |
| 7 | **Play state: the air pump.** Bubbles run while playing and stop on pause. |
| 8 | **No sound** (audio is on Sonos). |
| 9 | **Repo stays public.** |
| 10 | Reached from the Framed backdrop cycle like Mixtape: `FramedBackdrop.aquarium = 10` (9 is taken by Music Videos on `feature/music-videos`). |

## The tank

- Glass box 144 x 81 x 55 cm, rimless, 12 mm glass. Camera on the centre line, far
  enough back (long lens) that perspective is gentle; the front glass fills the frame
  exactly. Nothing moves the camera.
- **Hardscape**: a large branching driftwood piece off centre, a rock group on the
  other side with a cave (the crayfish's den), a clear sand foreground where sleeves
  land. Fine sand with slopes, a little detritus.
- **Plants**: tall stems at the back (vallisneria, rotala), swords and crypts mid
  ground, a carpet patch, moss on the wood, a few floating plants casting moving
  shade. All sway from one shared flow field.
- **Equipment**, because real tanks have it: a heater, a filter intake and a lily-pipe
  outflow rippling the surface at one end, an airstone with its bubble column, a
  stick-on thermometer.
- **Imperfection**: a mineral line at the waterline, a little algae film in the
  corners, detritus on the sand. A perfectly clean tank reads as CG.

### Aquascape as built (Phase 0 `aq/scape`, round 2 `aq2/scape`)

- **Five seeded compositions** from the same generators (`AquariumOptions.layout`), four of them in the random
  pool (`AquariumLayoutChoice.random(seed:)`, per launch or per day), each with open sand front and centre at
  least 60 cm wide and three lean spots:
  **A** spiderwood left, dragon-stone group with the cave right;
  **C** iwagumi: three big seiryu stones in a hairgrass carpet, a sand path running up between them;
  **D** a spiderwood arch over a stone, a stone at each foot, stems framed by the arch;
  **E** the bed banked up to a slab ledge with the cave at the back left, a stone spire, a leaning log.
  **B** (central island of rock and wood) stays selectable, outside the pool (two lean spots).
- **Landing spots for big sleeves.** Spots are resolved for a 47 cm (1.5x) sleeve: lean 70 to 77 degrees, touching
  the support within 26 cm of the bottom edge so a 31.4 or 41 cm sleeve finds the same contact; side spots stand
  forward and the centre one about 12 cm deeper, so three sleeves stand at once without cutting through each other
  (the build checks every pair). No twig or anubias grows in a spot's column, no plant reaches into the footprint
  or the column in front of the cover; the carpet runs under it, trimmed. Side spots lean on low stones under the
  wood rather than on the wood itself (a 47 cm sleeve otherwise met an overhanging trunk with its top corner).
- Two backdrops (`AquariumOptions.background`): **black** film (the default) and **frosted** light blue lit from behind.
- Hardscape: swept, fluted, knotted spiderwood tubes with a generated wood-grain texture; displaced
  icosphere stones (broken faces, pits or strata), triplanar stone textures; a real den under a
  capstone (about 13 x 10 cm mouth). A baked signed distance field (`distance(to:)`) and named
  landing spots resolved against the geometry for the sleeve worker.
- Plants: vallisneria, rotala, ludwigia, Amazon sword, cryptocoryne, anubias on the wood, hairgrass,
  moss, floating frogbit; each species one merged mesh; all sway in the vertex shader from the one
  flow field (`AquariumFilterFlow`: lily-pipe jet, circulation, intake, gusts, turbulence).
- **Plants, less computer-made (round 2).** Vallisneria ribbons are folded along a keel with curled edges and lit
  through the crease; every leaf varies: clump colour, tone wandering along the blade, a pale base, young short
  light leaves, older leaves yellowing toward a brown tip, some with algae film and pinholes, a few torn. Stem
  leaves get a midrib crease and their own tone, the odd yellow leaf low down; swords have light new growth and
  yellowing outer leaves; the carpet varies by tuft. Procedural veins, a lighter midrib and a wet specular that
  varies over the leaf; stronger, warmer backlit translucency, more at grazing angles. Sway frequency follows each
  blade's length (long ribbons swing slowly) and gusts travel with the current instead of every plant moving at once.
- **Plants react (round 2).** `AquariumPlantBed` adopts `AquariumPlantInteraction`: `stemObstacles` for every stem
  clump, ribbon clump, rosette and reef animal (with softness), and `setPushers`: up to 8 bodies at once (the
  biggest and fastest among the plants) held in damped-spring slots; leaves and stems bend away and are dragged
  along, then swing back past rest once and settle; a fast pass flicks them. Tested with synthetic pushers
  (`--pusher`); the fish and sleeve sides plug in at integration.
- **Living decor (round 3, generated creatures).** Reference photographs of real animals (OpenAI Images, product
  views on flat grey: a rose and a green-and-pink bubble-tip anemone, a magnificent anemone with a red column, a
  chocolate chip starfish) turned into meshes with Meshy, decimated and re-baked in Blender
  (`scripts/aquarium/gen_reef_assets.py`, `decimate_reef_mesh.py`, `pack_reef_assets.py`; sources in
  `art-src/aquarium/reef/`, shipped in `tvos/Resources/Aquarium/reef/`, 3.6 MB). What was compared and what ships:
  - **The generated anemone meshes lose close up.** Meshy separated the tentacles surprisingly well, but at the
    15k-triangle budget each tentacle is a faceted prism: at a 4x crop they read as crystal shards, with black
    slivers where the decimation folded faces (`compare-1-mesh-only-*`). From the couch they read as pink pompoms.
  - **Shipped: hybrids.** The procedural tentacles were remade properly (round 8-sided tubes with smooth normals,
    an S-curved droop that turns back up at the tip, a bulb below a rounded cap on bubble tips, blunt fingers on
    the magnificent, 135 to 150 per animal, colours read off the generated photographs) and grow from a procedural
    oral disc; the bubble tips keep the generated column with its baked skin under them (the procedural parts sample
    a white strip of the baked texture, so it is still one geometry, one material, one draw call). Honestly, the
    generated column makes no visible difference where the anemones sit (`compare-2-procedural-column-A-3x.jpg` is
    identical): it is down in the stone, as a real one's is. The magnificent anemone's generated column showed as a
    red plastic wedge wherever its seat let the flare out, so its column is procedural (a thin red rim shows).
  - **Showpiece size and seats.** 17 to 22 cm across (magnificent 22 to 25), two to four per layout
    (`Quality.reefDensity`): seats on rock facing up and toward the room, a line of sight from the camera to the
    crown (marched through the hardscape field), clear of every resting cover, settled into the stone until rock or
    sand closes round the column, the disc tilted half way to the stone's face, the tentacles reaching for the
    light, upright when low by the sand.
  - **Motion.** The tentacles sway in the local flow with a lag that grows from root to tip, the crown breathes
    (a slow swell and lift), and a disturbance or a pusher closes the animal within half a second: tentacles shorten
    to stubs and fold over the mouth, the roots gather in, the column squats, a knob at about half its open size;
    it reopens over about 8 to 12 seconds.
  - **Starfish (back, generated).** The Meshy chocolate chip star (5k triangles, baked bumpy skin with dark knobs),
    12 cm, on a stone face turned toward the room (on a stone's top it is seen edge on), draped onto the stone at
    build, creeping a centimetre or so over minutes and turning a little, arm tips lifting in turn. In about half the
    layouts (D and E of the pool when the reef has room).
  - **Feather dusters and urchin** keep their behaviour; the worm tubes are darker and papery (grey-brown, uneven
    growth rings, a paler lip, rougher). No generated mesh would have helped them cheaply.
  - Cost: reef 43 to 55 k triangles per layout on the Mac (before: 80 to 140 k), 28 to 30 k at TV density; one draw
    call per animal as before.
- Equipment: glass lily pipe and intake, heater, airstone and bubble column (`airPumpOn`, dies away
  naturally), stick-on thermometer; mineral line and algae film.
- Generated surface textures (OpenAI Images, surface only): wood, dragon stone, seiryu, moss, sword,
  anubias and crypt leaf scans. Sources in `art-src/aquarium/textures/`, shipped in
  `tvos/Resources/Aquarium/textures/`, script `scripts/aquarium/gen_textures.py`.
- Seiryu faces are broken up (rough, stepped breaks instead of planes, deeper strata, chips, algae in the creases) and
  layout C has companion stones behind the three big ones.
- Still reads as CG after round 3: anemone tentacles at a 4x crop (clean, even tubes with no slime, mucus sheen or
  fine texture; a few tentacle tips pass through the stone where the crown leans into it), the urchin, ribbons up close (kinks where they twist), the surface mirror showing the ribbons as straight bars, the carpet's patch edges. Sleeves of
  31.4 cm end a few degrees flatter than the spot (about one in four under 60 degrees); 41 cm is the best fit.
- Review renders: `_review/aquarium/phase0/scape/`, round 2 `_review/aquarium/round2/scape/`, the reef
  `_review/aquarium/round2/reef/`. Details in
  `tvos/Sources/Aquarium/README.md`.

## What sells the glass

A flat screen cannot give head-tracked parallax, so the illusion rests on other cues:

1. Life-size scale and a fixed, believable viewpoint.
2. **Reflections in the side glass and the underside of the surface** (total internal
   reflection): fish near a side wall have a mirror twin. The single strongest
   "that is a real tank" cue.
3. Caustics on the sand, the hardscape and the fish, moving with the surface.
4. Light shafts from the surface, strongest near the outflow.
5. Water tint and loss of contrast with distance; the back glass is soft.
6. Suspended particles drifting on the flow; micro-bubbles near the outflow.
7. Soft contact shadows under everything that sits on the sand.
8. A waterline at the top with a meniscus against the glass.
9. The snail's foot on the inside of the front glass.

## The cast

Fun over biotope accuracy. Sizes are life-size on the 65 inch glass.

| Animal | Size | Role and behaviour |
|--------|------|--------------------|
| Puffer (a Mbu-style freshwater puffer) | 20 cm | The personality. Hovers on its fins, eyes that track, cruises the front glass, investigates everything, is the first to inspect a new sleeve. **Puffs up every now and then** (Justin, 2026-11-11): inflates to a near sphere over about a second, spines of skin texture stretching and the pattern spreading, fins paddling hard, bobs and drifts for several seconds, then deflates slowly. Sometimes as a startle at a sleeve landing close by, sometimes unprompted every several minutes, never on a fixed timer. |
| Electric blue crayfish ("blue lobster") | 12 cm | Walks the bottom, lives in the rock cave, raises its claws at a sleeve that lands near it, tail-flips backward to escape, climbs onto fallen sleeves. |
| Angelfish, pair | 15 cm tall | Slow, upright, sculling hovers among the stems; hide in the tall plants when startled. |
| Discus, two or three | 15 cm | Showpiece colour mid-water; shy, slow to return. |
| Cardinal tetra school, about 25 | 3 to 4 cm | Boids school; burst-and-coast; tightens and flashes away from a disturbance, the most visible reaction in the tank. |
| Pearl gourami, two | 10 cm | Upper water, feelers forward, visits the surface. |
| Corydoras, group of five | 5 cm | Work the sand in bursts, dash to the surface for air now and then. |
| Bristlenose pleco | 10 cm | On the driftwood or the glass; barely moves; bolts under the wood when startled. |
| Cherry shrimp, a handful | 2 cm | Tiny life on the moss and sand. |
| Nerite snail | 2.5 cm | **The progress bar**: crosses the front glass over the song. |

Later candidates: an axolotl, a kuhli loach pile, hatchetfish at the surface.

## Fish: how they are made

Phase 0 is a bake-off on one species, judged by eye against real footage:

- **A. Procedural, as KSK does**: body rings along a spine from side and top outlines,
  skin painted by code, translucent rayed fins.
- **B. Procedural body with a generated photoreal skin** (image model side and top
  views, projected), fins still procedural.
- **C. Generated mesh** (Meshy) with a baked texture, swum by the same deformation.

Whatever wins, the motion is ours and shared:

- A travelling body wave in a vertex shader modifier, amplitude growing toward the
  tail, **frequency and amplitude driven by speed and acceleration**, never a fixed
  loop.
- Turns bend the spine toward the turn; the body never rotates rigidly.
- Per-family gaits: tetras burst-and-coast; angelfish, gourami and the puffer hover
  on pectoral and dorsal sculling with a still body; corydoras hop; the pleco clings.
- A fast-start escape (the C-start): a sharp bend, a burst, a glide.
- Small life: gill and mouth breathing, eye saccades, fin flicks, pecking at plants
  and sand, brief chases, a yawn, an occasional surface visit.

## Behaviour

One brain per animal, a state machine with species parameters in config, a seeded
random source, and steering forces (seek, wander, avoid, separation, alignment,
cohesion, cover-seeking, glass avoidance, depth preference).

States: cruise, hover, graze or forage, school, rest, approach, inspect, startle, flee,
hide, peek, emerge.

**The disturbance signal.** The world carries a list of disturbances: position,
strength, time. Each species has a sensitivity, a flee distance, a preferred cover and
a **boldness** that sets how long it hides and how it returns:

1. Entry splash: everything within reach startles (C-start), the school compresses and
   turns as one, bottom fish dash for cover.
2. While the sleeve falls: fish keep clear of its path; the puffer watches it.
3. Landing: a second, smaller startle near the impact; the crayfish raises its claws
   or tail-flips.
4. Recovery, staggered over 10 to 60 seconds: the puffer comes first and inspects, the
   tetras drift back, the angelfish and gouramis follow, the discus and the pleco last.
   Peek, retreat, peek, emerge.

Quiet stretches matter as much: with no disturbance the tank should be calm and
individually busy, never a screensaver loop.

## The sleeve

- A 31.4 cm square LP sleeve, 3 mm thick, in shrink wrap (a soft specular layer), the
  cover art on the front, a plain back with a spine. **Hype sticker** on the front:
  song title large, artist under it, in the style of a record-store sticker (round or
  rectangular, varied by hash).
- **Entry**: breaks the surface near the top of frame with a splash seen from below,
  a plume of entrained air bubbles, ripples in the caustics.
- **Descent**: a flat plate in water flutters and glides side to side; modelled with
  the plate's lift and drag (falling-plate dynamics), not a scripted path. About
  3 to 5 seconds to the bottom.
- **Landing**: displaces sand, raises a silt cloud that billows, drifts on the flow
  and takes about 30 seconds to settle; plants bend with the pressure wave.
- **It must end up readable**: the cover faces the glass, leaning against the wood, a
  rock or an earlier sleeve at 60 to 80 degrees. Landing spots are authored; physics
  does the last part so no two drops are the same.

Variety, chosen per song (seeded by the tape-key style hash of the track):

| Arrival | What happens to the earlier sleeve |
|---------|-------------------------------------|
| Lands in front, leaning on the previous one | A stack of up to three, like records in a crate |
| Knocks the previous one flat | The flat sleeve settles into the sand and is covered |
| Slides down the back of the wood and wedges in a fork | The earlier one stays where it was |
| Catches in the tall plants and hangs, then slips down | Earlier one untouched |
| Lands flat, then the outflow current tips it upright against a rock | Earlier one drifts behind the rockwork |

Other exits for old sleeves, all physical: the crayfish drags one toward its cave; the
puffer nudges one over; the current carries a flat one behind the hardscape. Never more
than three visible. No fades.

## Music integration

| Signal | In the tank |
|--------|-------------|
| New song | Sleeve drop, disturbance, recovery |
| Playing | Air pump on, tank lights at full |
| Paused | Air pump stops (bubbles die away), fish slow a little; the snail stops |
| Stopped | Lights fall to a dim blue moonlight; fish settle low; no sleeve drops |
| Progress | The snail crosses the front glass, left to right, over the song |
| Volume | Later: outflow strength and surface agitation |
| Radio / no art | A plain kraft sleeve with the hype sticker carrying the station and title |
| No track change for a long time | The tank just lives |

Same track-change rules as Mixtape: first appearance has a sleeve already resting (no
drop), rapid skips coalesce into one drop of the latest cover, art is prefetched before
the sleeve enters.

## Rendering plan

- SceneKit, physically based materials, HDR camera with restrained bloom, a little
  depth of field for the far back, 4K at 60 fps on the Apple TV 4K (A15).
- Water volume: distance fog tinted green-blue plus a screen-space pass for light
  shafts; caustics as an animated projected texture (light gobo) on everything.
- Surface from below: an animated normal-mapped plane with Fresnel, mirror below the
  critical angle, bright window above it.
- Side and back glass: planar reflection (mirrored scene pass or reflection probe),
  faint.
- Particles for suspended matter, bubbles, silt; the silt cloud also needs a soft
  volumetric look (layered sprites with depth fade).
- Plants: instanced blades and leaves with a vertex sway from the shared flow field.
- **Look development runs on the Mac**: the scene code is platform-neutral Swift, and a
  small macOS command-line tool renders it offscreen with `SCNRenderer` to frames and
  video. No simulator needed, parallel-safe, fast. The same sources compile into the
  tvOS app. A device frame-rate check comes early in Phase 1, since the Mac is faster
  than the TV.

## Code shape

- `tvos/Sources/Aquarium/`: `AquariumScene` (builds the tank, owns the update loop),
  `Tank`, `Water`, `Hardscape`, `Plants`, `FlowField`, `Fish*` (geometry, skin, swim
  deformation), `Brain` and species config, `Disturbance`, `Sleeve` (physics, sticker
  renderer), `Snail`, `AirPump`, `AquariumView` (SwiftUI wrapper), `AquariumModel`
  (Sonos state to scene events, like `MixtapeModel`).
- `tvos/Package.swift` or equivalent: a macOS target `aquarium-render` over the same
  sources, for look development and regression stills.
- `scripts/aquarium/`: asset generation (skins, meshes, textures).
- Assets: `tvos/Resources/Aquarium/` (shipped), sources in gitignored
  `art-src/aquarium/`.

## Phase 0 results (2026-11-11)

Look development ran overnight on the Mac render harness (`aquarium-render`, SceneKit
offscreen, deterministic, seeded). Everything is on `feature/aquarium`. Review page:
`_review/aquarium/phase0/index.html`; showcase clips and stills in
`_review/aquarium/phase0/showcase/`.

**Built**

- The tank: glass, water tint by path length, caustics, light shafts, surface and
  side-glass mirrors, sand, two aquascape layouts (A: wood left, rock cave right, open
  sand centre front; B: central wood island), black or frosted background, filter flow,
  air pump.
- Three fish, each made three ways (A procedural painted, B procedural body with a
  photo skin, C generated mesh). Picks: **cardinal tetra B, angelfish C, puffer D**
  (D is a hybrid: the mesh with the photo skin re-projected onto it). Method A ranked
  last for every species.
- Gaits: burst-and-coast and steady (tetra school, boids), scull (angelfish), hover
  (puffer, with moving eyes and inflation). The puffer puffs on a timer and sometimes
  when a sleeve lands close.
- The sleeve: falling-plate physics at 600 Hz, a release planner that predicts the
  fall, landing spots on the real hardscape, lean, stack and knock arrivals, hype
  sticker, entry rings and bubbles, silt.
- Fish avoid wood, rock and sleeves (`Fish/FishAvoidance.swift`, SDF look-ahead), and
  react to a drop: tetras shelter 12 to 25 s and return in 20 to 35 s, angelfish hide
  longer, the puffer watches the fall and inspects the new sleeve first.
- The tvOS app target compiles with the Aquarium sources. Nothing has run on the Apple
  TV, and the mode is not yet wired into Now Playing.

**Decisions waiting on Justin**

| Choice | Options | Lead's lean |
|---|---|---|
| Layout | A (open sand, more landing spots) or B (central island, prettier, one lean spot) | A for the sleeve |
| Background | Black or frosted | Black reads deeper; frosted reads brighter |
| Cast scale | Life size or 1.5x for the larger fish (`--cast-scale`) | 1.5x: life-size fish are small on a 144 cm tank |
| Fish method | Per species, see picks above | As picked |
| Sleeve arrivals | Lean, stack, knock | Lean and stack; rethink knock |

**Justin's picks (2026-11-11, after the review)**

- Layout: open sand in front. More open-sand layouts, chosen at random, so the tank is
  not always the same.
- Background: black by default; frosted stays as an option.
- Size: fish at least 1.5x life size (revisit on the TV); the sleeves read small, so they
  grow too (default 1.3x, to be judged against 1.5x).
- Fish method: the generated mesh for every species (the puffer keeps its photo skin on
  the mesh).
- Sleeve arrivals: lean and stack, with more variety welcome.
- "Do all the things that make it look less fake": round 2 works through the list below.

**What still looks fake (honest list)**

- Silt reads as soft cotton blobs in the first seconds and lingers as a grey patch.
- Fish pass through plant stems; sleeves overlap leaves instead of pushing them.
- The knock is choreographed, and the flattened sleeve is nearly invisible edge-on.
- Clean lean spots are few: about one drop in four ends flatter than 60 degrees.
- Plants read as computer-made up close (flat blades, uniform green).
- Photo skins mirror one photo on both flanks; the puffed puffer is a smooth ball.
- Angelfish fins vanish against dark water; no motion blur; no reactions between species.

**Cost (M1 Pro, 4K, 4x MSAA)**: about 81 ms a frame for the full scene, up to 99 ms at
the silt peak; scene update 16 to 25 ms of CPU. The A15 in the Apple TV will need cuts,
in this order: ambient occlusion (15 ms), shafts (7), mirrors (4 to 6), plant density,
then rendering below 4K. Frame rate on the device is the biggest open risk.

**Spend**: OpenAI about $8 (fish photos and textures), Meshy 90 credits.

## Round 2 results (2026-11-11)

Round 2 answered Justin's picks and "do all the things that make it look less fake".
Five packages ran in parallel worktrees (sleeve, aquascape, fish, reef, Apple TV wiring)
and were merged by an integration pass. Review page: `_review/aquarium/round2/index.html`.

**Built**

- **Layouts**: three new open-sand layouts beside A: C (three seiryu stones in a carpet),
  D (wood arch), E (slope and ledge with the cave). A seeded pick over the pool; the app
  passes the day as the seed. Black is the default background.
- **Plants**: folded ribbons, age and colour variation, backlit translucency, sway by
  length. They bend away from fish and sleeves (`AquariumPlantInteraction`).
- **Reef** (Justin: "some cool sea anemones and things like that"): bubble-tip and
  magnificent anemones, 17 to 25 cm, seated in the rock, that close to a knob when a
  sleeve lands near and reopen in about ten seconds; feather duster worms that snap
  shut; an urchin; a generated-mesh starfish in about a third of layouts. Generated
  meshes failed for anemones (tentacles turn into facets), so those are procedural.
- **Fish**: generated mesh for every species at 1.5x, with speeds and timings scaled so
  big fish move like big fish. Stem weaving, reactions between species, idle life
  (pecking, yawning, holding station), staggered return after a drop, a staged puff.
- **Sleeve**: 1.3x (41 cm) by default, one size driving the landing spots. Particle
  silt in sand colour that is gone in about ten seconds. A scored landing planner.
  New arrivals: glide, tumble, dive. The oldest sleeve now sinks under the sand
  continuously instead of popping.
- **In the app**: `FramedBackdrop.aquarium = 10`, `AquariumView`, `AquariumModel`
  (Sonos to scene: drop on a new track with the real art, air pump as play state,
  resting sleeve when entering mid-song), one scene assembly (`AquariumStage.assemble`)
  shared by the app, the bench and the render tool, a demo mode and a frame-time HUD.
  Runs in the simulator. Not deployed to the TV.

**Landing reliability** (41 cm sleeve, readable resting poses out of 10 seeds)

| Style | A | C | D | E |
|---|---|---|---|---|
| Lean | 10 | 10 | 10 | 10 |
| Stack | 8 | 6 | 7 | 8 |
| Glide | 7 | 10 | 10 | 10 |
| Tumble | 9 | 10 | 8 | 10 |
| Dive | 3 | 4 | 10 | 7 |

A style under 9 of 10 on a layout is left out of that layout's random mix. Stack is
still used when no lean spot is free. Knock is out of the mix: unsolved.

**Apple TV budget** (measured on the M1 Pro; the A15 is assumed three to four times
slower on the GPU, so the targets here are 9 ms GPU and 8 ms update for 30 fps there)

| Apple TV preset | GPU main pass | Update mean | Worst update |
|---|---|---|---|
| 1080p, idle | 5.3 ms | 4.6 ms | 6 to 14 ms |
| 1080p, during a drop | 5.5 ms | 5.1 to 5.4 ms | 11 to 15 ms |
| 1440p, idle | 7.3 ms | 5.0 ms | |
| 1440p, during a drop | 7.6 ms | 5.7 ms | 15 ms |

The preset renders 1080p for the TV to upscale, 30 fps, FXAA instead of MSAA, no SSAO
or depth of field, fewer shafts, smaller mirrors, half plant density. Sleeve
preparation and planning moved off the render thread: the freeze at a track change
went from about 1.2 s to a worst frame of 11 to 15 ms. Nothing is measured on the TV.

**Open after round 2**

- Three 41 cm sleeves standing fill the front and hide the reef. Options: two in view,
  smaller sleeves, or anemones seated higher. Justin to choose.
- Stack does not reach 9 of 10 anywhere (the front sleeve slides flatter); dive is
  unreliable on three layouts; knock is unsolved.
- In layout E the puffer and the angelfish still overlap on screen about 25 s a minute.
- The worst landing frame misses the 8 ms update target (contact physics plus a mirror).
- Anemone tentacles read as clean soft plastic up close; the urchin is untouched.
- Bushy stem plants barely part; a few blades show in front of a cover's lower corner.
- Silt over a very dark cover is a pale haze for about a second.
- In the live app the first sleeve pops in at rest when its art arrives.
- Not done yet: the rest of the cast (crayfish that drags sleeves away, discus,
  gouramis, corydoras, pleco, shrimp), the snail as the progress bar, the first run on
  the TV.

**Spend so far**: OpenAI about $10, Meshy 210 credits, against a stated cap of about $25.

## Round 3 results (2026-11-12)

Round 3 answered Justin's five notes from the round 2 review (arrivals must look real,
realistic anemones, one album in view, keep the bigger fish and album, keep building the
cast). Four workers built in parallel (`aq3/sleeve`, `aq3/reef`, `aq3/bottom`,
`aq3/midwater`), an integration worker merged them (`aq3/integrate`), and the result is on
`feature/aquarium`. Review page: `_review/aquarium/round3/index.html`. Code notes:
`tvos/Sources/Aquarium/README.md` (v2.3) and the READMEs under `Fish/`, `Creatures/`.

**Locked for now**: fish 1.8x (`AquariumCast.defaultScale`), sleeve 1.5x, 47 cm
(`AquariumSleevePhysics.defaultScale`). Each is a one-line default.

**One album in view.** When a new sleeve enters the water the old one topples face down,
dulls and is buried in 22 s. Checked over 180 s runs with two songs on four layouts: no
moment with two covers readable.

**Arrivals.** Three kept: lean, glide, dive. Tumble, stack and knock are out. The board
falls with a pitch and roll flutter, the cover takes the tank's light (no self-lit look),
entry bubbles and ripples vary, silt is a coarse hop plus a fine cloud that hangs 15 to
25 s. A resting sleeve leans back 14 to 26 degrees and is turned 10 to 21 degrees.

| Readable landings out of 10 seeds | A | C | D | E |
|---|---|---|---|---|
| Lean | 10 | 10 | 10 | 10 |
| Glide | excluded (9) | 10 | 10 | 10 |
| Dive | 10 | 10 | 10 | 10 |

**Reef.** Anemones rebuilt (rose and green bubble tip, magnificent, sebae): wrap lighting,
fluorescent tips, a translucent shell over an opaque core on the Mac preset, uneven close
and reopen when a sleeve lands. Urchin and feather dusters rebuilt, starfish matte. Plants
no longer fold or loop when a 1.8x fish pushes through.

**Cast added.** Crayfish (Meshy body on an 80-bone rig, planted feet), a snail on the
front glass that is the song's progress bar (it grazes a track through a faint algae
film), five corydoras, five Amano shrimp, a pleco on the glass, a pearl gourami pair. The
puffer still puffs. Left out: discus (the tank is full at 1.8x), the eel.

**Album rule.** No large fish parks across the cover: 0 to 1.9 s a minute in front of the
art for the big fish, 0.5 s or less for the pleco. First tetra scouts return about 12 s
after a landing, most of the school by 30 s.

**Performance** (M1 Pro, `.appleTV` preset, 1080p, full cast, a lean drop in the window).
Targets on the Mac are GPU under 9 ms and update under 8 ms, standing in for 30 fps on
the A15.

| Layout | GPU mean / p95 (ms) | Update mean / p95 / worst (ms) |
|---|---|---|
| A | 6.35 / 7.12 | 7.60 / 9.10 / 9.73 |
| C | 5.71 / 6.49 | 7.47 / 9.59 / 10.72 |
| D | 5.61 / 6.22 | 7.35 / 9.45 / 10.37 |
| E | 5.47 / 6.02 | 7.92 / 9.62 / 10.50 |

The update mean has only 0.1 to 0.6 ms of headroom. A frame governor
(`AquariumFrameGovernor.swift`) is the safety net: under 27 fps for 4 s steps down one
tier (mirrors every 3rd frame; half the shafts and half-size shadows; mirrors every 4th
frame; 900p; 720p) and it steps back up only after 120 s steady. TV Settings has an
"Aquarium Stats" row (local, not synced to the hub) that shows fps, p95, tier and memory.

**Memory leak found and fixed.** The app grew about 30 MB a song (924 MB to 1958 MB over
30 songs). Cause: SceneKit keeps every `CGImage` given to a material after the material
is gone. Fix: a sleeve's images go in as Metal textures the library owns
(`AQSleeveTexture`). After: 1015 to 1065 MB from song 4 to song 37, no leaks reported,
same picture to within 6/255.

**On the TV.** An optimized (Release) build of `feature/aquarium` was installed on the
Living Room Apple TV on 2026-11-12 at 04:11, not launched. `tvos/deploy-device.sh` now
builds into `tvos/build/dd-device`, installs exactly that app, stops on errors and
defaults to Release. The hub still holds backdrop 9 (Music Videos) and its `/admin`
picker does not list Aquarium until the hub is redeployed from this branch. Frame rate
and memory on the device are not measured yet.

**Still fake, most damaging first** (full list on the review page):

- The snail passes in front of the album's bottom edge for about a third of each song.
- One anemone sits behind the resting album on every layout.
- The face-down old board reads as a pale slab until it is buried, and can come to rest
  on a stone; the crayfish can stand on it.
- The crayfish is stiff up close and wedges on slopes (worst on E).
- The crayfish haul almost never happens under the one-album rule (0 of 26 seeded runs).
- Fins up close: angelfish streamers fade out, a pale stub at the gourami's feeler root.
- Big fish still overlap on some seeds on D's arch.

**Open choices for Justin**: the snail against the album (keep, move its path, or pause
behind the album's edge); the haul (keep rare, allow drags behind the album, or drop it);
whether sleeves show in the surface reflection.

**Spend**: round 3 about $0.53 OpenAI and 180 Meshy credits. Running total about $10.50
OpenAI and 390 Meshy credits (about $7.80), roughly $18 of the $25 cap.

## Round 4 results (2026-11-12 to 13)

The last night push, nine streams merged on `aq4/integrate` and installed on the Living Room Apple TV in rounds
(the review page `_review/aquarium/round4/index.html` lists every install with its time and commit).

**The owner's round 3 requests and what was done.**

| Request | Done |
|---|---|
| Fish too big | 1.3x life size (was 1.5 to 1.8x) |
| Vegetation looks fake | Rebuilt: separated backlit Vallisneria stands, lusher midground, photo leaf textures, pearls, per-plant push response |
| Sand looks fake | Gravel bed with parallax on the front strip, scattered pebbles, leaf litter |
| Jagged edges on plants and covers | MSAA 4x at 1080p instead of FXAA, mirror passes with MSAA and at 1440, a dither pass against banding |
| Fish eyes should move | Built eyes with gaze (the net, a falling album, food, each other) |
| Some stutter | The first-song mirror compile and the governor's MSAA-step freeze removed; mirrors on their own queue; the schools drawn as one geometry each (encode 12 to 23 ms down to 2 to 3 ms on the Mac) |
| Fish and plants may cross the album (23:30) | Soft album rule, leaves may cross a corner, readability no longer a pass/fail gate |

**New in round 4.** A green net lifts the old album out through a strip of air at every song change (the
waterline is 73 cm, was 77). Twelve tanks on the remote's left and right swipe, each its own layout, light, water
and community (planted, South American, Asian stream, big school, centrepiece puffer, quiet, Coral Reef with
clownfish in a host anemone, octopus, seahorses, garden eels, mantis shrimp and nudibranchs, Night Reef with a
lionfish, Mangrove with archerfish, Jellyfish), a tube-like light strike between tanks. Back-of-tank traffic: fish
come and go through doors in the murk. Feeding time, net catches (a fish can wriggle free or leap from the net),
a peeling sticker, a treasure chest, an airstone, slow algae, tap-the-glass from the hub. The snail climbs the side
pane over the song.

**Integration decisions.** The presets name a fish community (`AquariumTankCommunity.named`) or list a roster
mapped through an alias table; unknown or unbuilt keys are skipped with a log line, and a tank with no built
animals is left out of the swipe. Anemones and urchins stay in the classic planted tanks and are off in the tanks
that are a specific natural place (Blackwater Creek, Stone Garden, River Rock, Jungle, Mangrove). The frame
governor has nine tiers (mirrors, shafts and shadows, crew out of the mirrors, fewer fish through the back doors,
MSAA 2x, FXAA, 900p, 720p), steps two at once when far over budget, saves its tier after a minute and, on a first
launch on today's Apple TV, starts at "MSAA down". Determinism fixes: four places iterated a dictionary.

**Numbers (M1 Pro, TV preset, 1080p).** See the per-tank table on the review page (update, GPU, encode, draw calls,
footprint, the animals drawn). Memory is flat over many songs (QA: 914 to 969 MB over 19 songs); visiting all
twelve tanks climbs to about 1.2 GB through the per-species asset caches and levels off.

**First launch on today's Apple TV.** Quiet-machine runs with the graphics load times four (standing in for the
A15): Cardinal Stream holds 30 fps only at "fewer fish, MSAA 2x" (tier 5: 29.3 fps, 0.4 percent of frames late; tier 0:
15.7 fps), so that is the first-launch tier for `AppleTV14,1` and older; the governor probes up after two minutes.

**Installs.** 00:55, 01:24, 01:56, 02:29, 03:19, 03:52 and the last at 04:37 (commit `7119e61`), Release, installed
without launching.

**Open.** The Debug simulator build crashes on launch (a stack overflow entering the fish's aggression code from
`think()`; the Release build runs). Fish still graze stones and the album now and then (fewer than before). Floating
rafts do not show edge-on at the waterline. Fins step a little at 1080p. More on the review page.

## Phases

| Phase | Output | Checkpoint |
|-------|--------|------------|
| 0. Look development (built 2026-11-11) | Mac render harness; the planted tank; three fish three ways, swimming; sleeve drops with silt; fish reactions | **Justin judges** stills and clips: is this real enough, which options (see Phase 0 results) |
| 1. The living tank | Full cast with gaits and brains, flow field, plants, equipment, reflections; runs on the TV | Device frame rate; **Justin reviews on the TV** |
| 2. The drop | Sleeve physics and variety, disturbance and recovery, hype sticker | Review |
| 3. Music | Sonos wiring, snail, air pump, pause and stop, backdrop cycle entry | Review on the TV with real music |
| 4. Polish | Imperfection pass, night light, tuning against real footage | Merge |

## Risks

- **Fish are the hard part.** Motion is judged before looks; the bake-off exists to
  find the best-looking body, but the time goes into gaits and behaviour.
- **Honest ceiling**: a double take from the couch, not nose-to-glass. No parallax.
- SceneKit is in maintenance; fine for this, and the scene code is isolated enough to
  move to RealityKit later if needed.
- Frame rate on the A15 with reflections, fog, particles and 40 animals; reflections
  and shafts are the first things to scale back.
- Frame TV matte panel and auto-dim change contrast; tune on the device, not the Mac.

## Credits

Fish construction and behaviour approach adapted, with permission, from the KSK BAITS
Bass Aquarium by kskbaits. Behaviour-per-species design informed by Reef Tank for Roku
by Paul Robello (MIT).
