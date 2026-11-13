// aquariumTap.mjs - "tap the glass": a knock on the living room TV scares the
// Aquarium's fish (docs/designs/aquarium-tap-the-glass.md).
//
// A Zigbee vibration sensor on the TV's frame fires a Home Assistant
// automation, which calls POST /api/aquarium/tap {side, strength}. The hub
// timestamps the tap and hands it at once to every Apple TV that is waiting
// on GET /api/aquarium/tap/next (a long-poll the TV holds open only while the
// Aquarium backdrop is on screen). The last tap also rides /api/state as
// `aquariumTap` (the house state), for anything that only polls.
//
//   POST /api/aquarium/tap         {side?, strength?} -> {ok, tap} (or
//                                  {ok, deduped: true, tap} inside the window)
//   GET  /api/aquarium/tap         {seq, tap}: the last tap with its age
//   GET  /api/aquarium/tap/next?since=N&timeout=S
//                                  answers as soon as there is a tap newer
//                                  than seq N (at once if there already is),
//                                  else {seq, tap: null} after S seconds
//                                  (default 25, at most 55). No `since`, or a
//                                  `since` ahead of the hub (it restarted),
//                                  answers at once with the current seq.
//
// side: left | right | front | unknown (anything else is unknown). strength:
// 0..1 (a number or a numeric string; Home Assistant templates send strings),
// default 0.7. A tap within `dedupeMs` (250) of the previous one is the same
// knock reported twice and is not delivered again.
//
// No auth, like every other hub route: LAN-only service (see server.mjs).
// In memory only: a tap is worth something for about a second, so nothing is
// written to disk and a restart starts again at seq 0.
//
// Pure apart from the timers of waiting long-polls; `now` is injectable for
// tests. server.mjs does the HTTP.

export const SIDES = ['left', 'right', 'front', 'unknown']
export const DEFAULT_STRENGTH = 0.7
export const DEFAULT_WAIT_S = 25
export const MAX_WAIT_S = 55

// A POST body -> {side, strength} or {error}.
export function normalizeTap(body) {
  const b = body && typeof body === 'object' && !Array.isArray(body) ? body : {}
  const rawSide = typeof b.side === 'string' ? b.side.trim().toLowerCase() : ''
  const side = SIDES.includes(rawSide) ? rawSide : 'unknown'
  let strength = DEFAULT_STRENGTH
  if (b.strength !== undefined && b.strength !== null && b.strength !== '') {
    const n = typeof b.strength === 'number' ? b.strength : Number(String(b.strength).trim())
    if (!Number.isFinite(n)) return { error: 'strength must be a number from 0 to 1' }
    strength = Math.min(1, Math.max(0, n))
  }
  return { side, strength: Math.round(strength * 1000) / 1000 }
}

// The wait a long-poll asked for, in ms: default 25 s, clamped to 1..55 s.
export function waitMs(timeoutParam) {
  const n = Number(timeoutParam)
  const s = Number.isFinite(n) && timeoutParam !== null && timeoutParam !== '' ? n : DEFAULT_WAIT_S
  return Math.round(Math.min(MAX_WAIT_S, Math.max(1, s)) * 1000)
}

export function createAquariumTap({ now = () => Date.now(), dedupeMs = 250 } = {}) {
  let seq = 0
  let last = null // {seq, side, strength, atMs, source}
  let received = 0
  let deduped = 0
  const waiters = new Set() // {since, resolve, timer}

  function view(tap, at = now()) {
    if (!tap) return null
    return {
      seq: tap.seq,
      side: tap.side,
      strength: tap.strength,
      at: new Date(tap.atMs).toISOString(),
      // The TV compares this, not `at`, so its clock and the hub's may differ.
      ageMs: Math.max(0, at - tap.atMs),
    }
  }

  function current() {
    return { seq, tap: view(last) }
  }

  // POST body -> {status, body}. Wakes every waiting long-poll.
  function record(body) {
    const n = normalizeTap(body)
    if (n.error) return { status: 400, body: { ok: false, error: n.error } }
    const t = now()
    received += 1
    if (last && t - last.atMs < dedupeMs) {
      deduped += 1
      return { status: 200, body: { ok: true, deduped: true, tap: view(last, t) } }
    }
    seq += 1
    last = { seq, side: n.side, strength: n.strength, atMs: t }
    const out = view(last, t)
    for (const w of [...waiters]) {
      if (w.since < seq) settle(w, { seq, tap: out })
    }
    return { status: 200, body: { ok: true, tap: out } }
  }

  function settle(w, body) {
    if (!waiters.has(w)) return
    waiters.delete(w)
    clearTimeout(w.timer)
    w.resolve(body)
  }

  // A long-poll. Resolves {seq, tap} (tap null on a timeout or a resync).
  // `onClose(cancel)` lets the caller drop the waiter when the socket closes.
  function next({ since, timeoutMs = DEFAULT_WAIT_S * 1000 } = {}) {
    const s = Number.parseInt(since, 10)
    // first call (no since), or the hub restarted under the client: resync now
    if (!Number.isFinite(s) || s > seq) return { promise: Promise.resolve(current()), cancel: () => {} }
    if (s < seq) return { promise: Promise.resolve({ seq, tap: view(last) }), cancel: () => {} }
    let w
    const promise = new Promise((resolve) => {
      w = { since: s, resolve, timer: null }
      w.timer = setTimeout(() => settle(w, { seq, tap: null }), timeoutMs)
      waiters.add(w)
    })
    return { promise, cancel: () => settle(w, { seq, tap: null }) }
  }

  // For /api/state: the last tap, or null.
  function stateEntry() {
    return view(last)
  }

  function brief() {
    return { seq, received, deduped, waiting: waiters.size, last: view(last) }
  }

  return { record, current, next, stateEntry, brief }
}
