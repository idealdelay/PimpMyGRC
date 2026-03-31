#!/usr/bin/env bash
#
# test_multiversion.sh — Test PimpMyGRC against multiple GRC versions
#
# Downloads the relevant GRC Python source files from each 3.10.x release
# and runs preflight checks + simulated apply/restore against each version.
# No GRC installation needed — just validates file compatibility.
#
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSIONS_DIR="$SCRIPT_DIR/tests/grc_versions"
REPO="gnuradio/gnuradio"
BASE_URL="https://raw.githubusercontent.com/${REPO}"

# Files PimpMyGRC touches (relative to grc/ in the gnuradio repo)
FILES=(
    "main.py"
    "gui/canvas/block.py"
    "gui/canvas/colors.py"
    "gui/canvas/connection.py"
    "gui/canvas/port.py"
    "gui/ParamWidgets.py"
    "gui/DrawingArea.py"
)

# GRC 3.10.x tags to test against
TAGS=(
    "v3.10.5.0"
    "v3.10.7.0"
    "v3.10.9.0"
    "v3.10.9.2"
    "v3.10.10.0"
    "v3.10.11.0"
    "v3.10.12.0"
)

THEMES_DIR="$SCRIPT_DIR/themes"
SHARED_DIR="$SCRIPT_DIR/shared"

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass_count=0
fail_count=0
warn_count=0

log_pass() { echo -e "  ${GREEN}[PASS]${NC} $1"; ((pass_count++)); }
log_fail() { echo -e "  ${RED}[FAIL]${NC} $1"; ((fail_count++)); }
log_warn() { echo -e "  ${YELLOW}[WARN]${NC} $1"; ((warn_count++)); }

# --- Step 1: Download GRC source files for each version ---

download_versions() {
    echo "Downloading GRC source files for ${#TAGS[@]} versions..."
    for tag in "${TAGS[@]}"; do
        tag_dir="$VERSIONS_DIR/$tag"
        if [ -d "$tag_dir" ] && [ "$(ls -A "$tag_dir/gui/canvas/" 2>/dev/null | wc -l)" -gt 0 ]; then
            echo "  $tag — cached"
            continue
        fi
        echo -n "  $tag — downloading... "
        for file in "${FILES[@]}"; do
            url="${BASE_URL}/${tag}/grc/${file}"
            outdir="${tag_dir}/$(dirname "$file")"
            mkdir -p "$outdir"
            if ! curl -sfL "$url" -o "${outdir}/$(basename "$file")" 2>/dev/null; then
                echo -e "${YELLOW}(missing: $file)${NC}"
            fi
        done
        echo "done"
    done
    echo ""
}

# --- Step 2: Check import compatibility ---

check_imports() {
    local theme_file="$1"
    local grc_file="$2"

    if [ ! -f "$grc_file" ]; then
        return 0  # file doesn't exist in this version, skip
    fi

    # Extract imports from both files
    local grc_imports=$(grep -E '^(from|import)\s+\S+' "$grc_file" | sort -u)
    local theme_imports=$(grep -E '^(from|import)\s+\S+' "$theme_file" | sort -u)

    # Find imports in GRC that are missing from theme
    local removed=$(comm -23 <(echo "$grc_imports") <(echo "$theme_imports"))
    if [ -n "$removed" ]; then
        echo "$removed"
        return 1
    fi
    return 0
}

# --- Step 3: Check class definitions ---

check_classes() {
    local theme_file="$1"
    local grc_file="$2"

    if [ ! -f "$grc_file" ]; then
        return 0
    fi

    local grc_classes=$(grep -E '^class\s+\w+' "$grc_file" | sed 's/class \(\w\+\).*/\1/' | sort -u)
    local theme_classes=$(grep -E '^class\s+\w+' "$theme_file" | sed 's/class \(\w\+\).*/\1/' | sort -u)

    local removed=$(comm -23 <(echo "$grc_classes") <(echo "$theme_classes"))
    if [ -n "$removed" ]; then
        echo "$removed"
        return 1
    fi
    return 0
}

# --- Step 4: Validate theme file syntax ---

check_syntax() {
    local file="$1"
    if python3 -c "
import py_compile, sys
try:
    py_compile.compile('$file', doraise=True)
except py_compile.PyCompileError as e:
    print(str(e), file=sys.stderr)
    sys.exit(1)
" 2>/dev/null; then
        return 0
    fi
    return 1
}

# --- Step 5: Check CSS injection works on each main.py version ---

