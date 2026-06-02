-- T4 Studios — PostgreSQL Initialization
-- Runs ONCE on first container start (docker-entrypoint-initdb.d)
-- Creates databases, roles, and grants

-- ── n8n database ─────────────────────────────────────────
-- n8n needs its own database (separate from t4studios app)
CREATE DATABASE n8n
  WITH OWNER = current_user
  ENCODING = 'UTF8'
  LC_COLLATE = 'en_US.utf8'
  LC_CTYPE = 'en_US.utf8'
  TEMPLATE = template0;

-- ── t4studios app database ───────────────────────────────
-- Main app database (created by POSTGRES_DB env var, extended here)

\c t4studios;

-- Enable useful extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";      -- UUID generation
CREATE EXTENSION IF NOT EXISTS "pg_trgm";         -- Fuzzy text search
CREATE EXTENSION IF NOT EXISTS "btree_gin";       -- GIN index support

-- ── Core schema ──────────────────────────────────────────

-- Brands table (8 isolated brands per canon)
CREATE TABLE IF NOT EXISTS brands (
  id          UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  slug        VARCHAR(50) UNIQUE NOT NULL,  -- 'dcsp', 'shotbypebbles', etc.
  name        VARCHAR(100) NOT NULL,
  owner       VARCHAR(100),
  created_at  TIMESTAMPTZ DEFAULT NOW(),
  updated_at  TIMESTAMPTZ DEFAULT NOW()
);

-- Seed the 8 brands (brand isolation — zero cross-work)
INSERT INTO brands (slug, name, owner) VALUES
  ('dcsp',            'Diamond Crew Sports Podcast', 'Hotta + Pebbles'),
  ('shotbypebbles',   'ShotByPebbles',               'Pebbles'),
  ('pebbles',         'Pebbles Channel',             'Pebbles'),
  ('t4filmz',         'T4Filmz',                     'Pebbles + Hotta'),
  ('t4soundz',        'T4Soundz',                    'Pebbles'),
  ('t4music',         'T4 Music',                    'Hotta'),
  ('faith-out-loud',  'Faith Out Loud',              'Pebbles + Hotta'),
  ('still-rolling',   'Still Rolling',               'Pebbles + Hotta')
ON CONFLICT (slug) DO NOTHING;

-- Content queue (cross-brand posting queue)
CREATE TABLE IF NOT EXISTS content_queue (
  id           UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  brand_id     UUID REFERENCES brands(id) ON DELETE CASCADE,
  title        TEXT NOT NULL,
  caption      TEXT,
  media_url    TEXT,
  platform     VARCHAR(50),          -- 'youtube', 'tiktok', 'instagram', etc.
  scheduled_at TIMESTAMPTZ,
  status       VARCHAR(20) DEFAULT 'pending'
                CHECK (status IN ('pending', 'posting', 'posted', 'failed', 'skipped')),
  blotato_id   VARCHAR(100),
  error_msg    TEXT,
  created_at   TIMESTAMPTZ DEFAULT NOW(),
  updated_at   TIMESTAMPTZ DEFAULT NOW()
);

-- Index for queue processing
CREATE INDEX IF NOT EXISTS idx_content_queue_scheduled
  ON content_queue (scheduled_at, status)
  WHERE status = 'pending';

CREATE INDEX IF NOT EXISTS idx_content_queue_brand
  ON content_queue (brand_id, status);

-- Analytics snapshots
CREATE TABLE IF NOT EXISTS analytics_snapshots (
  id           UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  brand_id     UUID REFERENCES brands(id) ON DELETE CASCADE,
  platform     VARCHAR(50) NOT NULL,
  metric       VARCHAR(100) NOT NULL,  -- 'views', 'subscribers', 'revenue', etc.
  value        NUMERIC,
  snapshot_at  TIMESTAMPTZ DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_analytics_brand_platform
  ON analytics_snapshots (brand_id, platform, snapshot_at DESC);

-- Lead capture (from Tally → Airtable → here)
CREATE TABLE IF NOT EXISTS leads (
  id           UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
  email        VARCHAR(255),
  name         VARCHAR(255),
  source       VARCHAR(100),          -- which form / page
  brand_id     UUID REFERENCES brands(id),
  status       VARCHAR(20) DEFAULT 'new'
                CHECK (status IN ('new', 'contacted', 'qualified', 'closed', 'dead')),
  notes        TEXT,
  created_at   TIMESTAMPTZ DEFAULT NOW(),
  updated_at   TIMESTAMPTZ DEFAULT NOW()
);

-- Updated_at trigger function
CREATE OR REPLACE FUNCTION update_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;

-- Apply trigger to all tables with updated_at
CREATE TRIGGER trg_brands_updated_at
  BEFORE UPDATE ON brands
  FOR EACH ROW EXECUTE FUNCTION update_updated_at();

CREATE TRIGGER trg_content_queue_updated_at
  BEFORE UPDATE ON content_queue
  FOR EACH ROW EXECUTE FUNCTION update_updated_at();

CREATE TRIGGER trg_leads_updated_at
  BEFORE UPDATE ON leads
  FOR EACH ROW EXECUTE FUNCTION update_updated_at();

-- ── Grants ───────────────────────────────────────────────
-- t4studios user already owns the db — no extra grants needed for single-user setup
-- Add read-only role for analytics access if needed later:
-- CREATE ROLE t4readonly WITH LOGIN PASSWORD '...' NOSUPERUSER;
-- GRANT SELECT ON ALL TABLES IN SCHEMA public TO t4readonly;
