#!/bin/zsh
# Which versions are published, and which local commit each GitHub release was made from (17 December 2026).
#   tools/releases.sh        a table: GitHub commit, its local twin (tag released/<sha>), the date and the title
# GitHub's main is a snapshot per release; see tools/link_github.sh. The last lines say what is only here.
set -euo pipefail
cd ${0:A:h:h}
export GIT_NO_REPLACE_OBJECTS=1
printf '%-9s %-9s %-7s %-11s %s\n' GitHub local release date title
for gh in $(git rev-list --reverse origin/main); do
  s=$(git rev-parse --short=7 $gh)
  twin=$(git rev-list -1 "released/$s" 2>/dev/null | cut -c1-7 || true)
  tag=$(git tag --points-at $gh 2>/dev/null | grep -v '^released/' | head -1 || true)
  printf '%-9s %-9s %-7s %-11s %s\n' $s "${twin:--}" "${tag:--}" "$(git log -1 --format='%cs' $gh)" "$(git log -1 --format='%s' $gh | cut -c1-62)"
done
unset GIT_NO_REPLACE_OBJECTS
last=$(git rev-list -1 "released/$(git rev-parse --short=7 origin/main)" 2>/dev/null || true)
echo
echo "in this folder: version $(plutil -extract CFBundleShortVersionString raw Info.plist.in) $(plutil -extract GenACGTStage raw Info.plist.in), $(git rev-parse --short HEAD)"
if [[ -n $last ]]; then
  echo "published last: $(git rev-parse --short origin/main) = local $(git rev-parse --short $last); $(git rev-list --count $last..main) commit(s) since are only here"
else
  echo "the latest GitHub commit has no local twin: git fetch origin, tools/link_github.sh"
fi
