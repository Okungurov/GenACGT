#!/bin/zsh
# Samples what a run asks of the Mac every ~4 s, to find which stage makes memory and swap jump (17 December 2026, the person's
# wish: to avoid it later). One CSV line a sample:
#   epoch, cpu_pct (instant, the tools), tools_mem_mb (top), swap_used_mb, free_pct (memory_pressure), disk_free_gb (internal),
#   rss_minibwa, rss_sort, rss_markdup, rss_fixmate, rss_bins, rss_other (samtools, bcftools, bwa), rss_app  (MB each, ps),
#   compressor_mb (what macOS holds compressed), pageouts (cumulative pages written to swap),
#   mac_cpu_pct (every core of the Mac, whoever uses it; 100 = one core)
# Till 24 December 2026 cpu_pct was the sum over the first 60 processes `top` listed, by PID: too low when many tools ran (6.4 cores
# where the kernel had counted 8.2). It lists every process now; the run's own log says the exact time ("CPU of the run's tools").
# usage: sample_load.zsh OUT.csv      (stops when OUT.csv.run is gone)
out=$1; touch $out.run
echo "epoch,cpu_pct,tools_mem_mb,swap_used_mb,free_pct,disk_free_gb,rss_minibwa,rss_sort,rss_markdup,rss_fixmate,rss_bins,rss_other,rss_app,compressor_mb,pageouts,mac_cpu_pct" > $out
cores=$(sysctl -n hw.logicalcpu)
while [[ -e $out.run ]]; do
  s=$(top -l 2 -s 2 -stats command,cpu,mem 2>/dev/null | awk -v cores=$cores '/^CPU usage/{for(i=2;i<=NF;i++) if($i~/^idle/) mac=(100-$(i-1))*cores} /^COMMAND/{n++} n==2 && /^(minibwa|samtools|bcftools|genacgt-bins|bwa|GenACGT)/{c+=$(NF-1); m=$NF; v=m+0; if(m~/G/)v*=1024; else if(m~/K/)v/=1024; else if(m~/B/)v/=1048576; t+=v} END{printf "%.0f,%.0f %.0f", c, t, mac}')
  sw=$(sysctl -n vm.swapusage | awk '{gsub("M","",$6); print $6}')
  fr=$(memory_pressure -Q 2>/dev/null | awk '/free percentage/{gsub("%","",$NF); print $NF}')
  df=$(df -k / | awk 'NR==2{printf "%.1f", $4/1048576}')
  g=$(ps -axo rss=,command= | awk '$2 ~ /(awk|grep)$/ {next} /minibwa map/ {a+=$1; next} /samtools sort/ {b+=$1; next} /samtools markdup/ {c+=$1; next} /samtools fixmate/ {d+=$1; next} /genacgt-bins/ {e+=$1; next} /MacOS\/GenACGT( |$)/ {g+=$1; next} /(samtools|bcftools|[ \/]bwa )/ {f+=$1} END{printf "%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f", a/1024, b/1024, c/1024, d/1024, e/1024, f/1024, g/1024}')
  v=$(vm_stat | awk '/Pages occupied by compressor/{gsub("\\.","",$NF); c=$NF} /^Pageouts/{gsub("\\.","",$NF); p=$NF} END{printf "%.0f,%d", c*16384/1048576, p}')
  mac=${s#* }; s=${s% *}
  echo "$(date +%s),$s,$sw,$fr,$df,$g,$v,$mac" >> $out
done
