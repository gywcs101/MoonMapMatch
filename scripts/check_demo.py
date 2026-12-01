"""Check normal CLI output, gap semantics and the OSM preparation command."""
import argparse
from datetime import datetime
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as ET

from fixtures import BREMEN, CACHE, ROOT, fetch
from benchmark import artifact, extract_route
from mixed_fixture import write_city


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
    by_link = {(leg["first_point"], leg["last_point"]): leg for leg in data["legs"]}
    for feature in geo["features"]:
        props = feature["properties"]
        leg = by_link[props["first_point"], props["last_point"]]
        assert props["constraint_notes"] == leg["constraint_notes"]
        assert props["search_limited"] == leg["search_limited"]
    for leg in data["legs"]:
        assert leg["last_point"] == leg["first_point"] + 1
        assert data["points"][leg["first_point"]]["observation"]["segment"] == (
            data["points"][leg["last_point"]]["observation"]["segment"])
    observations = load(path / "observations.geojson")
    assert observations["type"] == "FeatureCollection"
    features = {(f["properties"]["observation_id"], f["properties"]["kind"]): f
                for f in observations["features"]}
    assert len(features) == len(observations["features"])
    expected = set()
    for i, point in enumerate(data["points"]):
        for kind, coordinate in [("original", point["observation"]["point"]),
                                 ("snapped", point.get("snapped"))]:
            if coordinate is None:
                continue
            expected.add((i, kind))
            feature = features[i, kind]
            assert feature["geometry"] == {"type": "Point",
                                           "coordinates": [coordinate["lon"], coordinate["lat"]]}
            props = feature["properties"]
            assert props["source_record"] == data["source_records"][i]
            assert props["status"] == point["status"]
            assert props["reason"] == point.get("reason")
    assert set(features) == expected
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
    assert len(n["turns"]) == info["turn_count"] == 44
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


