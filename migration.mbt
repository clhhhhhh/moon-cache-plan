///|
/// Optional limits on migration between two allocations with the same budget.
/// Moving a block means its old owner relinquishes it, counted once.
pub struct MigrationPoint {
  limit : Int32
  moved : Int32
  hits : Int64
  quotas : Array[Int32]
}

///|
pub struct MigrationReport {
  before : Plan
  unconstrained : Plan
  after : Plan
  moved : Int32
  limit : Int32
  points : Array[MigrationPoint]
  transfers : Array[Transfer]
}

///|
priv struct MigrationTable {
  width : Int32
  stride : Int32
  parents : Array[Array[Int32]]
  scores : Array[Int64]
}

///|
fn steps_out(old : Int32, next : Int32) -> Int32 {
  (old - next).max(0)
}

///|
/// State (b,m) records the best hit count at exact spent budget and
/// exact outgoing movement. Never overwrite a predecessor in this pass.
fn Problem::move_table(
  self : Problem,
  old : Plan,
  limit : Int32,
) -> MigrationTable raise PlanError {
  let stride = limit + 1
  let width = self.budget + 1
  let cells = width.to_int64() * stride.to_int64()
  if cells * self.limits.length().to_int64() > 5000000L {
    raise Invalid("migration state limit")
  }
  let mut prev = Array::make(cells.to_int(), -1L)
  prev[0] = 0L
  let parents = []
  let mut work = 0L
  let mut lower = 0
  let mut upper = 0
  let mut remaining_min = 0
  let mut remaining_max = 0
  for l in self.limits {
    remaining_min += l.lower
    remaining_max += l.upper.min(self.budget)
  }
  for i, l in self.limits {
    remaining_min -= l.lower
    remaining_max -= l.upper.min(self.budget)
    let next = Array::make(cells.to_int(), -1L)
    let choices = Array::make(cells.to_int(), -1)
    // A tenant cannot gain more than the total number of donated blocks.
    let lo = l.lower.max(old.quotas[i] - limit)
    let hi = l.upper.min(old.quotas[i] + limit).min(self.budget)
    let first = (lower + lo).max(self.budget - remaining_max)
    let last = (upper + hi).min(self.budget - remaining_min)
    for spent in first..<(last + 1) {
      let from = lo.max(spent - upper)
      let to = hi.min(spent - lower)
      for c in from..<(to + 1) {
        let exported = steps_out(old.quotas[i], c)
        let row = (spent - c) * stride
        let dest = spent * stride + exported
        let reward = self.curves[i][c]
        work += (stride - exported).to_int64()
        if work > 50000000L {
          raise Invalid("migration transition limit")
        }
        for m in 0..<(stride - exported) {
          let prior = prev[row + m]
          if prior < 0L {
            continue
          }
          let value = prior + reward
          if value > next[dest + m] {
            next[dest + m] = value
            choices[dest + m] = c
          }
        }
      }
    }
    parents.push(choices)
    lower = first
    upper = last
    prev = next
  }
  { width, stride, parents, scores: prev, }
}

///|
fn MigrationTable::recover(
  self : MigrationTable,
  old : Plan,
  moved : Int32,
) -> Plan raise PlanError {
  let mut spent = self.width - 1
  let mut remaining = moved
  let score = self.scores[spent * self.stride + moved]
  if score < 0L {
    raise Invalid("unreachable migration state")
  }
  let q = Array::make(self.parents.length(), 0)
  for i = q.length() - 1; i >= 0; i = i - 1 {
    let c = self.parents[i][spent * self.stride + remaining]
    if c < 0 || c > spent {
      raise Invalid("invalid migration predecessor")
    }
    q[i] = c
    spent -= c
    remaining -= steps_out(old.quotas[i], c)
    if remaining < 0 {
      raise Invalid("inconsistent migration predecessor")
    }
  }
  if spent != 0 || remaining != 0 {
    raise Invalid("incomplete migration path")
  }
  { quotas: q, hits: score, }
}

