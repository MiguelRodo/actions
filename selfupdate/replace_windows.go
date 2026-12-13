package selfupdate

import (
	"errors"
	"os"

	"golang.org/x/sys/windows"
)

func owned(path string, info os.FileInfo) bool {
	sd, err := windows.GetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION)
	if err != nil {
		return false
	}
	owner, _, err := sd.Owner()
	if err != nil {
		return false
	}
	user, err := windows.GetCurrentProcessToken().GetTokenUser()
	return err == nil && owner.Equals(user.User.Sid) && info.Mode().Perm()&0200 != 0
}

func replace(exe, next, backup string) error {
	// Windows permits renaming a running image but denies overwriting it.
	if err := os.Rename(exe, backup); err != nil {
		return err
	}
	if err := os.Rename(next, exe); err != nil {
		return errors.Join(err, os.Rename(backup, exe))
	}
	return nil
}
