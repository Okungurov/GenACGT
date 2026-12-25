#!/bin/zsh
# Brings a GitHub pull request onto this repository's main (17 December 2026).
#
#   tools/port_pr.sh <number>           the PR's commits, cherry-picked in order onto a new branch pr<number>-port in a worktree
#                                       of its own (.claude/worktrees/pr<number>-port), cut from main
#
# GitHub's history is a snapshot per release; tools/link_github.sh joins it to this one here, so a PR made on a GitHub release
# is a few commits on top of that release's local twin and cherry-picks cleanly where the code allows. A conflict stops the
# script with the files named: fix them in that worktree, `git cherry-pick --continue`, and carry on by hand. Nothing is
# pushed; main is never touched. Commits that change nothing (the empty step that links a release) are skipped.
set -euo pipefail
cd ${0:A:h:h}
n=${1:?usage: tools/port_pr.sh <pull request number>}
branch=pr$n-port; wt=.claude/worktrees/$branch
[[ -e $wt ]] && { echo "$wt exists: remove it first (git worktree remove --force $wt; git branch -D $branch)"; exit 1; }
tools/link_github.sh >/dev/null
git fetch -q origin "pull/$n/head:refs/remotes/pr/$n" 2>&1 | grep -v '^hint\|^  -' || true
head=refs/remotes/pr/$n
git rev-parse -q --verify $head >/dev/null || { echo "pull request $n not fetched"; exit 1; }
commits=()
for c in $(git rev-list --reverse --no-merges main..$head); do
  git diff-tree --quiet $c^ $c 2>/dev/null && continue   # an empty step
  commits+=$c
done
(( ${#commits} )) || { echo "nothing to bring: main has every change of pull request $n"; exit 0; }
echo "pull request $n: ${#commits} commit(s) on top of $(git merge-base main $head | cut -c1-8)"
git worktree add -q -b $branch $wt main
cd $wt
for c in $commits; do
  echo "  $(git log -1 --format='%h %an: %s' $c | cut -c1-110)"
  if ! git cherry-pick --allow-empty --keep-redundant-commits $c >/dev/null 2>&1; then
    echo
    echo "CONFLICT in: $(git diff --name-only --diff-filter=U | tr '\n' ' ')"
    echo "fix them in ${PWD}, then: git add <files> && git cherry-pick --continue, and cherry-pick the rest:"
    echo "  git cherry-pick ${c}..$(git rev-parse $head | cut -c1-8)   (commits after this one)"
    exit 2
  fi
done
echo "done: branch $branch in $PWD, $(git rev-list --count main..HEAD) commit(s) on main"
