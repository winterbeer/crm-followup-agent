# BUILD.md — Local setup, from scratch

This walks through standing FollowUp Copilot up on your own machine, assuming no
prior context beyond having the repo checked out.

## Prerequisites

- **Docker** and **Docker Compose** (Docker Desktop on Windows/Mac, or Docker Engine +
  the compose plugin on Linux)
- **Node.js** 20.x (only needed to run the backend proxy outside Docker)
- **Python** 3.11 (only needed if you want to run scripts like the eval harness or
  the diagnostic tool outside Docker — the agent itself runs in its own container)
- A **Groq API key** (free tier works) — https://console.groq.com
- Optional: an **Anthropic API key** and/or a **Zhipu GLM API key** — the app runs
  without either, just with lower-quality fallback narrative generation

## 1. Clone and enter the repo

```bash
git clone <this-repo-url>
cd <repo-folder>
```

## 2. Create `backend/.env`

The Node.js layer needs its own env file (loaded via `dotenv` from
`backend/.env`). Create it with these variable **names** — do not commit real
values:

```env
PORT=3002
AGENT_URL=http://localhost:8001
```

## 3. Create `.env` in the repo root

`docker-compose.yml` substitutes `${VAR}` references from your shell environment,
or from a `.env` file placed in the **same directory as `docker-compose.yml`**
(the repo root) — Docker Compose picks this up automatically, no extra flags
needed. At minimum you need:

```env
GROQ_API_KEY=your-groq-key-here
```

Everything else has a working default baked into `docker-compose.yml`, but you can
override any of them:

```env
# Optional — enables Claude-quality summaries/eval-judge instead of the Groq fallback
ANTHROPIC_API_KEY=

# Optional — GLM-4.5-Flash fallback, used automatically if Groq rate-limits mid-session
GLM_API_KEY=
GLM_API_BASE=https://open.bigmodel.cn/api/paas/v4
GLM_MODEL=glm-4.5-flash

# Which LLM writes the daily narrative summary: "groq" or "claude"
SUMMARY_LLM=groq

# Behavioural traces feeding the eval harness
TRACES_ENABLED=true

# Claude-assisted queue building (requires ANTHROPIC_API_KEY when true)
CLAUDE_QUEUE_ENABLED=false

# Daily eval/monitor readout
MONITOR_ENABLED=true

# Data-quality + memory-fix rollback flags — leave both "true" unless you're
# deliberately reverting to the legacy behaviour
MEMORY_FIX_ENABLED=true
DATA_QUALITY_ENABLED=true

# Leads first seen before this date are excluded from the queue entirely; leave
# blank to disable
DAY_ZERO_DATE=

# Tier-3 backlog cap per session (see README for why this is tiered)
MAX_QUEUE_SIZE=30

# Auto-promote production failures into the regression eval set
EVAL_AUTO_PROMOTE_ENABLED=true
```

## 4. Start Postgres + the agent

```bash
docker compose up -d --build
```

This builds and starts two containers:
- `followup_postgres` — Postgres 16, exposed on host port `5433` (so it won't
  collide with a Postgres already running on the default `5432`)
- `followup_agent` — the FastAPI/LangGraph agent, exposed on host port `8001`

Tables are created automatically on first boot (`ensure_tables()` runs in the
FastAPI lifespan handler) — there is no separate migration step to run.

Check it came up clean:

```bash
docker compose logs -f agent
```

You should see `LangGraph agent ready` in the log with no `psycopg2` errors.

## 5. Start the Node.js backend

This runs outside Docker, directly on your host:

```bash
cd backend
npm install
node server.js
```

You should see `FollowUp Copilot backend running on port 3002`.

## 6. Open the frontend

The Node.js backend serves the static HTML directly from the repo root. Open in a
browser:

- `http://localhost:3002/dashboard.html` — upload today's 3 CRM export CSVs
- `http://localhost:3002/chat.html` — the rep's daily check-in conversation

(There's also a standalone pair served directly by the Python agent at
`http://localhost:8001/ui/admin.html` and `http://localhost:8001/ui/chat.html`,
useful if you want the upload and the chat happening from two different devices
on the same network.)

## 7. Verify it's working

```bash
# Agent health
curl http://localhost:8001/health
# -> {"status":"ok"}

# Backend health
curl http://localhost:3002/api/health
# -> {"status":"ok"}
```

Then, end to end:
1. Open `dashboard.html`, upload the 3 CSV exports for a given day (see
   `docs/engineering-notes/AGENT_CONTEXT.md` for the exact expected CSV columns).
2. It should report a question count and the chat should start automatically.
3. Open `chat.html` and answer a couple of questions — confirm each question names
   a specific lead and city, not a generic prompt.
4. Once the queue empties, the agent generates a digest and a
   `summary_YYYY-MM-DD.md` file appears in the `summaries/` folder in the repo
   root (Docker-volume-mounted from `followup-agent`'s `/app/summaries`).

## Running the eval harness (optional)

```bash
cd followup-agent
python eval/run_eval.py --layer 1
```

`--layer 1` runs the deterministic checks only (no API calls, free). Drop the flag
to also run the Layer 2 Claude-judge checks (requires `ANTHROPIC_API_KEY`).

## Stopping everything

```bash
docker compose down
```

## Windows convenience scripts

If you're on Windows, `start.ps1` / `stop.ps1` at the repo root wrap steps 4–6 (and
their health checks) into one command each — run them from the repo root in
PowerShell.
