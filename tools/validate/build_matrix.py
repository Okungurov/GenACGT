#!/usr/bin/env python3 -I
"""The measurement matrix (19 December 2026, the person's rule: no speed without where, on what and when it was measured).
One row per whole build: the Mac, GenACGT's build, the tools' generation, test copy or not, the kit as lab + kind + coverage,
the date, each stage's time, CPU, the tools' peak memory, swap growth, and the records' MD5 (to see the output is the same).

  build_matrix.py RUNS.tsv [SPEEDBOOK.json MAC ...] > matrix.csv
  RUNS.tsv: the test runs (private: it holds local paths), columns mac, db, run_no, mon, lab, kind, coverage, generation,
            app_build, test_copy, records_md5_file, evidence ('-' for none). Kits are named by lab only.
  SPEEDBOOK.json MAC: a Mac's speed book; its builds not in RUNS.tsv are added with what the book holds (no memory or swap).
"""
import csv, json, os, sys, datetime
here = os.path.dirname(os.path.abspath(__file__))
src = open(os.path.join(here, "run_report.py")).read().rsplit("\nmain()", 1)[0]
rr = {}
exec(compile(src, "run_report.py", "exec"), rr)   # read_log, stages, samples, summarize

COLS = ["date", "mac", "app_build", "generation", "test_copy", "lab", "kind", "coverage", "gigabases", "status", "stopped_in", "total_min",
        "unpack_min", "align_min", "sort_markdup_min", "cpu_avg_cores", "cores_from", "tools_ram_peak_gb", "swap_start_gb", "swap_growth_gb",
        "compressor_max_gb", "records_md5", "row_from", "evidence"]

def stage_minutes(st, word):
    return round(sum((b - a) for name, a, b in st if word(name.lower())) / 60, 1) or ""

def from_test(row):
    title, status, started, finished, text = rr["read_log"](row["db"], int(row["run_no"]))
    # The CRAM check that follows a build is a run too: for two days its 4-6 min stood in the list as the build's time (23 Dec 2026).
    if not title.startswith("Build "):
        sys.exit("run %s of %s is \"%s\", not a build: put the build's number into the list" % (row["run_no"], row["db"], title))
    # A run stopped before its end (cancelled, failed, or its copy quit while it was "running", so no finish time): only the
    # steps it finished count, the step it was in is named with the minutes it had, and it has no total (19 December 2026:
    # a partial run read as a whole one would be a speed that never happened).
    whole = status == "succeeded" and finished
    if not finished:
        finished = started
        if row["mon"] != "-" and os.path.exists(row["mon"]):
            with open(row["mon"]) as f:
                ts = [float(r["epoch"]) for r in csv.DictReader(f) if r.get("epoch")]
            if ts: finished = max(ts)
    st = rr["stages"](started, finished, text)
    stopped = ""
    if not whole and st:
        name, a, b = st[-1]
        stopped = "%s (%.1f min)" % (name, (b - a) / 60)
        st = st[:-1]
    elif not whole:
        # The app writes a run's log at its end: a run whose copy quit has none, so the monitor's last sample says what ran.
        last = {}
        if row["mon"] != "-" and os.path.exists(row["mon"]):
            with open(row["mon"]) as f:
                for r in csv.DictReader(f):   # the last sample with a tool at work (after a kill the sampler sees none)
                    if any(k.startswith("rss_") and k != "rss_app" and v and float(v) > 0 for k, v in r.items()): last = r
        tools = [k[4:] for k, v in last.items() if k.startswith("rss_") and k != "rss_app" and v and float(v) > 0]
        stopped = "%.1f min in; running then: %s" % ((finished - started) / 60, " + ".join(tools) or "nothing")
    out = {c: "" for c in COLS}
    out.update(date=datetime.datetime.fromtimestamp(started).strftime("%Y-%m-%d %H:%M"), mac=row["mac"], app_build=row["app_build"],
               generation=row["generation"], test_copy=row["test_copy"], lab=row["lab"], kind=row["kind"], coverage=row["coverage"],
               status=("done" if whole else "interrupted" if status == "running" else status), stopped_in=stopped,
               total_min=(round((finished - started) / 60, 1) if whole else ""), row_from="test run", evidence=row["evidence"])
    out["unpack_min"] = stage_minutes(st, lambda n: n.startswith("unpack"))
    out["align_min"] = stage_minutes(st, lambda n: n.startswith("align"))
    out["sort_markdup_min"] = stage_minutes(st, lambda n: "mark duplicates" in n or n.startswith("sort"))
    cores = rr["log_cores"](text, finished - started) if whole else None
    if cores: out.update(cpu_avg_cores=round(cores, 1), cores_from="log")
    if row["mon"] != "-" and os.path.exists(row["mon"]):
        samples = rr["samples"](row["mon"])
        r = rr["summarize"](samples, started, finished)
        if r:
            # Before 24 December 2026 the sampler missed every process beyond the first 60 of `top`: its cores are too low.
            if not cores: out.update(cpu_avg_cores=round(r["cores"], 1), cores_from="sampler" if "mac_cpu_pct" in samples[0] else "sampler, too low")
            out.update(tools_ram_peak_gb=round(r["ram"], 1), swap_growth_gb=round(r["swapgrow"], 2),
                       compressor_max_gb=round(r["comp"], 1))
        with open(row["mon"]) as f:
            first = next(csv.DictReader(f), None)
        if first: out["swap_start_gb"] = round(float(first["swap_used_mb"]) / 1024, 2)
    if row["records_md5_file"] != "-" and os.path.exists(row["records_md5_file"]):
        out["records_md5"] = open(row["records_md5_file"]).read().split()[0][:12] if open(row["records_md5_file"]).read().strip() else ""
    return out, started

