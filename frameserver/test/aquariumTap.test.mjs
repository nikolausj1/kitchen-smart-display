// aquariumTap.test.mjs - "tap the glass" (lib/aquariumTap.mjs): the POST a
// Home Assistant automation sends when the TV's vibration sensor fires, and
// the long-poll the Apple TV holds open while the Aquarium is on screen.
// See docs/designs/aquarium-tap-the-glass.md. No network: a fake clock, and
// real (short) timers only for the long-poll timeouts.

import { describe, it } from 'node:test'
import assert from 'node:assert/strict'
import { createAquariumTap, normalizeTap, waitMs, DEFAULT_STRENGTH } from '../lib/aquariumTap.mjs'

function clock(start = Date.parse('2026-11-13T08:00:00.000Z')) {
  let t = start
  const now = () => t
  now.advance = (ms) => { t += ms }
  return now
}

describe('normalizeTap', () => {
  it('accepts the four sides, case and spaces aside', () => {
    assert.deepEqual(normalizeTap({ side: 'left', strength: 0.4 }), { side: 'left', strength: 0.4 })
    assert.deepEqual(normalizeTap({ side: ' RIGHT ', strength: 1 }), { side: 'right', strength: 1 })
    assert.equal(normalizeTap({ side: 'front' }).side, 'front')
    assert.equal(normalizeTap({ side: 'unknown' }).side, 'unknown')
  })

  it('anything else, or no body, is an unknown side at the default strength', () => {
    assert.deepEqual(normalizeTap({ side: 'top' }), { side: 'unknown', strength: DEFAULT_STRENGTH })
    assert.deepEqual(normalizeTap({}), { side: 'unknown', strength: DEFAULT_STRENGTH })
    assert.deepEqual(normalizeTap(null), { side: 'unknown', strength: DEFAULT_STRENGTH })
    assert.deepEqual(normalizeTap([1, 2]), { side: 'unknown', strength: DEFAULT_STRENGTH })
  })

  it('strength: numeric strings (Home Assistant templates) work, values clamp to 0..1', () => {
    assert.equal(normalizeTap({ strength: '0.25' }).strength, 0.25)
    assert.equal(normalizeTap({ strength: 7 }).strength, 1)
    assert.equal(normalizeTap({ strength: -2 }).strength, 0)
    assert.equal(normalizeTap({ strength: '' }).strength, DEFAULT_STRENGTH)
  })

  it('a strength that is not a number is an error', () => {
    assert.ok(normalizeTap({ strength: 'hard' }).error)
    assert.ok(normalizeTap({ strength: {} }).error)
  })
})

describe('waitMs', () => {
  it('defaults to 25 s and clamps to 1..55 s', () => {
    assert.equal(waitMs(null), 25_000)
    assert.equal(waitMs(''), 25_000)
    assert.equal(waitMs('abc'), 25_000)
    assert.equal(waitMs('10'), 10_000)
    assert.equal(waitMs('0'), 1_000)
    assert.equal(waitMs('600'), 55_000)
  })
})

