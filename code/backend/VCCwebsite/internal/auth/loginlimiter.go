package auth

import (
	"sync"
	"time"
)

const (
	loginMaxFailures   = 5                // failed attempts in a row before a lockout
	loginFailureWindow = 15 * time.Minute // failures further apart than this don't add up
	loginBaseLock      = 5 * time.Minute  // first lockout; doubles for each repeat
	loginMaxLock       = time.Hour        // longest lockout
	loginMaxEntries    = 10000            // bounds memory when someone tries many made-up emails
	loginMaxKeyLen     = 254
)

type loginEntry struct {
	failures    int // failed attempts since the last lockout
	strikes     int // lockouts so far, which lengthens the next one
	lastFailure time.Time
	lockedUntil time.Time
}

// LoginLimiter slows password guessing by locking an email out after repeated
// failures. It is keyed by email, not by client address: behind Docker the
// address of every browser can look the same, so an address limit could lock
// everyone out at once. Unknown emails are counted too, so a lockout never
// reveals whether an account exists. State is in memory and resets on restart.
type LoginLimiter struct {
	mu      sync.Mutex
	now     func() time.Time
	entries map[string]*loginEntry
}

func NewLoginLimiter() *LoginLimiter {
	return &LoginLimiter{now: time.Now, entries: map[string]*loginEntry{}}
}

// WithClock replaces the time source, for tests.
func (l *LoginLimiter) WithClock(now func() time.Time) *LoginLimiter {
	l.now = now
	return l
}

func limiterKey(email string) string {
	if len(email) > loginMaxKeyLen {
		return email[:loginMaxKeyLen]
	}
	return email
}

// Allow reports whether a login attempt for email may be checked now. If not,
// wait is how long the lockout has left.
func (l *LoginLimiter) Allow(email string) (ok bool, wait time.Duration) {
	l.mu.Lock()
	defer l.mu.Unlock()
	e := l.entries[limiterKey(email)]
	if e == nil {
		return true, 0
	}
	if wait := e.lockedUntil.Sub(l.now()); wait > 0 {
		return false, wait
	}
	return true, 0
}

// Failure records a wrong password for email, and locks it out after
// loginMaxFailures in a row. Each repeat lockout lasts twice as long, up to
// loginMaxLock.
func (l *LoginLimiter) Failure(email string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := l.now()
	key := limiterKey(email)

	e := l.entries[key]
	if e == nil {
		l.makeRoom(now)
		e = &loginEntry{}
		l.entries[key] = e
	}
	if now.Before(e.lockedUntil) {
		return // attempts during a lockout aren't checked, so they shouldn't count
	}
	if now.Sub(e.lastFailure) > loginFailureWindow {
		e.failures = 0
	}
	if !e.lockedUntil.IsZero() && now.Sub(e.lockedUntil) > loginMaxLock {
		e.strikes = 0 // quiet for a long while after the last lockout
	}

	e.failures++
	e.lastFailure = now
	if e.failures < loginMaxFailures {
		return
	}
	e.failures = 0
	e.strikes++
	lock := loginMaxLock
	if e.strikes <= 5 { // 5 minutes << 5 is already past the maximum
		if d := loginBaseLock << (e.strikes - 1); d < lock {
			lock = d
		}
	}
	e.lockedUntil = now.Add(lock)
}

// Success clears everything recorded for email.
func (l *LoginLimiter) Success(email string) {
	l.mu.Lock()
	defer l.mu.Unlock()
	delete(l.entries, limiterKey(email))
}

// makeRoom keeps the table under loginMaxEntries: first by dropping entries
// that are no longer locked and have been quiet for a long while, then, if
// that isn't enough, an arbitrary one.
func (l *LoginLimiter) makeRoom(now time.Time) {
	if len(l.entries) < loginMaxEntries {
		return
	}
	for k, e := range l.entries {
		if !now.Before(e.lockedUntil) && now.Sub(e.lastFailure) > loginMaxLock {
			delete(l.entries, k)
		}
	}
	for k := range l.entries {
		if len(l.entries) < loginMaxEntries {
			return
		}
		delete(l.entries, k)
	}
}
