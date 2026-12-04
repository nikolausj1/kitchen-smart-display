---
title: "Art Collection Lifecycle - Storage Topology + Workflow"
created: 2026-06-15
modified: 2026-12-04
version: 2.4
author: Claude Opus 5.5 (claude-opus-5-5)
tags: [design, art, immich, nas, storage, lifecycle, curation, apple-tv, kitchen-display]
---

# Art Collection Lifecycle

How the growing art collection is stored, organized, and moved from download to
screen. This doc owns the **storage topology and ops**; its companions own the
other halves:

- [art-albums.md](art-albums.md) - the pipeline plumbing (schema, NFC keys, build
  join, rendering).
- [art-metadata-style-guide.md](art-metadata-style-guide.md) - the words +
  acquisition, naming, and sizing of source images.

**Current state (2026-12-04):** 395 works on the NAS with metadata complete
(one entry per piece), filed in five folder albums (the four movements plus
Brooke Borcherding). The metadata also assigns pieces to two Immich-only theme
albums, "Art - Winter" (46) and "Art - Christmas" (11). 348 works are live on
the screens; the 47 from the winter-2026 round are filed and curated, and the
album step (creating and filling the two theme albums, adding the new pieces
to their folder albums) waits on a scoped Immich write key (BACKLOG, Recently
Shipped).

## Source-of-truth map

Four stages, each owning one thing. Nothing owns everything.

| Location | Role | Source of truth for |
|---|---|---|
| `_inbox/art-downloads/` (Mac) | Staging / scratch | nothing (disposable) |
| NAS `Art/` (Immich external library) | The art collection | **the image bytes** |
| `art-metadata.json` (git) | Editorial | **the words** (title/artist/year/movement/facts) and theme-album membership (`themeAlbums`) |
| Immich albums | Index + delivery | rebuildable: folder albums from the NAS folders (re-scan), theme albums from `themeAlbums` |
| Screens (Apple TV + Pi) | Consumers | nothing (pure view) |

The NAS `Art/` folder is the source of truth for the **bytes**;
`art-metadata.json` is the source of truth for the **words**; Immich is a
**rebuildable join** of the two. Lose Immich and you re-scan the NAS folder; the
metadata re-joins automatically by filename. (The albums themselves are refilled
through the Immich API: each folder album from its folder, each theme album
from `themeAlbums`; see "Theme albums".) This is why the
`Title - Artist Year.ext` naming convention is load-bearing: the NAS filename ==
the Immich `originalFileName` == the `art-metadata.json` key. (NFC normalization
on both sides handles macOS/Immich Unicode differences; see art-albums.md.)

## One copy, no duplication: Immich external library

Art is delivered through an **Immich external library** pointed at the NAS `Art/`
folder. Immich indexes the files **in place** (read-only - it never moves or
deletes them), generates its own previews, and the build pulls those previews
(or, for art, the original - see "Hi-res art on the TV"). There is exactly **one
full-resolution copy** of each artwork (in the NAS folder), no separate "display"
copy.

The folder lives at NAS `/volume1/Media/Art` (mounted on the Mac at
`/Volumes/Media/Art`, and inside the Immich container at `/mnt/media/Art`,
read-only). The 395 works (2026-12-04) are organized into **five folder
albums**, the four movement-based ones plus Brooke Borcherding's own folder
(added 2026-08-14, kept separate so it is easy to toggle and later delete),
plus a `_culled/` holding folder that Immich ignores:

```
NAS  /volume1/Media/Art/                          # single source of truth for art bytes
  Art - Impressionism & Post-Impressionism/       # 109 (subfolder name == Immich album name; matches /^Art\b/)
  Art - Romantic, Symbolist & Landscape/          # 96
  Art - Early Modern & Abstraction (pre-1945)/     # 66
  Art - Postwar & Contemporary (1945+)/           # 60
  Art - Brooke Borcherding/                        # 64
  _culled/                                         # 14  confirmed dupes + junk; recoverable, NOT imported (excluded via **/_culled/**)
```

