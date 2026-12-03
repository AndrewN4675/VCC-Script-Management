package auth

import (
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"net/url"
	"strings"
	"time"
)

const SetupTokenTTL = 48 * time.Hour

// sqliteTime matches datetime('now'), so stored times compare correctly in SQL.
const sqliteTime = "2006-01-02 15:04:05"

var (
	ErrUserNotFound = errors.New("user not found")
	ErrNotPending   = errors.New("user is not pending")
	ErrInvalidRole  = errors.New("invalid role")

	ErrInvalidSetupToken = errors.New("invalid or expired setup link")
	ErrAlreadyActive     = errors.New("an active account already uses this email")
	ErrNotResettable     = errors.New("user has no account to reset")
)

func ValidRole(role string) bool {
	switch role {
	case "requester", "script viewer", "script editor", "admin":
		return true
	}
	return false
}

type PendingUser struct {
	ID        int64  `json:"id"`
	Name      string `json:"name"`
	Email     string `json:"email"`
	CreatedAt string `json:"created_at"`
}

func PendingUsers() ([]PendingUser, error) {
	rows, err := DB.Query(`SELECT id, name, email, created_at FROM users WHERE status = 'pending' ORDER BY created_at, id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	users := []PendingUser{}
	for rows.Next() {
		var u PendingUser
		if err := rows.Scan(&u.ID, &u.Name, &u.Email, &u.CreatedAt); err != nil {
			return nil, err
		}
		users = append(users, u)
	}
	return users, rows.Err()
}

// NewSetupToken returns a random URL-safe token and the hash to store for it.
func NewSetupToken() (token, hash string, err error) {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		return "", "", err
	}
	token = base64.RawURLEncoding.EncodeToString(b)
	return token, HashSetupToken(token), nil
}

func HashSetupToken(token string) string {
	sum := sha256.Sum256([]byte(token))
	return hex.EncodeToString(sum[:])
}

// ApproveRequest moves a pending user to approved with the given role and a
// fresh setup token. Only the token's hash is stored; the raw token is returned
// so it can be emailed.
func ApproveRequest(id int64, role string) (name, email, token string, err error) {
	if !ValidRole(role) {
		return "", "", "", ErrInvalidRole
	}
	token, hash, err := NewSetupToken()
	if err != nil {
		return "", "", "", err
	}
	expires := time.Now().UTC().Add(SetupTokenTTL).Format(sqliteTime)

	err = DB.QueryRow(
		`UPDATE users SET status = 'approved', role = ?, setup_token_hash = ?, setup_token_expires_at = ?
		 WHERE id = ? AND status = 'pending'
		 RETURNING name, email`,
		role, hash, expires, id,
	).Scan(&name, &email)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", "", notPendingErr(id)
	}
	if err != nil {
		return "", "", "", err
	}
	return name, email, token, nil
}

// SetupLink is the URL where the holder of token sets their password.
func SetupLink(appURL, token string) string {
	return strings.TrimRight(appURL, "/") + "/set-password?token=" + url.QueryEscape(token)
}

// InviteAdmin creates an approved admin for email, or re-issues the invite if
// they were already invited, and returns the raw setup token. Used to create
// the first admin without anyone choosing their password for them. An email that
// already belongs to an active account is left untouched (ErrAlreadyActive).
func InviteAdmin(name, email string) (string, error) {
	token, hash, err := NewSetupToken()
	if err != nil {
		return "", err
	}
	expires := time.Now().UTC().Add(SetupTokenTTL).Format(sqliteTime)

	res, err := DB.Exec(
		`INSERT INTO users (name, email, role, status, setup_token_hash, setup_token_expires_at)
		 VALUES (?, ?, 'admin', 'approved', ?, ?)
		 ON CONFLICT(email) DO UPDATE SET name = excluded.name, role = 'admin', status = 'approved',
		   setup_token_hash = excluded.setup_token_hash, setup_token_expires_at = excluded.setup_token_expires_at
		 WHERE users.status <> 'active'`,
		strings.TrimSpace(name), NormalizeEmail(email), hash, expires,
	)
	if err != nil {
		return "", err
	}
	if n, err := res.RowsAffected(); err != nil {
		return "", err
	} else if n == 0 {
		return "", ErrAlreadyActive
	}
	return token, nil
}

// ManagedUser is an account an admin can issue a new setup link for.
type ManagedUser struct {
	ID     int64  `json:"id"`
	Name   string `json:"name"`
	Email  string `json:"email"`
	Role   string `json:"role"`
	Status string `json:"status"`
}

// ManagedUsers lists accounts that are active or approved but still waiting
// for a password, ordered by name.
func ManagedUsers() ([]ManagedUser, error) {
	rows, err := DB.Query(
		`SELECT id, name, email, role, status FROM users WHERE status IN ('active', 'approved') ORDER BY lower(name), id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	users := []ManagedUser{}
	for rows.Next() {
		var u ManagedUser
		if err := rows.Scan(&u.ID, &u.Name, &u.Email, &u.Role, &u.Status); err != nil {
			return nil, err
		}
		users = append(users, u)
	}
	return users, rows.Err()
}

// ResetPassword discards a user's password and issues a fresh setup token. The
// account goes back to approved, so the old password and any login token stop
// working at once, until the user sets a new password with the returned token.
// It also re-issues a link that was lost or expired before first use. Pending
// and denied users have no account to reset (ErrNotResettable).
func ResetPassword(id int64) (name, email, token string, err error) {
	token, hash, err := NewSetupToken()
	if err != nil {
		return "", "", "", err
	}
	expires := time.Now().UTC().Add(SetupTokenTTL).Format(sqliteTime)

	err = DB.QueryRow(
		`UPDATE users SET password_hash = NULL, status = 'approved', setup_token_hash = ?, setup_token_expires_at = ?
		 WHERE id = ? AND status IN ('active', 'approved')
		 RETURNING name, email`,
		hash, expires, id,
	).Scan(&name, &email)
	if errors.Is(err, sql.ErrNoRows) {
		return "", "", "", missingOr(id, ErrNotResettable)
	}
	if err != nil {
		return "", "", "", err
	}
	return name, email, token, nil
}

// ResetPasswordByEmail is ResetPassword for the user with the given email.
func ResetPasswordByEmail(email string) (token string, err error) {
	var id int64
	err = DB.QueryRow(`SELECT id FROM users WHERE email = ?`, NormalizeEmail(email)).Scan(&id)
	if errors.Is(err, sql.ErrNoRows) {
		return "", ErrUserNotFound
	}
	if err != nil {
		return "", err
	}
	_, _, token, err = ResetPassword(id)
	return token, err
}

// RevertApproval puts a user approved with token back to pending, e.g. when
// the setup email could not be sent.
func RevertApproval(id int64, token string) error {
	_, err := DB.Exec(
		`UPDATE users SET status = 'pending', role = NULL, setup_token_hash = NULL, setup_token_expires_at = NULL
		 WHERE id = ? AND status = 'approved' AND setup_token_hash = ?`,
		id, HashSetupToken(token),
	)
	return err
}

// SetupPassword sets the password of the approved user holding an unexpired
// token and makes them active. The token is cleared in the same update, so it
// works only once even under concurrent use. An unknown, used or expired token
// returns ErrInvalidSetupToken; an invalid password is rejected before the
// token is touched.
func SetupPassword(token, password string) error {
	if err := ValidatePassword(password); err != nil {
		return err
	}
	hash, err := HashPassword(password)
	if err != nil {
		return err
	}
	res, err := DB.Exec(
		`UPDATE users SET password_hash = ?, status = 'active', setup_token_hash = NULL, setup_token_expires_at = NULL
		 WHERE setup_token_hash = ? AND status = 'approved' AND setup_token_expires_at > ?`,
		hash, HashSetupToken(token), time.Now().UTC().Format(sqliteTime),
	)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil {
		return err
	} else if n == 0 {
		return ErrInvalidSetupToken
	}
	return nil
}

func DenyRequest(id int64) error {
	res, err := DB.Exec(`UPDATE users SET status = 'denied' WHERE id = ? AND status = 'pending'`, id)
	if err != nil {
		return err
	}
	if n, err := res.RowsAffected(); err != nil {
		return err
	} else if n == 0 {
		return notPendingErr(id)
	}
	return nil
}

// notPendingErr explains why an update guarded by status = 'pending' matched nothing.
func notPendingErr(id int64) error { return missingOr(id, ErrNotPending) }

// missingOr returns ErrUserNotFound if no user has id, otherwise wrong.
func missingOr(id int64, wrong error) error {
	var exists int
	err := DB.QueryRow(`SELECT 1 FROM users WHERE id = ?`, id).Scan(&exists)
	if errors.Is(err, sql.ErrNoRows) {
		return ErrUserNotFound
	}
	if err != nil {
		return err
	}
	return wrong
}
