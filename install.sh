#!/bin/sh
# Links the devstack and rexagents skills and the palette actions into your home folder.
#   ./install.sh             stop if a different file or folder is in the way
#   ./install.sh --replace   move it to ~/rex-devtools-backup-<time> first
# You can run it again. The links point into this folder: run it again after you move the folder.
set -eu

repo=$(cd "$(dirname "$0")" && pwd -P)
replace=no
case "${1:-}" in
  "") ;;
  --replace) replace=yes ;;
  *) echo "Usage: ./install.sh [--replace]" >&2; exit 2 ;;
esac
backup="$HOME/rex-devtools-backup-$(date +%Y%m%d-%H%M%S)"
rex_config="$HOME/.config/rex"

links() {
  echo "$repo/devstack|$HOME/.agents/skills/devstack"
  echo "$repo/devstack|$HOME/.claude/skills/devstack"
  echo "$repo/rexagents|$HOME/.claude/skills/rexagents"
  echo "$repo/devstack/rex/actions.lua|$rex_config/devstack.lua"
  echo "$repo/devtools/rex/devtools.lua|$rex_config/devtools.lua"
}

# Check everything first, so that a stop changes nothing. An old link is safe to replace.
if [ "$replace" = no ]; then
  blocked=$(links | while IFS='|' read -r _ to; do if [ -e "$to" ] && [ ! -L "$to" ]; then echo "  $to"; fi; done)
  if [ -n "$blocked" ]; then
    echo "These are not links, so nothing was changed:" >&2
    echo "$blocked" >&2
    echo "Run ./install.sh --replace to move them to a backup folder." >&2
    exit 1
  fi
fi

links | while IFS='|' read -r from to; do
  mkdir -p "$(dirname "$to")"
  if [ -e "$to" ] && [ ! -L "$to" ]; then
    # The folder names keep two files with the same name apart.
    keep="$backup${to#"$HOME"}"
    mkdir -p "$(dirname "$keep")"
    mv "$to" "$keep"
    echo "moved   $to -> $keep"
  fi
  ln -sfn "$from" "$to"
  echo "linked  $to"
done

init="$rex_config/init.lua"
touch "$init"
for name in devstack devtools; do
  if ! grep -Eq "^[[:space:]]*require *\(?[\"']$name[\"']" "$init"; then
    # Start on a new line if the file does not end with one.
    [ -z "$(tail -c 1 "$init")" ] || echo >> "$init"
    echo "require(\"$name\")" >> "$init"
    echo "added   require(\"$name\") to $init"
  fi
done

if command -v rex >/dev/null 2>&1; then
  rex config check >/dev/null
  rex config reload >/dev/null
  echo "Rex loaded the actions. Open the command palette and type: project"
else
  echo "rex is not in PATH. Run in a Rex terminal: rex config check && rex config reload"
fi
