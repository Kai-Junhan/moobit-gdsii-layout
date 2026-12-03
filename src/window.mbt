///|
#derive(ToJson, Debug)
pub struct PolygonWindowResult {
  polygons : Array[FlatPolygon]
  work_used : Int32
  visited_instances : Int32
  tested_array_blocks : Int32
}

///|
/// A batch keeps input order. Work includes one shared index, one unit per
/// requested window, and the traversal work for each individual result.
#derive(ToJson, Debug)
pub struct PolygonWindowBatch {
  results : Array[PolygonWindowResult]
  index_work_used : Int32
  work_used : Int32
}

///|
#derive(Eq, Hash, Debug, @json.FromJson)
pub struct LayerFilter {
  layer : Int32
  datatype : Int32
}

///|
pub fn LayerFilter::new(layer : Int32, datatype : Int32) -> LayerFilter {
  { layer, datatype, }
}

///|
priv struct WindowIndex {
  cells : Map[String, Cell]
  bounds : Map[String, Bounds?]
  polygons : Map[String, Array[IndexedPolygon]]
  depths : Map[String, Int32]
  active : Map[String, Bool]
  layers : Map[LayerFilter, Bool]
  max_depth : Int32
  mut remaining : Int32
}

///|
priv struct IndexedPolygon {
  polygon : Polygon
  bounds : Bounds
}

///|
priv struct WindowQuery {
  index : WindowIndex
  polygons : Array[FlatPolygon]
  window : Bounds
  geometry : Bool
  mut instances : Int32
  mut blocks : Int32
}

///|
priv struct ArrayBlock {
  first_column : Int32
  last_column : Int32
  first_row : Int32
  last_row : Int32
}

///|
pub fn Bounds::new(
  min_x : Double,
  min_y : Double,
  max_x : Double,
  max_y : Double,
) -> Bounds raise LayoutError {
  if !finite(min_x) ||
    !finite(min_y) ||
    !finite(max_x) ||
    !finite(max_y) ||
    min_x > max_x ||
    min_y > max_y {
    fail("invalid polygon query window")
  }
  { min_x, min_y, max_x, max_y, }
}

///|
fn window_spend(ctx : WindowIndex, work : Int32) -> Unit raise LayoutError {
  if work > ctx.remaining {
    fail("polygon window resource budget exceeded")
  }
  ctx.remaining = ctx.remaining - work
}

///|
fn bounds_merge(a : Bounds?, b : Bounds) -> Bounds {
  match a {
    None => b
    Some(a) =>
      {
        min_x: if a.min_x < b.min_x {
          a.min_x
        } else {
          b.min_x
        },
        min_y: if a.min_y < b.min_y {
          a.min_y
        } else {
          b.min_y
        },
        max_x: if a.max_x > b.max_x {
          a.max_x
        } else {
          b.max_x
        },
        max_y: if a.max_y > b.max_y {
          a.max_y
        } else {
          b.max_y
        },
      }
  }
}

///|
fn include_point(a : Bounds?, p : Position) -> Bounds {
  bounds_merge(a, { min_x: p.x, min_y: p.y, max_x: p.x, max_y: p.y, })
}

///|
fn polygon_may_touch(t : Transform, cell_box : Bounds, window : Bounds) -> Bool {
  if t.angle == 0.0 &&
    t.scale == 1.0 &&
    !t.reflection &&
    t.x == 0.0 &&
    t.y == 0.0 {
    return overlaps(cell_box, window)
  }
  try {
    let mut projected : Bounds? = None
    for x in [cell_box.min_x, cell_box.max_x] {
      for y in [cell_box.min_y, cell_box.max_y] {
        projected = Some(include_point(projected, transform_position(t, x, y)))
      }
    }
    let bounds = projected.unwrap()
    let magnitude = t.x.abs() +
      t.y.abs() +
      t.scale *
      (
        cell_box.min_x.abs() +
        cell_box.max_x.abs() +
        cell_box.min_y.abs() +
        cell_box.max_y.abs()
      )
    let pad = (if magnitude < 1.0 { 1.0 } else { magnitude }) * 1.0e-12
    overlaps(
      window,
      Bounds::new(
        bounds.min_x - pad,
        bounds.min_y - pad,
        bounds.max_x + pad,
        bounds.max_y + pad,
      ),
    )
  } catch {
    // A padded bounding corner can overflow even if the actual vertices fit.
    _ => true
  }
}

