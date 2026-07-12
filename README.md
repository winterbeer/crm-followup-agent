# FollowUp Copilot

An agentic accountability assistant that cross-checks a field sales rep's daily CRM
activity against what they actually did, and asks the specific follow-up question a
manager would ask — every day, for every lead.

## The problem

CRM activity logging is unreliable in a way that's hard to catch by just reading the
CRM: statuses get marked prematurely (a lead flagged "Win" that never actually
converted), and activity notes are consistently vague ("sent details", "customer not
responding") with no specifics — which machine was quoted, how many call attempts,
what the actual blocker is. Manual report review by management misses this because
the notes *look* complete even when they aren't, and nobody has time to
cross-question every lead, every day.

## The approach

FollowUp Copilot is a LangGraph ReAct agent that reads each day's CRM export,
identifies gaps and vague entries using a fixed trigger → question mapping, and has a
short structured conversation with the rep — one question per lead, naming the lead
and city, never generic. Answers are extracted into structured fields (machine
quoted, call attempts, next step) and written to Postgres, which is also where the
agent's memory lives: a lead that's still unresolved after two days resurfaces
automatically, a "kal/tomorrow" commitment is tracked and never silently dropped, and
a high-value lead marked "junk" gets flagged for a second look before it's accepted.
At the end of each session (or at a scheduled time) the agent generates a structured
digest for management — counts, models quoted, junk reasons — instead of a wall of
raw chat transcript.

## Architecture

```
Browser (dashboard.html / chat.html)
    │  REST (HTTP)
    ▼
Node.js Express — thin proxy/router only, no business logic
    ├── POST /api/rep/upload-export   → forwards CSV contents to the agent
    ├── POST /api/rep/chat            → proxies to the Python agent
    ├── POST /api/rep/save-summary    → triggers an on-demand summary
    ├── GET  /api/rep/summary/:date   → serves a saved summary .md
    └── GET  /api/health              → liveness check
    │  HTTP (internal)
    ▼
Python FastAPI agent (LangGraph ReAct loop)
    ├── POST /chat            → agent turn: classify → answer/queue/digest → respond
    ├── POST /parse-exports   → parse CSVs, load Postgres, build the question queue
    ├── POST /save-summary    → generate the daily management digest
    ├── GET  /health          → liveness check
    └── APScheduler           → fires the same digest generation on a daily cron
    │  psycopg2 / psycopg
    ▼
Postgres
    ├── rep_leads                — parsed daily CRM exports
    ├── rep_customers             — cross-day lifecycle state (the agent's memory)
    ├── rep_customer_inquiries    — per-inquiry tracking when one lead has 2+ asks
    ├── rep_responses             — the rep's answers, plus LLM-extracted fields
    ├── rep_digest                 — daily structured management summary
    ├── rep_conversations          — full message-by-message log (for the digest)
    └── rep_agent_traces           — per-turn behavioural flags, feeds the eval harness
```

Daily summary files (`summary_YYYY-MM-DD.md`) are written to a mounted `summaries/`
directory so management can read them directly off disk without hitting the API.

## Tech stack

- **Node.js / Express** — static file serving + a thin proxy layer (no business logic)
- **Python / FastAPI** — the actual agent service
- **LangGraph** — ReAct-style agent graph with a Postgres-backed checkpointer
- **Postgres** — both the LangGraph checkpoint store and the application's own tables
- **Groq (Qwen3-32B)** — primary LLM, with a **GLM-4.5-Flash** fallback so a Groq rate
  limit doesn't crash a session mid-conversation
- **Anthropic Claude** — optional, used for the daily narrative summary and an
  LLM-judge eval layer when a key is available; the system degrades to Groq/Qwen
  automatically when it isn't
- **APScheduler** — in-process cron for the daily digest, no separate scheduler service

## Engineering challenges solved

**1. Rolling session summary instead of raw message history.**
A session runs 20+ turns, one per lead. Passing the full message history to the model
makes the token count grow every turn and blows through Groq's TPM cap by lead
10–15 — the exact failure this project hit early on. Trimming to just the latest
message avoids the token blowup but loses cross-session awareness: the agent can no
longer notice "you've said 'will check' for five leads in a row" or catch that the
same customer was sent two different machines. The fix is a compact structured log
(~200 tokens regardless of whether it's lead 3 or lead 19) that's rebuilt after every
saved answer and passed *instead of* raw history — full pattern-detection ability, flat
token cost.

**2. `llm_input_messages` vs `messages` in the LangGraph checkpoint.**
The state's `messages` channel uses the `add_messages` reducer, which *appends*
whatever a node returns under that key. A `pre_model_hook` that reshapes input for the
model and returns it under `messages` doesn't just shape that one call — it permanently
appends the reconstructed prompt (including a duplicate system message) into the
checkpoint on every single turn, corrupting persisted state and quietly growing the
saved history forever. The fix is returning the reshaped input under
`llm_input_messages`, which LangGraph treats as call-scoped and never persists,
leaving the actual checkpoint clean.

**3. A 3-tier queue cap so urgent items can never be silently dropped.**
Backlog leads need a cap — otherwise a bad week compounds into an unreviewable queue.
But a flat cap is dangerous: sort by priority and a stale but unimportant lead can
starve out something that must be seen today. The queue is split into three tiers
before capping: fresh leads and director-flagged leads are Tier 1 (always included,
uncapped), leads where the rep explicitly committed to "kal/tomorrow" are Tier 2
(also uncapped — a commitment is never allowed to be pushed out by the backlog), and
everything else is Tier 3, capped and sorted by recency + priority score. Only the
tier that's allowed to grow unbounded is allowed to.

**4. Silent-fallback LLM routing.**
Every LLM-touching path (extraction, free-text replies, the daily narrative) is
wrapped so a Groq 429 or a missing Anthropic key degrades to the next available model
instead of surfacing an error mid-session. The rep never sees "the AI service failed" —
worst case, the summary is Qwen-quality prose instead of Claude-quality prose.

## Evaluation

There's a small deterministic + LLM-judge eval harness under
`followup-agent/eval/` — it runs offline against a labelled dataset, grades behaviour
(not just "does it crash"), and gates deploys on a scorecard of blocker-severity
metrics (no repeated questions, correct field extraction, high-value leads never
silently junked, etc). See `docs/engineering-notes/EVALUATION_AND_IMPROVEMENT.md` for
the full write-up, including a baseline run that intentionally failed loudly against
real historical bugs before they were fixed.

## Further reading

The full build history — including the actual bugs hit, the migrations that fixed
them, and the plans written before each change — is kept in
[`docs/engineering-notes/`](docs/engineering-notes/). It's unpolished on purpose: it's
the real working notes from building this, not a cleaned-up retrospective.

## Getting started

See [`BUILD.md`](BUILD.md) for a from-scratch local setup guide.
