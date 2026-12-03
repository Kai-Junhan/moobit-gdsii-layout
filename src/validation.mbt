///|
fn check_name(
  name : String,
  label : String,
  max_len : Int32,
) -> Unit raise LayoutError {
  if name.length() < 1 || name.length() > max_len {
    fail("\{label}: invalid string length")
  }
  for c in name {
    if c.to_int() < 32 || c.to_int() > 126 {
      fail("\{label}: printable ASCII required")
    }
  }
}

///|
fn check_layer(layer : Int32, datatype : Int32) -> Unit raise LayoutError {
  if layer < 0 || layer > 32767 || datatype < 0 || datatype > 32767 {
    fail("layer/type outside 0..32767")
  }
}

///|
fn check_properties(properties : Array[Property]) -> Unit raise LayoutError {
  let seen : Map[Int32, Bool] = Map([])
  for p in properties {
    if p.attribute < 1 || p.attribute > 127 {
      fail("property attribute outside 1..127")
    }
    if seen.contains(p.attribute) {
      fail("duplicate property attribute")
    }
    seen[p.attribute] = true
    check_name(p.value, "property value", 65529)
  }
}

///|
fn check_transform(
  magnification : Double,
  angle : Double,
) -> Unit raise LayoutError {
  if !finite(magnification) || magnification <= 0.0 || !finite(angle) {
    fail("invalid reference transform")
  }
}

///|
pub fn validate(library : Library) -> Unit raise LayoutError {
  check_name(library.name, "library name", 255)
  if library.version < 0 || library.version > 32767 {
    fail("invalid GDS version")
  }
  if !finite(library.user_unit) ||
    library.user_unit <= 0.0 ||
    !finite(library.precision) ||
    library.precision <= 0.0 {
    fail("units must be finite and positive")
  }
  let names : Map[String, Bool] = Map([])
  for cell in library.cells {
    check_name(cell.name, "cell name", 32)
    if names.contains(cell.name) {
      fail("duplicate cell name: \{cell.name}")
    }
    names[cell.name] = true
    for p in cell.polygons {
      check_layer(p.layer, p.datatype)
      check_properties(p.properties)
      if p.kind != "boundary" && p.kind != "box" {
        fail("polygon kind must be boundary or box")
      }
      if p.points.length() < 4 || p.points.length() > 8191 {
        fail("polygon needs 4..8191 points including closure")
      }
      if p.points[0] != p.points[p.points.length() - 1] {
        fail("polygon is not closed")
      }
      if p.kind == "box" {
        if p.points.length() != 5 {
          fail("BOX requires five points")
        }
        for i = 0; i < 4; i = i + 1 {
          let a = p.points[i]
          let b = p.points[i + 1]
          if (a.x != b.x && a.y != b.y) || a == b {
            fail("BOX must have nonzero orthogonal edges")
          }
          let c = p.points[(i + 2) % 4]
          if (a.x == b.x) == (b.x == c.x) {
            fail("BOX edges must alternate axes")
          }
        }
      }
    }
    for p in cell.paths {
      check_layer(p.layer, p.datatype)
      check_properties(p.properties)
      if p.points.length() < 2 || p.points.length() > 8191 {
        fail("PATH needs 2..8191 points")
      }
      if ![0, 1, 2, 4].contains(p.path_type) {
        fail("unsupported path type")
      }
      if p.path_type != 4 && (p.begin_extension != 0 || p.end_extension != 0) {
        fail("extensions require PATHTYPE 4")
      }
    }
    for t in cell.labels {
      check_layer(t.layer, t.texttype)
      check_properties(t.properties)
      check_name(t.text, "text", 512)
      check_transform(t.magnification, t.angle)
      if t.presentation < 0 ||
        t.presentation > 63 ||
        (t.presentation & 3) == 3 ||
        ((t.presentation >> 2) & 3) == 3 {
        fail("invalid text presentation")
      }
    }
    for r in cell.references {
      check_name(r.cell, "referenced cell", 32)
      check_properties(r.properties)
      check_transform(r.magnification, r.angle)
      if r.columns < 1 || r.columns > 32767 || r.rows < 1 || r.rows > 32767 {
        fail("invalid array dimensions")
      }
      if !r.is_array &&
        (
          r.columns != 1 ||
          r.rows != 1 ||
          r.column_span != Point::new(0, 0) ||
          r.row_span != Point::new(0, 0) ||
          r.array_endpoints is Some(_)
        ) {
        fail("SREF must not contain array spacing")
      }
      if r.array_endpoints is Some(endpoints) {
        if r.column_span != Point::new(0, 0) || r.row_span != Point::new(0, 0) {
          fail("AREF cannot specify both spans and wide endpoints")
        }
        let canonical = r.with_array_endpoints(
          r.columns,
          r.rows,
          endpoints.column,
          endpoints.row,
        )
        if canonical.array_endpoints is None {
          fail(
            "AREF endpoints fit in Int32 spans; use column_span and row_span",
          )
        }
        continue
      }
      for delta in [r.column_span, r.row_span] {
        let x = r.origin.x.to_int64() + delta.x.to_int64()
        let y = r.origin.y.to_int64() + delta.y.to_int64()
        if !fits_int32(x) || !fits_int32(y) {
          fail("AREF endpoint exceeds Int32")
        }
      }
    }
  }
  for cell in library.cells {
    for r in cell.references {
      if !names.contains(r.cell) {
        fail("cell \{cell.name}: unresolved reference \{r.cell}")
      }
    }
  }
}

///|
pub fn top_cells(library : Library) -> Array[String] raise LayoutError {
  validate(library)
  let referenced : Map[String, Bool] = Map([])
  for c in library.cells {
    for r in c.references {
      referenced[r.cell] = true
    }
  }
  library.cells.filter(c => !referenced.contains(c.name)).map(c => c.name)
}
