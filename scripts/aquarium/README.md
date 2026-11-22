---
title: Aquarium fish asset scripts
created: 2026-11-11
modified: 2026-11-21
version: 1.8
author: Claude (for Justin Nikolaus)
tags: [aquarium, tvos, scenekit, assets, openai-images, meshy, blender]
---

# Aquarium fish asset scripts

Inputs for the Phase 0 fish bake-off in `docs/designs/aquarium.md` ("Fish: how they
are made"): route B (procedural body, generated photoreal skin) and route C
(generated mesh, baked texture). Route A needs no generated assets.

Outputs land in `art-src/aquarium/fish/<species>/` at the repository root, which is
gitignored. Species ids: `puffer`, `tetra`, `angelfish`.

## Keys

Both scripts that call APIs read keys from the environment only:

```sh
set -a; source ~/.secrets/api-keys.env; set +a   # OPENAI_API_KEY, MESHY_API_KEY
```

## gen_fish_assets.py

| Command | What it does |
|---------|--------------|
| `gen <species> <view> [--n 2] [--quality high] [--tag a]` | OpenAI Images (`gpt-image-2`), orthographic `side`, `top` or `front` plate on flat mid-grey; raw files to `raw/`, prompt and token usage appended to `prompts.json` |
| `keep <species> <view> <raw-file>` | Marks a raw candidate as the keeper (`<view>_src.png`) |
| `cut <species>` | Cut-out to RGBA (`side.png`, `top.png`, `front.png`), body-only cut-out (`side_body.png`, `top_body.png`) and `outline.json` |
| `mesh <species> [--views side,top,front]` | Meshy image-to-3D (one view) or multi-image-to-3D (2 to 4 views), PBR, remeshed to about 30k triangles; downloads GLB, OBJ, FBX, USDZ, textures and thumbnails to `mesh/meshy/` |
| `fetch <species>` | Re-polls and downloads the last Meshy task |
| `balance` | Meshy credit balance |
| `sheet` | `fish/contact-sheet.png` with every keeper |

Cut-out method: Lab colour distance to the (very flat) generated background gives a
soft alpha; the largest connected silhouette is kept and hole-filled; background
spill is removed from semi-transparent edge and fin pixels.

Body segmentation (approximate): fins are translucent, so a locally averaged alpha
below about 0.95 marks fin; an opening at a fifth of body depth removes remaining fin
lobes and severs the peduncle; the snout and peduncle are then restored column by
column, and behind the trunk the outline may only narrow. Top views also get a
running median on each edge to drop the sideways pectoral fins. Silver subjects on
grey (the angelfish) fall back to the silhouette, so their body outline includes
some fin base.

`outline.json`: 32 stations from nose (t = 0) to tail base (t = 1). Side view:
`upper` and `lower` edge heights from the nose to tail-base axis; top view:
`half_width` (and `center_offset`). All values are divided by body length (nose to
tail base, caudal fin excluded). Pixel references (`nose_x_px`, `tail_base_x_px`)
match the uncropped cut-out PNGs.

## convert_fish_mesh.py

Headless Blender 5.2: GLB in, SceneKit-ready files out.

```sh
/Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
  --python scripts/aquarium/convert_fish_mesh.py -- \
  art-src/aquarium/fish/puffer/mesh/meshy/model.glb art-src/aquarium/fish/puffer/mesh
```

Writes `fish.usdz`, `obj/fish.obj` with `fish.mtl` and PNG textures,
`turnaround.png` (left, top, front, three-quarter, Eevee, 1024 px tiles) and
`convert_report.json`. Convention: nose +X, up +Y, bounding box centred, full
length (snout to caudal tip) = 1 unit. The nose end is found automatically (the
thicker end is the head); override with `--nose -x` and so on.

## pack_fish_assets.py

Packs `art-src/aquarium/fish/<species>/` into the shipped
`tvos/Resources/Aquarium/fish/<species>/` (fish.json outline and plate mappings, the
cropped plates, `mesh.bin` split into triangle groups, mesh textures at 2048 at most):

```sh
python3 scripts/aquarium/pack_fish_assets.py angelfish
```

Per-species fixes live at the top of the script. The angelfish (2026-11-11): its body
outline is hand-read from the side plate (`OUTLINE_OVERRIDE`, where the scales end and the
fin rays begin), because the cut-out keeps the fin bases; the top plate's half widths are
rescaled to the side view's body length and the top plate is registered so its tail base
lands at the side plate's body fraction (`TOP_HALF_TO_SIDE`, the generated top view is too
long and thin); the mesh split uses a tall-disc pectoral test, keeps the head ridge out of
the median fins, and writes a fourth group, the ventral filaments.

