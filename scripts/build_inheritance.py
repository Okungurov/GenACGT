#!/usr/bin/env python3
"""How each gene's diseases are inherited, from Orphanet (CC BY 4.0), for the Health Report's Carrier Status.

Joins Orphanet's genes of rare diseases (en_product6.xml: a disorder's genes, kept only where germline mutations in
the gene cause it) with their inheritance (en_product9_ages.xml), into one line per gene:

    GENE<TAB>AR,AD,XLR,XLD,MT,Y

Usage: scripts/build_inheritance.py [folder with the two XML files]   (without one, downloads them)
Writes BundledResources/health/orphanet_inheritance.tsv, with Orphanet's release date and licence in its header.
No longer shipped (2 December 2026): the app makes the same table on the Mac (Kit HealthTables); kept to check it.
"""
import collections
import os
import sys
import urllib.request
import xml.etree.ElementTree as ET

here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
out = os.path.join(here, "BundledResources", "health", "orphanet_inheritance.tsv")
urls = {"p6": "https://www.orphadata.com/data/xml/en_product6.xml", "p9": "https://www.orphadata.com/data/xml/en_product9_ages.xml"}

def load(name):
    if len(sys.argv) > 1:
        return ET.parse(os.path.join(sys.argv[1], f"{name}.xml")).getroot()
    with urllib.request.urlopen(urls[name]) as response:
        return ET.fromstring(response.read())

p6, p9 = load("p6"), load("p9")
# Germline mutations in the gene cause the disorder (not a susceptibility, a candidate, a somatic or fusion role).
causing = ("Disease-causing germline mutation(s) in", "Disease-causing germline mutation(s) (loss of function) in",
           "Disease-causing germline mutation(s) (gain of function) in")
modes = {"Autosomal recessive": "AR", "Autosomal dominant": "AD", "Semi-dominant": "AD", "X-linked recessive": "XLR",
         "X-linked dominant": "XLD", "Mitochondrial inheritance": "MT", "Y-linked": "Y"}

inheritance = {}
for disorder in p9.iter("Disorder"):
    code = disorder.findtext("OrphaCode")
    found = {modes[t.findtext("Name")] for t in disorder.iter("TypeOfInheritance") if t.findtext("Name") in modes}
    if code and found:
        inheritance[code] = found

genes = collections.defaultdict(set)
for disorder in p6.iter("Disorder"):
    code = disorder.findtext("OrphaCode")
    for association in disorder.iter("DisorderGeneAssociation"):
        if association.findtext("DisorderGeneAssociationType/Name") not in causing:
            continue
        symbol = association.findtext("Gene/Symbol")
        if symbol and code in inheritance:
            genes[symbol] |= inheritance[code]

order = ["AR", "AD", "XLR", "XLD", "MT", "Y"]
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "w") as f:
    f.write(f"# Orphanet {p6.get('date', '')[:10]} (www.orpha.net), CC BY 4.0: how each gene's diseases are inherited, "
            "from en_product6 (disease-causing germline mutations) and en_product9 (type of inheritance)\n")
    for gene in sorted(genes):
        f.write(gene + "\t" + ",".join(m for m in order if m in genes[gene]) + "\n")
print(f"{len(genes)} genes -> {out}")
