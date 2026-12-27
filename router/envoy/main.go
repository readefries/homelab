// Enphase Envoy (IQ Gateway) -> MQTT, for the Telegraf/VictoriaMetrics/Grafana stack.
//
// Polls the gateway's local API and publishes retained JSON:
//
//	<base>/state              watts_now, wh_today, wh_7days, wh_lifetime, inverters_total,
//	                          inverters_reporting, last_report, token_days_left
//	<base>/inverter/<serial>  watts, max_watts, last_report   (one per microinverter)
//	<base>/availability       online/offline (last will)
//
// The gateway (firmware D7+) wants a JWT from Enphase's Entrez service (an "owner" token lasts a
// year). It sits in a file next to the config (token_file), never in the image or the repo, and is
// read again on every poll. The Envoy has a self-signed certificate on its LAN address, so it is not
// verified. This unit is not metered (no CTs): production comes from the microinverters, which report
// about every 5 minutes, so polling faster than a minute adds nothing. House consumption comes from
// the P1 meter.
//
// Alerts (ntfy, topic read from ntfy_topic_file, optional): the token is within 30 days of expiry
// (once a day), the token is missing or rejected (401), the gateway has been unreachable for 10 polls.
//
// Config: $ENVOY_CONFIG, default /config/envoy.json.
package main

import (
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"math"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	mqtt "github.com/eclipse/paho.mqtt.golang"
)

const (
	tokenWarnDays   = 30
	failAlertAfter  = 10
	reportingWindow = 20 * time.Minute // an inverter counts as reporting if it reported within this long
)

var logg = log.New(os.Stdout, "", 0)

type config struct {
	MqttHost      string  `json:"mqtt_host"`
	MqttPort      int     `json:"mqtt_port"`
	BaseTopic     string  `json:"base_topic"`
	EnvoyURL      string  `json:"envoy_url"`
	TokenFile     string  `json:"token_file"`
	NtfyTopicFile string  `json:"ntfy_topic_file"`
	PollSeconds   float64 `json:"poll_seconds"`
	Timeout       float64 `json:"timeout"`
}

func loadConfig(path string) (config, error) {
	cfg := config{
		MqttPort:      1883,
		BaseTopic:     "envoy",
		TokenFile:     "/config/token",
		NtfyTopicFile: "/config/ntfy-topic",
		PollSeconds:   60,
		Timeout:       15,
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return cfg, err
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		return cfg, fmt.Errorf("%s: %w", path, err)
	}
	if cfg.MqttHost == "" || cfg.EnvoyURL == "" {
		return cfg, fmt.Errorf("%s: mqtt_host and envoy_url are required", path)
	}
	if cfg.PollSeconds <= 0 || cfg.Timeout <= 0 {
		return cfg, fmt.Errorf("%s: poll_seconds and timeout must be above 0", path)
	}
	return cfg, nil
}

func seconds(s float64) time.Duration { return time.Duration(s * float64(time.Second)) }

// readFile returns the trimmed contents, or "" if there are none.
func readFile(path string) string {
	data, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(data))
}

// tokenExpiry reads the expiry from the JWT payload. The signature is not checked: this only
// decides when to warn.
func tokenExpiry(token string) (time.Time, bool) {
	parts := strings.Split(token, ".")
	if len(parts) < 2 {
		return time.Time{}, false
	}
	payload, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(parts[1], "="))
	if err != nil {
		return time.Time{}, false
	}
	var claims struct {
		Exp *float64 `json:"exp"`
	}
	if json.Unmarshal(payload, &claims) != nil || claims.Exp == nil {
		return time.Time{}, false
	}
	return time.Unix(int64(*claims.Exp), 0), true
}

// What the gateway answers. Numbers pass through as they are; nil when a field is missing.
type production struct {
	WattsNow           *json.Number `json:"wattsNow"`
	WattHoursToday     *json.Number `json:"wattHoursToday"`
	WattHoursSevenDays *json.Number `json:"wattHoursSevenDays"`
	WattHoursLifetime  *json.Number `json:"wattHoursLifetime"`
}

type inverter struct {
	SerialNumber    string       `json:"serialNumber"`
	LastReportDate  *int64       `json:"lastReportDate"`
	LastReportWatts *json.Number `json:"lastReportWatts"`
	MaxReportWatts  *json.Number `json:"maxReportWatts"`
}

func (i inverter) reported() int64 {
	if i.LastReportDate == nil {
		return 0
	}
	return *i.LastReportDate
}

