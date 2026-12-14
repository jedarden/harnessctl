#!/usr/bin/env bash

# start.sh - Tmux + coding-agent launcher with self-update
#
# Run it as the `start` command: `start claude` or `start codex`. The deployed
# file stays ~/start.sh (the path self-update and the sync script key on);
# ~/.local/bin/start is a symlink to it, created by bootstrap.sh and, on hosts
# that predate it, by ensure_start_command below.
#
# Launches an interactive coding agent - claude or codex. On a bare shell it
# creates a phonetic-alphabet tmux session and starts the agent inside it.
# When something is already multiplexing - a herdr pane (HERDR_ENV, injected
# into every pane herdr spawns) or an existing tmux client ($TMUX) - it skips
# tmux entirely and execs the agent in the current pane instead of nesting.
#
# Canonical source: git.ardenone.com/jedarden/harnessctl.
# Releases are signed by OpenBao Transit and distributed through the read-only
# GitHub mirror. Install a deployed copy with install.sh; update it with
# `start update`. Bootstrap's launcher is a compatibility snapshot.
START_SH_VERSION="1.8.2"
REPO_URL="https://raw.githubusercontent.com/jedarden/harnessctl/main"
ARTIFACT_MANIFEST_FILE="artifact-manifest.txt"
ARTIFACT_SIGNATURE_FILE="artifact-manifest.sig"
ARTIFACT_TRUSTED_KEY_ID="bootstrap-rsa-2026-10"
ARTIFACT_TRUSTED_PUBLIC_KEY=$(cat <<'ARTIFACT_KEY'
-----BEGIN PUBLIC KEY-----
MIIBojANBgkqhkiG9w0BAQEFAAOCAY8AMIIBigKCAYEApNHGqYPfKvRpLulWXS8c
/VuKITatXEhDqrXY4/0ug9SqlZF8e/o3q6FVgbMqdRTniDOrhgx1mUcbzpFJ4Y6Z
ILcYmIEXne12A2BxHh2SF+9uXBAbwNdlEIXunybhGT4te32UKGGqRN7TdFpr6KsN
nSSNN2/WyvjL+ytqpa2KyguXkrGHSfwDdUDKDGYmL1eZHjhP2GrWxG6aI8EcMtfp
mAy/NUXxL2tOB8bGz+IPfTsycwcDqZ0mw59vQUy2+nUTnG/xQpWud6SXPMuSJoJ9
3tGGU24gz4vptPn7V/L3rGQp8Titgks0IxpwEXZV2T//wNEXBebGUGaoQfOrGSoC
AzELsxvleqZOKRJyP55Djqh5iELC9tF9yxmCmRLxYwUzYPz234Wf2E0Qi1Vo386e
VxyDwlCe9IIMEgejVkjseahaS5INmFjCoDjH7cZWY28MtTVy1u9/79n6wBkApJeQ
7AuWeqPskkNYJz18R2aRjER6/Ru+2gyXw5fnD3RbpLfzAgMBAAE=
-----END PUBLIC KEY-----
ARTIFACT_KEY
)
ARTIFACT_TRUSTED_KEY_IDS=("$ARTIFACT_TRUSTED_KEY_ID")
ARTIFACT_TRUSTED_PUBLIC_KEYS=("$ARTIFACT_TRUSTED_PUBLIC_KEY")

# Only the user's own configuration is sourced. It is arbitrary Bash and must
# be trusted like a shell startup file. Values can also be exported directly.
# The profile is intentionally a one-word data file, not executable shell.
# Existing deployments without one retain the original fleet-compatible
# behavior; the installer writes "safe" for new installations.
CALLER_WORKDIR="$(pwd -P 2>/dev/null || printf '%s' "$PWD")"
START_SH_PROFILE_PATH="${START_SH_PROFILE_PATH:-${XDG_CONFIG_HOME:-$HOME/.config}/harnessctl/profile}"
SELECTED_PROFILE_PATH="$START_SH_PROFILE_PATH"
PROFILE_FILE_VALUE=""
PROFILE_FILE_ERROR=""
if [[ -f "$START_SH_PROFILE_PATH" ]]; then
    mapfile -t profile_lines < "$START_SH_PROFILE_PATH"
    if [[ ${#profile_lines[@]} -eq 1 && "${profile_lines[0]}" =~ ^(safe|fleet)$ ]]; then
        PROFILE_FILE_VALUE="${profile_lines[0]}"
    else
        PROFILE_FILE_ERROR="profile must contain exactly one line: safe or fleet"
    fi
fi

START_SH_CONFIG="${START_SH_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/harnessctl/config.sh}"
SELECTED_CONFIG="$START_SH_CONFIG"
[[ ! -f "$SELECTED_CONFIG" ]] || source "$SELECTED_CONFIG"
START_SH_CONFIG="$SELECTED_CONFIG"
START_SH_PROFILE_PATH="$SELECTED_PROFILE_PATH"
UPDATE_REPO_URL="${START_SH_UPDATE_URL:-$REPO_URL}"

if [[ -z "${START_SH_PROFILE+x}" ]]; then
    if [[ -n "$PROFILE_FILE_VALUE" ]]; then
        START_SH_PROFILE="$PROFILE_FILE_VALUE"
    elif [[ -n "$PROFILE_FILE_ERROR" ]]; then
        START_SH_PROFILE="invalid"
    else
        START_SH_PROFILE="compatibility"
    fi
fi
case "$START_SH_PROFILE" in
    safe)
        START_SH_PERMISSION_MODE="${START_SH_PERMISSION_MODE:-default}"
        START_SH_UPDATE_POLICY="${START_SH_UPDATE_POLICY:-daily}"
        START_SH_AGENT_UPDATE_POLICY="${START_SH_AGENT_UPDATE_POLICY:-missing-only}"
        ;;
    fleet|compatibility)
        START_SH_PERMISSION_MODE="${START_SH_PERMISSION_MODE:-bypass}"
        START_SH_UPDATE_POLICY="${START_SH_UPDATE_POLICY:-always}"
        START_SH_AGENT_UPDATE_POLICY="${START_SH_AGENT_UPDATE_POLICY:-always}"
        ;;
    *)
        START_SH_PERMISSION_MODE="${START_SH_PERMISSION_MODE:-default}"
        START_SH_UPDATE_POLICY="${START_SH_UPDATE_POLICY:-never}"
        START_SH_AGENT_UPDATE_POLICY="${START_SH_AGENT_UPDATE_POLICY:-never}"
        ;;
esac
START_SH_STATE_DIR="${START_SH_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/harnessctl}"

# Launch defaults. Unset takes the value below; an explicitly empty value omits
# the flag so the agent's own configuration applies.
START_SH_CLAUDE_MODEL="${START_SH_CLAUDE_MODEL-claude-opus-5-5}"
START_SH_CLAUDE_EFFORT="${START_SH_CLAUDE_EFFORT-high}"
START_SH_CODEX_MODEL="${START_SH_CODEX_MODEL-gpt-6.1-sol}"
START_SH_CODEX_EFFORT="${START_SH_CODEX_EFFORT-high}"

# Automatic agent selection from subscription quota. See "Subscription quota
# and automatic agent selection" below for the scoring rules.
START_SH_AGENT_SELECTION="${START_SH_AGENT_SELECTION:-auto}"
START_SH_QUOTA="${START_SH_QUOTA:-on}"
START_SH_QUOTA_EXHAUSTED_PERCENT="${START_SH_QUOTA_EXHAUSTED_PERCENT:-95}"
START_SH_QUOTA_RESET_GRACE_MINUTES="${START_SH_QUOTA_RESET_GRACE_MINUTES:-30}"
START_SH_QUOTA_TIMEOUT_SECONDS="${START_SH_QUOTA_TIMEOUT_SECONDS:-5}"
START_SH_QUOTA_CACHE_SECONDS="${START_SH_QUOTA_CACHE_SECONDS:-90}"
START_SH_QUOTA_COUNT_CREDITS="${START_SH_QUOTA_COUNT_CREDITS:-false}"
START_SH_AUTO_PREFER="${START_SH_AUTO_PREFER:-claude}"
START_SH_AUTO_MARGIN="${START_SH_AUTO_MARGIN:-5}"
START_SH_CLAUDE_USAGE_URL="${START_SH_CLAUDE_USAGE_URL:-https://api.anthropic.com/api/oauth/usage}"
START_SH_CLAUDE_CREDENTIALS="${START_SH_CLAUDE_CREDENTIALS:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json}"
START_SH_CLAUDE_USAGE_CACHE="${START_SH_CLAUDE_USAGE_CACHE:-$HOME/.cache/claude-usage/usage.json}"
START_SH_CODEX_HOME="${START_SH_CODEX_HOME:-${CODEX_HOME:-$HOME/.codex}}"
QUOTA_CACHE_DIR="${START_SH_QUOTA_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/harnessctl/quota}"

usage() {
    cat <<'USAGE'
Usage: start [claude|codex|auto] [--agent claude|codex|auto] [--resume <session|last>] [-C <directory>] [--no-update] [--no-agent-update] [--force-capacity] [--wait] [-- ARGS...]
       start [claude|codex] resume <session|last> [OPTIONS] [-- ARGS...]
       start update
       start doctor [--json] [--offline]
       start status [--json]
       start quota [--json]
       start --version | --help

  claude | codex   Coding agent to launch, e.g. `start codex`. Equivalent to
                   --agent <name>; giving both with different values is an error.
  auto             Choose the agent from subscription quota (the default when
                   no agent is named): reads Claude and Codex usage, accounts
                   for each window's reset time, and launches the one with more
                   headroom. A named agent is never overridden; it only warns
                   when that subscription is exhausted.
  --agent <name>   Coding agent to launch: claude, codex, or auto.
                   Also settable via the START_SH_AGENT environment variable.
                   When usage cannot be read (or START_SH_AGENT_SELECTION=prompt)
                   start prompts on a TTY and otherwise defaults to claude, so
                   scripted or piped invocations never block on the prompt.
  resume <id>, --resume <id>
                   Resume the named session. Use `last` in a Herdr pane when
                   HERDR_RESUME_ID (and optionally HERDR_RESUME_AGENT) is set.
                   Translates to the selected agent's native resume syntax.
  --workdir <dir>, -C <dir>
                   Launch in this directory. Defaults to the caller's current
                   directory. Also settable via START_SH_WORKDIR.
  --no-update      Skip the start self-update check.
  --no-agent-update
                   Use the installed agent without installing or updating it.
  --force-capacity Launch despite an unavailable or failed capacity check.
  --wait           In auto mode, when every agent is exhausted, sleep until the
                   earliest quota reset and launch then instead of exiting 75.
  -- ARGS...       Pass the remaining arguments unchanged to the selected agent.
  update           Update only the launcher; do not launch or update an agent.
  doctor           Check the launcher, dependencies, configuration, agents,
                   PATH installation, and signed update source without making
                   changes. Warnings do not make the command fail.
  status           Show resolved policy, context, paths, agent inventory, capacity,
                   and cached quota without update checks, network, or other changes.
  quota            Read live Claude and Codex usage and show which agent auto
                   mode would launch, without launching it.
  --offline        With doctor, skip the signed update-source network check.
  --json           Emit doctor, status, or quota as one JSON object.
  --version, -v    Print the start version and exit.
  --help, -h       Show this help and exit.
USAGE
}

# Captured before parsing so a self-update re-exec can replay the user's
# original flags (notably --agent) instead of dropping them.
ORIGINAL_ARGS=("$@")

SKIP_UPDATE=false
SKIP_AGENT_UPDATE=false
FORCE_CAPACITY=false
UPDATE_ONLY=false
DOCTOR_ONLY=false
STATUS_ONLY=false
QUOTA_ONLY=false
QUOTA_WAIT=false
DOCTOR_JSON=false
DOCTOR_OFFLINE=false
AGENT=""
POSITIONAL_AGENT=""
RESUME_SESSION=""
CLI_WORKDIR=""
AGENT_EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --version|-v)
            echo "start v${START_SH_VERSION}"
            exit 0
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        --no-update)
            SKIP_UPDATE=true
            shift
            ;;
        --no-agent-update)
            SKIP_AGENT_UPDATE=true
            shift
            ;;
        --force-capacity)
            FORCE_CAPACITY=true
            shift
            ;;
        update)
            if $UPDATE_ONLY || $DOCTOR_ONLY || $STATUS_ONLY || $QUOTA_ONLY; then
                echo "Error: only one command may be given" >&2
                exit 2
            fi
            UPDATE_ONLY=true
            shift
            ;;
        doctor)
            if $UPDATE_ONLY || $DOCTOR_ONLY || $STATUS_ONLY || $QUOTA_ONLY; then
                echo "Error: only one command may be given" >&2
                exit 2
            fi
            DOCTOR_ONLY=true
            shift
            ;;
        status)
            if $UPDATE_ONLY || $DOCTOR_ONLY || $STATUS_ONLY || $QUOTA_ONLY; then
                echo "Error: only one command may be given" >&2
                exit 2
            fi
            STATUS_ONLY=true
            shift
            ;;
        quota)
            if $UPDATE_ONLY || $DOCTOR_ONLY || $STATUS_ONLY || $QUOTA_ONLY; then
                echo "Error: only one command may be given" >&2
                exit 2
            fi
            QUOTA_ONLY=true
            shift
            ;;
        --wait)
            QUOTA_WAIT=true
            shift
            ;;
        --json)
            DOCTOR_JSON=true
            shift
            ;;
        --offline)
            DOCTOR_OFFLINE=true
            shift
            ;;
        --agent)
            if [[ -z "${2:-}" ]]; then
                echo "Error: --agent requires a value (claude, codex, or auto)" >&2
                exit 1
            fi
            AGENT="$2"
            shift 2
            ;;
        --agent=*)
            AGENT="${1#--agent=}"
            shift
            ;;
        resume|--resume)
            if [[ -z "${2:-}" || "$2" == -* ]]; then
                echo "Error: $1 requires a session ID or name" >&2
                exit 1
            fi
            RESUME_SESSION="$2"
            shift 2
            ;;
        --resume=*)
            RESUME_SESSION="${1#--resume=}"
            if [[ -z "$RESUME_SESSION" ]]; then
                echo "Error: --resume requires a session ID or name" >&2
                exit 1
            fi
            shift
            ;;
        --workdir|-C)
            if [[ -z "${2:-}" ]]; then
                echo "Error: $1 requires a directory" >&2
                exit 2
            fi
            CLI_WORKDIR="$2"
            shift 2
            ;;
        --workdir=*)
            CLI_WORKDIR="${1#--workdir=}"
            if [[ -z "$CLI_WORKDIR" ]]; then
                echo "Error: --workdir requires a directory" >&2
                exit 2
            fi
            shift
            ;;
        --)
            shift
            AGENT_EXTRA_ARGS=("$@")
            break
            ;;
        claude|codex|auto)
            if [[ -n "$POSITIONAL_AGENT" ]]; then
                echo "Error: agent given twice: $POSITIONAL_AGENT and $1" >&2
                exit 1
            fi
            POSITIONAL_AGENT="$1"
            shift
            ;;
        -*)
            echo "Error: unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
        *)
            echo "Error: unknown agent '$1' (expected claude, codex, or auto)" >&2
            usage >&2
            exit 1
            ;;
    esac
