#!/usr/bin/env python3
"""Gene names for AlphaMissense's proteins, for the Health Report (AlphaMissense names a UniProt accession, not a gene).

Reads the UniProt accessions in AlphaMissense_hg38.tsv.gz (Google DeepMind, Zenodo record 10813168) and writes each
one's primary gene name from UniProt (CC BY 4.0) into BundledResources/health/alphamissense_genes.tsv:

    ACCESSION<TAB>GENE

No longer shipped (2 December 2026): the app makes the table on the Mac from UniProt (Kit HealthTables); kept to check it.

Usage: scripts/build_alphamissense_genes.py <AlphaMissense_hg38.tsv.gz> [uniprot.tsv]
  uniprot.tsv: UniProt's TSV of human entries with "Entry" and "Gene Names (primary)" (downloaded when not given:
  rest.uniprot.org/uniprotkb/stream?query=organism_id:9606&fields=accession,gene_primary&format=tsv).
"""
import gzip
import os
import sys
import urllib.request

here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(here, "BundledResources", "health", "alphamissense_genes.tsv")

proteins = set()
with gzip.open(sys.argv[1], "rt") as f:
    for line in f:
        if line.startswith("#"):
            continue
        proteins.add(line.split("\t", 6)[5])

if len(sys.argv) > 2:
    rows = open(sys.argv[2]).read().splitlines()
else:
    url = "https://rest.uniprot.org/uniprotkb/stream?query=organism_id:9606&fields=accession,gene_primary&format=tsv"
    rows = urllib.request.urlopen(url).read().decode().splitlines()
genes = {}
for row in rows[1:]:
    fields = row.split("\t")
    if len(fields) >= 2 and fields[1]:
        genes[fields[0]] = fields[1].split(" ")[0]

os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "w") as f:
    f.write("# UniProt (www.uniprot.org), CC BY 4.0: the primary gene name of each protein AlphaMissense scores\n")
    for accession in sorted(proteins):
        if accession in genes:
            f.write(f"{accession}\t{genes[accession]}\n")
print(f"{sum(1 for p in proteins if p in genes)} of {len(proteins)} proteins named -> {out}")
