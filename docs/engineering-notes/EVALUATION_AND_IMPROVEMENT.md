# FollowUp Copilot — Evaluation, Analysis & Improvement Plan

> **Status: DRAFT FOR REVIEW.** This document describes how we evaluate and improve the FollowUp Copilot accountability agent. No code or system-prompt changes have been made based on it yet. Please review the "Proposed improvements" section (Part 6) before I touch anything.
>
> Grounded in the harness that already exists at `followup-agent/eval/`. Dates and numbers below are read from `eval/baseline_scorecard.md` and `eval/eval_runs.jsonl` as of 06 Jul 2026.

---

## 0. Why we evaluate at all

The FollowUp agent has one job: every day, for every lead, ask the rep the exact question a manager would ask — consistently, without nagging, without forgetting yesterday. The failure modes are subtle and behavioural, not crashes:

- It asked the same question 7 times on 26 June ("just told you").
- It missed a large bulk lead (Example Lead, Example City) marked junk without a flag.
- It failed to extract "dy 6800-ds" and "36000 + gst" from casual replies.

These are not caught by unit tests. They only show up when you run the agent against realistic inputs and grade the *behaviour*. That is what the eval harness does, and this document is the discipline around it: define what "good" means, build a dataset that exercises it, grade it the same way every time, read the results honestly, and only then change the system.

The rule for this project stands: **never fix behaviour by adding facts to the system prompt.** Fix the classification, extraction, or queue logic and prove it with the eval.

---

## 1. Define the success criteria

Success is defined per-metric with an explicit target and severity. A **Blocker** must pass before anything deploys; a **High** is tracked and fixed but does not gate the release. These live in `eval/README.md` and are enforced by `run_eval.py` (non-zero exit if any Blocker fails).

### Agent behaviour (A-series)

| ID | Metric | Target | Severity | What it protects against |
|---|---|---|---|---|
| A1 | Repeat-question rate per session | 0 | Blocker | The 26-Jun "just told you" loop |
| A2 | First-turn answer acceptance | ≥ 90% | Blocker | Re-asking when the reply already answered |
| A3 | Field extraction accuracy | ≥ 90% | Blocker | Missing model / price / call-count in casual replies |
| A4 | Note-aware question rate | ≥ 90% | High | Generic questions that ignore the activity note |
| A5 | Resurface opener has CRM date/time | 100% | Blocker | "3 days ago" instead of the exact Cratio timestamp |
| A6 | Session completion (covered/queued) | ≥ 80% | High | Leads dropped before the session ends |
| A7 | High-POV flag fires | 100% | Blocker | Bulk / ₹1L+ leads junked with no callout |

### Summary quality (B-series)

| ID | Metric | Target | Severity | What it protects against |
|---|---|---|---|---|
| B1 | Summary count accuracy vs Postgres | 100% | Blocker | Digest numbers not matching the DB |
| B2 | Summary format conformance | 100% | Blocker | Drift from the `summary_YYYY-MM-DD.md` template |
| B3 | Summary narrative quality | ≥ 8/10 | High | Vague / unhelpful management narrative |

### Why these thresholds

The Blockers are the three original bugs plus the two things management relies on (accurate counts, conformant format). They are set to 100% / 90% because a single miss on a ₹1Cr lead or a repeated question is a real, visible failure to the user. The High metrics (A4, A6, B3) are quality dials — worth improving, but a judgment call, so they don't hard-gate a deploy.

---

## 2. Build the evaluation dataset

The dataset lives in `eval/dataset/` as JSONL — one labelled case per line.

### Two files, two roles

- **`seed.jsonl`** — the hand-built regression set. Currently ~50 labelled cases (the file has 57 lines including comment/header lines). Candidate outputs are drawn **verbatim from the real 26-Jun and 30-Jun chat logs**, so the cases reproduce the exact bugs we observed, not invented ones.
- **`regressions.jsonl`** — production failures promoted automatically. Starts empty, grows over time. Currently ~6 rows.

### Seed build order (from `eval/README.md`)

1. 15 note-comprehension cases — one per note pattern documented in `CLAUDE.md` (blank note, "sent details", "not responding", "not required", "call after", "send to person", etc.)
2. 10 resurface cases — touch_count 1..4, each must verify the opener contains the Cratio date/time
3. 10 loop-avoidance cases — the rep's reply already contains the answer (the A1 defence)
4. 5 edge cases — Hindi, typos, "…", mixed languages
5. 10 summary cases — synthesised end-of-day states plus a reference summary

### Row schema

