///|
pub struct BudgetPoint {
  budget : Int32
  hits : Int64
  misses : Int64
  marginal : Int64?
  moved : Int32?
  change_count : Int32
  quotas : Array[Int32]
}

///|
pub struct CapacityReport {
  tenants : Array[String]
  requests : Int64
  cold : Int64
  minimum : Int32
  maximum : Int32
  target_pct : Int32
  target_budget : Int32?
  saturation : Int32
  points : Array[BudgetPoint]
}

///|
/// Count blocks removed from previous owners. New capacity itself is free.
fn movement(previous : Array[Int32], next : Array[Int32]) -> (Int32, Int32) {
  let mut removed = 0
  let mut changed = 0
  for i, b in previous {
    if b != next[i] {
      changed += 1
    }
    if b > next[i] {
      removed += b - next[i]
    }
  }
  (removed, changed)
}

///|
pub fn capacity_report(
  trace : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  target_pct : Int32,
  breakpoints_only~ : Bool = true,
) -> CapacityReport raise PlanError {
  if trace.is_empty() {
    raise Invalid("cannot compute rates on empty input")
  }
  let groups = group(trace, limits)
  let p = prepare(groups, limits, budget)
  let frontier = p.compressed()
  let requests = trace.length().to_int64()
  let target_budget = frontier.minimum(requests, target_pct)
  let mut cold = 0L
  let mut minimum = 0
  for i, l in limits {
    minimum += l.lower
    let distinct : Map[String, Bool] = Map([])
    for key in groups[i] {
      distinct[key] = true
    }
    cold += distinct.length().to_int64()
  }
  let best = frontier.scores[budget]
  let mut saturation = budget
  let mut prev : Plan? = None
  let points : Array[BudgetPoint] = []
  for b in minimum..<(budget + 1) {
    let score = frontier.scores[b]
    if score == best {
      saturation = saturation.min(b)
    }
    if breakpoints_only &&
      b != minimum &&
      b != budget &&
      score == frontier.scores[b - 1] {
      continue
    }
    if points.length() >= 100000 {
      raise Invalid("too many points; select breakpoints")
    }
    let current = frontier.plan(b)
    let (moved, changed) = match prev {
      None => (None, 0)
      Some(last) => {
        let (removed, count) = movement(last.quotas, current.quotas)
        (Some(removed), count)
      }
    }
    points.push({
      budget: b,
      hits: score,
      misses: requests - score,
      marginal: if b == minimum {
        None
      } else {
        Some(score - frontier.scores[b - 1])
      },
      moved,
      change_count: changed,
      quotas: current.quotas,
    })
    prev = Some(current)
  }
  {
    tenants: limits.map(l => l.tenant),
    requests,
    cold,
    minimum,
    maximum: budget,
    target_pct,
    target_budget,
    saturation,
    points,
  }
}

///|
fn nullable_capacity(x : Int32?) -> Json {
  match x {
    None => Json::null()
    Some(c) => Json::number(c.to_double())
  }
}

///|
pub fn BudgetPoint::json(self : BudgetPoint) -> Json {
  {
    "budget": self.budget,
    "hits": self.hits.to_int(),
    "misses": self.misses.to_int(),
    "marginal": optional_hits(self.marginal),
    "removed_since_previous_point": nullable_capacity(self.moved),
    "changed_tenants": self.change_count,
    "quotas": Json::array(self.quotas.map(x => Json::number(x.to_double()))),
  }
}

///|
pub fn CapacityReport::json(self : CapacityReport) -> Json {
  {
    "tenants": Json::array(self.tenants.map(s => Json::string(s))),
    "requests": self.requests.to_int(),
    "cold": self.cold.to_int(),
    "minimum": self.minimum,
    "maximum": self.maximum,
    "target_percent": self.target_pct,
    "target_budget": nullable_capacity(self.target_budget),
    "saturation_within_range": self.saturation,
    "points": Json::array(self.points.map(x => x.json())),
  }
}

///|
pub fn CapacityReport::csv(self : CapacityReport) -> String {
  let out = StringBuilder()
  out.write_string("budget,hits,misses,marginal,removed,changed")
  for name in self.tenants {
    out.write_string(",quota_")
    out.write_string(name)
  }
  out.write_string("\n")
  for point in self.points {
    out.write_string("\{point.budget},\{point.hits},\{point.misses},")
    if point.marginal is Some(delta) {
      out.write_string(delta.to_string())
    }
    out.write_string(",")
    if point.moved is Some(moved) {
      out.write_string(moved.to_string())
    }
    out.write_string(",\{point.change_count}")
    for q in point.quotas {
      out.write_string(",\{q}")
    }
    out.write_string("\n")
  }
  out.to_string()
}

///|
test "reallocation at a breakpoint" {
  let trace = parse_trace(
    "time,tenant,key\n1,A,x\n1,B,z\n2,A,y\n2,B,z\n3,A,x\n3,B,z\n4,A,y\n5,A,x\n6,A,y",
  )
  let l = parse_limits("tenant,min,max\nA,0,2\nB,0,2")
  let r = capacity_report(trace, l, 4, 40)
  assert_eq(r.target_budget, Some(2))
  assert_eq(r.saturation, 3)
  assert_eq(r.points[2].moved, Some(1))
  assert_eq(r.cold, 3L)
  assert_eq(r.points[3].hits, 6L)
  assert_true(r.csv().contains("2,4,5,2,1,2,2,0"))
}
