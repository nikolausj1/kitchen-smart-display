---
title: "Kitchen Smart Display - Backlog & Tracker"
created: 2026-06-08
modified: 2026-12-04
version: 9.48
author: Claude Opus 5.5 (claude-opus-5-5)
tags: [backlog, roadmap, decisions, progress, apple-tv, kitchen-display]
---

# Kitchen Smart Display - Backlog & Tracker

The single running tracker for this project: **recurring tasks**, **active
design topics**, the **backlog** of open work, a dated **Decisions Log**, a
**Recently Shipped** log, and **Housekeeping**. Covers both surfaces - the kitchen Raspberry Pi screen
(React web app in `code/`) and the Apple TV / Frame TV app (native SwiftUI in
`tvos/`).

Where things live:
- **Spec / locked decisions:** `PRD - Smart Displays.md` (master) and
  `docs/Apple-TV-Display-PRD.md` (TV). This file does not duplicate them - it
  links.
- **Design / "how it works" references:** `docs/designs/` (e.g.
  `location-resolution-strategy.md`). Deep designs from the topics below land here.
- **Point-in-time records** (handoffs, run logs, executed plans): `archive/`.

Status legend: TODO = not started, DESIGN = being worked out below, DECISION =
needs a decision before building, BLOCKED = waiting on a dependency, VERIFY =
built but not confirmed live, POLISH = minor/cosmetic.

---

## Recurring Tasks

The repeatable maintenance workflows (not one-off backlog items).

### 1. Add new photos from Google Photos

How we ran it 2026-06-09 (the 2018 album): **you export, Claude does the rest.**

1. **You:** export from Google Photos via Takeout and unzip into
   `~/Downloads/Takeout/` (ends up as `Google Photos <MM-DD-YYYY>/` with the
   album folders + `.json` sidecars inside).
2. **You:** tell Claude "I downloaded another album, add it to Immich" and
   paste the `immich-go-import` API key **from 1Password** when asked.
3. **Claude:** finds the new Takeout folder, dry-runs immich-go (binary:
   `~/Downloads/immich-go`, server `http://192.168.6.128:2283`), runs the real
   upload, waits for Immich's thumbnail + metadata jobs to drain (refreshing
   too early only picks up part of the import - caveat in
   `docs/designs/photo-refresh-automation.md`), triggers the Pi photo refresh,
   and verifies the new album landed in the manifest.

Kitchen + TV update within ~5 min of the rebuild. If Claude isn't around for
steps 2-3, the manual command lives in the import log
(`archive/import-log-2026-06-08.md`) and the nightly 3am refresh will pick up
any finished import on its own.

### 2. Add art to the collection

The art collection lives as a single full-res copy in the NAS `Art/` folder,
indexed in place by an **Immich external library** ("Art (NAS)"), filed in five
folder albums (four **movement-based** `Art - <movement>` folders plus
`Art - Brooke Borcherding`) and, since 2026-12-04, Immich-only **theme albums**
(`Art - Winter`, `Art - Christmas`) that cut across the folders (full design:
`docs/designs/art-collection-lifecycle.md`; acquisition + naming + tone:
`docs/designs/art-metadata-style-guide.md`). Flow: Claude acquires into
`_inbox/art-downloads/` (`dezoomify-rs` for Google Arts & Culture, Wikimedia for
public-domain originals, one file at a time), names them `Title - Artist Year.ext`, and builds a
review sheet (latest: `_review/art-review-winter/build_sheet.py`, Full and Crop
previews). **You review/cull and assign the movement** (exported to
`_inbox/art-decisions-<batch>.json`); then approved files go to
`Art/Art - <movement>/` by rsync, Claude curates `art-metadata.json`
(`scripts/art-metadata-check.mjs` -> fill missing
title/artist/year/movement + optional `rights` + fun facts + optional
`themeAlbums`) and copies it to the hub **before** any piece reaches an album,
the external library scans the files in (nightly at 00:00 PT, or on demand),
`scripts/art_albums.py` adds the new pieces to their albums through the Immich
API (with the persistent `claude-art` write key), and the hub's 02:00 photo build lands them on every screen. Family photos still use the separate `immich-go`
managed import. Rendering/schema detail: `docs/designs/art-albums.md`.

### 3. Triage place corrections

Wrong captions get long-press-flagged on the kitchen display and queue up on
the Pi. Periodically (when the queue has a few): tell Claude **"let's triage
place corrections"** - that runs `flags-review.mjs` (self-serve review page in
`_review/`), you fill in correct labels and export to `_inbox/`, then
`flags-apply.mjs` writes the bubbles into `custom-places.json`. Finish with
the printed commands: scp `custom-places.json` to the Pi, trigger a photo
refresh, resolve the flags. Full flow:
`docs/designs/photo-corrections-workflow.md`.

---

## Active design topics (in discussion)

### Aquarium: a living tank Now Playing (overnight rebuild, evening fixes, new Bright Water fish and silver dollars and a fish pass BUILT 2026-11-20/21, the album round with the tongs BUILT 2026-11-22/23, merged to `main` and pushed 2026-11-29; 508dcad installed on the TV, frame rate not measured)

The Apple TV music style that turns the Frame into a life-size planted tank
(rounds 1 to 4 and tap the glass are in the earlier section, "Aquarium: a
living tank Now Playing (DESIGN ...)", below; design: `docs/designs/aquarium.md`).
Since 2026-11-29 all of this is on `main`; the notes below that say "local
only" or "not pushed" describe the branch at the time.

**State, 2026-11-20 morning:** an overnight build (a lead plus thirteen Opus
build workers, branches `aqm/*`) rebuilt the Aquarium on `feature/aquarium-music`
(worktree `.claude/worktrees/aquarium-music`). Nothing is merged to `main` and
nothing is pushed; every commit is a local checkpoint. The workers' reports are
in `_review/aquarium-overnight/reports/`, before and after screenshots in
`_review/aquarium-overnight/shots/`.

**Evening round, 2026-11-20:** Justin reported from the TV a yellow thing
flashing "like a spider" in the middle of Night Reef ("It does not look real").
It was a rendering bug, not an animal: the giant host anemone's tentacle shader
divided by the length of a pulled-in tentacle and threw one vertex out as a
glowing triangle whenever the anemone was startled. Fixed; the host also no
longer reacts to fish passing over it. Three outside reviews by agents who had
not seen the build, each on 45 to 48 s clips at the TV's quality tier, scored
out of 10 (Bright Water, Cardinal Stream, Night Reef, album change): first 5,
6, 2, not scored; second 6, 6, 4, 3; third 6, 5, 4, 4. Merged on
`feature/aquarium-music` (tip 618b675, which also holds the other session's
Mixtape merge 2216475): the anemone fix; the arowana off Bright Water's roster
(it stuck in one spot under the two-piece arch and its body ends in a stump);
the reef shark off Night Reef's roster (a 50 cm shark does not fit: the open
water in front of the reef is 20 to 28 cm deep and the album lands in it; new
steering is on `aqm/shark` 1857382, unmerged); a slim light bar at the back of
the rim, with the album passing in a 44 cm strip in front of it; the corydoras
dive capped at 39 degrees; large fish kept below the surface and above the
gravel; every own-brain fish keeps a body-and-fin capsule clear of the album;
the album's fall misses the anemone crown, every card rests with its foot on the
bed, and the landing puff reads as silt. Nothing from this round is installed
on the TV: the install waits on Justin's go-ahead, and the frame rate on the TV
has not been re-measured since these changes. The last install by this work was
968ca91 at 04:48; another session may have installed its own build since.

**Bright Water fish, 2026-11-20/21:** Justin, from the TV on 2026-11-20, on the arowana (a blunt
cap of a head with no lower jaw, a stump for a tail; already off the roster in
the fixed build): "is missing its bottom jaw, and the mechanics of the fish are
not that great." From a page of ten candidates with photos
(`_review/aquarium-overnight/bright-water-fish-candidates.html`) he chose an
angelfish, a German blue ram pair and silver dollars (2026-11-20, about 23:45).
Built after midnight, on 2026-11-21, on
`feature/aquarium-music` (tip b61cb86, local only): an angelfish pair and a
German blue ram pair are on Bright Water's roster (both species also live in
Cardinal Stream). To make room on the TV preset the schools were trimmed:
harlequins 46 to 40, tiger barbs 16 to 14, danios 18 to 16. A new grade value
`paleFish` (0.6 in Bright Water, 0 elsewhere) stops the two pale species
washing out under Bright Water's light; Cardinal Stream is unchanged. The
silver dollars were first built as a new skin on the discus body
(`scripts/aquarium/paint_silverdollar.py`, since deleted) and kept off the roster: they read as
grey clay discs. Finding: the fish that look real were never photo-textured;
each came from the generated-model pipeline in `scripts/aquarium/`
(`gen_fish_assets.py`: OpenAI Images plates, Meshy image-to-3D with its own PBR
maps; then `convert_fish_mesh.py` and `decimate_fish_mesh.py` in Blender;
`pack_fish_assets.py`). The arowana, the stingray, the shark, the moray and
every new skin from the overnight build skipped it because Blender was off
limits, which is a large part of why they read as drawn. A proper silver dollar
(or arowana, or bala shark) needs that pipeline: Justin's OpenAI and Meshy keys
(about 30 Meshy credits a try) and Blender; he said go on 2026-11-21 (below). A fourth
outside review (Bright Water only, three 48 s clips at tier 5, before the
pale-fish fix) scored the first ten seconds 6 out of 10 and the album change 3;
its large fish: pearl gourami 7, archerfish 6, clown loach 6, angelfish 5
("grey-white and washed out, with glassy fins"). The angelfish and rams have not
been reviewed again since the fix. The album change has now scored 3, 4 and 3
in three reviews; another round on it waits on Justin. Nothing from this round
is on the TV.

**Silver dollars, 2026-11-21:** Justin approved the generated-model pipeline
with his OpenAI and Meshy keys and Blender ("Yes, make them"). The silver dollar
(Metynnis argenteus) was regenerated through `scripts/aquarium/`
(`gen_fish_assets.py`, Meshy image-to-3D, headless Blender convert and
decimate, pack). Spend: 2 OpenAI images (medium), 1 Meshy task (30 credits;
balance 5,040 before, 5,010 after), Blender headless only. The hand-painted
version and `paint_silverdollar.py` are gone. A shoal of five (about 8 to 11
cm) is on Bright Water's roster, with a new species shader `silverScaleSurface`
(no emission) and a TV level with a 1024 atlas and a normal map (texture memory
for this fish on the TV about 11 MB, was about 1.4 MB). Also fixed in the same
branch, from two outside reviews: the betta's fins (rooted on the body, one blue
colour family, solid; every tank with a betta); the archer fish (on the
`paleFish` grade in Bright Water so they no longer burn white, and a minimum
spacing so they no longer stack; the spacing applies in every tank with
archers); the angelfish pair in Bright Water kept forward of the stem plants at
the back (`AquariumAngelfishPair.backLimit`). The "see-through" angelfish body
was stems in front of a fish that had fled to the back; the body was always
opaque. Merged locally on `feature/aquarium-music` at 9c34bba (not pushed, not
on the TV; the Living Room TV still runs an older build; frame rate of this
build on the TV not measured). Two outside reviews by reviewers who had not
seen the build notes, one 46 s clip each, tier 5, tvOS simulator, scores out of
10 (comparable only within one review; the reviewers differ in strictness):
sweep 5 (`reports/fresh-eyes-sweep-5.md`, before the betta, archer and
angelfish fixes) tank 4, silver dollar 6, archer fish 5, gourami 5, clown loach
5, pleco 5, angelfish 3, betta 2, album change 2; sweep 6
(`fresh-eyes-sweep-6.md`, the merged build) tank 4, angelfish 6, gourami 6,
clown loach 6, silver dollar 5, archer fish 4, betta 4, album change 3. Worker
report: `reports/silverdollar.md` (version 3.0). Sweep 5 called the tank
crowded ("like a fish store display"); not changed, Justin likes a full tank.

