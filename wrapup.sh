#!/usr/bin/env bash
# wrapup.sh — Mechanical steps of /wrapup, offloaded from agent context.
#
# The agent writes the session log + edits CLAUDE.md/MEMORY.md/tasks.md itself
# (judgment-heavy). This script handles the deterministic ops:
#   1. Ingest session log to Pinecone (creator-rag)
#   2. Ingest session log to NotebookLM (Byzantium Brain)
#   3. Bump Last Touched dates in systems-inventory.md for services named in the log
#   4. Append session summary to Obsidian vault project note
#   5. Append a metrics line to wrapup-metrics/YYYY-MM-DD.jsonl
#
# Usage:
#   wrapup.sh <project> <session-log-path> [--test]
#
# --test:  use `sl-TEST-...` source-id and `[TEST]` title prefix so entries
#          are easily identified and cleaned up.
#
# Exit codes:
#   0  all steps succeeded (or NotebookLM failed but Pinecone succeeded)
#   1  session log not found / bad args
#   2  Pinecone ingestion failed
#
# ---- CONFIGURATION ----
# Set these env vars or edit the defaults below to match your setup.
#
#   WRAPUP_RAG_PYTHON       Path to the Python binary in your creator-rag venv
#   WRAPUP_INGEST_SCRIPT    Path to your ingest_to_rag.py (Pinecone ingest CLI)
#   WRAPUP_NLM_BIN          Path to the NotebookLM CLI binary
#   WRAPUP_NLM_BRAIN_ID     Your NotebookLM brain/notebook ID (first 8 chars is fine)
#   WRAPUP_INVENTORY        Path to your systems-inventory.md (optional, blank to skip)
#   WRAPUP_OBSIDIAN_VAULT   Path to your Obsidian vault projects folder (optional, blank to skip)
#   WRAPUP_METRICS_DIR      Directory for daily metrics JSONL files
#   WRAPUP_SESSION_LOGS_DIR Directory where session logs live
#   WRAPUP_SERVICES         Comma-separated list of service names to track in inventory bumps

set -u
set -o pipefail

# ---------------------------------------------------------------------------
# Defaults (override with env vars)
# ---------------------------------------------------------------------------
RAG_PY="${WRAPUP_RAG_PYTHON:-$HOME/projects/creator-rag/venv/bin/python}"
INGEST_SCRIPT="${WRAPUP_INGEST_SCRIPT:-$HOME/projects/tools/ingest_to_rag.py}"
NLM_BIN="${WRAPUP_NLM_BIN:-$HOME/.notebooklm-venv/bin/notebooklm}"
BRAIN_ID="${WRAPUP_NLM_BRAIN_ID:-}"
INVENTORY="${WRAPUP_INVENTORY:-$HOME/projects/systems-inventory.md}"
VAULT="${WRAPUP_OBSIDIAN_VAULT:-}"
METRICS_DIR="${WRAPUP_METRICS_DIR:-$HOME/projects/scratch/wrapup-metrics}"
IFS=',' read -ra SERVICES <<< "${WRAPUP_SERVICES:-Instantly,Hetzner,Pinecone,Stripe,Netlify,Ghost CMS,Nginx}"

# ---------------------------------------------------------------------------
# Args
# ---------------------------------------------------------------------------
PROJECT="${1:-}"
LOG_PATH="${2:-}"
MODE="${3:-normal}"

if [[ -z "$PROJECT" || -z "$LOG_PATH" ]]; then
    echo "usage: wrapup.sh <project> <session-log-path> [--test]" >&2
    exit 1
fi

LOG_PATH="${LOG_PATH/#\~/$HOME}"

if [[ ! -f "$LOG_PATH" ]]; then
    echo "error: session log not found: $LOG_PATH" >&2
    exit 1
fi

TODAY="$(date +%Y-%m-%d)"
mkdir -p "$METRICS_DIR"
METRICS_FILE="$METRICS_DIR/$TODAY.jsonl"

if [[ "$MODE" == "--test" ]]; then
    SOURCE_ID="sl-TEST-$(date +%Y-%m-%d-%H%M%S)-$PROJECT"
    NLM_TITLE="[TEST] Session: $TODAY $PROJECT"
    RAG_TITLE="TEST-$TODAY-$PROJECT"
