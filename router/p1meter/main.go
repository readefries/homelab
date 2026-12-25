// Smart meter P1 port (DSMR 5) -> MQTT.
//
// Reads telegrams from the USB P1 cable, verifies each one's CRC16, and publishes the
// parsed values as one retained JSON object on <base_topic>/state, plus Home Assistant
// MQTT discovery configs so the sensors show up in anything discovery-aware.
//
// Publishing: the meter sends a telegram every second; the state is published every
// `live_interval` seconds, and immediately whenever the tariff changes or a new gas
// reading arrives (the gas meter reports every 5 minutes). Energy totals ride along on
// the regular cadence — at Wh resolution they change nearly every telegram anyway.
//
// Finding the port: the cable is located by its FTDI serial number — via `sysctl
// dev.uftdi` on FreeBSD, via /dev/serial/by-id on Linux — on every (re)open, never by a
// fixed device node. Unit numbers drift (the ConBee II next to it has moved
// cuaU0 -> U1 -> U2), and a hardcoded unit would eventually point at the Zigbee dongle
// instead.
//
// Alternatively, with `serial_url` set in the config (e.g. socket://172.16.3.254:7001,
// the RB5009's /port remote-access), the cable lives on another host and no local
// lookup is done.
//
// Config: $P1METER_CONFIG, default /usr/local/etc/p1meter.json.
//
// Go port of the former freebsd-final:jails/p1meter/files/p1meter.py.
package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"

	mqtt "github.com/eclipse/paho.mqtt.golang"
	"go.bug.st/serial"
)

const configPath = "/usr/local/etc/p1meter.json"

var logg = log.New(os.Stdout, "INFO ", 0)

// OBIS code -> (json key, unit, HA device_class, HA state_class). Empty unit = not
// numeric/not a sensor value (handled specially or published as-is).
type obisInfo struct {
	key         string
	unit        string
	deviceClass string
	stateClass  string
}

var obisTable = []struct {
	code string
	info obisInfo
}{
	{"1-0:1.8.1", obisInfo{"energy_delivered_tariff1", "kWh", "energy", "total_increasing"}},
	{"1-0:1.8.2", obisInfo{"energy_delivered_tariff2", "kWh", "energy", "total_increasing"}},
	{"1-0:2.8.1", obisInfo{"energy_returned_tariff1", "kWh", "energy", "total_increasing"}},
	{"1-0:2.8.2", obisInfo{"energy_returned_tariff2", "kWh", "energy", "total_increasing"}},
	{"1-0:1.7.0", obisInfo{"power_delivered", "kW", "power", "measurement"}},
	{"1-0:2.7.0", obisInfo{"power_returned", "kW", "power", "measurement"}},
	{"1-0:21.7.0", obisInfo{"power_delivered_l1", "kW", "power", "measurement"}},
	{"1-0:41.7.0", obisInfo{"power_delivered_l2", "kW", "power", "measurement"}},
	{"1-0:61.7.0", obisInfo{"power_delivered_l3", "kW", "power", "measurement"}},
	{"1-0:22.7.0", obisInfo{"power_returned_l1", "kW", "power", "measurement"}},
	{"1-0:42.7.0", obisInfo{"power_returned_l2", "kW", "power", "measurement"}},
	{"1-0:62.7.0", obisInfo{"power_returned_l3", "kW", "power", "measurement"}},
	{"1-0:32.7.0", obisInfo{"voltage_l1", "V", "voltage", "measurement"}},
	{"1-0:52.7.0", obisInfo{"voltage_l2", "V", "voltage", "measurement"}},
	{"1-0:72.7.0", obisInfo{"voltage_l3", "V", "voltage", "measurement"}},
	{"1-0:31.7.0", obisInfo{"current_l1", "A", "current", "measurement"}},
	{"1-0:51.7.0", obisInfo{"current_l2", "A", "current", "measurement"}},
	{"1-0:71.7.0", obisInfo{"current_l3", "A", "current", "measurement"}},
	{"0-0:96.7.21", obisInfo{"power_failures", "", "", "total_increasing"}},
	{"0-0:96.7.9", obisInfo{"long_power_failures", "", "", "total_increasing"}},
	{"0-0:96.14.0", obisInfo{"tariff", "", "", ""}},
}

var obis = func() map[string]obisInfo {
	m := make(map[string]obisInfo, len(obisTable))
	for _, e := range obisTable {
		m[e.code] = e.info
	}
	return m
}()

