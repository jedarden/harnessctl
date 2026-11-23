# Command and configuration reference

## Commands

```text
start [claude|codex|auto] [OPTIONS] [-- AGENT_ARGS...]
start [claude|codex] resume ID [OPTIONS] [-- AGENT_ARGS...]
start update
start status [--json]
start quota [--json]
start doctor [--json] [--offline]
start --version
```

| Option | Meaning |
| --- | --- |
| `claude`, `codex` | Select the coding agent |
| `auto` | Select the agent from subscription quota (the default when no agent is named) |
| `--agent NAME` | Long-form agent selection: `claude`, `codex`, or `auto` |
| `resume ID`, `--resume ID` | Resume an exact Claude or Codex session using the selected agent |
| `resume last`, `--resume last` | Consume `HERDR_RESUME_ID` and optional `HERDR_RESUME_AGENT` |
| `-C DIR`, `--workdir DIR` | Select the launch directory |
| `--no-update` | Skip launcher update work for this invocation |
| `--no-agent-update` | Require an installed agent without querying or changing it |
| `--force-capacity` | Override a failed or unavailable N+1 capacity check for one launch |
| `--wait` | In auto mode, sleep until the earliest quota reset instead of exiting `75` when every agent is exhausted |
| `-- AGENT_ARGS...` | Pass every remaining argument unchanged to the agent |
| `update` | Check and update the signed launcher, then exit |
| `status` | Report resolved local state and cached quota without network or changes |
| `quota` | Read live Claude and Codex usage and report the auto selection without launching |
| `doctor` | Run read-only host and signed-source diagnostics |
| `--offline` | With `doctor`, omit the signed-source network check |
| `--json` | With `status`, `doctor`, or `quota`, emit one JSON object |

The CLI agent and workdir override configured values. Supplying both a
positional agent and a different `--agent` is an error. Arguments that belong
to Claude or Codex must follow `--` so the launcher does not interpret them.

Exit status `2` indicates invalid launcher arguments or configuration. Exit
status `75` means auto mode found every installed agent's subscription
exhausted; the message names the earliest reset. A
launcher/installation failure returns nonzero. `doctor` returns `1` only when
at least one required check fails; warnings retain exit status `0`.

## Profiles

The profile file is `${XDG_CONFIG_HOME:-$HOME/.config}/harnessctl/profile` by
default. It is plain data and must contain exactly one line:

```text
safe
```

or:

```text
fleet
```

| Effective profile | Permission mode | Launcher update | Agent update |
| --- | --- | --- | --- |
| `safe` | `default` | `daily` | `missing-only` |
| `fleet` | `bypass` | `always` | `always` |
| `compatibility` (no file on an older install) | `bypass` | `always` | `always` |

The authenticated installer writes `safe` for a fresh install and preserves
an existing install by default. Its `--profile safe|fleet|preserve` option
makes the choice explicit. `compatibility` is reported by `start status`; it
is not a value accepted in the profile file.

## Configuration

The optional `${XDG_CONFIG_HOME:-$HOME/.config}/harnessctl/config.sh` is
sourced as arbitrary Bash. Only use a file you own and trust. It is not a
declarative parser. Its assignments override incoming environment variables;
CLI agent and workdir options override both.

