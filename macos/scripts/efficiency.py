#!/usr/bin/env python3
"""Measures memory, idle CPU, wakeups and size of the packaged app, see `EfficiencyProbe.swift`.

Every scenario runs in a new process of the app, several times. All data is invented: the app itself writes the
maps and photos, and a small server on 127.0.0.1 hands them out. Nothing else is ever contacted.

    efficiency.py --app dist/MindmapMac.app --zip dist/….zip --out folder --group memory|cpu|idle [--repeat 3] [--only 'note-*,edits']

With --only, the tools vmmap, heap and leaks look only at the scenarios named with +tools, for example dialogs+tools.
Scenarios named with +full, for example 'save-*+full', run in turn with short answers to saving and with whole maps as an
older server sends them. The same program on the same computer, so nothing else differs.

The measured app is a copy with another bundle id, so its settings do not mix with those of an installed app.
"""
import argparse
import fnmatch
import http.server
import json
import os
import pathlib
import plistlib
import re
import shutil
import signal
import socket
import statistics
import subprocess
import sys
import threading
import time
import urllib.parse

SMALL = [f"bench-small-{i}" for i in range(10)]
MEDIUM = [f"bench-medium-{i}" for i in range(10)]

# Name, maps on the server (the app opens the first one, None: there is no server), seconds before giving up
MEMORY = [
    ("empty", None, 90),
    ("map-100", ["bench-map-100"], 90),
    ("map-1000", ["bench-map-1000"], 90),
    ("map-5000", ["bench-map-5000"], 180),
    ("photos", ["bench-photos"], 240),
    ("switch", ["bench-map-5000", "bench-map-100"] + SMALL, 240),
    ("leave", ["bench-map-5000"], 120),
    ("edits", ["bench-map-5000", "bench-map-100"], 240),
    ("outline", ["bench-map-5000"], 180),
    ("dialogs", ["bench-map-5000"], 240),
    ("export-1000", ["bench-map-1000"], 180),
    ("export-5000", ["bench-map-5000"], 240),
    ("edit-and-switch", ["bench-map-1000"] + MEDIUM, 240),
    ("photo-times", ["bench-map-100", "bench-photos"], 180),
    ("drag", ["bench-map-5000"], 180),
    ("backup", ["bench-map-100"], 120),
    ("uploads", ["bench-map-100"], 180),
]
CPU = [
    ("note-1000", ["bench-map-1000"], 180),
    ("note-5000", ["bench-map-5000"], 240),
    ("save-1000", ["bench-map-1000"], 180),
    ("save-5000", ["bench-map-5000"], 240),
    ("offline-5000", ["bench-map-5000"], 480),
]
IDLE = [
    ("idle-empty", None, 200),
    ("idle-map", ["bench-map-1000"], 200),
    ("idle-background", ["bench-map-1000"], 200),
    ("idle-outline", ["bench-map-1000"], 200),
    ("idle-editor", ["bench-map-1000"], 200),
    # A window without anything of the app in it, to know what the system itself costs
    ("idle-bare", None, 200),
]
# Started a second time with the same server, so that everything is already on the disk
AGAIN = {"photos": "photos-again", "photo-times": "photo-times-again"}
WITH_TOOLS = ["map-5000", "photos", "outline", "dialogs"]
# Scenarios that save, for +full, and how often each of the two runs then
SAVING = ["edits", "edit-and-switch", "note-1000", "note-5000", "save-1000", "save-5000"]
COMPARED_ROUNDS = 8
BACKUP_BYTES = 200 * 1024 * 1024


