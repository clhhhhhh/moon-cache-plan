///|
/// Evaluate fixed and rolling LRU from an identical cold start.
/// Replan after complete request batches, preserving equal timestamps.
pub fn adaptive_replay(
  train : Array[Request],
  future : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  window : Int32,
) -> Json raise PlanError {
  if window <= 0 ||
    train.is_empty() ||
    future.is_empty() ||
    train[train.length() - 1].time >= future[0].time {
    raise Invalid("positive window and separate periods required")
  }
  let base = prepare(group(train, limits), limits, budget)
    .compressed()
    .plan(budget)
  let fixed = CacheFleet::new(limits, budget, base.quotas)
  let live = CacheFleet::new(limits, budget, base.quotas)
  let mut q = base.quotas
  let mut pos = 0
  let mut hits = 0L
  let mut reference = 0L
  let mut transfers = 0L
  let log : Array[Json] = []
  while pos < future.length() {
    let mut end = pos + window.min(future.length() - pos)
    while end < future.length() && future[end].time == future[end - 1].time {
      end += 1
    }
    let batch = future[pos:end].to_owned()
    let result = live.advance(limits, q, batch)
    let baseline = fixed.advance(limits, base.quotas, batch)
    hits += result.total
    reference += baseline.total
    transfers += result.moved.to_int64()
    log.push({
      "offset": pos,
      "end": end,
      "fixed_hits": baseline.total.to_int(),
      "live": result.json(),
    })
    if end < future.length() {
      let p = prepare(group(batch, limits), limits, budget)
      let best = p.compressed().plan(budget)
      let mut current = 0L
      for i, c in q {
        current += p.curves[i][c]
      }
      let (moved, _) = movement(q, best.quotas)
      if best.hits - current > moved.to_int64() {
        q = best.quotas
      }
    }
    pos = end
  }
  {
    "fixed": reference.to_int(),
    "adaptive": hits.to_int(),
    "moved": transfers.to_double(),
    "windows": Json::array(log),
  }
}

///|
test "frequency ties can release stale entries" {
  let keys = ["a", "b", "b"]
  assert_eq(replay_slru(keys, 1, 0, tiny=true), 0L)
  assert_eq(replay_slru(keys, 1, 0, tiny=true, admit_ties=true), 1L)
}
