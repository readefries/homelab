// Fetch the AGOU HomeCtrl bouwagenda .ics into a Radicale collection.
//
// The HomeCtrl portal has no HTTP basic auth: logging in is an ASP.NET Identity
// form POST (email + password + __RequestVerificationToken) on its /Net app,
// which then 302s to a one-time token-handoff URL on its /Portals app that
// establishes the actual session. vdirsyncer's http storage can't do that chain,
// so this tool does it with stdlib code and syncs the events into Radicale
// itself — one-way, feed wins: events dropped from the feed are deleted, like
// the vdirsyncer feeds (caldav_feeds).
//
// Configuration comes from the environment (rendered into hoomctrl.env by the
// linux-edge role and passed through by vdirsyncer-runner):
//
//	HOOMCTRL_URL          the feed URL (its origin is used for the login)
//	HOOMCTRL_USERNAME     portal login (e-mail)
//	HOOMCTRL_PASSWORD     portal password
//	HOOMCTRL_CALNAME      displayname when creating the collection
//	RADICALE_BASE_URL     e.g. http://radicale:5232
//	RADICALE_COLLECTION   collection path, e.g. /readefries/bouw/
//	RADICALE_USERNAME     Radicale login owning the collection
//	RADICALE_PASSWORD     Radicale password
//
// Quiet when everything works; errors go to stderr, exit 1.
//
// Go port of the former freebsd-final:jails/caldav/files/hoomctrl-feed.py.
package main

import (
	"bytes"
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"net/url"
	"os"
	"regexp"
	"strings"
)

var (
	tokenRe   = regexp.MustCompile(`name="__RequestVerificationToken"[^>]*value="([^"]+)"`)
	eventRe   = regexp.MustCompile(`(?s)BEGIN:VEVENT.*?END:VEVENT`)
	uidRe     = regexp.MustCompile(`(?m)^UID:(.+)$`)
	hrefRe    = regexp.MustCompile(`(?i)<(?:[A-Za-z]+:)?href>([^<]+)<`)
	etagRe    = regexp.MustCompile(`(?i)<(?:[A-Za-z]+:)?getetag>([^<]+)<`)
	respRe    = regexp.MustCompile(`(?s)<(?:[A-Za-z]+:)?response>.*?</(?:[A-Za-z]+:)?response>`)
	unfoldRe  = regexp.MustCompile(`\r?\n[ \t]`)
)

const propfindBody = `<?xml version="1.0"?>` +
	`<d:propfind xmlns:d="DAV:"><d:prop><d:getetag/></d:prop></d:propfind>`

func die(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, "hoomctrl-feed: "+format+"\n", args...)
	os.Exit(1)
}

func env(name string) string {
	v := os.Getenv(name)
	if v == "" {
		die("missing environment variable %s", name)
	}
	return v
}

type response struct {
	status int
	header http.Header
	body   []byte
	url    string
}

