#!/bin/sh

set -eu

jail_name="web"
site_root="/usr/local/www/site"
package_owner="readefries"
package_name="readefries-web"

latest=$(bastille cmd "${jail_name}" sh -lc '
  curl -fsSL "https://codeberg.org/api/v1/packages/'"${package_owner}"'?type=generic" \
    | jq -r "[.[] | select(.name==\"'"${package_name}"'\")] | sort_by(.created_at) | last | .version // empty"
')

[ -n "${latest}" ]

bastille cmd "${jail_name}" sh -lc '
  set -eu
  latest="'"${latest}"'"
  site_root="'"${site_root}"'"
  tarball="/tmp/public-${latest}.tar.gz"
  staging=$(mktemp -d /tmp/web-stage.XXXXXX)
  trap "rm -rf \"${staging}\" \"${tarball}\"" EXIT
  curl -fsSL -o "${tarball}" "https://codeberg.org/api/packages/'"${package_owner}"'/generic/'"${package_name}"'/${latest}/public-${latest}.tar.gz"
  tar -C "${staging}" -xzf "${tarball}"
  find "${site_root}" -mindepth 1 -delete
  cp -a "${staging}"/. "${site_root}"/
'

echo "updated web jail to package version ${latest}"
