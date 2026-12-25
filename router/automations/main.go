// Home automations over MQTT, replacing the handful of Home Assistant rules that
// mattered. Talks only to Mosquitto; zigbee2mqtt does the Zigbee side.
//
// Rules:
//   hallway   motion on hallway_sensor -> hallway's left channel (inside light) on,
//             off hallway_on_seconds after the motion trigger. Re-triggering restarts
//             the timer. Triggers on the *change* to occupied, like the HA state
//             trigger it replaces: z2m republishes the sensor's full state (with
//             "occupancy") on every illuminance/temperature report, and reacting to
//             each of those would keep the light on indefinitely.
//             A light that someone switched on by hand (wall switch or app: an ON we
//             did not command) is left alone by the motion timer, so it stays on while
//             they are in the hallway; instead it is switched off hallway_max_on_seconds
//             (30 min) after it came on, in case it was forgotten. Switching it off by
//             hand cancels all of that. The automation learns the light's state from the
//             switch's own reports (zigbee2mqtt/<switch>), asking for it at connect.
//   outside   hallway's right channel (outside light) on at sunset, off at sunrise.
//             Acts only on the day/night transition (and once at startup), so a
//             manual override from the wall switch holds until the next transition
//             instead of being reverted every check.
//
// The doorbell's quiet hours are deliberately NOT here: they run on the doorbell itself
// (ESPHome), so they keep working with this service or the network down.
//
// Config: $AUTOMATIONS_CONFIG, default /usr/local/etc/automations.json (rendered by the
// `automations` Ansible role).
//
// Go port of the former freebsd-final:jails/automations/files/automations.py.
package main

import (
	"encoding/json"
	"fmt"
	"log"
	"math"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
	_ "time/tzdata" // the container image has no zoneinfo database

	mqtt "github.com/eclipse/paho.mqtt.golang"
)

const configPath = "/usr/local/etc/automations.json"

// How long after a command we still recognise the switch's state report as its echo.
const echoWindow = 10 * time.Second

const defaultHallwayMaxOnSeconds = 1800.0

var logg = log.New(os.Stdout, "INFO ", 0)

type dimmerConfig struct {
	Device     string   `json:"device"`
	Group      string   `json:"group"`
	SceneCycle []string `json:"scene_cycle"`
}

type config struct {
	MqttHost               string                   `json:"mqtt_host"`
	MqttPort               int                      `json:"mqtt_port"`
	BaseTopic              string                   `json:"base_topic"`
	Timezone               string                   `json:"timezone"`
	Latitude               json.Number              `json:"latitude"`
	Longitude              json.Number              `json:"longitude"`
	Sensor                 string                   `json:"sensor"`
	Switch                 string                   `json:"switch"`
	InsideChannel          string                   `json:"inside_channel"`
	OutsideChannel         string                   `json:"outside_channel"`
	HallwayOnSeconds       json.Number              `json:"hallway_on_seconds"`
	HallwayMaxOnSeconds    json.Number              `json:"hallway_max_on_seconds"`
	Schedules              []map[string]interface{} `json:"schedules"`
	Scenes                 map[string]map[string]interface{} `json:"scenes"`
	Dimmer                 *dimmerConfig            `json:"dimmer"`
	SceneTransitionSeconds json.Number              `json:"scene_transition_seconds"`
}

// num accepts both JSON numbers and quoted numbers (the config is rendered through
// Jinja, so numbers can arrive as strings) and returns the float value. NaN and ±Inf
// are rejected: ParseFloat accepts "NaN"/"Inf", and FormatFloat turns them back into a
// json.Number that json.Marshal refuses, which would drop the whole payload.
func num(v interface{}) (float64, error) {
	var f float64
	var err error
	switch n := v.(type) {
	case json.Number:
		f, err = n.Float64()
	case string:
		f, err = strconv.ParseFloat(n, 64)
	case nil:
		return 0, fmt.Errorf("missing number")
	default:
		return 0, fmt.Errorf("not a number: %v", v)
	}
	if err != nil {
		return 0, err
	}
	if math.IsNaN(f) || math.IsInf(f, 0) {
		return 0, fmt.Errorf("not a finite number: %v", v)
	}
	return f, nil
}

func numDefault(v interface{}, def float64) float64 {
	if f, err := num(v); err == nil {
		return f
	}
	return def
}

func intDefault(v interface{}, def int) int {
	if f, err := num(v); err == nil {
		return int(f)
	}
	return def
}

