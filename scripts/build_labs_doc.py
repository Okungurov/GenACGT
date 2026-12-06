#!/usr/bin/env python3
"""Writes docs/LABS.md from BundledResources/labs/catalog.json: the labs and capture panels GenACGT knows."""
import json, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
d = json.loads((root / "BundledResources/labs/catalog.json").read_text())
out = ["# Labs and panels GenACGT knows", "",
       "Made from `BundledResources/labs/catalog.json` by `scripts/build_labs_doc.py`: change the file, then run the script.",
       "A lab is told by its kit-ID pattern; a capture panel by the words a lab's report uses. Another lab or panel is one more",
       "line in the file, with no change to the code. Entries marked a guess rest on few kits.", "",
       "## Labs", "", "| Lab | Tests | Kit ID | Notes |", "| --- | --- | --- | --- |"]
for lab in d["labs"]:
    name = f"[{lab['name']}]({lab['site']})" if lab.get("site") else lab["name"]
    kit = "`" + lab["kitID"].replace("|", "\\|") + "`" if lab.get("kitID") else "told otherwise"
    out.append(f"| {name} | {', '.join(lab['tests'])} | {kit} | {lab.get('note', '')} |")
out += ["", "## Enrichment (capture) panels", "",
        "A library enriched by hybridisation capture reads chosen sites, not the whole genome: GenACGT marks the kit Capture, never",
        "low pass, and shows no genome-wide coverage for it.", "",
        "| Panel | Sites | What it is | Source |", "| --- | --- | --- | --- |"]
for p in d["panels"]:
    out.append(f"| {p['name']} | {p['snps']} | {p['about']} | {p.get('source', '')} |")
out += ["", "## Where the words come from", "",
        "A report is read for these words (lower case): capture " + ", ".join(f"`{w}`" for w in d["report"]["capture"]) +
        "; ancient DNA " + ", ".join(f"`{w}`" for w in d["report"]["ancient"]) + ".", ""]
(root / "docs/LABS.md").write_text("\n".join(out))
print("docs/LABS.md written")