## Reef creatures (round 3)

Same keys and the same HTTP helpers (imported from `gen_fish_assets.py`). Sources in `art-src/aquarium/reef/<subject>/`.

| Command | What it does |
|---------|--------------|
| `gen_reef_assets.py gen <subject> [--n 2]` | OpenAI Images, 1024 x 1024 high, product view on flat grey (`bta_rose`, `bta_green`, `magnifica`, `starfish`, `starfish_top`) |
| `gen_reef_assets.py keep <subject> <raw>` | The keeper becomes `src.png` |
| `gen_reef_assets.py mesh <subject>` | Meshy image-to-3D (meshy-7.1, PBR, about 30k triangles, 30 credits) to `mesh/meshy/` |
| `gen_reef_assets.py spend` | Image output tokens (and an upper-bound dollar figure) and the last task's credits per subject |
| `decimate_reef_mesh.py` (Blender) | Weld, decimate to a target, fresh unwrap, bake albedo, roughness and normal from the high mesh; `--strip` leaves u > 0.92 free; writes `mesh/lod/` and a preview |
| `pack_reef_assets.py [name ...]` | Normalises (foot on y = 0, one unit = crown diameter or arm span), squashes the anemone column, cuts it at the disc, paints the free strip white, writes `tvos/Resources/Aquarium/reef/` and `reef.json` (round 3: only the starfish ships; the anemones are procedural) |

```sh
B=/Applications/Blender.app/Contents/MacOS/Blender
$B -b --factory-startup --python scripts/aquarium/decimate_reef_mesh.py -- art-src/aquarium/reef/bta_rose/mesh 30000 1024 --strip
$B -b --factory-startup --python scripts/aquarium/decimate_reef_mesh.py -- art-src/aquarium/reef/starfish/mesh 5000 1024
python3 scripts/aquarium/pack_reef_assets.py
```

## Community species and moving eyes (round 4)

Seven species, one generated side plate each (`gen_fish_assets.py gen <id> side --n 2 --quality medium`, ids
`rummynose harlequin tigerbarb zebradanio discus ram clownloach glowlight`), Meshy image-to-3D from that plate
(`mesh <id> --views side`), then:

```sh
B=/Applications/Blender.app/Contents/MacOS/Blender
$B -b --factory-startup --python scripts/aquarium/convert_fish_mesh.py -- art-src/aquarium/fish/<id>/mesh/meshy/model.glb art-src/aquarium/fish/<id>/mesh
$B -b --factory-startup --python scripts/aquarium/decimate_fish_mesh.py -- art-src/aquarium/fish/<id>/mesh/obj 0.12 1024            # 3.6 k tris
$B -b --factory-startup --python scripts/aquarium/decimate_fish_mesh.py -- art-src/aquarium/fish/<id>/mesh/obj 0.045 512 fish_tv    # 1.4 k, the TV level
python3 scripts/aquarium/pack_fish_assets.py <id>
python3 scripts/aquarium/measure_mesh_eye.py <id>[:s0,s1[,h0,h1]] [--tv] [--debug]
```

| Script | Round 4 change |
|--------|----------------|
| `decimate_fish_mesh.py` | optional 4th argument: output prefix (`fish_tv` for the cheaper level) |
| `pack_fish_assets.py` | `MESH_ONLY` species: no top plate (half widths from the mesh), no plates shipped, median fins split by the mesh's own thickness, soft-edged fin alpha (512), JPEG albedo (q85) and normal (512), 256 ORM, and `mesh.tv` (`mesh_tv.bin`, a 512 JPEG atlas). A re-pack keeps the measured eye |
| `measure_mesh_eye.py` | new: rasterises the head's right side and finds the pupil (a dark disc inside a bright ring all the way round); writes `mesh.eye` = [s, h, z of skin, eye radius]. A search window (`id:s0,s1,h0,h1`) helps; eyes inside a black band (tiger barb, ram, clown loach) fail the ring test and were read off the `--debug` image by hand |

