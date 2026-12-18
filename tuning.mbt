///|
pub(all) struct Policy {
  lookback : Int32
  weight : Int32
}

///|
pub struct FoldScore {
  period : Int32
  requests : Int32
  hits : Int64
  equal_hits : Int64
  quotas : Array[Int32]
  moved : Int32
}

///|
pub struct ValidationScore {
  policy : Policy
  folds : Array[FoldScore]
  requests : Int64
  hits : Int64
  moved : Int64
  worst_loss : Int64
}

///|
pub struct Selection {
  candidates : Array[ValidationScore]
  winner : Int32
  holdout : FoldScore
  last_only : FoldScore
  holdout_start : Int64
  names : Array[String]
}

///|
/// Explicit settings avoid giving policies with shorter histories extra
/// validation windows. Candidate order is the last tie breaker.
pub fn policy_grid(
  max_history : Int32,
  weights : Array[Int32],
) -> Array[Policy] raise PlanError {
  if max_history < 1 || max_history > 128 || weights.is_empty() {
    raise Invalid("invalid history grid")
  }
  if weights.length() > 32 {
    raise Invalid("too many weights")
  }
  let seen : Map[Int32, Bool] = Map([])
  let policies : Array[Policy] = [{ lookback: 1, weight: 1, }]
  for weight in weights {
    if weight < 1 || weight > 10000 || seen.contains(weight) {
      raise Invalid("invalid or duplicate weight")
    }
    seen[weight] = true
    for n in 2..<(max_history + 1) {
      policies.push({ lookback: n, weight, })
    }
  }
  return policies
}

///|
/// Add weighted counts, keeping slice boundaries and tenant order fixed.
fn training_problem(
  models : Array[Problem],
  end : Int32,
  policy : Policy,
) -> Problem raise PlanError {
  if policy.lookback < 1 || policy.lookback > end || end > models.length() {
    raise Invalid("insufficient training history")
  }
  if policy.weight <= 0 || policy.weight > 10000 {
    raise Invalid("invalid recency weight")
  }
  let latest = models[end - 1]
  if policy.lookback == 1 {
    return latest
  }
  let combined = latest.curves.map(row => Array::make(row.length(), 0L))
  for i in (end - policy.lookback)..<end {
    let weight = if i == end - 1 { policy.weight.to_int64() } else { 1L }
    for j, h in models[i].curves {
      for c, x in h {
        combined[j][c] += weight * x
      }
    }
  }
  { ..latest, curves: combined, }
}

///|
fn evaluate_fold(
  models : Array[Problem],
  history : Array[HistorySlice],
  policy : Policy,
  period : Int32,
  previous : Array[Int32]?,
) -> FoldScore raise PlanError {
  let training = training_problem(models, period, policy)
  let q = training.compressed().plan(training.budget).quotas
  let held = models[period]
  let hits = held.score(q).hits
  let equal = held.baseline(greedy=false)
  let moved = match previous {
    None => 0
    Some(last) => {
      let (removed, _) = movement(last, q)
      removed
    }
  }
  {
    period,
    requests: history[period].requests.length(),
    hits,
    equal_hits: equal.hits,
    quotas: q,
    moved,
  }
}

///|
fn evaluate_policy(
  models : Array[Problem],
  history : Array[HistorySlice],
  policy : Policy,
  first : Int32,
  stop : Int32,
) -> ValidationScore raise PlanError {
  let mut moved = 0L
  let mut requests = 0L
  let mut hits = 0L
  let mut worst_loss = 0L
  let mut previous = None
  let folds : Array[FoldScore] = []
  for i in first..<stop {
    let result = evaluate_fold(models, history, policy, i, previous)
    previous = Some(result.quotas)
    folds.push(result)
    requests += result.requests.to_int64()
    hits += result.hits
    moved += result.moved.to_int64()
    worst_loss = worst_loss.max(result.equal_hits - result.hits)
  }
  { policy, requests, hits, moved, worst_loss, folds, }
}

///|
fn prefer(candidate : ValidationScore, incumbent : ValidationScore) -> Bool {
  if candidate.hits != incumbent.hits {
    return candidate.hits > incumbent.hits
  }
  if candidate.worst_loss != incumbent.worst_loss {
    return candidate.worst_loss < incumbent.worst_loss
  }
  if candidate.moved != incumbent.moved {
    return candidate.moved < incumbent.moved
  }
  if candidate.policy.lookback != incumbent.policy.lookback {
    return candidate.policy.lookback < incumbent.policy.lookback
  }
  candidate.policy.weight < incumbent.policy.weight
}

