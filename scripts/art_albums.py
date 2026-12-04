#!/usr/bin/env python3
"""Fill the Immich art albums from the NAS folders and art-metadata.json.

Two kinds of album, both rebuildable from what is on disk and in the repo
(docs/designs/art-collection-lifecycle.md):

  folder albums  every asset of the "Art (NAS)" external library belongs to
                 the album named like its NAS folder: originalPath
                 /mnt/media/Art/<album name>/<file>.
  theme albums   every art-metadata.json entry (keyed by originalFileName,
                 NFC) belongs to each album in its optional `themeAlbums`.

Usage (run from anywhere; stdlib only):
  python3 -I scripts/art_albums.py status   library count, busy Immich queues
  python3 -I scripts/art_albums.py plan     what apply would do (read-only)
  python3 -I scripts/art_albums.py scan     start a library scan (write key)
  python3 -I scripts/art_albums.py apply    create missing albums, add missing
                                            assets (write key)
Options:
  --decisions FILE  also cross-check a review export's keep list
                    (_inbox/art-decisions-<batch>.json) against the library
                    and the metadata. plan and apply.
  --partial         let apply go ahead although some pieces are not in Immich
                    yet or lack metadata (normally it refuses).

Keys: IMMICH_URL and the read-only IMMICH_API_KEY come from code/.env; the
write key IMMICH_WRITE_KEY from ~/.secrets/api-keys.env (saved there by
scripts/save-immich-key.sh; SECRETS_FILE overrides the path). Variables
already in the environment win. Key values are never printed.

Safety: exact path and name matches only; refuses when two albums share a
target name; only ever adds (never removes an asset from an album, deletes an
album or touches a file); adding twice is harmless.
"""
import json
import os
import sys
import unicodedata
import urllib.error
import urllib.request

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CODE_ENV = os.path.join(REPO, 'code', '.env')
SECRETS = os.environ.get('SECRETS_FILE') or os.path.expanduser('~/.secrets/api-keys.env')
METADATA = os.path.join(REPO, 'art-metadata.json')
LIBRARY_ID = 'ca637087-95b3-4469-9755-3b13a330a5db'  # external library "Art (NAS)"
MOUNT = '/mnt/media/Art/'                             # its import path in the container
ALBUM_PREFIX = 'Art - '                               # every art album; the build matches /^Art\b/
CHUNK = 500


class Refuse(Exception):
    """A clear stop: printed without a traceback, exit 1."""


def nfc(s):
    return unicodedata.normalize('NFC', s or '')


