package main

import (
	"encoding/json"
	"fmt"
	"net"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestCRC16Arc(t *testing.T) {
	// CRC16/ARC check value.
	if got := crc16([]byte("123456789")); got != 0xBB3D {
		t.Fatalf("crc16 = %04X, want BB3D", got)
	}
}

func TestParseTelegram(t *testing.T) {
	telegram := "/ISk5\\2MT382-1000\r\n" +
		"0-0:1.0.0(261105081843W)\r\n" +
		"1-0:1.8.1(006033.755*kWh)\r\n" +
		"1-0:1.7.0(00.421*kW)\r\n" +
		"0-0:96.14.0(0002)\r\n" +
		"0-1:24.2.1(261105080000W)(00123.456*m3)\r\n" +
		"!"
	state := parse(telegram)
	if state["timestamp"] != "2026-11-05T08:18:43+01:00" {
		t.Errorf("timestamp = %v", state["timestamp"])
	}
	if state["energy_delivered_tariff1"] != json.Number("6033.755") {
		t.Errorf("tariff1 = %v", state["energy_delivered_tariff1"])
	}
	if state["power_delivered"] != json.Number("0.421") {
		t.Errorf("power = %v", state["power_delivered"])
	}
	if state["tariff"] != json.Number("2") {
		t.Errorf("tariff = %v", state["tariff"])
	}
	if state["gas_timestamp"] != "2026-11-05T08:00:00+01:00" {
		t.Errorf("gas_timestamp = %v", state["gas_timestamp"])
	}
	if state["gas_delivered"] != json.Number("123.456") {
		t.Errorf("gas = %v", state["gas_delivered"])
	}
}

func TestDsmrTimeSummer(t *testing.T) {
	got, err := dsmrTime("260701101500S")
	if err != nil || got != "2026-07-01T10:15:00+02:00" {
		t.Errorf("dsmrTime = %q, %v", got, err)
	}
}

// Feed a CRC-valid telegram over socket:// and check it lands in the state.
func TestReadTelegramsOverSocket(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	telegram := "/ISk5\\2MT382-1000\r\n" +
		"0-0:1.0.0(261105081843W)\r\n" +
		"1-0:1.8.1(006033.755*kWh)\r\n" +
		"!"
	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		body := telegram[:len(telegram)-1]
		fmt.Fprintf(conn, "%s!%04X\r\n", body, crc16([]byte(body+"!")))
		time.Sleep(2 * time.Second) // keep the connection open a while
	}()

	cfg := &config{BaseTopic: "p1meter", LiveInterval: json.Number("10")}
	m := newMeter(cfg)
	done := make(chan error, 1)
	go func() { done <- m.readTelegrams("socket://" + ln.Addr().String()) }()
	deadline := time.After(5 * time.Second)
	for {
		if m.last["energy_delivered_tariff1"] == json.Number("6033.755") {
			break
		}
		select {
		case <-deadline:
			t.Fatalf("telegram never handled; last=%v", m.last)
		case <-time.After(50 * time.Millisecond):
		}
	}
	close(m.stop)
	select {
	case <-done:
	case <-time.After(8 * time.Second):
		t.Fatal("readTelegrams did not return after stop")
	}
}

// A real-world shaped DSMR 5.0.2 telegram (Landis+Gyr E350 / Sagemcom T210-D style).
// Every value on the wire is zero-padded.
const realTelegram = "/Ene5\\T210-D ESMR5.0\r\n" +
	"\r\n" +
	"1-3:0.2.8(50)\r\n" +
	"0-0:1.0.0(261219215751W)\r\n" +
	"0-0:96.1.1(4530303437303030303037363330383139)\r\n" +
	"1-0:1.8.1(006033.755*kWh)\r\n" +
	"1-0:1.8.2(005712.106*kWh)\r\n" +
	"1-0:2.8.1(000817.210*kWh)\r\n" +
	"1-0:2.8.2(001954.033*kWh)\r\n" +
	"0-0:96.14.0(0002)\r\n" +
	"1-0:1.7.0(00.279*kW)\r\n" +
	"1-0:2.7.0(00.000*kW)\r\n" +
	"0-0:96.7.21(00011)\r\n" +
	"0-0:96.7.9(00004)\r\n" +
	"1-0:99.97.0(2)(0-0:96.7.19)(230602114512S)(0000000303*s)(241104093017W)(0000004566*s)\r\n" +
	"1-0:32.32.0(00005)\r\n" +
	"1-0:32.36.0(00001)\r\n" +
	"0-0:96.13.0()\r\n" +
	"1-0:32.7.0(229.4*V)\r\n" +
	"1-0:52.7.0(231.0*V)\r\n" +
	"1-0:72.7.0(230.2*V)\r\n" +
	"1-0:31.7.0(001*A)\r\n" +
	"1-0:51.7.0(000*A)\r\n" +
	"1-0:71.7.0(000*A)\r\n" +
	"1-0:21.7.0(00.204*kW)\r\n" +
	"1-0:41.7.0(00.031*kW)\r\n" +
	"1-0:61.7.0(00.044*kW)\r\n" +
	"1-0:22.7.0(00.000*kW)\r\n" +
	"1-0:42.7.0(00.000*kW)\r\n" +
	"1-0:62.7.0(00.000*kW)\r\n" +
	"0-1:24.1.0(003)\r\n" +
	"0-1:96.1.0(4730303339303031373030363638353137)\r\n" +
	"0-1:24.2.1(261219215500W)(04312.087*m3)\r\n" +
	"!"