Theme albums ("Art - Winter", "Art - Christmas") have no folder; they are
Immich-only (see "Theme albums").

Why this and not managed import: `immich-go` (the family-photo path) makes Immich
keep its *own* copy, which would mean two copies of every artwork on the same NAS.
The external library avoids that while still letting Immich generate previews.

## Two Immich libraries, side by side

Immich runs both library types at once; they are independent.

- **Art** -> external library on NAS `Art/` (this doc).
- **Family / travel photos** -> existing `immich-go` bulk import + iOS
  auto-backup, a separate **managed** library (unchanged; see BACKLOG "Add new
  photos from Google Photos").

Both feed the same manifest build. The build's `/^Art\b/` album-name match is what
flags art, regardless of which library an album came from - so adding the external
library changes nothing about the family-photo flow.

## Album strategy: by movement (the "4B" scheme)

Albums are named `Art - <Movement>` (the `\b` in `/^Art\b/` keeps non-art names
like "Artisan Market" out). The collection is split into the four movement albums
listed above rather than by subject theme (Landscapes / Cityscapes / ...) or by
numbered batch.

Why movements: the screens' only curation lever is `selectedAlbumIds` (which
albums are shown), so the album names have to make a meaningful picker. The four
buckets fall into two representational albums plus two modern ones:

- The **representational** work splits by temperament -
  *Impressionism & Post-Impressionism* (the brighter, looser canvases) vs
  *Romantic, Symbolist & Landscape* (the older, moodier ones).
- The **modern** work splits at **1945** - *Early Modern & Abstraction (pre-1945)*
  vs *Postwar & Contemporary (1945+)*. The 1945 line both balances the bucket
  sizes and gives a clean "hide the modern stuff" toggle (deselect the two modern
  albums and the screens stay entirely representational).

Numbered batches ("Art 01 / Art 02") were rejected as a useless selection menu. A
piece may live in several albums; it shows if any selected album contains it.
That is what lets the theme albums below sit on top of the movement folders.

## Theme albums

Decided 2026-12-03/04 with the winter-2026 round. A **theme album** is an
Immich-only album named `Art - <Theme>` that cuts across the folders: its
pieces stay in their movement folders on the NAS (the folder scheme is
unchanged) and the album only groups them. The two so far:

