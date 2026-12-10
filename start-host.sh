#!/usr/bin/env bash
# Starts the VCC Script Management app on a shared Linux server (the Linux
# counterpart of start-host.ps1). Run it as your normal user, not with sudo.
#
#   First run:  ./start-host.sh --app-url http://SERVER-NAME:8080 --admin-name "Pat Smith" --admin-email pat@example.edu
#   Later runs: ./start-host.sh        (for example after `git pull`; settings in .env are kept)
#
# It checks Docker, creates .env with random secrets on the first run, saves the
# address people will use (set-password links point at it), offers to copy data
# from an older version, starts the app (it comes back by itself whenever Docker
# starts, including after a reboot) and can invite the first admin.
set -euo pipefail

usage() {
  sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

Options:
  --app-url URL         address people type, e.g. http://SERVER-NAME:8080 (saved in .env)
  --admin-name NAME     with --admin-email: invite an admin and print a set-password link
  --admin-email EMAIL
  --migrate-from NAME   copy data from an older version's Docker project NAME
  --no-migrate          start empty even if data from an older version is found
  -h, --help            show this help
EOF
}

die() { printf '\nError: %s\n' "$*" >&2; exit 1; }

app_url='' admin_name='' admin_email='' migrate_from='' no_migrate=''
while [ $# -gt 0 ]; do
  case "$1" in
    --app-url)      [ $# -ge 2 ] || die "$1 needs a value."; app_url=$2; shift 2 ;;
    --admin-name)   [ $# -ge 2 ] || die "$1 needs a value."; admin_name=$2; shift 2 ;;
    --admin-email)  [ $# -ge 2 ] || die "$1 needs a value."; admin_email=$2; shift 2 ;;
    --migrate-from) [ $# -ge 2 ] || die "$1 needs a value."; migrate_from=$2; shift 2 ;;
    --no-migrate)   no_migrate=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "Unknown option '$1'. See ./start-host.sh --help" ;;
  esac
done

if { [ -n "$admin_name" ] && [ -z "$admin_email" ]; } || { [ -z "$admin_name" ] && [ -n "$admin_email" ]; }; then
  die 'Give both --admin-name and --admin-email, or neither.'
fi
if [ -n "$migrate_from" ] && [ -n "$no_migrate" ]; then
  die 'Give --migrate-from or --no-migrate, not both.'
fi

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
env_file="$repo_root/.env"
compose_file="$repo_root/Docker/docker-compose.yml"
# --env-file matters: Compose otherwise looks for .env next to the compose file (Docker/), not here.
dc() { docker compose --env-file "$env_file" -f "$compose_file" "$@"; }

# --- checks --------------------------------------------------------------------

if [ "$(id -u)" -eq 0 ]; then
  die "Don't run this with sudo: files it creates would belong to root. If Docker says 'permission denied' without sudo, let your user use Docker once with:
  sudo usermod -aG docker ${SUDO_USER:-<your user name>}
then log out and back in (for SSH: type exit, then reconnect), and run ./start-host.sh again."
fi
# A .env left by an earlier attempt run with sudo belongs to root, and this script
# could neither keep its secrets private nor update it reliably.
if [ -e "$env_file" ] && { [ ! -O "$env_file" ] || [ ! -r "$env_file" ]; }; then
  die "$env_file belongs to $(stat -c %U "$env_file"), not you, probably from running a setup script with sudo. Give it back to yourself with:
  sudo chown $USER: \"$env_file\"
then run ./start-host.sh again."
fi
command -v docker >/dev/null || die "Docker isn't installed. See https://docs.docker.com/engine/install/ubuntu/"
if ! docker_err=$(docker info 2>&1 >/dev/null); then
  case "$docker_err" in
    *"permission denied"*)
      die "Your user can't use Docker yet. Run this once:
  sudo usermod -aG docker $USER
then log out and back in (for SSH: type exit, then reconnect), and run ./start-host.sh again." ;;
    *) die "Docker isn't running. Start it with: sudo systemctl start docker" ;;
  esac
fi
docker compose version >/dev/null 2>&1 || die "Docker Compose isn't installed. Install it with: sudo apt install docker-compose-plugin"
command -v curl >/dev/null || command -v wget >/dev/null || die "Needs curl or wget. Install one with: sudo apt install curl"

# The project name decides what Docker calls the data volumes (<project>_mongo_data,
# <project>_actor_db); the container_name lines are fixed names that another copy
# of the app could already be using.
project=$(sed -n 's/^name:[[:space:]]*\([^[:space:]]*\).*/\1/p' "$compose_file" | head -n 1)
project=${project:-vcc-script-management}
mapfile -t container_names < <(sed -n 's/^[[:space:]]*container_name:[[:space:]]*\([^[:space:]]*\).*/\1/p' "$compose_file")

volume_exists() { docker volume ls -q --filter "name=^$1\$" | grep -qx "$1"; }

