#!/usr/bin/env bash
set -Eeuo pipefail
export START_SH_CAPACITY_POLICY=off # Dispatch tests use separate capacity fixtures.

# Exercise the user-facing `start` command through its PATH-installed symlink.
# The disposable HOME and command doubles make the test independent of a live
# tmux server, installed agents, npm, network access, and the operator's HOME.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
START_SH="$ROOT/start.sh"
BASH_BIN_DIR=$(dirname "$(command -v bash)")
TMP=$(mktemp -d "${TMPDIR:-/tmp}/start-sh-interface-test.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_contains() {
    local expected=$1 actual=$2 description=$3
    [[ "$actual" == *"$expected"* ]] ||
        fail "$description (missing $(printf '%q' "$expected"))"
}

assert_not_contains() {
    local unexpected=$1 actual=$2 description=$3
    [[ "$actual" != *"$unexpected"* ]] ||
        fail "$description (found $(printf '%q' "$unexpected"))"
}

assert_file_contains() {
    local expected=$1 path=$2 description=$3
    grep -Fq -- "$expected" "$path" ||
        fail "$description (missing $(printf '%q' "$expected"))"
}

assert_file_not_exists() {
    local path=$1 description=$2
    [[ ! -e "$path" ]] || fail "$description ($path exists)"
}

setup_case() {
    local name=$1

    CASE_ROOT="$TMP/$name"
    CASE_HOME="$CASE_ROOT/home"
    FAKE_BIN="$CASE_ROOT/bin"
    LAUNCHER="$CASE_HOME/start.sh"
    PATH_VALUE="$CASE_HOME/.local/bin:$FAKE_BIN:$BASH_BIN_DIR:/usr/local/bin:/usr/bin:/bin"
    FAKE_TMUX_LOG="$CASE_ROOT/tmux.log"
    FAKE_AGENT_LOG="$CASE_ROOT/agent.log"
    CALLER_DIR="$CASE_ROOT/caller work"

    mkdir -p \
        "$CASE_HOME/.local/bin" \
        "$CASE_HOME/.tmux/plugins/tpm/bin" \
        "$FAKE_BIN" \
        "$CALLER_DIR"
    cp "$START_SH" "$LAUNCHER"
    chmod +x "$LAUNCHER"
    ln -s "$LAUNCHER" "$CASE_HOME/.local/bin/start"

    # Existing plugin-manager files keep the launcher on the local command
    # path; no clone or plugin installation is part of this interface test.
    printf '%s\n' '#!/usr/bin/env bash' 'exit 0' \
        > "$CASE_HOME/.tmux/plugins/tpm/bin/install_plugins"
    chmod +x "$CASE_HOME/.tmux/plugins/tpm/bin/install_plugins"

    # Both agent doubles report a stable installed version and record real
    # launches. The launcher uses the basename so one script can stand in for
    # both commands without masking which agent was selected.
    printf '%s\n' \
        '#!/usr/bin/env bash' \
        'agent=${0##*/}' \
        'printf "%s" "$agent" >> "$FAKE_AGENT_LOG"' \
        'for arg in "$@"; do printf " <%s>" "$arg" >> "$FAKE_AGENT_LOG"; done' \
        'printf "\n" >> "$FAKE_AGENT_LOG"' \
        'if [[ "${1:-}" == --version ]]; then' \
        '    printf "%s 1.0.0\n" "$agent"' \
        'else' \
        '    printf "%s" "$agent"' \
        '    for arg in "$@"; do printf " <%s>" "$arg"; done' \
        '    printf "\n"' \
        'fi' > "$FAKE_BIN/agent"
    chmod +x "$FAKE_BIN/agent"
    ln -s agent "$FAKE_BIN/claude"
    ln -s agent "$FAKE_BIN/codex"

    # The launcher only needs a successful latest-version lookup for this
    # test; --no-update disables the separate launcher self-update request.
    printf '%s\n' \
        '#!/usr/bin/env bash' \
        'printf "1.0.0\n"' > "$FAKE_BIN/curl"
    chmod +x "$FAKE_BIN/curl"

    printf '%s\n' \
        '#!/usr/bin/env bash' \
        'if [[ "${1:-}" == view ]]; then' \
        '    printf "1.0.0\n"' \
        'fi' > "$FAKE_BIN/npm"
    chmod +x "$FAKE_BIN/npm"

    # Record every tmux argv. Bare-shell operations return the values the
    # launcher expects: no existing sessions, a stable server PID, and a
    # successful attach.
    printf '%s\n' \
        '#!/usr/bin/env bash' \
        '{' \
        '    printf "tmux"' \
        '    for arg in "$@"; do printf " <%s>" "$arg"; done' \
        '    printf "\n"' \
        '} >> "$FAKE_TMUX_LOG"' \
        'case "${1:-}" in' \
        '    has-session|list-sessions) exit 1 ;;' \
        '    display-message) printf "4242\n" ;;' \
        'esac' > "$FAKE_BIN/tmux"
    chmod +x "$FAKE_BIN/tmux"

    # OOM protection is best-effort; make its absence deterministic and quiet.
    printf '%s\n' \
        '#!/usr/bin/env bash' \
        'exit 1' > "$FAKE_BIN/sudo"
    chmod +x "$FAKE_BIN/sudo"
}

