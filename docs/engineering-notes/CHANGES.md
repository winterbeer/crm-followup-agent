# FollowUp Copilot — Changes

Append-only deploy log. Newest at the bottom. One line per behaviour change. If something breaks two weeks from now, look here first to see what shipped recently.

---

## 24 Jun 2026 — Memory Fix shipped (local)

**What changed (behaviour):**
- Sessions now resume. Closing the browser mid-day and reopening no longer wipes progress. Greetings ("hi", "hello", "start") show `"Continuing — N done, M to go"` instead of restarting at lead #1.
- Follow-up cadence enforced. A lead surfaces Day 1, then Day 3, Day 5, Day 7. Max 4 touches.
- Auto-junk after 4 unsuccessful touches with no model addressed. Auto-junked customers appear in the daily digest.
- Drop-out detection. Answers containing "ordered" / "placed order" / "payment received" → customer marked `ordered`. Answers containing "not interested" / "declined" / "mana kar diya" → `declined`. Both remove the customer from the queue permanently (until FR-7).
- Returning-customer recognition (FR-7). A previously closed customer (ordered / declined / auto_junked) who comes back with a new IndiaMART inquiry is reopened. The agent surfaces a "Returning customer alert" question naming prior status + prior product + today's new inquiry.
- Multi-inquiry handling. Same mobile with multiple inquiries (same day or different days) now stored individually. The agent question lists every open inquiry and asks which one the rep is updating.

