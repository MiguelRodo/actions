package selfupdate

import (
	"crypto/sha256"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

type transport func(*http.Request) (*http.Response, error)

func (f transport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func localBinary(t *testing.T) string {
	t.Helper()
	if os.Geteuid() == 0 {
		t.Skip("root installations are refused")
	}
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	t.Setenv("USERPROFILE", home)
	bin := filepath.Join(home, "bin")
	if err := os.Mkdir(bin, 0700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)
	path := filepath.Join(bin, "setupmjr")
	if runtime.GOOS == "windows" {
		path += ".exe"
	}
	if err := os.WriteFile(path, []byte("old"), 0700); err != nil {
		t.Fatal(err)
	}
	ownFixture(t, bin)
	ownFixture(t, path)
	return path
}

func TestStandalone(t *testing.T) {
	path := localBinary(t)
	asset := "setupmjr_" + runtime.GOOS + "_" + runtime.GOARCH + filepath.Ext(path)
	old := client
	t.Cleanup(func() { client = old })
	selector, tag, data, scenario := "latest", "v0.10.0", "new", ""
	downloads := 0
	client = &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		status := 200
		var body io.Reader
		switch r.URL.String() {
		case "https://api.github.com/repos/MiguelRodo/setupmjr/releases/" + selector:
			sum := fmt.Sprintf("sha256:%x", sha256.Sum256([]byte(data)))
			if scenario == "missing" {
				sum = ""
			}
			if scenario == "unavailable" {
				status = 404
			}
			item := fmt.Sprintf(`{"name":%q,"digest":%q,"state":"uploaded"}`, asset, sum)
			if scenario == "duplicate" {
				item += "," + item
			}
			body = strings.NewReader(fmt.Sprintf(`{"tag_name":%q,"immutable":%t,"draft":%t,"prerelease":%t,"assets":[%s]}`, tag, scenario == "immutable", scenario == "draft", scenario == "prerelease", item))
		case "https://github.com/MiguelRodo/setupmjr/releases/download/" + tag + "/" + asset:
			downloads++
			body = strings.NewReader(data)
			if scenario == "digest" {
				body = strings.NewReader("wrong")
			}
			if scenario == "interrupted" {
				body = io.MultiReader(strings.NewReader("part"), broken{})
			}
		default:
			t.Fatalf("unexpected request %s", r.URL)
		}
		return &http.Response{StatusCode: status, Status: http.StatusText(status), Body: io.NopCloser(body)}, nil
	})}
	exercise := func(want, version string, ok bool, args ...string) {
		t.Helper()
		err := run("setupmjr", "setupmjr", version, args, path)
		if (err == nil) != ok {
			t.Fatalf("%s %v: %v", scenario, args, err)
		}
		if b, err := os.ReadFile(path); err != nil || string(b) != want {
			t.Fatalf("got %s: %v", b, err)
		}
	}
	exercise("old", "0.9.0", true, "--check")
	exercise("old", "0.11.0", true)
	exercise("old", "0.9.0", false, "--version", "0.x.0")
	exercise("old", "0.9.0", false, "--version=")
	exercise("old", "0.9.0", false, "--version", "")
	exercise("old", "0.9.0", false, "--version", "0.10.0", "--version", "0.9.0")
	if entries, _ := os.ReadDir(filepath.Dir(path)); len(entries) != 1 || downloads != 0 {
		t.Fatal("read-only operation wrote state or downloaded a binary")
	}
	stateDir := filepath.Join(filepath.Dir(path), ".setupmjr-self-update")
	if err := os.Mkdir(stateDir, 0700); err != nil {
		t.Fatal(err)
	}
	ownFixture(t, stateDir)
	exercise("new", "0.9.0", true)
	ownFixture(t, path)
	exercise("new", "0.10.0", true)
	if downloads != 1 {
		t.Fatal("repeat download")
	}
	if err := os.WriteFile(path, []byte("old"), 0700); err != nil {
		t.Fatal(err)
	}
	exercise("old", "0.9.0", true, "--rollback")
	exercise("new", "0.9.0", true)
	ownFixture(t, path)
	exercise("old", "0.10.0", true, "--rollback")
	exercise("new", "0.9.0", true, "--rollback")
	if runtime.GOOS != "windows" {
		if fi, _ := os.Stat(path); fi.Mode().Perm() != 0700 {
			t.Fatal("changed mode")
		}
	}
	selector, tag, data = "tags/v0.8.0", "v0.8.0", "downgrade"
	for _, scenario = range []string{"missing", "unavailable", "duplicate", "prerelease", "draft", "interrupted", "digest"} {
		exercise("new", "0.10.0", false, "--version", "0.8.0")
	}
	if runtime.GOOS != "windows" {
		scenario = "immutable"
		if err := os.WriteFile(filepath.Join(filepath.Dir(path), "gh"), []byte("#!/bin/sh\nexit 1\n"), 0700); err != nil {
			t.Fatal(err)
		}
		exercise("new", "0.10.0", false, "--version", "0.8.0")
	}
	scenario = ""
	exercise("downgrade", "0.10.0", true, "--version", "0.8.0")
	ownFixture(t, path)
	selector = "offline"
	exercise("new", "0.8.0", true, "--rollback")
	state := filepath.Join(filepath.Dir(path), ".setupmjr-self-update")
	entries, err := os.ReadDir(state)
	if err != nil || len(entries) != 1 {
		t.Fatal(entries, err)
	}
	if err := os.WriteFile(filepath.Join(state, entries[0].Name()), []byte("damaged"), 0700); err != nil {
		t.Fatal(err)
	}
	exercise("new", "0.10.0", false, "--rollback")
}

