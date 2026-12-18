#!/usr/bin/env bash
# Back up Hermes Docker Compose data, Compose config, and mounted SSH secrets.
set -Eeuo pipefail
umask 077

# Put this script beside the Compose file, or set COMPOSE_DIR before running it.
COMPOSE_DIR="${COMPOSE_DIR:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)}"
BACKUP_DEST="${BACKUP_DEST:-${COMPOSE_DIR}/../hermes_backups}"
COMPOSE_SERVICE="${COMPOSE_SERVICE:-hermes}"
KEEP="${KEEP:-5}"
STOP_TIMEOUT="${STOP_TIMEOUT:-30}"

COMPOSE_DIR="$(cd -- "$COMPOSE_DIR" && pwd -P)"
mkdir -p -- "$BACKUP_DEST"
BACKUP_DEST="$(cd -- "$BACKUP_DEST" && pwd -P)"
chmod 700 "$BACKUP_DEST"
LOG="$BACKUP_DEST/backup.log"
exec >>"$LOG" 2>&1

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() { log "ERROR: $*"; exit 1; }

[[ "$KEEP" =~ ^[0-9]+$ ]] && (( KEEP >= 1 )) || die "KEEP must be an integer of at least 1."
[[ "$STOP_TIMEOUT" =~ ^[0-9]+$ ]] || die "STOP_TIMEOUT must be a non-negative integer."

# Detect common Compose filenames unless COMPOSE_FILE is set to a filename.
COMPOSE_FILE="${COMPOSE_FILE:-}"
if [[ -z "$COMPOSE_FILE" ]]; then
  for candidate in compose.yaml compose.yml docker-compose.yaml docker-compose.yml; do
    if [[ -f "$COMPOSE_DIR/$candidate" ]]; then
      COMPOSE_FILE="$candidate"
      break
    fi
  done
fi
[[ -n "$COMPOSE_FILE" ]] || die "No Compose file found in $COMPOSE_DIR. Set COMPOSE_FILE if it has a different name."
[[ -f "$COMPOSE_DIR/$COMPOSE_FILE" ]] || die "Compose file not found: $COMPOSE_DIR/$COMPOSE_FILE"

if docker compose version >/dev/null 2>&1; then
  COMPOSE_CMD=(docker compose)
elif command -v docker-compose >/dev/null 2>&1; then
  COMPOSE_CMD=(docker-compose)
else
  die "Docker Compose was not found."
fi

compose() {
  (cd -- "$COMPOSE_DIR" && "${COMPOSE_CMD[@]}" -f "$COMPOSE_DIR/$COMPOSE_FILE" "$@")
}

# These host directories correspond to ./data:/opt/data, ./workspace:/workspace,
# and ./secrets:/secrets:ro.
[[ -d "$COMPOSE_DIR/data" ]] || die "Expected bind-mount directory not found: $COMPOSE_DIR/data"
[[ -d "$COMPOSE_DIR/workspace" ]] || die "Expected bind-mount directory not found: $COMPOSE_DIR/workspace"
[[ -d "$COMPOSE_DIR/secrets" ]] || die "Expected bind-mount directory not found: $COMPOSE_DIR/secrets"
TIMESTAMP="$(date '+%Y%m%d_%H%M%S')_$$"
FINAL_NAME="hermes_docker_backup_${TIMESTAMP}.tar.gz"
TMP_DIR=""
RUNNING_CONTAINERS=()
WAS_RUNNING=0

restart_containers() {
  local id
  if (( WAS_RUNNING )); then
    log "Starting Hermes container(s) again..."
    for id in "${RUNNING_CONTAINERS[@]}"; do
      if ! docker start "$id" >/dev/null; then
        log "ERROR: Could not restart container $id. Start it manually with: docker start $id"
        return 1
      fi
    done
    WAS_RUNNING=0
  fi
  return 0
}

cleanup() {
  local status=$?
  trap - EXIT
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf -- "$TMP_DIR"
  fi
  if ! restart_containers; then
    status=1
  fi
  if (( status != 0 )); then
    log "Backup script exited with status $status."
  fi
  exit "$status"
}
trap cleanup EXIT

log "Starting Hermes Docker backup."

# Stop only containers that were running before the backup; cleanup restarts them on errors too.
RUNNING_IDS="$(compose ps -q "$COMPOSE_SERVICE")" || die "Could not query Compose service '$COMPOSE_SERVICE'."
if [[ -n "$RUNNING_IDS" ]]; then
  while IFS= read -r id; do
    [[ -n "$id" ]] && RUNNING_CONTAINERS+=("$id")
  done <<< "$RUNNING_IDS"
fi
if (( ${#RUNNING_CONTAINERS[@]} > 0 )); then
  WAS_RUNNING=1
  log "Stopping Compose service '$COMPOSE_SERVICE' for a consistent file backup."
  compose stop -t "$STOP_TIMEOUT" "$COMPOSE_SERVICE"
else
  log "Compose service '$COMPOSE_SERVICE' is not running; backing up its files as-is."
fi

TMP_DIR="$(mktemp -d "$BACKUP_DEST/.hermes-backup.XXXXXX")"
INCLUDE_PATHS=("$COMPOSE_FILE" data workspace secrets)
if [[ -f "$COMPOSE_DIR/.env" ]]; then
  INCLUDE_PATHS+=(.env)
fi

# Record the exact running image reference and immutable image ID for later restore planning.
IMAGE_INFO="$TMP_DIR/docker-image.txt"
if (( ${#RUNNING_CONTAINERS[@]} > 0 )); then
  {
    printf 'image_reference: '
    docker inspect --format '{{.Config.Image}}' "${RUNNING_CONTAINERS[0]}"
    printf 'image_id: '
    docker inspect --format '{{.Image}}' "${RUNNING_CONTAINERS[0]}"
  } > "$IMAGE_INFO"
else
  printf 'Hermes container was not running when this backup began.\n' > "$IMAGE_INFO"
fi

log "Creating archive: $FINAL_NAME"
tar -czf "$TMP_DIR/archive.tar.gz" \
  -C "$COMPOSE_DIR" "${INCLUDE_PATHS[@]}" \
  -C "$TMP_DIR" docker-image.txt
mv -- "$TMP_DIR/archive.tar.gz" "$BACKUP_DEST/$FINAL_NAME"
chmod 600 "$BACKUP_DEST/$FINAL_NAME"

# Keep the newest KEEP archives; names begin with a sortable timestamp.
shopt -s nullglob
BACKUP_FILES=("$BACKUP_DEST"/hermes_docker_backup_*.tar.gz)
if (( ${#BACKUP_FILES[@]} > KEEP )); then
  mapfile -t BACKUP_FILES_SORTED < <(printf '%s\n' "${BACKUP_FILES[@]}" | sort -r)
  for ((i = KEEP; i < ${#BACKUP_FILES_SORTED[@]}; i++)); do
    rm -f -- "${BACKUP_FILES_SORTED[$i]}"
    log "Removed old backup: ${BACKUP_FILES_SORTED[$i]}"
  done
fi

# Bring back up only the containers that were running at the start.
restart_containers || exit 1
log "SUCCESS: $BACKUP_DEST/$FINAL_NAME"
log "Backups retained: $(find "$BACKUP_DEST" -maxdepth 1 -type f -name 'hermes_docker_backup_*.tar.gz' | wc -l | tr -d ' ')"
log "-----------------------------------------------"

