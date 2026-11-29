package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

const serverRepository = "ghcr.io/koukeneko/neko-cloud"

type composeUpdate struct {
	dir, project, file, stateDir string
}

type composeService struct {
	Image         string
	ContainerName string `json:"container_name"`
	Environment   map[string]string
}

func runUpdateAgent(ctx context.Context) error {
	a := composeUpdate{
		dir:      os.Getenv("NEKO_UPDATE_PROJECT_DIR"),
		project:  os.Getenv("NEKO_UPDATE_PROJECT_NAME"),
		file:     env("NEKO_UPDATE_COMPOSE_FILE", "docker-compose.yml"),
		stateDir: env("NEKO_UPDATE_DIR", "/updates"),
	}
	if !filepath.IsAbs(a.dir) || !regexp.MustCompile(`^[a-z0-9][a-z0-9_-]*$`).MatchString(a.project) || filepath.Base(a.file) != a.file {
		return errors.New("set the absolute Compose project directory, project name and Compose filename")
	}
	probe, cancel := context.WithTimeout(ctx, 15*time.Second)
	_, err := a.services(probe, "")
	if err == nil {
		_, err = exec.CommandContext(probe, "docker", "version", "--format", "{{.Server.Version}}").Output()
	}
	cancel()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(a.stateDir, 0o700); err != nil {
		return err
	}
	defer os.Remove(filepath.Join(a.stateDir, updateHeartbeat))
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	for ctx.Err() == nil {
		if err := writeUpdateFile(a.stateDir, updateHeartbeat, nil, false); err != nil {
			return err
		}
		if job, err := readUpdate(a.stateDir, updateRequest); err == nil {
			a.handle(ctx, job)
		} else if !errors.Is(err, os.ErrNotExist) {
			log.Printf("update request: %v", err)
		}
		select {
		case <-ticker.C:
		case <-ctx.Done():
		}
	}
	return nil
}

func (a composeUpdate) handle(ctx context.Context, job backendUpdate) {
	if old, err := readUpdate(a.stateDir, updateStatus); err == nil && old.Target == job.Target && old.Scope == job.Scope && (old.ID == job.ID || old.State == "failed") {
		job.Services = old.Services
	}
	job.State = "running"
	if err := a.saveStatus(job); err != nil {
		log.Printf("update status: %v", err)
		return
	}
	deadline, cancel := context.WithTimeout(ctx, 45*time.Minute)
	defer cancel()
	err := a.apply(deadline, &job)
	if ctx.Err() != nil {
		return // leave the request intact so a restarted agent can resume it
	}
	job.State = "done"
	if err != nil {
		job.State = "failed"
		log.Printf("update to %s: %v", job.Target, err)
	}
	if err := a.saveStatus(job); err != nil {
		log.Printf("update status: %v", err)
		return
	}
	if err := os.Remove(filepath.Join(a.stateDir, updateRequest)); err != nil {
		log.Printf("clear update request: %v", err)
	}
}

func (a composeUpdate) saveStatus(job backendUpdate) error {
	data, err := json.Marshal(job)
	if err != nil {
		return err
	}
	return writeUpdateFile(a.stateDir, updateStatus, data, false)
}

func (a composeUpdate) apply(ctx context.Context, job *backendUpdate) error {
	// A background update follows the version nekod already runs (redeploy checks the pin), even
	// when a newer release has come out since.
	if job.Scope != "background" {
		var release releaseCache
		latest, err := release.latest(ctx)
		if err != nil || latest != job.Target {
			return errors.New("requested version is no longer the latest stable release")
		}
	}
	if err := a.verifyProject(ctx); err != nil {
		return err
	}
	return a.redeploy(ctx, job, a.compose, func(ctx context.Context, id, name string) error {
		out, err := exec.CommandContext(ctx, "docker", "rename", id, name).CombinedOutput()
		if err != nil {
			return fmt.Errorf("docker rename: %w: %s", err, strings.TrimSpace(string(out)))
		}
		return nil
	})
}

type runCompose func(context.Context, string, ...string) ([]byte, error)

