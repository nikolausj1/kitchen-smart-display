// Tests for countdownParts.js, what the countdown panels share. Run from
// code/: node --test src/views/TodayLayouts/panels/countdownParts.test.mjs
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { artUrl, dayCount, emojiOf, hasArt, pickCountdown, titleOf } from './countdownParts.js'
import { countdownsFor } from '../lib/agenda.js'

const cd = (title, extra) => ({ id: title, title, daysLeft: 3, ...extra })

test('artUrl: hub paths go to the hub, full URLs stay as they are', () => {
  assert.match(artUrl('/countdown-art/a.png'), /\/countdown-art\/a\.png$/)
  assert.equal(artUrl('https://example.com/a.png'), 'https://example.com/a.png')
  assert.equal(artUrl('data:image/png;base64,AAAA'), 'data:image/png;base64,AAAA')
  for (const none of ['', '   ', null, undefined, 42]) assert.equal(artUrl(none), null)
})

test('emojiOf, titleOf, hasArt', () => {
  assert.equal(emojiOf({ emoji: ' \u{1F382} ' }), '\u{1F382}')
  assert.equal(emojiOf({ emoji: '' }), null)
  assert.equal(emojiOf(null), null)
  assert.equal(titleOf({ title: '  Fly to Minnesota ' }), 'Fly to Minnesota')
  assert.equal(titleOf({}), '')
  assert.equal(hasArt({ image: '/countdown-art/a.png' }), true)
  assert.equal(hasArt({ emoji: '\u{1F382}' }), true)
  assert.equal(hasArt({ image: null, emoji: null }), false)
  assert.equal(hasArt(null), false)
})

test('dayCount: the number and its word, as the tiles have always shown them', () => {
  assert.deepEqual(dayCount({ daysLeft: 12 }), { days: 12, today: false, text: '12', unit: 'DAYS' })
  assert.deepEqual(dayCount({ daysLeft: 1 }), { days: 1, today: false, text: '1', unit: 'DAY' })
  assert.deepEqual(dayCount({ daysLeft: 0 }), { days: 0, today: true, text: 'Today', unit: '' })
  assert.deepEqual(dayCount({ daysLeft: 2.6 }), { days: 3, today: false, text: '3', unit: 'DAYS' })
  assert.deepEqual(dayCount({ daysLeft: -2 }), { days: 0, today: true, text: 'Today', unit: '' })
  assert.deepEqual(dayCount({}), { days: null, today: false, text: '--', unit: 'DAYS' })
  assert.deepEqual(dayCount(null), { days: null, today: false, text: '--', unit: 'DAYS' })
})

test('dayCount: a multi-day event keeps Today and says how long is left', () => {
  const visit = { date: '2026-11-27', lastDate: '2026-11-29', daysLeft: 0 }
  assert.equal(dayCount({ ...visit, moreDays: 2 }).unit, '2 MORE DAYS')
  assert.equal(dayCount({ ...visit, moreDays: 1 }).unit, '1 MORE DAY')
  assert.equal(dayCount({ ...visit, moreDays: 0 }).unit, 'LAST DAY')
  assert.equal(dayCount({ ...visit, moreDays: 0 }).text, 'Today')
  assert.equal(dayCount({ date: '2026-11-27', lastDate: '2026-11-27', daysLeft: 0, moreDays: 0 }).unit, '')
  assert.equal(dayCount({ ...visit, daysLeft: 3, moreDays: null }).unit, 'DAYS')
})

test('countdownsFor: recounts at midnight and keeps a multi-day event through its last day', () => {
  const visit = { id: 'v', title: 'Nana & Pop', date: '2026-11-27', lastDate: '2026-11-29', daysLeft: 2, moreDays: null }
  const single = { id: 's', title: 'Party', date: '2026-11-26', lastDate: '2026-11-26', daysLeft: 1, moreDays: null }
  const on = (d) => countdownsFor([visit, single], new Date(2026, 10, d, 9))
  assert.deepEqual(on(26).map((c) => [c.id, c.daysLeft, c.moreDays]), [['v', 1, null], ['s', 0, 0]])
  assert.deepEqual(on(27).map((c) => [c.id, c.daysLeft, c.moreDays]), [['v', 0, 2]])
  assert.deepEqual(on(29).map((c) => [c.id, c.daysLeft, c.moreDays]), [['v', 0, 0]])
  assert.deepEqual(on(30), [])
  // An older hub's countdown (no lastDate) still drops after its day.
  assert.deepEqual(countdownsFor([{ id: 'o', date: '2026-11-26', daysLeft: 0 }], new Date(2026, 10, 27)), [])
})

test('pickCountdown: next is the first, the soonest', () => {
  const list = [cd('Fly to Minnesota'), cd('Last day of school')]
  assert.equal(pickCountdown(list, 'next', '').title, 'Fly to Minnesota')
  assert.equal(pickCountdown(list, 'anything', 'school').title, 'Fly to Minnesota')
  assert.equal(pickCountdown([], 'next'), null)
  assert.equal(pickCountdown(null, 'next'), null)
  assert.equal(pickCountdown([null, 7, cd('Real')], 'next').title, 'Real')
})

test('pickCountdown: by title, any case, spaces folded, the first match', () => {
  const list = [cd('Fly to Minnesota'), cd('Last day   of school'), cd('School picture day')]
  assert.equal(pickCountdown(list, 'title', 'SCHOOL').title, 'Last day   of school')
  assert.equal(pickCountdown(list, 'title', 'day of school').title, 'Last day   of school')
  assert.equal(pickCountdown(list, 'title', '  minnesota ').title, 'Fly to Minnesota')
  assert.equal(pickCountdown(list, 'title', 'dentist'), null)
  // Nothing typed yet: nothing picked.
  assert.equal(pickCountdown(list, 'title', ''), null)
  assert.equal(pickCountdown(list, 'title', '   '), null)
  assert.equal(pickCountdown(list, 'title', null), null)
})
