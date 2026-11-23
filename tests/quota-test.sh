#!/usr/bin/env bash
# Offline fixtures for quota- and reset-aware automatic agent selection.
# Claude usage is served from a file:// URL through the real curl path, and a
# fake `codex app-server` answers account/rateLimits/read over stdio.
set -Eeuo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/harness-quota.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
command -v jq >/dev/null 2>&1 || { printf 'SKIP: jq is required for quota fixtures\n'; exit 0; }

mkdir -p "$TMP/bin" "$TMP/.claude" "$TMP/.codex" "$TMP/work"
now=$(date +%s)
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%S.056690+00:00; }

cat > "$TMP/bin/claude" <<'AGENT'
#!/usr/bin/env bash
printf 'FAKE_LAUNCHED claude %s\n' "$*"
AGENT
cat > "$TMP/bin/codex" <<AGENT
#!/usr/bin/env bash
if [[ "\${1:-}" == app-server ]]; then
    printf 'app-server\n' >> "$TMP/codex-app-server.log"
    while IFS= read -r line; do
        case "\$line" in
            *'"id":1'*) printf '{"jsonrpc":"2.0","id":1,"result":{}}\n' ;;
            *'"id":2'*) printf '{"jsonrpc":"2.0","id":2,"result":{"rateLimits":%s}}\n' "\$(cat "$TMP/codex-limits.json")" ;;
        esac
    done
    exit 0
fi
printf 'FAKE_LAUNCHED codex %s\n' "\$*"
AGENT
chmod +x "$TMP/bin/claude" "$TMP/bin/codex"

printf '{"claudeAiOauth":{"accessToken":"fixture-token","expiresAt":%d}}\n' "$(((now + 86400) * 1000))" > "$TMP/.claude/.credentials.json"
printf '{}\n' > "$TMP/.codex/auth.json"

# claude_usage WEEKLY_PERCENT WEEKLY_RESET_EPOCH [SCOPED_MODEL SCOPED_PERCENT]
claude_usage() {
    local scoped=''
    if [[ -n "${3:-}" ]]; then
        scoped=$(printf ',{"kind":"weekly_scoped","group":"weekly","percent":%s,"resets_at":"%s","scope":{"model":{"id":null,"display_name":"%s"},"surface":null},"is_active":true}' \
            "$4" "$(iso "$2")" "$3")
    fi
    printf '{"five_hour":null,"seven_day":{"utilization":%s,"resets_at":"%s"},"limits":[{"kind":"weekly_all","group":"weekly","percent":%s,"resets_at":"%s","scope":null,"is_active":true}%s]}\n' \
        "$1" "$(iso "$2")" "$1" "$(iso "$2")" "$scoped" > "$TMP/claude-usage.json"
}
# codex_usage PERCENT RESET_EPOCH
codex_usage() {
    printf '{"limitId":"codex","primary":{"usedPercent":%s,"windowDurationMins":10080,"resetsAt":%d},"secondary":null,"credits":{"hasCredits":true,"unlimited":false},"planType":"pro"}\n' \
        "$1" "$2" > "$TMP/codex-limits.json"
}

start() {
    env -u START_SH_AGENT -u TMUX -u CODEX_HOME -u CLAUDE_CONFIG_DIR START_SH_QUOTA=on HOME="$TMP" PATH="$TMP/bin:$PATH" XDG_CACHE_HOME="$TMP/cache" \
        START_SH_CONFIG="$TMP/absent-config" START_SH_PROFILE=safe \
        START_SH_UPDATE_POLICY=never START_SH_AGENT_UPDATE_POLICY=never \
        START_SH_CAPACITY_POLICY=off START_SH_QUOTA_CACHE_SECONDS=0 \
        START_SH_CLAUDE_USAGE_URL="file://$TMP/claude-usage.json" \
        START_SH_CLAUDE_MODEL=claude-opus-5-5 \
        HERDR_ENV=quota-fixture "$@" bash "$ROOT/start.sh" "${START_ARGS[@]}" < /dev/null
}
run() { START_ARGS=("$@"); start; }
run_env() { local -a envs=(); while [[ "$1" != -- ]]; do envs+=("$1"); shift; done; shift; START_ARGS=("$@"); start "${envs[@]}"; }
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
expect() { [[ "$1" == *"$2"* ]] || fail "$3: expected '$2' in: $1"; }
reject() { [[ "$1" != *"$2"* ]] || fail "$3: unexpected '$2' in: $1"; }

