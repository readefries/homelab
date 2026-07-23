// authdns-zone-tool does the fiddly text surgery needed to onboard or edit an
// authdns zone: vars.yaml / vault.yaml / Bastillefile are hand-formatted files
// with comments (and vault.yaml has custom !vault scalars a YAML library can't
// round-trip without losing formatting), so every mutation here is a targeted
// text insertion instead of a full YAML load/dump — matching the exact style
// already used for every zone added by hand in this repo.
//
// Only vars.yaml is safe to *read* with a real YAML parser (no !vault tags in
// it) — used by get-zone/get-primary-host to look up an existing zone's
// DNSSEC basenames.
//
// This binary is called by add-zone.sh / update-zone.sh; it never touches the
// network, SSH, or Ansible itself — that orchestration stays in bash where
// it's most readable.
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"regexp"
	"strconv"
	"strings"
	"time"

	"gopkg.in/yaml.v3"
)

// --- vars.yaml data shape (read-only, plain YAML, safe to unmarshal) ---

type authdnsZone struct {
	Name          string   `yaml:"name" json:"name"`
	DNSSEC        bool     `yaml:"dnssec" json:"dnssec"`
	KSKBasename   string   `yaml:"ksk_basename" json:"ksk_basename"`
	KSKKey        string   `yaml:"ksk_key" json:"ksk_key"`
	ZSKBasename   string   `yaml:"zsk_basename" json:"zsk_basename"`
	ZSKKey        string   `yaml:"zsk_key" json:"zsk_key"`
	SecondaryIPs  []string `yaml:"secondary_ips" json:"secondary_ips"`
	SecondaryIPs6 []string `yaml:"secondary_ips6" json:"secondary_ips6"`
}

type varsFile struct {
	AuthdnsZones       []authdnsZone `yaml:"authdns_zones"`
	AuthdnsPrimaryHost string        `yaml:"authdns_primary_host"`
}

func loadVars(path string) (*varsFile, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var v varsFile
	if err := yaml.Unmarshal(b, &v); err != nil {
		return nil, fmt.Errorf("parsing %s: %w", path, err)
	}
	return &v, nil
}

func findZone(v *varsFile, zone string) *authdnsZone {
	for i := range v.AuthdnsZones {
		if v.AuthdnsZones[i].Name == zone {
			return &v.AuthdnsZones[i]
		}
	}
	return nil
}

// getVar reads a single arbitrary top-level scalar (e.g. authdns_jail_ip),
// without requiring it to be modeled in the varsFile struct above.
func getVar(path, key string) (string, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	var raw map[string]interface{}
	if err := yaml.Unmarshal(b, &raw); err != nil {
		return "", fmt.Errorf("parsing %s: %w", path, err)
	}
	v, ok := raw[key]
	if !ok {
		return "", fmt.Errorf("key %q not found in %s", key, path)
	}
	return fmt.Sprintf("%v", v), nil
}

// --- generic "insert before the next top-level key" text splice ---
//
// Every group_vars file here is a series of top-level `key:` blocks. To add a
// new entry at the end of a given top-level block (`anchorKey`'s own block —
// e.g. "authdns_zones" in vars.yaml, "authdns_dnssec_private_keys" in
// vault.yaml) we find where `anchorKey`'s own line starts, then find the next
// top-level key that appears after it, and insert right before that -
// preserving any existing blank-line separator already there.

var topLevelKeyRE = regexp.MustCompile(`(?m)^([A-Za-z0-9_]+):`)

func insertAfterBlockOf(text, anchorKey, block string) (string, error) {
	locs := topLevelKeyRE.FindAllStringSubmatchIndex(text, -1)
	anchorIdx := -1
	for i, loc := range locs {
		if text[loc[2]:loc[3]] == anchorKey {
			anchorIdx = i
			break
		}
	}
	if anchorIdx == -1 {
		return "", fmt.Errorf("top-level key %q not found", anchorKey)
	}

	insertAt := len(text)
	if anchorIdx+1 < len(locs) {
		insertAt = locs[anchorIdx+1][0]
		// Walk back over blank lines so existing spacing is preserved.
		for insertAt > 0 {
			lineStart := strings.LastIndex(text[:insertAt-1], "\n") + 1
			if strings.TrimSpace(text[lineStart:insertAt]) != "" {
				break
			}
			insertAt = lineStart
		}
	}
	return text[:insertAt] + block + text[insertAt:], nil
}

