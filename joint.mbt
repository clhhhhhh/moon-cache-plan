///|
/// Keep every LRU capacity and augment sampled capacities with SLRU.
/// The dynamic program is exact over this menu. No holdout keys enter selection.
pub fn joint(
  train : Array[Request],
  future : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  stride : Int32,
) -> Json raise PlanError {
  if stride <= 0 ||
    train.is_empty() ||
    future.is_empty() ||
    train[train.length() - 1].time >= future[0].time {
    raise Invalid("positive stride and disjoint nonempty periods required")
  }
  let groups = group(train, limits)
  let p = prepare(groups, limits, budget)
  let equal = p.baseline(greedy=false)
  let exact = p.compressed().plan(budget)
  let curves = []
  let protected_sizes = []
  let mut work = 0L
  for i, l in limits {
    let h = p.curves[i].map(x => x)
    let sizes = Array::make(h.length(), 0)
    for c in l.lower..<h.length() {
      if c < 2 ||
        (
          c % stride != 0 &&
          c != equal.quotas[i] &&
          c != exact.quotas[i] &&
          c != l.lower &&
          c != h.length() - 1
        ) {
        continue
      }
      let mut last = 0
      for ratio in [25, 50, 75, 90] {
        let k = c * ratio / 100
        if k == last {
          continue
        }
        last = k
        work += groups[i].length().to_int64()
        if work > 250000000L {
          raise Invalid("replay limit exceeded, increase stride")
        }
        let score = replay_slru(groups[i], c, k)
        if score > h[c] {
          h[c] = score
          sizes[c] = k
        }
      }
    }
    curves.push(h)
    protected_sizes.push(sizes)
  }
  let model : Problem = { limits, curves, budget, }
  let best = model.solve().plan(budget)
  let validation = group(future, limits)
  let reports : Map[String, Json] = Map([])
  for
    (label, plan) in [
      ("equal", equal),
      ("exact", exact),
      ("segmented_equal", equal),
      ("joint", best),
    ] {
    let mut hits = 0L
    let mut training = 0L
    let sizes : Array[Json] = []
    for i, q in plan.quotas {
      let segmented = label == "joint" || label == "segmented_equal"
      let k = if segmented { protected_sizes[i][q] } else { 0 }
      training += if segmented { curves[i][q] } else { p.curves[i][q] }
      hits += replay_slru(validation[i], q, k)
      sizes.push(Json::number(k.to_double()))
    }
    reports[label] = {
      "quotas": Json::array(plan.quotas.map(x => Json::number(x.to_double()))),
      "protected_blocks": Json::array(sizes),
      "train_hits": training.to_int(),
      "future_hits": hits.to_int(),
    }
  }
  {
    "tenants": Json::array(limits.map(l => Json::string(l.tenant))),
    "budget": budget,
    "stride": stride,
    "train_requests": train.length(),
    "future_requests": future.length(),
    "plans": Json::object(reports),
  }
}
