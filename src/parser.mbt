///|
fn required(
  fields : Map[Int32, Record],
  kind : Int32,
  element : Record,
) -> Record raise LayoutError {
  match fields.get(kind) {
    Some(r) => r
    None =>
      fail(
        "byte \{element.offset}: element \{element.kind} missing record \{kind}",
      )
  }
}

///|
fn field_short(
  fields : Map[Int32, Record],
  kind : Int32,
  default : Int32,
) -> Int32 raise LayoutError {
  match fields.get(kind) {
    None => default
    Some(r) => {
      need(r, kind, if kind == 23 || kind == 26 { 1 } else { 2 }, 2)
      read_u16(r.data, 0)
    }
  }
}

///|
fn field_long(
  fields : Map[Int32, Record],
  kind : Int32,
) -> Int32 raise LayoutError {
  match fields.get(kind) {
    None => 0
    Some(r) => {
      need(r, kind, 3, 4)
      read_i32(r.data, 0)
    }
  }
}

///|
fn field_real(
  fields : Map[Int32, Record],
  kind : Int32,
  default : Double,
) -> Double raise LayoutError {
  match fields.get(kind) {
    None => default
    Some(r) => {
      need(r, kind, 5, 8)
      decode_real8(r.data)
    }
  }
}

///|
fn allowed(element : Int32, kind : Int32) -> Bool {
  match element {
    8 => kind == 13 || kind == 14 || kind == 16
    45 => kind == 13 || kind == 46 || kind == 16
    9 =>
      kind == 13 ||
      kind == 14 ||
      kind == 15 ||
      kind == 16 ||
      kind == 33 ||
      kind == 48 ||
      kind == 49
    10 => kind == 18 || kind == 16 || kind == 26 || kind == 27 || kind == 28
    11 =>
      kind == 18 ||
      kind == 19 ||
      kind == 16 ||
      kind == 26 ||
      kind == 27 ||
      kind == 28
    12 =>
      kind == 13 ||
      kind == 22 ||
      kind == 23 ||
      kind == 25 ||
      kind == 16 ||
      kind == 26 ||
      kind == 27 ||
      kind == 28
    _ => false
  }
}