def main():
    rows, starts = [], []
    with open(sys.argv[1]) as f:
        lines = [l for l in f if l.strip() and not l.startswith("#")]
    for raw in csv.DictReader(lines, delimiter="\t", fieldnames=["mac", "db", "run_no", "mon", "lab", "kind", "coverage", "generation",
                                                                    "app_build", "test_copy", "records_md5_file", "evidence"]):
        r, started = from_test(raw); rows.append(r); starts.append((raw["mac"], started))
    args = sys.argv[2:]
    for book, mac in zip(args[::2], args[1::2]):
        for run in json.load(open(book)):
            t = datetime.datetime.strptime(run["date"][:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=datetime.timezone.utc).timestamp()
            same = [i for i, (m, s) in enumerate(starts) if m == mac and abs(t - s - run["seconds"]) < 600]
            if same:
                # The same build as a test run above: the book knows its gigabases, which the run list has not (21 December
                # 2026: minutes per x misled for Sequencing.com's 27.5x of 154 Gbp; per Gbp is the measure).
                for i in same:
                    if not rows[i]["gigabases"] and run.get("gigabases"): rows[i]["gigabases"] = round(run["gigabases"], 1)
                continue
            f = run.get("facts") or {}
            out = {c: "" for c in COLS}
            steps = run.get("steps") or []
            out.update(date=datetime.datetime.fromtimestamp(t - run["seconds"]).strftime("%Y-%m-%d %H:%M"), mac=mac,
                       app_build=(f.get("appVersion") or "unknown"), generation=f.get("generation") or "unknown",
                       test_copy=("yes" if f.get("testCopy") else "unknown" if f.get("testCopy") is None else "no"),
                       lab=f.get("lab") or "unknown", kind=run["source"], coverage=f.get("coverage") or "",
                       gigabases=round(run["gigabases"], 1), status="done", total_min=round(run["seconds"] / 60, 1), row_from="speed book",
                       evidence=f.get("note") or "")
            out["unpack_min"] = round(sum(s["seconds"] for s in steps if s["title"].lower().startswith("unpack")) / 60, 1) or ""
            out["align_min"] = round(sum(s["seconds"] for s in steps if s["title"].lower().startswith("align")) / 60, 1) or ""
            out["sort_markdup_min"] = round(sum(s["seconds"] for s in steps if "mark duplicates" in s["title"].lower() or s["title"].lower().startswith("sort")) / 60, 1) or ""
            if run.get("engine") != "minibwa": out["generation"] += f" ({run.get('engine')})"
            rows.append(out)
    rows.sort(key=lambda r: (r["date"], r["mac"]))
    w = csv.DictWriter(sys.stdout, COLS); w.writeheader(); w.writerows(rows)

main()
