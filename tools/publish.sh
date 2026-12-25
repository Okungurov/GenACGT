#!/bin/zsh
# Publishes a version to GitHub as one snapshot commit on its main, and keeps the books (17 December 2026).
#
#   tools/publish.sh <local commit> "<title>"           what would go: the files, what is new in them, and a check of the new lines
#                                                      for what must not be public. Changes nothing, sends nothing.
#   tools/publish.sh <local commit> "<title>" --push    the same, then pushes the snapshot to GitHub's main (a fast-forward, never
#                                                      forced), tags the local commit released/<new sha>, and links the two histories
#
# GitHub's main is a snapshot per release (the whole history is kept here): the snapshot has the files of <local commit> and the
# title as its only message, on top of GitHub's main. Only main is pushed: no release page, no tag, no Homebrew cask, so no
# installed copy of GenACGT is offered anything (a release is made by hand, after this). That release needs
# GenACGT-<version>.zip and the .sig beside it (`tools/update_key.sh sign <zip>`, then `check <zip>`): without the .sig
# installed copies refuse the zip. The push is the one step that
# cannot be taken back: read the list first.
set -euo pipefail
cd ${0:A:h:h}
commit=${1:?usage: tools/publish.sh <local commit> "<title>" [--push]}; title=${2:?a title, as "GenACGT 26.4.2 beta: what is new"}
push=0; [[ ${3:-} == --push ]] && push=1
export GIT_NO_REPLACE_OBJECTS=1          # the real GitHub commits, not their links to this history
git fetch -q origin 2>&1 | grep -v '^hint\|^  -' || true
local_commit=$(git rev-parse --verify "$commit^{commit}")
github=$(git rev-parse origin/main)
gh_short=$(git rev-parse --short=7 $github)
twin=$(git rev-list -1 "released/$gh_short" 2>/dev/null || true)
[[ -n $twin ]] || { echo "GitHub's main ($gh_short) has no local twin (tag released/$gh_short): a change on GitHub not brought here yet (tools/port_pr.sh)"; exit 1; }
git merge-base --is-ancestor $twin $local_commit || { echo "$commit is not built on the last release ($gh_short = local $(git rev-parse --short $twin))"; exit 1; }
tree=$(git rev-parse "$local_commit^{tree}")
[[ $tree == $(git rev-parse "$github^{tree}") ]] && { echo "nothing new: GitHub's main has these files already"; exit 0; }
echo "from  : local $(git rev-parse --short $local_commit)  $(git log -1 --format=%s $local_commit | cut -c1-80)"
echo "onto  : GitHub $gh_short  ($(git rev-list --count $twin..$local_commit) local commits since)"
echo "title : $title"
echo
git diff --stat $github $tree | tail -4

# The new lines, looked through for what a public repository must not carry.
bad=0
files=$(git diff --name-only --diff-filter=AM $github $tree)
hits=$(echo "$files" | grep -iE '\.(bam|cram|bai|crai|fastq|fq|vcf|gvcf|sqlite|sqlite3|db|xlsx|zip|tar|gz|pem|key|p12|env)(\.gz)?$|\.DS_Store$' || true)
if [[ -n $hits ]]; then echo; echo "FILES that look like data or secrets:"; echo "$hits" | sed 's/^/  /'; bad=1; fi
big=$(git diff --raw --diff-filter=AM $github $tree | awk '{print $4" "$6}' | while read blob fname; do sz=$(git cat-file -s $blob); (( sz > 5000000 )) && echo "  $((sz/1000000)) MB $fname"; done || true)
if [[ -n $big ]]; then echo; echo "FILES over 5 MB:"; echo "$big"; bad=1; fi
added=$(git diff -U0 --no-color $github $tree | grep -E '^\+' | grep -vE '^\+\+\+' || true)
for pattern in '/Users/[A-Za-z0-9._-]+' '(^|[^A-Za-z0-9])(GFX|GFXC)[0-9]{6,7}([^0-9]|$)' '(^|[^A-Za-z0-9])NG[0-9]{8}([^0-9]|$)' '(^|[^A-Za-z0-9])DN[0-9]{6}([^0-9]|$)' '(^|[^A-Za-z0-9])GRC[0-9]{9}([^0-9]|$)' '(^|[^A-Za-z0-9])GS[0-9]{6}([^0-9]|$)' '(^|[^A-Za-z0-9])UL[A-Z]ED[A-Z]{1,3}[0-9]{4,6}([^0-9]|$)' '(^|[^A-Za-z0-9])TS[A-Z]{2}[0-9]{4}([^0-9]|$)' '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[a-z]{2,}' '\.lan([^A-Za-z]|$)'; do
  found=$(echo "$added" | grep -E -- "$pattern" | cut -c1-140 | head -5 || true)
  if [[ -n $found ]]; then echo; echo "NEW LINES matching $pattern:"; echo "$found" | sed 's/^/  /'; bad=1; fi
