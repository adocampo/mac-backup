#!/bin/bash
# mac-backup.sh — Collect dotfiles into repo and sync to NAS
# Usage:
#   mac-backup                 → backup known configs + commit
#   mac-backup --sync          → backup + sync to NAS
#   mac-backup --status        → show what's being tracked
#   mac-backup --discover      → find new configs, interactively add them
set -euo pipefail

DOTFILES_DIR="$HOME/dotfiles"
NAS_BACKUP="$HOME/NAS01/Backup/mac"
NAS_MOUNT_SCRIPT="$HOME/.local/bin/nas-mount"
MANIFEST="$DOTFILES_DIR/.backup-manifest"

# Set to "false" to disable the repo visibility check.
# Only do this if your repo is not accessible from the internet
# (e.g. bare git over SSH, self-hosted behind a firewall, or local-only).
CHECK_REPO_VISIBILITY=true

# ── Colors ──────────────────────────────────────────────────────
GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'
RED='\033[0;31m'; NC='\033[0m'

DRY_RUN=false

log()  { echo -e "[$(date '+%H:%M:%S')] $*"; }
ok()   { echo -e "${GREEN}✓${NC} $*"; }
warn() { echo -e "${YELLOW}⚠${NC} $*"; }
dry()  { echo -e "${BLUE}[dry-run]${NC} $*"; }

# ── Built-in tracked paths ──────────────────────────────────────
# Format: "source|destination_in_repo"
BUILTIN_FILES=(
    "$HOME/.zshrc|zsh/zshrc"
    "$HOME/.zprofile|zsh/zprofile"
    "$HOME/.p10k.zsh|zsh/p10k.zsh"
    "$HOME/Library/Application Support/Code/User/settings.json|vscode/settings.json"
    "$HOME/Library/Application Support/Code/User/keybindings.json|vscode/keybindings.json"
    "$HOME/.ssh/config|ssh/config"
    "$HOME/.copilot/copilot-instructions.md|copilot/copilot-instructions.md"
    "$HOME/.copilot/AGENTS.md|copilot/AGENTS.md"
    "$HOME/.copilot/config.json|copilot/config.json"
)

BUILTIN_DIRS=(
    "$HOME/.config/karabiner|karabiner"
    "$HOME/.copilot/instructions|copilot/instructions"
    "$HOME/.local/bin|local/bin"
)

# ── Manifest management ─────────────────────────────────────────
# Types:
#   file:   → git + NAS (config files)
#   dir:    → git + NAS (config dirs)
#   plist:  → git + NAS (macOS plist exports)
#   syncdir: → NAS only (large user dirs like Movies, Documents, etc.)
CUSTOM_FILES=()
CUSTOM_DIRS=()
CUSTOM_PLISTS=()
CUSTOM_SYNCDIRS=()

load_manifest() {
    CUSTOM_FILES=()
    CUSTOM_DIRS=()
    CUSTOM_PLISTS=()
    CUSTOM_SYNCDIRS=()
    [ -f "$MANIFEST" ] || return 0
    while IFS= read -r line; do
        [[ "$line" =~ ^#.*$ || -z "$line" ]] && continue
        local type="${line%%:*}"
        local rest="${line#*:}"
        case "$type" in
            file)    CUSTOM_FILES+=("$rest") ;;
            dir)     CUSTOM_DIRS+=("$rest") ;;
            plist)   CUSTOM_PLISTS+=("$rest") ;;
            syncdir) CUSTOM_SYNCDIRS+=("$rest") ;;
        esac
    done < "$MANIFEST"
}

add_to_manifest() {
    local entry="$1"
    [ -f "$MANIFEST" ] || echo "# mac-backup custom manifest (auto-managed)" > "$MANIFEST"
    if ! grep -qF "$entry" "$MANIFEST" 2>/dev/null; then
        echo "$entry" >> "$MANIFEST"
    fi
}

