#!/usr/bin/env python3
"""Run the retrieval evaluator and report wall time and child peak RSS."""

import argparse
import json
import resource
import subprocess
import sys
import time
from pathlib import Path


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--executable", type=Path, required=True)
    parser.add_argument("--config", type=Path, required=True)
    parser.add_argument("--ann-config", type=Path)
    parser.add_argument("--queries", type=Path, required=True)
    parser.add_argument("--warmups", type=int, default=2)
    parser.add_argument("--repeats", type=int, default=10)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()

    command = [
        str(args.executable),
        "--config", str(args.config),
        "--queries", str(args.queries),
        "--warmups", str(args.warmups),
        "--repeats", str(args.repeats),
    ]
    if args.ann_config is not None:
        command.extend(["--ann-config", str(args.ann_config)])
    args.output.parent.mkdir(parents=True, exist_ok=True)
    started = time.perf_counter()
    with args.output.open("w", encoding="utf-8") as result_file:
        completed = subprocess.run(command, stdout=result_file, check=False)
    elapsed = time.perf_counter() - started
    usage = resource.getrusage(resource.RUSAGE_CHILDREN)
    raw_rss = usage.ru_maxrss
    rss_bytes = raw_rss if sys.platform == "darwin" else raw_rss * 1024
    summary = {
        "exit_code": completed.returncode,
        "wall_seconds": elapsed,
        "child_peak_rss_bytes": rss_bytes,
        "jsonl_output": str(args.output),
    }
    print(json.dumps(summary, sort_keys=True))
    return completed.returncode


if __name__ == "__main__":
    raise SystemExit(main())
