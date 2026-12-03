package handler

import (
	"VCCwebsite/internal/auth"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"strings"
	"testing"
)

func resetPath(id int64) string { return fmt.Sprintf("/api/admin/users/%d/reset-password", id) }

func adminID(t *testing.T) int64 {
	t.Helper()
	var id int64
	if err := auth.DB.QueryRow(`SELECT id FROM users WHERE email = 'admin@example.com'`).Scan(&id); err != nil {
		t.Fatal(err)
	}
	return id
}

// resetToken pulls the raw setup token out of a reset response.
func resetToken(t *testing.T, body string) string {
	t.Helper()
	var resp struct {
		SetupLink string `json:"setup_link"`
	}
	if err := json.Unmarshal([]byte(body), &resp); err != nil {
		t.Fatalf("response is not JSON: %v (%q)", err, body)
	}
	if !strings.HasPrefix(resp.SetupLink, testAppURL+"/set-password?token=") {
		t.Fatalf("setup_link = %q, want a link under %s", resp.SetupLink, testAppURL)
	}
	link, err := url.Parse(resp.SetupLink)
	if err != nil {
		t.Fatal(err)
	}
	return link.Query().Get("token")
}

func TestAdminUserRoutesRequireAdmin(t *testing.T) {
	env := newAdminEnv(t)
	id := insertActiveUser(t, "pat@example.com", "requester", "pw")

	routes := [][2]string{
		{http.MethodGet, "/api/admin/users"},
		{http.MethodPost, resetPath(id)},
	}
	for _, r := range routes {
		if rec := env.do(r[0], r[1], "", ""); rec.Code != http.StatusUnauthorized {
			t.Errorf("%s %s without token: %d, want 401", r[0], r[1], rec.Code)
		}
		for role, tok := range env.nonAdminTokens {
			if rec := env.do(r[0], r[1], tok, ""); rec.Code != http.StatusForbidden {
				t.Errorf("%s %s as %s: %d, want 403", r[0], r[1], role, rec.Code)
			}
		}
	}
	if status, _, _ := userState(t, id); status != "active" {
		t.Errorf("rejected reset changed the user: status = %q", status)
	}
}

func TestAdminListUsers(t *testing.T) {
	env := newAdminEnv(t)
	pendingID(t, "waiting@example.com")
	token := approvedToken(t, "approved@example.com")

	rec := env.do(http.MethodGet, "/api/admin/users", env.adminToken, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body)
	}
	var users []auth.ManagedUser
	if err := json.Unmarshal(rec.Body.Bytes(), &users); err != nil {
		t.Fatal(err)
	}
	seen := map[string]string{}
	for _, u := range users {
		seen[u.Email] = u.Status
	}
	if seen["admin@example.com"] != "active" || seen["approved@example.com"] != "approved" {
		t.Errorf("users = %+v, want the admin (active) and the approved user", users)
	}
	if _, ok := seen["waiting@example.com"]; ok {
		t.Error("pending request listed as a user")
	}
	if strings.Contains(rec.Body.String(), token) || strings.Contains(rec.Body.String(), "token") {
		t.Errorf("user list exposes token data: %s", rec.Body)
	}
}

func TestAdminResetPassword(t *testing.T) {
	env := newAdminEnv(t)
	id := insertActiveUser(t, "pat@example.com", "script editor", "old password!")
	oldSession, _ := env.am.IssueToken(id, "script editor")
	if rec := serveWith(env.am.Middleware(User()), oldSession); rec.Code != http.StatusOK {
		t.Fatalf("session before reset: %d", rec.Code)
	}

	rec := env.do(http.MethodPost, resetPath(id), env.adminToken, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body)
	}
	if rec.Header().Get("Cache-Control") != "no-store" {
		t.Errorf("Cache-Control = %q, want no-store", rec.Header().Get("Cache-Control"))
	}
	token := resetToken(t, rec.Body.String())

	// The old password and the already-issued login token stop working at once.
	if rec := postLogin(Login(env.am), `{"email":"pat@example.com","password":"old password!"}`); rec.Code != http.StatusUnauthorized {
		t.Errorf("old password after reset: %d, want 401", rec.Code)
	}
	if rec := serveWith(env.am.Middleware(User()), oldSession); rec.Code != http.StatusUnauthorized {
		t.Errorf("old session after reset: %d, want 401", rec.Code)
	}

	if rec := postSetupPassword(setupBody(token, "a brand new password")); rec.Code != http.StatusNoContent {
		t.Fatalf("set new password: %d, body = %s", rec.Code, rec.Body)
	}
	newSession := env.login(t, "pat@example.com", "a brand new password")
	if rec := serveWith(env.am.Middleware(User()), newSession); rec.Code != http.StatusOK ||
		!strings.Contains(rec.Body.String(), `"role":"script editor"`) {
		t.Errorf("session after new password: %d %s, want 200 with the same role", rec.Code, rec.Body)
	}
}

func TestAdminResetPasswordReissuesApprovedLink(t *testing.T) {
	env := newAdminEnv(t)
	id := pendingID(t, "pat@example.com")
	_, _, lost, err := auth.ApproveRequest(id, "requester")
	if err != nil {
		t.Fatal(err)
	}

	rec := env.do(http.MethodPost, resetPath(id), env.adminToken, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, body = %s", rec.Code, rec.Body)
	}
	if rec := postSetupPassword(setupBody(lost, "a brand new password")); rec.Code != http.StatusBadRequest {
		t.Errorf("lost link after re-issue: %d, want 400", rec.Code)
	}
	if rec := postSetupPassword(setupBody(resetToken(t, rec.Body.String()), "a brand new password")); rec.Code != http.StatusNoContent {
		t.Errorf("new link: %d", rec.Code)
	}
}

func TestAdminResetPasswordRejects(t *testing.T) {
	env := newAdminEnv(t)
	pending := pendingID(t, "pending@example.com")
	self := adminID(t)

	for name, c := range map[string]struct {
		path string
		want int
	}{
		"own account":    {resetPath(self), http.StatusBadRequest},
		"pending user":   {resetPath(pending), http.StatusConflict},
		"unknown id":     {resetPath(9999), http.StatusNotFound},
		"non-numeric id": {"/api/admin/users/abc/reset-password", http.StatusBadRequest},
	} {
		if rec := env.do(http.MethodPost, c.path, env.adminToken, ""); rec.Code != c.want {
			t.Errorf("%s: status = %d, want %d (%s)", name, rec.Code, c.want, rec.Body)
		}
	}

	// A refused self-reset must not log the admin out or change their account.
	if status, _, hash := userState(t, self); status != "active" || hash != nil {
		t.Errorf("admin after refused self-reset: status=%q token hash=%v", status, hash)
	}
	if rec := env.do(http.MethodGet, "/api/admin/users", env.adminToken, ""); rec.Code != http.StatusOK {
		t.Errorf("admin session after refused self-reset: %d", rec.Code)
	}
}

func TestAdminResetPasswordNeverLogsToken(t *testing.T) {
	env := newAdminEnv(t)
	logs := captureLog(t)
	id := insertActiveUser(t, "pat@example.com", "requester", "pw")

	rec := env.do(http.MethodPost, resetPath(id), env.adminToken, "")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d", rec.Code)
	}
	if token := resetToken(t, rec.Body.String()); strings.Contains(logs.String(), token) {
		t.Errorf("raw token appears in logs:\n%s", logs)
	}
	if len(env.mailer.sent) != 0 {
		t.Errorf("reset sent %d emails, want none (the admin passes the link on)", len(env.mailer.sent))
	}
}