def check_city(prep, matcher, directory):
    source = directory / "city.osm.pbf"
    graph = directory / "city.json"
    log = directory / "city-import.json"
    write_city(source)
    limited = subprocess.run([*prep, str(source), str(graph), str(log), "--max-entities", "2"],
                             capture_output=True, cwd=ROOT)
    assert limited.returncode == 1 and b"entities" in limited.stderr
    assert not graph.exists() and not log.exists()
    invoke(prep, source, graph, log, "--max-entities", "50")
    report = load(log)
    assert report["max_entities"] == 50
    assert report["scheduled_turn_count"] == 1
    assert not any(issue.get("relation_id") == "99" for issue in report["issues"])
    assert any("unknown or variable oneway on OSM way 19" in issue["reason"] and
               issue["affected_roads"] == ["19/1+"] for issue in report["issues"])
    network = load(graph)
    edges = {edge["id"] for edge in network["edges"]}
    assert {"12/1+", "18/1-", "19/1+"} <= edges
    assert {"12/1-", "18/1+", "19/1-"}.isdisjoint(edges)
    rules = {tuple(rule["edges"]) for rule in network["turns"]}
    assert {("10/1+", "11/1+"), ("17/1+", "17/2+")} <= rules
    track = directory / "city.csv"
    track.write_text("LON,LAT,Timestamp\n"
                     "0.0004,0,1796083200\n"
                     "0.0044,0,1796083260\n"
                     "0.0045,0,1796083260\n"
                     ",0,1796083261\n"
                     "0.0048,0,broken\n"
                     "0.0056,0,1796083263\n", encoding="utf-8")
    output = directory / "city-mixed"
    invoke(matcher, "match", "--roads", graph, "--track", track, "--out", output,
           "--time-unit", "s", "--radius-m", "25", "--transition-limit-m", "1600",
           "--search-budget", "4000")
    result = validate_report(output)
    assert result["source_records"] == [2, 3, 4, 6, 7]
    assert int(result["points"][0]["observation"]["time_ms"]) == 1796083200000
    assert [(p["record"], p["values"][0]) for p in result["input_issues"]] == [(5, ""), (6, "0.0048")]
    assert [p.get("reason") for p in result["points"]] == [None, None, None, "segment_boundary", None]
    assert [(leg["first_point"], leg["uses_time"]) for leg in result["legs"]] == [
        (0, True), (1, False), (3, False)]
    detour = result["legs"][0]
    assert extract_route([detour]) == ["10/1+", "12/1+", "13/1+", "14/1+", "11/2+"]
    assert detour["constraint_unverified"] and detour["distance_m"] > 800
    assert any(note["code"] == "missing_utc_offset" and note.get("relation_id") == "99"
               for note in detour["constraint_notes"])
    for name, offset, expected, uncertain in [
        ("during", "480", ["10/1+", "11/1+", "11/2+"], False),
        ("outside", "0", ["10/1+", "12/1+", "13/1+", "14/1+", "11/2+"], True),
        ("boundary", "419", ["10/1+", "12/1+", "13/1+", "14/1+", "11/2+"], True),
    ]:
        output = directory / f"city-{name}"
        invoke(matcher, "match", "--roads", graph, "--track", track, "--out", output,
               "--time-unit", "s", "--radius-m", "25", "--utc-offset-minutes", offset)
        first_leg = validate_report(output)["legs"][0]
        assert extract_route([first_leg]) == expected, name
        assert first_leg["constraint_unverified"] == uncertain, name
        assert any(note["code"] == "schedule_boundary" and note.get("relation_id") == "99"
                   for note in first_leg["constraint_notes"]) == (name == "boundary")
    later = directory / "city-later.csv"
    later.write_text(track.read_text(encoding="utf-8")
                     .replace("1796083200", "1796112000")
                     .replace("1796083260", "1796112060")
                     .replace("1796083261", "1796112061")
                     .replace("1796083263", "1796112063"), encoding="utf-8")
    output = directory / "city-later"
    invoke(matcher, "match", "--roads", graph, "--track", later, "--out", output,
           "--time-unit", "s", "--radius-m", "25", "--utc-offset-minutes", "0")
    assert extract_route([validate_report(output)["legs"][0]]) == ["10/1+", "11/1+", "11/2+"]
    untimed = directory / "untimed.csv"
    untimed.write_text("lon,lat\n0.0004,0\n0.0044,0\n", encoding="utf-8")
    output = directory / "city-untimed"
    invoke(matcher, "match", "--roads", graph, "--track", untimed, "--out", output,
           "--radius-m", "25", "--utc-offset-minutes", "480")
    first_leg = validate_report(output)["legs"][0]
    assert extract_route([first_leg]) == ["10/1+", "12/1+", "13/1+", "14/1+", "11/2+"]
    assert first_leg["constraint_unverified"] and not first_leg["uses_time"]
    assert any(note["code"] == "missing_time" and note.get("relation_id") == "99"
               for note in first_leg["constraint_notes"])

    fallback = directory / "unsupported-condition.osm.pbf"
    write_city(fallback, "none @ (PH)")
    fallback_graph = directory / "unsupported-condition.json"
    invoke(prep, fallback, fallback_graph, directory / "unsupported-condition-import.json")
    output = directory / "unsupported-condition"
    invoke(matcher, "match", "--roads", fallback_graph, "--track", later, "--out", output,
           "--time-unit", "s", "--radius-m", "25", "--utc-offset-minutes", "0")
    first_leg = validate_report(output)["legs"][0]
    assert extract_route([first_leg]) == ["10/1+", "12/1+", "13/1+", "14/1+", "11/2+"]
    assert any(note["code"] == "osm_import_constraint" and note.get("relation_id") == "99"
               for note in first_leg["constraint_notes"])

    unknown = directory / "unknown-direction.csv"
    unknown.write_text("lon,lat\n0.0085,0\n0.0095,0\n", encoding="utf-8")
    output = directory / "unknown-direction"
    invoke(matcher, "match", "--roads", graph, "--track", unknown, "--out", output,
           "--radius-m", "5")
    first_leg = validate_report(output)["legs"][0]
    assert first_leg["constraint_unverified"]
    assert any(note["road_id"] == "19/1+" and "OSM way 19" in note["detail"]
               for note in first_leg["constraint_notes"])

    legacy = directory / "legacy.gpx"
    legacy.write_text('<gpx version="1.0" creator="MoonMapMatch" '
                      'xmlns="http://www.topografix.com/GPX/1/0"><trk><trkseg>'
                      '<trkpt lat="0" lon="0.0048"><time>2026-12-01T08:00:00</time></trkpt>'
                      '<trkpt lat="0" lon="0.0056"><time>2026-12-01T00:00:10Z</time></trkpt>'
                      '</trkseg></trk></gpx>', encoding="utf-8")
    output = directory / "legacy-output"
    invoke(matcher, "match", "--roads", graph, "--track", legacy, "--out", output)
    legacy_result = validate_report(output)
    assert legacy_result["input_issues"][0]["values"] == ["2026-12-01T08:00:00"]
    assert len(legacy_result["legs"]) == 1 and not legacy_result["legs"][0]["uses_time"]


