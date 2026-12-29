#!/bin/bash
input=$(cat)

# ── features (0/1) — defaults below, override via env or ~/.claude/statusline.conf
SHOW_TECH="${SHOW_TECH:-1}"          # language and version
SHOW_DIRTY="${SHOW_DIRTY:-1}"        # git dirty counts (staged/unstaged/untracked)
SHOW_ACTIVITY="${SHOW_ACTIVITY:-1}"  # waiting/running/thinking
SHOW_COST="${SHOW_COST:-1}"          # session cost
SHOW_MCP="${SHOW_MCP:-1}"            # connected MCP servers
SHOW_LIMITS="${SHOW_LIMITS:-1}"      # 5h rate-limit gauge (or monthly spend limit)
SHOW_WEEKLY="${SHOW_WEEKLY:-1}"      # weekly (7-day) rate-limit percentage
SHOW_PACE="${SHOW_PACE:-1}"          # ↓ / ✓ / out in 2d 15h, for each limit shown
FETCH_USAGE="${FETCH_USAGE:-1}"      # no limit in payload → fetch /api/oauth/usage (macOS, cached)
USAGE_TTL="${USAGE_TTL:-300}"        # seconds between usage fetches
SHOW_ONLY_TICKET="${SHOW_ONLY_TICKET:-1}" # show JIRA ticket ID instead of full branch name

# language labels — same overrides
LABEL_JAVA="${LABEL_JAVA:-java}"
LABEL_NODE="${LABEL_NODE:-node}"
LABEL_GO="${LABEL_GO:-go}"
LABEL_RUST="${LABEL_RUST:-rust}"
LABEL_PYTHON="${LABEL_PYTHON:-py}"

# command whose output goes on a line of its own — conf file only: a variable exported
# for another tool must not be run
EXTRA_COMMAND=""

[ -f "$HOME/.claude/statusline.conf" ] && source "$HOME/.claude/statusline.conf"

# ── colors ────────────────────────────────────────────────────────────────────
RESET=$'\033[0m'
BOLD=$'\033[1m'
BRIGHT_CYAN=$'\033[96m'
BRIGHT_YELLOW=$'\033[93m'
BRIGHT_MAGENTA=$'\033[95m'
BRIGHT_GREEN=$'\033[92m'
BRIGHT_RED=$'\033[91m'
ORANGE=$'\033[38;5;214m'
SALMON=$'\033[38;5;210m'
GRAY=$'\033[90m'

SEP="${RESET}  ${GRAY}│${RESET}  "
SPC="${RESET} ${GRAY}·${RESET} "
SP="${RESET} "

