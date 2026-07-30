# Orca fleet-of-agents inside the devcontainer

*Design + handoff, 2026-07-29, draft. Runs an [Orca](https://www.onorca.dev/) ADE runtime server inside
the `/code` devcontainer so a fleet of coding agents works in parallel isolated worktrees, driven from a
thin client (macOS desktop, laptop, phone).*

## Goals / non-goals

- **Goals**: (1) `orca serve` runs **inside** the devcontainer — every agent process, worktree, build and
  terminal stays containerized; (2) run N *different* tasks concurrently, each in its own worktree of the
  `/code` superproject; (3) drive it from the macOS Orca desktop app.
- **Non-goals** (for now): replacing tmux or the VS Code tunnel (Orca is additive, and remains the
  fallback); the browser web client (blocked upstream, see Risks); fanning one prompt across multiple
  agent CLIs to compare — the win here is throughput, not comparison.

## Decisions already made

Settled during design. Do not re-litigate these without asking.

| Decision | Rationale |
|---|---|
| Orca runtime runs **in** the devcontainer, not on the host | Isolation is the whole point. Host runs pixels only. |
| Orca project is the **`/code` superproject**, not per-submodule | Unit of work is a root-level task that may span submodules; `work/`, `AGENTS.md`, `.claude/` all live at the root. |
| **Full build per worktree** | Agents must compile and test end-to-end. Disk cost accepted; more storage will be bought if needed. |
| Submodules via **`git submodule update --init`** (not grafted worktrees) | Vanilla git, no unusual layout for Orca's worktree lifecycle to fight. Costs a full object-store copy per submodule per worktree — accepted deliberately over a cheaper but exotic scheme. |
| Orca installed to **bind-mounted home**, not baked into the image | Client/server protocol versions must match; the macOS app auto-updates and the headless AppImage never does. Updating must not require an image rebuild. |
| **Tailscale** for reachability | One dependency satisfies macOS desktop, phone, and off-VPN work. Orca's own docs assume it. |

## Architecture

```
macOS  ── Orca desktop app (client: UI only, no execution)
              │  ws://<tailscale-ip>:6768
host jiwenc-ubuntu-01
  └─ devcontainer  (--network=host, so :6768 needs no port publishing)
     └─ orca serve
        ├─ project:   /code            (superproject, branch main)
        ├─ worktrees: /code/.worktrees/<task>/
        ├─ agents:    claude, codex, … (creds from bind-mounted ~/.claude)
        └─ terminals  (survive client disconnect)
```

The server owns repos, worktrees, terminals, agent sessions and provider credentials. Clients render UI
and send input. Agents keep running when the client disconnects or sleeps — this is what replaces tmux's
durability for agent sessions.

## Verified facts

Measured on `jiwenc-ubuntu-01` on 2026-07-29. Trust these; they were probed, not assumed.

- `/code` superproject: **1416 tracked files at root**, branch `main`, remote
  `ssh://git@gitlab-master.nvidia.com:12051/jiwenc/isaac.git`. `.git` is 37G. **26 submodules declared
  in `.gitmodules`, all 26 initialized** (`git submodule status` shows no `-` entries); six were at a
  commit differing from the recorded one at measurement time.
- **A root superproject worktree costs 24M** and leaves submodule dirs empty.
- `git submodule update --init <sub>` inside a root worktree **works**, and leaves the main `/code`
  checkout **undisturbed** (verified with `Emissary`).
- Each such init creates a **separate object store** at `.git/worktrees/<name>/modules/<sub>` with
  **no alternates file and no hardlinks** (different inodes, link count 1). Cost per worktree per submodule:

  | Submodule | Object store |
  |---|---|
  | `CXR/Runtime` | 4.0G |
  | `Lab` | 1.9G |
  | `MuJoCoXR` | 509M |
  | `LeRobot` | 391M |
  | `Utils/Apex` | 2.1M |

- Disk: **104G free, 88% used** on `/code`.
- Teardown gotcha: `git worktree remove --force <root>` succeeds but leaves a dangling admin record
  under `.git/modules/<sub>/worktrees/`. **Teardown must end with `git -C <sub> worktree prune`.**
- Container currently lacks `file` (an Orca headless prerequisite) and `tailscale`. Nothing listens on 6768.
- Host addresses: `10.112.219.208` (corp), hostname `jiwenc-ubuntu-01`.

## Implementation

### 1. Dockerfile prerequisites

`.devcontainer/Dockerfile` already has `curl`, `jq`, `zlib1g-dev`. Add only:

```dockerfile
# Orca ADE headless runtime prerequisites
RUN apt-get update && apt-get install -y --no-install-recommends file xvfb
```

Do **not** install the AppImage here — see the version-skew decision above.

### 2. `.devcontainer/orca_update.sh` (new)

Installs/updates Orca into the bind-mounted home so it survives rebuilds and can be re-pinned without one.
Extract the AppImage rather than relying on FUSE:

```bash
ORCA_DIR="$HOME/.local/opt/orca"
curl -L "https://github.com/stablyai/orca/releases/latest/download/orca-linux.AppImage" -o /tmp/orca.AppImage
chmod +x /tmp/orca.AppImage
cd /tmp && ./orca.AppImage --appimage-extract >/dev/null
rm -rf "$ORCA_DIR" && mkdir -p "$(dirname "$ORCA_DIR")" && mv squashfs-root "$ORCA_DIR"
mkdir -p "$HOME/.local/bin"
ln -sf "$ORCA_DIR/AppRun" "$HOME/.local/bin/orca"
```

Take a version argument so the server can be pinned to whatever the macOS client is on. Restart the
server after swapping the binary.

### 3. `.devcontainer/post_start.sh` launcher block

Model it on the existing `code-tunnel` block — idempotent, backgrounded, run as `$REAL_USER` (not root;
Chromium's sandbox wants non-root), state under `~/.config/orca` on the bind-mounted home.

```bash
# --- Start the Orca runtime server (idempotent) ---
# Prefer the tailnet address; fall back to the corp IP while Tailscale is pending.
ORCA_BIN="$USER_HOME/.local/opt/orca/AppRun"
ORCA_ADDR="$(tailscale ip -4 2>/dev/null | head -1)"
ORCA_ADDR="${ORCA_ADDR:-$(ip -4 addr show | grep -oP 'inet \K10\.[0-9.]+' | head -1)}"

if [ ! -x "$ORCA_BIN" ]; then
  echo "[post_start] Orca not installed; run .devcontainer/orca_update.sh once."
elif ss -ltn 2>/dev/null | grep -q ':6768'; then
  echo "[post_start] Orca server already running, skipping."
else
  run_as_user mkdir -p "$USER_HOME/.config/orca"
  run_as_user env -u DISPLAY LIBGL_ALWAYS_SOFTWARE=1 \
    nohup "$ORCA_BIN" serve --port 6768 --pairing-address "$ORCA_ADDR" --mobile-pairing \
    >>"$USER_HOME/.config/orca/serve.log" 2>&1 &
  disown || true
  echo "[post_start] Orca server starting on ${ORCA_ADDR}:6768 (log: ~/.config/orca/serve.log)"
fi
```

Three deliberate details:

- **Absolute `$ORCA_BIN`** — the existing `run_as_user` helper sets `PATH="/usr/local/bin:$PATH"`, which
  does *not* include `~/.local/bin`, so invoking `orca` by name would fail. Same class of bug the
  `code-tunnel` symlink comment already warns about.
- **`env -u DISPLAY`** — `devcontainer.json` forwards `DISPLAY` for GUI sim work, but Orca only
  auto-starts its own Xvfb on `:99` when `DISPLAY` is *unset*. Leaving it set aims the runtime at the
  host X server for no reason.
- **`LIBGL_ALWAYS_SOFTWARE=1`** — keeps the runtime's Chromium off the GPU that Isaac needs.

The address probe prefers the tailnet and degrades to the corp IP, so this block works before and after
step 4 lands without edits.

### 4. Tailscale

Install on the host, join the tailnet, use the `100.x.y.z` address for `--pairing-address`. This is what
makes the macOS client work off-VPN and is a hard prerequisite for the mobile app.

Orca's docs are explicit: *"Do not expose the Orca port to public internet."* Because the container runs
`--network=host`, `serve` binding `0.0.0.0:6768` is live on the corp LAN, guarded only by pairing tokens.
Prefer binding to the tailnet interface, or firewall 6768.

### 5. Worktree setup hook — `.devcontainer/orca_worktree_setup.sh` (new)

Invoked by Orca's per-repo setup hook:

```
orca worktree create --repo id:<code> --name <task> \
    --agent claude --prompt "<task>" --setup run --json
```

The hook must:

1. **Guard on free space first** — refuse with a clear error below a threshold (~40G) rather than leaving
   a half-built tree. This is the mitigation for the deliberate disk cost of the chosen submodule strategy.
2. `git submodule update --init <subs>` for the submodules named in an **`ORCA_SUBMODULES`** env var
   supplied at creation time. Inferring them from the prompt text would be fragile.
3. Run the per-repo build bootstrap for each: `Teleop` → cmake configure; `Lab` → `uv` venv +
   `pip install -e`; `Utils/Apex` → `npm ci && prisma generate`.
4. **Re-register the `/code` project idempotently** — see Risks; headless reconnects have been reported
   to clear registered projects.

Open question for whoever implements this: whether `ORCA_SUBMODULES` defaults to empty (a docs-only task
costs 24M) or to the active set `Teleop,Lab,MuJoCoXR` (~2.5G, immediately useful). Not yet decided.

### 6. Disk hygiene

A prune helper wrapping `orca worktree list --json` to reap merged/abandoned tasks, ending with
`git -C <sub> worktree prune` per the teardown gotcha above. Given the chosen strategy trades disk for
simplicity, this is not optional housekeeping — it is load-bearing.

### 7. macOS client

1. Install Orca on macOS (Apple Silicon / Intel DMG, or Homebrew).
2. **Settings → Remote Orca Servers → Add Server**, paste the pairing link from
   `~/.config/orca/serve.log`.
3. Connect.

Keep the macOS app's version and the container's AppImage in lockstep (step 2).

## Risks / known upstream issues

- **[#9047](https://github.com/stablyai/orca/issues/9047) (open)** — the **browser web client cannot
  launch agents, open terminals, or load files** for workspaces on a headless `orca serve` host.
  *"Local PTYs are unavailable in the web client"* / *"Couldn't determine which host owns this workspace."*
  No fix version, no documented workaround. **Desktop and mobile clients are unaffected**, which is why
  the macOS desktop app is the primary surface rather than the vscode.dev-style browser habit.
- **Protocol version skew hard-blocks.** Docs: *"If the server row reports an incompatible protocol
  version, update Orca on both computers."* v1.4.152 added a `ProtocolBlockScreen`. The macOS app
  auto-updates; the headless AppImage never does. This is why step 2 exists.
- **Reported rough edges on this exact config**: local-folder routing errors affecting macOS users,
  invalid host ID errors on remote connections, and headless reconnection clearing registered projects.
- **Single GPU, N agents.** Nothing here arbitrates GPU access between concurrent sim runs. If tasks
  actually run Isaac concurrently, expect contention; a `flock` around sim invocations or a hard cap on
  fleet width may be needed. Not designed yet.

## Verification checklist

- [ ] `orca serve` starts from `post_start.sh` on a fresh container start, and is idempotent on restart.
- [ ] Pairing state under `~/.config/orca` survives a container rebuild (as `~/.vscode-cli` does).
- [ ] macOS desktop app pairs and lists the `/code` project.
- [ ] `orca worktree create … --setup run` produces a worktree that builds the target submodule.
- [ ] Main `/code` checkout is unmodified after create *and* teardown.
- [ ] Teardown leaves no dangling worktree admin records (`git worktree list` clean in each submodule).
- [ ] Free-space guard refuses cleanly instead of half-building.
- [ ] Agents keep running with the macOS client closed.

## References

- [Orca](https://www.onorca.dev/) · [stablyai/orca](https://github.com/stablyai/orca) (MIT)
- [Remote Orca Servers](https://www.onorca.dev/docs/remote-servers) · [CLI reference](https://www.onorca.dev/docs/cli/reference)
- [Headless Linux server guide](https://github.com/stablyai/orca/blob/main/docs/reference/headless-linux-server.md)
- [`docs/DevContainer.md`](DevContainer.md) — existing GPU + X11 devcontainer notes

