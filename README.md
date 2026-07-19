# devcontainer

A clean, generic baseline [Dev Container](https://containers.dev/) whose
headline promise is: **the Claude Code CLI works well out of the box** —
installed in the image, sandbox-capable (bubblewrap + socat), sensible
defaults, good terminal ergonomics (zsh + tmux + fzf). Nothing vendor-specific,
nothing personal, no secrets in the repo tree.

## Prerequisites

- Docker (Docker Engine on Linux, or Docker Desktop on macOS/Windows).
- VS Code with the **Dev Containers** extension (or the
  [`devcontainer` CLI](https://github.com/devcontainers/cli)).
- Works on amd64 and arm64 (all installs are architecture-aware).

## Quick start

Two ways to consume this repo:

1. **Try it directly** — clone this repo, open it in VS Code, and choose
   *Reopen in Container*.
2. **Adopt it in your project** — copy the `.devcontainer/` directory into
   your repo. No other files are needed; the container mounts your project at
   the default `/workspaces/<name>` location.

Then open a terminal (tmux starts automatically in the VS Code integrated
terminal; elsewhere run `tmux`) and run `claude`.

## What's inside

| Thing | Why |
| --- | --- |
| `ubuntu:24.04` base | Plain, multi-arch, no vendor baggage |
| Claude Code CLI (baked into the image) | The point of this repo; starts offline-capable |
| `bubblewrap`, `socat` | Claude Code's OS-level sandbox |
| Node (devcontainer feature) | npx-launched MCP servers work out of the box |
| `gh` (pinned) | PR/issue workflows, used heavily by Claude |
| zsh + Oh My Zsh, tmux, fzf (pinned), `fd`, `ripgrep`, `jq`, `tree`, `htop`, `vim` | Terminal ergonomics for you and the agent |
| `git`, `git-lfs`, `python3`, `curl`, `wget`, `rsync`, `openssh-client` | Table stakes |
| Non-root `vscode` user with passwordless sudo | Devcontainer convention; UID remapped to yours automatically |

Lifecycle: `post_create.py` runs once per container create — it seeds Claude
onboarding state, guards volume ownership, and runs a non-fatal sandbox probe
(`check_sandbox.sh`, standalone and re-runnable any time:
`bash .devcontainer/check_sandbox.sh`).

## Claude auth & persistence

The contract: **Claude login/settings and shell history survive rebuilds;
everything else rebuilds from the image.** The Dockerfile is the source of
truth.

- Run `claude` once and log in. Credentials and settings live in the
  `claude-code-config` named volume (mounted at `~/.claude`, selected via
  `CLAUDE_CONFIG_DIR`), which is **shared across projects on this machine** —
  you log in once per machine, not once per repo.
- Shell history and `/commandhistory/.zshrc.local` (your personal zsh tweaks)
  live in the `command-history` volume.
- Reset everything: `docker volume rm claude-code-config command-history`
  (stop/remove the container first).
- Prefer per-project isolation instead? Change the mount source to
  `claude-code-config-${devcontainerId}`. On a multi-user host (shared Docker
  daemon), rename the volumes per user the same way — though users of a shared
  daemon are mutually root-equivalent anyway.
- `CLAUDE_CODE_OAUTH_TOKEN` is passed through from the host environment for
  **headless/CI use only** (create one with `claude setup-token`); when the
  host variable is absent it arrives as an empty string, which behaves the
  same as unset (verified: normal login flow).
- Claude self-updates land in the container's writable layer and vanish on
  rebuild — rebuilding the container is how you upgrade.

Never bind-mount your container `$HOME` into the repo tree: SSH keys,
tokens, and credentials would end up inside a git workspace.

## Security defaults

- **Claude Code's permission prompts are ON** (no `bypassPermissions`). The
  two relaxed container flags below are acceptable *because* the permission
  system stays on; weaken one boundary, not both.
- The container runs with `--security-opt seccomp=unconfined` and
  `--security-opt apparmor=unconfined`. These are what let Claude Code's
  bubblewrap sandbox create user/network namespaces inside a container:
  Docker's default seccomp profile blocks the namespace clones, and Ubuntu
  23.10+ hosts additionally restrict unprivileged user namespaces via
  AppArmor. Trade-off: container-level isolation is weakened so that
  *in-container, per-command* sandboxing can work. If you remove these flags,
  everything still runs — Claude just loses OS-level sandboxing.
- On Ubuntu 23.10+ hosts one **host-side** knob is also required (verified:
  with it the flags above pass the full sandbox probe; without it nothing
  short of host changes works):

  ```sh
  sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0   # persist in /etc/sysctl.d/
  ```

  Price this consciously: it relaxes a **host-wide** hardening default —
  unprivileged user namespaces for *all* host processes, the pre-Ubuntu-23.10
  behavior. On shared machines, a scoped alternative is a custom AppArmor
  profile loaded on the host (docker-default plus `mount` and `userns` rules)
  referenced via `--security-opt apparmor=<profile>`; not shipped here because
  it requires host-side profile management.
- On macOS/Windows the container runs inside Docker Desktop's Linux VM: the
  Ubuntu host knob above does not apply there, and sandbox support is
  unverified — run `check_sandbox.sh` and trust its output.
- Never use `--privileged` for this; it is a strictly larger hammer (and it
  does not even fix the host-knob case above — verified).
- To opt in to skipping permission prompts (trusting the container as your
  isolation boundary), add to `~/.claude/settings.json` in the container:

  ```json
  { "permissions": { "defaultMode": "bypassPermissions" } }
  ```

## Sandbox troubleshooting

Run the probe any time:

```sh
bash .devcontainer/check_sandbox.sh
```

The probe pattern-matches the failure and prints the one missing knob:

- *"No permissions to create new namespace"* — Docker's default seccomp
  profile; add `--security-opt seccomp=unconfined` to `runArgs`.
- *"setting up uid map: Permission denied"* — the **host** restricts
  unprivileged user namespaces; set the host sysctl shown above.
- *"Failed to make / slave"* — the docker-default AppArmor profile denies
  mount; add `--security-opt apparmor=unconfined` to `runArgs`.
- *"loopback ... RTM_NEWADDR"* — an extra host LSM layer strips capabilities
  inside new user namespaces; start with the sysctl above.

The probe failing is never fatal: Claude Code detects the situation and
runs without OS-level sandboxing.

## Customizing

- **Add packages** at the end of the matching themed `RUN` group in the
  Dockerfile (groups are split for layer-cache friendliness).
- **Toolchains**: add [features](https://containers.dev/features), e.g.
  `"ghcr.io/devcontainers/features/python:1": {}`, or `pipx`/`uv` installs in
  the Dockerfile.
- **Dotfiles**: edit `.devcontainer/dotfiles/` (baked into the image; rebuild
  to apply). For personal tweaks that survive rebuilds without touching the
  repo, use `/commandhistory/.zshrc.local`.

## Recipes

Deliberately not shipped by default; add what you need.

- **Docker access (outside-of-docker)** — add
  `"ghcr.io/devcontainers/features/docker-outside-of-docker:1": { "moby": false }`
  to `features`. Caveat: the host daemon sees *host* paths, so `-v` mounts of
  container paths need translation (a common DooD footgun).
- **VS Code tunnel** — install the standalone CLI
  (`curl -fsSL 'https://code.visualstudio.com/sha/download?build=stable&os=cli-alpine-x64' | sudo tar -xz -C /usr/local/bin`,
  arm64: `cli-alpine-arm64`). In the VS Code integrated terminal, `code`
  is shadowed by the remote-cli stub (no `tunnel` subcommand), so link an
  unshadowed name first:
  `sudo ln -sf /usr/local/bin/code /usr/local/bin/code-tunnel`, then run
  `code-tunnel tunnel`.
- **GPU (NVIDIA)** — add `"--gpus", "all"` to `runArgs` (requires the NVIDIA
  container toolkit on the host).
- **X11 GUI apps** — add `"-e", "DISPLAY"` and
  `"-v", "/tmp/.X11-unix:/tmp/.X11-unix:rw"` to `runArgs`.
- **Serial devices** — prefer explicit `"--device=/dev/ttyACM0"` over broad
  device-cgroup rules or mounting all of `/dev`.
- **Host networking** — add `"--network=host"` to `runArgs` (Linux hosts).

## Known limitations

- Behind a corporate proxy/allowlist, the build and first run need:
  `claude.ai`, `downloads.claude.ai` (the CLI binary), `api.anthropic.com`,
  `github.com` (+ `objects.githubusercontent.com`, `raw.githubusercontent.com`),
  `ghcr.io`, `registry.npmjs.org`, `nodejs.org` (the node feature installs via
  nvm), `archive.ubuntu.com`/`ports.ubuntu.com`.
- Oh My Zsh is cloned unpinned at image build time (deliberate: it is cosmetic
  shell tooling, refreshed on rebuild; pin a commit in the Dockerfile if your
  builds must be reproducible).
- Claude CLI self-updates are ephemeral (see persistence contract above).