class Server:
    """Answers one process of the app like the real server, only from memory. Without `is_brief` like an older one, which
    does not know `Prefer: return=minimal`."""

    def __init__(self, files, map_ids, deleted_sign, offline_sign, is_brief=True):
        self.is_brief = is_brief
        summaries = {item["id"]: item for item in json.loads((files / "list.json").read_text(encoding="utf-8"))}
        self.maps = {id: json.loads((files / f"{id}.json").read_text(encoding="utf-8")) for id in map_ids}
        self.summaries = {}
        for index, id in enumerate(map_ids):
            # The newest map comes first
            changed = f"2026-12-28T12:{59 - index:02d}:00.000Z"
            self.maps[id]["updatedAt"] = changed
            self.summaries[id] = dict(summaries[id], updatedAt=changed)
        self.files = files
        self.deleted_sign = deleted_sign
        self.uploads = {}
        self.requests = []
        self.connections = set()
        self.is_closed = threading.Event()
        self.lock = threading.Lock()
        owner = self

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *args):
                pass

            def setup(self):
                super().setup()
                owner.connections.add(self.connection)

            def finish(self):
                owner.connections.discard(self.connection)
                try:
                    super().finish()
                except OSError:
                    pass  # The server went away in between

            def do_GET(self):
                owner.answer(self, "GET")

            def do_PUT(self):
                owner.answer(self, "PUT")

            def do_POST(self):
                owner.answer(self, "POST")

        self.http = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.http.daemon_threads = True
        self.address = f"http://127.0.0.1:{self.http.server_address[1]}"
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        threading.Thread(target=self.leave_at, args=(offline_sign,), daemon=True).start()

    def leave_at(self, sign):
        """Can no longer be reached once this file is there."""
        while not self.is_closed.wait(0.2):
            if sign.exists():
                return self.close()

    def close(self):
        with self.lock:
            if self.is_closed.is_set():
                return
            self.is_closed.set()
        self.http.shutdown()
        self.http.server_close()
        for connection in list(self.connections):
            try:
                connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def answer(self, request, method):
        body = request.rfile.read(int(request.headers.get("Content-Length") or 0))
        path = urllib.parse.unquote(urllib.parse.urlparse(request.path).path)
        with self.lock:
            self.requests.append((time.time(), method, path))
            if path == "/api/export/zip":
                return self.send_backup(request)
            wants_brief = "return=minimal" in (request.headers.get("Prefer") or "")
            status, kind, data = self.result(method, path, body, wants_brief and self.is_brief)
        request.send_response(status)
        request.send_header("Content-Type", kind)
        request.send_header("Content-Length", str(len(data)))
        request.end_headers()
        request.wfile.write(data)

    def send_backup(self, request):
        part = os.urandom(1024 * 1024)
        request.send_response(200)
        request.send_header("Content-Type", "application/zip")
        request.send_header("Content-Length", str(BACKUP_BYTES))
        request.end_headers()
        # The app looks at the first bytes, a backup is a ZIP file
        request.wfile.write(b"PK" + part[2:])
        for _ in range(BACKUP_BYTES // len(part) - 1):
            request.wfile.write(part)

    def result(self, method, path, body, is_brief=False):
        def answer(value, status=200):
            # Without spaces, as the real server
            return status, "application/json", json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode()

        parts = path.strip("/").split("/")
        if path == "/api/maps":
            maps = [] if self.deleted_sign.exists() else list(self.summaries.values())
            return answer({"maps": maps})
        if path == "/api/trash":
            return answer({"items": []})
        if path == "/api/search":
            return answer({"query": "", "results": []})
        if parts[:2] == ["api", "maps"] and len(parts) > 2 and parts[2] in self.maps and not self.deleted_sign.exists():
            map_id, rest = parts[2], parts[3:]
            if not rest and method == "GET":
                return answer({"map": self.maps[map_id]})
            if not rest and method == "PUT":
                saved = json.loads(body)["map"]
                saved["revision"] = self.maps[map_id]["revision"] + 1
                self.maps[map_id] = saved
                self.summaries[map_id].update(
                    revision=saved["revision"], updatedAt=saved["updatedAt"], title=saved["title"], nodeCount=len(saved["nodes"])
                )
                if is_brief:
                    return answer({"saved": {
                        "id": map_id, "revision": saved["revision"], "updatedAt": saved["updatedAt"], "nodeCount": len(saved["nodes"]),
                    }})
                return answer({"map": saved})
            if rest == ["history"]:
                return answer({"versions": [
                    {
                        "versionId": f"v{i}", "revision": i, "savedAt": f"2026-12-{i:02d}T10:00:00.000Z",
                        "title": self.maps[map_id]["title"], "nodeCount": len(self.maps[map_id]["nodes"]),
                    } for i in range(20, 0, -1)
                ]})
            if len(rest) == 2 and rest[0] == "history":
                return answer({"map": self.maps[map_id]})
            if rest == ["assets"] and method == "POST":
                head, data = body.split(b'name="file"', 1)[1].split(b"\r\n\r\n", 1)
                name = f"upload-{len(self.uploads)}.jpg"
                self.uploads[name] = data.rsplit(b"\r\n--", 1)[0]
                original = re.search(rb'filename="([^"]*)"', head)
                return answer({
                    "attachment": {
                        "id": f"att-{len(self.uploads)}", "type": "image", "filename": name, "mimeType": "image/jpeg",
                        "width": 4032, "height": 3024, "alt": original.group(1).decode() if original else name,
                        "createdAt": "2026-12-28T12:00:00.000Z",
                    },
                    "url": f"/api/maps/{map_id}/assets/{name}",
                }, 201)
            if len(rest) == 2 and rest[0] == "assets":
                if rest[1] in self.uploads:
                    return 200, "image/jpeg", self.uploads[rest[1]]
                if re.fullmatch(r"foto-\d+\.jpg", rest[1]):
                    return 200, "image/jpeg", (self.files / rest[1]).read_bytes()
        return answer({"error": "not_found", "message": ""}, 404)


def prepare(app, work):
    """A copy that may talk to 127.0.0.1 without https. The program in it stays the same."""
    copy = work / "MindmapMessung.app"
    shutil.copytree(app, copy, symlinks=True)
    info_path = copy / "Contents/Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleIdentifier"] = "de.cvl.mindmap-mac.messung"
    info["NSAppTransportSecurity"] = {"NSAllowsLocalNetworking": True}
    info_path.write_bytes(plistlib.dumps(info))
    subprocess.run(["codesign", "--force", "--sign", "-", str(copy)], check=True)
    return copy / "Contents/MacOS/MindmapMac"