func str(v interface{}) string {
	s, _ := v.(string)
	return s
}

type automations struct {
	cfg           *config
	tz            *time.Location
	lat, lon      float64
	switchSet     string
	sensorTopic   string
	switchTopic   string
	switchGet     string
	insideKey     string
	dimmerTopic   string
	schedulesTopic string

	client mqtt.Client

	mu               sync.Mutex
	occupied         *bool // last seen occupancy (nil = unknown)
	offTimer         *time.Timer
	maxTimer         *time.Timer
	light            string // inside light's last reported state: "ON"/"OFF"/""
	manual           bool   // ON, and not because of us
	expected         map[string]time.Time // state we just commanded -> deadline for its echo
	sceneIdx         int
	schedules        []map[string]interface{}
	schedulesFromMQ  bool
	schedulesMu      sync.Mutex
}

func newAutomations(cfg *config) (*automations, error) {
	tz, err := time.LoadLocation(cfg.Timezone)
	if err != nil {
		return nil, fmt.Errorf("timezone %q: %w", cfg.Timezone, err)
	}
	lat, err := cfg.Latitude.Float64()
	if err != nil {
		return nil, fmt.Errorf("latitude: %w", err)
	}
	lon, err := cfg.Longitude.Float64()
	if err != nil {
		return nil, fmt.Errorf("longitude: %w", err)
	}
	a := &automations{
		cfg:            cfg,
		tz:             tz,
		lat:            lat,
		lon:            lon,
		switchSet:      cfg.BaseTopic + "/" + cfg.Switch + "/set",
		sensorTopic:    cfg.BaseTopic + "/" + cfg.Sensor,
		switchTopic:    cfg.BaseTopic + "/" + cfg.Switch,
		insideKey:      "state_" + cfg.InsideChannel,
		schedulesTopic: "automations/schedules",
		expected:       map[string]time.Time{},
		schedules:      cfg.Schedules,
	}
	a.switchGet = a.switchTopic + "/get"
	if cfg.Dimmer != nil {
		a.dimmerTopic = cfg.BaseTopic + "/" + cfg.Dimmer.Device
	}

	opts := mqtt.NewClientOptions().
		AddBroker(fmt.Sprintf("tcp://%s:%d", cfg.MqttHost, portOr(cfg.MqttPort))).
		SetClientID("automations").
		SetAutoReconnect(true).
		SetConnectRetry(true). // like connect_async: keep trying the first connect
		SetConnectRetryInterval(5 * time.Second).
		SetOnConnectHandler(a.onConnect).
		SetDefaultPublishHandler(a.onMessage)
	a.client = mqtt.NewClient(opts)
	return a, nil
}

func portOr(p int) int {
	if p == 0 {
		return 1883
	}
	return p
}

// ---------------------------------------------------------------- MQTT

func (a *automations) onConnect(c mqtt.Client) {
	logg.Printf("connected to %s", a.cfg.MqttHost)
	// Subscribed here, not once at startup, so a broker restart re-subscribes.
	c.Subscribe(a.sensorTopic, 0, nil)
	c.Subscribe(a.switchTopic, 0, nil)
	if a.dimmerTopic != "" {
		c.Subscribe(a.dimmerTopic, 0, nil)
	}
	c.Subscribe(a.schedulesTopic, 0, nil)
	// z2m only publishes a state when it changes; ask for the current one so a restart
	// of this service doesn't leave the light's state unknown.
	publish(c, a.switchGet, map[string]string{a.insideKey: ""}, false)
	// Seed the retained schedules topic from the config if nothing published it yet.
	publish(c, a.schedulesTopic+"/get", "", false)
	time.Sleep(500 * time.Millisecond)
	a.schedulesMu.Lock()
	fromMQ := a.schedulesFromMQ
	a.schedulesMu.Unlock()
	if !fromMQ {
		logg.Printf("seeding %s from config", a.schedulesTopic)
		a.schedulesMu.Lock()
		seed := a.schedules
		a.schedulesMu.Unlock()
		publish(c, a.schedulesTopic, seed, true)
	}
}

func publish(c mqtt.Client, topic string, payload interface{}, retain bool) {
	body, err := json.Marshal(payload)
	if err != nil {
		logg.Printf("not published to %s: %v", topic, err)
		return
	}
	publishBody(c, topic, body, retain)
}