**Files touched (all under `<project-folder>\`):**
- `followup-agent/csv_parser.py` — rewritten. Schema migration #002. CSV parser now also writes `rep_customers` (Loop A) and `rep_customer_inquiries` (Loop B). FR-7 reopen pass + `last_product` recompute appended.
- `followup-agent/csv_parser_queue.py` — **NEW**. Question-queue builder. Reads from `rep_customers` (lifecycle entity). Per-customer priority: FR-7 returning > multi-inquiry > follow-up touch > first-touch trigger.
- `followup-agent/csv_parser_legacy.py` — **NEW**. First-touch trigger classifier (lifted from old code, behaviour-preserved) + legacy queue builder for the rollback path. Both files split out of `csv_parser.py` to stay under the file-size limit; functionality identical to a single big file.
- `followup-agent/tools.py` — `save_response` extended: increments `touch_count`, logs `rep_touches`, matches inquiries to extracted model, flips `lifecycle_status` on drop-out, auto-junks at touch 4. `rep_responses` write remains sacrosanct (C-2): wrapped in a try around the rest so the answer log persists even if the memory-fix layer errors. `generate_digest` extended to count auto-junked customers.
- `followup-agent/agent.py` — `classify_input` routes greetings to a new `resume_node` if a session is in flight (FR-2). `resume_node` returns "Continuing — N done, M to go". Build_graph wires the new node + edge.
- `followup-agent/main.py` — `POST /chat` no longer force-resets state on "start"/"begin". Checks the LangGraph checkpointer for an active session first; if one exists, just passes the new message and lets `classify_input` route to resume.
- `MEMORY_FIX_PLAN.md` — plan + audit trail (§10).
- `MIGRATIONS.md` — **NEW** (this folder).
- `CHANGES.md` — **NEW** (this file).

**Feature flag:** `MEMORY_FIX_ENABLED` in `backend/.env`. Default `true`. Set to `false` and `docker compose up -d --build python-agent` to revert to pre-Memory-Fix behaviour. New tables remain populated but unused.

**Deploy ritual:**
1. `docker compose up -d --build python-agent`
2. Watch logs for `LangGraph agent ready`.
3. Upload today's 3 CSVs in `dashboard.html` and walk through 2 leads.
4. Close browser, reopen, re-upload same CSVs. The chat should say "Continuing — 2 done, X to go".
5. If anything misbehaves: set `MEMORY_FIX_ENABLED=false` in `backend/.env` → `docker compose up -d --build python-agent`. Behaviour reverts in ~60 seconds. File a one-line note here describing what went wrong.

**Known follow-ups (not blocking Friday deploy):**
- The `pri or_label` in the FR-7 returning-customer template currently says "previously closed" instead of naming the exact prior status (ordered / declined / auto_junked). A small enhancement — store prior status in `rep_customers.prior_status` next migration.
- Smoke test (`followup-agent/smoke_test.py`) is scoped for the next iteration.

---

## 25 Jun 2026 — Data Quality + Owner Report shipped (local)

**What changed (behaviour):**
- The rep can no longer slip past with "yes sent details". Each trigger declares its required fields; the agent asks one deterministic templated question per missing field, up to 3 follow-ups per lead.
- Every answer gets a `completeness_score` (0–10) on `rep_responses`. Surfaced in the 6 PM report and queryable for trend.
- 6 PM digest is now a numbers-first owner report: Pipeline / Money / Active Pipeline / Red Flags / Conversions / Week-so-far / Rep-today. Reads `rep_daily_board` view.

**Files touched (all under `<project-folder>\`):**
- `followup-agent/csv_parser.py` — Migration #003 SQL appended to `ensure_tables` (14 new columns + view). Now delegates Loop A/B/FR-7 to `csv_parser_ingest.py` (size-cap workaround).
- `followup-agent/csv_parser_ingest.py` — **NEW**. Loop A (customers upsert), Loop B (inquiries insert), FR-7 reopen pass, last_product recompute.
- `followup-agent/required_fields.py` — **NEW**. `REQUIRED_FIELDS` dict + `FOLLOWUP_QUESTIONS` templates + helpers (`missing_fields`, `compute_completeness_score`, `next_followup_question`). `MAX_FOLLOWUPS = 3`.
- `followup-agent/tools_quality.py` — **NEW**. Expanded LLM extraction prompt (14 fields), type-safe parsers (price/date/int), persistence helper, evaluator.
- `followup-agent/tools.py` — slimmer rewrite. `save_response` now takes `trigger`, calls the quality layer, returns `quality_followup` + `completeness_score` + `missing_fields`. `generate_digest` reads the daily board.
- `followup-agent/agent.py` — `MAX_FOLLOWUPS=3`. `answer_received_node` reads `result["quality_followup"]` before falling back to legacy `evaluate_answer`. Passes `trigger` to `save_response`.
- `followup-agent/summary_writer.py` — rewritten. Numbers-first owner report from `rep_daily_board`.
- `MIGRATIONS.md` — appended #003 entry.
- `DATA_QUALITY_PLAN.md` — **NEW**. Plan-before-code spec.

**Feature flag:** `DATA_QUALITY_ENABLED` in `backend/.env`. Default `true`. Set to `false` → reverts to Memory-Fix-only behaviour. New columns stay NULL on new rows but everything keeps working.

**Deploy ritual** (in order):
1. `docker compose up -d --build python-agent`
2. `docker compose exec python-agent python smoke_test.py` — expect `8/8 checks passed` (the existing smoke test still applies; quality layer is non-blocking).
3. Upload today's 3 CSVs in `dashboard.html`. Answer one lead with a vague reply ("yes sent details") and watch the agent ask "Which exact model — DY-1201, ZOJE HS, something else?". Provide the model. Watch it ask for price. Provide. Watch it ask for customer response. Provide. Confirm it then moves to the next lead.
4. Wait until 6:00 PM IST (or trigger the scheduler manually via `POST /save-summary`). Open `summaries/summary_YYYY-MM-DD.md` and read the owner report.

**If anything misbehaves:** set `DATA_QUALITY_ENABLED=false` in `backend/.env`, then `docker compose up -d --build python-agent`. Behaviour reverts in ~60 seconds. Log the issue here.

**Known follow-ups (not blocking):**
- Quote-aging buckets in the active-pipeline section (split by 0-2d / 3-7d / >7d) — listed in design but not in v1 report. Add when needed.
- Brand-mix vs inquiry-mix comparison in the weekly summary. Listed in design.
- Conversion lag by source — currently always "Indiamart"; bucket comes free once `lead_source` diversifies.

---

## 07 Jul 2026 — Summary/dashboard now generates at session end, not just 6 PM (local)

**Why:** Director dashboard (`summaries/dashboard.html` + `index.json`) only ever updated via the 6 PM / 10 AM cron. If the rep finished their queue at 11 AM, the dashboard stayed stale (or showed a prior day's numbers) until evening, which was the reason the dashboard wasn't being trusted/used — the team fell back to manually re-reading raw chats in Cowork instead.

**What changed (behaviour):**
- The moment the rep's queue empties (`generate_digest_node`), the full daily summary + dashboard files now generate immediately, instead of waiting for the 6 PM cron.
- Reuses the existing idempotent lock/status machinery in `scheduler.py` (`rep_digest.status`) — the 6 PM and 10 AM windows just see `status='complete'` afterward and skip. No duplicate writes, no new tables.
- The closing "All done for today!" chat message now reports what actually happened (`Dashboard + daily summary updated now.` / retry wording) instead of the old hardcoded "will be saved at 6:00 PM IST" line, which was inaccurate as soon as this shipped.

**Files touched (all under `<project-folder>\`):**
- `followup-agent/scheduler.py` — **NEW** `trigger_summary_now(target_date)`, a thin public wrapper around the existing private `_attempt_summary(date, window)`. Skips the 6pm-only "session still active" check by design, since this only fires once a session has already ended.
- `followup-agent/agent.py` — `generate_digest_node` calls `trigger_summary_now` right after `generate_digest.invoke`, wrapped in try/except (best-effort, same risk tolerance as the existing `write_chat_transcript` call above it — never blocks the session's closing message). Closing message copy now reflects the real summary_status.

**Deploy ritual:**
1. `docker compose up -d --build agent` — **required**, code is COPYed at build time, no volume mount (per this file's architecture notes).
2. Upload a day's CSVs, run a session to the end ("all done for today").
3. Immediately check `summaries/summary_YYYY-MM-DD.md` and `summaries/index.json` — should reflect today's session without waiting for 6 PM.
4. Confirm the 6 PM job still runs cleanly afterward (it should just log `[6pm] Digest ... already complete — no action`).

**Known follow-up (not blocking):** if a single date's queue is reopened and emptied more than 3 times in one day (uncommon — normally gated by `digest_generated` staying `True` for the rest of that checkpoint), each reopen consumes one of the 3 shared `attempt_count` retries also used by the 6 PM/10 AM cron. Not fixed here because the existing state machine already prevents same-checkpoint re-firing; only a genuinely new session on the same date would hit it.

---

## 08 Jul 2026 — 3-tier session cap + GLM fallback for Groq rate limits (local)

**Why:** Two problems diagnosed from the 07 Jul crash:
1. Groq `llama-3.1-8b-instant` hit its 6,000 TPM cap mid-session (11 consecutive 429s → unhandled `groq.RateLimitError` → session died at lead 63/84). No fallback existed.
2. Backlog of 94 leads due today (July 3–5 leads all piling up after the crash) — surfacing all 94 at once would make sessions unmanageable going forward.

**What changed (behaviour):**
- **GLM-4.5-Flash fallback:** when Groq returns 429 or non-JSON, extraction and free-text replies now silently retry against Zhipu's free GLM-4.5-Flash API (separate quota, separate account). Session that crashed on 07 Jul would have completed cleanly with this in place.
- **3-tier session queue:** leads are now split into three tiers before being handed to the rep.
  - **Tier 1 (uncapped):** today's fresh upload leads + director-flagged force-resurface items — always asked first, every session.
  - **Tier 2 (uncapped):** leads where the rep explicitly said "kal/tomorrow" — pinned to surface the next day to hold them accountable to the commitment.
  - **Tier 3 (capped at `MAX_QUEUE_SIZE=30`):** backlog follow-ups, sorted by most-recent export date first, then priority score (warm/quoted > high-value > specific model > overdue days).
- **`touch_committed` flag:** `rep_customers` gets a new boolean column. Set `TRUE` in `save_response` when a "kal/tomorrow" signal fires. Reset `FALSE` when the lead surfaces in the next session. No trail is ever lost — leads outside the cap stay in DB with `next_touch_date` unchanged and resurface the next session.
- **Priority scoring:** within the backlog cap, returning customers and warm leads (positive reply / price quoted) surface before cold follow-ups.

**Files touched (all under `<project-folder>\`):**
- `followup-agent/csv_parser.py` — Migration #005: `ALTER TABLE rep_customers ADD COLUMN IF NOT EXISTS touch_committed BOOLEAN DEFAULT FALSE`.
- `followup-agent/csv_parser_queue.py` — Full rewrite of `build_question_queue`: 3-tier assembly, `_priority_score()` helper, `MAX_QUEUE_SIZE` env var, `touch_committed` reset after Tier 2 surfaces, internal metadata keys stripped before return.
- `followup-agent/tools.py` — `save_response` now writes `touch_committed = next_day_signal` alongside the touch_count UPDATE. `call_glm_mini()` + `call_with_fallback()` added for extraction. GLM env vars (`GLM_API_KEY`, `GLM_API_BASE`, `GLM_MODEL`) read from environment.
- `followup-agent/agent.py` — `_glm_chat()` + `_free_text_with_fallback()` added for conversational replies. Groq → GLM → safe-fallback chain.
- `.env` — `MAX_QUEUE_SIZE=30`, `GLM_API_KEY`, `GLM_API_BASE`, `GLM_MODEL` added.

**Deploy ritual:**
1. `docker compose up -d --build agent` — already done (08 Jul 2026).
2. DB migration applied live: `ALTER TABLE rep_customers ADD COLUMN IF NOT EXISTS touch_committed BOOLEAN DEFAULT FALSE`.
3. Upload today's CSVs. Confirm the log line `Queue built — Tier1(fresh+flags):N  Tier2(committed):N  Tier3(backlog capped@30):N` appears in container logs.
4. Run a session past lead 30 — confirm it doesn't crash on Groq 429 (GLM takes over silently).

**Revert:** set `MAX_QUEUE_SIZE=999` in `.env` + `docker compose up -d --build agent` to remove the cap without touching code. GLM fallback is always-on (safe — it only fires on Groq failure).
