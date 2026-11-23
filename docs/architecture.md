# Architecture

`harnessctl` deliberately ships as one self-contained Bash launcher. The
installed file is normally `~/start.sh`; `~/.local/bin/start` is a symlink kept
for operator compatibility.

## Runtime flow

1. Read the plain profile, source the selected trusted user config file, and
   parse the command line.
2. For an ordinary launch, apply the resolved update policy and, when due,
   fetch and authenticate signed release metadata.
3. If a newer semantic version exists, download it beside the installed file,
   verify its manifest hash and embedded version, check Bash syntax, replace it
   atomically, and re-exec with the original arguments.
4. Enter the caller/configured/CLI-selected working directory.
5. Resolve the selected agent. With none named (and not resuming), read Claude
   and Codex subscription usage in parallel, assess each window relative to its
   reset, and choose the agent with more headroom; an unknown reading falls
   back to the prompt or Claude default. Then inventory live agents across the host, and check
   effective CPU and memory headroom for one more launch. Existing CCDash hook
   records may add session IDs, but process liveness determines the count.
6. Apply the agent update policy and build its argv without shell evaluation.
   Native arguments after `--` remain array entries.
7. In Herdr or an existing tmux client, execute the agent directly. Otherwise,
   create a NATO-named tmux session and safely quote the argv sent to its shell.

`start update` stops after step 3. `start status` and `start doctor` do not run
the update or agent-update paths; offline doctor also skips release metadata.
`start quota` runs only the live usage read from step 5 and reports the decision.

## Source and generated files

| Path | Role |
| --- | --- |
| `start.sh` | Canonical launcher, trust anchor, and verifier implementation |
| `scripts/install.sh.in` | Canonical installer wrapper template |
| `install.sh` | Generated installer; do not edit directly |
| `start.sh.version` | Generated version file |
| `artifact-manifest.txt` | Signed artifact/version bindings for the current release |
| `artifact-manifest.sig` | Detached Transit signature for the current release |
| `keys/release-signing.pub` | Public verification key only |
| `releases/vVERSION/` | Immutable exact release artifacts |
| `scripts/release.py` | Generate, prepare, verify, sign in tests, and archive releases |

The installer embeds the same trust block and verification functions as the
launcher. `scripts/release.py generate` is the only supported way to refresh
the generated files.

## Trust boundaries

The initial installer is a bootstrap trust decision. Once the embedded key is
trusted, the detached signature authenticates the manifest, and the manifest
authenticates the launcher bytes and version. The raw GitHub mirror is a
distribution channel, not a trust anchor. Forgejo is the only writable Git
origin; GitHub is populated by its server-side mirror.

Production signing occurs in a protected Argo WorkflowTemplate. Preparation,
signing, verification, and publication run in ordered containers sharing a
temporary workspace. Only the signing container receives an OpenBao-audience
token, and the private key never leaves Transit.

## Configuration and policy precedence

The process environment selects the plain profile path and `START_SH_CONFIG`.
The profile supplies a coherent default set. The config file is then sourced,
so assignments in it override incoming variables and profile defaults. CLI
agent, workdir, and one-shot update switches apply last.

The profile is data (`safe` or `fleet`). The config is intentionally arbitrary
trusted Bash. Doctor inspects ownership and group/world write bits, but it
cannot make untrusted sourced code safe.

The selected working directory is one invariant across launch contexts:

```text
-C/--workdir > START_SH_WORKDIR > caller's physical current directory
```

## Diagnostic contract

`start status --json` returns `harnessctl-status-v1` without network access or
mutation. It describes resolved policy and local availability, not remote
release freshness. Its additive `quota` field is the `harnessctl-quota-v1`
object built from cached readings only; `start quota --json` returns the same
object from a live read.

`start doctor --json` returns one object with schema
`harnessctl-doctor-v1`, launcher version, aggregate readiness, warning/failure
counts, and named checks. `pass` and `warn` do not cause a failing exit status;
`fail` does. Optional agents and network reachability are warnings because an
installed launcher can remain usable without them.

Both schemas are checked into `docs/schemas/`. Additive fields and new named
doctor checks are compatible within a schema version; removing or redefining a
field requires a new schema name.
