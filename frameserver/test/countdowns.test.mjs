// countdowns.test.mjs - the Entry board's hand-marked countdown tiles.
//
// docs/designs/entry-board.md is the source of truth for the marker syntax
// and the art-matching precedence tested here; the `color:` directive is
// docs/designs/panels-and-controls.md's (chunk 2, countdown tiles).

import { describe, it } from 'node:test'
import assert from 'node:assert/strict'
import {
  descriptionText,
  parseCountdownMarker,
  tileColor,
  TILE_COLORS,
  titleEmoji,
  stripEmoji,
  artName,
  matchArt,
  daysBetween,
  buildCountdowns,
} from '../lib/countdowns.mjs'

// WCAG 2 contrast of a '#rrggbb' against white.
function contrastWithWhite(hex) {
  const lin = (c) => {
    const v = c / 255
    return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)
  }
  const n = parseInt(hex.slice(1), 16)
  const l = 0.2126 * lin((n >> 16) & 255) + 0.7152 * lin((n >> 8) & 255) + 0.0722 * lin(n & 255)
  return 1.05 / (l + 0.05)
}

describe('descriptionText', () => {
  it('turns <br> into newlines', () => {
    assert.equal(descriptionText('Line1<br>Line2<br/>Line3'), 'Line1\nLine2\nLine3')
  })

  it('turns block tags into newlines and strips other tags', () => {
    assert.equal(descriptionText('<p>Para1</p><p>Para2</p>'), '\nPara1\n\nPara2\n')
    assert.equal(descriptionText('plain <b>bold</b> text'), 'plain bold text')
  })

  it('decodes named and numeric entities, &amp; last so double-encoding survives', () => {
    assert.equal(descriptionText('A &amp; B &lt;tag&gt; &quot;q&quot; &#39;s&#39;'), `A & B <tag> "q" 's'`)
    assert.equal(descriptionText('&amp;lt;'), '&lt;')
    assert.equal(descriptionText('&#65;&#x42;'), 'AB')
  })

  it('returns empty string for null/empty input', () => {
    assert.equal(descriptionText(null), '')
    assert.equal(descriptionText(''), '')
    assert.equal(descriptionText(undefined), '')
  })
})