def read_env_file(path):
    """KEY=VALUE lines, parsed here rather than sourced (not every line of
    api-keys.env is valid shell). Lines that do not parse are skipped
    silently, so nothing from the file is ever echoed."""
    out = {}
    try:
        with open(path, encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith('#') or '=' not in line:
                    continue
                if line.startswith('export '):
                    line = line[7:].lstrip()
                k, v = line.split('=', 1)
                k, v = k.strip(), v.strip()
                if len(v) >= 2 and v[0] == v[-1] and v[0] in '"\'':
                    v = v[1:-1]
                if k.replace('_', '').isalnum():
                    out[k] = v
    except OSError:
        pass
    return out


def setting(name, path):
    return os.environ.get(name) or read_env_file(path).get(name, '')


URL = setting('IMMICH_URL', CODE_ENV).rstrip('/')


def key_for(write):
    if write:
        k = setting('IMMICH_WRITE_KEY', SECRETS)
        if not k:
            raise Refuse(f'IMMICH_WRITE_KEY is not set (looked in the environment and {SECRETS}). '
                         'Save the scoped key with scripts/save-immich-key.sh first. Nothing was changed.')
    else:
        k = setting('IMMICH_API_KEY', CODE_ENV)
        if not k:
            raise Refuse(f'IMMICH_API_KEY is not set (looked in the environment and {CODE_ENV}).')
    if not URL:
        raise Refuse(f'IMMICH_URL is not set (looked in the environment and {CODE_ENV}).')
    return k


def call(method, path, body=None, write=False):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(URL + path, data=data, method=method, headers={
        'x-api-key': key_for(write), 'Accept': 'application/json',
        'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {'status': r.status}
    except urllib.error.HTTPError as e:
        raise Refuse(f'{method} {path} -> HTTP {e.code}: {e.read()[:300].decode("utf-8", "replace")}')
    except urllib.error.URLError as e:
        raise Refuse(f'{method} {path} -> cannot reach Immich: {e.reason}')


def search_all(body):
    """POST /api/search/metadata, every page (page numbers work on v2 and v3)."""
    out, page = [], 1
    while page:
        d = call('POST', '/api/search/metadata', {**body, 'page': page, 'size': 1000})
        items = (d.get('assets') or {}).get('items')
        if not isinstance(items, list):
            raise Refuse('unexpected search response (no assets.items); Immich API change?')
        out += items
        nxt = d['assets'].get('nextPage')
        page = int(nxt) if nxt and int(nxt) > page else None
    return out


# --- what should be where -----------------------------------------------------

def library_assets():
    """{relative path: asset} for the live images of the art library."""
    out = {}
    for a in search_all({'libraryId': LIBRARY_ID}):
        p = a.get('originalPath') or ''
        if a.get('type') != 'IMAGE' or a.get('isTrashed') or not p.startswith(MOUNT):
            continue
        out[nfc(p[len(MOUNT):])] = a
    return out


def load_metadata():
    with open(METADATA, encoding='utf-8') as f:
        pieces = json.load(f).get('pieces') or {}
    return {nfc(k): v for k, v in pieces.items()}


def build_plan(decisions_path=None):
    lib = library_assets()
    meta = load_metadata()
    by_name, notes, problems = {}, [], []
    for rel, a in lib.items():
        by_name.setdefault(rel.rsplit('/', 1)[-1], []).append(rel)

    want = {}  # album name -> set of asset ids
    for rel, a in sorted(lib.items()):
        if '/' not in rel or rel.count('/') > 1:
            notes.append(f'not in a top-level album folder, left out: {rel}')
            continue
        folder = rel.split('/', 1)[0]
        if not folder.startswith(ALBUM_PREFIX):
            notes.append(f'folder name does not start with "{ALBUM_PREFIX}", left out: {rel}')
            continue
        want.setdefault(folder, set()).add(a['id'])

    not_in_immich = sorted(n for n in meta if n not in by_name)
    no_metadata = sorted(r for r in lib if r.rsplit('/', 1)[-1] not in meta)
    for name, v in sorted(meta.items()):
        for theme in v.get('themeAlbums') or []:
            if not theme.startswith(ALBUM_PREFIX):
                problems.append(f'theme album name must start with "{ALBUM_PREFIX}": {theme!r} on {name}')
                continue
            want.setdefault(theme, set())
            rels = by_name.get(name, [])
            if len(rels) > 1:
                problems.append(f'{name} is in {len(rels)} folders ({", ".join(rels)}); fix the NAS first')
            elif rels:
                want[theme].add(lib[rels[0]]['id'])

    pending = {}  # album name -> members not in Immich yet (theme albums)
    for name in not_in_immich:
        for theme in meta[name].get('themeAlbums') or []:
            pending.setdefault(theme, []).append(name)

    if decisions_path:
        with open(decisions_path, encoding='utf-8') as f:
            keep = json.load(f).get('keep') or []
        unscanned = 0
        for k in keep:
            fn, rel = nfc(k.get('file')), nfc(f"{k.get('movementFolder')}/{k.get('file')}")
            if fn not in meta:
                problems.append(f'decisions: no art-metadata.json entry for {fn}')
            elif k.get('album') and k['album'] not in (meta[fn].get('themeAlbums') or []):
                notes.append(f'decisions: {fn} says {k["album"]}, metadata themeAlbums say '
                             f'{meta[fn].get("themeAlbums") or "none"}')
            if rel not in lib:
                unscanned += 1
                if fn in by_name:
                    problems.append(f'decisions: {fn} is indexed at {by_name[fn][0]}, not {rel}')
        notes.append(f'decisions: {len(keep)} keep entries cross-checked, '
                     f'{unscanned} not at their folder in Immich yet')

    albums = {}
    for a in call('GET', '/api/albums'):
        albums.setdefault(a['albumName'], []).append(a)
    rows = []
    for name in sorted(want):
        have = albums.get(name, [])
        if len(have) > 1:
            problems.append(f'{len(have)} albums are named {name!r}; merge them in Immich first')
            rows.append((name, None, set(), want[name]))
            continue
        current = set()
        if have:
            current = {a['id'] for a in search_all({'albumIds': [have[0]['id']]})}
        rows.append((name, have[0] if have else None, current, want[name]))
    return {'rows': rows, 'pending': pending, 'not_in_immich': not_in_immich,
            'no_metadata': no_metadata, 'notes': notes, 'problems': problems, 'library': len(lib)}


def show(plan):
    print(f'library "Art (NAS)": {plan["library"]} images')
    for name, album, current, want in plan['rows']:
        add = len(want - current)
        extra = len(current - want)
        if album is None:
            state = 'will create' if add else 'missing, nothing to add yet'
            print(f'  {name}: {state}, +{add}')
        else:
            print(f'  {name}: {album["id"]}, {len(current)} now, +{add}'
                  + (f' ({extra} not expected; left alone)' if extra else ''))
        if plan['pending'].get(name):
            print(f'      + {len(plan["pending"][name])} more once scanned (listed below)')
    if plan['not_in_immich']:
        print(f'not in Immich yet (metadata entry, no indexed file): {len(plan["not_in_immich"])}')
        for n in plan['not_in_immich']:
            print(f'  - {n}')
    if plan['no_metadata']:
        print(f'indexed but no art-metadata.json entry (would show without a placard): {len(plan["no_metadata"])}')
        for n in plan['no_metadata']:
            print(f'  - {n}')
    for n in plan['notes']:
        print('note:', n)
    for p in plan['problems']:
        print('PROBLEM:', p)


# --- commands -----------------------------------------------------------------

def cmd_status():
    s = call('GET', f'/api/libraries/{LIBRARY_ID}/statistics')
    print(f'library "Art (NAS)": {s.get("photos")} photos, {s.get("videos")} videos')
    busy = {q['name']: q['statistics'] for q in call('GET', '/api/queues')
            if q['statistics'].get('active') or q['statistics'].get('waiting')}
    print('busy queues:', ', '.join(f'{k} {v["active"]} active / {v["waiting"]} waiting'
                                    for k, v in busy.items()) or 'none (drained)')


def cmd_apply(decisions_path, partial):
    key_for(write=True)  # refuse before reading or writing anything
    plan = build_plan(decisions_path)
    show(plan)
    if plan['problems']:
        raise Refuse('problems above; nothing was changed.')
    if (plan['not_in_immich'] or plan['no_metadata']) and not partial:
        raise Refuse('some pieces are not in Immich yet or have no metadata (above). Scan, wait for '
                     'the queues to drain (status), curate, then run again; --partial to go ahead '
                     'anyway. Nothing was changed.')
    for name, album, current, want in plan['rows']:
        ids = sorted(want - current)
        if not ids:
            continue
        if album is None:
            made = call('POST', '/api/albums', {'albumName': name, 'assetIds': ids[:CHUNK]}, write=True)
            album_id, done = made['id'], len(ids[:CHUNK])
            print(f'created {name}: {album_id} with {done}')
            ids = ids[CHUNK:]
        else:
            album_id = album['id']
        added = dup = 0
        for i in range(0, len(ids), CHUNK):
            for r in call('PUT', f'/api/albums/{album_id}/assets', {'ids': ids[i:i + CHUNK]}, write=True):
                if r.get('success'):
                    added += 1
                elif r.get('error') == 'duplicate':
                    dup += 1
                else:
                    print(f'  failed: {r.get("id")} {r.get("error")} {r.get("errorMessage") or ""}')
        if added or dup:
            print(f'{name}: added {added}, already there {dup}')


def main(argv):
    args = list(argv)
    decisions = None
    if '--decisions' in args:
        i = args.index('--decisions')
        if i + 1 >= len(args):
            raise Refuse('--decisions needs a file')
        decisions = args[i + 1]
        del args[i:i + 2]
    partial = '--partial' in args
    args = [a for a in args if a != '--partial']
    cmd = args[0] if args else ''
    if cmd == 'status':
        cmd_status()
    elif cmd == 'plan':
        show(build_plan(decisions))
    elif cmd == 'scan':
        key_for(write=True)
        call('POST', f'/api/libraries/{LIBRARY_ID}/scan', write=True)
        print('scan started; run status until the queues drain')
    elif cmd == 'apply':
        cmd_apply(decisions, partial)
    else:
        print(__doc__)
        return 2
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main(sys.argv[1:]))
    except Refuse as e:
        print(f'refused: {e}', file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
