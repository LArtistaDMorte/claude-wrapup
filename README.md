# claude-wrapup

Automatic session preservation for Claude Code. At the end of every session (or when context runs low), the agent synthesizes what happened, updates your persistent files, writes a structured session log, ingests it into your RAG + NotebookLM for long-term recall, and outputs a copy-paste baton-pass block for the next session.

Two files. One does the thinking, one does the plumbing.

## Architecture

```
┌─────────────────────────────────────────────────────┐
│  SKILL.md (agent instructions)                      │
│  Claude reads this and knows HOW to wrap up:        │
│  1. Synthesize the session (silent reasoning)       │
│  2. Update project CLAUDE.md, MEMORY.md, tasks.md   │
│  3. Write structured session log                    │
│  4. Call wrapup.sh                                  │
│  5. Output baton-pass block to chat                 │
└──────────────────────┬──────────────────────────────┘
                       │ bash wrapup.sh <project> <log>
                       ▼
┌─────────────────────────────────────────────────────┐
│  wrapup.sh (deterministic ops)                      │
│  1. Ingest session log → Pinecone (creator-rag)     │
│  2. Ingest session log → NotebookLM                 │
│  3. Bump Last Touched in systems-inventory.md       │
│  4. Append summary to Obsidian vault project note   │
│  5. Write metrics line to JSONL                     │
└─────────────────────────────────────────────────────┘
```

The split is deliberate: the agent handles anything requiring judgment (what changed, what matters, what's next). The shell script handles anything deterministic (API calls, file appends, date bumps). This keeps the agent's context clean and makes each piece independently testable.

## Prerequisites

- **Claude Code** with custom skills support (`~/.claude/skills/`)
- **Python 3.9+**
- **Pinecone index** with a creator-rag style ingest script (chunking + embedding + upsert). The script expects a CLI like: `python ingest_to_rag.py --file <path> --creator session-logs --title <title> --source-id <id>`
- **NotebookLM CLI** (`pip install notebooklm`) with a notebook/brain already created
- **Optional:** Obsidian vault with a project notes folder
- **Optional:** A `systems-inventory.md` file with pipe-delimited service rows for Last Touched tracking

## Installation

### 1. Install the skill

```bash
cp SKILL.md ~/.claude/skills/wrapup/SKILL.md
```

If the directory doesn't exist yet:

```bash
mkdir -p ~/.claude/skills/wrapup
cp SKILL.md ~/.claude/skills/wrapup/SKILL.md
```

### 2. Place the script

Put `wrapup.sh` wherever you keep shared tools. Update the path in SKILL.md Step 3 to match.

```bash
cp wrapup.sh ~/projects/tools/wrapup.sh
chmod +x ~/projects/tools/wrapup.sh
```

### 3. Configure

All configuration is via environment variables. Set them in your shell profile (`~/.zshrc`, `~/.bashrc`) or in a `.env` file that your shell sources.

| Variable | What it points to | Required? |
|---|---|---|
| `WRAPUP_RAG_PYTHON` | Python binary in your creator-rag venv | Yes |
| `WRAPUP_INGEST_SCRIPT` | Path to your Pinecone ingest CLI script | Yes |
| `WRAPUP_NLM_BIN` | Path to the NotebookLM CLI binary | Yes |
| `WRAPUP_NLM_BRAIN_ID` | Your NotebookLM notebook ID (first 8 chars is fine) | Yes |
| `WRAPUP_INVENTORY` | Path to `systems-inventory.md` | No (skipped if missing) |
| `WRAPUP_OBSIDIAN_VAULT` | Path to Obsidian vault projects folder | No (skipped if blank) |
| `WRAPUP_METRICS_DIR` | Directory for daily metrics JSONL | No (defaults to `~/projects/scratch/wrapup-metrics`) |
| `WRAPUP_SERVICES` | Comma-separated service names to track in inventory | No (defaults to common services) |

Example:

```bash
export WRAPUP_RAG_PYTHON="$HOME/projects/creator-rag/venv/bin/python"
export WRAPUP_INGEST_SCRIPT="$HOME/projects/tools/ingest_to_rag.py"
export WRAPUP_NLM_BIN="$HOME/.notebooklm-venv/bin/notebooklm"
export WRAPUP_NLM_BRAIN_ID="abcd1234"
export WRAPUP_OBSIDIAN_VAULT="$HOME/Documents/SecondBrain/01 Projects"
export WRAPUP_SERVICES="Instantly,Hetzner,Pinecone,Stripe,Netlify"
```

### 4. Directory structure expected

The skill assumes this layout (adjust paths in SKILL.md if yours differs):

```
~/projects/
  <project>/
    CLAUDE.md          # project-specific agent instructions
  scratch/
    session-logs/      # structured session logs land here
  tasks.md             # global task list
```

## Usage

At the end of a session, tell Claude:

```
/wrapup
```

Or if context is running low, the agent should initiate it automatically (pair with a context monitor hook for best results).

The agent will:
1. Silently synthesize everything that happened
2. Update your CLAUDE.md, MEMORY.md, and tasks.md with new stable facts
3. Write a structured session log to `~/projects/scratch/session-logs/`
4. Run `wrapup.sh` to ingest the log into Pinecone + NotebookLM
5. Print a baton-pass block you can paste into the next session

## Session log format

Every session log follows this structure for consistent RAG retrieval:

```markdown
# Session Log — 2026-04-29 — my-project

## Task
One sentence describing the goal.

## Done
- Concrete outputs and changes made

## Decisions
- Anything explicitly confirmed by the user

## Errors / Gotchas
- Failures, edge cases, surprises + root cause if known

## Next action
Exact next step for the following session.
```

## Testing

Run with `--test` to avoid polluting your real RAG index:

```bash
bash wrapup.sh my-project ~/projects/scratch/session-logs/2026-04-29-my-project.md --test
```

Test entries use `sl-TEST-` source IDs and `[TEST]` title prefixes for easy cleanup.

## Safety net (optional)

If NotebookLM ingestion fails (auth expired, API down), the script still exits 0 as long as Pinecone succeeded. You can set up a daily cron or launchd job to scan for session logs that are in Pinecone but missing from NotebookLM, and re-ingest them. This gives you a 24-48h recovery window without any manual intervention.

## Metrics

Each wrapup appends a JSON line to `$WRAPUP_METRICS_DIR/YYYY-MM-DD.jsonl`:

```json
{
  "date": "2026-04-29",
  "project": "my-project",
  "source_id": "sl-2026-04-29-my-project",
  "pinecone_ok": true,
  "pinecone_chunks": 4,
  "nlm_ok": true,
  "inventory_bumps": 2,
  "duration_seconds": 8
}
```

Use these to build weekly summaries, track ingestion reliability, or feed into a daily briefing.

## How recall works

Once session logs are ingested:

- **Pinecone (fast, semantic):** Query with `creator: "session-logs"` to find past sessions by topic. Good for "what did we decide about X?" or "when did we last work on Y?"
- **NotebookLM (deep reasoning):** Ask multi-hop questions across all your sources. Good for "what patterns do we keep seeing?" or "summarize everything related to Z."
- **MEMORY.md (free, instant):** Stable facts the agent wrote during wrapup are available in every session with zero retrieval cost.

Three tiers: instant (MEMORY.md), fast (Pinecone), deep (NotebookLM). Query in that order, stop when answered.

## License

MIT
