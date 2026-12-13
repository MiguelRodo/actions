package selfupdate

import (
	"os"
	"testing"

	"golang.org/x/sys/windows"
)

// Elevated Windows runners can create files owned by Administrators. Model
// a user-owned installation explicitly without relaxing production checks.
func ownFixture(t *testing.T, path string) {
	t.Helper()
	user, err := windows.GetCurrentProcessToken().GetTokenUser()
	if err != nil {
		t.Fatal(err)
	}
	if err := windows.SetNamedSecurityInfo(path, windows.SE_FILE_OBJECT, windows.OWNER_SECURITY_INFORMATION, user.User.Sid, nil, nil, nil); err != nil {
		t.Fatal(err)
	}
}

func TestFailedSecondRenameRestoresExecutable(t *testing.T) {
	path := localBinary(t)
	if err := replace(path, path+".missing", path+".backup"); err == nil {
		t.Fatal("accepted missing update")
	}
	if data, err := os.ReadFile(path); err != nil || string(data) != "old" {
		t.Fatalf("restore: %q %v", data, err)
	}
	if _, err := os.Stat(path + ".backup"); !os.IsNotExist(err) {
		t.Fatalf("unexpected backup: %v", err)
	}
}