describe('createAquariumTap', () => {
  it('starts empty: seq 0, no tap', () => {
    const taps = createAquariumTap({ now: clock() })
    assert.deepEqual(taps.current(), { seq: 0, tap: null })
    assert.equal(taps.stateEntry(), null)
  })

  it('record() timestamps the tap and bumps seq; current() reports its age', () => {
    const now = clock()
    const taps = createAquariumTap({ now })
    const r = taps.record({ side: 'left', strength: 0.6 })
    assert.equal(r.status, 200)
    assert.deepEqual(r.body, { ok: true, tap: { seq: 1, side: 'left', strength: 0.6, at: '2026-11-13T08:00:00.000Z', ageMs: 0 } })
    now.advance(400)
    assert.deepEqual(taps.current(), { seq: 1, tap: { seq: 1, side: 'left', strength: 0.6, at: '2026-11-13T08:00:00.000Z', ageMs: 400 } })
    assert.equal(taps.stateEntry().ageMs, 400)
  })

  it('a bad strength is a 400 and records nothing', () => {
    const taps = createAquariumTap({ now: clock() })
    assert.deepEqual(taps.record({ strength: 'loud' }), { status: 400, body: { ok: false, error: 'strength must be a number from 0 to 1' } })
    assert.equal(taps.current().seq, 0)
  })

  it('the same knock reported twice within 250 ms is delivered once', () => {
    const now = clock()
    const taps = createAquariumTap({ now })
    taps.record({ side: 'front' })
    now.advance(120)
    const again = taps.record({ side: 'front' })
    assert.equal(again.body.deduped, true)
    assert.equal(taps.current().seq, 1)
    now.advance(300)
    taps.record({ side: 'front' })
    assert.equal(taps.current().seq, 2)
    assert.equal(taps.brief().received, 3)
    assert.equal(taps.brief().deduped, 1)
  })

  it('next() without since answers at once with the current seq (the client syncs)', async () => {
    const taps = createAquariumTap({ now: clock() })
    assert.deepEqual(await taps.next({}).promise, { seq: 0, tap: null })
    taps.record({ side: 'right', strength: 1 })
    const r = await taps.next({ since: undefined }).promise
    assert.equal(r.seq, 1)
    assert.equal(r.tap.side, 'right')
  })

  it('next() behind the hub answers at once with the newest tap', async () => {
    const taps = createAquariumTap({ now: clock() })
    taps.record({ side: 'left' })
    const r = await taps.next({ since: '0' }).promise
    assert.equal(r.seq, 1)
    assert.equal(r.tap.side, 'left')
  })

  it('next() ahead of the hub (the hub restarted) answers at once so the client resyncs', async () => {
    const taps = createAquariumTap({ now: clock() })
    assert.deepEqual(await taps.next({ since: '57' }).promise, { seq: 0, tap: null })
  })

  it('a waiting next() is answered the moment a tap is recorded', async () => {
    const now = clock()
    const taps = createAquariumTap({ now })
    const a = taps.next({ since: 0, timeoutMs: 5000 })
    const b = taps.next({ since: 0, timeoutMs: 5000 })
    assert.equal(taps.brief().waiting, 2)
    taps.record({ side: 'front', strength: 0.3 })
    const [ra, rb] = await Promise.all([a.promise, b.promise])
    assert.equal(ra.seq, 1)
    assert.equal(ra.tap.side, 'front')
    assert.equal(ra.tap.ageMs, 0)
    assert.deepEqual(rb, ra)
    assert.equal(taps.brief().waiting, 0)
  })

  it('a waiting next() times out with tap null and the unchanged seq', async () => {
    const taps = createAquariumTap({ now: clock() })
    const t0 = Date.now()
    const r = await taps.next({ since: 0, timeoutMs: 30 }).promise
    assert.deepEqual(r, { seq: 0, tap: null })
    assert.ok(Date.now() - t0 >= 25)
    assert.equal(taps.brief().waiting, 0)
  })

  it('cancel() (the socket closed) drops the waiter', async () => {
    const taps = createAquariumTap({ now: clock() })
    const w = taps.next({ since: 0, timeoutMs: 5000 })
    assert.equal(taps.brief().waiting, 1)
    w.cancel()
    assert.deepEqual(await w.promise, { seq: 0, tap: null })
    assert.equal(taps.brief().waiting, 0)
    // a later tap does not throw on the dropped waiter
    assert.equal(taps.record({}).status, 200)
  })

  it('a deduped report does not wake waiters again', async () => {
    const now = clock()
    const taps = createAquariumTap({ now })
    taps.record({ side: 'left' })
    const w = taps.next({ since: 1, timeoutMs: 40 })
    now.advance(50)
    taps.record({ side: 'left' })
    assert.deepEqual(await w.promise, { seq: 1, tap: null })
  })
})
