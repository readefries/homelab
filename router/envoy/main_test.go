package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"
)

var testNow = time.Unix(1_800_000_000, 0)

func jwt(expires time.Time) string {
	claims := base64.RawURLEncoding.EncodeToString([]byte(fmt.Sprintf(`{"exp":%d}`, expires.Unix())))
	return "e30." + claims + ".sig"
}

// rig is a collector between a pretend gateway and a pretend ntfy.
type rig struct {
	*collector
	status    int    // what the gateway answers with
	inverters string // its list of inverters
	published map[string]string
	alerts    []string // "priority: title"
}

func newRig(t *testing.T, token string) *rig {
	t.Helper()
	r := &rig{status: 200, published: map[string]string{}}
	r.inverters = fmt.Sprintf(`[
		{"serialNumber":"111","lastReportDate":%d,"devType":1,"lastReportWatts":95,"maxReportWatts":301},
		{"serialNumber":"222","lastReportDate":%d,"devType":1,"lastReportWatts":0,"maxReportWatts":299}]`,
		testNow.Unix()-60, testNow.Unix()-3600)
	gateway := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Header.Get("Authorization") != "Bearer "+token {
			w.WriteHeader(401)
			return
		}
		w.WriteHeader(r.status)
		switch req.URL.Path {
		case "/api/v1/production":
			io.WriteString(w, `{"wattHoursToday":1234,"wattHoursSevenDays":56789,"wattHoursLifetime":12345678901,"wattsNow":95}`)
		case "/api/v1/production/inverters":
			io.WriteString(w, r.inverters)
		}
	}))
	t.Cleanup(gateway.Close)
	ntfy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, req *http.Request) {
		if req.Method != "POST" || req.URL.Path != "/secret-topic" {
			t.Errorf("ntfy got %s %s", req.Method, req.URL.Path)
		}
		r.alerts = append(r.alerts, req.Header.Get("Priority")+": "+req.Header.Get("Title"))
	}))
	t.Cleanup(ntfy.Close)

	dir := t.TempDir()
	write := func(name, content string) string {
		path := filepath.Join(dir, name)
		if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
			t.Fatal(err)
		}
		return path
	}
	path := write("envoy.json", fmt.Sprintf(`{"mqtt_host":"x","envoy_url":%q,"token_file":%q,"ntfy_topic_file":%q}`,
		gateway.URL, write("token", token+"\n"), write("ntfy-topic", "secret-topic\n")))
	cfg, err := loadConfig(path)
	if err != nil {
		t.Fatal(err)
	}
	r.collector = newCollector(cfg, func(topic string, payload []byte) { r.published[topic] = string(payload) })
	r.ntfyURL = ntfy.URL + "/"
	r.now = func() time.Time { return testNow }
	return r
}

func (r *rig) expectAlerts(t *testing.T, want ...string) {
	t.Helper()
	if len(r.alerts) != len(want) || (len(want) > 0 && !reflect.DeepEqual(r.alerts, want)) {
		t.Errorf("alerts = %q, want %q", r.alerts, want)
	}
}

func sameJSON(t *testing.T, got, want string) {
	t.Helper()
	var a, b any
	if err := json.Unmarshal([]byte(got), &a); err != nil {
		t.Fatalf("%q: %v", got, err)
	}
	json.Unmarshal([]byte(want), &b)
	if !reflect.DeepEqual(a, b) {
		t.Errorf("got  %s\nwant %s", got, want)
	}
}

func TestPublishes(t *testing.T) {
	r := newRig(t, jwt(testNow.Add(100*24*time.Hour+6*time.Hour)))
	r.poll(context.Background())
	sameJSON(t, r.published["envoy/state"], fmt.Sprintf(`{"watts_now":95,"wh_today":1234,"wh_7days":56789,
		"wh_lifetime":12345678901,"inverters_total":2,"inverters_reporting":1,"last_report":%d,"token_days_left":100.3}`,
		testNow.Unix()-60))
	sameJSON(t, r.published["envoy/inverter/111"],
		fmt.Sprintf(`{"watts":95,"max_watts":301,"last_report":%d}`, testNow.Unix()-60))
	if len(r.published) != 3 {
		t.Errorf("published %v", r.published)
	}
	if !strings.Contains(r.published["envoy/state"], "12345678901") {
		t.Errorf("large number changed its notation: %s", r.published["envoy/state"])
	}
	r.expectAlerts(t)
}