// What goes to MQTT.
type state struct {
	WattsNow           *json.Number `json:"watts_now,omitempty"`
	WhToday            *json.Number `json:"wh_today,omitempty"`
	Wh7days            *json.Number `json:"wh_7days,omitempty"`
	WhLifetime         *json.Number `json:"wh_lifetime,omitempty"`
	InvertersTotal     int          `json:"inverters_total"`
	InvertersReporting int          `json:"inverters_reporting"`
	LastReport         int64        `json:"last_report"`
	TokenDaysLeft      *float64     `json:"token_days_left,omitempty"`
}

type inverterState struct {
	Watts      *json.Number `json:"watts"`
	MaxWatts   *json.Number `json:"max_watts"`
	LastReport *int64       `json:"last_report"`
}

func summarize(prod production, inverters []inverter, daysLeft *float64, now time.Time) state {
	s := state{
		WattsNow:       prod.WattsNow,
		WhToday:        prod.WattHoursToday,
		Wh7days:        prod.WattHoursSevenDays,
		WhLifetime:     prod.WattHoursLifetime,
		InvertersTotal: len(inverters),
		TokenDaysLeft:  daysLeft,
	}
	for _, inv := range inverters {
		at := inv.reported()
		if now.Sub(time.Unix(at, 0)) < reportingWindow {
			s.InvertersReporting++
		}
		s.LastReport = max(s.LastReport, at)
	}
	return s
}

// httpStatus is an answer from the gateway that isn't a 200.
type httpStatus int

func (e httpStatus) Error() string { return fmt.Sprintf("HTTP %d from the gateway", int(e)) }

type collector struct {
	cfg     config
	gateway *http.Client
	web     *http.Client
	ntfyURL string
	publish func(topic string, payload []byte)
	now     func() time.Time

	failures         int
	alerted          map[string]bool // alert kinds currently raised, so each is sent once
	lastTokenWarning time.Time
}

func newCollector(cfg config, publish func(string, []byte)) *collector {
	transport := http.DefaultTransport.(*http.Transport).Clone()
	transport.TLSClientConfig = &tls.Config{InsecureSkipVerify: true} // self-signed, see above
	return &collector{
		cfg:     cfg,
		gateway: &http.Client{Timeout: seconds(cfg.Timeout), Transport: transport},
		web:     &http.Client{Timeout: 10 * time.Second},
		ntfyURL: "https://ntfy.sh/",
		publish: publish,
		now:     time.Now,
		alerted: map[string]bool{},
	}
}

func (c *collector) get(ctx context.Context, path, token string, into any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.cfg.EnvoyURL+path, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := c.gateway.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return httpStatus(resp.StatusCode)
	}
	return json.NewDecoder(resp.Body).Decode(into)
}

func (c *collector) publishJSON(topic string, payload any) {
	body, err := json.Marshal(payload)
	if err != nil {
		// Never publish an empty body: that deletes the retained message.
		logg.Printf("ERROR %s not published: %v", topic, err)
		return
	}
	c.publish(c.cfg.BaseTopic+"/"+topic, body)
}

func (c *collector) poll(ctx context.Context) {
	token := readFile(c.cfg.TokenFile)
	if token == "" {
		logg.Printf("ERROR no token in %s", c.cfg.TokenFile)
		c.alert(ctx, "notoken", "Envoy collector: no token", c.cfg.TokenFile+" is empty or missing.")
		return
	}
	var daysLeft *float64
	if exp, ok := tokenExpiry(token); ok {
		days := math.Round(exp.Sub(c.now()).Hours()/24*10) / 10
		daysLeft = &days
		c.checkTokenExpiry(ctx, days)
	}

	var prod production
	var inverters []inverter
	err := c.get(ctx, "/api/v1/production", token, &prod)
	if err == nil {
		err = c.get(ctx, "/api/v1/production/inverters", token, &inverters)
	}
	if ctx.Err() != nil {
		return // stopping, not a failure
	}
	var status httpStatus
	switch {
	case errors.As(err, &status) && status == http.StatusUnauthorized:
		logg.Print("ERROR the gateway rejected the token (401)")
		c.alert(ctx, "401", "Envoy token rejected",
			"The Envoy answered 401. The token is expired or revoked: make a new one at "+
				"entrez.enphaseenergy.com and replace usb1/envoy/token.")
		return
	case errors.As(err, &status):
		logg.Printf("ERROR %v", err)
		c.noteFailure(ctx)
		return
	case err != nil:
		logg.Printf("ERROR gateway unreachable: %v", err)
		c.noteFailure(ctx)
		return
	}

	c.clear(ctx, "401", "notoken", "down")
	c.failures = 0
	s := summarize(prod, inverters, daysLeft, c.now())
	c.publishJSON("state", s)
	for _, inv := range inverters {
		c.publishJSON("inverter/"+inv.SerialNumber,
			inverterState{inv.LastReportWatts, inv.MaxReportWatts, inv.LastReportDate})
	}
	logg.Printf("INFO %s W now, %s Wh today, %d/%d inverters reporting",
		text(s.WattsNow), text(s.WhToday), s.InvertersReporting, s.InvertersTotal)
}

