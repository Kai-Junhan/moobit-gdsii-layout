///|
priv struct Record {
  offset : Int32
  kind : Int32
  dtype : Int32
  data : Bytes
}

///|
fn[T] fail(message : String) -> T raise LayoutError {
  raise LayoutError(message)
}

///|
fn read_u16(data : Bytes, at : Int32) -> Int32 {
  data[at].to_int() * 256 + data[at + 1].to_int()
}

///|
fn read_i32(data : Bytes, at : Int32) -> Int32 {
  let u = (data[at].to_uint() << 24) |
    (data[at + 1].to_uint() << 16) |
    (data[at + 2].to_uint() << 8) |
    data[at + 3].to_uint()
  u.reinterpret_as_int()
}

///|
fn emit_u16(out : Array[Byte], n : Int32) -> Unit {
  out.push(((n >> 8) & 255).to_byte())
  out.push((n & 255).to_byte())
}

///|
fn emit_i32(out : Array[Byte], n : Int32) -> Unit {
  for shift in [24, 16, 8, 0] {
    out.push(((n >> shift) & 255).to_byte())
  }
}

///|
/// Decode GDSII's base-16 real, which is not an IEEE float.
pub fn decode_real8(data : Bytes) -> Double raise LayoutError {
  if data.length() != 8 {
    fail("real8 requires exactly eight bytes")
  }
  let mut fraction = 0.0
  let mut factor = 1.0 / 256.0
  for i = 1; i < 8; i = i + 1 {
    fraction = fraction + data[i].to_double() * factor
    factor = factor / 256.0
  }
  if fraction == 0.0 {
    if data[0] != 0 {
      fail("noncanonical zero GDS real")
    }
    return 0.0
  }
  if data[1] < 16 {
    fail("unnormalized GDS real")
  }
  let sign = if (data[0].to_int() & 128) != 0 { -1.0 } else { 1.0 }
  sign * fraction * @math.pow(16.0, (data[0].to_int() & 127).to_double() - 64.0)
}

///|
pub fn encode_real8(value : Double) -> Bytes raise LayoutError {
  if !finite(value) {
    fail("cannot encode a nonfinite GDS real")
  }
  if value == 0.0 {
    return Bytes::make(8, 0)
  }
  let mut f = value.abs()
  let mut exponent = 64
  while f >= 1.0 {
    f = f / 16.0
    exponent = exponent + 1
  }
  while f < 1.0 / 16.0 {
    f = f * 16.0
    exponent = exponent - 1
  }
  if exponent < 0 || exponent > 127 {
    fail("GDS real exponent out of range")
  }
  let out : Array[Byte] = []
  out.push((exponent + (if value < 0.0 { 128 } else { 0 })).to_byte())
  for _i = 0; _i < 7; _i = _i + 1 {
    f = f * 256.0
    let n = f.to_int()
    out.push(n.to_byte())
    f = f - n.to_double()
  }
  Bytes::from_array(out)
}

///|
fn scan(data : Bytes, max_records : Int32) -> Array[Record] raise LayoutError {
  let records = []
  let mut pos = 0
  while pos < data.length() {
    if records.length() >= max_records {
      fail("record count limit exceeded")
    }
    if data.length() - pos < 4 {
      fail("byte \{pos}: truncated record header")
    }
    let size = read_u16(data, pos)
    if size < 4 || size % 2 != 0 {
      fail("byte \{pos}: invalid record length \{size}")
    }
    if size > data.length() - pos {
      fail("byte \{pos}: truncated record payload")
    }
    let kind = data[pos + 2].to_int()
    let dtype = data[pos + 3].to_int()
    records.push({
      offset: pos,
      kind,
      dtype,
      data: data.exact_view(start=pos + 4, end=pos + size).to_owned(),
    })
    pos = pos + size
    if kind == 4 && dtype == 0 && size == 4 && pos < data.length() {
      // Some tools pad the last stream block to 2048 bytes after ENDLIB.
      let padding = (2048 - pos % 2048) % 2048
      if data.length() - pos != padding {
        fail(
          "byte \{pos}: expected zero padding to the next 2048-byte boundary after ENDLIB",
        )
      }
      for at = pos; at < data.length(); at = at + 1 {
        if data[at] != 0 {
          fail("byte \{at}: nonzero byte after ENDLIB")
        }
      }
      break
    }
  }
  records
}

