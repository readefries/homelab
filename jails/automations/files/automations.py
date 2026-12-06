#!/usr/local/bin/python3
"""Home automations over MQTT, replacing the handful of Home Assistant rules that
mattered. Talks only to Mosquitto; zigbee2mqtt does the Zigbee side.

Rules:
  hallway   motion on hallway_sensor -> hallway's left channel (inside light) on,
            off HALLWAY_ON_SECONDS after the motion trigger. Re-triggering restarts
            the timer. Triggers on the *change* to occupied, like the HA state
            trigger it replaces: z2m republishes the sensor's full state (with
            "occupancy") on every illuminance/temperature report, and reacting to
            each of those would keep the light on indefinitely.
            A light that someone switched on by hand (wall switch or app: an ON we
            did not command) is left alone by the motion timer, so it stays on while
            they are in the hallway; instead it is switched off hallway_max_on_seconds
            (30 min) after it came on, in case it was forgotten. Switching it off by
            hand cancels all of that. The automation learns the light's state from the
            switch's own reports (zigbee2mqtt/<switch>), asking for it at connect.
  outside   hallway's right channel (outside light) on at sunset, off at sunrise.
            Acts only on the day/night transition (and once at startup), so a
            manual override from the wall switch holds until the next transition
            instead of being reverted every check.

The doorbell's quiet hours are deliberately NOT here: they run on the doorbell itself
(ESPHome), so they keep working with this service or the network down.

Config: /usr/local/etc/automations.json (rendered by the `automations` Ansible role).
"""

import datetime
import json
import logging
import os
import signal
import sys
import threading
import time
import zoneinfo

import paho.mqtt.client as mqtt
from astral import LocationInfo
from astral.sun import sun

CONFIG_PATH = os.environ.get("AUTOMATIONS_CONFIG", "/usr/local/etc/automations.json")
# How long after a command we still recognise the switch's state report as its echo.
ECHO_WINDOW = 10.0
DEFAULT_HALLWAY_MAX_ON_SECONDS = 1800.0
log = logging.getLogger("automations")


