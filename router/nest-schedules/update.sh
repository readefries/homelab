#!/bin/sh
# Update the nest-schedules container on the router after build.sh push:
# the router cannot change a container's image in place, so stop/remove/re-add.
# Usage (on the RB5009): update.sh <new-tag>
set -eu
TAG=${1:?usage: update.sh <new-tag>}
IMAGE=codeberg.org/readefries/nest-schedules
/container stop nest-schedules
/container remove nest-schedules
/container
add name=nest-schedules remote-image=$IMAGE:$TAG interface=veth-nest-schedules \
    root-dir=usb1/containers/nest-schedules mountlists=nest-schedules hostname=nest-schedules \
    dns=9.9.9.9 start-on-boot=yes restart-policy=always logging=yes memory-high=64M \
    comment="Nest heating schedules - see codeberg.org/readefries/nest-schedules"
