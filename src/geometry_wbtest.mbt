///|
fn close(actual : Double, expected : Double) -> Unit raise {
  assert_true((actual - expected).abs() < 1.0e-8)
}

///|
fn triangle_library() -> Library {
  let lib = Library::new("TEST")
  let leaf = Cell::new("LEAF")
  leaf.polygons.push(
    Polygon::new(1, 2, [
      Point::new(0, 0),
      Point::new(4, 0),
      Point::new(0, 2),
      Point::new(0, 0),
    ]),
  )
  lib.cells.push(leaf)
  lib
}

///|
fn rejects(action : () -> Unit raise LayoutError) -> Unit raise {
  let rejected = try {
    action()
    false
  } catch {
    _ => true
  }
  assert_true(rejected)
}

///|
test "known GDS real8 encoding" {
  assert_eq(encode_real8(1.0), b"\x41\x10\x00\x00\x00\x00\x00\x00")
  assert_eq(encode_real8(-1.0), b"\xc1\x10\x00\x00\x00\x00\x00\x00")
  assert_eq(decode_real8(b"\x42\x10\x00\x00\x00\x00\x00\x00"), 16.0)
  assert_eq(encode_real8(0.0), Bytes::make(8, 0))
  for n in [0.001, 1.0e-9, -0.125, 12345.0, 1.0e70, 1.0e-70] {
    assert_true((decode_real8(encode_real8(n)) / n - 1.0).abs() < 1.0e-14)
  }
}

///|
test "invalid reals fail" {
  rejects(() => ignore(decode_real8(b"\x41\x01\x00\x00\x00\x00\x00\x00")))
  rejects(() => ignore(decode_real8(b"\x41\x00\x00\x00\x00\x00\x00\x00")))
  rejects(() => ignore(decode_real8(b"\x00")))
  rejects(() => ignore(encode_real8(1.0e100)))
}

///|
test "semantic roundtrip and deterministic writer" {
  let lib = triangle_library()
  assert_true(parse(write(lib)) == lib)
  assert_eq(write(parse(write(lib))), write(lib))
}

///|
test "truncated and trailing stream rejected" {
  let data = write(triangle_library())
  for length = 0; length < data.length(); length = length + 1 {
    rejects(() => ignore(parse(data.exact_view(end=length).to_owned())))
  }
  let bytes = data.to_array()
  bytes.push(0)
  bytes.push(0)
  rejects(() => ignore(parse(Bytes::from_array(bytes))))
}

///|
test "record and byte limits" {
  let data = write(triangle_library())
  rejects(() => ignore(parse(data, max_records=2)))
  rejects(() => ignore(parse(data, max_bytes=1)))
}

///|
test "direct triangle area and bounds" {
  let flat = flatten(triangle_library(), "LEAF")
  close(polygon_area(flat.polygons[0]), 4.0)
  let b = polygon_bounds(flat).unwrap()
  close(b.min_x, 0.0)
  close(b.min_y, 0.0)
  close(b.max_x, 4.0)
  close(b.max_y, 2.0)
}

///|
test "rotation reflection and scale composition" {
  let lib = triangle_library()
  let mid = Cell::new("MID")
  mid.references.push({
    ..Reference::new("LEAF", Point::new(3, 5)),
    angle: 90.0,
    reflection: true,
    magnification: 2.0,
  })
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("MID", Point::new(10, 20)),
    angle: 90.0,
    reflection: true,
    magnification: 3.0,
  })
  lib.cells.push(mid)
  lib.cells.push(top)
  let p = flatten(lib, "TOP").polygons[0]
  close(p.points[0].x, 25.0)
  close(p.points[0].y, 29.0)
  close(p.points[1].x, 49.0)
  close(p.points[1].y, 29.0)
  close(p.points[2].x, 25.0)
  close(p.points[2].y, 41.0)
  close(polygon_area(p), 144.0)
  assert_eq(p.source_cell, "LEAF")
  assert_true(p.instance_path.contains("MID"))
}

///|
test "AREF uses count divisor and parent-space lattice" {
  let lib = triangle_library()
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(10, 20)),
    is_array: true,
    columns: 3,
    rows: 2,
    column_span: Point::new(10, 0),
    row_span: Point::new(0, 9),
    angle: 90.0,
    magnification: 2.0,
  })
  lib.cells.push(top)
  let flat = flatten(lib, "TOP")
  assert_eq(flat.polygons.length(), 6)
  close(flat.polygons[2].points[0].x, 10.0 + 10.0 / 3.0)
  close(flat.polygons[1].points[0].y, 24.5)
  close(flat.polygons[0].points[1].x, 10.0)
  close(flat.polygons[0].points[1].y, 28.0)
}

