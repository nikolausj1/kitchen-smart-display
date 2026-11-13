---
title: "Aquarium: tap the glass"
created: 2026-11-13
modified: 2026-11-13
version: 1.0
author: Claude Opus 5.5 (claude-opus-5-5)
tags: [design, aquarium, apple-tv, frameserver, home-assistant, zigbee, sensor]
---

# Aquarium: tap the glass

Justin's idea: "'Do not tap the glass' is interesting. Could we add a zigbee
vibration sensor to the back of the TV, so that when I knock the side of it
(gently) it scares all the fish away."

It is built. Knock on the living room TV and the fish bolt, hide, and come
back slowly. Only three things are left: buy the sensor, pair it, and deploy
the hub (plus add one automation). The checklist is at the end.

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

## What the tank does

`AquariumScene.tapGlass(side:strength:)` in
`tvos/Sources/Aquarium/AquariumTapGlass.swift`. Side is left, right, front or
unknown (unknown means the middle of the front glass). Strength is 0 to 1.

- It raises one ordinary disturbance, with a new `glassTap` field set. The
  existing startle machinery does the rest. Each animal asks
  `d.felt(at: itsPosition)`, which turns the knock into a point startle just
  behind that animal, on the knock's side. So every animal is in reach and
  turns away from the struck pane.
- The flinch sweeps out from the knock at 4.2 m/s. The far end of the tank
  reacts about 0.35 s after the near end, like a shockwave.
- Tetras C-start away and the school bolts for its refuge on the far side.
  Angelfish and gouramis dart into tall cover. The pleco lets go and dives to
  a low stone (a soft knock only makes it clamp down if it is far). The puffer
  startles and may puff. The crayfish tail-flips (a soft knock only freezes
  it). Corydoras scatter low, shrimp flick backwards, the snail clamps,
  anemones and feather dusters pull in.
- A faint ring of fine ripples runs over the surface from the struck pane.
  The tallest plants shiver as the vibration passes them.
- Habituation: a knock soon after another feels weaker, down to 30 percent.
  Each knock still tops the fright up, so a run of knocks keeps the fish in
  cover. Memory fades over about 20 s.
- The return is the existing wary return. Bold tetras peek out within
  seconds and the school is back in 15 to 20 s. The gouramis hide 12 to 20 s
  and creep back; the pleco stays down 25 to 50 s; the crayfish 30 to 50 s.

Try it offline:

```
R=/tmp/aq4-tap-spm/release/aquarium-render
$R --cast --quality tv --size 1920x1080 --clip 0 18 --tap 6,left,0.35 --out tap-soft-left.mp4
$R --cast --quality tv --size 1920x1080 --clip 0 40 --tap 6,right,1 --out tap-hard-right.mp4
$R --cast --react-check 80 --tap 15,left,1      # prints a tap-check line per second
```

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

## Home Assistant

Do this by hand. Nothing has been created in Home Assistant.

First the REST command, in `configuration.yaml` (restart Home Assistant once
after adding it):

```yaml
rest_command:
  aquarium_tap:
    url: "http://192.168.4.61:8095/api/aquarium/tap"
    method: POST
    content_type: "application/json"
    payload: '{"side": "{{ side | default(''unknown'') }}", "strength": {{ strength | default(0.7) }}}'
    timeout: 2
```

The IP is the NUC's reserved address. `nuc.local` also works if Home Assistant
resolves mDNS.

Then the automation. Option A is for Zigbee2MQTT. It listens to the MQTT
message itself, which is the fastest path and fires on every report. Change
the topic to your device's friendly name.

```yaml
alias: "Aquarium: tap the glass"
description: "A knock on the living room TV scares the Aquarium's fish."
mode: single
max_exceeded: silent
triggers:
  - trigger: mqtt
    topic: "zigbee2mqtt/Living Room TV Vibration"
    value_template: "{{ value_json.action }}"
    payload: "vibration"
conditions:
  # optional: skip while the living room speaker plays loud (set your entity)
  - condition: template
    value_template: >
      {{ not (is_state('media_player.living_room', 'playing')
              and (state_attr('media_player.living_room', 'volume_level') | float(0)) > 0.35) }}
actions:
  - action: rest_command.aquarium_tap
    data:
      side: left
      strength: 0.7
  # cooldown: knocks in the next 3 s are dropped (mode: single)
  - delay:
      seconds: 3
```

Option B is for ZHA (or a Zigbee2MQTT entity). It triggers on the vibration
binary sensor turning on. It only fires again after the sensor resets, so in
Zigbee2MQTT set the device's `vibration_timeout` low (for example 2 s).

```yaml
alias: "Aquarium: tap the glass"
mode: single
max_exceeded: silent
triggers:
  - trigger: state
    entity_id: binary_sensor.living_room_tv_vibration
    to: "on"
actions:
  - action: rest_command.aquarium_tap
    data:
      side: left
      strength: 0.7
  - delay:
      seconds: 3
```

Two sensors (real sides): give each trigger an `id` (`left`, `right`) and send
`side: "{{ trigger.id }}"`.

Strength: start with a fixed 0.7. Zigbee2MQTT also reports a `strength`
number per vibration. Its scale is not well documented, so watch a few knocks
in the log before mapping it, for example
`strength: "{{ [ (trigger.payload_json.strength | float(0)) / 50, 1 ] | min }}"`.

## Checklist for Justin

1. Buy an Aqara Vibration Sensor (DJT11LM, or the T1).
2. Pair it with your Zigbee integration. Name it, for example "Living Room TV
   Vibration". In Zigbee2MQTT set sensitivity to medium (press its button to
   apply).
3. Stick it on the back of the TV near the edge you will knock.
4. Add the `rest_command` above to `configuration.yaml` and restart Home
   Assistant.
5. Add the automation (option A or B). Set the topic or entity, and the side.
6. Deploy the hub from the branch that has this (`./deploy.sh hub`). The Apple
   TV app build that has this must be on the TV too (it ships with the
   Aquarium round 4 install).
7. Try it: put the Aquarium on, knock once gently. Then try a hard knock, and
   three quick knocks (the third one should be weaker but keep them hidden).
   To check the path without knocking, Settings, "Tap the Glass".
8. If music sets it off, see "Music from the TV or the Sonos" above.
