"""Run the same network and inputs through the full matcher and nearest-road baseline."""
import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
import time

from fixtures import CACHE, ROOT


def artifact(package, target):
    folder = ROOT / "_build" / target / "release/build/cmd" / package
    if target == "js":
        return ["node", str(folder / f"{package}.js")]
    for suffix in (".exe", ""):
        file = folder / (package + suffix)
        if file.is_file():
            return [str(file)]
    raise FileNotFoundError(f"Missing compiled {package} in {folder}")


def measure(command, metric_file):
    started = time.perf_counter()
    if os.name == "nt":
        process = subprocess.Popen(command, cwd=ROOT)
        code = process.wait()
        counters = (ctypes.c_size_t * 9)()
        # PROCESS_MEMORY_COUNTERS: first two DWORDs occupy one pointer slot on x64.
        counters[0] = ctypes.sizeof(counters)
        ok = ctypes.windll.psapi.GetProcessMemoryInfo(
            ctypes.c_void_p(int(process._handle)), ctypes.byref(counters), ctypes.sizeof(counters))
        peak = counters[1] if ok else None
    else:
        with metric_file.open("w", encoding="ascii"):
            pass
        code = subprocess.call(["/usr/bin/time", "-f", "%M", "-o", str(metric_file), *command], cwd=ROOT)
        peak = int(metric_file.read_text().splitlines()[-1]) * 1024 if code == 0 else None
    if code:
        raise subprocess.CalledProcessError(code, command)
    return round(time.perf_counter() - started, 3), peak


def extract_route(legs):
    route = []
    previous_index = None
    previous_road = None
    for leg in legs:
        if previous_index != leg["first_point"]:
            previous_road = None
        for road in leg["roads"]:
            if road["end_m"] - road["start_m"] <= 0.001:
                continue
            if (previous_road is None or previous_road["road_id"] != road["road_id"]
                    or abs(previous_road["end_m"] - road["start_m"]) > 0.001):
                route.append(road["road_id"])
            previous_road = road
        previous_index = leg["last_point"]
    return route


def common_length(truth, actual, lengths):
    previous = [0.0] * (len(actual) + 1)
    for match in truth:
        current = [0.0]
        for i, candidate in enumerate(actual):
            overlap = previous[i] + lengths[match] if match == candidate else 0
            current.append(max(overlap, previous[i + 1], current[i]))
        previous = current
    return previous[-1]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=("native", "js"), default="native")
    args = parser.parse_args()
    if not (CACHE / "seattle-network.json").exists():
        raise SystemExit("Run python scripts/fixtures.py first")
    subprocess.run(["moon", "build", "--target", args.target, "--release",
                    "--warn-list=-79", "--deny-warn"], check=True, cwd=ROOT)
    command = artifact("main", args.target)
    network = json.loads((CACHE / "seattle-network.json").read_text(encoding="utf-8"))
    truth = json.loads((CACHE / "seattle-truth.json").read_text(encoding="utf-8"))
    lon_factor = math.cos(math.radians(network["nodes"][0]["point"]["lat"]))
    lengths = {edge["id"]: 111195.08 * sum(
        math.hypot((a["lon"] - b["lon"]) * lon_factor, a["lat"] - b["lat"])
        for a, b in zip(edge["shape"], edge["shape"][1:])) for edge in network["edges"]}
    truth_length = sum(lengths[id_] for id_ in truth)
    folder = Path(tempfile.mkdtemp(prefix="benchmark-", dir=CACHE))
    runs = []
    for interval in (1, 10, 30):
        for method in ("hmm", "nearest"):
            output = folder / f"{interval}s-{method}"
            job = [*command, "match", "--roads", str(CACHE / "seattle-network.json"),
                   "--track", str(CACHE / f"seattle-{interval}s.csv"), "--out", str(output)]
            if method == "nearest":
                job.append("--nearest")
            seconds, peak = measure(job, folder / "memory.txt")
            report = json.loads((output / "report.json").read_text(encoding="utf-8"))
            ids = extract_route(report["legs"])
            common = common_length(truth, ids, lengths)
            extra = sum(lengths[id_] for id_ in ids) - common
            omitted = truth_length - common
            runs.append({
                "sampling_seconds": interval, "method": method,
                "point_count": len(report["points"]),
                "point_coverage": sum(p.get("road_id") is not None for p in report["points"]) / len(report["points"]),
                "transition_coverage": len(report["legs"]) / (len(report["points"]) - 1),
                "mismatch_fraction": (extra + omitted) / truth_length,
                "extra_m": round(extra, 2), "omitted_m": round(omitted, 2),
                "elapsed_seconds_including_io": seconds, "peak_rss_bytes": peak,
            })
    report_path = folder / "summary.json"
    report_path.write_text(json.dumps(runs, indent=2) + "\n", encoding="utf-8")
    print(report_path)
    print(json.dumps(runs, indent=2))


if __name__ == "__main__":
    main()