///|
test "cycles and depth bounded" {
  let lib = triangle_library()
  lib.cells[0].references.push(Reference::new("LEAF", Point::new(0, 0)))
  rejects(() => ignore(flatten(lib, "LEAF")))
  lib.cells[0].references.clear()
  let top = Cell::new("TOP")
  top.references.push(Reference::new("LEAF", Point::new(0, 0)))
  lib.cells.push(top)
  rejects(() => ignore(flatten(lib, "TOP", max_depth=0)))
  assert_eq(flatten(lib, "TOP", max_depth=1).polygons.length(), 1)
}

///|
test "empty huge arrays bounded before traversal" {
  let lib = Library::new("TEST")
  lib.cells.push(Cell::new("EMPTY"))
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("EMPTY", Point::new(0, 0)),
    is_array: true,
    columns: 32767,
    rows: 32767,
  })
  lib.cells.push(top)
  rejects(() => ignore(flatten(lib, "TOP", max_work=100)))
}

///|
test "vertices counted and empty bounds" {
  rejects(() => ignore(flatten(triangle_library(), "LEAF", max_work=5)))
  assert_eq(
    flatten(triangle_library(), "LEAF", max_work=6).polygons.length(),
    1,
  )
  assert_true(polygon_bounds({ polygons: [], paths: [], labels: [], }) is None)
}

///|
test "absolute flags preserved and never silently flattened" {
  let lib = triangle_library()
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(0, 0)),
    absolute_angle: true,
  })
  lib.cells.push(top)
  assert_true(parse(write(lib)) == lib)
  rejects(() => ignore(flatten(lib, "TOP")))
}

///|
test "unresolved references and duplicates fail" {
  let lib = triangle_library()
  lib.cells[0].references.push(Reference::new("MISSING", Point::new(0, 0)))
  rejects(() => validate(lib))
  lib.cells[0].references.clear()
  lib.cells.push(Cell::new("LEAF"))
  rejects(() => validate(lib))
}

///|
test "Int32 extremes roundtrip" {
  let lib = triangle_library()
  lib.cells[0].polygons.clear()
  lib.cells[0].polygons.push(
    Polygon::new(0, 0, [
      Point::new(-2147483648, -2147483648),
      Point::new(2147483647, -2147483648),
      Point::new(0, 2147483647),
      Point::new(-2147483648, -2147483648),
    ]),
  )
  assert_true(parse(write(lib)) == lib)
  assert_true(polygon_area(flatten(lib, "LEAF").polygons[0]) > 0.0)
}

///|
test "path absolute widths and custom extensions" {
  let lib = triangle_library()
  lib.cells[0].paths.push({
    layer: 2,
    datatype: 3,
    points: [Point::new(0, 0), Point::new(10, 0)],
    width: -4,
    path_type: 4,
    begin_extension: 2,
    end_extension: 3,
    properties: [],
  })
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(0, 0)),
    magnification: 3.0,
  })
  lib.cells.push(top)
  assert_true(parse(write(lib)) == lib)
  let path = flatten(lib, "TOP").paths[0]
  close(path.width, 4.0)
  close(path.begin_extension, 6.0)
  close(path.end_extension, 9.0)
}

///|
test "property validation and roundtrip" {
  let lib = triangle_library()
  let old = lib.cells[0].polygons[0]
  lib.cells[0].polygons[0] = {
    ..old,
    properties: [{ attribute: 1, value: "source", }],
  }
  assert_true(parse(write(lib)) == lib)
  lib.cells[0].polygons[0] = {
    ..old,
    properties: [{ attribute: 1, value: "a", }, { attribute: 1, value: "b", }],
  }
  rejects(() => validate(lib))
}

///|
test "BOX rejects backtracking degenerate rectangles" {
  let lib = triangle_library()
  lib.cells[0].polygons[0] = {
    ..lib.cells[0].polygons[0],
    kind: "box",
    points: [
      Point::new(0, 0),
      Point::new(1, 0),
      Point::new(2, 0),
      Point::new(1, 0),
      Point::new(0, 0),
    ],
  }
  rejects(() => validate(lib))
  lib.cells[0].polygons[0] = {
    ..lib.cells[0].polygons[0],
    points: [
      Point::new(0, 0),
      Point::new(5, 0),
      Point::new(5, 2),
      Point::new(0, 2),
      Point::new(0, 0),
    ],
  }
  assert_true(parse(write(lib)) == lib)
}

