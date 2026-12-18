///|
/// A target is an integer number of basis points between 0 and 10000.
pub struct ServiceRequirement {
  tenant : String
  requests : Int32
  target : Int32
  required_hits : Int64
  peak_hits : Int64
  minimum : Int32?
  shortfall : Int64
}

///|
pub struct ServiceReport {
  requirements : Array[ServiceRequirement]
  required_blocks : Int64?
  additional_blocks : Int64?
  budget : Int32
  achieved : Plan?
  unconstrained : Plan
}

///|
fn required_count(n : Int32, bps : Int32) -> Int64 {
  (n.to_int64() * bps.to_int64() + 9999L) / 10000L
}

///|
/// Use the curve endpoints as a hard cap. For an unreachable target,
/// return the deficit rather than inventing a capacity beyond the range.
fn Problem::requirements(
  self : Problem,
  traffic : Array[Int32],
  targets : Array[Int32],
) -> Array[ServiceRequirement] raise PlanError {
  if targets.length() != self.limits.length() ||
    traffic.length() != self.limits.length() {
    raise Invalid("one service target per tenant is required")
  }
  let out : Array[ServiceRequirement] = []
  for i, l in self.limits {
    let n = traffic[i]
    let pct = targets[i]
    if pct < 0 || pct > 10000 {
      raise Invalid("target out of range for " + l.tenant)
    }
    if n == 0 && pct > 0 {
      raise Invalid("no observations for " + l.tenant)
    }
    let needed = required_count(n, pct)
    let h = self.curves[i]
    let peak = h[h.length() - 1]
    let minimum = lower_capacity(h, l.lower, needed)
    out.push({
      tenant: l.tenant,
      requests: n,
      target: pct,
      required_hits: needed,
      peak_hits: peak,
      minimum,
      shortfall: (needed - peak).max(0L),
    })
  }
  out
}

///|
fn Problem::service(
  self : Problem,
  traffic : Array[Int32],
  targets : Array[Int32],
) -> ServiceReport raise PlanError {
  let requirements = self.requirements(traffic, targets)
  let unconstrained = self.compressed().plan(self.budget)
  let mut total = 0L
  let limits : Array[Limit] = []
  for i, r in requirements {
    guard r.minimum is Some(lower) else {
      return {
        requirements,
        required_blocks: None,
        additional_blocks: None,
        budget: self.budget,
        achieved: None,
        unconstrained,
      }
    }
    total += lower.to_int64()
    limits.push({ ..self.limits[i], lower, })
  }
  let additional = (total - self.budget.to_int64()).max(0L)
  let achieved = if additional > 0L {
    None
  } else {
    let bounded : Problem = { ..self, limits, }
    let candidate = bounded.compressed().plan(self.budget)
    for i, q in candidate.quotas {
      if self.curves[i][q] < requirements[i].required_hits {
        raise Invalid("target verification failed")
      }
    }
    Some(candidate)
  }
  {
    requirements,
    required_blocks: Some(total),
    additional_blocks: Some(additional),
    budget: self.budget,
    achieved,
    unconstrained,
  }
}

///|
pub fn service_plan(
  trace : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  targets : Array[Int32],
) -> ServiceReport raise PlanError {
  let groups = group(trace, limits)
  let traffic = groups.map(g => g.length())
  prepare(groups, limits, budget).service(traffic, targets)
}

///|
pub struct FairnessReport {
  floor_bps : Int32
  active : Int32
  service : ServiceReport
  rates : Array[Double?]
  binding : Array[String]
}

///|
/// Maximize the minimum historical hit rate at 0.01% precision.
pub fn fair_plan(
  trace : Array[Request],
  limits : Array[Limit],
  budget : Int32,
) -> FairnessReport raise PlanError {
  if trace.is_empty() {
    raise Invalid("no active tenants")
  }
  let groups = group(trace, limits)
  let traffic = groups.map(g => g.length())
  let p = prepare(groups, limits, budget)
  let mut low = 0
  let mut high = 10001
  let mut active = 0
  for n in traffic {
    if n > 0 {
      active += 1
    }
  }
  while high - low > 1 {
    let mid = (high + low) / 2
    let targets = traffic.map(n => if n == 0 { 0 } else { mid })
    let needs = p.requirements(traffic, targets)
    let mut spent = 0L
    for req in needs {
      match req.minimum {
        Some(c) => spent += c.to_int64()
        None => {
          spent = budget.to_int64() + 1L
          break
        }
      }
    }
    if spent <= budget.to_int64() {
      low = mid
    } else {
      high = mid
    }
  }
  let targets = traffic.map(n => if n == 0 { 0 } else { low })
  let service = p.service(traffic, targets)
  guard service.achieved is Some(plan) else {
    raise Invalid("fairness search inconsistent")
  }
  let rates : Array[Double?] = []
  let binding = []
  for i, n in traffic {
    if n == 0 {
      rates.push(None)
      continue
    }
    let hits = p.curves[i][plan.quotas[i]]
    rates.push(Some(hits.to_double() / n.to_double()))
    if hits * 10000L / n.to_int64() == low.to_int64() {
      binding.push(limits[i].tenant)
    }
  }
  { floor_bps: low, active, service, rates, binding, }
}

///|
pub fn ServiceRequirement::json(self : ServiceRequirement) -> Json {
  {
    "tenant": self.tenant,
    "requests": self.requests,
    "target_bps": self.target,
    "required_hits": self.required_hits.to_double(),
    "peak_hits": self.peak_hits.to_double(),
    "minimum_blocks": nullable_capacity(self.minimum),
    "shortfall_at_max": self.shortfall.to_double(),
  }
}

///|
pub fn ServiceReport::json(self : ServiceReport) -> Json {
  let allocation : Json = match self.achieved {
    None => Json::null()
    Some(plan) => {
      let loss = self.unconstrained.hits - plan.hits
      {
        "quotas": counts_json(plan.quotas),
        "hits": plan.hits.to_double(),
        "sacrifice": loss.to_double(),
      }
    }
  }
  {
    "budget": self.budget,
    "requirements": Json::array(self.requirements.map(x => x.json())),
    "required_blocks": optional_hits(self.required_blocks),
    "additional_blocks": optional_hits(self.additional_blocks),
    "allocation": allocation,
    "unconstrained_hits": self.unconstrained.hits.to_double(),
  }
}

///|
pub fn FairnessReport::json(self : FairnessReport) -> Json {
  let rates : Array[Json] = []
  for rate in self.rates {
    match rate {
      Some(x) => rates.push(Json::number(x))
      None => rates.push(Json::null())
    }
  }
  {
    "minimum_bps": self.floor_bps,
    "active": self.active,
    "rates": Json::array(rates),
    "binding": Json::array(self.binding.map(x => Json::string(x))),
    "service": self.service.json(),
  }
}

///|
test "separate unattainable cold misses from budget shortage" {
  let limits = parse_limits("tenant,min,max\nA,0,2\nB,0,2")
  let trace = parse_trace(
    "time,tenant,key\n0,A,x\n0,A,y\n0,A,x\n0,A,y\n0,B,z\n0,B,z",
  )
  let s = service_plan(trace, limits, 2, [5000, 5000])
  assert_eq(s.additional_blocks, Some(1L))
  assert_true(s.achieved is None)
  let u = service_plan(trace, limits, 3, [5001, 5000])
  assert_eq(u.required_blocks, None)
  assert_eq(u.requirements[0].shortfall, 1L)
  let f = fair_plan(trace, limits, 3)
  assert_eq(f.floor_bps, 5000)
  assert_eq(f.binding, ["A", "B"])
}
