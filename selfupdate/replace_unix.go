//go:build !windows

package selfupdate

import (
	"os"
	"syscall"
)

func owned(_ string, info os.FileInfo) bool {
	stat, ok := info.Sys().(*syscall.Stat_t)
	return ok && os.Geteuid() != 0 && stat.Uid == uint32(os.Geteuid()) && info.Mode().Perm()&0222 == 0200 && (info.IsDir() || stat.Nlink == 1)
}

func replace(exe, next, backup string) error {
	// Keep the current executable accessible until the atomic rename.
	if err := os.Link(exe, backup); err != nil {
		return err
	}
	if err := os.Rename(next, exe); err != nil {
		_ = os.Remove(backup)
		return err
	}
	return nil
}