///|
test "negative scale, invalid layer and open polygons fail" {
  let lib = triangle_library()
  let original = lib.cells[0].polygons[0]
  lib.cells[0].polygons[0] = { ..original, layer: -1, }
  rejects(() => validate(lib))
  lib.cells[0].polygons[0] = {
    ..original,
    points: [
      Point::new(0, 0),
      Point::new(2, 0),
      Point::new(0, 2),
      Point::new(1, 1),
    ],
  }
  rejects(() => validate(lib))
  lib.cells[0].polygons[0] = original
  lib.cells[0].references.push({
    ..Reference::new("LEAF", Point::new(0, 0)),
    magnification: -1.0,
  })
  rejects(() => validate(lib))
}

///|
test "scaled path widths and transformed label properties" {
  let lib = triangle_library()
  lib.cells[0].paths.push({
    layer: 1,
    datatype: 0,
    points: [Point::new(0, 0), Point::new(2, 0)],
    width: 5,
    path_type: 0,
    begin_extension: 0,
    end_extension: 0,
    properties: [],
  })
  lib.cells[0].labels.push({
    layer: 2,
    texttype: 1,
    text: "odd",
    origin: Point::new(3, 4),
    presentation: 5,
    reflection: true,
    magnification: 2.0,
    angle: 30.0,
    absolute_angle: false,
    absolute_magnification: false,
    properties: [{ attribute: 5, value: "text-prop", }],
  })
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(10, 20)),
    magnification: 3.0,
    reflection: true,
    angle: 90.0,
  })
  lib.cells.push(top)
  assert_true(parse(write(lib)) == lib)
  let flat = flatten(lib, "TOP")
  close(flat.paths[0].width, 15.0)
  let label = flat.labels[0]
  close(label.origin.x, 22.0)
  close(label.origin.y, 29.0)
  close(label.angle, 60.0)
  close(label.magnification, 6.0)
  assert_true(!label.reflection)
  assert_eq(label.presentation, 5)
  assert_eq(label.properties[0].value, "text-prop")
}

///|
test "unknown root and invalid resource options rejected" {
  rejects(() => ignore(flatten(triangle_library(), "UNKNOWN")))
  rejects(() => ignore(flatten(triangle_library(), "LEAF", max_depth=257)))
  rejects(() => ignore(flatten(triangle_library(), "LEAF", max_work=0)))
}

///|
test "polygon window prunes a billion AREF instances" {
  let lib = triangle_library()
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(-50, -25)),
    is_array: true,
    columns: 32767,
    rows: 32767,
    column_span: Point::new(327670, 0),
    row_span: Point::new(0, 327670),
  })
  lib.cells.push(top)
  let window = Bounds::new(20.0, 85.0, 24.0, 87.0)
  let result = query_polygon_window(lib, "TOP", 1, 2, window, max_work=100)
  assert_eq(result.polygons.length(), 1)
  assert_eq(result.polygons[0].instance_path, "TOP/0:LEAF[7,11]")
  assert_eq(result.visited_instances, 2)
  assert_true(result.tested_array_blocks <= 61)
  close(result.polygons[0].points[0].x, 20.0)
  close(result.polygons[0].points[0].y, 85.0)
  rejects(() => {
    ignore(query_polygon_window(lib, "TOP", 1, 2, window, max_work=5))
  })
}

///|
test "wide AREF endpoints preserve both signed Int32 extremes" {
  let lib = triangle_library()
  let top = Cell::new("TOP")
  let low = -2147483648
  let high = 2147483647
  let reference = Reference::new("LEAF", Point::new(high, low)).with_array_endpoints(
    3,
    2,
    Point::new(low, low),
    Point::new(high, high),
  )
  top.references.push(reference)
  lib.cells.push(top)
  let reread = parse(write(lib))
  assert_true(reread == lib)
  let expected_path = "TOP/0:LEAF[2,1]"
  let flat = flatten(reread, "TOP")
  let rings = flat.polygons.filter(p => p.instance_path == expected_path)
  assert_eq(rings.length(), 1)
  let ring = rings[0]
  close(ring.points[0].x, -715827883.0)
  close(ring.points[0].y, -0.5)
  let bounds = Bounds::new(-715827882.5, 0.0, -715827882.5, 0.0)
  let hits = query_polygon_window(reread, "TOP", 1, 2, bounds, geometry=true)
  assert_eq(hits.polygons.length(), 1)
  assert_eq(hits.polygons[0].instance_path, expected_path)
  assert_eq(hits.polygons[0].points, ring.points)
}

