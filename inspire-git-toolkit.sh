#!/usr/bin/env bash
# ================================================================
#  Inspire - Git Dev Toolkit
#  Source this file in your .bashrc / .zshrc:
#    source ~/.local/share/inspire-git-toolkit.sh
#
#  Functions:
#    gs   — Pretty git status
#    gf   — Smart git fetch & sync check
#    gq   — Manual quick commit (with conventional-commit validation)
#    gc   — Stage selected paths and commit locally (no push)
#    gqa  — Smart automated commit (change analysis + split modes)
#    gl   — Pretty git log (last 10)
#    gi   — Initialize a repository with a universal .gitignore
#
#  All functions support -h / --help for usage information.
#
#  Requirements: Bash 4+, Git
# ================================================================

# ── Guard: prevent double-sourcing ───────────────────────────────
[[ -n "$_INSPIRE_TOOLKIT_LOADED" ]] && return 0
_INSPIRE_TOOLKIT_LOADED=1

# ── Bash version guard ──
if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
    echo -e "${YELLOW}⚠️  Warning: Bash 4+ required (you have ${BASH_VERSION}).${RESET}"
    echo "             macOS users: brew install bash"
    return 1
fi

# ── Colors ───────────────────────────────────────────────────────
# Defined once here; all functions below reference these globals.
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
RED='\033[0;31m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

# ── Configuration ────────────────────────────────────────────────
# Cache TTL (seconds) for background upstream fetches in gs / gl.
: "${INSPIRE_FETCH_TTL:=300}"

# Return file modification time as Unix epoch seconds (macOS & Linux).
_inspire_file_mtime() {
    local path="$1"
    [[ -e "$path" ]] || return 1
    stat -c %Y "$path" 2>/dev/null || stat -f %m "$path" 2>/dev/null
}

# Path of the "last successful fetch" marker for an upstream (e.g. origin/main).
_inspire_fetch_marker() {
    local git_dir
    git_dir=$(git rev-parse --git-dir 2>/dev/null) || return 1
    printf '%s/inspire-fetch-%s' "$git_dir" "${1//[^A-Za-z0-9._-]/_}"
}

# Check local sync status against upstream (zero network wait) and trigger
# a detached, non-interactive background fetch when FETCH_HEAD is stale.
_inspire_sync_status() {
    local upstream counts ahead behind
    upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || upstream=""
    [[ -z "$upstream" || "$upstream" == "@{upstream}" ]] && return 0

    counts=$(git rev-list --left-right --count "HEAD...$upstream" 2>/dev/null)
    if [[ -n "$counts" ]]; then
        read -r ahead behind <<< "$counts"
        if (( behind > 0 && ahead == 0 )); then
            echo -e "${YELLOW}⬇️  Behind ${upstream} by ${behind} commit(s) (run 'gf').${RESET}"
        elif (( ahead > 0 && behind == 0 )); then
            echo -e "${CYAN}⬆️  Ahead of ${upstream} by ${ahead} commit(s) (run 'git push').${RESET}"
        elif (( ahead > 0 && behind > 0 )); then
            echo -e "${YELLOW}🔀 Diverged from ${upstream} (${ahead} ahead, ${behind} behind; run 'gf' for options).${RESET}"
        fi
    fi

    local git_dir marker mtime now ttl="${INSPIRE_FETCH_TTL:-300}"
    [[ "$ttl" =~ ^[0-9]+$ ]] || ttl=300
    git_dir=$(git rev-parse --git-dir 2>/dev/null) || return 0

    # Work out which remote/branch the upstream really is. A local upstream
    # (branch.<name>.remote = ".") has nothing to fetch.
    local branch remote remote_branch merge_ref
    branch=$(git branch --show-current 2>/dev/null)
    remote=$(git config "branch.${branch}.remote" 2>/dev/null)
    merge_ref=$(git config "branch.${branch}.merge" 2>/dev/null)
    remote_branch="${merge_ref#refs/heads/}"
    if [[ -z "$remote" || -z "$remote_branch" ]]; then
        remote="${upstream%%/*}"
        remote_branch="${upstream#*/}"
    fi
    [[ "$remote" == "." ]] && return 0
    [[ -n "$remote" && -n "$remote_branch" ]] || return 0

    # Freshness is tracked per upstream in our own marker file, touched only
    # after a SUCCESSFUL fetch. FETCH_HEAD is not reliable for this: any fetch
    # of any branch (even a failed one) refreshes it.
    marker=$(_inspire_fetch_marker "$upstream") || return 0

    local needs_fetch=0
    if [[ ! -e "$marker" ]]; then
        needs_fetch=1
    else
        mtime=$(_inspire_file_mtime "$marker")
        now=$(date +%s)
        if [[ -z "$mtime" ]] || (( now - mtime >= ttl )); then
            needs_fetch=1
        fi
    fi

    (( needs_fetch == 1 )) || return 0

    # One background fetch per repository at a time: mkdir is an atomic,
    # portable lock (macOS has no flock). A lock older than 2 minutes is
    # treated as left behind by a killed process.
    local lock="${git_dir}/inspire-fetch.lock" lock_mtime
    if ! mkdir "$lock" 2>/dev/null; then
        lock_mtime=$(_inspire_file_mtime "$lock")
        now=$(date +%s)
        if [[ -n "$lock_mtime" ]] && (( now - lock_mtime > 120 )); then
            rmdir "$lock" 2>/dev/null && mkdir "$lock" 2>/dev/null || return 0
        else
            return 0
        fi
    fi

    # Never prompt, give up connecting after 10s, abort a crawling HTTP
    # transfer after 15s. A GIT_SSH_COMMAND you set yourself is respected.
    local ssh_cmd="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=10}"
    (
        (
            GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="$ssh_cmd" \
            git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 \
                fetch --quiet --no-tags "$remote" "$remote_branch" \
                </dev/null >/dev/null 2>&1 \
            && touch "$marker"
            rmdir "$lock" 2>/dev/null
        ) &
    )
}

# Offer initialization once a toolkit command is used outside a repository.
_inspire_require_repo() {
    git rev-parse --is-inside-work-tree >/dev/null 2>&1 && return 0
    echo -e "${YELLOW}⚠️  This directory is not a Git repository.${RESET}"
    printf 'Would you like to create one here? [y/N] '
    local answer
    IFS= read -r answer || answer=""
    case "$answer" in
        [yY]|[yY][eE][sS]) gi || return 1 ;;
        *) echo "No changes made."; return 1 ;;
    esac
}

# ── gf helpers ───────────────────────────────────────────────────

# Print up to $3 commits of range $1 (one per line), then "…and N more".
#   $1 = git revision range   $2 = total commits in it   $3 = max lines (default 5)
_inspire_gf_commits() {
    local range="$1" total="$2" max="${3:-5}"
    git log --no-decorate --format='     %h %s' -n "$max" "$range" 2>/dev/null
    if (( total > max )); then
        echo "     …and $(( total - max )) more"
    fi
    return 0
}

# Join a newline-separated list as "a, b, c, +2 more".   $1 = list, $2 = max shown (default 3)
_inspire_gf_join() {
    local list="$1" max="${2:-3}" n=0 out="" line
    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        n=$(( n + 1 ))
        if (( n <= max )); then out="${out:+$out, }$line"; fi
    done <<< "$list"
    if (( n > max )); then out="$out, +$(( n - max )) more"; fi
    printf '%s' "$out"
}

# Print the lines two newline-separated lists have in common.
_inspire_gf_overlap() {
    LC_ALL=C comm -12 \
        <(printf '%s\n' "$1" | LC_ALL=C sort -u) \
        <(printf '%s\n' "$2" | LC_ALL=C sort -u) | sed '/^$/d'
}

# Classify captured `git fetch` output as: gone | auth | network | other
#   gone    = the upstream branch no longer exists on the remote
_inspire_gf_classify_fetch_error() {
    case "$1" in
        *"couldn't find remote ref"*)
            echo gone ;;
        *"Authentication failed"*|*"Permission denied"*|*"could not read Username"*|\
        *"could not read Password"*|*"terminal prompts disabled"*|*"Host key verification failed"*|\
        *"Repository not found"*|*"Invalid username or password"*|*"error: 40"*)
            echo auth ;;
        *"Could not resolve host"*|*"unable to access"*|*"Connection timed out"*|\
        *"Connection refused"*|*"Network is unreachable"*|*"Operation timed out"*|\
        *"Connection reset"*|*"early EOF"*|*"timed out"*|*"Could not read from remote repository"*|\
        *"does not appear to be a git repository"*|*"No route to host"*)
            echo network ;;
        *)
            echo other ;;
    esac
}

