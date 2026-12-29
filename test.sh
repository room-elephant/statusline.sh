#!/bin/bash
# Renders statusline.sh with sample payloads and runs install.sh in a throwaway
# home. Usage: ./test.sh
set -u
cd "$(dirname "$0")" || exit 1
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export HOME="$WORK/home" TMPDIR="$WORK/tmp" TZ=UTC
mkdir -p "$HOME/.claude" "$TMPDIR" "$WORK/java"
echo '<java.version>21</java.version>' > "$WORK/java/pom.xml"
CONF="$HOME/.claude/statusline.conf"
NOW=$(date +%s)
FAILED=0

pass() { echo "ok    $1"; }
fail() { echo "FAIL  $1"; shift; printf '      %s\n' "$@"; FAILED=1; }

# render RATE_LIMITS_JSON → $OUT, without colors; anything on stderr lands in $ERR
render() {
  OUT=$(printf '{"session_id":"t","model":{"display_name":"Opus"},"workspace":{"current_dir":"%s"},"cwd":"%s","transcript_path":"%s","cost":{"total_cost_usd":1.5},"rate_limits":%s}' \
      "$WORK/java" "$WORK/java" "$WORK/transcript.jsonl" "$1" \
    | /bin/bash ./statusline.sh 2>"$WORK/err" | sed $'s/\033\\[[0-9;]*m//g')
  ERR=$(cat "$WORK/err")
}
# check NAME EXPECTED_END: the last render ends with this and printed no errors
check() {
  if [[ "$OUT" == *"$2" ]] && [ -z "$ERR" ]; then pass "$1"
  else fail "$1" "expected end: $2" "got:          $OUT" "stderr:       $ERR"; fi
}
# window NAME PCT SECONDS_LEFT
window() { printf '"%s":{"used_percentage":%s,"resets_at":%s}' "$1" "$2" $(( NOW + $3 )); }

# ── statusline.sh ─────────────────────────────────────────────────────────────
render null
check "language and cost, no limits" "java 21  │  ◆ Opus · ░░░░░░░░ 0% · waiting  │  \$1.500"

# week half gone, with a few minutes of slack so slow runners don't matter
render "{$(window seven_day 30 302000)}"
check "below pace" "│  w 30%  │  \$1.500 · w ↓"
render "{$(window seven_day 48 302000)}"
check "on pace" "│  w 48%  │  \$1.500 · w ✓"
render "{$(window seven_day 60 302000)}"
check "too fast" "│  w 60%  │  \$1.500 · w out in 2d 8h"
render "{$(window seven_day 5 600000)}"
check "no pace early in the window" "│  w 5%  │  \$1.500"

render '{"five_hour":{"used_percentage":42,"resets_at":1000000}}'
check "5h gauge and reset time" "│  ◑ 42% · ↻ 13:46  │  \$1.500"

echo 'SHOW_WEEKLY=0' > "$CONF"
render "{$(window seven_day 30 302000)}"
check "SHOW_WEEKLY=0 hides the limit and its pace" "waiting  │  \$1.500"
echo 'SHOW_PACE=0' > "$CONF"
render "{$(window seven_day 30 302000)}"
check "SHOW_PACE=0 hides only the pace" "│  w 30%  │  \$1.500"
echo "EXTRA_COMMAND='echo extra line'" > "$CONF"
render null
check "EXTRA_COMMAND adds a line" "│  \$1.500"$'\nextra line'
echo "EXTRA_COMMAND='echo oops >&2; exit 1'" > "$CONF"
render null
check "a failing EXTRA_COMMAND adds nothing" "│  \$1.500"
rm "$CONF"

# fresh cache: read, never fetched. Also covers the GNU/BSD stat calls
echo '{"extra_usage":{"monthly_limit":1000,"used_credits":498,"utilization":49.8,"currency":"EUR","decimal_places":2}}' \
  > "$TMPDIR/claude-statusline-usage.json"
render null
check "monthly spend in the billed currency" "│  ◑ €5 / €10 · 49%  │  \$1.500"
echo '{"five_hour":{"utilization":0},"extra_usage":{"monthly_limit":1000,"used_credits":498,"utilization":49.8,"currency":"EUR","decimal_places":2}}' \
  > "$TMPDIR/claude-statusline-usage.json"
render null
check "no monthly spend on plans with a 5h quota" "waiting  │  \$1.500"

echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"mcp__github__get_me"}]}}' > "$WORK/transcript.jsonl"
render null
check "activity and MCP servers" "· running  │  \$1.500  │  github"

# ── install.sh ────────────────────────────────────────────────────────────────
SETTINGS="$HOME/.claude/settings.json"
TARGET="$HOME/.claude/statusline.sh"
echo '{"theme":"dark"}' > "$SETTINGS"
if /bin/bash ./install.sh >"$WORK/log" 2>&1 && cmp -s statusline.sh "$TARGET" && [ -x "$TARGET" ] \
   && [ "$(jq -r '.theme + " " + .statusLine.command' "$SETTINGS")" = "dark ~/.claude/statusline.sh" ]; then
  pass "install keeps existing settings"
else
  fail "install keeps existing settings" "$(cat "$WORK/log")"
fi

echo precious > "$WORK/linked"
rm "$TARGET"; ln -s "$WORK/linked" "$TARGET"
if ! /bin/bash ./install.sh >"$WORK/log" 2>&1 && [ "$(cat "$WORK/linked")" = precious ]; then
  pass "install refuses to write through a symlink"
else
  fail "install refuses to write through a symlink" "$(cat "$WORK/log")"
fi

exit "$FAILED"
