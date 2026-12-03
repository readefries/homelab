#!/usr/local/bin/python3.12
# (shebang pinned to the py312 flavor like the PKG lines in the Bastillefile —
# the jail has no unversioned /usr/local/bin/python3)
"""Fetch the AGOU HomeCtrl bouwagenda .ics into a Radicale collection.

The HomeCtrl portal has no HTTP basic auth: logging in is an ASP.NET Identity
form POST (email + password + __RequestVerificationToken) on its /Net app,
which then 302s to a one-time token-handoff URL on its /Portals app that
establishes the actual session. vdirsyncer's http storage can't do that chain,
so this script does it with stdlib code and syncs the events into Radicale
itself — one-way, feed wins: events dropped from the feed are deleted, like
the vdirsyncer feeds (caldav_feeds).

Configuration comes from the environment (rendered into
/usr/local/etc/hoomctrl-feed.env by the caldav role and sourced by cron):

    HOOMCTRL_URL          the feed URL (its origin is used for the login)
    HOOMCTRL_USERNAME     portal login (e-mail)
    HOOMCTRL_PASSWORD     portal password
    HOOMCTRL_CALNAME      displayname when creating the collection
    RADICALE_BASE_URL     e.g. http://<jail ip>:5232
    RADICALE_COLLECTION   collection path, e.g. /readefries/bouw/
    RADICALE_USERNAME     Radicale login owning the collection
    RADICALE_PASSWORD     Radicale password

Quiet when everything works (cron >> logfile); errors go to stderr, exit 1.
"""

import base64
import hashlib
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from http.cookiejar import CookieJar

TOKEN_RE = re.compile(
    r'name="__RequestVerificationToken"[^>]*value="([^"]+)"'
)
EVENT_RE = re.compile(r"BEGIN:VEVENT.*?END:VEVENT", re.DOTALL)
UID_RE = re.compile(r"^UID:(.+)$", re.MULTILINE)
HREF_RE = re.compile(r"<(?:[A-Za-z]+:)?href>([^<]+)<", re.I)
ETAG_RE = re.compile(r"<(?:[A-Za-z]+:)?getetag>([^<]+)<", re.I)

PROPFIND_BODY = (
    '<?xml version="1.0"?>'
    '<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>'
)


def die(msg):
    print("hoomctrl-feed: " + msg, file=sys.stderr)
    sys.exit(1)


def env(name):
    value = os.environ.get(name)
    if not value:
        die("missing environment variable " + name)
    return value


def request(method, url, data=None, headers=None, opener=None):
    """One HTTP request; returns (status, body, final_url). 4xx/5xx raise."""
    req = urllib.request.Request(url, data=data, method=method)
    for key, value in (headers or {}).items():
        req.add_header(key, value)
    try:
        with (opener or urllib.request.build_opener()).open(req) as resp:
            return resp.status, resp.read(), resp.geturl()
    except urllib.error.HTTPError as err:
        return err.code, err.read(), err.geturl()


def portal_login(feed_url, username, password):
    """POST the login form and land on the authenticated portal; returns a
    cookie opener holding the /Portals session (and /Net, harmless)."""
    parts = urllib.parse.urlsplit(feed_url)
    origin = "%s://%s" % (parts.scheme, parts.netloc)
    return_url = urllib.parse.quote(parts.path)
    login_url = origin + "/Net/Identity/Account/Login?ReturnUrl=" + return_url

    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(CookieJar()))
    req = urllib.request.Request(login_url, headers={"User-Agent": "hoomctrl-feed/1.0"})
    with opener.open(req) as resp:
        page = resp.read().decode("utf-8", "replace")
    match = TOKEN_RE.search(page)
    if not match:
        die("no antiforgery token on the login page")
    form = urllib.parse.urlencode({
        "Input.Email": username,
        "Input.Password": password,
        "__RequestVerificationToken": match.group(1),
    }).encode()
    req = urllib.request.Request(
        login_url, data=form, method="POST",
        headers={"User-Agent": "hoomctrl-feed/1.0",
                 "Content-Type": "application/x-www-form-urlencoded"},
    )
    with opener.open(req) as resp:
        resp.read()
    # A failed login re-renders the form (200, no redirect); urllib only ends
    # up back on the login page in that case.
    if "/Account/Login" in opener.open(feed_url).geturl():
        die("portal login failed (check the credentials)")
    return opener


