-- =====================================================
-- Unified TG Service - Complete Database Schema
-- =====================================================
-- This file consolidates all migrations into a single
-- database initialization script for easy deployment
-- =====================================================

-- Extensions
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";
CREATE EXTENSION IF NOT EXISTS "pgcrypto";

-- =====================================================
-- SCHEMAS
-- =====================================================

CREATE SCHEMA IF NOT EXISTS core;
CREATE SCHEMA IF NOT EXISTS billing;
CREATE SCHEMA IF NOT EXISTS analytics;
CREATE SCHEMA IF NOT EXISTS telegram;

-- =====================================================
-- CORE SCHEMA TABLES
-- =====================================================

-- Telegram Users
CREATE TABLE IF NOT EXISTS core.tg_users (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    tg_id BIGINT NOT NULL UNIQUE,
    username VARCHAR(255),
    first_name VARCHAR(255),
    last_name VARCHAR(255),
    language_code VARCHAR(10),
    is_premium BOOLEAN DEFAULT FALSE,
    is_bot BOOLEAN DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Telegram Chats
CREATE TABLE IF NOT EXISTS core.tg_chats (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    tg_id BIGINT NOT NULL UNIQUE,
    chat_type VARCHAR(50) NOT NULL, -- 'private', 'group', 'supergroup', 'channel'
    title VARCHAR(255),
    username VARCHAR(255),
    description TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Tasks
CREATE TABLE IF NOT EXISTS core.tasks (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    idempotency_key VARCHAR(255) NOT NULL UNIQUE,
    user_tg_id BIGINT, -- Nullable as per migration 20241224010006
    chat_tg_id BIGINT NOT NULL,
    message_id INTEGER,
    
    status VARCHAR(50) NOT NULL DEFAULT 'queued', -- queued, running, awaiting_send, done, failed, timeout
    task_type VARCHAR(100) NOT NULL, -- 'solve_problem', 'explain_concept', etc.
    content TEXT NOT NULL,
    metadata JSONB DEFAULT '{}',
    
    -- External references
    external_task_id UUID,
    stream_entry_id VARCHAR(255), -- Redis Streams reference
    
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    completed_at TIMESTAMPTZ,
    
    CONSTRAINT tasks_status_check CHECK (status IN ('queued', 'running', 'awaiting_send', 'done', 'failed', 'timeout'))
);

-- Task Results
CREATE TABLE IF NOT EXISTS core.task_results (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    task_id UUID NOT NULL REFERENCES core.tasks(id) ON DELETE CASCADE,
    
    result_type VARCHAR(100) NOT NULL, -- 'text', 'latex', 'image', 'error'
    content TEXT,
    metadata JSONB DEFAULT '{}',
    
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- User Settings
CREATE TABLE IF NOT EXISTS core.users_settings (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_tg_id BIGINT NOT NULL UNIQUE, -- References tg_users.tg_id but no FK constraint
    language_code VARCHAR(10) DEFAULT 'en',
    timezone VARCHAR(50) DEFAULT 'UTC',
    notifications_enabled BOOLEAN DEFAULT true,
    
    -- Premium features
    premium BOOLEAN DEFAULT false,
    ads_disabled BOOLEAN DEFAULT false, 
    premium_expires_at TIMESTAMPTZ NULL,
    
    -- Privacy settings
    do_not_track BOOLEAN DEFAULT false,
    
    -- Timestamps
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- =====================================================
-- BILLING SCHEMA TABLES
-- =====================================================

-- Create enum for purchase status
DO $$ BEGIN
    CREATE TYPE billing.purchase_status AS ENUM (
        'pending',
        'succeeded', 
        'failed',
        'refunded',
        'canceled'
    );
EXCEPTION
    WHEN duplicate_object THEN null;
END $$;

-- Purchases
CREATE TABLE IF NOT EXISTS billing.purchases (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_tg_id BIGINT NOT NULL,
    
    provider TEXT NOT NULL, -- 'telegram_stars', 'yookassa', 'stripe', etc.
    external_id TEXT NOT NULL, -- Provider's transaction ID
    
    product_type TEXT NOT NULL, -- 'premium_month', 'premium_year', 'remove_ads', etc.
    amount_cents INTEGER NOT NULL,
    currency TEXT NOT NULL DEFAULT 'RUB',
    
    status billing.purchase_status NOT NULL DEFAULT 'pending',
    
    metadata JSONB DEFAULT '{}',
    webhook_received_at TIMESTAMP WITH TIME ZONE NULL,
    
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    completed_at TIMESTAMPTZ,
    
    -- Prevent duplicate payments from same external source
    CONSTRAINT purchases_external_id_unique 
        UNIQUE (provider, external_id),
    
    -- Ensure valid amounts
    CONSTRAINT purchases_amount_positive
        CHECK (amount_cents > 0)
);

-- =====================================================
-- ANALYTICS SCHEMA TABLES
-- =====================================================

-- Events
CREATE TABLE IF NOT EXISTS analytics.events (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    user_tg_id BIGINT,
    
    event_type VARCHAR(100) NOT NULL, -- 'viewer_open', 'impression', 'click', 'reward_claim', etc.
    
    properties JSONB DEFAULT '{}',
    session_id UUID,
    
    -- Extended Telegram analytics fields
    telegram_data JSONB DEFAULT '{}',
    state_type VARCHAR(50),
    keyboard_button VARCHAR(100),
    flow_step VARCHAR(50),
    
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Feature Flags
CREATE TABLE IF NOT EXISTS analytics.feature_flags (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    flag_name VARCHAR(100) NOT NULL UNIQUE,
    
    is_enabled BOOLEAN NOT NULL DEFAULT FALSE,
    rollout_percentage INTEGER NOT NULL DEFAULT 0 CHECK (rollout_percentage >= 0 AND rollout_percentage <= 100),
    
    metadata JSONB DEFAULT '{}',
    
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- A/B Test Experiments
CREATE TABLE IF NOT EXISTS analytics.ab_experiments (
    experiment_id VARCHAR(50) PRIMARY KEY,
    name VARCHAR(100) NOT NULL,
    description TEXT,
    variants JSONB NOT NULL,
    allocation_percent JSONB NOT NULL, -- {"control": 50, "variant_a": 25, "variant_b": 25}
    start_date TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    end_date TIMESTAMPTZ,
    is_active BOOLEAN DEFAULT true,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- A/B Test Assignments
CREATE TABLE IF NOT EXISTS analytics.ab_assignments (
    user_tg_id BIGINT NOT NULL,
    experiment_id VARCHAR(50) NOT NULL,
    variant VARCHAR(50) NOT NULL,
    assigned_at TIMESTAMPTZ DEFAULT NOW(),
    PRIMARY KEY (user_tg_id, experiment_id),
    FOREIGN KEY (experiment_id) REFERENCES analytics.ab_experiments(experiment_id)
);

-- =====================================================
-- TELEGRAM SCHEMA TABLES
-- =====================================================

-- User States for State Management
CREATE TABLE IF NOT EXISTS telegram.user_states (
    user_id BIGINT PRIMARY KEY,
    state_type VARCHAR(50) NOT NULL,
    state_data JSONB DEFAULT '{}',
    current_task_id UUID,
    session_id UUID DEFAULT gen_random_uuid(),
    created_at TIMESTAMPTZ DEFAULT NOW(),
    updated_at TIMESTAMPTZ DEFAULT NOW(),
    expires_at TIMESTAMPTZ NOT NULL DEFAULT NOW() + INTERVAL '30 minutes'
);

-- Message History for Context
CREATE TABLE IF NOT EXISTS telegram.message_history (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id BIGINT NOT NULL,
    message_id INTEGER,
    chat_id BIGINT NOT NULL,
    message_type VARCHAR(20) NOT NULL CHECK (message_type IN ('text', 'photo', 'document', 'command', 'callback')),
    content TEXT,
    media_file_id VARCHAR(255),
    state_context JSONB DEFAULT '{}',
    session_id UUID,
    created_at TIMESTAMPTZ DEFAULT NOW()
);

-- =====================================================
-- INDEXES
-- =====================================================

-- Core Tables Indexes
CREATE INDEX IF NOT EXISTS idx_tg_users_tg_id ON core.tg_users (tg_id);
CREATE INDEX IF NOT EXISTS idx_tg_chats_tg_id ON core.tg_chats (tg_id);

CREATE INDEX IF NOT EXISTS idx_tasks_status_created ON core.tasks (status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_tasks_user_tg_id_created ON core.tasks (user_tg_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_tasks_idempotency_key ON core.tasks (idempotency_key);
CREATE INDEX IF NOT EXISTS idx_tasks_external_task_id ON core.tasks (external_task_id) WHERE external_task_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_tasks_stream_entry_id ON core.tasks(stream_entry_id) WHERE stream_entry_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_task_results_task_id ON core.task_results (task_id);

CREATE INDEX IF NOT EXISTS idx_users_settings_user_tg_id ON core.users_settings(user_tg_id);
CREATE INDEX IF NOT EXISTS idx_users_settings_premium ON core.users_settings(premium) WHERE premium = true;

-- Billing Tables Indexes
CREATE INDEX IF NOT EXISTS idx_purchases_user_tg_id ON billing.purchases (user_tg_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_purchases_external_id ON billing.purchases (provider, external_id);
CREATE INDEX IF NOT EXISTS idx_purchases_status ON billing.purchases(status);
CREATE INDEX IF NOT EXISTS idx_purchases_created_at ON billing.purchases(created_at DESC);
CREATE INDEX IF NOT EXISTS idx_purchases_provider ON billing.purchases(provider);
CREATE INDEX IF NOT EXISTS idx_purchases_product_type ON billing.purchases(product_type);
CREATE INDEX IF NOT EXISTS idx_purchases_external_lookup ON billing.purchases(provider, external_id);

-- Analytics Tables Indexes
CREATE INDEX IF NOT EXISTS idx_events_user_tg_id_created ON analytics.events (user_tg_id, created_at DESC) WHERE user_tg_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_events_type_created ON analytics.events (event_type, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_analytics_events_session ON analytics.events(session_id) WHERE session_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_analytics_events_state_type ON analytics.events(state_type) WHERE state_type IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_analytics_events_keyboard ON analytics.events(keyboard_button) WHERE keyboard_button IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_feature_flags_name ON analytics.feature_flags (flag_name);
CREATE INDEX IF NOT EXISTS idx_ab_assignments_user_experiment ON analytics.ab_assignments (user_tg_id, experiment_id);

-- Telegram Tables Indexes
CREATE INDEX IF NOT EXISTS idx_user_states_expires ON telegram.user_states(expires_at);
CREATE INDEX IF NOT EXISTS idx_user_states_type ON telegram.user_states(state_type);
CREATE INDEX IF NOT EXISTS idx_user_states_task ON telegram.user_states(current_task_id) WHERE current_task_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_message_history_user_id ON telegram.message_history(user_id);
CREATE INDEX IF NOT EXISTS idx_message_history_session ON telegram.message_history(session_id) WHERE session_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_message_history_created ON telegram.message_history(created_at);

-- =====================================================
-- FUNCTIONS AND TRIGGERS
-- =====================================================

CREATE OR REPLACE FUNCTION update_users_settings_updated_at()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ language 'plpgsql';

DROP TRIGGER IF EXISTS update_users_settings_updated_at_trigger ON core.users_settings;
CREATE TRIGGER update_users_settings_updated_at_trigger
    BEFORE UPDATE ON core.users_settings
    FOR EACH ROW EXECUTE FUNCTION update_users_settings_updated_at();

-- Updated_at trigger function for billing purchases
CREATE OR REPLACE FUNCTION billing.set_updated_at_column()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ language 'plpgsql';

DROP TRIGGER IF EXISTS update_purchases_updated_at ON billing.purchases;
CREATE TRIGGER update_purchases_updated_at
    BEFORE UPDATE ON billing.purchases
    FOR EACH ROW
    EXECUTE FUNCTION billing.set_updated_at_column();

-- Telegram state management functions
CREATE OR REPLACE FUNCTION telegram.cleanup_expired_states()
RETURNS INTEGER AS $$
DECLARE
    cleaned_count INTEGER;
BEGIN
    DELETE FROM telegram.user_states 
    WHERE expires_at < NOW();
    
    GET DIAGNOSTICS cleaned_count = ROW_COUNT;
    
    -- Log cleanup event
    INSERT INTO analytics.events (event_type, properties, created_at)
    VALUES ('system_cleanup', jsonb_build_object('cleaned_states', cleaned_count), NOW());
    
    RETURN cleaned_count;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION telegram.extend_user_state_ttl(p_user_id BIGINT, extension_minutes INTEGER DEFAULT 30)
RETURNS BOOLEAN AS $$
DECLARE
    updated_rows INTEGER;
BEGIN
    UPDATE telegram.user_states 
    SET expires_at = NOW() + (extension_minutes || ' minutes')::INTERVAL
    WHERE user_id = p_user_id AND expires_at > NOW();
    
    GET DIAGNOSTICS updated_rows = ROW_COUNT;
    
    RETURN updated_rows > 0;
END;
$$ LANGUAGE plpgsql;

CREATE OR REPLACE FUNCTION telegram.update_user_state_timestamp()
RETURNS TRIGGER AS $$
BEGIN
    NEW.updated_at = NOW();
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS tg_user_states_updated_at ON telegram.user_states;
CREATE TRIGGER tg_user_states_updated_at
    BEFORE UPDATE ON telegram.user_states
    FOR EACH ROW
    EXECUTE FUNCTION telegram.update_user_state_timestamp();

-- =====================================================
-- VIEWS
-- =====================================================

-- Active user states view
CREATE OR REPLACE VIEW telegram.active_user_states AS
SELECT 
    user_id,
    state_type,
    state_data,
    current_task_id,
    session_id,
    created_at,
    updated_at,
    expires_at,
    EXTRACT(EPOCH FROM (expires_at - NOW())) / 60 AS minutes_until_expiry
FROM telegram.user_states
WHERE expires_at > NOW()
ORDER BY updated_at DESC;

-- =====================================================
-- COMMENTS
-- =====================================================

COMMENT ON SCHEMA core IS 'Core application tables: users, chats, tasks, settings';
COMMENT ON SCHEMA billing IS 'Payment and subscription management';
COMMENT ON SCHEMA analytics IS 'Events, A/B tests, feature flags';
COMMENT ON SCHEMA telegram IS 'Telegram-specific state and message history';

COMMENT ON TABLE core.tasks IS 'Main tasks table with idempotency keys and Redis Streams integration';
COMMENT ON TABLE telegram.user_states IS 'User conversation states with TTL expiration';
COMMENT ON TABLE billing.purchases IS 'Payment transactions from multiple providers';
COMMENT ON TABLE analytics.events IS 'User interaction events for analytics and funnels';

COMMENT ON COLUMN core.tasks.idempotency_key IS 'Unique key to prevent duplicate task processing';
COMMENT ON COLUMN core.tasks.stream_entry_id IS 'Redis Streams entry ID for job tracking';
COMMENT ON COLUMN telegram.user_states.expires_at IS 'Automatic expiration for conversation state cleanup';
COMMENT ON COLUMN billing.purchases.external_id IS 'Provider transaction ID for reconciliation';

-- =====================================================
-- INITIAL DATA (Optional)
-- =====================================================

-- Insert default feature flags
INSERT INTO analytics.feature_flags (flag_name, is_enabled, rollout_percentage, metadata)
VALUES 
    ('premium_onboarding_v2', false, 0, '{"description": "New premium user onboarding flow"}'),
    ('enhanced_analytics', true, 100, '{"description": "Detailed user interaction tracking"}'),
    ('telegram_mini_app', false, 10, '{"description": "Telegram Mini App integration"}')
ON CONFLICT (flag_name) DO NOTHING;

-- Insert default A/B experiments
INSERT INTO analytics.ab_experiments (experiment_id, name, description, variants, allocation_percent, is_active)
VALUES 
    ('welcome_message_v1', 'Welcome Message Test', 'Test different welcome message variations', 
     '["control", "emoji_heavy", "minimal"]', 
     '{"control": 40, "emoji_heavy": 30, "minimal": 30}', true)
ON CONFLICT (experiment_id) DO NOTHING;

-- =====================================================
-- GRANTS (Uncomment for production deployment)
-- =====================================================

-- GRANT USAGE ON SCHEMA core TO "unified-tg-service";
-- GRANT USAGE ON SCHEMA billing TO "unified-tg-service";
-- GRANT USAGE ON SCHEMA analytics TO "unified-tg-service";
-- GRANT USAGE ON SCHEMA telegram TO "unified-tg-service";

-- GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA core TO "unified-tg-service";
-- GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA billing TO "unified-tg-service";
-- GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA analytics TO "unified-tg-service";
-- GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA telegram TO "unified-tg-service";

-- GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA core TO "unified-tg-service";
-- GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA billing TO "unified-tg-service";
-- GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA analytics TO "unified-tg-service";
-- GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA telegram TO "unified-tg-service";

-- GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA telegram TO "unified-tg-service";
-- GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA billing TO "unified-tg-service";

-- =====================================================
-- END OF SCHEMA
-- =====================================================