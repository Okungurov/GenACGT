"""Makes BundledResources/references/fai/<genome>.fai from a mirror archive without unpacking it to disk:
   tar -xOf <genome>.tar.xz | python3 -I tools/fai_from_stream.py <genome>.fai   (prints the FASTA's MD5: compare it with known.json).
Byte for byte what samtools faidx writes (checked on hs37d5, GRCh38.d1.vd1, chm13v2.0 on 25 November 2026)."""
import hashlib
import sys

out = open(sys.argv[1], "w")
md5 = hashlib.md5()
offset = 0
name = None
length = seq_offset = line_bases = line_bytes = 0


def finish():
    if name is not None:
        out.write(f"{name}\t{length}\t{seq_offset}\t{line_bases}\t{line_bytes}\n")


for raw in sys.stdin.buffer:
    md5.update(raw)
    if raw.startswith(b">"):
        finish()
        name = raw[1:].split()[0].decode()
        length = 0
        line_bases = line_bytes = 0
        offset += len(raw)
        seq_offset = offset
        continue
    bases = len(raw.rstrip(b"\r\n"))
    if line_bases == 0 and bases > 0:
        line_bases, line_bytes = bases, len(raw)
    length += bases
    offset += len(raw)
finish()
out.close()
print(md5.hexdigest())
