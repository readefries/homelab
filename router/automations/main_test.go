package main

import (
	"encoding/json"
	"sync"
	"testing"
	"time"

	mqtt "github.com/eclipse/paho.mqtt.golang"
)

type fakeMessage struct {
	topic   string
	payload []byte
}

func (m fakeMessage) Duplicate() bool   { return false }
func (m fakeMessage) Qos() byte         { return 0 }
func (m fakeMessage) Retained() bool    { return false }
func (m fakeMessage) Topic() string     { return m.topic }
func (m fakeMessage) MessageID() uint16 { return 0 }
func (m fakeMessage) Payload() []byte   { return m.payload }
func (m fakeMessage) Ack()              {}

func fakeMsg(topic string, payload []byte) mqtt.Message { return fakeMessage{topic, payload} }

func testAutomations(t *testing.T) *automations {
	t.Helper()
	cfg := &config{
		MqttHost:             "127.0.0.1",
		BaseTopic:            "zigbee2mqtt",
		Timezone:             "Europe/Amsterdam",
		Latitude:             json.Number("52.13"),
		Longitude:            json.Number("5.29"),
		Sensor:               "hallway_sensor",
		Switch:               "hallway",
		InsideChannel:        "left",
		OutsideChannel:       "right",
		HallwayOnSeconds:     json.Number("0.2"),
		HallwayMaxOnSeconds:  json.Number("0.4"),
		Schedules:            []map[string]interface{}{},
		Scenes:               map[string]map[string]interface{}{},
	}
	a, err := newAutomations(cfg)
	if err != nil {
		t.Fatal(err)
	}
	return a
}

func occupancyMsg(v bool) []byte {
	b, _ := json.Marshal(map[string]interface{}{"occupancy": v})
	return b
}

// Motion turns the light on and the off-timer switches it off again.
func TestHallwayMotionCycle(t *testing.T) {
	a := testAutomations(t)
	a.onMessage(nil, fakeMsg(a.sensorTopic, occupancyMsg(true)))
	a.mu.Lock()
	if a.light != "" || a.offTimer == nil { // light unknown yet: no state report, but timer armed
		a.mu.Unlock()
		t.Fatalf("after motion: light=%q offTimer=%v", a.light, a.offTimer)
	}
	a.mu.Unlock()
	// The switch echoes our ON command; the echo must not be treated as manual.
	a.onMessage(nil, fakeMsg(a.switchTopic, []byte(`{"state_left":"ON"}`)))
	a.mu.Lock()
	manual, light := a.manual, a.light
	a.mu.Unlock()
	if manual || light != "ON" {
		t.Fatalf("echo treated as manual: manual=%v light=%q", manual, light)
	}
	time.Sleep(400 * time.Millisecond) // hallway_on_seconds=0.2, then OFF command + echo
	a.onMessage(nil, fakeMsg(a.switchTopic, []byte(`{"state_left":"OFF"}`)))
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.light != "OFF" || a.manual || a.offTimer != nil {
		t.Fatalf("after off timer: light=%q manual=%v offTimer=%v", a.light, a.manual, a.offTimer)
	}
}

// A manual ON is left alone by motion and switched off by the max-on timer.
func TestManualOnMaxOff(t *testing.T) {
	a := testAutomations(t)
	a.onMessage(nil, fakeMsg(a.switchTopic, []byte(`{"state_left":"ON"}`)))
	a.mu.Lock()
	if !a.manual || a.maxTimer == nil {
		a.mu.Unlock()
		t.Fatalf("manual ON not detected: manual=%v maxTimer=%v", a.manual, a.maxTimer)
	}
	a.mu.Unlock()
	// Motion while manually on: no new command, timers untouched.
	a.onMessage(nil, fakeMsg(a.sensorTopic, occupancyMsg(true)))
	a.mu.Lock()
	if a.offTimer != nil {
		a.mu.Unlock()
		t.Fatal("motion started an off timer on a manually-on light")
	}
	a.mu.Unlock()
	time.Sleep(600 * time.Millisecond) // max_on=0.4 -> max-off fires, commands OFF
	a.onMessage(nil, fakeMsg(a.switchTopic, []byte(`{"state_left":"OFF"}`)))
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.light != "OFF" || a.manual {
		t.Fatalf("after max-off: light=%q manual=%v", a.light, a.manual)
	}
}

// Occupancy republished without a change must not retrigger.
func TestOccupancyRisingEdgeOnly(t *testing.T) {
	a := testAutomations(t)
	a.onMessage(nil, fakeMsg(a.sensorTopic, occupancyMsg(true)))
	a.onMessage(nil, fakeMsg(a.sensorTopic, occupancyMsg(true)))
	a.mu.Lock()
	defer a.mu.Unlock()
	if a.offTimer == nil {
		t.Fatal("first rising edge did not arm the off timer")
	}
}

// Schedules hot-reload from the MQTT topic; invalid payloads are ignored.
func TestSchedulesReload(t *testing.T) {
	a := testAutomations(t)
	a.onMessage(nil, fakeMsg(a.schedulesTopic, []byte(`[{"name":"x","time":"06:45"}]`)))
	a.schedulesMu.Lock()
	n := len(a.schedules)
	fromMQ := a.schedulesFromMQ
	a.schedulesMu.Unlock()
	if n != 1 || !fromMQ {
		t.Fatalf("schedules not reloaded: n=%d fromMQ=%v", n, fromMQ)
	}
	a.onMessage(nil, fakeMsg(a.schedulesTopic, []byte(`{"not":"a list"}`)))
	a.schedulesMu.Lock()
	defer a.schedulesMu.Unlock()
	if len(a.schedules) != 1 {
		t.Fatal("invalid schedules payload replaced the list")
	}
}

