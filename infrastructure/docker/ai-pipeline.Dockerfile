# T4 Studios AI Pipeline — Analysis Engine
# Node.js + FFmpeg for video processing + content analysis
# Multi-stage build for lean production image

# ─── Stage 1: FFmpeg base ────────────────────────────────
FROM node:20-alpine AS ffmpeg-base

# Install FFmpeg + required system libs
RUN apk add --no-cache \
    ffmpeg \
    ffmpeg-libs \
    python3 \
    py3-pip \
    curl \
    bash \
    && rm -rf /var/cache/apk/*

# ─── Stage 2: Dependencies ───────────────────────────────
FROM ffmpeg-base AS deps

WORKDIR /app

COPY apps/ai-pipeline/package*.json ./
RUN npm ci --only=production && npm cache clean --force

# ─── Stage 3: Build ──────────────────────────────────────
FROM ffmpeg-base AS build

WORKDIR /app

COPY apps/ai-pipeline/package*.json ./
RUN npm ci

COPY apps/ai-pipeline/ ./

RUN if [ -f "tsconfig.json" ]; then npm run build 2>/dev/null || true; fi

# ─── Stage 4: Production ─────────────────────────────────
FROM ffmpeg-base AS production

# Security: non-root user
RUN addgroup -g 1001 -S t4pipeline && \
    adduser -S t4pipeline -u 1001 -G t4pipeline

WORKDIR /app

# Temp directory for video processing (writable by service user)
RUN mkdir -p /tmp/t4-pipeline && chown t4pipeline:t4pipeline /tmp/t4-pipeline

COPY --from=deps --chown=t4pipeline:t4pipeline /app/node_modules ./node_modules
COPY --from=build --chown=t4pipeline:t4pipeline /app/ ./

# Verify FFmpeg is present
RUN ffmpeg -version > /dev/null 2>&1 && echo "FFmpeg OK"

USER t4pipeline

ENV NODE_ENV=production
ENV FFMPEG_PATH=/usr/bin/ffmpeg
ENV TEMP_DIR=/tmp/t4-pipeline

CMD ["node", "src/index.js"]
