A/B builds of a whole GRCh38 from the first 100M read pairs of a 27.5x Sequencing.com FASTQ, in the app (a test copy on the M5, the app itself on the M1),
17 December 2026: samtools-rs 0.1.5's minibwa (GENACGT_MINIBWA_RS=1) against minibwa r429's own.
Run time (minutes): M5 7.7 against 8.6, M1 20.5 against 23.3. The BAMs' records are the same (md5 3b258f10… on both Macs and both variants).
mon-*.csv: CPU %, the tools' memory (MB), swap (MB), free memory %, sampled every ~4 s during the own-minibwa build only (the port's builds were not sampled).
Peak tools' memory 12.1 GB (M5) and 12.2 GB (M1); swap on the M1 up to 3.3 GB. Data: tools/data.sh seqcom-100M-pairs.