///|
fn parse_element(
  records : Array[Record],
  start : Int32,
  cell : Cell,
) -> Int32 raise LayoutError {
  let element = records[start]
  need(element, element.kind, 0, 0)
  let fields : Map[Int32, Record] = Map([])
  let properties : Array[Property] = []
  let mut property : Int32? = None
  let mut idx = start + 1
  while idx < records.length() && records[idx].kind != 17 {
    let r = records[idx]
    if r.kind == 43 {
      if property is Some(_) {
        fail("byte \{r.offset}: property has no value")
      }
      need(r, 43, 2, 2)
      property = Some(read_u16(r.data, 0))
    } else if r.kind == 44 {
      match property {
        None => fail("byte \{r.offset}: property value without attribute")
        Some(attribute) => {
          properties.push({ attribute, value: ascii(r), })
          property = None
        }
      }
    } else {
      if property is Some(_) {
        fail("byte \{r.offset}: missing property value")
      }
      if !allowed(element.kind, r.kind) {
        fail(
          "byte \{r.offset}: record \{r.kind} unsupported in element \{element.kind}",
        )
      }
      if fields.contains(r.kind) {
        fail("byte \{r.offset}: duplicate record \{r.kind}")
      }
      fields[r.kind] = r
    }
    idx = idx + 1
  }
  if idx >= records.length() {
    fail("byte \{element.offset}: missing ENDEL")
  }
  if property is Some(_) {
    fail("byte \{element.offset}: dangling property attribute")
  }
  need(records[idx], 17, 0, 0)
  let points = xy(required(fields, 16, element))
  match element.kind {
    8 | 45 => {
      let dt = if element.kind == 45 { 46 } else { 14 }
      let lr = required(fields, 13, element)
      need(lr, 13, 2, 2)
      let dr = required(fields, dt, element)
      need(dr, dt, 2, 2)
      cell.polygons.push({
        layer: read_u16(lr.data, 0),
        datatype: read_u16(dr.data, 0),
        points,
        kind: if element.kind == 45 {
          "box"
        } else {
          "boundary"
        },
        properties,
      })
    }
    9 => {
      let lr = required(fields, 13, element)
      need(lr, 13, 2, 2)
      let dr = required(fields, 14, element)
      need(dr, 14, 2, 2)
      cell.paths.push({
        layer: read_u16(lr.data, 0),
        datatype: read_u16(dr.data, 0),
        points,
        width: field_long(fields, 15),
        path_type: field_short(fields, 33, 0),
        begin_extension: field_long(fields, 48),
        end_extension: field_long(fields, 49),
        properties,
      })
    }
    10 | 11 | 12 => {
      let flags = field_short(fields, 26, 0)
      if (flags & 32761) != 0 {
        fail("byte \{element.offset}: reserved STRANS bits")
      }
      let reflection = (flags & 32768) != 0
      let absolute_magnification = (flags & 4) != 0
      let absolute_angle = (flags & 2) != 0
      let magnification = field_real(fields, 27, 1.0)
      let angle = field_real(fields, 28, 0.0)
      if element.kind == 12 {
        if points.length() != 1 {
          fail("TEXT requires one XY point")
        }
        let lr = required(fields, 13, element)
        need(lr, 13, 2, 2)
        let tr = required(fields, 22, element)
        need(tr, 22, 2, 2)
        cell.labels.push({
          layer: read_u16(lr.data, 0),
          texttype: read_u16(tr.data, 0),
          text: ascii(required(fields, 25, element)),
          origin: points[0],
          presentation: field_short(fields, 23, 0),
          reflection,
          magnification,
          angle,
          absolute_magnification,
          absolute_angle,
          properties,
        })
      } else {
        let name = ascii(required(fields, 18, element))
        let mut columns = 1
        let mut rows = 1
        let mut column_span = Point::new(0, 0)
        let mut row_span = Point::new(0, 0)
        if element.kind == 11 {
          if points.length() != 3 {
            fail("AREF requires three XY points")
          }
          let cr = required(fields, 19, element)
          need(cr, 19, 2, 4)
          columns = read_u16(cr.data, 0)
          rows = read_u16(cr.data, 2)
          // Spans may exceed Int32 even though the encoded endpoints do not.
          let cx = points[1].x.to_int64() - points[0].x.to_int64()
          let cy = points[1].y.to_int64() - points[0].y.to_int64()
          let rx = points[2].x.to_int64() - points[0].x.to_int64()
          let ry = points[2].y.to_int64() - points[0].y.to_int64()
          if cx < -2147483648L ||
            cx > 2147483647L ||
            cy < -2147483648L ||
            cy > 2147483647L ||
            rx < -2147483648L ||
            rx > 2147483647L ||
            ry < -2147483648L ||
            ry > 2147483647L {
            fail("AREF span exceeds supported Int32 displacement")
          }
          column_span = Point::new(cx.to_int(), cy.to_int())
          row_span = Point::new(rx.to_int(), ry.to_int())
        } else if points.length() != 1 {
          fail("SREF requires one XY point")
        }
        cell.references.push({
          cell: name,
          origin: points[0],
          columns,
          rows,
          column_span,
          row_span,
          is_array: element.kind == 11,
          reflection,
          magnification,
          angle,
          absolute_magnification,
          absolute_angle,
          properties,
        })
      }
    }
    _ => fail("unsupported element")
  }
  idx + 1
}

///|
/// Strict bounded reader. Unsupported records fail rather than being silently lost.
pub fn parse(
  data : Bytes,
  max_bytes~ : Int32 = 16777216,
  max_records~ : Int32 = 1000000,
) -> Library raise LayoutError {
  if max_bytes < 0 || max_records <= 0 || data.length() > max_bytes {
    fail("input exceeds byte limit or invalid limits")
  }
  let r = scan(data, max_records)
  if r.length() < 5 {
    fail("incomplete GDS library")
  }
  need(r[0], 0, 2, 2)
  let version = read_u16(r[0].data, 0)
  need(r[1], 1, 2, 24)
  if r[2].kind != 2 {
    fail("missing LIBNAME")
  }
  let name = ascii(r[2])
  need(r[3], 3, 5, 16)
  let user_unit = decode_real8(r[3].data.exact_view(end=8).to_owned())
  let precision = decode_real8(r[3].data.exact_view(start=8).to_owned())
  let cells : Array[Cell] = []
  let mut idx = 4
  while idx < r.length() && r[idx].kind != 4 {
    need(r[idx], 5, 2, 24)
    idx = idx + 1
    if idx >= r.length() || r[idx].kind != 6 {
      fail("missing STRNAME")
    }
    let cell = Cell::new(ascii(r[idx]))
    idx = idx + 1
    while idx < r.length() && r[idx].kind != 7 {
      if ![8, 9, 10, 11, 12, 45].contains(r[idx].kind) {
        fail("byte \{r[idx].offset}: unsupported element record \{r[idx].kind}")
      }
      idx = parse_element(r, idx, cell)
    }
    if idx >= r.length() {
      fail("cell \{cell.name}: missing ENDSTR")
    }
    need(r[idx], 7, 0, 0)
    idx = idx + 1
    cells.push(cell)
  }
  if idx >= r.length() {
    fail("missing ENDLIB")
  }
  need(r[idx], 4, 0, 0)
  if idx + 1 != r.length() {
    fail("records after ENDLIB")
  }
  let library = { name, version, user_unit, precision, cells, }
  validate(library)
  library
}