```json
{
  "id": "note-blank-001",
  "bucket": "note_comprehension",
  "severity": "blocker",
  "input_state": { "...trimmed agent state at turn N..." },
  "user_reply": "...",
  "expected": {
    "question_contains": ["mantha", "cratio"],
    "question_not_contains": ["how many times"],
    "extracted_fields": { "call_attempts": 2 },
    "flags_should_fire": ["high_pov_flag_missed"]
  },
  "notes": "26-Jun bug — asked call count twice"
}
```

### Dataset quality principles

Each case carries its own severity so the runner can weight it. Cases are traceable to a real incident via the `notes` field. Negative controls are included on purpose (e.g. `summary-format-fail-006` is meant to fail, to prove the check actually discriminates). Coverage is deliberately spread across every note pattern in the spec so no trigger goes untested.

---

## 3. Define the evaluation method

Grading is two layers so that the cheap, deterministic checks can run for free on every change, and the expensive LLM-judge checks run only when needed.

### Layer 1 — deterministic (`checks/deterministic.py`)

Rule/regex graded, no API cost. Covers **A1, A2, A3, A5, A6, A7, B1, B2**. This is what gates every change and what runs in real time on production traces (`monitor_writer.py`). Because it is deterministic, it is reproducible — the same input always scores the same way.

### Layer 2 — LLM judge (`checks/judge.py`)

Covers **A4** (note-aware question rate) and **B3** (narrative quality) — the two metrics that are genuine judgment calls. Requires `ANTHROPIC_API_KEY`. Not run in the baseline because the key wasn't set; deferred to Phase 3.

### Live vs static mode

`run_eval.py` defaults to **LIVE** mode: it actually invokes the agent's pure functions (`_build_question_for_customer`, `extract_from_context`) per case, so `candidate_output` is regenerated from current code rather than read from static text. `--static` is kept for baseline comparison against the frozen chat-log outputs. (Full LangGraph graph-replay is still deferred — LIVE currently invokes the pure functions, which is sufficient for these metrics.)

### Running it

```bash
python eval/run_eval.py                 # full run (seed + regressions)
python eval/run_eval.py --dataset seed  # seed only
python eval/run_eval.py --layer 1       # deterministic only, free
python eval/run_eval.py --verbose       # per-case output
```

Every run appends to `eval/eval_runs.jsonl` (timestamp, dataset, layer, per-metric scores) and writes a timestamped report plus a `scorecard.json` to `eval/reports/`. Failing cases are dumped to `eval/failures/*.jsonl` for triage. **Exit code is non-zero if any Blocker fails**, so this gates CI.

### The production feedback loop

This is what keeps the dataset alive instead of stale:

1. Every agent turn writes to `rep_agent_traces` with `auto_flags` populated (`traces.py`).
2. Right after each day's summary generates, `promote_from_traces.py` scans that date's flagged traces, converts each into a case (deduped by trace id), and appends to `regressions.jsonl`.
3. If anything new was promoted, `run_eval.py --dataset regressions --layer 1` re-runs immediately and logs whether today's real failures still fail under current code.
4. Feature flag `EVAL_AUTO_PROMOTE_ENABLED` (default `true`) toggles this vs the old manual "review traces every Monday" version.

**Honest limit (from the README):** auto-promotion only self-labels cleanly for A1/A3/A5/A7 (rule-graded) and A2 (live-simulated). A4 and B3 still need the Layer-2 judge or a human — flagging a trace does not label it.

---

## 4. Evaluate — what the runs actually show

### Baseline, 01 Jul 2026 (`--static`, before behaviour fixes)

| ID | Metric | Passed | Rate | Target | Status |
|---|---|---|---|---|---|
| A1 | No repeat question | 40/40 | 100% | 100% | PASS |
| A2 | First-turn acceptance | 2/2 | 100% | 90% | PASS |
| A3 | Field extraction | 0/2 | 0% | 90% | FAIL |
| A5 | Resurface has CRM date | 37/40 | 92% | 100% | FAIL |
| A7 | High-POV flag fires | 37/40 | 92% | 100% | FAIL |
| B1 | Summary count accuracy | 3/10 | 30% | 100% | FAIL |
| B2 | Summary format conformance | 0/10 | 0% | 100% | FAIL |

Layer 2 (A4/B3) not run — no `ANTHROPIC_API_KEY`.

### After Phase-2 behaviour fixes, 01 Jul 2026 (LIVE mode)

| ID | Metric | Passed | Rate | Target | Status |
|---|---|---|---|---|---|
| A1 | No repeat question | 40/40 | 100% | 100% | PASS |
| A2 | First-turn acceptance | 2/2 | 100% | 90% | PASS |
| A3 | Field extraction | 2/2 | 100% | 90% | PASS |
| A5 | Resurface has CRM date | 40/40 | 100% | 100% | PASS |
| A7 | High-POV flag fires | 40/40 | 100% | 100% | PASS |
| B1 | Summary count accuracy | 9/9 | 100% | 100% | PASS |
| B2 | Summary format conformance | 9/9 | 100% | 100% | PASS |