func (a composeUpdate) redeploy(ctx context.Context, job *backendUpdate, compose runCompose, rename func(context.Context, string, string) error) error {
	target := job.Target
	current, err := readComposeServices(ctx, "", compose)
	if err != nil {
		return err
	}
	pin, _ := strings.CutPrefix(current["nekod"].Image, serverRepository+":")
	if pin != target && !newerRelease(target, pin) {
		return errors.New("nekod must be pinned to an older version of the official image")
	}
	if len(job.Services) == 0 {
		active, err := compose(ctx, "", "--profile", "*", "ps", "--status", "running", "--services")
		if err != nil {
			return err
		}
		list := strings.Fields(string(active))
		job.Services = []string{"nekod"}
		for _, name := range []string{"web", "worker"} {
			if slices.Contains(list, name) {
				job.Services = append(job.Services, name)
			}
		}
		if slices.Contains(list, "ml") || strings.TrimSuffix(current["nekod"].Environment["NEKO_ML_URL"], "/") == "http://ml:3003" {
			job.Services = append(job.Services, "ml")
		}
		front := func(name string) bool { return name == "nekod" || name == "web" }
		switch job.Scope {
		case "api":
			job.Services = slices.DeleteFunc(job.Services, func(name string) bool { return !front(name) })
		case "background":
			job.Services = slices.DeleteFunc(job.Services, front)
		}
		if err := a.saveStatus(*job); err != nil {
			return err
		}
	}
	next, err := readComposeServices(ctx, target, compose)
	if err != nil {
		return err
	}
	for _, name := range job.Services {
		image := serverRepository
		switch name {
		case "nekod", "web", "worker":
		case "ml":
			image += "-ml"
		default:
			return errors.New("invalid update service")
		}
		oldTag, official := strings.CutPrefix(current[name].Image, image+":")
		if !official || (oldTag != target && !newerRelease(target, oldTag)) || next[name].Image != image+":"+target {
			return fmt.Errorf("%s must use the official image with its tag controlled by NEKO_VERSION", name)
		}
	}
	if len(job.Services) == 0 {
		return errors.New("no services to update")
	}
	if !slices.Contains(job.Services, "nekod") && pin != target {
		return errors.New("background services follow the API: update nekod to this version first")
	}
	if _, err := compose(ctx, target, append([]string{"pull", "--policy", "always"}, job.Services...)...); err != nil {
		return err
	}
	for _, service := range []string{"ml", "nekod", "web", "worker"} {
		if !slices.Contains(job.Services, service) {
			continue
		}
		if _, err := compose(ctx, target, "up", "-d", "--no-deps", "--no-build", service); err != nil {
			return fmt.Errorf("start %s: %w", service, err)
		}
		readyFor := 5 * time.Minute
		if service == "ml" {
			readyFor = 35 * time.Minute
		}
		if err := a.waitForService(ctx, compose, rename, target, service, next[service].ContainerName, readyFor); err != nil {
			return fmt.Errorf("wait for %s: %w", service, err)
		}
	}
	// Only make the new version the default for future deployments after it starts.
	if pin != target {
		if err := a.persistVersion(target); err != nil {
			return err
		}
		pinned, err := readComposeServices(ctx, "", compose)
		if err != nil {
			return err
		}
		for _, name := range job.Services {
			if pinned[name].Image != next[name].Image {
				return fmt.Errorf("saved NEKO_VERSION did not configure %s", name)
			}
		}
	}
	return nil
}

var recreatePrefix = regexp.MustCompile(`^[0-9a-f]{12}_`)

