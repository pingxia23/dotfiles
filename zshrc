# Workspace indicator
if [ -n "$WORKSPACE_NAME" ]; then
  export PS1="[ws:${WORKSPACE_NAME}] $PS1"
fi

# Start the local HTML/Markdown viewer registered via `wmux apps` on workspaces.
if [[ "${IN_WORKSPACE:-}" == "1" || -n "${WORKSPACE_NAME:-}" ]] && [[ -x "$HOME/dotfiles/bin/wmux-files" ]]; then
  _wmux_files_state="${XDG_STATE_HOME:-$HOME/.local/state}/wmux-files"
  _wmux_files_pid=""
  [[ -f "$_wmux_files_state/server.pid" ]] && read -r _wmux_files_pid <"$_wmux_files_state/server.pid" 2>/dev/null || true
  if [[ -z "$_wmux_files_pid" ]] || ! kill -0 "$_wmux_files_pid" 2>/dev/null || [[ ! -f "$_wmux_files_state/registered" ]]; then
    ("$HOME/dotfiles/bin/wmux-files" ensure >/dev/null 2>&1 &!)
  fi
  unset _wmux_files_state _wmux_files_pid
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
# Force full TLS handshake in ddtool's AppGate probe so hotspot/carrier TCP proxies on 10.x.x.x don't falsely match Gov
export DDTOOL_TLS_PROBE_SLOW=true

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


# Reuse cached dd-auth PATs up to 23h (matching Codex/wmux) instead of the 8h default
export DD_AUTH_PAT_CACHE_DURATION=23h

alias pi_gpt='pi --provider openai --model gpt-6.3-astra --thinking high'

alias pi_claude='pi --provider ai-gw-anthropic-1m --model claude-opus-5-5 --thinking high'

alias pi_google='pi --provider ai-gw-google --model gemini-4-neon --thinking high'

export MCP_OAUTH_CALLBACK_PORT=41111

if (( $+functions[compdef] )) && command -v codex >/dev/null 2>&1; then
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

_delete-branch-artifacts() {
  local branch="$1"

  if [[ -d "$DD_SOURCE_ROOT" ]] && git -C "$DD_SOURCE_ROOT" show-ref --verify --quiet "refs/heads/$branch"; then
    if ! git -C "$DD_SOURCE_ROOT" branch -D "$branch"; then
      echo "Local branch '$branch' was not deleted"
    fi
  fi

  local plan_script="$HOME/dotfiles/claude-skills/code-implement-loop/scripts/implementation_plan_history.mjs"
  if [[ -f "$plan_script" && -d "$DD_SOURCE_ROOT" ]] && command -v node >/dev/null 2>&1; then
    if ! node "$plan_script" delete \
      --worktree-root "$DD_SOURCE_ROOT" \
      --branch "$branch" >/dev/null; then
      echo "Implementation plan metadata for '$branch' was not deleted"
    fi
  fi
}