# ── input ─────────────────────────────────────────────────────────────────────
# \x1f delimiter: unlike tab, it's not IFS whitespace, so empty fields
# (e.g. no effort level) don't collapse and shift the ones after them
IFS=$'\x1f' read -r MODEL EFFORT CWD CTX_PCT COST_NUM SESSION_ID TRANSCRIPT LIMIT_PCT LIMIT_RESET SPEND_PCT SPEND_USED SPEND_MAX WEEK_PCT WEEK_RESET < <(
  jq -r '[
    (.model.display_name // "unknown" | gsub(" *\\(.*\\)$"; "")),
    (.effort.level // ""),
    (.cwd // "."),
    ((.context_window.used_percentage // 0) | floor | tostring),
    (.cost.total_cost_usd // 0 | tostring),
    (.session_id // ""),
    (.transcript_path // ""),
    ((.rate_limits.five_hour.used_percentage // -1) | floor | tostring),
    ((.rate_limits.five_hour.resets_at // 0) | tostring),
    ((.rate_limits.spend_limit.used_percentage // -1) | floor | tostring),
    ((.rate_limits.spend_limit.used_usd // "") | tostring),
    ((.rate_limits.spend_limit.limit_usd // "") | tostring),
    ((.rate_limits.seven_day.used_percentage // -1) | floor | tostring),
    ((.rate_limits.seven_day.resets_at // 0) | tostring)
  ] | join("\u001f")' <<< "$input"
)
printf -v COST "%.3f" "$COST_NUM"

# ── usage fallback ────────────────────────────────────────────────────────────
# claude.ai Enterprise (usage-based) seats get no rate_limits in the payload, but
# /usage's "$X / $Y spent" comes from GET /api/oauth/usage, which answers the
# Claude Code OAuth token. Only when the payload has no rate limits (5h window,
# 7d window or spend limit): refresh it in the background at most every USAGE_TTL
# seconds and render from the cache, so the statusline never waits on the network.
# The token is read from the macOS keychain per fetch, passed to curl on stdin (not argv)
# and never written to disk; only the response is cached.
SPEND_CUR='$'   # the payload's spend limit is always USD; the endpoint reports its own
USAGE_CACHE="${TMPDIR:-/tmp}/claude-statusline-usage.json"
refresh_usage() {
  local lock="$USAGE_CACHE.lock" tmp="$USAGE_CACHE.$$" token
  mkdir "$lock" 2>/dev/null || {
    # stale lock from a killed fetch: drop it after 2 min
    [ -n "$(find "$lock" -maxdepth 0 -mmin +2 2>/dev/null)" ] && rmdir "$lock"
    return
  }
  token=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null \
    | jq -r '.claudeAiOauth.accessToken // empty' 2>/dev/null)
  if [ -n "$token" ]; then
    printf 'Authorization: Bearer %s\n' "$token" \
      | curl -sS --max-time 10 -H @- -H "anthropic-beta: oauth-2025-04-20" \
          https://api.anthropic.com/api/oauth/usage -o "$tmp" 2>/dev/null \
      && jq -e '.extra_usage.monthly_limit' "$tmp" >/dev/null 2>&1 \
      && mv -f "$tmp" "$USAGE_CACHE"
  fi
  # touch even on failure so a broken fetch is retried after USAGE_TTL, not every render
  touch "$USAGE_CACHE"
  rm -f "$tmp"
  rmdir "$lock"
}
if [ "$SHOW_LIMITS" = 1 ] && [ "$FETCH_USAGE" = 1 ] \
   && [ "$LIMIT_PCT" -lt 0 ] 2>/dev/null && [ "$SPEND_PCT" -lt 0 ] 2>/dev/null \
   && [ "$WEEK_PCT" -lt 0 ] 2>/dev/null; then
  # GNU first: GNU's "stat -f" prints a filesystem report to stdout before failing
  CACHE_MTIME=$(stat -c %Y "$USAGE_CACHE" 2>/dev/null || stat -f %m "$USAGE_CACHE" 2>/dev/null || echo 0)
  if [ $(( $(date +%s) - CACHE_MTIME )) -ge "$USAGE_TTL" ]; then
    ( refresh_usage ) </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null
  fi
  if [ -s "$USAGE_CACHE" ]; then
    # a five_hour block means the plan has a 5h quota that's just idle (the payload
    # omits it then): show nothing rather than extra-usage spend
    IFS=$'\x1f' read -r SPEND_PCT SPEND_USED SPEND_MAX SPEND_CUR < <(
      jq -r 'select(.five_hour == null) | .extra_usage | select(.monthly_limit != null)
        | pow(10; .decimal_places) as $unit | [
        ((.utilization // -1) | floor | tostring),
        ((.used_credits // 0) / $unit | tostring),
        (.monthly_limit / $unit | tostring),
        (.currency | {USD: "$", EUR: "€", GBP: "£"}[.] // "\(.) ")
      ] | join("\u001f")' "$USAGE_CACHE" 2>/dev/null
    )
    : "${SPEND_PCT:=-1}"
  fi
fi

# ── SEC_PATH ──────────────────────────────────────────────────────────────────

# folder
FOLDER=$(echo "${CWD/$HOME/~}" | sed -E 's|([^/])[^/]*/|\1/|g')

# branch & dirty state
BRANCH=$(git -C "$CWD" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "no-git")
[ "$BRANCH" = "HEAD" ] && BRANCH=$(git -C "$CWD" rev-parse --short HEAD 2>/dev/null || echo "HEAD")
TICKET=""
[ "$SHOW_ONLY_TICKET" = 1 ] && [[ "$BRANCH" =~ ([A-Za-z]+-[0-9]+) ]] && TICKET=$(tr '[:lower:]' '[:upper:]' <<<"${BASH_REMATCH[1]}")
BRANCH_DISPLAY="${TICKET:-$BRANCH}"

DIRTY=""
if [ "$SHOW_DIRTY" = 1 ]; then
  STATUS=$(git -C "$CWD" status --porcelain 2>/dev/null)
  STAGED=$(grep -c '^[MADRCU]' <<< "$STATUS" || true)
  UNSTAGED=$(grep -c '^.[MD]' <<< "$STATUS" || true)
  UNTRACKED=$(grep -c '^??' <<< "$STATUS" || true)
  [ "$STAGED" -gt 0 ]    && DIRTY+="${BRIGHT_GREEN}●${STAGED}${RESET}"
  [ "$UNSTAGED" -gt 0 ]  && DIRTY+="${ORANGE}✚${UNSTAGED}${RESET}"
  [ "$UNTRACKED" -gt 0 ] && DIRTY+="${GRAY}?${UNTRACKED}${RESET}"
fi

BRANCH_PART="${BRIGHT_MAGENTA}⎇ ${BRANCH_DISPLAY}${RESET}"
[ -n "$DIRTY" ] && BRANCH_PART+=" ${DIRTY}"

# tech stack (reads config files, never runs runtimes)
_emit() { local label="$1" v="$2"; [ -n "$v" ] && echo "$label $v" || echo "$label"; }

detect_tech() {
  local dir="$1"
  if [ -f "$dir/pom.xml" ]; then
    local v
    v=$(grep -m1 '<java.version>\|maven.compiler.source' "$dir/pom.xml" 2>/dev/null | grep -oE '[0-9]+' | head -1)
    _emit "$LABEL_JAVA" "$v"; return
  fi
  if [ -f "$dir/build.gradle" ] || [ -f "$dir/build.gradle.kts" ]; then
    local v
    v=$(grep -shm1 'sourceCompatibility\|JavaVersion' "$dir/build.gradle" "$dir/build.gradle.kts" 2>/dev/null | grep -oE '[0-9]+' | head -1)
    _emit "$LABEL_JAVA" "$v"; return
  fi
  if [ -f "$dir/package.json" ]; then
    local v
    v=$(jq -r '.engines.node // .volta.node // ""' "$dir/package.json" 2>/dev/null | grep -oE '[0-9]+' | head -1)
    _emit "$LABEL_NODE" "$v"; return
  fi
  if [ -f "$dir/go.mod" ]; then
    local v
    v=$(awk '/^go /{print $2; exit}' "$dir/go.mod" 2>/dev/null)
    _emit "$LABEL_GO" "$v"; return
  fi
  if [ -f "$dir/Cargo.toml" ]; then
    local v
    v=$(grep -m1 '^edition' "$dir/Cargo.toml" 2>/dev/null | grep -oE '[0-9]+')
    _emit "$LABEL_RUST" "$v"; return
  fi
  if [ -f "$dir/pyproject.toml" ] || [ -f "$dir/requirements.txt" ] || [ -f "$dir/setup.py" ]; then
    local v
    { read -r v < "$dir/.python-version"; } 2>/dev/null; v="${v//[[:space:]]/}"
    [ -z "$v" ] && v=$(grep -m1 'python_requires\|python-requires' "$dir/pyproject.toml" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+' | head -1)
    _emit "$LABEL_PYTHON" "$v"; return
  fi
  echo ""
}
TECH_DISPLAY=""
if [ "$SHOW_TECH" = 1 ]; then
  TECH=$(detect_tech "$CWD")
  [ -n "$TECH" ] && TECH_DISPLAY="${ORANGE}${TECH}"
fi

# ── SEC_MODEL ─────────────────────────────────────────────────────────────────

# model & effort
MODEL_DISPLAY="$MODEL"
[[ -n "$EFFORT" ]] && MODEL_DISPLAY="${MODEL}  ${EFFORT}"

case "$MODEL" in
  *Haiku*)  MODEL_COLOR="$BRIGHT_GREEN" ;;
  *Sonnet*) MODEL_COLOR="$BRIGHT_CYAN" ;;
  *Opus*)   MODEL_COLOR="$ORANGE" ;;
  *Fable*)  MODEL_COLOR="$SALMON" ;;
  *)        MODEL_COLOR="$BRIGHT_CYAN" ;;
esac

# context bar
(( CTX_PCT > 100 )) && CTX_PCT=100
(( CTX_PCT < 0 ))   && CTX_PCT=0
_filled=$(( CTX_PCT * 8 / 100 ))
_empty=$(( 8 - _filled ))
printf -v BAR '%*s' "$_filled" ''; BAR="${BAR// /█}"
printf -v _ebar '%*s' "$_empty" ''; BAR+="${_ebar// /░}"
if [ "$CTX_PCT" -ge 80 ]; then
  CTX_COLOR="$BRIGHT_RED";   CTX_LABEL="!!${CTX_PCT}%"
elif [ "$CTX_PCT" -ge 50 ]; then
  CTX_COLOR="$ORANGE";       CTX_LABEL="~${CTX_PCT}%"
else
  CTX_COLOR="$BRIGHT_GREEN"; CTX_LABEL="${CTX_PCT}%"
fi

# activity (SEC_MODEL) — last user/assistant entry in the transcript tail
ACTIVITY=""
[ "$SHOW_ACTIVITY" = 1 ] && ACTIVITY="${GRAY}waiting"
if [ "$SHOW_ACTIVITY" = 1 ] && [ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ]; then
  # last user/assistant line → "type:first_content_block_type"; tr strips raw
  # control bytes (except \t) that would make jq reject the string
  TRANSCRIPT_STATE=$(tail -c 65536 "$TRANSCRIPT" 2>/dev/null \
    | grep -a '"type":"user"\|"type":"assistant"' | tail -n 1 \
    | tr '\000-\010\013\014\016-\037' ' ' \
    | jq -r '(.type // "") + ":" + (.message.content | if type == "array" then (.[0].type // "") else "" end)' 2>/dev/null)
  case "${TRANSCRIPT_STATE}" in
    assistant:text)             ACTIVITY="${GRAY}waiting" ;;
    assistant:tool_use)         ACTIVITY="${ORANGE}running" ;;
    assistant:thinking)         ACTIVITY="${BRIGHT_CYAN}thinking" ;;
    user:tool_result|user:text) ACTIVITY="${BRIGHT_CYAN}thinking" ;;
  esac
fi

# ── SEC_MCP ───────────────────────────────────────────────────────────────────
# Scan transcript for mcp__SERVER__TOOL patterns, incrementally: a cache file
# holds the last-scanned byte offset and the servers found so far, so each
# render only reads transcript bytes appended since the previous one.
# Excludes: auth-only servers, disabled servers from ~/.claude.json, all-caps placeholders.
MCP_DISPLAY=""
if [ "$SHOW_MCP" = 1 ] && [ -n "$TRANSCRIPT" ] && [ -f "$TRANSCRIPT" ]; then
  if [ -n "$SESSION_ID" ]; then
    CACHE_KEY="$SESSION_ID"
  else
    _base=$(basename "$CWD")
    CACHE_KEY="${_base//[^a-zA-Z0-9_-]/_}"
  fi
  MCP_CACHE="${TMPDIR:-/tmp}/.claude_state_${CACHE_KEY}_mcp"
  TSIZE=$(wc -c < "$TRANSCRIPT" 2>/dev/null | tr -d ' ')
  OFFSET=0 KNOWN=""
  [ -f "$MCP_CACHE" ] && read -r OFFSET KNOWN < "$MCP_CACHE" 2>/dev/null
  if ! [[ "$OFFSET" =~ ^[0-9]+$ ]] || [ "$OFFSET" -gt "$TSIZE" ]; then
    OFFSET=0; KNOWN=""
  fi

  NEW_SERVERS=$(tail -c +"$((OFFSET + 1))" "$TRANSCRIPT" 2>/dev/null \
    | grep -oE 'mcp__[a-zA-Z0-9_-]+__[a-zA-Z0-9_-]+' \
    | sed -E 's/^mcp__//' \
    | awk -F'__' '
      {
        srv = $1
        tool = $2
        if (srv ~ /^[A-Z_]+$/) next
        if (tool != "authenticate" && tool != "complete_authentication") connected[srv] = 1
      }
      END { for (s in connected) print s }
    ' \
    | sed -E 's/^claude_ai_//')
  SERVERS=$({ tr ',' '\n' <<< "$KNOWN"; printf '%s\n' "$NEW_SERVERS"; } \
    | grep -v '^$' | sort -u | paste -sd, -)
  printf '%s %s\n' "$TSIZE" "$SERVERS" > "$MCP_CACHE"

  if [ -n "$SERVERS" ]; then
    DISABLED_MCPS=$(jq -r --arg cwd "$CWD" \
      '.projects[$cwd].disabledMcpServers // [] | map(sub("^claude\\.ai "; "") | gsub(" "; "_")) | join("|")' \
      ~/.claude.json 2>/dev/null)
    MCP_LIST=$(tr ',' '\n' <<< "$SERVERS" \
      | grep -vE "^(server|${DISABLED_MCPS:-__nomatch__})$" \
      | paste -sd, -)
    [ -n "$MCP_LIST" ] && MCP_DISPLAY="${GRAY}${MCP_LIST//,/ · }${RESET}"
  fi
fi

# ── SEC_LIMITS ────────────────────────────────────────────────────────────────
# 5h rate-limit window: only present for Pro/Max after the first API response.
# Otherwise fall back to rate_limits.spend_limit, which Claude Code sends only
# behind a Claude gateway that reports a spend limit (e.g. "$86 / $750").
limit_color() {
  if [ "$1" -ge 80 ]; then
    printf '%s' "$BRIGHT_RED"
  elif [ "$1" -ge 50 ]; then
    printf '%s' "$ORANGE"
  else
    printf '%s' "$BRIGHT_GREEN"
  fi
}
# pace LABEL PCT RESET WINDOW → where the limit is heading if the average rate so
# far holds: "↓" (<90% used at reset), "✓" (90-100%) or "out in 2d 15h".
# Nothing in the first 10% of the window (too noisy).
pace() {
  local elapsed projected left text
  [ "$SHOW_PACE" = 1 ] && [ "$3" -gt 0 ] 2>/dev/null || return
  elapsed=$(( $4 - ($3 - $(date +%s)) ))
  [ "$elapsed" -ge $(( $4 / 10 )) ] && [ "$elapsed" -le "$4" ] || return
  projected=$(( $2 * $4 / elapsed ))
  if [ "$2" -ge 100 ]; then
    text="${BRIGHT_RED}out"
  elif [ "$projected" -gt 100 ]; then
    left=$(( (100 - $2) * elapsed / $2 / 60 ))   # minutes until 100%
    if [ "$left" -ge 1440 ]; then
      text="$(( left / 1440 ))d $(( left % 1440 / 60 ))h"
    elif [ "$left" -ge 60 ]; then
      text="$(( left / 60 ))h $(( left % 60 ))m"
    else
      text="${left}m"
    fi
    text="${BRIGHT_RED}out in ${text}"
  elif [ "$projected" -ge 90 ]; then
    text="${BRIGHT_GREEN}✓"
  else
    text="${GRAY}↓"
  fi
  printf '%s' "${SPC}${GRAY}$1 ${text}"
}
PACE_DISPLAY=""
LIMITS_DISPLAY=""
LIMIT_PREFIX=""
if [ "$LIMIT_PCT" -lt 0 ] 2>/dev/null && [ "$SPEND_PCT" -ge 0 ] 2>/dev/null; then
  LIMIT_PCT="$SPEND_PCT"
  LIMIT_RESET=0   # no reset date for the spend limit
  [ -n "$SPEND_USED" ] && [ -n "$SPEND_MAX" ] \
    && printf -v LIMIT_PREFIX '%s%.0f / %s%.0f · ' "$SPEND_CUR" "$SPEND_USED" "$SPEND_CUR" "$SPEND_MAX"
fi
if [ "$SHOW_LIMITS" = 1 ] && [ "$LIMIT_PCT" -ge 0 ] 2>/dev/null; then
  if [ "$LIMIT_PCT" -ge 95 ]; then
    LIMIT_ICON="●"
  elif [ "$LIMIT_PCT" -ge 70 ]; then
    LIMIT_ICON="◕"
  elif [ "$LIMIT_PCT" -ge 40 ]; then
    LIMIT_ICON="◑"
  elif [ "$LIMIT_PCT" -ge 10 ]; then
    LIMIT_ICON="◔"
  else
    LIMIT_ICON="○"
  fi
  LIMITS_DISPLAY="${RESET}${LIMIT_ICON} ${LIMIT_PREFIX}$(limit_color "$LIMIT_PCT")${LIMIT_PCT}%${RESET}"
  if [ "$LIMIT_RESET" -gt 0 ] 2>/dev/null; then
    RESET_TIME=$(date -r "$LIMIT_RESET" +%H:%M 2>/dev/null \
      || date -d "@$LIMIT_RESET" +%H:%M 2>/dev/null)
    [ -n "$RESET_TIME" ] && LIMITS_DISPLAY+="${SPC}${GRAY}↻ ${RESET_TIME}"
    PACE_DISPLAY+=$(pace "$LIMIT_ICON" "$LIMIT_PCT" "$LIMIT_RESET" 18000)
  fi
fi

# 7-day window: Pro/Max too, and still in the payload while the 5h window is idle
WEEKLY_DISPLAY=""
if [ "$SHOW_WEEKLY" = 1 ] && [ "$WEEK_PCT" -ge 0 ] 2>/dev/null; then
  WEEKLY_DISPLAY="${RESET}${GRAY}w $(limit_color "$WEEK_PCT")${WEEK_PCT}%${RESET}"
  PACE_DISPLAY+=$(pace w "$WEEK_PCT" "$WEEK_RESET" 604800)
fi

# ── output ────────────────────────────────────────────────────────────────────
SEC_PATH=""
SEC_PATH+="${BRIGHT_YELLOW}${FOLDER}"
SEC_PATH+="${SP}${BRANCH_PART}"
SEC_PATH+="${TECH_DISPLAY:+${SPC}${TECH_DISPLAY}}"

SEC_MODEL=""
SEC_MODEL+="${BOLD}${MODEL_COLOR}◆ ${MODEL_DISPLAY}"
SEC_MODEL+="${SPC}${CTX_COLOR}${BAR} ${CTX_LABEL}"
SEC_MODEL+="${ACTIVITY:+${SPC}${ACTIVITY}}"

SEC_COST=""
[ "$SHOW_COST" = 1 ] && SEC_COST="${GRAY}\$${COST}"
SEC_COST+="$PACE_DISPLAY"
SEC_COST="${SEC_COST#"$SPC"}"
SEC_COST=${SEC_COST:+${SEP}${SEC_COST}}

SEC_LIMITS="$LIMITS_DISPLAY"
SEC_LIMITS+="${WEEKLY_DISPLAY:+${SEC_LIMITS:+${SPC}}${WEEKLY_DISPLAY}}"
SEC_LIMITS=${SEC_LIMITS:+${SEP}${SEC_LIMITS}}

SEC_MCP=""
SEC_MCP+=${MCP_DISPLAY:+${SEP}${MCP_DISPLAY}}

echo "${SEC_PATH}${SEP}${SEC_MODEL}${SEC_LIMITS}${SEC_COST}${SEC_MCP}${RESET}"

# The command's job first prints its process group (set -m gives it one of its own), so
# that everything it started can be stopped if it fails or takes over a second. The NUL at
# the end marks success, so a job it leaves in the background is not waited for.
if [[ -n "$EXTRA_COMMAND" ]]; then
  exec 3< <(
    exec 2>/dev/null
    set -m
    {
      bash -c 'echo "$PPID"'
      cd "$CWD"
      bash -c "$EXTRA_COMMAND" <<< "$input" && printf '\0'
    } &
  )
  read -r -t 1 EXTRA_GROUP <&3
  if IFS= read -r -d '' -t 1 EXTRA <&3; then
    EXTRA="${EXTRA%$'\n'}"
    [[ -z "$EXTRA" ]] || printf '%s\n' "$EXTRA"
  elif [[ -n "$EXTRA_GROUP" ]]; then
    kill -- "-$EXTRA_GROUP" 2>/dev/null
  fi
  exec 3<&-
fi
