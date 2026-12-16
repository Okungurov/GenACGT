# GenACGT glossary

One name per thing, in buttons, menus, titles, help, and the PDF. American spelling, as elsewhere in the app;
condition names as ClinVar writes them.

## Kits and files

| Term | Means | Not |
| --- | --- | --- |
| Kit | One person's test from one lab: its files, its session, its card | sample, case |
| Person | Whose DNA the kit is (the kit card's Person fact; stays on this Mac) | client, patient, user, owner |
| Source | The folder with the lab's files of a kit | input, reads folder |
| Source Quality | How good the lab's files are: coverage, mapping, duplicates, sorted, indexed, MD5, and what the kit is good for | Source Health, Health (for files), stats |
| Results | What GenACGT made from Source, beside it in Source/GenACGT unless another folder is chosen for the kit | output, artifacts |
| Kit History | What happened to a kit, each thing once: files that came and went or were moved, runs, haplogroups found and changed, checks, health readings, the person's changes; never GenACGT's decisions or failed tries | journal, log, activity |

## Health

| Term | Means | Not |
| --- | --- | --- |
| Health Reports | The module that adds them, off until turned on in Settings › Health | health mode, medical features |
| Health Report | What a kit's genome says about the person's health: a window for the kit, and a PDF for the person | medical report, diagnosis, health check |
| Analyze Health | One reading of the genome for every part of the Health Report (today the known disease variants; medicines and the rest as they come) | Find Known Disease Variants (its old name), scan |
| Finding | One variant or genotype the Health Report names, in exactly one section | result, hit, match, alert |
| Discuss with a Doctor | Findings worth a GP appointment: pathogenic or likely pathogenic, read clearly (one copy of a recessive condition moves to Carrier Status once inheritance data is in) | urgent, alarming, critical |
| Medicines | How the person's genes change how medicines work for them (pharmacogenomics, CPIC guidelines) | drugs, PGx (on screen) |
| Carrier Status | One copy of a variant for a recessive condition: no condition for the person, a chance for their children | carrier risk |
| Other Known Variants | Findings with lower impact: risk factors, low penetrance, conflicting interpretations | minor, unimportant |
| AI Predictions | AlphaMissense's predictions for changes ClinVar does not class as pathogenic, likely pathogenic, benign, or likely benign (one star or more), nor as common: a model's, not a clinical classification | AI diagnosis, AI findings |
| Traits and Risks | APOE, polygenic scores: off until turned on for the kit | predictions, fun facts |
| Evidence | Where a finding comes from: the ClinVar record (Variation ID, review stars, release), the reads at the site, the guideline | proof, source data |
| Review Stars | ClinVar's review status, 0 to 4 (4 a practice guideline, 3 an expert panel, 2 several submitters agreeing, 1 one submitter with criteria) | rating, score |
| Doubt | Why a finding may not be real (a rare variant on a chip, too few reads) | warning, error |
| Consent | The person's agreement to a health reading of their kit, and to which sections; kept in the kit's history | permission, approval |
| Not a diagnosis | The line under every Health Report: confirm with an NHS clinical test through a GP before any decision | disclaimer |