def fetch_feed(opener, url):
    with opener.open(url) as resp:
        ctype = resp.headers.get("Content-Type", "")
        body = resp.read().decode("utf-8", "replace")
    if "text/calendar" not in ctype and not body.lstrip().startswith("BEGIN:VCALENDAR"):
        die("feed did not return an .ics (content-type %s)" % ctype)
    # Unfold (RFC 5545: continuation lines start with a space or tab).
    return re.sub(r"\r?\n[ \t]", "", body)


def parse_events(ics):
    events = {}
    for block in EVENT_RE.findall(ics):
        uid = UID_RE.search(block)
        if not uid:
            continue
        lines = block.replace("\r\n", "\n").split("\n")
        events[uid.group(1).strip()] = "\r\n".join(lines) + "\r\n"
    return events


def radicale_request(method, url, auth, data=None, headers=None):
    all_headers = {"Authorization": "Basic " + auth}
    all_headers.update(headers or {})
    return request(method, url, data=data, headers=all_headers)


def main():
    feed_url = env("HOOMCTRL_URL")
    username = env("HOOMCTRL_USERNAME")
    password = env("HOOMCTRL_PASSWORD")
    calname = os.environ.get("HOOMCTRL_CALNAME", "Bouw")
    base = env("RADICALE_BASE_URL").rstrip("/")
    collection = env("RADICALE_COLLECTION")
    if not collection.startswith("/"):
        collection = "/" + collection
    rad_user = env("RADICALE_USERNAME")
    rad_pass = env("RADICALE_PASSWORD")
    auth = base64.b64encode(("%s:%s" % (rad_user, rad_pass)).encode()).decode()

    feed = fetch_feed(portal_login(feed_url, username, password), feed_url)
    events = parse_events(feed)

    coll_url = base + collection
    prop = {"Content-Type": "application/xml", "Depth": "1"}
    status, body, _ = radicale_request("PROPFIND", coll_url, auth, PROPFIND_BODY.encode(), prop)
    if status == 404:
        mkcal = (
            '<?xml version="1.0" encoding="utf-8"?>'
            '<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">'
            "<d:set><d:prop>"
            "<d:displayname>%s</d:displayname>"
            '<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>'
            "</d:prop></d:set></c:mkcalendar>" % calname
        ).encode()
        status, body, _ = radicale_request(
            "MKCALENDAR", coll_url, auth, mkcal, {"Content-Type": "application/xml"})
        if status not in (200, 201):
            die("MKCALENDAR failed: HTTP %s %s" % (status, body[:200].decode("utf-8", "replace")))
        status, body, _ = radicale_request("PROPFIND", coll_url, auth, PROPFIND_BODY.encode(), prop)
    if status != 207:
        die("PROPFIND failed: HTTP %s" % status)

    # One <D:response> per item: href + etag.
    existing = {}
    for block in re.findall(r"<(?:[A-Za-z]+:)?response>.*?</(?:[A-Za-z]+:)?response>", body.decode("utf-8", "replace"), re.DOTALL):
        href = HREF_RE.search(block)
        etag = ETAG_RE.search(block)
        if href and href.group(1).rstrip("/").lower().endswith(".ics"):
            existing[urllib.parse.unquote(href.group(1))] = (
                etag.group(1).strip('"') if etag else "")

    put = deleted = unchanged = 0
    for uid, block in events.items():
        # Radicale's etag is the md5 of the stored item; skip the PUT when the
        # feed event is byte-identical to what's already there (no client churn).
        item = (
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//hoomctrl-feed//EN\r\n"
            "CALSCALE:GREGORIAN\r\n" + block + "END:VCALENDAR\r\n"
        ).encode()
        digest = hashlib.md5(item).hexdigest()
        href = collection + urllib.parse.quote(uid, safe="") + ".ics"
        if base + href in existing and existing[base + href] == digest:
            unchanged += 1
            continue
        status, _, _ = radicale_request(
            "PUT", base + href, auth, item,
            {"Content-Type": "text/calendar; charset=utf-8"})
        if status not in (200, 201, 204):
            die("PUT %s failed: HTTP %s" % (href, status))
        put += 1

    feed_hrefs = {collection + urllib.parse.quote(uid, safe="") + ".ics" for uid in events}
    for href in existing:
        if href not in feed_hrefs:
            status, _, _ = radicale_request("DELETE", base + href, auth)
            if status not in (200, 204):
                die("DELETE %s failed: HTTP %s" % (href, status))
            deleted += 1

    # Silence on success is the convention here (like the vdirsyncer cron, which
    # only logs warnings/errors); uncomment for debugging.
    # print("hoomctrl-feed: %d in feed, %d put, %d unchanged, %d deleted" % (
    #     len(events), put, unchanged, deleted))


if __name__ == "__main__":
    main()
