#!/usr/bin/env bash
# Backs up (or restores) everything the app stores on a Linux server (the Linux
# counterpart of backup-host.ps1). Run it as your normal user, not with sudo.
#
#   ./backup-host.sh                                   saves to ./backups/<date>_<time>, keeps the newest 14
#   ./backup-host.sh --destination /mnt/share/vcc --keep 30
#   ./backup-host.sh --restore ./backups/2026-12-01_020000
#
# A backup is a dated folder with data/ (auth.db: accounts, actor.db: actors),
# mongo.archive.gz (scripts, versions, requests, artifacts) and info.txt (sizes
# and checksums). The app must be running. Backups contain password hashes, so
# keep them private, and keep a copy on another machine or share: a backup on
# the same disk does not survive a disk failure.
set -euo pipefail

usage() {
  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'
  cat <<'EOF'

Options:
  --destination DIR   where backup folders go (default: ./backups next to this script)
  --keep N            how many dated backups to keep; older ones are deleted (default 14)
  --restore DIR       restore from this backup folder instead of making a backup.
                      Replaces ALL current accounts and scripts; a safety backup of the
                      current state is saved first.
  --force             with --restore: don't ask for confirmation
  -h, --help          show this help

To back up every night at 2:00, run `crontab -e` and add a line like:
  0 2 * * * /path/to/VCC-Script-Management/backup-host.sh --destination /mnt/share/vcc-backups >> /path/to/backup.log 2>&1
EOF
}

die() { printf '\nError: %s\n' "$*" >&2; exit 1; }

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
destination="$repo_root/backups" keep=14 restore='' force=''
while [ $# -gt 0 ]; do
  case "$1" in
    --destination) [ $# -ge 2 ] || die "$1 needs a value."; destination=$2; shift 2 ;;
    --keep)        [ $# -ge 2 ] || die "$1 needs a value."; keep=$2; shift 2 ;;
    --restore)     [ $# -ge 2 ] || die "$1 needs a value."; restore=$2; shift 2 ;;
    --force)       force=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "Unknown option '$1'. See ./backup-host.sh --help" ;;
  esac
done
[[ $keep =~ ^[0-9]+$ ]] && [ "$keep" -ge 1 ] || die '--keep must be a whole number, at least 1.'

env_file="$repo_root/.env"
compose_file="$repo_root/Docker/docker-compose.yml"
# --env-file matters: Compose otherwise looks for .env next to the compose file (Docker/), not here.
dc() { docker compose --env-file "$env_file" -f "$compose_file" "$@"; }

stamp_pattern='^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$'
mongo_db=vccwebsite                  # the app always uses this MongoDB database
mongo_archive=/tmp/vcc-backup.archive
# Credentials come from the MongoDB container's own environment, so they never pass through this script.
mongo_auth='-u "$MONGO_INITDB_ROOT_USERNAME" -p "$MONGO_INITDB_ROOT_PASSWORD" --authenticationDatabase admin'

[ "$(id -u)" -ne 0 ] || die "Don't run this with sudo: backups would belong to root. Use your normal user (it needs to be in the docker group)."

assert_app_running() {
  command -v docker >/dev/null || die "Docker isn't installed."
  docker info >/dev/null 2>&1 || die "Docker isn't running, or your user can't use it (see ./start-host.sh for the fix)."
  local running
  running=$(dc ps --status running --services 2>/dev/null || true)
  grep -qx backend <<<"$running" && grep -qx mongodb <<<"$running" ||
    die 'The app is not running, so there is nothing to back up. Start it with ./start-host.sh first.'
}

# Copies /app/data out of the backend container twice and compares the copies, so
# a file that was being written during the first copy is noticed and retried.
copy_data_consistently() {
  local into=$1 attempt
  for attempt in 1 2 3; do
    rm -rf "$into/data" "$into/check"
    dc cp backend:/app/data "$into/data" >&2 || die 'Copying the data files failed (see above).'
    dc cp backend:/app/data "$into/check" >&2 || die 'Copying the data files failed (see above).'
    if diff -r -q "$into/data" "$into/check" >/dev/null; then
      rm -rf "$into/check"
      return 0
    fi
    sleep 2
  done
  die 'The data files kept changing while they were being copied. Try again in a moment.'
}

