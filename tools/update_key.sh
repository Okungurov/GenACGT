#!/bin/zsh
# GenACGT's own key for its updates: it signs a release's zip, and an installed copy takes only a zip signed so
# (Kit UpdateSignature). The private key lives in this Mac's login Keychain; nothing here prints it or writes it to a file.
#
#   tools/update_key.sh make            once: a new key into the Keychain; prints the public one, for UpdateSignature.keys
#   tools/update_key.sh backup          the key on the clipboard for 2 minutes, to paste into the Passwords app: do it once,
#                                       right after make (without the key, installed copies take no update by themselves again)
#   tools/update_key.sh restore         the key from the clipboard into the Keychain, on another Mac
#   tools/update_key.sh public          prints the public key
#   tools/update_key.sh sign <zip>      a release: GenACGT-<version>.zip.sig beside the zip; both go on the release's page
#   tools/update_key.sh check <zip>     whether installed copies would take it (no Keychain needed)
#
# macOS asks whether update_key may read the Keychain's item: Allow, not Always Allow.
set -euo pipefail
here=${0:A:h:h}
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
swiftc -parse-as-library -swift-version 6 -o "$tmp/update_key" "$here/tools/update_key.swift" "$here/Sources/GenACGTKit/UpdateSignature.swift"
"$tmp/update_key" "$@"