func do(client *http.Client, method, rawurl string, data []byte, headers map[string]string) response {
	var body io.Reader
	if data != nil {
		body = bytes.NewReader(data)
	}
	req, err := http.NewRequest(method, rawurl, body)
	if err != nil {
		die("%s %s: %v", method, rawurl, err)
	}
	req.Header.Set("User-Agent", "hoomctrl-feed/1.0")
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	resp, err := client.Do(req)
	if err != nil {
		die("%s %s: %v", method, rawurl, err)
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(resp.Body)
	if err != nil {
		die("%s %s: reading body: %v", method, rawurl, err)
	}
	return response{status: resp.StatusCode, header: resp.Header, body: b, url: resp.Request.URL.String()}
}

// portalLogin POSTs the login form and lands on the authenticated portal; it returns
// a client holding the /Portals session cookies (and /Net, harmless).
func portalLogin(feedURL, username, password string) *http.Client {
	jar, err := cookiejar.New(nil)
	if err != nil {
		die("cookiejar: %v", err)
	}
	client := &http.Client{Jar: jar}

	parts, err := url.Parse(feedURL)
	if err != nil {
		die("bad HOOMCTRL_URL: %v", err)
	}
	origin := parts.Scheme + "://" + parts.Host
	returnURL := url.QueryEscape(parts.Path)
	loginURL := origin + "/Net/Identity/Account/Login?ReturnUrl=" + returnURL

	page := do(client, "GET", loginURL, nil, nil)
	m := tokenRe.FindSubmatch(page.body)
	if m == nil {
		die("no antiforgery token on the login page")
	}
	form := url.Values{
		"Input.Email":                   {username},
		"Input.Password":                {password},
		"__RequestVerificationToken":    {string(m[1])},
	}
	do(client, "POST", loginURL, []byte(form.Encode()), map[string]string{
		"Content-Type": "application/x-www-form-urlencoded",
	})
	// A failed login re-renders the form (200, no redirect); the client only ends
	// up back on the login page in that case.
	if strings.Contains(do(client, "GET", feedURL, nil, nil).url, "/Account/Login") {
		die("portal login failed (check the credentials)")
	}
	return client
}

func fetchFeed(client *http.Client, rawurl string) string {
	resp := do(client, "GET", rawurl, nil, nil)
	ctype := resp.header.Get("Content-Type")
	body := string(resp.body)
	if !strings.Contains(ctype, "text/calendar") && !strings.HasPrefix(strings.TrimLeft(body, " \t\r\n"), "BEGIN:VCALENDAR") {
		die("feed did not return an .ics (content-type %s)", ctype)
	}
	// Unfold (RFC 5545: continuation lines start with a space or tab).
	return unfoldRe.ReplaceAllString(body, "")
}

func parseEvents(ics string) map[string]string {
	events := map[string]string{}
	for _, block := range eventRe.FindAllString(ics, -1) {
		m := uidRe.FindStringSubmatch(block)
		if m == nil {
			continue
		}
		lines := strings.Split(strings.ReplaceAll(block, "\r\n", "\n"), "\n")
		events[strings.TrimSpace(m[1])] = strings.Join(lines, "\r\n") + "\r\n"
	}
	return events
}

func main() {
	feedURL := env("HOOMCTRL_URL")
	username := env("HOOMCTRL_USERNAME")
	password := env("HOOMCTRL_PASSWORD")
	calname := os.Getenv("HOOMCTRL_CALNAME")
	if calname == "" {
		calname = "Bouw"
	}
	base := strings.TrimRight(env("RADICALE_BASE_URL"), "/")
	collection := env("RADICALE_COLLECTION")
	if !strings.HasPrefix(collection, "/") {
		collection = "/" + collection
	}
	auth := base64.StdEncoding.EncodeToString(
		[]byte(env("RADICALE_USERNAME") + ":" + env("RADICALE_PASSWORD")))

	client := portalLogin(feedURL, username, password)
	events := parseEvents(fetchFeed(client, feedURL))

	rad := func(method, rawurl string, data []byte, headers map[string]string) response {
		if headers == nil {
			headers = map[string]string{}
		}
		headers["Authorization"] = "Basic " + auth
		return do(http.DefaultClient, method, rawurl, data, headers)
	}

	collURL := base + collection
	propHeaders := map[string]string{"Content-Type": "application/xml", "Depth": "1"}
	resp := rad("PROPFIND", collURL, []byte(propfindBody), propHeaders)
	if resp.status == 404 {
		mkcal := `<?xml version="1.0" encoding="utf-8"?>` +
			`<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">` +
			`<d:set><d:prop>` +
			`<d:displayname>` + calname + `</d:displayname>` +
			`<c:supported-calendar-component-set><c:comp name="VEVENT"/></c:supported-calendar-component-set>` +
			`</d:prop></d:set></c:mkcalendar>`
		resp = rad("MKCALENDAR", collURL, []byte(mkcal), map[string]string{"Content-Type": "application/xml"})
		if resp.status != 200 && resp.status != 201 {
			die("MKCALENDAR failed: HTTP %d %.200s", resp.status, resp.body)
		}
		resp = rad("PROPFIND", collURL, []byte(propfindBody), propHeaders)
	}
	if resp.status != 207 {
		die("PROPFIND failed: HTTP %d", resp.status)
	}

	// One <D:response> per item: href + etag.
	existing := map[string]string{}
	for _, block := range respRe.FindAllString(string(resp.body), -1) {
		href := hrefRe.FindStringSubmatch(block)
		etag := etagRe.FindStringSubmatch(block)
		if href == nil {
			continue
		}
		h := href[1]
		if strings.HasSuffix(strings.ToLower(strings.TrimRight(h, "/")), ".ics") {
			unquoted, err := url.PathUnescape(h)
			if err != nil {
				unquoted = h
			}
			e := ""
			if etag != nil {
				e = strings.Trim(etag[1], `"`)
			}
			existing[unquoted] = e
		}
	}

	put, deleted, unchanged := 0, 0, 0
	for uid, block := range events {
		// Radicale's etag is the md5 of the stored item; skip the PUT when the
		// feed event is byte-identical to what's already there (no client churn).
		item := []byte("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//hoomctrl-feed//EN\r\n" +
			"CALSCALE:GREGORIAN\r\n" + block + "END:VCALENDAR\r\n")
		sum := md5.Sum(item)
		digest := hex.EncodeToString(sum[:])
		href := collection + url.PathEscape(uid) + ".ics"
		if existing[base+href] == digest {
			unchanged++
			continue
		}
		resp := rad("PUT", base+href, item, map[string]string{"Content-Type": "text/calendar; charset=utf-8"})
		if resp.status != 200 && resp.status != 201 && resp.status != 204 {
			die("PUT %s failed: HTTP %d", href, resp.status)
		}
		put++
	}

	feedHrefs := map[string]bool{}
	for uid := range events {
		feedHrefs[collection+url.PathEscape(uid)+".ics"] = true
	}
	for href := range existing {
		if !feedHrefs[href] {
			resp := rad("DELETE", base+href, nil, nil)
			if resp.status != 200 && resp.status != 204 {
				die("DELETE %s failed: HTTP %d", href, resp.status)
			}
			deleted++
		}
	}

	// Silence on success is the convention here (like the vdirsyncer feeds, which
	// only log warnings/errors); uncomment for debugging.
	// fmt.Printf("hoomctrl-feed: %d in feed, %d put, %d unchanged, %d deleted\n",
	// 	len(events), put, unchanged, deleted)
}
