///|
/// Actual cache state between periods. Expansion must never resurrect a
/// block evicted by an earlier shrink. Each policy owns a separate state.
pub struct CacheFleet {
  priv names : Array[String]
  priv meters : Array[StackMeter]
  priv mut quotas : Array[Int32]
  priv mut last : Int64
}

///|
pub struct PeriodOutcome {
  quotas : Array[Int32]
  resident_before : Array[Int32]
  resident_after : Array[Int32]
  discarded : Array[Int32]
  hits : Array[Int64]
  requests : Array[Int32]
  total : Int64
  moved : Int32
}

///|
pub fn CacheFleet::new(
  limits : Array[Limit],
  budget : Int32,
  q : Array[Int32],
) -> CacheFleet raise PlanError {
  validate_limits(limits, budget)
  validate_quotas(limits, q, budget)
  if budget > 5000000 {
    raise Invalid("fleet storage limit")
  }
  let meters = []
  for c in q {
    meters.push(StackMeter::new(c))
  }
  { names: limits.map(l => l.tenant), meters, quotas: q.copy(), last: 0L, }
}

///|
fn validate_quotas(
  limits : Array[Limit],
  q : Array[Int32],
  budget : Int32,
) -> Unit raise PlanError {
  if q.length() != limits.length() {
    raise Invalid("wrong allocation length")
  }
  let mut used = 0L
  for i, c in q {
    if c < limits[i].lower || c > limits[i].upper {
      raise Invalid("capacity violation for " + limits[i].tenant)
    }
    used += c.to_int64()
  }
  if used != budget.to_int64() {
    raise Invalid("allocation does not sum to budget")
  }
}

///|
/// Validate all input before mutating resident sets. No history is
/// transferred between tenants, only their integer capacities change.
pub fn CacheFleet::advance(
  self : CacheFleet,
  limits : Array[Limit],
  q : Array[Int32],
  rows : Array[Request],
) -> PeriodOutcome raise PlanError {
  let mut budget = 0
  for c in self.quotas {
    budget += c
  }
  if limits.length() != self.names.length() {
    raise Invalid("changed tenant list")
  }
  for i, l in limits {
    if l.tenant != self.names[i] {
      raise Invalid("changed tenant order")
    }
  }
  validate_quotas(limits, q, budget)
  let mut t = self.last
  for row in rows {
    if row.key == "" || row.time < t {
      raise Invalid("invalid chronological request")
    }
    t = row.time
  }
  let groups = group(rows, limits)
  let (moved, _) = movement(self.quotas, q)
  let before = []
  let after = []
  let discarded = []
  let hits = []
  let mut total = 0L
  for i, c in q {
    let old = self.meters[i]
    let size = old.resident()
    before.push(size)
    let loss = (size - c).max(0)
    discarded.push(loss)
    if c != self.quotas[i] {
      let snapshot = old.snapshot()
      self.meters[i] = StackMeter::restore(c, snapshot[loss:].to_owned())
    } else {
      old.begin_measurement()
    }
    let m = self.meters[i]
    for key in groups[i] {
      ignore(m.observe(key))
    }
    let count = m.requests() - m.misses_at_limit()
    hits.push(count)
    total += count
    after.push(m.resident())
  }
  self.last = t
  self.quotas = q.copy()
  {
    quotas: q.copy(),
    resident_before: before,
    resident_after: after,
    discarded,
    hits,
    requests: groups.map(g => g.length()),
    total,
    moved,
  }
}

///|
pub fn PeriodOutcome::json(self : PeriodOutcome) -> Json {
  {
    "quotas": counts_json(self.quotas),
    "resident_before": counts_json(self.resident_before),
    "resident_after": counts_json(self.resident_after),
    "discarded_on_shrink": counts_json(self.discarded),
    "hits": counts_json(self.hits.map(h => h.to_int())),
    "requests": counts_json(self.requests),
    "total_hits": self.total.to_double(),
    "moved": self.moved,
  }
}

///|
pub struct DeploymentStep {
  start : Int64
  stop : Int64
  requests : Int32
  predicted_gain : Int64
  adjusted : PeriodOutcome
  frozen : PeriodOutcome
  equal : PeriodOutcome
}

///|
pub struct Deployment {
  names : Array[String]
  steps : Array[DeploymentStep]
  requests : Int64
  adjusted_hits : Int64
  frozen_hits : Int64
  equal_hits : Int64
  moved : Int64
  discarded : Int64
}

