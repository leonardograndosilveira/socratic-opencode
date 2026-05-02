#!/usr/bin/env bash
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")"; pwd)"
SLOG="$REPO_ROOT/socrates.log"
TLOG="$REPO_ROOT/student.log"
SKLOG="$REPO_ROOT/skeptic.log"
MLOG="$REPO_ROOT/moderator.log"
SYNTH_LOG="$REPO_ROOT/synthesizer.log"
TRANSCRIPT="$REPO_ROOT/transcript-$(date +%Y%m%d-%H%M%S).md"
DEBUG_LOG="$REPO_ROOT/debug-$(date +%Y%m%d-%H%M%S).log"
SOCRATES_SID_FILE="$REPO_ROOT/.socrates.sid"
STUDENT_SID_FILE="$REPO_ROOT/.student.sid"
SKEPTIC_SID_FILE="$REPO_ROOT/.skeptic.sid"
MODERATOR_SID_FILE="$REPO_ROOT/.moderator.sid"
SYNTH_SID_FILE="$REPO_ROOT/.synthesizer.sid"
# Wipe stale sessions so each run starts fresh.
rm -f "$SOCRATES_SID_FILE" "$STUDENT_SID_FILE" "$SKEPTIC_SID_FILE" "$MODERATOR_SID_FILE" "$SYNTH_SID_FILE"

MAX_TURNS=12
PAUSE_BETWEEN="${PAUSE_BETWEEN:-0}"
SEED='What is justice, and is it the same as fairness?'

SOCRATES_MODEL="${SOCRATES_MODEL:-opencode/hy3-preview-free}"
STUDENT_MODEL="${STUDENT_MODEL:-opencode/hy3-preview-free}"
SKEPTIC_MODEL="${SKEPTIC_MODEL:-opencode/hy3-preview-free}"
MODERATOR_MODEL="${MODERATOR_MODEL:-opencode/hy3-preview-free}"
SYNTH_MODEL="${SYNTH_MODEL:-opencode/hy3-preview-free}"

usage () {
  echo "usage: $0 [-i \"YOUR QUESTION\"] [-t MAX_TURNS] [-p PAUSE_BETWEEN]" >&2
  exit 2
}

while getopts ":i:t:p:h" opt; do
  case "$opt" in
    i) SEED="$OPTARG" ;;
    t) MAX_TURNS="$OPTARG" ;;
    p) PAUSE_BETWEEN="$OPTARG" ;;
    h) usage ;;
    \?) echo "unknown flag: -$OPTARG" >&2; usage ;;
    :)  echo "flag -$OPTARG requires a value" >&2; usage ;;
  esac