// --- add-zone-vars ---

type addZoneVarsOpts struct {
	varsYAML        string
	zone            string
	dnssec          bool
	kskBasename     string
	kskKey          string
	zskBasename     string
	zskKey          string
	secondaryIPs    []string
	secondaryIPs6   []string
	providerComment string
}

func addZoneVars(o addZoneVarsOpts) error {
	v, err := loadVars(o.varsYAML)
	if err != nil {
		return err
	}
	if findZone(v, o.zone) != nil {
		return fmt.Errorf("zone %q already exists in %s — use update-zone.sh instead", o.zone, o.varsYAML)
	}

	var b strings.Builder
	fmt.Fprintf(&b, "  - name: %s\n", o.zone)
	fmt.Fprintf(&b, "    dnssec: %t\n", o.dnssec)
	if o.dnssec {
		fmt.Fprintf(&b, "    ksk_basename: %q\n", o.kskBasename)
		fmt.Fprintf(&b, "    ksk_key: %q\n", o.kskKey)
		fmt.Fprintf(&b, "    zsk_basename: %q\n", o.zskBasename)
		fmt.Fprintf(&b, "    zsk_key: %q\n", o.zskKey)
	}
	if o.providerComment != "" {
		fmt.Fprintf(&b, "    # %s\n", o.providerComment)
	}
	if len(o.secondaryIPs) == 0 {
		b.WriteString("    secondary_ips: []\n")
	} else {
		b.WriteString("    secondary_ips:\n")
		for _, ip := range o.secondaryIPs {
			fmt.Fprintf(&b, "      - %q\n", ip)
		}
	}
	if len(o.secondaryIPs6) == 0 {
		b.WriteString("    secondary_ips6: []\n")
	} else {
		b.WriteString("    secondary_ips6:\n")
		for _, ip := range o.secondaryIPs6 {
			fmt.Fprintf(&b, "      - %q\n", ip)
		}
	}

	raw, err := os.ReadFile(o.varsYAML)
	if err != nil {
		return err
	}
	newText, err := insertAfterBlockOf(string(raw), "authdns_zones", b.String())
	if err != nil {
		return err
	}
	return os.WriteFile(o.varsYAML, []byte(newText), 0644)
}

// --- add-zone-vault ---
//
// `ansible-vault encrypt_string --stdin-name X` prints `X: !vault |` then
// indented body lines with whatever indent ansible chose. We strip that and
// reindent to match this repo's existing vault.yaml style exactly (4-space
// key, 8-space body — see any existing zone entry).

func reindentVaultBlock(raw, keyIndent, bodyIndent string) ([]string, error) {
	var lines []string
	for _, l := range strings.Split(raw, "\n") {
		if strings.TrimSpace(l) != "" {
			lines = append(lines, l)
		}
	}
	if len(lines) == 0 {
		return nil, fmt.Errorf("empty ansible-vault encrypt_string output")
	}
	parts := strings.SplitN(lines[0], ":", 2)
	if len(parts) != 2 {
		return nil, fmt.Errorf("unexpected ansible-vault encrypt_string output: %q", lines[0])
	}
	keyName := strings.TrimSpace(parts[0])
	header := strings.TrimSpace(parts[1]) // "!vault |"

	out := []string{fmt.Sprintf("%s%s: %s", keyIndent, keyName, header)}
	for _, l := range lines[1:] {
		out = append(out, bodyIndent+strings.TrimSpace(l))
	}
	return out, nil
}