// publishBody publishes an already-encoded payload. It never sends an empty body (a
// retained empty message deletes the retained state instead of updating it) and logs
// a publish that fails, e.g. a command dropped while the client is reconnecting.
func publishBody(c mqtt.Client, topic string, body []byte, retain bool) {
	if len(body) == 0 {
		logg.Printf("not published to %s: empty payload", topic)
		return
	}
	tok := c.Publish(topic, 0, retain, body)
	go func() {
		if tok.WaitTimeout(10*time.Second) && tok.Error() != nil {
			logg.Printf("publish to %s failed: %v", topic, tok.Error())
		}
	}()
}

func decode(payload []byte) (map[string]interface{}, bool) {
	dec := json.NewDecoder(strings.NewReader(string(payload)))
	dec.UseNumber()
	var obj map[string]interface{}
	if err := dec.Decode(&obj); err != nil {
		return nil, false
	}
	return obj, true
}

func (a *automations) onMessage(c mqtt.Client, msg mqtt.Message) {
	// The schedules topic carries a JSON *list*, so handle it before the
	// object-only decode below.
	if msg.Topic() == a.schedulesTopic {
		dec := json.NewDecoder(strings.NewReader(string(msg.Payload())))
		dec.UseNumber()
		var list []map[string]interface{}
		if err := dec.Decode(&list); err != nil {
			logg.Printf("ignoring invalid schedules payload on %s", msg.Topic())
			return
		}
		a.schedulesMu.Lock()
		a.schedules = list
		a.schedulesFromMQ = true
		a.schedulesMu.Unlock()
		logg.Printf("schedules reloaded from MQTT (%d entries)", len(list))
		return
	}
	obj, ok := decode(msg.Payload())
	if !ok {
		return
	}
	switch msg.Topic() {
	case a.switchTopic:
		a.onSwitchState(str(obj[a.insideKey]))
		return
	case a.dimmerTopic:
		if a.dimmerTopic != "" {
			a.onDimmer(obj)
			return
		}
	}
	occ, ok := obj["occupancy"].(bool)
	if !ok {
		return
	}
	a.mu.Lock()
	rising := occ && (a.occupied == nil || !*a.occupied)
	a.occupied = &occ
	a.mu.Unlock()
	if rising {
		a.hallwayMotion()
	}
}

func (a *automations) setChannel(channel, state string) {
	logg.Printf("%s -> %s", channel, state)
	publish(a.client, a.switchSet, map[string]string{"state_" + channel: state}, false)
}

// commandInside switches the inside light and remembers that the state report that
// follows is ours. Callers hold a.mu.
func (a *automations) commandInside(state string) {
	a.expected = map[string]time.Time{state: time.Now().Add(echoWindow)}
	a.setChannel(a.cfg.InsideChannel, state)
}

// --------------------------------------------------------------- hallway

func (a *automations) cancelTimers() {
	for _, t := range []*time.Timer{a.offTimer, a.maxTimer} {
		if t != nil {
			t.Stop()
		}
	}
	a.offTimer = nil
	a.maxTimer = nil
}

func (a *automations) startTimer(seconds float64, fn func()) *time.Timer {
	return time.AfterFunc(time.Duration(seconds*float64(time.Second)), fn)
}

// onSwitchState handles the switch's state reports (z2m republishes them on every
// report, so only a *change* means anything).
func (a *automations) onSwitchState(state string) {
	if state != "ON" && state != "OFF" {
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	previous := a.light
	a.light = state
	if state == previous {
		return
	}
	deadline, had := a.expected[state]
	a.expected = map[string]time.Time{}
	if had && time.Now().Before(deadline) {
		return // the echo of our own command
	}
	if state == "ON" {
		// Someone switched it on (or it was already on when we started): don't let
		// the motion timer turn it off, but don't leave it on forever either.
		logg.Print("inside light switched on by hand")
		a.manual = true
		a.cancelTimers()
		maxSec := numDefault(a.cfg.HallwayMaxOnSeconds, defaultHallwayMaxOnSeconds)
		a.maxTimer = a.startTimer(maxSec, a.hallwayMaxOff)
	} else {
		if previous != "" {
			logg.Print("inside light switched off by hand")
		}
		a.manual = false
		a.cancelTimers()
	}
}

func (a *automations) hallwayMotion() {
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.manual && a.light == "ON" {
		logg.Print("motion, but the inside light was switched on by hand: leaving it")
		return
	}
	a.commandInside("ON")
	if a.offTimer != nil {
		a.offTimer.Stop()
	}
	onSec, _ := num(a.cfg.HallwayOnSeconds)
	a.offTimer = a.startTimer(onSec, a.hallwayOff)
}

func (a *automations) hallwayOff() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.offTimer = nil
	a.commandInside("OFF")
}

