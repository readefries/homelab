#!/usr/bin/env python3
"""Enphase Envoy (IQ Gateway) -> MQTT, for the Telegraf/VictoriaMetrics/Grafana stack.

Polls the gateway's local API and publishes retained JSON:
  <base>/state            watts_now, wh_today, wh_7days, wh_lifetime, inverters_total,
                          inverters_reporting, last_report, token_days_left
  <base>/inverter/<serial>  watts, max_watts, last_report   (one per microinverter)
  <base>/availability     online/offline (last will)

The gateway (firmware D7+) wants a JWT from Enphase's Entrez service (an "owner" token lasts a
year). It sits in a file next to the config (token_file), never in the image or the repo. The
Envoy has a self-signed certificate on its LAN address, so it is not verified. This unit is not
metered (no CTs): production comes from the microinverters, which report about every 5 minutes,
so polling faster than a minute adds nothing. House consumption comes from the P1 meter.

Alerts (ntfy, topic read from ntfy_topic_file, optional): the token is within 30 days of expiry
(once a day), the token is rejected (401), the gateway has been unreachable for ~10 polls.

Config: $ENVOY_CONFIG (default /config/envoy.json).
"""

import base64
import json
import logging
import os
import signal
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request

import paho.mqtt.client as mqtt

CONFIG_PATH = os.environ.get("ENVOY_CONFIG", "/config/envoy.json")
log = logging.getLogger("envoy")

TOKEN_WARN_DAYS = 30
FAIL_ALERT_AFTER = 10
REPORTING_WINDOW = 20 * 60  # an inverter counts as reporting if it reported within this long


