#!/bin/bash

# Requires the server running with JWT_SECRET set, and an admin seeded with
# the same ADMIN_EMAIL / ADMIN_PASSWORD (go run ./cmd/seed-admin).

BASE_URL="${API_URL:-http://localhost:8080}"
ADMIN_EMAIL="${ADMIN_EMAIL:-admin@example.com}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-changeme}"

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

pass=0
fail=0

# Unique per run so re-runs don't collide with earlier rows
RUN_ID=$(date +%s)
NEW_EMAIL="pat.$RUN_ID@example.com"

run_test() {
    local description="$1"
    local expected_status="$2"
    local method="$3"
    local path="$4"
    local payload="$5"
    local auth_header="$6"   # optional: full Authorization header value

    local args=(-s -w "\n%{http_code}" -X "$method" "$BASE_URL$path" -H "Content-Type: application/json")
    [ -n "$payload" ] && args+=(-d "$payload")
    [ -n "$auth_header" ] && args+=(-H "Authorization: $auth_header")

    response=$(curl "${args[@]}")
    body=$(echo "$response" | head -n -1)
    status=$(echo "$response" | tail -n 1)

    if [ "$status" -eq "$expected_status" ]; then
        echo -e "${GREEN}PASS${NC} [$status] $description"
        ((pass++))
    else
        echo -e "${RED}FAIL${NC} [$status expected $expected_status] $description"
        ((fail++))
    fi
    echo "       $body"
    echo ""
}

check() {
    local description="$1"
    local condition="$2"

    if [ "$condition" = "true" ]; then
        echo -e "${GREEN}PASS${NC} $description"
        ((pass++))
    else
        echo -e "${RED}FAIL${NC} $description"
        ((fail++))
    fi
    echo ""
}

echo -e "${YELLOW}Testing login functionality at $BASE_URL${NC}"
echo -e "${CYAN}New requester email for this run: $NEW_EMAIL${NC}"
echo "────────────────────────────────────────────"
echo ""

# ── POST /api/access-requests: happy path ─────────────────────────────────────

run_test "Valid access request" 202 POST /api/access-requests \
    "{\"name\":\"Pat Doe\",\"email\":\"$NEW_EMAIL\"}"
first_body="$body"

run_test "Email is trimmed and lowercased" 202 POST /api/access-requests \
    "{\"name\":\"Sam Lee\",\"email\":\"  Sam.$RUN_ID@EXAMPLE.com  \"}"

# ── POST /api/access-requests: duplicates look identical ──────────────────────

run_test "Duplicate email returns same success" 202 POST /api/access-requests \
    "{\"name\":\"Someone Else\",\"email\":\"$NEW_EMAIL\"}"
check "Duplicate response body matches first response" \
    "$([ "$body" = "$first_body" ] && echo true)"

run_test "Duplicate email, different case, returns same success" 202 POST /api/access-requests \
    "{\"name\":\"Someone Else\",\"email\":\"$(echo "$NEW_EMAIL" | tr a-z A-Z)\"}"
check "Different-case duplicate body matches first response" \
    "$([ "$body" = "$first_body" ] && echo true)"

run_test "Existing admin email returns same success" 202 POST /api/access-requests \
    "{\"name\":\"Imposter\",\"email\":\"$ADMIN_EMAIL\"}"
check "Admin-email response body matches first response" \
    "$([ "$body" = "$first_body" ] && echo true)"

# ── POST /api/access-requests: validation ─────────────────────────────────────

run_test "Missing name" 400 POST /api/access-requests \
    '{"email":"no.name@example.com"}'

run_test "Blank name" 400 POST /api/access-requests \
    '{"name":"   ","email":"blank.name@example.com"}'

run_test "Missing email" 400 POST /api/access-requests \
    '{"name":"No Email"}'

run_test "Invalid email" 400 POST /api/access-requests \
    '{"name":"Bad Email","email":"not-an-email"}'

run_test "Email with display name" 400 POST /api/access-requests \
    '{"name":"Display","email":"Display <display@example.com>"}'

run_test "Email missing domain" 400 POST /api/access-requests \
    '{"name":"No Domain","email":"nodomain@"}'

run_test "Empty body" 400 POST /api/access-requests '{}'

run_test "Malformed JSON" 400 POST /api/access-requests 'not json at all'

run_test "GET not allowed" 405 GET /api/access-requests

# ── POST /api/auth/login ──────────────────────────────────────────────────────

run_test "Admin login with correct password" 200 POST /api/auth/login \
    "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"$ADMIN_PASSWORD\"}"
token=$(echo "$body" | grep -o '"token":"[^"]*"' | sed 's/"token":"//;s/"//')
check "Login response contains a token" "$([ -n "$token" ] && echo true)"

run_test "Admin login with uppercase email" 200 POST /api/auth/login \
    "{\"email\":\"$(echo "$ADMIN_EMAIL" | tr a-z A-Z)\",\"password\":\"$ADMIN_PASSWORD\"}"

