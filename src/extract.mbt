///|
fn fragment_coordinate(
  value : Double,
  path : String,
) -> Int32 raise LayoutError {
  if value < -2147483648.0 || value > 2147483647.0 {
    fail("fragment coordinate outside Int32 at \{path}: \{value}")
  }
  let integer = value.to_int()
  if integer.to_double() != value {
    fail("fragment coordinate is not an integer DBU at \{path}: \{value}")
  }
  integer
}

///|
/// Build a single-cell library of complete polygons intersecting the window.
/// Keeps source units and polygon properties. Emits even transformed BOX
/// elements as BOUNDARY records. An empty selection yields an empty top cell.
/// All transformed coordinates must already be representable in the original
/// integer database grid. The fragment fits the default parser limits.
pub fn extract_polygon_window(
  library : Library,
  top : String,
  layer : Int32,
  datatype : Int32,
  window : Bounds,
  max_work~ : Int32 = 1000000,
  max_depth~ : Int32 = 64,
) -> Library raise LayoutError {
  let result = query_polygon_window(
    library,
    top,
    layer,
    datatype,
    window,
    max_work~,
    max_depth~,
    geometry=true,
  )
  // HEADER, BGNLIB, LIBNAME, UNITS, BGNSTR, STRNAME, ENDSTR and ENDLIB.
  let padded_name = library.name.length() + library.name.length() % 2
  let padded_top = top.length() + top.length() % 2
  let mut remaining = 16777216 - (98 + padded_name + padded_top)
  let mut records_remaining = 1000000 - 8
  let polygons = []
  for polygon in result.polygons {
    // BOUNDARY, LAYER, DATATYPE, XY header and ENDEL.
    remaining -= 24 + 8 * polygon.points.length()
    records_remaining -= 5 + 2 * polygon.properties.length()
    for property in polygon.properties {
      // PROPATTR and PROPVALUE header, followed by even-length ASCII.
      let length = property.value.length()
      remaining -= 10 + length + length % 2
    }
    if remaining < 0 {
      fail("GDSII fragment exceeds 16 MiB at \{polygon.instance_path}")
    }
    if records_remaining < 0 {
      fail("GDSII fragment exceeds 1000000 records at \{polygon.instance_path}")
    }
    let points = []
    for point in polygon.points {
      points.push(
        Point::new(
          fragment_coordinate(point.x, polygon.instance_path),
          fragment_coordinate(point.y, polygon.instance_path),
        ),
      )
    }
    polygons.push({
      layer: polygon.layer,
      datatype: polygon.datatype,
      points,
      kind: "boundary",
      properties: polygon.properties,
    })
  }
  { ..library, cells: [{ ..Cell::new(top), polygons, }], }
}
