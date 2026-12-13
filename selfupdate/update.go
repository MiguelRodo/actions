// Package selfupdate replaces user-local MiguelRodo release binaries in place.
package selfupdate

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"go/version"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
)

// ErrUsage distinguishes malformed command lines from operational failures.
var ErrUsage = errors.New("invalid self-update arguments")

var stable = regexp.MustCompile(`^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$`)
var digest = regexp.MustCompile(`^sha256:[0-9a-f]{64}$`)

// Run handles self-update for the running executable. tool and repo are constants
// from the calling program. current is its GoReleaser version.
func Run(tool, repo, current string, args []string) error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	return run(tool, repo, strings.TrimPrefix(current, "v"), args, exe)
}

func run(tool, repo, current string, args []string, exe string) error {
	flags := flag.NewFlagSet(tool+" self-update", flag.ContinueOnError)
	check := flags.Bool("check", false, "report without writing or downloading binaries")
	var requested string
	flags.Func("version", "select a stable X.Y.Z, allowing a downgrade", func(v string) error {
		if requested != "" || !stable.MatchString(v) {
			return fmt.Errorf("supply one stable version X.Y.Z")
		}
		requested = v
		return nil
	})
	rollback := flags.Bool("rollback", false, "restore the previous binary offline")
	if err := flags.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return nil
		}
		return fmt.Errorf("%w: %v", ErrUsage, err)
	}
	if flags.NArg() != 0 || (*rollback && (*check || requested != "")) {
		return fmt.Errorf("%w: use %s self-update [--check] [--version X.Y.Z] or --rollback", ErrUsage, tool)
	}
	// Stat an open handle so Windows captures the original file ID immediately.
	original, err := os.Open(exe)
	if err != nil {
		return err
	}
	info, err := original.Stat()
	original.Close()
	if err != nil {
		return err
	}
	method, advice := installation(tool, exe)
	outcome, target := "failed", "unknown"
	defer func() {
		fmt.Printf("%s current=%s target=%s method=%s outcome=%s\n", tool, current, target, method, outcome)
	}()
	if advice != nil && !*check {
		outcome = "managed"
		return advice
	}
	if !stable.MatchString(current) {
		return fmt.Errorf("cannot update a development or non-stable build")
	}
	var url, sum string
	var immutable bool
	if !*rollback {
		var err error
		target, url, sum, immutable, err = release(tool, repo, requested)
		if err != nil {
			return err
		}
		if advice != nil {
			outcome = "managed"
			fmt.Fprintln(os.Stderr, advice)
			return nil
		}
		switch {
		case target == current:
			outcome = "current"
			return nil
		case requested == "" && version.Compare("go"+current, "go"+target) > 0:
			outcome = "ahead"
			return nil
		case *check:
			outcome = "available"
			return nil
		}
	}
	state := filepath.Join(filepath.Dir(exe), "."+tool+"-self-update")
	if !*rollback {
		if err := os.Mkdir(state, 0700); err != nil && !errors.Is(err, os.ErrExist) {
			return err
		}
	}
	if fi, err := os.Lstat(state); err != nil || !fi.IsDir() || !owned(state, fi) {
		return fmt.Errorf("missing or unsafe update directory %s", state)
	}
	stage := filepath.Join(state, "stage")
	if err := os.Mkdir(stage, 0700); err != nil {
		return fmt.Errorf("cannot stage update (another update in progress?): %w", err)
	}
	defer os.RemoveAll(stage)
	// A competing update can complete while GitHub is returning metadata.
	if now, err := os.Lstat(exe); err != nil || !os.SameFile(now, info) {
		return fmt.Errorf("installation changed during release lookup")
	}
	entries, err := os.ReadDir(state)
	if err != nil {
		return err
	}
	var previous string
	for _, entry := range entries {
		if entry.Name() == "stage" {
			continue
		}
		v, hash, ok := strings.Cut(entry.Name(), "-")
		if !ok || !stable.MatchString(v) || !digest.MatchString("sha256:"+hash) || previous != "" || !entry.Type().IsRegular() {
			return fmt.Errorf("unexpected rollback data in %s", state)
		}
		previous = filepath.Join(state, entry.Name())
		if fi, err := os.Lstat(previous); err != nil || !fi.Mode().IsRegular() || !owned(previous, fi) {
			return fmt.Errorf("unsafe backup %s", previous)
		}
		if *rollback {
			target = v
			sum = "sha256:" + hash
		}
	}
	next := filepath.Join(stage, filepath.Base(url))
	if *rollback {
		if previous == "" {
			return fmt.Errorf("no previous binary")
		}
		next = previous
	} else if err := download(url, next); err != nil {
		return err
	}
	got, err := checksum(next)
	if err != nil {
		return err
	}
	if "sha256:"+got != sum {
		return fmt.Errorf("SHA-256 mismatch for %s", next)
	}
	if immutable {
		if gh, err := exec.LookPath("gh"); err == nil {
			cmd := exec.Command(gh, "release", "verify-asset", "v"+target, next, "--repo", "github.com/MiguelRodo/"+repo)
			cmd.Stderr = os.Stderr
			if err := cmd.Run(); err != nil {
				return fmt.Errorf("release attestation verification failed: %w", err)
			}
		} else if !errors.Is(err, exec.ErrNotFound) {
			return err
		} else {
			fmt.Fprintln(os.Stderr, "GitHub CLI unavailable. Verified the release API digest only.")
		}
	}
	if err := os.Chmod(next, info.Mode().Perm()); err != nil {
		return err
	}
	old, err := checksum(exe)
	if err != nil {
		return err
	}
	backup := filepath.Join(state, current+"-"+old)
	if now, err := os.Stat(exe); err != nil || !os.SameFile(now, info) {
		return fmt.Errorf("installation changed during download")
	}
	if backup == previous {
		// A manual reinstall may have restored the very same bytes.
		saved, err := checksum(previous)
		if err != nil || saved != old {
			return fmt.Errorf("invalid existing backup %s", previous)
		}
		if *rollback {
			outcome = "current"
			return nil
		}
		if err := os.Remove(previous); err != nil {
			return err
		}
		previous = ""
	}
	if err := replace(exe, next, backup); err != nil {
		return err
	}
	outcome = "updated"
	if *rollback {
		outcome = "rolled-back"
	} else if previous != "" {
		if err := os.Remove(previous); err != nil {
			return fmt.Errorf("updated but cannot remove older backup: %w", err)
		}
	}
	return nil
}

