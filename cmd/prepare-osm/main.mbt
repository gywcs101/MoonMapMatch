///|
#cfg(target="js")
fn cli_args() -> Array[String] {
  @env.args().iter().drop(1).to_array()
}

///|
#cfg(not(target="js"))
fn cli_args() -> Array[String] {
  @env.args()
}

///|
fn main {
  let args = cli_args()
  if args.length() == 2 && (args[1] == "--help" || args[1] == "-h") {
    println("prepare-osm <region.osm.pbf> <network.json> <import-report.json>")
    return
  }
  if args.length() != 4 || args[2] == args[3] {
    eprintln("prepare-osm <region.osm.pbf> <network.json> <import-report.json>")
    @sys.exit(2)
    return
  }
  try {
    if @fs.path_exists(args[2]) || @fs.path_exists(args[3]) {
      fail("refusing to replace existing output")
    }
    let imported = @matchlib.prepare_osm(@fs.read_file_to_bytes(args[1]))
    let graph = @matchlib.Network::build(imported.network)
    @fs.write_string_to_file(
      args[2],
      ToJson::to_json(imported.network).stringify(),
    )
    let report : Json = {
      "source_path": ToJson::to_json(args[1]),
      "source": "OpenStreetMap",
      "license": "ODbL-1.0",
      "road_count": ToJson::to_json(graph.road_count()),
      "turn_count": ToJson::to_json(imported.network.turns.length()),
      "issues": ToJson::to_json(imported.issues),
    }
    @fs.write_string_to_file(args[3], report.stringify())
    println(
      "Wrote \{graph.road_count()} directed roads and \{imported.network.turns.length()} turn sequences",
    )
  } catch {
    @matchlib.InvalidInput(message) | @matchlib.InvalidNetwork(message) => {
      eprintln(message)
      @sys.exit(1)
    }
    error => {
      eprintln(error.to_string())
      @sys.exit(1)
    }
  }
}
