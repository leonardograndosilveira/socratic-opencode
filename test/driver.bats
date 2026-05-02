#!/usr/bin/env bats
# driver.bats — unit tests for driver.sh using stub_opencode.
#
# Dependency notes:
#   Tests 3, 4, 6, 8 require the Unit 1 refactor of driver.sh:
#     - REPO_ROOT derived from script location (not hardcoded)
#     - Empty Socrates / student output → exit 1 with error message
#     - opencode stderr captured to debug-*.log
#     - Synthesizer agent called at end; thesis-*.md + thesis-latest.md created
#
# Tests 1, 2, 5, 7 run against the current driver.sh.
#
# Run:  bats test/driver.bats
# Install bats:  sudo apt-get install -y bats  OR  npm install -g bats

# ---------------------------------------------------------------------------
# Setup / teardown
# ---------------------------------------------------------------------------

setup() {
  # Put the stub ahead of any real opencode binary.
  export PATH="$BATS_TEST_DIRNAME:$PATH"

  # SCRIPT_REPO: worktree containing driver.sh (this file's parent).
  SCRIPT_REPO="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"

  # DRIVER_WRITES_TO: where driver.sh currently puts its output files.
  # Pre-Unit-1: driver.sh has a hardcoded `cd` to the main repo root.
  # Post-Unit-1: driver.sh will use REPO_ROOT and write relative to itself,
  #              so SCRIPT_REPO and DRIVER_WRITES_TO will be the same.
  # We detect by grepping the cd line; fall back to SCRIPT_REPO.
  _hardcoded=$(grep -m1 '^cd ' "$SCRIPT_REPO/driver.sh" 2>/dev/null \
               | sed 's/^cd "//;s/"$//' || true)
  if [[ -n "$_hardcoded" && -d "$_hardcoded" ]]; then
    DRIVER_WRITES_TO="$_hardcoded"
  else
    DRIVER_WRITES_TO="$SCRIPT_REPO"
  fi
  export SCRIPT_REPO DRIVER_WRITES_TO

  # Zero out sleeps and cap turns for test speed.
  export PAUSE_BETWEEN=0
  export MAX_TURNS=1

  _clean_state
}

teardown() {
  _clean_state
}