**Fish pass, 2026-11-21 afternoon and evening:** Justin said "Yes, install
it", and 9c34bba (the silver dollars) was installed on the Living Room Apple
TV. Its frame rate could not be measured: the Apple TV was asleep, and after it
was woken through Home Assistant the app still drew no frames (the television
was probably not showing the Apple TV's input). The Apple TV was put back to
sleep. Nothing later than 9c34bba is on the TV. Justin then asked for "another
pass on all the fish that need higher scores" and approved credits and tokens.
Two reviewed rounds and a round of fixes ran, with five workers on `aqm/betta`,
`aqm/reefremake`, `aqm/fishlook`, `aqm/motion2` and `aqm/critters2`, all merged
locally on `feature/aquarium-music` at d49fd1c (not pushed, not on the TV).
Remade as generated models (OpenAI plate, Meshy, headless Blender): the betta
(one mesh with its veil fins), the yellow tang, the royal gramma and the blue
tang (its cartoon look was a hand-painted skin over its generated bake). Spend:
4 Meshy tasks (120 credits; balance 5,010 to 4,890) and 8 OpenAI images
(medium); reports `betta-remake.md` and `reef-remake.md`. Skin and fins
(`fishlook.md`): fin rims fade instead of dotting (`FishFinEdge`); a shared skin
light (`FishSkinLight`: top-lit, a caustic dapple that only adds light, pale
skin keeps its fill, a Night Reef fish light); ten species draw their full mesh
level on the TV; a per-species `meshNeon` scale for the neon-stripe test; new
cost switches `-debug.aqFinEdge`, `-debug.aqFishCaustics` and
`-debug.aqFishFull`. Motion (`motion-3.md`): a turn-radius limit and a cap on
body bend, idle fin and tail motion for hovering fish, bigger fish solid to
smaller ones, the album keep-out along the bent spine, gourami feeler threads
visible (they were a fifth of a pixel wide), a calmer puffer (inflation 6
percent per album change, was 45) with eyes that stand proud and fins that
scull, a side-on lionfish, pleco life, archer arcs. Bottom animals
(`critters-2.md`): the crayfish reads as a crayfish (was "a spider"),
corydoras, shrimp sit side-on and walk, no marine decor in the freshwater tanks
(urchins and the anemone are out of Bright Water and Cardinal Stream;
`AQ_FRESH_REEF=1` restores them), mushroom corals off Night Reef, no sword or
crypt leaf through the album (the "green sliver"; `AQ_SWORD_BY_COVER=1`
restores them). Night Reef fish: tangs row and sweep their tails, mandarins
keep to the bottom, the gramma holds station at the rock, the moray gapes and
reads as one eel, the lionfish's fans have a membrane and it keeps clear of
corals and anemones. Outside reviews, one reviewer each, tier 5, tvOS
simulator (scores compare only within one review), per animal from the
baseline to the final sweeps 10 and 11: puffer 4 to 6, betta 2 to 6, blue tang
3 to 5, royal gramma 3 to 5, crayfish 3 to 5, discus 6 to 7, cardinal tetras 6
to 7, archer fish 5 to 6, yellow tang 3 to 3, lionfish 5 to 4, mandarin 5 to 4,
angelfish 4 (3 to 6 across reviews), clown loach 6 to 4 in Cardinal Stream,
silver dollars 6, 5, 5 then 3, shrimp 2 (first time scored); the album change 3
to 4 in every tank. Fixed after the final reviews and not re-reviewed by an
outside reviewer (the lead checked crops only): the silver dollars back to a
bright flat silver (the pass's own skin light had darkened their bellies and
the mirror flank reflected green plants), the lionfish's fan membranes and
coral avoidance, the shrimp's heading and walk, the crayfish off the cave roof,
smoky angelfish fins. Tank scores out of 10:

| Review | Build | Bright Water | Cardinal Stream | Night Reef |
|---|---|---|---|---|
| Sweeps 5 and 6 | before the pass | 4 and 4 | | |
| Sweep 7 (baseline) | 9c34bba | | 5 | 3 |
| Sweeps 8 and 9 | after round 1 | 5 | 5 | 4 |
| Sweeps 10 and 11 | after round 2 (c6f59d3) | 4 | 5 | 4 |

**Album round, 2026-11-22/23:** how the playing song's record sleeve leaves,
arrives and rests in the tank. Built by Opus workers on `aqm/tongs`,
`aqm/albumlook` and `aqm/albumfish`, merged locally on `feature/aquarium-music`
at 508dcad (not pushed). Reports: `reports/tongs.md`, `album-look.md`,
`album-fish.md`, `fresh-eyes-sweep-12.md`, `fresh-eyes-sweep-13.md`.

- **Tongs exit** (Justin's choice, 2026-11-22; the default exit, pull and net
  stay selectable in Settings, and a stored `pull` is cleared once): long green
  aquarium tongs come down, grip the album's edge with a long pale jaw, and the
  album hangs from them as a passive plate. It lifts at a hand's pace to the
  surface, pauses to drain with its top edge 2 cm out and the jaws in view, and
  once the jaws pass the top of the frame the last corner leaves 0.28 to 0.40 s
  later. The visit is planned off the main thread (worst successful plan
  0.67 s), and its paths keep clear of rock, wood, glass and anemones. In dim
  tanks the arms turn a paler green so they read in Night Reef. A carried
  board now tells the fish and plants its real velocity.
- **Album look and arrival:** the print takes the tank's light, with a ceiling
  for pale covers (0.21 of the lit sand), and the part above the water has its
  own dim wet look. Every rest leans back about 30 degrees and stands turned off
  the glass. Boards keep 1.1 cm off the rock (`AquariumSleeveDrop.rockPad`):
  the drawn rock stands up to about 1 cm proud of the physics field, and by eye
  0 of 30 rests show rock through the face. Every board settles (a board still
  awake 12 s after landing is put to rest once it is clear). Silt at the foot
  clears in seconds. The held beat before the drop was tried and removed (off by
  default, `AQ_SLEEVE_HOLD=1` turns it on). The planner scores room from large
  animals, and after a 4 s wait bans the spot and re-plans (at most twice)
  rather than drop onto one. The stone under Bright Water's driftwood arch is a
  last-choice spot.
- **Fish reaction:** one shared helper with a temperament per kind. Animals
  drift off the planned landing, escape off the board's face and give the tongs
  room; the gap behind a leaning album is off limits to animals over 8 cm.

Outside reviews (reviewers with no knowledge of the build; tier 5, tvOS
simulator; scores out of 10 compare only loosely between reviewers). Sweep 12,
before the last fixes: tanks at a glance / second look Bright Water 4/2,
Cardinal Stream 5/3, Night Reef 3/2; the sleeve leaving 2, arriving 3, at rest 3
in every tank. Sweep 13: tanks unchanged; leaving 3, 4, 3; arriving 3, 3, 3; at
rest 5, 5, 4 (Bright Water, Cardinal Stream, Night Reef). No outside review
has seen the fixes made after sweep 13. Both reviewers' top suggestion for the
arrival is that the tongs bring the new album in; sweep 13 ranks fish material
and motion (matte, rigid bodies, stiff fins) as the next biggest thing after
the album. On the TV: 556b085 and then 508dcad were
installed on the Living Room Apple TV on 2026-11-23; both times the Apple TV was
asleep, so the app was not launched and no frame rate was measured.

The swipe now offers three tanks, in this order:

- **Bright Water** (about 90 animals on the Apple TV preset; 96 overnight, 71
  before): harlequin rasboras (40), tiger barbs (14), danios (16), a betta, a
  pearl gourami pair, three archerfish, three clown loaches, an angelfish pair
  and a German blue ram pair (since 2026-11-21), a pleco, corydoras and the
  snail, and a shoal of five silver dollars (since 2026-11-21, generated model). The
  **arowana** (46 cm, 17 bones, mirror scales) was on the roster overnight and
  is off since the evening round (it stuck under the arch, its body ends in a
  stump); its code is kept. The driftwood arch is now two crossing pieces
  with snapped tips and forks; the treasure chest is rebuilt (oak, wrought iron,
  brass, gold inside) and its lid is lifted by trapped air, with its own bubble
  system.
- **Cardinal Stream**: the cardinal and other schools unchanged; its large fish
  are the discus pair, the angelfish and a **pufferfish**, plus two clown
  loaches. The freshwater stingray is built (code and a reworked glide on the
  branch) but on no roster: from the couch it reads as a brown patch. Rocks
  re-textured from CC0 scans (ochre dragon stone, blue-grey seiryu) with baked
  occlusion.
- **Night Reef**: new purple coralline live rock with a **central spire**, two
  arches, caves and rubble; a **giant host anemone** (46 cm) with a pair of
  **clownfish**; two **pink bubble-tip anemones**; a **long-spined urchin**
  (Diadema); torch coral; a **snowflake moray** that lives in a den and now and
  then swims to the other den; the lionfish with real ray fans; a blue tang, a yellow
  tang and two royal grammas (generated models since 2026-11-21); rippled sand with shell and rubble. Off the
  roster with code kept: the **juvenile blacktip reef shark** (too big for the
  open water in front of the reef), the **cuttlefish** (a grey blob at TV
  distance) and the chromis (flat cut-outs). Toadstool and xenia corals are out of the reef
  mix, and mushroom corals since 2026-11-21.

Across all three: the glass runs to the picture's edges with a slim LED bar at
the back of the rim, lily pipes, heater cap and a stick-on thermometer above the water;
the gravel is about 45k real stones; per-tank photographic grade, with SSAO and
depth of field at the top quality tier only; fish never fade out in open water
(they leave only behind cover, big fish never leave); corydoras, pleco,
crayfish, clown loach and angelfish motion fixed; feather-duster tube worms
(the grey and white tufts in the freshwater tanks) are marine only now.

**Album exit:** since 2026-11-22 the tongs are the default exit (album round
above); a stored `pull` is cleared once, and the pull and the net stay
selectable in Settings ("Album Exit"). The pull lifts the album straight up out
of the water with nothing visible holding it, and it is still the fall-back
when the tongs cannot plan a visit (1 of 17 exits in Bright Water, from the
stone under the arch; 0 in the other tanks). The big net is not delivered: the
"hook and scoop" reported on the morning of 2026-11-20 never netted the album,
that carry is removed, and Justin chose the tongs over a third try at the net.

**On the Apple TV** (Living Room, Apple TV 4K 4th generation; measured by the
device worker, `reports/device.md`, `device-2.md`, `device-3.md` and `device-4.md`): 60 fps is out of
reach on this box with the current scene. With a 60 fps cap at the top tier:
Night Reef 31 to 34 fps, Bright Water 15.5, Cardinal Stream 13; with every
switch off (mirrors, shadows, shafts, AO, depth of field, MSAA, gravel stones,
motes) about 34, 34 and 25. The GPU is the limit: a base load of roughly 29 ms
(Night Reef, Bright Water) and 40 ms (Cardinal Stream) at 1080p that no switch
reaches. It is not fill: resolution alone changes nothing (1080p, 900p and
720p measured the same with the same effects), and 1080p with the same cuts
did not lock (24 to 30 fps). The plants were never the cost. Installed at
04:48: 968ca91 (the branch tip's tree is identical), 30 fps cap. On the new box
the Aquarium starts at tier 5 (MSAA 2x; no ambient occlusion or depth of field;
shadows, mirrors and shafts on), a 900p drawable, 512 caustics, plant density
0.5 (the same as before tonight) and gravel stones on the front 13 cm of the
bed. Measured on the installed build, governor free, 45 s with one album exit:
Cardinal Stream and Bright Water (chest opening included) hold 30.0 fps in
every 10 s window, worst frames 33.4 ms, the governor staying at tier 5. On the
build before it (same preset, tier 6) Cardinal Stream, Night Reef, and Bright
Water with the net forced (the carry since removed) all held 30.0.
Night Reef was not re-run at tier 5 on the final build; pinned at tier 2 it
held 30.0. Headroom at the same preset: Cardinal Stream and Night Reef hold 30.0
at tier 2 (the full fish population, MSAA 4x); Bright Water does not (29.0 to
30.0 at tier 2, 28.7 to 30.0 at tier 4), so tier 5 shipped. Stones to 25 cm
dropped frames in Bright Water, so 13 cm shipped; 1024 caustics do not hold
even at tier 6 (25.8 to 29.2 fps). Tiers 1 and 0 were not measured. The cost
on the TV, for Justin to judge in daylight: 900p, softer caustics, no ambient
occlusion or depth of field, fewer fish than the full population, and gravel
stones only on the front 13 cm (a flat bed behind that). The first test also found a saved quality
tier from an older build that started every launch at 720p; it is cleared. The
app was closed on the TV at 04:50, with no saved tier and no debug key left;
`-debug.aq<Name>` launch arguments switch each cost off for measuring. None of
these numbers covers the evening round.

Blackwater Creek, Coral Reef, Stone Garden, Jungle, Mangrove, Jellyfish, River
Rock, Twilight Ledge and Moon Pool left the swipe; their code is kept, and a
saved tank that no longer exists opens Bright Water.

Shared files changed (for the merge with the Mixtape session):
`tvos/Sources/RootView.swift` (two `case .aquariumExit` lines in the settings
select and adjust switches; the simulator-only `#if` around `debug.view`
removed so `-debug.view music` works on the device; the knock case and Mixtape
wiring untouched) and `tvos/Sources/SettingsView.swift` (the Album Exit row).
`tvos/project.yml` is unchanged. Downloads, all CC0 from Poly Haven:
`rough_wood` and `rust_coarse_01` (chest), `coral_ground_02` and
`marble_rock_02` (stones), listed in `tvos/Resources/Aquarium/textures/CREDITS.md`;
everything else is generated in the repo.

How to see it:
- Final merged build: `_review/aquarium-overnight/shots/integrated/final-{bright-water,cardinal-stream,night-reef}-0{1,2}-*.png`;
  the net clips `i3net-*-clip.mov` there show the carry that was later removed.
  The evening reviews' strips are in `shots/sweep3/`. Other folders hold each
  package's shots; `baseline/` is before. These simulator shots show the
  full-quality build (gravel stones across the bed, top tier with ambient
  occlusion and depth of field, 1024 caustics), so the TV will not match them
  exactly.
- Simulator: `_review/aquarium-overnight/tools/aqshoot.sh --worktree
  .claude/worktrees/aquarium-music --tank "Night Reef"` (usage in
  `tools/README.md`).
- Apple TV: Kitchen Display, Music (with the Framed mat on), centre button
  until the tank shows; swipe left or right on the touch surface to change
  tank; Settings has "Album Exit". The last install by this work is 508dcad
  on 2026-11-23 (556b085 earlier that day, 9c34bba on 2026-11-21; none
  launched or measured; before them 968ca91 at 04:48 on 2026-11-20, 30 fps
  cap, the TV starting configuration above).

Open questions for Justin: the TV on and showing the Apple TV input, so the
frame rate of 508dcad can be measured (no build after 968ca91 has a frame rate
measured on the TV); then whether the tongs should also bring the new album in;
and Night Reef's look: the corals "glow as if lit from inside", it "does not
look like night" and the yellow tang reads olive under the blue light, while
Justin liked the dark glowing tank (a look decision, asked several times).
The urchin question is closed: marine decor is out of the freshwater tanks
since 2026-11-21. The crowding question stays Justin's.

Open work: see "Aquarium overnight follow-ups" under Backlog, Apple TV.

### Aquarium: a living tank Now Playing (DESIGN, decided 2026-11-11, look development; rounds 1 to 4, history, kept from `feature/aquarium`'s copy at the 2026-11-29 merge)

A new Apple TV music style: the 65 inch Frame becomes a life-size planted tropical
tank (144 x 81 x 55 cm), fixed camera through the front glass, built natively in
SceneKit. At each new song the album's 12 inch sleeve drops in, flutters down and
kicks up silt; the fish scatter, hide and come back by boldness. A fun cast, not
a fish store: a puffer, an electric blue crayfish, angelfish, discus, a cardinal
tetra school, gouramis, corydoras, a pleco. Hype sticker on the sleeve for song
and artist, a snail crossing the glass as the progress bar, the air pump as play
state. Fidelity target and construction approach: the KSK BAITS Bass Aquarium,
adapted with the author's permission. Design: `docs/designs/aquarium.md`. Branch
`feature/aquarium` (worktree `.claude/worktrees/aquarium`).

**Phase 0 look development is built (2026-11-11)** on a Mac offscreen render
harness: the planted tank in two layouts, three fish each made three ways (picks:
tetra with a photo skin, angelfish from a mesh, puffer as a mesh with the photo
skin, and the puffer puffs), sleeve drops with lean, stack and knock arrivals,
fish that scatter and return. Review page: `_review/aquarium/phase0/index.html`.
Results, the honest list of what still looks fake, and frame cost are in the
design doc under "Phase 0 results".

**Round 2 is built (2026-11-11)**: the less-fake pass and the Apple TV wiring. Four
open-sand layouts picked by seed, plants that bend for fish and sleeves, a reef
(anemones that close when a sleeve lands, tube worms, a starfish), mesh fish at
1.5x with idle life and reactions between species, 41 cm sleeves with sand-coloured
silt and new arrivals (glide, tumble, dive), and Aquarium as music backdrop 10 in
the tvOS app with a 1080p preset that meets the frame budget on the Mac. Review
page: `_review/aquarium/round2/index.html`. Numbers and the open list are in the
design doc under "Round 2 results".

**Round 3 is built and on the TV (2026-11-12)**, from Justin's round 2 notes. One
album in view (the old sleeve topples face down and is buried in 22 s), three
arrivals kept (lean, glide, dive; 10 of 10 readable except glide on layout A, which
is excluded), rebuilt anemones, urchin and feather dusters, fish at 1.8x and the
sleeve at 1.5x, and a bigger cast: crayfish, a snail on the front glass as the
progress bar, corydoras, Amano shrimp, a pleco on the glass, a pearl gourami pair.
A frame governor steps quality down if the TV cannot hold 30 fps, and TV Settings
has an "Aquarium Stats" row. A memory leak of about 30 MB a song was found and fixed
(SceneKit keeps images given to materials; the sleeve now uses its own textures). An
optimized build was installed on the Living Room Apple TV at 04:11, not launched.
Review page: `_review/aquarium/round3/index.html`. Numbers and the still-fake list
are in the design doc under "Round 3 results".

**Round 4 is built and on the TV (2026-11-13, 04:37)**, from Justin's round 3 notes on
the TV and a long list he added overnight. Eleven Opus workers plus a rolling
integrator and a QA worker under a Fable lead, seven installs through the night.
What changed: fish at 1.3x with sixteen new species (discus, rams, rummy-nose,
harlequins, tiger barbs, danios, clown loaches, hatchetfish, kuhli loaches, betta,
clownfish, blue tang, lionfish, mandarin, archerfish) that come and go through the
dark at the back; eyes that move; puffer spines; a green net that lifts the old
album out every song; fine gravel; rebuilt plants where each stem bends on its own;
the camera pulled back to show the glass; multisampling; a left or right swipe that
changes tank, with twelve tanks (planted tanks, Blackwater Creek, Stone Garden,
Jungle, Mangrove, River Rock, Coral Reef, Night Reef, Jellyfish and more) and
lighting moods; reef animals (octopus, seahorses, garden eels, mantis shrimp,
nudibranchs, jellyfish); a bubbler, a treasure chest, slow glass algae; feeding
time, staged aggression, a sticker that peels and is carried off; tap the glass
(tank side, a Settings test row, hub code on the branch). Schools are drawn in one
or two draw calls. Review page: `_review/aquarium/round4/index.html`. Numbers and
the open list are in the design doc under "Round 4 results".

Next: **Justin watches round 4 on the TV** (open Kitchen Display, Music, centre
button until the tank shows; swipe left or right to change tank; Settings has
Aquarium Stats, Glass Algae and Tap the Glass). Open items:
- **Debug builds crashed on launch** (a stack overflow in the fish school's
  `think()` after the staged nips were added). Fixed on the branch at 04:50
  (`3dd8c5b`: the long per-fish part of `think()` split into small non-inlined
  functions with its per-frame values on the heap); the Debug simulator build
  runs again. The build on the TV (`7119e61`, Release) predates the fix and was
  not affected. Reinstall from the branch tip when convenient.
- Frame rate and memory on the Apple TV are still unmeasured. Today's box starts
  at a reduced tier (fewer fish, 2x multisampling); the new Apple TV arriving
  about 2026-11-20 starts at full quality.
- The swipe has never been tried on a real remote.
- Tap the glass needs a Zigbee vibration sensor, a Home Assistant automation and
  a hub deploy: `docs/designs/aquarium-tap-the-glass.md`.
- The hub still needs a redeploy from this branch before `/admin` lists Aquarium.
- Not good enough yet, kept out of every tank: cuttlefish, axolotl.
- Floating plants do not show edge-on at the waterline; aggression is hard to
  read from the couch; the bubble column hides behind the album in two tanks;
  reef rock has few holes; the net's handle can pass through the arch on layout D.
- Memory settles at 1.1 to 1.2 GB after every tank has been visited (asset
  caches keep each tank's species).
- Still to build from Justin's list: mudskipper, wedged landings, anemones that
  close when an album lands, the octopus's turn and flatten, and his liked ideas
  (see the review page).
- Web reference photos from round 3 under `art-src/aquarium/reference/`: keep or
  delete, Justin's call.

### Panels and controls (all five chunks BUILT 2026-09-26/27; the first real Home Assistant action waits on Justin)

The layout editor's next round, decided against Justin's DAKboard screens:
generic element styles on every panel (hide, size, weight, colour, spacing,
tracking, caps, wrap or shrink), box background v2 (gradient, border,
shadow, blur with a tint fallback), per-panel fonts with a few new families,
vertical align, block titles, per-panel visibility rules; weather served by
the hub from Open-Meteo or Apple WeatherKit with hourly, conditions,
precipitation and alert panels; DAKboard-style countdown tiles with the art
above a gradient card; Up next, Day list, Week grid and Month grid calendar
views; shape and clock blocks; Home Assistant panels.
Chunks 1 to 5 with sizes in `docs/designs/panels-and-controls.md`.

**Built and deployed to the hub 2026-09-26 and 2026-09-27.** At 12:49 on
2026-09-26 (build `2fcca07`): chunk 1, the editor foundations (element
styles, box v2, fonts, visibility rules, multi-select, copy and paste
style; as built in
`docs/designs/layout-editor.md`, "As built, chunk 1"); chunk 2's hub half,
one weather feed at `GET /api/weather`, on WeatherKit with Open-Meteo as the
automatic fallback; chunk 5's hub half, the Home Assistant layer (connected,
13 entities, 10 actions, actions off behind a dashboard switch). At 15:31
(build `0f13224`): the rest of chunk 2, the screens on the hub's feed, the
Hourly forecast, Conditions, Rain chance and Weather alert panels, the
forecast's Bars style, Apple's mark, the Art above countdown tiles with a
`color:` marker, and the single Countdown panel. At 01:34 on 2026-09-27
(build `88877f9`): chunk 3, the calendar views (Up next, Day list, Week
grid, Month grid, DAKboard's calendar options as knobs on every calendar
panel, the agenda included, and a hub window from 31 days back to 60
ahead), and chunk 4, blocks and clocks (the shape block, the flip clock as
a panel, an analog clock, a second clock, a date and a day count), with
the editor taking its block types from the app. At 10:42 on 2026-09-27
(build `736683e`): chunk 5's screen side, the HA status, HA button, HA
chips and HA picker blocks, with the layout core (any number of every
type, the hourly forecast's step and Rest of day, the agenda's row
layouts, the Add block menu's thumbnails) and the editor's blocks round
(Block as the word, Delete removes, one grouped Add block menu). See
Recently Shipped. **All five chunks are built**, but for small follow-ups
(Shared / infrastructure: the hub's travel default, the weather panels
follow-ups, shrink by default, the WeatherKit alert spot-check, a screen's
12 or 24 hour setting, the month grid past the hub's window, `showIf` on a
type's own knobs, the inspector's redundant overrides, a multi-select for
the HA chips, the Auckland test fixture). **What remains of the round:**
the first real Home Assistant action with Justin present, then the
dashboard's actions switch (until then every HA button and picker on a
screen draws disabled) and the dashboard PIN; the camera snapshot and
shopping list blocks; a dashboard row for the Today swipe; then the ideas
(the backlog's and the STATUS Ideas Shelf).

Topics we are actively talking through. Each gets its detail captured per-topic
(inline here, or spun out to `docs/designs/<topic>.md` if it grows). Summary +
decision live here once settled.

### Layout editor (BUILT 2026-09-24/25, see Recently Shipped)

A what-you-see-is-what-you-get editor for the boards, used from the MacBook,
reached from each screen's card on the admin page (`/editor/?device=<id>`).
The real app renders in an iframe at the screen's exact resolution; handles
and an inspector sit over it; Save writes a per-screen layout into the
registry. All four steps are built and deployed: steps 1 and 2 on
2026-09-24, steps 3 and 4 (panel knobs, spec v2, sub-elements, smart guides,
day-part tabs, the Board as a spec layout, history, copy to another screen)
overnight 2026-09-24/25. What is left is polish: "Layout editor nits" under
Shared / infrastructure. Chunk 1 of the next round (Panels and controls,
above) extended it on 2026-09-26, and chunk 4 on 2026-09-27 (block types
from the app, the shape block, panels of unknown types kept as stored),
then the blocks round the same day (everything on a layout is a block,
Delete removes, one grouped Add block menu with thumbnails, any type any
number of times; hub 10:42, build `736683e`).
Design and as-built record: `docs/designs/layout-editor.md`.

### Mixtape: cassette deck Now Playing (BUILT 2026-09-24, on the TV, in review)

A new Now Playing style for the Apple TV first, the kitchen Pi later: a photoreal
cassette seen straight on inside a tape deck, full-bleed (it replaces the mat).
Reels turn with real-deck physics and the tape packs track song progress; the
label carries album art plus handwritten artist / album / song. A collection of
tapes with real brand logos (TDK, Maxell, Sony, BASF, Memorex, Fuji), mixed label
styles, lightly used to beat up; first batch 12. **One tape per song**: every song
change is an eject-and-insert, and a stop ejects to an empty well (decided in the
2026-09-23 review; the album-keyed hybrid is the fallback if that wears thin).
The tape packs deliberately double as a progress bar. Reached as the 9th stop in
the Framed backdrop cycle. Full design, states, physics, manifest contract, asset
pipeline and phases: `docs/designs/mixtape.md` (v1.1, reviewed).

**Phase 0 (look development) done 2026-09-23** on `feature/mixtape`, Fable lead
plus six Opus workers: headless-Blender cassette and three deck styles, 36 option
renders, hand-made logos for six brands, 17 OpenAI textures, two Runway eject
references, and the options sheet `_review/mockups/mixtape-options.html`.
**Look chosen the same evening** from a ChatGPT reference image (silver 70s,
door on, VU + keys, about 50%, warm). Pipeline pivoted to camera projection of the
photo onto Blender proxies and **proven end to end the same night**: still match
0.95 levels, empty-well deck plate and door layers at 4K (Apple VT upscale),
two generated tape variants seated in the same well with per-variant measured
geometry. **Built overnight 2026-09-23/24** (Fable lead, Opus workers) on
`feature/mixtape`: `MixtapeView` with the States table, live reels, handwritten
labels, door tilt, key glow, 14 tapes, sim debug flags; **installed on the
Living Room Apple TV** (launch deferred until the TV wakes). Build log and known
gaps: `docs/designs/mixtape.md`, "Overnight build log". Captures:
`_review/mixtape/final/` and `final2/`. **Reviewed on the TV 2026-09-24: "overall it's great."** Follow-up round
opened the same day: **label layout**, much larger album art and bigger song /
artist text, with new concepts including a full-bleed art label with text over
the art. Concepts sheet: `_review/mockups/mixtape-label-concepts.html`
(six concepts on real deck and tape pixels). Justin picks, then it is built
and redeployed; merge after that.

### Mixtape: knock on the TV, the tape unspools (opened 2026-11-19, look approved and INSTALLED on the Living Room TV 2026-11-20 09:13, real knock confirmed by Justin, committed and merged into `feature/aquarium-music` 2026-11-20)

Justin: with the tape deck on screen, a knock on the TV (the vibration sensor that
already drives the Aquarium's tap the glass) pops the deck door open; the cassette
stays in, but its tape springs out in loose loops; after a few seconds a pencil
comes in, goes into one of the hubs and twists the tape back in; the door closes.
The knock needs no new plumbing: the hub's tap queue and the TV's long-poll
exist; Mixtape only has to listen while it is on show.

State, 2026-11-19 late: the whole gag runs in the simulator on `feature/aquarium`
(`tvos/Sources/Mixtape/MixtapeUnspool.swift` plus small changes in
`MixtapeModel.swift`, `MixtapeView.swift`, `RootView.swift`), started only by
debug launch arguments. Nothing listens to the vibration sensor yet, and it is
not on the TV. Review clips are in `_review/unspool/`: the live ribbon at three
mess sizes (`1-live-small`, `2-live-medium`, `3-live-large`) and the Blender
render laid over the app's own recording (`4-blender`). The Blender scripts are
in `scripts/mixtape/unspool/` (a full render is about 70 minutes).
The centre button fix and the tapes by decade are committed as 687f865; Justin
confirmed the centre button on the TV.

Decided by Justin, 2026-11-19 (answers to Claude's ten questions):

- The music keeps playing; this is a visual gag only. No sounds from the TV.
- Reels, VU needles and counter freeze while the tape is out.
- The pencil: a classic yellow hex pencil, no hand, now and then a Bic pen; it
  comes in tilted and twirls (straight on it would show only its eraser end).
- The mess sits about 3 seconds before the pencil arrives (to be judged on screen).
- A song change mid-way snaps the tape back in and ejects as normal.
- A knock on an empty deck may open and close the door; optional.

Also decided by Justin, 2026-11-19: no remote trigger for the gag, and review
clips come before anything is wired.

Chosen by Justin from the clips, 2026-11-19 late: **the Blender tape** ("much
more real"). The live ribbon stays in the code as the reference it was compared
against. His two corrections: the tape went through the clear plastic door, which
is a solid (the tape has to go up and over it), and the tape itself should look
as real as possible (the image's own light sources, textures, physics). Agreed
for the next render:

- Some tape piles in the pocket behind the open door, seen through the plastic;
  the rest is flung over the door's top edge and hangs down the front.
- A short exaggerated burst so the knock reads, then the tape settles limp under
  gravity and sways a little.
- About twice the tape of the first Blender clip.
- Dark brown Type I tape, glossy backing, duller oxide side.
- One mess at 1080p first; two or three variations and 4K after the look is
  approved.

Committed on `feature/aquarium` as 1beb7e5 (the gag code and the Blender
scripts). The realism round is uncommitted work in `scripts/mixtape/unspool/`.

**Realism round 2, rendered overnight 2026-11-19/20** (Fable lead, one Opus
worker, three fresh-eyed Opus reviews). The clip is
`_review/unspool/7-blender-r2.mp4` (the render laid over the app's own
recording), with stills `5-blender-r2-rest.jpg` and `6-blender-r2-pencil.jpg`.
What changed against the first Blender clip:

- The door is a solid: the app's own door pose and spring are rebuilt per frame,
  and a per-frame check finds no tape passing through it. Tape behind the
  plastic is drawn behind it, tape in front in front.
- The tape is a true strip: two rails held at fixed length with fixed rungs and
  diagonals (`strip_relax.py`), so it bends only across its width, shows a thin
  edge where a loop lies flat to the camera, and twists slowly. The first try (a
  frame fitted onto a simulated centreline) gave flat brush strokes, then
  crinkled streamer; the rails fixed both.
- Material: opaque, near-black brown, glossy backing with a narrow highlight,
  duller oxide side. Light measured from the deck plate; soft shadows on the
  label, the faceplate and the keys.
- The pile rests low (nothing stands over the label), five loops hang over the
  door's top edge, and nothing is near the right hub.
- The pencil (Justin, 2026-11-20: "needs to come in more direct" and "the yellow
  part turns the gear"): a used pencil about 110 mm long, 14 degrees off the hub
  axis so it points out of the screen, flat worn eraser seen nearly head-on, the
  hex body seated in the hole with a dark gap around it, pencil-yellow paint and
  its own soft shadow. It pushes in along its own axis.
- A full render is now about 100 minutes (315 frames, about 19 s each). The
  render sits 1.41 s after the start of `background-noribbon.mp4`, not 1.50 s.

A fresh-eyed review of the round 2 clip (2026-11-20, about 05:55): the held
stills pass (the drape at rest "looks photographed"), the motion does not,
5 out of 10. The spill read as a rising cloud and the wind-in as a pile that
shrinks where it lies.

**Round 3 (motion), rendered 2026-11-20 by 08:20. The clip to look at is
`_review/unspool/8-blender-r3.mp4`** (stills `8a-blender-r3-rest.jpg`,
`8b-blender-r3-pencil.jpg`). What changed against round 2:

- The wind-in is an ordered pull: the reel takes tape in at the hub's rate, a
  release point walks along the tape from the right exit, tape it has not
  reached stays where it lies, and freed tape is tethered to the exit by its own
  length. Loops go in order from the right; the left hanging loop comes up over
  the door last; the last run flicks in between the exits.
- The spill pours forward out of the cassette's two exits and falls; it no
  longer rises over the label. Motion blur is shorter so the edges stay crisp.
- The hanging loops sway a little after landing.
- The pencil is pencil yellow (measured on screen), has a metal ferrule, and
  backs straight out of the hub before it leaves.
- Two post steps on the finished frames (`scripts/mixtape/unspool/bake_shadow.py`):
  a soft shadow under the tape (the render's shadow-only light also lights the
  tape, so it could not be raised in the render), and the tape's dark tones taken
  down about a quarter so it reads near-black with its glints kept.

A fresh-eyed review of the round 3 clip before the darker grade (about 08:25):
6 out of 10, "a fun CG gag", not yet "photographed". What it named, for a
round 4 if Justin wants one:

- The tape read as grey-brown satin ribbon (the darker grade was applied after
  this review and has not been reviewed).
- Curls stand up over the door's top edge and hold round shapes; real tape
  drapes flat and hangs in straight runs.
- No clear strand runs to the cassette's bottom slot at rest, and the last loops
  of the wind-in still thin out more than they are dragged.
- The pencil's shadow is missing again in round 3, and its ferrule and eraser
  are fatter than the body (the app's close camera magnifies the near end).
- The first half second of the spill still jumps up toward the hubs.
- Tape behind the door plastic has no door reflection lying over it.
- One loop moves 32 mm in a single frame during the wind-in (about 7.1 s).

Technical notes for whoever renders next: the overlay starts 1.41 s into
`background-noribbon.mp4`; a full render is about 100 minutes; Cycles light
linking did not keep the shadow-only lights off the tape, so a real fix for
shadows is a separate shadow pass; the world shader's Mix node may have the
same socket-naming slip that greyed the pencil paint (set Mix inputs by type,
not by the name "A"/"B").

**Approved and installed, 2026-11-20.** Justin watched `8-blender-r3.mp4` on the
MacBook: "It looks good enough to deploy to device." Built the same morning on
`feature/mixtape-unspool` (worktree `.claude/worktrees/mixtape-unspool`, cut from
`feature/aquarium-music` at c7fede1, the tree that was on the TV, so the
overnight Aquarium is unchanged) and installed on the Living Room Apple TV at
09:13 (signed Release, relaunched, running). Committed the same day, see below.

- The render is `tvos/Resources/MixtapeUnspool.mov`: HEVC with premultiplied
  alpha, 1920 x 1080, 30 fps, 10.5 s, 7 MB. Masters (that file and a straight
  alpha ProRes 4444) are in `_review/unspool/master/`; the PNG frames were
  deleted in the 2026-11-20 cleanup, so the ProRes file is the master of record.
  The same folder holds the app recording the review clips were laid over
  (`background-noribbon.mp4`) and the realism checklist.
- `MixtapeUnspoolVideo.swift` plays it in an `AVPlayerLayer` over the whole
  deck, above the door, prerolled and hidden while the deck shows. A knock
  pins video time 0 to the gag's own start with `setRate(_:time:atHostTime:)`,
  so the video and the door share one clock. In the simulator it starts 0 to
  1 ms after the knock and is 0 ms off at 1 s and at 8 s; the tape and pencil
  sit at 0 px from the reference stills (`_review/unspool/9-in-app-sim.mp4`,
  `9a-compare-3.0.jpg`, `9b-compare-6.5.jpg`).
- The real knock: while the deck is on show it holds the hub's tap long-poll
  (its own `AquariumTapListener`; the Aquarium's is untouched) and starts the
  gag only with a cassette seated and playing. `mixtape.knockEnabled` now
  defaults ON; set it to NO to switch the knock off.
- `debug.mixtapeLiveRibbon YES` brings back the live ribbon and drawn pencil; a
  missing video file does the same.
- A song change mid-gag hides the tape and pencil in the same frame and ejects
  as normal; one landing while the door is closing (10.04 s) lets the gag end,
  then ejects. Both tested in the simulator.

**Real knock confirmed, committed and merged, 2026-11-20.** Justin knocked on
the TV: "it works, commit it and merge". Commits: 0542fb5 (the app: video
overlay, tap listener) on `feature/mixtape-unspool`; e54947f (the Blender
pipeline in `scripts/mixtape/unspool/`) on `feature/aquarium`, merged into
`feature/mixtape-unspool` (4f48848); `feature/mixtape-unspool` merged into
`feature/aquarium-music` (2216475). `tvos/` at 2216475 is identical to the build
on the TV, so the next Aquarium install from that branch keeps the gag. Nothing
pushed.

Still not measured: start latency, sync and memory on the real Apple TV (the
gag's log lines go to the system log, which the install script does not
capture). Leftovers: `tvos/deploy-device.sh` on these branches still carries the
old box's device ID; `feature/aquarium` has the scripts but not the app change
(it predates `feature/aquarium-music`).

**Disk cleanup, 2026-11-20 (Justin: "Yes, delete them").** About 29 GB freed
(13 GB free before, 42 GB after). Deleted: `_review/aquarium/` (phase 0 to
round 4 review clips), everything in `_review/aquarium-overnight/shots/` except
the six `integrated/final-*.png` stills, `_review/mixtape/mixtape-cycle.mp4`,
and this thread's temp render frames and test recordings. Removed the 25
finished worker worktrees (`aq4-*`, `aqm-*`, `mixtape-unspool`); every one of
those branches is merged into `feature/aquarium-music` and all 25 branches are
kept. Left in place: `_review/aquarium-overnight/tools/`, `reports/` and
`logs/`, the worktrees `aquarium` and `aquarium-music`, the simulator data.
Paths elsewhere in this file that point into the deleted folders are history.

Not done, by design, until Justin approves the look: variations, 4K, playing it
in the app, the sensor.

To do before it ships:

- Listen to the hub's tap long-poll from Mixtape and set `mixtape.knockEnabled`
  (default off: with it off the app builds nothing for the gag).
- Measure on the Apple TV. In the simulator the large mess holds about 60 fps
  while the tape is out and dips to about 32 to 35 fps during the wind-in; the
  cause of the dip is not found.
- Play the Blender overlay in the app: an alpha video (HEVC with alpha) drawn
  over the open door, in place of the live ribbon and the drawn pencil.
- Test a song change landing while the gag's door is closing (9.6 to 10.2 s).
- Later: the Bic pen now and then, and the knock on an empty deck.

Repeat knocks are off the table with this sensor: see the 2026-11-19 finding in
the Decisions Log (it reports about once a minute at most).

### Music Videos: muted video backdrop for the Apple TV (phase 1 BUILT 2026-10-16 on `feature/music-videos`, hub deployed and reaching the NAS since 2026-11-11, TV not installed)

When friends are over, the living room TV shows the official music video for the
song Sonos is playing, muted, as a new stop in the Framed backdrop cycle next to
Mixtape. Picking the backdrop is the switch. The hub does the matching
(yt-dlp search, official video or nothing, Sonos duration as the gate), streams
the first play within seconds while it saves a 720p file with audio to
`\\MissionControl\Media\Music Videos TV` (100 GB cap, least recently played
evicted, an `overrides\` folder that always wins), prefetches the next track on
Spotify queues, and gets a Videos page on the dashboard (collection, Re-match,
paste a link, per-favorite Yes/No, yt-dlp health). On the TV: seek once to the
Sonos position then free-run, hold the last frame when a video runs short, snow
or a test pattern with the art on a miss, a long press on the center button to
mark a video wrong, and a revert to the previous backdrop after an hour of
silence. The same round prunes the cycle to Drift, Smoke, Marble, Mixtape plus
Music Videos (removed values load as Smoke, Smoke becomes the default). Phase 1
is the engine with a plain look; phase 2 is a nostalgic TV skin (CRT, VHS,
scrambled cable, test pattern) explored with ChatGPT renders first. Setup gate:
the hub service must run under Justin's account to write to the NAS. Full design,
contract, states, scoring and the ChatGPT prompt: `docs/designs/music-videos.md`
(v1.3). **Phase 1 built 2026-10-16** (Fable lead, five Sonnet workers): the hub
resolver with its 134 tests, the stream proxy, the dashboard card, the TV
backdrop with all six states checked in the simulator against a stub hub, the
pruning, and `setup-videos.ps1`. The spike proved stream-first (a proxied
video-only 720p mp4 plays and seeks in AVFoundation). Waiting on Justin: run
the setup script on the NUC and switch the service account so the hub can
write to the NAS, then install the TV build and try a real long press, which
the simulator cannot send. Found on the way: `RootView`'s `morningTick` timer
never fires because the 1 Hz clock rebuilds the view and restarts the
publisher, so the Today morning auto-show has been dead code; the videos
revert uses a `.task` loop instead (BACKLOG item under Apple TV).


### Sonos and /api/state to the hub (BUILT 2026-09-24, see Recently Shipped)

Built on `feature/echo-hub` together with the Echo Show screen; the final
shape is in `docs/designs/echo-show-and-hub.md`. The scoping below is kept
for the record.

Finish the FrameServer migration. Photos moved to the NUC in August; **Sonos and
`/api/state` did not**, so the kitchen Pi is still a single point of failure for
the Apple TV. Proven live on 2026-09-22: with the Pi down the TV kept photos and
weather but silently lost music and the morning countdown, and finding out why
took a /22 port sweep. Full scope, risks, ordering and effort:
`docs/designs/sonos-and-state-to-the-hub.md`.

Shape: run `node-sonos-http-api` on the NUC under nssm (Node 24 and nssm are
already there), proxy it from FrameServer at `/api/sonos/*`, move `/api/state`
to the hub with a byte-identical response shape, then delete `AppConfig.piBase`
from the tvOS app. Gate everything on the NUC's zone list matching the Pi's,
because SSDP multicast discovery on Windows is the one part that can fail for
environmental reasons.

**Decided 2026-09-22: the kitchen moves to the NUC's Sonos API too.** One
service in the house, not two. Accepted cost: a NUC outage will take the
kitchen's music as well as its photos. Fallback is a one-line settings change
back to `localhost:5005`, which is why the Pi's service stays installed for a
week.

Known trap for the rollout: the hub already stores
`sonos.apiBase: "http://localhost:5005"` for the kitchen, and a stored value
beats a new default, so changing the default alone will silently do nothing.
Same class of failure as the 2026-09-04 CORS bug.

Second-order find while scoping: shared settings also ride `/api/state`, so a
cold TV launch with the Pi down falls back to the built-in `SchoolSettings`
defaults (7:42 / 7:32) while the hub holds the real values (7:38 / 7:28). A
restarted TV would show a countdown four minutes late, silently.

### Today, second layout (BUILT 2026-09-04, in review)

Built overnight as THREE selectable layouts, not one: **Board** (dark bento
grid), **Briefing** (cream paper, serif) and **Ambient** (photo-forward with a
quiet HUD), on the kitchen React app, chosen per screen with
`display.todayLayout` (default `framed`, the untouched original). Design and
architecture: `docs/designs/today-layouts.md`. Review shots and the morning
checklist: `_review/today-layouts/README.md`. Merged into `feature/echo-hub`
and deployed with it on 2026-09-24, so every web screen can pick them (not
merged to `main`). Since then the Board is drawn from a layout spec and can be
tuned in the layout editor, and two more layouts joined: the Entry board and
the Flip clock (`today-layouts.md`). Since 2026-09-27 a swipe on a touch
screen's Today moves to the next or previous layout and keeps it
(`today-layouts.md`, "Swiping between layouts"; on the Echos now, on the
kitchen with its next deploy).

Still open from the original topic: which layout (if any) gets the Apple TV
port; auto-select by time of day (Framed inside the school window, a layout
after); the house name on Briefing as a setting. The focus-model question is
moot on the kitchen (touch) and waits for the TV port.

Reminder that outlives the old topic here: **if a second photo frame comes up,
move the photo build to the NAS** - Decisions Log 2026-06-09.

---

## Backlog

### Kitchen Pi screen (React web app)

The app is largely complete: Today, Photos slideshow, Music / Now Playing with the
Jukebox station picker, full Settings, Sonos transport, weather, Immich photos,
the morning departure timer, and school-schedule awareness are all shipped.
Remaining:

- **Hardware backlight dimming (DDC/CI)** (TODO, ready to build) - replace the
  night-mode CSS black overlay with a real backlight dim over HDMI via `ddcutil`
  (`setvcp 10`). Feasibility confirmed on the panel 2026-06-22: it answers DDC/CI
  (Realtek, VCP 2.2, bus `/dev/i2c-13`) and the Pi 5 `setvcp` bug does not affect
  it. DDC stays primary, the overlay becomes the fallback + guaranteed-black "off"
  layer, so any failure degrades to today's behavior. Touch-to-wake survives
  because DDC never disables the output. Full plan + guardrails:
  `docs/designs/hardware-brightness-ddc.md`. Prereq `ddcutil` already installed on
  the Pi.
- **Frame cabling / HDMI connector** (RESOLVED 2026-09-10) - the FPV FPC ribbon
  won. `B01M8HDX8Z` mini HDMI 90 degree up head at the panel plus `B0GZHT6LML`
  bare 20-pin 0.5 mm ribbon at 10 cm, micro head at the Pi. Confirmed working on
  the kitchen frame. Short ribbon was the deciding variable. Rigid right-angle
  adapters (Option B) failed on geometry twice and are closed. Reference build
  for every frame in the house: `docs/designs/frame-cabling-hdmi.md` v2.0.
- **Kitchen frame build, Michaels Ashland shadow box** (IN PROGRESS 2026-10-24) -
  glass broken out; liner opening 15 7/8 x 11 3/4 in, groove 5.45 mm deep,
  1.5 in usable depth. The mat is a printed bezel (six bars, tongue in the old
  glass groove, 45 degree window bevel, printed face down on the textured
  plate) and the panel sits in a printed carrier (two halves, Pi bosses on the
  back, cooler through a window in the backing into the cleat gap). Generator:
  `scripts/frame/frame_parts.py` (manifold3d), STLs in `_review/frame-parts/`.
  Measured so far: groove gap 1.91 mm, panel 13.68 mm thick, ports on the right
  edge, low. Still assumed: active area, panel width and height. Power: replace the
  outlet with a Leviton T5636 (two USB-C PD ports, 30 W each) and sleeve two
  USB-C cables as one cord; no wall wart. Decided 2026-10-24. Hardware ordered
  2026-10-26 (CC1P6-W outlet on backorder, aluminium Z-bar cleat plus 3/4 in wood
  spacer rails for the cooler gap; no grommet, no right-angle cables). Build guide and
  animated assembly: `_review/frame-build-guide.html`, `_review/frame-assembly.html`
  (transient; regenerate the parts with the script if `_review/` is cleared).
- **Front door frame build** (TODO, parts ordered 2026-09-10) - third screen,
  same EVICIV B0CYLTZSWD panel as the kitchen. **Ordered:** `B0CYLTZSWD` panel,
  `B0DFMNHL62` Vemico Pi 5 8GB kit, `B01787RBUO` JSER micro-to-mini FPC kit (both
  heads, down bend), `B0C36MCW9N` CY micro head 90 degree up, `B0GZHSJBGB` ribbon
  (length unconfirmed, adjacent ASIN to the 10 cm `B0GZHT6LML` used on the
  kitchen). Panel power comes from the outlet USB port, same as the kitchen, so no
  charger was bought.
  **Still missing, in priority order:**
  1. **microSD card.** `B0DFMNHL62` is board plus active cooler plus 27W PSU only,
     no card, no case, no reader. Hard blocker: the Pi cannot boot. High-endurance
     recommended (`B09W9XYQCQ`), and a USB card reader too if the Mac has no slot.
  2. **Mini HDMI head in the UP bend.** The kitchen works on mini-up
     (`B01M8HDX8Z`). `B01787RBUO` ships both heads in the DOWN bend only, so if the
     front door panel mounts like the kitchen there is no correct panel-end head in
     this order. Micro is covered in both bends.
  3. **Right-angle USB cables** for touch and panel power. The panel ships straight
     cables which work electrically but are now the thickest parts in the frame and
     set minimum depth.
  Confirm the `B0GZHSJBGB` ribbon length on the order: anything 20 cm or over
  should be swapped for 5 to 10 cm, since length was the deciding variable.
  Orientation still undecided. The ribbon does not care, but the React app assumes
  1920x1080 landscape throughout: the slideshow portrait-pairing logic, the Today
  layouts and the mat are all laid out to landscape coordinates, so a portrait
  front door screen is a real front-end project, not a config flag. Rotation itself
  is `wlr-randr --transform 90` plus checking touch rotates with the output.
  Software otherwise near free: point the kiosk at the hub with `?device=front-door`
  and it self-seeds. One code prerequisite: `deploy.sh` hardcodes
  `PI_HOST=pi@smartdisplay.local` and needs a second target.
- **Run "let's triage place corrections"** - to take care of the queue of places that I have marked on the kitchen display that need geo data updated. After running triage, save file, and move it to "inbox" to be processed. (KEEP THIS HERE.. DO NOT MARK COMPLETE)
- **Custom-label city/state suffix** (DECISION) - extend the away-from-home
  "City, ST" suffix to custom labels too, so out-of-metro custom places (e.g.
  "Mark & Kim's - AZ") get it automatically. Today only POIs + the geographic
  fallback get the suffix; custom labels are typed by hand.
- **Google Calendar / agenda** (SHIPPED 2026-09-24 in the Entry board) -
  Google Calendar through a service account on the hub (`GET /api/calendar`,
  no OAuth), with the agenda and the countdown tiles on the Entry board. The
  kitchen gets it by choosing the Entry board as its Today layout; the TV
  mirror stays under Cross-cutting themes. Design:
  `docs/designs/entry-board.md`.
- **Today "what to wear"** (SHIPPED 2026-09-24 in the Entry board) - the rule
  (`views/TodayLayouts/lib/wear.js`) came with the Today layouts on
  2026-09-04 and sits on the Entry board and the Board; Framed Today does not
  show it.
- **Music auto-interrupt** (DECISION) - Sonos playback auto-switches to Now
  Playing (from Photos, not Today). Open: from which views, and what happens when
  music stops. Shared with the TV "auto-show Now Playing" item.
- **Doorbell ring to Camera view** (TODO, BLOCKED) - requires Home Assistant.
- **Presence / light-level dimming** (TODO, BLOCKED) - via Home Assistant; today
  brightness is time-based only.
- **Security hardening** (TODO) - noted as a future enhancement in the spec.
- **Cleanup** (POLISH) - remove the dead `ComingSoonView`; confirm/add touch-swipe
  photo gestures (programmatic nav exists, gestures unverified).
- **Voice assistant visual feedback** (TODO, down the road) - if a voice
  assistant gets added to Home Assistant, the kitchen display shows its visual
  feedback (timers, shopping-list additions, etc.). Goal: retire the Alexas,
  at least in the kitchen.
- **Smart-crop (face) feedback loop** (TODO) - like the geolocation
  corrections: when the face-aware crop gets it wrong, mark the photo on the
  display so it queues for fixing later (and so we learn why it was wrong).
- **Today layouts, review nits** (POLISH, from the 2026-09-04 build) - Board's
  Forecast tile has dead vertical space in its 3-row cell; the weather SVGs
  were drawn for a dark panel so the sun disc reads as a black dot on
  Briefing's cream (needs a light-safe icon set or a filter); Board has no
  lunch / activities tile (seven panels is what a 12x6 grid fits at 1280x800);
  Briefing's `HOUSE_NAME` is a constant that wants a setting; check whether
  this Fraunces cut honours `oldstyle-nums`. Full list in
  `_review/today-layouts/README.md`.
- **Today layout auto-select by time** (DECISION) - Framed inside the school
  window, the chosen layout the rest of the day, using the existing schedule
  watchers in `AppShell.jsx`. Or leave it manual per screen.
- **Kitchen: display art fun facts** (TODO) - the TV side shipped 2026-06-10
  (rotating fact bottom-center on the mat, "Art Facts" toggle); the facts
  already ride the manifest's `art.facts`, so the kitchen needs only a
  display slot (caption pill extension or a separate lower line).
- **Mixtape on the Pi: physical controls** (DESIGN, after the TV ships) - port
  the Mixtape cassette deck (see Active design topics) to the kitchen as its own,
  touch-first experience, not a copy of the TV. Ideas from 2026-09-23, not yet
  decisions: **eject opens the station picker** (a shelf of tapes, one per
  Jukebox station; picking one inserts it), **fast-forward / rewind keys skip
  tracks** (hold to seek?), play / pause / stop keys are the real transport,
  maybe a volume knob. Same assets and `mixtape-manifest.json` as the TV; a
  React renderer. Design: `docs/designs/mixtape.md`, "Phase 2: the kitchen Pi".

### Apple TV / Frame TV app

- **Aquarium overnight follow-ups** (TODO, from the 2026-11-20 build and its
  evening round on `feature/aquarium-music`; detail in
  `_review/aquarium-overnight/reports/`)
  - Still open after the album round (2026-11-22/23, 508dcad; sweeps 12 and 13; reports `tongs.md`, `album-look.md`, `album-fish.md`):
    - Frame rate on the TV: 508dcad was installed on the Living Room TV on 2026-11-23 (and 556b085 earlier that day); both times the Apple TV was asleep, so the app was not launched and the frame rate was not measured. No build after 968ca91 has a frame rate measured on the TV; the fish pass's full-mesh switch (`-debug.aqFishFull`) adds up to about 27 k triangles and about 11 MB of texture memory per species, for ten species. Needs the TV on and showing the Apple TV input.
    - The album above the waterline still reads as a separate slab over the light bar and, once the jaws leave the frame, as held by nothing. Kept by Justin's decision on the waterline (2026-11-22); the exposure on the way out is now about 0.4 s.
    - The new album arrives with no visible holder and is called too fast for a card in water. Both reviewers' top suggestion: the tongs bring it in. Not started.
    - Bright Water: 1 of 17 exits still falls back to the invisible pull, from the stone under the driftwood arch (the 13 cm jaws have no room under the wood; round 2's 3 cm pads took that pose). The stone is now a last-choice spot.
    - Re-planning away from a large fish can delay the new album by up to 12 s; the tongs can appear up to 3.5 s after the song starts while they plan.
    - Faint contact shadow under the leaning album; no sag in a hanging album; a flat-lying album and a back-first entry have not been seen on screen since the changes.
    - Night Reef: the lionfish was still inside a resting album once in ten song changes before the last planner fix (8 frames, one event); none in the 12 album episodes of a run after it.
    - Outside reviewers now rank fish material and motion (matte, rigid bodies, stiff fins) as the next biggest thing after the album.
  - Still open after the fish pass (2026-11-21 evening, d49fd1c; sweeps 7 to 11):
    - Picture quality at tier 5: stair-stepped and "pixel noise" edges on fins, plants and rock, named in every review; the price of the 30 fps preset (900p, MSAA 2x).
    - Night Reef's look: corals "glow as if lit from inside", it "does not look like night", the yellow tang reads olive under the blue light. Justin's decision, asked several times.
    - Yellow tang 3 (brass-olive, a toy eye); mandarins 4.
    - Silver dollars: no visible scales or flash; the anal fin "hangs like a flap". Their bright flat silver fix is not re-reviewed.
    - Angelfish edge-on is a paper-thin sliver and its fins lack rays; clown loach fins are flat pink tabs.
    - Pleco reads grey when it leaves the wood and sits nose-up in the plants; the betta still hangs still for long stretches; a falling album or the net still shoves fish hard.
    - Night Reef has no marine shrimp, crab or other small animal besides the snail; the starfish appears in about 30 percent of layouts.
    - Not verified: Coral Reef's mandarins (they share the new behaviour); the crayfish with the album landing directly on it; a glass knock with the new shrimp; any fix made after sweeps 10 and 11 (silver dollars, lionfish, shrimp, crayfish, angelfish fins), checked by the lead from crops only.
  - Still open after the fifth and sixth outside reviews (2026-11-21, Bright Water, 9c34bba):
    - Silver dollar: the flank reads as matte grey, not mirror silver; single scales do not show at 1080p; fin edges are ragged; the turn flash is a brief brightening only.
    - Archer fish: one folds into a sharp kink in a hairpin turn (sweep 6, 33.5 s); the pectoral fins read flat white. Done in the fish pass (turn-radius limit, bend cap, pectoral fix).
    - Betta: no visible eye; parks near the top of the album card for long stretches; a one-frame pink-white highlight (sweep 6, 33.8 s). Done in the fish pass (remade as a generated model, no longer parks at the card); it still hangs still for long stretches (above).
    - Gourami pair: sit stacked in nearly the same pose and hold still for long stretches. Done in the fish pass (feelers visible, idle motion, the pair kept apart).
    - Clown loach: tail showed through the front of the album card (sweep 6, 41.5 s).
    - Angelfish: at the back of their range they read blue-grey from the water haze; "glassy edge-on" and "hang motionless" from sweep 5 were not looked at. The "ghost" look and the motionless hover are done in the fish pass; edge-on it is still a paper-thin sliver (above).
    - Sweep 5 called the tank crowded ("like a fish store display"). Not changed: Justin likes a full tank; his call.
    - Edges are stair-stepped at tier 5 (the price of the locked 30 fps preset).
  - Still open after the fourth outside review (2026-11-21, Bright Water):
    - Archerfish hold a nose-to-tail line at the surface for whole clips.
    - A gourami hangs in front of the trunk for 9 s.
    - Ram spangles do not show (the 512 TV texture is too coarse).
    - Rams not reviewed again since the `paleFish` fix (the angelfish were: 3 in sweep 5, 6 in sweep 6).
  - Still open after the third outside review (2026-11-20 evening):
    - A white fringe round the puffer's outline.
    - Plants look sliced off at the card's edge.
    - Night Reef corals glow like neon and the sea fans read as flat plastic: a look decision for Justin, who liked the dark glowing tank.
  - Bright Water:
    - Arowana, off the roster since the evening round: no lower jaw, a stump for a tail, stuck under the two-piece arch; replaced by Justin's 2026-11-20 picks. A proper one needs the generated-model pipeline.
    - Silver dollars: done 2026-11-21 through the generated-model pipeline (a shoal of five on the roster, 9c34bba); the painted discus-body skin is deleted. Their open faults are listed under the fifth and sixth reviews above.
    - Arch: the right piece's tip runs near the waterline (about 66 of 73 cm).
    - Mangrove shares layout D, so its wood changed too; not shot.
    - Third anemone not seen (probably behind the album).
    - The album sleeve looks flat and milky under the grade.
    - "More bubbles in the tank" (Justin's note) still open: two air stone tries were reverted (the album hid the column at the first spot, the back vallisneria at the back left); needs a spot in open water toward the front and a denser stream. The chest's own burst on opening is done.
  - Cardinal Stream:
    - Stingray, on no roster: reads as a brown patch from the couch; needs more contrast or size, a faster glide, and a free area that excludes the grass tufts (they show through the disc); the glass climb's face turn still spins on the spot.
    - The lower wood trunk is always behind the album; capstone top still blotchy at a grazing angle.
  - Night Reef:
    - Cuttlefish off the roster: reads as a grey blob at TV distance (Justin chose it as a hero).
    - Chromis off the roster: the shared skin shader lights blue-green pixels as a neon stripe; they also school loosely and sit on the host crown.
    - Moray: no clear still of its head out of the den; the left den mouth is mostly hidden by front rock; breathing, tracking and withdraw unverified.
    - Reef shark off the roster: a 50 cm shark does not fit the 20 to 28 cm of open water in front of the reef, where the album lands; new steering on `aqm/shark` 1857382 is unmerged. A shark that fits (a small bottom-resting kind) is for a later round.
    - Lionfish: pale vertical strip under the chin, cause not found.
    - Urchin sits on the ledge where the lionfish often hovers in front of it.
    - Left-ledge pink bubble tip still reads a little like a cup.
    - Blue tang: host keep-out checked in one frame only; tail wedge sits slightly low; grazing, lionfish stalk tilt and night sleep not seen.
    - Clownfish colour under actinic: check on the TV.
    - Sand glints never seen; rubble barely visible.
  - Album exit:
    - The tongs are the default exit since 2026-11-22 (album round, above, lists what is open). The big net is not delivered and stays selectable in Settings; Justin chose the tongs over a third try at the net, so a real net is not planned.
    - The net cloth colour cap and the new from-behind visit have never run on screen.
    - `--sleeve-check` not run after the new rock, wood and gravel.
    - The equipment bubbler's `releaseBurst` is unused now and drops bursts silently when full.
  - Performance on the Apple TV:
    - 60 fps out of reach: with every switch off, about 34 fps (Night Reef, Bright Water) and 25 (Cardinal Stream); a base load of roughly 29 and 40 ms at 1080p that no switch reaches, and not fill (resolution alone changes nothing).
    - 968ca91 (tier 5, 900p, 512 caustics, plants 0.5, stones on the front 13 cm, installed 04:48) held 30.0 fps in Cardinal Stream and Bright Water with album exits; Night Reef not re-run at tier 5 (held 30.0 pinned at tier 2).
    - Re-measure the latest build on the TV. 9c34bba (the silver dollars' 1024 atlas) was installed on 2026-11-21 but not measured: the Apple TV was asleep and, once woken through Home Assistant, the app drew no frames (the television was probably on another input). 556b085 and then 508dcad (the album round, which holds the fish pass's ten species at full mesh level) were installed on 2026-11-23 and not launched or measured: the Apple TV was asleep both times.
    - Find what Bright Water costs at tiers 4 and 2 so the full fish population can come back on the TV (Justin: the fish were too sparse).
    - Find what in the gravel stones costs frames beyond 13 cm (vertex load, or the shadow and mirror passes) and push the reach back toward 40 cm.
    - 1024 caustics do not hold even at tier 6 (25.8 to 29.2 fps); find why.
    - A Metal frame capture on the TV for the road to 60 fps.
    - Unmeasured costs: gravel stones (about 0.9 M triangles, 22 MB), live rock plus host (about 214k triangles), chest (about 60k), fixture, SSAO and depth of field.
  - Fish:
    - Clown loach rest on its side never seen; the glass dance always cut short.
    - Pleco: small speed dip at touch-down; crayfish walking on open sand not re-filmed.
    - Gourami and puffer exits use a default 3.5 cm door radius.
    - The simulator governor sheds schools (shots used `AQ_SHED=0`); check on the TV.
  - Rendering:
    - Camera lookup table off (`AQ_GRADE_LUT`); the sRGB fix is untested.
    - Suspended particles: higher count only, no depth shading.
    - Shadow softness about half on the 4096 map.
    - Chest bubble refraction bends a procedural surround, not the real frame; the lower bubble tier not shot.
    - The LED fixture shows only in the top 2 to 3 percent of the picture; a TV that overscans may crop it.
    - Nothing seen at native 4K (the simulator renders 1080p); thermometer fixed at 78 F.
    - Long-spined urchin also appears in both freshwater tanks: done 2026-11-21, urchins and the anemone are out of Bright Water and Cardinal Stream (`AQ_FRESH_REEF=1` restores them).
  - Harness and code:
    - A `-Onone` Debug build overflows the stack (`AquariumFishSchool.hideIntent`); harness builds use Debug with `-O`, device builds Release.
    - No hook for a fixed seed or scene time; the seed changes at midnight; the app's stdout is not captured in the simulator.
    - Dead name checks for the removed tanks (`floatingPlants`, `livingDecor`, canopy and moon disc); harmless.
- **Music Videos backdrop + backdrop pruning** (DESIGN, decided 2026-10-16,
  waits on Justin's OK to build) - see Active design topics and
  `docs/designs/music-videos.md`. Phase 1 starts with the NAS service-account
  setup and the AVPlayer stream spike.
- **Music Videos follow-ups from the first evening** (TODO, 2026-11-11: twelve
  songs, ten matched and saved, two missed) - (1) still-image uploads: "King
  of Spain" and "Guilty Filthy Soul" matched the artist's own channel but the
  files are about 4 MB for three and a half minutes, which is a cover held on
  screen, not a video; after a download, measure the video bitrate (ffprobe)
  and treat anything under about 300 kbps as a miss. (2) Label channels: the
  real "Your Easy Lovin' Ain't Pleasin' Nothin'" video is on Stones Throw
  with a plain title and scores 31.6, under the floor of 40, next to fan
  re-uploads at 28 to 30; nothing in a flat search says a channel is a label,
  so today this is a dashboard Pick. An allow-list of label channels on the
  dashboard would fix it. (3) A live session can win when its title does not
  say "live" ("MoneyGrabber (12 of 15)", Live from Daryl's House, on the
  band's channel); the long press is the fix. Fixed the same day: "&" and
  "and" now match in titles (Miike Snow, "Black & Blue" against the artist's
  "Black and Blue"), and remixes are rejected unless Sonos is playing one.
- **`morningTick` never fires** (BUG, found 2026-10-16) - `RootView` is rebuilt
  every second by the 1 Hz clock, which restarts the Timer publisher before it
  can tick, so the Today morning auto-show it drives never happens. The Music
  Videos revert sidestepped it with a `.task` loop; move the morning check to
  the same loop or hoist the timer out of the rebuilt view.
- **Mixtape follow-ups** (POLISH) - clip the label to the real paper outline
  (the chamfered Memorex shows a square art corner); ballpoint pressure
  variation on the handwritten fallback; verify the Siri Remote key press,
  volume knob and frame rate on the real TV. Hub rims, door edge, spindles and
  the counter shipped 2026-10-16. The brand-header idea is dropped (the brand
  lives on the shell).
- **Mixtape delight round** (TODO, Justin's pick from the 2026-10-16 list):
  Side B flip at an album's midpoint; a growing handwritten tracklist on the
  radio tape; easter-egg tapes for specific artists or seasons; rewind on
  previous-track; night dimming of the lamps and meters with the auto-dim
  curve; idle behaviour for a long-empty well.

Phase 1 shipped (per-view mats, Framed Now Playing, Today mat, linear nav, smooth
progress bar). Remaining:

- **TV catch-ups** (TODO, listed 2026-09-25) - the Apple TV has fallen behind
  the web screens: no build stamp, no data freshness stamps, no pixel shift
  (each "TV TODO" under Shared / infrastructure), no "Display server
  unreachable" hint (below), and it sends no heartbeat to the hub's health
  module. One pass to bring it level.
- **Port a Today layout to tvOS** (TODO, after Justin picks one) - React
  first was the plan; port the winner, not all three. `tvos/Sources/TodayView.swift`
  is the current Framed Today; the panel/composition split in
  `docs/designs/today-layouts.md` is the shape to mirror.
- **"Display server unreachable" indicator** (TODO) - the TV swallows all
  manifest/photo fetch errors silently (`fetchJSON` in `AppModel.swift` returns
  nil on any failure), so a down/offline Pi looks identical to "no albums":
  Settings shows "Photo albums: 0 of 0" and the slideshow goes black with no
  hint why (diagnosed live 2026-08-12, Pi off the network). Add a small hint in
  Settings (e.g. "Display server unreachable" on the Photo albums row, or a
  status row showing last successful manifest fetch) so the next occurrence is
  diagnosable from the couch. See **Data freshness stamps** under Shared /
  infrastructure - the general form of this fix.
- **Cold-threshold (35F) Settings row** (TODO) - currently hard-coded; expose as a
  TV-local setting.
- **App name + Brand Assets** (IN PROGRESS) - the **app icon is done**
  (2026-06-12): a layered **wood-frame** parallax icon (back wood frame ->
  art canvas -> inner shadow -> off-white mat -> front bevel) wired into
  `Resources/Assets.xcassets/App Icon & Top Shelf Image.brandassets`, both
  the App Store (1280x768) and Home Screen (400x240/800x480) stacks. Source
  PNGs in `_inbox/tvos_layered_app_icon_wood_frame_assets` (3-layer set: wood
  frame -> artwork -> mat). tvOS requires the backmost stack layer opaque, so
  the wood-frame layer is flattened over a deep-brown (#1E110A) backing at
  build (the frame's transparent corners would otherwise fail actool). Still
  open: **(a)** the app's display name
  (currently "Kitchen Display" - name brainstorm done, not chosen), and
  **(b)** Top Shelf banners (1920x720 + wide 2320x720, needed for App Store
  but not to build/run).
- **Home Assistant auto-launch** (TODO) - school mornings open Today, guests scene
  opens Now Playing. Pursued in a separate session.
- **Launch to Today on school-day mornings** (TODO/VERIFY) - sometimes the TV
  is on Photos in the morning instead of Today (likely the app has been running
  since the prior evening, so the boot picker never re-fires). Needs a
  time-aware re-pick, not just boot-time logic.
- **Dimming phase 2: lux-driven auto** (TODO, BLOCKED on Home Assistant) -
  phase 1 (sunset-anchored auto-dim + manual brightness) shipped 2026-06-10.
  When HA + an illuminance sensor exist: HA publishes living-room lux to the
  Pi's `/api/state`, the TV maps lux -> brightness continuously (with
  hysteresis so a lamp doesn't strobe the art); the schedule becomes the
  fallback. The kitchen's blocked presence-dimming item can consume the same
  signal. Code-tuned curve constants (evening 70%, night 45% at 22:30) may
  deserve Settings rows if the defaults prove wrong.
- **Review inset + drop shadows** (POLISH) - mat shadows read a bit too dark
  on the real screen. Nothing major.
- **Favorite-station picker** (TODO, not P0) - pick a Jukebox station from the
  remote on the TV. Open: what the ingress is (the kitchen's station list
  lives in the web app; the Pi serves `/api/state` + Sonos proxy).
- **Auto-show Now Playing when music starts** (DECISION) - the PRD currently
  forbids mid-session auto-switching. Counterpart to the kitchen auto-interrupt.
- **Multi-room Sonos** (TODO) - transport/volume target "Main" only.
- **Playback-reactive backdrop** (TODO) - the Framed music backdrops (Drift /
  Lava / Marble / Ink) flow at full energy while music plays and settle to
  near-still when paused. No beat sync (Sonos exposes no audio analysis) -
  just ease a speed multiplier on the play/pause state the app already polls.
- **Tempo-locked backdrops via a BPM lookup** (DECISION) - upgrade the item
  above from play/pause to real tempo. Theatrium drives its scenes from track
  BPM without listening to the room either (it says so explicitly: no
  microphone); it looks the tempo up from artist plus title, credited to
  GetSongBPM. We already poll artist and title from node-sonos-http-api, so the
  eight Metal backdrops could lock their speed to actual BPM - which is also the
  only thing that would make `bars` honest, since its own code comment in
  `TVSettings.swift` calls it noise-driven. Open before committing: GetSongBPM's
  free tier requires a visible attribution backlink, coverage on obscure tracks
  is patchy, and it needs a per-track cache plus a clean fallback to the current
  fixed speed on a miss.
- **True-black screensaver step** (TODO) - a third rung below the existing
  auto-dim curve: after N hours, true black with a drifting clock, rather than a
  dimmed picture. Theatrium's measured numbers make the case - on a 65" OLED
  their dashboard draws 65W, the *dimmed* dashboard 60W, and the screensaver
  58W, against a ~58W floor for the panel electronics with no picture. Dimming a
  lit screen saves almost nothing; going black is the whole win. The Frame TV is
  QLED so the burn-in half matters less, but the power half still holds.
- **Live school-morning verification** (VERIFY) - weather-aware walk/drive default
  + timer mirroring are unit-tested but not confirmed on a real morning.
- **Polish** (POLISH) - tune Framed handwritten metadata size/placement on the real
  screen; gradient-fill alternative to the blurred Framed background.
- **Per-piece crop focus for the TV's Crop mode** (TODO, small, future; Justin's
  idea from the winter-2026 art round, 2026-12-04) - the art view's Crop mode
  ("Fill" and "Fill + Music" in the app) fills the mat opening by cropping
  around the canvas centre (`ArtStage` in `tvos/Sources/PhotosView.swift`), and
  the centre is not always the best part of a piece. Justin may want help
  choosing a better focus per piece. Shape: an optional focus point in
  `art-metadata.json` (for example `cropFocus: {x, y}` as fractions of the
  canvas), sitting beside the existing fields the way `themeAlbums` does; the
  build passes it through in the manifest's `art` object and `ArtStage`
  anchors the Fill crop on it, centre when absent. Choosing the points could
  reuse the review sheet's Crop previews. Related: **Per-photo display
  override** under Shared / infrastructure. Worth knowing: the build caps art
  at a 3840 px long edge (`ART_MAX_EDGE` in `build-photo-manifest.mjs`), so a
  portrait piece in Crop is upscaled on the TV whatever the master's size.

### Shared / infrastructure

- **Update `immich-go` for Immich v3** (TODO, from 2026-11-17) - the NAS
  runs Immich v3.4.1 since 2026-11-17, and v3 removed the `deviceId` /
  `deviceAssetId` upload fields that older clients send. The copy used for
  Google Takeout imports was v0.31.0 and is no longer at `~/Downloads/immich-go`
  anyway. Before the next import (Recurring Task 1), install the newest
  release and dry-run it against the server.
- **Sonos write hardening** (parts 2 and 3 BUILT 2026-10-29, committed and the watchdog DEPLOYED to the hub 2026-11-11; part 1 waits on Justin) -
  three parts: (1) Justin: a DHCP reservation on the router for the Family
  Room Playbar, `94:9F:3E:61:11:84`, so its address stops changing; (2) the
  card aborts volume, join and leave requests client-side after about 3 s so
  one stuck player cannot fill the browser's connection pool and stall the
  zones poll (`useSonosActions` sendRaw, `AbortController`); (3) a watchdog
  on the hub that restarts `SmartDisplaySonosAPI` when the Sonos log shows
  sustained `ETIMEDOUT` to one player, or a nightly restart as the cheap
  version.
- **Lock the kitchen Pi to localhost after the soak** (TODO, from 2026-10-01) -
  the Pi's legacy routes (`/api/state`, `/api/flags`, `/api/lunch`,
  `/api/schoolcal`, `/api/sonos`) and its `node-sonos-http-api` service stayed
  up for a rollback week after 2026-09-24. After a clean week: delete the
  routes listed in the TODO at the top of `pi/kiosk-server.py`, flip `BIND`'s
  default to `127.0.0.1` (and the fallback in `pi/kiosk-restart.sh`), disable
  `sonos-http-api.service` on the Pi, redeploy with `./deploy.sh pi`. Check
  `/tmp/kiosk-server.log` on the Pi first: nothing but the Mac should have
  called those routes since the TV rebuild.
- **Echo Shows: first run on each device** (VERIFY, Justin) - see STATUS
  "Waiting on Me". Three now: `family-room-echo` (Echo Show 10, 1280x800),
  `echo-show15` (Echo Show 15, 1920x1080, landscape) and `echo-show5-office`
  (Echo Show 5, 960x480). All three poll the hub (seen 2026-09-25), but each
  reports a viewport 100 px shorter than its panel (1280x700, 1920x980,
  960x380), which reads as Silk's toolbar still showing (fullscreen not on).
  Still to confirm on the devices: fullscreen after a tap, does the
  one-minute audio reload keep Silk off the Alexa home screen overnight, does
  the night clock drift, does the chip hide.
- **Echo Show 15 in portrait** (TODO, later) - the panel rotates, but the app
  assumes 1920x1080 landscape throughout (slideshow portrait pairing, the
  Today layouts, the mat). Same project as the portrait front-door screen:
  a real front-end layout, not a config flag. Landscape only for now
  (decided 2026-09-24).
- **Kitchen Pi is underpowered** (TODO, URGENT, do this first) - the Pi 5 runs
  off a USB-A port built into a wall outlet. USB-A cannot negotiate USB-C PD and
  tops out near 5V/2.4A (12W); a Pi 5 wants 5V/5A (27W). Measured 2026-09-22,
  seven minutes after a reset: `throttled=0x50000` (bit 16 undervoltage has
  occurred, bit 18 throttling has occurred) with four `Undervoltage detected!`
  kernel events in the first 50 seconds of boot. **Corrected 2026-09-25: the
  dips are not only inrush.** The kernel's `Undervoltage detected!` count for
  this boot (up since 2026-09-22) read 153 at 23:50 on 2026-09-24 and 201 at
  08:42 on 2026-09-25: dips of about 2 s, 5 to 11 an hour during the day and
  roughly 6 an hour overnight. The supply sags under normal load, all the
  time. The dashboard's Power line shows it live
  since 2026-09-25 (amber, "Undervoltage since boot"). `EXT5V_V` reads 5.03V
  once idle, so the supply is marginal rather than dead, which is exactly the
  profile that hangs a screen unattended and reads as a software fault. The
  likely cause of the 2026-09-22 outage. Fix: the official Raspberry Pi 27W
  USB-C PD supply into a real AC socket. Nothing is wrong with the SD card (no
  I/O errors, no ext4 journal replay) or the Pi itself. **Corrected 2026-10-22: the
  dips do destroy files.** The kitchen went off Wi-Fi on 2026-10-20 and stayed
  dark until found on 2026-10-21: a 17 s boot at 15:04 lost power while
  NetworkManager was rewriting its connection files, and both
  `/etc/netplan/90-NM-*.yaml` came back zero bytes (classic ext4 truncation on
  power loss), so the Pi booted with no Wi-Fi profile and no way to say so.
  Fixed over a temporary Ethernet cable on 2026-10-22: the `journey24`
  connection rebuilt with nmcli from the cloud-init
  `/boot/firmware/network-config`, now a keyfile in
  `/etc/NetworkManager/system-connections/`. A plug-in USB-A charger in
  place of the outlet port did not help (7 dips in the first 8 minutes).
  **Built the same day:** `pi/wifi-selfheal.sh` + `wifi-selfheal.service`
  (installed and enabled by `deploy.sh pi`) run at every boot after
  NetworkManager: zero-byte connection files go to
  `/home/pi/wifi-selfheal-backup/`, and if no Wi-Fi profile is left the
  script rebuilds it from `/boot/firmware/network-config` and brings it up.
  Tested on the Pi on 2026-10-22 by deleting the profile: healed and back on
  Wi-Fi in 5 s. Each boot logs one line (`journalctl -b -t wifi-selfheal`).
  The power supply is still the real fix; this only closes one failure mode. **Check the total budget
  on that outlet:** per the front door entry below, the EVICIV panel is also
  powered from an outlet USB port, and a dual-USB outlet typically shares one
  2.4A budget across both ports. A Pi 5 alone wants more than the whole outlet
  can give, so the panel should keep the USB port and the Pi should get its own
  27W charger, not the other way round.
- **Kitchen Pi strands itself off Wi-Fi after a failed handshake** (BUILT and
  DEPLOYED 2026-11-13; the eero's WPA3 setting waits on Justin) - not a power
  problem this time (no undervoltage on any recent boot, the Wi-Fi profile
  intact). At 03:06 on 2026-11-13 the eero restarted: it kicked the Pi and
  every radio refused it for about 90 s. NetworkManager read that as a wrong
  password, asked for a new one, found nobody to ask and failed the profile
  with reason `no-secrets`, which blocks autoconnect until someone activates
  the profile by hand (`connection.autoconnect-retries 0` does not cover it).
  The Pi made no attempt for four hours. A restart at 07:24 did not help: the
  first handshake of that boot failed with `RSNXE mismatch` (the network
  advertises mixed WPA2/WPA3; the beacon carries an RSNXE the handshake does
  not) and NetworkManager gave up the same way two minutes in. Justin's
  restart at about 08:27 hit the same mismatch and got through on the retry
  3 s later. The mismatch is new since 03:06 (none in the 208 connections
  logged before it, one on each boot since), so an eero firmware update is the
  likely cause; nothing on the Pi can switch that check off. The Pi roams
  between eero radios many times a day (192 connections in the boot of
  2026-11-09 to 12) and each one is a handshake that can end this way.
  **Built:** `pi/wifi-watchdog.sh` + `wifi-watchdog.service` +
  `wifi-watchdog.timer` (installed and enabled by `deploy.sh pi`). Once a
  minute: connected, nothing; not connected for two checks in a row,
  `nmcli connection up` the Wi-Fi profile, again every minute until it works;
  the radio off and on before every fifth attempt; no profile at all, hand
  over to `wifi-selfheal.sh`. It never reboots the Pi. Only transitions are
  logged (`journalctl -t wifi-watchdog`, `/home/pi/wifi-watchdog.log`); a
  healthy minute writes nothing. Tests: `pi/test_wifi_watchdog.py` (14, a fake
  `nmcli`), run with `python3 -m unittest discover -s pi`. **Proved on the Pi
  the same morning:** `nmcli device disconnect wlan0` at 09:06:59 (which, like
  the real failure, leaves NetworkManager not retrying); the watchdog saw it
  at 09:07:32, stepped in at 09:08:37 and the Pi was back at 09:09:16, 137 s
  after the drop, 39 s of that the association itself (four refusals first).
  The activation wait was raised from 45 s to 90 s after seeing that.
  **Left:** (1) Justin checks WPA3 in the eero app (STATUS, Waiting on Me).
  (2) The watchdog only knows "NetworkManager says connected"; a link that is
  up but passes no traffic would need a ping of the hub as a second test.
  (3) The dashboard could show the watchdog's heals beside the Power line,
  from one more field in the kiosk heartbeat.
- **Kitchen Pi drops off Wi-Fi every five minutes, roaming to radios that
  refuse it** (FIXED on the Pi 2026-11-14 by pinning the profile to one
  radio; the watchdog change is installed and committed; the eero side waits
  on Justin) - found when the kitchen showed no photos and no Sonos at about
  21:30. The watchdog had been busy all day: 27 heals on 2026-11-14 (2 the day
  before), 139 minutes off the network in total, the longest 938 s, in two
  clusters (before 06:30 and from 18:07 on).
  **Cause:** NetworkManager hands wpa_supplicant `bgscan simple:30:-65:300`
  for any profile that has seen more than one BSSID. The Pi's radio
  (brcmfmac) cannot report signal changes, so with a good signal that is a
  scan every 300 s, and after every scan wpa_supplicant judged the eeros'
  channel 36 radios (gateway `98:ED:7E:13:6E:26`, second eero
  `7C:49:CF:82:CD:86`, both 5180 MHz) better than the radio it was on and
  left a working connection to roam to them. They did not answer: 408
  attempts in that boot's journal, 4 got through. brcmfmac reports every
  failed connect as `status_code=16`, so the eero's real reason is not
  visible from the Pi. The gateway's channel 100 radio (`...:28`, 5500 MHz,
  -57 dBm) and its 2.4 GHz radio (`...:27`) took the Pi whenever they were
  asked. Each failed roam cost about 40 s; when the retries ran long,
  NetworkManager failed the profile with `no-secrets` and the watchdog needed
  one to fifteen minutes. The channel 36 radios are not always like this:
  they held the Pi from 06:40 to 17:47 that day.
  **The evening:** dropped again at 21:27:22; the Pi restarted uncleanly about
  a minute later (Justin or a power dip, not established) and that boot never
  connected (42 of its 46 attempts went to the channel 36 radios, the watchdog
  four attempts in). Justin power-cycled it at about 21:41, it joined at
  21:44 and failed the same roam at 21:49.
  **Fix:** `sudo nmcli connection modify journey24 802-11-wireless.bssid
  98:ED:7E:13:6E:28` at 21:51, then `connection up`. NetworkManager leaves
  `bgscan` out for a pinned profile, so there is no background scan and no
  roam; right for a screen bolted to a wall. Checked in the activation log
  (`bssid` added, no `bgscan`) and by watching past the five-minute mark.
  The pin lives only in the Pi's profile: `deploy.sh` does not set it, and
  `wifi-selfheal.sh` rebuilding the profile would lose it.
  **Watchdog:** a pinned profile has no second choice, so
  `pi/wifi-watchdog.sh` step 6 removes the pin once that radio has refused
  `PIN_GIVEUP` (20) attempts in one outage, about 25 minutes, and logs
  `PIN REMOVED` with the command to pin again. It does not re-pin. Tests: 7
  more in `pi/test_wifi_watchdog.py` (21 there, 38 in `pi/`). Installed on
  the Pi by copying the script only; the app bundle stayed on `5c762f0`.
  **Left:** (1) Justin looks at the eero app for why its channel 36 radios
  refuse the Pi (STATUS, Waiting on Me); the Pi cannot see the reason.
  (2) If the gateway eero is ever replaced, pin to the new radio. (3) The
  boot at 21:41 logged one undervoltage dip six seconds in (`0x50000`); the
  power supply item below still stands.
- **No logs survived the outage** (DONE 2026-09-25, VERIFY at the next reboot) -
  `journalctl --list-boots` showed only the current boot because Raspberry Pi
  OS ships `/usr/lib/systemd/journald.conf.d/40-rpi-volatile-storage.conf`,
  which keeps the journal in RAM whatever `journald.conf` says. Now
  `/etc/systemd/journald.conf.d/60-persistent.conf` (`Storage=persistent`,
  `SystemMaxUse=200M`, `Compress=yes`) wins, applied live overnight
  2026-09-24/25 without a reboot. Proof waits for the next reboot:
  `journalctl --list-boots` should then list two boots. The heartbeat and
  throttle readout from `docs/designs/sonos-and-state-to-the-hub.md` section E
  shipped the same night (Recently Shipped).
- **Kitchen Pi health follow-ups** (TODO, from 2026-09-25) - (1) the kiosk
  server's own log is `/tmp/kiosk-server.log`, lost at every boot: route it to
  the journal from `pi/kiosk-restart.sh`; (2) the hub keeps each screen's
  latest health report in memory only (a hub restart forgets it until the
  next beat, within a minute; the power events are on disk); (3) the journald
  proof above after the next reboot.

- **Data freshness stamps** (SHIPPED 2026-09-04 on the kitchen, TV still TODO) -
  never render a value without its age.
  Theatrium stamps every panel ("as of 12:36 pm" on markets, "just now" on
  traffic, "10 mins ago" on the webcam, relative ages on notifications), which
  makes stale and unreachable visible instead of silent. This is the general
  form of the TV's "Display server unreachable" bug, where a down Pi looks
  identical to "no albums". Needs a `fetchedAt` on every service response, then
  a shared way to render it. Data-layer work, so it improves the views we ship
  today rather than only the panel board.
- **Pixel shift** (SHIPPED 2026-09-04 on the kitchen, default off; TV TODO) -
  nudge the whole rendered view a pixel or two on an
  irregular timer so no element sits on the same pixels for hours. Roughly
  fifteen lines on each surface. Currently we have no burn-in mitigation of any
  kind; it matters little while every view drifts, and becomes a **prerequisite**
  the moment the static panel board ships (see Active design topics). Irregular
  timing is the point - a fixed interval settles into its own pattern.
- **Build stamp in Settings** (SHIPPED 2026-09-04 on the kitchen; TV TODO) - a
  small version plus build-time line in a
  corner of Settings on each surface (Theatrium shows `v1.6(172) - Aug 10
  08:06`). With a Pi, a TV, a hub and a third screen coming, "which build is
  this screen running" should be answerable from the couch instead of over SSH.
- **Live drive time to school** (TODO) - the morning timer uses fixed
  `drivingDepart` / `walkingDepart` thresholds, so it is wrong on exactly the
  mornings that matter. Theatrium's Traffic and Commute panels draw the route on
  an Apple Maps tile with a traffic-coloured polyline and a "23 min to school"
  readout, and are built on Apple Maps specifically so there is no account and
  no API key - which is the interesting part for us. On tvOS that is MapKit
  directly; the kitchen would need a different source. Data work, so the
  existing timer benefits immediately, ahead of any panel board.
- **Plex second screen follow-ups** (TODO; the view SHIPPED 2026-09-25, see
  Recently Shipped) - (1) test transport control (play, pause, stop, skips,
  captions) once the Apple TV's Plex app advertises as a player (Justin's
  switch, STATUS "Waiting on Me"); (2) a Plex button in the menu pill, to open
  the view by hand; (3) a "New on Plex" panel (recently added to the library)
  for the spec layouts; (4) Plex and TMDB unit tests: done with rev 2 (`plex.test.mjs` 17,
  `tmdb.test.mjs` 22). Design:
  `docs/designs/plex-second-screen.md`.
- **ROADOM as the long-term family-room screen** (DECISION, 2026-09-24) - the
  Echo Show is the quick win; a ROADOM 10.1" on a Pi pointed at the hub
  (`?device=family-room`) would drop the Silk keep-alive dance and the
  one-tap re-arm. Software is ready for it: the same bundle, self-seeding
  registration, and the night face.
- **Lunch + per-kid activities on the Apple TV** (TODO) - kitchen-only today.
- **No-school date *ranges* in the manual override UI** (TODO) - single dates ship
  today (covers snow days).
- **Early-dismissal handling** for the morning countdown (TODO) - treated as a
  normal morning today.
- **Photos with no geolocation** (DECISION) - some photos have no GPS at all,
  so they get no caption and can't be fixed by the radius bubbles. Open: where
  to fix - set location in Immich (it supports editing asset location), or
  extend the kitchen press-and-hold flag flow to cover "no location" photos
  (flag exists, but the triage page needs coords to anchor a bubble).

- **Entry board: what is left of phases 1.5 and 2** (TODO) - shipped: the
  headline's weather rules and National Weather Service alerts, backdrop
  legibility (adaptive darkness, per-panel scrims, blur; both 2026-09-25), and
  per-calendar status on the dashboard (with phase 1). Left: a "suggested
  countdowns" list on the dashboard; multi-day timed events in the headline;
  on-screen Settings rows for `display.entryAdaptive` and `entryBlur` (the
  dashboard has them); the two in the layout editor's Backdrop section (its
  draft carries only `entryBackdrop` and `entryDim`); blur measured on Silk;
  and phase 2's content: the day-part mechanism shipped with the layout
  editor, what morning, evening and weekend show is Justin's to lay out.
  Design: `docs/designs/entry-board.md`.
- **Layout editor nits** (POLISH, from the 2026-09-24/25 build) - a centred
  multi-line headline stays left-aligned inside its block
  (`Entry/SpecPanel.css`); Board saves carry `eveningFrom` (harmless, the
  Board has no day parts); the editor rounds positions to two decimals when it
  loads a spec, so a Board tuned in the editor loses the default's third
  decimal on every box (edges can move by up to 4/64 px at 1280x800); since
  2026-09-26 only on the boxes a save changes, and on every box of the first
  save over the built-in default, because untouched panels now go back
  exactly as stored. Also not built from the design: the right-click menu,
  safe margins, "freeze data". Detail: `docs/designs/layout-editor.md`, "As
  built (steps 3 and 4)".
- **Vertical align: a real "top"** (POLISH, from chunk 1, 2026-09-26) -
  `valign: 'top'` means the panel as designed, so the boxes centred by design
  (the headline, text blocks, the Board's clock) cannot be pinned to the top
  of their box. Add a value that really pins to the top, keeping "as
  designed" the default so no saved layout moves. Detail:
  `docs/designs/layout-editor.md`, "As built, chunk 1".
- **Missing font faces** (POLISH, from chunk 1, 2026-09-26) - Inter has no
  500 (Medium renders Regular); Roboto, Barlow Condensed and IBM Plex Mono
  have no 300 (the Entry clock's Light draws at 400 in them); Roboto and IBM
  Plex Mono have no 600 (Semibold renders Bold, and the Board's clock is
  Semibold). Latin subsets imported in `Entry/SpecBoard.jsx`; a face
  downloads only when a page uses it.
- **Remove the layout editor's contract fallbacks** (POLISH, from chunk 1,
  2026-09-26) - `code/src/editor/appSpec.js` imports the app's
  `layoutSpec.js` as a namespace and keeps fallback copies of
  `ELEMENT_STYLE_SCHEMA`, `BOX_SCHEMA`, `FONTS` and `RULE_KINDS`, plus the
  `carryOver` in `readSpec`, from when the two halves were built in
  parallel. Inert since the app exports all four: switch to named imports
  and drop them. Same pass, three comments left by that day's parallel
  merges: `frameserver/server.mjs`'s header repeats half a sentence (after
  the WeatherKit keys), and the header of `lib/homeAssistant.mjs` and the
  `/api/ha/action` route's comment list the statuses from before the actions
  switch (it answers 403, and a service off the allowlist 400).
- **The editor honours `showIf` only on box fields** (DONE 2026-09-28: honoured
  on a type's fields too, with the hour-range slider and time list.)
- **Drop the inspector's redundant overrides** (POLISH, from the layout
  core, 2026-09-27) - `editor/Inspector.jsx` overrides the box schema's
  vertical-align hint (`BOX_HINTS.valign`, "Top is the block as designed")
  and the block title's first option (`BOX_OPTION_LABELS`, "Default").
  Since `736683e` the app's schema says the same, so drop both and
  `withOptionLabels` and leave the schema the one source. Design:
  `docs/designs/layout-editor.md`, "As built, 2026-09-27: blocks, Delete,
  the Add block menu, repeated blocks".
- **Home Assistant indicators and buttons on the Entry board** (BUILT: the
  hub layer 2026-09-26, the blocks 2026-09-27; see Recently Shipped) - Home
  Assistant states at a glance by the front door, and a few actions. The
  hub half (`frameserver/lib/homeAssistant.mjs`: a WebSocket subscription,
  a dashboard-edited whitelist seeded with 13 entities and 10 actions,
  per-service allowlists, rate limits, an action log, actions off behind a
  dashboard switch) and the screen side (the HA status, HA button, HA chips
  and HA picker blocks, for any spec layout, any number of each) are built.
  None is on a board yet (13:10 on 2026-09-27), and the buttons draw
  disabled until the first real action and the switch below. What is left
  of the plan is the next item. The same layer is the way in for the items
  blocked on Home Assistant (the doorbell, presence dimming). Design:
  `docs/designs/panels-and-controls.md`, chunk 5.
- **Camera snapshot and shopping list blocks** (TODO, the rest of chunk 5,
  from 2026-09-27) - the two blocks of the Home Assistant plan not built
  with the others: a camera snapshot (a snapshot route on the hub; the
  doorbell cameras on the whitelist) and the shopping list
  (`todo.shopping_list` on the whitelist). The rest of the plan's list is
  covered: a toggle is a button on a toggle action, and a sensor's value
  and presence show on the status block and the chips. The STATUS Ideas
  Shelf's doorbell snapshot is the version that jumps in on a ring. Design:
  `docs/designs/panels-and-controls.md`, "What remains of chunk 5".
- **A multi-select field for the HA chips** (POLISH, from chunk 5,
  2026-09-27) - HA chips take their entities as a comma-separated list of
  ids (`hachips.entities`, at most 16; empty is every mode on the
  whitelist), because the editor has no multi-select field; the field's
  hint lists the whitelist's ids. A pick list of the whitelist, built from
  the live options the other HA knobs already get in the bridge's ready
  (`panels/haParts.js` `withHaOptions`), would do. Design:
  `docs/designs/panels-and-controls.md`, chunk 5.
- **First real Home Assistant action, with Justin present** (VERIFY, from
  2026-09-26) - no service call has ever reached Home Assistant. With Justin
  there: switch "Allow actions from screens" on (dashboard, Home Assistant
  card), press one harmless action (the basement light toggle, say) through
  `POST /api/ha/action`, watch Home Assistant and the card's Recent actions,
  then switch it off again, or leave it on once the dashboard PIN is in
  place. Also his to confirm: "Turn off downstairs" as `light.turn_off` on
  the `light.downstairs` group, and the basement as `light.basement_basement`
  rather than `light.basement_light_switch`. The screens' HA buttons and
  picker, built 2026-09-27, draw disabled until the switch is on; the hub's
  action log was still empty at 13:05 that day.
- **Dashboard PIN** (DECISION, now before Home Assistant actions go on) - the
  hub has no login (LAN-only by design), so anyone on the network can change
  every screen from `/admin` and the editor, and, once the dashboard's
  "Allow actions from screens" switch is on, open the garage or unlock the
  front door through `POST /api/ha/action`. A PIN in front of the dashboard
  and the action route, in place before that switch stays on. Needs Justin's
  call on the PIN and what it covers.
- **WeatherKit alert spot-check** (VERIFY, at the first real alert, from
  2026-09-26) - WeatherKit's alert summaries have no `event` field, so the
  hub parses the name from the description, tested only against a
  hand-written fixture. At the first alert WeatherKit reports for the house,
  check `GET /api/weather`'s `alerts`: a readable event name, one entry
  where the NWS sends the same alert (deduped by event and end), and the
  headline's line; and, since the 15:31 deploy the same day, the Weather
  alert panel on any screen that has one: red for a warning, amber
  otherwise, its "until", and Apple's mark only on WeatherKit's copy.
  Design: `docs/designs/panels-and-controls.md`, chunk 2.
- **Hub travel default reads the old hour** (TODO, from chunk 2,
  2026-09-26) - `frameserver/lib/travelDefault.mjs` still fetches
  Open-Meteo itself and reads the weather code stamped at the walking
  departure hour, which in Open-Meteo's convention describes the hour
  before it; the app's own fallback travel default (used only until the
  hub answers) now reads the feed's hour starting at the departure hour,
  so the two can disagree about the same morning. Move the hub's onto the
  weather feed (`lib/weather.mjs`, the hour starting at the departure
  hour) and drop its own fetch. Design:
  `docs/designs/panels-and-controls.md`, "What remains of chunk 2".
- **Weather panels follow-ups** (POLISH, from chunk 2, 2026-09-26) - (1)
  the default Entry board draws the weather card and what to wear flush as
  one card, and each carries Apple's mark in its corner, so the card says
  "Apple Weather" twice: one mark per shared card; (2) while a screen is on
  the direct Open-Meteo fallback (the feed never answered, or is more than
  90 minutes old) the Hourly forecast and Rain chance panels show their
  empty states, the Weather alert banner stays away even with an alert in
  force (the headline still carries it), and Conditions shows "--" beyond
  the card's few readings, since the fallback fetches only what the old
  hooks drew; (3) the mark can be clicked in the layout editor (it carries
  `data-edit="attribution"`), though any style on it is dropped by design.
  Design: `docs/designs/panels-and-controls.md`, "What remains of chunk
  2".
- **Two weather tests fail in Pacific/Auckland** (POLISH, from chunk 2,
  found 2026-09-27) - in `code/src/views/TodayLayouts/lib/weatherPanels.test.mjs`,
  "hoursFrom: from the hour now is in, skipping hours already over" and
  "rain labels: every 3 hours to a day, every 6 past it, Now first" build
  their 48 feed hours in local time from 1 pm on 2026-09-26, which in New
  Zealand crosses the clock change at 2 am on 2026-09-27: the stamps skip 2
  am and repeat 3 am, so with the machine in Pacific/Auckland the twelfth
  hour reads 03:00 and the labels count 10, not 9. The fixture is at fault,
  not the code: build it from a fixed offset, or on dates with no clock
  change in the zones tested. The suite passes in the house's zone (265 of
  265).
- **Shrink to fit by default for single values** (POLISH, from the
  2026-09-26 decision) - decided: text that does not fit shrinks or wraps,
  never truncates, shrink being the default for single values. Chunk 1
  kept every default as designed, pixel for pixel, so a headline past its
  line or a long agenda title still ends in an ellipsis until its element
  is set to Shrink to fit. Make shrink the default where a value sits on
  one line, accepting that boards change where text was cut off. Design:
  `docs/designs/panels-and-controls.md`, chunk 1 and "What remains of
  chunk 2".
- **Countdown Art follow-ups** (POLISH, from the countdown tiles,
  2026-09-26) - the Minnesota map has no one colour and samples khaki for
  an Art above tile: give its event a `color:` line; the backpack PNG
  carries a faint watermark in its transparent area, which shows on the
  black backdrop (`_review/layout-editor/tiles-artabove-black-1920.png`):
  clean it in the "Countdown Art" album. Both matter only once a screen's
  countdowns use Art above (the default tile style is still Card). Design:
  `docs/designs/panels-and-controls.md`, "As built: the app half and the
  tiles".
- **Screen 12 or 24 hour setting** (TODO, from chunk 3, 2026-09-27) - the
  calendar views' Time format defaults to Auto, which means the screen's
  own 12 or 24 hour setting, and no screen has one yet, so Auto reads
  12-hour everywhere. Add a per-screen setting (on-screen Settings and the
  dashboard's screen card) and hand it to the calendar panels as
  `screenHour24`, the prop they already take (`Entry/SpecBoard.jsx` passes
  none today). Design: `docs/designs/panels-and-controls.md`, chunk 3,
  "The shared options".
- **Dashboard row for the Today swipe** (TODO, from 2026-09-27) -
  `display.swipeLayouts` (device scope, default on) has a Settings row,
  "Swipe between Today screens", but none on the dashboard's screen card.
  Add one beside the Today layout select (`frameserver/admin.html`), so a
  screen's swiping can be set from the Mac like its layout. Design:
  `docs/designs/today-layouts.md`, "Swiping between layouts".
- **Month grid past the hub's window** (POLISH, from chunk 3, 2026-09-27) -
  the month grid is always six weeks, and the hub serves 60 days ahead and
  31 back, which a grid can outrun: the next month's grid needs up to 73
  days ahead (its trailing days in the first 4 to 13 days of a month, and
  the next month's own last day or two on the 1st of every month but
  January and February, and on July 2 and December 2), the current
  month's up to 36 back (a few leading days in the last days of some
  months). Those days show as unknown, never empty; with Other months off
  only the next month's own last day or two are affected. A window of 36
  days back and 73 ahead would cover every grid (a bigger Google fetch,
  every 5 minutes; the countdowns and the headline would not change). The
  caps live in three places: `frameserver/lib/googleCalendar.mjs`
  (`WINDOW_DAYS`, `PAST_DAYS`), `code/src/hooks/calendarWindow.js`
  (`MAX_DAYS`, `MAX_PAST`) and `lib/calendarViews.js` (`HUB_MAX_DAYS`,
  `HUB_MAX_PAST`). Design: `docs/designs/panels-and-controls.md`, chunk 3,
  "The month grid at the hub's edges".
- **Second clock as a block** (DONE 2026-09-27, no block needed) - since
  the layout core any type repeats, so a board holds a second clock per
  time zone (`clock2`, then `clock2-<4 hex>`), each with its own zone and
  label. Design: `docs/designs/panels-and-controls.md`, "Layout core".
- **Kitchen Pi and Apple TV not redeployed on 2026-09-26 and 27** (TODO,
  with the next Pi deploy) - those days' deploys were the hub only (builds
  `2fcca07` at 12:49 and `0f13224` at 15:31 on 2026-09-26, `88877f9` at
  01:34 and `736683e` at 10:42 on 2026-09-27). The kitchen Pi serves its
  own bundle (`812242f`, 2026-09-25) and shows Framed Today: chunk 1's
  styles and rules, the new blocks of chunks 2 to 5 and the layout core
  matter there only once it shows a spec layout, but its Framed Today and
  the slideshow's time widget still fetch Open-Meteo themselves, with no
  Apple mark, where the Echos now read the hub's WeatherKit feed. The next
  `./deploy.sh pi` brings the kitchen level (its 8 am icon then shows the
  hour from 8, as on the Echos) and brings the Today swipe to its touch
  screen: from then a swipe on the kitchen's Today changes and keeps its
  layout, unless Settings turns swiping off there. The Apple TV reads
  nothing new (`/api/weather` is there for it later).
- **Countdown helpers** (SKIPPED 2026-09-25, kept as an option) - helpers
  around the countdown tiles, which today come only from the `countdown`
  marker typed into an event's description (`entry-board.md`). Not built in
  this round; the "suggested countdowns" list in the Entry board item above
  is the related idea.
- **"On this day" photos** (TODO, idea from 2026-09-25) - photos taken on
  today's date in past years, as a slideshow bias or a panel. The manifest
  already carries each photo's capture date (the slideshow can sort by it).
- **Screen health strip** (TODO, idea from 2026-09-25) - every screen's state
  at a glance (last seen, build, power) in one strip, so a sick screen shows
  without opening its card; the hub has all of it since the health module.
- **Per-photo display override** (TODO, idea, moved from the STATUS Ideas
  Shelf) - "never crop this one." Long-press already flags photos, the hub
  already stores per-device config and the dashboard edits it. Precedence:
  per-photo and device, then per-photo, then the device default. The "Barack
  Obama portrait should not be cropped on the TV" case.
- **Rockwell's *Home for Christmas* through paid licensing** (DECISION,
  possible future item, from the winter-2026 art round, 2026-12-04) - *Home
  for Christmas (Stockbridge Main Street at Christmas)* was not found at a
  usable size anywhere open. The only route is the Norman Rockwell Museum's
  paid image licensing. Open: whether one piece is worth the fee.

### Cross-cutting themes (design once, use on both surfaces)

- **Google Calendar** - on the web screens since 2026-09-24 (the Entry board);
  TV mirrors later.
- **Multi-room Sonos** - affects kitchen controller and TV.
- **Home Assistant** - auto-launch, doorbell camera, presence dimming all depend on
  it; the web screens' Home Assistant blocks read it through the hub since
  2026-09-27 (their actions off until the first real press with Justin).
- **Auto-show Now Playing** - one rule set should govern kitchen and TV.
- **Today layouts** - Framed vs the panel board, chosen per screen through the
  hub's existing per-device settings, or by a swipe on a touch screen since
  2026-09-27. Subsumes the deferred "Configurable Today panels" idea.
- **Data freshness** - one `fetchedAt` convention and one way to render it,
  across every service on both surfaces.

---

## Decisions Log

Append-only, newest first. Locked product decisions also live in
`PRD - Smart Displays.md` ("Decisions Made") and `docs/Apple-TV-Display-PRD.md`; this log
captures decisions made during working sessions.

- **2026-12-03/04 - Art: the folder scheme is unchanged; theme albums are
  Immich-only and cut across the folders.** Justin kept every file in its
  movement folder on the NAS (the four movement folders, plus Brooke
  Borcherding's own). Seasonal sets are Immich albums with no NAS folder of
  their own ("Art - Winter", "Art - Christmas") that hold pieces from any
  folder. Membership is recorded in `art-metadata.json` (`themeAlbums`) so the
  albums can be rebuilt. Design: `docs/designs/art-collection-lifecycle.md`,
  "Theme albums".
- **2026-12-03/04 - Art: no religious Christmas art.** Justin: the Christmas
  pieces are cozy and secular only.
- **2026-12-03/04 - Art: separate Winter and Christmas albums.** Justin chose
  two theme albums over one, so "Art - Christmas" can be switched off after the
  holidays while "Art - Winter" keeps showing.

- **2026-11-25 - Countdowns: a multi-day event stays a tile through its last
  day.** Justin: show it "for the duration of the days, not just the first
  day", with how many days are left. The tile keeps "Today" on every day the
  event covers and the line under it reads "2 more days", "1 more day", then
  "Last day". A one-day event shows "Today" alone, as before. An event already
  under way sorts ahead of upcoming ones.

- **2026-11-22 - Aquarium: the lead plans and reviews, Opus workers execute.**
  Justin restated it for the album round: the lead session writes the work
  packages and reviews the results; Opus workers do the building.
- **2026-11-22 - Aquarium: keep the water line.** Justin: "I want to keep the
  water line. Let's leave it for now". No black top trim and no camera crop to
  hide the part of the album above the water.
- **2026-11-22 - Aquarium: tongs take the old album out.** Justin chose long
  green aquarium tongs over a third try at the net, a gloved arm, or keeping the
  invisible pull. The tongs are the default exit; the pull and the net stay
  selectable in Settings, and a stored "pull" is cleared once. Built on
  `feature/aquarium-music` (508dcad, local only).
- **2026-11-21 - Aquarium: install 9c34bba, then another fish pass.** Justin:
  "Yes, install it"; 9c34bba went onto the Living Room Apple TV (frame rate not
  measured, the TV was not on the Apple TV's input). Then "another pass on all
  the fish that need higher scores", with credits and tokens approved: five
  workers, 4 Meshy tasks (120 credits) and 8 OpenAI images; merged locally at
  d49fd1c, not on the TV. Marine decor (urchins, the anemone) is out of the
  freshwater tanks. The crowding question and the Night Reef look stay Justin's.
- **2026-11-21 - Aquarium: silver dollars through the generated-model
  pipeline.** Justin approved it with his OpenAI and Meshy keys and Blender:
  "Yes, make them". Built the same day: a shoal of five generated-model silver
  dollars in Bright Water (2 OpenAI images, 1 Meshy task of 30 credits, Blender
  headless only); the hand-painted version is deleted. Merged locally at
  9c34bba, not on the TV. The tank stays full although an outside review called
  it crowded: Justin likes a full tank.
- **2026-11-20 - Aquarium: Bright Water's new fish.** Justin, after seeing the
  arowana's missing lower jaw on the TV, chose from ten candidates at about
  23:45: "angelfish +
  german blue ram pair + silver dollars". Built on 2026-11-21: an angelfish pair and a German
  blue ram pair on Bright Water's roster (schools trimmed to make room). Not met
  for the silver dollars: built as a painted skin on the discus body, they read
  as grey clay discs and are off the roster; a proper one needs the
  generated-model pipeline (OpenAI and Meshy keys, Blender); he said go on
  2026-11-21 (above).
- **2026-11-20 - Aquarium: three tanks.** The swipe keeps Bright Water, Cardinal
  Stream and Night Reef. Blackwater Creek, Coral Reef, Stone Garden, Jungle,
  Mangrove, Jellyfish, River Rock, Twilight Ledge and Moon Pool leave the swipe;
  their code is kept. A saved tank that no longer exists opens Bright Water.
- **2026-11-20 - Aquarium hero animals.** Freshwater: arowana, freshwater
  stingray, betta, pufferfish. Night Reef: a central rock spire, a moray eel and
  a cuttlefish, a small reef shark; clownfish with a giant host anemone, a
  long-spined urchin, a pink bubble-tip anemone. On screen after the evening
  round: betta, puffer (Cardinal Stream), spire, moray, clownfish and host,
  urchin, bubble tips. Built but on no roster, code kept: the stingray (a brown
  patch from the couch), the cuttlefish (a grey blob at TV distance), the
  arowana (stuck under the arch, body ends in a stump) and the reef shark (too
  big for the open water in front of the reef). Not met yet for those four. In
  Bright Water the arowana is replaced by Justin's 2026-11-20 picks.
- **2026-11-20 - Aquarium album exit: two versions.** After each song the album
  leaves either by an invisible pull straight out of the water or in a big
  realistic net; they alternate song by song, and a setting picks one
  (Settings, "Album Exit": pull, alternate, net). The decision stands as the
  goal and is not met: version 2, the net, is not delivered (the morning's hook
  and scoop never netted the album and was removed; every remaining net visit
  is refused), so the pull takes every album and the default is `pull`.
- **2026-11-20 - Aquarium holds 60 fps; heavy effects sit behind quality
  tiers.** SSAO and depth of field run at tier 0 only, the big shadow map at
  tiers 0 and 1. The decision stands as the goal but is not met: on the Apple
  TV 4K (4th generation) the GPU is the limit (with every switch off about 34
  fps in Night Reef and Bright Water, 25 in Cardinal Stream), so the shipped cap
  is 30 fps, and reaching 60 needs GPU work first.
- **2026-11-20 - CC0 textures and models from Poly Haven and ambientCG are
  allowed**, every file listed with its source and licence in
  `tvos/Resources/Aquarium/textures/CREDITS.md`. Used so far: Poly Haven
  `rough_wood`, `rust_coarse_01`, `coral_ground_02`, `marble_rock_02`.
- **2026-11-20 - Aquarium fish never fade out in open water.** They leave only
  where the whole body is hidden behind rock or weeds, and large fish stay.
- **2026-11-19 - Finding: the vibration sensor reports a knock about once a
  minute at most.** Justin: a second knock on the fish tank does not register.
  Not a Home Assistant reset setting: the automation already listens to the raw
  ZHA event as well as the binary sensor, so HA's 70 s hold on the binary sensor
  is not what blocks it. The recorder shows the sensor itself going quiet after
  each report: over two days of knocking, no two vibration reports are closer
  than about 66 s, and when it was knocked repeatedly (2026-11-18, 16:59 to
  17:02) the reports came 66 and 71 s apart. That matches this model (Aqara
  DJT11LM, `lumi.vibration.aq1`); its only setting is sensitivity, already high.
  Not proven with a timed test. Consequences: the Aquarium's "a knock while they
  hide restarts the clock" can hardly ever happen, and the tape unspooling treats
  each knock as one whole gag. Every knock registering (and its strength) would
  take different hardware; not planned.
- **2026-11-19 - Mixtape: the song's decade chooses the tape; the centre button
  always leaves the Aquarium.** Two requests from Justin, both built on
  `feature/aquarium`, checked in the simulator, installed on the Living Room TV
  at 17:37, not committed.
  (1) Tape age: older songs get the beat-up tapes, newer songs the clean ones.
  Decided with Justin: no new art and no new wear effects, because the wear is
  already in the fourteen tapes' pictures; the decade only narrows the choice.
  1979 and before the four battered tapes, 1980 to 1999 the four used ones, 2000
  on the six clean ones (the four tagged light plus the two test tapes, which are
  tagged medium but look clean). The hash and the no-repeat rule work inside the
  group; a song with no year gets any tape, as before. The year comes from one
  iTunes Search lookup per song, cached on the TV (the TV asks Apple directly, like
  it asks Open-Meteo; it can move to the hub if the kitchen ever gets Mixtape).
  Claude first built extra scratches and a continuous label wear; Justin said that
  was not the ask and it was removed. Detail: `docs/designs/mixtape.md`, "Tape
  age". (2) Centre button: on the TV it would not cycle away from the Aquarium. In
  the simulator the backdrop change itself works, so the press was being lost on
  the real remote; the cause was not proven (no remote presses can be sent to the
  simulator on this Mac). Two things changed: the press is now also caught by a
  presses-only recognizer that a resting or sliding thumb cannot fail, and the
  rule that dropped a centre click within half a second of a tank swipe is gone (a
  move around a centre click is dropped instead). Remote events now log one line
  each (`remote:`), so if it still fails on the TV the console will say where.
  Open: Justin tries both on the TV.
- **2026-11-18 - Aquarium tap the glass, round 5: everyone hides.** Justin, after
  the first live knocks: the fish must all go and hide, fast, like they are scared
  and finding shelter, then slowly come back out. Decided: every knock is a full
  scare (no strength grading, no habituation); every animal bolts into real cover
  within about 1.5 s; everyone holds 6 to 8 s; the boldest peek out first and the
  rest follow over 20 to 30 s; a knock while they hide restarts the clock; the
  snail clamps in place; clownfish keep their anemone; big fish hide the whole
  body or fade into the murk at the back. Sensor fixed side: right; strength fixed
  0.7 (ignored by the tank). Design: `docs/designs/aquarium-tap-the-glass.md`.
- **2026-11-18 - Home Assistant feeds the hub for tap the glass.** The one place
  HA pushes into the hub: an HA automation calls `POST /api/aquarium/tap` through
  `rest_command.aquarium_tap` (an HA package), chosen over the hub watching HA
  itself (built, lowest latency, no hub code). Triggered by both the vibration
  binary sensor and the raw ZHA event, because the ZHA binary sensor stays on for
  about 70 s after a report.
- **2026-11-14 - The kitchen Pi is pinned to one eero radio and does not roam.**
  The profile carries `802-11-wireless.bssid 98:ED:7E:13:6E:28` (the gateway
  eero's 5 GHz radio on channel 100). Unpinned, it scanned every five minutes
  and left a working connection for the eeros' channel 36 radios, which
  refused it 404 times in 408. Chosen over locking the band to 2.4 GHz (three
  radios to choose from, but the kitchen has a microwave and the roam scans
  would go on) and over a channel lock (the eero moves off channel 100
  whenever it hears radar). The cost, a single radio, is covered by the
  watchdog taking the pin off after 20 refused attempts in one outage.
- **2026-11-13 - The kitchen Pi's Wi-Fi watchdog reconnects; it never reboots.**
  When the Pi has been off Wi-Fi for two one-minute checks, the watchdog runs
  `nmcli connection up` and keeps trying every minute, with the radio off and
  on before every fifth attempt. Chosen over a reboot as the last resort: a
  reboot did not fix the 2026-11-13 outage (the first handshake of the new
  boot failed the same way), and a boot loop on the underpowered Pi is how
  the Wi-Fi profile was truncated on 2026-10-20. It was installed on the Pi
  by copying its three files, not with `deploy.sh pi`, so the kitchen's app
  bundle stayed on build `5c762f0`.
- **2026-11-13 - Aquarium round 4 picks (Justin, overnight).** Fish 1.3x and many
  more kinds. The old album leaves in a green net every time (the bury and the
  crayfish drag are gone). Fine natural gravel, not sand. The snail (song
  progress) climbs a side pane in profile. Nothing has to keep the album clear:
  "Don't be afraid to allow fish or layout to be in front of the album. Looks
  more real if its not perfect every time". Animals must not pass through each
  other or the environment. A swipe on the remote changes tank. Sea anemones stay
  in the classic planted tanks because he likes them; other marine animals live
  only in the reef and jellyfish tanks. Feeding time, some aggression, a bubbler,
  a treasure chest that opens at random, a little algae, tap the glass with a
  vibration sensor, an octopus that makes mischief, a peeling sticker.
- **2026-11-13 - Parallel workers on one Mac share a job limiter.** Seven workers
  ran the 32 GB Mac out of memory. Since then every build and render goes through
  a wrapper that allows 5 heavy jobs at once and waits while memory is tight;
  the integrator has a reserved slot. A reboot wipes `/tmp`, including the
  session scratchpad: keep shared rules and tools where a reboot cannot remove
  them, or re-check them after one.
- **2026-11-12 - Apple TV installs are optimized builds by default.**
  `tvos/deploy-device.sh` builds Release unless `CONFIG=Debug` is set, builds into
  `tvos/build/dd-device`, installs exactly that app and stops on any error. The
  Aquarium simulates fish, plants and caustics on the CPU every frame and its frame
  budget was only ever measured optimized; a Debug build would run it several times
  slower. Nothing in the app depends on a Debug build.
- **2026-11-12 - Aquarium per-song images are Metal textures the app owns, never
  `CGImage`s.** SceneKit keeps a `CGImage` given as material contents after the
  material is gone (about 30 MB a song leaked). Anything created per song goes in as
  an `MTLTexture` (`AQSleeveTexture`). Scene-lifetime textures may stay images.
- **2026-11-11 - Aquarium picks after the round 2 review (round 3 starts).** One album
  in view at a time: when a new sleeve arrives the old one falls flat, face down, and
  is buried by the new one's silt (sometimes the crayfish drags it away); stack and
  knock arrivals are retired. The bigger sizes: fish 1.8x, sleeve 1.5x (47 cm), "for
  now". Sleeve arrivals must look real (lean by the reef and dive are the best so
  far); anemones must look real; keep building the cast. Lead choices for the cast
  this round: electric blue crayfish, a snail on the front glass as the progress bar
  (its grazed track through a faint algae film is the fill), corydoras, shrimp, a
  pleco on the front glass, a gourami pair, an eel in the cave; discus left out
  because the tank is full at 1.8x. `main` (with Music Videos) merged into
  `feature/aquarium` the same evening: backdrops 9 (Music Videos) and 10 (Aquarium)
  both present, 664 hub tests pass.
- **2026-11-11 - Two streams, one TV: Music Videos lands on `main` first, Aquarium
  pulls `main` in.** The TV only gets builds from `main` or from a branch that
  already contains `main`, so no install takes a feature away. Aquarium is the long
  stream and merges `main` whenever something lands; each stream edits only its own
  section of BACKLOG and STATUS. Aquarium stays off the TV until then.
- **2026-11-11 - Aquarium picks after the Phase 0 review.** Open sand in front, with
  several open-sand layouts chosen at random; black background by default, frosted
  kept as an option; fish at least 1.5x life size and bigger sleeves (revisit on
  the TV); generated mesh for every fish; lean and stack arrivals plus new ones.
  Round 2 works through everything on the "still looks fake" list. Design:
  `docs/designs/aquarium.md`.
- **2026-11-11 - Aquarium: a new Apple TV music style, native in SceneKit.**
  Justin wants the TV to look exactly like an aquarium, with the album sleeve
  dropping in at each song and the fish reacting. Decided: TV only; a planted
  tropical tank with fun animals (puffer, blue crayfish) rather than a strict
  biotope; life-size on the 65 inch Frame; sleeves arrive and leave physically
  with variety (stack, knock flat, wedge, catch in plants), never a fade; hype
  sticker for song and artist; a snail as the progress bar; the air pump as play
  state. Native because tvOS has no web view, so the Three.js reference cannot
  run there. KSK BAITS gave permission to adapt his bass aquarium ("Yes you can
  have permission... have fun", relayed by Justin). The repo stays public.
  Design: `docs/designs/aquarium.md`.
- **2026-11-11 - `feature/mixtape-polish` merged to `main`** (fast-forward, 5
  commits: the realism round and the counter moved under the right VU meter).
  Local only until pushed.
- **2026-10-31 - Apple TV Photos: the center button splits by photo type; mat
  off means no caption; music off hides the corner and the lines; the setting
  stays on the TV.** On an art-album artwork with the mat on, the center button
  keeps cycling Art Display (Shadow Box, Fill, Fill + Music); on ordinary photos
  or any photo with the mat off, it toggles the music presence (corner art plus
  track lines), with a 1.5 s toast. Fill + Music only joins the rotation while
  the music presence is shown. Chosen over making the thumbnail toggle win
  everywhere, and over short press vs long press. With the mat off the whole
  white caption goes, not just the date, and music off hides both the corner
  art and the lines, so mat off plus music off is a bare full-bleed image for
  full-screen pictures with no metadata. Persistence by whatever is easiest:
  local UserDefaults (`tv.photosMusicThumbnail`, default on), no hub sync, no
  Settings row. Built and installed on the Living Room TV at 13:19, after
  re-downloading the Metal Toolchain that the Xcode 27.2 update dropped.
- **2026-10-16 - The Sound card becomes a mixer (per-room volume); built the
  same day, see Recently Shipped.** Group volume stays the hero on top; when Main is grouped,
  one compact row per room in the group sits under it (Main first, then
  Playroom and Family Room, then anything grouped from the Sonos app): white
  tick to leave, name, number, minus, track, plus, steps of 2 with hold to
  repeat (`/<room>/volume/N`). Rooms outside the group stay as "Also play in"
  chips, tucked into one compact line under the rows. Main alone: the card is
  unchanged from today. Volume model: Sonos group volume is the mean of the
  room volumes (live: Family Room 19, Main 7, Playroom 8, group 11), so the
  rows are the truth and the group number is derived from them; stepping the
  group scales every room in proportion, stepping a room moves only that room.
  Only the touched row is optimistic; the rest follow the next poll. Auto-close
  8 s when rows show, 6 s solo. Echo Show rows drop the track (narrow column).
  Three rows fit above the transport on the kitchen; four slide the card down
  over the transport rather than clipping. Not now: draggable tracks, per-room
  mute, the Apple TV. Mockup: `_review/mockups/sound-mixer-mockup.html`.
- **2026-10-16 - Music Videos decided (grill session), not built.** A muted
  official-video backdrop for the Apple TV, fifth stop in the Framed cycle, hub
  resolver with stream-first playback and a 720p-with-audio collection on the
  NAS (100 GB cap, adjustable), official video or nothing, seek once then
  free-run, hold the last frame, snow or test pattern for misses, per-favorite
  No, one-hour revert, long press to mark a video wrong, yt-dlp and ffmpeg on
  the NUC self-updating weekly. Backdrops pruned to Drift, Smoke, Marble,
  Mixtape and Music Videos; Smoke is the new default. Engine first, nostalgic
  TV skin second. `docs/designs/music-videos.md`.
- **2026-10-10 - `feature/echo-hub` merged to `main`** (fast-forward, 128
  commits: the hub migration, Echo Show, layout editor, Entry board, Today
  layouts and Mixtape with label v2 and deck v2) after Justin checked the
  Mixtape build on the TV. Local only; `origin/main` is behind until pushed.
- **2026-10-09 - Mixtape label v2 decided: printed labels, three rotating
  layouts, four typesets, handwritten fallback.** After three concept rounds on
  real deck pixels Justin picked the round 3 recommendation: Fit left as the
  default label (full cover printed at the left, title and artist on paper,
  album under the wheels), Split and Fill width rotated in by hash, four
  typesets rotating, medium wear by default, the handwritten homemade tape when
  there is no art. The defining rule is that everything looks printed into the
  paper: no shadows, grain through ink and art, wear across both. Dropped:
  L-shape, Inverse, Two-tone, sticker, brand header strips on art labels.
  Design: `docs/designs/mixtape.md`, "The label, v2". Building now.
- **2026-10-03 - Now Playing gets a Sound popover (option A).** A speaker
  button after Next opens a card spanning the left column: group volume
  (`/Main/groupVolume`, steps of 2, hold to repeat, shown at once and sent
  throttled) and "Also play in" chips for Playroom and Family Room
  (`/<room>/join/Main`, `/<room>/leave`). Main is always on; outdoor zones
  and the Basement are left out; any other room already grouped still shows
  so it can be removed. A +N badge on the button counts joined rooms; a chip
  for a room busy elsewhere says what it is playing ("Playing the TV").
  Closes after 6 s idle (no countdown shown) or a tap outside. The room list
  is a constant in `views/NowPlaying/SoundControl.jsx`, since every web
  screen plays on Main. The Apple TV app is not covered. Mockup:
  `_review/mockups/sound-flyout-mockup.html`.
- **2026-09-28 - Hourly forecast: five Show modes; the moon at night.**
  Next hours, Now until, Whole day, Day parts and Set times; new blocks
  start in Whole day (8 am to 10 pm, six moments), saved blocks keep their
  mode; Whole day dims the past with a now line; after the end hour, tomorrow.
  After dark the sky icons draw the moon at its exact mean phase, the Sun and
  moon panel's model, everywhere current weather or hours are drawn; the
  multi-day Forecast keeps day icons (each column is a day).
- **2026-09-28 - The countdown block shows calendar countdowns only.** The
  school departure no longer takes over the countdown block on school
  mornings or during a manual timer. A School departure switch on the block
  (off by default) brings the old behaviour back for that block; a Departure
  block added through Add block shows the leave-by countdown on its own.
  The rule now lives in `Entry/departureHost.js` with tests.
- **2026-09-27 - Any number of every type, with ids that never move.** A
  layout may hold any type any number of times, each instance with its own
  box and knobs. A functional type's first instance keeps the bare type as
  its id, so every saved layout reads unchanged; further ones are
  `<type>-<4 hex>`, which the editor draws clear of every id in the
  layout's base and day parts; text, image and shape stay suffixed from the
  first. `normalizeSpec` never renames an id the scheme allows and drops
  only a true duplicate (the first wins). Ids are opaque to Copy layout and
  paste style, and names such as "Weather 2" are the editor's, never
  stored. Supersedes "The second clock is a panel, one per layout" (below,
  the same day): a board holds as many second clocks as it wants. Design:
  `docs/designs/panels-and-controls.md`, "Layout core".
- **2026-09-27 - An HA button does not show its entity's state by
  default.** `habutton.showState` is off unless set (it was on in the first
  commit, `fb15104`): a button draws its icon, its label and its hint, and
  the state under the label is a per-button choice. Design:
  `docs/designs/panels-and-controls.md`, chunk 5.
- **2026-09-27 - Delete removes a block; with a part selected it hides the
  part.** Delete, Backspace and the inspector's Delete take the selection
  off the layout, whatever its type, as one undo step (before, Delete hid a
  functional panel and removed only text, image and shape blocks). With a
  part of a block selected, Delete hides that part, Figma's rule. Hiding a
  whole block stays the eye's job. Design: `docs/designs/layout-editor.md`,
  "As built, 2026-09-27: blocks, Delete, the Add block menu, repeated
  blocks".
- **2026-09-27 - Block is the word.** Justin chose it, DAKboard's term: in
  the layout editor everything on a layout is a block (the Blocks column,
  Add block, "Weather settings", "Removed Weather"). "Panel" stays only in
  code identifiers, the spec's `panels` key and `kind: 'panel'`, the
  `data-panel-id` attribute and one console warning, so nothing stored or
  sent changed. Design: `docs/designs/layout-editor.md`, as above.
- **2026-09-27 - A swipe on Today changes the screen's layout, and it
  sticks.** On a touch screen a swipe left or right on Today moves to the
  next or previous layout (the registry's order, wrapping) and saves it as
  that screen's `display.todayLayout` through the normal settings path, as
  the Settings select does: it holds after a reload and shows on the
  dashboard, rather than being a passing preview. `display.swipeLayouts`
  (default on) turns the gesture off per screen; it is never on in the
  layout editor's preview or on the legacy web TV. Design:
  `docs/designs/today-layouts.md`, "Swiping between layouts".
- **2026-09-27 - A day count that cannot be counted drops its box, like
  the alert banner.** School days left needs a last day of school ahead
  (the dashboard's `shared.school.lastDay` while it is not past, else the
  school calendar's). Without one a screen draws no box at all, rather
  than a blank or a guess, the rule the Weather alert already follows with
  no alert in force; the layout editor keeps the box, with "No last day of
  school yet", so it can be placed. Design:
  `docs/designs/panels-and-controls.md`, chunk 4.
- **2026-09-27 - The second clock is a panel, one per layout.** Like the
  other clocks, the date and the day count, it is a functional panel (its
  id is its type), so a layout holds one other time zone. A board that
  wants several would need it as a block, as the shape is (BACKLOG,
  "Second clock as a block"). Design:
  `docs/designs/panels-and-controls.md`, chunk 4.
- **2026-09-27 - The layout editor never drops a panel of a type it does
  not know.** The editor now takes its block types from the app in its
  preview, so it can meet a type that app does not know: a shape saved by
  a newer build, opened against an older one. Such a panel is kept
  byte-identical and in its place, listed dimmed as "not supported by this
  app", never edited and never dropped on save; the one thing to do with
  it is Remove. This protects every type, not only shapes. Design:
  `docs/designs/layout-editor.md`, "As built, chunk 4 and the shape
  block".
- **2026-09-27 - Merging shared events is a screen option, drawn from the
  hub's `alsoOn`.** The plan put consolidation on the hub. As built, the
  hub keeps listing an invitation between two listed calendars once (the
  same iCalUID and start, from the first calendar in the registry's
  order), as it always has, and now says which other calendars it was on
  (`alsoOn`). Each calendar panel has Merge shared events, off by default:
  on, it folds in `alsoOn` and also merges copies with the same title,
  start and end on different calendars, drawing every calendar's colour, a
  stripe each. Off, the screens draw what they always did. Design:
  `docs/designs/panels-and-controls.md`, chunk 3.
- **2026-09-27 - The hub's calendar window is 31 days back and 60 ahead.**
  One Google fetch per calendar, every 5 minutes, covers local midnight 31
  days back to 60 days ahead, so a week grid from Monday and a month grid
  have their past days. `GET /api/calendar` serves `days` up to 60 and
  `past` up to 31 from it and says which dates it covers (`from`, `to`). A
  screen asks for the union of what its calendar panels need, never less
  than the six days it always asked for, so a screen without the new
  views makes the same request as before. The countdowns and the headline
  are unchanged, still 60 days ahead. A month grid can outrun the window at
  its edges; those days show as unknown, never as empty (BACKLOG, "Month
  grid past the hub's window"). Design:
  `docs/designs/panels-and-controls.md`, chunk 3.
- **2026-09-26 - Apple's weather mark cannot be styled or hidden.** The
  WeatherKit licence asks for the Apple Weather mark wherever Apple's data
  shows, so the mark carries `data-edit="attribution"` (the editor can
  point at it) but is deliberately left out of `PANEL_ELEMENTS`: the spec
  normaliser drops any element style for it, and its size is fixed at 12
  to 14 px whatever the box's text scale. It shows exactly while the data
  is WeatherKit's (never for Open-Meteo, never on an NWS alert), and
  Settings prints the legal link in full because the Echo cannot follow
  one. Design: `docs/designs/panels-and-controls.md`, chunk 2.
- **2026-09-26 - A countdown tile's colour: the marker, then the art, then
  the calendar.** On the Art above tiles and the single countdown, the
  default colour source (Auto) takes the event's `color:` marker, else a
  colour sampled from its Countdown Art, else its calendar's colour, else
  the layout's accent; Marker never reads the art, Calendar reads neither.
  The order is the plan's: a colour someone typed, then the art's, then
  the calendar's. Only the sampled colour is adjusted for white text
  (contrast 3 or more); a marker or calendar colour is drawn as chosen.
  The sample takes the art's dominant hue, not a plain average, which
  turned multicoloured art to mud. Design:
  `docs/designs/panels-and-controls.md`, chunk 2.
- **2026-09-26 - The weather feed's hours start at local midnight, and each
  is the hour starting at its time.** `hourly` in `GET /api/weather` runs
  from today's local midnight to 48 hours past the current hour, so a
  screen loaded in the afternoon still has this morning's slots; the
  headline rules see only the hours not yet over. Every entry describes
  the hour that starts at its stamp: WeatherKit's hours already do, and
  Open-Meteo's code, rain chance and gusts, stamped at the hour's end, are
  moved back one. The Framed Today's 8 am icon therefore shows the sky
  from 8 to 9 am, where the old direct fetch showed 7 to 8 am (the
  temperature is the 8:00 reading in both). Design:
  `docs/designs/panels-and-controls.md`, chunk 2.
- **2026-09-26 - Screens ask Open-Meteo themselves only when the hub's
  feed is 90 minutes stale.** A screen's weather hooks fetch Open-Meteo
  only once their first poll of the hub has settled, and only while the
  feed has never answered or its data is more than 90 minutes old: six of
  the hub's 15-minute refreshes, not a blip. A stale feed keeps showing
  until the fallback has something newer, so the switch never blanks a
  panel. Design: `docs/designs/panels-and-controls.md`, chunk 2.
- **2026-09-26 - Home Assistant actions start off, behind a dashboard
  switch.** The hub's action route has no authentication beyond being on the
  LAN, and the whitelist holds the garage and the front door lock, so
  `shared.ha.actionsEnabled` is seeded false (a missing key reads as false)
  and every press is refused with a 403 and logged until the dashboard's
  "Allow actions from screens" is on. It goes on after a first real press
  with Justin present, and the dashboard PIN is meant to pair with it.
  Design: `docs/designs/panels-and-controls.md`, chunk 5.
- **2026-09-26 - The weather feed falls back automatically, even when a
  source is pinned.** `WEATHER_SOURCE` names the preferred source (default
  auto: WeatherKit when configured), and the other one is still tried when
  it fails: a pin states a preference, not a ban, and a screen is better
  served by the other provider's current forecast than by none. `source` in
  every response says whose data it is, and `error` why the preferred one is
  not it.
- **2026-09-26 - `valign: top` means "as designed".** Every saved layout is
  at `top`, and a few panels are centred in their box by design (the
  headline, text blocks, the Board's clock); a `top` that pinned them would
  have moved them on every screen. `middle` and `bottom` move content; a
  real top comes later as its own value (BACKLOG, Shared / infrastructure).
- **2026-09-26 - `title` is the header row on every panel, so the countdown
  tile's title key became `name`.** The element key `title` now marks each
  panel's header (its own or a custom block title), so the countdown tile's
  event title is `name` ("Event name") and Now Playing's track title is
  `track`. Safe to rename: no saved layout used the keys, since element
  styles were new that day.
- **2026-09-26 - Plex is polled only while a visibility rule needs it.** The
  `plexPlaying` rule keeps the hub's Plex state polled (every 5 s) only while
  a panel on screen carries such a rule, so a screen with no such rule that
  does not follow Plex polls nothing, as before.
- **2026-09-26 - Panels and controls, the next editor round.** Apple
  WeatherKit joins Open-Meteo on the hub (Open-Meteo stays default and
  fallback); element styles are generic across every panel; text shrinks or
  wraps, never truncates; countdown tiles take the DAKboard look with the art
  above a gradient card; a few new fonts only; calendar views include Week
  and Month grids for the Echo 15; Home Assistant panels wait for the inputs;
  alert tones, week offsets, the availability calendar and auto-scroll are
  skipped. Delivered in reviewable chunks, not necessarily overnight. Design:
  `docs/designs/panels-and-controls.md`.
- **2026-09-25 - The Plex screen is a cast board.** Its job is "who is that,
  and what else are they in": portrait headshots, every credited actor plus
  guest stars and series regulars, character names under actor names, no
  synopsis, rating, genres or director, Known for as one row, no crew. The
  cast stays one minute after a stop and a person card one minute after the
  last tap, both reset by touch. Headshots are 150x190 rather than 150x225 so
  two rows fit at 100 %; the per-screen text size knob covers the rest. Only
  the family-room Echo Show 10 is hand-checked.
- **2026-09-25 - The office flip clock goes full width: no AM/PM, the date on
  the bottom edge.** Justin wants the time to fill the Echo Show 5. The
  numerals stay Inter 800, so the screen's width is now the limit (cards at
  60% of the height). Condensed digits, like the reference's, would fill the
  height too but need a new font; open if Justin sends a reference for them.
- **2026-09-25 - Countdown helpers skipped for now.** Not built in this
  round; kept in the backlog as an option (Shared / infrastructure).
- **2026-09-25 - Every deploy runs the hub's tests first.** `deploy.sh` runs
  `node --test` over `frameserver/test/` (345 tests: 242 core, 89 headline
  and weather rules, 14 health; no network, no writes outside the OS temp
  dir) before `hub`, `pi` and `migrate`, and a red run stops the deploy before
  anything is touched. `SKIP_TESTS=1` bypasses it, with a warning. The suite
  found no bugs on its first run; it is there for the next change.
- **2026-09-25 - The kitchen Pi's journal is persistent.** Raspberry Pi OS
  keeps the journal in RAM through a vendor drop-in; a drop-in of our own that
  sorts later (`60-persistent.conf`) overrides it, so the next outage leaves
  evidence. 200 MB cap, compressed. Applied live overnight 2026-09-24/25.
- **2026-09-25 - Entry board legibility: soft scrims on the clock and the
  headline by default, adaptive darkness on by default.** The two boxes that
  sit straight on the photo get a soft shade and text shadow; everything else
  is on a card and gets none. The wash follows each photo around the screen's
  own darkness, so an average photo looks as before and only bright or dark
  ones move. Both can be turned off per screen or per box, and off they give
  back the phase 1 board pixel for pixel. Design: `docs/designs/entry-board.md`.
- **2026-09-24 - Plex second screen: scope.** The family-room screen follows
  the living-room Apple TV and shows what is on. Cast and person cards come
  from TMDB, looked up by the ids Plex holds (never by title). Skipped:
  on-screen face matching, song detection, and trailers, music and photos.
  Transport buttons only for a player that advertises itself to Plex. Design:
  `docs/designs/plex-second-screen.md`.
- **2026-09-24 - Weather alerts come from the National Weather Service,
  through the hub.** The hub fetches the alerts for `shared.location` every
  10 minutes, beside its own Open-Meteo forecast, and folds both into the one
  headline every screen shows (`weatherAlerts` and `headline` in
  `/api/state`); no screen talks to the NWS. Warnings (and anything Extreme
  or Severe) outrank even a running event; advisories and the forecast lines
  sit below an event inside the hour. Design: `docs/designs/entry-board.md`,
  "Headline rules".
- **2026-09-24 - The Board becomes a spec layout.** Rather than keep a second,
  fixed grid beside the editable Entry board, the Board is drawn by the same
  machinery from `DEFAULT_BOARD_SPEC` (its old 12 x 6 grid measured into
  percent boxes at 1280x800, the Echo Show 10) and each screen can tune it in
  the editor (`config.layouts.board`). Pixel-identical at 1280x800; up to
  about 3 px off at 1920x1080.
- **2026-09-24 - Layout positions keep three decimals.** Chrome rounds a
  percentage length down to 1/64 px; with two decimals the Board's edges
  missed their old grid lines by up to 4/64 px, enough to move text by a
  subpixel. The spec normaliser keeps three (the editor's own edits still
  write two). Design: `docs/designs/layout-editor.md`.
- **2026-09-24 - A layout editor, on the MacBook, from the admin page.** Justin
  wants to move and size the board's elements himself instead of describing
  pixel changes. Decided: edited only on the MacBook, reached from each
  screen's dashboard card, the real app in an iframe at the exact resolution
  (no second renderer), percent positions so layouts port between the Echo
  sizes, per-element properties (text size and more) not just containers, and
  text and image blocks in the first usable cut. Design:
  `docs/designs/layout-editor.md`. Not built yet.
- **2026-09-24 - Every screen depends on the hub only; the Echo Show joins as
  the third screen.** Justin's calls: finish moving shared services (Sonos,
  `/api/state`, lunch, schoolcal, the flag queue) from the kitchen Pi to
  FrameServer, accepting that the NUC becomes required for music everywhere;
  the family-room Echo Show 10 runs the kitchen web app in Silk from the hub as
  device `family-room-echo`, seeded once from the kitchen (slideshow,
  `sonos.room`, display schedule) then independent, Sonos room Main; at night
  the page stays alive and shows a faint clock (new per-screen
  `display.nightFace`, `clock` on the Echo, `black` on the kitchen); one tap
  to re-arm after an Echo restart is acceptable; ROADOM is probably the
  long-term family-room screen, and Plex second-screen info is a later phase.
  Findings that shaped it: Silk cannot resolve `nuc.local` (nor can the eero's
  DNS), so the hub serves the app and injects a same-origin marker; the hub's
  CORS already allowed PATCH on the live server, so the kitchen's registry
  writes had not been failing (DELETE was the missing verb). Design:
  `docs/designs/echo-show-and-hub.md`.
- **2026-09-24 - One shared house countdown: share decisions, derive
  everywhere.** `useTimer.js` was a per-screen state machine and the kitchen
  posted a derived timer for the TV, so a second web screen would drift.
  Decided: `/api/state` carries only the user's decisions (dismissed today,
  travel override, manual target), last writer wins; one pure module
  (`frameserver/lib/countdown.mjs`) derives the timer on the hub and on every
  web screen; the hub computes the weather travel default and the no-school
  flag so the inputs agree too; the hub still publishes the derived `timer` so
  the Apple TV's decoder is unchanged. The picker-open state stays local.
- **2026-09-23 - Mixtape: a cassette deck Now Playing style, which partly
  reverses the 2026-08-31 "no retro visualiser objects" call.** Justin wants a
  photoreal cassette in a tape deck as a music visualization. Why it is not the
  rejected iPod / mirrorball: those were novelty props floating over the framed
  art, while Mixtape is a photographed still life that replaces the frame
  entirely and is opt-in from the backdrop cycle. Decided: Apple TV first, Pi
  later as a touch-first control surface; full-bleed, straight-on camera; real
  brand logos (private in-home use only); album-keyed tape choice with eject on
  album change and a rewind whir on song change; 12 tapes to start; no sound.
  Assets are built reproducibly in Blender with a shared geometry manifest so
  the Pi port reuses them; logos are hand-made vectors because AI image tools
  garble lettering. Deck style, door and panel extras are chosen from an
  options sheet first. Design: `docs/designs/mixtape.md`.
- **2026-09-23 - Mixtape look chosen from a ChatGPT reference; pipeline pivots to
  camera projection.** Justin skipped the options form and supplied a photoreal
  image of the target (silver 70s deck, framed smoked door, lit VU meters,
  transport keys, tape at about 50%, warm glow, fictional "Horizon HX-7" brand,
  full-face label). Eevee and even Cycles will not reach it, so the plates come
  from the photograph and Blender is demoted to geometry and motion via camera
  projection (photo projected onto a 3D proxy that animates the eject, door and
  key press). Proof of concept and an upscaler bake-off (1672 px source, 3840 px
  screen) run before Phase 1 is re-planned. Design: `docs/designs/mixtape.md`,
  "The chosen look" and "Camera projection".
- **2026-09-23 - Mixtape review: one tape per song, empty well on stop, packs as a
  progress bar.** The design review dropped the album-keyed hybrid (eject on album
  change, rewind whir between songs) for a plain per-song eject: Justin wants to
  see the mechanism often, and the hybrid would have made radio and compilations
  eject per song anyway. A stop ejects to an empty well after a 5 s grace. The
  wind fraction sweeping 70% of the reel in one song is a knowing exaggeration,
  kept because it reads as progress from the couch. Also fixed in review: the
  tape choice hash must be FNV-1a (Swift's `hashValue` is per-process random),
  the manifest is normalised not pixel-based, and the scene is flattened to three
  plates plus sprites rather than ten runtime layers.
- **2026-09-22 - The kitchen Pi was never powered adequately, and it took the
  Apple TV's music and countdown down with it.** The Pi 5 runs from a wall-outlet
  USB-A port: no USB-C PD negotiation and roughly 12W against the 27W a Pi 5
  wants. Measured `throttled=0x50000` with four undervoltage events in the first
  50 seconds of boot. Diagnosed only after a /22 sweep, because the Apple TV
  swallows a dead server silently and kept showing photos and weather the whole
  time. Two structural lessons folded into the backlog: the hub should hold a
  `lastSeenAt` heartbeat (it is always on, so it is the natural watcher), and
  journald on the Pi is running volatile so no logs survived the crash.
- **2026-09-22 - Sonos and /api/state finish the move to the hub, kitchen
  included.** The August migration moved photos but not these two, leaving the
  Pi a single point of failure for the TV. Decided: `node-sonos-http-api` runs
  on the NUC under nssm, FrameServer proxies it, `/api/state` moves with a
  byte-identical shape, `AppConfig.piBase` is deleted, and **the kitchen
  repoints to the NUC as well** rather than keeping a second local service.
  Everything gates on the NUC's zone list matching the Pi's, since SSDP
  multicast on Windows is the one part that can fail environmentally. Scope:
  `docs/designs/sonos-and-state-to-the-hub.md`.
- **2026-09-04 - Three Today layouts built as a per-screen setting, Framed
  untouched.** Board, Briefing and Ambient shipped to `feature/today-layouts`
  behind `display.todayLayout` (default `framed`). Architecture: pure
  presentational panels themed by CSS variables, one data hook, layouts as
  compositions (`docs/designs/today-layouts.md`). Lead decisions during the
  build: the Board's bottom-right tile is the live countdown while a timer runs
  and Now Playing otherwise (music is one of the display's three jobs; the
  Board is the rest-of-the-day view, Framed is the morning instrument); the
  Briefing re-inks the timer band colours for paper; `useTodayData` never calls
  `postTimerState`, so Framed stays the TV's timer authority. React first, TV
  port after a winner is chosen.
- **2026-09-04 - FrameServer CORS blocked every settings write from a browser
  screen.** The preflight listed `GET, POST, OPTIONS`; the screens PATCH. The
  settings store is optimistic and silent, so every write from the kitchen
  panel since the 2026-08-17 migration was dropped and reverted by the next
  10s poll (the tvOS app is unaffected, no CORS in URLSession). Found because
  dev-device writes kept reverting; confirmed with a curl preflight and the
  Pi's plain `chromium --kiosk` flags. Fixed on both sides so deploy order does
  not matter: the hub lists PATCH, the client sends POST (which the hub already
  treated as PATCH and the old preflight allowed). Lesson recorded in STATUS.
- **2026-08-31 - Sourced ideas from Theatrium; the layout ones land as a second
  Today layout, not a rewrite.** Reviewed Theatrium (theatrium.info), a
  commercial tvOS home-dashboard app, including a screenshot audit of its four
  themes, its Settings, and its alert cards. Decision: its panel-dashboard ideas
  go into a **second selectable Today layout** (see Active design topics), while
  Framed Today, Photos and Music keep the mat/placard treatment unchanged. The
  ideas were split by weight rather than adopted as a set: layout ideas to the
  new topic; **freshness stamps, pixel shift, build stamp and live drive time**
  to Shared / infrastructure, because they are data-layer or app-shell work that
  improves the views we already ship; **BPM-locked backdrops** and the
  true-black screensaver to the Apple TV list. Explicitly **rejected**, so this
  is not re-litigated: light sync (needs HA plus Hue, and it is a party feature,
  not a family-display one), the retro visualiser objects (a spinning iPod and a
  mirrorball fight the framed-art aesthetic), stocks / crypto / news panels
  (noise in a kitchen), per-theme panel arrangements, iCloud sync and Family
  Sharing, and a companion app (the kitchen touchscreen already is the
  companion, and TV-settings-live-at-the-kitchen is a deliberate PRD non-goal).
  Two things they do that we should copy verbatim if Home Assistant ever lands:
  alerts are a **pop-up over the current view plus a notification history**,
  never a forced view switch, and any HA automation whose notification ID starts
  with a fixed prefix pops up on the TV, so there is **no per-alert config in the
  app at all**. Worth noting for morale: several things we already ship
  (time-curve auto-dim, ambient warming through the day, generative backdrops
  keyed to album art, art-as-frame with captions off) they arrived at
  independently, and their Estate theme is a light paper-toned serif board,
  which is evidence that a light Today mat would read fine across a room.

- **2026-06-16 - Art albums settled on the MOVEMENT-based "4B" scheme.** The four
  albums are by art movement, not subject theme: `Art - Impressionism &
  Post-Impressionism`, `Art - Romantic, Symbolist & Landscape`, `Art - Early
  Modern & Abstraction (pre-1945)`, and `Art - Postwar & Contemporary (1945+)`.
  The two representational albums split by temperament; the modern bucket splits
  at 1945 for balance and to give a clean "hide the modern stuff" toggle. Albums
  are the screens' only curation lever (`selectedAlbumIds`); a piece may live in
  several. This SUPERSEDES the subject-theme starter set in the 2026-06-15
  decision below. Copyright is treated identically (personal household display):
  copyrighted and public-domain art are archived, indexed, and displayed the same
  way, with an optional `art-metadata.json` `rights` field
  ("public-domain" | "in-copyright") recording status only - it does not affect
  display. Design: `docs/designs/art-collection-lifecycle.md`.
- **2026-06-16 - Immich EXTERNAL LIBRARY is the delivery mechanism for art
  (LIVE).** The art collection is indexed in place from the NAS
  `/volume1/Media/Art` (one copy, no duplication) by an Immich external library
  "Art (NAS)" (import path `/mnt/media/Art` mounted read-only into the
  immich-server container, exclusion `**/_culled/**`). 257 assets scanned, four
  `Art - <movement>` albums assigned by folder. The old managed "Art 01" album
  was retired (deleted; its 90 superseded managed-upload assets trashed). TWO
  Immich libraries now run side by side: the external library (art, in-place) and
  the existing managed `immich-go` library (family / Google Photos + iOS backup);
  the family-photo flow is unchanged.
- **2026-06-16 - Hi-res 4K art on the TV shipped.** For art assets ONLY, the build
  now downloads the Immich original (`GET /api/assets/{id}/original`) and
  downscales it to 3840px long edge (libvips `vipsthumbnail` on the Pi, `sips` on
  macOS; only ever shrinks). Non-art still uses the ~1920px preview. New
  build-host dependency: `libvips-tools` (installed on the Pi); the Pi's
  `pi-photo-refresh` Immich key was granted `asset.download`. First build after
  adding art is heavier (originals fetched once, then reused by filename).
- **2026-06-15 - Art collection organization settled: NAS external library +
  thematic albums.** The growing art collection lives as a single full-res copy in
  the NAS `Art/` folder, indexed in place by an **Immich external library** (no
  duplication, no routine downscaling - the build only pulls Immich's preview).
  Organized into thematic `Art - <Theme>` albums so the screens can curate per
  room via `selectedAlbumIds`. Family photos keep the separate `immich-go` managed
  library. Personal display only the household views, so copyrighted and
  public-domain art are treated identically (optional `rights` metadata field
  retains the distinction). A user review gate (HTML contact sheet in `_review/`)
  precedes any move to the NAS. Backfilling the staged works (~96). Deferred: TV
  hi-res via art-specific ~4K stubs (build change). Design:
  `docs/designs/art-collection-lifecycle.md`.
- **2026-06-09 - Photo-refresh automation design settled: Pi-first.** Build runs
  on the kitchen Pi (`/home/pi/photo-build/`), writing into the live
  `stub-photos/`. Triggers: kitchen Settings "Refresh photos" button
  (`kiosk-server.py` POST `/api/photos/refresh` + status endpoint, single-flight)
  and a 3am systemd timer. Secrets on the Pi: read-only Immich key +
  Places-restricted Google key (POI-quality captions for new places). Prereqs:
  atomic rebuild (no wipe-first), deploy excludes `stub-photos/` and syncs
  scripts + `custom-places.json`; `flags-apply.mjs` ends with scp + refresh
  trigger. Design: `docs/designs/photo-refresh-automation.md`.
- **2026-06-09 - Photo-refresh: NAS-centralized build identified as the
  multi-frame architecture.** The Synology (always-on, runs Immich, stores the
  photos) is the natural build host once there is more than one frame: build
  once, serve manifest + previews over LAN, frames just point at the URL.
  Pi-self-sufficient stays the pragmatic single-frame path; the script is
  portable so migrating later is cheap. Trigger to revisit: a second photo
  frame. (Windows NUC noted but not relevant unless Immich compute runs there -
  unconfirmed.)
- **2026-06-09 - POI captions get city/state by distance from home.** Boundary is
  a configurable home-metro radius (default 60 km in `custom-places.json` `home`
  block), not the state line - so far-WA places get annotated too. US -> "City, ST",
  abroad -> "City, Country". Applies to POIs and the geographic fallback (away ->
  "City, ST", neighborhood dropped); custom labels unchanged. Components stored in
  the cache + composed at build, so radius/format
  tweaks are rebuild-only. Design: `docs/designs/location-resolution-strategy.md`.
- **2026-06-09 - Built the photo caption-corrections loop.** Long-press a kitchen
  photo to flag a wrong caption -> Pi `flags.json` (`/api/flags`) -> self-serve
  review page (`flags-review.mjs`) -> `custom-places.json` bubbles
  (`flags-apply.mjs`) -> rebuild/deploy. GPS kept out of git (recovered from Immich
  at triage). Design: `docs/designs/photo-corrections-workflow.md`.
- **2026-06-09 - Ported the tvOS history+cursor nav model to the kitchen slideshow.**
  Replaced the pop-only back stack in `PhotoSlideshow.jsx` so next/previous are a
  reversible cursor walk over an immutable, lazily-extended display sequence.
- **2026-06-09 - Renamed the master spec** `Smart Displays.md` -> `PRD - Smart Displays.md`,
  starting a `PRD - <project>` naming convention (still being figured out across
  projects). All living-doc references updated; archived snapshots left as
  historical. The TV PRD (`docs/Apple-TV-Display-PRD.md`) could later be renamed to
  match (e.g. `PRD - Apple TV Display.md`).
- **2026-06-09 - figma-exports + mockups treated as transient.** Moved into
  `_inbox/figma-exports/` and `_review/mockups/` (gitignored, no longer
  version-controlled); the Figma file is the live design source. `samplePhotos/`
  kept at the project root (the build's offline fallback reads it there);
  `custom-places.json` + `.example.json` stay at root (functional config).
- **2026-06-09 - Added `_inbox/` + `_review/` workspaces and codified doc/folder
  conventions** in `CLAUDE.md` ("Doc & Folder Conventions"). `_inbox/` = you to
  Claude (drop files); `_review/` = Claude to you (mockups, drafts). Both
  gitignored except their README.
- **2026-06-09 - Docs reorg.** `BACKLOG.md` is the single tracker (decisions +
  progress + open work). Done/stale docs moved to `archive/`; design/reference docs
  to `docs/designs/`; `PRD - Smart Displays.md` stays the master spec. Per-topic depth
  captured inline or in `docs/designs/<topic>.md`, decided per topic.
- **2026-06-09 - Published the imported albums to both displays** via a manual
  manifest rebuild (`build-photo-manifest.mjs`) + `npm run deploy`. No automation
  yet (see Active topic #1).
- **2026-06-09 - Photo-refresh automation leaning Pi-self-sufficient** (not final;
  in design). Over nightly-on-Mac or a Pi-to-Mac SSH button.
- **2026-06-08 - Clean-slate Immich import.** Wiped all 270 pre-existing (bad-date)
  assets and imported a self-selected year-album batch (2019-2025), rather than
  selectively deleting. Why: avoid mixing wrong-date photos into the fresh set.

---

## Recently Shipped

Newest first.

- **2026-12-04 - Hub photo builds work again: the manifest file-handle leak
  is fixed (hub deployed 2026-12-04).** From 2026-11-20 to 2026-12-04 every
  photo build failed at its last step, `EPERM ... rename
  'manifest.json.tmp' -> 'manifest.json'`, so every screen showed the
  2026-11-20 photo list and nothing showed the failure. Cause: `sendFile` in
  `frameserver/server.mjs` served files with `stream.pipe(res)`, which never
  closes the file when a screen drops a download partway, and Windows will
  not rename over a file with an open handle (a local test: 3 handles left
  open after 3 dropped downloads before, 0 after). Fixed: `sendFile`
  destroys the read stream when the response closes; photo responses get a
  2-minute idle timeout for screens that stop reading without hanging up
  (releases in about 4 minutes, measured); `build-photo-manifest.mjs`
  retries the final rename for about 30 s; `/healthz` carries `photoBuild {
  ok, lastRun, trigger, manifestAt, error }` and the dashboard header shows
  "last build failed" in the warn colour. Deployed with `./deploy.sh hub`
  (689 hub tests pass); on the hub, three dropped manifest downloads and
  then a build: it wrote the manifest. Still to see: the 2026-12-05 02:00
  build writes it too. Design note: `docs/designs/photo-refresh-automation.md`.
  Committed f6c7cc9, pushed.

- **2026-12-03/04 - Art, winter-2026 round: 47 new pieces for December, filed
  on the NAS with metadata, in their albums and in the hub's manifest.**
  53 candidates went to Justin's review sheet; he kept 39 and cut 14. A second
  pass added 8 Norman Rockwell pieces (5 Christmas, 3 Winter). Of the 47 new
  pieces, 36 go to the new theme album "Art - Winter" and 11 to
  "Art - Christmas". "Art - Winter" also takes 10 existing winter pieces, for
  46: Monet's *The Magpie*, *Frost at Giverny* and *Lavacourt under Snow*,
  Signac's *Snow, Boulevard de Clichy*, Pissarro's *Boulevard Montmartre on a
  Winter Morning*, Kustodiev's *Shrovetide*, Alma Thomas's *Winter Shadows*,
  Doolittle's *Doubled Back* and *Woodland Encounter*, and Borcherding's
  *Alaska in Winter*. `art-metadata.json` grew from 348 to 395 entries; the 57
  theme-album entries carry a new optional `themeAlbums` field (for example
  `["Art - Winter"]`), which the build ignores and which records membership so
  the theme albums can be rebuilt (documented in the file's `_comment`).
  Filed by rsync over `ssh nas` with `--ignore-existing` into
  `/volume1/Media/Art/Art - <Movement>/`, all names NFC; the folders now hold
  Impressionism 109, Romantic 96, Early Modern 66, Postwar 60, Borcherding 64.
  Metadata goes to the hub before any piece reaches an album (`scp -i
  ~/.ssh/sportsbox_nuc_ed25519 art-metadata.json
  micro@nuc.local:C:/Services/FrameServer/`; read fresh on every photo build,
  no restart), since a piece in an album without its entry shows with no
  placard: the 395-entry file, Rockwell pieces included, is on the hub
  (verified byte-identical 2026-12-04). Album step done 2026-12-04: nothing
  moves assets into albums automatically and the `kitchen_display` key in
  `code/.env` is read-only, so it used the write key Justin saved with
  `scripts/save-immich-key.sh` (Housekeeping). `scripts/art_albums.py scan`
  picked up all 395, then `apply` created "Art - Winter"
  (`71ce5eba-8046-4785-b685-772ac28e393b`, 46) and "Art - Christmas"
  (`359f8573-e3eb-4806-93eb-9df22c684e98`, 11) and added the 47 to their
  folder albums (+10 Impressionism, +28 Romantic, +3 Early Modern, +6
  Postwar); a second `plan` found nothing left. `art-metadata-check.mjs`:
  395 in Immich, 395 curated, clean. A manual hub build at 09:04 PT put all
  395 art pieces in the manifest, both theme albums listed, every piece from
  this round with a placard. That build only went through after a hub
  restart: builds had been failing since 2026-11-20 (the manifest
  file-handle leak, fixed the same day, entry above). The screens show the new albums once they are
  picked per screen on the dashboard. Not found at a usable
  size: Rockwell's *Home for Christmas* (Backlog, Shared / infrastructure).
  The review sheet builder `_review/art-review-winter/build_sheet.py`
  (gitignored, reusable) makes a self-contained page with Full and Crop
  previews and a Keep/Cut export (`art-decisions-<batch>.json`). Docs: the
  art lifecycle (counts, theme albums, filing, timing), art-albums
  (`themeAlbums` in the schema), the style guide (resolution floor, serial
  Wikimedia downloads, print crops, auction-house notes, hedged facts), and
  the TV PRD, which wrongly said the TV shows art uncropped: the art view has
  Full and Crop modes, switched with the remote.

- **2026-11-25 - Multi-day countdowns stay up for the whole event (hub
  deployed 2026-11-27, kitchen 2026-11-28).** `frameserver/lib/countdowns.mjs` `buildCountdowns` keeps a
  marked event until its last day (all-day: the day before Google's exclusive
  `endDate`; timed: the day its end falls on when it runs 24 hours or more)
  and adds `lastDate` and `moreDays` to each countdown. `daysLeft` is 0 on
  every day of the event. The client recounts both at midnight
  (`lib/agenda.js` `countdownsFor`), and `countdownParts.js` `dayCount` puts
  "2 MORE DAYS" / "1 MORE DAY" / "LAST DAY" in the unit line under "Today".
  The tiles and the art-above cards both read it. Hub tests 88/88 in
  `countdowns.test.mjs`; client tests 337/337. Checked in record mode on the
  Entry layout at 1920x1080 and at the Echo's 1280x800 with a temporary
  fixture: "2 MORE DAYS" fits. Committed as ca27b23 on `chore/immich-v3`.
  Deployed to the hub 2026-11-27 17:01 from a detached snapshot of what was
  live (647b473, `feature/aquarium` with the Immich v3 fix and the tap route)
  plus this commit (b2873ab, the hub's build stamp); the live Entry board
  showed "Alex & Katie Visit / TODAY / 1 MORE DAY". The Echos load the app
  from the hub, so they have it. The kitchen Pi got the same snapshot on
  2026-11-28 at 01:37 (it had been on 5c762f0 from 2026-10-16; only the app
  bundle changed, every Pi script already matched). Merged to `main`
  2026-11-29 (94b46ca), so a deploy from `main` carries it.

- **2026-11-17 - Immich upgraded to v3.4.1 on the NAS, hub first.** Immich
  v3 removed `assets` from album responses and face boxes from asset
  `people`, which the photo build (`code/scripts/lib/immich.mjs`,
  `build-photo-manifest.mjs`) and the Countdown Art sync
  (`frameserver/lib/countdownArt.mjs`) read, so upgrading first would have
  built every album empty. Both now page `POST /api/search/metadata` with
  `albumIds` and read `GET /api/faces?id=` (faces assigned to a person, as
  before), and fail loudly on an unexpected response shape; three new hub
  tests cover the paging (667/667). Deployed to the hub and proven on v2 (a
  full rebuild matched the 2026-11-03 manifest exactly, apart from 7 photos
  added since), then the NAS: `compose.yaml` image tags `release` to `v3`
  (backup `compose.yaml.bak-20261117-v2.7.5` beside it; the nightly 02:00
  database dump was the data backup), pulled and restarted, v3.4.1 up in
  about 70 s. The rebuild on v3 was identical to the one on v2: 2,562
  photos, 17 albums, 348 art, 1,444 with faces, zero changed fields;
  Countdown Art synced 15 items without error. Kept on purpose: the legacy
  upload mount `/usr/src/app/upload` (v3.4.1 still detects it), VectorChord
  0.3.0 (supported range >=0.3), the original ML models
  (`MACHINE_LEARNING_MODEL_REVISION` unset). v3 search also returns hidden
  assets (Live Photo video halves); the build drops them as non-images. Also
  set up: `ssh nas` (user `nikolausj`, the Mac's existing key); Docker there
  needs Justin's sudo password.
- **2026-11-14 - Kitchen Pi pinned to one eero radio.** The kitchen showed no
  photos and no Sonos at about 21:30: it had been falling off Wi-Fi all day
  (27 watchdog heals, 139 minutes offline), each time by roaming to a channel
  36 eero radio that would not take it. The profile is now pinned to the
  radio that works, which also switches the five-minute background scan off,
  and the watchdog removes the pin if that radio refuses 20 attempts running.
  Applied on the Pi at 21:51 and the watchdog script copied over by hand;
  committed on `feature/music-videos`. Detail: Shared / infrastructure, "Kitchen Pi drops off Wi-Fi
  every five minutes".
- **2026-11-13 - Kitchen Wi-Fi watchdog.** The kitchen fell off Wi-Fi at 03:06
  when the eero restarted, NetworkManager stopped retrying 90 s later, and two
  restarts were needed to get it back. `pi/wifi-watchdog.sh` on a one-minute
  timer now re-ups the Wi-Fi profile once the Pi has been off for two checks,
  and keeps trying. Installed on the Pi by hand at 09:06 (the three watchdog
  files only; the app bundle on the Pi was not touched) and wired into
  `deploy.sh pi`; committed on `feature/music-videos`. Proved by dropping the Pi's Wi-Fi on purpose:
  back by itself in 137 s. Detail: Shared / infrastructure,
  "Kitchen Pi strands itself off Wi-Fi after a failed handshake".
- **2026-10-31 - Apple TV Photos: center button toggles the music presence, and
  a bare full-bleed mode** (`feature/music-videos`; installed on the Living
  Room TV at 13:19; not committed). On the
  Photos view the Siri Remote center button turns the album-art corner
  thumbnail and the handwritten track lines on the mat on and off, with a 1.5 s
  "Music On" / "Music Off" toast. It is a TV-local setting
  (`photosMusicThumbnail`, UserDefaults `tv.photosMusicThumbnail`, default on),
  kept across relaunches, not synced to the hub, no Settings row. An artwork
  from an art album with the mat on keeps the old center-button job (cycling
  Art Display: Shadow Box, Fill, Fill + Music, which joins the rotation only
  while the music presence shows). With the mat off the unmatted white
  location + date caption is gone (`ExifCaptionOverlay` removed), so mat off
  plus music off is a bare full-bleed image with nothing drawn on it.
- **2026-10-22 - Kitchen Wi-Fi self-heal.** After the 2026-10-20 brownout
  truncated NetworkManager's connection files and took the kitchen off Wi-Fi
  for a day, `pi/wifi-selfheal.sh` + `wifi-selfheal.service` now restore the
  profile from the Imager's `network-config` at every boot. Deployed and
  tested on the Pi (profile deleted, healed in 5 s).
- **2026-10-16 - Sound card mixer: per-room volume on Now Playing** (deployed
  to the hub and the kitchen Pi at 16:12, build `5c762f0`; the Echos pick it up
  on their reload; not committed). When Main is grouped the card shows one
  row per room under the group volume: white tick to leave (a speaker for
  Main, which cannot), name, number, minus, track, plus; steps of 2 with hold
  to repeat through `/<room>/volume/N`. The zones poll now carries
  `roomVolumes`; the group number is the mean of the rows, so a room step
  moves it at once while a group step shows its own target until the rows
  catch up. Join chips tuck into one compact line when rows are showing;
  auto-close is 8 s grouped, 6 s solo; a card too tall for the space above the
  transport slides down over it; Echo rows (`body[data-kiosk="echo"]`) drop
  the track. Checked live against the Main group at 1920x1080 and the Echo's
  1280x800 (one Playroom step up and back). Files: `useSonosState.js`,
  `SoundControl.jsx`, `NowPlaying.css`. Mockup:
  `_review/mockups/sound-mixer-mockup.html`.
- **2026-10-16 - Mixtape polish round, realism items 1 to 7** (`feature/mixtape-polish`):
  reel spin-up and coast with a rock-back, wow and flutter, a flickering lamp
  in the window with pack edge light, drifting glass with a specular sweep on
  the swing, hash-driven VU character with a song-start bounce, per-tape hub
  rims so the packs sit behind the shell, door edge thickness, aligned
  spindles, and a mechanical tape counter. Detail: `docs/designs/mixtape.md`,
  "Polish round".
- **2026-10-09 - Mixtape label v2 and deck v2 on the Apple TV** (`feature/echo-hub`,
  installed on the Living Room TV). Printed labels: the cover and text as ink in
  the paper, Fit left default with Split and centred Fill width rotating in,
  four typesets, wear across art and ink, a handwritten fallback for no art and
  radio, album always under the wheels. Deck: NIKOLAUS wordmark, PLAY and PAUSE
  glows driven by play state, the OUTPUT knob's dot tracking Sonos volume.
  Build log: `docs/designs/mixtape.md`, "Label v2 build log".
- **2026-09-28 - Hourly Show modes, night skies, editor controls.** The
  hourly block's Show dropdown (five modes, `lib/hourlyMoments.js`); the
  editor's `showIf` on a type's fields, two-handle hour slider and time
  chips; the moon after dark at its exact phase on every weather view.
  Design: `docs/designs/panels-and-controls.md` ("The hourly forecast's Show
  modes", "Night skies") and `layout-editor.md` ("As built, 2026-09-28").
- **2026-09-28 - Countdown block: no school departure takeover** (Justin's
  request). The Echo Show 15's countdown tiles stay on school mornings. Also
  the same night: countdown art goes to the picture matching the most title
  words, so "Nana & Pop Visit" shows Mark and Kim's picture.
- **2026-09-27 - Sheena's calendar connected.** She shared it with the
  service account ("See all event details"; the service account reads it as
  `reader`), and it joined `shared.calendar.calendars` as "Sheena". Colours
  swapped the same evening at Justin's request: Justin blue `#4a90e2`, Sheena
  pink `#e0457b`. The hub refetched at once; both calendars draw on every screen.
- **2026-09-27 - Layout core: any block repeats, the hourly forecast's
  step and rest of day, the agenda's row layouts, the Add block previews**
  (hub deployed 10:42, build `736683e`; the Echos take it on their reload;
  the kitchen Pi and the Apple TV were not redeployed). Any number of every
  type on a layout: the first instance of a functional type keeps the bare
  id, further ones are `<type>-<4 hex>`; `normalizeSpec` keeps every id as
  saved and drops only true duplicates (idempotent, fuzz-tested);
  `newPanel` hands out the next free id; the board works per box (the
  departure borrowing the first countdowns or now-playing box in list
  order, alert and day-count boxes dropping alone, each agenda its own
  days, each photo its own interval). Hourly forecast: Every 1 to 4 hours,
  and Rest of day, through 6 pm to midnight. Agenda: the time beside, above
  or right, one or two title lines, a Capitals, Bold or Compact day header,
  a row gap; every default pixel-identical. HA buttons no longer show their
  state by default. A dev script renders the Add block menu's 34
  thumbnails into `code/public/previews/`, shipped with the app. 19 new
  tests (the app's suite is 265); 0 px on the Entry board, its demo and
  Briefing. Design: `docs/designs/panels-and-controls.md`, "Layout core".
  Shots: `_review/layout-editor/core-*`.
- **2026-09-27 - Chunk 5, the screen side: the Home Assistant blocks** (hub
  deployed 10:42, build `736683e`; commit `fb15104`). HA status (an
  entity's icon, label, state word and "since 4:12 pm"), HA button (tap,
  or hold 1.2 s with a filling ring; a spinner, a check, and refusals in
  words: "Buttons are off on the dashboard", "Try again in a moment", "Not
  on the whitelist", "Home Assistant unreachable"), HA chips (several
  entities, every mode by default) and HA picker (a select as a segmented
  control, sending `data.option`); calm, amber or grey. One store merges
  the house state with `/api/ha/state`, polled only while a board shows
  one, and fast for 30 s after a press; a press never retries and never
  goes from the editor or the demo. The buttons draw disabled while the
  dashboard's switch is off, which it is, so nothing has been sent to the
  house: the switch waits on the first real action with Justin. The
  editor's entity and action knobs are selects of the live whitelist. 41
  new tests; at the defaults 0 px on the Entry board (the Board only its
  usual weather-icon noise), and no default board asks for
  `/api/ha/state`. Design: `docs/designs/panels-and-controls.md`, chunk 5,
  "As built: the screen side". Shots: `_review/layout-editor/ha-*`.
- **2026-09-27 - Layout editor: blocks, Delete, the Add block menu,
  repeated blocks** (hub deployed 10:42, build `736683e`; commit
  `51a1184`). Justin chose Block, DAKboard's word, and every string the
  editor shows says it. Delete or Backspace removes the selected block or
  group as one undo step ("Removed Weather (undo with ⌘Z)"); with a part
  selected it hides the part. One Add block button opens a grouped,
  searchable menu (Clocks and dates, Weather, Calendar, Countdowns, Home,
  Media, Blocks, Other) with a description and a thumbnail per type and
  "2 on layout" tags. Any type can be added again: "Weather 2" comes in a
  grid step off the first. 8 new editor tests. Design:
  `docs/designs/layout-editor.md`, "As built, 2026-09-27: blocks, Delete,
  the Add block menu, repeated blocks". Shots:
  `_review/layout-editor/blocks-editor-*`.
- **2026-09-27 - Swipe between Today layouts** (hub deployed 10:42, build
  `736683e`; commit `4d54930`; on the Echos from their reload, on the
  kitchen Pi from its next deploy). A swipe left or right on Today moves to
  the next or previous layout with a 260 ms slide and a pill naming it, and
  the screen keeps it (`display.todayLayout`, saved as the Settings select
  saves it). 80 px, or a 40 px flick above 0.6 px/ms, flatter than 2:1;
  never from a control or a sideways scroller; off in the editor and on the
  web TV; a dimmed screen's first touch only wakes it; the swipe's own
  click never opens the menu. Settings has "Swipe between Today screens"
  (`display.swipeLayouts`, on by default); the dashboard does not yet. 7
  new tests; 50 of 50 checks in touch-emulated Chrome at 1280x800 and
  960x480. Design: `docs/designs/today-layouts.md`, "Swiping between
  layouts". Shots: `_review/today-layouts/swipe-*`.
- **2026-09-27 - Chunk 4, blocks and clocks, with the editor's shape
  support** (hub deployed 01:34, build `88877f9`; the Echos take it on
  their next reload; the kitchen Pi and the Apple TV were not
  redeployed). Six new types for the spec layouts, none on a default
  board: the shape, a block (any number) for a card behind a group, a band
  of colour or a divider (Card, Accent or a custom fill with the box's
  gradient, border, shadow, blur and radius, or a 2 px line); the flip
  clock as a panel, as big as its box allows; an analog clock (minimal,
  classic or numerals, an optional seconds hand); a second clock for
  another time zone (London by default: its city, its date and "+8h"); the
  date alone, in five formats; and a day count (the week of the year, the
  day of the year, the days left, or the school days left to the last day:
  163 on Sep 26, the box dropped while there is no last day). The editor
  takes its block types from the app: Add shape behind the selection
  (sized to it and just behind it, a card behind a group) or in front; the
  shape's inspector; align, distribute, paste style, delete and undo on
  shapes; and a panel of a type the previewed app does not know kept
  byte-identical, dimmed, never dropped on save. 37 new app tests, 9 in
  the editor; 0 px at the defaults. Design:
  `docs/designs/panels-and-controls.md`, chunk 4, and
  `docs/designs/layout-editor.md`, "As built, chunk 4 and the shape
  block". Shots: `_review/layout-editor/blocks-*`, `shape-editor-*`.
- **2026-09-27 - Chunk 3, the calendar views** (hub deployed 01:34, build
  `88877f9`). Four new panels for the spec layouts, none on a default
  board: Up next (the next event large with "in 40 min", then the rest by
  day), Day list (today or tomorrow, all day first), Week grid (a column a
  day and a row an hour from today, Monday or Sunday, overlaps side by
  side, an all-day band, a line at the time now) and Month grid (this
  month or next, dots or titles). DAKboard's calendar options as knobs on
  each panel they fit, the agenda included: location (the place name
  only), end time, description, legend, empty days, upcoming only, dim
  finished, merge shared events, 12 or 24 hour (Auto: 12 until a screen
  setting exists), colour by calendar or none; at its defaults the agenda
  draws the same DOM. Hub: one Google window from 31 days back to 60
  ahead, `GET /api/calendar?days=1..60&past=0..31` with `from`, `to` and
  each event's `alsoOn`; a screen asks for the union its panels need,
  never less than the six days it always did. Six weeks of demo events. 42
  new app tests and 14 on the hub (the app's suite is 190, the hub's 504);
  every board 0 px at the defaults. Design:
  `docs/designs/panels-and-controls.md`, chunk 3. Shots:
  `_review/layout-editor/cal-*`.
- **2026-09-26 - Chunk 2, the app half: the screens on the hub's weather
  feed, four weather panels, Apple's mark** (hub deployed 15:31, build
  `0f13224`; the Echos take it on their next reload; the kitchen Pi and
  the Apple TV were not redeployed). Every weather reader on a web screen
  shares one store polling `GET /api/weather` (every 5 minutes and on
  waking, cached 12 hours), with the direct Open-Meteo fetch kept only for
  a feed that never answered or is more than 90 minutes old; every
  existing view draws 0 px different on the same weather (ten scenarios).
  New in the editor's Add panel: Hourly forecast (6 to 24 hours, in
  columns or with a temperature line; rain, feels like, wind), Conditions
  (feels like, humidity, wind, gusts, UV, pressure, visibility, dew point,
  sunrise, sunset, cloud cover, row by row), Rain chance (12 to 48 hours
  of bars with a 50 % line, and WeatherKit's next hour by the minute,
  "Rain likely in 11 min") and Weather alert (the most severe alert, red
  or amber, gone when there is none); and the forecast's Bars style.
  Apple's mark wherever WeatherKit's data draws (not stylable, by design)
  and the legal link in Settings. Hub: the hours now start at local
  midnight, so a screen loaded in the afternoon has this morning's slots.
  21 new app tests, 6 on the hub. Design:
  `docs/designs/panels-and-controls.md`, "As built: the app half and the
  tiles". Shots: `_review/layout-editor/wx-*`.
- **2026-09-26 - Countdown tiles, DAKboard's look, and a single countdown**
  (hub deployed 15:31, build `0f13224`). A fourth tile style, Art above:
  the art above a coloured gradient card, dipping into its top edge, with
  art size, overlap, gradient and colour-source knobs. The colour comes
  from a new `color:` marker in the event's description (`#rgb`,
  `#rrggbb` or one of eleven names), else from the art (its dominant hue,
  made readable under white text), else from the calendar. A new
  Countdown panel shows one countdown big (the next, or one by title), its
  art above or to the left. The other tile styles draw as before. 30 new
  app tests, 16 on the hub. Design: `docs/designs/panels-and-controls.md`;
  the marker: `docs/designs/entry-board.md`. Shots:
  `_review/layout-editor/tiles-*`.
- **2026-09-26 - Layout editor chunk 1: the editor foundations** (hub
  deployed 12:49, build `2fcca07`; the Echos take it on their next reload;
  the kitchen Pi and the Apple TV were not redeployed and need nothing from
  it). Every labelled part of every panel takes an element style (hide,
  size, weight, colour, space above and below, letter spacing, capitals, and
  wrap, shrink to fit or clip), its size multiplying with the panel's own
  knobs; boxes gain a fill colour and gradient, a border, a shadow, a
  backdrop blur (a tint on the Echo), their own font and text colour,
  vertical alignment and a block title; Roboto, Barlow Condensed and IBM
  Plex Mono join Inter and Fraunces; any panel can show only when a rule
  holds (school morning, weekend or weekday, day part, a time range, music
  or Plex playing, a weather alert, a countdown within N days). In the
  editor: an Element section with a breadcrumb, an Elements tree with eyes,
  Fill and border, Type and Block title sections, "Show when",
  multi-select with align, distribute and match, copy and paste style, and
  saves that put untouched panels back exactly as stored. Defaults
  pixel-identical (0 px in 14 scenarios); 36 new app tests. Design and
  as-built: `docs/designs/layout-editor.md`, "As built, chunk 1". Shots:
  `_review/layout-editor/found-*`.
- **2026-09-26 - Home Assistant on the hub, actions off** (hub deployed
  12:49). `frameserver/lib/homeAssistant.mjs` keeps a WebSocket
  subscription to Home Assistant (a REST poll while it is down) for a
  whitelist edited on the dashboard, seeded from Justin's list: 13 entities
  (the garage, the front door lock and contact, five modes, the day part,
  two light groups, two people) and 10 actions, hold-to-confirm on the
  garage and the unlock. `GET /api/ha/state`, `POST /api/ha/action`, an
  entity search, an action log, a compact copy in `/api/state.ha`,
  per-service allowlists and rate limits. Actions are refused until the
  dashboard's "Allow actions from screens" is on (off by default); no call
  has reached Home Assistant yet. Connected at the deploy with all 13 live.
  35 new tests. Design: `docs/designs/panels-and-controls.md`, chunk 5.
  Shot: `_review/hub/ha-card.png`.
- **2026-09-26 - One weather feed on the hub, on Apple WeatherKit** (hub
  deployed 12:49). `GET /api/weather` (current, 48 hours, 10 days, the next
  hour by the minute, alerts, sun, moon, attribution) from WeatherKit when
  configured, else Open-Meteo, falling back automatically, refreshed every
  15 minutes and cached on disk; NWS and WeatherKit alerts merged; the
  headline rules read it through `lib/hubWeather.mjs`, now an adapter, and
  run unchanged; per-source status in `/healthz.weather`; the dashboard's
  Weather card with the Apple Weather attribution. The live hub serves
  WeatherKit. The screens still fetch Open-Meteo themselves (the app half is
  next). 49 new tests; the hub suite is 468. Design:
  `docs/designs/panels-and-controls.md`, chunk 2.
- **2026-09-25 - Plex second screen, rev 2: the cast board** (hub deployed
  16:10, build `4564476`). After Justin's couch review of rev 1 (too small,
  poster too big, cast too small): a 151 px title strip, then a scrolling
  board of every credited actor with portrait headshots (150x190), names at
  30 px and character names at 24 px, guest tags and a series-regulars
  divider; a full-screen person card (300x450 headshot, one Known for row
  with library badges, In your Plex library); the cast stays a minute after
  a stop and a person card a minute after the last tap; `display.plexTextScale`
  on the dashboard and in Settings. Hub: cast to 60 with guest and regular
  flags, w342 thumbs, `profileLarge`, `age`, library matching; 39 new tests
  (384 total). Design: `docs/designs/plex-second-screen.md`, "As built, rev
  2". Shots: `_review/plex/rev2-*.png`.
- **2026-09-25 - Flip clock, full width** (hub deployed 09:43). For the
  office Echo Show 5, at Justin's request: the cards run across about 96% of
  the width (`--tl-flip-u: min(30vw, 76vh)`; a 288px card, numerals about
  203px tall, up from about 155px), the AM/PM tab is off (FlipClock's new
  `showMeridiem`; the aria label keeps it), and the date is a size up (24px,
  was 14px) on the bottom edge with its hairlines dropped. Tests 345/345; the
  hub-served bundle checked at 960x480. Design:
  `docs/designs/today-layouts.md`. Shot:
  `_review/layout-editor/clock-960-before-after.png`.
- **2026-09-25 - Pi outage evidence: a persistent journal, a heartbeat, a
  Power line** (hub deployed 08:24, kitchen Pi 08:41, build `812242f`). The
  kitchen Pi's journal survives reboots (`60-persistent.conf`, applied live).
  `pi/kiosk-server.py` posts a heartbeat every 60 s to
  `/api/devices/kitchen/health` on the hub (by name, falling back to the IP):
  the decoded `get_throttled` flags, temperature, uptime, load, memory, disk,
  kernel, model, build, and the kernel's undervoltage dip count and the age of
  the last dip; it also serves `GET /api/health` (17 Python tests). Hub:
  `lib/health.mjs` keeps the latest report per screen, writes power events
  (one per flag per boot, the newest 200) to `health-events.json`, counts a
  screen stale after 180 s, and adds `health` to `/api/devices` and `/healthz`
  (14 tests). Dashboard: a Power line on the Screen card (green OK, amber
  since boot with the dip count, red now, grey stale or no reading) and a
  Power events list. The first heartbeat landed at 08:41 (204); the kitchen
  reads amber, 201 dips this boot. Shots: `_review/hub/`.
- **2026-09-25 - Hub test suite and a deploy gate.** `frameserver/test/*.test.mjs`,
  345 tests on `node:test` (242 core, 89 headline and weather rules, 14
  health), fixtures in `frameserver/test/fixtures/`. Run with
  `node --test 'frameserver/test/**/*.test.mjs'` (Node 22 needs the glob; a
  bare directory fails). `deploy.sh` runs it before `hub`, `pi` and
  `migrate`; `SKIP_TESTS=1` skips it. No bugs found.
- **2026-09-25 - Entry board legibility (phase 1.5)** (hub deployed 08:24).
  Adaptive darkness (`display.entryAdaptive`, on by default: the wash follows
  each photo's brightness behind the text), a per-panel `scrim` (soft on the
  clock and the headline by default), and optional blur (`display.entryBlur`,
  0 to 20 px). Contrast behind the clock over a snow photo went from 5.2 to
  14.2; with both off the board is pixel-identical to phase 1. Dashboard rows
  for both; on-screen Settings rows not yet. Design:
  `docs/designs/entry-board.md`. Shots: `_review/entry/legibility-*.png`.
- **2026-09-25 - Plex second screen** (hub deployed 08:24). The hub polls
  Plex every 5 s and serves what is playing with TMDB cast (`/api/plex/now`,
  `/players`, `/command`, `/person`, `/image`); a screen whose
  `display.plexFollow` names a player switches to a Plex view after 10 s of
  playback (poster, show and episode, air date, progress, summary, six cast
  headshots with person cards, transport when the player advertises) and goes
  home when it stops. `family-room-echo` follows the Apple TV. Transport is
  untested until the Apple TV's Plex app advertises as a player. Design:
  `docs/designs/plex-second-screen.md`. Shots: `_review/plex/`.
- **2026-09-25 - Headline weather rules and National Weather Service alerts**
  (built 2026-09-24, hub deployed 2026-09-25 08:24). NWS warnings above
  everything; advisories and forecast lines (rain, frost, wind, heat, cold)
  above everything but an event that is running or inside the hour;
  `weatherAlerts` in `/api/state`, `weather` and `alerts` in `/healthz`, the
  dashboard glossing the new kinds. The first real one: "Rain from 10 am" at
  08:25. Design: `docs/designs/entry-board.md`, "Headline rules". Shots:
  `_review/entry/headline-*.png`.
- **2026-09-24 - Layout editor, steps 3 and 4** (hub deployed 23:45, build
  `309eb66`). Every panel has knobs from a schema (sizes, weights, days,
  tile styles; the countdown tiles' border, background and radius among them),
  global font, colours, card opacity and radius, spec v2 with day-part
  variants (Morning, Evening, Weekend), the Board as a spec layout, and in the
  editor: a schema-driven inspector, click-into sub-elements, smart guides
  with distances, Add panel, day-part tabs, History from the hub, Copy layout
  to another screen, undo per document. Defaults pixel-identical to before.
  Design and as-built: `docs/designs/layout-editor.md`. Shots:
  `_review/layout-editor/editor3-*`, `panels-*`, `spec2-*`.
- **2026-09-24 - Flip clock Today layout** (hub deployed 23:45). A split-flap
  clock and the date on near-black (`clock`, "Flip clock"), sized from one
  variable so it holds from the Echo Show 5 to 1920x1080, with no data hooks
  at all. It is the office Echo Show 5's Today layout. Design:
  `docs/designs/today-layouts.md`. Shots: `_review/layout-editor/clock-*.png`.
- **2026-09-24 - Every screen depends on the hub only; the family-room Echo
  Show is the third screen** (`feature/echo-hub`, deployed to the NUC, the
  kitchen Pi and the Living Room Apple TV; committed, not merged).
  FrameServer now serves the web app itself (`http://192.168.4.61:8095/?kiosk=echo`
  for Silk, which cannot resolve mDNS) plus every shared service: `/api/state`
  (the shared countdown decisions, the derived timer, the weather travel
  default and the no-school flag), lunch, the school calendar, the photo-flag
  queue (40 flags migrated off the Pi) and a GET-only Sonos proxy in front of
  `node-sonos-http-api`, now an nssm service on the NUC (`SmartDisplaySonosAPI`,
  loopback 5005, `frameserver/setup-sonos.ps1`). Web app: one hub resolver
  (`code/src/lib/hub.js`), the timer derived on every screen from
  `frameserver/lib/countdown.mjs`, Sonos through the hub with stale
  `localhost:5005` bases healed, `/api/display/*` only on a Pi with a panel,
  Echo mode (keep-alive audio, tap to start, fullscreen, night clock,
  reload on deploy), `display.nightFace`, dashboard night face / reload /
  last-seen. Pi: display endpoints loopback-only. TV: `AppConfig.piBase`
  deleted. Verified end to end at 1280x800 against the live hub from the Mac;
  the on-device Silk check is Justin's. Design:
  `docs/designs/echo-show-and-hub.md`.
- **2026-09-24 - Layout editor, steps 1 and 2** (`feature/echo-hub`, deployed).
  The Entry board is now rendered from a per-screen layout spec
  (`config.layouts.entry`, percent positions, universal props, text and image
  blocks; the built-in board is the default), the app has an edit mode
  (`?edit=1`: read-only, no kiosk behaviour, a postMessage bridge reporting
  panel rectangles), and the hub serves a React editor at `/editor/` with the
  real app in an iframe at the screen's resolution: select, drag, resize,
  grid snap, nudge, layers with reorder / hide / lock, add text and image
  blocks, undo and redo, Save, Revert, Reset, backdrop section, sample data,
  screen picker. Dashboard: Edit layout on each web screen's card; the hub
  records each screen's viewport for the canvas size. Design and the as-built
  contract: `docs/designs/layout-editor.md`.
- **2026-09-24 - Entry board, phase 1: the front-door DAKboard replacement**
  (`feature/echo-hub`, deployed; the Echo Show 15 runs it as its home view).
  Hub: Google Calendar through a service account (JWT signed with Node's
  crypto, no dependency; Justin's calendar live, Sheena's pending sharing),
  `GET /api/calendar` with the agenda window and the countdowns marked by
  `countdown` in an event's description (lead days, `label:`, `image:`), the
  Immich album "Countdown Art" synced hourly into `countdown-art/` with
  keywords from file names and descriptions, the headline rules in
  `frameserver/lib/headline.mjs` and Open-Meteo air quality in `/api/state`.
  Web: the `entry` Today layout (clock, weather, what to wear, air quality
  chip, headline, three-day agenda, countdown tiles, the departure countdown
  in the school-morning window) over a photo backdrop with a per-screen
  toggle and darkness slider, and `display.homeView` so a screen can rest on
  Today. Dashboard: calendars and countdown settings, hub status, the art
  library. Design: `docs/designs/entry-board.md`.
- **2026-09-24 - Third Echo: `echo-show5-office`** (Echo Show 5, 960x480, a
  2:1 panel). Same URL pattern, seeded from the kitchen, verified at 960x480
  from the Mac: nothing overflows, the views scale with the viewport units
  they were built in; text is small at that size, as expected on a 5.5"
  screen.
- **2026-09-24 - Second Echo: `echo-show15`** (Echo Show 15, landscape,
  1920x1080). No new code: `http://192.168.4.61:8095/?kiosk=echo&device=echo-show15`
  registers it seeded from the kitchen, and the settings cache tag kept the
  family-room Echo's per-screen values out of it (the trap fixed earlier
  today, now exercised for real). Verified at 1920x1080 from the Mac.
- **2026-09-24 - Dashboard "Show" nudge for every screen.** The admin page's
  Screen card has Show Photos / Today / Now Playing for the kitchen, the Echo
  and the Apple TV: a one-shot `command {action: 'view', view, ts}` in the
  registry, picked up by the web app's settings poll (about 10 s, and it wakes
  a dark screen) and by the TV's hub poll (about 30 s,
  `TVSettingsHubSync.handleCommand` posting `.hubShowView` to `RootView`).
  A nudge, not a pin: the morning schedule and idle rules carry on afterwards.
  Verified on the Echo page from the Mac (Now Playing to Today and back to
  Photos); the TV path is built and installed but not watched.
- **2026-09-24 - FrameServer admin: Music backdrop dropdown.** Already correct
  since `07d851c` (Still 0 .. Marble 7, Mixtape 8); an unset value now shows
  the TV's default (Lava) instead of Still.
- **2026-09-24 - Mixtape: a photoreal cassette deck Now Playing style on the
  Apple TV** (`feature/mixtape`, installed on the Living Room TV, not merged).
  Justin's ChatGPT deck photo camera-projected onto proxies, an inpainted empty
  well, 14 generated tapes with per-tape measured geometry, live reels as a
  progress bar, handwritten labels with album art, per-song eject and insert,
  stop to an empty well. Nine-hour overnight build; design, build log and gaps
  in `docs/designs/mixtape.md`.
- **2026-09-04 - Three selectable Today layouts (kitchen).** Board, Briefing,
  Ambient in `code/src/views/TodayLayouts/`, chosen per screen via
  `display.todayLayout` or previewed with `?layout=<id>`. Verified in headless
  Chrome at 1920x1080 and 1280x800 against live hub photos and weather. Not
  deployed; review from `_review/today-layouts/`. Branch `feature/today-layouts`.
- **2026-09-04 - Kitchen plumbing for the layouts, all default-off or additive:**
  pixel shift (`display.pixelShift`), build stamp in the Settings footer,
  `fetchedAt` on the weather / Sonos / photo hooks, a second Open-Meteo call for
  daily + current + sunrise/sunset, moon phase, a what-to-wear rule, `?demo=1`
  fixtures, `@fontsource-variable/fraunces`.
- **2026-09-04 - FrameServer admin: Today screen card.** Layout (Framed /
  Board / Briefing / Ambient) and Pixel shift per web screen, in
  `frameserver/admin.html`; verified against the live hub through a local
  proxy before deploy. Lands with `npm run deploy:hub`.
- **2026-09-04 - Fix: hub CORS dropped browser settings writes** (see Decisions
  Log). `frameserver/server.mjs` lists PATCH; `lib/settings.js` sends POST.
  Lands with `npm run deploy:pi` (client) and `deploy:hub` (server).
- **2026-08-24 - Fix: the kitchen slideshow stopped advancing.** The hub settings
  poll (every 10s since the hub became the source of truth in `31b4535`)
  re-merged an unchanged payload on every tick, handing every consumer a fresh
  `selectedAlbumIds` array. That new identity rippled through the photo filter
  and the `advance` callback and tore down the slideshow's `setInterval`, so any
  photo duration longer than 10s could never elapse. With the kitchen set to 5
  minutes the screen simply froze on whichever photo was picked at boot. Two
  fixes: `applyFromHub` now deep-compares and drops a no-op poll instead of
  republishing it (which also ends six needless app-wide re-renders a minute),
  and `PhotoSlideshow` reads `advance` through a ref so only a real interval
  change, or photos appearing/disappearing, resets the clock. Verified in the
  running app: zero timer teardowns across five minutes, and the photo advanced
  at t=307s. Deployed to the Pi and confirmed serving.
- **2026-06-16 - Art collection overhaul: 257 works, NAS-organized.** Curated and
  organized the full art collection on the NAS `/volume1/Media/Art` (one full-res
  copy) into four movement-based `Art - <movement>` albums (97 / 67 / 45 / 48),
  plus a recoverable `_culled/` holding folder (14 confirmed duplicates + junk).
  Indexed in place by a new Immich external library "Art (NAS)" (mounted read-only
  into the container, `**/_culled/**` excluded); the old managed "Art 01" album
  retired (90 superseded assets trashed). Acquisition via `dezoomify-rs` (Google
  Arts & Culture) + Wikimedia/museum open-access, staged in
  `_inbox/art-downloads/`, reviewed/culled/assigned via `_review/art-review.html`.
  `art-metadata.json` curated to 257 entries (was 90), 0 orphans, each with a
  specific `movement` and optional `rights`. Design:
  `docs/designs/art-collection-lifecycle.md`.
- **2026-06-16 - Hi-res 4K art on the TV.** The build now fetches the Immich
  original for art assets and downscales to 3840px long edge (libvips
  `vipsthumbnail` on the Pi, `sips` on macOS dev; shrink-only, masters under 3840
  left as-is), writing `immich-<id>-hi.jpg` stubs; non-art keeps the ~1920px
  preview. New `downloadOriginal()` in `code/scripts/lib/immich.mjs` and a
  `resizeMaxEdge` helper + art hi-res path (with preview fallback) in
  `code/scripts/build-photo-manifest.mjs`. Build-host now needs `libvips-tools`
  (installed on the Pi) and the Pi's `pi-photo-refresh` Immich key gained
  `asset.download`. The 4K TV benefits; the ~1080p kitchen panel is unaffected.
- **2026-06-16 - TV morning auto-show fix.** `tvos/Sources/RootView.swift` now
  re-checks the school-morning Today auto-show on app wake (scenePhase active) and
  on a 60s timer, with a once-per-calendar-day latch (`lastAutoTodayDay`) that
  respects a manual choice. Fixes that the boot-only picker never re-ran when tvOS
  resumed a suspended app. Deployed to the Living Room Apple TV.
- **2026-06-16 - Kitchen weather-icon mapping fix.** `code/src/hooks/useWeather.js`:
  WMO code 3 now maps to `overcast` (was `mostly-cloudy`, which left the overcast
  icon unused); snow rebucketed so 73 (moderate) + 85 (slight showers) ->
  `snow` and only 75 + 86 -> `heavy-snow`. (The TV renders weather via SF Symbols
  separately.)
- **2026-06-11 - Framed Now Playing: breathing backdrop.** The blurred album
  wash now drifts on a slow Lissajous wander (x/y on ~53s/67s periods, never
  visibly repeating) with a gentle scale breathe (~75s), transform applied
  after the blur so the GPU re-composites a cached texture (~10 sub-pixel
  updates/s). Cover, hairline progress, and metadata stay still. If it still
  feels too static someday: palette-extracted drifting color blobs (Apple
  Music style) compose underneath - discussed as option B.
- **2026-06-10 - Art fun facts on the Apple TV.** One curated fact per piece,
  handwritten bottom-center on the mat between the placard blocks (up to two
  lines, smaller hand), rotating per showing (advance counter modulo the
  piece's fact count, so repeat visits surface different facts). New "Art
  Facts" Settings toggle (default On). Kitchen counterpart stays in the
  backlog.
- **2026-06-10 - Apple TV auto-dim (dimming phase 1).** Software dimming
  overlay (black scrim + warm tint that scales with dim, so the mat reads as
  paper in lamplight): sunset-anchored auto curve (full by day; ramp to 70%
  over 45 min from sunset via Open-Meteo sunrise/sunset, fetched twice daily
  with a fixed-time fallback; 45% after 22:30; restore at sunrise) or a fixed
  manual level. Settings: "Auto Dim" On/Off + "Brightness" row (reads "Auto"
  while auto is on, 20-100% stepper when off); Settings view itself never dims
  below 85% so it stays adjustable. Settings list is now scrollable (rows
  outgrew one screen). Phase 2 (HA lux sensor) stays in the backlog.
- **2026-06-10 - Art albums: museum placards + shadow-box rendering.** Immich
  "Art *" albums (71 pieces curated: Monet, van Gogh, Hokusai, Krasner, ...)
  display as gallery art on both screens: TV shadow box (blurred wash in the
  mat opening, crisp canvas floating with a soft shadow) with a handwritten
  placard - title + artist bottom-left, year + movement bottom-right (music
  keeps the right corner while playing); kitchen shows full canvas + the
  caption pill (title / artist-year / movement). Art never crops and never
  pairs. Curated `art-metadata.json` (incl. fun facts for a future feature)
  joined by the Pi build; `art-metadata-check.mjs` keeps it honest. Also fixed
  the sim-only debug.fakeMusic flag (was ignored by PhotosView). Design:
  `docs/designs/art-albums.md`.
- **2026-06-10 - Apple TV album multi-select.** TV Settings "Photo albums" is
  now a wrapped pill grid (alphanumeric order, checkmark + count, left/right
  highlights, play/pause toggles, "All albums / k of n" summary). TV-local and
  independent of the kitchen's selection; nil = All so new albums auto-include.
  Also fixed: the TV's album selection was never actually applied to the
  slideshow fetch. Deployed to the Living Room Apple TV.
- **2026-06-10 - Kitchen photo-duration slider extends to 24hr.** Non-linear
  stops: 2-60s by the second, then 2/3/5/10/15/30/60min and 3/6/12/24hr;
  readout switches units. Deployed.
- **2026-06-10 - 2018 album imported + live on both displays.** immich-go
  Takeout import (354 uploaded, 0 errors), first real-world run of the
  photo-refresh automation: manifest now 1,835 photos; the Pi's restricted
  Google key resolved 172 live Places lookups. Surfaced the post-import
  job-queue caveat now documented in the design doc + Recurring Tasks.
- **2026-06-09 - Photo-refresh automation (Pi-self-sufficient).** The Pi now
  rebuilds its own photo manifest from Immich: "Refresh photos" button in
  kitchen Settings (POST `/api/photos/refresh` + status endpoint on
  `kiosk-server.py`, single-flight via flock) and a nightly 3:01am systemd
  timer, both through `photo-refresh.sh`. Rebuild made atomic (reuse existing
  previews, tmp+rename, manifest written last, prune after; 0-photo abort
  guard) - verified live: 1,573 photos, 0 re-downloaded. Secrets on the Pi
  (`/home/pi/photo-build/.env`, chmod 600): read-only Immich key +
  Places-restricted Google key, both verified working. Deploy now excludes
  `stub-photos/` (Pi authoritative) and syncs scripts + `custom-places.json`;
  `flags-apply.mjs` hand-off is now scp + refresh trigger. Design:
  `docs/designs/photo-refresh-automation.md`.
- **2026-06-09 - City/state captions for out-of-metro POIs.** Google-named POIs
  now gain "- City, ST" (or "- City, Country" abroad) when a photo is beyond a
  configurable home-metro radius (default 60 km), including far-WA places
  (Leavenworth, WA). Distance-from-home, not the state line. The geographic
  fallback also gains "City, ST" away from home (e.g. "Santa Barbara, CA",
  "Birch Bay, WA"); custom labels unchanged.
- **2026-06-09 - Photo caption corrections.** Long-press flagging on the kitchen,
  a Pi flag store, a self-serve `_review/` triage page, and `flags-apply.mjs` that
  encodes corrections into `custom-places.json`. One bubble fixes the whole spot.
  Verified end to end (front-end, Pi endpoints, both scripts). See
  `docs/designs/photo-corrections-workflow.md`.
- **2026-06-09 - Predictable photo back-navigation (kitchen).** The slideshow now
  uses a history-array + cursor model (ported from `tvos/Sources/SlideshowEngine.swift`)
  instead of a pop-only back stack. next/previous are fully reversible - back then
  forward replays the same photos in order, including identical portrait pairings.
  Verified live via `window.photoNav`. (`code/src/views/PhotoSlideshow/PhotoSlideshow.jsx`.)
- **2026-06-09 - Albums live on both displays.** 7 year albums (2019-2025)
  published; kitchen + TV reading the new manifest.
- **2026-06-08 - Google Photos -> Immich import.** 2,379 assets (1,573 stills + 806
  videos, ~737 of them Live-Photo motion clips), correct capture dates, ~98% GPS,
  7 albums. (Run log: `archive/import-log-2026-06-08.md`.)
- **2026-06-08 - School-schedule awareness.** No-school suppression (SPS feed +
  manual overrides), lunch entree (MealViewer), per-kid activity reminders. (Plan:
  `archive/school-schedule-awareness-plan.md`.)
- **tvOS Phase 1.** Today, Photos, Now Playing, TV-local Settings, Siri Remote nav,
  per-view picture-frame mats, Framed Now Playing, smooth progress bar.
- **Kitchen app baseline.** All three views, full Settings, Sonos transport,
  weather (cached), Immich photo slideshow with face-aware smart crop, morning
  departure timer.

---

## Housekeeping / Ops

- **2026-12-04 - Stale album ids in three screens' album selections** (seen
  during the winter-2026 art round, not acted on) - `living-room-tv` lists
  `a928adb3-da52-4427-9e11-04e09140ec43`; `kitchen` and `family-room-echo`
  both list `3d79e6ff-8236-487c-a1de-898cc921eec5` and
  `a826b0ff-f024-4a87-8748-de2b97fa58b4` (the kitchen's pair was first noted
  2026-11-14, below). Pick each screen's albums again on the dashboard, which
  is also where the new "Art - Winter" and "Art - Christmas" albums get turned
  on once they exist, or remove the dead ids.
- **2026-12-04 - The Immich write key: how to save or replace it** - the
  key saved on 2026-12-04 is not the planned `claude-art` key: Justin saved
  the "Immich-go API Key" (all permissions, created 2026-06-09), which looks
  like the full-permission import key flagged for rotation. It works for the
  art work; swapping in a scoped `claude-art` key is a 5-minute job with the
  steps below. The plan was a persistent scoped key, kept for every art round (not deleted after
  use), with 8 permissions: asset.read, album.read, album.create,
  album.update, albumAsset.create, albumAsset.delete, library.read,
  library.update. To save it, or to replace it after a rotation, run
  `scripts/save-immich-key.sh` FIRST (it prints the Immich steps and waits,
  watching the clipboard), then create the key in Immich (Account Settings >
  API Keys) and click Copy. The script checks the key with Immich (saves
  nothing if rejected), writes it into `~/.secrets/api-keys.env`
  as `IMMICH_WRITE_KEY` (replacing any earlier one), lists any permission it
  lacks and clears the clipboard; the key never shows on screen and never
  goes in chat. `scripts/art_albums.py` (`status`, `plan`, `scan`, `apply`)
  reads it from that file itself. The read-only `kitchen_display` key in
  `code/.env` stays for builds, `status` and `plan`.
- **2026-12-04 - Empty the winter-2026 art staging** -
  `_inbox/art-downloads/winter-2026/` still holds the round's staging: the
  kept pieces, the 14 cut candidates, the `_rejected/` folder and the
  `_originals/` folders. Emptying waits on Justin's go-ahead. The
  `_originals/` folders hold the uncropped originals of the pieces that were
  cropped to the picture area, which the style guide says to keep: decide
  where they live before staging goes.

- **2026-11-29 - One branch again: everything is on `main`, pushed.** At
  Justin's direction ("push to github lets clean up"), `main` was
  fast-forwarded to `feature/aquarium-music` (508dcad: the Aquarium, the
  Mixtape unspool, the Apple TV swap work, the Immich v3 fix), the countdown
  branch merged (94b46ca), this checkout's newer BACKLOG / STATUS and the new
  Apple TV's device ID in `tvos/deploy-device.sh` committed, and `main`
  pushed to GitHub (the repository is public). `main` matches what the hub
  and the kitchen run (b2873ab = 647b473 + ca27b23; nothing in `frameserver/`,
  `code/src` or `pi/` changed between 647b473 and 508dcad) and what the
  Living Room TV runs (508dcad, plus the device-ID line, which only the
  deploy script reads). Deleted: the merged local branches (`feature/aquarium`,
  `feature/aquarium-music`, `feature/mixtape-unspool`, the older feature,
  chore and triage branches, every `aq4/*` and `aqm/*` except `aqm/shark`)
  and the 16 worktrees under `.claude/worktrees/`, none with uncommitted work
  but the same device-ID line. Kept: `aqm/shark` (1857382, the reef shark
  planner rewrite, unmerged, the shark is off the roster) and the remote
  branches already on GitHub (`feature/apple-tv-display`,
  `frameserver-migration`, `wip/uncommitted-snapshot-2026-08-12`). Deploy
  from `main` from now on.

- **2026-11-23 - The Living Room Apple TV has Aquarium 508dcad installed** -
  the album round with the tongs (556b085 was installed earlier the same day).
  Both times the Apple TV was asleep, so the app was not launched and the frame
  rate was not measured. No build after 968ca91 has a frame rate measured on the
  TV; it needs the TV on and showing the Apple TV input.
- **2026-11-21 - A line in `~/.secrets/api-keys.env` does not parse as shell**
  (seen during the Aquarium silver dollar work) - line 18 has broken quoting,
  and sourcing the file printed part of that line into a worker's output.
  Justin was told on 2026-11-21. He should fix the quoting and consider
  rotating that key. Source the file with stderr silenced until then.
- **2026-11-21 - The Living Room Apple TV runs Aquarium 9c34bba** - installed
  at Justin's "Yes, install it" (the silver dollars). Not measured: the Apple TV
  was asleep, and after a wake through Home Assistant the app drew no frames
  (the television was probably on another input); it was put back to sleep.
  Replaced on 2026-11-23 by 508dcad (entry above).
- **2026-11-21 - The Mac's data volume fell under 1 GB free** (about 17:27,
  during the Aquarium fish pass) - five workers kept 300 MB clips and 4K frame
  dumps. About 4.9 GB of old clips and scratch were deleted, the workers pruned
  theirs, and `aqshoot.sh` now refuses to record below 3 GB free.
- **2026-11-20 - The last Aquarium install on the Living Room Apple TV by the
  overnight work** - installed at 04:48: 968ca91, 30 fps cap, starting at tier 5 (MSAA 2x) with a
  900p drawable, 512 caustics, plants 0.5 and gravel stones on the front 13 cm. The app is closed; no saved tier and no debug key is left. The saved quality tier from an
  older build, which started every launch at 720p, is cleared; builds from
  `feature/aquarium-music` drop any tier saved under the old schema at launch.
  The evening round (2026-11-20), the new Bright Water fish and the silver dollars (2026-11-21, 9c34bba) were
  installed on 2026-11-21 as 9c34bba (entry above), which replaces this
  install. No hub deploy was made from
  this branch.
- **2026-11-18 - The hub runs `feature/aquarium` (647b473)** - deployed for tap the
  glass, with `main` merged in. A `./deploy.sh hub` from any branch that lacks
  the Aquarium (including `main` until Aquarium merges) removes
  `/api/aquarium/tap`, and knocks stop reaching the TV (Home Assistant's
  automation then logs a failed `rest_command`). Deploy the hub from
  `feature/aquarium`, or merge it first.
- **2026-11-17 - Branches older than the Immich v3 fix must not deploy the
  hub** (until each has merged `main`) - Immich is v3.4.1 since 2026-11-17
  and only commit `169fd7d` (on `main`) reads it correctly. A
  `./deploy.sh hub` or `all` from a branch without it ships the old photo
  build and Countdown Art sync, and the next rebuild empties every album.
  Missing it: `feature/aquarium` and all `aq4/*` (Aquarium also changes hub
  files, so it is the likeliest to deploy the hub), `chore/living-room-apple-tv-swap`,
  `feature/music-videos`, and older branches (`git branch --no-contains 169fd7d`).
  Before a hub deploy: `git merge-base --is-ancestor 169fd7d HEAD && echo ok`;
  if it fails, merge `main` first.
- **2026-11-14 - The kitchen's album selection names two albums the manifest
  no longer has** (seen in passing, not acted on) - `selectedAlbumIds` for
  `kitchen` on the hub lists four ids; `2026` (294 photos) and `Wizarding
  World` (83) resolve, `3d79e6ff-...` and `a826b0ff-...` match none of the 17
  albums in the manifest. The kitchen therefore cycles 377 photos. Either
  pick the albums again on the dashboard or leave it if two is what is wanted.
- **2026-10-29 - Sonos service held a stale address for the Family Room
  Playbar for six days.** The Playbar moved from 192.168.4.67 to .64 on
  2026-10-23 17:21 UTC (DHCP) and `node-sonos-http-api` on the NUC kept the
  old one: 78,417 `connect ETIMEDOUT 192.168.4.67:1400` lines in
  `C:\Services\SonosHTTPAPI\logs\service.log`. Reads stayed right (the
  group coordinator carries the members' state) but every write to that
  player (its volume, the group volume, join, leave) hung 21 s and failed,
  and the kitchen card looked dead for the Family Room because hung requests
  filled the browser's six connections to the hub and stalled the poll.
  `Restart-Service SmartDisplaySonosAPI` fixed it (0.06 s afterwards). Follow-
  ups in the Shared / infrastructure backlog (Sonos write hardening).
- **2026-06-10 - Merged `feature/apple-tv-display` into main** (merge commit
  31d6af4) after the TV app proved out in daily use. Day-to-day work continues
  on main; origin (GitHub) has not been pushed - push when ready.
- **Branches not on GitHub (2026-09-27)** - `main` matches `origin/main`
  (2026-08-18). `feature/mixtape` (45 commits) and `feature/echo-hub` (110
  commits over `main` at `736683e`, with Mixtape and the Today layouts
  inside it) exist only locally. Merging waits on the Mixtape label pick;
  pushing does not have to.
- **Secrets on the Mac and the hub** - `~/.config/smart-display/` holds
  `google-calendar.json`, `plex-token.txt`, `tmdb-key.txt`, `weatherkit.p8`
  with its ids in `weatherkit.env`, and `ha-token.txt` with `ha.env` (all
  mode 600); the hub keeps its copies in
  `C:\Services\FrameServer\secrets\`, with the WeatherKit ids and `HA_URL`
  in its `.env`. Never in git, never in `_inbox/` (it syncs to Dropbox).
- **Photo-flag triage queue** - the queue lives on the hub since 2026-09-24
  (`GET http://nuc.local:8095/api/flags?unresolved=1`, 25 unresolved after the
  migration, 26 on 2026-09-25; `flags-review.mjs` and `flags-apply.mjs` point
  there). The older notes still apply: 7 have no GPS (can't anchor a
  `custom-places` bubble - would need GPS added in Immich + re-import), 2 were
  skipped (`Bridgehaven`, a 2nd `Cave Creek`). Run `flags-review.mjs` to label
  or clear.
- **Rotate/delete the `immich-go-import` API key** - it has all permissions and was
  pasted in chat during the import. The read-only `kitchen_display` key in
  `code/.env` remains for manifest builds.
- **Re-import the rest of Google Photos later** - only the 2019-2025 year albums
  were done; the full library Takeout is deferred.
- **Keep the Takeout source ~1 week** (until ~2026-06-15):
  `~/Downloads/takeout-20260609T041911Z-3-001.zip` + extracted folder. Google
  Photos source is untouched (import was additive).
- **Confirm the MealViewer "entree" field** - fetch one live payload and verify
  `get_lunch()` parses the right field for the lunch entree.