// Gas is on an M-Bus channel (0-1 here, but the channel number isn't fixed).
var gasRE = regexp.MustCompile(`^0-\d:24\.2\.1$`)
var lineRE = regexp.MustCompile(`^(\d+-\d+:\d+\.\d+\.\d+)((?:\([^)]*\))+)$`)
var groupRE = regexp.MustCompile(`\(([^)]*)\)`)

// crc16 is CRC16/ARC (poly 0xA001 reflected, init 0), as DSMR 5 specifies.
func crc16(data []byte) uint16 {
	var crc uint16
	for _, b := range data {
		crc ^= uint16(b)
		for i := 0; i < 8; i++ {
			if crc&1 != 0 {
				crc = (crc >> 1) ^ 0xA001
			} else {
				crc >>= 1
			}
		}
	}
	return crc
}

// dsmrTime converts "261105081843W" to ISO 8601. W = winter time (+01:00),
// S = summer (+02:00).
func dsmrTime(value string) (string, error) {
	if len(value) != 13 || (value[12] != 'W' && value[12] != 'S') {
		return "", fmt.Errorf("bad DSMR timestamp %q", value)
	}
	hours := 1
	if value[12] == 'S' {
		hours = 2
	}
	t, err := time.ParseInLocation("060102150405", value[:12], time.FixedZone("", hours*3600))
	if err != nil {
		return "", err
	}
	return t.Format("2006-01-02T15:04:05-07:00"), nil
}

// number turns a DSMR value into a JSON number: "006033.755*kWh" -> 6033.755,
// "00021" -> 21. The meter zero-pads every value, and a zero-padded literal is not
// valid JSON: json.Marshal rejects a json.Number like "006033.755", so the digits must
// be re-formatted, not passed through.
func number(value string) (json.Number, error) {
	raw := strings.SplitN(value, "*", 2)[0]
	if !strings.Contains(raw, ".") {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil {
			return "", err
		}
		return json.Number(strconv.FormatInt(n, 10)), nil
	}
	f, err := strconv.ParseFloat(raw, 64)
	if err != nil {
		return "", err
	}
	if math.IsNaN(f) || math.IsInf(f, 0) {
		return "", fmt.Errorf("not a finite number: %q", raw)
	}
	return json.Number(strconv.FormatFloat(f, 'f', -1, 64)), nil
}

func parse(telegram string) map[string]interface{} {
	state := map[string]interface{}{}
	for _, line := range strings.Split(telegram, "\n") {
		m := lineRE.FindStringSubmatch(strings.TrimRight(line, "\r"))
		if m == nil {
			continue
		}
		code := m[1]
		groups := groupRE.FindAllStringSubmatch(m[2], -1)
		vals := make([]string, len(groups))
		for i, g := range groups {
			vals[i] = g[1]
		}
		func() {
			defer func() {
				if r := recover(); r != nil {
					logg.Printf("unparseable line: %s", line)
				}
			}()
			switch {
			case code == "0-0:1.0.0" && len(vals) >= 1:
				if ts, err := dsmrTime(vals[0]); err == nil {
					state["timestamp"] = ts
				}
			case gasRE.MatchString(code) && len(vals) == 2:
				if ts, err := dsmrTime(vals[0]); err == nil {
					state["gas_timestamp"] = ts
				}
				if n, err := number(vals[1]); err == nil {
					state["gas_delivered"] = n
				}
			default:
				if info, ok := obis[code]; ok && len(vals) >= 1 {
					if n, err := number(vals[0]); err == nil {
						state[info.key] = n
					}
				}
			}
		}()
	}
	return state
}

// findPort resolves the P1 cable's current device node from its FTDI serial number.
func findPort(cableSerial string) string {
	// FreeBSD: sysctl dev.uftdi
	if out, err := exec.Command("/sbin/sysctl", "dev.uftdi").Output(); err == nil {
		ttyRE := regexp.MustCompile(`ttyname=(\w+)`)
		for _, line := range strings.Split(string(out), "\n") {
			if strings.Contains(line, "%pnpinfo") && strings.Contains(line, `sernum="`+cableSerial+`"`) {
				if m := ttyRE.FindStringSubmatch(line); m != nil {
					return "/dev/cua" + m[1]
				}
			}
		}
		return ""
	}
	// Linux: /dev/serial/by-id symlinks embed the serial number
	matches, _ := filepath.Glob("/dev/serial/by-id/*" + cableSerial + "*")
	for _, m := range matches {
		if target, err := filepath.EvalSymlinks(m); err == nil {
			return target
		}
	}
	return ""
}

type config struct {
	MqttHost        string      `json:"mqtt_host"`
	MqttUsername    string      `json:"mqtt_username"`
	MqttPassword    string      `json:"mqtt_password"`
	BaseTopic       string      `json:"base_topic"`
	DiscoveryPrefix string      `json:"discovery_prefix"`
	SerialURL       string      `json:"serial_url"`
	CableSerial     string      `json:"cable_serial"`
	LiveInterval    json.Number `json:"live_interval"`
}

