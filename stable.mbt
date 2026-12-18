///|
/// Fit a quota against multiple disjoint history slices. Unlike pooling
/// keys across windows, each slice starts cold and has its own weight.
pub(all) struct HistorySlice {
  start : Int64
  stop : Int64
  weight : Int32
  requests : Array[Request]
}

///|
pub struct ScenarioResult {
  start : Int64
  stop : Int64
  weight : Int32
  requests : Int32
  selected : Int64
  independent : Int64
  independent_quotas : Array[Int32]
  equal : Int64
  last : Int64
}

///|
pub struct StablePlan {
  selected : Plan
  latest : Plan
  equal : Plan
  independent_upper : Int64
  scenarios : Array[ScenarioResult]
  weighted_requests : Int64
  total_requests : Int64
  actual_hits : Int64
  worst_gap : Int64
  total_movement : Int64
}

///|
/// Group by fixed time buckets aligned to the first timestamp. Missing
/// periods have no influence. Weights refer to nonempty periods.
pub fn split_history(
  trace : Array[Request],
  span : Int64,
  recent_weight : Int32,
) -> Array[HistorySlice] raise PlanError {
  if span <= 0L ||
    recent_weight < 1 ||
    recent_weight > 10000 ||
    trace.is_empty() {
    raise Invalid("invalid history span, weight or empty input")
  }
  let origin = trace[0].time
  if origin < 0L {
    raise Invalid("negative timestamp")
  }
  let mut left = 0
  let slices : Array[HistorySlice] = []
  while left < trace.length() {
    let start = origin + (trace[left].time - origin) / span * span
    let stop = start + span
    if stop <= start {
      raise Invalid("history time overflow")
    }
    let mut right = left + 1
    while right < trace.length() {
      if trace[right].time < trace[right - 1].time {
        raise Invalid("history must be sorted")
      }
      if trace[right].time >= stop {
        break
      }
      right += 1
    }
    slices.push({
      start,
      stop,
      weight: if right == trace.length() {
        recent_weight
      } else {
        1
      },
      requests: trace[left:right].to_owned(),
    })
    left = right
  }
  slices
}

///|
fn validate_scenarios(
  history : Array[HistorySlice],
  limits : Array[Limit],
  budget : Int32,
) -> Int64 raise PlanError {
  validate_limits(limits, budget)
  if history.is_empty() {
    raise Invalid("no scenarios")
  }
  let cells = limits.length().to_int64() * (budget.to_int64() + 1L)
  if cells > 5000000L || cells * history.length().to_int64() > 10000000L {
    raise Invalid("scenario storage limit")
  }
  let mut stop = 0L
  let mut weighted = 0L
  for s in history {
    if s.start < stop ||
      s.stop <= s.start ||
      s.weight < 1 ||
      s.weight > 10000 ||
      s.requests.is_empty() {
      raise Invalid("invalid or overlapping history slices")
    }
    let mut previous = s.start
    for r in s.requests {
      if r.time < previous || r.time >= s.stop {
        raise Invalid("request outside its scenario")
      }
      previous = r.time
    }
    stop = s.stop
    let contribution = s.requests.length().to_int64() * s.weight.to_int64()
    if contribution > 9007199254740991L - weighted {
      raise Invalid("weighted sample count too large")
    }
    weighted += contribution
  }
  weighted
}

///|
fn combine_curves(
  problems : Array[Problem],
  history : Array[HistorySlice],
) -> Problem {
  let first = problems[0]
  let curves = first.curves.map(row => Array::make(row.length(), 0L))
  for i, p in problems {
    let weight = history[i].weight.to_int64()
    for j, row in p.curves {
      for c, h in row {
        curves[j][c] += weight * h
      }
    }
  }
  { ..first, curves, }
}