func text(n *json.Number) string {
	if n == nil {
		return "?"
	}
	return n.String()
}

func (c *collector) noteFailure(ctx context.Context) {
	c.failures++
	if c.failures == failAlertAfter {
		c.alert(ctx, "down", "Envoy unreachable",
			fmt.Sprintf("The gateway at %s hasn't answered for %d polls.", c.cfg.EnvoyURL, failAlertAfter))
	}
}

func (c *collector) checkTokenExpiry(ctx context.Context, daysLeft float64) {
	if daysLeft > tokenWarnDays || c.now().Sub(c.lastTokenWarning) <= 24*time.Hour {
		return
	}
	c.lastTokenWarning = c.now()
	title := "Envoy token expires soon"
	if daysLeft <= 0 {
		title = "Envoy token EXPIRED"
	}
	c.ntfy(ctx, title, fmt.Sprintf("%.1f days left. Make a new owner token at entrez.enphaseenergy.com "+
		"and replace usb1/envoy/token on the router.", daysLeft), "high")
}

func (c *collector) alert(ctx context.Context, kind, title, message string) {
	if c.alerted[kind] {
		return
	}
	c.alerted[kind] = true
	c.ntfy(ctx, title, message, "high")
}

func (c *collector) clear(ctx context.Context, kinds ...string) {
	for _, kind := range kinds {
		if c.alerted[kind] {
			delete(c.alerted, kind)
			c.ntfy(ctx, "Envoy collector OK again", "The gateway answers again.", "default")
		}
	}
}

func (c *collector) ntfy(ctx context.Context, title, message, priority string) {
	topic := readFile(c.cfg.NtfyTopicFile)
	if topic == "" {
		return
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.ntfyURL+topic, strings.NewReader(message))
	if err != nil {
		logg.Print("WARNING ntfy failed: bad topic") // the error would show it
		return
	}
	req.Header.Set("Title", title)
	req.Header.Set("Priority", priority)
	resp, err := c.web.Do(req)
	if err != nil {
		// http's errors contain the address, and the topic in it works as a password.
		var withURL *url.Error
		if errors.As(err, &withURL) {
			err = withURL.Err
		}
		logg.Printf("WARNING ntfy failed: %v", err)
		return
	}
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		logg.Printf("WARNING ntfy failed: HTTP %d", resp.StatusCode)
	}
}

// pollSafely keeps the collector going whatever one poll did.
func (c *collector) pollSafely(ctx context.Context) {
	defer func() {
		if r := recover(); r != nil {
			logg.Printf("ERROR poll failed: %v", r)
		}
	}()
	c.poll(ctx)
}

func (c *collector) run(ctx context.Context) {
	ticker := time.NewTicker(seconds(c.cfg.PollSeconds))
	defer ticker.Stop()
	for {
		c.pollSafely(ctx)
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}

func main() {
	path := os.Getenv("ENVOY_CONFIG")
	if path == "" {
		path = "/config/envoy.json"
	}
	cfg, err := loadConfig(path)
	if err != nil {
		logg.Fatalf("ERROR config: %v", err)
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	availability := cfg.BaseTopic + "/availability"
	client := mqtt.NewClient(mqtt.NewClientOptions().
		AddBroker(fmt.Sprintf("tcp://%s:%d", cfg.MqttHost, cfg.MqttPort)).
		SetClientID("envoy").
		SetAutoReconnect(true).
		SetMaxReconnectInterval(30*time.Second).
		SetConnectRetry(true).
		SetConnectRetryInterval(5*time.Second).
		SetWill(availability, "offline", 0, true).
		SetOnConnectHandler(func(client mqtt.Client) {
			logg.Printf("INFO connected to %s", cfg.MqttHost)
			client.Publish(availability, 0, true, "online")
		}))
	client.Connect() // keeps trying by itself; polling goes on meanwhile

	newCollector(cfg, func(topic string, payload []byte) {
		client.Publish(topic, 0, true, payload)
	}).run(ctx)

	client.Publish(availability, 0, true, "offline").WaitTimeout(2 * time.Second)
	client.Disconnect(250)
	logg.Print("INFO stopped")
}