run_test "Admin login with wrong password" 401 POST /api/auth/login \
    "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"wrong-password\"}"
wrong_password_body="$body"

run_test "Unknown email" 401 POST /api/auth/login \
    '{"email":"nobody@example.com","password":"whatever"}'
check "Unknown email and wrong password give the same message" \
    "$([ "$body" = "$wrong_password_body" ] && echo true)"

run_test "Pending user (no password yet) cannot log in" 401 POST /api/auth/login \
    "{\"email\":\"$NEW_EMAIL\",\"password\":\"\"}"
check "Pending user gets the same message" \
    "$([ "$body" = "$wrong_password_body" ] && echo true)"

run_test "Malformed JSON" 400 POST /api/auth/login 'not json at all'

run_test "GET not allowed" 405 GET /api/auth/login

# Not a 404 check: when the server also serves the frontend (as in Docker), an
# unknown URL returns the web page with 200. What matters is that it logs no one in.
old_login=$(curl -s -X POST "$BASE_URL/api/login" -H "Content-Type: application/json" \
    -d "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"$ADMIN_PASSWORD\"}")
check "Old /api/login route no longer logs anyone in" \
    "$(echo "$old_login" | grep -q '"token"' || echo true)"

# ── Lockout after repeated wrong passwords ────────────────────────────────────
# Uses a made-up email, so it only locks that address (for a few minutes).

LOCK_EMAIL="lockout.$RUN_ID@example.com"
for attempt in 1 2 3 4 5; do
    run_test "Wrong password, attempt $attempt" 401 POST /api/auth/login \
        "{\"email\":\"$LOCK_EMAIL\",\"password\":\"wrong-$attempt\"}"
done
run_test "Locked out after 5 failures" 429 POST /api/auth/login \
    "{\"email\":\"$LOCK_EMAIL\",\"password\":\"wrong-6\"}"
run_test "Admin is not affected by another email's lockout" 200 POST /api/auth/login \
    "{\"email\":\"$ADMIN_EMAIL\",\"password\":\"$ADMIN_PASSWORD\"}"

# ── JWT on protected route (GET /api/user) ────────────────────────────────────

run_test "Valid token is accepted" 200 GET /api/user "" "Bearer $token"
check "Token carries the admin role" \
    "$(echo "$body" | grep -q '"role":"admin"' && echo true)"

run_test "No Authorization header" 401 GET /api/user

run_test "Garbage token" 401 GET /api/user "" "Bearer not.a.real.token"

run_test "Wrong auth scheme" 401 GET /api/user "" "Basic $token"

# ── Admin: list, approve, deny access requests ────────────────────────────────

SAM_EMAIL="sam.$RUN_ID@example.com"

run_test "List requests without token" 401 GET /api/admin/requests

run_test "List pending requests as admin" 200 GET /api/admin/requests "" "Bearer $token"
id_for() { echo "$body" | grep -o "{[^}]*\"$1\"[^}]*}" | grep -o '"id":[0-9]*' | cut -d: -f2; }
pat_id=$(id_for "$NEW_EMAIL")
sam_id=$(id_for "$SAM_EMAIL")
check "Both of this run's requests are listed" \
    "$([ -n "$pat_id" ] && [ -n "$sam_id" ] && echo true)"
check "Admin is not listed as pending" \
    "$(echo "$body" | grep -q "\"$ADMIN_EMAIL\"" || echo true)"

run_test "Approve without token" 401 POST "/api/admin/requests/$pat_id/approve" \
    '{"role":"requester"}'

run_test "Approve with invalid role" 400 POST "/api/admin/requests/$pat_id/approve" \
    '{"role":"superuser"}' "Bearer $token"

run_test "Approve unknown id" 404 POST /api/admin/requests/999999/approve \
    '{"role":"requester"}' "Bearer $token"

run_test "Approve non-numeric id" 400 POST /api/admin/requests/abc/approve \
    '{"role":"requester"}' "Bearer $token"

run_test "Approve pending user as script viewer" 200 POST "/api/admin/requests/$pat_id/approve" \
    '{"role":"script viewer"}' "Bearer $token"
setup_token=$(echo "$body" | sed -n 's/.*token=\([^"]*\)".*/\1/p')
check "Approval returns a setup link" "$([ -n "$setup_token" ] && echo true)"

run_test "Approve same user again" 409 POST "/api/admin/requests/$pat_id/approve" \
    '{"role":"admin"}' "Bearer $token"

run_test "Deny already-approved user" 409 POST "/api/admin/requests/$pat_id/deny" "" "Bearer $token"

run_test "Deny pending user" 204 POST "/api/admin/requests/$sam_id/deny" "" "Bearer $token"

run_test "Deny same user again" 409 POST "/api/admin/requests/$sam_id/deny" "" "Bearer $token"

run_test "Approve denied user" 409 POST "/api/admin/requests/$sam_id/approve" \
    '{"role":"requester"}' "Bearer $token"