///|
fn overlaps(a : Bounds, b : Bounds) -> Bool {
  a.min_x <= b.max_x &&
  a.max_x >= b.min_x &&
  a.min_y <= b.max_y &&
  a.max_y >= b.min_y
}

///|
fn full_block(r : Reference) -> ArrayBlock {
  {
    first_column: 0,
    last_column: r.columns - 1,
    first_row: 0,
    last_row: r.rows - 1,
  }
}

///|
// In an affine lattice, the enclosing box of a rectangular index block
// is obtained from its four corner instances. This also covers skewed arrays.
fn block_bounds(
  t : Transform,
  r : Reference,
  block : ArrayBlock,
  child_box : Bounds,
) -> Bounds raise LayoutError {
  let mut result : Bounds? = None
  let (column_span, row_span) = reference_spans(r)
  let parent_magnitude = t.x.abs() +
    t.y.abs() +
    t.scale *
    (
      r.origin.x.to_double().abs() +
      r.origin.y.to_double().abs() +
      column_span.x.abs() +
      column_span.y.abs() +
      row_span.x.abs() +
      row_span.y.abs()
    )
  let mut magnitude = 1.0
  for column in [block.first_column, block.last_column] {
    for row in [block.first_row, block.last_row] {
      let instance = reference_transform(t, r, column, row)
      for x in [child_box.min_x, child_box.max_x] {
        for y in [child_box.min_y, child_box.max_y] {
          result = Some(
            include_point(result, transform_position(instance, x, y)),
          )
          let size = parent_magnitude + instance.scale * (x.abs() + y.abs())
          if size > magnitude {
            magnitude = size
          }
        }
      }
    }
  }
  let b = result.unwrap()
  // Enlarge the index boxes to tolerate floating-point roundoff in nested transforms.
  // Hit testing below still compares the actual transformed vertices.
  let pad = magnitude * 1.0e-12
  Bounds::new(b.min_x - pad, b.min_y - pad, b.max_x + pad, b.max_y + pad)
}

///|
fn index_polygon_bounds(
  ctx : WindowIndex,
  name : String,
  depth : Int32,
) -> Bounds? raise LayoutError {
  if depth > ctx.max_depth {
    fail("polygon window maximum depth exceeded")
  }
  if ctx.active.contains(name) {
    fail("cyclic reference in polygon window at \{name}")
  }
  match ctx.bounds.get(name) {
    Some(cached) => {
      if depth + ctx.depths[name] > ctx.max_depth {
        fail("polygon window maximum depth exceeded")
      }
      return cached
    }
    None => ()
  }
  window_spend(ctx, 1)
  ctx.active[name] = true
  let cell = ctx.cells[name]
  let polygons = []
  let mut result : Bounds? = None
  let mut subtree_depth = 0
  for polygon in cell.polygons {
    window_spend(ctx, 1)
    if ctx.layers.contains(LayerFilter::new(polygon.layer, polygon.datatype)) {
      window_spend(ctx, polygon.points.length())
      let mut bounds : Bounds? = None
      for p in polygon.points {
        bounds = Some(
          include_point(bounds, { x: p.x.to_double(), y: p.y.to_double(), }),
        )
      }
      let bounds = bounds.unwrap()
      polygons.push({ polygon, bounds, })
      result = Some(bounds_merge(result, bounds))
    }
  }
  for r in cell.references {
    window_spend(ctx, 1)
    if r.absolute_angle || r.absolute_magnification {
      fail("polygon window does not support absolute STRANS on references")
    }
    let child = index_polygon_bounds(ctx, r.cell, depth + 1)
    let relative_depth = ctx.depths[r.cell] + 1
    if relative_depth > subtree_depth {
      subtree_depth = relative_depth
    }
    if child is Some(bounds) {
      result = Some(
        bounds_merge(
          result,
          block_bounds(identity_transform(), r, full_block(r), bounds),
        ),
      )
    }
  }
  ctx.active.remove(name)
  ctx.polygons[name] = polygons
  ctx.bounds[name] = result
  ctx.depths[name] = subtree_depth
  result
}

