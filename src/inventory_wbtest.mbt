///|
test "inventory counts nested arrays exactly beyond Int64" {
  let lib = triangle_library()
  let mut child = "LEAF"
  for name in ["LOW", "MID", "TOP"] {
    let parent = Cell::new(name)
    parent.references.push({
      ..Reference::new(child, Point::new(0, 0)),
      is_array: true,
      columns: 32767,
      rows: 32767,
      absolute_angle: true,
    })
    lib.cells.push(parent)
    child = name
  }
  let summary = layout_inventory(lib, "TOP", max_work=11)
  assert_eq(summary.reachable_cells, 4)
  assert_eq(summary.work_used, 11)
  assert_eq(summary.layers.length(), 1)
  assert_eq(summary.layers[0].count, 1237713382987321429695725569N)
  assert_eq(summary.cell_instances, 1237713384140102204330213380N)
  rejects(() => ignore(layout_inventory(lib, "TOP", max_work=10)))
}

///|
test "inventory combines shared references and preserves record kinds" {
  let lib = triangle_library()
  let leaf = lib.cells[0]
  leaf.paths.push({
    layer: 1,
    datatype: 2,
    points: [Point::new(0, 0), Point::new(3, 0)],
    width: 2,
    path_type: 0,
    begin_extension: 0,
    end_extension: 0,
    properties: [],
  })
  let middle = Cell::new("MID")
  middle.references.push({
    ..Reference::new("LEAF", Point::new(0, 0)),
    is_array: true,
    columns: 3,
    rows: 2,
  })
  let top = Cell::new("TOP")
  top.references.push(Reference::new("LEAF", Point::new(0, 0)))
  top.references.push(Reference::new("MID", Point::new(0, 0)))
  let empty = Cell::new("EMPTY")
  top.references.push(Reference::new("EMPTY", Point::new(0, 0)))
  lib.cells.push(middle)
  lib.cells.push(top)
  lib.cells.push(empty)
  lib.cells.push(Cell::new("UNREACHABLE"))
  let summary = layout_inventory(lib, "TOP")
  assert_eq(summary.reachable_cells, 4)
  assert_eq(summary.cell_instances, 10N)
  assert_eq(summary.layers.map(row => row.kind), ["boundary", "path"])
  assert_eq(summary.layers.map(row => row.count), [7N, 7N])
  rejects(() => ignore(layout_inventory(lib, "TOP", max_depth=1)))
  rejects(() => ignore(layout_inventory(lib, "UNKNOWN")))
  empty.references.push(Reference::new("TOP", Point::new(0, 0)))
  rejects(() => ignore(layout_inventory(lib, "TOP")))
}
