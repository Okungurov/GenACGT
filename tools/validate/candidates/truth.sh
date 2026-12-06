#!/bin/sh
# Names of every pair with a primary read on a YFull marker of chrY (m.bed) or on chrM, any mapping quality.
# Usage: truth.sh <bam> <out.names> [m.bed]
S=${SAMTOOLS:-samtools}; b=$1; out=$2; bed=${3:-m.bed}
{ $S view -F 0x900 -L "$bed" "$b" chrY | cut -f1; $S view -F 0x900 "$b" chrM | cut -f1; } | LC_ALL=C sort -u -S 4G > "$out.tmp" && mv "$out.tmp" "$out"
