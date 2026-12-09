#!/usr/bin/env python3
"""Fetch the AGOU HomeCtrl bouwagenda .ics into a Radicale collection."""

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


def die(message: str) -> None:
    print(f"hoomctrl-feed: {message}", file=sys.stderr)
    raise SystemExit(1)


def env(name: str) -> str:
    value = os.environ.get(name)
    if not value:
        die(f"missing environment variable {name}")
    return value


def request(method, url, data=None, headers=None, opener=None):
    request_object = urllib.request.Request(url, data=data, method=method)
    for key, value in (headers or {}).items():
        request_object.add_header(key, value)
    try:
        with (opener or urllib.request.build_opener()).open(request_object) as response:
            return response.status, response.read(), response.geturl()
    except urllib.error.HTTPError as error:
        return error.code, error.read(), error.geturl()


def portal_login(feed_url: str, username: str, password: str):
    parts = urllib.parse.urlsplit(feed_url)
    origin = f"{parts.scheme}://{parts.netloc}"
    return_url = urllib.parse.quote(parts.path)
    login_url = f"{origin}/Net/Identity/Account/Login?ReturnUrl={return_url}"

    opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(CookieJar())
    )
    login_request = urllib.request.Request(
        login_url,
        headers={"User-Agent": "hoomctrl-feed/1.0"},
    )
    with opener.open(login_request) as response:
        page = response.read().decode("utf-8", "replace")
    match = TOKEN_RE.search(page)
    if not match:
        die("no antiforgery token on the login page")
    form = urllib.parse.urlencode(
        {
            "Input.Email": username,
            "Input.Password": password,
            "__RequestVerificationToken": match.group(1),
        }
    ).encode()
    login_request = urllib.request.Request(
        login_url,
        data=form,
        method="POST",
        headers={
            "User-Agent": "hoomctrl-feed/1.0",
            "Content-Type": "application/x-www-form-urlencoded",
        },
    )
    with opener.open(login_request) as response:
        response.read()
    if "/Account/Login" in opener.open(feed_url).geturl():
        die("portal login failed (check the credentials)")
    return opener


def fetch_feed(opener, url: str) -> str:
    with opener.open(url) as response:
        content_type = response.headers.get("Content-Type", "")
        body = response.read().decode("utf-8", "replace")
    if "text/calendar" not in content_type and not body.lstrip().startswith(
        "BEGIN:VCALENDAR"
    ):
        die(f"feed did not return an .ics (content-type {content_type})")
    return re.sub(r"\r?\n[ \t]", "", body)


def parse_events(ics: str) -> dict[str, str]:
    events = {}
    for block in EVENT_RE.findall(ics):
        uid = UID_RE.search(block)
        if not uid:
            continue
        lines = block.replace("\r\n", "\n").split("\n")
        events[uid.group(1).strip()] = "\r\n".join(lines) + "\r\n"
    return events


def radicale_request(method, url, auth, data=None, headers=None):
    all_headers = {"Authorization": f"Basic {auth}"}
    all_headers.update(headers or {})
    return request(method, url, data, all_headers)


def main() -> None:
    feed_url = env("HOOMCTRL_URL")
    username = env("HOOMCTRL_USERNAME")
    password = env("HOOMCTRL_PASSWORD")
    calendar_name = os.environ.get("HOOMCTRL_CALNAME", "Bouw")
    base = env("RADICALE_BASE_URL").rstrip("/")
    collection = env("RADICALE_COLLECTION")
    if not collection.startswith("/"):
        collection = "/" + collection
    radicale_user = env("RADICALE_USERNAME")
    radicale_password = env("RADICALE_PASSWORD")
    auth = base64.b64encode(
        f"{radicale_user}:{radicale_password}".encode()
    ).decode()

    feed = fetch_feed(
        portal_login(feed_url, username, password),
        feed_url,
    )
    events = parse_events(feed)

    collection_url = base + collection
    properties = {"Content-Type": "application/xml", "Depth": "1"}
    status, body, _ = radicale_request(
        "PROPFIND",
        collection_url,
        auth,
        PROPFIND_BODY.encode(),
        properties,
    )
    if status == 404:
        calendar = (
            '<?xml version="1.0" encoding="utf-8"?>'
            '<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">'
            "<d:set><d:prop>"
            f"<d:displayname>{calendar_name}</d:displayname>"
            '<c:supported-calendar-component-set><c:comp name="VEVENT"/>'
            "</c:supported-calendar-component-set>"
            "</d:prop></d:set></c:mkcalendar>"
        ).encode()
        status, body, _ = radicale_request(
            "MKCALENDAR",
            collection_url,
            auth,
            calendar,
            {"Content-Type": "application/xml"},
        )
        if status not in (200, 201):
            die(
                "MKCALENDAR failed: HTTP "
                f"{status} {body[:200].decode('utf-8', 'replace')}"
            )
        status, body, _ = radicale_request(
            "PROPFIND",
            collection_url,
            auth,
            PROPFIND_BODY.encode(),
            properties,
        )
    if status != 207:
        die(f"PROPFIND failed: HTTP {status}")

    existing = {}
    responses = re.findall(
        r"<(?:[A-Za-z]+:)?response>.*?</(?:[A-Za-z]+:)?response>",
        body.decode("utf-8", "replace"),
        re.DOTALL,
    )
    for block in responses:
        href = HREF_RE.search(block)
        etag = ETAG_RE.search(block)
        if href and href.group(1).rstrip("/").lower().endswith(".ics"):
            existing[urllib.parse.unquote(href.group(1))] = (
                etag.group(1).strip('"') if etag else ""
            )

    for uid, block in events.items():
        item = (
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//hoomctrl-feed//EN\r\n"
            f"CALSCALE:GREGORIAN\r\n{block}END:VCALENDAR\r\n"
        ).encode()
        digest = hashlib.md5(item).hexdigest()
        href = collection + urllib.parse.quote(uid, safe="") + ".ics"
        if base + href in existing and existing[base + href] == digest:
            continue
        status, _, _ = radicale_request(
            "PUT",
            base + href,
            auth,
            item,
            {"Content-Type": "text/calendar; charset=utf-8"},
        )
        if status not in (200, 201, 204):
            die(f"PUT {href} failed: HTTP {status}")

    feed_hrefs = {
        collection + urllib.parse.quote(uid, safe="") + ".ics" for uid in events
    }
    for href in existing:
        if href not in feed_hrefs:
            status, _, _ = radicale_request("DELETE", base + href, auth)
            if status not in (200, 204):
                die(f"DELETE {href} failed: HTTP {status}")


if __name__ == "__main__":
    main()
