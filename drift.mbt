///|
pub struct Locality {
  requests : Int32
  unique : Int32
  singletons : Int32
  maximum_frequency : Int32
  repeats : Int32
  immediately_repeated : Int64
  p50 : Int32?
  p90 : Int32?
  p99 : Int32?
  working90 : Int32
  top10 : Int64
  buckets : Array[Int64]
}

///|
fn distribution(keys : Array[String]) -> Map[String, Int32] {
  let counts : Map[String, Int32] = Map([])
  for k in keys {
    counts[k] = counts.get(k).unwrap_or(0) + 1
  }
  counts
}

///|
/// Percentiles exclude first references, which have no finite distance.
fn percentile(hist : Array[Int64], samples : Int32, pct : Int32) -> Int32? {
  if samples == 0 {
    return None
  }
  let rank = (samples.to_int64() * pct.to_int64() + 99L) / 100L
  let mut total = 0L
  for d, count in hist {
    total += count
    if total >= rank {
      return Some(d)
    }
  }
  None
}

///|
fn summarize_locality(counts : Map[String, Int32], p : Profile) -> Locality {
  let n = p.hist.length()
  let repeats = n - p.cold
  let mut biggest = 0
  let mut singletons = 0
  let rates : Array[Int32] = []
  for _, v in counts {
    if v == 1 {
      singletons += 1
    }
    biggest = biggest.max(v)
    rates.push(v)
  }
  rates.sort_by((a, b) => b.compare(a))
  let mut top10 = 0L
  let mut total = 0L
  let mut working90 = 0
  for i, c in rates {
    if i < 10 {
      top10 += c.to_int64()
    }
    if total * 10L < n.to_int64() * 9L {
      working90 += 1
    }
    total += c.to_int64()
  }
  // 0, 1, 2..3, 4..7, ..., 2^30..2^31-1, cold
  let buckets = Array::make(33, 0L)
  let mut bucket = 0
  let mut boundary = 1L
  for d, count in p.hist {
    if d.to_int64() >= boundary {
      bucket += 1
      boundary *= 2L
    }
    buckets[bucket] += count
  }
  buckets[32] = p.cold.to_int64()
  {
    requests: n,
    unique: p.cold,
    singletons,
    maximum_frequency: biggest,
    repeats,
    immediately_repeated: buckets[0],
    p50: percentile(p.hist, repeats, 50),
    p90: percentile(p.hist, repeats, 90),
    p99: percentile(p.hist, repeats, 99),
    working90,
    top10,
    buckets,
  }
}

///|
pub fn locality(keys : Array[String]) -> Locality raise PlanError {
  summarize_locality(distribution(keys), profile(keys))
}

///|
pub fn Locality::json(self : Locality) -> Json {
  let total = self.requests.to_int64()
  {
    "requests": self.requests,
    "distinct": self.unique,
    "singletons": self.singletons,
    "most_frequent_count": self.maximum_frequency,
    "repeat_count": self.repeats,
    "cold_fraction": ratio(self.unique.to_int64(), total),
    "top10_fraction": ratio(self.top10, total),
    "immediate_repeat_fraction": ratio(self.immediately_repeated, total),
    "distance_p50": nullable_capacity(self.p50),
    "distance_p90": nullable_capacity(self.p90),
    "distance_p99": nullable_capacity(self.p99),
    "keys_covering_90_percent": self.working90,
    "log2_distance_counts_then_cold": Json::array(
      self.buckets.map(x => Json::number(x.to_double())),
    ),
  }
}

///|
/// Total variation distance between two normalized distributions.
/// Undefined when one window has no observations.
fn tv_distance(
  a : Array[Int64],
  b : Array[Int64],
  n : Int32,
  m : Int32,
) -> Double? {
  if n == 0 || m == 0 {
    return None
  }
  let mut total = 0.0
  for i, x in a {
    total += (x.to_double() / n.to_double() - b[i].to_double() / m.to_double()).abs()
  }
  Some(total / 2.0)
}

///|
fn nullable_rate(x : Double?) -> Json {
  match x {
    Some(v) => Json::number(v)
    None => Json::null()
  }
}

///|
pub struct Drift {
  tenant : String
  prior : Locality
  current : Locality
  shared_keys : Int32
  novel_requests : Int64
  key_tv : Double?
  distance_tv : Double?
  jaccard : Double?
  prior_share : Double
  current_share : Double
  frozen_capacity : Int32
  prior_hits : Int64
  current_hits : Int64
  best_capacity : Int32
  best_hits : Int64
}

///|
pub struct DriftReport {
  tenants : Array[Drift]
  frozen : Plan
  retrospective : Plan
  recovered_hits : Int64
  share_tv : Double
  moved : Int32
}