func addZoneVault(vaultYAML, zone, kskRaw, zskRaw string) error {
	var b strings.Builder
	fmt.Fprintf(&b, "  %s:\n", zone)
	for _, raw := range []string{kskRaw, zskRaw} {
		lines, err := reindentVaultBlock(raw, "    ", "        ")
		if err != nil {
			return err
		}
		for _, l := range lines {
			b.WriteString(l)
			b.WriteString("\n")
		}
	}

	text, err := os.ReadFile(vaultYAML)
	if err != nil {
		return err
	}
	newText, err := insertAfterBlockOf(string(text), "authdns_dnssec_private_keys", b.String())
	if err != nil {
		return err
	}
	return os.WriteFile(vaultYAML, []byte(newText), 0644)
}

// --- add-bastille-cp ---

var cpLineRE = regexp.MustCompile(`(?m)^CP files/zones/.*\.zone .*$`)

func addBastilleCP(bastillefile, zone string) error {
	text, err := os.ReadFile(bastillefile)
	if err != nil {
		return err
	}
	cpLine := fmt.Sprintf("CP files/zones/%s.zone /usr/local/etc/nsd/zones/%s.zone", zone, zone)
	if strings.Contains(string(text), cpLine) {
		return nil // idempotent
	}
	locs := cpLineRE.FindAllStringIndex(string(text), -1)
	if len(locs) == 0 {
		return fmt.Errorf("no existing 'CP files/zones/...' line found in %s to anchor on", bastillefile)
	}
	insertAt := locs[len(locs)-1][1]
	newText := string(text[:insertAt]) + "\n" + cpLine + string(text[insertAt:])
	return os.WriteFile(bastillefile, []byte(newText), 0644)
}

// --- SOA serial bump / read ---

var soaSerialRE = regexp.MustCompile(`(?m)^(\S*\s+\d*\s*IN\s+SOA\s+\S+\s+\S+\s+)(\d{10})(\s+.*)$`)

func getSerial(zoneFile string) (string, error) {
	text, err := os.ReadFile(zoneFile)
	if err != nil {
		return "", err
	}
	m := soaSerialRE.FindStringSubmatch(string(text))
	if m == nil {
		return "", fmt.Errorf("no SOA record found in %s", zoneFile)
	}
	return m[2], nil
}

func bumpSerial(zoneFile, explicit string) (string, error) {
	text, err := os.ReadFile(zoneFile)
	if err != nil {
		return "", err
	}
	loc := soaSerialRE.FindStringSubmatchIndex(string(text))
	if loc == nil {
		return "", fmt.Errorf("no SOA record found in %s", zoneFile)
	}
	currentSerial := string(text)[loc[4]:loc[5]]

	var newSerial string
	if explicit != "" {
		newSerial = explicit
	} else {
		today := time.Now().Format("20060102")
		if currentSerial[:8] == today {
			n, err := strconv.Atoi(currentSerial[8:])
			if err != nil {
				return "", err
			}
			newSerial = fmt.Sprintf("%s%02d", today, n+1)
		} else {
			newSerial = today + "01"
		}
	}

	newText := string(text)[:loc[4]] + newSerial + string(text)[loc[5]:]
	if err := os.WriteFile(zoneFile, []byte(newText), 0644); err != nil {
		return "", err
	}
	return newSerial, nil
}

// --- upsert SOA + NS records ---

var soaLineRE = regexp.MustCompile(`^\S*\s+\d*\s*IN\s+SOA\s+`)
var nsLineRE = regexp.MustCompile(`^\S*\s+\d*\s*IN\s+NS\s+`)
var anySerialRE = regexp.MustCompile(`\d{10}`)

