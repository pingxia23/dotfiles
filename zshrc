# Workspace indicator
if [ -n "$WORKSPACE_NAME" ]; then
  export PS1="[ws:${WORKSPACE_NAME}] $PS1"
fi

# Editor
if [[ "$(uname -s)" == "Darwin" ]] && command -v code >/dev/null 2>&1; then
  export VISUAL="code --wait"
  export EDITOR="$VISUAL"
else
  export EDITOR="${EDITOR:-vim}"
  export VISUAL="${VISUAL:-$EDITOR}"
fi

# Aliases
alias ls='ls --color=auto'
alias k="kubectl"

# Go setup
export GOPATH="$HOME/go"
export PATH="$GOPATH/bin:$PATH"
export DATADOG_ROOT="$HOME/dd"
export DD_SOURCE_ROOT="$HOME/dd/dd-source"
export GO111MODULE=auto
export GOPRIVATE=github.com/DataDog
export GOPROXY=binaries.ddbuild.io,https://proxy.golang.org,direct
export GONOSUMDB=github.com/DataDog,go.ddbuild.io

# Devtools
export PATH="$HOME/dd/devtools/bin:$PATH"

# AWS session config
export AWS_SESSION_TTL=24h
export AWS_ASSUME_ROLE_TTL=1h
export HELM_DRIVER=configmap

# direnv (if available and not already initialized)
if (( ! $+functions[_direnv_hook] )) && command -v direnv >/dev/null 2>&1; then
  eval "$(direnv hook zsh)"
fi

# pyenv (if available and not already initialized)
if (( ! $+functions[pyenv] )) && command -v pyenv >/dev/null 2>&1; then
  eval "$(pyenv init - --no-rehash)"
fi

# nvm (lazy-loaded on first use to avoid ~1s shell startup overhead)
export NVM_DIR="$HOME/.nvm"
if [ -s "$NVM_DIR/nvm.sh" ]; then
  function _load_nvm {
    unfunction _load_nvm nvm node npx 2>/dev/null
    \. "$NVM_DIR/nvm.sh"
  }
  function nvm { _load_nvm; nvm "$@"; }
  if ! command -v node >/dev/null 2>&1; then
    function node { _load_nvm; node "$@"; }
    function npx { _load_nvm; npx "$@"; }
  fi
fi

# Cargo/Rust (if available)
[ -f "$HOME/.cargo/env" ] && source "$HOME/.cargo/env"

# uv (Python package manager) - adds ~/.local/bin to PATH
export PATH="$HOME/.local/bin:$PATH"

# Cross-shell commands maintained in this repository
export PATH="$HOME/dotfiles/bin:$PATH"


alias pi_gpt_medium='workspace_agent_auth && pi --provider ai-gw-openai --model openai/gpt-6-astra --thinking medium'

alias pi_gpt_high='workspace_agent_auth && pi --provider ai-gw-openai --model openai/gpt-6-astra --thinking high'

alias pi_claude_high='workspace_agent_auth && pi --provider ai-gw-anthropic-1m --model anthropic/claude-opus-5-5 --thinking high'

export MCP_OAUTH_CALLBACK_PORT=41111

if command -v codex >/dev/null 2>&1; then
  _codex_bin="${commands[codex]:A}"
  _codex_comp_cache="${XDG_CACHE_HOME:-$HOME/.cache}/codex_completion.zsh"
  if [[ ! -s "$_codex_comp_cache" || "$_codex_bin" -nt "$_codex_comp_cache" ]]; then
    mkdir -p "${_codex_comp_cache:h}"
    codex completion zsh >| "$_codex_comp_cache"
  fi
  source "$_codex_comp_cache"
  unset _codex_bin _codex_comp_cache
fi


######################## functions ###################

