///|
priv struct SampleStats {
  counts : Map[String, Int32]
  mut n : Int32
  mut first : Int64
  mut last : Int64
  mut ties : Int32
  mut gap : Int64
  mut peak : Int32
}

///|
fn sample_stats() -> SampleStats {
  { counts: {}, n: 0, first: 0L, last: 0L, ties: 0, gap: 0L, peak: 0, }
}

///|
fn SampleStats::observe(self : SampleStats, r : Request) -> Unit {
  if self.n == 0 {
    self.first = r.time
  } else {
    let delta = r.time - self.last
    if delta == 0L {
      self.ties += 1
    }
    if delta > self.gap {
      self.gap = delta
    }
  }
  self.last = r.time
  self.n += 1
  let freq = self.counts.get(r.key).unwrap_or(0) + 1
  self.counts[r.key] = freq
  if freq > self.peak {
    self.peak = freq
  }
}

///|
fn SampleStats::summary(self : SampleStats, limit : Limit) -> Json {
  let distinct = self.counts.length()
  let mut singletons = 0
  for _, v in self.counts {
    if v == 1 {
      singletons += 1
    }
  }
  let start : Json = if self.n == 0 {
    Json::null()
  } else {
    Json::string(self.first.to_string())
  }
  let end_time : Json = if self.n == 0 {
    Json::null()
  } else {
    Json::string(self.last.to_string())
  }
  let reach : Json = if self.n == 0 {
    Json::null()
  } else {
    Json::number((self.n - distinct).to_double() / self.n.to_double())
  }
  {
    "requests": self.n,
    "distinct": distinct,
    "singletons": singletons,
    "peak_key_requests": self.peak,
    "start": start,
    "end": end_time,
    "same_time_neighbors": self.ties,
    "max_gap": self.gap.to_string(),
    "cold_hit_rate_upper_bound": reach,
    "reserved_above_distinct": if limit.lower > distinct {
      limit.lower - distinct
    } else {
      0
    },
  }
}

///|
fn sample_by_tenant(
  trace : Array[Request],
  limits : Array[Limit],
) -> Map[String, SampleStats] raise PlanError {
  let table : Map[String, SampleStats] = Map([])
  for limit in limits {
    table[limit.tenant] = sample_stats()
  }
  let mut last = 0L
  for r in trace {
    if r.time < last || r.key == "" {
      raise Invalid("negative or decreasing time or empty key")
    }
    last = r.time
    match table.get(r.tenant) {
      None => raise Invalid("unknown tenant " + r.tenant)
      Some(s) => s.observe(r)
    }
  }
  table
}

///|
/// Compare traffic coverage before interpreting a holdout result.
/// Keys are scoped by tenant. A repeated key need not still be resident.
pub fn coverage_report(
  train : Array[Request],
  future : Array[Request],
  limits : Array[Limit],
  budget : Int32,
) -> Json raise PlanError {
  validate_limits(limits, budget)
  if train.is_empty() || future.is_empty() {
    raise Invalid("both samples must be nonempty")
  }
  let before = sample_by_tenant(train, limits)
  let after = sample_by_tenant(future, limits)
  let boundary = train[train.length() - 1].time
  if boundary >= future[0].time {
    raise Invalid("holdout must start strictly after training")
  }
  let rows : Array[Json] = []
  let mut unseen = 0
  let mut absent = 0
  let mut shared = 0
  for l in limits {
    let a = before[l.tenant]
    let b = after[l.tenant]
    let mut known = 0
    let mut overlap = 0
    for k, n in b.counts {
      if a.counts.contains(k) {
        overlap += 1
        known += n
      }
    }
    unseen += b.n - known
    shared += overlap
    if a.n == 0 {
      absent += b.n
    }
    let union_size = a.counts.length().to_int64() +
      b.counts.length().to_int64() -
      overlap.to_int64()
    let similarity : Json = if union_size == 0L {
      Json::null()
    } else {
      Json::number(overlap.to_double() / union_size.to_double())
    }
    let state = if a.n == 0 && b.n == 0 {
      "idle"
    } else if a.n == 0 {
      "new"
    } else if b.n == 0 {
      "inactive"
    } else if overlap == 0 {
      "disjoint"
    } else {
      "shared"
    }
    rows.push({
      "tenant": l.tenant,
      "state": state,
      "train": a.summary(l),
      "future": b.summary(l),
      "shared_keys": overlap,
      "key_jaccard": similarity,
      "future_requests_on_new_keys": b.n - known,
      "new_keys": b.counts.length() - overlap,
      "retired_keys": a.counts.length() - overlap,
    })
  }
  {
    "boundary_gap": (future[0].time - boundary).to_string(),
    "train_requests": train.length(),
    "future_requests": future.length(),
    "future_requests_on_new_keys": unseen,
    "future_requests_without_tenant_history": absent,
    "shared_tenant_keys": shared,
    "tenants": Json::array(rows),
  }
}

///|
test "coverage scopes repeated keys by tenant" {
  let a = parse_trace("time,tenant,key\n1,A,x")
  let b = parse_trace("time,tenant,key\n2,B,x\n2,B,x")
  let l = parse_limits("tenant,min,max\nA,0,1\nB,0,1")
  let r = coverage_report(a, b, l, 1)
  assert_true(r.stringify().contains("\"future_requests_on_new_keys\":2"))
}