# --- data from an older version --------------------------------------------------
# Before October 2026 the compose file didn't fix the project name, so Docker named
# the data volumes after the folder the code was in (for example myfolder_mongo_data).
# This version always uses <project>_..., so on its first run, offer to copy older
# data across. This runs before .env is touched, so a refusal below changes nothing.

# Copies an older version's data volumes into this version's, after stopping and
# removing that version's containers. The old volumes are mounted read-only, so
# the older data stays available if anything goes wrong.
copy_old_data() {
  local from=$1 ids kind src dst
  ids=$({ docker ps -aq --filter "label=com.docker.compose.project=$from"
          docker ps -aq --filter "volume=${from}_mongo_data"; } | sort -u)
  if [ -n "$ids" ]; then
    echo 'Stopping the older version...'
    # shellcheck disable=SC2086  # one argument per container id
    docker stop $ids >/dev/null
    # shellcheck disable=SC2086
    docker rm $ids >/dev/null
  fi
  for kind in mongo_data actor_db; do
    src="${from}_$kind"
    dst="${project}_$kind"
    volume_exists "$src" || continue
    echo "Copying $src to $dst..."
    docker volume create --label "com.docker.compose.project=$project" --label "com.docker.compose.volume=$kind" "$dst" >/dev/null
    if ! docker run --rm -v "$src:/from:ro" -v "$dst:/to" --entrypoint sh mongo:7 -c 'cp -a /from/. /to/'; then
      docker volume rm "$dst" >/dev/null 2>&1 || true
      die "Copying $src failed (see above). Nothing was lost: the older version's data is still in $src."
    fi
  done
}