# 1. Claude is far over pace, Codex has headroom: bare `start` launches Codex.
claude_usage 92 $((now + 30 * 3600))
codex_usage 35 $((now + 49 * 3600))
output=$(run --no-update --no-agent-update 2>&1)
expect "$output" 'Auto-selected codex (more quota headroom)' 'headroom selection'
expect "$output" 'FAKE_LAUNCHED codex' 'headroom launch'
reject "$output" 'Which agent?' 'auto mode prompted'

# 2. A reading taken before its reset counts as 0% used. Claude reported 100%
# but its window reset an hour ago; Codex is exhausted for two more days.
claude_usage 100 $((now - 3600))
codex_usage 97 $((now + 48 * 3600))
json=$(run quota --json)
QUOTA_JSON="$json" python3 - <<'PY'
import json, os
q = json.loads(os.environ['QUOTA_JSON'])
claude = q['providers']['claude']
assert claude['state'] == 'available', claude
assert claude['windows'][0]['reset_passed'] is True and claude['windows'][0]['used_percent'] == 0, claude
assert claude['windows'][0]['reported_percent'] == 100, claude
assert q['providers']['codex']['state'] == 'exhausted', q
assert q['choice'] == 'claude' and q['reason'] == 'other-exhausted', q
PY
output=$(run --no-update --no-agent-update 2>&1)
expect "$output" 'FAKE_LAUNCHED claude' 'post-reset launch'

# 3. Model-scoped limits apply only to the model being launched.
claude_usage 20 $((now + 72 * 3600)) Opus 97
codex_usage 50 $((now + 72 * 3600))
json=$(run quota --json)
[[ $(jq -r '.providers.claude.state' <<< "$json") == exhausted ]] || fail "scoped Opus limit ignored for an Opus launch: $json"
[[ $(jq -r '.choice + ":" + .reason' <<< "$json") == codex:other-exhausted ]] || fail "scoped exhaustion did not route to codex: $json"
json=$(run_env START_SH_CLAUDE_MODEL=claude-fable-5-2 -- quota --json)
[[ $(jq -r '.providers.claude.state' <<< "$json") == available ]] || fail "Opus-scoped limit applied to Fable: $json"
[[ $(jq -r '.providers.claude.windows | length' <<< "$json") == 1 ]] || fail "unscoped windows wrong: $json"

# 4. Reset grace: 99% used but resetting in ten minutes is not exhausted.
claude_usage 99 $((now + 600))
codex_usage 99 $((now + 72 * 3600))
json=$(run quota --json)
[[ $(jq -r '.providers.claude.state' <<< "$json") == available ]] || fail "grace window ignored: $json"
[[ $(jq -r '.choice' <<< "$json") == claude ]] || fail "grace selection wrong: $json"

# 5. Every agent exhausted: exit 75 naming the earliest reset, launch nothing.
claude_usage 98 $((now + 20 * 3600))
codex_usage 99 $((now + 40 * 3600))
set +e
output=$(run --no-update --no-agent-update 2>&1)
status=$?
set -e
[[ $status -eq 75 ]] || fail "all-exhausted exit was $status: $output"
expect "$output" 'every agent is exhausted' 'all-exhausted message'
expect "$output" 'Earliest reset:' 'all-exhausted reset hint'
reject "$output" 'FAKE_LAUNCHED' 'all-exhausted launched'

