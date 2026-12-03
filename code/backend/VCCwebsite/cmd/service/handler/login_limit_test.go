package handler

import (
	"VCCwebsite/internal/auth"
	"net/http"
	"strings"
	"testing"
	"time"
)

type testClock struct{ t time.Time }

func (c *testClock) now() time.Time { return c.t }

// limitedLogin returns a login handler whose limiter runs on a clock the test controls.
func limitedLogin(t *testing.T) (http.HandlerFunc, *testClock) {
	t.Helper()
	setupAuthDB(t) // seeds admin@example.com / pw
	am, err := auth.NewAuthMiddleware("test-secret")
	if err != nil {
		t.Fatal(err)
	}
	c := &testClock{t: time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)}
	return LoginWithLimiter(am, auth.NewLoginLimiter().WithClock(c.now)), c
}

func loginBody(email, password string) string {
	return `{"email":"` + email + `","password":"` + password + `"}`
}

func wrongPasswords(t *testing.T, h http.HandlerFunc, email string, n int) {
	t.Helper()
	for i := 1; i <= n; i++ {
		if rec := postLogin(h, loginBody(email, "wrong")); rec.Code != http.StatusUnauthorized {
			t.Fatalf("wrong password %d: status = %d, want 401", i, rec.Code)
		}
	}
}

func TestLoginLocksOutAfterRepeatedFailures(t *testing.T) {
	h, clock := limitedLogin(t)
	insertActiveUser(t, "pat@example.com", "requester", "pat-password")

	wrongPasswords(t, h, "admin@example.com", 5)

	// Locked, even with the right password, and the lockout says how long.
	rec := postLogin(h, loginBody("admin@example.com", "pw"))
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("right password while locked: status = %d, want 429", rec.Code)
	}
	if got := rec.Header().Get("Retry-After"); got != "300" {
		t.Errorf("Retry-After = %q, want 300", got)
	}
	if strings.Contains(rec.Body.String(), "token") {
		t.Errorf("locked response contains a token: %s", rec.Body)
	}

	// Another account is unaffected.
	if rec := postLogin(h, loginBody("pat@example.com", "pat-password")); rec.Code != http.StatusOK {
		t.Errorf("other account while one is locked: status = %d, want 200", rec.Code)
	}

	// The lock ends, and the right password then works.
	clock.t = clock.t.Add(5 * time.Minute)
	if rec := postLogin(h, loginBody("admin@example.com", "pw")); rec.Code != http.StatusOK {
		t.Errorf("after the lockout: status = %d, want 200", rec.Code)
	}
}

func TestLoginSuccessResetsTheFailureCount(t *testing.T) {
	h, _ := limitedLogin(t)

	wrongPasswords(t, h, "admin@example.com", 4)
	if rec := postLogin(h, loginBody("admin@example.com", "pw")); rec.Code != http.StatusOK {
		t.Fatalf("login after 4 failures: status = %d, want 200", rec.Code)
	}
	wrongPasswords(t, h, "admin@example.com", 4)
	if rec := postLogin(h, loginBody("admin@example.com", "pw")); rec.Code != http.StatusOK {
		t.Errorf("4 more failures after a success must not lock: status = %d", rec.Code)
	}
}

func TestLoginLockoutDoesNotRevealWhetherAnAccountExists(t *testing.T) {
	h, _ := limitedLogin(t)

	wrongPasswords(t, h, "admin@example.com", 5)
	wrongPasswords(t, h, "nobody@example.com", 5)

	real := postLogin(h, loginBody("admin@example.com", "wrong"))
	made := postLogin(h, loginBody("nobody@example.com", "wrong"))
	if real.Code != http.StatusTooManyRequests || made.Code != real.Code {
		t.Fatalf("locked statuses: real %d, made-up %d, want both 429", real.Code, made.Code)
	}
	if real.Body.String() != made.Body.String() || real.Header().Get("Retry-After") != made.Header().Get("Retry-After") {
		t.Errorf("responses differ:\nreal:    %q %q\nmade-up: %q %q",
			real.Body, real.Header().Get("Retry-After"), made.Body, made.Header().Get("Retry-After"))
	}
}

func TestLoginLockoutIgnoresCaseAndSpacesInTheEmail(t *testing.T) {
	h, _ := limitedLogin(t)

	for _, email := range []string{"admin@example.com", "ADMIN@example.com", " Admin@Example.com ", "admin@EXAMPLE.com", "Admin@example.com"} {
		if rec := postLogin(h, loginBody(email, "wrong")); rec.Code != http.StatusUnauthorized {
			t.Fatalf("%q: status = %d, want 401", email, rec.Code)
		}
	}
	if rec := postLogin(h, loginBody("admin@example.com", "pw")); rec.Code != http.StatusTooManyRequests {
		t.Errorf("spelling variants must share one count: status = %d, want 429", rec.Code)
	}
}

func TestLoginHandlerLimitsByDefault(t *testing.T) {
	h, _ := newLoginHandler(t) // the plain Login(), as main.go uses it
	wrongPasswords(t, h, "admin@example.com", 5)
	if rec := postLogin(h, loginBody("admin@example.com", "pw")); rec.Code != http.StatusTooManyRequests {
		t.Errorf("status = %d, want 429: Login() must limit attempts without any setup", rec.Code)
	}
}