# ── Repo visibility check ──────────────────────────────────────
check_repo_visibility() {
    if [[ "$CHECK_REPO_VISIBILITY" != "true" ]]; then
        return 0
    fi

    local remote_url
    remote_url=$(git -C "$DOTFILES_DIR" remote get-url origin 2>/dev/null) || return 0

    # Convert SSH URL to HTTPS for probing
    local https_url=""
    local is_github=false
    local repo_slug=""

    if [[ "$remote_url" =~ ^https?:// ]]; then
        # Already HTTPS — strip .git suffix
        https_url="${remote_url%.git}"
    elif [[ "$remote_url" =~ ^git@([^:]+):(.+)$ ]]; then
        local host="${BASH_REMATCH[1]}"
        local path="${BASH_REMATCH[2]}"
        path="${path%.git}"
        https_url="https://${host}/${path}"
    else
        return 0  # Unrecognized URL format
    fi

    # Detect GitHub for API-specific checks
    if [[ "$https_url" =~ github\.com/([^/]+/[^/]+) ]]; then
        is_github=true
        repo_slug="${BASH_REMATCH[1]}"
    fi

    # Probe: try to reach the repo unauthenticated
    local http_code
    if $is_github; then
        # Use GitHub API (more reliable than HTML scraping)
        local api_response
        api_response=$(curl -s "https://api.github.com/repos/$repo_slug" 2>/dev/null) || return 0
        if echo "$api_response" | grep -q '"private": *true'; then
            return 0
        fi
        if echo "$api_response" | grep -q '"message": *"Not Found"'; then
            return 0
        fi
        if ! echo "$api_response" | grep -q '"private": *false'; then
            return 0
        fi
    else
        # Generic git hosting: try HTTPS access (public repos return 200)
        http_code=$(curl -s -o /dev/null -w '%{http_code}' -L "$https_url" 2>/dev/null) || return 0
        if [[ "$http_code" != "200" ]]; then
            return 0  # Not publicly accessible — all good
        fi
    fi

    # Repo is public — show warning
    echo ""
    echo -e "${RED}╔══════════════════════════════════════════════════════════════════╗${NC}"
    echo -e "${RED}║                                                                  ║${NC}"
    echo -e "${RED}║   ⚠  WARNING: YOUR DOTFILES REPO IS PUBLIC  ⚠                    ║${NC}"
    echo -e "${RED}║                                                                  ║${NC}"
    printf "${RED}║   ${NC}%-60s${RED}   ║${NC}\n" "$https_url"
    echo -e "${RED}║                                                                  ║${NC}"
    echo -e "${RED}║   This repo may contain sensitive data:                          ║${NC}"
    echo -e "${RED}║     • NAS/Samba credentials                                      ║${NC}"
    echo -e "${RED}║     • SSH configs with hostnames/IPs                             ║${NC}"
    echo -e "${RED}║     • API tokens in dotfiles                                     ║${NC}"
    echo -e "${RED}║     • Personal data in synced configs                            ║${NC}"
    echo -e "${RED}║                                                                  ║${NC}"
    echo -e "${RED}║   Anyone on the internet can see all of this.                    ║${NC}"
    echo -e "${RED}║                                                                  ║${NC}"
    echo -e "${RED}╚══════════════════════════════════════════════════════════════════╝${NC}"
    echo ""

    if $is_github; then
        echo -e "${YELLOW}Would you like to make it private now? [Y/n/skip]${NC}"
        echo -e "  ${GREEN}Y${NC} = make private and continue (requires 'gh auth login')"
        echo -e "  ${YELLOW}n${NC} = abort (do not push)"
        echo -e "  ${BLUE}skip${NC} = continue anyway (I know what I'm doing)"
    else
        echo -e "${YELLOW}Make it private manually in your hosting provider. [n/skip]${NC}"
        echo -e "  ${YELLOW}n${NC} = abort (do not push)"
        echo -e "  ${BLUE}skip${NC} = continue anyway (I know what I'm doing)"
    fi
    read -r -p "  → " answer
    answer=$(echo "$answer" | tr '[:upper:]' '[:lower:]')

    case "$answer" in
        y|yes)
            if ! $is_github; then
                echo -e "${RED}Auto-fix only supported for GitHub repos.${NC}"
                echo -e "${RED}Make it private manually in your git hosting settings.${NC}"
                return 1
            fi
            if ! command -v gh &>/dev/null; then
                echo -e "${RED}GitHub CLI (gh) not installed. Install with: brew install gh${NC}"
                return 1
            fi
            if ! gh auth status &>/dev/null; then
                echo -e "${RED}GitHub CLI not authenticated. Run: gh auth login${NC}"
                return 1
            fi
            log "Setting repo to private..."
            if gh repo edit "$repo_slug" --visibility private --accept-visibility-change-consequences 2>/dev/null; then
                ok "Repository is now private"
            else
                echo -e "${RED}Failed to change visibility. Check 'gh auth status' and repo permissions.${NC}"
                return 1
            fi
            ;;
        "")
            if $is_github; then
                # Default Y for GitHub
                if ! command -v gh &>/dev/null; then
                    echo -e "${RED}GitHub CLI (gh) not installed. Install with: brew install gh${NC}"
                    return 1
                fi
                if ! gh auth status &>/dev/null; then
                    echo -e "${RED}GitHub CLI not authenticated. Run: gh auth login${NC}"
                    return 1
                fi
                log "Setting repo to private..."
                if gh repo edit "$repo_slug" --visibility private --accept-visibility-change-consequences 2>/dev/null; then
                    ok "Repository is now private"
                else
                    echo -e "${RED}Failed to change visibility.${NC}"
                    return 1
                fi
            else
                # Default abort for non-GitHub
                echo -e "${RED}Aborting. Make the repo private manually.${NC}"
                return 1
            fi
            ;;
        skip)
            warn "Continuing with PUBLIC repo — be careful!"
            ;;
        *)
            echo -e "${RED}Aborting. Make the repo private manually.${NC}"
            return 1
            ;;
    esac
}