type meter struct {
	cfg          *config
	base         string
	liveInterval time.Duration
	client       mqtt.Client
	lastPublish  time.Time
	last         map[string]interface{}
	stop         chan struct{}
	stopped      bool
}

func newMeter(cfg *config) *meter {
	m := &meter{cfg: cfg, base: cfg.BaseTopic, stop: make(chan struct{})}
	interval, err := cfg.LiveInterval.Float64()
	if err != nil || interval <= 0 {
		interval = 10
	}
	m.liveInterval = time.Duration(interval * float64(time.Second))

	opts := mqtt.NewClientOptions().
		AddBroker("tcp://"+cfg.MqttHost+":1883").
		SetClientID("p1meter").
		SetAutoReconnect(true).
		SetConnectRetry(true).
		SetConnectRetryInterval(5*time.Second).
		SetWill(cfg.BaseTopic+"/availability", "offline", 0, true).
		SetOnConnectHandler(m.onConnect)
	if cfg.MqttUsername != "" {
		opts.SetUsername(cfg.MqttUsername).SetPassword(cfg.MqttPassword)
	}
	m.client = mqtt.NewClient(opts)
	return m
}

func (m *meter) onConnect(c mqtt.Client) {
	logg.Printf("connected to MQTT %s", m.cfg.MqttHost)
	c.Publish(m.base+"/availability", 0, true, "online")
	m.publishDiscovery()
}

func (m *meter) publishDiscovery() {
	device := map[string]interface{}{
		"identifiers": []string{"p1meter"},
		"name":        "Smart meter",
		"model":       "DSMR 5 P1",
	}
	sensors := make([]obisInfo, len(obisTable))
	for i, e := range obisTable {
		sensors[i] = e.info
	}
	sensors = append(sensors, obisInfo{"gas_delivered", "m³", "gas", "total_increasing"})
	for _, s := range sensors {
		payload := map[string]interface{}{
			"name":               strings.ReplaceAll(s.key, "_", " "),
			"unique_id":          "p1meter_" + s.key,
			"object_id":          "p1meter_" + s.key,
			"state_topic":        m.base + "/state",
			"value_template":     "{{ value_json." + s.key + " }}",
			"availability_topic": m.base + "/availability",
			"device":             device,
		}
		if s.unit != "" {
			payload["unit_of_measurement"] = s.unit
		}
		if s.deviceClass != "" {
			payload["device_class"] = s.deviceClass
		}
		if s.stateClass != "" {
			payload["state_class"] = s.stateClass
		}
		topic := m.cfg.DiscoveryPrefix + "/sensor/p1meter/" + s.key + "/config"
		body, err := json.Marshal(payload)
		if err != nil {
			// As with the state: an empty retained message would delete the sensor.
			logg.Printf("discovery for %s not published: %v", s.key, err)
			continue
		}
		logPublishError(topic, m.client.Publish(topic, 0, true, body))
	}
}

// logPublishError logs a publish that fails (e.g. dropped while reconnecting) instead
// of discarding the token's error.
func logPublishError(topic string, tok mqtt.Token) {
	go func() {
		if tok.WaitTimeout(10*time.Second) && tok.Error() != nil {
			logg.Printf("publish to %s failed: %v", topic, tok.Error())
		}
	}()
}

func (m *meter) handle(state map[string]interface{}) {
	now := time.Now()
	changed := state["tariff"] != m.last["tariff"] || state["gas_timestamp"] != m.last["gas_timestamp"]
	if changed || now.Sub(m.lastPublish) >= m.liveInterval {
		body, err := json.Marshal(state)
		if err != nil {
			// Never publish the nil body: an empty retained message deletes the
			// retained state instead of updating it.
			logg.Printf("state not published: %v", err)
			return
		}
		logPublishError(m.base+"/state", m.client.Publish(m.base+"/state", 0, true, body))
		m.lastPublish = now
		m.last = state
	}
}

var errTimeout = errors.New("read timeout")

// serialReader adapts a serial.Port to io.Reader, turning the driver's zero-byte
// read timeout into errTimeout.
type serialReader struct {
	port serial.Port
}

func (s *serialReader) Read(p []byte) (int, error) {
	n, err := s.port.Read(p)
	if n == 0 && err == nil {
		return 0, errTimeout
	}
	return n, err
}