// recordingClient records publishes; every other mqtt.Client method is unused here.
type recordingClient struct {
	mqtt.Client
	mu        sync.Mutex
	published map[string][]byte
}

func (c *recordingClient) Publish(topic string, qos byte, retained bool, payload interface{}) mqtt.Token {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.published == nil {
		c.published = map[string][]byte{}
	}
	c.published[topic] = payload.([]byte)
	return &mqtt.DummyToken{}
}

// NaN/Inf parse as floats but are not JSON numbers: num must reject them so the
// defaults apply instead of producing a payload json.Marshal refuses.
func TestNumRejectsNonFinite(t *testing.T) {
	for _, v := range []interface{}{"NaN", "Inf", "-Inf", json.Number("NaN"), json.Number("+Inf")} {
		if f, err := num(v); err == nil {
			t.Errorf("num(%#v) = %v, want an error", v, f)
		}
	}
	if f, err := num("2.5"); err != nil || f != 2.5 {
		t.Errorf("num(\"2.5\") = %v, %v", f, err)
	}
}

// A non-finite scene_transition_seconds used to become json.Number("NaN"), so the
// scene payload failed to marshal and the scene was silently never sent.
func TestScenePayloadNonFiniteTransition(t *testing.T) {
	a := testAutomations(t)
	rc := &recordingClient{}
	a.client = rc
	a.cfg.Scenes["relax"] = map[string]interface{}{"brightness": json.Number("120")}
	a.cfg.SceneTransitionSeconds = json.Number("NaN")
	a.runSchedule(map[string]interface{}{"kind": "scene", "scene": "relax", "targets": []interface{}{"Living_room"}})
	body := rc.published["zigbee2mqtt/Living_room/set"]
	var got map[string]interface{}
	if err := json.Unmarshal(body, &got); err != nil {
		t.Fatalf("scene not published as JSON: %q (%v)", body, err)
	}
	if got["state"] != "ON" || got["brightness"] != 120.0 || got["transition"] != 5.0 {
		t.Fatalf("scene payload = %v", got)
	}
}

// A payload that cannot be marshalled is logged and dropped, never published as an
// empty body (which, retained, would clear the topic).
func TestUnmarshallablePayloadNotPublished(t *testing.T) {
	a := testAutomations(t)
	rc := &recordingClient{}
	a.client = rc
	bad := map[string]interface{}{"state": "ON", "brightness": json.Number("0120")}
	a.setTargets([]interface{}{"Living_room"}, bad)
	publish(rc, "automations/schedules", bad, true)
	publishBody(rc, "automations/schedules", nil, true)
	if len(rc.published) != 0 {
		t.Fatalf("published %q", rc.published)
	}
}

// Only the scene button rotates the scenes. The dimmer also reports by itself (battery,
// firmware) without an action; those messages used to switch the lights to a scene, at
// night too.
func TestDimmerOnlySceneButtonChangesScene(t *testing.T) {
	const target = "zigbee2mqtt/Living_room/set"
	a := testAutomations(t)
	a.cfg.Dimmer = &dimmerConfig{Device: "dimmer", Group: "Living_room", SceneCycle: []string{"energise", "relax"}}
	a.cfg.Scenes["energise"] = map[string]interface{}{"brightness": json.Number("254")}
	a.cfg.Scenes["relax"] = map[string]interface{}{"brightness": json.Number("180")}
	a.dimmerTopic = "zigbee2mqtt/dimmer"

	for _, payload := range []string{
		`{"battery":100,"linkquality":255}`,
		`{"battery":100,"update":{"state":"idle"}}`,
		`{"action":null,"battery":100}`,
		`{"action":"","battery":100}`,
		`{"action":"on_press"}`,
		`{"action":"off_press_release"}`,
		`{"action":"up_hold"}`,
		`{"action":"down_hold_release"}`,
		`{"action":"something_new"}`,
	} {
		rc := &recordingClient{}
		a.client = rc
		a.onMessage(nil, fakeMsg(a.dimmerTopic, []byte(payload)))
		if len(rc.published) != 0 {
			t.Errorf("%s published %q", payload, rc.published)
		}
	}

	// The ignored messages did not advance the cycle either: it starts at the first scene.
	for _, step := range []struct {
		action     string
		brightness float64
	}{{"recall_0", 254}, {"recall_1", 180}, {"recall_0", 254}} {
		rc := &recordingClient{}
		a.client = rc
		a.onMessage(nil, fakeMsg(a.dimmerTopic, []byte(`{"action":"`+step.action+`","battery":100}`)))
		var got map[string]interface{}
		if err := json.Unmarshal(rc.published[target], &got); err != nil {
			t.Fatalf("%s: no scene published: %q (%v)", step.action, rc.published, err)
		}
		if got["state"] != "ON" || got["brightness"] != step.brightness {
			t.Errorf("%s: scene payload = %v, want brightness %v", step.action, got, step.brightness)
		}
	}
}