class Automations:
    def __init__(self, cfg):
        self.cfg = cfg
        self.tz = zoneinfo.ZoneInfo(cfg["timezone"])
        self.location = LocationInfo(
            "home", "", cfg["timezone"], cfg["latitude"], cfg["longitude"]
        )
        self.switch_set = f"{cfg['base_topic']}/{cfg['switch']}/set"
        self.sensor_topic = f"{cfg['base_topic']}/{cfg['sensor']}"
        self.switch_topic = f"{cfg['base_topic']}/{cfg['switch']}"
        self.switch_get = f"{self.switch_topic}/get"
        self.inside_key = f"state_{cfg['inside_channel']}"
        self.occupied = None
        self.off_timer = None  # the short "motion light" timer
        self.max_timer = None  # the "someone forgot it" timer for a manually switched-on light
        self.light = None  # the inside light's last reported state: "ON"/"OFF"/None
        self.manual = False  # ON, and not because of us
        self.expected = {}  # state we just commanded -> monotonic deadline for its echo
        self.lock = threading.Lock()
        # Ported from the Hue bridge's CLIP v2 behavior_instances (see README):
        # time-based wake-up / go-to-sleep schedules and the dimmer switch's buttons.
        self.schedules = self.cfg.get("schedules", [])
        self.scenes = self.cfg.get("scenes", {})
        self.dimmer_cfg = self.cfg.get("dimmer")
        self.dimmer_topic = (
            f"{cfg['base_topic']}/{self.dimmer_cfg['device']}" if self.dimmer_cfg else None
        )
        self.schedule_timers = []
        # Schedules are editable over MQTT: the daemon seeds the retained
        # `automations/schedules` topic from the config file at startup (only if the
        # topic is empty) and hot-reloads whenever it changes, so e.g. Lampje can edit
        # them by publishing a new JSON list there.
        self.schedules_topic = "automations/schedules"
        self.schedules_lock = threading.Lock()

        self.client = mqtt.Client(
            mqtt.CallbackAPIVersion.VERSION2, client_id="automations"
        )
        self.client.on_connect = self.on_connect
        self.client.on_message = self.on_message
        self.client.reconnect_delay_set(min_delay=1, max_delay=30)

    # ------------------------------------------------------------------ MQTT
    def on_connect(self, client, userdata, flags, reason_code, properties):
        log.info("connected to %s (%s)", self.cfg["mqtt_host"], reason_code)
        # Subscribed here, not once at startup, so a broker restart re-subscribes.
        client.subscribe(self.sensor_topic)
        client.subscribe(self.switch_topic)
        if self.dimmer_topic:
            client.subscribe(self.dimmer_topic)
        client.subscribe(self.schedules_topic)
        # z2m only publishes a state when it changes; ask for the current one so a restart
        # of this service doesn't leave the light's state unknown.
        client.publish(self.switch_get, json.dumps({self.inside_key: ""}))
        # Seed the retained schedules topic from the config if nothing published it yet.
        client.publish(self.schedules_topic + "/get", "")
        time.sleep(0.5)
        if not getattr(self, "schedules_from_mqtt", False):
            log.info("seeding %s from config", self.schedules_topic)
            client.publish(
                self.schedules_topic, json.dumps(self.schedules), retain=True
            )

    def on_message(self, client, userdata, msg):
        try:
            payload = json.loads(msg.payload)
        except ValueError:
            return
        if not isinstance(payload, dict):
            return
        if msg.topic == self.switch_topic:
            self.on_switch_state(payload.get(self.inside_key))
            return
        if self.dimmer_topic and msg.topic == self.dimmer_topic:
            self.on_dimmer(payload)
            return
        if msg.topic == self.schedules_topic:
            try:
                new = json.loads(msg.payload)
                assert isinstance(new, list)
            except (ValueError, AssertionError):
                log.warning("ignoring invalid schedules payload on %s", msg.topic)
                return
            with self.schedules_lock:
                self.schedules = new
                self.schedules_from_mqtt = True
            log.info("schedules reloaded from MQTT (%d entries)", len(new))
            return
        occupied = payload.get("occupancy")
        if occupied is None:
            return
        rising = occupied and not self.occupied
        self.occupied = occupied
        if rising:
            self.hallway_motion()

    def set_channel(self, channel, state):
        log.info("%s -> %s", channel, state)
        self.client.publish(self.switch_set, json.dumps({f"state_{channel}": state}))

    def command_inside(self, state):
        """Switch the inside light and remember that the state report that follows is ours."""
        self.expected = {state: time.monotonic() + ECHO_WINDOW}
        self.set_channel(self.cfg["inside_channel"], state)

    # --------------------------------------------------------------- hallway
    def cancel_timers(self):
        for name in ("off_timer", "max_timer"):
            timer = getattr(self, name)
            if timer:
                timer.cancel()
                setattr(self, name, None)

    def start_timer(self, name, seconds, fn):
        timer = threading.Timer(seconds, fn)
        timer.daemon = True
        setattr(self, name, timer)
        timer.start()

    def on_switch_state(self, state):
        """The switch reported the inside light's state (z2m republishes it on every
        report, so only a *change* means anything)."""
        if state not in ("ON", "OFF"):
            return
        with self.lock:
            previous, self.light = self.light, state
            if state == previous:
                return
            deadline = self.expected.pop(state, None)
            self.expected.clear()
            if deadline is not None and time.monotonic() <= deadline:
                return  # the echo of our own command
            if state == "ON":
                # Someone switched it on (or it was already on when we started): don't let
                # the motion timer turn it off, but don't leave it on forever either.
                log.info("inside light switched on by hand")
                self.manual = True
                self.cancel_timers()
                self.start_timer("max_timer", self.cfg["hallway_max_on_seconds"], self.hallway_max_off)
            else:
                if previous is not None:
                    log.info("inside light switched off by hand")
                self.manual = False
                self.cancel_timers()

    def hallway_motion(self):
        with self.lock:
            if self.manual and self.light == "ON":
                log.info("motion, but the inside light was switched on by hand: leaving it")
                return
            self.command_inside("ON")
            if self.off_timer:
                self.off_timer.cancel()
            self.start_timer("off_timer", self.cfg["hallway_on_seconds"], self.hallway_off)

    def hallway_off(self):
        with self.lock:
            self.off_timer = None
            self.command_inside("OFF")

    def hallway_max_off(self):
        with self.lock:
            self.max_timer = None
            if self.light == "ON":
                log.info("inside light still on after %.0f s: switching it off",
                         self.cfg["hallway_max_on_seconds"])
                self.manual = False
                self.command_inside("OFF")

    # --------------------------------------------------------------- outside
    def is_dark(self, now):
        s = sun(self.location.observer, date=now.date(), tzinfo=self.tz)
        return now < s["sunrise"] or now >= s["sunset"]

    def outside_loop(self, stop):
        last_dark = None  # None: apply the current state once at startup
        while not stop.is_set():
            dark = self.is_dark(datetime.datetime.now(self.tz))
            if dark != last_dark:
                self.set_channel(self.cfg["outside_channel"], "ON" if dark else "OFF")
                last_dark = dark
            # Short poll rather than sleeping until the next sun event: survives clock
            # steps (NTP at boot) and DST without any special handling.
            stop.wait(30)

    # -------------------------------------------------------------- schedules
    def schedule_fire_time(self, sched, now):
        """Today's fire time for a schedule: 'HH:MM', or 'sunset±MM'/'sunrise±MM'."""
        t = sched.get("time", "")
        if t.startswith(("sunset", "sunrise")):
            offset = 0
            if "-" in t:
                offset = -int(t.split("-")[1])
            elif "+" in t:
                offset = int(t.split("+")[1])
            s = sun(self.location.observer, date=now.date(), tzinfo=self.tz)
            return s[t.split("+")[0].split("-")[0]] + datetime.timedelta(minutes=offset)
        hh, mm = t.split(":")
        return now.replace(hour=int(hh), minute=int(mm), second=0, microsecond=0)

    def set_targets(self, targets, payload):
        for t in targets:
            log.info("schedule -> %s: %s", t, payload)
            self.client.publish(f"{self.cfg['base_topic']}/{t}/set", json.dumps(payload))

    def run_schedule(self, sched):
        kind = sched.get("kind", "off")
        targets = sched.get("targets", [])
        if kind == "wake_up":
            payload = {
                "state": "ON",
                "brightness": int(sched.get("brightness", 254)),
                "transition": int(sched.get("transition", 600)),
            }
            self.set_targets(targets, payload)
            off_after = sched.get("turn_off_after_seconds")
            if off_after:
                timer = threading.Timer(float(off_after), lambda: self.set_targets(targets, {"state": "OFF"}))
                timer.daemon = True
                timer.start()
                self.schedule_timers.append(timer)
        elif kind == "scene":
            payload = dict(self.scenes.get(sched.get("scene"), {"state": "ON"}))
            payload.setdefault("transition", float(self.cfg.get("scene_transition_seconds", 5)))
            self.set_targets(targets, payload)
        else:  # off / go to sleep
            self.set_targets(targets, {"state": "OFF"})

    def schedule_loop(self, stop):
        fired = set()  # (schedule name, date): fire each schedule at most once per day
        first = True
        while not stop.is_set():
            now = datetime.datetime.now(self.tz)
            day = now.strftime("%A").lower()
            with self.schedules_lock:
                schedules = list(self.schedules)
            for i, sched in enumerate(schedules):
                if not sched.get("enabled", True):
                    continue
                days = sched.get("days")
                if days and day not in days:
                    continue
                key = (sched.get("name", i), now.date())
                if key in fired:
                    continue
                ft = self.schedule_fire_time(sched, now)
                if first and now - ft > datetime.timedelta(minutes=10):
                    # Restarted long after the fire time: assume it fired before the
                    # restart rather than re-firing a morning wake-up at 4 PM.
                    fired.add(key)
                    continue
                if now >= ft:
                    fired.add(key)
                    log.info("schedule fires: %s", sched.get("name"))
                    self.run_schedule(sched)
            first = False
            stop.wait(30)

    # ----------------------------------------------------------------- dimmer
    # The RWL022's genOnOff/genLevelCtrl/genScenes clusters are BOUND to the Living_room
    # group in zigbee2mqtt, so on/off and the dim buttons act on the lights at the radio
    # level and this daemon must NOT also handle those actions. Only the scene-rotate
    # button goes through MQTT: any action that is not on_/off_/up_/down_ advances
    # `scene_cycle` on the group.
    def on_dimmer(self, payload):
        action = payload.get("action", "")
        if action.startswith(("on_", "off_", "up_", "down_")):
            return  # handled by the Zigbee binding
        cfg = self.dimmer_cfg
        cycle = cfg.get("scene_cycle", [])
        if not cycle:
            return
        idx = getattr(self, "_scene_idx", 0)
        scene = cycle[idx % len(cycle)]
        self._scene_idx = idx + 1
        log.info("dimmer scene button (%s) -> scene %s on %s", action, scene, cfg["group"])
        payload = dict(self.scenes.get(scene, {"state": "ON"}))
        payload.setdefault("transition", float(self.cfg.get("scene_transition_seconds", 5)))
        self.client.publish(
            f"{self.cfg['base_topic']}/{cfg['group']}/set",
            json.dumps(payload),
        )

    # ------------------------------------------------------------------ main
    def run(self):
        stop = threading.Event()
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, lambda *_: stop.set())

        self.client.connect_async(self.cfg["mqtt_host"], self.cfg.get("mqtt_port", 1883))
        self.client.loop_start()
        # Give the first connect a moment so the startup outside-light publish isn't
        # just queued behind it (paho would still deliver it, this only tidies logs).
        time.sleep(2)
        scheduler = threading.Thread(target=self.schedule_loop, args=(stop,), daemon=True)
        scheduler.start()
        try:
            self.outside_loop(stop)
        finally:
            self.client.loop_stop()
            log.info("stopped")


def main():
    logging.basicConfig(
        level=logging.INFO, stream=sys.stdout, format="%(levelname)s %(message)s"
    )
    with open(CONFIG_PATH) as f:
        cfg = json.load(f)
    # Rendered through Jinja, numbers can arrive as strings; normalise here.
    cfg["latitude"] = float(cfg["latitude"])
    cfg["longitude"] = float(cfg["longitude"])
    cfg["hallway_on_seconds"] = float(cfg["hallway_on_seconds"])
    cfg["hallway_max_on_seconds"] = float(
        cfg.get("hallway_max_on_seconds", DEFAULT_HALLWAY_MAX_ON_SECONDS)
    )
    Automations(cfg).run()


if __name__ == "__main__":
    main()
