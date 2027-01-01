#!/usr/bin/env python3
"""Lets two programs run the benchmarks in turn on the same machine and compares them.

    compare_benchmarks.py --old OLD.app --new NEW.app --out DIR [--blocks 6] [--minutes 25]
    compare_benchmarks.py --report DIR/comparison.json

Order old, new, new, old in every block, so that a machine that gets slower or faster hits both alike. Before that, each
runs once without counting, because Rosetta translates a program the first time.

"Slower" needs both: the median of the runs is more than 10 % higher, and the runs are clearly apart. Apart means that in
at least 90 % of all pairs of an old and a new run the new one is slower. `control` compares the old program with itself
in the same way and shows what this machine makes of no change at all.
"""
import argparse
import json
import pathlib
import statistics
import subprocess
import sys
import time

LIMIT = 1.10
APART = 0.90
ORDER = ["old", "new", "new", "old"]


def launch(app, arguments, timeout):
    binary = app / "Contents/MacOS/MindmapMac"
    subprocess.run([str(binary), *arguments], check=True, timeout=timeout, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def run_once(app, folder):
    """The same two calls as the benchmark step of the workflow."""
    report, outline = folder / "report.json", folder / "outline.json"
    for path in (report, outline):
        path.unlink(missing_ok=True)
    launch(app, ["--run-benchmarks", str(report), "--skip-outline-5000"], 240)
    launch(app, ["--benchmark-probe", "outline-5000", "--probe-output", str(outline)], 60)
    data = json.loads(report.read_text(encoding="utf-8"))
    results = data["results"] + json.loads(outline.read_text(encoding="utf-8"))
    return data["environment"], {f"{r['name']} {r['nodeCount']}": r["samplesMs"] for r in results}


def measure(old, new, blocks, minutes, folder):
    folder.mkdir(parents=True, exist_ok=True)
    apps = {"old": old, "new": new}
    environments, runs = {}, []
    for name, app in apps.items():
        environments[name], _ = run_once(app, folder)
    start = time.monotonic()
    for block in range(blocks):
        block_start = time.monotonic()
        for name in ORDER:
            began = time.monotonic()
            _, samples = run_once(apps[name], folder)
            runs.append({"program": name, "block": block + 1, "seconds": round(time.monotonic() - began, 1), "samplesMs": samples})
            print(f"Block {block + 1}: {name} {runs[-1]['seconds']} s", flush=True)
        now = time.monotonic()
        if now - start + (now - block_start) > minutes * 60:
            print(f"Time is up after {block + 1} blocks", flush=True)
            break
    for name in ("report.json", "outline.json"):
        (folder / name).unlink(missing_ok=True)
    return {"environments": environments, "runs": runs}


def share_slower(before, after):
    pairs = [(a, b) for a in before for b in after]
    return sum(1.0 if b > a else 0.5 if b == a else 0.0 for a, b in pairs) / len(pairs)


def compare(before, after):
    ratio = statistics.median(after) / statistics.median(before)
    share = share_slower(before, after)
    verdict = "slower" if ratio > LIMIT and share >= APART else "faster" if ratio < 1 / LIMIT and share <= 1 - APART else ""
    return {"ratio": ratio, "shareSlower": share, "verdict": verdict}


def common(runs):
    return [key for key in runs[0]["samplesMs"] if all(key in run["samplesMs"] for run in runs)]


def only_in_some(runs):
    return sorted({key for run in runs for key in run["samplesMs"]} - set(common(runs)))


def evaluate(data):
    rows = []
    # Only what both programs measure. One of them may have a new one, or another name for it
    for key in common(data["runs"]):
        values = {
            name: [statistics.median(r["samplesMs"][key]) for r in data["runs"] if r["program"] == name] for name in ("old", "new")
        }
        # In a block one old run is the first and one is the last. Taking them in turn mixes early and late ones.
        firsts = [v for i, v in enumerate(values["old"]) if i % 4 in (0, 3)]
        seconds = [v for i, v in enumerate(values["old"]) if i % 4 in (1, 2)]
        rows.append({"name": key, **values, **compare(values["old"], values["new"]),
                     "control": compare(firsts, seconds)})
    return sorted(rows, key=lambda row: -row["ratio"])


def table(rows):
    def span(values):
        digits = 1 if statistics.median(values) >= 10 else 3
        return f"{statistics.median(values):.{digits}f} ({min(values):.{digits}f}–{max(values):.{digits}f})"

    lines = [f"{len(rows[0]['old'])} + {len(rows[0]['new'])} runs, ms, median of the runs (lowest–highest)", "",
             "| Messung | alt | neu | neu/alt | neu langsamer in Paaren | Urteil | Kontrolle alt/alt |", "|---|---:|---:|---:|---:|---|---:|"]
    words = {"slower": "langsamer", "faster": "schneller", "": "–"}
    for row in rows:
        lines.append(f"| {row['name']} | {span(row['old'])} | {span(row['new'])} | {row['ratio']:.2f} | {row['shareSlower'] * 100:.0f} % "
                     f"| {words[row['verdict']]} | {row['control']['ratio']:.2f} |")
    medians = [statistics.median(r["ratio"] for r in rows), statistics.median(r["control"]["ratio"] for r in rows)]
    lines += ["", f"Median aller Verhältnisse: neu/alt {medians[0]:.3f}, alt/alt {medians[1]:.3f}"]
    return "\n".join(lines) + "\n"


def report(data):
    rows = evaluate(data)
    missing = only_in_some(data["runs"])
    text = table(rows) if rows else "Keine gemeinsame Messung\n"
    return text + (f"\nNicht in allen Läufen, deshalb nicht verglichen: {', '.join(missing)}\n" if missing else "")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--old", type=pathlib.Path)
    parser.add_argument("--new", type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path)
    parser.add_argument("--blocks", type=int, default=6)
    parser.add_argument("--minutes", type=float, default=25)
    parser.add_argument("--report", type=pathlib.Path, help="only evaluate this file again")
    options = parser.parse_args()
    if options.report:
        print(report(json.loads(options.report.read_text(encoding="utf-8"))))
        return 0
    if not (options.old and options.new and options.out):
        parser.error("--old, --new and --out are needed")
    data = measure(options.old, options.new, options.blocks, options.minutes, options.out)
    # Before anything can go wrong with them, they took half an hour. `--report` evaluates them again
    raw = options.out / "comparison.json"
    raw.write_text(json.dumps(data, indent=1) + "\n", encoding="utf-8")
    data["rows"] = evaluate(data)
    raw.write_text(json.dumps(data, indent=1) + "\n", encoding="utf-8")
    text = report(data)
    (options.out / "comparison.md").write_text(text, encoding="utf-8")
    print(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