SUPPORT = pathlib.Path.home() / "Library/Application Support/MindmapMac"


def refuse_old_drafts():
    """Versions up to 1.0.2 did not note the server of a draft. The app would take such drafts over for the address of
    the measurement, and `remove_local_data` would delete them."""
    old = list((SUPPORT / "drafts").glob("*.draft.json"))
    if old:
        sys.exit(
            f"ERROR: {SUPPORT / 'drafts'} holds {len(old)} unsent changes of an old version. Nothing was measured or changed. "
            "Open the normal app once, so that they belong to their server."
        )


def remove_local_data(address):
    """What the app has stored for this one address."""
    name = urllib.parse.quote(address, safe="abcdefghijklmnopqrstuvwxyz0123456789-_.")
    for folder in ("cache", "drafts"):
        shutil.rmtree(SUPPORT / folder / name, ignore_errors=True)


def closed_address():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return f"http://127.0.0.1:{probe.getsockname()[1]}"


def run_app(binary, scenario, address, output, files, seconds, tools):
    command = [
        str(binary), "--efficiency-probe", scenario, "--probe-server", address, "--probe-output", str(output),
        "--probe-files", str(files), "-ApplePersistenceIgnoreState", "YES",
    ]
    if tools:
        command.append("--probe-tools")
        seconds += 300
    process = subprocess.Popen(command, start_new_session=True)
    try:
        code = process.wait(timeout=seconds)
        reason = f"ended with {code}"
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
        reason = f"took longer than {seconds} s"
    if output.exists():
        return json.loads(output.read_text(encoding="utf-8"))
    return {"scenario": scenario, "samples": [], "problems": [reason]}


