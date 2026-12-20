package main

import (
	"encoding/json"
	"fmt"
	"net"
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
	if state["energy_delivered_tariff1"] != json.Number("006033.755") {
		t.Errorf("tariff1 = %v", state["energy_delivered_tariff1"])
	}
	if state["power_delivered"] != json.Number("00.421") {
		t.Errorf("power = %v", state["power_delivered"])
	}
	if state["tariff"] != json.Number("0002") {
		t.Errorf("tariff = %v", state["tariff"])
	}
	if state["gas_timestamp"] != "2026-11-05T08:00:00+01:00" {
		t.Errorf("gas_timestamp = %v", state["gas_timestamp"])
	}
	if state["gas_delivered"] != json.Number("00123.456") {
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
		if m.last["energy_delivered_tariff1"] == json.Number("006033.755") {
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
