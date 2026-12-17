#!/usr/bin/env bash
set -euo pipefail

# Release script for mcphub.nvim
# Usage:
#   ./scripts/release.sh [patch|minor|major|X.Y.Z] [--backend X.Y.Z]
#
# Environment variables:
#   RELEASE_PREPARE_ONLY=1   Prepare commit and tag locally without pushing or creating a GitHub release.
#   SKIP_DOCS_BUILD=1        Skip rebuilding doc/mcphub.txt (still verifies :helptags).

SCRIPT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
PROJECT_ROOT="$( cd "$SCRIPT_DIR/.." && pwd )"
cd "$PROJECT_ROOT"

VERSION_INPUT="patch"
BACKEND_VERSION=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backend)
      if [[ $# -lt 2 ]]; then
        echo "Error: --backend requires a version argument (e.g. --backend 5.0.1)"
        exit 1
      fi
      BACKEND_VERSION="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      VERSION_INPUT="$1"
      shift
      ;;
  esac
done

# Ensure we're on main branch
if [[ "$(git branch --show-current)" != "main" ]]; then
  echo "Error: Must be on main branch"
  exit 1
fi

# Ensure working directory is clean
if [[ -n "$(git status -s)" ]]; then
  echo "Error: Working directory must be clean"
  exit 1
fi

# Check required tools
for cmd in nvim stylua gh; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: Required tool '$cmd' not found in PATH"
    exit 1
  fi
done

VERSION_FILE="lua/mcphub/utils/version.lua"
if [[ ! -f "$VERSION_FILE" ]]; then
  echo "Error: $VERSION_FILE not found"
  exit 1
fi

# Read current PLUGIN_VERSION
CURRENT_VERSION="$(sed -n 's/^[[:space:]]*PLUGIN_VERSION = "\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)".*/\1/p' "$VERSION_FILE" | head -n 1)"
if [[ -z "$CURRENT_VERSION" ]]; then
  echo "Error: Could not read PLUGIN_VERSION from $VERSION_FILE"
  exit 1
fi

IFS='.' read -r CUR_MAJOR CUR_MINOR CUR_PATCH <<< "$CURRENT_VERSION"

case "$VERSION_INPUT" in
  patch)
    NEW_VERSION="${CUR_MAJOR}.${CUR_MINOR}.$((CUR_PATCH + 1))"
    ;;
  minor)
    NEW_VERSION="${CUR_MAJOR}.$((CUR_MINOR + 1)).0"
    ;;
  major)
    NEW_VERSION="$((CUR_MAJOR + 1)).0.0"
    ;;
  *)
    if [[ ! "$VERSION_INPUT" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      echo "Error: Version must be patch, minor, major, or X.Y.Z (got: $VERSION_INPUT)"
      exit 1
    fi
    NEW_VERSION="$VERSION_INPUT"
    ;;
esac

if [[ -n "$BACKEND_VERSION" && ! "$BACKEND_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Error: --backend version must be X.Y.Z (got: $BACKEND_VERSION)"
  exit 1
fi

# Ensure tag doesn't already exist
if git rev-parse "refs/tags/v${NEW_VERSION}" >/dev/null 2>&1; then
  echo "Error: Tag v${NEW_VERSION} already exists"
  exit 1
fi

# Check CHANGELOG.md before making any edits
if [[ ! -f CHANGELOG.md ]] || ! grep -q "## \[${NEW_VERSION}\]" CHANGELOG.md; then
  echo "Error: CHANGELOG.md does not contain a '## [${NEW_VERSION}]' entry."
  echo "Please update CHANGELOG.md and commit it before running this script."
  exit 1
fi

echo "Preparing mcphub.nvim release: v${CURRENT_VERSION} -> v${NEW_VERSION}"
if [[ -n "$BACKEND_VERSION" ]]; then
  echo "Updating REQUIRED_NODE_VERSION -> ${BACKEND_VERSION}"
fi

# Run formatting check
echo "Checking Lua formatting with stylua..."
stylua --check -f ./stylua.toml lua/ tests/ plugin/ scripts/

# Run full test suite
echo "Running MiniTest suite..."
make test

# Rebuild vimdoc if pandoc is available and not skipped
if [[ "${SKIP_DOCS_BUILD:-0}" != "1" ]] && command -v pandoc >/dev/null 2>&1; then
  echo "Rebuilding doc/mcphub.txt..."
  make docs
fi

# Verify :helptags on doc/mcphub.txt
echo "Verifying :helptags on doc/mcphub.txt..."
TMPDOC="$(mktemp -d)"
trap 'rm -rf "$TMPDOC"' EXIT
cp doc/mcphub.txt "$TMPDOC/"
nvim --headless -u NONE -i NONE -c "helptags $TMPDOC" -c "qa!"
if [[ ! -s "$TMPDOC/tags" ]]; then
  echo "Error: :helptags failed to generate tags"
  exit 1
fi

# Update version.lua portably using Neovim Lua
nvim --headless -u NONE -i NONE -l - "$VERSION_FILE" "$NEW_VERSION" "$BACKEND_VERSION" <<'LUA'
local path = arg[1]
local new_plugin = arg[2]
local new_backend = arg[3]

local f = assert(io.open(path, "r"))
local content = f:read("*a")
f:close()

local updated, n1 = content:gsub('(PLUGIN_VERSION%s*=%s*")%d+%.%d+%.%d+(")', "%1" .. new_plugin .. "%2", 1)
assert(n1 == 1, "Failed to update PLUGIN_VERSION in " .. path)

if new_backend and new_backend ~= "" then
    local maj, min, pat = new_backend:match("^(%d+)%.(%d+)%.(%d+)$")
    assert(maj and min and pat, "Invalid backend version: " .. new_backend)
    local replacement = string.format("REQUIRED_NODE_VERSION = { major = %s, minor = %s, patch = %s }", maj, min, pat)
    local n2
    updated, n2 = updated:gsub("REQUIRED_NODE_VERSION%s*=%s*{[^}]+}", replacement, 1)
    assert(n2 == 1, "Failed to update REQUIRED_NODE_VERSION in " .. path)
end

local out = assert(io.open(path, "w"))
out:write(updated)
out:close()
LUA

stylua -f ./stylua.toml "$VERSION_FILE"

# Re-run tests after bumping version constants
echo "Re-verifying test suite with updated version..."
make test

# Commit and tag
git add "$VERSION_FILE"
if ! git diff --quiet doc/mcphub.txt; then
  git add doc/mcphub.txt
fi
git commit -m "chore(release): v${NEW_VERSION}"
git tag -a "v${NEW_VERSION}" -m "v${NEW_VERSION}"

# Extract changelog notes for this version
RELEASE_NOTES="$(sed -n "/## \[${NEW_VERSION}\]/,/## \[/p" CHANGELOG.md | sed -e '1d;$d')"
if [[ -z "$RELEASE_NOTES" ]]; then
  RELEASE_NOTES="Release version ${NEW_VERSION}"
fi

if [[ "${RELEASE_PREPARE_ONLY:-0}" == "1" ]]; then
  echo "Prepared local commit and tag v${NEW_VERSION} (RELEASE_PREPARE_ONLY=1)."
  echo "Nothing was pushed or published."
  exit 0
fi

read -p "Ready to push main + tag v${NEW_VERSION} and create GitHub Release v${NEW_VERSION}. Continue? (y/N) " -n 1 -r
echo
if [[ $REPLY =~ ^[Yy]$ ]]; then
  # Push only main and the created release tag (never --tags blindly)
  git push origin main "refs/tags/v${NEW_VERSION}"

  echo "Creating GitHub release v${NEW_VERSION}..."
  echo "$RELEASE_NOTES" | gh release create "v${NEW_VERSION}" --title "v${NEW_VERSION}" --notes-file -

  echo "🎉 mcphub.nvim v${NEW_VERSION} released! VitePress docs will auto-deploy from main."
  if [[ -n "$BACKEND_VERSION" ]]; then
    echo "Reminder: If mcp-hub@${BACKEND_VERSION} was published under --tag next, verify a bundled install and promote:"
    echo "  npm dist-tag add mcp-hub@${BACKEND_VERSION} latest"
  fi
else
  echo "Release canceled. Cleaning up local tag and commit..."
  git tag -d "v${NEW_VERSION}"
  git reset --hard HEAD~1
  echo "Cleanup complete. No changes were pushed."
fi