func TestMissingValues(t *testing.T) {
	r := newRig(t, "not-a-jwt")
	r.inverters = `[{"serialNumber":"111"}]`
	r.poll(context.Background())
	if strings.Contains(r.published["envoy/state"], "token_days_left") {
		t.Errorf("state = %s", r.published["envoy/state"])
	}
	sameJSON(t, r.published["envoy/inverter/111"], `{"watts":null,"max_watts":null,"last_report":null}`)
}

func TestRejectedTokenAlertsOnceAndClears(t *testing.T) {
	token := jwt(testNow.Add(100 * 24 * time.Hour))
	r := newRig(t, token)
	os.WriteFile(r.cfg.TokenFile, []byte(jwt(testNow.Add(99*24*time.Hour))), 0o600)
	r.poll(context.Background())
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy token rejected")
	if len(r.published) != 0 {
		t.Errorf("published %v", r.published)
	}
	// The new token is picked up without a restart.
	os.WriteFile(r.cfg.TokenFile, []byte(token), 0o600)
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy token rejected", "default: Envoy collector OK again")
}

func TestUnreachableAlertsAfterTenPolls(t *testing.T) {
	r := newRig(t, jwt(testNow.Add(100*24*time.Hour)))
	r.status = 503
	for i := 0; i < failAlertAfter-1; i++ {
		r.poll(context.Background())
	}
	r.expectAlerts(t)
	r.poll(context.Background())
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy unreachable")
	r.status = 200
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy unreachable", "default: Envoy collector OK again")
	if r.failures != 0 {
		t.Errorf("failures = %d", r.failures)
	}
}

func TestGarbageCountsAsFailure(t *testing.T) {
	r := newRig(t, jwt(testNow.Add(100*24*time.Hour)))
	r.inverters = `<html>`
	r.poll(context.Background())
	if r.failures != 1 || len(r.published) != 0 {
		t.Errorf("failures = %d, published %v", r.failures, r.published)
	}
}

func TestMissingToken(t *testing.T) {
	r := newRig(t, "x")
	os.Remove(r.cfg.TokenFile)
	r.poll(context.Background())
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy collector: no token")
}

func TestExpiryWarnsOncePerDay(t *testing.T) {
	r := newRig(t, jwt(testNow.Add(29*24*time.Hour)))
	at := testNow
	r.now = func() time.Time { return at }
	r.poll(context.Background())
	at = at.Add(23 * time.Hour)
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy token expires soon")
	at = at.Add(2 * time.Hour)
	r.poll(context.Background())
	r.expectAlerts(t, "high: Envoy token expires soon", "high: Envoy token expires soon")
	at = testNow.Add(30 * 24 * time.Hour)
	r.poll(context.Background())
	if last := r.alerts[len(r.alerts)-1]; last != "high: Envoy token EXPIRED" {
		t.Errorf("last alert = %q", last)
	}
}

// The ntfy topic works as a password: it must not end up in the log.
func TestNtfyFailureKeepsTopicOutOfLog(t *testing.T) {
	r := newRig(t, "x")
	r.ntfyURL = "http://127.0.0.1:1/"
	var out bytes.Buffer
	logg.SetOutput(&out)
	defer logg.SetOutput(os.Stdout)
	r.ntfy(context.Background(), "title", "message", "high")
	if !strings.Contains(out.String(), "ntfy failed") || strings.Contains(out.String(), "secret-topic") {
		t.Errorf("log = %q", out.String())
	}
}

func TestConfig(t *testing.T) {
	cfg, err := loadConfig("envoy.json")
	if err != nil {
		t.Fatal(err)
	}
	if cfg.PollSeconds != 60 || cfg.Timeout != 15 || cfg.MqttPort != 1883 || cfg.TokenFile != "/config/token" {
		t.Errorf("cfg = %+v", cfg)
	}
}