migrated=''
if ! volume_exists "${project}_mongo_data" && [ -z "$no_migrate" ]; then
  mapfile -t candidates < <(docker volume ls -q | sed -n 's/_mongo_data$//p' | grep -vx -- "$project" || true)
  is_candidate() { printf '%s\n' "${candidates[@]}" | grep -qx -- "$1"; }
  hint='Run again with --migrate-from <one of the names above> to copy it, or --no-migrate to start empty.'
  from=''
  if [ -n "$migrate_from" ]; then
    is_candidate "$migrate_from" || die "There is no data volume named ${migrate_from}_mongo_data to copy from."
    from=$migrate_from
  elif [ ${#candidates[@]} -gt 0 ]; then
    echo
    echo 'Found data from an older version of the app:'
    printf '  %s\n' "${candidates[@]}"
    [ -t 0 ] || die "Found data from an older version (${candidates[*]}). $hint"
    if [ ${#candidates[@]} -eq 1 ]; then
      read -r -p "Copy '${candidates[0]}' into this version? The original is kept unchanged. [Y/n] " answer
      case "$answer" in ''|[Yy]|[Yy][Ee][Ss]) from=${candidates[0]} ;; esac
    else
      read -r -p 'Type the name to copy into this version, or press Enter to start empty: ' answer
      if [ -n "$answer" ]; then
        is_candidate "$answer" || die "'$answer' is not one of the names listed. $hint"
        from=$answer
      fi
    fi
    [ -n "$from" ] || die "Nothing was changed. $hint"
  fi
  if [ -n "$from" ]; then
    copy_old_data "$from"
    migrated=1
  fi
fi

# A container with one of this app's fixed names, but from another copy of the app,
# would stop it from starting.
while IFS='|' read -r name labels; do
  owner=$(printf '%s' "$labels" | tr ',' '\n' | sed -n 's/^com\.docker\.compose\.project=//p')
  for fixed in "${container_names[@]}"; do
    if [ "$name" = "$fixed" ] && [ "$owner" != "$project" ]; then
      die "A container named '$name' from another copy of the app (Docker project '${owner:-none}') is in the way. If you no longer need that copy, remove the container with:
  docker stop $name && docker rm $name
(its data stays in its volumes; to bring that data into this version instead, run ./start-host.sh --migrate-from ${owner:-<name>})."
    fi
  done
done < <(docker ps -a --format '{{.Names}}|{{.Labels}}')

# --- .env ----------------------------------------------------------------------

get_env() {
  [ -f "$env_file" ] || return 0
  awk -v k="$1" '{ sub(/\r$/, "") } index($0, k "=") == 1 { v = substr($0, length(k) + 2) }
    END { gsub(/^[ \t]+|[ \t]+$/, "", v); print v }' "$env_file"
}

# Replaces KEY=... in .env (keeping comments and other lines), or appends it.
set_env() {
  local tmp
  tmp=$(mktemp "$env_file.XXXXXX")
  awk -v k="$1" -v v="$2" '{ line = $0; sub(/\r$/, "", line) }
    index(line, k "=") == 1 { if (!done) { print k "=" v; done = 1 } next }
    { print line } END { if (!done) print k "=" v }' "$env_file" > "$tmp"
  mv "$tmp" "$env_file"   # mktemp makes it readable by you only, which suits a file of secrets
}

new_secret() { openssl rand -hex 32 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n'; }

if [ ! -f "$env_file" ]; then
  sed 's/\r$//' "$repo_root/.env.example" > "$env_file"
  chmod 600 "$env_file"
  echo 'Created .env'
fi

if [ -z "$(get_env JWT_SECRET)" ]; then
  set_env JWT_SECRET "$(new_secret)"
  echo 'Generated a random JWT_SECRET'
fi

# MongoDB only accepts its password on a fresh install, so only set one if its
# data volume doesn't exist yet. It is not reachable from the network anyway.
if [ -z "$(get_env MONGO_PASSWORD)" ] && ! volume_exists "${project}_mongo_data"; then
  set_env MONGO_PASSWORD "$(new_secret)"
  echo 'Generated a random MONGO_PASSWORD'
fi

port=$(get_env PORT)
port=${port:-8080}
[[ $port =~ ^[0-9]{1,5}$ ]] || die "PORT in .env must be a number, not '$port'."

if [ -n "$app_url" ]; then
  app_url=${app_url%/}
  [[ $app_url =~ ^https?://[^/[:space:]]+$ ]] || die "--app-url must look like http://SERVER-NAME:$port (no path), not '$app_url'."
  set_env APP_URL "$app_url"
elif [ -z "$(get_env APP_URL)" ]; then
  set_env APP_URL "http://$(hostname):$port"
  echo "No --app-url given, so set-password links will use http://$(hostname):$port"
fi
public_url=$(get_env APP_URL)
case "$public_url" in
  *//localhost*|*//127.0.0.1*)
    echo "Warning: APP_URL is $public_url, which other computers can't open. Re-run with --app-url http://<this server's name or address>:$port" ;;
esac

# --- start ---------------------------------------------------------------------

echo 'Building and starting the app (the first run takes a few minutes)...'
dc up -d --build mongodb backend || die "docker compose failed (see above).
If it mentions port $port ('address already in use' or 'port is already allocated'), another program uses that port. See which with:
  sudo ss -ltnp | grep :$port
A network or timeout error usually goes away if you run this again."

local_url="http://localhost:$port"
healthy() {
  if command -v curl >/dev/null; then curl -fsS -o /dev/null --max-time 3 "$local_url/api/health" 2>/dev/null
  else wget -q -O /dev/null -T 3 "$local_url/api/health" 2>/dev/null; fi
}
ready=''
for _ in $(seq 1 60); do
  if healthy; then ready=1; break; fi
  sleep 2
done
[ -n "$ready" ] || die "The app didn't answer at $local_url within 2 minutes. See what it printed with:
  docker compose --env-file .env -f Docker/docker-compose.yml logs backend --tail 50"

# Check the copied scripts are readable with the database login this version uses
# (the app keeps running without MongoDB, so a mismatch would otherwise go unnoticed).
if [ -n "$migrated" ]; then
  count=$(dc exec -T mongodb sh -c 'mongosh vccwebsite --quiet -u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin --eval "db.scripts.countDocuments()"' 2>/dev/null | tr -d '[:space:]') || count=''
  if [[ $count =~ ^[0-9]+$ ]]; then
    echo "Copied the older version's data: $count scripts."
  else
    echo "Warning: the older version's data was copied, but this version can't sign in to its database. If the older version's .env set MONGO_USER or MONGO_PASSWORD, put the same lines in this .env and run ./start-host.sh again. The original data is untouched."
  fi
fi

# --- first admin ---------------------------------------------------------------

if [ -n "$admin_email" ]; then
  echo
  dc exec -T -e "ADMIN_NAME=$admin_name" -e "ADMIN_EMAIL=$admin_email" backend ./seed-admin ||
    echo "Warning: could not create the admin invite (see above). If $admin_email already has an account, an admin can reset it from the Users list."
fi

# --- reminders and summary ---------------------------------------------------------

if [ "$(systemctl is-enabled docker 2>/dev/null || true)" = disabled ]; then
  echo
  echo 'Note: Docker is not set to start when the server boots, so the app would stay off after a reboot. Fix that once with:'
  echo '  sudo systemctl enable docker'
fi
if command -v ufw >/dev/null && systemctl is-active --quiet ufw 2>/dev/null; then
  echo
  echo "Note: the ufw firewall service is running. If other computers can't open the app, allow the port once with:"
  echo "  sudo ufw allow $port/tcp"
fi

echo
echo 'The app is running.'
echo "  On this server:    $local_url"
echo "  For everyone else: $public_url"
addresses=$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+(\.[0-9]+){3}$' | sed "s|.*|http://&:$port|" | paste -sd ' ' - || true)
[ -z "$addresses" ] || echo "  This server's address(es): $addresses"
echo
echo 'Before telling anyone: open the "For everyone else" address from ANOTHER computer on the network.'
echo 'To stop the app (keeps all data): docker compose --env-file .env -f Docker/docker-compose.yml down'
