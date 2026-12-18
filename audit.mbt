///|
pub struct TenantReport {
  name : String
  requests : Int32
  cold : Int32
  capacity : Int32
  hits : Int64
  loss : Int64?
  gain : Int64?
  equivalent_min : Int32
  next_improvement : Int32?
}

///|
pub struct Transfer {
  donor : String
  receiver : String
  blocks : Int32
  loss : Int64
  gain : Int64
}

///|
pub struct Audit {
  budget : Int32
  total_requests : Int64
  hits : Int64
  optimum : Int64
  tenants : Array[TenantReport]
  transfers : Array[Transfer]
}

///|
pub fn Problem::score(self : Problem, q : Array[Int32]) -> Plan raise PlanError {
  if q.length() != self.limits.length() {
    raise Invalid("quota count does not match tenants")
  }
  let mut total = 0L
  let mut hits = 0L
  for i, c in q {
    let l = self.limits[i]
    if c < l.lower || c > l.upper || c > self.budget {
      raise Invalid("out of range for " + l.tenant)
    }
    total += c.to_int64()
    hits += self.curves[i][c]
  }
  if total != self.budget.to_int64() {
    raise Invalid("quotas do not spend the exact budget")
  }
  { quotas: q.copy(), hits, }
}

///|
/// First capacity at or above a target, accounting for lower bounds.
fn lower_capacity(h : Array[Int64], lower : Int32, target : Int64) -> Int32? {
  let mut lo = lower
  let mut hi = h.length()
  while lo < hi {
    let mid = lo + (hi - lo) / 2
    if h[mid] < target {
      lo = mid + 1
    } else {
      hi = mid
    }
  }
  if lo == h.length() {
    None
  } else {
    Some(lo)
  }
}

///|
/// Examine each directed pair independently. Transfers are alternatives,
/// not a list to apply simultaneously.
pub fn Problem::transfers(
  self : Problem,
  q : Array[Int32],
  max_move : Int32,
) -> Array[Transfer] raise PlanError {
  ignore(self.score(q))
  if max_move < 0 {
    raise Invalid("negative movement bound")
  }
  let out : Array[Transfer] = []
  let mut work = 0L
  for i, a in q {
    let give = (a - self.limits[i].lower).min(max_move)
    if give == 0 {
      continue
    }
    for j, b in q {
      if i == j {
        continue
      }
      let take = give.min(self.limits[j].upper - b)
      work += 1L + take.to_int64()
      if work > 5000000L {
        raise Invalid("too many transfer candidates")
      }
      let mut best = 0L
      let mut blocks = 0
      let mut gain = 0L
      let mut loss = 0L
      for k in 1..<(take + 1) {
        let won = self.curves[j][b + k] - self.curves[j][b]
        let lost = self.curves[i][a] - self.curves[i][a - k]
        if won - lost > best {
          best = won - lost
          blocks = k
          gain = won
          loss = lost
        }
      }
      if blocks > 0 {
        if out.length() >= 100000 {
          raise Invalid("transfer output too large")
        }
        out.push({
          donor: self.limits[i].tenant,
          receiver: self.limits[j].tenant,
          blocks,
          loss,
          gain,
        })
      }
    }
  }
  out.sort_by((a, b) => {
    let delta = (b.gain - b.loss).compare(a.gain - a.loss)
    if delta != 0 {
      delta
    } else if a.blocks != b.blocks {
      a.blocks.compare(b.blocks)
    } else if a.donor != b.donor {
      a.donor.compare(b.donor)
    } else {
      a.receiver.compare(b.receiver)
    }
  })
  out
}

///|
pub fn audit(
  trace : Array[Request],
  limits : Array[Limit],
  q : Array[Int32],
  budget : Int32,
  max_move : Int32,
) -> Audit raise PlanError {
  let groups = group(trace, limits)
  let p = prepare(groups, limits, budget)
  let plan = p.score(q)
  let margins = p.margins(plan)
  let optimum = p.compressed().scores[budget]
  let transfers = p.transfers(q, max_move)
  let tenants : Array[TenantReport] = []
  for i, l in limits {
    let c = q[i]
    let h = p.curves[i]
    let (loss, gain) = margins[i]
    let seen : Map[String, Bool] = Map([])
    for k in groups[i] {
      seen[k] = true
    }
    tenants.push({
      name: l.tenant,
      requests: groups[i].length(),
      cold: seen.length(),
      capacity: c,
      hits: h[c],
      loss,
      gain,
      equivalent_min: lower_capacity(h, l.lower, h[c]).unwrap(),
      next_improvement: lower_capacity(h, c, h[c] + 1L),
    })
  }
  {
    budget,
    total_requests: trace.length().to_int64(),
    hits: plan.hits,
    optimum,
    tenants,
    transfers,
  }
}

///|
fn optional_hits(x : Int64?) -> Json {
  match x {
    None => Json::null()
    Some(v) => Json::number(v.to_double())
  }
}

///|
pub fn TenantReport::json(self : TenantReport) -> Json {
  let next = match self.next_improvement {
    None => Json::null()
    Some(x) => Json::number(x.to_double())
  }
  {
    "tenant": self.name,
    "requests": self.requests,
    "cold": self.cold,
    "capacity": self.capacity,
    "hits": self.hits.to_int(),
    "loss_if_removed": optional_hits(self.loss),
    "gain_if_added": optional_hits(self.gain),
    "smallest_equivalent": self.equivalent_min,
    "next_improvement": next,
  }
}

///|
pub fn Transfer::json(self : Transfer) -> Json {
  {
    "from": self.donor,
    "to": self.receiver,
    "blocks": self.blocks,
    "gain": self.gain.to_int(),
    "loss": self.loss.to_int(),
    "net": (self.gain - self.loss).to_int(),
  }
}

///|
pub fn Audit::json(self : Audit) -> Json {
  {
    "budget": self.budget,
    "requests": self.total_requests.to_int(),
    "hits": self.hits.to_int(),
    "optimum": self.optimum.to_int(),
    "avoidable_misses": (self.optimum - self.hits).to_int(),
    "tenants": Json::array(self.tenants.map(t => t.json())),
    "alternatives": Json::array(self.transfers.map(t => t.json())),
  }
}

///|
test "transfer crossing a plateau" {
  let p = prepare(
    [[], ["a", "b", "a", "b"]],
    [{ tenant: "a", lower: 0, upper: 2, }, { tenant: "b", lower: 0, upper: 2, }],
    2,
  )
  assert_true(p.transfers([2, 0], 1).is_empty())
  let moves = p.transfers([2, 0], 2)
  assert_eq(moves.length(), 1)
  assert_eq(moves[0].blocks, 2)
  assert_eq(moves[0].gain, 2L)
}