///|
/// Maximize weighted hits subject to one fixed assignment across all slices.
pub fn stable_plan(
  history : Array[HistorySlice],
  limits : Array[Limit],
  budget : Int32,
) -> StablePlan raise PlanError {
  let weighted_requests = validate_scenarios(history, limits, budget)
  let problems = []
  let optima : Array[Plan] = []
  let mut independent_upper = 0L
  let mut total_requests = 0L
  let mut total_movement = 0L
  for i, s in history {
    let p = prepare(group(s.requests, limits), limits, budget)
    let best = p.compressed().plan(budget)
    total_requests += s.requests.length().to_int64()
    independent_upper += s.weight.to_int64() * best.hits
    if i > 0 {
      let (moved, _) = movement(optima[i - 1].quotas, best.quotas)
      total_movement += moved.to_int64()
    }
    problems.push(p)
    optima.push(best)
  }
  let combined = combine_curves(problems, history)
  let selected = combined.compressed().plan(budget)
  let equal = combined.baseline(greedy=false)
  let latest = combined.score(optima[optima.length() - 1].quotas)
  let mut actual_hits = 0L
  let mut weighted_hits = 0L
  let mut worst_gap = 0L
  let scenarios : Array[ScenarioResult] = []
  for i, s in history {
    let p = problems[i]
    let candidate = p.score(selected.quotas)
    let gap = optima[i].hits - candidate.hits
    if gap < 0L {
      raise Invalid("scenario optimum violated")
    }
    worst_gap = worst_gap.max(gap)
    actual_hits += candidate.hits
    weighted_hits += s.weight.to_int64() * candidate.hits
    scenarios.push({
      start: s.start,
      stop: s.stop,
      weight: s.weight,
      requests: s.requests.length(),
      selected: candidate.hits,
      independent: optima[i].hits,
      independent_quotas: optima[i].quotas,
      equal: p.score(equal.quotas).hits,
      last: p.score(latest.quotas).hits,
    })
  }
  if selected.hits != weighted_hits ||
    weighted_hits > independent_upper ||
    weighted_hits < latest.hits ||
    weighted_hits < equal.hits {
    raise Invalid("weighted objective failed verification")
  }
  {
    selected,
    latest,
    equal,
    independent_upper,
    scenarios,
    weighted_requests,
    total_requests,
    actual_hits,
    worst_gap,
    total_movement,
  }
}

///|
pub fn ScenarioResult::json(self : ScenarioResult) -> Json {
  {
    "start": self.start.to_string(),
    "stop": self.stop.to_string(),
    "weight": self.weight,
    "requests": self.requests,
    "fixed_hits": self.selected.to_double(),
    "independent_hits": self.independent.to_double(),
    "independent_quotas": counts_json(self.independent_quotas),
    "equal_hits": self.equal.to_double(),
    "last_only_hits": self.last.to_double(),
  }
}

///|
pub fn StablePlan::json(self : StablePlan) -> Json {
  {
    "fixed": counts_json(self.selected.quotas),
    "last_only": counts_json(self.latest.quotas),
    "equal": counts_json(self.equal.quotas),
    "weighted_hits": self.selected.hits.to_double(),
    "weighted_requests": self.weighted_requests.to_double(),
    "weighted_hit_rate": ratio(self.selected.hits, self.weighted_requests),
    "unweighted_hits": self.actual_hits.to_double(),
    "unweighted_requests": self.total_requests.to_double(),
    "unweighted_hit_rate": ratio(self.actual_hits, self.total_requests),
    "weighted_last_only": self.latest.hits.to_double(),
    "weighted_equal": self.equal.hits.to_double(),
    "weighted_upper_bound": self.independent_upper.to_double(),
    "worst_single_period_gap": self.worst_gap.to_double(),
    "independent_movement": self.total_movement.to_double(),
    "periods": Json::array(self.scenarios.map(x => x.json())),
  }
}

///|
pub fn StablePlan::csv(self : StablePlan) -> String {
  let out = StringBuilder()
  out.write_string(
    "start,stop,weight,requests,fixed,equal,last_only,independent,gap",
  )
  for s in self.scenarios {
    out.write_string("\n\{s.start},\{s.stop},\{s.weight},\{s.requests}")
    out.write_string(",\{s.selected},\{s.equal},\{s.last},\{s.independent}")
    out.write_string(",\{s.independent-s.selected}")
  }
  out.to_string()
}

///|
test "latest workload tilt changes stable quota" {
  let data = parse_trace(
    "time,tenant,key\n1,A,x\n1,A,x\n1,A,x\n1,A,x\n4,B,y\n4,B,y\n4,B,y",
  )
  let limits = parse_limits("tenant,min,max\nA,0,1\nB,0,1")
  let neutral = stable_plan(split_history(data, 2L, 1), limits, 1)
  let tilted = stable_plan(split_history(data, 2L, 2), limits, 1)
  assert_eq(neutral.selected.quotas, [1, 0])
  assert_eq(tilted.selected.quotas, [0, 1])
  assert_eq(tilted.total_movement, 1L)
  assert_eq(tilted.independent_upper, 7L)
  assert_eq(tilted.selected.hits, 4L)
}