def run(binary, scenario, map_ids, seconds, files, raw, number, tools=False, is_brief=True):
    """One or two processes, each with its report."""
    output = raw / f"{scenario}-{number}.json"
    sign = pathlib.Path(f"{output}.deleted")
    offline_sign = pathlib.Path(f"{output}.offline")
    server = Server(files, map_ids, sign, offline_sign, is_brief) if map_ids else None
    address = server.address if server else closed_address()
    reports = []
    try:
        for name in [scenario] + ([AGAIN[scenario]] if scenario in AGAIN and not tools else []):
            started = time.time()
            first_request = len(server.requests) if server else 0
            target = raw / f"{name}-{number}.json"
            report = run_app(binary, name, address, target, files, seconds, tools)
            requests = server.requests[first_request:] if server else []
            if report.get("idle"):
                idle = report["idle"]
                requests = [item for item in requests if idle["from"] <= item[0] <= idle["to"]]
            counts = {}
            for _, method, path in requests:
                counts[f"{method} {path}"] = counts.get(f"{method} {path}", 0) + 1
            report["requests"] = counts
            report["run"] = number
            if not is_brief:
                name = report["scenario"] = f"{name}+full"
            reports.append(report)
            target.unlink(missing_ok=True)
            print(f"[efficiency] {name} #{number}: {time.time() - started:.0f} s {report.get('problems') or ''}", flush=True)
    finally:
        if server:
            server.close()
        sign.unlink(missing_ok=True)
        offline_sign.unlink(missing_ok=True)
        remove_local_data(address)
    return reports


def spread(values):
    return {"median": statistics.median(values), "min": min(values), "max": max(values), "values": values}


def summarize(reports):
    """Median, smallest and largest value of every number, per scenario and step."""
    groups = {}
    for report in reports:
        for item in report["samples"]:
            values = {f"memory.{key}": value for key, value in item["memory"].items()}
            values["usage.cpuMs"] = item["usage"]["userMs"] + item["usage"]["systemMs"]
            values.update({f"notes.{key}": value for key, value in item["notes"].items()})
            for key, value in item["contents"].items():
                if key == "canvas":
                    values.update({f"canvas.{name}": number for name, number in value.items()})
                elif isinstance(value, int) and not isinstance(value, bool):
                    values[f"contents.{key}"] = value
                elif key == "cachedMaps":
                    values["contents.nodesInCachedMaps"] = sum(value)
            groups.setdefault((report["scenario"], item["label"]), []).append(values)
        idle = report.get("idle")
        if idle:
            values = {f"idle.{key}": value for key, value in idle["usage"].items()}
            values["idle.cpuMs"] = idle["usage"]["userMs"] + idle["usage"]["systemMs"]
            values["idle.seconds"] = idle["seconds"]
            values["idle.draws"] = sum(value for key, value in idle["viewCalls"].items() if key.endswith(" draw"))
            values["idle.layouts"] = sum(value for key, value in idle["viewCalls"].items() if key.endswith(" layout"))
            values["idle.requests"] = sum(report["requests"].values())
            groups.setdefault((report["scenario"], "idle"), []).append(values)
    return [
        {
            "scenario": scenario, "step": step, "runs": len(rows),
            "values": {key: spread([row[key] for row in rows if key in row]) for key in sorted({k for row in rows for k in row})},
        }
        for (scenario, step), rows in groups.items()
    ]