Spend (round 4): 16 OpenAI images (medium, 1536 x 1024 or 1536 square) and 8 Meshy tasks at 30 credits.

## Silver dollar (2026-11-21)

Replaces the hand-painted reshaped discus (`paint_silverdollar.py`, removed) for Bright Water's shoal. The round 4 route,
one side plate and Meshy image-to-3D:

```sh
python3 scripts/aquarium/gen_fish_assets.py gen silverdollar side --n 2 --quality medium   # kept side_a1.png
python3 scripts/aquarium/gen_fish_assets.py keep silverdollar side side_a1.png
python3 scripts/aquarium/gen_fish_assets.py cut silverdollar
python3 scripts/aquarium/gen_fish_assets.py mesh silverdollar --views side
# convert, then decimate 0.12 / 1024 and 0.045 / 512 fish_tv, as above
python3 scripts/aquarium/pack_fish_assets.py silverdollar
python3 scripts/aquarium/measure_mesh_eye.py silverdollar && python3 scripts/aquarium/measure_mesh_eye.py silverdollar --tv
```

Packer changes:

- `pack_fish_assets.py` now reads its sources from `AQUARIUM_ART` if set, else this checkout's `art-src/`, else the main
  checkout's (a git worktree has no `art-src/`). It still writes to this checkout's `tvos/`.
- `silverdollar` is in `MESH_ONLY` and `FIN_TEX` (1024).
- Its own pectoral test: wider than the flank just above it. The generic test compares against the mesh's own
  half-width percentile, which the fin raises, so only the tips passed.
- The pelvics go to the fin group.
- `pec_uv_to_dorsal` gives the pectoral its own vertices sampling the dorsal's rayed membrane. Its generated UVs sat on
  the flank, so it drew as a pale flake.

Mesh: 3.6 k triangles, TV level 1.36 k. Eye ring test passed on both levels.

Spend: 2 OpenAI images (medium, 1536 x 1536) and 1 Meshy task (30 credits).

Round 2, no new generation:

- The TV level was re-baked at 1024: `decimate_fish_mesh.py ... 0.045 1024 fish_tv`. The geometry is identical to the
  512 bake.
- The packer ships `mesh_tv_albedo.jpg` at 1024 for `silverdollar`.
- `scale_tilt_normal` writes a normal map from the bake's own scales (`mesh_normal.jpg` 1024, and `mesh_tv_normal.jpg`
  in fish.json `mesh.tv.normal`, which the scull path now reads). Each scale centre found in the albedo gets a small
  random tilt on top of the relief. Measured on the simulator: a 0.3 tilt sampled without mips aliased into glitter,
  and with mips it averaged into blotches, so the tilt is a trace (0.07).

## Betta (2026-11-21, aqm/betta)

Replaces the first betta (a generated body with its fins trimmed to stubs, and procedural fin sheets in the app). Now the
whole fish is one generated mesh with its long fins, split by the packer and drawn with their own soft-edged alpha (the
angelfish route). The first betta's sources are kept in `art-src/aquarium/fish/betta/v1-stub/`.

```sh
python3 scripts/aquarium/gen_fish_assets.py gen betta side --n 2 --quality medium --tag b   # kept side_b1.png
python3 scripts/aquarium/gen_fish_assets.py keep betta side side_b1.png
python3 scripts/aquarium/gen_fish_assets.py cut betta      # its body cut fails (opaque fins); the packer redraws side_body.png
python3 scripts/aquarium/gen_fish_assets.py mesh betta --views side
B=/Applications/Blender.app/Contents/MacOS/Blender
$B -b --factory-startup --python scripts/aquarium/convert_fish_mesh.py -- art-src/aquarium/fish/betta/mesh/meshy/model.glb art-src/aquarium/fish/betta/mesh
$B -b --factory-startup --python scripts/aquarium/decimate_fish_mesh.py -- art-src/aquarium/fish/betta/mesh/obj 0.12 1024
$B -b --factory-startup --python scripts/aquarium/decimate_fish_mesh.py -- art-src/aquarium/fish/betta/mesh/obj 0.045 1024 fish_tv
python3 scripts/aquarium/pack_fish_assets.py betta
python3 scripts/aquarium/measure_mesh_eye.py betta && python3 scripts/aquarium/measure_mesh_eye.py betta --tv
```

