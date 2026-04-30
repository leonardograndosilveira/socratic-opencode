#!/usr/bin/env bash
set -uo pipefail
cd "/home/allcance/socratic-opencode"

SLOG="/home/allcance/socratic-opencode/socrates.log"
TLOG="/home/allcance/socratic-opencode/student.log"
SKLOG="/home/allcance/socratic-opencode/skeptic.log"
MLOG="/home/allcance/socratic-opencode/moderator.log"
TRANSCRIPT="/home/allcance/socratic-opencode/transcript-$(date +%Y%m%d-%H%M%S).md"
SOCRATES_SID_FILE="/home/allcance/socratic-opencode/.socrates.sid"
STUDENT_SID_FILE="/home/allcance/socratic-opencode/.student.sid"
SKEPTIC_SID_FILE="/home/allcance/socratic-opencode/.skeptic.sid"
MODERATOR_SID_FILE="/home/allcance/socratic-opencode/.moderator.sid"
# Wipe stale sessions so each run starts fresh.
rm -f "$SOCRATES_SID_FILE" "$STUDENT_SID_FILE" "$SKEPTIC_SID_FILE" "$MODERATOR_SID_FILE"

MAX_TURNS=12
PAUSE_BETWEEN=3
# Lines of transcript passed to moderator per call (tunable).
MODERATOR_WINDOW="${MODERATOR_WINDOW:-6}"
SEED='What is justice, and is it the same as fairness?'

SOCRATES_MODEL="${SOCRATES_MODEL:-opencode/hy3-preview-free}"
STUDENT_MODEL="${STUDENT_MODEL:-opencode/hy3-preview-free}"
SKEPTIC_MODEL="${SKEPTIC_MODEL:-opencode/hy3-preview-free}"
MODERATOR_MODEL="${MODERATOR_MODEL:-opencode/hy3-preview-free}"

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
        "$prompt" 2>/dev/null)
  else
    full_output=$(opencode run \
        --agent "$agent" \
        --format json \
        --dangerously-skip-permissions \
        -m "$model" \
        "$prompt" 2>/dev/null)
    # Persist session ID so subsequent turns stay in the same conversation.
    printf '%s' "$(printf '%s' "$full_output" | jq -r '.sessionID // empty' | head -1)" > "$sid_file"
  fi

  printf '%s' "$full_output" \
    | jq -r 'select(.type=="text") | .part.text // empty' \
    | awk 'NF || prev{print; prev=NF} END{}'
}

# Ask the moderator who Socrates should question next.
# $1=last_questioned — used for round-robin fallback if parse fails.
# Returns "Theaetetus" or "Skeptic" on stdout. Writes moderator block to transcript.
pick_next_student () { local last_q="$1"
  local excerpt mod_out target
  # Pass last MODERATOR_WINDOW * 15 lines as a rough N-turn window.
  excerpt=$(tail -n "$((MODERATOR_WINDOW * 15))" "$TRANSCRIPT" 2>/dev/null \
            || echo "(transcript not yet available)")

  local mod_prompt="You are a dialogue moderator. Read the excerpt and decide who Socrates should question next to expose the sharpest contradiction or deepen the most productive tension.

Transcript excerpt:
$excerpt"

  mod_out=$(run_turn moderator "$MODERATOR_SID_FILE" "$mod_prompt" "$MODERATOR_MODEL")

  # Write moderator block to logs and transcript.
  echo -e "${C_M}── Moderator ──${C_R}\n$mod_out\n" >> "$MLOG"
  { echo "### Moderator"; echo "$mod_out"; echo; } >> "$TRANSCRIPT"

  # Parse first occurrence of either name (case-insensitive).
  target=$(echo "$mod_out" | grep -io '\(Theaetetus\|Skeptic\)' | head -1)

  if [[ -n "$target" ]]; then
    echo "$target"
  # Fallback: alternate from whoever was last questioned.
  elif [[ "$last_q" == "Theaetetus" ]]; then
    echo "Skeptic"
  else
    echo "Theaetetus"
  fi
}

turn=0
last_theaetetus=""
last_skeptic=""
last_socrates=""
last_questioned="Theaetetus"  # fallback starts Skeptic next on first failure

# ── Round 0: cold start — Socrates poses first question, both students answer ──
{ echo "## Round 0 — seed"; echo "$SEED"; echo; } >> "$TRANSCRIPT"
echo -e "${C_D}=== Round 0 — opening topic ===${C_R}\n${SEED}" >&2

SOC_PROMPT="The topic for our dialogue is: \"$SEED\"
You will be questioning two students: Theaetetus (earnest, idealist) and the Skeptic (empiricist, demands evidence).
Begin by asking your first probing question. Both students will hear it."

last_socrates=$(run_turn socrates "$SOCRATES_SID_FILE" "$SOC_PROMPT" "$SOCRATES_MODEL")
echo -e "${C_S}── Socrates ──${C_R}\n$last_socrates\n" >> "$SLOG"
echo -e "${C_S}── Socrates ──${C_R}\n$last_socrates" >&2
{ echo "## Socrates (opening)"; echo "$last_socrates"; echo; } >> "$TRANSCRIPT"

