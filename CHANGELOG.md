# Changelog

User-visible changes are recorded here. Release archives under
`releases/vVERSION/` remain the immutable record of exact shipped artifacts.

## 1.8.0 - 2026-11-23

- `start` with no agent now chooses between Claude and Codex from subscription
  quota and launches the one with more usable headroom. Readings are
  reset-aware: a reading taken before its window reset counts as 0% used, and
  agents are scored by remaining quota minus the share of the window still to
  run, so quota about to expire unused is spent first. Model-scoped Claude
  limits apply only to the launch model.
- Add `start auto`, `START_SH_AGENT=auto`, and `START_SH_AGENT_SELECTION`
  (`prompt` restores the 1.7 prompt). If usage is unknown the previous prompt
  or Claude default still applies.
- A named agent is never overridden; it warns when that subscription is
  exhausted. Resumed sessions are never auto-routed.
- When every agent is exhausted, auto mode exits `75` naming the earliest
  reset; `--wait` sleeps until it and launches.
- Add `start quota [--json]` for the live reading and decision. `start status`
  shows the cached view and adds the additive `quota` JSON field and
  `agent_source: "auto"`.
- Claude usage comes from the OAuth usage endpoint (token passed on curl's
  stdin, never argv) or the usage-statusline cache; Codex usage from
  `codex app-server` `account/rateLimits/read` or its session logs.

## 1.7.0 - 2026-11-01

- Default `start claude` to `claude-opus-5-5` at `high` effort, replacing
  `sonnet`, and `start codex` to `gpt-6.1-sol` at `high` effort, replacing
  whatever `~/.codex/config.toml` selected.
- Add `START_SH_CLAUDE_EFFORT` and `START_SH_CODEX_EFFORT`.
- An explicitly empty model or effort variable now omits the flag so the agent's
  own configuration applies. An empty `START_SH_CLAUDE_MODEL` previously meant
  the default model.
- Let `start codex -- --model NAME` replace the default model, because Codex
  rejects a repeated `--model`.

## 1.6.0 - 2026-10-07

- Add explicit `safe` and `fleet` profiles. Fresh installs choose safe defaults;
  existing no-profile installations keep their prior fleet behavior.
- Add `always`, `daily`, `missing-only`, and `never` update policies for
  deterministic or lower-latency launches.
- Add network-free `start status [--json]` and `start doctor --offline` modes
  with checked-in JSON schemas for agents and automation.
- Pass native agent arguments safely after `--`.
- Add `--resume last` using the Herdr `HERDR_RESUME_ID` and
  `HERDR_RESUME_AGENT` handoff contract.
- Diagnose unsafe config/profile ownership and modes, and document that
  `config.sh` is trusted arbitrary Bash.

## 1.5.1 - 2026-10-07

- Publish the v1.5.0 source state through the automated release workflow; no
  launcher behavior changed.

## 1.5.0 - 2026-10-05

- Add `start doctor` and the `harnessctl-doctor-v1` JSON diagnostic interface.
- Add `-C`/`--workdir` and make the caller's current directory the consistent
  default across bare-shell, tmux, and Herdr launches.
- Report the exact update stage that failed, including an unusable OpenSSL
  executable.
- Expand human, automation, security, troubleshooting, architecture, and
  release documentation.

## 1.4.0 - 2026-10-03

- Extract the launcher into the standalone `harnessctl` repository.
- Add signed automatic and explicit launcher updates.
- Add an authenticated installer and protected OpenBao Transit release flow.
- Support Claude Code and Codex selection and resume dispatch.
- Avoid nested tmux sessions inside tmux and Herdr.
- Preserve the original fleet model, permission, tmux, and working-directory
  defaults during extraction.
