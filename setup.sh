#!/usr/bin/env bash
# setup.sh — first-time setup for the config1-to-config2 porting skill
#
# What this does:
#   1. Checks Python 3.7+
#   2. Clones or locates the graph-comp repo (ACDB tools)
#   3. Runs graph-comp's setup.sh (installs /acdb-compare and /acdb-port skills)
#   4. Installs /config1-to-config2 skill to ~/.claude/commands/
#   5. Optionally clones the config2 reference repos required by the skill
#
# Usage:
#   bash setup.sh                            # basic: tools + skill install
#   bash setup.sh --with-repos               # also clone config2 reference repos
#   bash setup.sh --graph-comp PATH          # use existing graph-comp clone
#   bash setup.sh --config2-root PATH        # config2 repos already at PATH
#   bash setup.sh --skip-skill               # skip Claude Code skill install
#   bash setup.sh --help

set -euo pipefail
cd "$(dirname "$0")"

GREEN='\033[0;32m'; RED='\033[0;31m'; YELLOW='\033[0;33m'; BOLD='\033[1m'; NC='\033[0m'
ok()   { echo -e "${GREEN}  ✓${NC}  $*"; }
warn() { echo -e "${YELLOW}  ⚠${NC}  $*"; }
err()  { echo -e "${RED}  ✗${NC}  $*"; }
info() { echo -e "     $*"; }

# ── argument parsing ──────────────────────────────────────────────────────────
WITH_REPOS=false
GRAPH_COMP_PATH=""
CONFIG2_ROOT=""
SKIP_SKILL=false
GRAPH_COMP_URL="https://github.com/ks5-dev/graph-comp.git"

# Config2 repo URLs (AudioReach upstream public repos)
AUDIOREACH_KERNEL_URL="https://github.com/AudioReach/audioreach-kernel.git"
AUDIOREACH_CONF_URL="https://github.com/AudioReach/audioreach-conf.git"
AUDIOREACH_PAL_URL="https://github.com/AudioReach/audioreach-pal.git"
META_AUDIOREACH_URL="https://github.com/AudioReach/meta-audioreach.git"

usage() {
    echo "Usage: bash setup.sh [OPTIONS]"
    echo ""
    echo "Options:"
    echo "  --with-repos            Clone config2 reference repos into config2/"
    echo "  --graph-comp PATH       Use an existing graph-comp clone"
    echo "  --config2-root PATH     config2 repos already exist at PATH"
    echo "  --skip-skill            Skip Claude Code skill installation"
    echo "  --help                  Show this message"
    echo ""
    echo "Without options: installs tools (graph-comp) and the Claude Code skill."
    echo "The /config1-to-config2 skill expects config2/ repos at runtime."
    echo "Use --with-repos to clone them, or --config2-root if already present."
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --with-repos)    WITH_REPOS=true; shift;;
        --graph-comp)    GRAPH_COMP_PATH="$2"; shift 2;;
        --config2-root)  CONFIG2_ROOT="$2"; shift 2;;
        --skip-skill)    SKIP_SKILL=true; shift;;
        --help|-h)       usage;;
        *) echo "Unknown option: $1"; usage;;
    esac
done

echo ""
echo -e "${BOLD}config1-to-config2 — setup${NC}"
echo "──────────────────────────────────────────────────────────────────────"

# ── 1. Python version check ───────────────────────────────────────────────────
echo ""
echo -e "${BOLD}[1] Python version${NC}"
PYTHON="${PYTHON:-python3}"
if ! command -v "$PYTHON" &>/dev/null; then
    err "python3 not found. Install Python 3.7 or newer."
    exit 1
fi
PY_VERSION=$("$PYTHON" -c "import sys; print('%d.%d' % sys.version_info[:2])")
PY_MAJOR=$("$PYTHON" -c "import sys; print(sys.version_info[0])")
PY_MINOR=$("$PYTHON" -c "import sys; print(sys.version_info[1])")
if [[ $PY_MAJOR -lt 3 ]] || { [[ $PY_MAJOR -eq 3 ]] && [[ $PY_MINOR -lt 7 ]]; }; then
    err "Python $PY_VERSION found — need 3.7+."
    exit 1
fi
ok "Python $PY_VERSION"

# ── 2. graph-comp (ACDB tools) ────────────────────────────────────────────────
echo ""
echo -e "${BOLD}[2] graph-comp (ACDB compare / port / patch tools)${NC}"

DEFAULT_GRAPH_COMP="tools/graph-comp"

if [[ -n "$GRAPH_COMP_PATH" ]]; then
    # User provided an existing clone
    if [[ ! -d "$GRAPH_COMP_PATH/acdb_compare" ]]; then
        err "$GRAPH_COMP_PATH does not look like a graph-comp clone (missing acdb_compare/)"
        exit 1
    fi
    GRAPH_COMP_DIR="$GRAPH_COMP_PATH"
    ok "Using existing graph-comp at $GRAPH_COMP_DIR"
elif [[ -d "$DEFAULT_GRAPH_COMP/acdb_compare" ]]; then
    GRAPH_COMP_DIR="$DEFAULT_GRAPH_COMP"
    ok "Found existing graph-comp at $GRAPH_COMP_DIR"
