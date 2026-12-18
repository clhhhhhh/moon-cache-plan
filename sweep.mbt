///|
/// Advance a baseline by one block at a time so a budget sweep does
/// not start its greedy and equal allocations from scratch for every row.
priv struct AllocationQueue {
  problem : Problem
  greedy : Bool
  q : Array[Int32]
  heap : Array[Int32]
  mut spent : Int32
  mut hits : Int64
}

///|
fn AllocationQueue::priority(self : AllocationQueue, id : Int32) -> Int64 {
  let q = self.q[id]
  if !self.greedy {
    return -q.to_int64()
  }
  let h = self.problem.curves[id]
  h[q + 1] - h[q]
}

///|
fn AllocationQueue::ahead(self : AllocationQueue, a : Int32, b : Int32) -> Bool {
  let x = self.priority(a)
  let y = self.priority(b)
  x > y || (x == y && a < b)
}

///|
fn AllocationQueue::sink(self : AllocationQueue, root : Int32) -> Unit {
  let mut i = root
  let n = self.heap.length()
  while i * 2 + 1 < n {
    let mut best = i * 2 + 1
    if best + 1 < n && self.ahead(self.heap[best + 1], self.heap[best]) {
      best += 1
    }
    if !self.ahead(self.heap[best], self.heap[i]) {
      break
    }
    let swap = self.heap[i]
    self.heap[i] = self.heap[best]
    self.heap[best] = swap
    i = best
  }
}

///|
fn AllocationQueue::new(p : Problem, greedy : Bool) -> AllocationQueue {
  let q = p.limits.map(l => l.lower)
  let mut spent = 0
  let mut hits = 0L
  let heap = []
  for i, c in q {
    spent += c
    hits += p.curves[i][c]
    if c + 1 < p.curves[i].length() {
      heap.push(i)
    }
  }
  let result : AllocationQueue = { problem: p, greedy, q, heap, spent, hits, }
  for i = heap.length() / 2 - 1; i >= 0; i = i - 1 {
    result.sink(i)
  }
  result
}

///|
fn AllocationQueue::advance(
  self : AllocationQueue,
  budget : Int32,
) -> Plan raise PlanError {
  if budget < self.spent || budget > self.problem.budget {
    raise Invalid("nonmonotone allocation sweep")
  }
  while self.spent < budget {
    if self.heap.is_empty() {
      raise Invalid("quota heap exhausted")
    }
    let id = self.heap[0]
    let c = self.q[id]
    let h = self.problem.curves[id]
    self.hits += h[c + 1] - h[c]
    self.q[id] += 1
    self.spent += 1
    if c + 2 == h.length() {
      let last = self.heap[self.heap.length() - 1]
      ignore(self.heap.pop())
      if !self.heap.is_empty() {
        self.heap[0] = last
      }
    }
    self.sink(0)
  }
  { quotas: self.q.copy(), hits: self.hits, }
}

///|
pub struct SweepPolicy {
  quotas : Array[Int32]
  train_hits : Int64
  future_hits : Int64
  future_misses : Int64
  regret : Int64
}

///|
pub struct SweepRow {
  budget : Int32
  exact : SweepPolicy
  greedy : SweepPolicy
  equal : SweepPolicy
  hindsight : Int64
}

///|
pub struct Sweep {
  names : Array[String]
  training : Int32
  future : Int32
  rows : Array[SweepRow]
  wins : Int32
  losses : Int32
  ties : Int32
  worst_gap : Int64
  worst_budget : Int32
}

///|
/// Score a quota learned from training against curves derived from
/// independent cold-start test data. No validation lookup affects training.
fn sweep_policy(
  future : Problem,
  plan : Plan,
  n : Int32,
  best : Int64,
) -> SweepPolicy raise PlanError {
  let mut hits = 0L
  for i, c in plan.quotas {
    hits += future.curves[i][c]
  }
  if hits > best || hits > n.to_int64() {
    raise Invalid("holdout hit bound violated")
  }
  {
    quotas: plan.quotas,
    train_hits: plan.hits,
    future_hits: hits,
    future_misses: n.to_int64() - hits,
    regret: best - hits,
  }
}