def check_gpx_recovery(matcher, directory):
    graph = directory / "city.json"
    track = directory / "bad-point.gpx"
    data = ('<gpx version="1.1" creator="MoonMapMatch" '
            'xmlns="http://www.topografix.com/GPX/1/1"><trk><name>路测𠀀</name><trkseg>'
            '<trkpt lat="0" lon="0.0041"/><trkpt lat="0" lon="0.0042"/>'
            '<trkpt lat="91" lon="0.0043"><ele>3</ele></trkpt>'
            '<trkpt lat="0" lon="0.0044"/><trkpt lat="0" lon="0.0045"/>'
            '<trkpt lon="0.0046"/><trkpt lat="0" lon="0.0047"/>'
            '</trkseg></trk></gpx>')
    track.write_text(data, encoding="utf-8")
    result_path = directory / "gpx-recovered"
    invoke(matcher, "match", "--roads", graph, "--track", track, "--out", result_path,
           "--radius-m", "5")
    report = validate_report(result_path)
    assert report["source_records"] == [1, 2, 4, 5, 7]
    assert [issue["record"] for issue in report["input_issues"]] == [3, 6]
    assert [(leg["first_point"], leg["last_point"]) for leg in report["legs"]] == [(0, 1), (2, 3)]
    broken = directory / "truncated.gpx"
    broken.write_text(data.removesuffix("</gpx>"), encoding="utf-8")
    absent = directory / "truncated-output"
    command = [*matcher, "match", "--roads", str(graph), "--track", str(broken), "--out", str(absent)]
    attempt = subprocess.run(command, capture_output=True, cwd=ROOT)
    assert attempt.returncode == 1 and attempt.stderr and not absent.exists()


def check_bremen(prep, matcher, directory):
    source = fetch(BREMEN)
    graph = directory / "bremen.json"
    log = directory / "bremen-import.json"
    invoke(prep, source, graph, log, "--max-entities", "6000000")
    info = load(log)
    assert info["road_count"] == 255337 and info["turn_count"] == 1977
    network = load(graph)
    assert not any(edge["id"].startswith("357474428/") for edge in network["edges"])
    before, after = "4265306/3+", "4265297/1+"
    assert {"kind": "no", "edges": [before, after]} in network["turns"]
    shapes = {edge["id"]: edge["shape"] for edge in network["edges"]}

    def sample(id_, along, time):
        a, b = shapes[id_]
        coord = [a[k] + (b[k] - a[k]) * along for k in ("lon", "lat")]
        return f"{coord[0]},{coord[1]},{time}"

    track = directory / "bremen.csv"
    track.write_text("\n".join([
        "longitude,latitude,time", sample(before, 0.12, 1796083200),
        sample(before, 0.40, 1796083210), sample(after, 0.60, 1796083270),
        sample(after, 0.76, ""), ",53,1796083280", sample(after, 0.82, ""),
        sample(after, 0.95, 1796083290), "",
    ]), encoding="utf-8")
    output = directory / "bremen-mixed"
    invoke(matcher, "match", "--roads", graph, "--track", track, "--out", output,
           "--radius-m", "5", "--time-unit", "s", "--transition-limit-m", "800")
    result = validate_report(output)
    assert result["source_records"] == [2, 3, 4, 5, 7, 8]
    assert result["input_issues"][0]["record"] == 6
    assert [p.get("reason") for p in result["points"]] == [None, None, None, None, "segment_boundary", None]
    assert [(leg["first_point"], leg["uses_time"]) for leg in result["legs"]] == [
        (0, True), (1, True), (2, False), (4, False)]
    detour = result["legs"][1]
    assert extract_route([detour]) == [before, "221541464/1+", "221541464/1-", after]
    assert 320 < detour["distance_m"] < 400


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--target", choices=("js", "native"), default="native")
    parser.add_argument("--seattle", action="store_true")
    parser.add_argument("--bremen", action="store_true")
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
    check_city(prep, matcher, folder)
    check_gpx_recovery(matcher, folder)
    if args.bremen:
        check_bremen(prep, matcher, folder)
    print(folder)


if __name__ == "__main__":
    main()