///|
/// Use the first period for planning and warming. For each later
/// period, decide using only the preceding period and the last quotas.
/// The fixed and equal baselines also retain their respective caches.
pub fn deploy(
  trace : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  span : Int64,
  movement_limit : Int32,
  min_gain : Int64,
) -> Deployment raise PlanError {
  validate_limits(limits, budget)
  if movement_limit < 0 || movement_limit > budget || min_gain < 0L {
    raise Invalid("invalid movement limit or gain threshold")
  }
  let slices = split_history(trace, span, 1)
  if slices.length() < 2 {
    raise Invalid("deployment requires at least two periods")
  }
  if slices.length().to_int64() * limits.length().to_int64() > 500000L {
    raise Invalid("deployment report too large")
  }
  let first = slices[0].requests
  let initial = prepare(group(first, limits), limits, budget)
  let fixed = initial.compressed().plan(budget).quotas
  let fair = initial.baseline(greedy=false).quotas
  let adaptive = CacheFleet::new(limits, budget, fixed)
  let frozen = CacheFleet::new(limits, budget, fixed)
  let equal = CacheFleet::new(limits, budget, fair)
  ignore(adaptive.advance(limits, fixed, first))
  ignore(frozen.advance(limits, fixed, first))
  ignore(equal.advance(limits, fair, first))
  let mut current = fixed
  let mut requests = 0L
  let mut adjusted_hits = 0L
  let mut frozen_hits = 0L
  let mut equal_hits = 0L
  let mut discarded = 0L
  let mut moved = 0L
  let steps : Array[DeploymentStep] = []
  for i in 1..<slices.length() {
    let previous = slices[i - 1]
    let mut predicted_gain = 0L
    if i > 1 && movement_limit > 0 {
      let p = prepare(group(previous.requests, limits), limits, budget)
      let old = p.score(current)
      let candidate = if movement_limit == budget {
        p.compressed().plan(budget)
      } else {
        p.migrate(current, movement_limit).after
      }
      let gain = candidate.hits - old.hits
      if gain > 0L && gain >= min_gain {
        predicted_gain = gain
        current = candidate.quotas
      }
    }
    let part = slices[i]
    let a = adaptive.advance(limits, current, part.requests)
    let b = frozen.advance(limits, fixed, part.requests)
    let c = equal.advance(limits, fair, part.requests)
    if a.moved > movement_limit {
      raise Invalid("deployment exceeded movement limit")
    }
    requests += part.requests.length().to_int64()
    adjusted_hits += a.total
    frozen_hits += b.total
    equal_hits += c.total
    moved += a.moved.to_int64()
    for lost in a.discarded {
      discarded += lost.to_int64()
    }
    steps.push({
      start: part.start,
      stop: part.stop,
      requests: part.requests.length(),
      predicted_gain,
      adjusted: a,
      frozen: b,
      equal: c,
    })
  }
  {
    names: limits.map(l => l.tenant),
    steps,
    requests,
    adjusted_hits,
    frozen_hits,
    equal_hits,
    moved,
    discarded,
  }
}

///|
pub fn DeploymentStep::json(self : DeploymentStep) -> Json {
  {
    "start": self.start.to_string(),
    "stop": self.stop.to_string(),
    "requests": self.requests,
    "previous_period_cold_gain": self.predicted_gain.to_double(),
    "adaptive": self.adjusted.json(),
    "frozen": self.frozen.json(),
    "equal": self.equal.json(),
  }
}

///|
pub fn Deployment::json(self : Deployment) -> Json {
  {
    "tenants": Json::array(self.names.map(n => Json::string(n))),
    "periods": Json::array(self.steps.map(s => s.json())),
    "requests": self.requests.to_double(),
    "adaptive_rate": ratio(self.adjusted_hits, self.requests),
    "frozen_rate": ratio(self.frozen_hits, self.requests),
    "equal_rate": ratio(self.equal_hits, self.requests),
    "delta_vs_frozen": (self.adjusted_hits - self.frozen_hits).to_double(),
    "delta_vs_equal": (self.adjusted_hits - self.equal_hits).to_double(),
    "moved": self.moved.to_double(),
    "discarded_on_shrink": self.discarded.to_double(),
  }
}

///|
pub fn Deployment::csv(self : Deployment) -> String {
  let out = StringBuilder()
  out.write_string(
    "start,stop,requests,previous_cold_gain,adaptive_hits,frozen_hits,equal_hits,moved",
  )
  for name in self.names {
    out.write_string(",quota_\{name},discarded_\{name},resident_\{name}")
  }
  for s in self.steps {
    out.write_string("\n\{s.start},\{s.stop},\{s.requests},\{s.predicted_gain}")
    out.write_string(
      ",\{s.adjusted.total},\{s.frozen.total},\{s.equal.total},\{s.adjusted.moved}",
    )
    for i, c in s.adjusted.quotas {
      out.write_string(
        ",\{c},\{s.adjusted.discarded[i]},\{s.adjusted.resident_after[i]}",
      )
    }
  }
  out.to_string()
}

///|
test "expansion cannot restore blocks discarded on shrink" {
  let l = parse_limits("tenant,min,max\nA,0,2\nB,0,2")
  let f = CacheFleet::new(l, 2, [2, 0])
  ignore(f.advance(l, [2, 0], parse_trace("time,tenant,key\n1,A,x\n1,A,y")))
  let s = f.advance(l, [1, 1], [])
  assert_eq(s.discarded, [1, 0])
  let t = f.advance(l, [2, 0], parse_trace("time,tenant,key\n2,A,x\n2,A,y"))
  assert_eq(t.total, 1L)
}

///|
test "zero movement exactly matches frozen plan" {
  let l = parse_limits("tenant,min,max\nA,0,1\nB,0,1")
  let data = parse_trace(
    "time,tenant,key\n1,A,x\n1,A,x\n2,B,z\n2,B,z\n3,B,z\n3,B,z",
  )
  let r = deploy(data, l, 1, 1L, 0, 0L)
  assert_eq(r.adjusted_hits, r.frozen_hits)
  let changed = deploy(data, l, 1, 1L, 1, 1L)
  assert_eq(changed.moved, 1L)
  assert_eq(changed.adjusted_hits, 1L)
}