else
    SOURCE_ID="sl-$TODAY-$PROJECT"
    NLM_TITLE="Session: $TODAY $PROJECT"
    RAG_TITLE="$TODAY-$PROJECT"
fi

start_ts=$(date +%s)

# ---------------------------------------------------------------------------
# Step 1: Pinecone ingestion
# ---------------------------------------------------------------------------
pinecone_ok=false
pinecone_chunks=0

if [[ ! -f "$INGEST_SCRIPT" ]]; then
    echo "pinecone: SKIPPED (ingest script not found at $INGEST_SCRIPT)"
    pinecone_ok=true
elif pinecone_out=$("$RAG_PY" "$INGEST_SCRIPT" \
        --file "$LOG_PATH" \
        --creator session-logs \
        --title "$RAG_TITLE" \
        --source-id "$SOURCE_ID" 2>&1); then
    pinecone_ok=true
    pinecone_chunks=$(echo "$pinecone_out" | grep -oE '[0-9]+ chunks' | grep -oE '[0-9]+' | head -1)
    pinecone_chunks="${pinecone_chunks:-0}"
    echo "pinecone: $pinecone_chunks chunks ($SOURCE_ID)"
else
    echo "pinecone: FAILED" >&2
    echo "$pinecone_out" >&2
fi

# ---------------------------------------------------------------------------
# Step 2: NotebookLM ingestion
# ---------------------------------------------------------------------------
nlm_ok=false
nlm_source_id=""

if [[ -z "$BRAIN_ID" ]]; then
    echo "notebooklm: SKIPPED (no WRAPUP_NLM_BRAIN_ID set)"
    nlm_ok=true
elif [[ ! -f "$NLM_BIN" ]]; then
    echo "notebooklm: SKIPPED (CLI not found at $NLM_BIN)"
    nlm_ok=true
else
    "$NLM_BIN" use "$BRAIN_ID" >/dev/null 2>&1 || true
    if nlm_out=$("$NLM_BIN" source add "$LOG_PATH" --title "$NLM_TITLE" 2>&1); then
        nlm_source_id=$(echo "$nlm_out" | grep -oE 'Added source: [a-f0-9-]+' | awk '{print $3}')
        if [[ -n "$nlm_source_id" ]]; then
            nlm_ok=true
            echo "notebooklm: source $nlm_source_id ($NLM_TITLE)"
        else
            echo "notebooklm: unexpected output: $nlm_out" >&2
        fi
    else
        echo "notebooklm: FAILED" >&2
        echo "$nlm_out" >&2
    fi
fi

