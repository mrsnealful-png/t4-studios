#!/usr/bin/env bash
# ============================================================
# T4 Studios — health-check.sh
# Monitor all services. Alert on failure.
#
# Usage:
#   bash infrastructure/scripts/health-check.sh         # full check
#   bash infrastructure/scripts/health-check.sh --quiet  # only log failures
# ============================================================

set -euo pipefail

# ── Colors ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S')
QUIET=false
FAILURES=()
WARNINGS=()

log()   { [[ "$QUIET" == "false" ]] && echo -e "${GREEN}[HEALTH $TIMESTAMP]${NC} $1"; }
warn()  { echo -e "${YELLOW}[WARN  $TIMESTAMP]${NC} $1"; WARNINGS+=("$1"); }
fail()  { echo -e "${RED}[FAIL  $TIMESTAMP]${NC} $1"; FAILURES+=("$1"); }
check() { [[ "$QUIET" == "false" ]] && echo -e "${BLUE}[CHECK]${NC} $1"; }

for arg in "$@"; do
  [[ "$arg" == "--quiet" ]] && QUIET=true
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$(dirname "$SCRIPT_DIR")")"
ENV_FILE="$PROJECT_DIR/.env"
[[ -f "$ENV_FILE" ]] && { set -a; source "$ENV_FILE"; set +a; }

# ── Helper: check HTTP endpoint ─────────────────────────────
check_http() {
  local name="$1"
  local url="$2"
  local expected="${3:-200}"
  local status

  status=$(curl -sf -o /dev/null -w "%{http_code}" --max-time 10 "$url" 2>/dev/null || echo "000")
  if [[ "$status" == "$expected" ]]; then
    log "$name HTTP $status OK ($url)"
  else
    fail "$name HTTP check FAILED — got $status, expected $expected ($url)"
  fi
}

# ── Helper: check Docker container ──────────────────────────
check_container() {
  local name="$1"
  local container="$2"
  local status

  if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -q "^${container}$"; then
    fail "Container $container NOT RUNNING"
    return
  fi

  status=$(docker inspect --format='{{.State.Health.Status}}' "$container" 2>/dev/null || echo "unknown")
  case "$status" in
    healthy)   log "$name container: healthy" ;;
    starting)  warn "$name container: still starting" ;;
    unhealthy) fail "$name container: UNHEALTHY" ;;
    unknown)   warn "$name container: running (no healthcheck defined)" ;;
    *)         warn "$name container: status=$status" ;;
  esac
}

# ── Helper: check disk space ────────────────────────────────
check_disk() {
  local path="$1"
  local threshold="${2:-85}"
  local usage

  usage=$(df -h "$path" 2>/dev/null | awk 'NR==2 {gsub(/%/,""); print $5}' || echo 0)
  if [[ "$usage" -gt "$threshold" ]]; then
    fail "Disk usage at $path is ${usage}% (threshold: ${threshold}%)"
  elif [[ "$usage" -gt $((threshold - 10)) ]]; then
    warn "Disk usage at $path is ${usage}% — approaching threshold"
  else
    log "Disk $path: ${usage}% used"
  fi
}

# ── 1. Core containers ──────────────────────────────────────
check "Docker containers"
check_container "PostgreSQL"     "t4studios-postgres"
check_container "Redis"          "t4studios-redis"
check_container "T4 Studios API" "t4studios-api"
check_container "AI Pipeline"    "t4studios-ai-pipeline"
check_container "n8n"            "n8n"
check_container "Nginx"          "t4studios-nginx"

# ── 2. T4Soundz — verify NOT broken (safety check) ─────────
check "T4Soundz safety"
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qi "soundz"; then
  log "T4Soundz containers running — stream intact"
else
  warn "T4Soundz containers not detected — verify stream status manually"
fi

# ── 3. HTTP endpoints ───────────────────────────────────────
check "HTTP endpoints"
check_http "T4 Studios API /health"  "http://localhost:3000/health"
check_http "Nginx"                   "http://localhost:80"
check_http "n8n"                     "http://localhost:5678"

# ── 4. Database connectivity ────────────────────────────────
check "PostgreSQL connectivity"
if docker exec t4studios-postgres pg_isready -U "${POSTGRES_USER:-t4studios}" -d "${POSTGRES_DB:-t4studios}" -q 2>/dev/null; then
  log "PostgreSQL: accepting connections"
else
  fail "PostgreSQL: NOT accepting connections"
fi

# ── 5. Redis connectivity ───────────────────────────────────
check "Redis connectivity"
if docker exec t4studios-redis redis-cli ping 2>/dev/null | grep -q "PONG"; then
  log "Redis: PONG OK"
else
  fail "Redis: PONG failed"
fi

# ── 6. Disk space ───────────────────────────────────────────
check "Disk space"
check_disk "/" 85
check_disk "/opt/t4-studios/backups" 90

# ── 7. Memory ───────────────────────────────────────────────
check "Memory"
if command -v free &>/dev/null; then
  MEM_USED=$(free | awk '/Mem:/ {printf "%.0f", $3/$2*100}')
  if [[ "$MEM_USED" -gt 90 ]]; then
    fail "Memory usage critical: ${MEM_USED}%"
  elif [[ "$MEM_USED" -gt 80 ]]; then
    warn "Memory usage high: ${MEM_USED}%"
  else
    log "Memory usage: ${MEM_USED}%"
  fi
fi

# ── 8. Alert if failures ────────────────────────────────────
if [[ ${#FAILURES[@]} -gt 0 ]]; then
  echo ""
  echo -e "${RED}━━━ HEALTH CHECK FAILED ━━━${NC}"
  for f in "${FAILURES[@]}"; do
    echo -e "${RED}  ✗ $f${NC}"
  done

  # Alert via iMessage (Hetzner runs Linux — skip osascript)
  ALERT_MSG="T4 Studios health FAILED at $TIMESTAMP: ${FAILURES[*]}"
  if [[ -n "${SLACK_WEBHOOK_URL:-}" ]]; then
    curl -sf -X POST "$SLACK_WEBHOOK_URL" \
      -H 'Content-Type: application/json' \
      -d "{\"text\":\"🚨 $ALERT_MSG\"}" 2>/dev/null || true
  fi

  # Log to file
  echo "[$TIMESTAMP] FAILURES: ${FAILURES[*]}" >> /opt/t4-studios/logs/health-failures.log

  exit 1
fi

if [[ ${#WARNINGS[@]} -gt 0 ]]; then
  echo ""
  echo -e "${YELLOW}━━━ HEALTH CHECK PASSED (with warnings) ━━━${NC}"
  for w in "${WARNINGS[@]}"; do
    echo -e "${YELLOW}  ⚠ $w${NC}"
  done
else
  echo ""
  echo -e "${GREEN}━━━ ALL CHECKS PASSED ━━━${NC}"
fi

exit 0
