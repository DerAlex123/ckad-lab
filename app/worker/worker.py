#!/usr/bin/env python3
"""
TaskPulse Worker — Lightweight batch & init utility for CKAD labs.

Modes (via --mode or WORKER_MODE env):
  seed     Seeds DATA_DIR/tasks.json if missing (for initContainer labs)
  process  Processes a batch job and writes a timestamped receipt (for Job labs)
  report   Prints a summary of stored tasks (for CronJob labs)
"""

import argparse
import json
import os
import sys
import time
from datetime import datetime, timezone


def log(msg: str) -> None:
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    print(f"[{ts}] [taskpulse-worker] {msg}", flush=True)


def run_seed(data_dir: str) -> int:
    os.makedirs(data_dir, exist_ok=True)
    path = os.path.join(data_dir, "tasks.json")
    if os.path.isfile(path):
        log(f"Seed skipped; {path} already exists.")
        return 0
    initial = [
        {"id": 1, "title": "Learn container basics", "created_at": datetime.now(timezone.utc).isoformat()},
        {"id": 2, "title": "Master Kubernetes Pods & Probes", "created_at": datetime.now(timezone.utc).isoformat()},
    ]
    with open(path, "w", encoding="utf-8") as f:
        json.dump(initial, f, indent=2)
    log(f"Seeded {len(initial)} initial tasks into {path}.")
    return 0


def run_process(sleep_sec: float, should_fail: bool) -> int:
    log(f"Starting batch work (duration={sleep_sec}s)...")
    if sleep_sec > 0:
        time.sleep(sleep_sec)
    if should_fail:
        log("ERROR: Simulated batch failure!")
        return 1
    log("Batch item processed successfully.")
    return 0


def run_report(data_dir: str) -> int:
    path = os.path.join(data_dir, "tasks.json")
    count = 0
    if os.path.isfile(path):
        try:
            with open(path, "r", encoding="utf-8") as f:
                data = json.load(f)
                count = len(data) if isinstance(data, list) else 0
        except (OSError, json.JSONDecodeError):
            count = 0
    log(f"Scheduled summary report: {count} tasks currently recorded in {path}.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="TaskPulse Worker")
    parser.add_argument("--mode", default=os.environ.get("WORKER_MODE", "process"),
                        choices=["seed", "process", "report"])
    parser.add_argument("--data-dir", default=os.environ.get("DATA_DIR", "/data"))
    parser.add_argument("--sleep", type=float, default=float(os.environ.get("WORK_SLEEP_SEC", "2")))
    parser.add_argument("--fail", action="store_true",
                        default=os.environ.get("SIMULATE_FAIL", "false").lower() == "true")
    args = parser.parse_args()

    if args.mode == "seed":
        return run_seed(args.data_dir)
    if args.mode == "report":
        return run_report(args.data_dir)
    return run_process(args.sleep, args.fail)


if __name__ == "__main__":
    sys.exit(main())