# Returns "public", "private", or "unknown"
get_repo_visibility() {
    if [[ "$CHECK_REPO_VISIBILITY" != "true" ]]; then
        echo "unknown"; return
    fi

    local remote_url
    remote_url=$(git -C "$DOTFILES_DIR" remote get-url origin 2>/dev/null) || { echo "unknown"; return; }

    local https_url=""
    local is_github=false
    local repo_slug=""

    if [[ "$remote_url" =~ ^https?:// ]]; then
        https_url="${remote_url%.git}"
    elif [[ "$remote_url" =~ ^git@([^:]+):(.+)$ ]]; then
        local host="${BASH_REMATCH[1]}"
        local path="${BASH_REMATCH[2]}"
        path="${path%.git}"
        https_url="https://${host}/${path}"
    else
        echo "unknown"; return
    fi

    if [[ "$https_url" =~ github\.com/([^/]+/[^/]+) ]]; then
        is_github=true
        repo_slug="${BASH_REMATCH[1]}"
    fi

    if $is_github; then
        local api_response
        api_response=$(curl -s "https://api.github.com/repos/$repo_slug" 2>/dev/null) || { echo "unknown"; return; }
        if echo "$api_response" | grep -q '"private": *false'; then
            echo "public"
        elif echo "$api_response" | grep -q '"private": *true'; then
            echo "private"
        elif echo "$api_response" | grep -q '"message": *"Not Found"'; then
            echo "private"
        else
            echo "unknown"
        fi
    else
        local http_code
        http_code=$(curl -s -o /dev/null -w '%{http_code}' -L "$https_url" 2>/dev/null) || { echo "unknown"; return; }
        if [[ "$http_code" == "200" ]]; then
            echo "public"
        elif [[ "$http_code" == "404" || "$http_code" == "401" || "$http_code" == "403" ]]; then
            echo "private"
        else
            echo "unknown"
        fi
    fi
}

# ── Status ──────────────────────────────────────────────────────
do_status() {
    echo -e "\n${BLUE}═══ mac-backup: what's being tracked ═══${NC}\n"

    echo -e "${GREEN}Built-in files:${NC}"
    for entry in "${BUILTIN_FILES[@]}"; do
        local src="${entry%%|*}"
        local dst="${entry#*|}"
        if [ -e "$src" ]; then
            echo "  ✓ $src → $dst"
        else
            echo "  ✗ $src (not found)"
        fi
    done

    echo -e "\n${GREEN}Built-in directories:${NC}"
    for entry in "${BUILTIN_DIRS[@]}"; do
        local src="${entry%%|*}"
        local dst="${entry#*|}"
        if [ -d "$src" ]; then
            local count
            count=$(find "$src" -type f | wc -l | tr -d ' ')
            echo "  ✓ $src → $dst ($count files)"
        else
            echo "  ✗ $src (not found)"
        fi
    done

    echo -e "\n${GREEN}Auto-generated:${NC}"
    echo "  • Brewfile (brew bundle dump)"
    echo "  • vscode/extensions.txt (code --list-extensions)"
    echo "  • iterm2/com.googlecode.iterm2.plist (defaults export)"
    echo "  • macos/symbolichotkeys.plist (defaults export)"

    load_manifest
    if [ ${#CUSTOM_FILES[@]} -gt 0 ] || [ ${#CUSTOM_DIRS[@]} -gt 0 ] || [ ${#CUSTOM_PLISTS[@]} -gt 0 ] || [ ${#CUSTOM_SYNCDIRS[@]} -gt 0 ]; then
        echo -e "\n${GREEN}User-added (from --discover):${NC}"
        for entry in "${CUSTOM_FILES[@]:-}"; do
            [ -z "$entry" ] && continue
            echo "  + file: ${entry%%|*} → ${entry#*|}"
        done
        for entry in "${CUSTOM_DIRS[@]:-}"; do
            [ -z "$entry" ] && continue
            echo "  + dir:  ${entry%%|*} → ${entry#*|}"
        done
        for entry in "${CUSTOM_PLISTS[@]:-}"; do
            [ -z "$entry" ] && continue
            echo "  + plist: ${entry%%|*} → ${entry#*|}"
        done
        if [ ${#CUSTOM_SYNCDIRS[@]} -gt 0 ]; then
            echo -e "\n${GREEN}NAS-only sync dirs (not in git):${NC}"
            for entry in "${CUSTOM_SYNCDIRS[@]}"; do
                local src="${entry%%|*}"
                local dst="${entry#*|}"
                if [ -d "$src" ]; then
                    local size
                    size=$(du -sh "$src" 2>/dev/null | cut -f1)
                    echo "  ↗ $src → $dst ($size)"
                else
                    echo "  ✗ $src (not found)"
                fi
            done
        fi
    else
        echo -e "\n${YELLOW}No user-added paths. Run 'mac-backup --discover' to find new configs.${NC}"
    fi
    echo ""
}

# ── Info ────────────────────────────────────────────────────────
do_info() {
    echo -e "\n${BLUE}═══ mac-backup: backup info ═══${NC}\n"

    # ── Destinations ──
    echo -e "${GREEN}Destinations:${NC}"
    local git_url
    git_url=$(git -C "$DOTFILES_DIR" remote get-url origin 2>/dev/null || echo "(no remote)")
    local visibility
    visibility=$(get_repo_visibility)
    echo "  GitHub: $git_url"
    case "$visibility" in
        public)  echo -e "          ${RED}PUBLIC ⚠  (should be private!)${NC}" ;;
        private) echo -e "          ${GREEN}private ✓${NC}" ;;
        *)       echo "          visibility unknown" ;;
    esac
    echo "  NAS:    $NAS_BACKUP"

    # ── Backup type ──
    echo -e "\n${GREEN}Backup type:${NC}"
    echo "  Git repo:  incremental (git tracks diffs per commit)"
    echo "  NAS sync:  mirror (rsync --delete, full replica with delta transfer)"

    # ── Last backup (git) ──
    echo -e "\n${GREEN}Last backup (git):${NC}"
    if git -C "$DOTFILES_DIR" log -1 --format='  Date:    %ci%n  Commit:  %h — %s' 2>/dev/null; then
        local total_commits
        total_commits=$(git -C "$DOTFILES_DIR" rev-list --count HEAD 2>/dev/null || echo "?")
        echo "  History: $total_commits commits"
    else
        echo "  (no commits)"
    fi

    # ── Repo size ──
    echo -e "\n${GREEN}Sizes:${NC}"
    local repo_size
    repo_size=$(du -sh "$DOTFILES_DIR" 2>/dev/null | cut -f1)
    local git_size
    git_size=$(du -sh "$DOTFILES_DIR/.git" 2>/dev/null | cut -f1)
    echo "  Dotfiles repo:  $repo_size (git objects: $git_size)"

    # ── NAS size ──
    if mount | grep -q "$HOME/NAS01"; then
        if [ -d "$NAS_BACKUP" ]; then
            local nas_total
            nas_total=$(du -sh "$NAS_BACKUP" 2>/dev/null | cut -f1)
            echo "  NAS backup:     $nas_total"

            # Breakdown per subdirectory
            local subdirs
            subdirs=$(find "$NAS_BACKUP" -mindepth 1 -maxdepth 1 -type d 2>/dev/null)
            if [ -n "$subdirs" ]; then
                echo ""
                echo -e "  ${GREEN}NAS breakdown:${NC}"
                while IFS= read -r d; do
                    local dname dsize
                    dname=$(basename "$d")
                    dsize=$(du -sh "$d" 2>/dev/null | cut -f1)
                    echo "    $dname: $dsize"
                done <<< "$subdirs"
            fi

            # Last modified file on NAS
            local last_mod
            last_mod=$(find "$NAS_BACKUP/dotfiles" -type f -exec stat -f '%m %N' {} + 2>/dev/null \
                | sort -rn | head -1 | cut -d' ' -f2-)
            if [ -n "$last_mod" ]; then
                local last_ts
                last_ts=$(stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$last_mod" 2>/dev/null)
                echo -e "\n  Last NAS sync:  $last_ts"
            fi
        else
            echo "  NAS backup:     (not found at $NAS_BACKUP)"
        fi
    else
        echo "  NAS backup:     (NAS not mounted)"
    fi

    echo ""
}

# ── Discover ────────────────────────────────────────────────────
do_discover() {
    echo -e "\n${BLUE}═══ mac-backup: discovering new configs ═══${NC}\n"

    load_manifest

    # Build list of already tracked paths
    local tracked=""
    for entry in "${BUILTIN_FILES[@]}"; do tracked+="${entry%%|*}"$'\n'; done
    for entry in "${BUILTIN_DIRS[@]}"; do tracked+="${entry%%|*}"$'\n'; done
    for entry in "${CUSTOM_FILES[@]:-}"; do
        [ -n "$entry" ] && tracked+="${entry%%|*}"$'\n'
    done
    for entry in "${CUSTOM_DIRS[@]:-}"; do
        [ -n "$entry" ] && tracked+="${entry%%|*}"$'\n'
    done
    for entry in "${CUSTOM_SYNCDIRS[@]:-}"; do
        [ -n "$entry" ] && tracked+="${entry%%|*}"$'\n'
    done

    local candidates=()
    local candidate_types=()
    local candidate_dests=()

    # Scan ~/.config/
    if [ -d "$HOME/.config" ]; then
        for dir in "$HOME"/.config/*/; do
            [ -d "$dir" ] || continue
            dir="${dir%/}"
            local name
            name=$(basename "$dir")
            # Skip known/cache dirs
            [[ "$name" == "configstore" || "$name" == "karabiner" ]] && continue
            echo "$tracked" | grep -qF "$dir" && continue
            candidates+=("$dir")
            candidate_types+=("dir")
            candidate_dests+=("config/$name")
        done
    fi

    # Scan common dotfiles in $HOME
    for f in "$HOME"/.{gitconfig,wgetrc,curlrc,npmrc,tmux.conf,vimrc,inputrc}; do
        [ -f "$f" ] || continue
        echo "$tracked" | grep -qF "$f" && continue
        local name
        name=$(basename "$f" | sed 's/^\.//')
        candidates+=("$f")
        candidate_types+=("file")
        candidate_dests+=("$name")
    done

    # Scan ~/Library/Application Support/ for known apps
    local app_support="$HOME/Library/Application Support"
    for dir in "$app_support/Firefox" "$app_support/mpv"; do
        [ -d "$dir" ] || continue
        echo "$tracked" | grep -qF "$dir" && continue
        local name
        name=$(basename "$dir")
        candidates+=("$dir")
        candidate_types+=("dir")
        candidate_dests+=("app-support/$name")
    done

    # Scan user home directories (sync to NAS only, not git)
    local home_candidates=()
    local home_dests=()
    for dir in "$HOME"/{Documents,Movies,Music,Pictures,Desktop,Downloads}; do
        [ -d "$dir" ] || continue
        echo "$tracked" | grep -qF "$dir" && continue
        local name
        name=$(basename "$dir")
        home_candidates+=("$dir")
        home_dests+=("$name")
    done

    if [ ${#candidates[@]} -eq 0 ] && [ ${#home_candidates[@]} -eq 0 ]; then
        ok "No new configs or directories found. Everything is tracked!"
        return 0
    fi

    # Config candidates (git + NAS)
    if [ ${#candidates[@]} -gt 0 ]; then
        echo -e "${GREEN}Config files/dirs (backed up to git + NAS):${NC}\n"
        for i in "${!candidates[@]}"; do
            echo "  [$((i+1))] ${candidates[$i]}"
        done

        echo ""
        echo -e "Enter numbers to add (space-separated), ${YELLOW}'a'${NC} for all, or ${YELLOW}'n'${NC} to skip:"
        read -r -p "  → " choice

        if [[ "$choice" != "n" && -n "$choice" ]]; then
            local indices=()
            if [[ "$choice" == "a" ]]; then
                for i in "${!candidates[@]}"; do indices+=("$i"); done
            else
                for num in $choice; do indices+=("$((num - 1))"); done
            fi
            for idx in "${indices[@]}"; do
                local src="${candidates[$idx]%% (*}"
                local type="${candidate_types[$idx]}"
                local dst="${candidate_dests[$idx]}"
                add_to_manifest "$type:$src|$dst"
                ok "Added: $src → $dst"
            done
        fi
    fi

    # Home directory candidates (NAS only)
    if [ ${#home_candidates[@]} -gt 0 ]; then
        echo -e "\n${GREEN}User directories (synced to NAS only, NOT in git):${NC}\n"
        for i in "${!home_candidates[@]}"; do
            echo "  [$((i+1))] ${home_candidates[$i]}"
        done

        echo ""
        echo -e "Enter numbers to add (space-separated), ${YELLOW}'a'${NC} for all, or ${YELLOW}'n'${NC} to skip:"
        read -r -p "  → " choice

        if [[ "$choice" != "n" && -n "$choice" ]]; then
            local indices=()
            if [[ "$choice" == "a" ]]; then
                for i in "${!home_candidates[@]}"; do indices+=("$i"); done
            else
                for num in $choice; do indices+=("$((num - 1))"); done
            fi
            for idx in "${indices[@]}"; do
                local src="${home_candidates[$idx]%% (*}"
                local dst="${home_dests[$idx]}"
                add_to_manifest "syncdir:$src|$dst"
                ok "Added (NAS-only): $src → $dst"
            done
        fi
    fi

    echo ""
    ok "Manifest updated. Run 'mac-backup' to include them in next backup."
}

# ── Backup ──────────────────────────────────────────────────────
do_backup() {
    # Always check repo visibility before any backup operation
    if ! $DRY_RUN; then
        check_repo_visibility || return 1
    fi

    log "Collecting configs..."

    # Built-in files
    for entry in "${BUILTIN_FILES[@]}"; do
        local src="${entry%%|*}"
        local dst="$DOTFILES_DIR/${entry#*|}"
        if [ -e "$src" ]; then
            if $DRY_RUN; then
                dry "cp $src → $dst"
            else
                mkdir -p "$(dirname "$dst")"
                cp -f "$src" "$dst"
            fi
        fi
    done

    # Built-in directories
    for entry in "${BUILTIN_DIRS[@]}"; do
        local src="${entry%%|*}"
        local dst="$DOTFILES_DIR/${entry#*|}"
        if [ -d "$src" ]; then
            if $DRY_RUN; then
                dry "rsync $src/ → $dst/"
            else
                mkdir -p "$dst"
                rsync -a --delete "$src/" "$dst/"
            fi
        fi
    done

    # User-added from manifest
    load_manifest
    for entry in "${CUSTOM_FILES[@]:-}"; do
        [ -z "$entry" ] && continue
        local src="${entry%%|*}"
        local dst="$DOTFILES_DIR/${entry#*|}"
        if [ -e "$src" ]; then
            if $DRY_RUN; then
                dry "cp $src → $dst"
            else
                mkdir -p "$(dirname "$dst")"
                cp -f "$src" "$dst"
            fi
        fi
    done
    for entry in "${CUSTOM_DIRS[@]:-}"; do
        [ -z "$entry" ] && continue
        local src="${entry%%|*}"
        local dst="$DOTFILES_DIR/${entry#*|}"
        if [ -d "$src" ]; then
            if $DRY_RUN; then
                dry "rsync $src/ → $dst/"
            else
                mkdir -p "$dst"
                rsync -a --delete "$src/" "$dst/"
            fi
        fi
    done
    for entry in "${CUSTOM_PLISTS[@]:-}"; do
        [ -z "$entry" ] && continue
        local domain="${entry%%|*}"
        local dst="$DOTFILES_DIR/${entry#*|}"
        if $DRY_RUN; then
            dry "defaults export $domain → $dst"
        else
            mkdir -p "$(dirname "$dst")"
            defaults export "$domain" "$dst" 2>/dev/null || true
        fi
    done

    # Auto-generated
    if $DRY_RUN; then
        dry "brew bundle dump → Brewfile"
        dry "code --list-extensions → vscode/extensions.txt"
        dry "defaults export com.googlecode.iterm2 → iterm2/"
        dry "defaults export com.apple.symbolichotkeys → macos/"
    else
        log "Dumping Brewfile..."
        brew bundle dump --file="$DOTFILES_DIR/Brewfile" --force 2>/dev/null

        mkdir -p "$DOTFILES_DIR/vscode"
        code --list-extensions > "$DOTFILES_DIR/vscode/extensions.txt" 2>/dev/null || true

        mkdir -p "$DOTFILES_DIR/iterm2"
        defaults export com.googlecode.iterm2 "$DOTFILES_DIR/iterm2/com.googlecode.iterm2.plist" 2>/dev/null || true

        mkdir -p "$DOTFILES_DIR/macos"
        defaults export com.apple.symbolichotkeys "$DOTFILES_DIR/macos/symbolichotkeys.plist" 2>/dev/null || true
    fi

    # Git commit
    if $DRY_RUN; then
        dry "git add -A && git commit && git push"
    else
        log "Committing changes..."
        cd "$DOTFILES_DIR"
        git add -A
        if git diff --cached --quiet 2>/dev/null; then
            log "No changes to commit"
        else
            git commit -m "backup: $(date '+%Y-%m-%d %H:%M')" --quiet
            ok "Committed to dotfiles repo"
        fi

        # Push if there are unpushed commits
        local unpushed
        unpushed=$(git rev-list --count @{upstream}..HEAD 2>/dev/null || echo "1")
        if [[ "$unpushed" -gt 0 ]]; then
            if ! git push --quiet 2>/dev/null; then
                # Retry once (visibility change may need a moment to propagate)
                sleep 2
                git push --quiet 2>/dev/null && ok "Pushed to GitHub" || warn "Push failed (offline?)"
            else
                ok "Pushed to GitHub"
            fi
        fi
    fi
}

# ── Sync to NAS ─────────────────────────────────────────────────
do_sync() {
    log "Checking NAS mount..."
    if ! mount | grep -q "$HOME/NAS01"; then
        if $DRY_RUN; then
            dry "nas-mount mount"
        else
            log "Mounting NAS..."
            "$NAS_MOUNT_SCRIPT" mount
        fi
    fi

    if $DRY_RUN || mount | grep -q "$HOME/NAS01"; then
        local rsync_dry=""
        $DRY_RUN && rsync_dry="--dry-run"

        mkdir -p "$NAS_BACKUP" 2>/dev/null || true
        log "Syncing dotfiles to NAS..."
        rsync -av --no-specials --delete \
            --exclude='.smbdelete*' \
            $rsync_dry \
            "$DOTFILES_DIR/" "$NAS_BACKUP/dotfiles/"

        # SSH keys (only to NAS, never to git)
        rsync -av --no-specials $rsync_dry "$HOME/.ssh/" "$NAS_BACKUP/ssh-keys/" \
            --exclude='known_hosts*' --exclude='*.pub' --exclude='agent*' --exclude='*.sock'

        # Sync user directories (NAS-only)
        load_manifest
        for entry in "${CUSTOM_SYNCDIRS[@]:-}"; do
            [ -z "$entry" ] && continue
            local src="${entry%%|*}"
            local dst="$NAS_BACKUP/${entry#*|}"
            if [ -d "$src" ]; then
                mkdir -p "$dst" 2>/dev/null || true
                log "Syncing $(basename "$src")..."
                rsync -av --no-specials --delete --exclude='.DS_Store' $rsync_dry "$src/" "$dst/"
            else
                warn "$(basename "$src") not found, skipping"
            fi
        done

        ok "Synced to $NAS_BACKUP"
    else
        warn "NAS not mounted, skipping sync"
        exit 1
    fi
}

# ── Restore ─────────────────────────────────────────────────────
do_restore() {
    local from_nas=$1
    local source_dir="$DOTFILES_DIR"

    if $from_nas; then
        log "Restoring from NAS..."
        if ! mount | grep -q "$HOME/NAS01"; then
            if $DRY_RUN; then
                dry "nas-mount mount"
            else
                log "Mounting NAS..."
                "$NAS_MOUNT_SCRIPT" mount
            fi
        fi
        if ! $DRY_RUN && ! mount | grep -q "$HOME/NAS01"; then
            warn "NAS not mounted, cannot restore"
            exit 1
        fi
        source_dir="$NAS_BACKUP/dotfiles"
    else
        log "Restoring from git repo ($DOTFILES_DIR)..."
        if ! $DRY_RUN; then
            cd "$DOTFILES_DIR"
            git pull --quiet 2>/dev/null && ok "Pulled latest from GitHub" || warn "Pull failed (offline?)"
        else
            dry "git pull"
        fi
    fi

    # Built-in files
    for entry in "${BUILTIN_FILES[@]}"; do
        local dst="${entry%%|*}"
        local src="$source_dir/${entry#*|}"
        if [ -e "$src" ]; then
            if $DRY_RUN; then
                dry "cp $src → $dst"
            else
                mkdir -p "$(dirname "$dst")"
                cp -f "$src" "$dst"
            fi
        else
            warn "Not in backup: ${entry#*|}"
        fi
    done

    # Built-in directories
    for entry in "${BUILTIN_DIRS[@]}"; do
        local dst="${entry%%|*}"
        local src="$source_dir/${entry#*|}"
        if [ -d "$src" ]; then
            if $DRY_RUN; then
                dry "rsync $src/ → $dst/"
            else
                mkdir -p "$dst"
                rsync -a --delete "$src/" "$dst/"
            fi
        else
            warn "Not in backup: ${entry#*|}"
        fi
    done

    # User-added from manifest
    load_manifest
    for entry in "${CUSTOM_FILES[@]:-}"; do
        [ -z "$entry" ] && continue
        local dst="${entry%%|*}"
        local src="$source_dir/${entry#*|}"
        if [ -e "$src" ]; then
            if $DRY_RUN; then
                dry "cp $src → $dst"
            else
                mkdir -p "$(dirname "$dst")"
                cp -f "$src" "$dst"
            fi
        else
            warn "Not in backup: ${entry#*|}"
        fi
    done
    for entry in "${CUSTOM_DIRS[@]:-}"; do
        [ -z "$entry" ] && continue
        local dst="${entry%%|*}"
        local src="$source_dir/${entry#*|}"
        if [ -d "$src" ]; then
            if $DRY_RUN; then
                dry "rsync $src/ → $dst/"
            else
                mkdir -p "$dst"
                rsync -a --delete "$src/" "$dst/"
            fi
        else
            warn "Not in backup: ${entry#*|}"
        fi
    done
    for entry in "${CUSTOM_PLISTS[@]:-}"; do
        [ -z "$entry" ] && continue
        local domain="${entry%%|*}"
        local src="$source_dir/${entry#*|}"
        if [ -e "$src" ]; then
            if $DRY_RUN; then
                dry "defaults import $domain ← $src"
            else
                defaults import "$domain" "$src" 2>/dev/null || warn "Failed to import $domain"
            fi
        else
            warn "Not in backup: ${entry#*|}"
        fi
    done

    # Restore NAS-only syncdirs (only when restoring from NAS)
    if $from_nas; then
        for entry in "${CUSTOM_SYNCDIRS[@]:-}"; do
            [ -z "$entry" ] && continue
            local dst="${entry%%|*}"
            local src="$NAS_BACKUP/${entry#*|}"
            if [ -d "$src" ]; then
                if $DRY_RUN; then
                    dry "rsync $src/ → $dst/"
                else
                    mkdir -p "$dst"
                    log "Restoring $(basename "$dst")..."
                    rsync -av --no-specials --delete --exclude='.DS_Store' "$src/" "$dst/"
                fi
            else
                warn "Not in NAS backup: ${entry#*|}"
            fi
        done

        # SSH keys
        if [ -d "$NAS_BACKUP/ssh-keys" ]; then
            if $DRY_RUN; then
                dry "rsync $NAS_BACKUP/ssh-keys/ → $HOME/.ssh/"
            else
                log "Restoring SSH keys..."
                mkdir -p "$HOME/.ssh"
                rsync -a "$NAS_BACKUP/ssh-keys/" "$HOME/.ssh/"
                chmod 700 "$HOME/.ssh"
                find "$HOME/.ssh" -type f -exec chmod 600 {} \;
            fi
        fi
    fi

    # Reinstall Brewfile
    if [ -e "$source_dir/Brewfile" ]; then
        if $DRY_RUN; then
            dry "brew bundle install ← $source_dir/Brewfile"
        else
            log "Installing Brewfile..."
            brew bundle install --file="$source_dir/Brewfile" --no-lock 2>/dev/null || warn "Some brew packages failed"
        fi
    fi

    # Reinstall VS Code extensions
    if [ -e "$source_dir/vscode/extensions.txt" ]; then
        if $DRY_RUN; then
            dry "Install $(wc -l < "$source_dir/vscode/extensions.txt" | tr -d ' ') VS Code extensions"
        else
            log "Installing VS Code extensions..."
            while IFS= read -r ext; do
                code --install-extension "$ext" --force 2>/dev/null || true
            done < "$source_dir/vscode/extensions.txt"
        fi
    fi

    ok "Restore complete"
}

# ── Main ────────────────────────────────────────────────────────
# Parse --dry-run from anywhere in args
args=()
for arg in "$@"; do
    if [[ "$arg" == "--dry-run" ]]; then
        DRY_RUN=true
    else
        args+=("$arg")
    fi
done
set -- "${args[@]+"${args[@]}"}"

$DRY_RUN && log "${BLUE}DRY-RUN MODE${NC} — no changes will be made"

case "${1:-}" in
    --status)   do_status ;;
    --info)     do_info ;;
    --discover) do_discover ;;
    --sync)     do_backup; do_sync ;;
    --restore)
        if [[ "${2:-}" == "--sync" ]]; then
            do_restore true
        else
            do_restore false
        fi
        ;;
    --help|-h)
        echo "Usage: mac-backup [OPTIONS] [COMMAND]"
        echo ""
        echo "Commands:"
        echo "  (no args)         Backup configs and commit to git"
        echo "  --sync            Backup + sync to NAS"
        echo "  --restore         Restore from git repo (GitHub)"
        echo "  --restore --sync  Restore from NAS"
        echo "  --status          Show what's being tracked"
        echo "  --info            Show backup destinations, sizes, and last backup"
        echo "  --discover        Find new configs interactively"
        echo ""
        echo "Options:"
        echo "  --dry-run         Show what would be done without making changes"
        ;;
    "")         do_backup ;;
    *)          echo "Unknown option: $1. Use --help"; exit 1 ;;
esac

log "✅ Done!"