type broken struct{}

func (broken) Read([]byte) (int, error) { return 0, io.ErrUnexpectedEOF }

func TestOwnership(t *testing.T) {
	path := localBinary(t)
	for _, method := range []string{"Cellar", "scoop", "other"} {
		d := filepath.Join(t.TempDir(), method)
		if err := os.Mkdir(d, 0700); err != nil {
			t.Fatal(err)
		}
		p := filepath.Join(d, filepath.Base(path))
		if err := os.WriteFile(p, []byte("managed"), 0755); err != nil {
			t.Fatal(err)
		}
		if m, err := installation("setupmjr", p); err == nil || method == "Cellar" && m != "homebrew" || method == "scoop" && m != "scoop" {
			t.Fatal(method, m, err)
		}
		t.Setenv("PATH", d)
		if m, _ := installation("setupmjr", path); m != "ambiguous" {
			t.Fatal(m)
		}
	}
	t.Setenv("PATH", filepath.Dir(path))
	if err := os.Chmod(path, 0500); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(path, 0700)
	if _, err := installation("setupmjr", path); err == nil {
		t.Fatal("accepted read-only executable")
	}
}

func TestSharedParent(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("POSIX permissions")
	}
	path := localBinary(t)
	home := os.Getenv("HOME")
	parent := filepath.Join(home, ".local")
	if err := os.Mkdir(parent, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(parent, 0775); err != nil {
		t.Fatal(err)
	}
	bin := filepath.Join(parent, "bin")
	if err := os.Rename(filepath.Dir(path), bin); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin)
	if _, err := installation("setupmjr", filepath.Join(bin, "setupmjr")); err == nil {
		t.Fatal("accepted group-writable .local")
	}
}

func TestReplacementDuringLookup(t *testing.T) {
	path := localBinary(t)
	old := client
	t.Cleanup(func() { client = old })
	client = &http.Client{Transport: transport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "api.github.com" {
			t.Fatal("download started for stale installation")
		}
		if err := os.Rename(path, path+".first"); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte("concurrent replacement"), 0700); err != nil {
			t.Fatal(err)
		}
		asset := "setupmjr_" + runtime.GOOS + "_" + runtime.GOARCH + filepath.Ext(path)
		body := fmt.Sprintf(`{"tag_name":"v2.0.0","assets":[{"name":%q,"state":"uploaded","digest":"sha256:%064d"}]}`, asset, 1)
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	})}
	state := filepath.Join(filepath.Dir(path), ".setupmjr-self-update")
	if err := os.Mkdir(state, 0700); err != nil {
		t.Fatal(err)
	}
	ownFixture(t, state)
	if err := run("setupmjr", "setupmjr", "1.0.0", nil, path); err == nil || !strings.Contains(err.Error(), "changed during release lookup") {
		t.Fatalf("got %v", err)
	}
	if contents, err := os.ReadFile(path); err != nil || string(contents) != "concurrent replacement" {
		t.Fatal("lost concurrent update", err)
	}
}