create-worktree() {
  local feature="$1"

  if [[ -z "$feature" ]]; then
    echo "Usage: create-worktree <feature-name>"
    return 1
  fi

  local branch="ping.xia/$feature"
  local target="$HOME/dd/$feature"
  local upstream_ref=""

  if [[ -d "$target" ]]; then
    echo "Directory already exists: $target"
    return 1
  fi

  if git -C "$DD_SOURCE_ROOT" ls-remote --exit-code --heads origin "$branch" >/dev/null 2>&1; then
    upstream_ref="origin/$branch"
    if ! git -C "$DD_SOURCE_ROOT" fetch origin "$branch"; then
      echo "Failed to fetch $upstream_ref for $DD_SOURCE_ROOT"
      return 1
    fi
  else
    upstream_ref="origin/main"
    if ! git -C "$DD_SOURCE_ROOT" fetch origin main; then
      echo "Failed to fetch $upstream_ref for $DD_SOURCE_ROOT"
      return 1
    fi
  fi

  git -C "$DD_SOURCE_ROOT" worktree add --track -b "$branch" "$target" "$upstream_ref" && cd "$target"

  # Set up Python virtual environment for assistant domain
  # if ! make -C "$target/domains/assistant" setup; then
  #   echo "Warning: .venv setup failed. Run 'make setup' in domains/assistant manually."
  # fi

  # Create detached tmux session if tmux is available
  if command -v tmux >/dev/null 2>&1; then
    tmux new-session -d -s "$feature" -c "$target"
    echo "Created tmux session: $feature"
  fi
}

delete-worktree() {
  local feature="$1"

  if [[ -z "$feature" ]]; then
    echo "Usage: delete-worktree <feature-name>"
    return 1
  fi

  local branch="ping.xia/$feature"
  local target="$HOME/dd/$feature"
  local resolved_datadog_root=""
  local resolved_target=""
  local -a workspace_targets
  workspace_targets=("$target")

  if [[ -d "$HOME/dd" ]]; then
    resolved_datadog_root="$(cd "$HOME/dd" && pwd -P)"
    resolved_target="$resolved_datadog_root/$feature"
    if [[ "$resolved_target" != "$target" ]]; then
      workspace_targets+=("$resolved_target")
    fi
  fi

  if [[ ! -d "$target" ]]; then
    echo "Worktree directory does not exist: $target"
  else
    # Kill tmux session if it exists
    if command -v tmux >/dev/null 2>&1; then
      tmux kill-session -t "$feature" 2>/dev/null
    fi

    # Force remove the git worktree
    if ! git -C "$DD_SOURCE_ROOT" worktree remove --force "$target"; then
      return 1
    fi
    if git -C "$DD_SOURCE_ROOT" show-ref --verify --quiet "refs/heads/$branch"; then
      if ! git -C "$DD_SOURCE_ROOT" branch -D "$branch"; then
        echo "Local branch '$branch' was not deleted"
      fi
    fi
    if ! node "$HOME/dotfiles/claude-skills/code-implement-loop/scripts/implementation_plan_history.mjs" delete \
      --worktree-root "$DD_SOURCE_ROOT" \
      --branch "$branch" >/dev/null; then
      echo "Implementation plan metadata for '$branch' was not deleted"
    fi
  fi

  # Delete Bazel output bases that belong to this worktree.
  local deleted=0
  local search_root=""
  local marker=""
  local output_base=""
  local workspace_path=""
  local expected_workspace_path=""
  local matches_target=0
  for search_root in "$HOME/.cache/bazel" "$HOME/Library/Caches/bazel"; do
    [[ -d "$search_root" ]] || continue
    while IFS= read -r -d '' marker; do
      workspace_path="$(cat "$marker" 2>/dev/null || true)"
      matches_target=0
      for expected_workspace_path in "${workspace_targets[@]}"; do
        if [[ "$workspace_path" == "$expected_workspace_path" ]]; then
          matches_target=1
          break
        fi
      done
      [[ "$matches_target" == "1" ]] || continue
      output_base="$(dirname "$marker")"
      chmod -R u+w "$output_base" 2>/dev/null || true
      rm -rf -- "$output_base"
      echo "Deleted Bazel output base: $output_base"
      deleted=$((deleted + 1))
    done < <(find "$search_root" -mindepth 2 -maxdepth 3 -type f -name DO_NOT_BUILD_HERE -print0 2>/dev/null)
  done
  ((deleted > 0)) || echo "No Bazel output base found for: $target"

  echo "Worktree '$feature' removed"
}
