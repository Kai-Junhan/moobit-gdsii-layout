///|
/// The number of instances of one record kind on a layer and type.
#derive(Eq, Debug, ToJson)
pub struct LayerCount {
  layer : Int32
  datatype : Int32
  kind : String
  count : @bigint.BigInt
}

///|
/// Exact element counts for one hierarchy, with no geometry expansion.
#derive(Debug, ToJson)
pub struct LayoutInventory {
  top : String
  reachable_cells : Int32
  cell_instances : @bigint.BigInt
  layers : Array[LayerCount]
  work_used : Int32
}

///|
#derive(Eq, Hash)
priv struct LayerCountKey {
  layer : Int32
  datatype : Int32
  kind : String
}

///|
priv struct InventoryTraversal {
  cells : Map[String, Cell]
  heights : Map[String, Int32]
  active : Map[String, Bool]
  postorder : Array[Cell]
  max_depth : Int32
  mut remaining : Int32
}

///|
fn inventory_spend(
  ctx : InventoryTraversal,
  count : Int32,
) -> Unit raise LayoutError {
  if count > ctx.remaining {
    fail("layout inventory resource budget exceeded")
  }
  ctx.remaining -= count
}

///|
fn inventory_order(
  ctx : InventoryTraversal,
  name : String,
  depth : Int32,
) -> Int32 raise LayoutError {
  if depth > ctx.max_depth {
    fail("layout inventory maximum depth exceeded")
  }
  if ctx.active.contains(name) {
    fail("cyclic reference in layout inventory at \{name}")
  }
  if ctx.heights.get(name) is Some(height) {
    if depth + height > ctx.max_depth {
      fail("layout inventory maximum depth exceeded")
    }
    return height
  }
  inventory_spend(ctx, 1)
  ctx.active[name] = true
  let cell = ctx.cells[name]
  let mut height = 0
  for r in cell.references {
    inventory_spend(ctx, 1)
    let candidate = 1 + inventory_order(ctx, r.cell, depth + 1)
    if candidate > height {
      height = candidate
    }
  }
  ctx.active.remove(name)
  ctx.heights[name] = height
  ctx.postorder.push(cell)
  height
}

///|
fn add_layer_count(
  counts : Map[LayerCountKey, @bigint.BigInt],
  layer : Int32,
  datatype : Int32,
  kind : String,
  weight : @bigint.BigInt,
) -> Unit {
  let key = { layer, datatype, kind, }
  counts[key] = counts.get(key).unwrap_or(0N) + weight
}

///|
/// Counts supported shape records, preserving their type and multiplicity.
/// The cell instance count includes the top and any empty referenced cells.
/// Array dimensions multiply counts even for coincident instances. The depth
/// and work limits apply to the reference graph and its element definitions.
pub fn layout_inventory(
  library : Library,
  top : String,
  max_work~ : Int32 = 1000000,
  max_depth~ : Int32 = 64,
) -> LayoutInventory raise LayoutError {
  validate(library)
  if max_work < 1 || max_depth < 0 || max_depth > 64 {
    fail("invalid layout inventory limits")
  }
  let cells = Map([])
  for cell in library.cells {
    cells[cell.name] = cell
  }
  if !cells.contains(top) {
    fail("unknown cell: \{top}")
  }
  let ctx = {
    cells,
    heights: Map([]),
    active: Map([]),
    postorder: [],
    max_depth,
    remaining: max_work,
  }
  ignore(inventory_order(ctx, top, 0))
  let weights : Map[String, @bigint.BigInt] = Map([(top, 1N)])
  let counts : Map[LayerCountKey, @bigint.BigInt] = Map([])
  let mut cell_instances = 0N
  for i = ctx.postorder.length() - 1; i >= 0; i = i - 1 {
    let cell = ctx.postorder[i]
    let weight = weights[cell.name]
    cell_instances += weight
    inventory_spend(ctx, cell.polygons.length())
    for p in cell.polygons {
      add_layer_count(counts, p.layer, p.datatype, p.kind, weight)
    }
    inventory_spend(ctx, cell.paths.length())
    for p in cell.paths {
      add_layer_count(counts, p.layer, p.datatype, "path", weight)
    }
    inventory_spend(ctx, cell.labels.length())
    for label in cell.labels {
      add_layer_count(counts, label.layer, label.texttype, "text", weight)
    }
    inventory_spend(ctx, cell.references.length())
    for r in cell.references {
      let copies = @bigint.BigInt::from_int(r.columns * r.rows)
      weights[r.cell] = weights.get(r.cell).unwrap_or(0N) + weight * copies
    }
  }
  let layers : Array[LayerCount] = []
  for key, count in counts {
    layers.push({
      layer: key.layer,
      datatype: key.datatype,
      kind: key.kind,
      count,
    })
  }
  layers.sort_by((a, b) => {
    if a.layer != b.layer {
      a.layer.compare(b.layer)
    } else if a.datatype != b.datatype {
      a.datatype.compare(b.datatype)
    } else {
      a.kind.lexical_compare(b.kind)
    }
  })
  {
    top,
    reachable_cells: ctx.postorder.length(),
    cell_instances,
    layers,
    work_used: max_work - ctx.remaining,
  }
}
