#!/bin/zsh
# Runs the in-app self-test against a fresh store in /tmp. Exit code 0 when every check passed.
# Usage: tools/selftest.sh [path of GenACGT.app]
set -u
rm -rf ~/Library/Saved\ Application\ State/com.genacgt.app.savedState
store=/tmp/GenACGT-self.sqlite
rm -f $store $store-shm $store-wal
APP_STORE=$store ${1:-/Applications/GenACGT.app}/Contents/MacOS/GenACGT --selftest