describe('parseCountdownMarker', () => {
  it('returns null when there is no marker', () => {
    assert.equal(parseCountdownMarker('just a normal event'), null)
    assert.equal(parseCountdownMarker(''), null)
    assert.equal(parseCountdownMarker(null), null)
  })

  it('bare "countdown" uses the default lead days', () => {
    assert.deepEqual(parseCountdownMarker('countdown'), { leadDays: 30, label: null, image: null, color: null })
    assert.deepEqual(parseCountdownMarker('countdown', { defaultLeadDays: 10 }), { leadDays: 10, label: null, image: null, color: null })
  })

  it('"countdown 14" is 14 days', () => {
    assert.deepEqual(parseCountdownMarker('countdown 14'), { leadDays: 14, label: null, image: null, color: null })
  })

  it('"countdown = 14 days" is 14 days', () => {
    assert.deepEqual(parseCountdownMarker('countdown = 14 days'), { leadDays: 14, label: null, image: null, color: null })
  })

  it('"countdown: 2 weeks" is 14 days', () => {
    assert.deepEqual(parseCountdownMarker('countdown: 2 weeks'), { leadDays: 14, label: null, image: null, color: null })
  })

  it('"countdown 1 month" is 30 days', () => {
    assert.deepEqual(parseCountdownMarker('countdown 1 month'), { leadDays: 30, label: null, image: null, color: null })
  })

  it('tolerates extra whitespace between the number and the unit', () => {
    assert.deepEqual(parseCountdownMarker('countdown   7   weeks'), { leadDays: 49, label: null, image: null, color: null })
  })

  it('is a whole-word match: "countdowns" and "notcountdown" do not match', () => {
    assert.equal(parseCountdownMarker('countdowns are fun'), null)
    assert.equal(parseCountdownMarker('notcountdown here'), null)
  })

  it('reads label: and image: from their own lines', () => {
    const marker = parseCountdownMarker('countdown 5\nlabel: Minnesota!\nimage: airplane')
    assert.deepEqual(marker, { leadDays: 5, label: 'Minnesota!', image: 'airplane', color: null })
  })

  it('splits a label/image pair sharing one line at the second keyword', () => {
    const marker = parseCountdownMarker('countdown\nlabel: Trip image: mark_kim')
    assert.deepEqual(marker, { leadDays: 30, label: 'Trip', image: 'mark_kim', color: null })
  })

  it('"image: none" is captured verbatim (matchArt interprets it)', () => {
    assert.deepEqual(parseCountdownMarker('countdown\nimage: none'), { leadDays: 30, label: null, image: 'none', color: null })
  })

  it('reads the marker out of HTML (Google stores descriptions as HTML)', () => {
    const marker = parseCountdownMarker('countdown 7<br>label: Test')
    assert.deepEqual(marker, { leadDays: 7, label: 'Test', image: null, color: null })
  })

  it('is case-insensitive and can sit anywhere in the description', () => {
    const marker = parseCountdownMarker('Some preamble text. COUNTDOWN 3 more notes after.')
    assert.equal(marker.leadDays, 3)
  })

  it('truncates an overlong label to 80 characters', () => {
    const long = 'x'.repeat(200)
    const marker = parseCountdownMarker(`countdown\nlabel: ${long}`)
    assert.equal(marker.label.length, 80)
  })

  it('reads color: beside label: and image:, on its own line', () => {
    const marker = parseCountdownMarker('countdown 5\nlabel: Minnesota!\nimage: minnesota\ncolor: green')
    assert.deepEqual(marker, { leadDays: 5, label: 'Minnesota!', image: 'minnesota', color: TILE_COLORS.green })
  })

  it('takes #rrggbb and #rgb in any case, with : or =, as lowercase #rrggbb', () => {
    assert.equal(parseCountdownMarker('countdown\ncolor: #2F80ED').color, '#2f80ed')
    assert.equal(parseCountdownMarker('countdown\ncolor = #0F0').color, '#00ff00')
    assert.equal(parseCountdownMarker('countdown\nCOLOR:#abc').color, '#aabbcc')
  })

  it('takes a palette name in any case, and the colour: spelling', () => {
    assert.equal(parseCountdownMarker('countdown\ncolor: Blue').color, TILE_COLORS.blue)
    assert.equal(parseCountdownMarker('countdown\ncolour: PURPLE').color, TILE_COLORS.purple)
    assert.equal(parseCountdownMarker('countdown\ncolor: grey').color, TILE_COLORS.gray)
  })

  it('ignores a value that is not a colour, and keeps the rest of the marker', () => {
    const marker = parseCountdownMarker('countdown 7\nlabel: Trip\ncolor: chartreuse\nimage: airplane')
    assert.deepEqual(marker, { leadDays: 7, label: 'Trip', image: 'airplane', color: null })
    for (const bad of ['#12', '#1234', '#12345g', '#12345678', 'rgb(1, 2, 3)', 'dark blue', '']) {
      assert.equal(parseCountdownMarker(`countdown\ncolor: ${bad}`).color, null, bad)
    }
  })

  it('skips an unknown colour for a later one: the first colour wins', () => {
    assert.equal(parseCountdownMarker('countdown\ncolor: sparkly\ncolor: teal\ncolor: red').color, TILE_COLORS.teal)
  })

  it('leaves the label and image precedence as it was: the first of each wins', () => {
    const marker = parseCountdownMarker('countdown\ncolor: red\nlabel: First\nimage: a\nlabel: Second\nimage: b\ncolor: blue')
    assert.deepEqual(marker, { leadDays: 30, label: 'First', image: 'a', color: TILE_COLORS.red })
  })

  it('splits a label and a color sharing one line at the second keyword', () => {
    const marker = parseCountdownMarker('countdown\nlabel: Trip color: blue; image: airplane')
    assert.deepEqual(marker, { leadDays: 30, label: 'Trip', image: 'airplane', color: TILE_COLORS.blue })
  })

  it('reads color: out of HTML, but never out of a tag', () => {
    assert.equal(parseCountdownMarker('countdown<br>color: <b>purple</b>').color, TILE_COLORS.purple)
    assert.equal(parseCountdownMarker('<span style="color: #333333">countdown</span>').color, null)
  })

  it('is a whole word: watercolor: is not color:', () => {
    assert.equal(parseCountdownMarker('countdown\nwatercolor: blue').color, null)
  })
})

