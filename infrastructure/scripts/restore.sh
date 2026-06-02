#!/usr/bin/env bash
# ============================================================
# T4 Studios — restore.sh
# Restore PostgreSQL from a Cloudflare R2 backup
#
# Usage:
#   bash infrastructure/scripts/restore.sh --list
#   bash infrastructure/scripts/restore.sh --file t4-studios-daily-2026-06-01-02-00.sql.gz
#   bash infrastructure/scripts/restore.sh --latest
# ============================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()  { echo -e "${GREEN}[RESTORE $(date '+%Y-%m-%d %H:%M:%S')]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1" >&2; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")"
ENV_FILE="$PROJECT_DIR/.env"
BACKUP_DIR="/opt/t4-studios/backups"
LIST_MODE=false
LATEST_MODE=false
TARGET_FILE=""

# ── Parse args ──────────────────────────────────────────────
for arg in "$@"; do
  case $arg in
    --list)    LIST_MODE=true ;;
    --latest)  LATEST_MODE=true ;;
    --file)    shift; TARGET_FILE="$1" ;;
    *)         [[ -z "$TARGET_FILE" && "$arg" != --* ]] && TARGET_FILE="$arg" ;;
  esac
done

# ── Load env ────────────────────────────────────────────────
[[ -f "$ENV_FILE" ]] || err ".env not found at $ENV_FILE"
set -a; source "$ENV_FILE"; set +a

: "${POSTGRES_USER:?POSTGRES_USER not set}"
: "${POSTGRES_PASSWORD:?POSTGRES_PASSWORD not set}"
: "${POSTGRES_DB:?POSTGRES_DB not set}"
: "${R2_BUCKET:?R2_BUCKET not set}"
: "${R2_ENDPOINT:?R2_ENDPOINT not set}"
: "${R2_ACCESS_KEY:?R2_ACCESS_KEY not set}"
: "${R2_SECRET_KEY:?R2_SECRET_KEY not set}"

R2_LIST() {
  AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY" \
  AWS_SECRET_ACCESS_KEY="$R2_SECRET_KEY" \
  aws s3 ls "s3://${R2_BUCKET}/t4-studios/postgres/" \
    --endpoint-url "$R2_ENDPOINT" \
    | sort -r
}

# ── List mode ───────────────────────────────────────────────
if [[ "$LIST_MODE" == "true" ]]; then
  log "Available backups in R2 (newest first):"
  R2_LIST | head -20
  exit 0
fi

# ── Latest mode ─────────────────────────────────────────────
if [[ "$LATEST_MODE" == "true" ]]; then
  TARGET_FILE=$(R2_LIST | head -1 | awk '{print $4}' | xargs basename)
  [[ -n "$TARGET_FILE" ]] || err "No backups found in R2"
  log "Latest backup: $TARGET_FILE"
fi

[[ -n "$TARGET_FILE" ]] || err "No file specified. Use --list to see available backups, then --file <filename>"

# ── Confirmation ────────────────────────────────────────────
echo ""
echo -e "${RED}━━━ WARNING: DATABASE RESTORE ━━━${NC}"
echo -e "${RED}This will REPLACE the current database: $POSTGRES_DB${NC}"
echo -e "${RED}Backup file: $TARGET_FILE${NC}"
echo ""
read -rp "Type 'yes' to confirm restore: " CONFIRM
[[ "$CONFIRM" == "yes" ]] || { log "Restore cancelled"; exit 0; }

# ── Pre-restore backup ──────────────────────────────────────
log "Creating pre-restore backup first..."
bash "$SCRIPT_DIR/backup.sh" --pre-deploy || warn "Pre-restore backup failed — continuing anyway"

# ── Download from R2 ────────────────────────────────────────
mkdir -p "$BACKUP_DIR"
BACKUP_PATH="$BACKUP_DIR/$TARGET_FILE"

if [[ -f "$BACKUP_PATH" ]]; then
  log "Using cached local copy: $BACKUP_PATH"
else
  log "Downloading from R2..."
  AWS_ACCESS_KEY_ID="$R2_ACCESS_KEY" \
  AWS_SECRET_ACCESS_KEY="$R2_SECRET_KEY" \
  aws s3 cp "s3://${R2_BUCKET}/t4-studios/postgres/$TARGET_FILE" "$BACKUP_PATH" \
    --endpoint-url "$R2_ENDPOINT"
  log "Downloaded: $BACKUP_PATH"
fi

# ── Restore ─────────────────────────────────────────────────
log "Restoring to PostgreSQL database: $POSTGRES_DB"
log "This may take a few minutes..."

gunzip -c "$BACKUP_PATH" | \
  docker exec -i t4studios-postgres \
    psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" --quiet

log "Restore complete"

# ── Verify ──────────────────────────────────────────────────
log "Verifying database..."
TABLE_COUNT=$(
  docker exec t4studios-postgres \
    psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -t -c \
    "SELECT count(*) FROM information_schema.tables WHERE table_schema='public';" \
  | tr -d ' '
)
log "Tables in public schema: $TABLE_COUNT"

echo ""
echo -e "${GREEN}━━━ RESTORE COMPLETE ━━━${NC}"
echo -e "${GREEN}  Database: $POSTGRES_DB${NC}"
echo -e "${GREEN}  From:     $TARGET_FILE${NC}"
echo -e "${GREEN}  Tables:   $TABLE_COUNT${NC}"