def table(summary):
    def show(row, key, unit=1.0, digits=1):
        value = row["values"].get(key)
        if value is None:
            return "–"
        return "{:.{d}f} ({:.{d}f}–{:.{d}f})".format(*(value[k] / unit for k in ("median", "min", "max")), d=digits)

    mb = 1024 * 1024
    lines = [
        "Median (kleinster–größter Wert), 1 MB = 1024 × 1024 Byte", "",
        "| Szenario | Schritt | Footprint MB | vor der Freigabe MB | Spitze im Schritt MB | Heap belegt MB | CPU bisher ms | Dauer ms |",
        "|---|---|---:|---:|---:|---:|---:|---:|",
    ]
    for row in summary:
        if row["step"] != "idle":
            lines.append("| {} | {} | {} | {} | {} | {} | {} | {} |".format(
                row["scenario"], row["step"], show(row, "memory.footprint", mb), show(row, "notes.footprintBeforeRelief", mb),
                show(row, "notes.footprintPeakMeanwhile", mb),
                show(row, "memory.heapInUse", mb), show(row, "usage.cpuMs", digits=0), show(row, "notes.ms", digits=0)
            ))
    cpu = [row for row in summary if "notes.cpuMs" in row["values"]]
    if cpu:
        lines += [
            "", "| Rechenzeit | Schritt | CPU ms | davon Hauptthread ms | CPU ms je Minute | draw der Karte | Geschrieben MB | Dauer ms |",
            "|---|---|---:|---:|---:|---:|---:|---:|",
        ]
        for row in cpu:
            lines.append("| {} | {} | {} | {} | {} | {} | {} | {} |".format(
                row["scenario"], row["step"], show(row, "notes.cpuMs", digits=0), show(row, "notes.mainThreadCpuMs", digits=0),
                show(row, "notes.cpuMsPerMinute", digits=0), show(row, "notes.canvasDraws", digits=0),
                show(row, "notes.bytesWritten", mb), show(row, "notes.ms", digits=0)
            ))
    idle = [row for row in summary if row["step"] == "idle"]
    if idle:
        lines += [
            "", "| Ruhe | Sekunden | CPU ms | Wakeups | davon Paket | Kontextwechsel | draw | layout | Anfragen |",
            "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
        ]
        for row in idle:
            lines.append("| {} | {} | {} | {} | {} | {} | {} | {} | {} |".format(
                row["scenario"], *(show(row, f"idle.{key}", digits=0) for key in (
                    "seconds", "cpuMs", "wakeups", "packageWakeups", "contextSwitches", "draws", "layouts", "requests"
                ))
            ))
    return "\n".join(lines) + "\n"


