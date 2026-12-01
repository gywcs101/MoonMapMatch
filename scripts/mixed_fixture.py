"""Build a small original street map in OSM PBF for exact end-to-end checks."""
from itertools import pairwise


def varint(value):
    result = bytearray()
    while value >= 128:
        result.append((value & 127) | 128)
        value >>= 7
    result.append(value)
    return bytes(result)


def zigzag(value):
    return 2 * value if value >= 0 else -2 * value - 1


def number(field, value):
    return varint(field * 8) + varint(value)


def data(field, value):
    return varint(field * 8 + 2) + varint(len(value)) + value


def packed(field, values):
    return data(field, b"".join(map(varint, values)))


def frame(kind, payload):
    blob = data(1, payload)
    header = data(1, kind.encode("ascii")) + number(3, len(blob))
    return len(header).to_bytes(4, "big") + header + blob


def write_city(path, condition="none @ (Mo-Fr 07:00-09:00)"):
    strings = [""]

    def index(text):
        if text not in strings:
            strings.append(text)
        return strings.index(text)

    def tags(items):
        return packed(2, map(index, items)) + packed(3, map(index, items.values()))

    def node(id_, lon, lat, **attrs):
        return data(1, number(1, zigzag(id_)) + tags(attrs) +
                    number(8, zigzag(lat)) + number(9, zigzag(lon)))

    def way(id_, refs, **attrs):
        return data(3, number(1, id_) + tags({"highway": "residential", **attrs}) +
                    packed(8, (zigzag(b - a) for a, b in pairwise([0, *refs]))))

    street_map = b"".join([
        node(1, 0, 0), node(2, 20000, 0), node(3, 40000, 0),
        node(4, 60000, 0), node(5, 20000, 20000), node(6, 40000, 20000),
        node(7, 30000, 5000, barrier="bollard", motor_vehicle="no"),
        node(8, 0, -3000), node(9, 40000, -3000),
        node(20, 80000, 0), node(21, 100000, 0),
        way(10, [1, 2]),
        way(11, [2, 3, 4]),
        way(12, [2, 5], **{"motor_vehicle:backward": "no"}),
        way(13, [5, 6], **{"access:conditional": "no @ (Mo-Fr 07:00-09:00)"}),
        way(14, [6, 3], oneway="yes"),
        way(17, [2, 7, 3], oneway="yes"),
        way(18, [8, 9], oneway="-1"),
        way(19, [20, 21], oneway="typo", junction="roundabout"),
    ])
    restriction = data(4, number(1, 99) + tags({
        "type": "restriction",
        "restriction": "no_straight_on",
        "restriction:conditional": condition,
    }) + packed(8, map(index, ["from", "via", "to"])) +
        packed(9, map(zigzag, [10, -8, 9])) + packed(10, [1, 0, 1]))
    table = b"".join(data(1, item.encode("ascii")) for item in strings)
    path.write_bytes(frame("OSMHeader", data(4, b"OsmSchema-V0.6")) +
                     frame("OSMData", data(1, table) + data(2, street_map + restriction)))
