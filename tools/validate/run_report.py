#!/usr/bin/env python3 -I
"""Per-stage report of a run made in a test copy of the app (tools/validate/full_runs_testapp.zsh): the app's own run log gives
each stage's start (## n/m title · hh:mm:ss) and the sampler (tools/validate/sample_load.zsh) gives the Mac's CPU, the tools'
memory, swap and free disk every few seconds; the two are put together, stage by stage. Two runs side by side with a delta
when a second is given (the same kit with and without the experiments).

  tools/validate/run_report.py DB RUN_NO MON.csv [LABEL]  [RUN_NO2 MON2.csv [LABEL2]]
  DB: the test store's .sqlite; RUN_NO: 1 is the first run in it. Also prints the records' md5 when OUTDIR/LABEL.records.md5 exists
  (env OUTDIR, default beside MON.csv).
"""
import csv, os, re, sqlite3, sys, zlib, datetime, statistics

def read_log(db, n):
    c = sqlite3.connect("file:%s?mode=ro" % db, uri=True)
    rows = c.execute("select title,status,started_at,finished_at,log from runs order by started_at").fetchall()
    title, status, started, finished, blob = rows[n - 1]
    text = ""
    for wb in (-15, 15, 31):
        try:
            text = zlib.decompress(blob, wb).decode("utf-8", "replace"); break
        except Exception:
            pass
    return title, status, started, finished, text

def stages(started, finished, text):
    day = datetime.datetime.fromtimestamp(started).date()
    found, prev = [], None
    for m in re.finditer(r"^## (\d+)/(\d+) (.*?) · (\d{1,2}):(\d\d):(\d\d)\s*$", text, re.M):
        t = datetime.datetime.combine(day, datetime.time(int(m[4]), int(m[5]), int(m[6])))
        ts = t.timestamp()
        if prev is not None and ts < prev: ts += 86400   # past midnight
        prev = ts
        found.append([m[3], ts])
    out = []
    for i, (name, ts) in enumerate(found):
        end = found[i + 1][1] if i + 1 < len(found) else finished
        out.append((name, ts, end))
    return out

def log_cores(text, seconds):
    """Cores in use over the whole run by the kernel's own count of the tools' processor time, which the log ends with; None without it."""
    m = re.search(r"^# CPU of the run's tools: (.*?) user, (.*?) system", text, re.M)
    if not m or not seconds: return None
    def spent(words): return sum(float(n.replace(",", "")) * {"h": 3600, "m": 60, "s": 1}[u] for n, u in re.findall(r"([\d.,]+)\s*(h|m|s)", words))
    return (spent(m[1]) + spent(m[2])) / seconds

def samples(path):
    rows = []
    with open(path) as f:
        for r in csv.DictReader(f):
            try: rows.append({k: float(v) for k, v in r.items()})
            except Exception: pass
    return rows

def summarize(rows, a, b):
    s = [r for r in rows if a <= r["epoch"] < b]
    if not s: return None
    # top now and then prints one impossible CPU figure (-11965664 % in a night's 1500 samples, 22 Dec 2026): left out of the mean.
    cpu = [r["cpu_pct"] / 100 for r in s if 0 <= r["cpu_pct"] < 10000] or [0]; mem = [r["tools_mem_mb"] / 1024 for r in s]
    return dict(secs=b - a, cores=statistics.mean(cpu), cmax=max(cpu), ram=max(mem), ramavg=statistics.mean(mem),
                swap=max(r["swap_used_mb"] for r in s) / 1024, free=min(r["free_pct"] for r in s),
                disk=min(r.get("disk_free_gb", 0) for r in s), n=len(s),
                swapgrow=(s[-1]["swap_used_mb"] - s[0]["swap_used_mb"]) / 1024,
                comp=max(r.get("compressor_mb", 0) for r in s) / 1024,
                pageout=(s[-1].get("pageouts", 0) - s[0].get("pageouts", 0)) * 16384 / 1048576 / 1024)

GROUPS = [("minibwa", "rss_minibwa"), ("sort", "rss_sort"), ("markdup", "rss_markdup"), ("fixmate", "rss_fixmate"),
          ("bins", "rss_bins"), ("other tools", "rss_other"), ("GenACGT app", "rss_app")]

def stage_of(t, st):
    for name, a, b in st:
        if a <= t < b: return name
    return "?"

def compose(r):
    parts = ["%s %.1f" % (n, r.get(k, 0) / 1024) for n, k in GROUPS if r.get(k, 0) >= 200]
    return ", ".join(parts) if parts else "(no breakdown in this sampler version)"

def events(rows, st, start, finish):
    """Where memory and swap jump: the peak, and every moment tools' memory rose 2 GB within 20 s, swap 0.3 GB within 60 s, or free memory fell under 45%."""
    rs = [r for r in rows if start <= r["epoch"] < finish]
    if not rs: return
    print("\n#### Memory and swap events")
    peak = max(rs, key=lambda r: r["tools_mem_mb"])
    print("- peak of the tools' memory: %.1f GB at %s, stage \"%s\": %s" % (peak["tools_mem_mb"] / 1024, datetime.datetime.fromtimestamp(peak["epoch"]).strftime("%H:%M:%S"), stage_of(peak["epoch"], st)[:50], compose(peak)))
    last, shown = {}, 0
    for i, r in enumerate(rs):
        why = []
        before20 = [x for x in rs[:i] if r["epoch"] - x["epoch"] <= 20]
        before60 = [x for x in rs[:i] if r["epoch"] - x["epoch"] <= 60]
        if before20 and r["tools_mem_mb"] - min(x["tools_mem_mb"] for x in before20) >= 2048: why.append("tools +%.1f GB in 20 s" % ((r["tools_mem_mb"] - min(x["tools_mem_mb"] for x in before20)) / 1024))
        if before60 and r["swap_used_mb"] - min(x["swap_used_mb"] for x in before60) >= 300: why.append("swap +%.2f GB in 60 s" % ((r["swap_used_mb"] - min(x["swap_used_mb"] for x in before60)) / 1024))
        if r["free_pct"] < 45: why.append("free memory %d%%" % r["free_pct"])
        if why:
            key = (stage_of(r["epoch"], st), tuple(w.split()[0] for w in why))
            if r["epoch"] - last.get(key, 0) < 60: continue   # one line a minute for the same kind of event
            last[key] = r["epoch"]; shown += 1
            if shown > 25: print("- ... (more)"); break
            print("- %s, stage \"%s\": %s; swap %.2f GB, tools %.1f GB: %s" % (datetime.datetime.fromtimestamp(r["epoch"]).strftime("%H:%M:%S"), key[0][:40], "; ".join(why), r["swap_used_mb"] / 1024, r["tools_mem_mb"] / 1024, compose(r)))
    if shown == 0: print("- no jump of 2 GB / 0.3 GB swap / free memory under 45%")

