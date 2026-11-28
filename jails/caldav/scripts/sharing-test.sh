#!/bin/bash
# Tests Radicale map sharing (readefries/{hannah,piter}-shared -> the kids' calendars):
# discovery, content, writes both ways, ctag/sync-token, sync-collection REPORT, and that
# nobody else gains access. Creates and deletes two test events in hannah/calendar.
# Defaults to the test instance on :5233 (see TODO.md); B=http://172.16.3.14:5232 for prod.
# Usage: [B=<base url>] sharing-test.sh <path to .env.secrets>
set -u
set -a; . "$1"; set +a
B=${B:-http://172.16.3.14:5233}
pw() { local v="CALDAV_${1^^}_PASSWORD"; printf '%s' "${!v}"; }
req() { # user method path [depth] [body] [content-type]
  printf 'user = "%s:%s"\n' "$1" "$(pw "$1")" | curl -s -K - -X "$2" ${4:+-H "Depth: $4"} \
    ${6:+-H "Content-Type: $6"} ${5:+--data-binary "$5"} -w '\n%{http_code}' "$B$3"
}
code() { req "$@" | tail -1; }
body() { req "$@" | sed '$d'; }
PROPS='<?xml version="1.0"?><d:propfind xmlns:d="DAV:" xmlns:cs="http://calendarserver.org/ns/"><d:prop><d:displayname/><d:resourcetype/><cs:getctag/><d:sync-token/></d:prop></d:propfind>'
ETAGS='<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>'
count() { body "$1" PROPFIND "$2" 1 "$ETAGS" application/xml | grep -o '\.ics</' | wc -l; }
ctag() { body "$1" PROPFIND "$2" 0 "$PROPS" application/xml | grep -oE '<CS:getctag>[^<]+|<cs:getctag>[^<]+' | sed 's/.*>//'; }
synctok() { body "$1" PROPFIND "$2" 0 "$PROPS" application/xml | grep -oiE '<([a-z]+:)?sync-token>[^<]+' | sed 's/.*>//'; }
ok=0; bad=0
check() { if [ "$2" = "$3" ]; then echo "PASS  $1 ($2)"; ok=$((ok+1)); else echo "FAIL  $1: got '$2', want '$3'"; bad=$((bad+1)); fi; }

echo "== 1. discovery: what readefries sees in /readefries/"
body readefries PROPFIND /readefries/ 1 "$PROPS" application/xml | grep -oiE '<D:href>[^<]+|<D:displayname>[^<]*' | sed -E 's/<[^>]+>//' | paste - - | sed 's/^/      /'
L=$(body readefries PROPFIND /readefries/ 1 "$PROPS" application/xml)
check "hannah-shared listed" "$(grep -c '/readefries/hannah-shared/' <<<"$L")" 1
check "piter-shared listed" "$(grep -c '/readefries/piter-shared/' <<<"$L")" 1
check "hannah-shared is a calendar" "$(body readefries PROPFIND /readefries/hannah-shared/ 0 "$PROPS" application/xml | grep -ciE '<C:calendar ?/>')" 1

echo "== 2. same content as the source"
check "hannah item count share = source" "$(count readefries /readefries/hannah-shared/)" "$(count hannah /hannah/calendar/)"
check "piter item count share = source" "$(count readefries /readefries/piter-shared/)" "$(count piter /piter/calendar/)"

echo "== 3. write via the share -> lands in hannah's calendar"
UID1="sharing-test-$(date +%s)-a"
ICS1=$'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//sharing-test//EN\r\nBEGIN:VEVENT\r\nUID:'"$UID1"$'\r\nDTSTAMP:20261128T000000Z\r\nDTSTART:20261201T090000Z\r\nDTEND:20261201T100000Z\r\nSUMMARY:sharing test A\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n'
c0_share=$(ctag readefries /readefries/hannah-shared/); c0_src=$(ctag hannah /hannah/calendar/); s0=$(synctok readefries /readefries/hannah-shared/)
check "PUT via share" "$(code readefries PUT /readefries/hannah-shared/$UID1.ics '' "$ICS1" text/calendar)" 201
check "visible to hannah in her own calendar" "$(code hannah GET /hannah/calendar/$UID1.ics)" 200
check "summary intact" "$(body hannah GET /hannah/calendar/$UID1.ics | grep -c 'SUMMARY:sharing test A')" 1
[ "$(ctag hannah /hannah/calendar/)" != "$c0_src" ] && check "source ctag changed" yes yes || check "source ctag changed" no yes
[ "$(ctag readefries /readefries/hannah-shared/)" != "$c0_share" ] && check "share ctag changed" yes yes || check "share ctag changed" no yes
[ "$(synctok readefries /readefries/hannah-shared/)" != "$s0" ] && check "share sync-token changed" yes yes || check "share sync-token changed" no yes

echo "== 4. write by hannah directly -> visible via the share"
UID2="sharing-test-$(date +%s)-b"
ICS2=${ICS1//$UID1/$UID2}; ICS2=${ICS2//sharing test A/sharing test B}
c1_share=$(ctag readefries /readefries/hannah-shared/)
check "PUT by hannah" "$(code hannah PUT /hannah/calendar/$UID2.ics '' "$ICS2" text/calendar)" 201
check "visible via share" "$(code readefries GET /readefries/hannah-shared/$UID2.ics)" 200
[ "$(ctag readefries /readefries/hannah-shared/)" != "$c1_share" ] && check "share ctag changed on source write" yes yes || check "share ctag changed on source write" no yes

echo "== 5. sync-collection REPORT on the share (what most clients use)"
SR='<?xml version="1.0"?><d:sync-collection xmlns:d="DAV:"><d:sync-token>'"$s0"'</d:sync-token><d:sync-level>1</d:sync-level><d:prop><d:getetag/></d:prop></d:sync-collection>'
R=$(req readefries REPORT /readefries/hannah-shared/ '' "$SR" application/xml)
check "REPORT status" "$(tail -1 <<<"$R")" 207
check "REPORT reports both new items" "$(grep -oE "$UID1|$UID2" <<<"$R" | sort -u | wc -l)" 2

echo "== 6. edit + delete via the share"
check "edit via share" "$(code readefries PUT /readefries/hannah-shared/$UID2.ics '' "${ICS2//sharing test B/sharing test B edited}" text/calendar)" 204
check "edit visible to hannah" "$(body hannah GET /hannah/calendar/$UID2.ics | grep -c 'B edited')" 1
check "DELETE via share" "$(code readefries DELETE /readefries/hannah-shared/$UID1.ics)" 200
check "gone for hannah" "$(code hannah GET /hannah/calendar/$UID1.ics)" 404
check "DELETE by hannah" "$(code hannah DELETE /hannah/calendar/$UID2.ics)" 200
check "gone via share" "$(code readefries GET /readefries/hannah-shared/$UID2.ics)" 404

echo "== 7. nobody else gains access"
check "elizabeth: readefries's tree" "$(code elizabeth PROPFIND /readefries/ 1 "$PROPS" application/xml)" 403
check "elizabeth: the share path" "$(code elizabeth GET /readefries/hannah-shared/)" 403
check "hannah: readefries's tree" "$(code hannah PROPFIND /readefries/ 1 "$PROPS" application/xml)" 403
check "piter: hannah's calendar" "$(code piter GET /hannah/calendar/)" 403
check "elizabeth still sees hannah (unchanged rights)" "$(code elizabeth PROPFIND /hannah/calendar/ 0 "$PROPS" application/xml)" 207
check "hannah cannot create shares" "$(printf 'user = "hannah:%s"\n' "$(pw hannah)" | curl -s -K - -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data '{"PathMapped":"/hannah/calendar/","PathOrToken":"/hannah/x/","User":"piter","Permissions":"rw"}' $B/.sharing/v1/map/create)" 403

echo "== 8. every share in caldav_calendar_shares: listed, same content, writable both ways"
# recipient path owner source (keep in sync with group_vars caldav_calendar_shares)
SHARES="readefries /readefries/hannah-shared/ hannah /hannah/calendar/
readefries /readefries/piter-shared/ piter /piter/calendar/
elizabeth /elizabeth/hannah-shared/ hannah /hannah/calendar/
elizabeth /elizabeth/piter-shared/ piter /piter/calendar/
elizabeth /elizabeth/arthur-shared/ arthur /arthur/calendar/
arthur /arthur/hannah-shared/ hannah /hannah/calendar/
arthur /arthur/piter-shared/ piter /piter/calendar/
arthur /arthur/elizabeth-shared/ elizabeth /elizabeth/personal/"
while read -r u p o s; do
  check "$u: $p listed in /$u/" "$(body "$u" PROPFIND "/$u/" 1 "$PROPS" application/xml | grep -o "<[a-zA-Z:]*href>$p<" | wc -l)" 1
  check "$u: $p same item count as $s" "$(count "$u" "$p")" "$(count "$o" "$s")"
  U="sharing-test-$(date +%s)-$u-$o"; I=${ICS1//$UID1/$U}
  check "$u: PUT via $p" "$(code "$u" PUT "$p$U.ics" '' "$I" text/calendar)" 201
  check "$o: sees it in $s" "$(code "$o" GET "$s$U.ics")" 200
  check "$o: DELETE in $s" "$(code "$o" DELETE "$s$U.ics")" 200
  check "$u: gone via $p" "$(code "$u" GET "$p$U.ics")" 404
  check "$u: cannot delete the shared collection $p" "$(code "$u" DELETE "$p")" 403
done <<<"$SHARES"

echo "== 9. shares that must NOT exist"
check "readefries gets no arthur/elizabeth shares" "$(body readefries PROPFIND /readefries/ 1 "$PROPS" application/xml | grep -oE -- '(arthur|elizabeth)-shared' | wc -l)" 0
check "hannah sees nothing of the others in her tree" "$(body hannah PROPFIND /hannah/ 1 "$PROPS" application/xml | grep -oE -- '-shared/' | wc -l)" 0
check "piter: elizabeth's share path" "$(code piter GET /elizabeth/arthur-shared/)" 403
check "hannah: arthur's share path" "$(code hannah GET /arthur/elizabeth-shared/)" 403
check "readefries: elizabeth's calendar" "$(code readefries GET /elizabeth/personal/)" 403

echo; echo "passed $ok, failed $bad"
