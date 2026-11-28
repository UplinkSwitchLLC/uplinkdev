#!/bin/bash
# Turns a tree of the upstream app into a tree of this one, by name and by nothing else.
#
#   ./Tools/rebrand.sh
#
# This fork is called UplinkDev. Upstream is Unified Dev, from akira-foundation, and it moves
# by a hundred commits a week, so the rename cannot be a one-off edit somebody made by hand:
# the next upstream merge would bring every old name back and conflict in every file it
# touched. It is a deterministic rewrite instead. Run on upstream's tree it produces the tree
# this fork was cut from, so taking upstream's work is
#
#   git switch -C vendor/upstream upstream/develop
#   ./Tools/rebrand.sh && git add -A && git commit -m "chore: rebrand upstream"
#   git switch develop && git merge vendor/upstream
#
# and the only conflicts left are in files this fork really changed.
#
# What it rewrites: the display name, the module and bundle name, the lower case identifier
# (URL scheme, database file, MCP server name, temporary directories), and the bundle id
# prefix. The UD_ environment prefix is left alone, since it abbreviates both names.
#
# What it leaves: CHANGELOG.md, which is upstream's history and is true as written; LICENSE;
# NOTICE.md, which has to name upstream to credit it; and every link to upstream's own
# repository in prose, which goes on naming the repository it points at. Recorded fixtures are
# rewritten with the rest, because the tests beside them quote what they hold.
#
# It also moves upstream's GitHub workflows out of the directory GitHub runs, for the reason
# written beside that step.
#
# It is idempotent. A second run finds nothing, and says so.

set -euo pipefail
cd "$(dirname "$0")/.."

upstream_repository='akira-foundation/unified-dev-swift'
held='@@UPSTREAM-REPOSITORY@@'

# Whole files at a time, because the name is sometimes broken across a line: a wrapped
# paragraph, a string continued with a backslash, two literals joined with a plus. The first
# rule puts those back together and takes the following space with it.
names="
  s{Unified([ \\t]*(?:\\\\|\")?[ \\t]*\\n[ \\t]*(?:#|//|\\*|\\+ \"|>)?[ \\t]*)Dev\\b ?}{UplinkDev\$1}g;
  s{type:Unified\\|plain: \\|type:Dev}{type:UplinkDev}g;
  s{\"delta\":\"nifieddev\"}{\"delta\":\"plinkdev\"}g;
  s{io\\.akira\\.unifieddev}{com.uplinkswitch.uplinkdev}g;
  s{io-akira-unifieddev}{com-uplinkswitch-uplinkdev}g;
  s{Unified[-_ ]?Dev}{UplinkDev}g;
  s{Unifieddev}{Uplinkdev}g;
  s{unifiedDev}{uplinkDev}g;
  s{UNIFIED[-_ ]?DEV}{UPLINKDEV}g;
  s{unified[-_ ]?dev}{uplinkdev}g;
  s{\\.github/workflows}{.github/upstream-workflows}g;
"

# A link to upstream's repository in prose goes on pointing at upstream. In code the same
# string is only ever sample data, a clone address in a test or a pull request in a gallery,
# and there it is renamed with everything else so that the sample and what is expected of it
# still agree.
prose="
  s{\\Q$upstream_repository\\E}{$held}g;
  $names
  s{\\Q$held\\E}{$upstream_repository}g;
"

untouched=(
  ':!Tools/rebrand.sh'
  ':!CHANGELOG.md'
  ':!LICENSE'
  ':!NOTICE.md'
)

patterns=(-e 'Unified[-_ ]?Dev' -e 'Unifieddev' -e 'unifiedDev' -e 'UNIFIED[-_ ]?DEV'
          -e 'unified[-_ ]?dev' -e 'io[.-]akira[.-]unifieddev' -e 'Unified[ "\\]*$'
          -e 'type:Unified' -e 'nifieddev' -e '\.github/workflows')

rewrite_for() {
  case "$1" in
    Sources/*|Tests/*) printf '%s' "$names" ;;
    *) printf '%s' "$prose" ;;
  esac
}

echo "==> contents"
changed=0
while IFS= read -r -d '' file; do
  [ -L "$file" ] && continue
  before="$(cksum < "$file")"
  perl -0pi -e "$(rewrite_for "$file")" "$file"
  if [ "$before" != "$(cksum < "$file")" ]; then changed=$((changed + 1)); fi
done < <(git grep --untracked -I -l -z -E "${patterns[@]}" -- . "${untouched[@]}" || true)
echo "  $changed files rewritten"

echo "==> symbolic links"
relinked=0
while IFS= read -r link; do
  [ -L "$link" ] || continue
  old="$(readlink "$link")"
  new="$(printf '%s' "$old" | perl -pe "$names")"
  if [ "$old" != "$new" ]; then
    ln -sfn "$new" "$link"
    relinked=$((relinked + 1))
  fi
done < <(git ls-files -s | awk '$1 == "120000" { sub(/^[^\t]*\t/, ""); print }')
echo "  $relinked links repointed"

echo "==> paths"
# Deepest first, and one path component at a time, so a directory is still where the list
# says it is when its own turn comes.
moved=0
while IFS= read -r path; do
  [ -e "$path" ] || [ -L "$path" ] || continue
  base="$(basename "$path")"
  renamed="$(printf '%s' "$base" | perl -pe "$names")"
  [ "$base" = "$renamed" ] && continue
  git mv "$path" "$(dirname "$path")/$renamed"
  moved=$((moved + 1))
done < <(
  git ls-files -- . "${untouched[@]}" \
    | awk -F/ '{ path = ""; for (i = 1; i <= NF; i++) { path = (i == 1 ? $i : path "/" $i); print NF - i "\t" i "\t" path } }' \
    | sort -u -k3 \
    | sort -t "$(printf '\t')" -k2,2nr \
    | cut -f3
)
echo "  $moved paths moved"

echo "==> upstream's workflows"
# Upstream's GitHub Actions build on macOS runners on every push to develop and main, and hold
# three of them every night. This fork lives on GitLab and is only mirrored to GitHub, where
# those same files would start billing a private repository at ten times the Linux rate for
# builds nobody reads. Out of the directory GitHub looks in, they are documentation of how
# upstream gates a merge, and that is all they are here.
if [ -d .github/workflows ]; then
  git mv .github/workflows .github/upstream-workflows
  moved=$((moved + 1))
  echo "  moved out of the directory GitHub runs"
fi

if [ "$changed" -eq 0 ] && [ "$relinked" -eq 0 ] && [ "$moved" -eq 0 ]; then
  echo "Nothing to rebrand."
fi