def parse_left(text):
    """'46 min, 37 secs' / '1 h, 3 min' / 'unknown' -> seconds or None."""
    if "unknown" in text: return None
    secs = 0
    for n, unit in re.findall(r"(\d+)\s*(hrs?|h|hours?|min|mins?|minutes?|s|secs?|seconds?)\b", text):
        n = int(n); secs += n * 3600 if unit.startswith("h") else n * 60 if unit.startswith("m") else n
    return secs or None

def estimates(text, started, finished):
    """The time left the run said, every few minutes, against the time it really had left (the first-run rule: within 20%)."""
    day = datetime.datetime.fromtimestamp(started).date()
    rows = []
    for m in re.finditer(r"^# (\d{1,2}):(\d\d):(\d\d) · (\d+)% · (.*?) left", text, re.M):
        t = datetime.datetime.combine(day, datetime.time(int(m[1]), int(m[2]), int(m[3]))).timestamp()
        if t < started - 60: t += 86400
        shown = parse_left(m[5]); real = finished - t
        raw = re.search(r"\(estimate (.*?)[;)]", m.string[m.end():m.end() + 120])
        rows.append((t, int(m[4]), shown, real, parse_left(raw[1]) if raw else None))
    if not rows: return
    print("\n#### Time left as the run said it, against the real time left")
    print("| at | done | said | estimate before the margin | real | said off | estimate off |")
    print("|---|---|---|---|---|---|---|")
    off = lambda x, real: "" if x is None or real <= 0 else "%+d%%" % round((x / real - 1) * 100)
    for t, pct, shown, real, raw in rows[:8]:
        print("| %s | %d%% | %s | %s | %s | %s | %s |" % (datetime.datetime.fromtimestamp(t).strftime("%H:%M:%S"), pct,
              "unknown" if shown is None else fmt_t(shown), "unknown" if raw is None else fmt_t(raw), fmt_t(max(0, real)),
              off(shown, real), off(raw, real)))

def fmt_t(x): return "%d m %02d s" % (x // 60, x % 60)

def table(label, st, rows, start, finish):
    print("\n### %s" % label)
    print("| stage | time | CPU avg (cores) | CPU max | tools RAM peak GB | swap max GB | swap grew GB | written to swap GB | compressor max GB | free mem min % | free disk min GB |")
    print("|---|---|---|---|---|---|---|---|---|---|---|")
    res = {}
    for name, a, b in st + [("WHOLE RUN", start, finish)]:
        r = summarize(rows, a, b)
        if r is None: print("| %s | %s | no samples |||||||| " % (name[:60], fmt_t(int(b - a)))); continue
        res[name] = r
        print("| %s | %s | %.1f | %.1f | %.1f | %.2f | %+.2f | %.2f | %.1f | %d | %.0f |" % (name[:60], fmt_t(int(r["secs"])), r["cores"], r["cmax"], r["ram"], r["swap"], r["swapgrow"], r["pageout"], r["comp"], r["free"], r["disk"]))
    return res

def main():
    a = sys.argv[1:]
    db, n1, mon1 = a[0], int(a[1]), a[2]
    lab1 = a[3] if len(a) > 3 and not a[3].isdigit() else os.path.basename(mon1).replace(".mon.csv", "")
    rest = a[4:] if len(a) > 3 and not a[3].isdigit() else a[3:]
    runs = [(n1, mon1, lab1)]
    if rest: runs.append((int(rest[0]), rest[1], rest[2] if len(rest) > 2 else os.path.basename(rest[1]).replace(".mon.csv", "")))
    results = []
    for n, mon, lab in runs:
        title, status, started, finished, text = read_log(db, n)
        st, rows = stages(started, finished, text), samples(mon)
        res = table("%s: %s, %s" % (lab, title, status), st, rows, started, finished)
        events(rows, st, started, finished)
        estimates(text, started, finished)
        md5 = os.path.join(os.environ.get("OUTDIR", os.path.dirname(mon)), lab + ".records.md5")
        if os.path.exists(md5): print("\nrecords md5: %s" % open(md5).read().strip())
        results.append(res)
    if len(results) == 2:
        print("\n### Difference (%s against %s)" % (runs[1][2], runs[0][2]))
        print("| stage | time | CPU avg | RAM peak GB |")
        print("|---|---|---|---|")
        for k in results[0]:
            if k in results[1]:
                x, y = results[0][k], results[1][k]
                print("| %s | %+d%% | %+.1f | %+.1f |" % (k[:60], round((y["secs"] / max(x["secs"], 1) - 1) * 100), y["cores"] - x["cores"], y["ram"] - x["ram"]))

main()
