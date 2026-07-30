FROM ubuntu:24.04

# Avoid interactive prompts during package installation
ENV DEBIAN_FRONTEND=noninteractive
ENV LANG="en_US.UTF-8"
ENV LC_ALL="en_US.UTF-8"

# Install packages in themed groups (split for local caching; add new packages
# at the end of the relevant group).

# Generate en_US.UTF-8 locale (ENV is set above, but data files need to exist;
# a bare C locale degrades TUI apps such as the Claude Code CLI)
RUN apt-get update && apt-get install -y --no-install-recommends locales \
  && locale-gen en_US.UTF-8

# Sandboxing support for Claude Code
RUN apt-get update && apt-get install -y --no-install-recommends \
  bubblewrap \
  socat

# Core tools
RUN apt-get update && apt-get install -y --no-install-recommends \
  ca-certificates \
  curl \
  git \
  git-lfs \
  jq \
  less \
  openssh-client \
  rsync \
  sudo \
  unzip \
  vim \
  wget \
  zsh

# Python for the devcontainer lifecycle script (stdlib only; no pip needed)
RUN apt-get update && apt-get install -y --no-install-recommends \
  python-is-python3 \
  python3

# Modern CLI tools
RUN apt-get update && apt-get install -y --no-install-recommends \
  fd-find \
  htop \
  ripgrep \
  tmux \
  tree

# Orca ADE headless runtime prerequisites.
# zlib1g-dev provides the unversioned libz.so symlink the AppImage needs; the
# rest is the standard Electron/Chromium runtime set. Orca is an Electron app,
# so these are required even headless — Chromium links them at startup, before
# it ever decides not to draw anything.
RUN apt-get update && apt-get install -y --no-install-recommends \
  file \
  xvfb \
  zlib1g-dev \
  libglib2.0-0 \
  libnss3 \
  libnspr4 \
  libatk1.0-0 \
  libatk-bridge2.0-0 \
  libcups2 \
  libdrm2 \
  libgbm1 \
  libasound2t64 \
  libxcomposite1 \
  libxdamage1 \
  libxfixes3 \
  libxrandr2 \
  libxkbcommon0 \
  libpango-1.0-0 \
  libcairo2 \
  libgtk-3-0t64 \
  libxshmfence1 \
  libxtst6

# Expose fd under its real name (Ubuntu packages it as fdfind). A symlink,
# not a shell alias, so scripts and Claude Code itself can use it too.
RUN ln -sf "$(command -v fdfind)" /usr/local/bin/fd

# Install fzf from GitHub releases (need 0.48+ for built-in shell integration)
ARG FZF_VERSION=0.70.0
RUN ARCH=$(dpkg --print-architecture) && \
  case "${ARCH}" in \
    amd64) FZF_ARCH="linux_amd64" ;; \
    arm64) FZF_ARCH="linux_arm64" ;; \
    *) echo "Unsupported architecture: ${ARCH}" && exit 1 ;; \
  esac && \
  curl -fsSL "https://github.com/junegunn/fzf/releases/download/v${FZF_VERSION}/fzf-${FZF_VERSION}-${FZF_ARCH}.tar.gz" | tar -xz -C /usr/local/bin

# Install GitHub CLI (pinned .deb; the Ubuntu archive version is frozen-old)
ARG GH_VERSION=2.72.0
RUN ARCH=$(dpkg --print-architecture) && \
  curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${ARCH}.deb" -o /tmp/gh.deb && \
  dpkg -i /tmp/gh.deb && \
  rm /tmp/gh.deb

# Install Oh My Zsh system-wide: user-agnostic and image-owned, so image
# rebuilds refresh it (nothing shell-related hides in a persistent volume)
RUN git clone --depth=1 https://github.com/ohmyzsh/ohmyzsh.git /opt/oh-my-zsh

# Set up the non-root user. ubuntu:24.04 ships a default `ubuntu` user at
# UID/GID 1000, so instead of blindly creating a user we rename whatever
# already occupies the target UID/GID. VS Code's updateRemoteUserUID (on by
# default) then remaps the UID to the host user at container-create time.
ARG USERNAME=vscode
ARG USER_UID=1000
ARG USER_GID=$USER_UID
RUN set -eux; \
    # If the GID is taken by some other group, rename that group to our username
    if getent group $USER_GID >/dev/null; then \
        existing_group=$(getent group $USER_GID | cut -d: -f1); \
        if [ "$existing_group" != "$USERNAME" ]; then \
            groupmod -n $USERNAME $existing_group; \
        fi; \
    else \
        groupadd --gid $USER_GID $USERNAME; \
    fi; \
    # Same dance for the UID
    if getent passwd $USER_UID >/dev/null; then \
        existing_user=$(getent passwd $USER_UID | cut -d: -f1); \
        if [ "$existing_user" != "$USERNAME" ]; then \
            usermod -l $USERNAME -d /home/$USERNAME -m $existing_user; \
            usermod -s /bin/zsh $USERNAME; \
        fi; \
    else \
        useradd --uid $USER_UID --gid $USER_GID -m $USERNAME -s /bin/zsh; \
    fi; \
    echo "$USERNAME ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/$USERNAME; \
    chmod 0440 /etc/sudoers.d/$USERNAME

# Pre-create the named-volume mount points with the right ownership. Docker
# populates a fresh named volume from the image path on first mount, so this
# also fixes the volume's ownership (post_create.py re-checks as a fallback).
RUN mkdir -p /home/$USERNAME/.claude /commandhistory \
      /home/$USERNAME/.local/ \
      /home/$USERNAME/.local/opt/orca \
      /home/$USERNAME/.config/orca \
  && chown -R $USER_UID:$USER_GID \
      /home/$USERNAME/.claude /commandhistory \
      /home/$USERNAME/.local/ \
      /home/$USERNAME/.local/opt/orca \
      /home/$USERNAME/.config/orca

# Dotfiles live in the image home (no volume over $HOME), so an image rebuild
# refreshes them; persistent personal tweaks go in /commandhistory/.zshrc.local
COPY --chown=$USER_UID:$USER_GID dotfiles/ /home/$USERNAME/

USER $USERNAME

# Install the Claude Code CLI into the image (native binary under
# ~/.local/share/claude, symlinked from ~/.local/bin/claude). Image = software:
# the container starts offline-capable. Self-updates land in the writable
# container layer and are ephemeral by design (rebuild = upgrade).
# The installer's first-start writes machine-specific state (machineID/userID)
# to ~/.claude.json and ~/.claude/; strip it so the image stays generic —
# runtime state lives in CLAUDE_CONFIG_DIR on a named volume instead.
RUN curl -fsSL https://claude.ai/install.sh | bash \
  && rm -rf /home/$USERNAME/.claude.json \
  && find /home/$USERNAME/.claude -mindepth 1 -delete