// connReader is the socket:// counterpart: a net.Conn has no read timeout of its own,
// so without a deadline a stream that goes quiet would block forever (and a stop
// signal would never be seen). Each read gets 5 s, like the serial port.
type connReader struct {
	conn net.Conn
}

func (c *connReader) Read(p []byte) (int, error) {
	c.conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	n, err := c.conn.Read(p)
	var ne net.Error
	if errors.As(err, &ne) && ne.Timeout() {
		return n, errTimeout
	}
	return n, err
}

// readTelegrams reads CRC-verified telegrams until the port errors or goes quiet.
func (m *meter) readTelegrams(port string) error {
	var reader *bufio.Reader
	var closer io.Closer
	if strings.HasPrefix(port, "socket://") {
		// Remote serial port; the other end owns the line settings.
		addr := strings.TrimPrefix(port, "socket://")
		conn, err := net.DialTimeout("tcp", addr, 5*time.Second)
		if err != nil {
			return err
		}
		reader = bufio.NewReader(&connReader{conn: conn})
		closer = conn
	} else {
		p, err := serial.Open(port, &serial.Mode{
			BaudRate: 115200,
			DataBits: 8,
			Parity:   serial.NoParity,
			StopBits: serial.OneStopBit,
		})
		if err != nil {
			return err
		}
		p.SetReadTimeout(5 * time.Second)
		reader = bufio.NewReader(&serialReader{port: p})
		closer = p
	}
	defer closer.Close()
	logg.Printf("reading %s", port)

	var buf, partial []byte
	quietSince := time.Now()
	for !m.isStopped() {
		line, err := reader.ReadBytes('\n')
		if err != nil {
			if errors.Is(err, errTimeout) {
				// bufio hands back what it read before the timeout; keep it for the
				// next read instead of losing half a line.
				partial = append(partial, line...)
				if time.Since(quietSince) > 30*time.Second {
					logg.Printf("no data from %s for 30s, reopening", port)
					return nil
				}
				continue
			}
			if errors.Is(err, io.EOF) {
				// The far end closed the stream; reopen after the usual back-off
				// rather than spinning on EOF.
				return fmt.Errorf("%s closed the connection", port)
			}
			return err
		}
		if len(partial) > 0 {
			line = append(partial, line...)
			partial = nil
		}
		quietSince = time.Now()
		switch {
		case strings.HasPrefix(string(line), "/"):
			buf = append([]byte(nil), line...)
		case buf == nil:
			continue // mid-telegram at startup; wait for the next header
		case strings.HasPrefix(string(line), "!"):
			buf = append(buf, '!')
			expected := strings.TrimSpace(string(line[1:min(5, len(line))]))
			if fmt.Sprintf("%04X", crc16(buf)) == strings.ToUpper(expected) {
				m.handle(parse(string(buf)))
			} else {
				logg.Printf("CRC mismatch (got %s), telegram dropped", expected)
			}
			buf = nil
		default:
			buf = append(buf, line...)
		}
	}
	return nil
}

func (m *meter) run() {
	token := m.client.Connect()
	token.Wait()
	if err := token.Error(); err != nil {
		logg.Printf("MQTT connect failed: %v", err)
	}
	for !m.isStopped() {
		port := m.cfg.SerialURL
		if port == "" {
			port = findPort(m.cfg.CableSerial)
		}
		if port == "" {
			logg.Printf("P1 cable (FTDI sernum %s) not found", m.cfg.CableSerial)
			if !m.sleep(10 * time.Second) {
				break
			}
			continue
		}
		if err := m.readTelegrams(port); err != nil {
			logg.Printf("serial error on %s: %v", port, err)
			if !m.sleep(5 * time.Second) {
				break
			}
		}
	}
	tok := m.client.Publish(m.base+"/availability", 0, true, "offline")
	tok.Wait()
	m.client.Disconnect(250)
}

func (m *meter) isStopped() bool {
	select {
	case <-m.stop:
		return true
	default:
		return m.stopped
	}
}

// sleep waits for d or until a stop signal; returns false when stopped.
func (m *meter) sleep(d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-m.stop:
		return false
	case <-t.C:
		return true
	}
}

func main() {
	path := os.Getenv("P1METER_CONFIG")
	if path == "" {
		path = configPath
	}
	f, err := os.Open(path)
	if err != nil {
		logg.Fatalf("open %s: %v", path, err)
	}
	defer f.Close()
	dec := json.NewDecoder(f)
	dec.UseNumber()
	var cfg config
	if err := dec.Decode(&cfg); err != nil {
		logg.Fatalf("parse %s: %v", path, err)
	}
	m := newMeter(&cfg)
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	go func() {
		<-sig
		m.stopped = true
		close(m.stop)
	}()
	m.run()
}
