# MQTT (FreeBSD jail)

> Historical implementation. Production Mosquitto now runs as an RB5009 container
> at `172.16.3.15`; see [`router/README.md`](../../router/README.md). The former
> mnemonic jail no longer exists.

This documents the earlier FreeBSD successor to the retired k3s MQTT deployment.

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
