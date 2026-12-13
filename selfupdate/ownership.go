package selfupdate

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
)

// Restrict replacements to ordinary user-bin locations, even for an absolute
// invocation. A second PATH installation makes the requested target ambiguous.
func installation(tool, exe string) (string, error) {
	resolved, err := filepath.EvalSymlinks(exe)
	if err != nil {
		return "unknown", err
	}
	path := strings.ToLower(filepath.ToSlash(resolved))
	switch {
	case strings.Contains(path, "/cellar/"):
		return "homebrew", fmt.Errorf("use brew upgrade %s", tool)
	case strings.Contains(path, "/scoop/") || strings.Contains(path, "/apps/"+tool+"/"):
		return "scoop", fmt.Errorf("use scoop update %s", tool)
	case runtime.GOOS == "linux" && filepath.Dir(path) == "/usr/bin":
		return "apt", fmt.Errorf("use apt-get install --only-upgrade %s", tool)
	}
	name := tool
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "unknown", err
	}
	parent := filepath.Dir(resolved)
	info, err := os.Lstat(exe)
	if err != nil {
		return "unknown", err
	}
	dir, err := os.Stat(parent)
	if err != nil {
		return "unknown", err
	}
	if (parent != filepath.Join(home, ".local", "bin") && parent != filepath.Join(home, "bin") && parent != filepath.Join(home, ".bin")) ||
		filepath.Base(resolved) != name || !info.Mode().IsRegular() || !owned(exe, info) || !owned(parent, dir) {
		return "external", fmt.Errorf("refusing to replace %s: use its installer or rebuild the container, without elevation", exe)
	}
	if parent == filepath.Join(home, ".local", "bin") {
		local := filepath.Dir(parent)
		if fi, err := os.Lstat(local); err != nil || !fi.IsDir() || !owned(local, fi) {
			return "external", fmt.Errorf("unsafe user installation directory %s", local)
		}
	}
	for _, d := range filepath.SplitList(os.Getenv("PATH")) {
		p := filepath.Join(d, name)
		f, err := os.Stat(p)
		if errors.Is(err, os.ErrNotExist) {
			continue
		}
		if err != nil || !os.SameFile(f, info) {
			return "ambiguous", fmt.Errorf("check PATH for another %s at %s", tool, p)
		}
	}
	return "standalone", nil
}