///|
fn drift_pair(
  name : String,
  left : Array[String],
  right : Array[String],
  before : Int32,
  after : Int32,
  n : Int32,
  m : Int32,
) -> Drift raise PlanError {
  let prior_counts = distribution(left)
  let current_counts = distribution(right)
  let left_profile = profile(left)
  let right_profile = profile(right)
  let prior = summarize_locality(prior_counts, left_profile)
  let current = summarize_locality(current_counts, right_profile)
  let mut shared_keys = 0
  let mut novel_requests = 0L
  let mut overlap = 0.0
  for k, v in current_counts {
    match prior_counts.get(k) {
      None => novel_requests += v.to_int64()
      Some(count) => {
        shared_keys += 1
        let p = count.to_double() / left.length().to_double()
        let q = v.to_double() / right.length().to_double()
        overlap += if p < q { p } else { q }
      }
    }
  }
  let union = prior.unique + current.unique - shared_keys
  let jaccard = if union == 0 {
    None
  } else {
    Some(shared_keys.to_double() / union.to_double())
  }
  let distance_tv = tv_distance(
    prior.buckets,
    current.buckets,
    left.length(),
    right.length(),
  )
  let key_tv = if left.is_empty() || right.is_empty() {
    None
  } else {
    Some(if overlap > 1.0 { 0.0 } else { 1.0 - overlap })
  }
  let future = curve(right_profile, before.max(after))
  {
    tenant: name,
    prior,
    current,
    shared_keys,
    novel_requests,
    key_tv,
    distance_tv,
    jaccard,
    prior_share: left.length().to_double() / n.to_double(),
    current_share: right.length().to_double() / m.to_double(),
    frozen_capacity: before,
    prior_hits: curve(left_profile, before)[before],
    current_hits: future[before],
    best_capacity: after,
    best_hits: future[after],
  }
}

///|
/// This report is retrospective. Never feed its right-window optimum
/// into the plan that is being evaluated on that same window.
pub fn drift(
  train : Array[Request],
  future : Array[Request],
  limits : Array[Limit],
  budget : Int32,
) -> DriftReport raise PlanError {
  validate_split(train, future)
  let left = group(train, limits)
  let right = group(future, limits)
  let old = prepare(left, limits, budget).compressed().plan(budget)
  let current = prepare(right, limits, budget)
  let frozen = current.score(old.quotas)
  let retrospective = current.compressed().plan(budget)
  let (moved, _) = movement(old.quotas, retrospective.quotas)
  let tenants = []
  let mut share_tv = 0.0
  for i, l in limits {
    let r = drift_pair(
      l.tenant,
      left[i],
      right[i],
      old.quotas[i],
      retrospective.quotas[i],
      train.length(),
      future.length(),
    )
    share_tv += (r.current_share - r.prior_share).abs() / 2.0
    tenants.push(r)
  }
  {
    tenants,
    frozen,
    retrospective,
    recovered_hits: retrospective.hits - frozen.hits,
    share_tv,
    moved,
  }
}

///|
fn validate_split(
  train : Array[Request],
  future : Array[Request],
) -> Unit raise PlanError {
  if train.is_empty() || future.is_empty() {
    raise Invalid("two nonempty periods required")
  }
  let mut last = 0L
  for part in [train, future] {
    for row in part {
      if row.time < last {
        raise Invalid("timestamps out of order")
      }
      last = row.time
    }
  }
  if train[train.length() - 1].time >= future[0].time {
    raise Invalid("periods must not overlap")
  }
}

///|
pub fn Drift::json(self : Drift) -> Json {
  {
    "tenant": self.tenant,
    "train": self.prior.json(),
    "holdout": self.current.json(),
    "shared_keys": self.shared_keys,
    "novel_requests": self.novel_requests.to_int(),
    "key_tv": nullable_rate(self.key_tv),
    "distance_tv": nullable_rate(self.distance_tv),
    "key_set_jaccard": nullable_rate(self.jaccard),
    "train_share": self.prior_share,
    "holdout_share": self.current_share,
    "frozen_capacity": self.frozen_capacity,
    "train_hits": self.prior_hits.to_int(),
    "holdout_hits": self.current_hits.to_int(),
    "hindsight_capacity": self.best_capacity,
    "hindsight_hits": self.best_hits.to_int(),
  }
}

///|
pub fn DriftReport::json(self : DriftReport) -> Json {
  {
    "tenants": Json::array(self.tenants.map(t => t.json())),
    "share_tv": self.share_tv,
    "frozen_hits": self.frozen.hits.to_int(),
    "hindsight_hits": self.retrospective.hits.to_int(),
    "hindsight_gap": self.recovered_hits.to_int(),
    "hindsight_blocks_moved": self.moved,
  }
}

///|
test "disjoint identifiers can have identical locality" {
  let a = parse_trace("time,tenant,key\n1,A,a\n1,A,b\n1,A,a")
  let b = parse_trace("time,tenant,key\n2,A,c\n2,A,d\n2,A,c")
  let r = drift(a, b, [{ tenant: "A", lower: 0, upper: 3, }], 2)
  assert_eq(r.tenants[0].key_tv, Some(1.0))
  assert_eq(r.tenants[0].distance_tv, Some(0.0))
  assert_eq(r.tenants[0].novel_requests, 3L)
  assert_eq(r.tenants[0].prior.p90, Some(1))
  assert_eq(r.recovered_hits, 0L)
}
