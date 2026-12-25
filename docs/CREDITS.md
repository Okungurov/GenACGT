# Credits

GenACGT is a small app on top of a great deal of other people's work. The programs that read and align a genome, the
trees that place a Y chromosome and a mitochondrion, the reference genomes, the public databases, and the truth sets
that tell whether any of it is right were made by others, over decades, and given away. GenACGT would be nothing
without them. Everything it ships, downloads, ports, or learned from is listed here with its authors, a link, the
paper to cite, and its licence. If something is missing, it is a mistake: please open an issue.

The same list, with the licence texts, travels inside the app (`Licenses/NOTICES.txt`, copied into
`Contents/Resources/Licenses` by `build.sh`): GenACGT › About GenACGT names them with links, and Help › Licences and
Notices (⌥⌘L) shows the folder. The source of each program shipped as a binary goes with each GitHub release
(`tools/release_sources.sh`).

## Authors

- **Oleg Kungurov**: the idea, the design, every decision, and the testing on real kits (M5 Pro and M1 Pro).
- **Claude (Anthropic)**: wrote the code with the author, in [Claude Code](https://claude.com/claude-code).

GenACGT is free software under the GNU General Public License, version 3 (`LICENSE`), the licence of
Cyrius, which it builds on, and of WGS Extract, whose idea it carries on.

## Thank you, Randy Harr

GenACGT would not exist without **[WGS Extract](https://wgsextract.github.io)** and **Randy Harr**, who has led it since
2020 (it was begun by the author known as City Farmer, 2018–2020). Without Randy, Oleg would hardly have been drawn
into this at all. WGS Extract showed what a person can do with their own sequencing data on their own computer, and
that is the idea GenACGT carries on. Thank you, Randy.

What GenACGT owes to WGS Extract:

- Its settings for the mitochondrion's pileup, and its Stats page as the model for GenACGT's statistics; the Stats
  reports WGS Extract wrote beside a BAM are read and kept.
- Until 24 December 2026 GenACGT also carried its 23andMe v5 template and its edition of yleaf's tables (GPL-3). The
  template is made from the author's own 23andMe file since, and the Y is read on YFull's tree alone.

## Thank you, Valery Metov

**Valery Metov** ([valalav](https://github.com/valalav)) brought Oleg into this world and helps him find his way in
it. He works on the Y chromosome himself: an interactive atlas of the Y-DNA branch
[J-Y94477](https://github.com/valalav/j-y94477), [Yleaf-T2T](https://github.com/valalav/Yleaf-T2T), and
[DNA-utils-universal](https://github.com/valalav/DNA-utils-universal), tools for Y-STR markers and haplogroups.

On 14 December 2026 he read GenACGT's code through and sent a review of 28 points. What it changed:

- Two kits' files of the same name and size no longer share or overwrite each other's results, health ones included.
- A health reading never starts, or keeps what it found, without the person's consent.
- Split by Person no longer writes one man's file over the other's.
- Two changes in one recessive gene are shown to discuss with a doctor, not as a carrier's.
- Recurrent Y SNPs, a thin or ancient mitochondrion, AncestryDNA's chromosome numbers, a man's X and Y in health
  calls, a damaged BGZF block, and the mixed-sample check at lower coverage are read correctly.

The same day he sent his per-locus quality reference for Y-STR and Y-SNP calls, and GenACGT's quality of the Y's markers
is built on it (`docs/YQUALITY.md`): a status with its reasons instead of a score, the ancestral and derived alleles
named, never taken from the reference, deletions counted against a call, the depth a known marker needs, and a rejection
ledger for every marker set aside. With it 31,000 markers that misled every kit were found and set aside, among them the
IJ markers that led an N man into IJ. His Y-STR layers are the plan for GenACGT's STRs (`docs/YSTR.md`).

Thank you, Valery.

## Thank you

- **Benjamin Demaille**, for [bwa-mem4](https://github.com/IPNP-BIPN/bwa-mem4): bwa mem's alignment in Rust, eight times as
  fast on a Mac, which reads the Y and the mitochondrion for YFull's file.
- **Heng Li**, for [bwa](https://github.com/lh3/bwa), [minibwa](https://github.com/lh3/minibwa) (with **Nils Homer**),
  the beginning of [samtools](https://github.com/samtools/samtools), and so much of the field's tools. Every genome
  GenACGT builds is aligned by his work.
- **The samtools team** at the Wellcome Sanger Institute (Genome Research Ltd.), among them James Bonfield, Petr
  Danecek, Rob Davies, John Marshall, Valeriu Ohan, Andrew Whitwham and Shane McCarthy, for samtools, bcftools and
  htslib: every file GenACGT reads, sorts, indexes and calls goes through them.
- **George Gaál** ([gecube](https://github.com/gecube)), for [samtools-rs](https://github.com/gecube/samtools-rs):
  samtools, bcftools and minibwa ported to Rust, function by function, with the same output, faster on a Mac, and with
  a part of the aligning on its GPU. Since December 2026 GenACGT runs it for every build and every reading; the C
  programs it follows stay beside it, one switch away.
- **[YFull](https://www.yfull.com)** and its team, for the [YTree](https://github.com/YFullTeam/YTree) and the
  [MTree](https://github.com/YFullTeam/MTree), open for everyone: every Y and mitochondrion GenACGT places stands on
  them, and on the thousands of people who sent their sequences to be read.
- **Thomas Krahn** and [YSEQ](https://www.yseq.net), for [YBrowse](https://ybrowse.org), the positions of the Y's
  SNPs, and for allowing GenACGT to carry a copy.
- **Arwin Ralf, Diego Montiel González, Kaiyin Zhong and Manfred Kayser** (Erasmus MC), for
  [yleaf](https://github.com/genid/Yleaf), and the [ISOGG](https://isogg.org/tree/) volunteers whose Y-DNA tree its
  tables name: a port of yleaf read GenACGT's Ys beside YFull's tree until 24 December 2026.
- **Hansi Weissensteiner, Sebastian Schönherr, Lukas Forer** and the team of the Institute of Genetic Epidemiology,
  Medical University of Innsbruck, for [haplogrep](https://github.com/genepi/haplogrep3), which named GenACGT's
  mitochondria until 15 November 2026, and its [rCRS-oriented PhyloTree](https://github.com/genepi/phylotree-rcrs-17).
- **Mannis van Oven**, for [PhyloTree](https://www.phylotree.org), the tree of human mitochondria.
- **The Telomere-to-Telomere Consortium**, for [T2T-CHM13](https://github.com/marbl/CHM13), the first complete human
  genome, and its chains; **the Genome Reference Consortium**, for GRCh37 and GRCh38; **the 1000 Genomes Project**,
  for hs37d5 and hs38DH; **the UCSC Genome Browser** team, for hg19, hg38 and the liftOver chains; **NCBI**, for
  ClinVar, dbSNP, GeneReviews, rCRS and the GRCh38 analysis sets; **the NCI Genomic Data Commons**, for
  GRCh38.d1.vd1.
- **ClinVar's submitters**, the laboratories and clinicians who share what they know about each variant for free.
- **PharmGKB / ClinPGx**, **CPIC** and **DPWG**, for PharmCAT and the prescribing guidelines it applies; **Xiao
  Chen** and colleagues at Illumina, for Cyrius; **Google DeepMind**, for AlphaMissense under an open licence;
  **Orphanet** (INSERM) and **the UniProt Consortium**, for the tables the health report leans on.
- **Genome in a Bottle** (NIST, Justin Zook and colleagues), for the truth sets that keep GenACGT honest.
- **Owen Earl** (indestructible type*), for [Jost](https://indestructibletype.com/Jost.html), in which GenACGT is
  set.
- **Ilya Grebnov** (libsais), **Daan Leijen** and Microsoft (mimalloc), whose code lives inside minibwa.

## Programs shipped in the app

| Program | Authors | Licence | Cite |
|---|---|---|---|
| [samtools](https://github.com/samtools/samtools) 1.25, [bcftools](https://github.com/samtools/bcftools) 1.25 | the samtools team (Genome Research Ltd.), begun by Heng Li | MIT/Expat; bcftools built without GSL, so not GPL | Danecek et al., [Twelve years of SAMtools and BCFtools](https://doi.org/10.1093/gigascience/giab008), GigaScience 2021 |
| [samtools-rs](https://github.com/gecube/samtools-rs) 0.2.3 | George Gaál | MIT; derived from htslib, samtools, bcftools and minibwa, whose notices go with it (`BundledResources/samtools-rs/THIRD_PARTY_NOTICES.md`); its minibwa with GenACGT's changes, same licence (`scripts/patches`) | |
| [htslib](https://github.com/samtools/htslib) 1.25, inside samtools and bcftools | Genome Research Ltd. and others | MIT/Expat; its cram/ parts Modified 3-Clause BSD | Bonfield et al., [HTSlib](https://doi.org/10.1093/gigascience/giab007), GigaScience 2021 |
| [libdeflate](https://github.com/ebiggers/libdeflate) 1.27, inside htslib and GenACGT itself | Eric Biggers; Google LLC | MIT | |
| [bwa-mem4](https://github.com/IPNP-BIPN/bwa-mem4) 4.5.0 (bwa mem's alignment) | Benjamin Demaille | MIT, with the notices of BWA-MEM2 (Intel Corporation, Heng Li) and BWA-MEM3 (Fulcrum Genomics, Nils Homer) and of its crates (`Licenses/`); with GenACGT's changes (`scripts/patches`) | Li, [BWA-MEM, arXiv:1303.3997](https://arxiv.org/abs/1303.3997); Li and Durbin, [Bioinformatics 2009](https://doi.org/10.1093/bioinformatics/btp324) |
| [minibwa](https://github.com/lh3/minibwa) 0.7-r429 | Heng Li and Nils Homer (Dana-Farber Cancer Institute) | MIT; with [libsais](https://github.com/IlyaGrebnov/libsais) (Ilya Grebnov, Apache-2.0) and [mimalloc](https://github.com/microsoft/mimalloc) (Microsoft, MIT); built without its GPL part (bwtgen) | Li and Homer, [Fast genomic read alignment with minibwa, arXiv:2606.15357](https://arxiv.org/abs/2606.15357) |

The programs load only the libraries macOS itself provides: [zlib](https://zlib.net) (Jean-loup Gailly, Mark Adler),
[bzip2](https://sourceware.org/bzip2/) (Julian Seward), [liblzma](https://tukaani.org/xz/) (Lasse Collin and the XZ
Utils authors) and [ncurses](https://invisible-island.net/ncurses/) (Thomas E. Dickey and the Free Software
Foundation). GenACGT carries none of them, but its tools could not run without them.

## Font

| Font | Authors | Licence |
|---|---|---|
| [Jost](https://github.com/indestructible-type/Jost), a geometric sans in the spirit of Futura: the whole app (Settings › General › Appearance › Font offers the Mac's own instead), the health report PDF's titles, and this repository's heading. Light as its authors made it; Regular and Medium with a lower line, named "Jost GenACGT" (`tools/make_jost.py`) | The Jost Project Authors (Owen Earl, [indestructible type*](https://indestructibletype.com/Jost.html)) | SIL Open Font License 1.1 |

## Methods ported into GenACGT

- **[haplogrep](https://github.com/genepi/haplogrep3)** (Hansi Weissensteiner, Sebastian Schönherr, Lukas Forer and
  team, Medical University of Innsbruck) named the mitochondrion until 15 November 2026; GenACGT now names it on
  YFull's MTree, and calls kept from before still carry haplogrep's name. What a chip test reports for a mitochondrion
  is named on haplogrep's rCRS-oriented copy of PhyloTree 17, by haplogrep's weighted Kulczynski measure, ported to
  Swift. Weissensteiner et al., [HaploGrep 2, Nucleic Acids Res 2016](https://doi.org/10.1093/nar/gkw233).
- **Valery Metov's per-locus quality reference** (14 December 2026): the design of GenACGT's Y marker quality, a
  status and reasons per marker and per site (`YMarkerQuality`, `docs/YQUALITY.md`).

## Data GenACGT ships or downloads

| Data | From | Licence | Cite |
|---|---|---|---|
| [YTree](https://github.com/YFullTeam/YTree) and [MTree](https://github.com/YFullTeam/MTree) (both ship; newer ones downloaded) | [YFull](https://www.yfull.com) | CC BY 4.0 | Adamov et al., Russian Journal of Genetic Genealogy 7(1), 2015 |
| Y SNP positions, snps_hg38.vcf.gz (ships joined with the YTree; a newer one downloaded) | [YBrowse](https://ybrowse.org) (Thomas Krahn, [YSEQ](https://www.yseq.net)) | CC BY 4.0, as Thomas Krahn confirmed by email on 23 November 2026; he allows shipping a current copy, updated at most once a day | |
| [PhyloTree 17, rCRS-oriented](https://github.com/genepi/phylotree-rcrs-17) (ships) | Mannis van Oven ([PhyloTree](https://www.phylotree.org) Build 17, 2015); haplogrep's team, Institute of Genetic Epidemiology, Innsbruck | MIT | van Oven, [FSI Genetics Suppl 2015](https://doi.org/10.1016/j.fsigss.2015.09.155); van Oven and Kayser, [Hum Mutat 2009](https://doi.org/10.1002/humu.20921) |
| The SNPs two tests of one person are told by (ship): 2,379 of [somalier](https://github.com/brentp/somalier)'s sites | Brent Pedersen | MIT | Pedersen et al., [Genome Med 2020](https://doi.org/10.1186/s13073-020-00761-2) |
| The 23andMe v5 template (ships: rsID, chromosome, position only) | the SNP list of the author's own 23andMe file (`scripts/build_manifest.sh`) | GenACGT's own | |
| [liftOver chains](https://hgdownload.soe.ucsc.edu/goldenPath/hg19/liftOver/) (hg19 to hg38 and hg38 to hg19 ship) | UCSC Genome Browser | free for any use | Hinrichs et al., [Nucleic Acids Res 2006](https://doi.org/10.1093/nar/gkj144) |
| GRCh38 to T2T-CHM13 v2.0 chain (ships) | [Telomere-to-Telomere Consortium](https://github.com/marbl/CHM13) | public domain (CC0); the consortium asks to be cited | Nurk et al., [Science 2022](https://doi.org/10.1126/science.abj6987) |
| [rCRS](https://www.ncbi.nlm.nih.gov/nuccore/NC_012920.1), the mitochondrion's reference (ships) | NCBI | public domain | Andrews et al., [Nat Genet 1999](https://doi.org/10.1038/13779) |
| GRCh37, GRCh38 | [Genome Reference Consortium](https://www.ncbi.nlm.nih.gov/grc) | public | Schneider et al., [Genome Res 2017](https://doi.org/10.1101/gr.213611.116) |
| hs37d5, hs38DH | [1000 Genomes Project](https://www.internationalgenome.org) | public | [Nature 2015](https://doi.org/10.1038/nature15393) |
| GRCh38 no-ALT and full analysis sets | [NCBI](https://ftp.ncbi.nlm.nih.gov/genomes/all/GCA/000/001/405/GCA_000001405.15_GRCh38/seqs_for_alignment_pipelines.ucsc_ids/) | public | |
| hg19, hg38 | [UCSC Genome Browser](https://hgdownload.soe.ucsc.edu) | free for any use | Kent et al., [Genome Res 2002](https://doi.org/10.1101/gr.229102) |
| GRCh38.d1.vd1 | [NCI Genomic Data Commons](https://gdc.cancer.gov/about-data/gdc-data-processing/gdc-reference-files) | public | |
| CHM13v2.0 (T2T) and its Y-masked copies | [Telomere-to-Telomere Consortium](https://github.com/marbl/CHM13) | CC0 | Nurk et al. 2022; Rhie et al., [Nature 2023](https://doi.org/10.1038/s41586-023-06457-y) (the Y) |
| [ClinVar](https://www.ncbi.nlm.nih.gov/clinvar/) | NCBI, and the laboratories that submit to it | public domain | Landrum et al., [Nucleic Acids Res 2018](https://doi.org/10.1093/nar/gkx1153) |
| [PharmCAT](https://pharmcat.org) 3.4 (downloaded) | PharmGKB/ClinPGx and CPIC | MPL-2.0 | Sangkuhl et al., [Clin Pharmacol Ther 2020](https://doi.org/10.1002/cpt.1568) |
| [Eclipse Temurin](https://adoptium.net) JRE 21 (downloaded with PharmCAT, its own Java) | Eclipse Adoptium | GPL-2.0 with the Classpath Exception | |
| [CPIC](https://cpicpgx.org)'s guidelines (in PharmCAT's report) | CPIC | CC0 1.0 | Relling and Klein, [Clin Pharmacol Ther 2011](https://doi.org/10.1038/clpt.2010.279) |
| [ClinPGx/PharmGKB](https://www.clinpgx.org) data, DPWG's guidance through it (in PharmCAT's report) | ClinPGx; the Dutch Pharmacogenetics Working Group (KNMP) | CC BY-SA 4.0: the health report's PDF names it | Whirl-Carrillo et al., [Clin Pharmacol Ther 2021](https://doi.org/10.1002/cpt.2350) |
| [Cyrius](https://github.com/Illumina/Cyrius) 1.1.1 (downloaded), with pysam, numpy, scipy and statsmodels from [PyPI](https://pypi.org) | Illumina (Xiao Chen et al.); each library its own authors | PolyForm Strict 1.0.0 (noncommercial use; not distributed with GenACGT); the libraries their own licences | Chen et al., [Pharmacogenomics J 2021](https://doi.org/10.1038/s41397-020-00205-5) |
| Disease inheritance by gene (downloaded with ClinVar, made on the Mac from en_product6 and en_product9) | [Orphanet](https://www.orpha.net) (INSERM), [Orphadata](https://www.orphadata.com) | CC BY 4.0 | |
| [AlphaMissense](https://zenodo.org/records/10813168) (downloaded) | Google DeepMind | CC BY 4.0 (since 13 March 2024; CC BY-NC-SA before; the table's own first lines still say CC BY-NC-SA, from its first release: the record's licence and its description, "All materials are licensed under ... CC-BY", govern, checked 5 December 2026, the file's MD5 the record's) | Cheng et al., [Science 2023](https://doi.org/10.1126/science.adg7492) |
| Gene names for AlphaMissense (downloaded with it, made on the Mac) | [UniProt](https://www.uniprot.org) | CC BY 4.0 | The UniProt Consortium, [Nucleic Acids Res 2023](https://doi.org/10.1093/nar/gkac1052) |

GenACGT's own mirror of the reference genomes ([Zenodo record 24505592](https://zenodo.org/records/24505592), on
CERN's Zenodo) holds them unchanged, each under its own terms.

## Truth sets GenACGT is checked against

- **[Genome in a Bottle](https://www.nist.gov/programs-projects/genome-bottle)** (NIST): HG002's v4.2.1 benchmark
  (Wagner et al., [Cell Genomics 2022](https://doi.org/10.1016/j.xgen.2022.100128)), the Challenging Medically
  Relevant Genes (CMRG v1.00; Wagner et al., [Nat Biotechnol 2022](https://doi.org/10.1038/s41587-021-01158-1)), and
  the draft HG2-T2TQ100 benchmark on CHM13. The samples themselves: Zook et al.,
  [Sci Data 2016](https://doi.org/10.1038/sdata.2016.25). The figures in `docs/VALIDATION.md` and `docs/ALIGNERS.md`
  rest on them.

## Knowledge GenACGT draws on

- The capture panels in `BundledResources/labs/catalog.json` (1240K, Prime Plus, Y 46K, Human Origins) as the Reich
  lab and Daicel Arbor Biosciences published them: Rohland et al., [Genome Res 2022](https://doi.org/10.1101/gr.276728.122).
- A rare variant on a chip is more often an error than real: Weedon et al.,
  [BMJ 2021](https://doi.org/10.1136/bmj.n214), said in the health report.
- The health report links each finding to [ClinVar](https://www.ncbi.nlm.nih.gov/clinvar/),
  [dbSNP](https://www.ncbi.nlm.nih.gov/snp/) (Sherry et al., [Nucleic Acids Res 2001](https://doi.org/10.1093/nar/29.1.308)),
  [GeneReviews](https://www.ncbi.nlm.nih.gov/books/NBK1116/) (University of Washington, Seattle) and
  [PubMed](https://pubmed.ncbi.nlm.nih.gov), and an AI prediction to its protein in the
  [AlphaFold Protein Structure Database](https://alphafold.ebi.ac.uk) (EMBL-EBI and Google DeepMind).

## Made with

- [Swift](https://www.swift.org) and SwiftUI (Apple; Swift under Apache-2.0), on macOS.
- [Claude Code](https://claude.com/claude-code) (Anthropic).
- Distributed through [Homebrew](https://brew.sh) and [GitHub](https://github.com); the reference genomes' mirror on
  [Zenodo](https://zenodo.org).

## Names

Names of labs, tests, and services (23andMe, AncestryDNA, MyHeritage, FTDNA, Nebula, Dante, YFull, and others) are
their owners' trademarks. GenACGT reads their file formats and is not affiliated with, or endorsed by, any of them.
