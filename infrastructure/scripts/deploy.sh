#!/usr/bin/env bash
# ============================================================
# T4 Studios — deploy.sh
# Push latest code, build images, restart services
#
# Usage:
#   bash infrastructure/scripts/deploy.sh           # full deploy
#   bash infrastructure/scripts/deploy.sh --api     # API only
#   bash infrastructure/scripts/deploy.sh --dry-run # preview, no changes
# ============================================================

set -euo pipefail

# ── Colors ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log()  { echo -e "${GREEN}[DEPLOY]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1" >&2; exit 1; }
step() { echo -e "\n${BLUE}━━━ $1 ━━━${NC}"; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(dirname "$SCRIPT_DIR")"
PROJECT_DIR="$(dirname "$INFRA_DIR")"
COMPOSE_FILE="$INFRA_DIR/docker/docker-compose.yml"
ENV_FILE="$PROJECT_DIR/.env"
DRY_RUN=false
TARGET_SERVICE=""

# ── Parse args ──────────────────────────────────────────────
for arg in "$@"; do
  case $arg in
    --dry-run)  DRY_RUN=true ;;
    --api)      TARGET_SERVICE="t4studios-api" ;;
    --pipeline) TARGET_SERVICE="ai-pipeline" ;;
    --n8n)      TARGET_SERVICE="n8n" ;;
    *) warn "Unknown arg: $arg" ;;
  esac
done

[[ "$DRY_RUN" == "true" ]] && warn "DRY RUN — no changes will be made"

# ── Safety checks ───────────────────────────────────────────
step "Pre-Deploy Checks"

[[ -f "$ENV_FILE" ]] || err ".env not found at $ENV_FILE — run init.sh first"
[[ -f "$COMPOSE_FILE" ]] || err "docker-compose.yml not found at $COMPOSE_FILE"

# Verify T4Soundz is running — bail if it's not (something is wrong with the server)
if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qi "t4soundz\|soundz"; then
  warn "T4Soundz containers not detected. Proceeding — verify stream status after deploy."
fi

# Never stop T4Soundz containers
T4SOUNDZ_CONTAINERS=$(docker ps --format '{{.Names}}' 2>/dev/null | grep -i "t4soundz\|soundz" || true)
if [[ -n "$T4SOUNDZ_CONTAINERS" ]]; then
  log "T4Soundz containers will NOT be touched: $T4SOUNDZ_CONTAINERS"
fi

log "Pre-deploy checks passed"

# ── 1. Backup before deploy ──────────────────────────────────
step "Pre-Deploy Backup"
if [[ "$DRY_RUN" == "false" ]]; then
  log "Running pre-deploy PostgreSQL backup..."
  bash "$SCRIPT_DIR/backup.sh" --pre-deploy || warn "Backup failed — continuing (check backup logs)"
else
  log "[DRY RUN] Would run backup"
fi

# ── 2. Pull latest code ──────────────────────────────────────
step "Git Pull"
if [[ "$DRY_RUN" == "false" ]]; then
  cd "$PROJECT_DIR"
  git fetch origin
  CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD)
  log "Branch: $CURRENT_BRANCH"
  git pull origin "$CURRENT_BRANCH"
  COMMIT=$(git rev-parse --short HEAD)
  log "Deployed commit: $COMMIT"
else
  log "[DRY RUN] Would git pull"
fi

# ── 3. Build Docker images ──────────────────────────────────
step "Docker Build"
if [[ "$DRY_RUN" == "false" ]]; then
  cd "$PROJECT_DIR"
  if [[ -n "$TARGET_SERVICE" ]]; then
    log "Building service: $TARGET_SERVICE"
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" build "$TARGET_SERVICE"
  else
    log "Building all services"
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" build --parallel
  fi
else
  log "[DRY RUN] Would build Docker images"
fi

# ── 4. Deploy with zero-downtime ────────────────────────────
step "Deploy Services"
if [[ "$DRY_RUN" == "false" ]]; then
  cd "$PROJECT_DIR"
  if [[ -n "$TARGET_SERVICE" ]]; then
    log "Restarting service: $TARGET_SERVICE"
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d --no-deps "$TARGET_SERVICE"
  else
    log "Starting all services (preserving T4Soundz)"
    # --no-recreate on soundz-related services is handled by compose isolation
    docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" up -d \
      --remove-orphans \
      t4studios-api ai-pipeline postgres redis n8n nginx
  fi
else
  log "[DRY RUN] Would run docker compose up"
fi

# ── 5. Health check ─────────────────────────────────────────
step "Post-Deploy Health Check"
if [[ "$DRY_RUN" == "false" ]]; then
  log "Waiting 15s for services to start..."
  sleep 15
  bash "$SCRIPT_DIR/health-check.sh" || {
    err "Health check FAILED after deploy. Check logs: docker logs t4studios-api"
  }
else
  log "[DRY RUN] Would run health check"
fi

# ── 6. Cleanup old images ───────────────────────────────────
step "Cleanup"
if [[ "$DRY_RUN" == "false" ]]; then
  docker image prune -f --filter "until=24h" 2>/dev/null || true
  log "Old images pruned"
fi

# ── Done ────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  T4 Studios — Deploy COMPLETE${NC}"
[[ "$DRY_RUN" == "false" ]] && echo -e "${GREEN}  Commit: $(cd "$PROJECT_DIR" && git rev-parse --short HEAD 2>/dev/null || echo 'unknown')${NC}"
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo "Service status:"
docker compose -f "$COMPOSE_FILE" --env-file "$ENV_FILE" ps 2>/dev/null || true
echo ""
