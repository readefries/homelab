#!/usr/local/bin/python3
"""Smart meter P1 port (DSMR 5) -> MQTT.

Reads telegrams from the USB P1 cable, verifies each one's CRC16, and publishes the
parsed values as one retained JSON object on <base_topic>/state, plus Home Assistant
MQTT discovery configs so the sensors show up in anything discovery-aware.

Publishing: the meter sends a telegram every second; the state is published every
`live_interval` seconds, and immediately whenever the tariff changes or a new gas
reading arrives (the gas meter reports every 5 minutes). Energy totals ride along on
the regular cadence — at Wh resolution they change nearly every telegram anyway.

Finding the port: the cable is located by its FTDI serial number in `sysctl
dev.uftdi` on every (re)open, never by a fixed /dev/cuaUN. Unit numbers on this host
drift (the ConBee II next to it has moved cuaU0 -> U1 -> U2), and a hardcoded unit
would eventually point at the Zigbee dongle instead.

Alternatively, with `serial_url` set in the config (e.g. socket://172.16.3.254:7001, the
RB5009's /port remote-access), the cable lives on another host and no local lookup is done.

Config: /usr/local/etc/p1meter.json (rendered by the `p1meter` Ansible role).
"""

import datetime
import json
import logging
import os
import re
import signal
import subprocess
import sys
import time

import paho.mqtt.client as mqtt
import serial

CONFIG_PATH = os.environ.get("P1METER_CONFIG", "/usr/local/etc/p1meter.json")
log = logging.getLogger("p1meter")

# OBIS code -> (json key, unit, HA device_class, HA state_class). unit None = not
# numeric/not a sensor value (handled specially or published as-is).
OBIS = {
    "1-0:1.8.1": ("energy_delivered_tariff1", "kWh", "energy", "total_increasing"),
    "1-0:1.8.2": ("energy_delivered_tariff2", "kWh", "energy", "total_increasing"),
    "1-0:2.8.1": ("energy_returned_tariff1", "kWh", "energy", "total_increasing"),
    "1-0:2.8.2": ("energy_returned_tariff2", "kWh", "energy", "total_increasing"),
    "1-0:1.7.0": ("power_delivered", "kW", "power", "measurement"),
    "1-0:2.7.0": ("power_returned", "kW", "power", "measurement"),
    "1-0:21.7.0": ("power_delivered_l1", "kW", "power", "measurement"),
    "1-0:41.7.0": ("power_delivered_l2", "kW", "power", "measurement"),
    "1-0:61.7.0": ("power_delivered_l3", "kW", "power", "measurement"),
    "1-0:22.7.0": ("power_returned_l1", "kW", "power", "measurement"),
    "1-0:42.7.0": ("power_returned_l2", "kW", "power", "measurement"),
    "1-0:62.7.0": ("power_returned_l3", "kW", "power", "measurement"),
    "1-0:32.7.0": ("voltage_l1", "V", "voltage", "measurement"),
    "1-0:52.7.0": ("voltage_l2", "V", "voltage", "measurement"),
    "1-0:72.7.0": ("voltage_l3", "V", "voltage", "measurement"),
    "1-0:31.7.0": ("current_l1", "A", "current", "measurement"),
    "1-0:51.7.0": ("current_l2", "A", "current", "measurement"),
    "1-0:71.7.0": ("current_l3", "A", "current", "measurement"),
    "0-0:96.7.21": ("power_failures", None, None, "total_increasing"),
    "0-0:96.7.9": ("long_power_failures", None, None, "total_increasing"),
    "0-0:96.14.0": ("tariff", None, None, None),
}
# Gas is on an M-Bus channel (0-1 here, but the channel number isn't fixed).
GAS_RE = re.compile(r"^0-\d:24\.2\.1$")
LINE_RE = re.compile(r"^(\d+-\d+:\d+\.\d+\.\d+)((?:\([^)]*\))+)$")


def crc16(data: bytes) -> int:
    """CRC16/ARC (poly 0xA001 reflected, init 0), as DSMR 5 specifies."""
    crc = 0
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ 0xA001 if crc & 1 else crc >> 1
    return crc


def dsmr_time(value: str) -> str | None:
    """'261105081843W' -> ISO 8601. W = winter time (+01:00), S = summer (+02:00)."""
    m = re.fullmatch(r"(\d{12})([WS])", value)
    if not m:
        return None
    offset = datetime.timedelta(hours=2 if m.group(2) == "S" else 1)
    ts = datetime.datetime.strptime(m.group(1), "%y%m%d%H%M%S")
    return ts.replace(tzinfo=datetime.timezone(offset)).isoformat()


def number(value: str) -> float | int:
    """'006033.755*kWh' -> 6033.755, '00021' -> 21."""
    raw = value.split("*", 1)[0]
    return float(raw) if "." in raw else int(raw)


def parse(telegram: str) -> dict:
    state = {}
    for line in telegram.splitlines():
        m = LINE_RE.match(line.strip())
        if not m:
            continue
        code, groups = m.group(1), re.findall(r"\(([^)]*)\)", m.group(2))
        try:
            if code == "0-0:1.0.0":
                state["timestamp"] = dsmr_time(groups[0])
            elif GAS_RE.match(code) and len(groups) == 2:
                state["gas_timestamp"] = dsmr_time(groups[0])
                state["gas_delivered"] = number(groups[1])
            elif code in OBIS:
                state[OBIS[code][0]] = number(groups[0])
        except (ValueError, IndexError):
            log.warning("unparseable line: %s", line)
    return state


