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
        self.occupied = None
        self.off_timer = None
        self.lock = threading.Lock()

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

    def on_message(self, client, userdata, msg):
        try:
            payload = json.loads(msg.payload)
        except ValueError:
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

    # --------------------------------------------------------------- hallway
    def hallway_motion(self):
        with self.lock:
            self.set_channel(self.cfg["inside_channel"], "ON")
            if self.off_timer:
                self.off_timer.cancel()
            self.off_timer = threading.Timer(
                self.cfg["hallway_on_seconds"], self.hallway_off
            )
            self.off_timer.daemon = True
            self.off_timer.start()

    def hallway_off(self):
        with self.lock:
            self.off_timer = None
            self.set_channel(self.cfg["inside_channel"], "OFF")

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
    Automations(cfg).run()


if __name__ == "__main__":
    main()