func upsertSOANS(zoneFile, mname, rname string, nsRecords []string, explicitSerial string) error {
	raw, err := os.ReadFile(zoneFile)
	if err != nil {
		return err
	}
	lines := strings.SplitAfter(string(raw), "\n")

	var originLines []string
	var kept []string
	existingSerial := ""
	for _, l := range lines {
		trimmed := strings.TrimRight(l, "\n")
		switch {
		case strings.HasPrefix(trimmed, "$ORIGIN"), strings.HasPrefix(trimmed, "$TTL"):
			originLines = append(originLines, l)
		case soaLineRE.MatchString(trimmed):
			if m := anySerialRE.FindString(trimmed); m != "" {
				existingSerial = m
			}
		case nsLineRE.MatchString(trimmed):
			// dropped - replaced below
		default:
			kept = append(kept, l)
		}
	}

	serial := explicitSerial
	if serial == "" {
		serial = existingSerial
	}
	if serial == "" {
		serial = time.Now().Format("20060102") + "01"
	}

	var b strings.Builder
	for _, l := range originLines {
		b.WriteString(l)
	}
	fmt.Fprintf(&b, "@\t3600\tIN\tSOA\t%s. %s. %s 7200 1800 1209600 3600\n", mname, rname, serial)
	for _, ns := range nsRecords {
		fmt.Fprintf(&b, "@\tIN\tNS\t%s.\n", ns)
	}
	for _, l := range kept {
		b.WriteString(l)
	}

	return os.WriteFile(zoneFile, []byte(b.String()), 0644)
}

// --- CLI plumbing ---

func fatal(err error) {
	fmt.Fprintln(os.Stderr, "authdns-zone-tool: error:", err)
	os.Exit(1)
}

// takePositional splits `args` into its first `n` positional tokens and the
// remaining tokens (expected to be flags). Callers must invoke every
// subcommand as `<positional...> [flags...]` — positional args first, flags
// after — since that's what all wrapper scripts in this repo do and it lets
// us use the stdlib `flag` package as-is on the remainder.
func takePositional(args []string, n int, usage string) (positional, rest []string) {
	if len(args) < n {
		fatal(fmt.Errorf("usage: authdns-zone-tool %s", usage))
	}
	return args[:n], args[n:]
}

func mustParseFlags(fs *flag.FlagSet, rest []string) {
	if err := fs.Parse(rest); err != nil {
		fatal(err)
	}
}

