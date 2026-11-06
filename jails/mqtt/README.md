# MQTT (FreeBSD jail)

Mirror of [`mqtt/`](../../mqtt) (the retired k3s deployment), running as a Bastille
jail at `172.16.3.15`. Broker for IoT devices — the ESP32 doorbell and the
[`zigbee2mqtt`](../zigbee2mqtt) jail. Stateless enough (no critical retained state)
that no CARP/active-passive story is needed — single host, deployed on **mnemonic**.

## Components

- **Jail**: `mqtt`, FreeBSD `{{ freebsd_release }}` thin jail. FreeBSD packages it
  directly (`mosquitto`, currently 2.1.2). No build-from-source.
- **Runs as** `nobody` (the port ships no dedicated user — see the Bastillefile).
- **Listener**: plain MQTT on **1883**, no TLS, `allow_anonymous true` — this jail is
  only ever reached from the LAN (never routed through `ingress`, since MQTT isn't
  HTTP), same trust boundary the old k3s `ClusterIP`-only default had. Revisit with a
  password file (`mosquitto_passwd`) if the network trust model ever changes.
- **Persistence**: `/var/db/mosquitto/` (retained messages), logs in
  `/var/log/mosquitto/`.

## Deploy

```bash
ansible-playbook -i inventory site.yaml --tags mqtt
```

## Clients

- ESP32 doorbell (`doorbell.yaml`/`doorbell.yaml.j2` at repo root) — `mqtt.broker`
  points at this jail's IP.
- [`zigbee2mqtt`](../zigbee2mqtt) jail — `mqtt.server` in its `configuration.yaml`
  points at this jail's IP.

## Status

Deployed 2026-07-26, replacing the k3s `mqtt` namespace (Mosquitto Deployment +
LoadBalancer Service), which was decommissioned the same day.