describe('tileColor', () => {
  it('expands #rgb and lowercases #rrggbb', () => {
    assert.equal(tileColor('#3AF'), '#33aaff')
    assert.equal(tileColor('#2F80ED'), '#2f80ed')
    assert.equal(tileColor('  #2f80ed  '), '#2f80ed')
  })

  it('knows every palette name in any case, grey as gray', () => {
    for (const [name, hex] of Object.entries(TILE_COLORS)) {
      assert.equal(tileColor(name), hex)
      assert.equal(tileColor(name.toUpperCase()), hex)
    }
    assert.equal(tileColor('Grey'), TILE_COLORS.gray)
  })

  it('forgives wrapping quotes and a closing full stop', () => {
    assert.equal(tileColor('"blue"'), TILE_COLORS.blue)
    assert.equal(tileColor("'#abc'"), '#aabbcc')
    assert.equal(tileColor('Green.'), TILE_COLORS.green)
  })

  it('is null for anything else', () => {
    for (const bad of ['chartreuse', 'blue tile', '#12', '#1234', '#12345g', '#12345678', 'rgb(1,2,3)', 'constructor', '__proto__', '', '#']) {
      assert.equal(tileColor(bad), null, bad)
    }
    assert.equal(tileColor(null), null)
    assert.equal(tileColor(undefined), null)
    assert.equal(tileColor(42), null)
  })

  it('has the eleven names, each a lowercase #rrggbb that white text reads on', () => {
    assert.deepEqual(Object.keys(TILE_COLORS), [
      'red', 'orange', 'yellow', 'green', 'teal', 'blue', 'indigo', 'purple', 'pink', 'brown', 'gray',
    ])
    assert.ok(Object.isFrozen(TILE_COLORS))
    for (const [name, hex] of Object.entries(TILE_COLORS)) {
      assert.match(hex, /^#[0-9a-f]{6}$/, name)
      assert.ok(contrastWithWhite(hex) >= 3, `${name} ${hex} ${contrastWithWhite(hex).toFixed(2)}`)
    }
  })
})

describe('titleEmoji', () => {
  it('finds a two-codepoint flag sequence', () => {
    assert.equal(titleEmoji('🇺🇸 Trip'), '🇺🇸')
  })

  it('adds VS16 to a pictograph whose default presentation is text (e.g. the airplane sign)', () => {
    assert.equal(titleEmoji('✈ Flight'), '✈️')
  })

  it('leaves an already-emoji-presentation pictograph unchanged', () => {
    assert.equal(titleEmoji('😀 Party'), '😀')
  })

  it('keeps a multi-codepoint ZWJ sequence intact (family emoji)', () => {
    const family = '\u{1F468}‍\u{1F469}‍\u{1F467}‍\u{1F466}'
    assert.equal(titleEmoji(`${family} Reunion`), family)
  })

  it('does not treat a text symbol (TM, copyright, registered) as an emoji', () => {
    assert.equal(titleEmoji('Disney™ Trip'), null)
  })

  it('returns null when there is no emoji', () => {
    assert.equal(titleEmoji('Plain title'), null)
  })

  it('malformed input: non-string / empty returns null', () => {
    assert.equal(titleEmoji(null), null)
    assert.equal(titleEmoji(''), null)
    assert.equal(titleEmoji(undefined), null)
  })
})

describe('stripEmoji', () => {
  it('strips a leading emoji and its separator', () => {
    assert.equal(stripEmoji('🎉 Birthday Party'), 'Birthday Party')
  })

  it('strips a trailing emoji and its separator', () => {
    assert.equal(stripEmoji('Birthday Party 🎉'), 'Birthday Party')
    assert.equal(stripEmoji('Trip - ✈️'), 'Trip')
    assert.equal(stripEmoji('😀: Party time'), 'Party time')
  })

  it('returns the original title (trimmed) when nothing would be left', () => {
    assert.equal(stripEmoji('🎉🎈'), '🎉🎈')
  })

  it('keeps a text symbol like TM in place (not an emoji)', () => {
    assert.equal(stripEmoji('Disney™ Trip'), 'Disney™ Trip')
  })

  it('malformed input: non-string returns an empty string', () => {
    assert.equal(stripEmoji(null), '')
    assert.equal(stripEmoji(undefined), '')
  })
})

describe('artName', () => {
  it('lowercases, drops the extension, and drops trailing digits', () => {
    assert.equal(artName('Mark_Kim5.png'), 'mark_kim')
    assert.equal(artName('pumpkin1'), 'pumpkin')
  })

  it('strips wrapping quotes', () => {
    assert.equal(artName('"pumpkin1"'), 'pumpkin')
  })

  it('drops the separator before trailing digits too', () => {
    assert.equal(artName('mark-kim-2'), 'mark-kim')
  })

  it('collapses internal whitespace and trims', () => {
    assert.equal(artName('  MARK   KIM  '), 'mark kim')
  })

  it('a name that is all digits stays as-is', () => {
    assert.equal(artName('1234'), '1234')
  })

  it('malformed input: empty/null becomes an empty string, never throws', () => {
    assert.equal(artName(''), '')
    assert.equal(artName(null), '')
  })
})

describe('matchArt', () => {
  const artIndex = [
    { id: 'a1', file: 'a1.png', name: 'pumpkin', keywords: ['pumpkin', 'halloween'] },
    { id: 'a2', file: 'a2.png', name: 'airplane', keywords: ['airplane', 'flight', 'trip'] },
    { id: 'a3', file: 'a3.png', name: 'mark_kim', keywords: ['mark', 'kim'] },
    { id: 'a4', file: 'a4.png', name: 'disneyland', keywords: ['disney', 'disneyland'] },
    { id: 'a5', file: 'a5.png', name: 'shortkw', keywords: ['cat'] },
  ]

  it('an explicit image: wins, matched name-insensitively', () => {
    const hit = matchArt({ title: 'Something' }, { image: 'Mark_Kim5.png' }, artIndex)
    assert.equal(hit.id, 'a3')
  })

  it('"image: none" means no art at all', () => {
    assert.equal(matchArt({ title: 'Something pumpkin' }, { image: 'none' }, artIndex), null)
  })

  it('an unknown explicit image name falls through to keyword matching', () => {
    const hit = matchArt({ title: 'Our Halloween party' }, { image: 'nonexistent' }, artIndex)
    assert.equal(hit.id, 'a1')
  })

  it('equal one-word scores tie-break to the longest matching keyword (was "longest keyword wins" before scoring by word count)', () => {
    const hit = matchArt({ title: 'Disneyland trip' }, {}, artIndex)
    assert.equal(hit.id, 'a4') // a4 ("disneyland") and a2 ("trip") each match exactly 1 word; a4's keyword is longer
  })

  it('matches keywords from the label too, not just the title', () => {
    const hit = matchArt({ title: 'Something' }, { label: 'airplane adventure' }, artIndex)
    assert.equal(hit.id, 'a2')
  })

  it('requires a whole-word match ("cat" does not match inside "category")', () => {
    assert.equal(matchArt({ title: 'Category review' }, {}, artIndex), null)
    assert.equal(matchArt({ title: 'cat show' }, {}, artIndex).id, 'a5')
  })

  it('returns null with no match, or an empty index', () => {
    assert.equal(matchArt({ title: 'Grocery shopping' }, {}, artIndex), null)
    assert.equal(matchArt({ title: 'Trip' }, {}, []), null)
  })

  it('ties on score AND keyword length go to the first entry in the index', () => {
    const tieIndex = [
      { id: 't1', file: 't1.png', name: 'one', keywords: ['zzzzz'] },
      { id: 't2', file: 't2.png', name: 'two', keywords: ['zzzzz'] },
    ]
    assert.equal(matchArt({ title: 'zzzzz event' }, {}, tieIndex).id, 't1')
  })

  it('a tie on score breaks to the longer matching keyword, even when it is listed later', () => {
    const lenIndex = [
      { id: 's1', file: 's1.png', name: 'short', keywords: ['hi'] },
      { id: 's2', file: 's2.png', name: 'long', keywords: ['hello'] },
    ]
    // both match exactly one word ("hi" / "hello"); s2's keyword is longer, so it wins despite being listed second
    assert.equal(matchArt({ title: 'say hello and hi to all' }, {}, lenIndex).id, 's2')
  })

  it('scores the number of distinct title words matched, not the length of a single keyword', () => {
    const wordIndex = [
      { id: 'w1', file: 'w1.png', name: 'one-word', keywords: ['minnesota'] },
      { id: 'w2', file: 'w2.png', name: 'two-word', keywords: ['mark', 'kim'] },
    ]
    // both "minnesota" and "mark"/"kim" appear in the title; w2 matches 2 distinct words and beats w1's 1, even though
    // w1's single keyword ("minnesota", 9 letters) is longer than either of w2's ("mark" 4, "kim" 3) - this is the old
    // bug (single-longest-keyword) inverted: a title naming a place AND people used to always go to the place's art
    assert.equal(matchArt({ title: 'Minnesota reunion: Mark and Kim' }, {}, wordIndex).id, 'w2')
  })

  it('a multi-word keyword (e.g. a full file-name stem with a space) counts for every word it covers', () => {
    const stemIndex = [
      { id: 'm1', file: 'm1.png', name: 'mark kim', keywords: ['mark kim', 'mark', 'kim'] },
      { id: 'm2', file: 'm2.png', name: 'solo', keywords: ['visit'] },
    ]
    // "mark kim" alone (one keyword hit) covers 2 distinct words, same as matching "mark" and "kim" separately would
    const hit = matchArt({ title: 'Visit Mark Kim' }, {}, [stemIndex[0]])
    assert.equal(hit.id, 'm1')
    // and that 2-word score still beats a single-word match elsewhere in the library
    assert.equal(matchArt({ title: 'Visit Mark Kim' }, {}, stemIndex).id, 'm1')
  })

  it('malformed input: non-dict index entries are ignored, not thrown on', () => {
    const dirtyIndex = [null, 'junk', 42, { id: 'a1', file: 'a1.png', name: 'pumpkin', keywords: ['pumpkin'] }]
    const hit = matchArt({ title: 'pumpkin patch' }, {}, dirtyIndex)
    assert.equal(hit.id, 'a1')
  })
})

describe('matchArt (the real "Countdown Art" library, from the live hub)', () => {
  // Copied 2026-09-28 from GET http://192.168.4.61:8095/api/countdown-art
  // (names and keywords only). mark_kim's keywords here include "nana" and
  // "pop" per Justin's pending Immich description edit: Nana and Pop are
  // Mark and Kim, Sheena's parents, and their photo is this existing art.
  const realIndex = [
    { id: '03b3a848-1e26-4f48-b918-f6022bd07d2b', file: '03b3a848-1e26-4f48-b918-f6022bd07d2b.png', name: 'backpack', keywords: ['backpack', 'first', 'day', 'of', 'school', 'last'] },
    { id: '29565056-e336-4f01-ac52-23b774af82ff', file: '29565056-e336-4f01-ac52-23b774af82ff.png', name: 'balloons', keywords: ['balloons', 'birthday', 'party'] },
    { id: 'af045e0f-8b2c-46a3-9f64-15871db0e827', file: 'af045e0f-8b2c-46a3-9f64-15871db0e827.png', name: 'cabin', keywords: ['cabin', 'rosyln', 'go', 'to'] },
    { id: '776bd83f-4f01-43cc-9857-7ceb9419af5c', file: '776bd83f-4f01-43cc-9857-7ceb9419af5c.png', name: 'camper', keywords: ['camper', 'birch', 'bay'] },
    { id: 'cb9a8f4e-3f14-4bf2-a420-cec726b64720', file: 'cb9a8f4e-3f14-4bf2-a420-cec726b64720.png', name: 'mark_kim', keywords: ['mark_kim', 'mark', 'kim', 'nana', 'pop'] },
    { id: '2cb9f211-7d64-480c-9bc7-a72a87712f31', file: '2cb9f211-7d64-480c-9bc7-a72a87712f31.webp', name: 'minnesota', keywords: ['minnesota', 'visit', 'go', 'to', 'flight'] },
    { id: '34b7c3be-5e8e-466f-9b60-86229527ee6f', file: '34b7c3be-5e8e-466f-9b60-86229527ee6f.png', name: 'pumpkin', keywords: ['pumpkin', 'halloween'] },
  ]
  // The library as it is live right now, before that Immich edit lands.
  const realIndexBeforeEdit = realIndex.map((a) => (a.name === 'mark_kim' ? { ...a, keywords: ['mark_kim', 'mark', 'kim'] } : a))

  it('"Nana & Pop Visit" picks mark_kim (nana + pop = 2 words) over minnesota ("visit" = 1 word)', () => {
    assert.equal(matchArt({ title: 'Nana & Pop Visit' }, {}, realIndex).name, 'mark_kim')
  })

  it('before that Immich edit lands, the same title still picks minnesota (mark_kim matches nothing yet)', () => {
    assert.equal(matchArt({ title: 'Nana & Pop Visit' }, {}, realIndexBeforeEdit).name, 'minnesota')
  })

  it('"Visit Mark and Kim" picks mark_kim (mark + kim = 2 words) over minnesota ("visit" = 1 word)', () => {
    assert.equal(matchArt({ title: 'Visit Mark and Kim' }, {}, realIndex).name, 'mark_kim')
  })

  it('"Fly to Minnesota" picks minnesota', () => {
    assert.equal(matchArt({ title: 'Fly to Minnesota' }, {}, realIndex).name, 'minnesota')
  })

  it('"Halloween" picks pumpkin', () => {
    assert.equal(matchArt({ title: 'Halloween' }, {}, realIndex).name, 'pumpkin')
  })

  it('"First day of school" picks backpack (first + day + of + school = 4 words)', () => {
    assert.equal(matchArt({ title: 'First day of school' }, {}, realIndex).name, 'backpack')
  })

  it('"Go to the cabin" picks cabin (cabin + go + to = 3 words, beating minnesota\'s go + to = 2)', () => {
    assert.equal(matchArt({ title: 'Go to the cabin' }, {}, realIndex).name, 'cabin')
  })
})

describe('daysBetween', () => {
  it('counts whole days forward and backward', () => {
    assert.equal(daysBetween('2026-01-01', '2026-01-02'), 1)
    assert.equal(daysBetween('2026-01-01', '2026-01-01'), 0)
    assert.equal(daysBetween('2026-01-02', '2026-01-01'), -1)
  })

  it('is DST/leap-day proof (UTC-based)', () => {
    assert.equal(daysBetween('2028-02-28', '2028-03-01'), 2) // 2028 is a leap year
  })
})

describe('buildCountdowns', () => {
  const artIndex = [{ id: 'a4', file: 'a4.png', name: 'disneyland', keywords: ['disney', 'disneyland'] }]
  const now = new Date(2026, 8, 24) // Thursday

  const events = [
    { id: '1', title: 'Disneyland Trip', description: 'countdown 10\nimage: disneyland', startDate: '2026-10-04' },
    { id: '2', title: 'Not marked', description: 'just a normal event', startDate: '2026-10-05' },
    { id: '3', title: 'Cancelled marked', description: 'countdown 5', status: 'cancelled', startDate: '2026-09-27' },
    { id: '4', title: 'Too far out', description: 'countdown 5', startDate: '2026-12-25' },
    { id: '5', title: 'Past event', description: 'countdown 30', startDate: '2026-09-01' },
    { id: '6', title: '🎂 Birthday', description: 'countdown', startDate: '2026-10-10' },
    { id: '7', recurringEventId: 'series-1', title: 'Weekly thing A', description: 'countdown 20', startDate: '2026-10-01' },
    { id: '8', recurringEventId: 'series-1', title: 'Weekly thing B', description: 'countdown 20', startDate: '2026-10-08' },
  ]

  it('filters to 0 <= daysLeft <= leadDays, sorts by date then title, and caps at max', () => {
    const out = buildCountdowns(events, { now, artIndex, defaultLeadDays: 30, max: 3 })
    assert.deepEqual(out.map((c) => c.id), ['7', '1', '6'])
    assert.deepEqual(out.map((c) => c.daysLeft), [7, 10, 16])
  })

  it('excludes cancelled events, unmarked events, and events outside the lead window', () => {
    const out = buildCountdowns(events, { now, artIndex, max: 100 })
    const ids = out.map((c) => c.id)
    assert.ok(!ids.includes('2')) // no marker
    assert.ok(!ids.includes('3')) // cancelled
    assert.ok(!ids.includes('4')) // beyond its own leadDays
    assert.ok(!ids.includes('5')) // already past (negative daysLeft)
  })

  it('shows only the next instance of a recurring series', () => {
    const out = buildCountdowns(events, { now, artIndex, max: 100 })
    const seriesHits = out.filter((c) => c.id === '7' || c.id === '8')
    assert.equal(seriesHits.length, 1)
    assert.equal(seriesHits[0].id, '7') // the earlier date wins
  })

  it('resolves art via the explicit image: directive and builds the default URL', () => {
    const out = buildCountdowns(events, { now, artIndex, max: 100 })
    const disneyland = out.find((c) => c.id === '1')
    assert.equal(disneyland.image, '/countdown-art/a4.png')
  })

  it('falls back to the title emoji, and strips it from the shown title', () => {
    const out = buildCountdowns(events, { now, artIndex, max: 100 })
    const birthday = out.find((c) => c.id === '6')
    assert.equal(birthday.emoji, '🎂')
    assert.equal(birthday.title, 'Birthday')
    assert.equal(birthday.image, null)
  })

  it('counts a multi-day (all-day) event to its start date', () => {
    // event id 1 spans conceptually but is marked by its startDate only
    const out = buildCountdowns(events, { now, artIndex, max: 100 })
    const disneyland = out.find((c) => c.id === '1')
    assert.equal(disneyland.date, '2026-10-04')
  })

  it('derives the date from a timed `start` timestamp when there is no startDate', () => {
    const timed = [{ id: '9', title: 'Timed event', description: 'countdown 30', start: new Date(2026, 9, 1, 14, 0).toISOString() }]
    const out = buildCountdowns(timed, { now, artIndex })
    assert.equal(out[0].date, '2026-10-01')
    assert.equal(out[0].daysLeft, 7)
  })

  describe('multi-day events stay through their last day', () => {
    // Fri 2026-09-25 to Sun 2026-09-27 (Google's endDate is exclusive).
    const visit = { id: 'v', title: 'Nana & Pop', description: 'countdown 14', allDay: true, startDate: '2026-09-25', endDate: '2026-09-28' }
    const on = (d) => buildCountdowns([visit], { now: new Date(2026, 8, d, 9) })

    it('counts down to the first day with moreDays null', () => {
      const [c] = on(24)
      assert.equal(c.daysLeft, 1)
      assert.equal(c.lastDate, '2026-09-27')
      assert.equal(c.moreDays, null)
    })

    it('shows daysLeft 0 and the days still to come on each day it covers', () => {
      assert.deepEqual([25, 26, 27].map((d) => [on(d)[0].daysLeft, on(d)[0].moreDays]), [[0, 2], [0, 1], [0, 0]])
    })

    it('drops it the day after its last day', () => {
      assert.deepEqual(on(28), [])
    })

    it('a one-day event has lastDate = date and moreDays 0 on the day', () => {
      const [c] = buildCountdowns([{ id: 'o', title: 'Party', description: 'countdown', allDay: true, startDate: '2026-09-24', endDate: '2026-09-25' }], { now })
      assert.equal(c.lastDate, '2026-09-24')
      assert.equal(c.moreDays, 0)
      assert.deepEqual(buildCountdowns([{ id: 'o', title: 'Party', description: 'countdown', startDate: '2026-09-23' }], { now }), [])
    })

    it('a timed event of a day or more runs to the day it ends; a shorter one is one day', () => {
      const long = { id: 't', title: 'Trip', description: 'countdown', start: new Date(2026, 8, 23, 8).toISOString(), end: new Date(2026, 8, 26, 0).toISOString() }
      const [c] = buildCountdowns([long], { now })
      assert.equal(c.lastDate, '2026-09-25') // ends at midnight: the 25th is the last day
      assert.equal(c.moreDays, 1)
      const late = { id: 's', title: 'Late show', description: 'countdown', start: new Date(2026, 8, 23, 20).toISOString(), end: new Date(2026, 8, 24, 1).toISOString() }
      assert.deepEqual(buildCountdowns([late], { now }), [])
    })

    it('an in-progress event sorts ahead of upcoming ones', () => {
      const out = buildCountdowns([events[0], visit], { now: new Date(2026, 8, 26), artIndex })
      assert.deepEqual(out.map((c) => c.id), ['v', '1'])
    })
  })

  it('honours a custom artUrl callback', () => {
    const out = buildCountdowns([events[0]], { now, artIndex, artUrl: (e) => `custom/${e.file}` })
    assert.equal(out[0].image, 'custom/a4.png')
  })

  it('malformed input: non-array events, and junk entries, never throw', () => {
    assert.deepEqual(buildCountdowns(undefined, { now }), [])
    assert.deepEqual(buildCountdowns([null, 42, 'junk'], { now }), [])
  })

  it("carries the marker's colour as tileColor, beside the calendar's own colour", () => {
    const marked = [
      { id: 'a', title: 'Last day of school', description: 'countdown\ncolor: blue', startDate: '2026-10-01', color: '#e0457b' },
      { id: 'b', title: 'Fly to Minnesota', description: 'countdown\ncolour: #3A6', startDate: '2026-10-02', color: '#4a90e2' },
      { id: 'c', title: 'Cabin', description: 'countdown\ncolor: plaid', startDate: '2026-10-03', color: '#e0457b' },
      { id: 'd', title: 'Pumpkins', description: 'countdown', startDate: '2026-10-04' },
    ]
    const out = buildCountdowns(marked, { now, max: 10 })
    assert.deepEqual(
      out.map((c) => [c.id, c.tileColor, c.color]),
      [
        ['a', TILE_COLORS.blue, '#e0457b'],
        ['b', '#33aa66', '#4a90e2'],
        ['c', null, '#e0457b'],
        ['d', null, null],
      ]
    )
  })

  it('a colour changes nothing else: the same tiles, in the same order', () => {
    const plain = buildCountdowns(events, { now, artIndex, max: 100 })
    const coloured = buildCountdowns(
      events.map((e) => ({ ...e, description: `${e.description}\ncolor: red` })),
      { now, artIndex, max: 100 }
    )
    assert.ok(plain.length > 0)
    assert.ok(plain.every((c) => c.tileColor === null))
    assert.ok(coloured.every((c) => c.tileColor === TILE_COLORS.red))
    const withoutTile = (list) => list.map((c) => ({ ...c, tileColor: undefined }))
    assert.deepEqual(withoutTile(coloured), withoutTile(plain))
  })
})