///|
/// Fit and rank policies before constructing any curve for the final
/// period. The holdout is consumed exactly once, after model selection.
pub fn select_policy(
  history : Array[HistorySlice],
  limits : Array[Limit],
  budget : Int32,
  policies : Array[Policy],
) -> Selection raise PlanError {
  ignore(validate_scenarios(history, limits, budget))
  if policies.is_empty() || policies.length() > 256 {
    raise Invalid("expected 1 to 256 policies")
  }
  let mut first = 0
  for p in policies {
    if p.lookback < 1 || p.lookback > 128 || p.weight < 1 || p.weight > 10000 {
      raise Invalid("invalid policy")
    }
    first = first.max(p.lookback)
  }
  let stop = history.length() - 1
  if stop <= first {
    raise Invalid("need training, validation and holdout periods")
  }
  let runs = policies.length().to_int64() * (stop - first).to_int64()
  if runs > 10000L || runs * limits.length().to_int64() > 1000000L {
    raise Invalid("too many validation folds")
  }
  let mut adds = 0L
  for p in policies {
    adds += p.lookback.to_int64() * (stop - first).to_int64()
  }
  if adds * limits.length().to_int64() * (budget.to_int64() + 1L) > 100000000L {
    raise Invalid("validation workload limit")
  }
  let models : Array[Problem] = []
  for i in 0..<stop {
    let data = group(history[i].requests, limits)
    models.push(prepare(data, limits, budget))
  }
  let candidates : Array[ValidationScore] = []
  let mut winner = 0
  for i, p in policies {
    let result = evaluate_policy(models, history, p, first, stop)
    if i > 0 && prefer(result, candidates[winner]) {
      winner = i
    }
    candidates.push(result)
  }
  let selected = candidates[winner]
  let previous = selected.folds[selected.folds.length() - 1].quotas
  let final_groups = group(history[stop].requests, limits)
  models.push(prepare(final_groups, limits, budget))
  let holdout = evaluate_fold(
    models,
    history,
    selected.policy,
    stop,
    Some(previous),
  )
  let last_only = evaluate_fold(
    models,
    history,
    { lookback: 1, weight: 1, },
    stop,
    None,
  )
  {
    candidates,
    winner,
    holdout,
    last_only,
    holdout_start: history[stop].start,
    names: limits.map(l => l.tenant),
  }
}

///|
pub fn FoldScore::json(self : FoldScore) -> Json {
  {
    "period": self.period,
    "requests": self.requests,
    "hits": self.hits.to_double(),
    "rate": ratio(self.hits, self.requests.to_int64()),
    "equal_hits": self.equal_hits.to_double(),
    "quotas": counts_json(self.quotas),
    "moved": self.moved,
  }
}

///|
pub fn ValidationScore::json(self : ValidationScore) -> Json {
  {
    "lookback": self.policy.lookback,
    "weight": self.policy.weight,
    "requests": self.requests.to_double(),
    "hits": self.hits.to_double(),
    "rate": ratio(self.hits, self.requests),
    "moved": self.moved.to_double(),
    "worst_loss_against_equal": self.worst_loss.to_double(),
    "folds": Json::array(self.folds.map(f => f.json())),
  }
}

///|
pub fn Selection::json(self : Selection) -> Json {
  let policy = self.candidates[self.winner].policy
  {
    "tenants": Json::array(self.names.map(n => Json::string(n))),
    "validation": Json::array(self.candidates.map(p => p.json())),
    "winner_index": self.winner,
    "lookback": policy.lookback,
    "weight": policy.weight,
    "holdout_start": self.holdout_start.to_string(),
    "holdout": self.holdout.json(),
    "latest_only": self.last_only.json(),
    "gain_vs_latest": (self.holdout.hits - self.last_only.hits).to_double(),
    "gain_vs_equal": (self.holdout.hits - self.holdout.equal_hits).to_double(),
  }
}

///|
pub fn Selection::csv(self : Selection) -> String {
  let out = StringBuilder()
  out.write_string(
    "phase,lookback,weight,period,requests,hits,equal_hits,moved",
  )
  for name in self.names {
    out.write_string(",quota_\{name}")
  }
  for result in self.candidates {
    for f in result.folds {
      out.write_string(
        "\nvalidation,\{result.policy.lookback},\{result.policy.weight}",
      )
      out.write_string(
        ",\{f.period},\{f.requests},\{f.hits},\{f.equal_hits},\{f.moved}",
      )
      for q in f.quotas {
        out.write_string(",\{q}")
      }
    }
  }
  let best = self.candidates[self.winner].policy
  let f = self.holdout
  out.write_string("\nholdout,\{best.lookback},\{best.weight}")
  out.write_string(
    ",\{f.period},\{f.requests},\{f.hits},\{f.equal_hits},\{f.moved}",
  )
  for q in f.quotas {
    out.write_string(",\{q}")
  }
  out.to_string()
}

///|
test "changing final traffic cannot change tuning" {
  let rows = parse_trace(
    "time,tenant,key\n0,A,x\n0,A,x\n1,B,y\n1,B,y\n2,A,x\n2,A,x\n3,B,y\n3,B,y\n4,A,x\n4,A,x",
  )
  let l = parse_limits("tenant,min,max\nA,0,1\nB,0,1")
  let candidates = policy_grid(2, [1, 2])
  let a = select_policy(split_history(rows, 1L, 1), l, 1, candidates)
  rows.push({ time: 4L, tenant: "B", key: "y", })
  rows.push({ time: 4L, tenant: "B", key: "y", })
  let b = select_policy(split_history(rows, 1L, 1), l, 1, candidates)
  assert_eq(a.winner, b.winner)
  assert_eq(a.holdout.quotas, b.holdout.quotas)
  assert_eq(a.candidates.length(), 3)
  for i, result in a.candidates {
    assert_eq(result.folds.length(), 2)
    assert_eq(result.hits, b.candidates[i].hits)
  }
}
