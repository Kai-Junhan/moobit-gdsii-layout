///|
/// A malformed stream, invalid model, or exceeded resource limit.
#derive(Debug)
pub suberror LayoutError {
  LayoutError(String)
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Point {
  x : Int32
  y : Int32
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Property {
  attribute : Int32
  value : String
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Polygon {
  layer : Int32
  datatype : Int32
  points : Array[Point]
  kind : String
  properties : Array[Property]
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct LayoutPath {
  layer : Int32
  datatype : Int32
  points : Array[Point]
  width : Int32
  path_type : Int32
  begin_extension : Int32
  end_extension : Int32
  properties : Array[Property]
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Label {
  layer : Int32
  texttype : Int32
  text : String
  origin : Point
  presentation : Int32
  reflection : Bool
  magnification : Double
  angle : Double
  absolute_magnification : Bool
  absolute_angle : Bool
  properties : Array[Property]
}

///|
/// Original GDSII XY endpoints for an array with a displacement wider than Int32.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct ArrayEndpoints {
  column : Point
  row : Point
}

///|
/// AREF steps remain rational: endpoint displacement / count (not count - 1).
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Reference {
  cell : String
  origin : Point
  columns : Int32
  rows : Int32
  column_span : Point
  row_span : Point
  array_endpoints : ArrayEndpoints?
  is_array : Bool
  reflection : Bool
  magnification : Double
  angle : Double
  absolute_magnification : Bool
  absolute_angle : Bool
  properties : Array[Property]
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Cell {
  name : String
  polygons : Array[Polygon]
  paths : Array[LayoutPath]
  labels : Array[Label]
  references : Array[Reference]
}

///|
/// Geometry uses database integers. user_unit is database units in user units;
/// precision is metres per database unit. No implicit unit conversion.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub struct Library {
  name : String
  version : Int32
  user_unit : Double
  precision : Double
  cells : Array[Cell]
}

///|
#derive(Eq, Debug, ToJson)
pub struct Position {
  x : Double
  y : Double
}

///|
#derive(Debug, ToJson)
pub struct FlatPolygon {
  layer : Int32
  datatype : Int32
  points : Array[Position]
  source_cell : String
  instance_path : String
  properties : Array[Property]
}

///|
#derive(Debug, ToJson)
pub struct FlatPath {
  layer : Int32
  datatype : Int32
  points : Array[Position]
  width : Double
  path_type : Int32
  begin_extension : Double
  end_extension : Double
  source_cell : String
  instance_path : String
  properties : Array[Property]
}

///|
#derive(Debug, ToJson)
pub struct FlatLabel {
  properties : Array[Property]
  presentation : Int32
  layer : Int32
  texttype : Int32
  text : String
  origin : Position
  reflection : Bool
  magnification : Double
  angle : Double
  source_cell : String
  instance_path : String
}

///|
#derive(Debug, ToJson)
pub struct Bounds {
  min_x : Double
  min_y : Double
  max_x : Double
  max_y : Double
}

///|
#derive(Debug, ToJson)
pub struct FlatLayout {
  polygons : Array[FlatPolygon]
  paths : Array[FlatPath]
  labels : Array[FlatLabel]
}

///|
pub fn Point::new(x : Int32, y : Int32) -> Point {
  { x, y, }
}

///|
pub fn Cell::new(name : String) -> Cell {
  { name, polygons: [], paths: [], labels: [], references: [], }
}

///|
pub fn Library::new(name : String) -> Library {
  { name, version: 600, user_unit: 0.001, precision: 1.0e-9, cells: [], }
}

///|
pub fn Polygon::new(
  layer : Int32,
  datatype : Int32,
  points : Array[Point],
) -> Polygon {
  { layer, datatype, points, kind: "boundary", properties: [], }
}

///|
pub fn Reference::new(cell : String, origin : Point) -> Reference {
  {
    cell,
    origin,
    columns: 1,
    rows: 1,
    column_span: Point::new(0, 0),
    row_span: Point::new(0, 0),
    array_endpoints: None,
    is_array: false,
    reflection: false,
    magnification: 1.0,
    angle: 0.0,
    absolute_magnification: false,
    absolute_angle: false,
    properties: [],
  }
}

///|
/// Set the encoded array endpoints, using the original span fields whenever
/// both displacements fit in Int32.
pub fn Reference::with_array_endpoints(
  self : Reference,
  columns : Int32,
  rows : Int32,
  column : Point,
  row : Point,
) -> Reference {
  let cx = column.x.to_int64() - self.origin.x.to_int64()
  let cy = column.y.to_int64() - self.origin.y.to_int64()
  let rx = row.x.to_int64() - self.origin.x.to_int64()
  let ry = row.y.to_int64() - self.origin.y.to_int64()
  let (column_span, row_span, array_endpoints) = if fits_int32(cx) &&
    fits_int32(cy) &&
    fits_int32(rx) &&
    fits_int32(ry) {
    (
      Point::new(cx.to_int(), cy.to_int()),
      Point::new(rx.to_int(), ry.to_int()),
      None,
    )
  } else {
    (Point::new(0, 0), Point::new(0, 0), Some({ column, row, }))
  }
  {
    ..self,
    columns,
    rows,
    is_array: true,
    column_span,
    row_span,
    array_endpoints,
  }
}

///|
fn fits_int32(value : Int64) -> Bool {
  value >= -2147483648L && value <= 2147483647L
}

///|
fn reference_spans(r : Reference) -> (Position, Position) {
  match r.array_endpoints {
    Some(endpoints) => {
      let x = r.origin.x.to_double()
      let y = r.origin.y.to_double()
      (
        {
          x: endpoints.column.x.to_double() - x,
          y: endpoints.column.y.to_double() - y,
        },
        {
          x: endpoints.row.x.to_double() - x,
          y: endpoints.row.y.to_double() - y,
        },
      )
    }
    None =>
      (
        { x: r.column_span.x.to_double(), y: r.column_span.y.to_double(), },
        { x: r.row_span.x.to_double(), y: r.row_span.y.to_double(), },
      )
  }
}