run_start() {
    local herdr=$1
    shift

    local output
    if ! output=$(
        {
            export HOME="$CASE_HOME" PATH="$PATH_VALUE"
            export FAKE_TMUX_LOG FAKE_AGENT_LOG
            unset TMUX START_SH_AGENT HERDR_PANE_ID
            if [[ "$herdr" == true ]]; then
                export HERDR_ENV=start-interface-test
            else
                unset HERDR_ENV
            fi
            hash -r
            cd "$CALLER_DIR"
            start "$@" < /dev/null
        } 2>&1
    ); then
        printf '%s\n' "$output" >&2
        fail "launcher invocation failed: $*"
    fi
    CASE_OUTPUT=$output
}

run_invalid() {
    local name=$1
    shift

    setup_case "$name"
    local output
    if output=$(
        {
            export HOME="$CASE_HOME" PATH="$PATH_VALUE"
            export FAKE_TMUX_LOG FAKE_AGENT_LOG
            unset TMUX HERDR_ENV HERDR_PANE_ID START_SH_AGENT
            hash -r
            cd "$CALLER_DIR"
            start "$@" < /dev/null
        } 2>&1
    ); then
        printf '%s\n' "$output" >&2
        fail "invalid launcher invocation unexpectedly succeeded: $*"
    fi
    CASE_OUTPUT=$output
}

echo 'Checking the PATH-installed command and non-interactive default...'
setup_case default
[[ "$(PATH="$PATH_VALUE" command -v start)" == "$CASE_HOME/.local/bin/start" ]] ||
    fail 'start was not resolved from the PATH-installed symlink'
run_start false --no-update
assert_contains 'No TTY and no --agent/START_SH_AGENT given - defaulting to claude.' \
    "$CASE_OUTPUT" 'missing non-interactive claude default'
assert_contains 'Creating tmux session: alpha (agent: claude)' \
    "$CASE_OUTPUT" 'default did not select claude for tmux'
assert_file_contains \
    'tmux <has-session> <-t> <alpha>' "$FAKE_TMUX_LOG" \
    'default did not probe the first tmux session name'
assert_file_contains \
    'tmux <-f> <'"$CASE_HOME"'/.tmux/tmux.conf> <new-session> <-d> <-s> <alpha> <-c> <'"$CALLER_DIR"'>' \
    "$FAKE_TMUX_LOG" 'default did not create a tmux session in the caller directory'
assert_file_contains \
    'unset CLAUDECODE && exec claude --dangerously-skip-permissions --model claude-opus-5-5 --effort high' \
    "$FAKE_TMUX_LOG" 'default did not send the Claude command to tmux'
assert_not_contains 'exec codex' "$(<"$FAKE_TMUX_LOG")" \
    'default unexpectedly dispatched Codex'
[[ "$(readlink "$CASE_HOME/.local/bin/start")" == "$LAUNCHER" ]] ||
    fail 'PATH command symlink points at the wrong deployed file'

echo 'Checking explicit working-directory selection...'
setup_case explicit-workdir
EXPLICIT_DIR="$CALLER_DIR/selected work"
mkdir -p "$EXPLICIT_DIR"
run_start false claude --no-update -C 'selected work'
assert_file_contains \
    'tmux <-f> <'"$CASE_HOME"'/.tmux/tmux.conf> <new-session> <-d> <-s> <alpha> <-c> <'"$EXPLICIT_DIR"'>' \
    "$FAKE_TMUX_LOG" '--workdir did not control the tmux working directory'

echo 'Checking positional Codex dispatch through tmux...'
setup_case codex-tmux
run_start false codex --no-update
assert_contains 'Creating tmux session: alpha (agent: codex)' \
    "$CASE_OUTPUT" 'positional codex did not select Codex'
assert_file_contains \
    'unset CLAUDECODE && exec codex --dangerously-bypass-approvals-and-sandbox --model gpt-6.1-sol -c model_reasoning_effort=\"high\"' \
    "$FAKE_TMUX_LOG" 'positional codex was not sent to tmux'
assert_not_contains 'exec claude' "$(<"$FAKE_TMUX_LOG")" \
    'positional codex unexpectedly dispatched Claude'

