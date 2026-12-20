# Inspire — Git Dev Toolkit

**Beautiful, smart, and safe git shortcuts that make you faster every day.**

```bash
gs   →  pretty git status (instant, local-only; use gs -f to fetch)
gf   →  smart git fetch + sync status & next-step suggestions
gq   →  quick conventional commit + validation
gc   →  stage selected paths and commit locally (no push)
gqa  →  smart automated commit (analysis + split modes)
gl   →  pretty git log
gi   →  initialize a repository with a universal .gitignore
```

---

## 🚀 One-line install (recommended)`

```bash
curl -fsSL https://raw.githubusercontent.com/parthivendra/inspire-git-toolkit/main/install.sh | bash
```

The installer detects whether you use Bash or zsh and configures the matching startup file. Then reload your shell:

```bash
source ~/.bashrc   # Bash users
# or
source ~/.zshrc    # zsh users
```

---

## 🛠 Manual install

```bash
mkdir -p ~/.local/share

curl -o ~/.local/share/inspire-git-toolkit.sh \
https://raw.githubusercontent.com/parthivendra/inspire-git-toolkit/main/inspire-git-toolkit.sh

echo 'source ~/.local/share/inspire-git-toolkit.sh' >> ~/.bashrc
source ~/.bashrc
```

For zsh, do not source the Bash script directly. Install with the one-line installer instead; it adds zsh functions that run the toolkit under Bash.

---

## 🧰 Toolkit Management

### Built-in CLI (`igt`):

```
igt update      # update to latest version
igt uninstall   # remove toolkit
igt version     # show installed version
```
---

## ✨ Features

### 🟢 `gs` — Pretty Git Status

* Clean, colorized output
* Shows current branch
* Displays concise working tree status
* Instant local sync check by default, with a silent background fetch cached by `INSPIRE_FETCH_TTL` (default `300` seconds)
* Pass `-f` / `--fetch` for an immediate synchronous upstream fetch and sync diagnosis

---

### 🔄 `gf` — Smart Git Fetch

* Quietly fetches the current branch's upstream (`--no-tags`)
* Reports whether your branch is up to date, ahead, behind, diverged, or has no upstream
* Suggests the exact next command (`git pull`, `git push`, `git pull --rebase`, etc.)

---

### 🔵 `gq` — Quick Commit (Validated)

* Stages all changes (or specified paths)
* Enforces **Conventional Commits**
* Supports `-f` / `--force` to skip validation and use any custom message (or `"chore: forced commit"` if omitted)
* Pushes automatically to current branch

### 🟣 `gc` — Stage and Commit (Local)

* Requires a conventional commit message, using the same validation rules as `gq`
* Accepts optional file or directory pathspecs as `git add` does
* Stages all changes with `git add .` when no paths are specified
* Creates a local commit and does not push

```bash
gc "feat: add login form validation"
gc src/app.sh README.md "fix: handle empty server responses"
gc . "docs: explain installation steps clearly"
```

#### ✔ Validation rules

* Format: `<type>: <description>`
* Minimum 10 characters in description
* Rejects vague messages like `update`, `fix`, `misc`

#### ✔ Supported types

```
feat, fix, docs, style, refactor, test,
chore, perf, build, ci, revert
```

---

### 🧠 `gqa` — Smart Automated Commit

> Fire-and-forget intelligent commit system.

Automatically:

* Analyzes changes
* Groups by module and file type
* Generates meaningful commit messages
* Pushes to remote

---

#### ⚙️ Modes

```bash
gqa              # Smart mode (auto or interactive)
gqa -n           # Dry-run (preview only)
gqa -f           # Force commit (bypass all checks)
gqa -f -n        # Preview force mode
```

---

#### 🧩 Decision Engine

| Condition          | Behavior                          |
| ------------------ | --------------------------------- |
| 1 file             | Auto commit                       |
| All low-risk files | Auto commit                       |
| Single module      | Auto commit                       |
| Multiple modules   | Interactive split                 |
| High complexity    | Stops (manual commit recommended) |

---

#### 🏷 Commit Message Logic

* `feat` → only new files
* `fix` → only modifications
* `chore` → mixed / deletes / renames

Tags:

* `[gqa]` → automatic
* `[split:gqa]` → split commits
* `[force:gqa]` → force mode

---

### 🟣 `gl` — Pretty Git Log

* Compact graph view
* Shows last 10 commits
* Includes branches and tags
* Instant local sync check by default (with background `INSPIRE_FETCH_TTL` cache); pass `-f` / `--fetch` to fetch upstream first

> Note: Use `gf` (or `gs -f` / `gl -f`) whenever you want an immediate live remote sync check. Customize the background fetch cache with `export INSPIRE_FETCH_TTL=300` (seconds). Toolkit commands used outside a repository offer to initialize one first.

---

### 🟡 `gi` — Initialize Repository

* Initializes a new Git repository
* Generates a universal OS/editor `.gitignore`

---

## 📦 Example Usage

```bash
gqa
gqa -f
gq "feat: add login page with validation"
gs
gl
```

---

## ⚙️ Requirements

* Git
* Bash 4 or newer

> macOS users:

```bash
brew install bash
```

The macOS default interactive shell is usually zsh, while the script itself is written in Bash. These are separate shells: changing your login shell to zsh does not make Bash syntax run in zsh. macOS also includes an older Bash 3.2, which is too old for this toolkit's associative arrays. The installer checks for Bash 4+ and, for zsh users, sets up small zsh wrappers to run each toolkit command with the newer Bash. After installing Bash with Homebrew, run the installer again.

---

## 🤝 Contributing

PRs are welcome! Especially for:

* Zsh/Fish completion support
* Better file-type detection
* Windows (Git Bash) support
* Performance improvements

---

## ✨ Bonus: Workspace Quick-Jump Pattern

Combine **navigation + environment activation + git status** into one command.

### Example

```bash
# ================================================================
#  Custom Workspace Shortcuts
#  Add these to your inspire-git-toolkit.sh or shell startup file
# ================================================================

myproject() {
    local target="/path/to/your/project/folder"

    if [[ ! -d "$target" ]]; then
        echo -e "\033[0;31m❌ Directory not found: $target\033[0m"
        return 1
    fi

    cd "$target" || return 1

    # Optional: activate conda environment (if available)
    if command -v conda >/dev/null 2>&1; then
        conda activate myproject 2>/dev/null || true
    fi

    # Show git status
    gs

    echo ""
    echo -e "\033[0;32m🚀 Workspace ready. Build something meaningful.\033[0m"
}
```

---

### 💡 Why this is powerful

* Instant project navigation
* Auto environment setup
* Immediate git visibility
* Faster context switching

---

### 🔥 Pro Tips

* Name functions after projects → `backend`, `ml`, `portfolio`
* Combine with `gqa` for **1-command workflow**
* Create multiple workspace shortcuts

---

### ⚡ Optional Variations

#### Python venv

```bash
source venv/bin/activate 2>/dev/null || true
```

#### Open VS Code

```bash
code . 2>/dev/null || true
```

#### Multiple projects

```bash
backend() { cd ~/code/backend && gs; }
frontend() { cd ~/code/frontend && gs; }
```

---

## 🧠 Philosophy

Inspire is built around one idea:

> **Reduce friction between writing code and committing it.**

---

## ❤️ Author

Made with intent by
**Parthivendra Singh**
🔗 [https://github.com/parthivendra](https://github.com/parthivendra)

---

## 📄 License

See [LICENSE](LICENSE) for details.