# Makes a backup into $1/$2 and prints its path. Built in a .partial folder and
# renamed at the end, so an interrupted backup never looks like a finished one.
make_backup() {
  local root=$1 name=$2 final partial
  assert_app_running
  mkdir -p "$root"
  final="$root/$name"
  partial="$final.partial"
  rm -rf "$partial"
  mkdir -p "$partial"
  trap 'rm -rf "$partial"' EXIT

  echo 'Copying accounts and actors...' >&2
  copy_data_consistently "$partial"
  [ -s "$partial/data/auth.db" ] || die 'auth.db was not copied out of the container.'

  echo 'Dumping scripts from MongoDB...' >&2
  dc exec -T mongodb sh -c "mongodump --quiet --db=$mongo_db --archive=$mongo_archive --gzip $mongo_auth" >&2 ||
    die 'The MongoDB dump failed (see above).'
  dc cp "mongodb:$mongo_archive" "$partial/mongo.archive.gz" >&2 || die 'Copying the MongoDB dump failed (see above).'
  dc exec -T mongodb rm -f "$mongo_archive" >&2 || true
  [ -s "$partial/mongo.archive.gz" ] || die 'The MongoDB dump is empty.'

  {
    echo "Backup made $(date '+%Y-%m-%d %H:%M:%S') on $(hostname)"
    echo
    (cd "$partial" && find . -type f ! -name info.txt | sed 's|^\./||' | sort | while read -r f; do
      printf '%-24s %10s bytes  sha256 %s\n' "$f" "$(stat -c %s "$f")" "$(sha256sum "$f" | cut -d' ' -f1)"
    done)
  } > "$partial/info.txt"

  mv "$partial" "$final"
  trap - EXIT
  printf '%s\n' "$final"
}

# --- restore -------------------------------------------------------------------

if [ -n "$restore" ]; then
  [ -d "$restore" ] || die "$restore is not a folder."
  source_dir=$(cd "$restore" && pwd)
  for need in data/auth.db mongo.archive.gz; do
    [ -f "$source_dir/$need" ] || die "$source_dir is not a backup folder (missing $need)."
  done
  assert_app_running

  if [ -z "$force" ]; then
    echo "This replaces ALL current accounts and scripts with the backup in:"
    echo "  $source_dir"
    echo 'A safety backup of the current state is saved first.'
    [ -t 0 ] || die 'Cancelled: nothing was changed. To restore without being asked, add --force.'
    read -r -p 'Type RESTORE to continue: ' answer
    [ "$answer" = RESTORE ] || die 'Cancelled. Nothing was changed.'
  fi

  # Not named like a dated backup, so --keep never deletes it.
  safety=$(make_backup "$destination" "before-restore_$(date +%Y-%m-%d_%H%M%S)")
  echo "Saved the current state to $safety"

  echo 'Stopping the app...'
  dc stop backend
  # If anything below fails, start the app again anyway: restoring the safety backup needs it running.
  trap 'echo "Starting the app again..." >&2; dc start backend >&2 || true
    echo "The restore did not finish, so the data may be incomplete. Put back the previous state with:" >&2
    echo "  ./backup-host.sh --restore \"$safety\"" >&2' EXIT
  echo 'Restoring accounts and actors...'
  dc cp "$source_dir/data/." backend:/app/data || die 'Restoring the data files failed (see above).'
  echo 'Restoring scripts into MongoDB...'
  dc cp "$source_dir/mongo.archive.gz" "mongodb:$mongo_archive" || die 'Copying the dump into MongoDB failed (see above).'
  # Drop the whole database first, so collections created after the backup don't survive the restore.
  dc exec -T mongodb sh -c "mongosh $mongo_db --quiet $mongo_auth --eval 'db.dropDatabase()'" >/dev/null ||
    die 'Clearing the current scripts failed (see above).'
  dc exec -T mongodb sh -c "mongorestore --quiet --nsInclude='$mongo_db.*' --archive=$mongo_archive --gzip $mongo_auth" ||
    die 'The MongoDB restore failed (see above).'
  dc exec -T mongodb rm -f "$mongo_archive" || true
  echo 'Starting the app...'
  dc start backend
  trap - EXIT

  echo
  echo "Restored from $source_dir"
  echo "If that was a mistake, restore the safety backup: ./backup-host.sh --restore $safety"
  exit 0
fi

# --- backup --------------------------------------------------------------------

made=$(make_backup "$destination" "$(date +%Y-%m-%d_%H%M%S)")

# Delete the oldest dated backups beyond --keep. Only folders named like one are
# touched, never the before-restore ones or anything else in the folder.
find "$destination" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | grep -E "$stamp_pattern" | sort -r |
  tail -n +"$((keep + 1))" | while read -r old; do
    rm -rf -- "${destination:?}/$old"
    echo "Removed old backup $old"
  done

echo
echo "Backup saved to $made"
tail -n +3 "$made/info.txt" | sed 's/^/  /'
echo
echo 'A copy on this same disk will not survive a disk failure: copy it to another machine or share, or use --destination.'
