#!/bin/bash
set -e

# =============================================================================
# Helper Functions
# =============================================================================

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

# Create a symlink, force-overwriting any existing file/symlink/directory
# Usage: create_symlink <source> <target>
create_symlink() {
  local source="$1"  # File in dotfiles repo (absolute path)
  local target="$2"  # Where symlink should be created

  # If already correctly symlinked, skip
  if [ -L "$target" ] && [ "$(readlink "$target")" = "$source" ]; then
    echo "  $target already symlinked"
    return 0
  fi

  # Create parent directory if needed
  mkdir -p "$(dirname "$target")"

  # If target is an existing directory (not a symlink), remove it first
  # ln -sf won't replace a directory, it creates symlink inside it
  if [ -d "$target" ] && [ ! -L "$target" ]; then
    echo "  Removing existing directory $target"
    rm -rf "$target"
  fi

  # Force create symlink (overwrites existing file/symlink)
  ln -sf "$source" "$target"
  echo "  Symlinked $target -> $source"
}

# Check if Node.js is installed and version is 22+
check_nodejs() {
  if command_exists node; then
    NODE_VERSION=$(node -v | cut -d 'v' -f 2 | cut -d '.' -f 1)
    if [ "$NODE_VERSION" -ge 22 ]; then
      echo "Node.js v$(node -v | cut -d 'v' -f 2) is already installed"
      return 0
    else
      echo "Node.js v$(node -v | cut -d 'v' -f 2) is installed but version 22+ is required"
      return 1
    fi
  else
    echo "Node.js is not installed"
    return 1
  fi
}

# =============================================================================
# Installation Functions
# =============================================================================

