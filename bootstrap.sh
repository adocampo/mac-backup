#!/bin/bash
# bootstrap.sh — Restore dotfiles and configs on a fresh Mac
# Usage: git clone <repo> ~/dotfiles && cd ~/dotfiles && ./bootstrap.sh
set -euo pipefail

DOTFILES_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKUP_DIR="$HOME/.dotfiles-backup-$(date +%Y%m%d%H%M%S)"

# ── Prerequisites ───────────────────────────────────────────────
echo "=== Checking prerequisites ==="

# Xcode CLI tools (provides git)
if ! xcode-select -p &>/dev/null; then
    echo "  Installing Xcode Command Line Tools..."
    xcode-select --install
    echo "  ⚠ Waiting for Xcode CLT install to finish. Re-run bootstrap.sh after."
    exit 1
fi
echo "  ✓ Xcode CLI tools"

# Homebrew
if ! command -v brew &>/dev/null; then
    echo "  Installing Homebrew..."
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    # Add brew to PATH for Apple Silicon
    if [[ -f /opt/homebrew/bin/brew ]]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    fi
fi
echo "  ✓ Homebrew"

# gh (GitHub CLI) — needed for repo visibility check in mac-backup
if ! command -v gh &>/dev/null; then
    brew install gh
fi
echo "  ✓ GitHub CLI (gh)"

# Authenticate gh if needed
if ! gh auth status &>/dev/null; then
    echo ""
    echo "  GitHub CLI needs authentication for the repo visibility safety check."
    echo "  Running: gh auth login"
    gh auth login
fi

link_file() {
    local src="$1" dst="$2"
    if [ -e "$dst" ] && [ ! -L "$dst" ]; then
        mkdir -p "$BACKUP_DIR"
        mv "$dst" "$BACKUP_DIR/$(basename "$dst")"
        echo "  ⚠ Backed up existing $dst → $BACKUP_DIR/"
    fi
    mkdir -p "$(dirname "$dst")"
    ln -sf "$src" "$dst"
    echo "  ✓ $dst → $src"
}

echo "=== Installing Homebrew packages ==="
if command -v brew &>/dev/null; then
    brew bundle --file="$DOTFILES_DIR/Brewfile" --no-lock
else
    echo "  ⚠ Homebrew not installed. Install from https://brew.sh first."
fi

echo -e "\n=== Linking dotfiles ==="
link_file "$DOTFILES_DIR/zsh/zshrc"         "$HOME/.zshrc"
link_file "$DOTFILES_DIR/zsh/zprofile"      "$HOME/.zprofile"
link_file "$DOTFILES_DIR/zsh/p10k.zsh"      "$HOME/.p10k.zsh"
link_file "$DOTFILES_DIR/karabiner"         "$HOME/.config/karabiner"
link_file "$DOTFILES_DIR/vscode/settings.json" \
    "$HOME/Library/Application Support/Code/User/settings.json"
link_file "$DOTFILES_DIR/vscode/keybindings.json" \
    "$HOME/Library/Application Support/Code/User/keybindings.json"
link_file "$DOTFILES_DIR/ssh/config"        "$HOME/.ssh/config"
link_file "$DOTFILES_DIR/copilot"           "$HOME/.copilot"

# Link all scripts in local/bin (mac-backup, nas-mount, etc.)
mkdir -p "$HOME/.local/bin"
for script in "$DOTFILES_DIR"/local/bin/*; do
    [ -f "$script" ] || continue
    link_file "$script" "$HOME/.local/bin/$(basename "$script")"
done

echo -e "\n=== Installing VS Code extensions ==="
if command -v code &>/dev/null && [ -f "$DOTFILES_DIR/vscode/extensions.txt" ]; then
    while read -r ext; do
        code --install-extension "$ext" --force 2>/dev/null
    done < "$DOTFILES_DIR/vscode/extensions.txt"
else
    echo "  ⚠ VS Code CLI not found or no extensions list"
fi

echo -e "\n✅ Bootstrap complete!"
echo ""
echo "Next steps:"
echo "  1. Restart your terminal (for zsh/p10k changes)"
echo "  2. Run 'mac-backup --restore' for full config restore"
echo "  3. Or 'mac-backup --restore --sync' to also restore from NAS"