_clean_state() {
  for dir in "$SCRIPT_REPO" "$DRIVER_WRITES_TO"; do
    [[ -z "$dir" ]] && continue
    rm -f "$dir"/.*.sid \
          "$dir"/transcript-*.md \
          "$dir"/debug-*.log \
          "$dir"/thesis-*.md \
          "$dir"/thesis-latest.md \
          "$dir"/*.log
  done
}

# ---------------------------------------------------------------------------
# Helper: run driver.sh via `run` with zero pause and explicit turn count.
# ---------------------------------------------------------------------------
run_driver() {
  run bash "$SCRIPT_REPO/driver.sh" -p 0 "$@"
}

# ---------------------------------------------------------------------------
# 1. Moderator first-line parse — valid name routes correctly
# ---------------------------------------------------------------------------
@test "moderator first-line 'Theaetetus' routes Socrates to question Theaetetus" {
  run_driver -t 1 -i "What is justice?"

  [ "$status" -eq 0 ]
  transcript=$(cat "$DRIVER_WRITES_TO"/transcript-*.md 2>/dev/null || true)
  # "Socrates → Theaetetus (turn 1)" proves routing, not just cold-start presence.
  [[ "$transcript" =~ "Socrates → Theaetetus (turn 1)" ]]
}

# ---------------------------------------------------------------------------
# 2. Moderator — both names in explanation, first-line name still wins
# ---------------------------------------------------------------------------
@test "moderator first-line wins even when explanation mentions both names" {
  export STUB_MODERATOR_BOTH_NAMES=1
  run_driver -t 1 -i "What is justice?"

  [ "$status" -eq 0 ]
  transcript=$(cat "$DRIVER_WRITES_TO"/transcript-*.md 2>/dev/null || true)
  # First-line "Theaetetus" must be the routing target, not Skeptic.
  [[ "$transcript" =~ "Socrates → Theaetetus (turn 1)" ]]
}

# ---------------------------------------------------------------------------
# 3. Empty Socrates output → exit 1   (REQUIRES UNIT 1)
# ---------------------------------------------------------------------------
@test "empty Socrates output causes exit 1 with error message" {
  export STUB_SOCRATES_EMPTY=1
  run_driver -t 1 -i "What is justice?"

  [ "$status" -eq 1 ]
  # Output must mention "error" or "empty" (case-insensitive).
  [[ "${output,,}" =~ "error" ]] || [[ "${output,,}" =~ "empty" ]]
}

# ---------------------------------------------------------------------------
# 4. Empty student output → exit 1   (REQUIRES UNIT 1)
# ---------------------------------------------------------------------------
@test "empty student (Theaetetus) output causes exit 1" {
  export STUB_STUDENT_EMPTY=1
  run_driver -t 1 -i "What is justice?"

  [ "$status" -eq 1 ]
}

# ---------------------------------------------------------------------------
# 5. Malformed moderator output → round-robin fallback, no crash
# ---------------------------------------------------------------------------
@test "unparseable moderator output falls back to round-robin without crashing" {
  export STUB_MODERATOR_GARBAGE=1
  run_driver -t 1 -i "What is justice?"

  # Must not crash.
  [ "$status" -eq 0 ]
  # Transcript must still be written.
  compgen -G "$DRIVER_WRITES_TO/transcript-*.md" >/dev/null
}

# ---------------------------------------------------------------------------
# 6. Stderr captured to debug log   (REQUIRES UNIT 1)
# ---------------------------------------------------------------------------
@test "opencode stderr is captured to a debug log file, not emitted to stdout" {
  # STUB_STDERR=1 makes all opencode calls write "connection error" to stderr
  # and exit 1.  The Unit 1 driver must redirect that stderr into debug-*.log.
  export STUB_STDERR=1
  run bash "$SCRIPT_REPO/driver.sh" -p 0 -t 0 -i "What is justice?"

  # A debug log must exist regardless of exit code.
  compgen -G "$DRIVER_WRITES_TO/debug-*.log" >/dev/null
  # "connection error" must NOT appear in stdout — it belongs in the log.
  [[ ! "$output" =~ "connection error" ]]
}

# ---------------------------------------------------------------------------
# 7. E2E happy path: transcript written with expected sections after 2 turns
# ---------------------------------------------------------------------------
@test "happy path: transcript file created with expected sections after 2 turns" {
  run_driver -t 2 -i "What is justice?"

  [ "$status" -eq 0 ]
  transcript=$(cat "$DRIVER_WRITES_TO"/transcript-*.md 2>/dev/null || true)

  # Round 0 seed header must be present.
  [[ "$transcript" =~ "## Round 0 — seed" ]]
  # Socrates must appear as a section heading.
  [[ "$transcript" =~ "Socrates" ]]
  # The seed question must be echoed into the transcript.
  [[ "$transcript" =~ "What is justice?" ]]
}

# ---------------------------------------------------------------------------
# 8. Thesis card written after dialogue   (REQUIRES UNIT 1)
# ---------------------------------------------------------------------------
@test "thesis-*.md and thesis-latest.md symlink are created after dialogue ends" {
  run_driver -t 1 -i "What is justice?"

  [ "$status" -eq 0 ]

  # At least one thesis-*.md must exist.
  compgen -G "$DRIVER_WRITES_TO/thesis-*.md" >/dev/null

  # thesis-latest.md must be a symlink pointing to a real file.
  [ -L "$DRIVER_WRITES_TO/thesis-latest.md" ]
  [ -f "$DRIVER_WRITES_TO/thesis-latest.md" ]
}