///|
fn need(
  rec : Record,
  kind : Int32,
  dtype : Int32,
  size : Int32,
) -> Unit raise LayoutError {
  if rec.kind != kind || rec.dtype != dtype || rec.data.length() != size {
    fail(
      "byte \{rec.offset}: expected record \{kind} / type \{dtype} / bytes \{size}, got \{rec.kind} / \{rec.dtype} / \{rec.data.length()}",
    )
  }
}

///|
fn ascii(rec : Record) -> String raise LayoutError {
  if rec.dtype != 6 || rec.data.length() == 0 {
    fail("byte \{rec.offset}: expected nonempty ASCII record")
  }
  let chars : Array[Char] = []
  for i, b in rec.data {
    let c = b.to_int()
    if c == 0 && i == rec.data.length() - 1 {
      break
    }
    if c < 32 || c > 126 {
      fail("byte \{rec.offset}: non-printable ASCII string")
    }
    chars.push(c.to_char().unwrap())
  }
  String::from_array(chars)
}

///|
fn xy(rec : Record) -> Array[Point] raise LayoutError {
  if rec.dtype != 3 || rec.data.length() == 0 || rec.data.length() % 8 != 0 {
    fail("byte \{rec.offset}: malformed XY record")
  }
  let points = []
  for i = 0; i < rec.data.length(); i = i + 8 {
    points.push(Point::new(read_i32(rec.data, i), read_i32(rec.data, i + 4)))
  }
  points
}

///|
fn append_record(
  out : Array[Byte],
  kind : Int32,
  dtype : Int32,
  payload : Array[Byte],
) -> Unit raise LayoutError {
  let size = payload.length() + 4
  if size > 65534 || size % 2 != 0 {
    fail("record exceeds 65534 bytes or has odd length")
  }
  emit_u16(out, size)
  out.push(kind.to_byte())
  out.push(dtype.to_byte())
  for b in payload {
    out.push(b)
  }
}

///|
fn emit_short(
  out : Array[Byte],
  kind : Int32,
  value : Int32,
  dtype~ : Int32 = 2,
) -> Unit raise LayoutError {
  let payload = []
  emit_u16(payload, value)
  append_record(out, kind, dtype, payload)
}

///|
fn emit_long(
  out : Array[Byte],
  kind : Int32,
  value : Int32,
) -> Unit raise LayoutError {
  let payload = []
  emit_i32(payload, value)
  append_record(out, kind, 3, payload)
}

///|
fn emit_ascii(
  out : Array[Byte],
  kind : Int32,
  value : String,
) -> Unit raise LayoutError {
  let payload : Array[Byte] = []
  for c in value {
    if c.to_int() < 32 || c.to_int() > 126 {
      fail("GDS string must be printable ASCII")
    }
    payload.push(c.to_int().to_byte())
  }
  if payload.length() == 0 {
    fail("GDS string must not be empty")
  }
  if payload.length() % 2 != 0 {
    payload.push(0)
  }
  append_record(out, kind, 6, payload)
}

///|
fn emit_real(
  out : Array[Byte],
  kind : Int32,
  value : Double,
) -> Unit raise LayoutError {
  append_record(out, kind, 5, encode_real8(value).to_array())
}

///|
fn emit_xy(out : Array[Byte], points : Array[Point]) -> Unit raise LayoutError {
  let payload = []
  for p in points {
    emit_i32(payload, p.x)
    emit_i32(payload, p.y)
  }
  append_record(out, 16, 3, payload)
}

///|
fn finite(value : Double) -> Bool {
  value == value && value.abs() <= 1.7976931348623157e308
}