echo 'Checking resume dispatch and tmux-safe session quoting...'
setup_case codex-resume-tmux
run_start false codex --resume 'thread name; still-one-argument' --no-update
assert_contains 'Creating tmux session: alpha (agent: codex)' \
    "$CASE_OUTPUT" 'resumed Codex session did not select Codex'
assert_file_contains \
    'unset CLAUDECODE && exec codex resume --dangerously-bypass-approvals-and-sandbox --model gpt-6.1-sol -c model_reasoning_effort=\"high\" thread\ name\;\ still-one-argument' \
    "$FAKE_TMUX_LOG" 'Codex resume value was not safely sent through tmux'

echo 'Checking direct agent execution inside a herdr pane...'
setup_case codex-herdr
run_start true codex --resume 019dbf76-c928-76b3-84b9-6d8b14fdb99c --no-update
assert_contains 'Detected herdr pane unknown - skipping nested tmux session.' \
    "$CASE_OUTPUT" 'herdr pane was not detected'
assert_contains \
    'codex <resume> <--dangerously-bypass-approvals-and-sandbox> <--model> <gpt-6.1-sol> <-c> <model_reasoning_effort="high"> <019dbf76-c928-76b3-84b9-6d8b14fdb99c>' \
    "$(<"$FAKE_AGENT_LOG")" 'Codex resume command was not executed directly'
assert_file_not_exists "$FAKE_TMUX_LOG" \
    'herdr dispatch unexpectedly invoked tmux'

setup_case claude-herdr
run_start true claude --resume 4dcb6804-7929-4ae4-92c6-cb0cc43b8290 --no-update
assert_contains \
    'claude <--dangerously-skip-permissions> <--model> <claude-opus-5-5> <--effort> <high> <--resume> <4dcb6804-7929-4ae4-92c6-cb0cc43b8290>' \
    "$(<"$FAKE_AGENT_LOG")" 'Claude resume command was not executed directly'
assert_file_not_exists "$FAKE_TMUX_LOG" \
    'resumed Claude herdr dispatch unexpectedly invoked tmux'

echo 'Checking positional resume aliases...'
setup_case codex-positional-resume-tmux
EXPLICIT_DIR="$CALLER_DIR/selected work"
mkdir -p "$EXPLICIT_DIR"
run_start false codex resume 'thread name; still-one-argument' -C 'selected work' \
    --no-update --no-agent-update -- --search 'two words'
assert_file_contains \
    'unset CLAUDECODE && exec codex resume --dangerously-bypass-approvals-and-sandbox --model gpt-6.1-sol -c model_reasoning_effort=\"high\" --search two\ words thread\ name\;\ still-one-argument' \
    "$FAKE_TMUX_LOG" 'positional Codex resume or pass-through arguments changed through tmux'
assert_file_contains \
    'tmux <-f> <'"$CASE_HOME"'/.tmux/tmux.conf> <new-session> <-d> <-s> <alpha> <-c> <'"$EXPLICIT_DIR"'>' \
    "$FAKE_TMUX_LOG" 'positional resume did not preserve workdir selection'

setup_case claude-positional-resume-herdr
printf -v RESUME_ID 'thread name; $(touch %q)' "$CASE_ROOT/injected"
run_start true claude resume "$RESUME_ID" --no-update --no-agent-update
assert_contains \
    "claude <--dangerously-skip-permissions> <--model> <claude-opus-5-5> <--effort> <high> <--resume> <$RESUME_ID>" \
    "$(<"$FAKE_AGENT_LOG")" 'positional Claude resume ID changed or split into multiple arguments'
assert_file_not_exists "$CASE_ROOT/injected" 'positional resume ID was evaluated'
assert_file_not_exists "$FAKE_TMUX_LOG" 'positional Herdr resume unexpectedly invoked tmux'

setup_case default-positional-resume
run_start true resume default-session --no-update --no-agent-update
assert_contains \
    'claude <--dangerously-skip-permissions> <--model> <claude-opus-5-5> <--effort> <high> <--resume> <default-session>' \
    "$(<"$FAKE_AGENT_LOG")" 'positional resume without an agent did not use the normal default'

setup_case flag-agent-positional-resume
run_start true --agent codex resume codex-session --no-update --no-agent-update
assert_contains \
    'codex <resume> <--dangerously-bypass-approvals-and-sandbox> <--model> <gpt-6.1-sol> <-c> <model_reasoning_effort="high"> <codex-session>' \
    "$(<"$FAKE_AGENT_LOG")" 'positional resume did not honor --agent'

echo 'Checking agent argument pass-through remains inert...'
setup_case passthrough-herdr
output=$(
    export HOME="$CASE_HOME" PATH="$PATH_VALUE" FAKE_TMUX_LOG FAKE_AGENT_LOG
    export HERDR_ENV=start-interface-test
    unset TMUX
    cd "$CALLER_DIR"
    start codex --no-update --no-agent-update -- --search 'value; $(touch /tmp/nope)' 2>&1
)
assert_contains \
    'codex <--dangerously-bypass-approvals-and-sandbox> <--model> <gpt-6.1-sol> <-c> <model_reasoning_effort="high"> <--search> <value; $(touch /tmp/nope)>' \
    "$(<"$FAKE_AGENT_LOG")" 'direct pass-through arguments changed or were evaluated'

