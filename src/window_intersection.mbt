///|
fn clip_axis(
  start : Double,
  end : Double,
  low : Double,
  high : Double,
  enter : Double,
  leave : Double,
) -> (Double, Double)? raise LayoutError {
  if (start < low && end < low) || (start > high && end > high) {
    return None
  }
  if start >= low && start <= high && end >= low && end <= high {
    return Some((enter, leave))
  }
  let delta = end - start
  if !finite(delta) {
    fail("polygon window segment extent overflow")
  }
  // Compute parameters only for endpoints outside this slab. After the
  // same-side test each computed parameter is between zero and one.
  let enter_at = if start < low {
    (low - start) / delta
  } else if start > high {
    (high - start) / delta
  } else {
    0.0
  }
  let leave_at = if end < low {
    (low - start) / delta
  } else if end > high {
    (high - start) / delta
  } else {
    1.0
  }
  let lo = if enter > enter_at { enter } else { enter_at }
  let hi = if leave < leave_at { leave } else { leave_at }
  if lo > hi {
    None
  } else {
    Some((lo, hi))
  }
}

///|
fn segment_touches_window(
  a : Position,
  b : Position,
  window : Bounds,
) -> Bool raise LayoutError {
  match clip_axis(a.x, b.x, window.min_x, window.max_x, 0.0, 1.0) {
    None => false
    Some((lo, hi)) =>
      clip_axis(a.y, b.y, window.min_y, window.max_y, lo, hi) is Some(_)
  }
}

///|
// Check boundary contact and then whether the lower-left query corner is
// inside the ring. If no boundary crosses the window, one corner suffices.
fn ring_touches_window(
  points : Array[Position],
  window : Bounds,
) -> Bool raise LayoutError {
  let mut inside = false
  for i = 1; i < points.length(); i = i + 1 {
    let a = points[i - 1]
    let b = points[i]
    if segment_touches_window(a, b, window) {
      return true
    }
    if (a.y > window.min_y) != (b.y > window.min_y) {
      let dy = b.y - a.y
      let dx = b.x - a.x
      if !finite(dy) || !finite(dx) {
        fail("polygon window segment extent overflow")
      }
      let x = a.x + (window.min_y - a.y) / dy * dx
      if x > window.min_x {
        inside = !inside
      }
    }
  }
  inside
}