# Install Node.js if not already installed or version is less than 22
install_nodejs() {
  if ! check_nodejs; then
    echo "Installing Node.js 22+..."

    if [[ "$OSTYPE" == "darwin"* ]]; then
      # macOS - use Homebrew if available
      if command_exists brew; then
        brew install node@22
        # Add to PATH if needed
        if ! command_exists node || [ "$(node -v | cut -d 'v' -f 2 | cut -d '.' -f 1)" -lt 22 ]; then
          NODE_22_BIN="$(brew --prefix node@22)/bin"
          echo "export PATH=\"$NODE_22_BIN:\$PATH\"" >> ~/.zshrc
          export PATH="$NODE_22_BIN:$PATH"
        fi
      else
        echo "Homebrew not found. Please install Homebrew first or install Node.js manually."
      fi
    elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
      # Linux - use nvm for easier version management
      if ! command_exists nvm; then
        echo "Installing nvm..."
        curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.39.3/install.sh | bash

        # Load nvm
        export NVM_DIR="$HOME/.nvm"
        [ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"
      fi

      # Install and use Node.js 22
      nvm install 22
      nvm use 22
    else
      echo "Unsupported OS. Please install Node.js manually."
    fi
  fi
}

# Install Pi coding agent through the Datadog golden configuration
install_pi() {
  if command_exists pi; then
    echo "Pi coding agent is already installed"
    return 0
  fi

  if ! command_exists dogbrew; then
    echo "dogbrew is required to install the Pi golden configuration"
    return 1
  fi

  echo "Installing Pi coding agent..."
  dogbrew install pi-setup
  pi-setup

  if ! command_exists pi; then
    echo "Pi installation completed, but the pi command is not available"
    return 1
  fi

  echo "Pi coding agent installed successfully"
}


# Install uv (Python package manager)
install_uv_uvx() {
  if ! command_exists uv; then
    echo "Installing uv..."

    if [[ "$OSTYPE" == "darwin"* ]] || [[ "$OSTYPE" == "linux-gnu"* ]]; then
      curl -LsSf https://astral.sh/uv/install.sh | sh
    else
      echo "Unsupported OS. Please install uv manually."
    fi
  else
    echo "uv is already installed"
  fi
}

# Install direnv if not already installed
install_direnv() {
  if ! command_exists direnv; then
    echo "Installing direnv..."

    if [[ "$OSTYPE" == "darwin"* ]]; then
      # macOS - use Homebrew if available
      if command_exists brew; then
        brew install direnv
      else
        echo "Homebrew not found. Please install Homebrew first or install direnv manually."
      fi
    elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
      # Linux - try using apt or your preferred package manager
      if command_exists apt-get; then
        sudo apt-get update
        sudo apt-get install -y direnv
      elif command_exists yum; then
        sudo yum install -y direnv
      else
        # Fall back to direct download and installation
        echo "Installing direnv from GitHub releases..."
        DIRENV_VERSION=$(curl -s https://api.github.com/repos/direnv/direnv/releases/latest | grep 'tag_name' | cut -d\" -f4)
        DIRENV_ARCH=$(uname -m)
        DIRENV_OS=$(uname -s | tr '[:upper:]' '[:lower:]')
        curl -sfLo direnv "https://github.com/direnv/direnv/releases/download/${DIRENV_VERSION}/direnv.${DIRENV_OS}-${DIRENV_ARCH}"
        chmod +x direnv
        sudo mv direnv /usr/local/bin/
      fi
    else
      echo "Unsupported OS. Please install direnv manually from https://direnv.net/docs/installation.html"
    fi

    # Configure shell integration if not already configured (idempotent)
    if [[ -f "$HOME/.zshrc" ]]; then
      if ! grep -q "direnv hook" "$HOME/.zshrc"; then
        echo 'eval "$(direnv hook zsh)"' >> "$HOME/.zshrc"
        echo "Added direnv hook to .zshrc"
      fi
    fi
  else
    echo "direnv is already installed"
  fi
}

# Setup direnv whitelist for DataDog repos (auto-allows .envrc files)
setup_direnv_whitelist() {
  # Determine the DataDog source parent directory based on OS
  if [[ "$OSTYPE" == "darwin"* ]]; then
    DD_PARENT="$HOME/go/src/github.com/DataDog"
  else
    # Linux - check common paths
    if [ -d "$HOME/go/src/github.com/DataDog" ]; then
      DD_PARENT="$HOME/go/src/github.com/DataDog"
    else
      echo "DataDog source directory not found, skipping direnv whitelist..."
      return 0
    fi
  fi

  # Skip if directory doesn't exist
  if [ ! -d "$DD_PARENT" ]; then
    echo "DataDog directory $DD_PARENT not found, skipping direnv whitelist..."
    return 0
  fi

  echo "Setting up direnv whitelist for $DD_PARENT..."

  mkdir -p "$HOME/.config/direnv"

  # Generate direnv.toml with the correct path
  cat > "$HOME/.config/direnv/direnv.toml" << EOF
[whitelist]
prefix = [ "$DD_PARENT" ]
EOF

  echo "direnv whitelist configured (auto-allows all .envrc files under $DD_PARENT)"
}

# Setup Vim configuration
setup_vim() {
  echo "Setting up Vim configuration..."

  # Symlink vimrc
  create_symlink "$DOTFILES_DIR/vimrc" "$HOME/.vimrc"

  # Create vim undo directory
  mkdir -p "$HOME/.vim/undodir"
  echo "Created ~/.vim/undodir for persistent undo"

  # Install vim-plug if not already installed
  if [ ! -f "$HOME/.vim/autoload/plug.vim" ]; then
    echo "Installing vim-plug..."
    curl -fLo "$HOME/.vim/autoload/plug.vim" --create-dirs \
      https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
    echo "vim-plug installed"
  else
    echo "vim-plug is already installed"
  fi

  # Install vim plugins headlessly
  echo "Installing vim plugins (this may take a moment)..."
  vim +PlugInstall +qall 2>/dev/null
  echo "Vim plugins installed"
}

# Linux workspaces: load Oh My Zsh plugins from zshrc.plugins instead of the
# plugins=(...) line that the Oh My Zsh installer writes into ~/.zshrc.
setup_zsh_plugins_line() {
  if [[ "$OSTYPE" != "linux-gnu"* ]] || [ ! -f "$HOME/.zshrc" ]; then
    return 0
  fi

  local plugins_line='source "$HOME/dotfiles/zshrc.plugins"'
  if grep -Fqx "$plugins_line" "$HOME/.zshrc"; then
    echo "  zshrc.plugins already sourced in .zshrc"
  elif grep -q '^plugins=(.*)$' "$HOME/.zshrc"; then
    local tmp
    tmp=$(mktemp)
    awk -v line="$plugins_line" '!done && /^plugins=\(.*\)$/ { print line; done = 1; next } { print }' "$HOME/.zshrc" > "$tmp"
    cat "$tmp" > "$HOME/.zshrc"
    rm -f "$tmp"
    echo "  Replaced plugins=(...) in .zshrc with zshrc.plugins"
  else
    echo "  No one-line plugins=(...) in .zshrc; add this line before oh-my-zsh.sh: $plugins_line"
  fi
}

# Setup dd-source local configurations
setup_dd_source() {
  DD_SOURCE_DIR="$HOME/dd/dd-source"

  # Check if dd-source exists
  if [ ! -d "$DD_SOURCE_DIR" ]; then
    echo "dd-source directory not found at $DD_SOURCE_DIR, skipping..."
    return 0
  fi

  echo "Setting up dd-source local configurations..."

  # Create directories
  mkdir -p "$DD_SOURCE_DIR/.git/hooks"

  # Symlinked files (auto-sync with dotfiles repo)
  create_symlink "$DOTFILES_DIR/dd-source/.envrc" "$DD_SOURCE_DIR/.envrc"

  # Symlink pre-commit hook
  if [ -d "$DD_SOURCE_DIR/.git" ] && [ -f "$DOTFILES_DIR/dd-source/.git-hooks/pre-commit" ]; then
    create_symlink "$DOTFILES_DIR/dd-source/.git-hooks/pre-commit" "$DD_SOURCE_DIR/.git/hooks/pre-commit"
    chmod +x "$DD_SOURCE_DIR/.git/hooks/pre-commit"
  fi

  # direnv allow (idempotent)
  if command_exists direnv; then
    (cd "$DD_SOURCE_DIR" && direnv allow)
  fi

  # dd-source-only Git settings. git/dd-source.gitconfig adds narrow fetch
  # rules; remove the default fetch-everything rule, which an include cannot do.
  if [ -d "$DD_SOURCE_DIR/.git" ]; then
    git -C "$DD_SOURCE_DIR" config --local --unset-all remote.origin.fetch '^\+refs/heads/\*:refs/remotes/origin/\*$' || true
    add_git_include "$DOTFILES_DIR/git/dd-source.gitconfig" -C "$DD_SOURCE_DIR" config --local
  fi

  echo "dd-source local configurations installed"
}

# Install VSCode extensions (only installs if not already installed)
install_vscode_extensions() {
  local CODE_CMD="cursor"

  if ! command_exists "$CODE_CMD"; then
    echo "$CODE_CMD CLI not found, skipping extension installation..."
    return 0
  fi

  echo "Installing VSCode extensions..."

  # Get list of installed extensions
  local INSTALLED_EXTENSIONS
  INSTALLED_EXTENSIONS=$($CODE_CMD --list-extensions 2>/dev/null || echo "")

  local EXTENSIONS=(
    "charliermarsh.ruff"
    "redhat.vscode-yaml"
    "xaver.clang-format"
    "esbenp.prettier-vscode"
    "ms-python.python"
    "ms-python.vscode-pylance"
    "BazelBuild.vscode-bazel"
    "golang.go"
  )

  for ext in "${EXTENSIONS[@]}"; do
    if echo "$INSTALLED_EXTENSIONS" | grep -qi "^${ext}$"; then
      echo "  $ext already installed"
    else
      echo "  Installing $ext..."
      $CODE_CMD --install-extension "$ext" 2>/dev/null || true
    fi
  done

  echo "VSCode extensions done"
}

# add_git_include FILE GIT_ARGS...: add `include.path FILE` once to the config
# that GIT_ARGS selects (for example `config --global`).
add_git_include() {
  local file="$1"; shift
  if git "$@" --get-all include.path 2>/dev/null | grep -Fqx "$file"; then
    echo "  $file already included"
  else
    git "$@" --add include.path "$file"
    echo "  Included $file"
  fi
}

# Linux workspaces: push this personal repo with the pingxia23 account.
# The ddoghq login (an Enterprise Managed User) cannot push to personal repos.
setup_dotfiles_push() {
  if [[ "$OSTYPE" != "linux-gnu"* ]]; then
    return 0
  fi

  local origin
  origin=$(git -C "$DOTFILES_DIR" remote get-url origin 2>/dev/null || true)
  case "$origin" in
    *pingxia23/dotfiles*) ;;
    *)
      echo "  ~/dotfiles is not a pingxia23/dotfiles clone, skipping push setup..."
      return 0
      ;;
  esac

  # Keep "pingxia23@" in the URL so Git asks the helper for that account.
  git -C "$DOTFILES_DIR" remote set-url origin "https://pingxia23@github.com/pingxia23/dotfiles.git"
  git -C "$DOTFILES_DIR" config --local --unset-all credential.helper || true
  git -C "$DOTFILES_DIR" config --local --add credential.helper ""
  git -C "$DOTFILES_DIR" config --local --add credential.helper "!$DOTFILES_DIR/bin/gh-personal auth git-credential"
  echo "  Configured ~/dotfiles to push as pingxia23"
}