done
# The person's own list of private words (names, kit IDs, nicknames; ~/.config/genacgt/private-tokens.txt, outside every
# repository, as genacgt-measurements' check-private uses): 19 December 2026, a real kit ID in a test and a surname in comments
# passed the patterns above. The token is not printed, only the line's start with it masked.
tokens=${GENACGT_PRIVATE_TOKENS:-$HOME/.config/genacgt/private-tokens.txt}
if [[ -r $tokens ]]; then
  while IFS= read -r token; do
    [[ -z $token || $token == \#* ]] && continue
    found=$(echo "$added" | grep -iF -- "$token" | head -3 || true)
    if [[ -n $found ]]; then echo; echo "NEW LINES with a word from the private list (shown masked):"; echo "$found" | sed "s/$(printf '%s' "$token" | sed 's/[][\\.*^$/]/\\&/g')/<private>/Ig" | cut -c1-140 | sed 's/^/  /'; bad=1; fi
  done < $tokens
  # And the whole tree, not only the new lines (23 December 2026: a real kit's number had been in a test since the first release).
  # Whole words, so "Popover" is no surname; the list's path beginnings ("/Users/") are for the new lines only. File and line, no word.
  whole=$(git grep -n -I -i -w -F -f <(grep -vE '^#|/|^[[:space:]]*$' $tokens) $tree -- 2>/dev/null | cut -d: -f2,3 | sort -u || true)
  if [[ -n $whole ]]; then echo; echo "THE TREE holds a word from the private list (file:line):"; echo "$whole" | head -20 | sed 's/^/  /'; bad=1; fi
else
  echo; echo "(no private list at $tokens: names and kit IDs outside the patterns are not checked)"
fi
echo
(( bad )) && echo "CHECK: something above looks private or heavy: read it before any push (a lab's kit ID in a test is fine if it is invented)" || echo "CHECK: the new lines show no data files, big files, kit IDs, paths, or addresses, the tree no private word"
(( push )) || { echo "(dry run: nothing was changed or sent; add --push to publish)"; exit 0; }
(( bad )) && [[ ${PUBLISH_ANYWAY:-} != 1 ]] && { echo "not pushed: PUBLISH_ANYWAY=1 after reading the list"; exit 3; }

snapshot=$(echo "$title" | git commit-tree $tree -p $github)
echo "snapshot $(git rev-parse --short $snapshot)"
git push origin "${snapshot}:refs/heads/main"
git tag -a "released/$(git rev-parse --short=7 $snapshot)" $local_commit -m "This commit is on GitHub main as $(git rev-parse --short=7 $snapshot) ($title): the same files."
git fetch -q origin
unset GIT_NO_REPLACE_OBJECTS
tools/link_github.sh
echo "published. A release page and the Homebrew cask are separate: the version here is $(plutil -extract CFBundleShortVersionString raw Info.plist.in)."
