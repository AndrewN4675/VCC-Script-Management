package auth

import "testing"

func idByEmail(t *testing.T, email string) int64 {
	t.Helper()
	var id int64
	if err := DB.QueryRow(`SELECT id FROM users WHERE email = ?`, email).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

func TestResetPasswordLocksOutUntilNewPassword(t *testing.T) {
	setupDB(t)
	if err := CreateAdmin("Pat", "pat@example.com", goodPassword); err != nil {
		t.Fatal(err)
	}
	id := idByEmail(t, "pat@example.com")

	_, email, token, err := ResetPassword(id)
	if err != nil || email != "pat@example.com" {
		t.Fatalf("reset: email=%q err=%v", email, err)
	}

	if _, _, err := Authenticate("pat@example.com", goodPassword); err != ErrInvalidCredentials {
		t.Errorf("old password after reset: err = %v, want ErrInvalidCredentials", err)
	}
	if _, err := ActiveUserRole(id); err != ErrUserNotFound {
		t.Errorf("login tokens still valid after reset: err = %v, want ErrUserNotFound", err)
	}

	const newPassword = "a brand new password"
	if err := SetupPassword(token, newPassword); err != nil {
		t.Fatalf("setup with reset token: %v", err)
	}
	if _, role, err := Authenticate("pat@example.com", newPassword); err != nil || role != "admin" {
		t.Errorf("login with new password: role=%q err=%v, want admin (role kept)", role, err)
	}
	if _, _, err := Authenticate("pat@example.com", goodPassword); err != ErrInvalidCredentials {
		t.Errorf("old password works again: err = %v", err)
	}
	if err := SetupPassword(token, "yet another password"); err != ErrInvalidSetupToken {
		t.Errorf("reset token reused: err = %v, want ErrInvalidSetupToken", err)
	}
}

func TestResetPasswordReissuesLostLink(t *testing.T) {
	setupDB(t)
	id, lost := approvedUser(t, "pat@example.com")

	_, _, fresh, err := ResetPassword(id)
	if err != nil {
		t.Fatal(err)
	}
	if err := SetupPassword(lost, goodPassword); err != ErrInvalidSetupToken {
		t.Errorf("lost link still works: err = %v", err)
	}
	if err := SetupPassword(fresh, goodPassword); err != nil {
		t.Errorf("new link: %v", err)
	}
	if _, role, err := Authenticate("pat@example.com", goodPassword); err != nil || role != "script viewer" {
		t.Errorf("login: role=%q err=%v, want the role from approval", role, err)
	}
}

func TestResetPasswordOnlyForExistingAccounts(t *testing.T) {
	setupDB(t)
	pending := addPending(t, "Pending", "pending@example.com")
	denied := addPending(t, "Denied", "denied@example.com")
	if err := DenyRequest(denied); err != nil {
		t.Fatal(err)
	}

	for name, c := range map[string]struct {
		id   int64
		want error
	}{
		"pending": {pending, ErrNotResettable},
		"denied":  {denied, ErrNotResettable},
		"unknown": {9999, ErrUserNotFound},
	} {
		if _, _, _, err := ResetPassword(c.id); err != c.want {
			t.Errorf("%s: err = %v, want %v", name, err, c.want)
		}
	}

	var status string
	var hash *string
	DB.QueryRow(`SELECT status, setup_token_hash FROM users WHERE id = ?`, pending).Scan(&status, &hash)
	if status != "pending" || hash != nil {
		t.Errorf("pending user changed: status=%q hash=%v", status, hash)
	}
}

func TestResetPasswordByEmail(t *testing.T) {
	setupDB(t)
	if err := CreateAdmin("Pat", "pat@example.com", goodPassword); err != nil {
		t.Fatal(err)
	}

	token, err := ResetPasswordByEmail(" Pat@Example.com ")
	if err != nil {
		t.Fatal(err)
	}
	if err := SetupPassword(token, "a brand new password"); err != nil {
		t.Errorf("setup: %v", err)
	}
	if _, err := ResetPasswordByEmail("nobody@example.com"); err != ErrUserNotFound {
		t.Errorf("unknown email: err = %v, want ErrUserNotFound", err)
	}
}

func TestManagedUsers(t *testing.T) {
	setupDB(t)
	if err := CreateAdmin("Zed", "zed@example.com", goodPassword); err != nil {
		t.Fatal(err)
	}
	approvedUser(t, "amy@example.com") // named Pat, approved, waiting for a password
	addPending(t, "Pending", "pending@example.com")
	denied := addPending(t, "Denied", "denied@example.com")
	if err := DenyRequest(denied); err != nil {
		t.Fatal(err)
	}

	users, err := ManagedUsers()
	if err != nil {
		t.Fatal(err)
	}
	if len(users) != 2 {
		t.Fatalf("users = %+v, want the approved and the active one only", users)
	}
	if users[0].Email != "amy@example.com" || users[0].Status != "approved" || users[0].Role != "script viewer" {
		t.Errorf("first = %+v", users[0])
	}
	if users[1].Email != "zed@example.com" || users[1].Status != "active" || users[1].Role != "admin" {
		t.Errorf("second = %+v", users[1])
	}
}