func (a *automations) hallwayMaxOff() {
	a.mu.Lock()
	defer a.mu.Unlock()
	a.maxTimer = nil
	if a.light == "ON" {
		logg.Printf("inside light still on after %.0f s: switching it off",
			numDefault(a.cfg.HallwayMaxOnSeconds, defaultHallwayMaxOnSeconds))
		a.manual = false
		a.commandInside("OFF")
	}
}

// --------------------------------------------------------------- outside

func (a *automations) isDark(now time.Time) bool {
	sunrise, sunset := sunEvents(a.lat, a.lon, now.In(a.tz))
	return now.Before(sunrise) || !now.Before(sunset)
}

func (a *automations) outsideLoop(stop <-chan struct{}) {
	var lastDark *bool // nil: apply the current state once at startup
	for {
		now := time.Now().In(a.tz)
		dark := a.isDark(now)
		if lastDark == nil || dark != *lastDark {
			a.setChannel(a.cfg.OutsideChannel, map[bool]string{true: "ON", false: "OFF"}[dark])
			lastDark = &dark
		}
		select {
		case <-stop:
			return
		// Short poll rather than sleeping until the next sun event: survives clock
		// steps (NTP at boot) and DST without any special handling.
		case <-time.After(30 * time.Second):
		}
	}
}

// -------------------------------------------------------------- schedules

// scheduleFireTime is today's fire time for a schedule: "HH:MM", or
// "sunset±MM"/"sunrise±MM".
func (a *automations) scheduleFireTime(sched map[string]interface{}, now time.Time) (time.Time, error) {
	t := str(sched["time"])
	if strings.HasPrefix(t, "sunset") || strings.HasPrefix(t, "sunrise") {
		offset := 0
		base := t
		if i := strings.IndexAny(t, "+-"); i >= 0 {
			base = t[:i]
			n, err := strconv.Atoi(t[i+1:])
			if err != nil {
				return time.Time{}, err
			}
			if t[i] == '-' {
				n = -n
			}
			offset = n
		}
		sunrise, sunset := sunEvents(a.lat, a.lon, now.In(a.tz))
		var ev time.Time
		if base == "sunset" {
			ev = sunset
		} else {
			ev = sunrise
		}
		return ev.Add(time.Duration(offset) * time.Minute), nil
	}
	var hh, mm int
	if _, err := fmt.Sscanf(t, "%d:%d", &hh, &mm); err != nil {
		return time.Time{}, fmt.Errorf("bad schedule time %q", t)
	}
	return time.Date(now.Year(), now.Month(), now.Day(), hh, mm, 0, 0, a.tz), nil
}

func (a *automations) setTargets(targets []interface{}, payload map[string]interface{}) {
	body, err := json.Marshal(payload)
	if err != nil {
		logg.Printf("schedule -> %v: not published: %v", targets, err)
		return
	}
	for _, t := range targets {
		logg.Printf("schedule -> %v: %s", t, body)
		publishBody(a.client, fmt.Sprintf("%s/%v/set", a.cfg.BaseTopic, t), body, false)
	}
}

// scenePayload is the /set payload for a named scene: its configured attributes plus
// state ON, and scene_transition_seconds unless the scene sets its own transition.
func (a *automations) scenePayload(name string) map[string]interface{} {
	payload := map[string]interface{}{"state": "ON"}
	for k, v := range a.cfg.Scenes[name] {
		payload[k] = v
	}
	if _, ok := payload["transition"]; !ok {
		payload["transition"] = json.Number(strconv.FormatFloat(
			numDefault(a.cfg.SceneTransitionSeconds, 5), 'f', -1, 64))
	}
	return payload
}

func (a *automations) runSchedule(sched map[string]interface{}) {
	kind := str(sched["kind"])
	if kind == "" {
		kind = "off"
	}
	targets, _ := sched["targets"].([]interface{})
	switch kind {
	case "wake_up":
		payload := map[string]interface{}{
			"state":      "ON",
			"brightness": json.Number(strconv.Itoa(intDefault(sched["brightness"], 254))),
			"transition": json.Number(strconv.Itoa(intDefault(sched["transition"], 600))),
		}
		a.setTargets(targets, payload)
		if offAfter := numDefault(sched["turn_off_after_seconds"], 0); offAfter > 0 {
			time.AfterFunc(time.Duration(offAfter*float64(time.Second)), func() {
				a.setTargets(targets, map[string]interface{}{"state": "OFF"})
			})
		}
	case "scene":
		a.setTargets(targets, a.scenePayload(str(sched["scene"])))
	default: // off / go to sleep
		a.setTargets(targets, map[string]interface{}{"state": "OFF"})
	}
}