# Delete Bazel output bases for the given worktree paths, or any orphaned
# output base whose worktree directory no longer exists when called with no args.
prune-bazel-worktrees() {
  local -a expected_paths=("$@")
  local deleted=0
  local search_root=""
  local marker=""
  local output_base=""
  local workspace_path=""
  local expected_path=""
  local should_delete=0

  for search_root in "$HOME/.cache/bazel" "$HOME/Library/Caches/bazel"; do
    [[ -d "$search_root" ]] || continue
    while IFS= read -r -d '' marker; do
      workspace_path="$(cat "$marker" 2>/dev/null || true)"
      [[ -n "$workspace_path" ]] || continue
      should_delete=0
      if (( ${#expected_paths[@]} == 0 )); then
        [[ ! -e "$workspace_path" ]] && should_delete=1
      else
        for expected_path in "${expected_paths[@]}"; do
          if [[ "$workspace_path" == "$expected_path" ]]; then
            should_delete=1
            break
          fi
        done
      fi
      (( should_delete )) || continue
      output_base="$(dirname "$marker")"
      chmod -R u+w "$output_base" 2>/dev/null || true
      rm -rf -- "$output_base"
      echo "Deleted Bazel output base: $output_base"
      deleted=$((deleted + 1))
    done < <(find "$search_root" -mindepth 2 -maxdepth 3 -type f -name DO_NOT_BUILD_HERE -print0 2>/dev/null)
  done

  if (( deleted == 0 )); then
    if (( ${#expected_paths[@]} > 0 )); then
      echo "No Bazel output base found for: ${expected_paths[1]}"
    else
      echo "No orphaned Bazel output bases found"
    fi
  fi
}

# In every workspace from `workspaces list`, force ~/dotfiles back to its HEAD
# (discarding local edits to tracked files, never restoring them), fast-forward
# pull, and re-run install.sh. Untracked files stay; workspaces that aren't
# running are skipped.
# Usage: wsync-dotfiles
wsync-dotfiles() {
  local workspaces_json line
  local -a workspaces_to_sync
  workspaces_json="$(workspaces list --json)" || { echo "workspaces list failed"; return 1; }
  for line in ${(f)"$(jq -r '.data.workspaces[] | "\(.name) \(.state)"' <<<"$workspaces_json")"}; do
    if [[ "${line##* }" == "provisioned" ]]; then
      workspaces_to_sync+=("${line% *}")
    else
      echo "skipped ${line% *} (${line##* })"
    fi
  done
  (( ${#workspaces_to_sync} > 0 )) || { echo "No running workspaces found"; return 1; }

  if [[ -n "$(git -C "$HOME/dotfiles" status --porcelain)" ]] ||
    [[ -n "$(git -C "$HOME/dotfiles" log --oneline origin/master..HEAD 2>/dev/null)" ]]; then
    echo "Warning: local ~/dotfiles has uncommitted or unpushed changes; workspaces get origin/master only."
  fi

  local log_dir ws pid
  local -A pids
  log_dir="$(mktemp -d)"
  for ws in "${workspaces_to_sync[@]}"; do
    ssh -o ForwardAgent=no -o ConnectTimeout=15 "workspace-${ws}" \
      'cd "$HOME/dotfiles" && git reset --quiet --hard HEAD && git pull --quiet --ff-only && ./install.sh && git log -1 --format="synced-commit: %h %s"' \
      >"$log_dir/$ws.log" 2>&1 &
    pid=$!
    pids[$ws]=$pid
  done

  local failed=0 synced
  local -aU synced_shas
  for ws in "${workspaces_to_sync[@]}"; do
    if wait "${pids[$ws]}"; then
      synced="$(grep -a '^synced-commit: ' "$log_dir/$ws.log" | tail -1)"
      synced="${synced#synced-commit: }"
      synced_shas+=("${synced%% *}")
      echo "ok      $ws: synced $synced"
    else
      echo "FAILED  $ws (log: $log_dir/$ws.log):"
      tail -5 "$log_dir/$ws.log" | sed 's/^/    /'
      failed=1
    fi
  done
  (( failed )) || echo "Synced commit: ${synced_shas[*]}"
  return $failed
}

wcreate() {
  local feature="${1#ping.xia/}"
  local ws="${2:-${WORKSPACE_NAME:-ping-xia}}"
  [[ -n "$feature" ]] || { echo "Usage: wcreate <feature-name> [workspace]"; return 1; }
  wmux create "ping.xia/$feature" --repo dd-source --workspace "$ws"
}

wdelete() {
  local feature="${1#ping.xia/}"
  local ws="$2"
  [[ -n "$feature" ]] || { wmux delete; return $?; }

  local branch="ping.xia/$feature"

  if [[ -z "$ws" ]]; then
    local -aU matches
    local line
    for line in ${(f)"$(wmux list 2>/dev/null)"}; do
      [[ "${line#*:}" == "dd-source:${branch}" ]] && matches+=("${line%%:*}")
    done
    if (( ${#matches} == 0 )); then
      for line in ${(f)"$(wmux list --refresh 2>/dev/null)"}; do
        [[ "${line#*:}" == "dd-source:${branch}" ]] && matches+=("${line%%:*}")
      done
    fi
    if (( ${#matches} == 1 )); then
      ws="${matches[1]}"
    elif (( ${#matches} > 1 )); then
      echo "wdelete: '${branch}' exists on multiple workspaces: ${matches[*]}"
      echo "Usage: wdelete $feature <workspace>"
      return 1
    else
      echo "wdelete: dd-source:${branch} not found in wmux list"
      return 1
    fi
  fi

  local target="${ws}:dd-source:${branch}"

  read -q "REPLY?Delete $target (worktree, branch, plan metadata, Bazel cache)? [y/N] " || { echo; return 0; }
  echo

  wmux delete "$target" --yes || return $?
  for _ in {1..30}; do
    wmux list --workspace "$ws" 2>/dev/null | grep -Fxq "$target" || break
    sleep 1
  done

  ssh -o ForwardAgent=no "workspace-${ws}" "zsh -s -- ${(q)branch}" <<'EOF'
source "$HOME/dotfiles/zshrc" && _delete-branch-artifacts "$1" && prune-bazel-worktrees
EOF
}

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
    _delete-branch-artifacts "$branch"
  fi

  prune-bazel-worktrees "${workspace_targets[@]}"

  echo "Worktree '$feature' removed"
}
