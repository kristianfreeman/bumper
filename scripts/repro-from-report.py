#!/usr/bin/env python3
"""Fetch an anonymized field diagnostic bundle from bumper-diagnostics and
scaffold a deterministic failing regression test stub.

    scripts/bumper diag fetch BMP-XXXX
    scripts/bumper diag repro BMP-XXXX
"""
import argparse, json, os, sys, urllib.error, urllib.request
from pathlib import Path

ENDPOINT = os.environ.get("BUMPER_DIAG_ENDPOINT", "https://bumper-diagnostics.signalnerve.workers.dev/v1/reports")
TOKEN_FILE = Path.home() / ".bumper" / "diag_admin_token"


def load_token() -> str:
    token = os.environ.get("DIAG_ADMIN_TOKEN")
    if token:
        return token.strip()
    if TOKEN_FILE.exists():
        return TOKEN_FILE.read_text().strip()
    sys.exit(f"Missing DIAG_ADMIN_TOKEN env var or {TOKEN_FILE}")


def fetch_report(code: str) -> dict:
    url = f"{ENDPOINT.rstrip('/')}/{code.upper()}"
    req = urllib.request.Request(url, headers={
        "Authorization": f"Bearer {load_token()}",
        "User-Agent": "BumperCLI/1.0",
    })
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            return json.loads(r.read().decode())
    except urllib.error.HTTPError as e:
        sys.exit(f"Fetch failed (HTTP {e.code}): {e.read().decode(errors='replace')}")


def print_summary(bundle: dict) -> None:
    r = bundle.get("report", {})
    print(f"Report:     {bundle.get('id')}  (received {bundle.get('receivedAt')})")
    mem = f" · mem={r.get('memoryMB')} MB" if r.get("memoryMB") is not None else ""
    print(f"Build:      {r.get('appVersion')} ({r.get('appBuild')}) · {r.get('platform')} · {r.get('hardwareModel')}{mem}")
    print(f"Connection: {r.get('connectionMode')} ({r.get('savedAddressCount')} saved address(es)) · theme={r.get('themeId')}")
    if r.get("previousSessionCrashed") is not None:
        prev_mem = f" · prevMem={r.get('previousMemoryMB')} MB" if r.get("previousMemoryMB") is not None else ""
        print(f"Prev crash: {r.get('previousSessionCrashed')}{prev_mem}")
    if r.get("previousCrashDetail"):
        print("\nPrevious crash detail:")
        for line in str(r["previousCrashDetail"]).splitlines()[:35]:
            print("  " + line)
    for label, key in [("Previous playback", "previousPlayback"), ("Current playback", "playback")]:
        pb = r.get(key)
        if pb:
            pos = f" · pos={pb.get('positionSeconds')}s" if pb.get("positionSeconds") is not None else ""
            aud = f" · audioBuf={pb.get('playedAudioBuffers')}/{pb.get('lostAudioBuffers')}lost" if pb.get("playedAudioBuffers") is not None else ""
            route = f" · route={pb.get('audioRoute')}" if pb.get("audioRoute") else ""
            print(f"{label}: {pb.get('engine')} · {pb.get('method')} · video={pb.get('video')} · audio={pb.get('audio')}{pos}{route}")
            print(f"  Frames:   decoded={pb.get('decodedFrames')} displayed={pb.get('displayedFrames')} dropped={pb.get('droppedFrames')} stalls={pb.get('stalls')} bitrate={pb.get('bitrateMbps')}{aud}")
            if pb.get("errorMessage"):
                print(f"  Error:    {pb.get('errorMessage')}")
    prev_lines = r.get("previousTraceLines") or []
    if prev_lines:
        print(f"\nPrevious session trace tail ({len(prev_lines)} lines):")
        for line in prev_lines[-40:]:
            print("  " + line)
    lines = r.get("traceLines") or []
    print(f"\nCurrent session trace tail ({len(lines)} lines):")
    for line in lines[-25:]:
        print("  " + line)


def print_repro(bundle: dict) -> None:
    r = bundle.get("report", {})
    pb = r.get("playback") or {}
    code = bundle.get("id", "BMP-XXXX").replace("-", "_")
    if pb and (pb.get("displayedFrames") == 0 or pb.get("errorMessage")):
        print(f"""
// Suggested regression test for Packages/JellyfinAppKit/Tests/VLCPlaybackTests/RemoteChaosTests.swift
@Test func repro_{code}() async throws {{
    // Field report {bundle.get('id')}: {r.get('platform')} {r.get('hardwareModel')} ({r.get('connectionMode')})
    // Engine: {pb.get('engine')} ({pb.get('method')}) · video={pb.get('video')} · decoded={pb.get('decodedFrames')} displayed={pb.get('displayedFrames')}
    // Error: {pb.get('errorMessage') or 'black screen / stall'}
    var watchdog = BlackScreenWatchdog()
    // TODO: drive the observed frame/bitrate/fault sequence and assert recovery
    _ = watchdog
}}
""")
    else:
        print(f"""
// Suggested regression test for Packages/JellyfinAppKit/Tests/AppFeaturesTests/AdversarialStateTests.swift
@Test func repro_{code}() async throws {{
    // Field report {bundle.get('id')}: {r.get('platform')} {r.get('hardwareModel')} ({r.get('connectionMode')})
    // TODO: inject MockJellyfinProtocol.faultsByDeviceId for the observed failure mode and assert recovery UI
}}
""")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("action", choices=["fetch", "repro"])
    ap.add_argument("code")
    args = ap.parse_args()
    bundle = fetch_report(args.code)
    print_summary(bundle)
    if args.action == "repro":
        print_repro(bundle)


if __name__ == "__main__":
    main()
