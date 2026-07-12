-- FollowUp Copilot — full reset.
-- Wipes every FollowUp Copilot table + LangGraph checkpoints. Schema untouched.
-- Run with:
--   docker compose exec postgres psql -U followup -d followup_agent -f /reset_data.sql
-- (Container must have this file mounted, OR copy it in first — see commands below.)
--
-- After this runs:
--   - 0 leads, 0 customers, 0 responses, 0 conversations, 0 digests
--   - All LangGraph checkpoint state cleared (no resume from old sessions)
--   - Re-upload today's CSVs and you start from scratch.

BEGIN;

-- Rep-tracking tables, in FK-safe order
TRUNCATE TABLE
  rep_touches,
  rep_customer_inquiries,
  rep_responses,
  rep_conversations,
  rep_digest,
  rep_customers,
  rep_leads
RESTART IDENTITY CASCADE;

-- LangGraph checkpoint tables. Table names vary slightly by version;
-- DROP IF EXISTS + truncate any that are present.
DO $$
DECLARE
  t TEXT;
BEGIN
  FOR t IN
    SELECT table_name FROM information_schema.tables
    WHERE table_schema = 'public'
      AND (table_name LIKE 'checkpoint%' OR table_name = 'writes' OR table_name = 'blobs')
  LOOP
    EXECUTE format('TRUNCATE TABLE %I RESTART IDENTITY CASCADE', t);
  END LOOP;
END $$;

COMMIT;

-- Sanity
SELECT 'rep_leads' AS table, COUNT(*) FROM rep_leads
UNION ALL SELECT 'rep_customers', COUNT(*) FROM rep_customers
UNION ALL SELECT 'rep_customer_inquiries', COUNT(*) FROM rep_customer_inquiries
UNION ALL SELECT 'rep_responses', COUNT(*) FROM rep_responses
UNION ALL SELECT 'rep_touches', COUNT(*) FROM rep_touches
UNION ALL SELECT 'rep_digest', COUNT(*) FROM rep_digest
UNION ALL SELECT 'rep_conversations', COUNT(*) FROM rep_conversations;