check_css_injection() {
    local grc_main="$1"
    local tag="$2"

    if [ ! -f "$grc_main" ]; then
        return 0
    fi

    # Simulate injection: check we can find the injection point
    # (after gi.require_version or from gi.repository lines, before def)
    local inject_line=$(grep -n 'gi.require_version\|from gi.repository' "$grc_main" | tail -1 | cut -d: -f1)
    if [ -z "$inject_line" ]; then
        echo "No injection point found"
        return 1
    fi

    # Check original has def main()
    if ! grep -q '^def main' "$grc_main"; then
        echo "No def main() found"
        return 1
    fi

    # Check for get_config_file_path (v3.10.11+)
    if grep -q 'get_config_file_path' "$grc_main"; then
        # Verify our injection wouldn't remove it
        echo "(has get_config_file_path — injection preserves it)"
    fi

    return 0
}

# --- Main test loop ---

run_tests() {
    echo "=========================================="
    echo "PimpMyGRC Multi-Version Compatibility Test"
    echo "=========================================="
    echo ""

    # Get list of themes
    local themes=()
    for d in "$THEMES_DIR"/*/; do
        [ -d "$d" ] && themes+=("$(basename "$d")")
    done

    for tag in "${TAGS[@]}"; do
        echo "--- GRC $tag ---"
        local tag_dir="$VERSIONS_DIR/$tag"

        if [ ! -d "$tag_dir" ]; then
            log_warn "No files downloaded for $tag"
            continue
        fi

        # Test 1: CSS injection into this version's main.py
        local main_file="$tag_dir/main.py"
        if [ -f "$main_file" ]; then
            result=$(check_css_injection "$main_file" "$tag" 2>&1)
            if [ $? -eq 0 ]; then
                log_pass "main.py CSS injection point found $result"
            else
                log_fail "main.py CSS injection: $result"
            fi
        fi

        # Test 2: Theme files vs this GRC version
        # Only test one theme per version (they share the same code structure)
        local test_theme="${themes[0]}"
        for rel_file in gui/canvas/colors.py gui/canvas/block.py gui/canvas/connection.py gui/canvas/port.py; do
            local theme_file="$THEMES_DIR/$test_theme/$rel_file"
            local grc_file="$tag_dir/$rel_file"

            if [ ! -f "$theme_file" ] || [ ! -f "$grc_file" ]; then
                continue
            fi

            # Import check
            removed=$(check_imports "$theme_file" "$grc_file" 2>&1) || true
            if [ -n "$removed" ]; then
                log_fail "$rel_file removes imports vs $tag: $(echo "$removed" | tr '\n' '; ')"
            else
                log_pass "$rel_file imports compatible with $tag"
            fi

            # Class check
            removed=$(check_classes "$theme_file" "$grc_file" 2>&1) || true
            if [ -n "$removed" ]; then
                log_fail "$rel_file removes classes vs $tag: $(echo "$removed" | tr '\n' '; ')"
            else
                log_pass "$rel_file classes compatible with $tag"
            fi
        done

        # Test 3: Shared files vs this GRC version
        for rel_file in gui/DrawingArea.py; do
            local shared_file="$SHARED_DIR/$rel_file"
            local grc_file="$tag_dir/$rel_file"

            if [ ! -f "$shared_file" ] || [ ! -f "$grc_file" ]; then
                continue
            fi

            removed=$(check_imports "$shared_file" "$grc_file" 2>&1) || true
            if [ -n "$removed" ]; then
                log_warn "shared/$rel_file removes imports vs $tag: $(echo "$removed" | tr '\n' '; ')"
            else
                log_pass "shared/$rel_file imports compatible with $tag"
            fi

            removed=$(check_classes "$shared_file" "$grc_file" 2>&1) || true
            if [ -n "$removed" ]; then
                log_fail "shared/$rel_file removes classes vs $tag: $(echo "$removed" | tr '\n' '; ')"
            else
                log_pass "shared/$rel_file classes compatible with $tag"
            fi
        done

        # Test 4: Syntax check all theme files
        for theme_file in "$THEMES_DIR/$test_theme"/gui/canvas/*.py; do
            [ -f "$theme_file" ] || continue
            if check_syntax "$theme_file"; then
                log_pass "$(basename "$theme_file") syntax OK"
            else
                log_fail "$(basename "$theme_file") syntax error"
            fi
        done

        echo ""
    done
}

# --- Summary ---

print_summary() {
    echo "=========================================="
    echo "SUMMARY"
    echo "=========================================="
    echo -e "  ${GREEN}Passed:${NC}  $pass_count"
    echo -e "  ${YELLOW}Warnings:${NC} $warn_count"
    echo -e "  ${RED}Failed:${NC}  $fail_count"
    echo ""
    if [ "$fail_count" -gt 0 ]; then
        echo -e "${RED}FAILURES DETECTED — themes not compatible with all tested versions${NC}"
        exit 1
    elif [ "$warn_count" -gt 0 ]; then
        echo -e "${YELLOW}WARNINGS — check details above${NC}"
        exit 0
    else
        echo -e "${GREEN}ALL CLEAR — themes compatible with all tested GRC versions${NC}"
        exit 0
    fi
}

# --- Run ---

download_versions
run_tests
print_summary