setup_case passthrough-tmux
run_start false claude --no-update --no-agent-update -- --permission-mode plan 'two words'
assert_file_contains \
    'unset CLAUDECODE && exec claude --dangerously-skip-permissions --model claude-opus-5-5 --effort high --permission-mode plan two\ words' \
    "$FAKE_TMUX_LOG" 'tmux pass-through arguments were not shell-quoted'

echo 'Checking Herdr last-session handoff...'
setup_case resume-last
output=$(
    export HOME="$CASE_HOME" PATH="$PATH_VALUE" FAKE_TMUX_LOG FAKE_AGENT_LOG
    export HERDR_ENV=start-interface-test HERDR_RESUME_AGENT=codex HERDR_RESUME_ID='last thread; inert'
    unset TMUX START_SH_AGENT
    cd "$CALLER_DIR"
    start resume last --no-update --no-agent-update 2>&1
)
assert_contains \
    'codex <resume> <--dangerously-bypass-approvals-and-sandbox> <--model> <gpt-6.1-sol> <-c> <model_reasoning_effort="high"> <last thread; inert>' \
    "$(<"$FAKE_AGENT_LOG")" 'Herdr resume metadata did not select and resume Codex'

setup_case resume-last-missing
if output=$(
    export HOME="$CASE_HOME" PATH="$PATH_VALUE" FAKE_TMUX_LOG FAKE_AGENT_LOG HERDR_ENV=start-interface-test
    unset TMUX START_SH_AGENT HERDR_RESUME_AGENT HERDR_RESUME_ID
    cd "$CALLER_DIR"
    start codex --resume last --no-update --no-agent-update 2>&1
); then
    fail 'missing Herdr resume metadata was accepted'
fi
assert_contains 'Herdr did not provide HERDR_RESUME_ID' "$output" \
    'missing Herdr resume metadata was not actionable'

echo 'Checking invalid agent arguments...'
run_invalid unknown-agent nope --no-update
assert_contains "Error: unknown agent 'nope' (expected claude, codex, or auto)" \
    "$CASE_OUTPUT" 'unknown positional agent was accepted'
assert_file_not_exists "$FAKE_TMUX_LOG" \
    'unknown positional agent reached tmux'

run_invalid duplicate-agent claude codex --no-update
assert_contains 'Error: agent given twice: claude and codex' \
    "$CASE_OUTPUT" 'duplicate positional agents were accepted'
assert_file_not_exists "$FAKE_AGENT_LOG" \
    'duplicate positional agents reached an agent'

run_invalid unsupported-flag --agent llama --no-update
assert_contains "Error: unsupported --agent 'llama' (expected claude, codex, or auto)" \
    "$CASE_OUTPUT" 'unsupported --agent value was accepted'
assert_file_not_exists "$FAKE_TMUX_LOG" \
    'unsupported --agent value reached tmux'

run_invalid missing-resume codex --resume --no-update
assert_contains 'Error: --resume requires a session ID or name' \
    "$CASE_OUTPUT" 'missing resume value was accepted'
assert_file_not_exists "$FAKE_AGENT_LOG" \
    'missing resume value reached an agent'

for agent in claude codex; do
    run_invalid "$agent-positional-resume-missing" "$agent" resume
    assert_contains 'Error: resume requires a session ID or name' \
        "$CASE_OUTPUT" 'missing positional resume value was accepted'
    assert_file_not_exists "$FAKE_AGENT_LOG" 'missing positional resume value reached an agent'
    assert_file_not_exists "$FAKE_TMUX_LOG" 'missing positional resume value reached tmux'
done
for value in '' --no-update --; do
    run_invalid "positional-resume-invalid-value-${value:-empty}" resume "$value"
    assert_contains 'Error: resume requires a session ID or name' \
        "$CASE_OUTPUT" 'empty or option-like positional resume value was accepted'
    assert_file_not_exists "$FAKE_AGENT_LOG" 'invalid positional resume value reached an agent'
    assert_file_not_exists "$FAKE_TMUX_LOG" 'invalid positional resume value reached tmux'
done

run_invalid json-without-doctor --json
assert_contains 'Error: --json is only valid with start doctor, start status, or start quota' \
    "$CASE_OUTPUT" '--json was accepted without doctor'

run_invalid missing-workdir claude --workdir
assert_contains 'Error: --workdir requires a directory' \
    "$CASE_OUTPUT" 'missing workdir value was accepted'

echo 'start command interface regression tests passed.'
