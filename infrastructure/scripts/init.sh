#!/usr/bin/env bash
# ============================================================
# T4 Studios — init.sh
# First-time setup on Hetzner server (87.99.131.39)
#
# Run ONCE on a fresh server. Idempotent — safe to re-run.
# Usage: bash infrastructure/scripts/init.sh
# ============================================================

set -euo pipefail

# ── Colors ──────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log()  { echo -e "${GREEN}[INIT]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
err()  { echo -e "${RED}[ERROR]${NC} $1" >&2; exit 1; }
step() { echo -e "\n${BLUE}━━━ $1 ━━━${NC}"; }

# ── Safety checks ───────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
  err "Run as root: sudo bash init.sh"
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INFRA_DIR="$(dirname "$SCRIPT_DIR")"
PROJECT_DIR="$(dirname "$INFRA_DIR")"

log "Script dir:  $SCRIPT_DIR"
log "Infra dir:   $INFRA_DIR"
log "Project dir: $PROJECT_DIR"

# ── 1. System update ────────────────────────────────────────
step "System Update"
apt-get update -qq
apt-get upgrade -y -qq
apt-get install -y -qq \
  curl \
  wget \
  git \
  jq \
  unzip \
  htop \
  ufw \
  fail2ban \
  logrotate \
  ca-certificates \
  gnupg \
  lsb-release
log "System packages installed"

# ── 2. Docker ───────────────────────────────────────────────
step "Docker Installation"
if command -v docker &>/dev/null; then
  warn "Docker already installed: $(docker --version)"
else
  curl -fsSL https://get.docker.com | sh
  systemctl enable docker
  systemctl start docker
  log "Docker installed: $(docker --version)"
fi

# Docker Compose plugin
if docker compose version &>/dev/null; then
  warn "Docker Compose already installed: $(docker compose version)"
else
  apt-get install -y -qq docker-compose-plugin
  log "Docker Compose installed: $(docker compose version)"
fi

# ── 3. Firewall ─────────────────────────────────────────────
step "Firewall (UFW)"
ufw --force reset
ufw default deny incoming
ufw default allow outgoing

# SSH (critical — before enabling)
ufw allow 22/tcp comment "SSH"

# T4 Studios services (public-facing via nginx)
ufw allow 80/tcp  comment "HTTP"
ufw allow 443/tcp comment "HTTPS"

# n8n (accessed directly — lock to your IP in production)
ufw allow 5678/tcp comment "n8n"

# T4 Studios API (behind nginx — localhost only in compose)
# Port 3000 is intentionally NOT opened — nginx proxies it

# ⚠️  T4Soundz ports — already running, preserve them
ufw allow 1935/tcp comment "T4Soundz RTMP - DO NOT TOUCH"
ufw allow 8080/tcp comment "T4Soundz HTTP - DO NOT TOUCH"

ufw --force enable
ufw status verbose
log "Firewall configured"

# ── 4. Fail2ban ─────────────────────────────────────────────
step "Fail2ban (SSH brute-force protection)"
systemctl enable fail2ban
systemctl start fail2ban
log "Fail2ban active"

# ── 5. Environment file ─────────────────────────────────────
step "Environment Configuration"
ENV_FILE="$PROJECT_DIR/.env"
ENV_EXAMPLE="$INFRA_DIR/.env.production.example"

if [[ -f "$ENV_FILE" ]]; then
  warn ".env already exists — not overwriting. Review $ENV_EXAMPLE for new variables."
else
  if [[ -f "$ENV_EXAMPLE" ]]; then
    cp "$ENV_EXAMPLE" "$ENV_FILE"
    warn "Copied .env.production.example → .env"
    warn "EDIT $ENV_FILE with real secrets before starting services."
  else
    warn "No .env.production.example found. Create .env manually."
  fi
fi

# ── 6. Directory structure ──────────────────────────────────
step "Directory Structure"
mkdir -p /opt/t4-studios/backups
mkdir -p /opt/t4-studios/logs
mkdir -p /opt/t4-studios/certs
chmod 750 /opt/t4-studios/backups   # backups are sensitive
log "Directories created at /opt/t4-studios/"

# ── 7. Backup cron ──────────────────────────────────────────
step "Backup Cron (Daily at 2AM)"
BACKUP_SCRIPT="$SCRIPT_DIR/backup.sh"
CRON_JOB="0 2 * * * bash $BACKUP_SCRIPT >> /opt/t4-studios/logs/backup.log 2>&1"

# Add only if not already present
if crontab -l 2>/dev/null | grep -qF "$BACKUP_SCRIPT"; then
  warn "Backup cron already installed"
else
  (crontab -l 2>/dev/null; echo "$CRON_JOB") | crontab -
  log "Backup cron installed: daily at 2AM"
fi

# ── 8. Health check cron ────────────────────────────────────
step "Health Check Cron (Every 5 minutes)"
HEALTH_SCRIPT="$SCRIPT_DIR/health-check.sh"
HEALTH_CRON="*/5 * * * * bash $HEALTH_SCRIPT >> /opt/t4-studios/logs/health.log 2>&1"

if crontab -l 2>/dev/null | grep -qF "$HEALTH_SCRIPT"; then
  warn "Health check cron already installed"
else
  (crontab -l 2>/dev/null; echo "$HEALTH_CRON") | crontab -
  log "Health check cron installed: every 5 minutes"
fi

# ── 9. Log rotation ─────────────────────────────────────────
step "Log Rotation"
cat > /etc/logrotate.d/t4-studios <<'LOGROTATE'
/opt/t4-studios/logs/*.log {
  daily
  rotate 14
  compress
  delaycompress
  missingok
  notifempty
  create 0640 root root
}
LOGROTATE
log "Log rotation configured (14-day retention)"

# ── 10. Verify T4Soundz is untouched ────────────────────────
step "T4Soundz Safety Check"
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qi "t4soundz\|soundz"; then
  log "T4Soundz containers found running — NOT TOUCHED"
else
  warn "No T4Soundz containers detected. Verify manually that stream is running."
fi

# ── Done ────────────────────────────────────────────────────
echo ""
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -e "${GREEN}  T4 Studios — Server Init COMPLETE${NC}"
echo -e "${GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo ""
echo "NEXT STEPS:"
echo "  1. Edit .env with real secrets: nano $PROJECT_DIR/.env"
echo "  2. Start services:              bash $SCRIPT_DIR/deploy.sh"
echo "  3. Verify health:               bash $SCRIPT_DIR/health-check.sh"
echo ""
