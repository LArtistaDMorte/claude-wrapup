# Wrapup Skill — Session Preservation

End-of-session / end-of-context preservation. Updates persistent files, offloads ingestion to a shell script, outputs the baton-pass block.

---

## Step 1: Synthesize

Build a mental model silently. What project(s) were touched? What was the goal? What's done? What's unfinished? What decisions were confirmed? What gotchas were found? What's the single next action?

If context is unclear, read the project CLAUDE.md for that project.

---

## Step 2: Update files (judgment required — agent does these)

**HARD GATE: Before writing any project CLAUDE.md, count its current lines. If > 180 lines, FIRST move completed/historical sections to ARCHIVE.md (create if needed). Target: 100-150 lines. Move phase histories, resolved bugs, completed build targets, and detailed feature specs that are now stable. Keep: current status, active gotchas, blockers, next steps, key file paths, and anything an agent needs to work on the project TODAY.**

For each meaningfully-touched project:

1. **Project CLAUDE.md** (`~/projects/<project>/CLAUDE.md`, 100-200 lines): mark completed items, update status, add stable gotchas. No session narrative.
2. **MEMORY.md** (your persistent memory file, 200-line cap): only new stable facts (file paths, tools installed, project status changes, confirmed preferences). Trim oldest/most redundant content first if over cap.
3. **tasks.md** (`~/projects/tasks.md`): mark `[x]`, add new tasks, remove stale.
4. **Session log** (`~/projects/scratch/session-logs/YYYY-MM-DD-<project>.md`), format:

```markdown
# Session Log — YYYY-MM-DD — <project>

## Task
<one sentence>

## Done
- <concrete outputs>

## Decisions
- <anything explicitly confirmed by the user>

## Errors / Gotchas
- <failures, edge cases, surprises + root cause if known>

## Next action
<exact next step>
```

Do NOT update the global `~/.claude/CLAUDE.md` unless explicitly told to.

---

## Step 3: Run wrapup.sh (mechanical steps — offloaded)

```bash
bash ~/projects/claude-wrapup/wrapup.sh <project> ~/projects/scratch/session-logs/YYYY-MM-DD-<project>.md
```

This handles: Pinecone ingestion, NotebookLM ingestion, systems-inventory bumps, Obsidian vault append, and metrics logging. Idempotent via source-id.

If the script errors, any safety-net cron/launchd job you configure can re-ingest missing logs. Recall has a 24h floor even on failure.

**Test mode:** `bash wrapup.sh <project> <log> --test` uses `sl-TEST-` prefix + `[TEST]` title. Clean up test entries from your RAG manually or with a cleanup script.

---

## Step 4: Output wrapup block in chat

Fenced code block so the user can copy it. Hard limit: 30 lines.

```
# Wrapup — YYYY-MM-DD — <project(s)>

## Done this session
- <project>: <one line>

## IMMEDIATE next action
<exact command or step>

## Also pending
- <task>

## Changed files
- <path>: <what changed>
```

---

## Notes

- NotebookLM CLI uses filename as source title for `.md` files (ignores `--title`). Matches by filename substring.
- `wrapup.sh` exits 0 even if NotebookLM fails (safety net will retry). Exit 2 = Pinecone failure (fatal).
- Metrics: `~/projects/scratch/wrapup-metrics/YYYY-MM-DD.jsonl`. Summarize weekly if desired.
- If NotebookLM auth expired: `rm -f ~/.notebooklm/browser_profile/Singleton*` then re-run.
