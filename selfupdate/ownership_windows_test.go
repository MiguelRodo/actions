package selfupdate

import (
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
