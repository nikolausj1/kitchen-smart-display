---
title: "Aquarium: tap the glass"
created: 2026-11-13
modified: 2026-11-18
version: 2.0
author: Claude Opus 5.5 (claude-opus-5-5)
tags: [design, aquarium, apple-tv, frameserver, home-assistant, zigbee, sensor]
---

# Aquarium: tap the glass

Justin's idea: "'Do not tap the glass' is interesting. Could we add a zigbee
vibration sensor to the back of the TV, so that when I knock the side of it
(gently) it scares all the fish away."

Status 2026-11-18: the sensor is on the back of the living room Frame TV, the
Home Assistant command and automation are live, and the hub is deployed with
the tap route. Round 5 (below) changed what the tank does: every animal bolts
into cover and stays hidden, so a knock is obvious from the couch. The round 5
TV build is reviewed in rendered clips; see "Status" at the end for what is
installed.

## End to end

```
knock on the TV frame
  -> Zigbee vibration sensor (on the back or side of the frame)
  -> Home Assistant automation (trigger: the vibration event)
  -> rest_command: POST http://192.168.4.61:8095/api/aquarium/tap {side, strength}
  -> FrameServer (lib/aquariumTap.mjs): timestamps it, answers every waiting long-poll
  -> Apple TV (AquariumTapListener): holds GET /api/aquarium/tap/next open while the Aquarium shows
  -> AquariumDirector (render thread): AquariumScene.tapGlass(side:strength:) before the next frame
  -> the tank: every animal startles, nearest first
```

## What the tank does (round 5: everyone hides)

Justin, 2026-11-18, after the first live knocks: "I think the fish need to all go
and hide when I knock the glass so that it's very obvious what happens. They hide
really fast like they are scared and finding shelter. Then they slowly come back
out." Round 4's reaction (a flinch, the school bolting to open water on the far
side, habituation down to 30 percent) was too mild to see.

The rules, decided with Justin:

- Every knock is a full scare. The sensor cannot tell a light tap from a firm
  one, and a light tap should do it. No habituation.
- Every animal bolts into real cover at once: behind plants, rock, wood, into the
  cave. Out of sight within about 1 to 1.5 s.
- Everyone holds 6 to 8 s. Then the boldest (two or three) peek out, and the rest
  follow over the next 20 to 30 s, the shyest last.
- A knock while they hide restarts the clock.
- The snail (the song progress bar on a side pane) does not move: it clamps into
  its shell for the hold.

How it is built:

- `tvos/Sources/Aquarium/AquariumHide.swift` holds the two shared pieces. The
  fright clock (`AquariumScene.fright`, `frightRelease(id:boldness:)`,
  `isFrightened`) gives every animal the time it may leave cover, a pure
  function of the knock and the animal's id and boldness, so a render replays
  the same. The hide map (`hideSpot`, `hiddenFromCouch`) is a grid of points the
  couch camera cannot see, hidden by the hardscape or by plant stems and plant
  cover clumps (not by reef animals, which pull in, nor urchin spines). It is
  built a little each frame from the start (6 to 15 ms in all on the Mac) and
  has 300 to 1300 spots in most tanks; Jellyfish and River Rock have few, and
  their animals fall back to the far back corner, low.
- `tapGlass` still raises one disturbance (the C-starts, the plant shiver and
  the surface ripples as before) and now also starts the fright clock.
- Each animal type picks its cover and holds: schools spread over many spots
  (`FishSchool.swift`); big or slow fish use a scripted dash to a spot that hides
  the whole body (`Fish/FishPanic.swift`); the crayfish tail-flips toward its den
  and backs in; the octopus jets to its den; the pleco, corydoras, shrimp,
  seahorses, axolotl and cuttlefish run to low hidden spots; the mantis shrimp
  and garden eels go down their burrows; the clownfish tuck into their anemone;
  the reef's anemones, feather dusters and zoanthids stay shut until released;
  jellies give one hard pulse and sink a little; nudibranchs freeze.

Try it offline (`R` is the `aquarium-render` binary built with
`swift build -c release --package-path tvos --product aquarium-render`):