# 6. An explicit agent is never overridden, only warned about (passive data).
output=$(run claude --no-update --no-agent-update 2>&1)
expect "$output" 'Warning: claude weekly 98%' 'explicit exhausted warning'
expect "$output" 'launching anyway as requested' 'explicit warning wording'
expect "$output" 'FAKE_LAUNCHED claude' 'explicit launch'

# 7. Preference margin keeps the preferred agent when the gap is small.
claude_usage 40 $((now + 84 * 3600))
codex_usage 38 $((now + 84 * 3600))
json=$(run quota --json)
[[ $(jq -r '.choice + ":" + .reason' <<< "$json") == claude:preference-within-margin ]] || fail "margin preference: $json"
json=$(run_env START_SH_AUTO_MARGIN=0 -- quota --json)
[[ $(jq -r '.choice' <<< "$json") == codex ]] || fail "zero margin did not pick the higher score: $json"

# 8. Unknown usage falls back to the pre-quota default without blocking.
mv "$TMP/.claude/.credentials.json" "$TMP/credentials.off"
mv "$TMP/.codex/auth.json" "$TMP/auth.off"
rm -rf "$TMP/cache"
output=$(run --no-update --no-agent-update 2>&1)
expect "$output" 'usage unavailable for every agent' 'unknown fallback notice'
expect "$output" 'defaulting to claude' 'unknown fallback default'
expect "$output" 'FAKE_LAUNCHED claude' 'unknown fallback launch'
output=$(run_env START_SH_QUOTA=off -- --no-update --no-agent-update 2>&1)
reject "$output" 'Quota:' 'quota off still probed'
mv "$TMP/credentials.off" "$TMP/.claude/.credentials.json"
mv "$TMP/auth.off" "$TMP/.codex/auth.json"

# 9. status is passive: it reads caches and session logs, never the network or
# an app-server, and reports the Codex session-log snapshot.
rm -rf "$TMP/cache" "$TMP/codex-app-server.log"
mkdir -p "$TMP/.codex/sessions/$(date +%Y/%m/%d)"
printf '{"timestamp":"%s","type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":12.0,"window_minutes":10080,"resets_at":%d},"secondary":null,"credits":{"has_credits":false,"unlimited":false},"plan_type":"pro"}}}\n' \
    "$(date -u -d "@$((now - 30))" +%Y-%m-%dT%H:%M:%S.000Z)" "$((now + 100 * 3600))" \
    > "$TMP/.codex/sessions/$(date +%Y/%m/%d)/rollout-fixture.jsonl"
json=$(run status --json)
[[ ! -e "$TMP/codex-app-server.log" ]] || fail 'status spawned codex app-server'
[[ $(jq -r '.quota.providers.codex.source' <<< "$json") == codex-session-log ]] || fail "session log not used: $json"
[[ $(jq -r '.quota.providers.claude.state' <<< "$json") == unknown ]] || fail "status fetched Claude usage: $json"
[[ $(jq -r '.agent + ":" + .agent_source' <<< "$json") == codex:auto ]] || fail "status auto agent: $json"

# 10. A resumed session is never auto-routed; auto cannot be combined with it.
set +e
output=$(run auto resume fixture-session 2>&1)
status=$?
set -e
[[ $status -eq 2 ]] || fail "auto resume exit was $status: $output"
expect "$output" 'belongs to one agent' 'auto resume message'
output=$(run resume fixture-session --no-update --no-agent-update 2>&1)
reject "$output" 'Auto-selected' 'resume was auto-routed'

# 11. Invalid settings are rejected.
set +e
output=$(run_env START_SH_AGENT_SELECTION=sometimes -- status 2>&1); status=$?
set -e
[[ $status -eq 2 ]] || fail "invalid selection accepted: $output"
set +e
output=$(run_env START_SH_QUOTA_EXHAUSTED_PERCENT=0 -- status 2>&1); status=$?
set -e
[[ $status -eq 2 ]] || fail "invalid threshold accepted: $output"

printf 'Quota fixture checks passed.\n'
