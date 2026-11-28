import { hubUrl } from '../../../lib/hub.js'

// countdownParts.js - what the countdown panels share, as plain functions:
// the tiles (CountdownsPanel.jsx), the art-above card (CountdownCard.jsx) and
// the single countdown (CountdownPanel.jsx). Pure, so Node can test it
// (countdownParts.test.mjs).
//
// A countdown is the hub's (GET /api/calendar, frameserver/lib/countdowns.mjs,
// with daysLeft recounted by lib/agenda.js countdownsFor):
//   { id, title, date, lastDate, daysLeft, moreDays, image, emoji, calendarLabel,
//     color, tileColor }

// '/countdown-art/x.png' -> the hub's URL for it. Absolute and data: URLs are
// left alone, so a fixture can point anywhere.
export function artUrl(image) {
  if (typeof image !== 'string' || !image.trim()) return null
  const s = image.trim()
  if (/^(https?:|data:|blob:)/i.test(s)) return s
  return hubUrl(s)
}

// The emoji a countdown can show for art, or null.
export function emojiOf(countdown) {
  const e = countdown && countdown.emoji
  return typeof e === 'string' && e.trim() ? e.trim() : null
}

// The title a countdown shows ('' for none: the tile says "Countdown").
export function titleOf(countdown) {
  const t = countdown && countdown.title
  return typeof t === 'string' ? t.trim() : ''
}

// Does the countdown have art to show (a picture or an emoji)? A picture that
// then fails to load leaves one with no art: the card finds that out itself.
export function hasArt(countdown) {
  return !!artUrl(countdown && countdown.image) || !!emojiOf(countdown)
}

// dayCount(countdown) -> { days, today, text, unit }: the number a tile shows
// and the word under it. '--' and DAYS with no count, the word Today on the
// day, then DAY and DAYS. On a multi-day event's days (moreDays set, lib/
// agenda.js countdownsFor) Today stays and the unit says how long is left:
// '2 MORE DAYS', '1 MORE DAY', then 'LAST DAY'; a one-day event has no unit.
export function dayCount(countdown) {
  const n = countdown && countdown.daysLeft
  const days = typeof n === 'number' && Number.isFinite(n) ? Math.max(0, Math.round(n)) : null
  if (days == null) return { days, today: false, text: '--', unit: 'DAYS' }
  if (days === 0) return { days, today: true, text: 'Today', unit: moreUnit(countdown) }
  return { days, today: false, text: String(days), unit: days === 1 ? 'DAY' : 'DAYS' }
}

function moreUnit(countdown) {
  const m = countdown && countdown.moreDays
  if (typeof m !== 'number' || !Number.isFinite(m) || m < 0) return ''
  const multi = typeof countdown.lastDate === 'string' && countdown.lastDate > (countdown.date || '')
  if (!multi) return ''
  const more = Math.round(m)
  if (more === 0) return 'LAST DAY'
  return `${more} MORE ${more === 1 ? 'DAY' : 'DAYS'}`
}

function folded(s) {
  return s.replace(/\s+/g, ' ').trim().toLowerCase()
}

// pickCountdown(countdowns, pick, titleMatch) -> the one countdown the single
// countdown panel shows, or null:
//   'next'   (and anything else) the first, the soonest (the hub sorts them)
//   'title'  the first whose title holds titleMatch, any case, spaces
//            folded; none while titleMatch is empty
// The title is the one the tile shows: an event's `label:` when it has one.
export function pickCountdown(countdowns, pick, titleMatch) {
  const list = (Array.isArray(countdowns) ? countdowns : []).filter((c) => c && typeof c === 'object')
  if (pick !== 'title') return list.length ? list[0] : null
  const q = typeof titleMatch === 'string' ? folded(titleMatch) : ''
  if (!q) return null
  for (let i = 0; i < list.length; i++) {
    if (folded(titleOf(list[i])).indexOf(q) >= 0) return list[i]
  }
  return null
}