func (a composeUpdate) waitForService(ctx context.Context, compose runCompose, rename func(context.Context, string, string) error, target, service, configuredName string, timeout time.Duration) error {
	ctx, cancel := context.WithTimeout(ctx, timeout)
	defer cancel()
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	defaultName := regexp.MustCompile("^" + regexp.QuoteMeta(a.project+"-"+service+"-") + "[1-9][0-9]*$")
	last := "no container"
	for {
		raw, err := compose(ctx, target, "--profile", "*", "ps", "--no-trunc", "--format",
			`{{.ID}} {{.Name}} {{.State}} {{.Health}}`, service)
		if err != nil {
			return fmt.Errorf("check container (%s): %w", last, err)
		}
		last = "no running container"
		ready := strings.TrimSpace(string(raw)) != ""
		states := []string{}
		for line := range strings.Lines(strings.TrimSpace(string(raw))) {
			fields := strings.Fields(line)
			if len(fields) < 3 || len(fields) > 4 {
				return fmt.Errorf("unexpected Compose container status for %s", service)
			}
			id, name, state := fields[0], fields[1], fields[2]
			states = append(states, name+": "+strings.Join(fields[2:], " / "))
			healthy := len(fields) == 4 && fields[3] == "healthy"
			if state != "running" || (!healthy && len(fields) == 4) {
				ready = false
				continue
			}
			if recreatePrefix.MatchString(name) {
				want := name[13:]
				if (configuredName != "" && want == configuredName) || (configuredName == "" && defaultName.MatchString(want)) {
					if err := rename(ctx, id, want); err != nil {
						return fmt.Errorf("restore %s container name: %w", service, err)
					}
				}
			}
		}
		if ready {
			return nil
		}
		if len(states) != 0 {
			last = strings.Join(states, ", ")
		}
		select {
		case <-ctx.Done():
			return fmt.Errorf("container never became ready (%s): %w", last, ctx.Err())
		case <-ticker.C:
		}
	}
}

// Keep the same Compose project and file. Explicitly selecting one file would otherwise
// discard mounts from overrides or a different configuration when replacing containers.
func (a composeUpdate) verifyProject(ctx context.Context) error {
	cmd := exec.CommandContext(ctx, "docker", "ps", "--all",
		"--filter", "label=com.docker.compose.project="+a.project,
		"--filter", "label=com.docker.compose.service=nekod",
		"--format", `{{.Label "com.docker.compose.project.config_files"}}`)
	data, err := cmd.Output()
	if err != nil {
		return err
	}
	want := filepath.Join(a.dir, a.file)
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		if strings.TrimSpace(line) != want {
			return errors.New("updater must use the single Compose file that created the running nekod project")
		}
	}
	return nil
}

func (a composeUpdate) persistVersion(target string) error {
	current, err := os.ReadFile(filepath.Join(a.dir, ".env"))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	const marker = "\n# Neko Cloud update agent\nNEKO_VERSION="
	if i := bytes.LastIndex(current, []byte(marker)); i >= 0 && releaseVersion.MatchString(strings.TrimSuffix(string(current[i+len(marker):]), "\n")) {
		current = current[:i]
	}
	return writeUpdateFile(a.dir, ".env", append(current, marker+target+"\n"...), false)
}

func (a composeUpdate) services(ctx context.Context, target string) (map[string]composeService, error) {
	return readComposeServices(ctx, target, a.compose)
}

func readComposeServices(ctx context.Context, target string, compose runCompose) (map[string]composeService, error) {
	raw, err := compose(ctx, target, "--profile", "*", "config", "--format", "json")
	if err != nil {
		return nil, err
	}
	var config struct{ Services map[string]composeService }
	err = json.Unmarshal(raw, &config)
	return config.Services, err
}

func (a composeUpdate) compose(ctx context.Context, target string, args ...string) ([]byte, error) {
	opts := []string{"compose", "--project-directory", a.dir, "--project-name", a.project, "-f", filepath.Join(a.dir, a.file)}
	cmd := exec.CommandContext(ctx, "docker", append(opts, args...)...)
	cmd.Dir = a.dir
	for _, item := range os.Environ() {
		if !strings.HasPrefix(item, "NEKO_VERSION=") {
			cmd.Env = append(cmd.Env, item)
		}
	}
	if target != "" {
		cmd.Env = append(cmd.Env, "NEKO_VERSION="+target)
	}
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	raw, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("docker compose %s: %w: %s", args[0], err, strings.TrimSpace(stderr.String()))
	}
	return raw, nil
}