# ---------------------------------------------------------------------------
# Step 3: Bump Last Touched in systems-inventory.md
# ---------------------------------------------------------------------------
inventory_bumps=0
if [[ -f "$INVENTORY" && "$MODE" != "--test" && ${#SERVICES[@]} -gt 0 ]]; then
    for svc in "${SERVICES[@]}"; do
        svc=$(echo "$svc" | xargs)  # trim whitespace
        if grep -qi -- "$svc" "$LOG_PATH"; then
            if grep -qE "^\| ${svc} \|" "$INVENTORY"; then
                python3 - "$INVENTORY" "$svc" "$TODAY" <<'PY'
import sys, re
path, svc, today = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, "r", encoding="utf-8") as f:
    text = f.read()
pattern = re.compile(rf"^(\| {re.escape(svc)} \| [^|]+\| )([^|]+)(\|)", re.MULTILINE)
def repl(m):
    return f"{m.group(1)}{today} {m.group(3)}"
new_text, n = pattern.subn(repl, text, count=1)
if n:
    with open(path, "w", encoding="utf-8") as f:
        f.write(new_text)
    print(n)
else:
    print(0)
PY
                inventory_bumps=$((inventory_bumps + 1))
            fi
        fi
    done
    if [[ $inventory_bumps -gt 0 ]]; then
        echo "inventory: bumped $inventory_bumps service(s)"
    fi
fi

# ---------------------------------------------------------------------------
# Step 4: Append session summary to Obsidian vault project note
# ---------------------------------------------------------------------------
obsidian_ok=false
if [[ -n "$VAULT" && "$MODE" != "--test" ]]; then
    # Map project name to Obsidian folder (capitalize first letter of each word)
    OBS_PROJECT=$(echo "$PROJECT" | sed 's/-/ /g' | awk '{for(i=1;i<=NF;i++) $i=toupper(substr($i,1,1)) substr($i,2)} 1' | sed 's/ /-/g')
    OBS_NOTE="$VAULT/$OBS_PROJECT/$OBS_PROJECT.md"

    if [[ -f "$OBS_NOTE" ]]; then
        SUMMARY=$(sed -n '/^## Done/,/^## /{ /^## Done/d; /^## /d; /^$/d; p; }' "$LOG_PATH" | head -3)
        if [[ -n "$SUMMARY" ]]; then
            {
                echo ""
                echo "## Session $TODAY"
                echo "$SUMMARY"
            } >> "$OBS_NOTE"
            obsidian_ok=true
            echo "obsidian: appended session summary to $OBS_PROJECT"
        else
            echo "obsidian: no ## Done section found in log, skipping"
        fi
    else
        echo "obsidian: no vault note found at $OBS_NOTE, skipping"
    fi
else
    if [[ "$MODE" == "--test" ]]; then
        echo "obsidian: skipped (test mode)"
    elif [[ -z "$VAULT" ]]; then
        echo "obsidian: skipped (no WRAPUP_OBSIDIAN_VAULT set)"
    fi
fi

# ---------------------------------------------------------------------------
# Step 5: Append metrics
# ---------------------------------------------------------------------------
end_ts=$(date +%s)
duration=$((end_ts - start_ts))

metrics_json=$(
    WRAPUP_DATE="$TODAY" \
    WRAPUP_PROJECT="$PROJECT" \
    WRAPUP_LOG_PATH="$LOG_PATH" \
    WRAPUP_SOURCE_ID="$SOURCE_ID" \
    WRAPUP_NLM_ID="$nlm_source_id" \
    WRAPUP_NLM_TITLE="$NLM_TITLE" \
    WRAPUP_P_OK="$pinecone_ok" \
    WRAPUP_P_CHUNKS="$pinecone_chunks" \
    WRAPUP_N_OK="$nlm_ok" \
    WRAPUP_INV_BUMPS="$inventory_bumps" \
    WRAPUP_DUR="$duration" \
    WRAPUP_MODE="$MODE" \
    python3 -c '
import json, os
print(json.dumps({
    "date": os.environ["WRAPUP_DATE"],
    "project": os.environ["WRAPUP_PROJECT"],
    "log_path": os.environ["WRAPUP_LOG_PATH"],
    "source_id": os.environ["WRAPUP_SOURCE_ID"],
    "nlm_source_id": os.environ["WRAPUP_NLM_ID"],
    "nlm_title": os.environ["WRAPUP_NLM_TITLE"],
    "pinecone_ok": os.environ["WRAPUP_P_OK"] == "true",
    "pinecone_chunks": int(os.environ["WRAPUP_P_CHUNKS"] or 0),
    "nlm_ok": os.environ["WRAPUP_N_OK"] == "true",
    "inventory_bumps": int(os.environ["WRAPUP_INV_BUMPS"] or 0),
    "duration_seconds": int(os.environ["WRAPUP_DUR"] or 0),
    "mode": os.environ["WRAPUP_MODE"],
}))
'
)
echo "$metrics_json" >> "$METRICS_FILE"
echo "metrics: appended to $METRICS_FILE"

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
if $pinecone_ok && $nlm_ok; then
    echo "wrapup OK [$PROJECT] p=$pinecone_chunks nlm=$nlm_source_id dur=${duration}s"
    exit 0
elif ! $pinecone_ok; then
    exit 2
else
    # NotebookLM failed but Pinecone succeeded; safety net will retry.
    echo "wrapup partial [$PROJECT] — NotebookLM failed, safety net will retry" >&2
    exit 0
fi