///|
test "polygon window handles skewed, fractional and mirrored nested arrays" {
  let lib = triangle_library()
  let middle = Cell::new("MID")
  middle.references.push({
    ..Reference::new("LEAF", Point::new(4, -17)),
    is_array: true,
    columns: 7,
    rows: 5,
    column_span: Point::new(181, 35),
    row_span: Point::new(11, -149),
    magnification: 1.5,
    angle: 37.0,
    reflection: true,
  })
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("MID", Point::new(-70, 87)),
    magnification: 2.0,
    angle: -62.0,
    reflection: true,
  })
  lib.cells.push(middle)
  lib.cells.push(top)
  let all = flatten(lib, "TOP")
  for polygon in all.polygons {
    let p = polygon.points[1]
    let result = query_polygon_window(
      lib,
      "TOP",
      1,
      2,
      Bounds::new(p.x, p.y, p.x, p.y),
    )
    assert_true(
      result.polygons.any(hit => {
        hit.instance_path == polygon.instance_path &&
        hit.points == polygon.points
      }),
    )
  }
  let empty = query_polygon_window(
    lib,
    "TOP",
    2,
    1,
    Bounds::new(-500.0, -500.0, 500.0, 500.0),
  )
  assert_eq(empty.polygons.length(), 0)
  assert_eq(empty.visited_instances, 0)
}

///|
test "polygon window batch shares index work and preserves ordered results" {
  let lib = triangle_library()
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(0, 0)),
    is_array: true,
    columns: 32767,
    rows: 32767,
    column_span: Point::new(327670, 0),
    row_span: Point::new(0, 327670),
  })
  lib.cells.push(top)
  let near = Bounds::new(10.0, 20.0, 11.0, 21.0)
  let outside_triangle = Bounds::new(13.0, 21.75, 13.5, 22.0)
  let far = Bounds::new(327660.0, 327660.0, 327661.0, 327661.0)
  let windows = [near, outside_triangle, far, near]
  let batch = query_polygon_windows(lib, "TOP", 1, 2, windows, geometry=true)
  assert_eq(batch.results.length(), windows.length())
  assert_eq(batch.results[0].polygons[0].instance_path, "TOP/0:LEAF[1,2]")
  assert_eq(batch.results[1].polygons.length(), 0)
  assert_eq(
    batch.results[2].polygons[0].instance_path,
    "TOP/0:LEAF[32766,32766]",
  )
  let mut separate_work = 0
  let mut batch_work = batch.index_work_used
  for i, window in windows {
    let single = query_polygon_window(lib, "TOP", 1, 2, window, geometry=true)
    let batched = batch.results[i]
    assert_eq(batched.work_used, single.work_used - batch.index_work_used + 1)
    let comparable = { ..single, work_used: batched.work_used, }
    assert_eq(@json.ToJson::to_json(batched), @json.ToJson::to_json(comparable))
    separate_work += single.work_used
    batch_work += batched.work_used
  }
  assert_eq(batch.work_used, batch_work)
  assert_true(batch_work < separate_work)
  let exact = query_polygon_windows(
    lib,
    "TOP",
    1,
    2,
    windows,
    geometry=true,
    max_work=batch_work,
  )
  assert_eq(@json.ToJson::to_json(exact), @json.ToJson::to_json(batch))
  rejects(() => {
    ignore(
      query_polygon_windows(
        lib,
        "TOP",
        1,
        2,
        windows,
        geometry=true,
        max_work=batch_work - 1,
      ),
    )
  })
  rejects(() => ignore(query_polygon_windows(lib, "TOP", 1, 2, [])))
}

///|
test "window query selects distinct layer and datatype pairs together" {
  let lib = triangle_library()
  let leaf = lib.cells[0]
  let first = leaf.polygons[0]
  leaf.polygons.push({ ..first, datatype: 3, })
  leaf.polygons.push({ ..first, layer: 8, })
  let selected = [LayerFilter::new(8, 2), LayerFilter::new(1, 2)]
  let hit = Bounds::new(0.0, 0.0, 1.0, 1.0)
  let miss = Bounds::new(3.0, 1.75, 3.5, 2.0)
  let batch = query_polygon_windows_on_layers(
    lib,
    "LEAF",
    selected,
    [hit, miss],
    geometry=true,
  )
  assert_eq(batch.results.length(), 2)
  let polygons = batch.results[0].polygons
  assert_eq(polygons.map(p => (p.layer, p.datatype)), [(1, 2), (8, 2)])
  assert_eq(batch.results[1].polygons.length(), 0)
  for p in polygons {
    let single = query_polygon_window(
      lib,
      "LEAF",
      p.layer,
      p.datatype,
      hit,
      geometry=true,
    )
    assert_eq(
      @json.ToJson::to_json(p),
      @json.ToJson::to_json(single.polygons[0]),
    )
  }
  rejects(() => ignore(query_polygon_windows_on_layers(lib, "LEAF", [], [hit])))
  rejects(() => {
    ignore(
      query_polygon_windows_on_layers(lib, "LEAF", [selected[0], selected[0]], [
        hit,
      ]),
    )
  })
  rejects(() => {
    ignore(
      query_polygon_windows_on_layers(
        lib,
        "LEAF",
        [LayerFilter::new(1, 32768)],
        [hit],
      ),
    )
  })
}