Packer (one block, `# ---- betta`, plus small hooks marked "betta remake"):

- `BETTA_BODY_TOP` / `BETTA_BODY_BOTTOM`: the body hand-read from the plate (where the scale lattice ends and the fin rays
  begin). `betta_body()` writes `side_body.png` from it (so the tail base is found) and the outline override. The plate's
  fins are as opaque as the body, so the cut-out's translucency test kept them in the body.
- The long fins: the generic thickness split (Meshy made them thin sheets). The pelvics are moved to the fin group (they
  splay sideways and passed as body); the pectoral is anything wider than the head's half width (0.052) behind the gill.
  `BETTA_DEBUG=1` prints the mesh's body extents against the outline.
- Fin alpha and the TV atlas at 1024 (the fins are most of the fish); `betta_scale_contrast` sharpens the luminance of
  both atlases a little; `scale_tilt_normal` (the silver dollar's) gives both levels a normal map.
- The eye: the ring test took the gold rim for the pupil on this mesh, so the radius was read off the `--debug` image
  (0.022) and written into `fish.json` by hand; a re-pack keeps it.

- The dorsal's thick leading edge (left as body by the thickness test, an opaque spike in the app) goes to the fins:
  anything 0.025 clear of the hand-read outline behind the head.

Mesh: 3.66 k triangles (body 1087, fins 2272, pectorals 300); TV level 1.37 k (407, 854, 110), drawn only with
`-debug.aqFishFull 0` since the betta joined `FishDetail.fullOnTV`. App side:
`tvos/Sources/Aquarium/Fish/Betta/AquariumBetta.swift`.

Spend: 2 OpenAI images (medium, 1536 x 1024) and 1 Meshy task (30 credits).

## Night Reef: yellow tang, royal gramma, blue tang (reefremake, 2026-11-21)

Replaces the hand-painted yellow tang (blue tang mesh) and royal gramma (ram mesh), and the blue tang's painted-over skin,
with generated models under the same species ids. `paint_reef_skins.py` now paints only the chromis (off the roster).

```sh
python3 scripts/aquarium/gen_fish_assets.py gen yellowtang side --n 2 --quality medium   # kept side_a2.png
python3 scripts/aquarium/gen_fish_assets.py gen royalgramma side --n 2 --quality medium  # kept side_a1.png
python3 scripts/aquarium/gen_fish_assets.py gen bluetang side --n 2 --quality medium --tag b   # kept side_b1.png
# keep, cut, mesh --views side, convert, decimate 0.12 / 1024 and 0.045 / 1024 fish_tv, pack, measure the eye
```

- The first blue tang source (a stylised plate with a cartoon cheek crease) is kept in `art-src/.../bluetang/_v1/`.
- `pack_fish_assets.py`: the three are in `MESH_ONLY`. `REEF_PEC` gives each a pectoral box (station window, height
  window, half width beyond the flank) and a pelvic box. The generic test caught only the pectoral tips, so the rowing
  gait moved a sliver of fin, and the pelvics were in the body group.
- `pec_uv_to_tail`: the pectorals sample a square inside the deepest part of the median fins' largest UV island (the
  silver dollar's dorsal fit landed on empty texels on these meshes: a white flake). All three draw their full level on
  the TV (`FishDetail.fullOnTV`).
- Eyes: `measure_mesh_eye.py` found the centres. The iris radius was set by hand in `fish.json` for all three: the
  gramma's eye line and the blue tang's dark mask fail the ring test, and the tang's iris read too wide.

Spend: 6 OpenAI images (medium, 1536 x 1024) and 3 Meshy tasks (90 credits).