///|
fn window_visit_cell(
  ctx : WindowQuery,
  name : String,
  t : Transform,
  instance : String,
) -> Unit raise LayoutError {
  let index = ctx.index
  window_spend(index, 1)
  ctx.instances += 1
  let cell = index.cells[name]
  for entry in index.polygons[name] {
    window_spend(index, 1)
    if !polygon_may_touch(t, entry.bounds, ctx.window) {
      continue
    }
    let polygon = entry.polygon
    window_spend(index, polygon.points.length())
    let points = []
    let mut bounds : Bounds? = None
    for p in polygon.points {
      let vertex = transform_position(t, p.x.to_double(), p.y.to_double())
      points.push(vertex)
      bounds = Some(include_point(bounds, vertex))
    }
    if overlaps(ctx.window, bounds.unwrap()) {
      if ctx.geometry {
        window_spend(index, points.length() - 1)
        if !ring_touches_window(points, ctx.window) {
          continue
        }
      }
      ctx.polygons.push({
        layer: polygon.layer,
        datatype: polygon.datatype,
        points,
        source_cell: name,
        instance_path: instance,
        properties: polygon.properties.copy(),
      })
    }
  }
  for reference_index, r in cell.references {
    window_spend(index, 1)
    if index.bounds[r.cell] is Some(child_box) {
      visit_block(
        ctx,
        t,
        r,
        full_block(r),
        child_box,
        "\{instance}/\{reference_index}:\{r.cell}",
      )
    }
  }
}

///|
fn visit_block(
  ctx : WindowQuery,
  t : Transform,
  r : Reference,
  block : ArrayBlock,
  child_box : Bounds,
  instance : String,
) -> Unit raise LayoutError {
  window_spend(ctx.index, 1)
  ctx.blocks += 1
  if !overlaps(ctx.window, block_bounds(t, r, block, child_box)) {
    return
  }
  let columns = block.last_column - block.first_column
  let rows = block.last_row - block.first_row
  if columns == 0 && rows == 0 {
    let column = block.first_column
    let row = block.first_row
    window_visit_cell(
      ctx,
      r.cell,
      reference_transform(t, r, column, row),
      "\{instance}[\{column},\{row}]",
    )
  } else if columns >= rows {
    let middle = block.first_column + columns / 2
    visit_block(
      ctx,
      t,
      r,
      { ..block, last_column: middle, },
      child_box,
      instance,
    )
    visit_block(
      ctx,
      t,
      r,
      { ..block, first_column: middle + 1, },
      child_box,
      instance,
    )
  } else {
    let middle = block.first_row + rows / 2
    visit_block(ctx, t, r, { ..block, last_row: middle, }, child_box, instance)
    visit_block(
      ctx,
      t,
      r,
      { ..block, first_row: middle + 1, },
      child_box,
      instance,
    )
  }
}

///|
/// Return complete polygons whose world-space bounding boxes touch the window,
/// on the requested layer/datatype. With geometry=true, also filter candidates
/// by segment contact or even-odd interior containment using Double arithmetic.
/// Traversal order follows array subdivisions. Output rings are not clipped.
/// Budgets cover index and traversal work. Unsupported or invalid graphs and
/// budget overruns return an error instead of a partial answer.
pub fn query_polygon_window(
  library : Library,
  top : String,
  layer : Int32,
  datatype : Int32,
  window : Bounds,
  max_work~ : Int32 = 1000000,
  max_depth~ : Int32 = 64,
  geometry~ : Bool = false,
) -> PolygonWindowResult raise LayoutError {
  ignore(Bounds::new(window.min_x, window.min_y, window.max_x, window.max_y))
  let index = prepare_window_index(
    library,
    top,
    [LayerFilter::new(layer, datatype)],
    max_work,
    max_depth,
  )
  let result = visit_polygon_window(index, top, window, geometry, 0)
  { ..result, work_used: max_work - index.remaining, }
}

