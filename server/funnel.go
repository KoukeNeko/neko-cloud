package main

// Tailscale Funnel setup assistant for the admin 連線與裝置 page: reports each setup step
// (installed → logged in → Funnel on and pointed here → public DNS → public HTTPS) and can
// run the two CLI steps (login, enable Funnel) for the admin, handing back Tailscale's URL.

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"os"
	"os/exec"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

type funnelStatus struct {
	Tailscale    string   `json:"tailscale"` // ok | missing | logged_out | stopped
	DNSName      string   `json:"dnsName"`
	Funnel       string   `json:"funnel"` // on | off | wrong_target | unknown
	FunnelTarget string   `json:"funnelTarget"`
	ExpectTarget string   `json:"expectTarget"`
	Host         string   `json:"host"`
	PublicDNS    string   `json:"publicDns"` // ok | pending | fail | skipped
	PublicIPs    []string `json:"publicIps"`
	HTTPS        string   `json:"https"` // ok | fail | skipped
	LatencyMs    int64    `json:"latencyMs"`
	Error        string   `json:"error"`
}

func tailscaleBin() string {
	if p, err := exec.LookPath("tailscale"); err == nil {
		return p
	}
	for _, p := range map[string][]string{
		"windows": {`C:\Program Files\Tailscale\tailscale.exe`},
		"darwin":  {"/Applications/Tailscale.app/Contents/MacOS/Tailscale"},
	}[runtime.GOOS] {
		if _, err := os.Stat(p); err == nil {
			return p
		}
	}
	return ""
}

func (s *Server) funnelTarget() string {
	port := "8080"
	if _, p, err := net.SplitHostPort(s.cfg.Listen); err == nil && p != "" {
		port = p
	}
	return "http://127.0.0.1:" + port
}

func tsExec(ctx context.Context, bin string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	return exec.CommandContext(ctx, bin, args...).CombinedOutput()
}

// tailscaleState returns ok | logged_out | stopped and this node's MagicDNS name (without the dot).
func tailscaleState(ctx context.Context, bin string) (state, dnsName string) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	out, _ := exec.CommandContext(ctx, bin, "status", "--json").Output() // non-zero when logged out, JSON still printed
	var ts struct {
		BackendState string
		Self         struct{ DNSName string }
	}
	_ = json.Unmarshal(out, &ts)
	switch ts.BackendState {
	case "Running":
		return "ok", strings.TrimSuffix(ts.Self.DNSName, ".")
	case "Stopped":
		return "stopped", ""
	}
	return "logged_out", ""
}

var machineName = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)

// renameMachine sets this node's Tailscale machine name (the first label of the Funnel URL), moves
// Funnel to the new name, and updates the saved Funnel URL. Paired clients pick the new address up
// from /api/health the next time they reach this server on the LAN.
func (s *Server) renameMachine(w http.ResponseWriter, r *http.Request) error {
	var in struct {
		Name string `json:"name"`
	}
	if err := decode(r, &in); err != nil {
		return err
	}
	name := strings.ToLower(strings.TrimSpace(in.Name))
	if !machineName.MatchString(name) {
		return errBad("機器名稱只能用英文小寫、數字和連字號（-），且不能以連字號開頭或結尾")
	}
	bin := tailscaleBin()
	if bin == "" {
		return errBad("這台主機找不到 tailscale 指令，請先安裝 Tailscale")
	}
	ctx := r.Context()
	state, oldDNS := tailscaleState(ctx, bin)
	if state != "ok" {
		return errBad("請先登入 Tailscale")
	}
	oldName, _, _ := strings.Cut(oldDNS, ".")
	if name == oldName {
		writeJSON(w, 200, map[string]any{"dnsName": oldDNS})
		return nil
	}
	target := s.funnelTarget()
	funnelWasOn, _ := funnelState(ctx, bin, oldDNS, target)

	if out, err := tsExec(ctx, bin, "set", "--hostname="+name); err != nil {
		return errBad("改名失敗：" + strings.TrimSpace(string(out)))
	}
	newDNS := oldDNS
	for i := 0; i < 20 && newDNS == oldDNS; i++ { // the control plane takes a moment to hand out the new name
		time.Sleep(500 * time.Millisecond)
		_, newDNS = tailscaleState(ctx, bin)
	}
	if newDNS == oldDNS || newDNS == "" {
		return errBad("Tailscale 沒有套用新名稱。這台機器可能在 Tailscale 後台手動命名過，請到 https://login.tailscale.com/admin/machines 改名")
	}
	if funnelWasOn == "on" { // serve config is keyed by the DNS name, so re-point Funnel at the new one
		if out, err := tsExec(ctx, bin, "funnel", "--bg", target); err != nil {
			return errBad("已改名為 " + newDNS + "，但重新開啟 Funnel 失敗：" + strings.TrimSpace(string(out)))
		}
	}
	cfg := s.getConnectSettings(ctx)
	if cfg.FunnelURL == "" || cfg.FunnelURL == "https://"+oldDNS {
		cfg.FunnelURL = "https://" + newDNS
		if err := s.saveConnectSettings(ctx, cfg); err != nil {
			return err
		}
	}
	writeJSON(w, 200, map[string]any{"dnsName": newDNS, "funnelUrl": cfg.FunnelURL})
	return nil
}