| Variable | Allowed/default value | Purpose |
| --- | --- | --- |
| `START_SH_PROFILE` | `safe`, `fleet`; profile file or compatibility default | Override the selected profile |
| `START_SH_AGENT` | `claude`, `codex`, `auto`; unset follows `START_SH_AGENT_SELECTION` | Default agent |
| `START_SH_AGENT_SELECTION` | `auto` (default), `prompt` | With no agent named: choose from quota, or prompt on a TTY / Claude without one |
| `START_SH_PERMISSION_MODE` | `default`, `bypass`; from profile | Agent approval/sandbox policy |
| `START_SH_UPDATE_POLICY` | `always`, `daily`, `never`; from profile | Automatic launcher check cadence |
| `START_SH_AGENT_UPDATE_POLICY` | `always`, `daily`, `missing-only`, `never`; from profile | Agent install/update cadence |
| `START_SH_CLAUDE_MODEL` | `claude-opus-5-5` | Claude `--model`; empty omits the flag |
| `START_SH_CLAUDE_EFFORT` | `high` | Claude `--effort`; empty omits the flag |
| `START_SH_CODEX_MODEL` | `gpt-6.1-sol` | Codex `--model`; empty omits the flag |
| `START_SH_CODEX_EFFORT` | `high` | Codex `model_reasoning_effort`; empty omits the override |
| `START_SH_WORKDIR` | caller's physical directory | Default launch directory |
| `START_SH_TMUX_CONF` | `~/.tmux/tmux.conf` for a default install | tmux config path |
| `START_SH_UPDATE_URL` | signed GitHub mirror | Alternate signed artifact root |
| `START_SH_STATE_DIR` | `${XDG_STATE_HOME:-$HOME/.local/state}/harnessctl` | Daily-check timestamps |
| `START_SH_CONFIG` | default config path | Select the sourced config file |
| `START_SH_CAPACITY_POLICY` | `enforce` (default), `off` | Require or disable the prelaunch capacity decision |
| `START_SH_AGENT_CPU_MILLICORES` | `1000` | CPU headroom required for the proposed agent |
| `START_SH_CPU_RESERVE_MILLICORES` | `0` | Extra CPU budget reserved for non-agent work |
| `START_SH_AGENT_MEMORY_MIB` | `1024` | Memory required for the proposed agent |
| `START_SH_MEMORY_RESERVE_MIB` | `512` | Memory kept free after the proposed launch |
| `START_SH_QUOTA` | `on` (default), `off` | Read subscription usage at all (off restores pre-1.8 selection and disables warnings) |
| `START_SH_QUOTA_EXHAUSTED_PERCENT` | `95` | A window at or above this is exhausted |
| `START_SH_QUOTA_RESET_GRACE_MINUTES` | `30` | An exhausted window resetting within this is still usable |
| `START_SH_QUOTA_TIMEOUT_SECONDS` | `5` | Per-provider live probe time limit (1-60) |
| `START_SH_QUOTA_CACHE_SECONDS` | `90` | Reuse a reading younger than this without asking again |
| `START_SH_QUOTA_COUNT_CREDITS` | `false` | Treat paid Codex credits as capacity when the plan window is exhausted |
| `START_SH_AUTO_PREFER` | `claude` | Agent kept when its score is within the margin of the best |
| `START_SH_AUTO_MARGIN` | `5` | Score points the other agent must lead by to displace the preferred one |
| `START_SH_CLAUDE_USAGE_URL` | `https://api.anthropic.com/api/oauth/usage` | Claude usage endpoint |
| `START_SH_CLAUDE_CREDENTIALS` | `${CLAUDE_CONFIG_DIR:-~/.claude}/.credentials.json` | Claude OAuth login read for the usage request |
| `START_SH_CLAUDE_USAGE_CACHE` | `~/.cache/claude-usage/usage.json` | usage-statusline cache reused when fresh |
| `START_SH_CODEX_HOME` | `${CODEX_HOME:-~/.codex}` | Codex login and session logs |
| `START_SH_QUOTA_CACHE_DIR` | `${XDG_CACHE_HOME:-~/.cache}/harnessctl/quota` | harnessctl's own reading cache (mode 600, no credentials) |

`START_SH_PROFILE_PATH` selects the plain profile file before configuration is
sourced, so set it in the process environment rather than `config.sh`.

## Host inventory and launch capacity

`start status` scans live `/proc` processes across users and launch methods.
It counts exact `claude` and `codex` executables and the npm Node entrypoints
for those agents. Zombies, kernel threads, launcher shells, similarly named
helpers, and service modes such as `codex app-server` are excluded. The JSON `host.inventory` field gives PID, UID, agent,
counts, and whether the scan was complete; it does not expose command arguments.
When CCDash's existing SessionStart registry is available, a matching live PID
may also carry `session_id`. The launcher checks the agent type and process
start time before attaching that identity. Stale registry records do not count
as running agents, and agents without hooks remain visible through `/proc`.

Before dispatch, the launcher takes a fresh snapshot. It requires the host's
one-minute load average plus the proposed agent's CPU budget and configured
reserve to fit the effective CPU capacity. That capacity is the smallest
of online CPUs, process affinity, and available cgroup v2 quota/cpuset limits.
It also requires the proposed agent's memory budget plus the reserve to fit
the smaller of host `MemAvailable` and remaining cgroup v2 memory limits.
These are planning budgets, not measured per-process usage. By default a new
launch needs one CPU of headroom and 1 GiB plus 512 MiB free.
The load average is host-wide; for a small CPU-limited cgroup, unrelated host
load can make this check conservatively refuse a launch. Use the one-off
override after inspecting that cgroup's own utilization.
Unknown required metrics or an incomplete process scan refuse a launch. The
status command still succeeds and reports `host.capacity.ready=false` with a
reason. `--force-capacity` permits one launch after a failed check;
`START_SH_CAPACITY_POLICY=off` disables enforcement for a trusted host policy.
The snapshot is point-in-time and concurrent launches can race.
If the cgroup v2 mount or current cgroup cannot be inspected, the metrics are
treated as unavailable; cgroup v1 limits are not interpreted.

