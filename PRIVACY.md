# Privacy

GenACGT is a program that runs on your Mac. Its maintainer runs no server and receives nothing from it: no account, no
telemetry, no identifier of your Mac, no copy of your files, results, or kits. The maintainer is therefore neither a
controller nor a processor of your data under the UK GDPR; you hold your own data, on your own Mac.

## What stays on your Mac

Your genome files, the files GenACGT makes from them, and the database it keeps (kit cards, haplogroups, health
findings if you turn Health Reports on, the kits' history) live on your disks. Genetic data is special category data:
keep your Mac, its backups, and any folder you share it into as safe as you would keep a medical record.
`docs/DATA.md` lists everything the database holds and what it leaves out. GenACGT › Uninstall GenACGT… removes what
GenACGT keeps for itself and never deletes a kit's files.

## What leaves your Mac

Only requests for public data, made when you ask for them, when a kit you open needs them, or on the schedule below.
The server that answers sees your IP address and what was asked for, as with any download, and is told nothing about a
kit.

- Downloads in Settings › References and Settings › Health: reference genomes and aligner indexes (Zenodo, NCBI, EBI,
  UCSC, the T2T Consortium on AWS, the NCI GDC), the YFull and YBrowse data, ClinVar, PharmCAT and its Java (GitHub,
  Adoptium), Cyrius (the Python Package Index), AlphaMissense (Zenodo).
- The reference genome a kit's BAM or CRAM is aligned to, when the Reference Genome folder doesn't have it: fetched by
  itself as the kit opens (from the Trash when it is there, else GenACGT's mirror on Zenodo, else the genome's own source), since the kit can't be read
  without it.
- A check of the YFull trees' versions (GitHub), every 6 hours.
- Once a week a request to GitHub for GenACGT's newest release, with the app's version number. Settings › General turns
  it off.
- Messages about a run, only if you turn them on in Settings › General › Phone: sent by the Messages app on your Mac to
  the number you typed, saying how a run is going, never a finding.

GenACGT uploads no genome, genotype, haplogroup, or health result anywhere. The Export sheet writes files for you to
upload yourself to a service you choose (GEDmatch, MyHeritage, a health-report site); what that service does with them
is under its own terms.

## Problem reports are public

Help › Make Problem Report… and Copy Error Report… put a text on your clipboard. It holds no names, paths, kit numbers,
or genotypes (your kit is called K-…). GenACGT sends nothing: you read it and, if you wish, paste it into a GitHub
issue. A GitHub issue is **public** and stays on GitHub even if you delete it. Do not add your name, kit ID,
haplogroups, or any health result to it.

## Someone else's DNA

A kit of a relative or another person is your responsibility: have their consent. GenACGT records who consented and
when for a kit's Health Report. Health Reports are for research and education, not for medical decisions; see the
Health tab in Settings.

## Questions

Open an issue on GitHub (without personal data) or write to the maintainer through the address on the GitHub profile.
