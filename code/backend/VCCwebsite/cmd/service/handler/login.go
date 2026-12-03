package handler

import (
	"VCCwebsite/internal/auth"
	"encoding/json"
	"errors"
	"log"
	"math"
	"net/http"
	"strconv"
)

// Login checks a password and issues a token. Each handler it returns has its
// own failed-attempt limiter, so repeated wrong passwords for an email lock it
// out for a while.
func Login(authMiddleware *auth.AuthMiddleware) http.HandlerFunc {
	return LoginWithLimiter(authMiddleware, auth.NewLoginLimiter())
}

func LoginWithLimiter(authMiddleware *auth.AuthMiddleware, limiter *auth.LoginLimiter) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		var req struct {
			Email    string `json:"email"`
			Password string `json:"password"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}

		// A locked email isn't checked at all, even with the right password, and
		// is treated the same whether or not the account exists.
		email := auth.NormalizeEmail(req.Email)
		if ok, wait := limiter.Allow(email); !ok {
			w.Header().Set("Retry-After", strconv.Itoa(int(math.Ceil(wait.Seconds()))))
			http.Error(w, "too many failed attempts; try again later", http.StatusTooManyRequests)
			return
		}

		userID, role, err := auth.Authenticate(req.Email, req.Password)
		if errors.Is(err, auth.ErrInvalidCredentials) {
			limiter.Failure(email)
			http.Error(w, auth.ErrInvalidCredentials.Error(), http.StatusUnauthorized)
			return
		}
		if err != nil {
			log.Printf("login: %v", err)
			http.Error(w, "internal error", http.StatusInternalServerError)
			return
		}

		limiter.Success(email)
		token, err := authMiddleware.IssueToken(userID, role)
		if err != nil {
			log.Printf("issue token: %v", err)
			http.Error(w, "could not generate token", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(map[string]string{"token": token})
	}
}
