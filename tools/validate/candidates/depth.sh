#!/bin/sh
# Reads at each marker (base quality 20, duplicates out), with and without a mapping-quality cut of 20.
# Note: samtools depth's -q is base quality and -Q mapping quality (mpileup's are the other way round).
# Usage: depth.sh <bam> <name> [m.bed]  -> name.mq0.depth, name.q20.depth
S=${SAMTOOLS:-samtools}; bed=${3:-m.bed}
$S depth -a -q 20 -Q 0 -b "$bed" "$1" > "$2.mq0.depth"
$S depth -a -q 20 -Q 20 -b "$bed" "$1" > "$2.q20.depth"
