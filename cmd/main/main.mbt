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
let usage : String = "MoonMapMatch\n  match --roads network.json --track trip.gpx --out DIR [--time-unit ms|s] [--utc-offset-minutes N] [--radius-m N] [--transition-limit-m N] [--search-budget N] [--nearest]"

///|
fn[T : @string.FromStr] number_flag(
  flags : Map[String, String],
  flag : String,
  default : T,
) -> T raise UsageError {
  match flags.get(flag) {
    None => default
    Some(value) =>
      T::from_str(value) catch {
        _ => raise UsageError("invalid value for " + flag + ": " + value)
      }
  }
}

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
    guard (
        flag == "--roads" ||
        flag == "--track" ||
        flag == "--out" ||
        flag == "--time-unit" ||
        flag == "--radius-m" ||
        flag == "--transition-limit-m" ||
        flag == "--search-budget" ||
        flag == "--utc-offset-minutes"
      ) &&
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
  let readings = if track.to_lower().has_suffix(".gpx") {
    guard !flags.contains("--time-unit") else {
      raise UsageError("--time-unit applies to CSV only")
    }
    @matchlib.read_gpx_report(input)
  } else if track.to_lower().has_suffix(".csv") {
    let unix_time_unit : @matchlib.UnixTimeUnit = match
      flags.get("--time-unit") {
      None | Some("ms") => Milliseconds
      Some("s") => Seconds
      Some(_) => raise UsageError("--time-unit must be ms or s")
    }
    @matchlib.read_csv_report(input, unix_time_unit~)
  } else {
    raise UsageError("trajectory extension must be .gpx or .csv")
  }
  let defaults = @matchlib.MatchOptions::default()
  let options = {
    ..defaults,
    nearest_only: nearest,
    radius_m: number_flag(flags, "--radius-m", defaults.radius_m),
    transition_limit_m: number_flag(
      flags,
      "--transition-limit-m",
      defaults.transition_limit_m,
    ),
    search_budget: number_flag(flags, "--search-budget", defaults.search_budget),
  }
  let offset = if flags.contains("--utc-offset-minutes") {
    let minutes = number_flag(flags, "--utc-offset-minutes", 0)
    guard minutes >= -840 && minutes <= 840 else {
      raise UsageError("--utc-offset-minutes must be between -840 and 840")
    }
    Some(minutes)
  } else {
    None
  }
  let result = network.match_track(
    readings.observations,
    options~,
    utc_offset_minutes?=offset,
  )
  if !@fs.path_exists(out) {
    @fs.create_dir(out)
  }
  guard @fs.is_dir(out) else {
    raise UsageError("output path is not a directory: " + out)
  }
  let report = out + "/report.json"
  let geometry = out + "/matched.geojson"
  let observations = out + "/observations.geojson"
  guard !@fs.path_exists(report) &&
    !@fs.path_exists(geometry) &&
    !@fs.path_exists(observations) else {
    raise UsageError("output files already exist: " + out)
  }
  let report_data : Json = {
    "version": ToJson::to_json(result.version),
    "points": ToJson::to_json(result.points),
    "legs": ToJson::to_json(result.legs),
    "source_records": ToJson::to_json(readings.source_records),
    "input_issues": ToJson::to_json(readings.issues),
  }
  @fs.write_string_to_file(report, report_data.stringify())
  @fs.write_string_to_file(geometry, result.to_geojson().stringify())
  @fs.write_string_to_file(
    observations,
    result
    .observations_geojson(source_records=readings.source_records)
    .stringify(),
  )
  println(
    "Processed \{result.points.length()} points and wrote \{result.legs.length()} matched legs",
  )
}
