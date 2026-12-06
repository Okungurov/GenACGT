#!/usr/bin/env python3
"""The fingerprint of a FASTQ file's reads, whatever their order: each read's name (without /1 or /2 and the comment), bases and
qualities hashed, the hashes summed mod 2^64, and counted. Two files with the same reads give the same line, so a FASTQ GenACGT
wrote back out of a BAM can be checked against the lab's own, which is in another order, compressed otherwise, and named with /1.

    gzip -dc R1.fastq.gz | tools/fastq_fingerprint.py [label]
"""
import hashlib
import sys

label = sys.argv[1] if len(sys.argv) > 1 else "-"
total = 0
count = 0
stream = sys.stdin.buffer
blake = hashlib.blake2b
while True:
    name = stream.readline()
    if not name:
        break
    seq = stream.readline().rstrip(b"\n")
    stream.readline()
    qual = stream.readline().rstrip(b"\n")
    key = name[1:].split(None, 1)[0]
    if key.endswith(b"/1") or key.endswith(b"/2"):
        key = key[:-2]
    total = (total + int.from_bytes(blake(key + b"\t" + seq + b"\t" + qual, digest_size=8).digest(), "little")) & 0xFFFFFFFFFFFFFFFF
    count += 1
print(f"{label}\t{count}\t{total:016x}")