// The Go port published an empty p1meter/state: the meter zero-pads its values,
// json.Number("006033.755") is not valid JSON, and the json.Marshal error was
// discarded, so every publish carried a nil body. The state must marshal to the same
// numbers p1meter.py published.
func TestStateMarshalsRealTelegram(t *testing.T) {
	body, err := json.Marshal(parse(realTelegram))
	if err != nil {
		t.Fatalf("json.Marshal(state): %v", err)
	}
	var got map[string]interface{}
	if err := json.Unmarshal(body, &got); err != nil {
		t.Fatalf("published body is not JSON: %v\n%s", err, body)
	}
	want := map[string]interface{}{
		"timestamp":                "2026-12-19T21:57:51+01:00",
		"energy_delivered_tariff1": 6033.755,
		"energy_delivered_tariff2": 5712.106,
		"energy_returned_tariff1":  817.21,
		"energy_returned_tariff2":  1954.033,
		"tariff":                   2.0,
		"power_delivered":          0.279,
		"power_returned":           0.0,
		"power_failures":           11.0,
		"long_power_failures":      4.0,
		"voltage_l1":               229.4,
		"voltage_l2":               231.0,
		"voltage_l3":               230.2,
		"current_l1":               1.0,
		"current_l2":               0.0,
		"current_l3":               0.0,
		"power_delivered_l1":       0.204,
		"power_delivered_l2":       0.031,
		"power_delivered_l3":       0.044,
		"power_returned_l1":        0.0,
		"power_returned_l2":        0.0,
		"power_returned_l3":        0.0,
		"gas_timestamp":            "2026-12-19T21:55:00+01:00",
		"gas_delivered":            4312.087,
	}
	if !reflect.DeepEqual(got, want) {
		t.Errorf("state = %s", body)
	}
	if !strings.Contains(string(body), `"tariff":2`) {
		t.Errorf("tariff should be the integer 2 like p1meter.py sent: %s", body)
	}
}

func TestNumberRejectsNonFinite(t *testing.T) {
	for _, v := range []string{"NaN", "Inf*kW", "abc", ""} {
		if n, err := number(v); err == nil {
			t.Errorf("number(%q) = %v, want error", v, n)
		}
	}
}

// A socket that stays open but sends nothing must not block forever: the read
// deadline lets readTelegrams see the stop signal.
func TestReadTelegramsQuietSocketStops(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		time.Sleep(10 * time.Second)
	}()
	m := newMeter(&config{BaseTopic: "p1meter"})
	done := make(chan error, 1)
	go func() { done <- m.readTelegrams("socket://" + ln.Addr().String()) }()
	time.Sleep(200 * time.Millisecond)
	close(m.stop)
	select {
	case <-done:
	case <-time.After(7 * time.Second):
		t.Fatal("readTelegrams blocked on a quiet socket")
	}
}

// Feed the real telegram, split mid-line across a pause, over socket:// and check the
// state that would be published.
func TestReadRealTelegramOverSocket(t *testing.T) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()
	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		defer conn.Close()
		body := realTelegram[:len(realTelegram)-1]
		wire := fmt.Sprintf("%s!%04X\r\n", body, crc16([]byte(body+"!")))
		cut := strings.Index(wire, "1-0:32.7.0(") + 5
		conn.Write([]byte("1-0:1.7.0(00.3\r\n!1A2B\r\n")) // tail of a telegram from before we joined
		conn.Write([]byte(wire[:cut]))
		time.Sleep(5500 * time.Millisecond) // past one read deadline, mid-line
		conn.Write([]byte(wire[cut:]))
		time.Sleep(2 * time.Second)
	}()
	m := newMeter(&config{BaseTopic: "p1meter", LiveInterval: json.Number("10")})
	done := make(chan error, 1)
	go func() { done <- m.readTelegrams("socket://" + ln.Addr().String()) }()
	deadline := time.After(10 * time.Second)
	for m.last["voltage_l1"] != json.Number("229.4") {
		select {
		case <-deadline:
			t.Fatalf("telegram never handled; last=%v", m.last)
		case <-time.After(50 * time.Millisecond):
		}
	}
	close(m.stop)
	<-done
}