func main() {
	if len(os.Args) < 2 {
		fatal(fmt.Errorf("usage: authdns-zone-tool <command> [args]"))
	}
	args := os.Args[2:]

	switch os.Args[1] {
	case "zone-exists":
		pos, _ := takePositional(args, 2, "zone-exists <vars.yaml> <zone>")
		v, err := loadVars(pos[0])
		if err != nil {
			fatal(err)
		}
		fmt.Println(findZone(v, pos[1]) != nil)

	case "get-zone":
		pos, _ := takePositional(args, 2, "get-zone <vars.yaml> <zone>")
		v, err := loadVars(pos[0])
		if err != nil {
			fatal(err)
		}
		z := findZone(v, pos[1])
		if z == nil {
			fatal(fmt.Errorf("zone %q not found in %s", pos[1], pos[0]))
		}
		out, _ := json.Marshal(z)
		fmt.Println(string(out))

	case "get-primary-host":
		pos, _ := takePositional(args, 1, "get-primary-host <vars.yaml>")
		v, err := loadVars(pos[0])
		if err != nil {
			fatal(err)
		}
		fmt.Println(v.AuthdnsPrimaryHost)

	case "get-var":
		pos, _ := takePositional(args, 2, "get-var <vars.yaml> <key>")
		val, err := getVar(pos[0], pos[1])
		if err != nil {
			fatal(err)
		}
		fmt.Println(val)

	case "add-zone-vars":
		pos, rest := takePositional(args, 2, "add-zone-vars <vars.yaml> <zone> [flags]")
		fs := flag.NewFlagSet("add-zone-vars", flag.ExitOnError)
		dnssec := fs.Bool("dnssec", false, "zone is DNSSEC-signed")
		kskBasename := fs.String("ksk-basename", "", "KSK basename")
		kskKey := fs.String("ksk-key", "", "KSK public DNSKEY RR text")
		zskBasename := fs.String("zsk-basename", "", "ZSK basename")
		zskKey := fs.String("zsk-key", "", "ZSK public DNSKEY RR text")
		secondaryIPs := fs.String("secondary-ips", "", "comma-separated AXFR source IPv4s")
		secondaryIPs6 := fs.String("secondary-ips6", "", "comma-separated AXFR source IPv6s")
		providerComment := fs.String("provider-comment", "", "comment above secondary_ips")
		mustParseFlags(fs, rest)
		if err := addZoneVars(addZoneVarsOpts{
			varsYAML: pos[0], zone: pos[1], dnssec: *dnssec,
			kskBasename: *kskBasename, kskKey: *kskKey,
			zskBasename: *zskBasename, zskKey: *zskKey,
			secondaryIPs: splitNonEmpty(*secondaryIPs), secondaryIPs6: splitNonEmpty(*secondaryIPs6),
			providerComment: *providerComment,
		}); err != nil {
			fatal(err)
		}

	case "add-zone-vault":
		pos, rest := takePositional(args, 2, "add-zone-vault <vault.yaml> <zone> --ksk-raw-file F --zsk-raw-file F")
		fs := flag.NewFlagSet("add-zone-vault", flag.ExitOnError)
		kskRawFile := fs.String("ksk-raw-file", "", "file containing 'ansible-vault encrypt_string' KSK output")
		zskRawFile := fs.String("zsk-raw-file", "", "file containing 'ansible-vault encrypt_string' ZSK output")
		mustParseFlags(fs, rest)
		if *kskRawFile == "" || *zskRawFile == "" {
			fatal(fmt.Errorf("--ksk-raw-file and --zsk-raw-file are required"))
		}
		kskRaw, err := os.ReadFile(*kskRawFile)
		if err != nil {
			fatal(err)
		}
		zskRaw, err := os.ReadFile(*zskRawFile)
		if err != nil {
			fatal(err)
		}
		if err := addZoneVault(pos[0], pos[1], string(kskRaw), string(zskRaw)); err != nil {
			fatal(err)
		}

	case "add-bastille-cp":
		pos, _ := takePositional(args, 2, "add-bastille-cp <Bastillefile> <zone>")
		if err := addBastilleCP(pos[0], pos[1]); err != nil {
			fatal(err)
		}

	case "get-serial":
		pos, _ := takePositional(args, 1, "get-serial <zone-file>")
		serial, err := getSerial(pos[0])
		if err != nil {
			fatal(err)
		}
		fmt.Println(serial)

	case "bump-serial":
		pos, rest := takePositional(args, 1, "bump-serial <zone-file> [--serial N]")
		fs := flag.NewFlagSet("bump-serial", flag.ExitOnError)
		explicit := fs.String("serial", "", "explicit serial to set instead of auto-incrementing")
		mustParseFlags(fs, rest)
		serial, err := bumpSerial(pos[0], *explicit)
		if err != nil {
			fatal(err)
		}
		fmt.Println(serial)

	case "upsert-soa-ns":
		pos, rest := takePositional(args, 1, "upsert-soa-ns <zone-file> --mname M --rname R --ns NS [--ns NS ...] [--serial N]")
		fs := flag.NewFlagSet("upsert-soa-ns", flag.ExitOnError)
		mname := fs.String("mname", "", "SOA MNAME (without trailing dot)")
		rname := fs.String("rname", "", "SOA RNAME (without trailing dot)")
		serial := fs.String("serial", "", "explicit serial (default: keep existing, or today+01)")
		var nsRecords multiFlag
		fs.Var(&nsRecords, "ns", "NS record (without trailing dot); repeatable, in order")
		mustParseFlags(fs, rest)
		if *mname == "" || *rname == "" || len(nsRecords) == 0 {
			fatal(fmt.Errorf("--mname, --rname and at least one --ns are required"))
		}
		if err := upsertSOANS(pos[0], *mname, *rname, nsRecords, *serial); err != nil {
			fatal(err)
		}

	default:
		fatal(fmt.Errorf("unknown command %q", os.Args[1]))
	}
}

type multiFlag []string

func (m *multiFlag) String() string     { return strings.Join(*m, ",") }
func (m *multiFlag) Set(v string) error { *m = append(*m, v); return nil }

func splitNonEmpty(s string) []string {
	if s == "" {
		return nil
	}
	var out []string
	for _, p := range strings.Split(s, ",") {
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}
