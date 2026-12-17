///|
pub(all) struct Profile {
  cold : Int32
  hist : Array[Int64]
}

///|
fn mark(tree : Array[Int32], pos : Int32, delta : Int32) -> Unit {
  let mut i = pos
  while i < tree.length() {
    tree[i] += delta
    i += i & -i
  }
}

///|
pub fn profile(keys : Array[String]) -> Profile raise PlanError {
  let n = keys.length()
  if n > 50000000 {
    raise Invalid("trace too large")
  }
  let tree = Array::make(n + 1, 0)
  let hist = Array::make(n, 0L)
  let last : Map[String, Int32] = Map([])
  for j, k in keys {
    if last.get(k) is Some(p) {
      let mut d = last.length()
      let mut i = p
      while i > 0 {
        d -= tree[i]
        i -= i & -i
      }
      hist[d] += 1L
      mark(tree, p, -1)
    }
    last[k] = j + 1
    mark(tree, j + 1, 1)
  }
  { cold: last.length(), hist, }
}

///|
test "distance" {
  let p = profile(["x", "y", "x", "x", "z", "y", "x"])
  assert_eq(p.cold, 3)
  assert_eq(p.hist, [1L, 1L, 2L, 0L, 0L, 0L, 0L])
}
