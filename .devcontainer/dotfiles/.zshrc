# Oh My Zsh (installed system-wide at /opt so image rebuilds refresh it)
export ZSH=/opt/oh-my-zsh
ZSH_THEME=""
plugins=(git)
source $ZSH/oh-my-zsh.sh

# Gruvbox Dark Medium prompt
PROMPT='%F{#b8bb26}%(?.%B>%b.%F{#fb4934}%B>%b)%f %F{#83a598}%~%f $(git_prompt_info)%F{#a89984}$%f '
ZSH_THEME_GIT_PROMPT_PREFIX="%F{#fabd2f}"
ZSH_THEME_GIT_PROMPT_SUFFIX="%f "
ZSH_THEME_GIT_PROMPT_DIRTY=" %F{#fb4934}*%f"
ZSH_THEME_GIT_PROMPT_CLEAN=""

# Add local binaries to PATH (the Claude Code CLI lives in ~/.local/bin)
export PATH="$HOME/.local/bin:$PATH"

# History settings (history lives on the persistent /commandhistory volume,
# so it survives container rebuilds)
export HISTFILE="/commandhistory/.zsh_history"
export HISTSIZE=200000
export SAVEHIST=200000
setopt SHARE_HISTORY
setopt HIST_IGNORE_DUPS
setopt HIST_IGNORE_ALL_DUPS    # Remove older duplicate entries
setopt HIST_REDUCE_BLANKS      # Remove extra blanks from commands
setopt HIST_VERIFY             # Show command before executing from history

# Directory navigation
setopt AUTO_CD                 # cd by typing directory name
setopt AUTO_PUSHD              # Push directories onto stack
setopt PUSHD_IGNORE_DUPS       # Don't push duplicates
setopt PUSHD_SILENT            # Don't print stack after pushd/popd

# Completion
setopt COMPLETE_IN_WORD        # Complete from both ends of word
setopt ALWAYS_TO_END           # Move cursor to end after completion

# Fix a stale VS Code IPC socket: after the VS Code server restarts, shells in
# long-lived tmux sessions keep the old $VSCODE_IPC_HOOK_CLI, which breaks the
# `code` command. Run fix-code to point it at the newest socket.
fix-code() {
  local sock
  sock=$(ls -t /tmp/vscode-ipc-*.sock 2>/dev/null | head -1)
  if [[ -z "$sock" ]]; then
    echo "No VS Code IPC socket found in /tmp" >&2
    return 1
  fi
  export VSCODE_IPC_HOOK_CLI="$sock"
  echo "VSCODE_IPC_HOOK_CLI=$sock"
}

# Aliases
alias ll='ls -lah --color=auto'
alias la='ls -A --color=auto'
alias l='ls -CF --color=auto'
alias grep='grep --color=auto'
# Resume the most recent Claude Code session
alias cr='claude --resume'

# fzf configuration - use fd for faster file finding
export FZF_DEFAULT_COMMAND='fd --type f --hidden --follow --exclude .git'
export FZF_CTRL_T_COMMAND="$FZF_DEFAULT_COMMAND"
export FZF_ALT_C_COMMAND='fd --type d --hidden --follow --exclude .git'
# Gruvbox Dark Medium fzf colors
export FZF_DEFAULT_OPTS='--height 40% --layout=reverse --border --info=inline --color=bg+:#3c3836,bg:#282828,spinner:#fb4934,hl:#83a598,fg:#ebdbb2,header:#83a598,info:#fabd2f,pointer:#fb4934,marker:#fe8019,fg+:#ebdbb2,prompt:#b8bb26,hl+:#83a598,border:#504945'

# Use fd for ** completion (e.g., vim **)
_fzf_compgen_path() {
  fd --hidden --follow --exclude .git . "$1"
}
_fzf_compgen_dir() {
  fd --type d --hidden --follow --exclude .git . "$1"
}

# Source fzf shell integration (built-in since fzf 0.48+)
eval "$(fzf --zsh)"

# Personal customizations that should survive image rebuilds: this file lives
# on the persistent /commandhistory volume, not in the image.
[ -f /commandhistory/.zshrc.local ] && source /commandhistory/.zshrc.local
