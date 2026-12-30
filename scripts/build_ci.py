"""Dispatch Harness builds from a maintainer's machine, outside the Actions queue."""
import argparse
import json
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

REPO = "iHarness/Harness-App"
POOLS = {
    "ios": ("macos-26", "macos-26-intel", "xcode-27"),
    "linux": ("primary", "backup"),
    "windows": ("primary", "backup"),
}


def api(path, body=None):
    cmd = ["gh", "api", "-H", "X-GitHub-Api-Version: 2026-03-10",
           f"repos/{REPO}/{path}"]
    if body is not None:
        cmd.extend(["--method", "POST", "--input", "-"])
    out = subprocess.check_output(cmd, text=True, timeout=40,
                                  input=json.dumps(body) if body is not None else None)
    return json.loads(out) if out.strip() else {}


def dispatch(target, pool, sha):
    if api("commits/main")["sha"] != sha:
        raise RuntimeError("main changed during dispatch")
    workflow = "build" if target == "ios" else "desktop"
    inputs = {"runner": pool} if target == "ios" else {"target": target, "pool": pool}
    result = api(f"actions/workflows/{workflow}.yml/dispatches",
                 {"ref": "main", "inputs": inputs})
    print(target, pool, result["html_url"], file=sys.stderr, flush=True)
    return result["workflow_run_id"]


def state(run_id, sha):
    run = api(f"actions/runs/{run_id}")
    if run["head_sha"] != sha or run["run_attempt"] != 1:
        raise RuntimeError(f"Unexpected revision or attempt for {run_id}")
    if run["status"] == "completed":
        if run["conclusion"] == "failure":
            jobs = api(f"actions/runs/{run_id}/jobs")["jobs"]
            failed = [job for job in jobs if job["conclusion"] == "failure"]
            if failed and all(not j.get("runner_name") and not j.get("steps") for j in failed):
                return "unassigned"
        return run["conclusion"]
    if run["status"] == "in_progress":
        return "running"
    if run["status"] in ("queued", "requested", "pending"):
        return "queued"
    raise RuntimeError(f"Run {run_id} needs attention: {run['status']}")


def cancel(run_id):
    try:
        api(f"actions/runs/{run_id}/cancel", {})
    except (subprocess.SubprocessError, ValueError):
        print("Check cancellation of", run_id, file=sys.stderr)


def build(target, sha, delay, timeout):
    # Every ID here came from this invocation's dispatch response. Never cancel
    # a run by branch, workflow name or timestamp, including concurrent releases.
    active = []
    pools = iter(POOLS[target])
    start = retry_at = time.monotonic()
    errors = 0
    while True:
        try:
            states = {rid: state(rid, sha) for rid in active}
            errors = 0
        except (subprocess.SubprocessError, ValueError):
            errors += 1
            if errors >= 4:
                raise
            time.sleep(20)
            continue
        winner = next((rid for status in ("success", "running")
                       for rid in active if states[rid] == status), None)
        if "unassigned" in states.values():
            active = [rid for rid in active if states[rid] != "unassigned"]
            if not active:
                retry_at = 0
        if winner is not None:
            for rid in active:
                if rid != winner and states[rid] in ("queued", "running"):
                    cancel(rid)
            if states[winner] == "success":
                return winner
            active = [winner]
        elif any(states[rid] != "queued" for rid in active):
            # An actual build failure or a manual cancellation is not a queue delay.
            for rid in active:
                if states[rid] == "queued":
                    cancel(rid)
            raise RuntimeError(f"{target}: {states}")
        elif time.monotonic() >= start + timeout:
            for rid in active:
                cancel(rid)
            raise TimeoutError(f"{target}: no runner after {timeout} seconds")
        elif time.monotonic() >= retry_at:
            pool = next(pools, None)
            if pool is not None:
                active.append(dispatch(target, pool, sha))
                retry_at = time.monotonic() + delay
                continue
            if not active:
                raise RuntimeError(f"{target}: no runners assigned")
        time.sleep(20)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=[*POOLS, "desktop", "all"])
    parser.add_argument("--delay", type=int, default=180, help="seconds before each backup")
    parser.add_argument("--timeout", type=int, default=3600, help="maximum seconds queued")
    args = parser.parse_args()
    if args.delay < 60 or args.timeout <= args.delay:
        parser.error("require 60 <= delay < timeout")
    targets = {"desktop": ["linux", "windows"], "all": list(POOLS)}.get(args.target, [args.target])
    sha = api("commits/main")["sha"]
    with ThreadPoolExecutor(max_workers=3) as executor:
        jobs = {t: executor.submit(build, t, sha, args.delay, args.timeout) for t in targets}
        results = {t: job.result() for t, job in jobs.items()}
    print(json.dumps({"sha": sha, "runs": results}))


if __name__ == "__main__":
    main()