```
$R --tank "Jungle" --quality tv --size 1280x720 --clip 5 40 --tap 10,right,1 --out jungle.mp4
$R --tank "Coral Reef" --react-check 50 --tap 10,right,1    # tap-check / tap-crew: hidden counts per second
```

`--react-check` with a tap prints the hide map's size and, once a second,
`tap-check` (fish hidden from the couch) and `tap-crew` (creatures hidden, the
snail clamped or out, the reef shut).

## The hub

`frameserver/lib/aquariumTap.mjs`, tests in
`frameserver/test/aquariumTap.test.mjs`. In memory only. No auth, like every
other hub route (LAN only).

| Route | What |
|---|---|
| `POST /api/aquarium/tap` | `{side?, strength?}`. Side defaults to unknown, strength to 0.7. Numeric strings are fine. Answers `{ok, tap}`. A second report within 250 ms is the same knock and is not delivered again. |
| `GET /api/aquarium/tap` | `{seq, tap}`: the last tap and its age. |
| `GET /api/aquarium/tap/next?since=N&timeout=S` | Long-poll. Answers the moment there is a tap newer than seq N, else `{seq, tap: null}` after S seconds (default 25). |

The last tap also rides `/api/state` as `aquariumTap` and shows in `/healthz`.

Why a long-poll: the TV normally polls `/api/state` every 30 s. That is far too
slow for a startle. A long-poll fits the hub's plain JSON style, needs no new
dependency, and costs one idle request every 25 s, only while the Aquarium is
on screen.

## The Apple TV

- `AquariumTapListener` (in `tvos/Sources/AquariumApp/`) holds the long-poll
  from the moment the Aquarium starts until it stops. Nothing runs otherwise.
- It drops any tap older than 1.5 s by the hub's own clock (`ageMs`), so a
  knock while the Aquarium was hidden never lands later.
- The live hub does not have the route until it is deployed. A 404 waits 5
  minutes before asking again. Other errors back off from 2 s to 60 s. Never
  more than one request at a time.
- A knock while the tank is still building or changing is dropped.
- Settings has a "Tap the Glass" row to try it today without a sensor. Left
  and right pick Soft, Firm or Hard. The center button goes back to Music and
  knocks once, two seconds after the tank is on screen.
- Debug: `-debug.aquariumTapEvery 20` knocks every 20 s (sides cycle).

## Latency

| Hop | Expected |
|---|---|
| Knock to the sensor's Zigbee report | The big unknown. A fraction of a second for the first knock is typical. Measure it in the Zigbee2MQTT or ZHA log. |
| Home Assistant automation to rest_command | About 10 to 50 ms. |
| Hub: POST to the waiting long-poll | Under 5 ms (measured locally: the waiting request answered with `ageMs` 0). |
| Hub to Apple TV | One LAN hop on an open request: about 5 to 30 ms (5 ms measured from the Mac to the NUC). |
| Apple TV: next frame | Up to 33 ms at 30 fps. |
| First fish moving | 12 to 42 ms after the knock reaches it; the far end of the tank 0.35 s later, by design. |

Everything after the sensor adds up to roughly 50 to 150 ms. The whole path
should feel immediate if the sensor reports within about 300 ms.

## Which sensor to buy

**Aqara Vibration Sensor (DJT11LM).** Cheap, small, well supported by both
Zigbee2MQTT and ZHA. It reports a `vibration` action (also `tilt` and `drop`)
with a strength number. Honest notes:

- Sensitivity: Zigbee2MQTT has a setting (low, medium, high). It is a sleepy
  battery device, so press its button right after changing it, to wake it and
  let the setting through. Start at medium. ZHA may not expose the setting;
  the default works for a firm knock.
- Report delay: the first knock is reported quickly, usually well under a
  second. After a report it may stay quiet for a while (owners report up to
  about a minute) before it reports again. Fine here: one knock, one scare.
- Older Aqara devices sometimes drop off some Zigbee networks when they route
  through non-Aqara repeaters. If it falls off, pair it near the coordinator
  or near a repeater it gets on with.

