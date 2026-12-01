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
let usage : String = "prepare-osm <region.osm.pbf> <network.json> <import-report.json> [--max-entities N]"

///|
fn main {
  let args = cli_args()
  if args.length() == 2 && (args[1] == "--help" || args[1] == "-h") {
    println(usage)
    return
  }
  let custom_limit = args.length() == 6 && args[4] == "--max-entities"
  if (args.length() != 4 && !custom_limit) || args[2] == args[3] {
    eprintln(usage)
    @sys.exit(2)
    return
  }
  try {
    let max_entities = if custom_limit {
      @string.parse_int(args[5][:]) catch {
        _ => fail("--max-entities requires a positive integer")
      }
    } else {
      2_000_000
    }
    if @fs.path_exists(args[2]) || @fs.path_exists(args[3]) {
      fail("refusing to replace existing output")
    }
    let imported = @matchlib.prepare_osm(
      @fs.read_file_to_bytes(args[1]),
      max_entities~,
    )
    let graph = @matchlib.Network::build(
      imported.network,
      timed_turns=imported.timed_turns,
      import_issues=imported.issues,
    )
    @fs.write_string_to_file(args[2], imported.network_json().stringify())
    let report : Json = {
      "source_path": ToJson::to_json(args[1]),
      "source": "OpenStreetMap",
      "license": "ODbL-1.0",
      "road_count": ToJson::to_json(graph.road_count()),
      "turn_count": ToJson::to_json(imported.network.turns.length()),
      "scheduled_turn_count": ToJson::to_json(imported.timed_turns.length()),
      "max_entities": ToJson::to_json(max_entities),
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