done

if $UPDATE_ONLY && { [[ -n "$AGENT$POSITIONAL_AGENT$RESUME_SESSION$CLI_WORKDIR" ]] || [[ ${#AGENT_EXTRA_ARGS[@]} -gt 0 ]]; }; then
    echo "Error: start update cannot be combined with an agent, resume session, or workdir" >&2
    exit 2
fi
if $DOCTOR_ONLY && { [[ -n "$AGENT$POSITIONAL_AGENT$RESUME_SESSION$CLI_WORKDIR" ]] || [[ ${#AGENT_EXTRA_ARGS[@]} -gt 0 ]]; }; then
    echo "Error: start doctor cannot be combined with an agent, resume session, or workdir" >&2
    exit 2
fi
if $STATUS_ONLY && { [[ -n "$AGENT$POSITIONAL_AGENT$RESUME_SESSION$CLI_WORKDIR" ]] || [[ ${#AGENT_EXTRA_ARGS[@]} -gt 0 ]]; }; then
    echo "Error: start status cannot be combined with an agent, resume session, workdir, or agent arguments" >&2
    exit 2
fi
if $QUOTA_ONLY && { [[ -n "$AGENT$POSITIONAL_AGENT$RESUME_SESSION$CLI_WORKDIR" ]] || [[ ${#AGENT_EXTRA_ARGS[@]} -gt 0 ]]; }; then
    echo "Error: start quota cannot be combined with an agent, resume session, workdir, or agent arguments" >&2
    exit 2
fi
if $DOCTOR_JSON && ! $DOCTOR_ONLY && ! $STATUS_ONLY && ! $QUOTA_ONLY; then
    echo "Error: --json is only valid with start doctor, start status, or start quota" >&2
    exit 2
fi
if $DOCTOR_OFFLINE && ! $DOCTOR_ONLY; then
    echo "Error: --offline is only valid with start doctor" >&2
    exit 2
fi
if $FORCE_CAPACITY && { $UPDATE_ONLY || $DOCTOR_ONLY || $STATUS_ONLY || $QUOTA_ONLY; }; then
    echo "Error: --force-capacity is only valid when launching an agent" >&2
    exit 2
fi
if $QUOTA_WAIT && { $UPDATE_ONLY || $DOCTOR_ONLY || $STATUS_ONLY || $QUOTA_ONLY; }; then
    echo "Error: --wait is only valid when launching an agent" >&2
    exit 2
fi

if [[ -n "$POSITIONAL_AGENT" ]]; then
    if [[ -n "$AGENT" && "$AGENT" != "$POSITIONAL_AGENT" ]]; then
        echo "Error: conflicting agents: '$POSITIONAL_AGENT' and --agent '$AGENT'" >&2
        exit 1
    fi
    AGENT="$POSITIONAL_AGENT"
fi
if [[ "$AGENT" == auto && -n "$RESUME_SESSION" ]]; then
    echo "Error: a resumed session belongs to one agent; name claude or codex instead of auto" >&2
    exit 2
fi

# Resolve symlinks so the script behaves identically whether it runs as
# ~/start.sh or through the `start` symlink on PATH (~/.local/bin/start).
# dirname of BASH_SOURCE[0] alone would name the symlink's directory, which
# would relocate the tmux config and point self-update at the wrong file.
SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || true)"
[[ -n "$SELF_PATH" ]] || SELF_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(dirname "$SELF_PATH")"
TMUX_DIR="$SCRIPT_DIR/.tmux"
TMUX_CONF="${START_SH_TMUX_CONF:-$TMUX_DIR/tmux.conf}"
TPM_DIR="$TMUX_DIR/plugins/tpm"
START_SH_WORKDIR="${CLI_WORKDIR:-${START_SH_WORKDIR:-$CALLER_WORKDIR}}"
if [[ "$START_SH_WORKDIR" != /* ]]; then
    START_SH_WORKDIR="$CALLER_WORKDIR/$START_SH_WORKDIR"
fi

# Verify a signed release manifest fetched from the raw distribution path.
# The public key is embedded in this launcher so a compromised or stale raw
# response cannot choose a new verification key. A future key rotation must
# ship a transition launcher that trusts both the old and new key while the
# manifest remains signed by the old key.
verify_artifact_manifest() {
    local directory=$1 manifest="$1/$ARTIFACT_MANIFEST_FILE"
    local signature="$1/$ARTIFACT_SIGNATURE_FILE" public_key="$1/public-key.pem"
    local key_id signature_key_id signature_value manifest_version trusted_public_key

    command -v curl >/dev/null 2>&1 || {
        echo "Update metadata error: curl is not installed." >&2
        return 1
    }
    command -v openssl >/dev/null 2>&1 || {
        echo "Update metadata error: openssl is not installed." >&2
        return 1
    }
    openssl version >/dev/null 2>&1 || {
        echo "Update metadata error: openssl exists but cannot run; check its shared libraries." >&2
        return 1
    }
    command -v base64 >/dev/null 2>&1 || {
        echo "Update metadata error: base64 is not installed." >&2
        return 1
    }
    command -v sha256sum >/dev/null 2>&1 || {
        echo "Update metadata error: sha256sum is not installed." >&2
        return 1
    }
    if ! curl -sfL --connect-timeout 5 --max-time 20 "$UPDATE_REPO_URL/$ARTIFACT_MANIFEST_FILE" > "$manifest" 2>/dev/null; then
        echo "Update metadata error: could not download $ARTIFACT_MANIFEST_FILE from the configured source." >&2
        return 1
    fi
    if ! curl -sfL --connect-timeout 5 --max-time 20 "$UPDATE_REPO_URL/$ARTIFACT_SIGNATURE_FILE" > "$signature" 2>/dev/null; then
        echo "Update metadata error: could not download $ARTIFACT_SIGNATURE_FILE from the configured source." >&2
        return 1
    fi
    mapfile -t key_ids < <(grep -E '^key_id=[A-Za-z0-9._-]+$' "$manifest" || true)
    if [[ ${#key_ids[@]} -ne 1 ]]; then
        echo "Update metadata error: the release manifest has no single valid key ID." >&2
        return 1
    fi
    key_id=${key_ids[0]#key_id=}
    trusted_public_key=""
    for key_index in "${!ARTIFACT_TRUSTED_KEY_IDS[@]}"; do
        if [[ "$key_id" == "${ARTIFACT_TRUSTED_KEY_IDS[$key_index]}" ]]; then
            trusted_public_key="${ARTIFACT_TRUSTED_PUBLIC_KEYS[$key_index]}"
            break
        fi
    done
    if [[ -z "$trusted_public_key" ]]; then
        echo "Update metadata error: release key '$key_id' is not trusted by this launcher." >&2
        return 1
    fi
    printf '%s\n' "$trusted_public_key" > "$public_key"

    mapfile -t signature_ids < <(grep -E '^key_id=[A-Za-z0-9._-]+$' "$signature" || true)
    if [[ ${#signature_ids[@]} -ne 1 ]]; then
        echo "Update metadata error: the detached signature has no single valid key ID." >&2
        return 1
    fi
    signature_key_id=${signature_ids[0]#key_id=}
    if [[ "$signature_key_id" != "$key_id" ]]; then
        echo "Update metadata error: manifest and signature key IDs differ." >&2
        return 1
    fi
    mapfile -t signatures < <(grep -E '^signature=[A-Za-z0-9+/]+=*$' "$signature" || true)
    if [[ ${#signatures[@]} -ne 1 ]]; then
        echo "Update metadata error: the detached signature payload is malformed." >&2
        return 1
    fi
    signature_value=${signatures[0]#signature=}
    if ! printf '%s' "$signature_value" | base64 --decode > "$directory/signature.bin" 2>/dev/null; then
        echo "Update metadata error: the detached signature is not valid base64." >&2
        return 1
    fi
    if ! openssl dgst -sha256 -verify "$public_key" -signature "$directory/signature.bin" "$manifest" >/dev/null 2>&1; then
        echo "Update metadata error: release manifest signature verification failed." >&2
        return 1
    fi

    if [[ "$(sed -n 's/^format=//p' "$manifest")" != "harnessctl-artifacts-v1" ]]; then
        echo "Update metadata error: the signed manifest uses an unsupported format." >&2
        return 1
    fi
    mapfile -t manifest_versions < <(grep -E '^version=[0-9]+\.[0-9]+\.[0-9]+$' "$manifest" || true)
    if [[ ${#manifest_versions[@]} -ne 1 ]]; then
        echo "Update metadata error: the signed manifest has no single semantic version." >&2
        return 1
    fi
    manifest_version=${manifest_versions[0]#version=}
    printf '%s\n' "$manifest_version"
}

manifest_artifact_hash() {
    local manifest=$1 artifact=$2
    mapfile -t hashes < <(grep -E "^artifact=${artifact//./\.} [0-9a-f]{64}$" "$manifest" || true)
    [[ ${#hashes[@]} -eq 1 ]] || return 1
    printf '%s\n' "${hashes[0]##* }"
}

verify_artifact_file() {
    local manifest=$1 artifact=$2 path=$3 expected actual payload_version
    expected=$(manifest_artifact_hash "$manifest" "$artifact") || return 1
    actual=$(sha256sum "$path" | awk '{print $1}') || return 1
    [[ "$actual" == "$expected" ]] || return 1
    if [[ "$artifact" == "start.sh" ]]; then
        mapfile -t payload_versions < <(grep -E '^START_SH_VERSION="[0-9]+\.[0-9]+\.[0-9]+"$' "$path" || true)
        [[ ${#payload_versions[@]} -eq 1 ]] || return 1
        payload_version=${payload_versions[0]#START_SH_VERSION=\"}
        payload_version=${payload_version%\"}
        [[ "$payload_version" == "$(grep -E '^version=' "$manifest" | cut -d= -f2)" ]] || return 1
    fi
}

# Diagnostics are launcher-only. The generated installer extracts verifier
# functions up to this marker and must not embed command-dispatch state.
DOCTOR_NAMES=()
DOCTOR_STATUSES=()
DOCTOR_DETAILS=()
DOCTOR_FAILURES=0
DOCTOR_WARNINGS=0

doctor_add() {
    local name=$1 status=$2 detail=$3
    DOCTOR_NAMES+=("$name")
    DOCTOR_STATUSES+=("$status")
    DOCTOR_DETAILS+=("$detail")
    case "$status" in
        fail) DOCTOR_FAILURES=$((DOCTOR_FAILURES + 1)) ;;
        warn) DOCTOR_WARNINGS=$((DOCTOR_WARNINGS + 1)) ;;
    esac
}

doctor_program() {
    local name=$1 importance=$2 executable=$3
    shift 3
    local output first_line
    if ! command -v "$executable" >/dev/null 2>&1; then
        doctor_add "$name" "$importance" "$executable is not installed"
        return
    fi
    if ! output=$("$executable" "$@" 2>&1); then
        doctor_add "$name" "$importance" "$executable exists but cannot run"
        return
    fi
    first_line=${output%%$'\n'*}
    [[ -n "$first_line" ]] || first_line="$executable is available"
    doctor_add "$name" pass "$first_line"
}

json_escape() {
    local value=$1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    value=${value//$'\n'/\\n}
    value=${value//$'\r'/\\r}
    value=${value//$'\t'/\\t}
    printf '%s' "$value"
}

# Linux process state is the liveness source. A process is counted once by PID,
# independently of whether it was started by Herdr, tmux, systemd, or a shell.
# The alternate roots make fixture tests deterministic; config.sh is trusted
# Bash, so these are deliberately not public CLI switches.
PROC_ROOT="${START_SH_PROC_ROOT:-/proc}"
CGROUP_ROOT="${START_SH_CGROUP_ROOT:-/sys/fs/cgroup}"
INVENTORY_PIDS=()
INVENTORY_AGENTS=()
INVENTORY_UIDS=()
INVENTORY_SESSION_IDS=()
INVENTORY_SESSION_EPOCHS=()
INVENTORY_COMPLETE=true
INVENTORY_CLAUDE=0
INVENTORY_CODEX=0

collect_agent_inventory() {
    local directory pid state uid key value agent arg0 arg1 mode comm
    local -a argv=()
    INVENTORY_PIDS=(); INVENTORY_AGENTS=(); INVENTORY_UIDS=(); INVENTORY_SESSION_IDS=(); INVENTORY_SESSION_EPOCHS=()
    INVENTORY_COMPLETE=true; INVENTORY_CLAUDE=0; INVENTORY_CODEX=0
    [[ -d "$PROC_ROOT" ]] || { INVENTORY_COMPLETE=false; return; }
    for directory in "$PROC_ROOT"/[0-9]*; do
        [[ -d "$directory" ]] || continue
        pid=${directory##*/}
        state=""; uid=""
        if [[ ! -r "$directory/status" ]]; then
            comm=""
            [[ ! -r "$directory/comm" ]] || read -r comm < "$directory/comm"
            case "$comm" in ''|claude|codex|node|nodejs|bun) INVENTORY_COMPLETE=false ;; esac
            continue
        fi
        while IFS=$'\t' read -r key value; do
            case "$key" in
                State:) state=${value%%[[:space:]]*} ;;
                Uid:) uid=${value%%[[:space:]]*} ;;
            esac
        done < "$directory/status"
        case "$state" in
            Z|X|x|I) continue ;;
            '')
                [[ -e "$directory" ]] || continue
                comm=""
                [[ ! -r "$directory/comm" ]] || read -r comm < "$directory/comm"
                case "$comm" in ''|claude|codex|node|nodejs|bun) INVENTORY_COMPLETE=false ;; esac
                continue
                ;;
        esac
        argv=()
        if [[ ! -r "$directory/cmdline" ]]; then
            comm=""
            [[ ! -r "$directory/comm" ]] || read -r comm < "$directory/comm"
            case "$comm" in ''|claude|codex|node|nodejs|bun) INVENTORY_COMPLETE=false ;; esac
            continue
        fi
        while IFS= read -r -d '' value; do argv+=("$value"); done < "$directory/cmdline"
        if [[ ${#argv[@]} -eq 0 ]]; then
            comm=""
            [[ ! -r "$directory/comm" ]] || read -r comm < "$directory/comm"
            case "$comm" in claude|codex|node|nodejs|bun) INVENTORY_COMPLETE=false ;; esac
            continue
        fi
        arg0=${argv[0]##*/}
        agent=""; mode=${argv[1]:-}
        case "$arg0" in
            claude|codex) agent=$arg0 ;;
            node|nodejs|bun)
                # npm-installed CLIs are Node entrypoints. Match their exact
                # package entrypoint, never arbitrary arguments or helpers.
                arg1=${argv[1]:-}
                case "$arg1" in
                    */@anthropic-ai/claude-code/cli.js) agent=claude; mode=${argv[2]:-} ;;
                    */@openai/codex/bin/codex.js) agent=codex; mode=${argv[2]:-} ;;
                esac
                ;;
        esac
        [[ -n "$agent" ]] || continue
        case "$agent:$mode" in
            codex:app-server|codex:mcp-server|codex:completion|codex:login|codex:logout|codex:apply|codex:features|codex:debug|\
            claude:mcp|claude:doctor|claude:install|claude:update|*:-h|*:--help|*:--version) continue ;;
        esac
        INVENTORY_PIDS+=("$pid")
        INVENTORY_AGENTS+=("$agent")
        INVENTORY_UIDS+=("${uid:-unknown}")
        INVENTORY_SESSION_IDS+=("")
        INVENTORY_SESSION_EPOCHS+=(0)
        if [[ "$agent" == claude ]]; then
            INVENTORY_CLAUDE=$((INVENTORY_CLAUDE + 1))
        else
            INVENTORY_CODEX=$((INVENTORY_CODEX + 1))
        fi
    done
    enrich_inventory_from_ccdash
}

# CCDash's existing SessionStart/SessionEnd registry adds identity when it can
# be proved to refer to the current process. It is not a liveness/count source:
# ended sessions can leave stale records, and agents can run without hooks.
enrich_inventory_from_ccdash() {
    local session_dir=${START_SH_SESSION_DIR:-$HOME/.ccdash/sessions}
    local boot="" ticks="" pid source session_id started epoch statline fields_start i process_start now
    local -a files=("$session_dir"/*.json) fields=()
    [[ -e "${files[0]}" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0
    command -v getconf >/dev/null 2>&1 || return 0
    [[ -r "$PROC_ROOT/stat" ]] || return 0
    while read -r source value; do
        [[ "$source" != btime ]] || { boot=$value; break; }
    done < "$PROC_ROOT/stat"
    ticks=$(getconf CLK_TCK 2>/dev/null || true)
    [[ "$boot" =~ ^[0-9]+$ && "$ticks" =~ ^[0-9]+$ && "$ticks" -gt 0 ]] || return 0
    now=$(date +%s)
    while IFS=$'\t' read -r pid source session_id started; do
        [[ "$pid" =~ ^[0-9]+$ && "$session_id" =~ ^[a-zA-Z0-9_.-]+$ ]] || continue
        [[ "$source" == claude || "$source" == codex ]] || continue
        epoch=$(date -u -d "$started" +%s 2>/dev/null || true)
        [[ "$epoch" =~ ^[0-9]+$ ]] || continue
        (( epoch <= now + 60 )) || continue
        for i in "${!INVENTORY_PIDS[@]}"; do
            [[ "${INVENTORY_PIDS[$i]}" == "$pid" && "${INVENTORY_AGENTS[$i]}" == "$source" ]] || continue
            [[ -r "$PROC_ROOT/$pid/stat" ]] || break
            IFS= read -r statline < "$PROC_ROOT/$pid/stat"
            [[ "$statline" == *') '* ]] || break
            fields_start=${statline##*) }
            read -r -a fields <<< "$fields_start"
            [[ "${fields[19]:-}" =~ ^[0-9]+$ ]] || break
            process_start=$((boot + fields[19] / ticks))
            # A new process at a reused PID starts after the old hook record.
            (( process_start <= epoch )) || break
            if (( epoch > INVENTORY_SESSION_EPOCHS[i] )); then
                INVENTORY_SESSION_IDS[$i]=$session_id
                INVENTORY_SESSION_EPOCHS[$i]=$epoch
            fi
            break
        done
    done < <(jq -r 'select((.pid | type) == "number" and (.source | type) == "string" and (.session_id | type) == "string" and (.started_at | type) == "string") | [.pid,.source,.session_id,.started_at] | @tsv' "${files[@]}" 2>/dev/null)
}

# Parse Linux CPU lists such as 0-3,8 without invoking Python or taskset.
cpu_list_count() {
    local list=$1 part first last total=0
    local -a parts
    IFS=, read -r -a parts <<< "$list"
    for part in "${parts[@]}"; do
        if [[ "$part" =~ ^[0-9]+$ ]]; then
            total=$((total + 1))
        elif [[ "$part" =~ ^([0-9]+)-([0-9]+)$ ]]; then
            first=${BASH_REMATCH[1]}; last=${BASH_REMATCH[2]}
            (( last >= first )) || return 1
            total=$((total + last - first + 1))
        else
            return 1
        fi
    done
    (( total > 0 )) || return 1
    printf '%d' "$total"
}

CAPACITY_CPU_MILLICORES=0
CAPACITY_CPU_LOAD_MILLICORES=0
CAPACITY_MEMORY_AVAILABLE_BYTES=0
CAPACITY_READY=false
CAPACITY_REASON=metrics-unavailable
CAPACITY_METRICS_COMPLETE=false

collect_capacity() {
    local key value unit path relative quota period limit current count cpus load whole fraction
    local cpu_milli=0 memory_available=0 load_milli=-1 cpu_seen=false memory_seen=false cgroup_complete=false
    collect_agent_inventory
    CAPACITY_CPU_MILLICORES=0; CAPACITY_CPU_LOAD_MILLICORES=0; CAPACITY_MEMORY_AVAILABLE_BYTES=0
    CAPACITY_READY=false; CAPACITY_REASON=metrics-unavailable
    CAPACITY_METRICS_COMPLETE=false

    if [[ -r "$PROC_ROOT/cpuinfo" ]]; then
        count=$(grep -c '^processor[[:space:]]*:' "$PROC_ROOT/cpuinfo" || true)
        if [[ "$count" =~ ^[0-9]+$ && "$count" -gt 0 ]]; then
            cpu_milli=$((count * 1000))
            cpu_seen=true
        fi
    fi
    if [[ -r "$PROC_ROOT/self/status" ]]; then
        while IFS=$'\t' read -r key value; do
            if [[ "$key" == Cpus_allowed_list: ]]; then
                cpus=$(cpu_list_count "$value" 2>/dev/null || true)
                if [[ "$cpus" =~ ^[0-9]+$ && "$cpus" -gt 0 ]] &&
                    (( cpu_milli == 0 || cpus * 1000 < cpu_milli )); then
                    cpu_milli=$((cpus * 1000))
                    cpu_seen=true
                fi
                break
            fi
        done < "$PROC_ROOT/self/status"
    fi
    if [[ -r "$PROC_ROOT/meminfo" ]]; then
        while read -r key value unit; do
            if [[ "$key" == MemAvailable: && "$value" =~ ^[0-9]+$ ]]; then
                memory_available=$((value * 1024))
                memory_seen=true
                break
            fi
        done < "$PROC_ROOT/meminfo"
    fi
    if [[ -r "$PROC_ROOT/loadavg" ]]; then
        read -r load value < "$PROC_ROOT/loadavg"
        if [[ "$load" =~ ^([0-9]{1,8})\.([0-9]{1,3})$ ]]; then
            whole=${BASH_REMATCH[1]}
            fraction=${BASH_REMATCH[2]}
            fraction=${fraction}000
            fraction=${fraction:0:3}
            load_milli=$((10#$whole * 1000 + 10#$fraction))
        fi
    fi

    # cgroup v2 constraints are hierarchical: an ancestor may be tighter than
    # the leaf. Use the smallest available CPU quota, cpuset, and free memory.
    if [[ -r "$PROC_ROOT/self/cgroup" && -r "$CGROUP_ROOT/cgroup.controllers" ]]; then
        while IFS=: read -r key value relative; do
            [[ "$key" == 0 && -z "$value" ]] && break
        done < "$PROC_ROOT/self/cgroup"
        if [[ "$key" == 0 && -z "$value" && "$relative" == /* && "$relative" != *..* && -d "$CGROUP_ROOT$relative" ]]; then
            cgroup_complete=true
            path="$CGROUP_ROOT$relative"
            while [[ "$path" == "$CGROUP_ROOT" || "$path" == "$CGROUP_ROOT/"* ]]; do
                if [[ -e "$path/cpu.max" && ! -r "$path/cpu.max" ]] ||
                   [[ -e "$path/cpuset.cpus.effective" && ! -r "$path/cpuset.cpus.effective" ]] ||
                   [[ -e "$path/memory.max" && ! -r "$path/memory.max" ]] ||
                   [[ -e "$path/memory.current" && ! -r "$path/memory.current" ]]; then
                    cgroup_complete=false
                fi
                if [[ -r "$path/cpu.max" ]]; then
                    read -r quota period < "$path/cpu.max"
                    if [[ "$quota" =~ ^[0-9]+$ && "$period" =~ ^[0-9]+$ && "$period" -gt 0 ]]; then
                        limit=$((quota * 1000 / period))
                        (( limit < cpu_milli )) && cpu_milli=$limit
                    fi
                fi
                if [[ -r "$path/cpuset.cpus.effective" ]]; then
                    read -r value < "$path/cpuset.cpus.effective"
                    cpus=$(cpu_list_count "$value" 2>/dev/null || true)
                    if [[ "$cpus" =~ ^[0-9]+$ && "$cpus" -gt 0 ]] && (( cpus * 1000 < cpu_milli )); then
                        cpu_milli=$((cpus * 1000))
                    fi
                fi
                if [[ -r "$path/memory.max" && -r "$path/memory.current" ]]; then
                    read -r limit < "$path/memory.max"
                    read -r current < "$path/memory.current"
                    if [[ "$limit" =~ ^[0-9]+$ && "$current" =~ ^[0-9]+$ ]]; then
                        value=$((limit - current))
                        (( value < 0 )) && value=0
                        (( value < memory_available )) && memory_available=$value
                    fi
                fi
                [[ "$path" != "$CGROUP_ROOT" ]] || break
                path=${path%/*}
                [[ -n "$path" ]] || break
            done
        fi
    fi
    CAPACITY_CPU_MILLICORES=$cpu_milli
    (( load_milli < 0 )) || CAPACITY_CPU_LOAD_MILLICORES=$load_milli
    CAPACITY_MEMORY_AVAILABLE_BYTES=$memory_available
    if ! $cpu_seen || ! $memory_seen || ! $cgroup_complete || (( load_milli < 0 )); then
        CAPACITY_REASON=metrics-unavailable
    elif ! $INVENTORY_COMPLETE; then
        CAPACITY_REASON=inventory-unavailable
    else
        CAPACITY_METRICS_COMPLETE=true
        local required_cpu=$(( load_milli + ${START_SH_AGENT_CPU_MILLICORES:-1000} + ${START_SH_CPU_RESERVE_MILLICORES:-0} ))
        local required_memory=$(( (${START_SH_AGENT_MEMORY_MIB:-1024} + ${START_SH_MEMORY_RESERVE_MIB:-512}) * 1048576 ))
        if (( required_cpu > cpu_milli )); then
            CAPACITY_REASON=cpu
        elif (( required_memory > memory_available )); then
            CAPACITY_REASON=memory
        else
            CAPACITY_READY=true
            CAPACITY_REASON=ready
        fi
    fi
    if [[ "${START_SH_CAPACITY_POLICY:-enforce}" == off ]]; then
        CAPACITY_READY=true
        CAPACITY_REASON=disabled
    fi
}

print_capacity_json() {
    local i comma=""
    printf '{"inventory":{"complete":%s,"counts":{"claude":%d,"codex":%d,"total":%d},"agents":[' \
        "$INVENTORY_COMPLETE" "$INVENTORY_CLAUDE" "$INVENTORY_CODEX" "${#INVENTORY_PIDS[@]}"
    for i in "${!INVENTORY_PIDS[@]}"; do
        printf '%s{"pid":%d,"uid":"%s","agent":"%s"' "$comma" \
            "${INVENTORY_PIDS[$i]}" "$(json_escape "${INVENTORY_UIDS[$i]}")" "${INVENTORY_AGENTS[$i]}"
        [[ -z "${INVENTORY_SESSION_IDS[$i]}" ]] || printf ',"session_id":"%s"' "${INVENTORY_SESSION_IDS[$i]}"
        printf '}'
        comma=,
    done
    printf ']},"capacity":{"ready":%s,"reason":"%s","cpu_millicores":%d,"cpu_load_millicores":%d,"memory_available_bytes":%d}}' \
        "$CAPACITY_READY" "$CAPACITY_REASON" "$CAPACITY_CPU_MILLICORES" "$CAPACITY_CPU_LOAD_MILLICORES" "$CAPACITY_MEMORY_AVAILABLE_BYTES"
}

# ---------------------------------------------------------------------------
# Subscription quota and automatic agent selection
# ---------------------------------------------------------------------------
# Claude and Codex subscriptions are metered in rolling windows (a 5-hour
# session window and/or a weekly window), each with its own reset time. When no
# agent is named, start reads both and launches the one with more usable
# headroom. Every number is taken relative to its reset:
#
#   * A reading taken before its window's reset time has since passed counts
#     as 0% used: a cached "100%" from before a reset must not block launch.
#   * score = remaining% - (share of the window still to run)%. Positive means
#     quota that would expire unused at the reset; the provider's score is its
#     tightest applicable window.
#   * A window at or above START_SH_QUOTA_EXHAUSTED_PERCENT is exhausted unless
#     it resets within START_SH_QUOTA_RESET_GRACE_MINUTES.
#
# Sources never put a credential in argv or output. Claude's OAuth token goes
# from the credentials file to curl as a stdin config line; Codex is asked
# through its own `codex app-server` (account/rateLimits/read), so its token
# never leaves Codex. Passive mode (status, explicit-agent warnings) reads only
# caches and Codex session logs and spawns nothing.

QUOTA_PROVIDERS=(claude codex)
QUOTA_DECISION=""
QUOTA_CHOICE=""
QUOTA_REASON=""

quota_mtime() {
    local value
    value=$(stat -c %Y "$1" 2>/dev/null) || value=0
    [[ "$value" =~ ^[0-9]+$ ]] || value=0
    printf '%s' "$value"
}

# Write stdin to a cache file atomically, mode 600.
quota_store() {
    local target=$1 tmp
    mkdir -p "${target%/*}" 2>/dev/null || return 1
    tmp=$(mktemp "${target}.XXXXXX" 2>/dev/null) || return 1
    chmod 600 "$tmp" 2>/dev/null
    if cat > "$tmp" && [[ -s "$tmp" ]] && mv -f "$tmp" "$target"; then
        return 0
    fi
    rm -f "$tmp"
    return 1
}

quota_claude_usage_shape='type == "object" and ((.limits | type) == "array" or (.five_hour | type) == "object" or (.seven_day | type) == "object")'

# Live Claude usage. The token is validated and turned into a curl config line
# inside jq, so it is never held in a shell variable, argv, or the transcript.
quota_claude_live() {
    local out=$1 creds=$START_SH_CLAUDE_CREDENTIALS result now
    command -v curl >/dev/null 2>&1 || return 1
    [[ -r "$creds" ]] || return 1
    now=$(date +%s)
    jq -e --argjson now_ms "$((now * 1000))" '
        (.claudeAiOauth // {}) | (.accessToken | type) == "string"
        and (.accessToken | test("^[A-Za-z0-9._~+/=-]+$"))
        and ((.expiresAt // 0) > $now_ms + 60000)' "$creds" >/dev/null 2>&1 || return 1
    result=$(jq -r '"header = \"Authorization: Bearer \(.claudeAiOauth.accessToken)\""' "$creds" 2>/dev/null |
        curl -sf --max-time "$START_SH_QUOTA_TIMEOUT_SECONDS" -K - \
            -H 'anthropic-beta: oauth-2025-04-20' -H "User-Agent: harnessctl/$START_SH_VERSION" \
            "$START_SH_CLAUDE_USAGE_URL" 2>/dev/null) || return 1
    jq -e "$quota_claude_usage_shape" <<< "$result" >/dev/null 2>&1 || return 1
    jq -c --argjson t "$now" '{source: "live", fetched_at: $t, data: .}' <<< "$result" > "$out" 2>/dev/null
}

# The usage-statusline keeps its own copy of the same document.
quota_claude_statusline() {
    local out=$1 file=$START_SH_CLAUDE_USAGE_CACHE
    [[ -r "$file" ]] || return 1
    jq -ce --argjson t "$(quota_mtime "$file")" \
        "select($quota_claude_usage_shape) | {source: \"statusline-cache\", fetched_at: \$t, data: .}" \
        "$file" > "$out" 2>/dev/null
}

quota_codex_normalize='def win: if type == "object" and (.usedPercent | type) == "number"
        then {used_percent: .usedPercent, window_minutes: .windowDurationMins, resets_at: .resetsAt} else null end;
    {primary: (.primary | win), secondary: (.secondary | win),
     credits: {has_credits: (.credits.hasCredits // false), unlimited: (.credits.unlimited // false)},
     plan_type: .planType}'

# Live Codex usage from Codex's own app-server. stdin is closed before the
# process is killed so the npm wrapper's native child exits with it.
quota_codex_live() {
    local out=$1 codex_home=$START_SH_CODEX_HOME line="" response="" pid fd_in fd_out end now
    command -v codex >/dev/null 2>&1 || return 1
    [[ -r "$codex_home/auth.json" ]] || return 1
    cd "$HOME" 2>/dev/null || return 1
    coproc QUOTA_CODEX { exec codex app-server 2>/dev/null; }
    pid=$QUOTA_CODEX_PID
    fd_in=${QUOTA_CODEX[1]}
    fd_out=${QUOTA_CODEX[0]}
    printf '%s\n' \
        "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"harnessctl\",\"version\":\"$START_SH_VERSION\"}}}" \
        '{"jsonrpc":"2.0","method":"initialized"}' \
        '{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}' >&"$fd_in" 2>/dev/null
    end=$((SECONDS + START_SH_QUOTA_TIMEOUT_SECONDS))
    while (( SECONDS < end )) && IFS= read -r -t "$((end - SECONDS))" line <&"$fd_out"; do
        [[ "$line" == *'"id":2'* ]] || continue
        response=$line
        break
    done
    exec {fd_in}>&-
    for _ in 1 2 3 4 5; do
        kill -0 "$pid" 2>/dev/null || break
        sleep 0.1
    done
    kill "$pid" 2>/dev/null
    wait "$pid" 2>/dev/null
    [[ -n "$response" ]] || return 1
    now=$(date +%s)
    jq -ce --argjson t "$now" "
        select(.id == 2) | .result.rateLimits | select(type == \"object\")
        | ($quota_codex_normalize) | select(.primary != null or .secondary != null)
        | {source: \"live\", fetched_at: \$t, data: .}" <<< "$response" > "$out" 2>/dev/null
}

# Newest rate-limit snapshot Codex itself wrote into a session log on this host.
quota_codex_session() {
    local out=$1 root=$START_SH_CODEX_HOME/sessions day dir file line
    local -a files
    [[ -d "$root" ]] || return 1
    for day in 0 1 2 3 4 5 6 7 8; do
        dir="$root/$(date -d "-$day day" +%Y/%m/%d 2>/dev/null)"
        [[ -d "$dir" ]] || continue
        mapfile -t files < <(ls -t "$dir"/rollout-*.jsonl 2>/dev/null | head -n 20)
        for file in "${files[@]}"; do
            line=$(tac "$file" 2>/dev/null | grep -m1 '"rate_limits":{') || continue
            jq -ce '
                def win: if type == "object" and (.used_percent | type) == "number"
                    then {used_percent, window_minutes, resets_at} else null end;
                (.timestamp | sub("\\.[0-9]+"; "") | fromdateiso8601) as $t
                | [.. | objects | select(has("rate_limits")) | .rate_limits | select(type == "object")][0]
                | {primary: (.primary | win), secondary: (.secondary | win),
                   credits: {has_credits: (.credits.has_credits // false), unlimited: (.credits.unlimited // false)},
                   plan_type}
                | select(.primary != null or .secondary != null)
                | {source: "codex-session-log", fetched_at: $t, data: .}' <<< "$line" > "$out" 2>/dev/null && return 0
        done
    done
    return 1
}

# quota_load PROVIDER MODE OUT: MODE is live or passive. A reading younger than
# START_SH_QUOTA_CACHE_SECONDS is reused; otherwise live mode asks the provider
# and falls back to the newest stale reading when that fails.
quota_load() {
    local provider=$1 mode=$2 out=$3 cache candidate now best="" best_time=-1 t
    cache=$QUOTA_CACHE_DIR/$provider.json
    now=$(date +%s)
    candidate=$(mktemp "${TMPDIR:-/tmp}/harnessctl-quota.XXXXXX") || return 1
    for source in cache passive-cache live fallback; do
        case "$source" in
            cache)
                [[ -s "$cache" ]] && cp "$cache" "$candidate" 2>/dev/null || continue
                ;;
            passive-cache)
                if [[ "$provider" == claude ]]; then
                    quota_claude_statusline "$candidate" || continue
                else
                    quota_codex_session "$candidate" || continue
                fi
                ;;
            live)
                [[ "$mode" == live ]] || break
                if quota_"$provider"_live "$candidate"; then
                    quota_store "$cache" < "$candidate"
                    cat "$candidate" > "$out"
                    rm -f "$candidate"
                    return 0
                fi
                continue
                ;;
            fallback) break ;;
        esac
        t=$(jq -r '.fetched_at // -1' "$candidate" 2>/dev/null) || continue
        [[ "$t" =~ ^[0-9]+$ ]] || continue
        if (( t > best_time )); then
            best_time=$t
            [[ -n "$best" ]] || best=$(mktemp "${TMPDIR:-/tmp}/harnessctl-quota.XXXXXX")
            cp "$candidate" "$best"
        fi
        # A fresh reading ends the search before any network or process work.
        if (( now - best_time < START_SH_QUOTA_CACHE_SECONDS )); then
            break
        fi
    done
    rm -f "$candidate"
    [[ -n "$best" ]] || return 1
    cat "$best" > "$out"
    rm -f "$best"
}

quota_evaluate_program='
def iso: try (sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601) catch null;
def num: if type == "number" then . else null end;
def claude_windows($model):
  .data as $d | ($model | ascii_downcase) as $m
  | if ($d.limits | type) == "array" and ($d.limits | length) > 0 then
      [ $d.limits[] | select(type == "object" and (.percent | type) == "number")
        | select(.scope == null
                 or ((.scope.model.display_name? // null) as $n
                     | ($n | type) == "string" and $m != "" and ($m | contains($n | ascii_downcase))))
        | {name: (if .scope == null then (.group // .kind) else "\(.group // "weekly") \(.scope.model.display_name)" end),
           used: .percent,
           resets_at: (if (.resets_at | type) == "string" then (.resets_at | iso) else null end),
           window: (if (.group // "") == "session" or ((.kind // "") | startswith("session")) then 18000 else 604800 end)} ]
    else
      [ (["5h", "five_hour", 18000, ""], ["weekly", "seven_day", 604800, ""],
         ["weekly Opus", "seven_day_opus", 604800, "opus"], ["weekly Sonnet", "seven_day_sonnet", 604800, "sonnet"]) as [$name, $key, $w, $scope]
        | $d[$key] | select(type == "object" and (.utilization | type) == "number")
        | select($scope == "" or ($m != "" and ($m | contains($scope))))
        | {name: $name, used: .utilization,
           resets_at: (if (.resets_at | type) == "string" then (.resets_at | iso) else null end),
           window: $w} ]
    end;
def codex_windows:
  [ .data.primary, .data.secondary | select(type == "object" and (.used_percent | type) == "number")
    | ((.window_minutes | num) // 10080) as $minutes
    | {name: (if $minutes >= 10080 then "weekly" elif $minutes % 60 == 0 then "\($minutes / 60 | floor)h" else "\($minutes)m" end),
       used: .used_percent, resets_at: (.resets_at | num), window: ($minutes * 60)} ];
def assess($now):
  map( (if .resets_at == null then null else .resets_at - $now end) as $left
       | ($left != null and $left <= 0) as $passed
       | (if $passed then 0 else .used end) as $used
       | (if $left == null then 1
          elif $passed then (1 - ((($now - .resets_at) % .window) / .window))
          else ([$left / .window, 1] | min) end) as $share
       | {name, used_percent: $used, reported_percent: .used, reset_passed: $passed,
          resets_at: (if $passed then null else .resets_at end),
          seconds_to_reset: (if $left == null or $passed then null else $left end),
          score: (((100 - $used) - 100 * $share) * 10 | round / 10),
          exhausted: ($used >= $threshold and ($left == null or $passed or $left > $grace))} );
def provider($name; $doc; $wins):
  ($wins | assess($now)) as $w
  | ($doc.data.credits // {}) as $credits
  | ($count_credits and (($credits.has_credits // false) or ($credits.unlimited // false))) as $paid
  | ([$w[] | select(.exhausted)]) as $ex
  | { installed: $installed[$name],
      source: ($doc.source // null),
      age_seconds: (if $doc.fetched_at == null then null else $now - $doc.fetched_at end),
      windows: $w,
      state: (if ($w | length) == 0 then "unknown" elif ($ex | length) > 0 and ($paid | not) then "exhausted" else "available" end),
      credits: $paid,
      score: (if ($w | length) == 0 then null else ([$w[].score] | min) end),
      binding: (if ($w | length) == 0 then null else ($w | min_by(.score) | .name) end),
      available_at: (if ($ex | length) == 0 then null else ([$ex[].resets_at // empty] | if length == 0 then null else max end) end) };
($claude[0] // {}) as $c | ($codex[0] // {}) as $x
| { claude: provider("claude"; $c; ($c | claude_windows($model))),
    codex: provider("codex"; $x; ($x | codex_windows)) } as $p
| ($only | if . == "" then ["claude", "codex"] else [.] end) as $names
| [ $names[] as $n | $p[$n] + {agent: $n} | select(.installed) ] as $ready
| ([ $ready[] | select(.state == "available") ] | sort_by(-.score)) as $available
| ([ $ready[] | select(.state == "unknown") ]) as $unknown
| (if ($available | length) > 0 then
     ($available[0]) as $best
     | ([ $available[] | select(.agent == $prefer) ][0] // null) as $preferred
     | if $preferred != null and ($best.score - $preferred.score) <= $margin
       then {choice: $prefer, reason: (if $best.agent == $prefer or ($available | length) == 1 then "headroom" else "preference-within-margin" end)}
       else {choice: $best.agent, reason: "headroom"} end
     | if ($available | length) == 1 and ([ $ready[] | select(.state == "exhausted") ] | length) > 0
       then .reason = "other-exhausted" else . end
   elif ([ $ready[] | select(.state == "exhausted") ] | length) > 0 and ($unknown | length) > 0 then
     {choice: (([ $unknown[] | select(.agent == $prefer) ][0] // $unknown[0]).agent), reason: "other-exhausted"}
   elif ($unknown | length) > 0 or ($ready | length) == 0 then
     {choice: null, reason: "quota-unavailable"}
   else
     {choice: null, reason: "all-exhausted",
      available_at: ([ $ready[].available_at // empty ] | if length == 0 then null else min end)}
   end) as $decision
| $decision + {schema: "harnessctl-quota-v1", now: $now, providers: $p}
'

quota_format_program='
def dur: if . == null then "?" else (. | floor) as $s
  | if $s >= 86400 then "\($s / 86400 | floor)d \(($s % 86400) / 3600 | floor)h"
    elif $s >= 3600 then "\($s / 3600 | floor)h \(($s % 3600) / 60 | floor)m"
    else "\([($s / 60 | floor), 1] | max)m" end end;
def signed: if . == null then "?" elif . >= 0 then "+\(.)" else "\(.)" end;
def window: "\(.name) \(.used_percent | round)%"
  + (if .reset_passed then " (reset since reading)" elif .seconds_to_reset != null then ", resets in \(.seconds_to_reset | dur)" else "" end);
def describe($n): .providers[$n] as $p
  | if $p.installed | not then "\($n) not installed"
    elif $p.state == "unknown" then "\($n) usage unknown"
    else "\($n) " + ([$p.windows | sort_by(.score)[] | window] | join("; "))
         + " [\($p.state)\(if $p.state == "available" then " " + ($p.score | signed) else "" end)"
         + (if $p.source != "live" and $p.age_seconds != null then ", \($p.source) \($p.age_seconds | dur) old" else "" end)
         + (if $p.credits then ", credits" else "" end) + "]"
    end;
. as $d | [ "claude", "codex" | select($only == "" or . == $only) | . as $n | $d | describe($n) ] | join(" · ")
'

# quota_decide MODE [ONLY]: probe (in parallel) and decide. Sets QUOTA_DECISION
# (JSON), QUOTA_CHOICE (agent or empty), and QUOTA_REASON. Returns 1 when the
# quota policy is off or jq is unavailable.
quota_decide() {
    local mode=$1 only=${2:-} work provider claude_installed=false codex_installed=false threshold
    QUOTA_DECISION=""; QUOTA_CHOICE=""; QUOTA_REASON=quota-unavailable
    [[ "$START_SH_QUOTA" == on ]] || { QUOTA_REASON=disabled; return 1; }
    command -v jq >/dev/null 2>&1 || return 1
    [[ ! -d "$HOME/.local/bin" ]] || export PATH="$HOME/.local/bin:$PATH"
    [[ ! -d "$HOME/.claude/local/bin" ]] || export PATH="$HOME/.claude/local/bin:$PATH"
    { command -v claude >/dev/null 2>&1 || [[ "$START_SH_AGENT_UPDATE_POLICY" != never ]]; } && claude_installed=true
    { command -v codex >/dev/null 2>&1 || [[ "$START_SH_AGENT_UPDATE_POLICY" != never ]]; } && codex_installed=true
    work=$(mktemp -d "${TMPDIR:-/tmp}/harnessctl-quota.XXXXXX") || return 1
    for provider in "${QUOTA_PROVIDERS[@]}"; do
        [[ -z "$only" || "$provider" == "$only" ]] || continue
        ( quota_load "$provider" "$mode" "$work/$provider.json" ) &
    done
    wait
    for provider in "${QUOTA_PROVIDERS[@]}"; do
        [[ -s "$work/$provider.json" ]] || printf '{}\n' > "$work/$provider.json"
    done
    threshold=$START_SH_QUOTA_EXHAUSTED_PERCENT
    QUOTA_DECISION=$(jq -nc \
        --argjson now "$(date +%s)" \
        --arg model "$START_SH_CLAUDE_MODEL" \
        --argjson threshold "$threshold" \
        --argjson grace "$((START_SH_QUOTA_RESET_GRACE_MINUTES * 60))" \
        --argjson count_credits "$START_SH_QUOTA_COUNT_CREDITS" \
        --arg prefer "$START_SH_AUTO_PREFER" \
        --argjson margin "$START_SH_AUTO_MARGIN" \
        --arg only "$only" \
        --argjson installed "{\"claude\":$claude_installed,\"codex\":$codex_installed}" \
        --slurpfile claude "$work/claude.json" \
        --slurpfile codex "$work/codex.json" \
        "$quota_evaluate_program" 2>/dev/null) || QUOTA_DECISION=""
    rm -rf "$work"
    [[ -n "$QUOTA_DECISION" ]] || return 1
    QUOTA_CHOICE=$(jq -r '.choice // empty' <<< "$QUOTA_DECISION")
    QUOTA_REASON=$(jq -r '.reason' <<< "$QUOTA_DECISION")
    return 0
}

quota_summary() {
    [[ -n "$QUOTA_DECISION" ]] || return 0
    jq -r --arg only "${1:-}" "$quota_format_program" <<< "$QUOTA_DECISION"
}

# Pick the agent with more headroom. Returns 1 when usage is unknown so the
# caller keeps the pre-quota behaviour. Exits 75 when every installed agent is
# exhausted, unless --wait sleeps until the earliest reset.
auto_select_agent() {
    local available_at now delay
    while true; do
        quota_decide live || return 1
        case "$QUOTA_REASON" in
            quota-unavailable)
                echo "Quota: usage unavailable for every agent; using the default selection."
                return 1
                ;;
            all-exhausted)
                available_at=$(jq -r '.available_at // empty' <<< "$QUOTA_DECISION")
                echo "Quota: every agent is exhausted - $(quota_summary)" >&2
                if ! $QUOTA_WAIT; then
                    if [[ -n "$available_at" ]]; then
                        printf 'Earliest reset: %s. Rerun with --wait to launch then, or name an agent to launch anyway.\n' \
                            "$(date -d "@$available_at" '+%a %Y-%m-%d %H:%M %Z' 2>/dev/null || printf '%s' "$available_at")" >&2
                    else
                        echo "Name an agent to launch anyway." >&2
                    fi
                    exit 75
                fi
                now=$(date +%s)
                if [[ -n "$available_at" ]] && (( available_at > now )); then
                    delay=$((available_at - now + 60))
                else
                    delay=300
                fi
                printf 'Waiting %ss until %s for a quota reset (Ctrl-C to abort)...\n' "$delay" \
                    "$(date -d "@$((now + delay))" '+%a %H:%M %Z' 2>/dev/null || printf 'later')"
                sleep "$delay"
                rm -f "$QUOTA_CACHE_DIR"/claude.json "$QUOTA_CACHE_DIR"/codex.json
                continue
                ;;
        esac
        AGENT=$QUOTA_CHOICE
        case "$QUOTA_REASON" in
            other-exhausted) printf 'Auto-selected %s (the other agent is exhausted): %s\n' "$AGENT" "$(quota_summary)" ;;
            preference-within-margin) printf 'Auto-selected %s (preferred; within %s points): %s\n' "$AGENT" "$START_SH_AUTO_MARGIN" "$(quota_summary)" ;;
            *) printf 'Auto-selected %s (more quota headroom): %s\n' "$AGENT" "$(quota_summary)" ;;
        esac
        return 0
    done
}

# An explicitly chosen agent is never overridden, only warned about, and only
# from data already on disk so an explicit launch stays fast.
quota_warn_explicit() {
    [[ "$START_SH_QUOTA" == on ]] || return 0
    quota_decide passive "$AGENT" || return 0
    if [[ "$(jq -r --arg a "$AGENT" '.providers[$a].state' <<< "$QUOTA_DECISION")" == exhausted ]]; then
        printf 'Warning: %s; launching anyway as requested.\n' "$(quota_summary "$AGENT")" >&2
    fi
}

inspect_file_trust() {
    local path=$1 owner mode group_digit other_digit
    FILE_TRUST_STATUS=pass
    FILE_TRUST_DETAIL="$path is owned by the current user and is not group/world writable"
    if ! owner=$(stat -c '%u' "$path" 2>/dev/null) || ! mode=$(stat -c '%a' "$path" 2>/dev/null); then
        FILE_TRUST_STATUS=warn
        FILE_TRUST_DETAIL="$path ownership or mode could not be inspected"
        return
    fi
    if [[ "$owner" != "$(id -u)" ]]; then
        FILE_TRUST_STATUS=warn
        FILE_TRUST_DETAIL="$path is owned by uid $owner, not the current uid $(id -u)"
        return
    fi
    group_digit=${mode: -2:1}
    other_digit=${mode: -1}
    if [[ "$group_digit" =~ [2367] || "$other_digit" =~ [2367] ]]; then
        FILE_TRUST_STATUS=warn
        FILE_TRUST_DETAIL="$path is group/world writable (mode $mode)"
    fi
}

require_valid_settings() {
    local name value
    case "$START_SH_PROFILE" in
        safe|fleet|compatibility) ;;
        *) echo "Error: START_SH_PROFILE must be safe or fleet${PROFILE_FILE_ERROR:+ ($PROFILE_FILE_ERROR)}" >&2; exit 2 ;;
    esac
    case "$START_SH_PERMISSION_MODE" in
        default|bypass) ;;
        *) echo "Error: START_SH_PERMISSION_MODE must be default or bypass" >&2; exit 2 ;;
    esac
    case "$START_SH_UPDATE_POLICY" in
        always|daily|never) ;;
        *) echo "Error: START_SH_UPDATE_POLICY must be always, daily, or never" >&2; exit 2 ;;
    esac
    case "$START_SH_AGENT_UPDATE_POLICY" in
        always|daily|missing-only|never) ;;
        *) echo "Error: START_SH_AGENT_UPDATE_POLICY must be always, daily, missing-only, or never" >&2; exit 2 ;;
    esac
    case "${START_SH_CAPACITY_POLICY:-enforce}" in
        enforce|off) ;;
        *) echo "Error: START_SH_CAPACITY_POLICY must be enforce or off" >&2; exit 2 ;;
    esac
    case "${START_SH_AGENT:-}" in
        ''|claude|codex|auto) ;;
        *) echo "Error: unsupported START_SH_AGENT '$START_SH_AGENT' (expected claude, codex, or auto)" >&2; exit 2 ;;
    esac
    case "$START_SH_AGENT_SELECTION" in
        auto|prompt) ;;
        *) echo "Error: START_SH_AGENT_SELECTION must be auto or prompt" >&2; exit 2 ;;
    esac
    case "$START_SH_QUOTA" in
        on|off) ;;
        *) echo "Error: START_SH_QUOTA must be on or off" >&2; exit 2 ;;
    esac
    case "$START_SH_QUOTA_COUNT_CREDITS" in
        true|false) ;;
        *) echo "Error: START_SH_QUOTA_COUNT_CREDITS must be true or false" >&2; exit 2 ;;
    esac
    case "$START_SH_AUTO_PREFER" in
        claude|codex) ;;
        *) echo "Error: START_SH_AUTO_PREFER must be claude or codex" >&2; exit 2 ;;
    esac
    for name in START_SH_QUOTA_EXHAUSTED_PERCENT START_SH_QUOTA_RESET_GRACE_MINUTES START_SH_QUOTA_TIMEOUT_SECONDS START_SH_QUOTA_CACHE_SECONDS START_SH_AUTO_MARGIN; do
        if [[ ! "${!name}" =~ ^(0|[1-9][0-9]{0,5})$ ]]; then
            echo "Error: $name must be a nonnegative integer below one million without leading zeros" >&2
            exit 2
        fi
    done
    if (( START_SH_QUOTA_EXHAUSTED_PERCENT < 1 || START_SH_QUOTA_EXHAUSTED_PERCENT > 100 )); then
        echo "Error: START_SH_QUOTA_EXHAUSTED_PERCENT must be between 1 and 100" >&2
        exit 2
    fi
    if (( START_SH_QUOTA_TIMEOUT_SECONDS < 1 || START_SH_QUOTA_TIMEOUT_SECONDS > 60 )); then
        echo "Error: START_SH_QUOTA_TIMEOUT_SECONDS must be between 1 and 60" >&2
        exit 2
    fi
    # The agent owns the set of levels. This only keeps the value one inert
    # word, because the Codex value is interpolated into a TOML string.
    for name in START_SH_CLAUDE_EFFORT START_SH_CODEX_EFFORT; do
        if [[ ! "${!name}" =~ ^[a-z]*$ ]]; then
            echo "Error: $name must be empty or one lowercase word" >&2
            exit 2
        fi
    done
    for name in START_SH_AGENT_CPU_MILLICORES START_SH_CPU_RESERVE_MILLICORES START_SH_AGENT_MEMORY_MIB START_SH_MEMORY_RESERVE_MIB; do
        case "$name" in
            START_SH_AGENT_CPU_MILLICORES) value=${START_SH_AGENT_CPU_MILLICORES:-1000} ;;
            START_SH_CPU_RESERVE_MILLICORES) value=${START_SH_CPU_RESERVE_MILLICORES:-0} ;;
            START_SH_AGENT_MEMORY_MIB) value=${START_SH_AGENT_MEMORY_MIB:-1024} ;;
            START_SH_MEMORY_RESERVE_MIB) value=${START_SH_MEMORY_RESERVE_MIB:-512} ;;
        esac
        if [[ ! "$value" =~ ^(0|[1-9][0-9]{0,8})$ ]]; then
            echo "Error: $name must be a nonnegative integer below one billion without leading zeros" >&2
            exit 2
        fi
    done
    if (( ${START_SH_AGENT_CPU_MILLICORES:-1000} == 0 || ${START_SH_AGENT_MEMORY_MIB:-1024} == 0 )); then
        echo "Error: per-agent CPU and memory requirements must be positive" >&2
        exit 2
    fi
}

run_status() {
    require_valid_settings
    local context agent_value agent_source workdir claude_installed=false codex_installed=false
    if [[ -n "${HERDR_ENV:-}" ]]; then
        context=herdr
    elif [[ -n "${TMUX:-}" ]]; then
        context=tmux
    else
        context=bare
    fi
    # Status never touches the network or spawns an agent: the quota view comes
    # from the caches and session logs already on disk.
    quota_decide passive || true
    if [[ -n "${START_SH_AGENT:-}" && "$START_SH_AGENT" != auto ]]; then
        agent_value=$START_SH_AGENT
        agent_source=config
    elif [[ -n "$QUOTA_CHOICE" ]] && [[ "${START_SH_AGENT:-}" == auto || "$START_SH_AGENT_SELECTION" == auto ]]; then
        agent_value=$QUOTA_CHOICE
        agent_source=auto
    elif [[ -t 0 ]]; then
        agent_value=""
        agent_source=interactive-prompt
    else
        agent_value=claude
        agent_source=noninteractive-default
    fi
    if [[ -d "$START_SH_WORKDIR" ]]; then
        workdir=$(cd -- "$START_SH_WORKDIR" 2>/dev/null && pwd -P) || workdir=$START_SH_WORKDIR
    else
        workdir=$START_SH_WORKDIR
    fi
    [[ ! -d "$HOME/.local/bin" ]] || export PATH="$HOME/.local/bin:$PATH"
    [[ ! -d "$HOME/.claude/local/bin" ]] || export PATH="$HOME/.claude/local/bin:$PATH"
    command -v claude >/dev/null 2>&1 && claude_installed=true
    command -v codex >/dev/null 2>&1 && codex_installed=true
    collect_capacity

    if $DOCTOR_JSON; then
        local agent_json=null
        [[ -z "$agent_value" ]] || agent_json="\"$(json_escape "$agent_value")\""
        printf '{"schema":"harnessctl-status-v1","version":"%s","profile":"%s","permission_mode":"%s","launcher_update_policy":"%s","agent_update_policy":"%s","agent":%s,"agent_source":"%s","context":"%s","workdir":"%s","config_path":"%s","profile_path":"%s","launcher_path":"%s","update_url":"%s","installed":{"claude":%s,"codex":%s},"host":' \
            "$(json_escape "$START_SH_VERSION")" \
            "$(json_escape "$START_SH_PROFILE")" \
            "$(json_escape "$START_SH_PERMISSION_MODE")" \
            "$(json_escape "$START_SH_UPDATE_POLICY")" \
            "$(json_escape "$START_SH_AGENT_UPDATE_POLICY")" \
            "$agent_json" "$(json_escape "$agent_source")" "$(json_escape "$context")" \
            "$(json_escape "$workdir")" "$(json_escape "$START_SH_CONFIG")" \
            "$(json_escape "$START_SH_PROFILE_PATH")" "$(json_escape "$SELF_PATH")" \
            "$(json_escape "$UPDATE_REPO_URL")" "$claude_installed" "$codex_installed"
        print_capacity_json
        printf ',"quota":%s}\n' "${QUOTA_DECISION:-null}"
    else
        printf 'start status v%s\n' "$START_SH_VERSION"
        printf '%-23s %s\n' 'Profile' "$START_SH_PROFILE"
        printf '%-23s %s\n' 'Permission mode' "$START_SH_PERMISSION_MODE"
        printf '%-23s %s\n' 'Launcher update policy' "$START_SH_UPDATE_POLICY"
        printf '%-23s %s\n' 'Agent update policy' "$START_SH_AGENT_UPDATE_POLICY"
        printf '%-23s %s (%s)\n' 'Agent selection' "${agent_value:-prompt}" "$agent_source"
        printf '%-23s %s\n' 'Context' "$context"
        printf '%-23s %s\n' 'Working directory' "$workdir"
        printf '%-23s %s\n' 'Config' "$START_SH_CONFIG"
        printf '%-23s %s\n' 'Profile file' "$START_SH_PROFILE_PATH"
        printf '%-23s %s\n' 'Launcher' "$SELF_PATH"
        printf '%-23s %s\n' 'Update source' "$UPDATE_REPO_URL"
        printf '%-23s claude=%s codex=%s\n' 'Installed agents' "$claude_installed" "$codex_installed"
        printf '%-23s claude=%d codex=%d total=%d%s\n' 'Running agents' "$INVENTORY_CLAUDE" "$INVENTORY_CODEX" "${#INVENTORY_PIDS[@]}" "$( $INVENTORY_COMPLETE || printf ' (incomplete)' )"
        printf '%-23s %s (%s; load %d/%d mCPU, %d MiB available)\n' 'N+1 launch capacity' "$CAPACITY_READY" "$CAPACITY_REASON" "$CAPACITY_CPU_LOAD_MILLICORES" "$CAPACITY_CPU_MILLICORES" "$((CAPACITY_MEMORY_AVAILABLE_BYTES / 1048576))"
        if [[ -n "$QUOTA_DECISION" ]]; then
            printf '%-23s %s\n' 'Quota (cached)' "$(quota_summary)"
        else
            printf '%-23s %s\n' 'Quota (cached)' "$QUOTA_REASON"
        fi
    fi
}

run_quota() {
    require_valid_settings
    if ! quota_decide live; then
        if $DOCTOR_JSON; then
            printf '{"schema":"harnessctl-quota-v1","choice":null,"reason":"%s","providers":null}\n' "$QUOTA_REASON"
        else
            printf 'Quota: %s\n' "$QUOTA_REASON"
        fi
        return 0
    fi
    if $DOCTOR_JSON; then
        printf '%s\n' "$QUOTA_DECISION"
        return 0
    fi
    jq -r '.providers | to_entries[] | .key as $n | .value
        | "\($n): \(.state)\(if .score != null then " (score \(.score), binding \(.binding))" else "" end)\(if .source then " from \(.source)" else "" end)",
          (.windows[] | "  \(.name): \(.used_percent)% used\(if .reset_passed then " (window reset since the reading)" elif .resets_at then ", resets \(.resets_at | todate)" else "" end), score \(.score)\(if .exhausted then ", EXHAUSTED" else "" end)")' <<< "$QUOTA_DECISION"
    printf 'Auto selection: %s (%s)\n' "${QUOTA_CHOICE:-none}" "$QUOTA_REASON"
}

run_doctor() {
    local core_missing=() dependency work manifest_dir remote_version error_detail
    local path_command="" resolved_command="" permission_mode

    if (( BASH_VERSINFO[0] >= 4 )); then
        doctor_add bash pass "Bash ${BASH_VERSION}"
    else
        doctor_add bash fail "Bash 4 or newer is required; found ${BASH_VERSION}"
    fi
    doctor_program curl fail curl --version
    doctor_program openssl fail openssl version

    for dependency in base64 sha256sum grep sed sort head awk mktemp readlink dirname chmod mv stat id date; do
        command -v "$dependency" >/dev/null 2>&1 || core_missing+=("$dependency")
    done
    if [[ ${#core_missing[@]} -eq 0 ]] &&
        [[ "$(printf 'harnessctl' | base64 | base64 --decode 2>/dev/null)" == harnessctl ]] &&
        printf 'harnessctl' | sha256sum >/dev/null 2>&1; then
        doctor_add core-tools pass "GNU core utilities required by install and update are functional"
    elif [[ ${#core_missing[@]} -gt 0 ]]; then
        doctor_add core-tools fail "missing required commands: ${core_missing[*]}"
    else
        doctor_add core-tools fail "base64 or sha256sum exists but failed a functional check"
    fi

    if [[ -f "$START_SH_CONFIG" ]]; then
        if bash -n "$START_SH_CONFIG" >/dev/null 2>&1; then
            inspect_file_trust "$START_SH_CONFIG"
            if [[ "$FILE_TRUST_STATUS" == pass ]]; then
                doctor_add config pass "$START_SH_CONFIG has valid Bash syntax and trusted ownership/mode"
            else
                doctor_add config warn "$FILE_TRUST_DETAIL; this file is sourced as arbitrary Bash"
            fi
        else
            doctor_add config fail "$START_SH_CONFIG has invalid Bash syntax"
        fi
    else
        doctor_add config pass "no config file; built-in defaults apply"
    fi

    if [[ -f "$START_SH_PROFILE_PATH" ]]; then
        if [[ -n "$PROFILE_FILE_ERROR" ]]; then
            doctor_add profile fail "$START_SH_PROFILE_PATH: $PROFILE_FILE_ERROR"
        else
            inspect_file_trust "$START_SH_PROFILE_PATH"
            doctor_add profile "$FILE_TRUST_STATUS" "$FILE_TRUST_DETAIL; effective profile is $START_SH_PROFILE"
        fi
    elif [[ "$START_SH_PROFILE" == compatibility ]]; then
        doctor_add profile warn "no profile file; preserving legacy fleet-compatible defaults"
    else
        doctor_add profile pass "effective profile is $START_SH_PROFILE (profile file is absent)"
    fi

    if [[ -d "$START_SH_WORKDIR" ]]; then
        work=$(cd -- "$START_SH_WORKDIR" 2>/dev/null && pwd -P) || work=""
        if [[ -n "$work" ]]; then
            doctor_add workdir pass "$work"
        else
            doctor_add workdir fail "$START_SH_WORKDIR cannot be entered"
        fi
    else
        doctor_add workdir fail "$START_SH_WORKDIR is not a directory"
    fi

    permission_mode=$START_SH_PERMISSION_MODE
    case "$permission_mode" in
        default) doctor_add permissions pass "agent approval and sandbox defaults remain enabled" ;;
        bypass) doctor_add permissions warn "approval and sandbox protections are bypassed by the fleet-compatible default" ;;
        *) doctor_add permissions fail "START_SH_PERMISSION_MODE must be default or bypass" ;;
    esac

    case "$START_SH_UPDATE_POLICY" in
        always|daily|never) doctor_add launcher-policy pass "$START_SH_UPDATE_POLICY" ;;
        *) doctor_add launcher-policy fail "START_SH_UPDATE_POLICY must be always, daily, or never" ;;
    esac
    case "$START_SH_AGENT_UPDATE_POLICY" in
        always|daily|missing-only|never) doctor_add agent-policy pass "$START_SH_AGENT_UPDATE_POLICY" ;;
        *) doctor_add agent-policy fail "START_SH_AGENT_UPDATE_POLICY must be always, daily, missing-only, or never" ;;
    esac

    if command -v git >/dev/null 2>&1 &&
        git -C "$SCRIPT_DIR" ls-files --error-unmatch "$(basename "$SELF_PATH")" >/dev/null 2>&1; then
        doctor_add self-update warn "tracked source checkout; self-update is intentionally disabled"
    elif [[ -w "$SELF_PATH" && -w "$SCRIPT_DIR" ]]; then
        doctor_add self-update pass "$SELF_PATH can be atomically replaced"
    else
        doctor_add self-update fail "$SELF_PATH or its directory is not writable"
    fi

    path_command=$(command -v start 2>/dev/null || true)
    if [[ -z "$path_command" ]]; then
        doctor_add path warn "start is not on PATH"
    elif [[ -e "$path_command" || -L "$path_command" ]]; then
        resolved_command=$(readlink -f "$path_command" 2>/dev/null || true)
        if [[ "$resolved_command" == "$SELF_PATH" ]]; then
            doctor_add path pass "$path_command resolves to this launcher"
        else
            doctor_add path warn "$path_command resolves to another command"
        fi
    else
        doctor_add path warn "start resolves to a shell function or alias instead of this launcher"
    fi

    doctor_program tmux warn tmux -V
    doctor_program git warn git --version
    doctor_program npm warn npm --version
    doctor_program claude warn claude --version
    doctor_program codex warn codex --version

    if $DOCTOR_OFFLINE; then
        doctor_add update-source warn "not checked (--offline)"
    else
        manifest_dir=$(mktemp -d "${TMPDIR:-/tmp}/harnessctl-doctor.XXXXXX" 2>/dev/null || true)
        if [[ -z "$manifest_dir" ]]; then
            doctor_add update-source fail "could not create a temporary verification directory"
        else
            if remote_version=$(verify_artifact_manifest "$manifest_dir" 2>"$manifest_dir/error"); then
                doctor_add update-source pass "signed release v$remote_version is reachable and trusted"
            else
                error_detail=$(head -n 1 "$manifest_dir/error" 2>/dev/null || true)
                [[ -n "$error_detail" ]] || error_detail="signed release metadata could not be verified"
                doctor_add update-source warn "$error_detail"
            fi
            rm -rf "$manifest_dir"
        fi
    fi

    if $DOCTOR_JSON; then
        local index comma="" ok=true
        (( DOCTOR_FAILURES == 0 )) || ok=false
        printf '{"schema":"harnessctl-doctor-v1","version":"%s","ok":%s,"warnings":%d,"failures":%d,"checks":[' \
            "$(json_escape "$START_SH_VERSION")" "$ok" "$DOCTOR_WARNINGS" "$DOCTOR_FAILURES"
        for index in "${!DOCTOR_NAMES[@]}"; do
            printf '%s{"name":"%s","status":"%s","detail":"%s"}' \
                "$comma" \
                "$(json_escape "${DOCTOR_NAMES[$index]}")" \
                "$(json_escape "${DOCTOR_STATUSES[$index]}")" \
                "$(json_escape "${DOCTOR_DETAILS[$index]}")"
            comma=,
        done
        printf ']}\n'
    else
        printf 'start doctor v%s\n' "$START_SH_VERSION"
        local index label
        for index in "${!DOCTOR_NAMES[@]}"; do
            label=${DOCTOR_STATUSES[$index]^^}
            printf '%-4s %-14s %s\n' "$label" "${DOCTOR_NAMES[$index]}" "${DOCTOR_DETAILS[$index]}"
        done
        if (( DOCTOR_FAILURES == 0 )); then
            printf 'Ready with %d warning(s).\n' "$DOCTOR_WARNINGS"
        else
            printf 'Not ready: %d failure(s), %d warning(s).\n' "$DOCTOR_FAILURES" "$DOCTOR_WARNINGS"
        fi
    fi

    (( DOCTOR_FAILURES == 0 ))
}

if $STATUS_ONLY; then
    run_status
    exit $?
fi

if $QUOTA_ONLY; then
    run_quota
    exit $?
fi

if $DOCTOR_ONLY; then
    run_doctor
    exit $?
fi

policy_check_due() {
    local key=$1 policy=$2 timestamp_file timestamp now
    case "$policy" in
        always) return 0 ;;
        never|missing-only) return 1 ;;
        daily)
            timestamp_file="$START_SH_STATE_DIR/$key"
            if [[ -r "$timestamp_file" ]]; then
                IFS= read -r timestamp < "$timestamp_file" || timestamp=""
                if [[ "$timestamp" =~ ^[0-9]+$ ]]; then
                    now=$(date +%s)
                    if (( now >= timestamp && now - timestamp < 86400 )); then
                        return 1
                    fi
                fi
            fi
            return 0
            ;;
    esac
}

mark_policy_checked() {
    local key=$1 timestamp_file="$START_SH_STATE_DIR/$1"
    mkdir -p "$START_SH_STATE_DIR" 2>/dev/null || return 0
    (umask 077; date +%s > "$timestamp_file") 2>/dev/null || return 0
}

# Self-update function
check_for_self_update() {
    if $SKIP_UPDATE; then
        return 0
    fi

    if ! $UPDATE_ONLY && ! policy_check_due launcher-update "$START_SH_UPDATE_POLICY"; then
        return 0
    fi

    # A source checkout must never be replaced by the updater.
    if command -v git >/dev/null 2>&1 &&
        git -C "$SCRIPT_DIR" ls-files --error-unmatch "$(basename "$SELF_PATH")" >/dev/null 2>&1; then
        echo "Note: source checkout detected; install a deployed copy to self-update." >&2
        $UPDATE_ONLY && return 1
        return 0
    fi

    local manifest_dir remote_version new_script
    manifest_dir=$(mktemp -d "${SELF_PATH}.manifest.XXXXXX") || return 1
    if ! remote_version=$(verify_artifact_manifest "$manifest_dir"); then
        echo "Warning: release manifest verification failed; keeping current start.sh $START_SH_VERSION" >&2
        rm -rf "$manifest_dir"
        return 1
    fi

    # Compare versions
    if [[ "$START_SH_VERSION" != "$remote_version" ]]; then
        local lowest
        lowest=$(printf '%s\n%s' "$START_SH_VERSION" "$remote_version" | sort -V | head -n1)
        if [[ "$START_SH_VERSION" == "$lowest" && "$START_SH_VERSION" != "$remote_version" ]]; then
            echo "Updating start.sh: $START_SH_VERSION -> $remote_version"
            new_script=$(mktemp "${SELF_PATH}.tmp.XXXXXX") || {
                echo "Warning: could not create a temporary start.sh update, keeping current version $START_SH_VERSION" >&2
                rm -rf "$manifest_dir"
                return 1
            }

            # Fetch beside the deployed launcher so the final rename is an
            # atomic replacement on the same filesystem. Never stream a
            # remote response directly into the working launcher.
            if ! curl -sfL --connect-timeout 5 --max-time 20 "$UPDATE_REPO_URL/start.sh" > "$new_script" 2>/dev/null; then
                echo "Warning: could not download start.sh from the configured update source; keeping current version $START_SH_VERSION" >&2
                rm -f "$new_script"
                rm -rf "$manifest_dir"
                return 1
            fi

            # Require the signed manifest hash and the payload's own version
            # before the syntax gate. Never install a valid-but-stale script
            # or a payload from a different release.
            if [[ ! -s "$new_script" ]]; then
                echo "Warning: downloaded start.sh is empty; keeping current version $START_SH_VERSION" >&2
                rm -f "$new_script"
                rm -rf "$manifest_dir"
                return 1
            fi
            if ! verify_artifact_file "$manifest_dir/$ARTIFACT_MANIFEST_FILE" "start.sh" "$new_script"; then
                echo "Warning: downloaded start.sh does not match the signed release hash and version; keeping current version $START_SH_VERSION" >&2
                rm -f "$new_script"
                rm -rf "$manifest_dir"
                return 1
            fi
            if ! bash -n "$new_script" 2>/dev/null; then
                echo "Warning: downloaded start.sh has invalid Bash syntax; keeping current version $START_SH_VERSION" >&2
                rm -f "$new_script"
                rm -rf "$manifest_dir"
                return 1
            fi

            if ! chmod +x "$new_script" || ! mv -f "$new_script" "$SELF_PATH"; then
                echo "Warning: could not install fetched start.sh, keeping current version $START_SH_VERSION" >&2
                rm -f "$new_script"
                rm -rf "$manifest_dir"
                return 1
            fi

            mark_policy_checked launcher-update
            rm -rf "$manifest_dir"
            echo "Updated! Restarting..."
            exec "$SELF_PATH" --no-update ${ORIGINAL_ARGS[@]+"${ORIGINAL_ARGS[@]}"}
        fi
    fi

    mark_policy_checked launcher-update
    rm -rf "$manifest_dir"
}

if ! $UPDATE_ONLY; then
    require_valid_settings
fi
if ! check_for_self_update; then
    $UPDATE_ONLY && exit 1
fi
if $UPDATE_ONLY; then
    echo "start v${START_SH_VERSION}"
    exit 0
fi

# Expose the deployed copy as the `start` command. Hosts bootstrapped before
# this existed get the link here, on the first run after self-update lands it.
# Only ever from the deployed location: linking a repo checkout would make
# self-update write through the link into a tracked file. Never replaces an
# existing `start` that is not this script.
ensure_start_command() {
    local deployed link="$HOME/.local/bin/start"
    deployed="$(readlink -f "$HOME" 2>/dev/null)/start.sh"
    [[ "$SELF_PATH" == "$deployed" ]] || return 0

    if [[ -L "$link" && "$(readlink -f "$link" 2>/dev/null)" == "$SELF_PATH" ]]; then
        return 0
    fi
    if [[ -e "$link" || -L "$link" ]]; then
        echo "Note: $link already exists and is not this script - leaving it alone." >&2
        return 0
    fi
    if mkdir -p "$HOME/.local/bin" 2>/dev/null && ln -s "$SELF_PATH" "$link" 2>/dev/null; then
        echo "Installed the 'start' command: $link -> $SELF_PATH"
    fi
}

ensure_start_command

if [[ ! -d "$START_SH_WORKDIR" ]]; then
    echo "Error: launch working directory is not a directory: $START_SH_WORKDIR" >&2
    exit 1
fi
if ! cd -- "$START_SH_WORKDIR"; then
    echo "Error: cannot enter launch working directory: $START_SH_WORKDIR" >&2
    exit 1
fi
START_SH_WORKDIR=$(pwd -P)

# Phonetic alphabet for tmux session naming
PHONETIC_ALPHABET=(
    "alpha" "bravo" "charlie" "delta" "echo" "foxtrot" "golf" "hotel"
    "india" "juliet" "kilo" "lima" "mike" "november" "oscar" "papa"
    "quebec" "romeo" "sierra" "tango" "uniform" "victor" "whiskey"
    "xray" "yankee" "zulu"
)

# Find the first available phonetic name for a tmux session
find_available_session_name() {
    for name in "${PHONETIC_ALPHABET[@]}"; do
        if ! tmux has-session -t "$name" 2>/dev/null; then
            echo "$name"
            return 0
        fi
    done
    return 1
}

# Install TPM (Tmux Plugin Manager) and plugins
install_tpm() {
    if [[ ! -d "$TPM_DIR" ]]; then
        echo "Installing Tmux Plugin Manager..."
        git clone https://github.com/tmux-plugins/tpm "$TPM_DIR"
    fi
}

# Install tmux plugins
install_plugins() {
    if [[ -x "$TPM_DIR/bin/install_plugins" ]]; then
        echo "Installing tmux plugins..."
        "$TPM_DIR/bin/install_plugins"
    fi
}

# Install or update Claude Code using native installer
install_claude_code() {
    echo "Installing/updating Claude Code via native installer..."
    if ! curl -fsSL https://claude.ai/install.sh | bash; then
        echo "Warning: Claude Code installation failed"
        return 1
    fi
}

# Get installed Claude Code version (returns empty string if not installed)
get_installed_claude_version() {
    if command -v claude &>/dev/null; then
        claude --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
    fi
}

# Get latest available Claude Code version
get_latest_claude_version() {
    local CLAUDE_RELEASES_URL="https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/latest"
    curl -fsSL "$CLAUDE_RELEASES_URL" 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

# Compare semantic versions: returns 0 if v1 < v2, 1 otherwise
version_lt() {
    local v1="$1" v2="$2"
    [[ "$v1" == "$v2" ]] && return 1
    local lowest
    lowest=$(printf '%s\n%s' "$v1" "$v2" | sort -V | head -n1)
    [[ "$v1" == "$lowest" ]]
}

# Check if Claude Code needs installation or update
check_and_update_claude() {
    local installed_version latest_version

    # Ensure PATH includes common install locations
    [[ -d "$HOME/.local/bin" ]] && export PATH="$HOME/.local/bin:$PATH"
    [[ -d "$HOME/.claude/local/bin" ]] && export PATH="$HOME/.claude/local/bin:$PATH"

    installed_version=$(get_installed_claude_version)

    if [[ -z "$installed_version" ]]; then
        echo "Claude Code not found. Installing..."
        install_claude_code
        # Re-add paths after install
        [[ -d "$HOME/.local/bin" ]] && export PATH="$HOME/.local/bin:$PATH"
        [[ -d "$HOME/.claude/local/bin" ]] && export PATH="$HOME/.claude/local/bin:$PATH"
        if ! command -v claude &>/dev/null; then
            echo "Error: Claude Code installation failed."
            exit 1
        fi
        echo "Claude Code installed successfully: $(get_installed_claude_version)"
        return 0
    fi

    latest_version=$(get_latest_claude_version)
    if [[ -z "$latest_version" ]]; then
        echo "Warning: Could not fetch latest Claude Code version. Skipping update check."
        echo "Current version: $installed_version"
    elif version_lt "$installed_version" "$latest_version"; then
        echo "Claude Code update available: $installed_version -> $latest_version"
        install_claude_code
        local new_version
        new_version=$(get_installed_claude_version)
        echo "Claude Code updated: $installed_version -> $new_version"
    else
        echo "Claude Code is up to date: $installed_version"
    fi
}

# Install or update the Codex CLI. Unlike Claude Code (native installer +
# a published "latest" endpoint) Codex ships as an npm global, so presence,
# version and update all go through npm.
install_codex() {
    if ! command -v npm &>/dev/null; then
        echo "Error: npm is required to install the Codex CLI." >&2
        echo "Install Node.js/npm first, or install Codex manually:" >&2
        echo "  npm install -g @openai/codex" >&2
        return 1
    fi
    echo "Installing/updating Codex CLI via npm..."
    if ! npm install -g @openai/codex@latest; then
        echo "Warning: Codex CLI installation failed"
        return 1
    fi
}

# Get installed Codex CLI version (returns empty string if not installed)
get_installed_codex_version() {
    if command -v codex &>/dev/null; then
        codex --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
    fi
}

# Get latest available Codex CLI version from the npm registry
get_latest_codex_version() {
    command -v npm &>/dev/null || return 0
    npm view @openai/codex version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1
}

# Check if the Codex CLI needs installation or update
check_and_update_codex() {
    local installed_version latest_version

    [[ -d "$HOME/.local/bin" ]] && export PATH="$HOME/.local/bin:$PATH"

    installed_version=$(get_installed_codex_version)

    if [[ -z "$installed_version" ]]; then
        echo "Codex CLI not found. Installing..."
        install_codex
        [[ -d "$HOME/.local/bin" ]] && export PATH="$HOME/.local/bin:$PATH"
        if ! command -v codex &>/dev/null; then
            echo "Error: Codex CLI installation failed."
            exit 1
        fi
        echo "Codex CLI installed successfully: $(get_installed_codex_version)"
        return 0
    fi

    latest_version=$(get_latest_codex_version)
    if [[ -z "$latest_version" ]]; then
        echo "Warning: Could not fetch latest Codex CLI version. Skipping update check."
        echo "Current version: $installed_version"
    elif version_lt "$installed_version" "$latest_version"; then
        echo "Codex CLI update available: $installed_version -> $latest_version"
        # A failed upgrade is not fatal when a working copy is already present.
        if install_codex; then
            echo "Codex CLI updated: $installed_version -> $(get_installed_codex_version)"
        else
            echo "Continuing with installed version $installed_version"
        fi
    else
        echo "Codex CLI is up to date: $installed_version"
    fi
}

# ---------------------------------------------------------------------------
# Agent selection
#
# Resolution order: --agent flag > $START_SH_AGENT > interactive prompt >
# claude. The prompt is only reached when stdin is a TTY, so a non-interactive
# invocation (`start.sh < /dev/null`, a scripted launch, a cron wrapper) takes
# the claude default silently rather than blocking forever inside `read`.
# ---------------------------------------------------------------------------

validate_agent() {
    case "$1" in
        claude|codex) return 0 ;;
        *) return 1 ;;
    esac
}

# Prompts on stderr, returns the chosen agent on stdout (so the caller can
# capture it with $(...) while the menu still reaches the user's terminal).
prompt_for_agent() {
    local choice
    while true; do
        printf 'Which agent?\n  1) claude  (default)\n  2) codex\n' >&2
        printf 'Choice [1]: ' >&2
        if ! read -r choice; then
            # EOF mid-prompt: take the default instead of spinning forever.
            printf '\n' >&2
            echo "claude"
            return 0
        fi
        case "$choice" in
            ""|1|claude) echo "claude"; return 0 ;;
            2|codex)     echo "codex";  return 0 ;;
            *) echo "Invalid choice: $choice" >&2 ;;
        esac
    done
}

resolve_agent() {
    if [[ "$AGENT" == auto ]]; then
        AGENT=""
        auto_select_agent && return 0
    elif [[ -n "$AGENT" ]]; then
        if ! validate_agent "$AGENT"; then
            echo "Error: unsupported --agent '$AGENT' (expected claude, codex, or auto)" >&2
            exit 1
        fi
        quota_warn_explicit
        return 0
    elif [[ "${START_SH_AGENT:-}" == auto ]]; then
        [[ -n "$RESUME_SESSION" ]] || { auto_select_agent && return 0; }
    elif [[ -n "${START_SH_AGENT:-}" ]]; then
        if ! validate_agent "$START_SH_AGENT"; then
            echo "Error: unsupported START_SH_AGENT '$START_SH_AGENT' (expected claude, codex, or auto)" >&2
            exit 1
        fi
        AGENT="$START_SH_AGENT"
        echo "Agent: $AGENT (from START_SH_AGENT)"
        quota_warn_explicit
        return 0
    elif [[ "$START_SH_AGENT_SELECTION" == auto && -z "$RESUME_SESSION" ]]; then
        # A resumed session belongs to one agent, so it is never auto-routed.
        auto_select_agent && return 0
    fi

    if [[ -t 0 ]]; then
        AGENT=$(prompt_for_agent)
    else
        AGENT="claude"
        echo "No TTY and no --agent/START_SH_AGENT given - defaulting to claude."
    fi
}

check_and_update_agent() {
    local policy=$START_SH_AGENT_UPDATE_POLICY
    [[ ! -d "$HOME/.local/bin" ]] || export PATH="$HOME/.local/bin:$PATH"
    [[ ! -d "$HOME/.claude/local/bin" ]] || export PATH="$HOME/.claude/local/bin:$PATH"
    $SKIP_AGENT_UPDATE && policy=never

    if [[ "$policy" == never ]]; then
        if ! command -v "$AGENT" >/dev/null 2>&1; then
            if $SKIP_AGENT_UPDATE; then
                echo "Error: $AGENT is not installed (--no-agent-update was requested)" >&2
            else
                echo "Error: $AGENT is not installed (agent update policy is never)" >&2
            fi
            exit 1
        fi
        return 0
    fi

    if [[ "$policy" == missing-only ]] && command -v "$AGENT" >/dev/null 2>&1; then
        return 0
    fi
    if [[ "$policy" == daily ]] && command -v "$AGENT" >/dev/null 2>&1 &&
        ! policy_check_due "agent-$AGENT-update" daily; then
        return 0
    fi

    case "$AGENT" in
        claude) check_and_update_claude ;;
        codex)  check_and_update_codex ;;
    esac
    [[ "$policy" != daily ]] || mark_policy_checked "agent-$AGENT-update"
}

# Launch argv for the selected agent. The effective permission mode comes from
# the chosen profile or an explicit override; fleet/compatibility mode retains
# the historical bypass flags while safe mode keeps agent protections enabled.
# Pass-through arguments follow the defaults, so a later Claude --effort or
# --model and a later Codex -c win. Codex rejects a repeated --model outright,
# so its default yields to an explicit one instead.
codex_extra_args_set_model() {
    local arg
    for arg in "${AGENT_EXTRA_ARGS[@]}"; do
        case "$arg" in
            --model|--model=*|-m|-m?*) return 0 ;;
        esac
    done
    return 1
}

set_agent_argv() {
    local permission_mode="$START_SH_PERMISSION_MODE"
    case "$permission_mode" in
        default|bypass) ;;
        *) echo "Error: START_SH_PERMISSION_MODE must be default or bypass" >&2; exit 1 ;;
    esac
    case "$AGENT" in
        claude)
            AGENT_ARGV=(claude)
            [[ "$permission_mode" != bypass ]] || AGENT_ARGV+=(--dangerously-skip-permissions)
            [[ -z "$START_SH_CLAUDE_MODEL" ]] || AGENT_ARGV+=(--model "$START_SH_CLAUDE_MODEL")
            [[ -z "$START_SH_CLAUDE_EFFORT" ]] || AGENT_ARGV+=(--effort "$START_SH_CLAUDE_EFFORT")
            AGENT_ARGV+=("${AGENT_EXTRA_ARGS[@]}")
            if [[ -n "$RESUME_SESSION" ]]; then
                AGENT_ARGV+=(--resume "$RESUME_SESSION")
            fi
            ;;
        codex)
            if [[ -n "$RESUME_SESSION" ]]; then
                AGENT_ARGV=(codex resume)
            else
                AGENT_ARGV=(codex)
            fi
            [[ "$permission_mode" != bypass ]] || AGENT_ARGV+=(--dangerously-bypass-approvals-and-sandbox)
            if [[ -n "$START_SH_CODEX_MODEL" ]] && ! codex_extra_args_set_model; then
                AGENT_ARGV+=(--model "$START_SH_CODEX_MODEL")
            fi
            [[ -z "$START_SH_CODEX_EFFORT" ]] || AGENT_ARGV+=(-c "model_reasoning_effort=\"$START_SH_CODEX_EFFORT\"")
            AGENT_ARGV+=("${AGENT_EXTRA_ARGS[@]}")
            [[ -z "$RESUME_SESSION" ]] || AGENT_ARGV+=("$RESUME_SESSION")
            ;;
    esac
}

resolve_resume_session() {
    [[ "$RESUME_SESSION" == last ]] || return 0
    if [[ -z "${HERDR_ENV:-}" ]]; then
        echo "Error: --resume last is only available inside Herdr; pass --resume ID" >&2
        exit 2
    fi
    if [[ -z "${HERDR_RESUME_ID:-}" ]]; then
        echo "Error: Herdr did not provide HERDR_RESUME_ID; copy the session ID and pass --resume ID" >&2
        exit 2
    fi
    if [[ -n "${HERDR_RESUME_AGENT:-}" ]]; then
        if ! validate_agent "$HERDR_RESUME_AGENT"; then
            echo "Error: Herdr provided unsupported HERDR_RESUME_AGENT '$HERDR_RESUME_AGENT'" >&2
            exit 2
        fi
        if [[ -z "$AGENT" && -z "${START_SH_AGENT:-}" ]]; then
            AGENT=$HERDR_RESUME_AGENT
        elif [[ -n "$AGENT" && "$AGENT" != "$HERDR_RESUME_AGENT" ]] ||
            [[ -z "$AGENT" && -n "${START_SH_AGENT:-}" && "$START_SH_AGENT" != "$HERDR_RESUME_AGENT" ]]; then
            echo "Error: selected agent conflicts with Herdr's $HERDR_RESUME_AGENT resume session" >&2
            exit 2
        fi
    fi
    RESUME_SESSION=$HERDR_RESUME_ID
}

resolve_resume_session
resolve_agent
collect_capacity
if ! $CAPACITY_READY && ! $FORCE_CAPACITY; then
    printf 'Error: N+1 capacity check failed (%s): %d running agents, %d mCPU, %d MiB available. Use --force-capacity to override.\n' \
        "$CAPACITY_REASON" "${#INVENTORY_PIDS[@]}" "$CAPACITY_CPU_MILLICORES" \
        "$((CAPACITY_MEMORY_AVAILABLE_BYTES / 1048576))" >&2
    exit 1
fi
if ! $CAPACITY_READY && $FORCE_CAPACITY; then
    printf 'Warning: overriding N+1 capacity check (%s).\n' "$CAPACITY_REASON" >&2
fi
check_and_update_agent
set_agent_argv

# Inside a herdr pane, herdr is already the multiplexer: creating a tmux
# session here would nest one inside the pane, consume a phonetic name, and
# confuse herdr's screen-manifest status detection. Exec the agent directly
# and let herdr own the pane. The ambient tmux server herdr rides on already
# carries its own OOM protection, so the choom step below is not needed here.
if [[ -n "${HERDR_ENV:-}" ]]; then
    echo "Detected herdr pane ${HERDR_PANE_ID:-unknown} - skipping nested tmux session."
    echo "Launching $AGENT in the current pane..."
    unset CLAUDECODE
    exec "${AGENT_ARGV[@]}"
fi

# Same reasoning one level down: tmux sets $TMUX in every process it spawns,
# so a non-empty value means we are already inside a tmux client. Creating a
# session here would nest a client inside a client, which tmux refuses to
# attach - the pre-v1.2.1 code created the session and launched the agent
# anyway, then failed at attach-session, leaving a detached session running an
# agent nobody was attached to (and consuming a phonetic name for it). Exec in
# the current pane instead. This is checked after the herdr branch above
# because herdr rides on the same ambient tmux server, so a herdr pane has
# both variables set and should report the more specific reason.
if [[ -n "${TMUX:-}" ]]; then
    CURRENT_SESSION=$(tmux display-message -p '#S' 2>/dev/null)
    echo "Already inside tmux (session: ${CURRENT_SESSION:-unknown}) - not nesting a new session."
    echo "Launching $AGENT in the current pane..."
    unset CLAUDECODE
    exec "${AGENT_ARGV[@]}"
fi

# Ensure tmux config directory exists
mkdir -p "$TMUX_DIR/plugins"
mkdir -p "$TMUX_DIR/resurrect"

# Create default tmux.conf if it doesn't exist
if [[ ! -f "$TMUX_CONF" ]]; then
    cat > "$TMUX_CONF" << 'TMUXCONF'
# Remap prefix to Ctrl-a
set -g prefix C-a
unbind C-b
bind C-a send-prefix

# Enable mouse
set -g mouse on

# Start windows at 1
set -g base-index 1
setw -g pane-base-index 1

# Better colors
set -g default-terminal "screen-256color"

# Faster escape
set -sg escape-time 10

# History (kept modest deliberately - see the OOM-protection note below;
# large scrollback across many sessions was a contributing factor in the
# 2026-05-25 tmux-server OOM incident)
set -g history-limit 2000

# Split panes with | and -
bind | split-window -h -c "#{pane_current_path}"
bind - split-window -v -c "#{pane_current_path}"

# Reload config
bind r source-file ~/.tmux.conf \; display "Reloaded!"

# TPM plugins
set -g @plugin 'tmux-plugins/tpm'
set -g @plugin 'tmux-plugins/tmux-sensible'
set -g @plugin 'tmux-plugins/tmux-resurrect'

# Initialize TPM
run '~/.tmux/plugins/tpm/tpm'
TMUXCONF
fi

# Install TPM and plugins if needed
install_tpm
install_plugins

# Source updated config for any existing tmux server
if tmux list-sessions &>/dev/null; then
    echo "Updating tmux configuration..."
    tmux source-file "$TMUX_CONF" 2>/dev/null || true
fi

# Find an available session name
SESSION_NAME=$(find_available_session_name)

if [[ -z "$SESSION_NAME" ]]; then
    echo "Error: All phonetic alphabet session names are in use (alpha through zulu)."
    echo "Please close an existing tmux session and try again."
    exit 1
fi

# Create the tmux session with our config and start the selected agent
echo "Creating tmux session: $SESSION_NAME (agent: $AGENT)"
tmux -f "$TMUX_CONF" new-session -d -s "$SESSION_NAME" -c "$START_SH_WORKDIR"

# Protect the tmux server from the OOM killer: on memory exhaustion the kernel
# should kill a claude worker pane, not the server (killing the server takes
# down every session at once). See the 2026-05-25 OOM incident. Needs
# passwordless sudo for choom.
SERVER_PID=$(tmux -f "$TMUX_CONF" display-message -t "$SESSION_NAME" -p '#{pid}' 2>/dev/null)
if [[ -n "$SERVER_PID" ]]; then
    if sudo -n choom -n -1000 -p "$SERVER_PID" >/dev/null 2>&1; then
        echo "Protected tmux server $SERVER_PID from OOM killer (oom_score_adj=-1000)"
    else
        echo "Warning: could not set OOM protection on tmux server $SERVER_PID (needs passwordless sudo + choom)"
    fi
fi

# tmux needs one shell command rather than an argv. Quote every element so a
# session name containing whitespace or shell metacharacters remains exactly
# one inert resume argument when the pane's shell evaluates the command.
printf -v AGENT_COMMAND '%q ' "${AGENT_ARGV[@]}"
AGENT_COMMAND=${AGENT_COMMAND% }
tmux send-keys -t "$SESSION_NAME" "unset CLAUDECODE && exec $AGENT_COMMAND" Enter

# Attach to the session
echo "Attaching to session: $SESSION_NAME"
tmux -f "$TMUX_CONF" attach-session -t "$SESSION_NAME"
