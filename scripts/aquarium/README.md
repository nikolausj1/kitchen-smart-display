---
title: Aquarium fish asset scripts
created: 2026-11-11
modified: 2026-11-11
version: 1.3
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
