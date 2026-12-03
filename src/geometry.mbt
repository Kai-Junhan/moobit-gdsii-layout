///|
priv struct Transform {
  scale : Double
  angle : Double
  reflection : Bool
  x : Double
  y : Double
}

///|
priv struct Expansion {
  cells : Map[String, Cell]
  result : FlatLayout
  mut remaining : Int32
  max_depth : Int32
}

///|
fn spend(ctx : Expansion, count : Int32) -> Unit raise LayoutError {
  if count < 0 || count > ctx.remaining {
    fail("flatten resource budget exceeded")
  }
  ctx.remaining = ctx.remaining - count
}

///|
fn transform_position(
  t : Transform,
  x : Double,
  y : Double,
) -> Position raise LayoutError {
  let yy = if t.reflection { -y } else { y }
  let angle = t.angle % 360.0
  let (rx, ry) = if angle == 0.0 {
    (x, yy)
  } else if angle == 90.0 || angle == -270.0 {
    (-yy, x)
  } else if angle == 180.0 || angle == -180.0 {
    (-x, -yy)
  } else if angle == 270.0 || angle == -90.0 {
    (yy, -x)
  } else {
    let radians = angle * @math.PI / 180.0
    let c = @math.cos(radians)
    let s = @math.sin(radians)
    (c * x - s * yy, s * x + c * yy)
  }
  let px = t.x + t.scale * rx
  let py = t.y + t.scale * ry
  if !finite(px) || !finite(py) {
    fail("nonfinite transformed coordinate")
  }
  { x: px, y: py, }
}

///|
fn child_transform(
  parent : Transform,
  x : Double,
  y : Double,
  scale : Double,
  angle : Double,
  reflection : Bool,
) -> Transform raise LayoutError {
  let origin = transform_position(parent, x, y)
  let combined = parent.scale * scale
  if !finite(combined) || combined <= 0.0 {
    fail("transform scale overflow or underflow")
  }
  {
    scale: combined,
    angle: (
      parent.angle +
      (if parent.reflection { -angle % 360.0 } else { angle % 360.0 })
    ) %
    360.0,
    reflection: parent.reflection != reflection,
    x: origin.x,
    y: origin.y,
  }
}

///|
fn reference_transform(
  t : Transform,
  r : Reference,
  column : Int32,
  row : Int32,
) -> Transform raise LayoutError {
  let x = r.origin.x.to_double() +
    r.column_span.x.to_double() * column.to_double() / r.columns.to_double() +
    r.row_span.x.to_double() * row.to_double() / r.rows.to_double()
  let y = r.origin.y.to_double() +
    r.column_span.y.to_double() * column.to_double() / r.columns.to_double() +
    r.row_span.y.to_double() * row.to_double() / r.rows.to_double()
  child_transform(t, x, y, r.magnification, r.angle, r.reflection)
}

///|
fn transform_points(
  ctx : Expansion,
  t : Transform,
  points : Array[Point],
) -> Array[Position] raise LayoutError {
  spend(ctx, points.length())
  let output = []
  for p in points {
    output.push(transform_position(t, p.x.to_double(), p.y.to_double()))
  }
  output
}

