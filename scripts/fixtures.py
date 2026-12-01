"""Fetch, verify and normalize public benchmark inputs without bundling them."""
import csv
import datetime as dt
import hashlib
import io
import json
from pathlib import Path
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / "_build" / "datasets"
MICROSOFT = "https://www.microsoft.com/en-us/research/wp-content/uploads/2017/07/"
SOURCES = {
    "gps_data.txt": (MICROSOFT, "d68a05a15564d961c0a0a4f2e905362e9dd86772ece98cc0b6835cf41d705bf6"),
    "ground_truth_route.txt": (MICROSOFT, "539c380d20e11d71bbf4ad14d54e0377fd583ed545546fdfc9a910e3f7ea1ef9"),
    "road_network.zip": (MICROSOFT, "6e561e0bb347f463244718cc60a1ae6720de3eaad88bd12d0474d7707d71ccaa"),
    "monaco-240101.osm.pbf": ("https://download.geofabrik.de/europe/monaco/",
                             "4424d752ffa7c0db8c943064f0e60868b835d1d7349599a0aa9860c7cd47c50d"),
}
BREMEN = "bremen-240101.osm.pbf"
SOURCES[BREMEN] = ("https://download.geofabrik.de/europe/germany/bremen/",
                   "bcbb91a298d0e7b27159b89c2a6aada555851f9300b91c2f9057e54bda3ec3d4")


def fetch(name):
    base, expected = SOURCES[name]
    path = CACHE / name
    if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == expected:
        return path
    with urllib.request.urlopen(base + name, timeout=60) as response:
        data = response.read()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"SHA256 mismatch: {base}{name}")
    path.write_bytes(data)
    return path


def coord(lon, lat):
    return {"lon": lon, "lat": lat}


def seattle_network(path):
    nodes = {}
    edges = []
    with zipfile.ZipFile(path) as archive:
        with io.TextIOWrapper(archive.open("road_network.txt"), encoding="ascii") as stream:
            for id_, start, end, two_way, _speed, count, wkt in csv.reader(
                    list(stream)[1:], delimiter="\t"):
                pairs = wkt.strip().removeprefix("LINESTRING(").removesuffix(")")
                shape = [coord(*map(float, item.split())) for item in pairs.split(",")]
                if len(shape) != int(count):
                    raise ValueError(f"vertex count on edge {id_}")
                nodes.setdefault(start, shape[0])
                nodes.setdefault(end, shape[-1])
                for node, endpoint in [(start, shape[0]), (end, shape[-1])]:
                    if any(abs(nodes[node][axis] - endpoint[axis]) > 0.000015 for axis in ("lat", "lon")):
                        raise ValueError(f"inconsistent endpoint {node} on road {id_}")
                shape[0] = nodes[start]
                shape[-1] = nodes[end]
                edges.append({"id": id_ + "+", "from": start, "to": end, "shape": shape})
                if two_way == "1":
                    edges.append({"id": id_ + "-", "from": end, "to": start, "shape": shape[::-1]})
    return {"version": 1, "nodes": [{"id": n, "point": p} for n, p in nodes.items()],
            "edges": edges, "turns": [], "uncertain_edges": []}


def parse_gps(path):
    result = []
    with path.open(encoding="ascii", newline="") as stream:
        for day, clock, lat, lon, *extra in list(csv.reader(stream, delimiter="\t"))[1:]:
            stamp = dt.datetime.strptime(day + " " + clock, "%d-%b-%Y %H:%M:%S")
            result.append((stamp, lon, lat))
    return result


def iso(stamp):
    return stamp.isoformat() + "Z"


def derive_mixed(track):
    points = []
    for i, (stamp, lon, lat) in enumerate(track[100:180]):
        if i == 40:
            points.append("</trkseg><trkseg>")
        if i == 23:
            lon = "-115"  # known isolated outlier
        if i >= 62:
            stamp += dt.timedelta(minutes=8)
        time = "" if i in (11, 12) else f"<time>{iso(stamp)}</time>"
        points.append(f'<trkpt lat="{lat}" lon="{lon}">{time}</trkpt>')
    return ('<?xml version="1.0" encoding="UTF-8"?>\n'
            '<gpx xmlns="http://www.topografix.com/GPX/1/1" version="1.1" creator="MoonMapMatch">'
            '<trk><trkseg>' + "".join(points) + '</trkseg></trk></gpx>\n')


def main():
    CACHE.mkdir(parents=True, exist_ok=True)
    inputs = {name: fetch(name) for name in SOURCES if name != BREMEN}
    network = seattle_network(inputs["road_network.zip"])
    network_path = CACHE / "seattle-network.json"
    network_path.write_text(json.dumps(network, separators=(",", ":"), allow_nan=False), encoding="utf-8")
    ids = {edge["id"] for edge in network["edges"]}
    with inputs["ground_truth_route.txt"].open(encoding="ascii") as stream:
        truth = [row[0] + ("+" if row[1] == "1" else "-")
                 for row in list(csv.reader(stream, delimiter="\t"))[1:]]
    if not all(id_ in ids for id_ in truth):
        raise ValueError("ground-truth road missing from normalized graph")
    (CACHE / "seattle-truth.json").write_text(json.dumps(truth), encoding="utf-8")
    track = parse_gps(inputs["gps_data.txt"])
    for step in (1, 10, 30):
        selected = track[::step]
        if selected[-1] != track[-1]:
            selected.append(track[-1])
        with (CACHE / f"seattle-{step}s.csv").open("w", encoding="utf-8", newline="") as stream:
            writer = csv.writer(stream)
            writer.writerow(["longitude", "latitude", "time"])
            writer.writerows((lon, lat, iso(stamp)) for stamp, lon, lat in selected)
    (CACHE / "seattle-mixed.gpx").write_text(derive_mixed(track), encoding="utf-8")
    print(f"Seattle: {len(track)} points, {len(network['edges'])} directed roads, {len(truth)} reference roads")


if __name__ == "__main__":
    main()
