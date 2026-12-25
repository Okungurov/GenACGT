#!/bin/zsh
# Joins GitHub's history to this one, here only (17 December 2026).
#
# GitHub's main is a snapshot per release; this repository keeps the whole history. Each GitHub release commit has the same
# files as one local commit, marked by the tag released/<GitHub short sha>. `git replace` makes git read the GitHub commit as
# one sitting on that local one: each GitHub release commit gets the local commit as its parent (`git replace --graft`, same
# files, so an empty step), so `git merge-base main origin/main` finds the local commit, `git log origin/main..main` says what
# is not released, and a pull request made on a GitHub release can be rebased or cherry-picked onto main (tools/port_pr.sh).
#
# Nothing is sent anywhere: replace refs stay in this repository's .git (refs/replace) and are never pushed. Run again after
# `git fetch` or a new `released/*` tag; safe to repeat. `tools/link_github.sh --undo` takes the links away.
set -euo pipefail
cd ${0:A:h:h}
if [[ ${1:-} == --undo ]]; then
  git for-each-ref --format='%(refname:strip=2)' refs/replace | while read sha; do git replace -d $sha >/dev/null; done
  echo "links removed"; exit 0
fi
n=0
for tag in $(git tag -l 'released/*'); do
  gh=${tag#released/}
  # The real GitHub commit, whatever replacement is now in place.
  full=$(GIT_NO_REPLACE_OBJECTS=1 git rev-parse --verify -q "$gh^{commit}" 2>/dev/null) || { echo "skip $tag: $gh is not fetched (git fetch origin)"; continue; }
  local_commit=$(git rev-list -1 $tag)
  [[ $full == $local_commit ]] && continue
  if [[ $(GIT_NO_REPLACE_OBJECTS=1 git rev-parse "$full^{tree}") != $(git rev-parse "$local_commit^{tree}") ]]; then
    echo "NOT LINKED $tag: its files differ from GitHub's $gh"; continue
  fi
  git replace -f --graft $full $local_commit
  n=$((n + 1))
done
echo "linked $n release(s); git merge-base main origin/main: $(git merge-base main origin/main 2>/dev/null | cut -c1-8)"