///|
test "polygon window fails on cyclic graphs, invalid bounds and absolute references" {
  let lib = triangle_library()
  let window = Bounds::new(-1.0, -1.0, 1.0, 1.0)
  rejects(() => ignore(Bounds::new(2.0, 0.0, 1.0, 1.0)))
  lib.cells[0].references.push(Reference::new("LEAF", Point::new(0, 0)))
  rejects(() => ignore(query_polygon_window(lib, "LEAF", 0, 0, window)))
  lib.cells[0].references.clear()
  let top = Cell::new("TOP")
  top.references.push({
    ..Reference::new("LEAF", Point::new(0, 0)),
    absolute_angle: true,
  })
  lib.cells.push(top)
  rejects(() => ignore(query_polygon_window(lib, "TOP", 1, 2, window)))
}

///|
test "polygon geometry window excludes triangle bounding-box false positives" {
  let lib = triangle_library()
  let miss = Bounds::new(3.5, 1.5, 4.0, 2.0)
  assert_eq(query_polygon_window(lib, "LEAF", 1, 2, miss).polygons.length(), 1)
  assert_eq(
    query_polygon_window(lib, "LEAF", 1, 2, miss, geometry=true).polygons.length(),
    0,
  )
  let boundary = Bounds::new(2.0, 1.0, 2.0, 1.0)
  assert_eq(
    query_polygon_window(lib, "LEAF", 1, 2, boundary, geometry=true).polygons.length(),
    1,
  )
  let inside = Bounds::new(0.5, 0.5, 1.0, 0.75)
  assert_eq(
    query_polygon_window(lib, "LEAF", 1, 2, inside, geometry=true).polygons.length(),
    1,
  )
}

///|
test "polygon geometry window detects edge crossings with no enclosed vertices" {
  let lib = triangle_library()
  let cell = lib.cells[0]
  cell.polygons[0] = Polygon::new(1, 2, [
    Point::new(-10, 0),
    Point::new(10, 0),
    Point::new(10, 2),
    Point::new(-10, 2),
    Point::new(-10, 0),
  ])
  let narrow = Bounds::new(-1.0, -10.0, 1.0, 10.0)
  let result = query_polygon_window(lib, "LEAF", 1, 2, narrow, geometry=true)
  assert_eq(result.polygons.length(), 1)
  close(result.polygons[0].points[0].x, -10.0)
  let broad = Bounds::new(-20.0, -10.0, 20.0, 10.0)
  assert_eq(
    query_polygon_window(lib, "LEAF", 1, 2, broad, geometry=true).polygons.length(),
    1,
  )
}

///|
test "polygon geometry window rejects a concave notch" {
  let lib = triangle_library()
  lib.cells[0].polygons[0] = Polygon::new(1, 2, [
    Point::new(0, 0),
    Point::new(8, 0),
    Point::new(8, 8),
    Point::new(6, 8),
    Point::new(6, 2),
    Point::new(2, 2),
    Point::new(2, 8),
    Point::new(0, 8),
    Point::new(0, 0),
  ])
  let notch = Bounds::new(2.5, 3.0, 5.5, 7.0)
  assert_eq(
    query_polygon_window(lib, "LEAF", 1, 2, notch, geometry=true).polygons.length(),
    0,
  )
  let side = Bounds::new(2.0, 3.0, 2.0, 7.0)
  assert_eq(
    query_polygon_window(lib, "LEAF", 1, 2, side, geometry=true).polygons.length(),
    1,
  )
}

///|
test "polygon geometry mode charges work for edge checks" {
  let lib = triangle_library()
  let window = Bounds::new(0.0, 0.0, 4.0, 2.0)
  let basic = query_polygon_window(lib, "LEAF", 1, 2, window)
  let refined = query_polygon_window(lib, "LEAF", 1, 2, window, geometry=true)
  assert_eq(refined.work_used, basic.work_used + 3)
  rejects(() => {
    ignore(
      query_polygon_window(
        lib,
        "LEAF",
        1,
        2,
        window,
        max_work=basic.work_used,
        geometry=true,
      ),
    )
  })
}