done
shift $((OPTIND-1))
[[ $# -gt 0 ]] && SEED="$*"

# ANSI colors
C_S=$'\033[1;36m'   # cyan bold — Socrates
C_T=$'\033[1;33m'   # yellow bold — Theaetetus
C_SK=$'\033[1;32m'  # green bold — Skeptic
C_M=$'\033[1;35m'   # magenta — Moderator
C_D=$'\033[2;37m'   # dim grey — dividers
C_R=$'\033[0m'

trap 'echo; echo "[driver] caught signal — stopping after this turn." >&2; STOP=1' INT TERM
STOP=0

# Helper: run one opencode turn.
# $1=agent  $2=sid-file  $3=prompt  $4=model
# stderr is captured to DEBUG_LOG so API errors aren't lost.
run_turn () { local agent="$1" sid_file="$2" prompt="$3" model="$4"
  local sid="" full_output
  [[ -f "$sid_file" ]] && sid=$(cat "$sid_file")

  if [[ -n "$sid" ]]; then
    full_output=$(opencode run \
        --agent "$agent" \
        --session "$sid" \
        --format json \
        --dangerously-skip-permissions \
        -m "$model" \
        "$prompt" 2>>"$DEBUG_LOG")
  else
    full_output=$(opencode run \
        --agent "$agent" \
        --format json \
        --dangerously-skip-permissions \
        -m "$model" \
        "$prompt" 2>>"$DEBUG_LOG")
    # Persist session ID so subsequent turns stay in the same conversation.
    printf '%s' "$(printf '%s' "$full_output" | jq -r '.sessionID // empty' | head -1)" > "$sid_file"
  fi

  printf '%s' "$full_output" \
    | jq -r 'select(.type=="text") | .part.text // empty' \
    | awk 'NF || prev{print; prev=NF} END{}'
}

# write_block COLOR LABEL TEXT LOGFILE
# Writes a colored turn block to the log, stderr, and transcript.
write_block () {
  local color="$1" label="$2" text="$3" log="$4"
  printf '%b── %s ──%b\n%s\n\n' "$color" "$label" "$C_R" "$text" >> "$log"
  printf '%b── %s ──%b\n%s\n' "$color" "$label" "$C_R" "$text" >&2
  printf '### %s\n%s\n\n' "$label" "$text" >> "$TRANSCRIPT"
}

# Ask the moderator who Socrates should question next.
# $1=last_questioned — used for round-robin fallback if parse fails.
# Returns "Theaetetus" or "Skeptic" on stdout; sets LAST_MOD_REASON.
pick_next_student () { local last_q="$1"
  local mod_prompt mod_out target mod_reason

  mod_prompt="You are a dialogue moderator deciding who Socrates should question next.

Socrates' last question: \"$last_socrates\"
Theaetetus' last answer: \"$last_theaetetus\"
Skeptic's last answer: \"$last_skeptic\"

Choose who to question next to expose the sharpest contradiction or deepen the most productive tension."

  mod_out=$(run_turn moderator "$MODERATOR_SID_FILE" "$mod_prompt" "$MODERATOR_MODEL")
  write_block "$C_M" "Moderator" "$mod_out" "$MLOG"

  # Strict first-line parse: accept only exact "Theaetetus" or "Skeptic"
  target=$(printf '%s' "$mod_out" | grep -v '^\s*$' | head -1 | tr -d '[:space:]')
  mod_reason=$(printf '%s' "$mod_out" | grep -v '^\s*$' | tail -n +2 | head -1)

  if [[ "$target" != "Theaetetus" && "$target" != "Skeptic" ]]; then
    # Fallback: round-robin from whoever was last questioned
    if [[ "$last_q" == "Theaetetus" ]]; then
      target="Skeptic"
    else
      target="Theaetetus"
    fi
    mod_reason="(round-robin fallback — moderator output unparseable)"
  fi

  # Export reason for caller (use global var; bash functions can't return strings)
  LAST_MOD_REASON="$mod_reason"
  echo "$target"
}

turn=0
last_theaetetus=""
last_skeptic=""
last_socrates=""
last_questioned="Theaetetus"  # fallback starts Skeptic next on first failure
LAST_MOD_REASON=""

# ── Round 0: cold start — Socrates poses first question, both students answer ──
{ printf '## Round 0 — seed\n%s\n\n' "$SEED"; } >> "$TRANSCRIPT"
printf '%b=== Round 0 — opening topic ===%b\n%s\n' "$C_D" "$C_R" "$SEED" >&2

SOC_PROMPT="The topic for our dialogue is: \"$SEED\"
You will be questioning two students: Theaetetus (earnest, idealist) and the Skeptic (empiricist, demands evidence).
Begin by asking your first probing question. Both students will hear it."

last_socrates=$(run_turn socrates "$SOCRATES_SID_FILE" "$SOC_PROMPT" "$SOCRATES_MODEL")
if [[ -z "${last_socrates// }" ]]; then
  printf '[ERROR] Socrates returned empty output (see %s)\n' "$DEBUG_LOG" >&2
  exit 1
fi
write_block "$C_S" "Socrates (opening)" "$last_socrates" "$SLOG"

sleep "$PAUSE_BETWEEN"

# Theaetetus answers first (cold-start fixed order).
last_theaetetus=$(run_turn student "$STUDENT_SID_FILE" "$last_socrates" "$STUDENT_MODEL")
if [[ -z "${last_theaetetus// }" ]]; then
  printf '[ERROR] Theaetetus returned empty output (see %s)\n' "$DEBUG_LOG" >&2
  exit 1
fi
write_block "$C_T" "Theaetetus (round 0)" "$last_theaetetus" "$TLOG"

sleep "$PAUSE_BETWEEN"

# Skeptic answers second (cold-start fixed order).
last_skeptic=$(run_turn skeptic "$SKEPTIC_SID_FILE" "$last_socrates" "$SKEPTIC_MODEL")
if [[ -z "${last_skeptic// }" ]]; then
  printf '[ERROR] Skeptic returned empty output (see %s)\n' "$DEBUG_LOG" >&2
  exit 1
fi
write_block "$C_SK" "Skeptic (round 0)" "$last_skeptic" "$SKLOG"

# ── Rounds 1+: moderator-driven ───────────────────────────────────────────────
while (( turn < MAX_TURNS )) && (( STOP == 0 )); do
  turn=$((turn+1))
  sleep "$PAUSE_BETWEEN"

  # Moderator picks target for this round.
  target=$(pick_next_student "$last_questioned")
  last_questioned="$target"
  printf '%b[Moderator → %s]%b\n' "$C_M" "$target" "$C_R" >&2

  # Build Socrates prompt with moderator reason + cross-student context.
  if [[ "$target" == "Theaetetus" ]]; then
    soc_context="$last_theaetetus"
    other_student="Skeptic"
    other_context="$last_skeptic"
  else
    soc_context="$last_skeptic"
    other_student="Theaetetus"
    other_context="$last_theaetetus"
  fi

  SOC_PROMPT="The moderator directs you to question $target next.
Moderator's reason: \"$LAST_MOD_REASON\"
$target's most recent answer: \"$soc_context\"
${other_student}'s most recent answer (for context only): \"$other_context\"
Ask your next probing question, directed at $target."

  last_socrates=$(run_turn socrates "$SOCRATES_SID_FILE" "$SOC_PROMPT" "$SOCRATES_MODEL")
  if [[ -z "${last_socrates// }" ]]; then
    printf '[ERROR] Socrates returned empty output (see %s)\n' "$DEBUG_LOG" >&2
    exit 1
  fi
  write_block "$C_S" "Socrates → $target (turn $turn)" "$last_socrates" "$SLOG"

  # Natural termination: Socrates declared aporia.
  if grep -q '\[DIALOGUE COMPLETE\]' <<< "$last_socrates"; then
    printf '%b[Socrates declared dialogue complete — ending.]%b\n' "$C_M" "$C_R" \
        | tee -a "$SLOG" "$TLOG" "$SKLOG" >/dev/null
    printf '%b[Socrates declared dialogue complete — ending.]%b\n' "$C_M" "$C_R" >&2
    break
  fi

  if (( STOP )); then break; fi
  sleep "$PAUSE_BETWEEN"

  # Chosen student answers.
  if [[ "$target" == "Theaetetus" ]]; then
    last_theaetetus=$(run_turn student "$STUDENT_SID_FILE" "$last_socrates" "$STUDENT_MODEL")
    if [[ -z "${last_theaetetus// }" ]]; then
      printf '[ERROR] Theaetetus returned empty output (see %s)\n' "$DEBUG_LOG" >&2
      exit 1
    fi
    write_block "$C_T" "Theaetetus (turn $turn)" "$last_theaetetus" "$TLOG"
  else
    last_skeptic=$(run_turn skeptic "$SKEPTIC_SID_FILE" "$last_socrates" "$SKEPTIC_MODEL")
    if [[ -z "${last_skeptic// }" ]]; then
      printf '[ERROR] Skeptic returned empty output (see %s)\n' "$DEBUG_LOG" >&2
      exit 1
    fi
    write_block "$C_SK" "Skeptic (turn $turn)" "$last_skeptic" "$SKLOG"
  fi
done

printf '%b── dialogue ended after %s rounds (transcript: %s) ──%b\n' \
    "$C_D" "$turn" "$TRANSCRIPT" "$C_R" \
    | tee -a "$SLOG" "$TLOG" "$SKLOG" >/dev/null
printf '%b── dialogue ended after %s rounds (transcript: %s) ──%b\n' \
    "$C_D" "$turn" "$TRANSCRIPT" "$C_R" >&2

# ── Thesis card — synthesizer summarizes the dialogue ──────────────────────────
THESIS="$REPO_ROOT/thesis-$(date +%Y%m%d-%H%M%S).md"

synth_prompt="You are a synthesis agent. Read this Socratic dialogue transcript and write a thesis card.

Dialogue topic: $SEED

Full transcript:
$(cat "$TRANSCRIPT")

Write a thesis card with exactly these sections:
1. Current best answer (1-2 sentences)
2. Strongest objection raised
3. What changed (how the view shifted during the dialogue)
4. Unresolved tensions
5. Next experiment: one concrete real-life action to test the sharpest claim"

synthesis=$(run_turn synthesizer "$SYNTH_SID_FILE" "$synth_prompt" "$SYNTH_MODEL")
if [[ -z "${synthesis// }" ]]; then
  printf '[WARN] Synthesizer returned empty — no thesis card written (see %s)\n' "$DEBUG_LOG" >&2
else
  printf '# Thesis Card\n\n**Topic:** %s\n**Date:** %s\n\n%s\n' \
    "$SEED" "$(date '+%Y-%m-%d %H:%M')" "$synthesis" > "$THESIS"
  ln -sf "$(basename "$THESIS")" "$REPO_ROOT/thesis-latest.md"
  write_block "$C_M" "Synthesizer" "$synthesis" "$SYNTH_LOG"
  printf '%b── thesis card → %s ──%b\n' "$C_D" "$THESIS" "$C_R" >&2
fi