///|
fn visit_cell(
  ctx : Expansion,
  name : String,
  t : Transform,
  stack : Array[String],
  instance : String,
) -> Unit raise LayoutError {
  if stack.contains(name) {
    fail("cyclic reference at \{instance}: \{name}")
  }
  if stack.length() > ctx.max_depth {
    fail("flatten maximum depth exceeded at \{instance}")
  }
  spend(ctx, 1)
  let cell = match ctx.cells.get(name) {
    Some(c) => c
    None => fail("unknown cell: \{name}")
  }
  stack.push(name)
  for p in cell.polygons {
    spend(ctx, 1)
    ctx.result.polygons.push({
      layer: p.layer,
      datatype: p.datatype,
      points: transform_points(ctx, t, p.points),
      source_cell: name,
      instance_path: instance,
      properties: p.properties.copy(),
    })
  }
  for p in cell.paths {
    spend(ctx, 1)
    let width = if p.width < 0 {
      -p.width.to_double()
    } else {
      p.width.to_double() * t.scale
    }
    let begin_extension = p.begin_extension.to_double() * t.scale
    let end_extension = p.end_extension.to_double() * t.scale
    if !finite(width) || !finite(begin_extension) || !finite(end_extension) {
      fail("path dimensions overflow")
    }
    ctx.result.paths.push({
      layer: p.layer,
      datatype: p.datatype,
      points: transform_points(ctx, t, p.points),
      width,
      path_type: p.path_type,
      begin_extension,
      end_extension,
      source_cell: name,
      instance_path: instance,
      properties: p.properties.copy(),
    })
  }
  for label in cell.labels {
    spend(ctx, 1)
    if label.absolute_angle || label.absolute_magnification {
      fail("flatten does not support absolute STRANS flags on TEXT")
    }
    let lt = child_transform(
      t,
      label.origin.x.to_double(),
      label.origin.y.to_double(),
      label.magnification,
      label.angle,
      label.reflection,
    )
    ctx.result.labels.push({
      layer: label.layer,
      texttype: label.texttype,
      text: label.text,
      origin: { x: lt.x, y: lt.y, },
      reflection: lt.reflection,
      magnification: lt.scale,
      angle: lt.angle,
      source_cell: name,
      instance_path: instance,
      properties: label.properties.copy(),
      presentation: label.presentation,
    })
  }
  for index, r in cell.references {
    if r.absolute_angle || r.absolute_magnification {
      fail("flatten does not support absolute STRANS flags on references")
    }
    // Reserve at least one unit per instance before entering a potentially huge array.
    if r.columns.to_int64() * r.rows.to_int64() > ctx.remaining.to_int64() {
      fail("array instance count exceeds flatten budget")
    }
    for column = 0; column < r.columns; column = column + 1 {
      for row = 0; row < r.rows; row = row + 1 {
        let child = reference_transform(t, r, column, row)
        visit_cell(
          ctx,
          r.cell,
          child,
          stack,
          "\{instance}/\{index}:\{r.cell}[\{column},\{row}]",
        )
      }
    }
  }
  ignore(stack.pop())
}

///|
/// Expand hierarchy into database-coordinate geometry. The budget counts cell
/// instances, elements and vertices, including empty array instances.
/// Absolute STRANS fields are preserved by parse/write and rejected here.
pub fn flatten(
  library : Library,
  top : String,
  max_depth~ : Int32 = 64,
  max_work~ : Int32 = 1000000,
) -> FlatLayout raise LayoutError {
  validate(library)
  if max_depth < 0 || max_depth > 256 || max_work < 1 {
    fail("invalid flatten limits")
  }
  let cells = Map([])
  for cell in library.cells {
    cells[cell.name] = cell
  }
  let ctx : Expansion = {
    cells,
    result: { polygons: [], paths: [], labels: [], },
    remaining: max_work,
    max_depth,
  }
  visit_cell(ctx, top, identity_transform(), [], top)
  ctx.result
}

///|
/// Unsigned shoelace area in database units squared. Overlaps are counted
/// separately; this does not compute a polygon union or stroke PATHs.
pub fn polygon_area(polygon : FlatPolygon) -> Double raise LayoutError {
  if polygon.points.length() < 4 ||
    polygon.points[0] != polygon.points[polygon.points.length() - 1] {
    fail("area requires a closed polygon")
  }
  let origin = polygon.points[0]
  let mut sum = 0.0
  for i = 1; i < polygon.points.length() - 1; i = i + 1 {
    let a = polygon.points[i]
    let b = polygon.points[i + 1]
    sum = sum +
      (a.x - origin.x) * (b.y - origin.y) -
      (b.x - origin.x) * (a.y - origin.y)
  }
  if !finite(sum) {
    fail("polygon area overflow")
  }
  sum.abs() / 2.0
}

///|
/// Bounds of polygon vertices only; no PATH stroke or TEXT glyph bounds.
pub fn polygon_bounds(layout : FlatLayout) -> Bounds? raise LayoutError {
  let mut bounds : Bounds? = None
  for polygon in layout.polygons {
    for p in polygon.points {
      if !finite(p.x) || !finite(p.y) {
        fail("nonfinite polygon coordinate")
      }
      bounds = Some(
        match bounds {
          None => { min_x: p.x, min_y: p.y, max_x: p.x, max_y: p.y, }
          Some(b) =>
            {
              min_x: if b.min_x < p.x {
                b.min_x
              } else {
                p.x
              },
              min_y: if b.min_y < p.y {
                b.min_y
              } else {
                p.y
              },
              max_x: if b.max_x > p.x {
                b.max_x
              } else {
                p.x
              },
              max_y: if b.max_y > p.y {
                b.max_y
              } else {
                p.y
              },
            }
        },
      )
    }
  }
  bounds
}
