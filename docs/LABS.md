# Labs and panels GenACGT knows

Made from `BundledResources/labs/catalog.json` by `scripts/build_labs_doc.py`: change the file, then run the script.
A lab is told by its kit-ID pattern; a capture panel by the words a lab's report uses. Another lab or panel is one more
line in the file, with no change to the code. Entries marked a guess rest on few kits.

## Labs

| Lab | Tests | Kit ID | Notes |
| --- | --- | --- | --- |
| [Nebula](https://nebula.org) | WGS | `NG[0-9A-Z]{8}` |  |
| [Dante](https://dantelabs.com) | WGS | `DN\d{6}\|GFX\d{7}\|GFXC\d{6}\|TS[A-Z]{2}\d{4}` | Older kits DN + 6 digits; newer GFX + 7 digits, GFXC + 6, TS + 2 letters + 4 digits. |
| [YSEQ](https://yseq.net) | WGS, Y | `WGS\d{4,7}` | WGS and the customer's number, made by GenACGT from YSEQ's file names and pipeline (it is in no name YSEQ writes); MGI DNBSEQ. |
| [tellmeGen](https://tellmegen.com) | WGS | `UL[A-Z]ED[A-Z]{0,3}\d{4,6}` | Valencia; MGI DNBSEQ-T7. |
| [Sequencing](https://sequencing.com) | WGS | `(?=.*\d)SQ[A-Z0-9]{6}` | SQ and six letters or digits, at least one a digit. |
| [MyHeritage](https://myheritage.com) | WGS, chip | `GRC\d{9}` | Low-pass WGS on Ultima; chip raw data before. |
| [DNK-Nasledie](https://dnknasledie.ru/archeologyDNA/) | capture, ancient | `X\d{6}(-\d+)?` | ДНК-Наследие, ancient DNA from bone and skull: hybridisation capture, not a genome. Order X000001, a second sample X000001-2. Two kits seen, so a guess. |
| Biocampus | WGS | told otherwise | Told by its padded sample number in the file names (000006543210 is kit 654321), not a pattern. |
| [FTDNA](https://familytreedna.com) | chip, Y | told otherwise | Family Finder (chip, now sequencing), Big Y. |
| [Genotek](https://genotek.ru) | chip | told otherwise |  |
| [23andMe](https://23andme.com) | chip | told otherwise |  |
| [AncestryDNA](https://ancestry.com) | chip | told otherwise |  |
| Wegen | WGS | told otherwise |  |
| Genopoisk | Y capture | `GS\d{6}` | GS + 6 digits (GS123456); Strelka, a Y capture like Big Y-700 (chrY read at about 50x, the rest of the genome at about 2x by off-target reads), on GeneMind SURFSeq 5000, told by its read names. |

## Enrichment (capture) panels

A library enriched by hybridisation capture reads chosen sites, not the whole genome: GenACGT marks the kit Capture, never
low pass, and shows no genome-wide coverage for it.

| Panel | Sites | What it is | Source |
| --- | --- | --- | --- |
| 1240K | slightly fewer than 1.24 million | The core set of the ancient-DNA field (Reich lab): most published enrichment data since 2015. | Rohland et al. 2022, Genome Research 32:2068, https://genome.cshlp.org/content/32/11-12/2068 |
| Prime Plus | the 1240K set and 46,218 Y SNPs | Daicel Arbor's reagent: the 1240K SNPs and a supplement of Y chromosome SNPs. | Rohland et al. 2022 |
| Twist Ancient DNA | the same core set plus supplementary content | Twist's assay of the same core SNPs, with supplementary content. | Rohland et al. 2022 |
| Human Origins | about 600,000 | Reich lab's older array-based set; ancient enrichment kits often name it beside 1240K. |  |
| Y 46K | 46,218 Y SNPs | The Y supplement of Arbor's Prime Plus: paternal lineage. | Rohland et al. 2022 |
| MitoTrio | whole mitochondrion | Probes spread over human mitogenomes by rCRS, RSRS, and a Neanderthal sequence (Vindija), as the lab's report describes. |  |
| Ancestral 850K | about 850,000 | Sites found with archaic Homo as the outgroup, as the lab's report describes. |  |

## Where the words come from

A report is read for these words (lower case): capture `mybaits`, `захват`, `capture`, `hybridisation`, `hybridization`, `гибридизац`; ancient DNA `древн`, `ancient`, `деаминирован`, `дезаминирован`.
