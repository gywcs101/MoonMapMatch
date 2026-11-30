"""Check normal CLI output, gap semantics and the OSM preparation command."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

from fixtures import CACHE, ROOT, fetch
from benchmark import extract_route


def artifact(package, target):
    folder = ROOT / "_build" / target / "release/build/cmd" / package
    if target == "js":
        return ["node", str(folder / f"{package}.js")]
    for suffix in (".exe", ""):
        file = folder / (package + suffix)
        if file.is_file():
            return [str(file)]
    raise FileNotFoundError(f"Missing compiled {package} in {folder}")


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


def invoke(binary, *args):
    subprocess.run([*binary, *map(str, args)], check=True, cwd=ROOT)


def fixture(directory):
    def point(x, y=0):
        return {"lon": x, "lat": y}
    points = {"a": point(0), "b": point(0.001), "c": point(0.002)}
    roads = [{"id": a + b, "from": a, "to": b, "shape": [points[a], points[b]]}
             for a, b in [("a", "b"), ("b", "c")]]
    network = {"version": 1, "nodes": [{"id": k, "point": v} for k, v in points.items()],
               "edges": roads, "turns": [], "uncertain_edges": []}
    road_path = directory / "small.json"
    road_path.write_text(json.dumps(network), encoding="utf-8")
    track_path = directory / "track.gpx"
    track_path.write_text(
        '<?xml version="1.0"?><gpx version="1.1" creator="MoonMapMatch" '
        'xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>'
        '<trkpt lat="0" lon="0.0002"><time>2026-12-01T00:00:00Z</time></trkpt>'
        '<trkpt lat="0" lon="0.0008"><time>2026-12-01T00:00:10Z</time></trkpt>'
        '<trkpt lat="0" lon="0.0014"/>'
        '<trkpt lat="0.03" lon="0.0015"/>'
        '<trkpt lat="0" lon="0.0017"><time>2026-12-01T00:01:00Z</time></trkpt>'
        '<trkpt lat="0" lon="0.0018"><time>2026-12-01T00:08:00Z</time></trkpt>'
        '</trkseg><trkseg><trkpt lat="0" lon="0.0019"/></trkseg></trk></gpx>', encoding="utf-8")
    return road_path, track_path


def validate_report(path):
    data = load(path / "report.json")
    geo = load(path / "matched.geojson")
    assert data["version"] == 1 and geo["type"] == "FeatureCollection"
    feature_links = {(f["properties"]["first_point"], f["properties"]["last_point"])
                     for f in geo["features"]}
    legs = {(leg["first_point"], leg["last_point"]) for leg in data["legs"]}
    assert feature_links <= legs
    for leg in data["legs"]:
        assert leg["last_point"] == leg["first_point"] + 1
        assert data["points"][leg["first_point"]]["observation"]["segment"] == (
            data["points"][leg["last_point"]]["observation"]["segment"])
    return data


def check_monaco(prep, matcher, directory):
    CACHE.mkdir(parents=True, exist_ok=True)
    source = fetch("monaco-240101.osm.pbf")
    graph = directory / "monaco.json"
    log = directory / "monaco-import.json"
    invoke(prep, source, graph, log)
    n = load(graph)
    info = load(log)
    assert len(n["edges"]) == info["road_count"] == 8353
    assert len(n["turns"]) == info["turn_count"] == 40
    assert {r["kind"] for r in n["turns"]} == {"no", "only"}
    assert all(len(r["edges"]) >= 2 for r in n["turns"])
    assert any(issue.get("relation_id") == "3410832" and
               set(issue["affected_roads"]) <= set(n["uncertain_edges"])
               for issue in info["issues"])
    graph_repeat = directory / "monaco-repeat.json"
    log_repeat = directory / "monaco-repeat-import.json"
    invoke(prep, source, graph_repeat, log_repeat)
    assert graph.read_bytes() == graph_repeat.read_bytes()
    assert log.read_bytes() == log_repeat.read_bytes()
    # This check exercises exact points on a terminal portion of an imported directed road.
    edge = next(e for e in n["edges"] if e["id"] == MONACO_EDGE)
    assert all(e["id"] != MONACO_EDGE[:-1] + "-" for e in n["edges"])
    a, b = edge["shape"]
    track = directory / "monaco.csv"
    def interpolate(t):
        return ",".join(str(a[k] + (b[k] - a[k]) * t) for k in ("lon", "lat"))
    track.write_text("longitude,latitude\n" + "\n".join(map(interpolate, (0.1, 0.5, 0.9))) + "\n",
                     encoding="utf-8")
    outcome = directory / "monaco-output"
    invoke(matcher, "match", "--roads", graph, "--track", track, "--out", outcome)
    report = validate_report(outcome)
    assert extract_route(report["legs"]) == [MONACO_EDGE]


MONACO_EDGE = "944079968/2+"


def validate_mixed_observations(track, result):
    namespace = {"g": "http://www.topografix.com/GPX/1/1"}
    expected = []
    root = ET.parse(track)
    for segment, track_segment in enumerate(root.findall(".//g:trkseg", namespace)):
        for sample in track_segment.findall("g:trkpt", namespace):
            stamp = sample.findtext("g:time", namespaces=namespace)
            time_ms = round(datetime.fromisoformat(stamp).timestamp() * 1000) if stamp else None
            expected.append((float(sample.attrib["lon"]), float(sample.attrib["lat"]), time_ms, segment))
    actual = []
    for point in result["points"]:
        observation = point["observation"]
        stamp = observation.get("time_ms")
        actual.append((observation["point"]["lon"], observation["point"]["lat"],
                       int(stamp) if stamp is not None else None, observation["segment"]))
    assert actual == expected


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=("js", "native"), default="native")
    parser.add_argument("--seattle", action="store_true")
    args = parser.parse_args()
    matcher = artifact("main", args.target)
    prep = artifact("prepare-osm", args.target)
    root = ROOT / "_build"
    folder = Path(tempfile.mkdtemp(prefix="demo-", dir=root))
    roads, track = fixture(folder)
    outcome = folder / "mixed"
    invoke(matcher, "match", "--roads", roads, "--track", track, "--out", outcome)
    report = validate_report(outcome)
    validate_mixed_observations(track, report)
    assert [point.get("reason") for point in report["points"]] == [
        None, None, None, "no_candidate", "after_unmatched", "time_gap", "segment_boundary"]
    assert [(leg["first_point"], leg["last_point"], leg["uses_time"]) for leg in report["legs"]] == [
        (0, 1, True), (1, 2, False)]
    if args.seattle:
        output = folder / "seattle-mixed"
        track = CACHE / "seattle-mixed.gpx"
        invoke(matcher, "match", "--roads", CACHE / "seattle-network.json",
               "--track", track, "--out", output)
        real = validate_report(output)
        assert len(real["points"]) == 80
        validate_mixed_observations(track, real)
        assert {index: p["reason"] for index, p in enumerate(real["points"]) if p.get("reason")} == {
            23: "no_candidate", 24: "after_unmatched", 40: "segment_boundary", 62: "time_gap"}
        assert {leg["last_point"] for leg in real["legs"] if not leg["uses_time"]} == {11, 12, 13}
    check_monaco(prep, matcher, folder)
    print(folder)


if __name__ == "__main__":
    main()
