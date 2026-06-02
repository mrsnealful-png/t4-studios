# T4 Studios API — Node.js/Express Backend
# Multi-stage build: keeps image lean for production

# ─── Stage 1: Dependencies ───────────────────────────────
FROM node:20-alpine AS deps

WORKDIR /app

# Copy package files only (layer cache — only re-runs if deps change)
COPY apps/api/package*.json ./

RUN npm ci --only=production && npm cache clean --force

# ─── Stage 2: Build ──────────────────────────────────────
FROM node:20-alpine AS build

WORKDIR /app

COPY apps/api/package*.json ./
RUN npm ci

COPY apps/api/ ./

# Run build if a build script exists (TypeScript compile, etc.)
RUN if [ -f "tsconfig.json" ]; then npm run build 2>/dev/null || true; fi

# ─── Stage 3: Production ─────────────────────────────────
FROM node:20-alpine AS production

# Security: run as non-root
RUN addgroup -g 1001 -S t4studios && \
    adduser -S t4studios -u 1001 -G t4studios

WORKDIR /app

# Copy only production dependencies + built code
COPY --from=deps --chown=t4studios:t4studios /app/node_modules ./node_modules
COPY --from=build --chown=t4studios:t4studios /app/ ./

# Health check — /health endpoint must exist in the API
HEALTHCHECK --interval=30s --timeout=10s --start-period=30s --retries=3 \
  CMD curl -f http://localhost:3000/health || exit 1

USER t4studios

EXPOSE 3000

ENV NODE_ENV=production

CMD ["node", "src/index.js"]
