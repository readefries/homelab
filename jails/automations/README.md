# Automations

> **Moved 2026-12-01:** this now runs as a container on the RB5009 (image
> `codeberg.org/readefries/automations`, built from `files/automations.py` by
> [`router/automations/build.sh`](../../router/automations/build.sh); router side in
> [`router/rb5009-automations.rsc`](../../router/rb5009-automations.rsc), config in
> [`router/automations/automations.json`](../../router/automations/automations.json)).
> The jail below is stopped with `boot off` and kept for rollback: re-add its play in
> `site.yaml` and stop the container first (both use MQTT client id `automations`, so two
> instances would kick each other off the broker and both switch the lights).

## The original jail

The few Home Assistant automations that mattered, as one small Python daemon talking to
Mosquitto. zigbee2mqtt does the Zigbee side. Bastille jail at `172.16.3.23`,
stateless, on **mnemonic**.

| Rule | Trigger | Action |
|---|---|---|
| Hallway | `hallway_sensor` (Hue SML001) changes to occupied | `hallway` (Aqara WS-EUK04) **left** on, off 15 s later; new motion restarts the timer. **Not** if the light was switched on by hand: then motion leaves it alone and it goes off 30 min after it came on (forgotten); switching it off by hand cancels that |
| Outside | Sunset / sunrise | `hallway` **right** on / off |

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
  ([`doorbell.yaml`](../../doorbell.yaml)), so they keep working with this jail or
  the network down.
- **Zigbee binding was tried first** (sensor → relay, no daemon) and failed: the Hue
  sensor's binding table is full with its coordinator reporting bindings. It also
  couldn't do anything sun-based.

## Components

- [`files/automations.py`](files/automations.py): the daemon (`py312-paho-mqtt`,
  `py312-astral`). Runs as the jail-local `automations` user under `daemon -r`
  (restarted if it crashes); logs go to the jail's syslog with the `automations` tag.
- [`files/automations.rc`](files/automations.rc): rc.d script. Unprivileged via
  rc.subr's `automations_user`, not `daemon -u`, which breaks restarts (see comment).
- `/usr/local/etc/automations.json`: rendered by the `automations` role from group_vars
  (`automations_*`: coordinates, timezone, hallway seconds).
- **Coordinates are a central-Netherlands placeholder** (sunset is within about 15
  minutes anywhere in NL). Set `automations_latitude`/`_longitude` for exact times.

## Deploy

```bash
ansible-playbook -i ../host-config/ansible/inventory \
  ../host-config/ansible/site.yaml --limit mnemonic --tags bootstrap,automations
```

Changing a rule means editing `automations.py` and re-running this. The role restarts
the service every run.

## Status

**Deployed on mnemonic** (2026-10-02). Connected to Mosquitto; at startup after sunset
it switched the outside light on (`state_right: ON` confirmed on the switch). The
hallway rule hasn't been verified with real motion yet.