func funnelState(ctx context.Context, bin, dnsName, expect string) (state, target string) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, bin, "funnel", "status", "--json").Output()
	if err != nil {
		return "unknown", ""
	}
	return parseFunnelServe(out, dnsName, expect)
}

// parseFunnelServe reads `tailscale funnel status --json` for this node's :443 entry.
func parseFunnelServe(data []byte, host, expect string) (state, target string) {
	var sc struct {
		Web map[string]struct {
			Handlers map[string]struct{ Proxy string }
		}
		AllowFunnel map[string]bool
	}
	if json.Unmarshal(data, &sc) != nil {
		return "unknown", ""
	}
	key := host + ":443"
	target = sc.Web[key].Handlers["/"].Proxy
	if !sc.AllowFunnel[key] || target == "" {
		return "off", target
	}
	_, port, _ := net.SplitHostPort(strings.TrimPrefix(expect, "http://"))
	if u, err := url.Parse(target); err != nil || u.Port() != port {
		return "wrong_target", target
	}
	return "on", target
}

// classifyPublicIPs: Tailscale publishes the tailnet (100.64/10) address for ts.net names until
// Funnel's public ingress record takes over.
func classifyPublicIPs(ips []string) string {
	if len(ips) == 0 {
		return "fail"
	}
	cgnat := netip.MustParsePrefix("100.64.0.0/10")
	for _, s := range ips {
		if a, err := netip.ParseAddr(s); err == nil && !cgnat.Contains(a) {
			return "ok"
		}
	}
	return "pending"
}

// publicA asks public DNS over HTTPS: the local resolver can't be trusted here, since Tailscale
// answers *.ts.net itself with the tailnet address.
func publicA(ctx context.Context, host string) ([]string, error) {
	var lastErr error
	for _, base := range []string{"https://cloudflare-dns.com/dns-query", "https://dns.google/resolve"} {
		req, _ := http.NewRequestWithContext(ctx, "GET", base+"?type=A&name="+url.QueryEscape(host), nil)
		req.Header.Set("Accept", "application/dns-json")
		res, err := (&http.Client{Timeout: 5 * time.Second}).Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		var out struct {
			Answer []struct {
				Type int    `json:"type"`
				Data string `json:"data"`
			}
		}
		err = json.NewDecoder(res.Body).Decode(&out)
		res.Body.Close()
		if err != nil {
			lastErr = err
			continue
		}
		var ips []string
		for _, a := range out.Answer {
			if a.Type == 1 {
				ips = append(ips, a.Data)
			}
		}
		return ips, nil
	}
	return nil, lastErr
}

