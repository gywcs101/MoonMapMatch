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
suberror UsageError {
  UsageError(String)
}

///|
let usage : String = "MoonMapMatch\n  match --roads network.json --track trip.gpx --out DIR [--nearest]"

///|
fn main {
  run(cli_args()) catch {
    UsageError(message) => {
      eprintln(message)
      @sys.exit(2)
    }
    @matchlib.InvalidNetwork(message) | @matchlib.InvalidInput(message) => {
      eprintln(message)
      @sys.exit(1)
    }
    err => {
      eprintln(err.to_string())
      @sys.exit(1)
    }
  }
}

///|
fn run(args : Array[String]) -> Unit raise {
  if args.length() <= 1 || args[1] == "--help" || args[1] == "-h" {
    println(usage)
    return
  }
  guard args[1] == "match" else { raise UsageError(usage) }
  let flags : Map[String, String] = Map([])
  let mut i = 2
  let mut nearest = false
  while i < args.length() {
    let flag = args[i]
    if flag == "--nearest" && !nearest {
      nearest = true
      i += 1
      continue
    }
    guard (flag == "--roads" || flag == "--track" || flag == "--out") &&
      !flags.contains(flag) &&
      i + 1 < args.length() else {
      raise UsageError("invalid argument: " + flag + "\n" + usage)
    }
    flags[flag] = args[i + 1]
    i += 2
  }
  guard flags.get("--roads") is Some(roads) &&
    flags.get("--track") is Some(track) &&
    flags.get("--out") is Some(out) &&
    out != "" else {
    raise UsageError(usage)
  }
  let network = @matchlib.read_network(@fs.read_file_to_string(roads))
  let input = @fs.read_file_to_string(track)
  let observations = if track.to_lower().has_suffix(".gpx") {
    @matchlib.read_gpx(input)
  } else if track.to_lower().has_suffix(".csv") {
    @matchlib.read_csv(input)
  } else {
    raise UsageError("trajectory extension must be .gpx or .csv")
  }
  let options = { ..@matchlib.MatchOptions::default(), nearest_only: nearest, }
  let result = network.match_track(observations, options~)
  if !@fs.path_exists(out) {
    @fs.create_dir(out)
  }
  guard @fs.is_dir(out) else {
    raise UsageError("output path is not a directory: " + out)
  }
  let report = out + "/report.json"
  let geometry = out + "/matched.geojson"
  guard !@fs.path_exists(report) && !@fs.path_exists(geometry) else {
    raise UsageError("output files already exist: " + out)
  }
  @fs.write_string_to_file(report, ToJson::to_json(result).stringify())
  @fs.write_string_to_file(geometry, result.to_geojson().stringify())
  println(
    "Processed \{result.points.length()} points and wrote \{result.legs.length()} matched legs",
  )
}
