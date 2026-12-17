///|
pub struct Frontier {
  scores : Array[Int64]
  priv choices : Array[Array[Int32]]
}

///|
pub fn Problem::solve(self : Problem) -> Frontier raise PlanError {
  let size = self.budget + 1
  let mut work = 0L
  let mut prev = Array::make(size, -1L)
  prev[0] = 0L
  let choices = []
  for i, l in self.limits {
    let high = l.upper.min(self.budget)
    work += size.to_int64() * (high - l.lower + 1).to_int64()
    if work > 50000000L {
      raise Invalid("transition limit")
    }
    let next = Array::make(size, -1L)
    let row = Array::make(size, -1)
    for b in l.lower..<size {
      for c in l.lower..<(high.min(b) + 1) {
        if prev[b - c] < 0L {
          continue
        }
        let score = prev[b - c] + self.curves[i][c]
        if score > next[b] {
          next[b] = score
          row[b] = c
        }
      }
    }
    choices.push(row)
    prev = next
  }
  { scores: prev, choices, }
}

///|
pub fn Frontier::plan(self : Frontier, budget : Int32) -> Plan raise PlanError {
  if budget < 0 || budget >= self.scores.length() || self.scores[budget] < 0L {
    raise Invalid("unreachable budget")
  }
  let q = Array::make(self.choices.length(), 0)
  let mut b = budget
  for i = q.length() - 1; i >= 0; i = i - 1 {
    q[i] = self.choices[i][b]
    b -= q[i]
  }
  { quotas: q, hits: self.scores[budget], }
}

///|
test "skip zero marginal gain" {
  let p = prepare(
    [["x", "y", "x", "y", "x", "y"], ["z", "z", "z"]],
    [{ tenant: "A", lower: 0, upper: 2, }, { tenant: "B", lower: 0, upper: 2, }],
    2,
  )
  assert_eq(p.solve().plan(2).quotas, [2, 0])
}