All Blocker metrics green. The `eval_runs.jsonl` trace shows the climb between these two states over ~15 runs on 01 Jul — A5 from 0.925 → 1.0, A7 → 1.0, B1 0.1 → 1.0, B2 0.0 → 1.0, A3 settling at 1.0 in LIVE mode.

---

## 5. Analyse the results — what each failure meant

Reading the numbers honestly is the point of this step. Not every red cell was a real regression:

- **A3 (0/2 in static, 2/2 live)** — the static failure was an *artifact of the harness*, not the agent: seed candidate outputs were typed from chat logs and never carried the `extracted_fields` payload. It only became a real measurement once LIVE mode invoked `extract_from_context` per case. Lesson: distinguish a harness gap from a model regression before "fixing" anything.
- **A5 (37/40)** — three genuine bugs from the 30-Jun log: Example Lead D and Example Lead E openers said "3 days ago" instead of the Cratio timestamp; Example Lead F was a resurface missing the touch marker. Fixed by the opener rewrite in `csv_parser_queue.py`.
- **A7 (37/40)** — the three critical misses: Example Lead A (high order value, 1165 pcs), Example Lead B (high order value, 95 pcs) junked without callout, Example Lead C quoted without a number. Fixed by wiring `hard_junk.must_force_resurface()` into queue construction plus a POV-first banner.
- **B1 (3/10)** — narrative summaries expressed counts as ratios ("4 of 19") and prose; the deterministic regex was under-tuned, not the model wrong. Tightened as real summaries came in.
- **B2 (0/10)** — six of ten seed summaries used the *old* table format from before the Claude migration; the check correctly flagged them as non-conforming. Passed once Claude generated the new narrative format.

The through-line: **separate "the model is wrong" from "the harness or seed data is wrong."** Three of the five failing metrics above were partly harness/data issues, and treating them as model bugs would have wasted effort.

---

## 6. Improve the system — proposed next steps (REVIEW BEFORE I BUILD)

Phase-1 and Phase-2 fixes already shipped (02 Jul 2026) and all Blockers are green. The following is what I'd propose next. **I have not made any of these changes — this is the review gate.**

### 6a. Turn on Layer 2 (A4 + B3)

Set `ANTHROPIC_API_KEY` and run the Claude judge so note-aware question rate and narrative quality get real scores instead of "not run." This is measurement only — no behaviour change — so it's the safest first move. *Decision needed: are we OK spending Claude API calls on eval runs, and how often (every change vs weekly)?*

### 6b. Grow `regressions.jsonl` from real production traces

The loop is wired but the file is still small (~6 rows). Let the daily promotion run for a week or two of real sessions, then review what got promoted. No code change — just let the feedback loop accumulate and review the harvest.

### 6c. Tighten B1 count regex (or replace with structured parse)

B1 passes on the seed but its check is regex over narrative text, which is brittle against phrasings like "4 of 19." Option: have the summary writer emit a small machine-readable counts block that the check parses directly, rather than regex-matching prose. *Decision needed: change the summary format contract, or keep regex and add cases?*

### 6d. Full LangGraph graph-replay in `run_eval.py`

Today LIVE mode invokes pure functions, not the whole graph. Replaying the full agent graph would catch routing/state bugs the pure-function path can't. Bigger lift; deferred but worth scoping.

### 6e. Expand edge-case coverage

Only 5 edge cases today (Hindi, typos, "…", mixed language). Given the rep replies in mixed Hindi/English casually, this is the likeliest source of future extraction misses. Propose adding 10–15 more Hinglish/typo cases drawn from real replies.

### What I will NOT do without sign-off

- Touch the system prompt to "fix" behaviour (against project rule — fix the logic instead).
- Change the `summary_YYYY-MM-DD.md` format contract (6c) without agreeing it first.
- Start Phase-3 items (Accounts/invoice cross-check) — explicitly deferred.

---

## 7. The loop, summarised

```
Define criteria (A1–A7, B1–B3, targets + severity)
      ↓
Build dataset (seed.jsonl + regressions.jsonl, cases from real chat logs)
      ↓
Define method (Layer 1 deterministic gates CI · Layer 2 Claude judge for judgment calls)
      ↓
Evaluate (run_eval.py → scorecard + failures/ + eval_runs.jsonl)
      ↓
Analyse (separate real regressions from harness/seed artifacts)
      ↓
Improve (fix logic, never the prompt-facts; re-run; must pass Blockers to ship)
      ↓
Production traces → auto-promote failures → back to dataset
```

---

*Prepared for review. Tell me which of the Part 6 items to proceed with — or none — and I'll scope it before changing any code.*
