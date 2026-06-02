# T4 Studios — Infrastructure

Docker-based deployment stack for Hetzner server (87.99.131.39).

## Structure

```
infrastructure/
  docker/
    docker-compose.yml        — All services (API, Postgres, Redis, n8n, Nginx)
    api.Dockerfile            — Node.js/Express backend
    ai-pipeline.Dockerfile    — Analysis engine (Node + FFmpeg)
    .dockerignore
  scripts/
    init.sh                   — First-time server setup (run once)
    deploy.sh                 — Push updates + restart services
    backup.sh                 — PostgreSQL → Cloudflare R2
    health-check.sh           — Monitor all services
    restore.sh                — Database recovery
  config/
    nginx.conf                — Reverse proxy
    proxy-params.conf         — Shared proxy headers
    postgres-init.sql         — Database + schema creation
    redis.conf                — Redis tuning
  .github/workflows/
    deploy.yml                — CI/CD: push to main → deploy
    test.yml                  — Run tests on PR + push
  .env.production.example     — Copy to .env, fill secrets
  .env.development.example    — Copy to .env.development for local dev
```

## Services

| Service | Port | Notes |
|---|---|---|
| t4studios-api | 3000 (internal) | Node.js/Express — behind Nginx |
| ai-pipeline | internal only | Node + FFmpeg analysis engine |
| postgres | 5432 (localhost) | Primary DB — never exposed to internet |
| redis | 6379 (localhost) | Cache + WebSocket state |
| n8n | 5678 | Workflow automation (existing) |
| nginx | 80/443 | Reverse proxy |

**T4Soundz ports 1935 + 8080 are never defined here. That stack runs separately.**

## First-Time Setup

```bash
# 1. SSH into Hetzner
ssh root@87.99.131.39

# 2. Clone repo
git clone https://github.com/mrsnealful-png/t4-studios.git /opt/t4-studios
cd /opt/t4-studios

# 3. Run server init (installs Docker, UFW, crons)
bash infrastructure/scripts/init.sh

# 4. Set secrets
cp infrastructure/.env.production.example .env
nano .env   # fill every REPLACE_WITH_* value

# 5. Start services
bash infrastructure/scripts/deploy.sh

# 6. Verify
bash infrastructure/scripts/health-check.sh
```

## Deploy Updates

```bash
# Full deploy
bash infrastructure/scripts/deploy.sh

# Single service only
bash infrastructure/scripts/deploy.sh --api
bash infrastructure/scripts/deploy.sh --pipeline

# Preview without changes
bash infrastructure/scripts/deploy.sh --dry-run
```

## Backups

```bash
# Manual backup
bash infrastructure/scripts/backup.sh

# List available backups
bash infrastructure/scripts/restore.sh --list

# Restore latest
bash infrastructure/scripts/restore.sh --latest

# Restore specific file
bash infrastructure/scripts/restore.sh --file t4-studios-daily-2026-06-01-02-00.sql.gz
```

Backups run automatically at 2AM daily (installed by init.sh).
Stored in Cloudflare R2 (`R2_BUCKET` in .env).
Local copies retained for 7 days at `/opt/t4-studios/backups/`.

## GitHub Actions

Set these secrets in GitHub repo settings (Settings → Secrets → Actions):

| Secret | Value |
|---|---|
| `HETZNER_IP` | 87.99.131.39 |
| `HETZNER_SSH_KEY` | Private SSH key (Pebbles to provide) |
| `SLACK_WEBHOOK_URL` | Optional — alerts on deploy |

On push to `main`: tests → build images → push to GHCR → deploy to Hetzner.

## Safety Rules

- Never touch T4Soundz ports (1935, 8080)
- deploy.sh only restarts: t4studios-api, ai-pipeline, postgres, redis, nginx
- Backup runs before every deploy
- Health check runs after every deploy — rolls back on failure alert
- All secrets in `.env` only — never in code
