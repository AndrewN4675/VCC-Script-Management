// seed-admin creates the first admin account.
//
// Without ADMIN_PASSWORD it prints a one-time set-password link, so the admin
// chooses their own password and nobody else ever knows it:
//
//	ADMIN_NAME="Pat" ADMIN_EMAIL="pat@example.com" ./seed-admin
//
// With ADMIN_PASSWORD it creates the account with that password directly.
//
// With ADMIN_RESET=true it instead resets the password of an existing account
// (for example the only admin, who forgot theirs) and prints a new link. Only
// ADMIN_EMAIL is needed:
//
//	ADMIN_RESET=true ADMIN_EMAIL="pat@example.com" ./seed-admin
package main

import (
	"VCCwebsite/internal/auth"
	"errors"
	"fmt"
	"log"
	"os"
)

func main() {
	dbPath := os.Getenv("AUTH_DB_PATH")
	if dbPath == "" {
		dbPath = "auth.db"
	}

	name := os.Getenv("ADMIN_NAME")
	email := os.Getenv("ADMIN_EMAIL")
	password := os.Getenv("ADMIN_PASSWORD")
	reset := os.Getenv("ADMIN_RESET") == "true"
	if email == "" || (name == "" && !reset) {
		log.Fatal("set ADMIN_NAME and ADMIN_EMAIL (and optionally ADMIN_PASSWORD), or ADMIN_RESET=true and ADMIN_EMAIL")
	}

	auth.Init(dbPath)
	defer auth.DB.Close()

	if reset {
		token, err := auth.ResetPasswordByEmail(email)
		if errors.Is(err, auth.ErrUserNotFound) || errors.Is(err, auth.ErrNotResettable) {
			log.Fatalf("%s has no account that can be reset", auth.NormalizeEmail(email))
		}
		if err != nil {
			log.Fatalf("reset failed: %v", err)
		}
		printLink("Reset the password for", email, token)
		return
	}

	if password != "" {
		if err := auth.CreateAdmin(name, email, password); err != nil {
			log.Fatalf("seed admin failed: %v", err)
		}
		log.Printf("admin %s created in %s", auth.NormalizeEmail(email), dbPath)
		return
	}

	token, err := auth.InviteAdmin(name, email)
	if errors.Is(err, auth.ErrAlreadyActive) {
		log.Fatalf("%s already has an active account (to reset it, set ADMIN_RESET=true)", auth.NormalizeEmail(email))
	}
	if err != nil {
		log.Fatalf("invite admin failed: %v", err)
	}
	printLink("Invited", email, token)
}

func printLink(action, email, token string) {
	appURL := os.Getenv("APP_URL")
	if appURL == "" {
		appURL = "http://localhost:8080"
	}
	fmt.Printf("\n%s %s.\nOpen this link to set a password (single use, expires in %d hours):\n\n%s\n\n",
		action, auth.NormalizeEmail(email), int(auth.SetupTokenTTL.Hours()), auth.SetupLink(appURL, token))
}
