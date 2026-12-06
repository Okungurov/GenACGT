# What GenACGT's exports are for

Generate › Microarray (`ExportSheet`, Kit `Pipelines.ExportOutput`). GenACGT sends nothing anywhere: every file is
written into the kit's Results for the person to upload where they choose. Which services take which file was read
from their pages on 12 November 2026; check before relying on it.

| Export | File | What it is for | Who takes it |
| --- | --- | --- | --- |
| 23andMe v5 | `…23andMe_v5.txt` | Raw data in 23andMe's table, GRCh37 positions: DNA matches and chip-based reports | MyHeritage, FTDNA Family Finder (transfer: 23andMe V3–V5), Genotek, Genetic Genie, SelfDecode, most chip tools |
| GEDmatch | `…GEDmatch.txt` + `.zip` | The same table zipped, as GEDmatch's upload asks | GEDmatch |
| Panel VCF | `…panel.vcf` | The chip's sites plus every Y marker and the whole mitochondrion, in Genotek's style: a small VCF of what genealogy reads | Tools that read a chip VCF (Genotek's style); the person's own record |
| Whole-genome VCF | `…genome.vcf.gz` + `.tbi` | Every variant found (variants only): health reports elsewhere | GenVue (Genetic Genie), Gene2Rx, SelfDecode (some WGS VCFs), Ancestrify (≤ 1 GB), VarSome Clinical (professional, GRCh38) |
| Whole-genome gVCF | `…genome.g.vcf.gz` + `.tbi` | Every base read: variants, and the reference's bases between them in blocks (read by 1–9 reads, or by 10 or more); no line means not read | Almost no consumer service (Genome Computer's API takes one). For the person's archive, research, calling again with other kits, and for knowing a site was read as the reference, not missed |

## Where "23andMe v5" comes from

It is not a standard anyone wrote down. It is the layout of the raw data file 23andMe lets its customers download:
plain text, `#` comment lines at the top, then one SNP per line, tab-separated: rsID (or 23andMe's own `i…` ID),
chromosome, position on GRCh37, and the two-letter genotype (`--` for no call). "v5" names the chip, not the file:
23andMe's chips were Illumina's HumanHap550 (v2, 2007), OmniExpress (v3, 2010), HTS iSelect HD (v4, 2013), and the
Global Screening Array (v5, from August 2017, about 639,000 lines). Since the file has the same columns on every chip,
the version says which SNPs are in it.

23andMe was one of the first companies to give customers their raw data, so other services read this layout:
MyHeritage (23andMe v5 since September 2018), FamilyTreeDNA's autosomal transfer (V3, V4, V5), Genotek, and GEDmatch.
So do tools: PLINK 1.9 reads and writes it (`--23file`, `--recode 23`), and WGS Extract and GenACGT write it from a
genome. A file made from a genome holds the same SNPs as the chip, but some services flag files that did not come from
a chip, and MyHeritage asks for the file as the lab made it. GenACGT's file says in its header that GenACGT made it.

The other labs' chip files hold the same four facts in other layouts, so "23andMe format" is often said of any of them
after the first company to give customers their data:

| Lab | Layout |
| --- | --- |
| 23andMe | Tab-separated, no quotes, `#` header: rsid, chromosome, position, genotype |
| FTDNA Family Finder | CSV with a header line `RSID,CHROMOSOME,POSITION,RESULT`, no `#` lines; named like `37_<name>_Chrom_Autoso_<date>.csv` |
| MyHeritage (chip, MHv1.0) | CSV with quoted values and the same header as FTDNA's, after `##fileformat=MyHeritage`, `##chip=GSA`, `##reference=build37` |
| MyHeritage (now) | Its help page describes a tab-separated file with two allele columns (`rsID, Chromosome, Position, Allele 1, Allele 2`) |
| AncestryDNA | Tab-separated with two allele columns |

GenACGT reads all of these (`ChipTest`: one genotype column or two allele columns, tab or comma). On one kit of each
(21 November 2026), by chromosome and position: 23andMe v5 640,812, MyHeritage 609,299, FTDNA 627,818; 23andMe and
MyHeritage share 519,385, MyHeritage and FTDNA 577,477 (95% of MyHeritage's), all three 516,342. 23andMe v5 is
Illumina's Global Screening Array with 23andMe's own SNPs added, and MyHeritage's header says `chip=GSA`; FTDNA's
chip is not named in its file. FTDNA's blog (9 January 2026) says MyHeritage moved its autosomal test to low-coverage
WGS and FTDNA began next-generation sequencing for Family Finder in 2025; a transfer guide says FTDNA cannot take
MyHeritage kits tested after 7 May 2025.

## Why both VCFs

A VCF of variants only cannot tell "this person has the reference's base" from "this site was not read": a service
reading it takes every missing site as the reference. That is fine at 30x for most of the genome and wrong in gaps,
low-coverage stretches, and a cut-out Y or MT. The gVCF keeps the difference (about 300 MB at 30x, against 190 MB).
GenACGT's own Health Report needs neither: it reads the BAM at its sites (ClinVar, PharmCAT, AlphaMissense, Cyrius),
and so knows the reads at each one.

## Not in the app yet

- Sending a file to a service from GenACGT: the person uploads it themselves.
- Outside services with their own consent (AlphaGenome, Ensembl VEP, SpliceAI-lookup, gnomAD): planned, story S-036.