# Install GitHub CLI if not already installed
install_gh() {
  if ! command_exists gh; then
    echo "Installing GitHub CLI (gh)..."

    if [[ "$OSTYPE" == "darwin"* ]]; then
      # macOS - use Homebrew if available
      if command_exists brew; then
        brew install gh
      else
        echo "Homebrew not found. Please install Homebrew first or install gh manually."
      fi
    elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
      # Linux - try using apt or your preferred package manager
      if command_exists apt-get; then
        sudo apt-get update
        sudo apt-get install -y gh
      elif command_exists yum; then
        sudo yum install -y gh
      elif command_exists snap; then
        sudo snap install gh
      else
        # Fall back to direct download and installation
        echo "Installing gh from GitHub releases..."
        GH_VERSION=$(curl -s https://api.github.com/repos/cli/cli/releases/latest | grep 'tag_name' | cut -d\" -f4)
        GH_ARCH=$(uname -m)
        if [[ "$GH_ARCH" == "x86_64" ]]; then
          GH_ARCH="amd64"
        fi
        GH_OS=$(uname -s | tr '[:upper:]' '[:lower:]')
        curl -sfLo gh.tar.gz "https://github.com/cli/cli/releases/download/${GH_VERSION}/gh_${GH_VERSION#v}_${GH_OS}_${GH_ARCH}.tar.gz"
        tar -xzf gh.tar.gz
        sudo mv gh_*/bin/gh /usr/local/bin/
        rm -rf gh.tar.gz gh_*
      fi
    else
      echo "Unsupported OS. Please install gh manually."
    fi
  else
    echo "GitHub CLI (gh) is already installed"
  fi
}

# =============================================================================
# Main Installation
# =============================================================================

# Get absolute path to dotfiles directory
DOTFILES_DIR="$(cd "$(dirname "$0")" && pwd)"

# Add dotfiles commands to non-interactive zsh's PATH.
ZSHENV_PATH_LINE='export PATH="$HOME/dotfiles/bin:$PATH"'
if ! grep -Fqx "$ZSHENV_PATH_LINE" "$HOME/.zshenv" 2>/dev/null; then
  printf '\n%s\n' "$ZSHENV_PATH_LINE" >> "$HOME/.zshenv"
  echo "  Added ~/dotfiles/bin to .zshenv"
fi

# Install oh-my-zsh if not already installed
if [ ! -d "$HOME/.oh-my-zsh" ]; then
  echo "Installing oh-my-zsh..."
  sh -c "$(curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
else
  echo "oh-my-zsh is already installed"
fi

# Install zsh plugins
ZSH_CUSTOM="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
if [ ! -d "$ZSH_CUSTOM/plugins/zsh-autosuggestions" ]; then
  echo "Installing zsh-autosuggestions..."
  git clone https://github.com/zsh-users/zsh-autosuggestions "$ZSH_CUSTOM/plugins/zsh-autosuggestions"
else
  echo "zsh-autosuggestions is already installed"
fi

if [ ! -d "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting" ]; then
  echo "Installing zsh-syntax-highlighting..."
  git clone https://github.com/zsh-users/zsh-syntax-highlighting "$ZSH_CUSTOM/plugins/zsh-syntax-highlighting"
else
  echo "zsh-syntax-highlighting is already installed"
fi

setup_zsh_plugins_line

# Install Node.js 22+ if needed
install_nodejs

# Install Pi coding agent
install_pi

# Install uv
install_uv_uvx

# Install direnv
install_direnv

# Setup direnv whitelist for DataDog repos
setup_direnv_whitelist

# Install GitHub CLI
install_gh

# Setup Vim configuration
setup_vim

# Setup tmux configuration (symlinked)
create_symlink "$DOTFILES_DIR/tmux.conf" "$HOME/.tmux.conf"

# Setup Git configuration
add_git_include "$DOTFILES_DIR/git/global.gitconfig" config --global
setup_dotfiles_push

# Setup dd-source local configurations
setup_dd_source

# Install VSCode extensions
install_vscode_extensions

# Add source line to .zshrc if it doesn't already exist (idempotent)
DOTFILES_SOURCE_LINE="source \$HOME/dotfiles/zshrc"
if ! grep -q "$DOTFILES_SOURCE_LINE" "$HOME/.zshrc" 2>/dev/null; then
  echo "Adding dotfiles/zshrc to .zshrc"
  echo "" >> "$HOME/.zshrc"
  echo "# Source custom dotfiles" >> "$HOME/.zshrc"
  echo "$DOTFILES_SOURCE_LINE" >> "$HOME/.zshrc"
  echo "Added dotfiles source line to .zshrc"
else
  echo "Dotfiles source line already exists in .zshrc"
fi

# Setup Codex configuration (symlinked)
echo "Setting up Codex configuration..."
if [ -f "$DOTFILES_DIR/claude-global.md" ]; then
  create_symlink "$DOTFILES_DIR/claude-global.md" "$HOME/.codex/AGENTS.md"
else
  echo "  claude-global.md not found in dotfiles directory"
fi

if [ -d "$DOTFILES_DIR/claude-skills" ]; then
  create_symlink "$DOTFILES_DIR/claude-skills" "$HOME/.codex/skills/custom"
else
  echo "  claude-skills directory not found in dotfiles directory"
fi

# Linux workspaces configure Codex for the AI gateway, and this config.toml
# would replace that setup. Link Codex config and hooks on macOS only.
if [[ "$OSTYPE" == "darwin"* ]]; then
  if [ -f "$DOTFILES_DIR/codex-config.toml" ]; then
    create_symlink "$DOTFILES_DIR/codex-config.toml" "$HOME/.codex/config.toml"
  else
    echo "  codex-config.toml not found in dotfiles directory"
  fi

  if [ -d "$DOTFILES_DIR/codex-hooks" ]; then
    create_symlink "$DOTFILES_DIR/codex-hooks" "$HOME/.codex/hooks"
  else
    echo "  codex-hooks directory not found in dotfiles directory"
  fi

  if [ -f "$DOTFILES_DIR/codex-hooks/hooks.json" ]; then
    create_symlink "$DOTFILES_DIR/codex-hooks/hooks.json" "$HOME/.codex/hooks.json"
  else
    echo "  codex-hooks/hooks.json not found in dotfiles directory"
  fi
fi

# Setup Claude Code configuration (symlinked)
echo "Setting up Claude Code configuration..."
if [ -f "$DOTFILES_DIR/claude-global.md" ]; then
  create_symlink "$DOTFILES_DIR/claude-global.md" "$HOME/.claude/CLAUDE.md"
else
  echo "  claude-global.md not found in dotfiles directory"
fi

if [ -d "$DOTFILES_DIR/claude-skills" ]; then
  create_symlink "$DOTFILES_DIR/claude-skills" "$HOME/.claude/skills"
else
  echo "  claude-skills directory not found in dotfiles directory"
fi

if [ -f "$DOTFILES_DIR/claude-settings.json" ]; then
  create_symlink "$DOTFILES_DIR/claude-settings.json" "$HOME/.claude/settings.json"
else
  echo "  claude-settings.json not found in dotfiles directory"
fi

# Setup Pi configuration (symlinked)
echo "Setting up Pi configuration..."
if [ -d "$DOTFILES_DIR/claude-skills" ]; then
  create_symlink "$DOTFILES_DIR/claude-skills" "$HOME/.pi/agent/skills"
else
  echo "  claude-skills directory not found in dotfiles directory"
fi

if [ -f "$DOTFILES_DIR/claude-global.md" ]; then
  create_symlink "$DOTFILES_DIR/claude-global.md" "$HOME/.pi/agent/AGENTS.md"
else
  echo "  claude-global.md not found in dotfiles directory"
fi

if [ -f "$DOTFILES_DIR/pi-agent/settings.json" ]; then
  create_symlink "$DOTFILES_DIR/pi-agent/settings.json" "$HOME/.pi/agent/settings.json"
else
  echo "  pi-agent/settings.json not found in dotfiles directory"
fi

if [ -f "$DOTFILES_DIR/pi-agent/models.json" ]; then
  create_symlink "$DOTFILES_DIR/pi-agent/models.json" "$HOME/.pi/agent/models.json"
else
  echo "  pi-agent/models.json not found in dotfiles directory"
fi

if [ -f "$DOTFILES_DIR/pi-agent/mcp.json" ]; then
  # Remove the old adapter-config link; this file uses Pi's native format.
  if [ -L "$HOME/.pi/agent/mcp-adapter.json" ] && [ "$(readlink "$HOME/.pi/agent/mcp-adapter.json")" = "$DOTFILES_DIR/pi-agent/mcp.json" ]; then
    rm "$HOME/.pi/agent/mcp-adapter.json"
  fi
  create_symlink "$DOTFILES_DIR/pi-agent/mcp.json" "$HOME/.pi/agent/mcp.json"
else
  echo "  pi-agent/mcp.json not found in dotfiles directory"
fi

echo ""
echo "============================================="
echo "Installation complete!"
echo "============================================="
echo "Please restart your shell or run: source ~/.zshrc"
