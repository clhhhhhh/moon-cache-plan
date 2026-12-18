///|
pub fn compare(
  train : Array[Request],
  future : Array[Request],
  limits : Array[Limit],
  budget : Int32,
) -> Json raise PlanError {
  if train.is_empty() ||
    (!future.is_empty() && train[train.length() - 1].time >= future[0].time) {
    raise Invalid("empty train or time overlap")
  }
  let p = prepare(group(train, limits), limits, budget)
  let front = p.compressed()
  let exact = front.plan(budget)
  let equal = p.baseline(greedy=false)
  let greedy = p.baseline(greedy=true)
  let test_groups = group(future, limits)
  let plans : Map[String, Json] = Map([])
  for (name, plan) in [("exact", exact), ("equal", equal), ("greedy", greedy)] {
    let mut score = 0L
    for i, q in plan.quotas {
      score += replay_fast(test_groups[i], q)
    }
    plans[name] = {
      "quotas": Json::array(plan.quotas.map(x => Json::number(x.to_double()))),
      "train_hits": plan.hits.to_int(),
      "future_hits": score.to_int(),
    }
  }
  let names = limits.map(l => l.tenant)
  let curves = p.curves.map(h => h.map(x => x.to_int()))
  let scores = front.scores.map(h => h.to_int())
  {
    "tenants": Json::array(names.map(x => Json::string(x))),
    "budget": budget,
    "train_requests": train.length(),
    "future_requests": future.length(),
    "hits_by_capacity": Json::array(
      curves.map(h => Json::array(h.map(x => Json::number(x.to_double())))),
    ),
    "plans": Json::object(plans),
    "optimal_hits": Json::array(scores.map(x => Json::number(x.to_double()))),
  }
}

///|
test "no future leakage" {
  let a = parse_trace("time,tenant,key\n1,A,x")
  let bad = try {
    ignore(compare(a, a, [{ tenant: "A", lower: 0, upper: 1, }], 1))
    false
  } catch {
    _ => true
  }
  assert_true(bad)
}
