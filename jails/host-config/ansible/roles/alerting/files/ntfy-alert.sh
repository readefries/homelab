#!/bin/sh
# Generic ntfy.sh alert sender, shared by every check-*.sh script in this role.
#
# Usage: ntfy-alert.sh <priority> <title> <message>
#   priority: ntfy priority (min|low|default|high|urgent)
#
# The topic lives in /usr/local/etc/ntfy-topic (root-only, rendered from the vault
# by the `alerting` role) rather than baked into this script, so the script itself
# stays safe to read/commit while the actual topic name (which anyone who knows it
# can read/write to) stays secret.
set -eu

PRIORITY=${1:?usage: ntfy-alert.sh <priority> <title> <message>}
TITLE=${2:?title required}
MESSAGE=${3:?message required}

TOPIC_FILE=/usr/local/etc/ntfy-topic
if [ ! -r "$TOPIC_FILE" ]; then
  logger -t ntfy-alert "no $TOPIC_FILE — can't send: $TITLE: $MESSAGE"
  exit 1
fi
TOPIC=$(cat "$TOPIC_FILE")

curl -fsS \
  -H "Title: ${TITLE}" \
  -H "Priority: ${PRIORITY}" \
  -d "${MESSAGE}" \
  "https://ntfy.sh/${TOPIC}" >/dev/null \
  || { logger -t ntfy-alert "failed to send: $TITLE: $MESSAGE"; exit 1; }