## Subscription quota and automatic selection

With no agent named, `start` reads both subscriptions and launches the one
with more usable headroom. Name `claude` or `codex` to choose yourself; an
explicit choice is never overridden, only warned about when that subscription
is exhausted (from data already on disk, so an explicit launch stays fast).
A resumed session belongs to one agent and is never auto-routed.

Sources, freshest first; a reading younger than `START_SH_QUOTA_CACHE_SECONDS`
ends the search before any network or process work:

| Agent | Passive (status, warnings) | Live (`start`, `start quota`) |
| --- | --- | --- |
| Claude | harnessctl cache, usage-statusline cache | `START_SH_CLAUDE_USAGE_URL` with the Claude Code OAuth login |
| Codex | harnessctl cache, newest `rate_limits` snapshot in this host's Codex session logs | `codex app-server` `account/rateLimits/read` |

The Claude token is validated and passed to curl as a stdin config line, so it
never appears in argv, output, or the cache. Codex is asked through its own
app-server, so harnessctl never reads the Codex token; the probe runs only
when a Codex login exists. When a live probe fails the newest stale reading is
used and its source and age are shown. If neither agent's usage is known,
selection falls back to the prompt (TTY) or Claude (no TTY).

Each applicable window (5-hour session, weekly, and Claude limits scoped to
the launch model in `START_SH_CLAUDE_MODEL`) is assessed relative to its reset:

- A reading whose reset time has passed counts as 0% used. A cached "100%"
  from before a reset does not block a launch after it.
- `score = remaining% - (share of the window still to run)%`. Positive means
  quota that would expire unused at the reset; a freshly reset window scores
  near zero because its whole budget is still ahead. An agent's score is its
  tightest window.
- A window at or above `START_SH_QUOTA_EXHAUSTED_PERCENT` is exhausted unless
  it resets within `START_SH_QUOTA_RESET_GRACE_MINUTES`.

The highest-scoring available agent wins, except that `START_SH_AUTO_PREFER`
keeps its place while within `START_SH_AUTO_MARGIN` points. If one agent is
exhausted and the other's usage is unknown, the unknown one is launched. If
every installed agent is exhausted, `start` exits `75` naming the earliest
reset, and `start --wait` sleeps until that reset, re-reads usage, and
launches. The usage of other hosts sharing a subscription is included in the
live readings but not in Codex session-log snapshots.

`start quota [--json]` performs the live read and reports each window, score,
and the decision without launching. `start status --json` carries the cached
view in the additive `quota` field, and reports `agent_source: "auto"` when
auto selection would choose.

Example personal-host configuration:

```bash
mkdir -p ~/.config/harnessctl
printf '%s\n' safe > ~/.config/harnessctl/profile
chmod 600 ~/.config/harnessctl/profile
cat > ~/.config/harnessctl/config.sh <<'EOF'
START_SH_AGENT=codex
START_SH_CODEX_MODEL='custom-codex-model'
EOF
chmod 600 ~/.config/harnessctl/config.sh
```

`start` always passes these defaults, so they take precedence over Claude Code's
saved `/model` and `effortLevel` settings and over the `model` and
`model_reasoning_effort` keys in `~/.codex/config.toml`. Set a variable to an
empty value to defer to that agent configuration instead. For one launch, pass
the agent's own flag after `--`, for example `start claude -- --effort low` or
`start codex -- --model gpt-6-sol`.

## Update semantics

- `always` checks on every ordinary launch.
- `daily` performs at most one successful/attempted agent check per 24 hours;
  launcher timestamps are written only after signed metadata succeeds.
- `missing-only` installs the selected agent only when it is absent and never
  queries an installed copy.
- `never` performs no automatic network query and requires the selected agent
  to exist.
- `--no-update` and `--no-agent-update` override policy for one invocation.
- `start update` is explicit and ignores the automatic launcher cadence.

A tracked source checkout is never replaced in place. A failed routine
launcher check preserves installed bytes and continues; a failed explicit
`start update` returns nonzero.

## Installer options

Run the pinned installer with `--help` for its authoritative interface.

| Option | Environment equivalent |
| --- | --- |
| `--script-path PATH` | `START_SH_INSTALL_PATH` |
| `--bin-dir DIR` | `START_SH_BIN_DIR` |
| `--source URL` | none |
| `--profile safe|fleet|preserve` | `START_SH_INSTALL_PROFILE` |
| `--profile-path PATH` | `START_SH_PROFILE_PATH` |
