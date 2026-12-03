package auth

import (
	"fmt"
	"testing"
	"time"
)

type fakeClock struct{ t time.Time }

func (c *fakeClock) now() time.Time          { return c.t }
func (c *fakeClock) advance(d time.Duration) { c.t = c.t.Add(d) }

func newTestLimiter() (*LoginLimiter, *fakeClock) {
	c := &fakeClock{t: time.Date(2026, 12, 1, 9, 0, 0, 0, time.UTC)}
	return NewLoginLimiter().WithClock(c.now), c
}

func fail(l *LoginLimiter, email string, n int) {
	for i := 0; i < n; i++ {
		l.Failure(email)
	}
}

func mustAllow(t *testing.T, l *LoginLimiter, email, when string) {
	t.Helper()
	if ok, wait := l.Allow(email); !ok {
		t.Errorf("%s: %s is locked for another %v, want allowed", when, email, wait)
	}
}

func mustLock(t *testing.T, l *LoginLimiter, email, when string, want time.Duration) {
	t.Helper()
	ok, wait := l.Allow(email)
	if ok {
		t.Errorf("%s: %s is allowed, want locked for %v", when, email, want)
	} else if wait != want {
		t.Errorf("%s: locked for %v, want %v", when, wait, want)
	}
}

func TestLimiterLocksAfterFiveFailures(t *testing.T) {
	l, _ := newTestLimiter()
	fail(l, "pat@example.com", 4)
	mustAllow(t, l, "pat@example.com", "after 4 failures")

	l.Failure("pat@example.com")
	mustLock(t, l, "pat@example.com", "after 5 failures", 5*time.Minute)
}

func TestLimiterLockoutsGetLongerThenStopAtAnHour(t *testing.T) {
	l, c := newTestLimiter()
	for i, want := range []time.Duration{5, 10, 20, 40, 60, 60, 60} {
		want *= time.Minute
		fail(l, "pat@example.com", 5)
		mustLock(t, l, "pat@example.com", fmt.Sprintf("lockout %d", i+1), want)
		c.advance(want) // the lockout ends exactly now
		mustAllow(t, l, "pat@example.com", fmt.Sprintf("end of lockout %d", i+1))
	}
}

func TestLimiterAttemptsDuringALockoutDoNotExtendIt(t *testing.T) {
	l, c := newTestLimiter()
	fail(l, "pat@example.com", 5)
	c.advance(2 * time.Minute)
	fail(l, "pat@example.com", 20) // the handler would not even check these
	mustLock(t, l, "pat@example.com", "after more attempts", 3*time.Minute)
}

func TestLimiterSuccessClearsFailuresAndStrikes(t *testing.T) {
	l, c := newTestLimiter()
	fail(l, "pat@example.com", 5) // first lockout
	c.advance(5 * time.Minute)
	fail(l, "pat@example.com", 4)
	l.Success("pat@example.com")

	fail(l, "pat@example.com", 4)
	mustAllow(t, l, "pat@example.com", "4 failures after a success")
	l.Failure("pat@example.com")
	mustLock(t, l, "pat@example.com", "next lockout is back to the first length", 5*time.Minute)
}

func TestLimiterFailuresFarApartDoNotAddUp(t *testing.T) {
	l, c := newTestLimiter()
	fail(l, "pat@example.com", 4)
	c.advance(16 * time.Minute)
	l.Failure("pat@example.com")
	mustAllow(t, l, "pat@example.com", "one failure after a quiet 16 minutes")

	fail(l, "pat@example.com", 3)
	mustAllow(t, l, "pat@example.com", "4 failures inside the window")
	l.Failure("pat@example.com")
	mustLock(t, l, "pat@example.com", "5th failure inside the window", 5*time.Minute)
}

func TestLimiterForgetsOldLockouts(t *testing.T) {
	l, c := newTestLimiter()
	fail(l, "pat@example.com", 5)
	c.advance(5*time.Minute + time.Hour + time.Minute)
	fail(l, "pat@example.com", 5)
	mustLock(t, l, "pat@example.com", "a lockout after a long quiet spell is a first one again", 5*time.Minute)
}

func TestLimiterKeepsEmailsSeparate(t *testing.T) {
	l, _ := newTestLimiter()
	fail(l, "pat@example.com", 5)
	mustLock(t, l, "pat@example.com", "the guessed account", 5*time.Minute)
	mustAllow(t, l, "sam@example.com", "someone else")
	mustAllow(t, l, "", "empty email")
}

func TestLimiterTreatsLongEmailsAsOneKey(t *testing.T) {
	l, _ := newTestLimiter()
	long := make([]byte, 5000)
	for i := range long {
		long[i] = 'a'
	}
	fail(l, string(long), 5)
	if ok, _ := l.Allow(string(long) + "b"); ok {
		t.Error("two emails that differ only after 254 bytes were tracked separately")
	}
	if len(l.entries) != 1 {
		t.Errorf("entries = %d, want 1", len(l.entries))
	}
}

func TestLimiterMemoryIsBounded(t *testing.T) {
	l, _ := newTestLimiter()
	for i := 0; i < loginMaxEntries+500; i++ {
		l.Failure(fmt.Sprintf("guess%d@example.com", i))
	}
	if len(l.entries) > loginMaxEntries {
		t.Errorf("entries = %d, want at most %d", len(l.entries), loginMaxEntries)
	}
}