func (s *Server) getFunnelStatus(w http.ResponseWriter, r *http.Request) error {
	ctx := r.Context()
	st := funnelStatus{Tailscale: "missing", Funnel: "unknown", PublicDNS: "skipped", HTTPS: "skipped", ExpectTarget: s.funnelTarget()}

	if bin := tailscaleBin(); bin != "" {
		st.Tailscale, st.DNSName = tailscaleState(ctx, bin)
		if st.DNSName != "" {
			st.Funnel, st.FunnelTarget = funnelState(ctx, bin, st.DNSName, st.ExpectTarget)
		}
	}

	st.Host = st.DNSName
	if u, err := url.Parse(s.getConnectSettings(ctx).FunnelURL); err == nil && u.Hostname() != "" {
		st.Host = u.Hostname()
	}
	if st.Host == "" {
		writeJSON(w, 200, st)
		return nil
	}

	ips, err := publicA(ctx, st.Host)
	if err != nil {
		st.PublicDNS, st.Error = "fail", "查詢公開 DNS 失敗："+err.Error()
		writeJSON(w, 200, st)
		return nil
	}
	st.PublicIPs, st.PublicDNS = ips, classifyPublicIPs(ips)
	if st.PublicDNS != "ok" {
		writeJSON(w, 200, st)
		return nil
	}

	// Dial the public ingress directly so a tailnet-local route can't make this look fine.
	var pub string
	for _, ip := range ips {
		if classifyPublicIPs([]string{ip}) == "ok" {
			pub = ip
			break
		}
	}
	dialer := &net.Dialer{Timeout: 5 * time.Second}
	client := &http.Client{Timeout: 20 * time.Second, Transport: &http.Transport{
		TLSClientConfig: &tls.Config{ServerName: st.Host},
		DialContext: func(ctx context.Context, network, _ string) (net.Conn, error) {
			return dialer.DialContext(ctx, network, net.JoinHostPort(pub, "443"))
		},
	}}
	t0 := time.Now()
	req, _ := http.NewRequestWithContext(ctx, "GET", "https://"+st.Host+"/api/health", nil)
	res, err := client.Do(req)
	st.LatencyMs = time.Since(t0).Milliseconds()
	if err != nil {
		st.HTTPS, st.Error = "fail", "外網連不到："+err.Error()
		writeJSON(w, 200, st)
		return nil
	}
	defer res.Body.Close()
	var h struct{ Status, ServerID string }
	_ = json.NewDecoder(res.Body).Decode(&h)
	switch {
	case res.StatusCode != 200:
		st.HTTPS, st.Error = "fail", fmt.Sprintf("外網回應 HTTP %d", res.StatusCode)
	case h.ServerID != s.getServerID(ctx):
		st.HTTPS, st.Error = "fail", "外網網址連到的不是這台 Neko Cloud（serverId 不符）"
	default:
		st.HTTPS = "ok"
	}
	writeJSON(w, 200, st)
	return nil
}

var (
	tsAuthURL = regexp.MustCompile(`https://login\.tailscale\.com/\S+`)
	// shortcut: one in-flight CLI run per action for the whole process; fine for a single admin.
	tsRuns sync.Map // action -> *tsRun
)

type tsRun struct {
	mu   sync.Mutex
	out  []byte
	url  string
	done chan struct{}
	err  error
}

func (t *tsRun) Write(p []byte) (int, error) {
	t.mu.Lock()
	t.out = append(t.out, p...)
	if t.url == "" {
		t.url = string(tsAuthURL.Find(t.out))
	}
	t.mu.Unlock()
	return len(p), nil
}

func (t *tsRun) snapshot() (url, out string) {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.url, string(t.out)
}

// runFunnelAction runs `tailscale login` or `tailscale funnel --bg <this server>`. Both may block
// until the admin approves in the browser, so the run keeps going in the background (10 min) and
// the response returns as soon as Tailscale prints its URL, the command finishes, or 8 s pass.
func (s *Server) runFunnelAction(w http.ResponseWriter, r *http.Request) error {
	action := r.PathValue("action")
	var args []string
	switch action {
	case "login":
		args = []string{"login"}
	case "up": // after `tailscale down`
		args = []string{"up"}
	case "enable":
		args = []string{"funnel", "--bg", s.funnelTarget()}
	default:
		return errNotFound("沒有這個動作")
	}
	bin := tailscaleBin()
	if bin == "" {
		return errBad("這台主機找不到 tailscale 指令，請先安裝 Tailscale")
	}

	run := &tsRun{done: make(chan struct{})}
	if prev, loaded := tsRuns.LoadOrStore(action, run); loaded {
		run = prev.(*tsRun) // reuse the still-running attempt instead of spawning another
	} else {
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
		cmd := exec.CommandContext(ctx, bin, args...)
		cmd.Stdout, cmd.Stderr = run, run
		if err := cmd.Start(); err != nil {
			cancel()
			tsRuns.Delete(action)
			return errBad("無法執行 tailscale：" + err.Error())
		}
		go func() {
			run.err = cmd.Wait()
			cancel()
			tsRuns.Delete(action)
			close(run.done)
		}()
	}

	deadline := time.After(8 * time.Second)
	tick := time.NewTicker(200 * time.Millisecond)
	defer tick.Stop()
	for {
		select {
		case <-run.done:
			u, out := run.snapshot()
			if run.err != nil && u == "" {
				var ee *exec.ExitError
				msg := strings.TrimSpace(out)
				if msg == "" || !errors.As(run.err, &ee) {
					msg = run.err.Error()
				}
				return errBad("tailscale 執行失敗：" + msg)
			}
			writeJSON(w, 200, map[string]any{"done": run.err == nil, "url": u})
			return nil
		case <-tick.C:
			if u, _ := run.snapshot(); u != "" {
				writeJSON(w, 200, map[string]any{"url": u, "pending": true})
				return nil
			}
		case <-deadline:
			writeJSON(w, 200, map[string]any{"pending": true})
			return nil
		case <-r.Context().Done():
			return nil
		}
	}
}
