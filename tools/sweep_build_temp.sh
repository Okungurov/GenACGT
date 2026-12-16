#!/bin/zsh
# swift build and swift test leave TemporaryDirectory.XXXXXX folders in the user's temporary folder, about seven a build,
# each empty or holding a .keep-directory: 13,278 of them by 16 December 2026 (15,000 entries to 1,744 once they went), and
# GenACGT lists that folder at launch (`DownloadTempFiles`). Those an hour old holding nothing or only the marker go;
# nothing else is touched.
zmodload zsh/files 2>/dev/null   # rm and rmdir as builtins: thousands of folders without a process each
tmp=$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null) || exit 0
[[ -d "$tmp" ]] || exit 0
for dir in "$tmp"/TemporaryDirectory.*(N/mm+60); do
  entries=("$dir"/*(DN))
  if (( ${#entries} == 1 )) && [[ ${entries[1]:t} == .keep-directory ]]; then rm -f "${entries[1]}"
  elif (( ${#entries} > 0 )); then continue; fi
  rmdir "$dir" 2>/dev/null
done
exit 0
