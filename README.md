# mac-backup

macOS dotfiles backup toolkit with git versioning and NAS sync.

Source: [github.com/adocampo/mac-backup](https://github.com/adocampo/mac-backup)

## Overview

Two scripts manage everything:

- **`mac-backup`** — Collects config files, commits to git, and optionally syncs to a NAS via rsync.
- **`nas-mount`** — Mounts/unmounts SMB shares from local NAS devices.

> **Your dotfiles repo must be private.** It will contain credentials, SSH configs, API tokens, and personal data. The script checks repo visibility before every push and will warn you if the repo is public.

## Requirements

- macOS (uses `defaults`, `mount_smbfs`, BSD `stat`)
- [Homebrew](https://brew.sh)
- `rsync` (bundled with macOS)
- `git`
- `gh` (GitHub CLI — for repo visibility check)
- A **private** git remote for your dotfiles
- For NAS sync: an SMB-capable NAS on the local network

## Installation

This repo (`mac-backup`) is the **source** of the scripts. Your actual dotfiles live in a separate private repo. To set up:

### 1. Create your private dotfiles repo

Create a **private** repo on GitHub/GitLab (e.g. `gitlab.com/youruser/dotfiles`) and clone it:

```bash
git clone git@gitlab.com:youruser/dotfiles.git ~/dotfiles
cd ~/dotfiles
```

### 2. Copy the scripts from mac-backup

```bash
git clone https://github.com/adocampo/mac-backup.git /tmp/mac-backup
cp /tmp/mac-backup/bootstrap.sh ~/dotfiles/
cp /tmp/mac-backup/mac-backup.sh ~/dotfiles/
cp /tmp/mac-backup/nas-mount ~/dotfiles/
mkdir -p ~/dotfiles/local/bin
cp ~/dotfiles/mac-backup.sh ~/dotfiles/local/bin/mac-backup
cp ~/dotfiles/nas-mount ~/dotfiles/local/bin/nas-mount
chmod +x ~/dotfiles/local/bin/*
rm -rf /tmp/mac-backup
```

### 3. Configure

Edit the NAS settings at the top of `mac-backup.sh` and `nas-mount` to match your environment:

```bash
# mac-backup.sh
DOTFILES_DIR="$HOME/dotfiles"
NAS_BACKUP="$HOME/NAS01/Backup/mac"

# nas-mount — edit server IPs, share names, and credentials per share
mount_nas "192.168.1.100" "NAS"   "$HOME/NAS01" "nas_main"
mount_nas "192.168.1.101" "NAS02" "$HOME/NAS02" "nas_backup"
```

Create one credentials file per NAS share in `~/.config/samba/`:

```bash
mkdir -p ~/.config/samba

# Credentials for NAS01
cat > ~/.config/samba/nas_main.conf << 'EOF'
username=your_user
password=your_password
EOF

# Credentials for NAS02 (can be different user/password)
cat > ~/.config/samba/nas_backup.conf << 'EOF'
username=backup_user
password=backup_password
EOF

chmod 600 ~/.config/samba/*.conf
```

> If all your NAS shares use the same credentials, you can point them to the same file.

Create the NAS mount points:

```bash
mkdir -p ~/NAS01 ~/NAS02
```

### 4. Bootstrap

```bash
cd ~/dotfiles
./bootstrap.sh
```

`bootstrap.sh` will:
1. Install Xcode CLI tools (if missing)
2. Install Homebrew (if missing)
3. Install `gh` CLI and authenticate
4. Install Homebrew packages from `Brewfile`
5. Symlink dotfiles to their expected locations
6. Install VS Code extensions from `vscode/extensions.txt`

Existing files are backed up to `~/.dotfiles-backup-<timestamp>/` before being replaced.

### 5. First backup

```bash
mac-backup              # backup configs + commit + push
mac-backup --discover   # find and add more config files
mac-backup --sync       # also sync to NAS
```

### Restoring on a new Mac

```bash
# Clone your private dotfiles repo
git clone git@gitlab.com:youruser/dotfiles.git ~/dotfiles
cd ~/dotfiles
./bootstrap.sh

# Restore all configs from git
mac-backup --restore

# Or restore from NAS (includes SSH keys and large dirs)
mac-backup --restore --sync
```

## mac-backup

### Usage

```
mac-backup [OPTIONS] [COMMAND]
```

### Commands

| Command               | Description                                |
|-----------------------|--------------------------------------------|
| *(no args)*           | Backup configs and commit to git           |
| `--sync`              | Backup + sync everything to NAS            |
| `--restore`           | Restore from git repo (pulls latest first) |
| `--restore --sync`    | Restore from NAS (includes SSH keys, syncdirs) |
| `--status`            | Show what's being tracked                  |
| `--info`              | Show destinations, sizes, and last backup  |
| `--discover`          | Find new configs interactively             |
| `--help`              | Show usage                                 |

### Options

| Option       | Description                                     |
|--------------|-------------------------------------------------|
| `--dry-run`  | Show what would be done without making changes. Can be combined with any command. |

### Examples

```bash
# Daily backup (collect configs, commit, push)
mac-backup

# Full backup including NAS sync
mac-backup --sync

# See what would happen without changing anything
mac-backup --dry-run
mac-backup --sync --dry-run

# Restore on a new machine from GitHub
mac-backup --restore

# Restore on a new machine from NAS (includes SSH keys)
mac-backup --restore --sync

# Check what's being tracked
mac-backup --status

# View backup destinations and sizes
mac-backup --info

# Discover and add new config files
mac-backup --discover
```

### What gets backed up

#### Git + NAS (config files)

**Built-in:**
- `~/.zshrc`, `~/.zprofile`, `~/.p10k.zsh` → `zsh/`
- VS Code `settings.json`, `keybindings.json` → `vscode/`
- `~/.ssh/config` → `ssh/`
- `~/.copilot/` (instructions, agents, config) → `copilot/`
- `~/.config/karabiner/` → `karabiner/`
- `~/.local/bin/` → `local/bin/`

**Auto-generated:**
- `Brewfile` — Homebrew packages (`brew bundle dump`)
- `vscode/extensions.txt` — VS Code extensions list
- `iterm2/com.googlecode.iterm2.plist` — iTerm2 preferences
- `macos/symbolichotkeys.plist` — macOS keyboard shortcuts

**User-added** (via `--discover`):
- Any file, directory, or plist domain added to `.backup-manifest`

#### NAS only (not in git)

- SSH private keys (`~/.ssh/` excluding public keys and known_hosts)
- Large user directories (Documents, Movies, etc.) added as `syncdir:` entries

### Manifest format

User-added paths are stored in `.backup-manifest`:

```
file:/path/to/file|destination/in/repo
dir:/path/to/directory|destination/in/repo
plist:com.app.domain|destination/in/repo.plist
syncdir:/path/to/large/dir|destination/on/nas
```

- `file:` / `dir:` / `plist:` → backed up to both git and NAS
- `syncdir:` → synced to NAS only (too large for git)

### Configuration

Paths are set at the top of the script:

```bash
DOTFILES_DIR="$HOME/dotfiles"              # Local git repo
NAS_BACKUP="$HOME/NAS01/Backup/mac"        # NAS destination
NAS_MOUNT_SCRIPT="$HOME/.local/bin/nas-mount"
```

The git remote URL is whatever is configured in `~/dotfiles/.git/config`.

#### Disabling the repo visibility check

By default, the script checks whether your git remote is publicly accessible before every backup. If you use a bare git repo over SSH, a self-hosted instance behind a firewall, or any setup where the repo is not reachable from the internet, this check will incorrectly warn you every time.

To disable it, set this variable at the top of `mac-backup.sh`:

```bash
CHECK_REPO_VISIBILITY=false
```

> **⚠ Only do this if you are certain your repo is not accessible from the public internet.** If in doubt, leave it enabled — it protects you from accidentally pushing credentials to a public repo.

### Backup strategy

| Destination | Type | Details |
|-------------|------|---------|
| Git (GitHub) | Incremental | Git tracks diffs per commit; full history preserved |
| NAS | Mirror | `rsync --delete` with delta transfer; exact replica of current state |

---

## nas-mount

Mounts and unmounts SMB shares from NAS devices on the local network.

### Usage

```
nas-mount [mount|umount|status]
```

| Command    | Description                        |
|------------|------------------------------------|
| `mount`    | Mount all configured NAS shares (default) |
| `umount`   | Unmount all NAS shares             |
| `status`   | Show mount status                  |

### Configuration

Each share has its own credentials file in `~/.config/samba/`. The fourth argument to `mount_nas` is the credential name (without `.conf`):

```bash
# nas-mount
mount_nas "192.168.1.100" "NAS"   "$HOME/NAS01" "nas_main"
mount_nas "192.168.1.101" "NAS02" "$HOME/NAS02" "nas_backup"
```

This reads credentials from `~/.config/samba/nas_main.conf` and `~/.config/samba/nas_backup.conf` respectively. Each file has the format:

```ini
username=your_user
password=your_password
```

> **Note:** These files contain plaintext passwords. Keep them readable only by your user (`chmod 600`). They are backed up to the git repo (which must be private) so they are available on restore.

Mount points are created automatically by the script.

---

## Security

Your dotfiles repo **must be private**. The script automatically checks the repo visibility via the GitHub API before every backup and will:

- Show a prominent warning if the repo is public
- Offer to make it private automatically (via `gh repo edit`)
- Abort the push if you decline

This check works without authentication (uses the public GitHub API to detect public repos). Making it private requires `gh auth login`.

The `--info` command also shows the current visibility status.

---

## Directory structure

```
dotfiles/
├── bootstrap.sh          # First-run setup on a new Mac
├── mac-backup.sh         # Backup script (symlinked to ~/.local/bin/mac-backup)
├── nas-mount             # NAS mount script (symlinked to ~/.local/bin/nas-mount)
├── Brewfile              # Homebrew packages (auto-generated)
├── .backup-manifest      # User-added paths from --discover
├── .gitignore
├── zsh/                  # Shell configs
├── vscode/               # VS Code settings + extensions list
├── ssh/                  # SSH config (keys are NAS-only)
├── copilot/              # GitHub Copilot instructions & agents
├── karabiner/            # Karabiner-Elements config
├── iterm2/               # iTerm2 preferences
├── macos/                # macOS system preferences
├── config/               # ~/.config/ apps (user-added)
├── app-support/          # ~/Library/Application Support/ apps (user-added)
└── local/bin/            # Custom scripts
```