def find_port(cable_serial: str) -> str | None:
    """Resolve the P1 cable's current /dev/cuaUN from its FTDI serial number."""
    try:
        out = subprocess.run(
            ["/sbin/sysctl", "dev.uftdi"], capture_output=True, text=True, check=False
        ).stdout
    except OSError:
        return None
    for line in out.splitlines():
        if "%pnpinfo" in line and f'sernum="{cable_serial}"' in line:
            m = re.search(r"ttyname=(\w+)", line)
            if m:
                return f"/dev/cua{m.group(1)}"
    return None


class P1Meter:
    def __init__(self, config: dict):
        self.cfg = config
        self.base = config["base_topic"]
        self.last_publish = 0.0
        self.last = {}
        self.running = True
        self.client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id="p1meter")
        if config.get("mqtt_username"):
            self.client.username_pw_set(config["mqtt_username"], config.get("mqtt_password"))
        self.client.will_set(f"{self.base}/availability", "offline", retain=True)
        self.client.on_connect = self.on_connect

    def on_connect(self, client, userdata, flags, reason_code, properties):
        if reason_code.is_failure:
            log.error("MQTT connect failed: %s", reason_code)
            return
        log.info("connected to MQTT %s", self.cfg["mqtt_host"])
        client.publish(f"{self.base}/availability", "online", retain=True)
        self.publish_discovery()

    def publish_discovery(self):
        prefix = self.cfg["discovery_prefix"]
        device = {
            "identifiers": ["p1meter"],
            "name": "Smart meter",
            "model": "DSMR 5 P1",
        }
        sensors = [(k, u, dc, sc) for k, u, dc, sc in OBIS.values()]
        sensors.append(("gas_delivered", "m³", "gas", "total_increasing"))
        for key, unit, device_class, state_class in sensors:
            payload = {
                "name": key.replace("_", " "),
                "unique_id": f"p1meter_{key}",
                "object_id": f"p1meter_{key}",
                "state_topic": f"{self.base}/state",
                "value_template": f"{{{{ value_json.{key} }}}}",
                "availability_topic": f"{self.base}/availability",
                "device": device,
            }
            if unit:
                payload["unit_of_measurement"] = unit
            if device_class:
                payload["device_class"] = device_class
            if state_class:
                payload["state_class"] = state_class
            self.client.publish(
                f"{prefix}/sensor/p1meter/{key}/config", json.dumps(payload), retain=True
            )

    def handle(self, state: dict):
        now = time.monotonic()
        changed = any(
            state.get(k) != self.last.get(k) for k in ("tariff", "gas_timestamp")
        )
        if changed or now - self.last_publish >= self.cfg["live_interval"]:
            self.client.publish(f"{self.base}/state", json.dumps(state), retain=True)
            self.last_publish = now
            self.last = state

    def read_telegrams(self, port: str):
        """Yield CRC-verified telegrams until the port errors or goes quiet."""
        if "://" in port:  # remote serial port; the other end owns the line settings
            ser = serial.serial_for_url(port, baudrate=115200, timeout=5)
        else:
            ser = serial.Serial(
                port, 115200, bytesize=8, parity="N", stopbits=1, timeout=5, exclusive=True
            )
        with ser:
            log.info("reading %s", port)
            buf = None
            quiet_since = time.monotonic()
            while self.running:
                line = ser.readline()
                if not line:
                    if time.monotonic() - quiet_since > 30:
                        log.warning("no data from %s for 30s, reopening", port)
                        return
                    continue
                quiet_since = time.monotonic()
                if line.startswith(b"/"):
                    buf = bytearray(line)
                elif buf is None:
                    continue  # mid-telegram at startup; wait for the next header
                elif line.startswith(b"!"):
                    buf += b"!"
                    expected = line[1:5].decode("ascii", "replace")
                    if f"{crc16(buf):04X}" == expected.upper():
                        yield buf.decode("ascii", "replace")
                    else:
                        log.warning("CRC mismatch (got %s), telegram dropped", expected)
                    buf = None
                else:
                    buf += line

    def run(self):
        self.client.connect_async(self.cfg["mqtt_host"], 1883)
        self.client.loop_start()
        while self.running:
            port = self.cfg.get("serial_url") or find_port(self.cfg["cable_serial"])
            if not port:
                log.error("P1 cable (FTDI sernum %s) not found", self.cfg["cable_serial"])
                time.sleep(10)
                continue
            try:
                for telegram in self.read_telegrams(port):
                    self.handle(parse(telegram))
            except (serial.SerialException, OSError) as exc:
                log.error("serial error on %s: %s", port, exc)
                time.sleep(5)
        self.client.publish(f"{self.base}/availability", "offline", retain=True).wait_for_publish(5)
        self.client.loop_stop()

    def stop(self, *_):
        self.running = False


def main():
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s", stream=sys.stdout)
    with open(CONFIG_PATH) as f:
        config = json.load(f)
    meter = P1Meter(config)
    signal.signal(signal.SIGTERM, meter.stop)
    signal.signal(signal.SIGINT, meter.stop)
    meter.run()


if __name__ == "__main__":
    main()