sleep "$PAUSE_BETWEEN"

# Theaetetus answers first (cold-start fixed order).
last_theaetetus=$(run_turn student "$STUDENT_SID_FILE" "$last_socrates" "$STUDENT_MODEL")
echo -e "${C_T}── Theaetetus (round 0) ──${C_R}\n$last_theaetetus\n" >> "$TLOG"
echo -e "${C_T}── Theaetetus (round 0) ──${C_R}\n$last_theaetetus" >&2
{ echo "### Theaetetus (round 0)"; echo "$last_theaetetus"; echo; } >> "$TRANSCRIPT"

sleep "$PAUSE_BETWEEN"

# Skeptic answers second (cold-start fixed order).
last_skeptic=$(run_turn skeptic "$SKEPTIC_SID_FILE" "$last_socrates" "$SKEPTIC_MODEL")
echo -e "${C_SK}── Skeptic (round 0) ──${C_R}\n$last_skeptic\n" >> "$SKLOG"
echo -e "${C_SK}── Skeptic (round 0) ──${C_R}\n$last_skeptic" >&2
{ echo "### Skeptic (round 0)"; echo "$last_skeptic"; echo; } >> "$TRANSCRIPT"

# ── Rounds 1+: moderator-driven ───────────────────────────────────────────────
while (( turn < MAX_TURNS )) && (( STOP == 0 )); do
  turn=$((turn+1))
  sleep "$PAUSE_BETWEEN"

  # Moderator picks target for this round.
  target=$(pick_next_student "$last_questioned")
  last_questioned="$target"
  echo -e "${C_M}[Moderator → $target]${C_R}" >&2

  # Socrates receives the target's last answer as context.
  if [[ "$target" == "Theaetetus" ]]; then
    soc_context="$last_theaetetus"
  else
    soc_context="$last_skeptic"
  fi

  SOC_PROMPT="The moderator directs you to question $target next.
$target's most recent answer: \"$soc_context\"
Ask your next probing question, directed at $target."

  last_socrates=$(run_turn socrates "$SOCRATES_SID_FILE" "$SOC_PROMPT" "$SOCRATES_MODEL")
  echo -e "${C_S}── Socrates → $target (turn $turn) ──${C_R}\n$last_socrates\n" >> "$SLOG"
  echo -e "${C_S}── Socrates → $target (turn $turn) ──${C_R}\n$last_socrates" >&2
  { echo "### Socrates → $target (turn $turn)"; echo "$last_socrates"; echo; } >> "$TRANSCRIPT"

  # Natural termination: Socrates declared aporia.
  if grep -q '\[DIALOGUE COMPLETE\]' <<< "$last_socrates"; then
    echo -e "${C_M}[Socrates declared dialogue complete — ending.]${C_R}" \
        | tee -a "$SLOG" "$TLOG" "$SKLOG" >/dev/null
    echo -e "${C_M}[Socrates declared dialogue complete — ending.]${C_R}" >&2
    break
  fi

  if (( STOP )); then break; fi
  sleep "$PAUSE_BETWEEN"

  # Chosen student answers.
  if [[ "$target" == "Theaetetus" ]]; then
    last_theaetetus=$(run_turn student "$STUDENT_SID_FILE" "$last_socrates" "$STUDENT_MODEL")
    if [[ -z "${last_theaetetus// }" ]]; then
      last_theaetetus="I need more time to think on this."
      echo -e "${C_M}[Theaetetus went silent — using placeholder]${C_R}" >&2
    fi
    echo -e "${C_T}── Theaetetus (turn $turn) ──${C_R}\n$last_theaetetus\n" >> "$TLOG"
    echo -e "${C_T}── Theaetetus (turn $turn) ──${C_R}\n$last_theaetetus" >&2
    { echo "### Theaetetus (turn $turn)"; echo "$last_theaetetus"; echo; } >> "$TRANSCRIPT"
  else
    last_skeptic=$(run_turn skeptic "$SKEPTIC_SID_FILE" "$last_socrates" "$SKEPTIC_MODEL")
    if [[ -z "${last_skeptic// }" ]]; then
      last_skeptic="I withhold judgment without sufficient evidence."
      echo -e "${C_M}[Skeptic went silent — using placeholder]${C_R}" >&2
    fi
    echo -e "${C_SK}── Skeptic (turn $turn) ──${C_R}\n$last_skeptic\n" >> "$SKLOG"
    echo -e "${C_SK}── Skeptic (turn $turn) ──${C_R}\n$last_skeptic" >&2
    { echo "### Skeptic (turn $turn)"; echo "$last_skeptic"; echo; } >> "$TRANSCRIPT"
  fi
done

echo -e "${C_D}── dialogue ended after $turn rounds (transcript: $TRANSCRIPT) ──${C_R}" \
    | tee -a "$SLOG" "$TLOG" "$SKLOG" >/dev/null
echo -e "${C_D}── dialogue ended after $turn rounds (transcript: $TRANSCRIPT) ──${C_R}" >&2