def read_file(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def token_expiry(token):
    """Expiry (epoch seconds) from the JWT payload, or None. The signature is not checked:
    this only decides when to warn."""
    try:
        payload = token.split(".")[1]
        payload += "=" * (-len(payload) % 4)
        return float(json.loads(base64.urlsafe_b64decode(payload))["exp"])
    except (IndexError, ValueError, KeyError, TypeError):
        return None


class Envoy:
    def __init__(self, cfg):
        self.cfg = cfg
        self.base = cfg["base_topic"]
        self.ctx = ssl.create_default_context()
        self.ctx.check_hostname = False
        self.ctx.verify_mode = ssl.CERT_NONE
        self.failures = 0
        self.alerted = set()  # alert kinds currently raised, so each is sent once
        self.last_token_warning = 0.0

        self.client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id="envoy")
        self.client.will_set(f"{self.base}/availability", "offline", retain=True)
        self.client.on_connect = self.on_connect
        self.client.reconnect_delay_set(min_delay=1, max_delay=30)

    # ------------------------------------------------------------------ MQTT
    def on_connect(self, client, userdata, flags, reason_code, properties):
        log.info("connected to %s (%s)", self.cfg["mqtt_host"], reason_code)
        client.publish(f"{self.base}/availability", "online", retain=True)

    def publish(self, topic, payload):
        self.client.publish(f"{self.base}/{topic}", json.dumps(payload), retain=True)

    # --------------------------------------------------------------- Envoy API
    def get(self, path, token):
        req = urllib.request.Request(
            self.cfg["envoy_url"] + path, headers={"Authorization": f"Bearer {token}"}
        )
        with urllib.request.urlopen(req, timeout=self.cfg["timeout"], context=self.ctx) as r:
            return json.load(r)

    def poll(self):
        token = read_file(self.cfg["token_file"])
        if not token:
            log.error("no token in %s", self.cfg["token_file"])
            self.alert("notoken", "Envoy collector: no token", f"{self.cfg['token_file']} is empty or missing.")
            return
        exp = token_expiry(token)
        days_left = None if exp is None else round((exp - time.time()) / 86400, 1)
        self.check_token_expiry(days_left)

        try:
            prod = self.get("/api/v1/production", token)
            inverters = self.get("/api/v1/production/inverters", token)
        except urllib.error.HTTPError as e:
            if e.code == 401:
                log.error("the gateway rejected the token (401)")
                self.alert("401", "Envoy token rejected",
                           "The Envoy answered 401. The token is expired or revoked: make a new "
                           "one at entrez.enphaseenergy.com and replace usb1/envoy/token.")
            else:
                log.error("HTTP %s from the gateway", e.code)
                self.note_failure()
            return
        except (urllib.error.URLError, OSError, ValueError) as e:
            log.error("gateway unreachable: %s", e)
            self.note_failure()
            return

        self.clear("401", "notoken", "down")
        self.failures = 0
        now = time.time()
        reports = [i.get("lastReportDate", 0) for i in inverters]
        state = {
            "watts_now": prod.get("wattsNow"),
            "wh_today": prod.get("wattHoursToday"),
            "wh_7days": prod.get("wattHoursSevenDays"),
            "wh_lifetime": prod.get("wattHoursLifetime"),
            "inverters_total": len(inverters),
            "inverters_reporting": sum(1 for r in reports if now - r < REPORTING_WINDOW),
            "last_report": max(reports, default=0),
            "token_days_left": days_left,
        }
        self.publish("state", {k: v for k, v in state.items() if v is not None})
        for inv in inverters:
            self.publish(
                f"inverter/{inv['serialNumber']}",
                {
                    "watts": inv.get("lastReportWatts"),
                    "max_watts": inv.get("maxReportWatts"),
                    "last_report": inv.get("lastReportDate"),
                },
            )
        log.info("%s W now, %s Wh today, %s/%s inverters reporting",
                 state["watts_now"], state["wh_today"], state["inverters_reporting"], state["inverters_total"])

    # ------------------------------------------------------------------ alerts
    def note_failure(self):
        self.failures += 1
        if self.failures == FAIL_ALERT_AFTER:
            self.alert("down", "Envoy unreachable",
                       f"The gateway at {self.cfg['envoy_url']} hasn't answered for {FAIL_ALERT_AFTER} polls.")

    def check_token_expiry(self, days_left):
        if days_left is None or days_left > TOKEN_WARN_DAYS:
            return
        if time.time() - self.last_token_warning > 86400:
            self.last_token_warning = time.time()
            self.ntfy("Envoy token expires soon" if days_left > 0 else "Envoy token EXPIRED",
                      f"{days_left} days left. Make a new owner token at entrez.enphaseenergy.com "
                      "and replace usb1/envoy/token on the router.")

    def alert(self, kind, title, message):
        if kind in self.alerted:
            return
        self.alerted.add(kind)
        self.ntfy(title, message)

    def clear(self, *kinds):
        for kind in kinds:
            if kind in self.alerted:
                self.alerted.discard(kind)
                self.ntfy("Envoy collector OK again", "The gateway answers again.", priority="default")

    def ntfy(self, title, message, priority="high"):
        topic = read_file(self.cfg.get("ntfy_topic_file", ""))
        if not topic:
            return
        try:
            req = urllib.request.Request(
                f"https://ntfy.sh/{topic}", data=message.encode(),
                headers={"Title": title, "Priority": priority}, method="POST",
            )
            urllib.request.urlopen(req, timeout=10).close()
        except (urllib.error.URLError, OSError) as e:
            log.warning("ntfy failed: %s", e)

    # ------------------------------------------------------------------ main
    def run(self):
        stop = threading.Event()
        for sig in (signal.SIGTERM, signal.SIGINT):
            signal.signal(sig, lambda *_: stop.set())
        self.client.connect_async(self.cfg["mqtt_host"], self.cfg.get("mqtt_port", 1883))
        self.client.loop_start()
        try:
            while not stop.is_set():
                try:
                    self.poll()
                except Exception:  # keep polling whatever one cycle did
                    log.exception("poll failed")
                stop.wait(self.cfg["poll_seconds"])
        finally:
            self.client.publish(f"{self.base}/availability", "offline", retain=True).wait_for_publish(2)
            self.client.loop_stop()
            log.info("stopped")


def main():
    logging.basicConfig(level=logging.INFO, stream=sys.stdout, format="%(levelname)s %(message)s")
    with open(CONFIG_PATH) as f:
        cfg = json.load(f)
    cfg.setdefault("base_topic", "envoy")
    cfg.setdefault("token_file", "/config/token")
    cfg.setdefault("ntfy_topic_file", "/config/ntfy-topic")
    cfg["poll_seconds"] = float(cfg.get("poll_seconds", 60))
    cfg["timeout"] = float(cfg.get("timeout", 15))
    Envoy(cfg).run()


if __name__ == "__main__":
    main()