- **Art - Winter** (46): 36 new winter pieces from the winter-2026 round plus
  10 that were already in the collection (Monet's *The Magpie*, *Frost at
  Giverny* and *Lavacourt under Snow*, Signac's *Snow, Boulevard de Clichy*,
  Pissarro's *Boulevard Montmartre on a Winter Morning*, Kustodiev's
  *Shrovetide*, Alma Thomas's *Winter Shadows*, Doolittle's *Doubled Back* and
  *Woodland Encounter*, Borcherding's *Alaska in Winter*).
- **Art - Christmas** (11): cozy, secular pieces only, no religious Christmas
  art. Kept apart from Winter so it can be switched off after the holidays.

A screen shows a theme album like any other: select it in that screen's
albums on the dashboard. The name matches `/^Art\b/`, so the build treats its
pieces as art (placards, never paired).

**Membership lives in the metadata.** Each member's entry in
`art-metadata.json` carries an optional `themeAlbums` list, for example
`["Art - Winter"]`. The build ignores it; it is the record a theme album is
rebuilt from (schema: [art-albums.md](art-albums.md#schema)).

**Rebuilding or filling a theme album.** Nothing in Immich moves assets into
albums automatically, for folder albums or theme albums: albums are filled
through the Immich API by `scripts/art_albums.py`. It derives every album from
what is on disk and in the repo: a **folder album** holds each asset of the
"Art (NAS)" library whose NAS folder has the album's name, and a **theme
album** holds each asset whose `originalFileName` (NFC) is an
`art-metadata.json` key with that album in its `themeAlbums`. It creates a
missing album and adds missing assets; it never removes an asset, deletes an
album or touches a file, matches names exactly, and refuses when two albums
share a name. So it works for any future round, and rebuilds the albums after
an Immich loss, with no decisions file (`--decisions` adds an optional
cross-check against one).

```
python3 -I scripts/art_albums.py status   # library count, busy Immich queues
python3 -I scripts/art_albums.py plan     # what apply would do (read-only)
python3 -I scripts/art_albums.py scan     # on-demand library scan (write key)
python3 -I scripts/art_albums.py apply    # create/fill the albums (write key)
```

`apply` refuses while any piece with metadata is not in Immich yet, or any
indexed piece has no metadata (`--partial` overrides).

**It needs a write key.** The project's `kitchen_display` key in `code/.env`
is read-only (the script reads `IMMICH_URL` and that key from there for
`status` and `plan`). Scans and album writes use a **persistent scoped key**
named `claude-art`, kept for future rounds, with 8 permissions: asset.read,
album.read, album.create, album.update, albumAsset.create, albumAsset.delete,
library.read and library.update. To save or replace it, run
`scripts/save-immich-key.sh` first: it prints the Immich steps and waits,
watching the clipboard (one window can't hold both the command and the key).
Then create the key in Immich (Account Settings > API Keys) and click Copy.
The script checks the key with Immich, writes it into
`~/.secrets/api-keys.env` as `IMMICH_WRITE_KEY` (replacing any earlier one),
lists any missing permission and clears the clipboard, without the key ever
showing on screen. `scripts/art_albums.py` reads `IMMICH_WRITE_KEY` from that
file itself (it parses the lines rather than sourcing the file); never paste
the key in chat.

## Immich external library: as configured

The external library is live. As set up:

- **Container mount:** the immich-server service in the Synology Container Manager
  compose mounts the NAS folder read-only -
  `- /volume1/Media/Art:/mnt/media/Art:ro`.
- **External Library "Art (NAS)":** import path `/mnt/media/Art`, exclusion
  pattern `**/_culled/**` (so the holding folder is indexed by nobody).
- **Scan:** 257 assets were scanned in at setup; each `originalFileName`
  matches its on-disk filename. The library **scans itself nightly at 00:00
  PT**; an on-demand scan goes through the API (library.update) with the
  scoped write key.
- **Albums:** the four `Art - <Movement>` albums were created and every asset
  assigned by its folder (Brooke Borcherding's album followed on 2026-08-14).
  A scan only indexes files: it does not put new assets into any album. Each
  round adds its new pieces to their albums through the Immich API.
- **Old managed album retired:** the previous managed-upload "Art 01" album was
  deleted and its 90 superseded assets trashed, leaving the external library as
  the single art path.

## Hi-res art on the TV

For **art assets only**, the build fetches the Immich **original**
(`GET /api/assets/{id}/original`) and downscales it to a 3840px long edge, writing
an `immich-<id>-hi.jpg` stub - so the 4K TV shows true high-resolution art.
Non-art photos still use the ~1920px preview (`?size=preview`); the kitchen panel
is ~1080p and unaffected.

Downscaling uses a CLI tool to keep the build free of npm image deps:
`vipsthumbnail` (libvips) on the Pi, `sips` on macOS for dev. It only ever shrinks
(never upscales), so masters smaller than 3840px are left as-is. Two dependencies
make this work: the **build host needs `libvips-tools`** installed (done on the
Pi), and the Pi's `pi-photo-refresh` Immich API key was granted **`asset.download`**
(needed to pull originals). The first build after adding art is heavier (it
downloads originals once); stubs are reused by filename afterward, so nightly runs
stay fast. (Implementation: `downloadOriginal()` in
`code/scripts/lib/immich.mjs`; a `resizeMaxEdge` helper plus the art hi-res path,
with a safe fallback to the preview, in
`code/scripts/build-photo-manifest.mjs`.)

## Per-piece lifecycle

1. **Acquire** into `_inbox/art-downloads/<batch>/` (never straight to the
   NAS). Tools per the style guide "Acquiring source images": `dezoomify-rs`
   for Google Arts & Culture, browser-UA GET for Wikimedia originals (one file
   at a time, 20 s or more apart), owning-museum open access, Sotheby's lot
   pages for contemporary works (not Christie's; see the style guide). Aim for
   the resolution floor: at least 3840 wide **and** 2160 tall, so the TV's
   Crop mode stays true 4K.
2. **Crop prints to the picture area:** woodblock prints and lithographs lose
   the paper margin, printed title, keyblock border and notched corners, so
   Crop mode looks right. Keep the uncropped original (the winter-2026 round
   kept them in `_originals/` folders in staging).
3. **Rename + propose:** canonical `Title - Artist Year.ext` (NFC), plus a
   proposed movement and draft title/artist/year. The name is frozen from here
   on.
4. **Review gate (the user):** Claude builds a self-contained review page;
   the current builder is `_review/art-review-winter/build_sheet.py`
   (gitignored, reusable): Full and Crop previews per piece with filename,
   proposed movement, copyright and draft metadata, and a Keep/Cut export to
   `art-decisions-<batch>.json` (into `_inbox/`). The user culls rejects and
   confirms or adjusts movements. **Nothing leaves staging until approved.**
5. **Curate metadata** for the kept pieces, per the style guide. Optionally set
   a `rights` field (`"public-domain"` / `"in-copyright"`) to retain copyright
   knowledge (display-neutral), and `themeAlbums` for pieces that belong to a
   theme album.
6. **File** approved pieces into the right NAS `Art/Art - <Movement>/` folder
   by rsync over `ssh nas`, with `--ignore-existing` so nothing already on the
   NAS is overwritten:
   `rsync -av --ignore-existing <files> nas:"'/volume1/Media/Art/Art - <Movement>/'"`.
   The remote path has spaces (and `&` or parentheses in some folder names),
   so it is quoted twice: once for the local shell and once for the remote
   shell (macOS ships openrsync, which hands the path to the remote shell).
   Run once with `-n` (dry run) first. All names NFC. Full-res; no downscaling at the
   source (only cap a true gigapixel monster if Immich's thumbnailer
   struggles; see the style guide "Sizing"). The build does its own 3840px
   downscale for the TV at manifest time (see "Hi-res art on the TV").
7. **Metadata to the hub first:** `scp -i ~/.ssh/sportsbox_nuc_ed25519
   art-metadata.json micro@nuc.local:C:/Services/FrameServer/`. The hub reads
   it fresh on every photo build, so no restart. This has to happen before any
   new piece reaches an album: a piece that is in an album without its
   metadata shows with no placard.
8. **Scan:** the "Art (NAS)" library scans itself nightly at 00:00 PT, or on
   demand with `python3 -I scripts/art_albums.py scan` (the `claude-art`
   write key); run `status` until the queues drain.
9. **Albums:** a scan does not put assets into albums.
   `python3 -I scripts/art_albums.py plan`, then `apply`, adds each new piece
   to its folder album and theme pieces to their theme albums, creating any
   album that does not exist yet (see "Theme albums"). Then, from
   `code/`, `node --env-file=.env scripts/art-metadata-check.mjs` should list
   nothing missing.
10. **Build:** the hub rebuilds photos nightly at 02:00 (or on demand with
    `POST http://nuc.local:8095/api/photos/refresh`); the screens pick up the
    new manifest after that.
11. **Clean up:** empty staging once Justin says so (decide first where the
    uncropped originals live). The `claude-art` key stays for the next round.

## Copyright

This is a personal display only the household views, so copyrighted and
public-domain art are treated identically - both archived, indexed, and shown. No
copyright-based separation. The optional `rights` metadata field is the only place
copyright status is recorded, and it does not affect display.

## Future

When a second frame arrives, the build host migrates from the Pi to the NAS (see
[photo-refresh-automation.md](photo-refresh-automation.md)) - the NAS already
holds Immich and the art masters, so the external library and this folder layout
carry over unchanged.