def sizes(app, archive):
    binary = app / "Contents/MacOS/MindmapMac"
    return {
        "binaryBytes": binary.stat().st_size,
        "appBytes": sum(path.stat().st_size for path in app.rglob("*") if path.is_file()),
        "zipBytes": archive.stat().st_size if archive else None,
        "size -m": subprocess.run(["size", "-m", str(binary)], capture_output=True, text=True).stdout,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", type=pathlib.Path, required=True)
    parser.add_argument("--zip", type=pathlib.Path)
    parser.add_argument("--out", type=pathlib.Path, required=True)
    parser.add_argument("--group", choices=["memory", "cpu", "idle"], required=True)
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--only", default="", help="names of scenarios, separated by commas, * is allowed")
    options = parser.parse_args()
    refuse_old_drafts()

    groups = {"memory": MEMORY, "cpu": CPU, "idle": IDLE}
    patterns = [pattern.strip() for pattern in options.only.split(",") if pattern.strip()]
    with_tools = [pattern[:-len("+tools")] for pattern in patterns if pattern.endswith("+tools")] if patterns else WITH_TOOLS
    if not set(with_tools) <= set(WITH_TOOLS):
        parser.error("the tools only look at " + ", ".join(WITH_TOOLS))
    full_patterns = [pattern[:-len("+full")] for pattern in patterns if pattern.endswith("+full")]
    for pattern in full_patterns:
        if not fnmatch.filter(SAVING, pattern):
            parser.error("+full is only for " + ", ".join(SAVING))
    compared = [
        item for item in groups[options.group]
        if item[0] in SAVING and any(fnmatch.fnmatchcase(item[0], pattern) for pattern in full_patterns)
    ]
    is_everything = not patterns
    patterns = [pattern for pattern in patterns if not pattern.endswith(("+tools", "+full"))]
    for pattern in patterns:
        if not any(fnmatch.fnmatchcase(item[0], pattern) for group in groups.values() for item in group):
            parser.error(f"no scenario is called {pattern}")
    scenarios = [
        item for item in groups[options.group]
        if item not in compared and (is_everything or any(fnmatch.fnmatchcase(item[0], pattern) for pattern in patterns))
    ]
    tool_scenarios = [item for item in MEMORY if item[0] in with_tools] if options.group == "memory" else []

    out = options.out.resolve()
    if not scenarios and not compared and not tool_scenarios:
        out.mkdir(parents=True, exist_ok=True)
        empty = {"schemaVersion": 1, "group": options.group, "gitSha": os.environ.get("GITHUB_SHA"), "summary": [], "reports": []}
        (out / f"efficiency-{options.group}.json").write_text(json.dumps(empty, indent=1) + "\n", encoding="utf-8")
        print(f"[efficiency] nothing to measure in the group {options.group}")
        return
    work = out / "work"
    shutil.rmtree(work, ignore_errors=True)
    raw = work / "raw"
    raw.mkdir(parents=True)
    binary = prepare(options.app.resolve(), work)
    files = work / "files"
    subprocess.run([str(binary), "--write-efficiency-maps", str(files)], check=True, timeout=300)
    photos = [path.stat().st_size for path in files.glob("*.jpg")]
    print(f"[efficiency] {len(photos)} photos, {sum(photos) / len(photos) / 1024 / 1024:.1f} MB each", flush=True)

    reports = []

    def write():
        result = {
            "schemaVersion": 1, "group": options.group, "gitSha": os.environ.get("GITHUB_SHA"), "photoBytes": sum(photos),
            "size": sizes(options.app, options.zip), "summary": summarize(reports), "reports": reports,
        }
        (out / f"efficiency-{options.group}.json").write_text(
            json.dumps(result, indent=1, ensure_ascii=False) + "\n", encoding="utf-8"
        )
        text = table(result["summary"])
        (out / f"efficiency-{options.group}.md").write_text(text, encoding="utf-8")
        return text

    # One round after the other, so that a slow phase of the computer does not hit a single scenario
    for number in range(1, max(options.repeat if scenarios else 0, COMPARED_ROUNDS if compared else 0) + 1):
        jobs = [(item, True) for item in scenarios if number <= options.repeat]
        if number <= COMPARED_ROUNDS:
            # Every other round the other way around, so that a slow phase hits both alike
            jobs += [(item, is_brief) for item in compared for is_brief in ([True, False] if number % 2 else [False, True])]
        for (scenario, map_ids, seconds), is_brief in jobs:
            reports += run(binary, scenario, map_ids, seconds, files, raw, number, is_brief=is_brief)
            write()
    failed = [report for report in reports if report.get("problems")]

    if tool_scenarios:
        for scenario, map_ids, seconds in tool_scenarios:
            tool_reports = run(binary, scenario, map_ids, seconds, files, raw, "tools", tools=True)
            failed += [report for report in tool_reports if report.get("problems")]
        for path in raw.glob("*.txt"):
            shutil.copy(path, out / path.name.replace(".json", ""))
    text = write()
    print(text)
    print(json.dumps(sizes(options.app, options.zip), indent=1))
    if "GITHUB_STEP_SUMMARY" in os.environ:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
            summary.write(text)
    shutil.rmtree(work)
    for report in failed:
        print(f"::error::{report['scenario']} #{report.get('run')}: {'; '.join(report['problems'])}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
