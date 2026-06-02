#!/usr/bin/env bash
# ============================================================
# T4 Studios — backup.sh
# PostgreSQL backup → Cloudflare R2
#
# Usage:
#   bash infrastructure/scripts/backup.sh              # standard backup
#   bash infrastructure/scripts/backup.sh --pre-deploy  # labeled pre-deploy
#   bash infrastructure/scripts/backup.sh --restore     # list + restore mode
# ============================================================

set -euo pipefail

# ── Colors ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GREEN}[BACKUP $(date '+%Y-%m-%d %H:%M:%S')]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")"
ENV_FILE="$PROJECT_DIR/.env"
BACKUP_DIR="/opt/t4-studios/backups"
LABEL="daily"

# ── Parse args ──────────────────────────────────────────────
for arg in "$@"; do
  case $arg in
    --pre-deploy) LABEL="pre-deploy" ;;
    --restore)    RESTORE_MODE=true ;;
    *) ;;
  esac
done
RESTORE_MODE=${RESTORE_MODE:-false}

# ── Load env ────────────────────────────────────────────────
[[ -f "$ENV_FILE" ]] || err ".env not found at $ENV_FILE"
set -a; source "$ENV_FILE"; set +a

# Required vars
: "${POSTGRES_USER:?POSTGRES_USER not set in .env}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD not set in .env}"
: "${POSTGRES_DB:?POSTGRES_DB not set in .env}"
: "${R2_BUCKET:?R2_BUCKET not set in .env}"
: "${R2_ENDPOINT:?R2_ENDPOINT not set in .env (e.g. https://<id>.r2.cloudflarestorage.com)}"
: "${R2_ACCESS_KEY:?R2_ACCESS_KEY not set in .env}"
: "${R2_SECRET_KEY:?R2_SECRET_KEY not set in .env}"

mkdir -p "$BACKUP_DIR"

# ── Restore mode ────────────────────────────────────────────
if [[ "$RESTORE_MODE" == "true" ]]; then
  log "=== RESTORE MODE ==="
  log "Listing available backups in R2..."

  AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY" \
  AWS_SECRET_ACCESS_KEY="$R2_SECRET_KEY" \
  aws s3 ls "s3://${R2_BUCKET}/t4-studios/postgres/" \
    --endpoint-url "$R2_ENDPOINT" \
    --no-sign-request 2>/dev/null \
    | sort -r \
    | head -20 \
    || err "Could not list R2 backups. Check R2 credentials."

  echo ""
  echo "To restore a specific backup:"
  echo "  bash $0 --restore-file t4-studios-daily-2026-06-01-02-00.sql.gz"
  exit 0
fi

if [[ -n "${RESTORE_FILE:-}" ]]; then
  BACKUP_PATH="$BACKUP_DIR/$RESTORE_FILE"
  log "Downloading backup from R2: $RESTORE_FILE"

  AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY" \
  AWS_SECRET_ACCESS_KEY="$R2_SECRET_KEY" \
  aws s3 cp "s3://${R2_BUCKET}/t4-studios/postgres/$RESTORE_FILE" "$BACKUP_PATH" \
    --endpoint-url "$R2_ENDPOINT"

  log "Restoring to PostgreSQL..."
  gunzip -c "$BACKUP_PATH" | docker exec -i t4studios-postgres \
    psql -U "$POSTGRES_USER" -d "$POSTGRES_DB"
  log "Restore complete"
  exit 0
fi

# ── Backup ──────────────────────────────────────────────────
TIMESTAMP=$(date '+%Y-%m-%d-%H-%M')
FILENAME="t4-studios-${LABEL}-${TIMESTAMP}.sql.gz"
BACKUP_PATH="$BACKUP_DIR/$FILENAME"

log "Starting PostgreSQL backup (label: $LABEL)"
log "Output: $BACKUP_PATH"

# Dump + compress
docker exec t4studios-postgres \
  pg_dump \
    -U "$POSTGRES_USER" \
    -d "$POSTGRES_DB" \
    --no-password \
    --clean \
    --if-exists \
    --verbose \
  | gzip > "$BACKUP_PATH"

# Verify the backup is not empty
BACKUP_SIZE=$(stat -c%s "$BACKUP_PATH" 2>/dev/null || stat -f%z "$BACKUP_PATH" 2>/dev/null || echo 0)
if [[ "$BACKUP_SIZE" -lt 100 ]]; then
  err "Backup file is too small ($BACKUP_SIZE bytes) — something went wrong"
fi

log "Backup size: $(du -sh "$BACKUP_PATH" | cut -f1)"

# ── Upload to Cloudflare R2 ──────────────────────────────────
log "Uploading to Cloudflare R2 bucket: $R2_BUCKET"

AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY" \
AWS_SECRET_ACCESS_KEY="$R2_SECRET_KEY" \
aws s3 cp "$BACKUP_PATH" "s3://${R2_BUCKET}/t4-studios/postgres/$FILENAME" \
  --endpoint-url "$R2_ENDPOINT" \
  --storage-class STANDARD

log "Upload complete: s3://$R2_BUCKET/t4-studios/postgres/$FILENAME"

# ── Verify upload ───────────────────────────────────────────
REMOTE_SIZE=$(
  AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY" \
  AWS_SECRET_ACCESS_KEY="$R2_SECRET_KEY" \
  aws s3 ls "s3://${R2_BUCKET}/t4-studios/postgres/$FILENAME" \
    --endpoint-url "$R2_ENDPOINT" \
    | awk '{print $3}'
)

if [[ "$REMOTE_SIZE" -lt 100 ]]; then
  err "Remote file size too small ($REMOTE_SIZE bytes) — upload may have failed"
fi
log "Remote size verified: $REMOTE_SIZE bytes"

# ── Local retention: keep last 7 days ───────────────────────
find "$BACKUP_DIR" -name "t4-studios-*.sql.gz" -mtime +7 -delete 2>/dev/null || true
log "Old local backups pruned (older than 7 days)"

# ── Alert on completion ─────────────────────────────────────
if [[ -n "${HOTTA_IMESSAGE:-}" ]]; then
  # Use osascript if on Mac, otherwise just log
  if command -v osascript &>/dev/null; then
    osascript -e "tell application \"Messages\" to send \"T4 Studios backup OK: $FILENAME ($BACKUP_SIZE bytes)\" to buddy \"$HOTTA_IMESSAGE\"" 2>/dev/null || true
  fi
fi

log "Backup COMPLETE: $FILENAME"