run_test "List after approve/deny" 200 GET /api/admin/requests "" "Bearer $token"
check "Approved and denied users are no longer pending" \
    "$([ -z "$(id_for "$NEW_EMAIL")" ] && [ -z "$(id_for "$SAM_EMAIL")" ] && echo true)"

run_test "Approved user still cannot log in (no password yet)" 401 POST /api/auth/login \
    "{\"email\":\"$NEW_EMAIL\",\"password\":\"\"}"

# ── POST /api/auth/setup-password ─────────────────────────────────────────────
# These check the rejections. The happy path, using the link from approval,
# follows in the next section.

run_test "Setup with unknown token" 400 POST /api/auth/setup-password \
    '{"token":"not-a-real-token","password":"correct horse battery"}'
unknown_token_body="$body"

run_test "Setup with empty token" 400 POST /api/auth/setup-password \
    '{"token":"","password":"correct horse battery"}'
check "Empty and unknown tokens get the same message" \
    "$([ "$body" = "$unknown_token_body" ] && echo true)"

run_test "Setup with 7-character password" 400 POST /api/auth/setup-password \
    '{"token":"not-a-real-token","password":"sevench"}'

run_test "Setup with 73-byte password" 400 POST /api/auth/setup-password \
    "{\"token\":\"not-a-real-token\",\"password\":\"$(printf 'x%.0s' {1..73})\"}"

run_test "Setup with malformed JSON" 400 POST /api/auth/setup-password 'not json at all'

run_test "Setup GET not allowed" 405 GET /api/auth/setup-password

# ── Setup link from approval, then admin password reset ───────────────────────

PAT_PASSWORD="first-password-$RUN_ID"
PAT_NEW_PASSWORD="second-password-$RUN_ID"
login_body() { echo "{\"email\":\"$NEW_EMAIL\",\"password\":\"$1\"}"; }
token_of() { echo "$body" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p'; }

run_test "Set password with the link from approval" 204 POST /api/auth/setup-password \
    "{\"token\":\"$setup_token\",\"password\":\"$PAT_PASSWORD\"}"

run_test "Setup link cannot be used twice" 400 POST /api/auth/setup-password \
    "{\"token\":\"$setup_token\",\"password\":\"another-password-$RUN_ID\"}"

run_test "New user logs in" 200 POST /api/auth/login "$(login_body "$PAT_PASSWORD")"
pat_token=$(token_of)

run_test "Current admin" 200 GET /api/user "" "Bearer $token"
admin_id=$(echo "$body" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')

run_test "List users without token" 401 GET /api/admin/users

run_test "List users as non-admin" 403 GET /api/admin/users "" "Bearer $pat_token"

run_test "List users as admin" 200 GET /api/admin/users "" "Bearer $token"
check "New user is listed as active" \
    "$(echo "$body" | grep -q "\"email\":\"$NEW_EMAIL\"[^}]*\"status\":\"active\"" && echo true)"
check "Denied user is not listed" \
    "$(echo "$body" | grep -q "\"email\":\"$SAM_EMAIL\"" || echo true)"

run_test "Reset without token" 401 POST "/api/admin/users/$pat_id/reset-password"

run_test "Reset as non-admin" 403 POST "/api/admin/users/$pat_id/reset-password" "" "Bearer $pat_token"

run_test "Reset unknown user" 404 POST /api/admin/users/999999/reset-password "" "Bearer $token"

run_test "Reset non-numeric id" 400 POST /api/admin/users/abc/reset-password "" "Bearer $token"

run_test "Reset own account is refused" 400 POST "/api/admin/users/$admin_id/reset-password" "" "Bearer $token"

run_test "Reset denied user" 409 POST "/api/admin/users/$sam_id/reset-password" "" "Bearer $token"

run_test "Reset the new user's password" 200 POST "/api/admin/users/$pat_id/reset-password" "" "Bearer $token"
reset_token=$(echo "$body" | sed -n 's/.*token=\([^"]*\)".*/\1/p')
check "Reset returns a setup link" "$([ -n "$reset_token" ] && echo true)"

run_test "Old password stops working after reset" 401 POST /api/auth/login "$(login_body "$PAT_PASSWORD")"

run_test "Old session stops working after reset" 401 GET /api/user "" "Bearer $pat_token"

run_test "Set a new password with the reset link" 204 POST /api/auth/setup-password \
    "{\"token\":\"$reset_token\",\"password\":\"$PAT_NEW_PASSWORD\"}"

run_test "Log in with the new password" 200 POST /api/auth/login "$(login_body "$PAT_NEW_PASSWORD")"

# ── Summary ───────────────────────────────────────────────────────────────────

echo "────────────────────────────────────────────"
echo -e "Results: ${GREEN}$pass passed${NC}, ${RED}$fail failed${NC}"
echo ""
echo "Check the server console for this run:"
echo "  - two 'New access request' emails ($NEW_EMAIL and $SAM_EMAIL)"
echo "  - one 'Set your password' email to $NEW_EMAIL with a /set-password?token=... link"
