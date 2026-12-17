///|
pub struct Problem {
  limits : Array[Limit]
  curves : Array[Array[Int64]]
  budget : Int32
}

///|
pub fn prepare(
  groups : Array[Array[String]],
  limits : Array[Limit],
  budget : Int32,
) -> Problem raise PlanError {
  validate_limits(limits, budget)
  if groups.length() != limits.length() ||
    limits.length().to_int64() * (budget.to_int64() + 1L) > 5000000L {
    raise Invalid("invalid dimensions or state limit")
  }
  let curves = []
  for i, l in limits {
    curves.push(curve(profile(groups[i]), l.upper.min(budget)))
  }
  { limits: limits.copy(), curves, budget, }
}

///|
pub fn Problem::baseline(self : Problem, greedy~ : Bool) -> Plan {
  let q = self.limits.map(l => l.lower)
  let mut left = self.budget
  for x in q {
    left -= x
  }
  while left > 0 {
    let mut best = -1
    let mut score = -9223372036854775807L
    for i, c in q {
      if c >= self.limits[i].upper {
        continue
      }
      let gain = if greedy {
        self.curves[i][c + 1] - self.curves[i][c]
      } else {
        -c.to_int64()
      }
      if gain > score {
        score = gain
        best = i
      }
    }
    q[best] += 1
    left -= 1
  }
  let mut hits = 0L
  for i, c in q {
    hits += self.curves[i][c]
  }
  { quotas: q, hits, }
}

///|
test "greedy trap" {
  let p = prepare(
    [["x", "y", "x", "y", "x", "y"], ["z", "z", "z"]],
    [{ tenant: "A", lower: 0, upper: 2, }, { tenant: "B", lower: 0, upper: 2, }],
    2,
  )
  assert_eq(p.baseline(greedy=true).hits, 2L)
}
