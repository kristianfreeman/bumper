#!/usr/bin/env python3
"""Summarize Apple `.ips` crash reports, `JetsamEvent-*.ips` OOM kills, and
Xcode Organizer `.xccrashpoint` bundles for Bumper.

    scripts/triage-crash.py <file-or-dir> [...]

Outputs exception/termination details, Jetsam memory culprit (when applicable),
and the top Bumper / VLCKit frames so any field crash can be turned straight
into a regression test in `VLCPlaybackTests/RemoteChaosTests.swift`.
"""
import json
import sys
from pathlib import Path


def load_ips(path: Path) -> tuple[dict, dict]:
    text = path.read_text(errors="replace")
    first_nl = text.find("\n")
    if first_nl == -1:
        return {}, json.loads(text)
    header = json.loads(text[:first_nl])
    body = json.loads(text[first_nl + 1 :])
    return header, body


def summarize_ips(path: Path) -> None:
    try:
        header, body = load_ips(path)
    except Exception as exc:
        print(f"✘ {path}: could not parse JSON IPS ({exc})")
        return

    bug_type = str(header.get("bug_type", body.get("bug_type", "?")))
    os_ver = body.get("osVersion", {}).get("train") or header.get("os_version", "?")
    model = body.get("modelCode", "?")
    app_ver = header.get("app_version") or body.get("procVersion", "?")
    ts = header.get("timestamp", "?")
    print(f"══ {path.name}  (bug_type={bug_type}  {model}  {os_ver}  v{app_ver}  {ts})")

    # Jetsam OOM kill (bug_type 298)
    if bug_type == "298" or "largestProcess" in body or "processes" in body:
        largest = body.get("largestProcess", "?")
        mem_status = body.get("memoryStatus", {})
        print(f"   JETSAM OOM: largestProcess={largest}  pageSize={body.get('pageSize', '?')}")
        if mem_status:
            print(f"   memoryStatus: {mem_status}")
        procs = body.get("processes", [])
        bumper_procs = [p for p in procs if "bumper" in str(p.get("name", "")).lower()]
        for p in bumper_procs[:3]:
            pages = p.get("rpages", 0)
            mb = (pages * int(body.get("pageSize", 16384))) / (1024 * 1024)
            print(f"   Bumper proc: name={p.get('name')}  rss≈{mb:.1f} MB  reason={p.get('reason')}  states={p.get('states')}")
        return

    exc = body.get("exception", {})
    term = body.get("termination", {})
    asi = body.get("asi") or body.get("asiMessage")
    print(f"   exception:   {exc.get('type', '?')} / {exc.get('signal', '?')}  ({exc.get('subtype', '')})")
    if term:
        print(f"   termination: {term.get('namespace', '')} {term.get('code', '')} {term.get('indicator', '')} {term.get('reasons', '')}")
    if asi:
        print(f"   asi:         {asi}")

    imgs = body.get("usedImages", [])
    threads = body.get("threads", [])
    triggered = [t for t in threads if t.get("triggered")] or threads[:1]
    for t in triggered:
        queue = t.get("queue", "")
        name = t.get("name", "")
        print(f"   thread {t.get('id', '?')} ({name or queue or 'unnamed'}):")
        frames = t.get("frames", [])
        shown = 0
        for idx, f in enumerate(frames):
            img_idx = f.get("imageIndex")
            img_name = imgs[img_idx].get("name", "?") if isinstance(img_idx, int) and img_idx < len(imgs) else "?"
            sym = f.get("symbol") or hex(f.get("imageOffset", 0))
            loc = f"{f['sourceFile']}:{f.get('sourceLine', '')}" if f.get("sourceFile") else ""
            interesting = any(k in img_name for k in ("Bumper", "VLC", "Jellyfin", "Swift", "libswift"))
            if idx < 12 or interesting:
                print(f"     #{idx:02d} [{img_name}] {sym[:110]} {loc}".rstrip())
                shown += 1
                if shown >= 20:
                    break


def expand_inputs(args: list[str]) -> list[Path]:
    files: list[Path] = []
    for raw in args:
        p = Path(raw).expanduser()
        if p.is_dir():
            files.extend(sorted(p.rglob("*.ips")))
            files.extend(sorted(p.rglob("*.crash")))
        elif p.exists():
            files.append(p)
        else:
            print(f"✘ not found: {p}", file=sys.stderr)
    return files


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__.strip())
        return 0
    files = expand_inputs(sys.argv[1:])
    if not files:
        print("No .ips or .crash files found.", file=sys.stderr)
        return 1
    for f in files:
        if f.suffix == ".ips":
            summarize_ips(f)
        else:
            lines = f.read_text(errors="replace").splitlines()
            print(f"══ {f.name} (text crash log, top 35 lines)")
            for line in lines[:35]:
                print("   " + line)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
