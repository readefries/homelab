# Automations

A few home automations as one small Go daemon ([`main.go`](main.go)) talking to Mosquitto.
It runs as a container on the RB5009: router side in
[`rb5009-automations.rsc`](../rb5009-automations.rsc), config in
[`automations.json`](automations.json).

| Rule | Trigger | Action |
|---|---|---|
| Hallway | `hallway_sensor` (Hue SML001) changes to occupied | `hallway` (Aqara WS-EUK04) **left** on, off 15 s later; new motion restarts the timer. **Not** if the light was switched on by hand: then motion leaves it alone and it goes off 30 min after it came on (forgotten); switching it off by hand cancels that |
| Outside | Sunset / sunrise | `hallway` **right** on / off |
| Schedules | `schedules[]` in the config: `HH:MM` or `sunset±NN`, per weekday, fired once per day | `wake_up`: ON, fade to `brightness` over `transition` s (optionally OFF again after `turn_off_after_seconds`); `off`: OFF; `scene`: apply a `scenes[]` preset. Targets are z2m names (`Hannah`, `Piter`, `Living_room`, …) |
| Dimmer | RWL022 (`dimmer`) `genOnOff`/`genLevelCtrl`/`genScenes` clusters **bound** to the `Living_room` group in z2m (on/off + dim buttons act at the radio level); the scene button's MQTT action rotates `scene_cycle` in the daemon | bound buttons need no orchestrator; scene button: next preset from `scenes[]` on `Living_room` |

- **Schedules and dimmer were ported from the Hue bridge on 2026-12-06**, when the six Hue
  lights and the RWL022 moved from the bridge to the ConBee/z2m. The bridge stored them as
  CLIP v2 `behavior_instance`s (its v1 `/schedules` was empty — Lampje reads v2). The full
  dump is in the git history notes; the ported set lives in `automations.json`,
  so times can be tweaked without touching code.
  Scene presets are approximations of the Hue scenes (the bridge's per-light v2 scene data
  does not carry over).

- **Hallway triggers on the change to occupied, not on every message.** z2m
  republishes the sensor's full state on every temperature or illuminance report, and
  reacting to each of those would keep the light on. This matches the HA state trigger
  it replaces, including that someone standing still gets 15 s of light.
- **Manual vs automatic (2026-12-02).** The script watches the switch's own reports
  (`zigbee2mqtt/hallway`, `state_left`) and treats an ON it did not command (it remembers each
  command for 10 s to recognise its own echo) as someone pressing the switch or using an app.
  Such a light is not turned off by the 15 s motion timer, which used to switch off a light you
  had just turned on as soon as the sensor saw you; instead `hallway_max_on_seconds` (1800)
  switches it off after it came on, since someone may have forgotten it. The 30 minutes count
  from the switch-on and are not reset by motion or by repeated state reports. A manual OFF
  clears it all. A light found ON when the service starts (z2m is asked for the state at
  connect) counts as manual. Only the inside (left) channel is involved.
- **Outside acts only on the day/night transition,** plus once at startup to apply the
  current state. If you flip the outside light by hand, that holds until the next
  sunrise or sunset rather than being reverted.
- **The doorbell's quiet hours are not here** but on the doorbell itself
  ([`doorbell.yaml`](../../doorbell.yaml)), so they keep working with this container
  or the network down.
- **Zigbee binding was tried first** (sensor → relay, no daemon) and failed: the Hue
  sensor's binding table is full with its coordinator reporting bindings. It also
  couldn't do anything sun-based.

## Deploy

Changing a rule means editing `automations.json`, uploading it to `usb1/automations` and
restarting the container. For a new image: [`build.sh`](build.sh) `push`, then
[`update.sh`](update.sh).
