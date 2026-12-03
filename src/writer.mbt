///|
fn emit_dates(out : Array[Byte], kind : Int32) -> Unit raise LayoutError {
  let payload = []
  // Deterministic timestamps: 2000-01-01 00:00:00, creation and modification.
  for n in [2000, 1, 1, 0, 0, 0, 2000, 1, 1, 0, 0, 0] {
    emit_u16(payload, n)
  }
  append_record(out, kind, 2, payload)
}

///|
fn emit_properties(
  out : Array[Byte],
  properties : Array[Property],
) -> Unit raise LayoutError {
  for p in properties {
    emit_short(out, 43, p.attribute)
    emit_ascii(out, 44, p.value)
  }
}

///|
fn emit_transform(
  out : Array[Byte],
  reflection : Bool,
  magnification : Double,
  angle : Double,
  abs_mag : Bool,
  abs_angle : Bool,
) -> Unit raise LayoutError {
  let flags = (if reflection { 32768 } else { 0 }) |
    (if abs_mag { 4 } else { 0 }) |
    (if abs_angle { 2 } else { 0 })
  if flags != 0 || magnification != 1.0 || angle != 0.0 {
    emit_short(out, 26, flags, dtype=1)
    if magnification != 1.0 {
      emit_real(out, 27, magnification)
    }
    if angle != 0.0 {
      emit_real(out, 28, angle)
    }
  }
}

///|
/// Deterministic semantic writer: preserves supported elements and properties;
/// normalizes record ordering and timestamps (not byte-identical archival).
pub fn write(library : Library) -> Bytes raise LayoutError {
  validate(library)
  let out = []
  emit_short(out, 0, library.version)
  emit_dates(out, 1)
  emit_ascii(out, 2, library.name)
  let units = encode_real8(library.user_unit).to_array()
  for b in encode_real8(library.precision) {
    units.push(b)
  }
  append_record(out, 3, 5, units)
  for cell in library.cells {
    emit_dates(out, 5)
    emit_ascii(out, 6, cell.name)
    for p in cell.polygons {
      let kind = if p.kind == "box" { 45 } else { 8 }
      append_record(out, kind, 0, [])
      emit_short(out, 13, p.layer)
      emit_short(out, if kind == 45 { 46 } else { 14 }, p.datatype)
      emit_xy(out, p.points)
      emit_properties(out, p.properties)
      append_record(out, 17, 0, [])
    }
    for p in cell.paths {
      append_record(out, 9, 0, [])
      emit_short(out, 13, p.layer)
      emit_short(out, 14, p.datatype)
      if p.path_type != 0 {
        emit_short(out, 33, p.path_type)
      }
      if p.width != 0 {
        emit_long(out, 15, p.width)
      }
      if p.path_type == 4 {
        emit_long(out, 48, p.begin_extension)
        emit_long(out, 49, p.end_extension)
      }
      emit_xy(out, p.points)
      emit_properties(out, p.properties)
      append_record(out, 17, 0, [])
    }
    for t in cell.labels {
      append_record(out, 12, 0, [])
      emit_short(out, 13, t.layer)
      emit_short(out, 22, t.texttype)
      if t.presentation != 0 {
        emit_short(out, 23, t.presentation, dtype=1)
      }
      emit_transform(
        out,
        t.reflection,
        t.magnification,
        t.angle,
        t.absolute_magnification,
        t.absolute_angle,
      )
      emit_xy(out, [t.origin])
      emit_ascii(out, 25, t.text)
      emit_properties(out, t.properties)
      append_record(out, 17, 0, [])
    }
    for r in cell.references {
      append_record(out, if r.is_array { 11 } else { 10 }, 0, [])
      emit_ascii(out, 18, r.cell)
      emit_transform(
        out,
        r.reflection,
        r.magnification,
        r.angle,
        r.absolute_magnification,
        r.absolute_angle,
      )
      if r.is_array {
        let counts = []
        emit_u16(counts, r.columns)
        emit_u16(counts, r.rows)
        append_record(out, 19, 2, counts)
        let (column, row) = match r.array_endpoints {
          Some(endpoints) => (endpoints.column, endpoints.row)
          None =>
            (
              Point::new(
                r.origin.x + r.column_span.x,
                r.origin.y + r.column_span.y,
              ),
              Point::new(r.origin.x + r.row_span.x, r.origin.y + r.row_span.y),
            )
        }
        emit_xy(out, [r.origin, column, row])
      } else {
        emit_xy(out, [r.origin])
      }
      emit_properties(out, r.properties)
      append_record(out, 17, 0, [])
    }
    append_record(out, 7, 0, [])
  }
  append_record(out, 4, 0, [])
  Bytes::from_array(out)
}