func checksum(path string) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	hash := sha256.New()
	n, err := io.Copy(hash, file)
	if err != nil {
		return "", err
	}
	if n == 0 {
		return "", fmt.Errorf("empty binary %s", path)
	}
	return fmt.Sprintf("%x", hash.Sum(nil)), nil
}

func release(tool, repo, requested string) (string, string, string, bool, error) {
	selector := "latest"
	if requested != "" {
		selector = "tags/v" + requested
	}
	resp, err := get("https://api.github.com/repos/MiguelRodo/" + repo + "/releases/" + selector)
	if err != nil {
		return "unknown", "", "", false, err
	}
	defer resp.Body.Close()
	var r struct {
		Tag                          string `json:"tag_name"`
		Draft, Prerelease, Immutable bool
		Assets                       []struct{ Name, Digest, State string }
	}
	if err := json.NewDecoder(resp.Body).Decode(&r); err != nil {
		return "unknown", "", "", false, err
	}
	v, ok := strings.CutPrefix(r.Tag, "v")
	if !ok || !stable.MatchString(v) || r.Draft || r.Prerelease || requested != "" && requested != v {
		return "unknown", "", "", false, fmt.Errorf("expected a matching published stable release, got %q", r.Tag)
	}
	name := tool + "_" + runtime.GOOS + "_" + runtime.GOARCH
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	sum := ""
	for _, a := range r.Assets {
		if a.Name != name {
			continue
		}
		if sum != "" || a.State != "uploaded" || !digest.MatchString(a.Digest) {
			return v, "", "", false, fmt.Errorf("duplicate, incomplete or invalid digest data for %s", name)
		}
		sum = a.Digest
	}
	if sum == "" {
		return v, "", "", false, fmt.Errorf("missing release binary %s", name)
	}
	return v, "https://github.com/MiguelRodo/" + repo + "/releases/download/" + r.Tag + "/" + name, sum, r.Immutable, nil
}