///|
/// Query a nonempty list of windows for the same top, layer, and datatype.
/// The result order matches the request order, including empty and repeated
/// windows. Every result uses the same geometry mode as a single query.
/// If the combined work exceeds the budget, no results are returned.
pub fn query_polygon_windows(
  library : Library,
  top : String,
  layer : Int32,
  datatype : Int32,
  windows : Array[Bounds],
  max_work~ : Int32 = 1000000,
  max_depth~ : Int32 = 64,
  geometry~ : Bool = false,
) -> PolygonWindowBatch raise LayoutError {
  query_polygon_windows_on_layers(
    library,
    top,
    [LayerFilter::new(layer, datatype)],
    windows,
    max_work~,
    max_depth~,
    geometry~,
  )
}

///|
/// Query a window batch across distinct layer and datatype pairs. The order of
/// windows follows the input and each window retains hierarchy traversal order.
/// A shared index and all traversals are covered by a single work limit.
pub fn query_polygon_windows_on_layers(
  library : Library,
  top : String,
  layers : Array[LayerFilter],
  windows : Array[Bounds],
  max_work~ : Int32 = 1000000,
  max_depth~ : Int32 = 64,
  geometry~ : Bool = false,
) -> PolygonWindowBatch raise LayoutError {
  if windows.is_empty() {
    fail("polygon window batch requires at least one window")
  }
  let index = prepare_window_index(library, top, layers, max_work, max_depth)
  let index_work_used = max_work - index.remaining
  let results = []
  for window in windows {
    ignore(Bounds::new(window.min_x, window.min_y, window.max_x, window.max_y))
    results.push(visit_polygon_window(index, top, window, geometry, 1))
  }
  { results, index_work_used, work_used: max_work - index.remaining, }
}

///|
fn prepare_window_index(
  library : Library,
  top : String,
  filters : Array[LayerFilter],
  max_work : Int32,
  max_depth : Int32,
) -> WindowIndex raise LayoutError {
  validate(library)
  if max_work < 1 || max_depth < 0 || max_depth > 64 {
    fail("invalid polygon window limits")
  }
  if filters.is_empty() {
    fail("polygon window query requires at least one layer filter")
  }
  if filters.length() > max_work {
    fail("polygon window resource budget exceeded")
  }
  let layers = Map([])
  for filter in filters {
    check_layer(filter.layer, filter.datatype)
    if layers.contains(filter) {
      fail(
        "duplicate polygon window layer filter: \{filter.layer}/\{filter.datatype}",
      )
    }
    layers[filter] = true
  }
  let cells = Map([])
  for cell in library.cells {
    cells[cell.name] = cell
  }
  if !cells.contains(top) {
    fail("unknown cell: \{top}")
  }
  let index : WindowIndex = {
    cells,
    bounds: Map([]),
    polygons: Map([]),
    depths: Map([]),
    active: Map([]),
    layers,
    max_depth,
    remaining: max_work,
  }
  ignore(index_polygon_bounds(index, top, 0))
  index
}

///|
fn visit_polygon_window(
  index : WindowIndex,
  top : String,
  window : Bounds,
  geometry : Bool,
  overhead : Int32,
) -> PolygonWindowResult raise LayoutError {
  let initial = index.remaining
  window_spend(index, overhead)
  let ctx : WindowQuery = {
    index,
    polygons: [],
    window,
    geometry,
    instances: 0,
    blocks: 0,
  }
  if index.bounds[top] is Some(bounds) && overlaps(window, bounds) {
    window_visit_cell(ctx, top, identity_transform(), top)
  }
  {
    polygons: ctx.polygons,
    work_used: initial - index.remaining,
    visited_instances: ctx.instances,
    tested_array_blocks: ctx.blocks,
  }
}

///|
fn identity_transform() -> Transform {
  { scale: 1.0, angle: 0.0, reflection: false, x: 0.0, y: 0.0, }
}
