///|
extern "js" fn input() -> String =
  #| () => globalThis.__gds_input

///|
extern "js" fn input_bytes() -> Bytes =
  #| () => globalThis.__gds_binary.input

///|
extern "js" fn output_bytes(bytes : Bytes) -> Unit =
  #| (bytes) => { globalThis.__gds_binary.output = bytes; }

///|
fn binary_result(library : @layout.Library) -> Json raise @layout.LayoutError {
  let bytes = @layout.write(library)
  output_bytes(bytes)
  { "bytes": @json.ToJson::to_json(bytes.length()) }
}

///|
extern "js" fn exit_error() -> Unit =
  #| () => { process.exitCode = 1; }

///|
fn field(json : Json, key : String) -> Json raise {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(value) => value
        None => raise Failure::Failure("missing request field: \{key}")
      }
    _ => raise Failure::Failure("request must be an object")
  }
}

///|
fn optional_int(json : Json, key : String, default : Int32) -> Int32 raise {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(value) => @json.from_json(value)
        None => default
      }
    _ => default
  }
}

///|
fn check_json_numbers(value : Json, allow_real : Bool) -> Unit raise {
  match value {
    Number(n, ..) =>
      if !allow_real &&
        (n < -2147483648.0 || n > 2147483647.0 || n != n.to_int().to_double()) {
        raise Failure::Failure("integer field requires an exact Int32")
      }
    Object(fields) =>
      for key, child in fields {
        check_json_numbers(
          child,
          [
            "user_unit", "precision", "magnification", "angle", "min_x", "min_y",
            "max_x", "max_y",
          ].contains(key),
        )
      }
    Array(values) =>
      for child in values {
        check_json_numbers(child, false)
      }
    _ => ()
  }
}

///|
fn window_bounds(request : Json) -> @layout.Bounds raise {
  @layout.Bounds::new(
    @json.from_json(field(request, "min_x")),
    @json.from_json(field(request, "min_y")),
    @json.from_json(field(request, "max_x")),
    @json.from_json(field(request, "max_y")),
  )
}

///|
fn request_windows(
  request : Json,
  max_work : Int32,
) -> Array[@layout.Bounds] raise {
  let windows = match field(request, "windows") {
    Array(values) => values
    _ => raise Failure::Failure("windows must be a JSON array")
  }
  if windows.length() > max_work {
    raise Failure::Failure("polygon window resource budget exceeded")
  }
  let bounds = []
  for window in windows {
    bounds.push(window_bounds(window))
  }
  bounds
}

///|
fn run(request : Json) -> Json raise {
  check_json_numbers(request, false)
  let operation : String = @json.from_json(field(request, "operation"))
  if operation == "create" {
    let library : @layout.Library = @json.from_json(field(request, "library"))
    return binary_result(library)
  }
  let library = @layout.parse(input_bytes())
  match operation {
    "inspect" =>
      {
        "library": @json.ToJson::to_json(library),
        "top_cells": @json.ToJson::to_json(@layout.top_cells(library)),
      }
    "roundtrip" => binary_result(library)
    "inventory" => {
      let top : String = @json.from_json(field(request, "top"))
      let max_work = optional_int(request, "max_work", 1000000)
      @json.ToJson::to_json(@layout.layout_inventory(library, top, max_work~))
    }
    "query-layers" => {
      let top : String = @json.from_json(field(request, "top"))
      let max_work = optional_int(request, "max_work", 1000000)
      let layers : Array[@layout.LayerFilter] = @json.from_json(
        field(request, "layers"),
      )
      let result = @layout.query_polygon_windows_on_layers(
        library,
        top,
        layers,
        request_windows(request, max_work),
        max_work~,
        geometry=@json.from_json(field(request, "geometry")),
      )
      @json.ToJson::to_json(result)
    }
    "query" | "query-batch" | "extract" => {
      let top : String = @json.from_json(field(request, "top"))
      let layer : Int32 = @json.from_json(field(request, "layer"))
      let datatype : Int32 = @json.from_json(field(request, "datatype"))
      let max_work = optional_int(request, "max_work", 1000000)
      match operation {
        "query-batch" => {
          let result = @layout.query_polygon_windows(
            library,
            top,
            layer,
            datatype,
            request_windows(request, max_work),
            max_work~,
            geometry=@json.from_json(field(request, "geometry")),
          )
          @json.ToJson::to_json(result)
        }
        "extract" =>
          binary_result(
            @layout.extract_polygon_window(
              library,
              top,
              layer,
              datatype,
              window_bounds(request),
              max_work~,
            ),
          )
        _ => {
          let result = @layout.query_polygon_window(
            library,
            top,
            layer,
            datatype,
            window_bounds(request),
            max_work~,
            geometry=@json.from_json(field(request, "geometry")),
          )
          @json.ToJson::to_json(result)
        }
      }
    }
    "flatten" => {
      let top : String = @json.from_json(field(request, "top"))
      let flat = @layout.flatten(
        library,
        top,
        max_depth=optional_int(request, "max_depth", 64),
        max_work=optional_int(request, "max_work", 1000000),
      )
      let mut area = 0.0
      for p in flat.polygons {
        area = area + @layout.polygon_area(p)
      }
      {
        "layout": @json.ToJson::to_json(flat),
        "polygon_bounds": match @layout.polygon_bounds(flat) {
          Some(bounds) => @json.ToJson::to_json(bounds)
          None => null
        },
        "polygon_area_sum": @json.ToJson::to_json(area),
      }
    }
    _ => raise Failure::Failure("unknown operation: \{operation}")
  }
}

///|
fn main {
  println(run(@json.parse(input())).stringify()) catch {
    error => {
      println(
        ({ "error": @json.ToJson::to_json(@debug.repr(error)) } : Json).stringify(),
      )
      exit_error()
    }
  }
}