func (a *automations) scheduleLoop(stop <-chan struct{}) {
	fired := map[string]bool{} // (schedule name, date): fire each schedule at most once per day
	first := true
	for {
		now := time.Now().In(a.tz)
		day := strings.ToLower(now.Weekday().String())
		a.schedulesMu.Lock()
		schedules := append([]map[string]interface{}(nil), a.schedules...)
		a.schedulesMu.Unlock()
		for i, sched := range schedules {
			if enabled, ok := sched["enabled"].(bool); ok && !enabled {
				continue
			}
			if days, ok := sched["days"].([]interface{}); ok && len(days) > 0 {
				match := false
				for _, d := range days {
					if str(d) == day {
						match = true
						break
					}
				}
				if !match {
					continue
				}
			}
			name := str(sched["name"])
			if name == "" {
				name = strconv.Itoa(i)
			}
			key := name + "|" + now.Format("2006-01-02")
			if fired[key] {
				continue
			}
			ft, err := a.scheduleFireTime(sched, now)
			if err != nil {
				logg.Printf("schedule %s: %v", name, err)
				continue
			}
			if first && now.Sub(ft) > 10*time.Minute {
				// Restarted long after the fire time: assume it fired before the
				// restart rather than re-firing a morning wake-up at 4 PM.
				fired[key] = true
				continue
			}
			if !now.Before(ft) {
				fired[key] = true
				logg.Printf("schedule fires: %s", name)
				a.runSchedule(sched)
			}
		}
		first = false
		select {
		case <-stop:
			return
		case <-time.After(30 * time.Second):
		}
	}
}

// ----------------------------------------------------------------- dimmer

// The RWL022's genOnOff/genLevelCtrl/genScenes clusters are BOUND to the Living_room
// group in zigbee2mqtt, so on/off and the dim buttons act on the lights at the radio
// level and this daemon must NOT also handle those actions. Only the scene-rotate
// button (recall_0, recall_1) goes through MQTT and advances `scene_cycle` on the group.
// The dimmer also publishes without an action, for example when it reports its battery:
// that is not a button press and must leave the lights alone.
func (a *automations) onDimmer(payload map[string]interface{}) {
	action := str(payload["action"])
	if !strings.HasPrefix(action, "recall_") {
		return
	}
	cfg := a.cfg.Dimmer
	if len(cfg.SceneCycle) == 0 {
		return
	}
	a.mu.Lock()
	scene := cfg.SceneCycle[a.sceneIdx%len(cfg.SceneCycle)]
	a.sceneIdx++
	a.mu.Unlock()
	logg.Printf("dimmer scene button (%s) -> scene %s on %s", action, scene, cfg.Group)
	publish(a.client, fmt.Sprintf("%s/%s/set", a.cfg.BaseTopic, cfg.Group), a.scenePayload(scene), false)
}

// ------------------------------------------------------------------ main

func (a *automations) run() {
	stop := make(chan struct{})
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sig
		close(stop)
	}()

	token := a.client.Connect()
	token.Wait()
	if err := token.Error(); err != nil {
		logg.Printf("MQTT connect failed: %v", err)
	}
	// Give the first connect a moment so the startup outside-light publish isn't
	// just queued behind it (paho would still deliver it, this only tidies logs).
	time.Sleep(2 * time.Second)
	go a.scheduleLoop(stop)
	a.outsideLoop(stop)
	a.client.Disconnect(250)
	logg.Print("stopped")
}

func main() {
	path := os.Getenv("AUTOMATIONS_CONFIG")
	if path == "" {
		path = configPath
	}
	f, err := os.Open(path)
	if err != nil {
		logg.Fatalf("open %s: %v", path, err)
	}
	defer f.Close()
	dec := json.NewDecoder(f)
	dec.UseNumber() // rendered through Jinja, numbers can arrive as strings
	var cfg config
	if err := dec.Decode(&cfg); err != nil {
		logg.Fatalf("parse %s: %v", path, err)
	}
	a, err := newAutomations(&cfg)
	if err != nil {
		logg.Fatal(err)
	}
	a.run()
}