# ================================================================
#  gf — Smart Git Fetch
# ================================================================
gf() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        echo -e ""
        echo -e "${BOLD}${BLUE}gf${RESET} — Smart Git Fetch"
        echo -e "────────────────────────────────────────"
        echo -e "${BOLD}Usage:${RESET}"
        echo -e "   gf"
        echo -e ""
        echo -e "${BOLD}Description:${RESET}"
        echo -e "   Fetches the current branch's upstream quietly and reports"
        echo -e "   whether your local branch is up to date, ahead, behind, or diverged."
        echo -e "   It lists the incoming / outgoing commits, previews whether a merge"
        echo -e "   would conflict, and suggests a next command that fits your state"
        echo -e "   (uncommitted changes, no upstream, deleted upstream, detached HEAD)."
        echo -e "   If the remote can't be reached it shows the last known state instead."
        echo -e ""
        echo -e "${BOLD}Options:${RESET}"
        echo -e "   ${CYAN}-h, --help${RESET}   Show this help message and exit."
        echo -e ""
        echo -e "${BOLD}Examples:${RESET}"
        echo -e "   ${GREEN}gf${RESET}            # Fetch upstream and check sync status"
        echo -e ""
        return 0
    fi

    _inspire_require_repo || return 0

    local top branch upstream remote remote_branch merge_ref counts ahead behind
    local fetch_out fetch_rc fetch_kind stale=0 dirty=0

    top=$(git rev-parse --show-toplevel 2>/dev/null) || return 0
    branch=$(git branch --show-current 2>/dev/null)

    # ── Detached HEAD: there is no branch to compare with a remote ──
    if [[ -z "$branch" ]]; then
        local short
        short=$(git rev-parse --short HEAD 2>/dev/null)
        echo -e "${YELLOW}⚠️  Detached HEAD${short:+ at ${short}} — there is no branch to compare with a remote.${RESET}"
        echo -e "   Suggested: ${CYAN}git switch <branch>${RESET}, or ${CYAN}git switch -c <new-branch>${RESET} to keep any commits made here"
        return 0
    fi

    upstream=$(git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}' 2>/dev/null) || upstream=""
    [[ "$upstream" == "@{upstream}" ]] && upstream=""

    # ── No upstream: work out which of three situations this is ─────
    if [[ -z "$upstream" ]]; then
        local remotes rem
        remotes=$(git remote 2>/dev/null)

        if [[ -z "$remotes" ]]; then
            echo -e "${YELLOW}⚠️  No remote is configured for this repository.${RESET}"
            echo -e "   Suggested: ${CYAN}git remote add origin <url>${RESET}, then ${CYAN}git push -u origin ${branch}${RESET}"
            return 0
        fi

        # Prefer 'origin'; otherwise the first remote listed
        if printf '%s\n' "$remotes" | grep -qx 'origin'; then
            rem="origin"
        else
            rem=$(printf '%s\n' "$remotes" | head -n 1)
        fi

        echo -e "${YELLOW}⚠️  No remote tracking branch configured for '${branch}'.${RESET}"
        if ! git rev-parse --verify --quiet HEAD >/dev/null 2>&1; then
            echo -e "   No commits yet. Suggested: ${CYAN}gq${RESET} or ${CYAN}gqa${RESET}, then ${CYAN}git push -u ${rem} ${branch}${RESET}"
        elif git show-ref --verify --quiet "refs/remotes/${rem}/${branch}"; then
            echo -e "   '${rem}/${branch}' already exists. Suggested: ${CYAN}git branch --set-upstream-to=${rem}/${branch}${RESET}"
        else
            echo -e "   Suggested: ${CYAN}git push -u ${rem} ${branch}${RESET}"
        fi
        return 0
    fi

    # Resolve remote + branch from config (robust for slashes in names);
    # fall back to splitting the upstream string.
    remote=$(git config "branch.${branch}.remote" 2>/dev/null)
    merge_ref=$(git config "branch.${branch}.merge" 2>/dev/null)
    remote_branch="${merge_ref#refs/heads/}"
    if [[ -z "$remote" || -z "$remote_branch" ]]; then
        remote="${upstream%%/*}"
        remote_branch="${upstream#*/}"
    fi

    # ── Fetch (skipped when the upstream is just another local branch) ──
    # Fails fast instead of hanging: no credential prompts, 10s SSH connect
    # timeout, and HTTP aborts if the transfer crawls for 15s.
    if [[ "$remote" != "." ]]; then
        if [[ -n "${GIT_SSH_COMMAND:-}" ]]; then
            fetch_out=$(GIT_TERMINAL_PROMPT=0 \
                git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 \
                fetch --quiet --no-tags "$remote" "$remote_branch" </dev/null 2>&1)
            fetch_rc=$?
        else
            fetch_out=$(GIT_TERMINAL_PROMPT=0 \
                GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10" \
                git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 \
                fetch --quiet --no-tags "$remote" "$remote_branch" </dev/null 2>&1)
            fetch_rc=$?
        fi

        if (( fetch_rc == 0 )); then
            touch "$(_inspire_fetch_marker "$upstream")" 2>/dev/null
        else
            fetch_kind=$(_inspire_gf_classify_fetch_error "$fetch_out")
            case "$fetch_kind" in
                gone)
                    echo -e "${YELLOW}⚠️  Upstream branch '${upstream}' no longer exists on '${remote}' (deleted after a merge?).${RESET}"
                    echo -e "   Suggested: ${CYAN}git push -u ${remote} ${branch}${RESET} to recreate it, or ${CYAN}git branch --unset-upstream${RESET} to stop tracking it"
                    return 0
                    ;;
                auth)
                    echo -e "${YELLOW}⚠️  Could not authenticate with '${remote}' (or the repository was not found); showing last known state of ${upstream}.${RESET}"
                    echo -e "   Check your credentials / SSH agent, then run ${CYAN}gf${RESET} again."
                    ;;
                network)
                    echo -e "${YELLOW}⚠️  Could not reach remote '${remote}'; showing last known state of ${upstream}.${RESET}"
                    ;;
                *)
                    echo -e "${YELLOW}⚠️  Fetch from '${remote}' failed; showing last known state of ${upstream}.${RESET}"
                    echo -e "   ${fetch_out%%$'\n'*}"
                    ;;
            esac
            stale=1
        fi
    fi

    counts=$(git rev-list --left-right --count "HEAD...$upstream" 2>/dev/null)
    if [[ -z "$counts" ]]; then
        echo -e "${YELLOW}⚠️  No local copy of '${upstream}' yet; reconnect and run ${CYAN}gf${YELLOW} again.${RESET}"
        return 0
    fi
    read -r ahead behind <<< "$counts"

    [[ -n "$(git status --porcelain 2>/dev/null)" ]] && dirty=1

    # ── Report ──────────────────────────────────────────────────────
    if (( ahead == 0 && behind == 0 )); then
        if (( stale == 1 )); then
            echo -e "${GREEN}✅ Up to date with ${upstream} as of the last fetch.${RESET}"
        else
            echo -e "${GREEN}✅ Up to date with ${upstream}.${RESET}"
        fi

    elif (( behind > 0 && ahead == 0 )); then
        echo -e "${YELLOW}⬇️  Your branch is ${behind} commit(s) behind ${upstream}.${RESET}"
        echo -e "   Incoming:"
        _inspire_gf_commits "HEAD..${upstream}" "$behind"
        local incoming_files dirty_files overlap
        if (( dirty == 1 )); then
            incoming_files=$(git -C "$top" diff --name-only HEAD "$upstream" 2>/dev/null)
            dirty_files=$( { git -C "$top" diff --name-only HEAD; \
                             git -C "$top" ls-files --others --exclude-standard; } 2>/dev/null )
            overlap=$(_inspire_gf_overlap "$dirty_files" "$incoming_files")
        fi
        if [[ -n "$overlap" ]]; then
            echo -e "   ${YELLOW}Your uncommitted changes overlap incoming changes in $(_inspire_gf_join "$overlap" 3).${RESET}"
            echo -e "   Suggested: ${CYAN}git pull --autostash${RESET} (or commit first with ${CYAN}gq${RESET} / ${CYAN}gqa${RESET})"
        else
            echo -e "   Suggested: ${CYAN}git pull${RESET}"
        fi

    elif (( ahead > 0 && behind == 0 )); then
        echo -e "${CYAN}⬆️  Your branch is ${ahead} commit(s) ahead of ${upstream}.${RESET}"
        echo -e "   Outgoing:"
        _inspire_gf_commits "${upstream}..HEAD" "$ahead"
        if (( dirty == 1 )); then
            echo -e "   Suggested: ${CYAN}gq${RESET} / ${CYAN}gqa${RESET} (commit & push uncommitted changes), or ${CYAN}git push${RESET}"
        else
            echo -e "   Suggested: ${CYAN}git push${RESET}"
        fi

    else
        echo -e "${YELLOW}🔀 Your branch has diverged from ${upstream} (${ahead} ahead, ${behind} behind).${RESET}"
        echo -e "   Incoming:"
        _inspire_gf_commits "HEAD..${upstream}" "$behind"
        echo -e "   Outgoing:"
        _inspire_gf_commits "${upstream}..HEAD" "$ahead"

        # Merge preview: Git 2.38+ can simulate the merge without touching
        # your working tree. Older Git falls back to "did both sides edit
        # the same files?".
        local mt_out mt_rc mb local_files remote_files overlap_files
        mt_out=$(git merge-tree --write-tree --name-only --no-messages HEAD "$upstream" 2>/dev/null)
        mt_rc=$?
        if (( mt_rc == 0 )); then
            echo -e "   ${GREEN}Merge preview: no conflicts expected.${RESET}"
        elif (( mt_rc == 1 )); then
            overlap_files=$(printf '%s\n' "$mt_out" | sed -E '1{/^[0-9a-f]{40,64}$/d;};/^$/d')
            echo -e "   ${YELLOW}Merge preview: conflicts expected in $(_inspire_gf_join "$overlap_files" 4).${RESET}"
        else
            mb=$(git merge-base HEAD "$upstream" 2>/dev/null)
            if [[ -n "$mb" ]]; then
                local_files=$(git -C "$top" diff --name-only "$mb" HEAD 2>/dev/null)
                remote_files=$(git -C "$top" diff --name-only "$mb" "$upstream" 2>/dev/null)
                overlap_files=$(_inspire_gf_overlap "$local_files" "$remote_files")
                if [[ -z "$overlap_files" ]]; then
                    echo -e "   ${GREEN}No overlapping files — a merge or rebase should apply cleanly.${RESET}"
                else
                    echo -e "   ${YELLOW}Both sides changed $(_inspire_gf_join "$overlap_files" 4) (possible conflicts).${RESET}"
                fi
            fi
        fi

        if (( dirty == 1 )); then
            echo -e "   You have uncommitted changes. Suggested: commit first (${CYAN}gq${RESET} / ${CYAN}gqa${RESET}), or ${CYAN}git pull --rebase --autostash${RESET}"
        else
            echo -e "   Suggested: ${CYAN}git pull --rebase${RESET} (linear history) or ${CYAN}git pull --no-rebase${RESET} (merge)"
        fi
    fi
}