**Aqara Vibration Sensor T1 (DJT12LM, check the label).** The newer Zigbee 3.0
version. Better network behaviour, same idea. Check it is listed for your
Zigbee integration before buying.

Any Zigbee vibration sensor works the same way, as long as Home Assistant sees
an event for each knock.

## Where to stick it

On the back of the TV, near the edge you will knock. A metal or hard plastic
part of the frame carries the knock best. Use the included adhesive pad,
flat and firm. Keep it off the speaker area and away from vents.

## Which side it reports

A single sensor cannot tell where you knocked. The whole frame vibrates. So
the automation sends a fixed side: the edge you usually knock. The fish flee
away from that end. `left` and `right` mean the ends of the tank as you face
the TV. `front` and `unknown` mean the middle of the glass.

For real sides, use two sensors, one on each edge, in one automation with two
triggers. Each trigger sends its own side. Both may fire on one knock; the
`mode: single` and the hub's 250 ms dedupe keep it to one scare.

## Music from the TV or the Sonos

A vibration sensor on the TV can also feel bass from the TV speakers or a
Sonos sub. Ways to deal with it, in order:

1. Lower the sensitivity (Zigbee2MQTT: low).
2. The cooldown in the automation below (one scare per 3 s at most).
3. Skip the knock while the living room speaker plays loud (the condition
   below; set the entity and the volume to taste).
4. Move the sensor away from the speakers, toward the edge you knock.

## Home Assistant (live since 2026-11-18)

The sensor is `binary_sensor.vibration1`, an Aqara DJT11LM
(`lumi.vibration.aq1`) on ZHA, on the back of the Frame TV near its right edge.
(Its HA area is "family_room": the same room as the living room TV.)

- The hub call is a package, `/homeassistant/packages/aquarium_tap.yaml`
  (Home Assistant loads every file in `packages/`, so `configuration.yaml` is
  untouched). It defines `rest_command.aquarium_tap`, a POST to
  `http://192.168.4.61:8095/api/aquarium/tap` with `side` (default right) and
  `strength` (default 0.7).
- The automation is "Aquarium: tap the glass" (`automation.aquarium_tap_the_glass`),
  created through the HA API. Two triggers: `vibration.detected` on the binary
  sensor, and the raw `zha_event` from the sensor's IEEE
  (`00:15:8d:00:8d:0b:05:5b`). The ZHA event is the one that matters: the binary
  sensor stays on about 70 s after a report, so it cannot fire again for a run of
  knocks, while the ZHA event fires on each. Action: `rest_command.aquarium_tap`
  with `side: right`, `strength: 0.7`, then a 3 s delay (`mode: single`, so
  repeats inside 3 s are dropped). The hub also merges reports within 250 ms.
- Sensitivity: ZHA shows no setting for this sensor. It was set to high by
  writing the attribute Zigbee2MQTT uses: Basic cluster (0), attribute `0xFF0D`,
  value 1, manufacturer code `0x115F`, through `zha.set_zigbee_cluster_attribute`
  while the sensor's button was pressed to wake it. HA gave no confirmation and
  the sensor was asleep for a read-back, so whether it took is shown only by
  light taps registering.
- First live test, 2026-11-18 17:01: 25 taps reached the hub in about two
  minutes, nearly all through the ZHA event, with the TV listening.

## Status

- Done: sensor paired and mounted; hub deployed from `feature/aquarium` with
  `main` merged in (647b473); HA package, automation and sensitivity write; the
  path checked end to end with live taps.
- Round 5 (everyone hides): built and reviewed in rendered clips
  (`_review/aquarium-tap-hide/`); the big-fish pass (discus, angelfish, tang,
  lionfish, puffer fully out of sight) follows Justin's review of draft 2.
- Open: install the round 5 build on the living room Apple TV and try real taps;
  confirm light taps register (the sensitivity write); a backwards seek past an
  earlier knock in the render tool uses the later knock's clock (the TV only runs
  forward, so it cannot happen there).
