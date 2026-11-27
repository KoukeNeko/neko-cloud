package main

import "testing"

func TestParseFunnelServe(t *testing.T) {
	const host = "nas.tail1.ts.net"
	on := []byte(`{"TCP":{"443":{"HTTPS":true}},"Web":{"nas.tail1.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8099"}}}},"AllowFunnel":{"nas.tail1.ts.net:443":true}}`)
	serveOnly := []byte(`{"Web":{"nas.tail1.ts.net:443":{"Handlers":{"/":{"Proxy":"http://127.0.0.1:8099"}}}}}`)
	for _, c := range []struct {
		name, expect, state, target string
		data                        []byte
	}{
		{"on", "http://127.0.0.1:8099", "on", "http://127.0.0.1:8099", on},
		{"other port", "http://127.0.0.1:8080", "wrong_target", "http://127.0.0.1:8099", on},
		{"serve without funnel", "http://127.0.0.1:8099", "off", "http://127.0.0.1:8099", serveOnly},
		{"empty", "http://127.0.0.1:8099", "off", "", []byte(`{}`)},
		{"garbage", "http://127.0.0.1:8099", "unknown", "", []byte(`nope`)},
	} {
		st, tg := parseFunnelServe(c.data, host, c.expect)
		if st != c.state || tg != c.target {
			t.Errorf("%s: got (%s, %s), want (%s, %s)", c.name, st, tg, c.state, c.target)
		}
	}
}

func TestMachineName(t *testing.T) {
	for name, ok := range map[string]bool{
		"neko": true, "neko-nas": true, "n1": true, "a": true,
		"": false, "-neko": false, "neko-": false, "Neko": false, "neko.nas": false, "neko nas": false,
		"--hostname=x": false, "a" + string(make([]byte, 63)): false,
	} {
		if machineName.MatchString(name) != ok {
			t.Errorf("machineName(%q) = %v, want %v", name, !ok, ok)
		}
	}
}

func TestClassifyPublicIPs(t *testing.T) {
	for want, ips := range map[string][]string{
		"fail":    nil,
		"pending": {"100.81.24.112"},
		"ok":      {"100.81.24.112", "103.84.155.153"},
	} {
		if got := classifyPublicIPs(ips); got != want {
			t.Errorf("classifyPublicIPs(%v) = %s, want %s", ips, got, want)
		}
	}
}