# ================================================================
#  gs — Pretty Git Status
# ================================================================
gs() {
    local do_fetch=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                echo -e ""
                echo -e "${BOLD}${BLUE}gs${RESET} — Pretty Git Status"
                echo -e "────────────────────────────────────────"
                echo -e "${BOLD}Usage:${RESET}"
                echo -e "   gs [-f|--fetch]"
                echo -e ""
                echo -e "${BOLD}Description:${RESET}"
                echo -e "   Displays the current branch and a concise git status."
                echo -e "   Runs locally by default for instant output and refreshes"
                echo -e "   upstream in the background (TTL: ${INSPIRE_FETCH_TTL:-300}s)."
                echo -e ""
                echo -e "${BOLD}Options:${RESET}"
                echo -e "   ${CYAN}-f, --fetch${RESET}  Fetch upstream and report sync status before printing status."
                echo -e "   ${CYAN}-h, --help${RESET}   Show this help message and exit."
                echo -e ""
                echo -e "${BOLD}Examples:${RESET}"
                echo -e "   ${GREEN}gs${RESET}            # Show local status (instant)"
                echo -e "   ${GREEN}gs -f${RESET}         # Fetch upstream, then show status"
                echo -e ""
                return 0
                ;;
            -f|--fetch)
                do_fetch=1
                shift
                ;;
            *)
                echo -e "${RED}❌ Unknown option: $1${RESET}"
                echo -e "   Run ${CYAN}gs --help${RESET} for usage."
                return 1
                ;;
        esac
    done

    _inspire_require_repo || return 0
    if (( do_fetch == 1 )); then
        gf
    else
        _inspire_sync_status
    fi

    local branch status_out
    branch=$(git branch --show-current 2>/dev/null)

    if [[ -z "$branch" ]]; then
        branch="(detached HEAD @ $(git rev-parse --short HEAD 2>/dev/null))"
    fi

    echo -e "${BLUE}📂 Branch:${RESET} ${BOLD}${branch}${RESET}"
    echo "────────────────────────────────────────"

    status_out=$(git -c color.status=always status -s)
    if [[ -z "$status_out" ]]; then
        echo -e "${GREEN}✅ Working tree clean.${RESET}"
    else
        echo "$status_out"
    fi
}


_inspire_print_commit_types() {
    echo -e "${BOLD}Commit Types:${RESET}"
    echo -e "   ${CYAN}feat${RESET}      A new feature"
    echo -e "   ${CYAN}fix${RESET}       A bug fix"
    echo -e "   ${CYAN}docs${RESET}      Documentation changes only"
    echo -e "   ${CYAN}style${RESET}     Formatting, whitespace (no logic change)"
    echo -e "   ${CYAN}refactor${RESET}  Code restructuring (no feature/fix)"
    echo -e "   ${CYAN}test${RESET}      Adding or updating tests"
    echo -e "   ${CYAN}chore${RESET}     Build process, tooling, maintenance"
    echo -e "   ${CYAN}perf${RESET}      Performance improvements"
    echo -e "   ${CYAN}build${RESET}     Build system or dependency changes"
    echo -e "   ${CYAN}ci${RESET}        CI/CD configuration changes"
    echo -e "   ${CYAN}revert${RESET}    Reverting a previous commit"
}

