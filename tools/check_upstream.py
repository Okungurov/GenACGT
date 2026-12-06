#!/usr/bin/python3 -I
"""Is there a newer release of anything GenACGT ships or downloads?

Reads the 'follow' list in tools/versions.json (samtools, bcftools, htslib, htscodecs, libdeflate, bwa, minibwa,
PharmCAT, its Java, Cyrius) and asks each project's own source for its newest release: GitHub's latest release, the
newest commit on minibwa's master, Adoptium's API for Temurin, PyPI for Cyrius. Read only: nothing is downloaded or
changed. An update goes through docs/TOOLS.md's upgrade check before any pin moves.

Usage: tools/check_upstream.py           a table; exit 0 when all are current, 1 when something is newer, 2 on errors
       tools/check_upstream.py --json    the same as JSON lines
GitHub is asked through `gh api` when gh is installed (its login, no rate limit worth noticing), else anonymously.
"""
import json
import os
import shutil
import subprocess
import sys
import urllib.request

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
VERSIONS = os.path.join(HERE, "tools", "versions.json")
AGENT = "GenACGT-upstream-check"


def fetch_json(url):
    request = urllib.request.Request(url, headers={"User-Agent": AGENT, "Accept": "application/json"})
    with urllib.request.urlopen(request, timeout=20) as response:
        return json.load(response)


def github(path):
    if shutil.which("gh"):
        out = subprocess.run(["gh", "api", path], capture_output=True, text=True, timeout=30)
        if out.returncode == 0:
            return json.loads(out.stdout)
    return fetch_json("https://api.github.com/" + path)


def plain(version):
    """'v1.27' and 'jdk-21.0.13.1+2' as '1.27' and '21.0.13.1+2'."""
    for prefix in ("jdk-", "v", "V"):
        if version.startswith(prefix):
            version = version[len(prefix):]
    return version


def latest(item):
    """(newest version, its page)."""
    source = item["source"]
    if source == "github-release":
        release = github("repos/%s/releases/latest" % item["repo"])
        return plain(release["tag_name"]), release["html_url"]
    if source == "github-commit":
        commit = github("repos/%s/commits/%s" % (item["repo"], item.get("branch", "master")))
        when = commit["commit"]["committer"]["date"][:10]
        return commit["sha"][:7] + " (" + when + ")", commit["html_url"]
    if source == "adoptium":
        url = ("https://api.adoptium.net/v3/assets/latest/%d/hotspot?architecture=aarch64&image_type=jre&os=mac&vendor=eclipse"
               % item["feature"])
        assets = fetch_json(url)
        name = assets[0]["release_name"]
        return plain(name), "https://adoptium.net/temurin/releases/?version=%d" % item["feature"]
    if source == "pypi":
        info = fetch_json("https://pypi.org/pypi/%s/json" % item["package"])["info"]
        return info["version"], "https://pypi.org/project/%s/" % item["package"]
    raise ValueError("unknown source " + source)


def main():
    as_json = "--json" in sys.argv
    follow = json.load(open(VERSIONS))["follow"]
    newer = errors = 0
    rows = []
    for item in follow:
        ours = item["ours"]
        try:
            theirs, page = latest(item)
            same = theirs.split(" ")[0] == ours
            state = "current" if same else "NEWER"
            newer += 0 if same else 1
        except Exception as error:  # a source that does not answer is said, never taken as current
            theirs, page, state = "?", str(error), "ERROR"
            errors += 1
        rows.append({"name": item["name"], "ours": ours, "upstream": theirs, "state": state, "page": page})
    if as_json:
        for row in rows:
            print(json.dumps(row))
    else:
        print("%-11s %-14s %-24s %s" % ("component", "ours", "upstream", "state"))
        for row in rows:
            line = "%-11s %-14s %-24s %s" % (row["name"], row["ours"], row["upstream"], row["state"])
            if row["state"] != "current":
                line += "  " + row["page"]
            print(line)
        print()
        print("%d newer, %d not answered. An update: docs/TOOLS.md, 'How an upgrade is checked'." % (newer, errors))
    sys.exit(2 if errors else (1 if newer else 0))


if __name__ == "__main__":
    main()