///|
/// Route donors to receivers once in tenant order. Changes telescope
/// exactly along this schedule, even on non-concave curves.
pub fn Problem::schedule(
  self : Problem,
  source : Array[Int32],
  dest : Array[Int32],
) -> Array[Transfer] raise PlanError {
  let start = self.score(source)
  let target = self.score(dest)
  let q = source.copy()
  let transfers : Array[Transfer] = []
  let mut receiver = 0
  let mut score = start.hits
  for i in 0..<q.length() {
    while q[i] > dest[i] {
      while receiver < q.length() && q[receiver] >= dest[receiver] {
        receiver += 1
      }
      if receiver == q.length() {
        raise Invalid("no receiver")
      }
      let k = (q[i] - dest[i]).min(dest[receiver] - q[receiver])
      let loss = self.curves[i][q[i]] - self.curves[i][q[i] - k]
      let gain = self.curves[receiver][q[receiver] + k] -
        self.curves[receiver][q[receiver]]
      transfers.push({
        donor: self.limits[i].tenant,
        receiver: self.limits[receiver].tenant,
        blocks: k,
        loss,
        gain,
      })
      q[i] -= k
      q[receiver] += k
      score += gain - loss
    }
  }
  if score != target.hits || q != dest {
    raise Invalid("schedule failed verification")
  }
  transfers
}

///|
/// Optimize total hits first, then minimize moves, then prefer smaller
/// quotas in reverse tenant order. Return only strict improvements.
pub fn Problem::migrate(
  self : Problem,
  old : Array[Int32],
  limit : Int32,
) -> MigrationReport raise PlanError {
  if limit < 0 || limit > self.budget {
    raise Invalid("invalid migration limit")
  }
  let before = self.score(old)
  let unconstrained = self.compressed().plan(self.budget)
  let table = self.move_table(before, limit)
  let points : Array[MigrationPoint] = []
  let mut after = before
  let mut moved = 0
  for k in 0..<(limit + 1) {
    let score = table.scores[self.budget * table.stride + k]
    if k == 0 || score > after.hits {
      let candidate = table.recover(before, k)
      let (actual, _) = movement(old, candidate.quotas)
      if actual != k || self.score(candidate.quotas).hits != score {
        raise Invalid("migration verification failed")
      }
      after = candidate
      moved = k
      points.push({
        limit: k,
        moved: k,
        hits: score,
        quotas: candidate.quotas.copy(),
      })
    }
  }
  let transfers = self.schedule(old, after.quotas)
  { before, after, unconstrained, moved, limit, points, transfers, }
}

///|
pub fn MigrationPoint::json(self : MigrationPoint) -> Json {
  {
    "limit": self.limit,
    "moved": self.moved,
    "hits": self.hits.to_double(),
    "quotas": counts_json(self.quotas),
  }
}

///|
pub fn MigrationReport::json(self : MigrationReport) -> Json {
  {
    "previous": counts_json(self.before.quotas),
    "previous_hits": self.before.hits.to_double(),
    "new": counts_json(self.after.quotas),
    "new_hits": self.after.hits.to_double(),
    "gain": (self.after.hits - self.before.hits).to_double(),
    "unconstrained_hits": self.unconstrained.hits.to_double(),
    "gap": (self.unconstrained.hits - self.after.hits).to_double(),
    "limit": self.limit,
    "moved": self.moved,
    "breakpoints": Json::array(self.points.map(p => p.json())),
    "schedule": Json::array(self.transfers.map(t => t.json())),
  }
}

///|
test "bounded migration versus exhaustive alternatives" {
  let limits : Array[Limit] = [
    { tenant: "A", lower: 1, upper: 5, },
    { tenant: "B", lower: 0, upper: 6, },
    { tenant: "C", lower: 1, upper: 5, },
  ]
  for seed in 0..<12 {
    let groups = Array::makei(3, j => {
      Array::makei(32, i => ((i * i + seed * i + j) % (3 + j)).to_string())
    })
    let p = prepare(groups, limits, 7)
    for old in [[1, 5, 1], [2, 2, 3], [5, 0, 2]] {
      for limit in 0..<8 {
        let report = p.migrate(old, limit)
        let mut best = -1L
        let mut moved = 8
        for a in 1..<6 {
          for b in 0..<7 {
            let c = 7 - a - b
            if c < 1 || c > 5 {
              continue
            }
            let q = [a, b, c]
            let (cost, _) = movement(old, q)
            let gain = p.score(q).hits
            if cost <= limit && (gain > best || (gain == best && cost < moved)) {
              best = gain
              moved = cost
            }
          }
        }
        assert_eq(report.after.hits, best)
        assert_eq(report.moved, moved)
      }
    }
  }
}
