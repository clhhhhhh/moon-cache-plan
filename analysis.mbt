///|
pub fn Frontier::minimum(
  self : Frontier,
  requests : Int64,
  percent : Int32,
) -> Int32? raise PlanError {
  if requests <= 0L || requests > 2147483647L || percent < 0 || percent > 100 {
    raise Invalid("bad target")
  }
  for b, h in self.scores {
    if h * 100L >= requests * percent.to_int64() {
      return Some(b)
    }
  }
  None
}

///|
pub fn Problem::margins(
  self : Problem,
  plan : Plan,
) -> Array[(Int64?, Int64?)] raise PlanError {
  if plan.quotas.length() != self.limits.length() {
    raise Invalid("quota size")
  }
  let result = []
  for i, c in plan.quotas {
    let h = self.curves[i]
    if c < self.limits[i].lower || c >= h.length() {
      raise Invalid("quota bounds")
    }
    result.push(
      (
        if c > self.limits[i].lower {
          Some(h[c] - h[c - 1])
        } else {
          None
        },
        if c + 1 < h.length() {
          Some(h[c + 1] - h[c])
        } else {
          None
        },
      ),
    )
  }
  result
}

///|
test "unreachable target" {
  let p = prepare([["x", "x"]], [{ tenant: "A", lower: 0, upper: 2, }], 2)
  assert_eq(p.solve().minimum(2L, 50), Some(1))
  assert_eq(p.solve().minimum(2L, 51), None)
}