# ================================================================
#  gq — Manual Quick Commit  (conventional commit + validation)
#
#  Usage: gq [options] [pathspec ...] "feat: add login form"
# ================================================================
gq() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        echo -e ""
        echo -e "${BOLD}${BLUE}gq${RESET} — Manual Quick Commit"
        echo -e "────────────────────────────────────────"
        echo -e "${BOLD}Usage:${RESET}"
        echo -e "   gq [options] [path ...] \"<type>: <description>\""
        echo -e "   gq [options] \"<type>: <description>\" [path ...]"
        echo -e ""
        echo -e "${BOLD}Description:${RESET}"
        echo -e "   Stages the given files or directories (or all changes if no paths"
        echo -e "   are given), validates a conventional commit message, commits, and"
        echo -e "   pushes to the current branch's remote."
        echo -e ""
        echo -e "${BOLD}Options:${RESET}"
        echo -e "   ${CYAN}-f, --force${RESET}  Skip commit message validation; use any message or default (\"chore: forced commit\")."
        echo -e "   ${CYAN}-h, --help${RESET}   Show this help message and exit."
        echo -e ""
        _inspire_print_commit_types
        echo -e ""
        echo -e "${BOLD}Validation Rules:${RESET}"
        echo -e "   • Must match pattern:  ${YELLOW}<type>: <description>${RESET}"
        echo -e "   • Description must be at least 10 characters"
        echo -e "   • Vague single-word descriptions are rejected"
        echo -e "     (e.g. update, changes, fix, minor, misc, wip, temp)"
        echo -e ""
        echo -e "${BOLD}Examples:${RESET}"
        echo -e "   ${GREEN}gq \"feat: add user login form with validation\"${RESET}"
        echo -e "   ${GREEN}gq src/app.sh README.md \"fix: resolve null pointer in auth middleware\"${RESET}"
        echo -e "   ${GREEN}gq \"docs: update README with setup instructions\" README.md${RESET}"
        echo -e "   ${GREEN}gq \"chore: update dependencies to latest versions\"${RESET}"
        echo -e "   ${GREEN}gq -f \"quick save before switching branches\"${RESET}"
        echo -e "   ${GREEN}gq -f${RESET}"
        echo -e ""
        return 0
    fi

    _inspire_require_repo || return 0

    local msg="" content arg git_output
    local force=false
    local -a paths=()
    local -a other_args=()
    # Accept -f/--force, paths, and the message in any order.
    for arg in "$@"; do
        if [[ "$arg" == "-f" || "$arg" == "--force" ]]; then
            force=true
        elif [[ "$arg" =~ ^(feat|fix|docs|style|refactor|test|chore|perf|build|ci|revert):\  ]]; then
            if [[ -n "$msg" ]]; then
                echo -e "${RED}❌ Provide exactly one commit message.${RESET}"
                return 1
            fi
            msg="$arg"
        else
            other_args+=("$arg")
        fi
    done

    if [[ "$force" == true ]]; then
        for arg in "${other_args[@]}"; do
            if [[ -z "$arg" ]]; then
                echo -e "${RED}❌ Commit message cannot be empty.${RESET}"
                return 1
            elif [[ -e "$arg" ]] || [[ -n "$(git status --porcelain -- "$arg" 2>/dev/null)" ]] || git ls-files --error-unmatch -- "$arg" >/dev/null 2>&1; then
                paths+=("$arg")
            else
                if [[ -n "$msg" ]]; then
                    echo -e "${RED}❌ Provide exactly one commit message.${RESET}"
                    return 1
                fi
                msg="$arg"
            fi
        done
    else
        paths=("${other_args[@]}")
    fi

    local -a commit_paths=()
    if [[ ${#paths[@]} -eq 0 ]]; then
        commit_paths=(.)
    else
        commit_paths=("${paths[@]}")
    fi

    if [[ -z "$(git status --porcelain -- "${commit_paths[@]}" 2>/dev/null)" ]]; then
        if [[ ${#paths[@]} -gt 0 ]]; then
            echo -e "${YELLOW}⚠️  No changes to commit for the requested path(s). They may already be committed.${RESET}"
        else
            echo -e "${YELLOW}⚠️  Nothing to commit — working tree clean.${RESET}"
        fi
        _inspire_check_ahead_notice
        return 0
    fi

    if [[ -z "$msg" ]]; then
        if [[ "$force" == true ]]; then
            msg="chore: forced commit"
        elif [[ $# -eq 0 ]]; then
            echo -e "${YELLOW}⚠️  Commit message required.${RESET}"
            echo '   Usage: gq [path ...] "type: meaningful message"'
            return 1
        else
            echo -e "${RED}❌ Invalid commit type.${RESET}"
            echo "   Use one of: feat, fix, docs, style, refactor, test, chore, perf, build, ci, revert"
            echo "   Example:    feat: add login form"
            return 1
        fi
    fi

    if [[ "$force" != true ]]; then
        # ── Validation 2: minimum description length ─────────────────
        content=$(printf '%s\n' "$msg" | cut -d':' -f2- | xargs)

        if [[ ${#content} -lt 10 ]]; then
            echo -e "${RED}❌ Message too short (min 10 chars after the type prefix).${RESET}"
            return 1
        fi

        # ── Validation 3: reject single-word vague descriptions ──────
        if printf '%s\n' "$content" | grep -qiE "^(update|changes|fix|minor|misc|stuff|wip|temp|test|cleanup)$"; then
            echo -e "${RED}❌ Vague commit message — be specific about what changed.${RESET}"
            return 1
        fi
    fi

    local branch
    branch=$(git branch --show-current)
    if [[ -z "$branch" ]]; then
        echo -e "${YELLOW}⚠️  Detached HEAD — cannot push.${RESET}"
        return 1
    fi

    local hash_old
    hash_old=$(git rev-parse --short HEAD 2>/dev/null || echo "none")

    echo -e "${GREEN}✅ Quick commit — staging and pushing to ${BOLD}$branch${RESET}."
    echo -e "   ${CYAN}↳${RESET} $msg"

    if ! git_output=$(git add -- "${commit_paths[@]}" 2>&1); then
        echo -e "${RED}❌ Couldn't stage those path(s). Check the spelling and try again.${RESET}"
        if [[ -n "$git_output" ]]; then
            while IFS= read -r arg; do
                echo -e "   ${RED}${arg}${RESET}"
            done <<< "$git_output"
        fi
        return 1
    fi

    # Limit the commit to these pathspecs so unrelated staged files are untouched.
    if ! git_output=$(git commit -m "$msg" --only -- "${commit_paths[@]}" 2>&1); then
        echo -e "${RED}❌ Commit failed.${RESET}"
        if [[ -n "$git_output" ]]; then
            while IFS= read -r arg; do
                echo -e "   ${RED}${arg}${RESET}"
            done <<< "$git_output"
        fi
        return 1
    fi

    git push -u origin "$branch" || { echo -e "${RED}❌ Push failed.${RESET}"; return 1; }

    local hash_new
    hash_new=$(git rev-parse --short HEAD)
    echo -e "${GREEN}🚀 Pushed to ${BOLD}$branch${RESET}"
    echo -e "   ${CYAN}↳${RESET} HEAD moved from ${BOLD}$hash_old${RESET} to ${BOLD}$hash_new${RESET}"
}


# ================================================================
#  _inspire_check_ahead_notice — Hint to run gp if commits are ahead
# ================================================================
_inspire_check_ahead_notice() {
    local ahead
    ahead=$(git rev-list --count @{u}..HEAD 2>/dev/null || echo 0)
    if [[ "$ahead" -gt 0 ]]; then
        echo -e "${CYAN}⬆️  You have ${ahead} unpushed commit(s) ready to push.${RESET}"
        echo -e "   Run ${CYAN}gp${RESET} to push them."
    fi
}


# ================================================================
#  gp — Pretty Git Push
# ================================================================
gp() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        echo -e ""
        echo -e "${BOLD}${BLUE}gp${RESET} — Pretty Git Push"
        echo -e "────────────────────────────────────────"
        echo -e "${BOLD}Usage:${RESET}"
        echo -e "   gp"
        echo -e ""
        echo -e "${BOLD}Description:${RESET}"
        echo -e "   Pushes the current branch to origin with a clean status message."
        echo -e ""
        echo -e "${BOLD}Options:${RESET}"
        echo -e "   ${CYAN}-h, --help${RESET}   Show this help message and exit."
        echo -e ""
        return 0
    fi

    _inspire_require_repo || return 0

    local branch
    branch=$(git branch --show-current 2>/dev/null)
    if [[ -z "$branch" ]]; then
        echo -e "${YELLOW}⚠️  Detached HEAD — cannot push.${RESET}"
        return 1
    fi

    if ! git remote get-url origin > /dev/null 2>&1; then
        echo -e "${YELLOW}⚠️  No remote 'origin' found — cannot push.${RESET}"
        echo -e "   Add one with: ${CYAN}git remote add origin <url>${RESET}"
        return 1
    fi

    git push -u origin "$branch" || { echo -e "${RED}❌ Push failed.${RESET}"; return 1; }
    echo -e "${GREEN}🚀 Pushed to ${BOLD}$branch${RESET}"
}


# ================================================================
#  gc — Stage selected paths and commit locally (no push)
#
#  Usage: gc [pathspec ...] "feat: add login form"
# ================================================================
gc() {
    if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
        echo -e ""
        echo -e "${BOLD}${BLUE}gc${RESET} — Stage and Commit (Local)"
        echo -e "────────────────────────────────────────"
        echo -e "${BOLD}Usage:${RESET}"
        echo -e "   gc [options] [path ...] \"<type>: <description>\""
        echo -e "   gc [options] \"<type>: <description>\" [path ...]"
        echo -e ""
        echo -e "${BOLD}Options:${RESET}"
        echo -e "   ${CYAN}-f, --force${RESET}  Commit with a default message (\"chore: forced commit\") if none is given."
        echo -e "   ${CYAN}-h, --help${RESET}   Show this help message and exit."
        echo -e ""
        echo -e "${BOLD}Description:${RESET}"
        echo -e "   Stages the given files or directories and commits locally."
        echo -e "   If no paths are given, stages all changes with git add ."
        echo -e "   Unlike gq, gc does not push."
        echo -e ""
        _inspire_print_commit_types
        echo -e ""
        echo -e "${BOLD}Validation Rules:${RESET}"
        echo -e "   • Must match pattern:  ${YELLOW}<type>: <description>${RESET}"
        echo -e "   • Description must be at least 10 characters"
        echo -e "   • Vague single-word descriptions are rejected"
        echo -e "     (e.g. update, changes, fix, minor, misc, wip, temp)"
        echo -e ""
        echo -e "${BOLD}Examples:${RESET}"
        echo -e "   ${GREEN}gc \"feat: add login form\"${RESET}"
        echo -e "   ${GREEN}gc src/app.sh README.md \"fix: handle empty response body\"${RESET}"
        echo -e "   ${GREEN}gc . \"docs: explain setup steps clearly\"${RESET}"
        echo -e ""
        return 0
    fi

    if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo -e "${RED}❌ Not inside a git repository.${RESET}"
        return 1
    fi
    local msg="" content arg git_output commit_id
    local force=false
    local -a paths=()
    # Accept the message first or last; locate it by its conventional prefix.
    for arg in "$@"; do
        if [[ "$arg" == "-f" || "$arg" == "--force" ]]; then
            force=true
        elif [[ "$arg" =~ ^(feat|fix|docs|style|refactor|test|chore|perf|build|ci|revert):\  ]]; then
            if [[ -n "$msg" ]]; then
                echo -e "${RED}❌ Provide exactly one commit message.${RESET}"
                return 1
            fi
            msg="$arg"
        else
            paths+=("$arg")
        fi
    done

    local -a commit_paths=()
    if [[ ${#paths[@]} -eq 0 ]]; then
        commit_paths=(.)
    else
        commit_paths=("${paths[@]}")
    fi

    if [[ -z "$(git status --porcelain -- "${commit_paths[@]}" 2>/dev/null)" ]]; then
        if [[ ${#paths[@]} -gt 0 ]]; then
            echo -e "${YELLOW}⚠️  No changes to commit for the requested path(s). They may already be committed.${RESET}"
        else
            echo -e "${YELLOW}⚠️  Nothing to commit — working tree clean.${RESET}"
        fi
        _inspire_check_ahead_notice
        return 0
    fi

    if [[ -z "$msg" ]]; then
        if [[ "$force" == true ]]; then
            msg="chore: forced commit"
        elif [[ $# -eq 0 ]]; then
            echo -e "${YELLOW}⚠️  Commit message required.${RESET}"
            echo '   Usage: gc [path ...] "type: meaningful message"'
            return 1
        else
            echo -e "${RED}❌ Invalid commit type.${RESET}"
            echo "   Use one of: feat, fix, docs, style, refactor, test, chore, perf, build, ci, revert"
            echo "   Example:    feat: add login form"
            return 1
        fi
    fi

    if [[ "$force" != true ]]; then
        content=$(printf '%s\n' "$msg" | cut -d':' -f2- | xargs)
        if [[ ${#content} -lt 10 ]]; then
            echo -e "${RED}❌ Message too short (min 10 chars after the type prefix).${RESET}"
            return 1
        fi
        if printf '%s\n' "$content" | grep -qiE "^(update|changes|fix|minor|misc|stuff|wip|temp|test|cleanup)$"; then
            echo -e "${RED}❌ Vague commit message — be specific about what changed.${RESET}"
            return 1
        fi
    fi

    if git_output=$(git add -- "${commit_paths[@]}" 2>&1); then
        :
    else
        echo -e "${RED}❌ Couldn't stage those path(s). Check the spelling and try again.${RESET}"
        if [[ -n "$git_output" ]]; then
            while IFS= read -r arg; do
                echo -e "   ${RED}${arg}${RESET}"
            done <<< "$git_output"
        fi
        return 1
    fi
    

    # Limit the commit to these pathspecs so unrelated staged files are untouched.
    if git_output=$(git commit -m "$msg" --only -- "${commit_paths[@]}" 2>&1); then
        commit_id=$(git rev-parse --short HEAD 2>/dev/null)
        echo -e "${GREEN}✅ Commit created${RESET} ${CYAN}${commit_id}${RESET}"
        echo -e "   ${BOLD}${msg}${RESET}"
    else
        echo -e "${RED}❌ Git couldn't create the commit.${RESET}"
        if [[ -n "$git_output" ]]; then
            while IFS= read -r arg; do
                echo -e "   ${RED}${arg}${RESET}"
            done <<< "$git_output"
        fi
        return 1
    fi
}


# ================================================================
#  gqa — Smart Automated Commit
#
#  Fire-and-forget by default. Narrates every action in color.
#  Only asks for input when a split decision genuinely matters.
#  Never asks for commit message confirmation.
#
#  Usage:
#    gqa                → smart mode (auto or interactive based on complexity)
#    gqa -f             → force mode (bypasses ALL safety checks, pushes instantly)
#    gqa [-n|--dry-run] → dry-run mode (shows what would happen, no git writes)
#    gqa [-h|--help]    → show this help message
#
#  Requires: bash 4+, plus _inspire_require_repo and the color variables
#  (RED GREEN YELLOW BLUE CYAN BOLD RESET) from the rest of the toolkit.
#
#  Design note: the private _gqa_* helpers below share state with gqa()
#  through bash's dynamic scoping (status_of, root, DRY_RUN, ...). They are
#  only meant to be called from gqa().
# ================================================================


# ── git wrapper: always operate from the repo root ───────────────
# `git status --porcelain` reports paths relative to the repo ROOT, but
# plain `git add` resolves them relative to the CURRENT directory. Running
# everything through -C "$root" makes gqa behave the same from any subfolder.
_gqa_git() { git -C "$root" "$@"; }

_gqa_note() { printf '   %b↳%b %s\n' "$CYAN" "$RESET" "$1"; }
_gqa_dry()  { printf '   %b[dry-run]%b %s\n' "$CYAN" "$RESET" "$1"; }


# ── File category ────────────────────────────────────────────────
# Sets REPLY to: ci | test | build | docs | config | generated | asset | source
# Order matters: the first matching rule wins (e.g. requirements.txt is
# "build", not "docs", even though it ends in .txt).
_gqa_file_category() {
    local p="${1,,}" base
    base="${p##*/}"

    case "$p" in
        .github/workflows/*|.circleci/*|.gitlab-ci.yml|*/.gitlab-ci.yml)
            REPLY="ci"; return ;;
    esac
    case "$base" in
        jenkinsfile|.travis.yml|azure-pipelines.yml|bitbucket-pipelines.yml)
            REPLY="ci"; return ;;
    esac

    case "$p" in
        test/*|tests/*|*/test/*|*/tests/*|__tests__/*|*/__tests__/*|spec/*|*/spec/*|*/__mocks__/*)
            REPLY="test"; return ;;
    esac
    case "$base" in
        test_*|*_test.*|*.test.*|*.spec.*|*_spec.*|conftest.py)
            REPLY="test"; return ;;
    esac

    case "$base" in
        dockerfile*|*.dockerfile|docker-compose*.yml|docker-compose*.yaml|.dockerignore) REPLY="build"; return ;;
        makefile|cmakelists.txt|setup.py|setup.cfg|pyproject.toml|environment.yml)        REPLY="build"; return ;;
        requirements*.txt|pipfile|pipfile.lock|poetry.lock)                               REPLY="build"; return ;;
        package.json|package-lock.json|yarn.lock|pnpm-lock.yaml|tsconfig*.json)           REPLY="build"; return ;;
        cargo.toml|cargo.lock|go.mod|go.sum|pom.xml|build.gradle|build.gradle.kts)        REPLY="build"; return ;;
        gemfile|gemfile.lock|composer.json|composer.lock|*.csproj|*.lock)                 REPLY="build"; return ;;
        webpack.config.*|vite.config.*|rollup.config.*|babel.config.*|.babelrc)           REPLY="build"; return ;;
    esac

    case "$p" in
        docs/*|doc/*|*/docs/*|*/doc/*) REPLY="docs"; return ;;
    esac
    case "$base" in
        *.md|*.markdown|*.rst|*.adoc|*.txt|*.pdf|*.doc|*.docx|*.ppt|*.pptx|*.odt|*.epub) REPLY="docs"; return ;;
        license|license.*|copying|authors|changelog*|readme*)                           REPLY="docs"; return ;;
    esac

    case "$p" in
        .vscode/*|*/.vscode/*|.idea/*|*/.idea/*) REPLY="config"; return ;;
        __pycache__/*|*/__pycache__/*)           REPLY="generated"; return ;;
    esac
    case "$base" in
        .gitignore|.gitattributes|.editorconfig|.env*|.prettierrc*|.eslintrc*) REPLY="config"; return ;;
        *.cfg|*.ini|*.toml|*.json|*.yaml|*.yml|*.conf)                         REPLY="config"; return ;;
        *.pyc|.ds_store|*.log)                                                 REPLY="generated"; return ;;
        *.png|*.jpg|*.jpeg|*.gif|*.svg|*.ico|*.webp|*.bmp|*.mp3|*.mp4|*.mov|*.wav) REPLY="asset"; return ;;
        *.woff|*.woff2|*.ttf|*.otf|*.csv|*.xls|*.xlsx|*.zip|*.tar|*.gz|*.parquet|*.pkl|*.h5) REPLY="asset"; return ;;
    esac

    REPLY="source"
}


# ── File complexity ──────────────────────────────────────────────
# Sets REPLY to: low | medium | high
#   low    → docs, assets, generated files, shell scripts, dotfiles
#   medium → structured config, build manifests, CI pipelines
#   high   → source code and tests (needs an accurate commit message)
# $1 = path, $2 = category (from _gqa_file_category)
_gqa_file_complexity() {
    local base="${1##*/}"
    base="${base,,}"
    case "$base" in
        *.md|*.markdown|*.rst|*.adoc|*.txt|*.sh|*.bash|*.lock|*.sum|*.pyc) REPLY="low";    return ;;
        .gitignore|.gitattributes|.editorconfig|.env*|*.cfg|*.ini)         REPLY="low";    return ;;
        *.json|*.yaml|*.yml|*.toml)                                        REPLY="medium"; return ;;
    esac
    case "$2" in
        docs|asset|generated) REPLY="low" ;;
        ci|build|config)      REPLY="medium" ;;
        *)                    REPLY="high" ;;
    esac
}


# Sets REPLY to the lowercase extension of the FILE NAME ("" if none).
# Works on the basename so "dir.v2/Makefile" and ".gitignore" are handled.
_gqa_ext_of() {
    local base="${1##*/}"
    REPLY=""
    [[ "$base" == *.* ]] || return 0
    [[ "$base" == .* && "${base#.}" != *.* ]] && return 0
    REPLY="${base##*.}"
    REPLY="${REPLY,,}"
}


# Sets REPLY to e.g. "added + modified" for a newline-delimited path list.
_gqa_summarize_ops() {
    local a=0 m=0 d=0 r=0 f
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        case "${status_of[$f]:-M}" in
            A) (( ++a )) ;; M) (( ++m )) ;; D) (( ++d )) ;; R) (( ++r )) ;;
        esac
    done <<< "$1"
    REPLY=""
    (( a > 0 )) && REPLY="added"
    (( m > 0 )) && REPLY="${REPLY:+$REPLY + }modified"
    (( d > 0 )) && REPLY="${REPLY:+$REPLY + }removed"
    (( r > 0 )) && REPLY="${REPLY:+$REPLY + }renamed"
    return 0
}


# ── Conventional-commit type inference ───────────────────────────
# Sets REPLY to: feat | fix | refactor | docs | test | ci | build | chore | perf
#
# Reads these from the caller (_gqa_build_msg):
#   cat_n[<category>]   file count per category
#   src_a/m/d/r         source-code files added/modified/deleted/renamed
#   adds / dels         lines added / deleted across modified source files
#   branch              current branch name
#
# Rules:
#   1. Any source file present → the SOURCE changes decide the type:
#        • branch named feat/… fix/… docs/… etc.   → that type
#        • only new files                          → feat
#        • only deleted files                      → chore
#        • only renames                            → refactor
#        • new files + edits                       → feat
#        • edits only, judged by changed lines:
#            ≥70% deletions                        → refactor
#            ≥75% additions and ≥10 lines added    → feat
#            otherwise                             → fix
#   2. No source files → the dominant non-source category decides:
#        docs→docs  test→test  ci→ci  build→build  (config/asset/generated)→chore
#      Ties go to build > ci > test > docs > config > asset > generated.
_gqa_infer_type() {
    local b="${branch,,}" hint="" c n best="" best_n=0

    if (( ${cat_n[source]:-0} > 0 )); then
        if [[ "$b" == */* ]]; then
            case "${b%%/*}" in
                feat|feature)      hint="feat" ;;
                fix|bugfix|hotfix) hint="fix" ;;
                docs|doc)          hint="docs" ;;
                refactor)          hint="refactor" ;;
                perf)              hint="perf" ;;
                test|tests)        hint="test" ;;
                chore)             hint="chore" ;;
            esac
        fi

        if   [[ -n "$hint" ]]; then
            REPLY="$hint"
        elif (( src_a > 0 && src_m == 0 && src_d == 0 && src_r == 0 )); then
            REPLY="feat"
        elif (( src_d > 0 && src_a == 0 && src_m == 0 && src_r == 0 )); then
            REPLY="chore"
        elif (( src_r > 0 && src_a == 0 && src_m == 0 && src_d == 0 )); then
            REPLY="refactor"
        elif (( src_a > 0 )); then
            REPLY="feat"
        else
            local total=$(( adds + dels ))
            if   (( total == 0 )); then                                   REPLY="chore"
            elif (( dels * 100 >= total * 70 )); then                     REPLY="refactor"
            elif (( adds * 100 >= total * 75 && adds >= 10 )); then       REPLY="feat"
            else                                                          REPLY="fix"
            fi
        fi
        return 0
    fi

    for c in build ci test docs config asset generated; do
        n="${cat_n[$c]:-0}"
        if (( n > best_n )); then best="$c"; best_n="$n"; fi
    done
    case "$best" in
        build|ci|test|docs) REPLY="$best" ;;
        *)                  REPLY="chore" ;;
    esac
}


# ── Commit subject builder ───────────────────────────────────────
# Prints:  <type>: <verb> <what> [in/to/from <module>/] [(hints)] <tag>
#
# Args: $1 module ("" for none/root/multi-module)
#       $2 tag    ([gqa] | [split:gqa] | [force:gqa])
#       $3 newline-delimited list of paths in this commit
#
# The "what" adapts to the size of the change:
#   1 file   → its path          docs: update newfile.md [gqa]
#   2-3 files→ their names       test: add test_a.py, test_b.py in tests/ [gqa]
#   4+ files → count + types     docs: add 15 pdf/pptx files to Deep Learning/ (U3-4 CNN, U5 GANS) [gqa]
# Subjects are kept to ~72 chars where possible.
_gqa_build_msg() {
    local module="$1" tag="${2:-[gqa]}" filelist="$3"
    local -a files=()
    local -A cat_n=() base_seen=() seen_exts=() seen_dirs=()
    local added=0 modified=0 deleted=0 renamed=0
    local src_a=0 src_m=0 src_d=0 src_r=0 adds=0 dels=0
    local f sc category

    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        files+=("$f")
        sc="${status_of[$f]:-M}"
        case "$sc" in
            A) (( ++added )) ;;    M) (( ++modified )) ;;
            D) (( ++deleted )) ;;  R) (( ++renamed )) ;;
        esac

        _gqa_file_category "$f"
        category="$REPLY"
        cat_n["$category"]=$(( ${cat_n[$category]:-0} + 1 ))

        if [[ "$category" == "source" ]]; then
            case "$sc" in
                A) (( ++src_a )) ;;
                D) (( ++src_d )) ;;
                R) (( ++src_r )) ;;
                M) (( ++src_m ))
                   adds=$(( adds + ${num_add[$f]:-0} ))
                   dels=$(( dels + ${num_del[$f]:-0} )) ;;
            esac
        fi
    done <<< "$filelist"

    local count=$(( added + modified + deleted + renamed ))
    if (( count == 0 )); then
        echo "chore: update files ${tag}"
        return 0
    fi

    # Verb: driven by the dominant operation
    local verb prep
    if   (( added    > 0 && modified + deleted + renamed == 0 )); then verb="add";        prep="to"
    elif (( deleted  > 0 && added + modified + renamed   == 0 )); then verb="remove";     prep="from"
    elif (( modified > 0 && added + deleted + renamed    == 0 )); then verb="update";     prep="in"
    elif (( renamed  > 0 && added + modified + deleted   == 0 )); then verb="rename";     prep="in"
    elif (( deleted == 0 && renamed == 0 ));                       then verb="update";     prep="in"   # adds + edits
    else                                                                verb="reorganize"; prep="in"
    fi

    _gqa_infer_type
    local ctype="$REPLY"

    local prefix="${ctype}: ${verb} " suffix=" ${tag}"
    local path_part="" msg="" obj="" max=72
    [[ -n "$module" ]] && path_part=" ${prep} ${module}/"

    if (( count == 1 )); then
        f="${files[0]}"
        if [[ "${status_of[$f]:-}" == "R" && -n "${rename_old[$f]:-}" ]]; then
            obj="${rename_old[$f]} -> ${f}"
        else
            obj="$f"
        fi
        msg="${prefix}${obj}${suffix}"
        if (( ${#msg} > max )); then
            # Path too long: fall back to the file name plus its folder
            if [[ "${status_of[$f]:-}" == "R" && -n "${rename_old[$f]:-}" ]]; then
                obj="${rename_old[$f]##*/} -> ${f##*/}"
            else
                obj="${f##*/}"
            fi
            msg="${prefix}${obj}${path_part}${suffix}"
        fi

    elif (( count <= 3 )); then
        local dup=0 names="" b
        for f in "${files[@]}"; do
            b="${f##*/}"
            [[ -n "${base_seen[$b]+x}" ]] && dup=1
            base_seen["$b"]=1
        done
        for f in "${files[@]}"; do
            if (( dup )); then b="$f"; else b="${f##*/}"; fi
            names="${names:+$names, }$b"
        done
        (( dup )) && path_part=""
        msg="${prefix}${names}${path_part}${suffix}"
        (( ${#msg} > max )) && msg=""
    fi

    if [[ -z "$msg" ]]; then
        # Count form: "<n> <ext/ext> files" + folder + sub-folder hints
        local ext ext_list="" ext_count=0
        for f in "${files[@]}"; do
            _gqa_ext_of "$f"
            ext="$REPLY"
            [[ -z "$ext" ]] && continue
            [[ -n "${seen_exts[$ext]+x}" ]] && continue
            seen_exts["$ext"]=1
            (( ++ext_count ))
            if   (( ext_count == 1 )); then ext_list="$ext"
            elif (( ext_count == 2 )); then ext_list="$ext_list/$ext"
            fi
        done
        (( ext_count > 2 )) && ext_list=""     # too mixed to name honestly

        local dir_hints="" dir_count=0 rel subdir hint
        for f in "${files[@]}"; do
            if [[ -n "$module" ]]; then
                rel="${f#"$module"/}"
                subdir="${rel%%/*}"
                [[ "$subdir" == "$rel" ]] && continue      # file sits directly in the module
            else
                subdir="${f%%/*}"
                [[ "$subdir" == "$f" ]] && continue        # root-level file
            fi
            [[ -n "${seen_dirs[$subdir]+x}" ]] && continue
            seen_dirs["$subdir"]=1
            (( ++dir_count ))
            hint="${subdir:0:15}"
            if   (( dir_count == 1 )); then dir_hints="$hint"
            elif (( dir_count == 2 )); then dir_hints="$dir_hints, $hint"
            fi
        done
        (( dir_count > 2 )) && dir_hints="$dir_hints, +$(( dir_count - 2 ))"

        local hint_part=""
        [[ -n "$dir_hints" ]] && hint_part=" ($dir_hints)"
        msg="${prefix}${count} ${ext_list:+$ext_list }files${path_part}${hint_part}${suffix}"
    fi

    echo "$msg"
}


# ── Staging / committing ─────────────────────────────────────────
# Stages exactly the listed paths (and, for renames, the old path too, so
# the deletion half of the rename lands in the same commit).
# --literal-pathspecs: names like "a[1].txt" or "*.md" are taken literally.
_gqa_stage_files() {
    local f old
    while IFS= read -r f; do
        [[ -z "$f" ]] && continue
        if (( DRY_RUN )); then
            _gqa_dry "would stage: $f"
            continue
        fi
        old="${rename_old[$f]:-}"
        if ! git -C "$root" --literal-pathspecs add -A -- "$f" ${old:+"$old"}; then
            printf '%b⚠️  Could not stage: %s (skipped)%b\n' "$YELLOW" "$f" "$RESET"
        fi
    done <<< "$1"
}

_gqa_do_commit() {
    local msg="$1"
    if (( DRY_RUN )); then
        _gqa_dry "would commit: $msg"
        commit_messages+=("$msg")
        return 0
    fi
    if _gqa_git diff --cached --quiet; then
        echo -e "${YELLOW}⚠️  Nothing staged for this commit — skipping.${RESET}"
        return 0
    fi
    _gqa_git commit -m "$msg" || {
        echo -e "${RED}❌ Commit failed (a hook rejected it, or user.name / user.email is not set).${RESET}"
        return 1
    }
    commit_messages+=("$msg")
}

# One commit containing every change. $1 = module label ("" for none)
_gqa_commit_all() {
    local module="$1" filelist msg
    printf -v filelist '%s\n' "${all_files[@]}"
    msg=$(_gqa_build_msg "$module" "[gqa]" "$filelist")
    _gqa_note "$msg"
    if (( DRY_RUN )); then
        _gqa_dry "would stage all changes"
    else
        _gqa_git add -A || { echo -e "${RED}❌ Could not stage changes.${RESET}"; return 1; }
    fi
    _gqa_do_commit "$msg"
}

# Menu prompt. Sets REPLY to 1 or 2; returns 1 on q / EOF.
_gqa_ask_choice() {
    local ans
    while true; do
        read -rp "  Enter choice (1/2/q): " ans || { echo ""; return 1; }
        case "$ans" in
            1|2)   REPLY="$ans"; return 0 ;;
            q|Q)   return 1 ;;
        esac
        echo -e "${YELLOW}⚠️  Invalid choice. Please type 1, 2 or q.${RESET}"
    done
}

_gqa_show_analysis() {
    local key s
    local -a keys=()
    echo ""
    echo -e "${BLUE}${BOLD}📊 Change analysis — $file_count file(s) on branch ${CYAN}$branch${RESET}"
    echo ""
    echo -e "${BOLD}  📂 Module breakdown:${RESET}"
    mapfile -t keys < <(printf '%s\n' "${!module_counts[@]}" | LC_ALL=C sort)
    for key in "${keys[@]}"; do
        _gqa_summarize_ops "${module_files[$key]}"
        s="$REPLY"
        printf "     %-24s %s file(s)  ${CYAN}[%s]${RESET}\n" \
            "$([[ "$key" == "." ]] && echo "(repo root)" || echo "$key")" "${module_counts[$key]}" "$s"
    done
    echo ""
    echo -e "${BOLD}  📄 Category breakdown:${RESET}"
    mapfile -t keys < <(printf '%s\n' "${!cat_counts[@]}" | LC_ALL=C sort)
    for key in "${keys[@]}"; do
        printf "     %-24s %s file(s)\n" "$key" "${cat_counts[$key]}"
    done
    echo ""
    echo -e "${BOLD}  🧮 Overall complexity:${RESET} ${CYAN}${complexity}${RESET}"
    echo ""
}


# ================================================================
gqa() {

    _inspire_require_repo || return 0

    # ── Help check (must come before other flag parsing) ─────────
    local arg
    for arg in "$@"; do
        if [[ "$arg" == "-h" || "$arg" == "--help" ]]; then
            echo -e ""
            echo -e "${BOLD}${BLUE}gqa${RESET} — Smart Automated Commit"
            echo -e "────────────────────────────────────────"
            echo -e "${BOLD}Usage:${RESET}"
            echo -e "   gqa [options]"
            echo -e ""
            echo -e "${BOLD}Description:${RESET}"
            echo -e "   Analyzes all uncommitted changes, groups them by module and"
            echo -e "   category, generates conventional commit messages automatically,"
            echo -e "   and pushes to the current branch."
            echo -e ""
            echo -e "   In smart mode, gqa decides the commit strategy based on:"
            echo -e "   • Number of changed files"
            echo -e "   • Number of distinct top-level modules (directories)"
            echo -e "   • File complexity (source code vs config vs docs)"
            echo -e ""
            echo -e "${BOLD}Options:${RESET}"
            echo -e "   ${CYAN}-f${RESET}              Force mode — bypasses ALL safety checks and"
            echo -e "                   complexity analysis. Commits everything in one"
            echo -e "                   shot with a generic chore message and pushes."
            echo -e "                   ${YELLOW}Use with caution.${RESET}"
            echo -e ""
            echo -e "   ${CYAN}-n, --dry-run${RESET}   Dry-run mode — performs the full analysis and"
            echo -e "                   shows exactly what would be staged, committed,"
            echo -e "                   and pushed — without writing anything to git."
            echo -e "                   Safe to use anytime for a preview."
            echo -e ""
            echo -e "   ${CYAN}-h, --help${RESET}      Show this help message and exit."
            echo -e ""
            echo -e "${BOLD}Decision Engine (priority order):${RESET}"
            echo -e "   ${GREEN}Auto-commit${RESET}   Single file, all low-complexity files, or single module"
            echo -e "   ${YELLOW}Interactive${RESET}   Multiple modules — choose a single commit or split by module"
            echo -e "   ${RED}Hard stop${RESET}     >4 modules, high-complexity source files, >8 files —"
            echo -e "                   too complex for a single automated message"
            echo -e ""
            echo -e "${BOLD}Commit Message Format:${RESET}"
            echo -e "   Conventional commits; the type is inferred from what changed:"
            echo -e "   ${CYAN}docs${RESET}      markdown, text, pdf/office documents, docs/ folders"
            echo -e "   ${CYAN}test${RESET}      test files and test folders"
            echo -e "   ${CYAN}ci${RESET}        CI workflows and pipeline files"
            echo -e "   ${CYAN}build${RESET}     dependency manifests, lockfiles, Dockerfile, Makefile"
            echo -e "   ${CYAN}feat${RESET}      new source files, or mostly-additive source edits"
            echo -e "   ${CYAN}fix${RESET}       ordinary edits to source files"
            echo -e "   ${CYAN}refactor${RESET}  renames, or mostly-deletion source edits"
            echo -e "   ${CYAN}chore${RESET}     config, assets, generated files, deleted source"
            echo -e "   A branch named feat/…, fix/…, docs/… etc. overrides the source-code guess."
            echo -e ""
            echo -e "   Tagged with ${CYAN}[gqa]${RESET} (auto) or ${CYAN}[split:gqa]${RESET} (per-module split)."
            echo -e "   Force mode tags with ${CYAN}[force:gqa]${RESET}."
            echo -e ""
            echo -e "${BOLD}Examples:${RESET}"
            echo -e "   ${GREEN}gqa${RESET}             # Smart commit — auto or interactive"
            echo -e "   ${GREEN}gqa -n${RESET}          # Preview what gqa would do (no writes)"
            echo -e "   ${GREEN}gqa --dry-run${RESET}   # Same as above"
            echo -e "   ${GREEN}gqa -f${RESET}          # Force-commit everything immediately"
            echo -e "   ${GREEN}gqa -f -n${RESET}       # Preview a force commit without writing"
            echo -e ""
            return 0
        fi
    done

    if (( BASH_VERSINFO[0] < 4 )); then
        echo -e "${RED}❌ gqa needs bash 4 or newer (this is bash ${BASH_VERSION}).${RESET}"
        return 1
    fi

    # ── Flag parsing ─────────────────────────────────────────────
    local FORCE=0
    local DRY_RUN=0
    while [[ "$1" == -* ]]; do
        case "$1" in
            -f)            FORCE=1 ;;
            -n|--dry-run)  DRY_RUN=1 ;;
            -fn|-nf)       FORCE=1; DRY_RUN=1 ;;
            *)
                echo -e "${RED}❌ Unknown flag: $1${RESET}"
                echo "   Usage: gqa [-f] [-n|--dry-run] [-h|--help]"
                return 1
                ;;
        esac
        shift
    done

    # ── Guards ───────────────────────────────────────────────────
    local root
    root=$(git rev-parse --show-toplevel 2>/dev/null) || {
        echo -e "${YELLOW}⚠️  Not inside a git repository.${RESET}"
        return 1
    }

    local branch
    branch=$(_gqa_git branch --show-current)
    if [[ -z "$branch" ]]; then
        echo -e "${YELLOW}⚠️  Could not determine current branch (detached HEAD?).${RESET}"
        return 1
    fi

    # ── Read git status ──────────────────────────────────────────
    # -z   : NUL-separated, never quoted/escaped → spaces & unicode are safe
    # -uall: list every untracked FILE, not just the untracked directory
    # In -z mode a rename arrives as two entries:  "R  <new>" NUL "<old>" NUL
    declare -a all_files=() conflicts=()
    declare -A status_of=() rename_old=() num_add=() num_del=()

    local entry xy path old sc
    while IFS= read -r -d '' entry; do
        xy="${entry:0:2}"
        path="${entry:3}"
        old=""
        if [[ "$xy" == *[RC]* ]]; then
            IFS= read -r -d '' old
        fi

        case "$xy" in
            DD|AU|UD|UA|DU|AA|UU) conflicts+=("$path"); continue ;;
        esac

        if   [[ "$xy" == "??" ]];    then sc="A"
        elif [[ "$xy" == *R* ]];     then sc="R"
        elif [[ "$xy" == *[AC]* ]];  then sc="A"
        elif [[ "$xy" == *D* ]];     then sc="D"
        else                              sc="M"
        fi

        # Same path reported twice (e.g. staged delete + recreated untracked)
        if [[ -n "${status_of[$path]+x}" ]]; then
            status_of["$path"]="M"
            continue
        fi

        all_files+=("$path")
        status_of["$path"]="$sc"
        [[ "$sc" == "R" && -n "$old" ]] && rename_old["$path"]="$old"
    done < <(git -C "$root" -c core.quotepath=off status --porcelain=v1 -z -uall)

    if (( ${#conflicts[@]} > 0 )); then
        echo -e "${RED}❌ Unresolved merge conflicts — resolve them before running gqa:${RESET}"
        printf '   %s\n' "${conflicts[@]}"
        return 1
    fi

    local file_count=${#all_files[@]}
    if (( file_count == 0 )); then
        echo -e "${YELLOW}⚠️  Nothing to commit — working tree clean.${RESET}"
        _inspire_check_ahead_notice
        return 0
    fi

    # ── Line counts for edited files (drives feat / fix / refactor) ──
    if _gqa_git rev-parse --verify -q HEAD > /dev/null 2>&1; then
        local na nd np
        while IFS=$'\t' read -r -d '' na nd np; do
            [[ "$na" =~ ^[0-9]+$ && "$nd" =~ ^[0-9]+$ ]] || continue   # skips binary files ("-")
            num_add["$np"]="$na"
            num_del["$np"]="$nd"
        done < <(git -C "$root" -c core.quotepath=off diff HEAD --numstat --no-renames -z 2>/dev/null)
    fi

    # ── Module / category / complexity grouping ──────────────────
    declare -A module_files=() module_counts=() cat_counts=()
    local has_high_complexity=0 all_low_complexity=1
    local f top category

    for f in "${all_files[@]}"; do
        # Root-level files all share one "." module (they are NOT one module each)
        if [[ "$f" == */* ]]; then top="${f%%/*}"; else top="."; fi

        module_files["$top"]+="${f}"$'\n'
        module_counts["$top"]=$(( ${module_counts[$top]:-0} + 1 ))

        _gqa_file_category "$f"
        category="$REPLY"
        cat_counts["$category"]=$(( ${cat_counts[$category]:-0} + 1 ))

        _gqa_file_complexity "$f" "$category"
        case "$REPLY" in
            high)   has_high_complexity=1; all_low_complexity=0 ;;
            medium) all_low_complexity=0 ;;
        esac
    done

    local module_count=${#module_counts[@]}
    local complexity
    if   (( has_high_complexity )); then complexity="high"
    elif (( all_low_complexity ));  then complexity="low"
    else                                 complexity="medium"
    fi

    # ── Dry-run banner ───────────────────────────────────────────
    if (( DRY_RUN )); then
        echo -e "${CYAN}ℹ️  DRY-RUN MODE — no git writes will occur.${RESET}"
    fi

    local hash_old
    hash_old=$(_gqa_git rev-parse --short HEAD 2>/dev/null || echo "none")

    # ── Force mode ───────────────────────────────────────────────
    if (( FORCE )); then
        local all_filelist summary force_msg
        printf -v all_filelist '%s\n' "${all_files[@]}"
        _gqa_summarize_ops "$all_filelist"
        summary="$REPLY"
        echo -e "${RED}⚠️  FORCE MODE ACTIVE — Bypassing safety checks.${RESET}"
        force_msg="chore: force commit $file_count files ($summary) [force:gqa]"
        if (( DRY_RUN )); then
            _gqa_dry "would stage all changes"
            _gqa_dry "would commit: $force_msg"
            _gqa_dry "would push to $branch"
        else
            _gqa_git add -A
            _gqa_git commit -m "$force_msg" || { echo -e "${RED}❌ Commit failed.${RESET}"; return 1; }
            _gqa_git push -u origin "$branch" || { echo -e "${RED}❌ Push failed.${RESET}"; return 1; }
            local hash_new
            hash_new=$(_gqa_git rev-parse --short HEAD)
            echo -e "${GREEN}🚀 Force pushed to ${BOLD}$branch${RESET}"
            _gqa_note "$force_msg"
            echo -e "   ${CYAN}↳${RESET} HEAD moved from ${BOLD}$hash_old${RESET} to ${BOLD}$hash_new${RESET}"
        fi
        return 0
    fi

    # ═════════════════════════════════════════════════════════════
    # 🧠 DECISION ENGINE  (strict priority order)
    #
    #   file_count          — total changed files
    #   module_count        — distinct top-level directories (root files = 1)
    #   has_high_complexity — 1 if any source/test file changed
    #   all_low_complexity  — 1 if every file is docs/assets/scripts etc.
    #
    # Interactive mode is a last resort: auto-commit whenever the change
    # is coherent enough that one message won't mislead.
    #
    #   Step 2 — 1 file                                  → auto
    #   Step 3 — all low-complexity                      → auto
    #   Step 4 — 1 module (any file count)               → auto
    #   Step 6 — >4 modules + high complexity + >8 files → hard stop
    #   Step 7 — 2+ modules                              → interactive
    # ═════════════════════════════════════════════════════════════

    declare -a commit_messages=()
    local module_label

    # ── STEP 2: Exactly 1 file ───────────────────────────────────
    if (( file_count == 1 )); then
        module_label=""
        [[ "${all_files[0]}" == */* ]] && module_label="${all_files[0]%%/*}"
        echo -e "${GREEN}✅ Single file — auto-committing.${RESET}"
        _gqa_commit_all "$module_label" || return 1

    # ── STEP 3: All files are low-complexity ─────────────────────
    elif (( all_low_complexity )); then
        module_label=""
        if (( module_count == 1 )); then
            module_label="${!module_counts[*]}"
            [[ "$module_label" == "." ]] && module_label=""
        fi
        echo -e "${GREEN}✅ Low-complexity files only — auto-committing.${RESET}"
        _gqa_commit_all "$module_label" || return 1

    # ── STEP 4: Single module, focused ───────────────────────────
    elif (( module_count == 1 )); then
        module_label="${!module_counts[*]}"
        [[ "$module_label" == "." ]] && module_label=""
        echo -e "${GREEN}✅ Single module — auto-committing.${RESET}"
        _gqa_commit_all "$module_label" || return 1

    # ── STEP 6: Hard stop ────────────────────────────────────────
    elif (( module_count > 4 && has_high_complexity && file_count > 8 )); then
        _gqa_show_analysis
        echo -e "${RED}🚨 High complexity — gqa won't auto-commit this.${RESET}"
        echo -e "   $file_count files across $module_count modules, including high-complexity source files."
        echo -e "   A single commit message would be misleading here."
        echo ""
        echo -e "   ${YELLOW}Stage and commit each module manually with git add / git commit.${RESET}"
        return 1

    # ── STEP 7: Interactive — genuinely split-worthy ─────────────
    # Only multi-module changes reach here (a single module is always
    # caught by Step 4), so the only split offered is by module.
    else
        _gqa_show_analysis
        echo -e "${YELLOW}⚠️  Note:${RESET} Splitting is heuristic — may break cross-module features."
        echo ""
        echo "  Changes span $module_count modules. Choose commit mode:"
        echo "    [1] Single commit (recommended if this is one feature)"
        echo "    [2] Split by module"
        echo "    [q] Cancel"
        echo ""
        _gqa_ask_choice || { echo -e "${YELLOW}⚠️  Cancelled — nothing was committed.${RESET}"; return 1; }

        if [[ "$REPLY" == "2" ]]; then
            local key msg
            local -a keys=()
            mapfile -t keys < <(printf '%s\n' "${!module_files[@]}" | LC_ALL=C sort)

            # Start from a clean index so each commit contains ONLY its own
            # module (anything pre-staged would otherwise leak into commit #1).
            # Nothing is lost: every change is committed by the loop below.
            if (( ! DRY_RUN )); then
                _gqa_git reset -q 2>/dev/null
            fi

            for key in "${keys[@]}"; do
                module_label="$key"
                [[ "$key" == "." ]] && module_label=""
                msg=$(_gqa_build_msg "$module_label" "[split:gqa]" "${module_files[$key]}")
                echo ""
                echo -e "  ${BOLD}📦 Staging & committing ${module_label:-repo root}/...${RESET}"
                _gqa_note "$msg"
                _gqa_stage_files "${module_files[$key]}"
                _gqa_do_commit "$msg" || return 1
            done
        else
            echo ""
            echo -e "  ${BOLD}📦 Staging & committing all files...${RESET}"
            _gqa_commit_all "" || return 1
        fi
    fi

    # ── Push (always automatic — no confirmation prompt) ─────────
    if (( ${#commit_messages[@]} == 0 )); then
        echo -e "\n${YELLOW}⚠️  No commits were made.${RESET}"
        return 0
    fi

    local msg
    if ! _gqa_git remote get-url origin > /dev/null 2>&1; then
        echo -e "\n${YELLOW}⚠️  No remote 'origin' found — skipping push.${RESET}"
        echo -e "   Add one with: git remote add origin <url>"
        echo -e "\n${GREEN}✅ ${#commit_messages[@]} commit(s) made locally on ${BOLD}$branch${RESET}"
        for msg in "${commit_messages[@]}"; do
            printf '   %b✔%b  %s\n' "$CYAN" "$RESET" "$msg"
        done
        return 0
    fi

    if (( DRY_RUN )); then
        echo -e "\n${CYAN}[dry-run]${RESET} would push ${#commit_messages[@]} commit(s) to ${BOLD}$branch${RESET}"
        for msg in "${commit_messages[@]}"; do
            printf '   %b✔%b  %s\n' "$CYAN" "$RESET" "$msg"
        done
        return 0
    fi

    _gqa_git push -u origin "$branch" || {
        echo -e "${RED}❌ Push failed. Your commit(s) are safe locally. Fix the cause, then run: git push -u origin $branch${RESET}"
        return 1
    }
    local hash_new
    hash_new=$(_gqa_git rev-parse --short HEAD)
    echo -e "\n${GREEN}🚀 Pushed ${#commit_messages[@]} commit(s) to ${BOLD}$branch${RESET}"
    echo -e "   ${CYAN}↳${RESET} HEAD moved from ${BOLD}$hash_old${RESET} to ${BOLD}$hash_new${RESET}"
    for msg in "${commit_messages[@]}"; do
        printf '   %b✔%b  %s\n' "$CYAN" "$RESET" "$msg"
    done
}


# ================================================================
#  gl — Pretty Git Log (last 10 commits)
# ================================================================
gl() {
    local do_fetch=0

    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                echo -e ""
                echo -e "${BOLD}${BLUE}gl${RESET} — Pretty Git Log"
                echo -e "────────────────────────────────────────"
                echo -e "${BOLD}Usage:${RESET}"
                echo -e "   gl [-f|--fetch]"
                echo -e ""
                echo -e "${BOLD}Description:${RESET}"
                echo -e "   Displays the last 10 commits as a compact, decorated graph."
                echo -e "   Output includes branch pointers, tags, and merge topology."
                echo -e "   Checks sync status locally by default and refreshes upstream"
                echo -e "   in the background (TTL: ${INSPIRE_FETCH_TTL:-300}s)."
                echo -e ""
                echo -e "${BOLD}Options:${RESET}"
                echo -e "   ${CYAN}-f, --fetch${RESET}  Fetch upstream and report sync status before showing log."
                echo -e "   ${CYAN}-h, --help${RESET}   Show this help message and exit."
                echo -e ""
                echo -e "${BOLD}Examples:${RESET}"
                echo -e "   ${GREEN}gl${RESET}            # Show last 10 commits with graph (instant)"
                echo -e "   ${GREEN}gl -f${RESET}         # Fetch upstream, then show last 10 commits"
                echo -e ""
                return 0
                ;;
            -f|--fetch)
                do_fetch=1
                shift
                ;;
            *)
                echo -e "${RED}❌ Unknown option: $1${RESET}"
                echo -e "   Run ${CYAN}gl --help${RESET} for usage."
                return 1
                ;;
        esac
    done

    _inspire_require_repo || return 0
    if (( do_fetch == 1 )); then
        gf
    else
        _inspire_sync_status
    fi
    git log --oneline --graph --decorate -10
}

# Initialize a repository and create a broad OS/editor .gitignore baseline.
gi() {
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        echo "Usage: gi"
        echo "Initialize a Git repository and create a universal .gitignore."
        return 0
    fi
    if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        echo -e "${YELLOW}⚠️  This directory is already inside a Git repository.${RESET}"
        return 0
    fi
    git init || return 1
    if [[ -e .gitignore ]]; then
        echo -e "${YELLOW}ℹ️  Keeping existing .gitignore; no file was overwritten.${RESET}"
    else
        cat > .gitignore <<'GITIGNORE'
# macOS
.DS_Store
.AppleDouble
.LSOverride
._*
.Spotlight-V100/
.Trashes/
ehthumbs.db

# Linux / Unix
*~
.directory
.Trash-*
.nfs*
core

# Windows
Thumbs.db
Thumbs.db:encryptable
ehthumbs.db
Desktop.ini
$RECYCLE.BIN/
*.lnk

# Editors and IDEs
.vscode/
.idea/
*.swp
*.swo
*.bak
*.tmp
*.orig
*.rej
*~

# Logs and temporary files
*.log
*.temp
*.cache
GITIGNORE
        echo -e "${GREEN}✅ Created a universal .gitignore.${RESET}"
    fi
}

igt() {
    case "$1" in
        update)
            echo -e "${CYAN}🔄 Updating Inspire Git Toolkit...${RESET}"
            curl -fsSL https://raw.githubusercontent.com/parthivendra/inspire-git-toolkit/main/install.sh | bash
            ;;

        uninstall)
            echo -e "${RED}🧹 Uninstalling Inspire Git Toolkit...${RESET}"
            curl -fsSL https://raw.githubusercontent.com/parthivendra/inspire-git-toolkit/main/install.sh | bash -s -- --uninstall
            ;;

        version)
            echo "Inspire Git Toolkit v3.3.0"
            ;;

        init|gi)
            gi
            ;;

        *)
            echo -e "${BOLD}${BLUE}igt${RESET} — Inspire Git Toolkit CLI"
            echo "────────────────────────────────────"
            echo "Usage:"
            echo "  igt update"
            echo "  igt uninstall"
            echo "  igt version"
            echo "  igt init       Initialize Git and create a universal .gitignore"
            ;;
    esac
}