else
    if ! command -v git &>/dev/null; then
        err "git not found. Install git or pass --graph-comp PATH to an existing clone."
        exit 1
    fi
    info "Cloning graph-comp from $GRAPH_COMP_URL ..."
    mkdir -p tools
    git clone --depth=1 "$GRAPH_COMP_URL" "$DEFAULT_GRAPH_COMP"
    GRAPH_COMP_DIR="$DEFAULT_GRAPH_COMP"
    ok "Cloned graph-comp → $GRAPH_COMP_DIR"
fi

# Run graph-comp setup (installs /acdb-compare and /acdb-port skills)
info "Running graph-comp setup (installs /acdb-compare and /acdb-port) ..."
(cd "$GRAPH_COMP_DIR" && bash setup.sh --skip-tests)
ok "graph-comp tools ready. Skills installed: /acdb-compare  /acdb-port"

# Write .graph-comp-path so the skill can find it at runtime
GRAPH_COMP_ABS="$(cd "$GRAPH_COMP_DIR" && pwd)"
echo "$GRAPH_COMP_ABS" > .graph-comp-path
info "graph-comp path: $GRAPH_COMP_ABS"

# Install acdb_compare as an editable package so it's importable from anywhere
info "Installing acdb_compare package (pip install -e) ..."
if "$PYTHON" -m pip install -e "$GRAPH_COMP_ABS" --quiet 2>/dev/null; then
    ok "acdb_compare installed — python3 -m acdb_compare works from any directory"
else
    warn "pip install failed — will use PYTHONPATH fallback"
    echo "export PYTHONPATH=\"$GRAPH_COMP_ABS:\$PYTHONPATH\"" >> .envrc
    info "Added PYTHONPATH to .envrc — run: source .envrc"
fi
info "To run ACDB commands:  python3 -m acdb_compare ..."

# ── 3. config2 reference repos ────────────────────────────────────────────────
echo ""
echo -e "${BOLD}[3] config2 reference repos${NC}"

CONFIG2_DIR="config2"
if [[ -n "$CONFIG2_ROOT" ]]; then
    CONFIG2_DIR="$CONFIG2_ROOT"
    info "Using existing config2 repos at $CONFIG2_DIR"
fi

REQUIRED_REPOS=(
    "audioreach-kernel:$AUDIOREACH_KERNEL_URL"
    "audioreach-conf:$AUDIOREACH_CONF_URL"
    "audioreach-pal:$AUDIOREACH_PAL_URL"
    "meta-audioreach:$META_AUDIOREACH_URL"
)

if [[ "$WITH_REPOS" == true ]]; then
    mkdir -p "$CONFIG2_DIR"
    for entry in "${REQUIRED_REPOS[@]}"; do
        repo="${entry%%:*}"
        url="${entry#*:}"
        dest="$CONFIG2_DIR/$repo"
        if [[ -d "$dest/.git" ]]; then
            info "$repo already present, skipping."
        else
            info "Cloning $repo ..."
            git clone --depth=1 "$url" "$dest"
            ok "$repo cloned → $dest"
        fi
    done
else
    # Check which are present and report
    missing=()
    for entry in "${REQUIRED_REPOS[@]}"; do
        repo="${entry%%:*}"
        if [[ -d "$CONFIG2_DIR/$repo" ]]; then
            ok "$CONFIG2_DIR/$repo present"
        else
            missing+=("$repo")
        fi
    done
    if [[ ${#missing[@]} -gt 0 ]]; then
        warn "Missing config2 repos: ${missing[*]}"
        info "The /config1-to-config2 skill needs these repos at runtime."
        info "Run:  bash setup.sh --with-repos        (clone them here)"
        info "  or: bash setup.sh --config2-root PATH (use existing clones)"
    fi
fi

# ── 4. Claude Code skill installation ────────────────────────────────────────
echo ""
echo -e "${BOLD}[4] Claude Code skill (/config1-to-config2)${NC}"

SKILL_SRC="commands/config1-to-config2.md"
SKILL_DST_DIR="${HOME}/.claude/commands"

if [[ "$SKIP_SKILL" == true ]]; then
    warn "Skill installation skipped (--skip-skill)"
elif [[ ! -f "$SKILL_SRC" ]]; then
    warn "$SKILL_SRC not found — skipping."
else
    mkdir -p "$SKILL_DST_DIR"
    cp "$SKILL_SRC" "${SKILL_DST_DIR}/config1-to-config2.md"
    ok "Skill installed → ${SKILL_DST_DIR}/config1-to-config2.md"
    info "In Claude Code, use: /config1-to-config2"
fi

# ── Done ──────────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}Setup complete.${NC}"
echo ""
echo "Skills installed:"
echo "  /config1-to-config2  port config1 audio changes to config2 AR stack"
echo "  /acdb-compare        debug: diff two ACDBs for a specific use case"
echo "  /acdb-port           port: GKV discovery + QACT checklist for new platform"
echo ""
echo "ACDB tools (run from graph-comp root):"
echo "  cd $GRAPH_COMP_ABS"
echo "  python3 -m acdb_compare  ACDB_A  ACDB_B  --usecase PCM_LL_PLAYBACK"
echo "  python3 -m acdb_compare  TARGET.acdb  OUT.acdb  --patch-i2s \\"
echo "      --lpaif-type 0  --intf-idx 2  --sd-line-rx 1  --sd-line-tx 2"
echo ""
echo "See README.md and PLAYBOOK.md for full usage."
echo ""