///|
pub fn sweep(
  train : Array[Request],
  test_data : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  stride : Int32,
) -> Sweep raise PlanError {
  validate_split(train, test_data)
  if stride <= 0 {
    raise Invalid("stride must be positive")
  }
  let training = prepare(group(train, limits), limits, budget)
  let future = prepare(group(test_data, limits), limits, budget)
  let train_dp = training.compressed()
  let equal = AllocationQueue::new(training, false)
  let greedy = AllocationQueue::new(training, true)
  let mut b = equal.spent
  let steps = (budget - b) / stride + 1
  if steps > 100000 || steps.to_int64() * limits.length().to_int64() > 1000000L {
    raise Invalid("too many sweep entries; increase stride")
  }
  let oracle = future.compressed()
  let n = test_data.length()
  let mut wins = 0
  let mut losses = 0
  let mut ties = 0
  let mut worst_gap = -1L
  let mut worst_budget = b
  let rows : Array[SweepRow] = []
  while true {
    let a = train_dp.plan(b)
    let g = greedy.advance(b)
    let e = equal.advance(b)
    if a.hits < g.hits || a.hits < e.hits {
      raise Invalid("training optimum violated")
    }
    let best = oracle.scores[b]
    let exact = sweep_policy(future, a, n, best)
    let gp = sweep_policy(future, g, n, best)
    let ep = sweep_policy(future, e, n, best)
    if exact.future_hits > ep.future_hits {
      wins += 1
    } else if exact.future_hits < ep.future_hits {
      losses += 1
    } else {
      ties += 1
    }
    if exact.regret > worst_gap {
      worst_gap = exact.regret
      worst_budget = b
    }
    rows.push({ budget: b, exact, greedy: gp, equal: ep, hindsight: best, })
    if b == budget {
      break
    }
    b += stride.min(budget - b)
  }
  {
    names: limits.map(l => l.tenant),
    training: train.length(),
    future: n,
    rows,
    wins,
    losses,
    ties,
    worst_gap,
    worst_budget,
  }
}

///|
pub fn SweepPolicy::json(
  self : SweepPolicy,
  training : Int32,
  future : Int32,
) -> Json {
  {
    "quotas": counts_json(self.quotas),
    "training_hits": self.train_hits.to_double(),
    "training_rate": ratio(self.train_hits, training.to_int64()),
    "future_hits": self.future_hits.to_double(),
    "future_rate": ratio(self.future_hits, future.to_int64()),
    "future_misses": self.future_misses.to_double(),
    "hindsight_gap": self.regret.to_double(),
  }
}

///|
pub fn Sweep::json(self : Sweep) -> Json {
  let rows : Array[Json] = []
  for row in self.rows {
    rows.push({
      "budget": row.budget,
      "exact": row.exact.json(self.training, self.future),
      "greedy": row.greedy.json(self.training, self.future),
      "equal": row.equal.json(self.training, self.future),
      "hindsight_hits": row.hindsight.to_double(),
      "miss_reduction_vs_equal": ratio(
        row.exact.future_hits - row.equal.future_hits,
        row.equal.future_misses,
      ),
    })
  }
  {
    "tenants": Json::array(self.names.map(n => Json::string(n))),
    "training": self.training,
    "future": self.future,
    "rows": Json::array(rows),
    "wins": self.wins,
    "losses": self.losses,
    "ties": self.ties,
    "worst_gap": self.worst_gap.to_double(),
    "worst_budget": self.worst_budget,
  }
}

///|
pub fn Sweep::csv(self : Sweep) -> String {
  let out = StringBuilder()
  out.write_string(
    "budget,policy,training_requests,training_hits,future_requests,future_hits,future_misses,hindsight_hits,gap",
  )
  for name in self.names {
    out.write_string(",quota_\{name}")
  }
  for r in self.rows {
    for
      (label, plan) in [
        ("exact", r.exact),
        ("greedy", r.greedy),
        ("equal", r.equal),
      ] {
      out.write_string(
        "\n\{r.budget},\{label},\{self.training},\{plan.train_hits}",
      )
      out.write_string(
        ",\{self.future},\{plan.future_hits},\{plan.future_misses},\{r.hindsight},\{plan.regret}",
      )
      for q in plan.quotas {
        out.write_string(",\{q}")
      }
    }
  }
  out.to_string()
}

///|
test "allocation queues agree with scan and independent replay" {
  let limits = parse_limits("tenant,min,max\nA,1,6\nB,0,4\nC,2,5")
  let names = ["A", "B", "C"]
  let rows : Array[Request] = Array::makei(200, i => {
    time: i.to_int64(),
    tenant: names[i % 3],
    key: (i % 7).to_string(),
  })
  let a = rows[:120].to_owned()
  let b = rows[120:].to_owned()
  let r = sweep(a, b, limits, 15, 5)
  assert_eq(r.rows.map(row => row.budget), [3, 8, 13, 15])
  let left = group(a, limits)
  let right = group(b, limits)
  for row in r.rows {
    let p = prepare(left, limits, row.budget)
    assert_eq(row.greedy.quotas, p.baseline(greedy=true).quotas)
    assert_eq(row.equal.quotas, p.baseline(greedy=false).quotas)
    for policy in [row.greedy, row.equal, row.exact] {
      let mut score = 0L
      for i, c in policy.quotas {
        score += replay(right[i], c)
      }
      assert_eq(policy.future_hits, score)
    }
  }
}
