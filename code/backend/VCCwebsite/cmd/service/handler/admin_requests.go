package handler

import (
	"VCCwebsite/internal/auth"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"strconv"
)

// RegisterAdminRoutes adds the access-request admin endpoints, each behind the
// auth middleware and RequireAdmin. appURL is the base of the setup link.
func RegisterAdminRoutes(mux *http.ServeMux, am *auth.AuthMiddleware, mailer auth.Mailer, appURL string) {
	admin := func(h http.HandlerFunc) http.Handler { return am.Middleware(auth.RequireAdmin(h)) }
	mux.Handle("GET /api/admin/requests", admin(listRequests()))
	mux.Handle("POST /api/admin/requests/{id}/approve", admin(approveRequest(mailer, appURL)))
	mux.Handle("POST /api/admin/requests/{id}/deny", admin(denyRequest()))
	mux.Handle("GET /api/admin/users", admin(listUsers()))
	mux.Handle("POST /api/admin/users/{id}/reset-password", admin(resetPassword(appURL)))
}

func listRequests() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		users, err := auth.PendingUsers()
		if err != nil {
			log.Printf("list pending users: %v", err)
			http.Error(w, "internal error", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(users)
	}
}

func approveRequest(mailer auth.Mailer, appURL string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := pathID(w, r)
		if !ok {
			return
		}
		var req struct {
			Role string `json:"role"`
		}
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
			http.Error(w, "bad request", http.StatusBadRequest)
			return
		}
		if !auth.ValidRole(req.Role) {
			http.Error(w, "invalid role", http.StatusBadRequest)
			return
		}

		name, email, token, err := auth.ApproveRequest(id, req.Role)
		if writeRequestErr(w, err) {
			return
		}

		link := auth.SetupLink(appURL, token)
		body := fmt.Sprintf("Hi %s,\n\nYour access request was approved. Set your password within 48 hours:\n%s", name, link)
		if err := mailer.Send(email, "Set your password", body); err != nil {
			log.Printf("send setup email to %s: %v", email, err)
			if err := auth.RevertApproval(id, token); err != nil {
				log.Printf("revert approval of user %d: %v", id, err)
			}
			http.Error(w, "could not send setup email; request is still pending", http.StatusBadGateway)
			return
		}
		// Also returned so an admin can pass the link on themselves when email
		// isn't set up. The link is a credential, so keep it out of caches.
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		json.NewEncoder(w).Encode(map[string]string{"setup_link": link})
	}
}

func listUsers() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		users, err := auth.ManagedUsers()
		if err != nil {
			log.Printf("list users: %v", err)
			http.Error(w, "internal error", http.StatusInternalServerError)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(users)
	}
}

// resetPassword issues a new setup link for a user. No email is sent: the link
// is returned for the admin to pass on, and is a credential, so keep it out of
// caches and logs.
func resetPassword(appURL string) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := pathID(w, r)
		if !ok {
			return
		}
		// Resetting yourself would log you out on the spot; with no other admin
		// to issue the next link, that would lock everyone out.
		if claims, ok := auth.GetClaimsFromContext(r.Context()); ok && claims.UserID == id {
			http.Error(w, "you can't reset your own password; ask another admin", http.StatusBadRequest)
			return
		}

		_, _, token, err := auth.ResetPassword(id)
		switch {
		case errors.Is(err, auth.ErrUserNotFound):
			http.Error(w, "user not found", http.StatusNotFound)
			return
		case errors.Is(err, auth.ErrNotResettable):
			http.Error(w, "user has no account to reset", http.StatusConflict)
			return
		case err != nil:
			log.Printf("reset password: %v", err)
			http.Error(w, "internal error", http.StatusInternalServerError)
			return
		}

		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		json.NewEncoder(w).Encode(map[string]string{"setup_link": auth.SetupLink(appURL, token)})
	}
}

func denyRequest() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ok := pathID(w, r)
		if !ok {
			return
		}
		if writeRequestErr(w, auth.DenyRequest(id)) {
			return
		}
		w.WriteHeader(http.StatusNoContent)
	}
}

func pathID(w http.ResponseWriter, r *http.Request) (int64, bool) {
	id, err := strconv.ParseInt(r.PathValue("id"), 10, 64)
	if err != nil {
		http.Error(w, "invalid id", http.StatusBadRequest)
		return 0, false
	}
	return id, true
}

// writeRequestErr writes the response for a failed approve/deny and reports whether it did.
func writeRequestErr(w http.ResponseWriter, err error) bool {
	switch {
	case err == nil:
		return false
	case errors.Is(err, auth.ErrUserNotFound):
		http.Error(w, "request not found", http.StatusNotFound)
	case errors.Is(err, auth.ErrNotPending):
		http.Error(w, "request is not pending", http.StatusConflict)
	default:
		log.Printf("update request: %v", err)
		http.Error(w, "internal error", http.StatusInternalServerError)
	}
	return true
}
