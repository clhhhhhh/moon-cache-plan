///|
/// Streaming LRU stack truncated at the largest capacity of interest.
/// A key outside that stack misses for every supported capacity.
/// Positions are periodically compacted; physical time is not stored.
pub struct StackMeter {
  capacity : Int32
  priv index : Map[String, Int32]
  priv tree : Array[Int32]
  priv keys : Array[String]
  priv distances : Array[Int64]
  priv mut tail : Int32
  priv mut count : Int64
  priv mut overflow : Int64
  priv mut rebuilds : Int64
}

///|
pub fn StackMeter::new(capacity : Int32) -> StackMeter raise PlanError {
  if capacity < 0 || capacity > 5000000 {
    raise Invalid("invalid streaming capacity")
  }
  {
    capacity,
    index: Map([]),
    tree: Array::make(2 * capacity + 1, 0),
    keys: Array::make(2 * capacity + 1, ""),
    distances: Array::make(capacity, 0L),
    tail: 0,
    count: 0L,
    overflow: 0L,
    rebuilds: 0L,
  }
}

///|
fn StackMeter::prefix(self : StackMeter, pos : Int32) -> Int32 {
  let mut i = pos
  let mut n = 0
  while i > 0 {
    n += self.tree[i]
    i -= i & -i
  }
  n
}

///|
/// Binary lifting finds the first occupied slot without walking stale keys.
fn StackMeter::oldest(self : StackMeter) -> Int32 {
  let mut step = 1
  while step * 2 <= self.tail {
    step *= 2
  }
  let mut pos = 0
  while step > 0 {
    let candidate = pos + step
    if candidate <= self.tail && self.tree[candidate] == 0 {
      pos = candidate
    }
    step = step / 2
  }
  pos + 1
}

///|
fn StackMeter::compact(self : StackMeter) -> Unit {
  let mut write = 0
  for read in 1..<(self.tail + 1) {
    let key = self.keys[read]
    if key != "" {
      write += 1
      self.index[key] = write
      self.keys[write] = key
    }
  }
  for i in (write + 1)..<(self.tail + 1) {
    self.keys[i] = ""
  }
  // The live prefix now contains only ones, so each Fenwick bucket
  // is the intersection of its range with [1,write].
  for i in 1..<self.tree.length() {
    let before = i - (i & -i)
    self.tree[i] = (i.min(write) - before).max(0)
  }
  self.tail = write
  self.rebuilds += 1L
}

///|
/// Returns None for both first references and distances >= capacity.
pub fn StackMeter::observe(
  self : StackMeter,
  key : String,
) -> Int32? raise PlanError {
  if key == "" {
    raise Invalid("empty key")
  }
  if self.count >= 9007199254740991L {
    raise Invalid("sample count exceeds exact JSON range")
  }
  self.count += 1L
  if self.capacity == 0 {
    self.overflow += 1L
    return None
  }
  if self.tail == self.keys.length() - 1 {
    self.compact()
  }
  let distance = match self.index.get(key) {
    Some(pos) => {
      let d = self.index.length() - self.prefix(pos)
      self.distances[d] += 1L
      self.keys[pos] = ""
      mark(self.tree, pos, -1)
      Some(d)
    }
    None => {
      self.overflow += 1L
      if self.index.length() == self.capacity {
        let old = self.oldest()
        self.index.remove(self.keys[old])
        self.keys[old] = ""
        mark(self.tree, old, -1)
      }
      None
    }
  }
  self.tail += 1
  self.index[key] = self.tail
  self.keys[self.tail] = key
  mark(self.tree, self.tail, 1)
  distance
}

///|
pub fn StackMeter::requests(self : StackMeter) -> Int64 {
  self.count
}

///|
pub fn StackMeter::misses_at_limit(self : StackMeter) -> Int64 {
  self.overflow
}

///|
pub fn StackMeter::compactions(self : StackMeter) -> Int64 {
  self.rebuilds
}

///|
pub fn StackMeter::resident(self : StackMeter) -> Int32 {
  self.index.length()
}

///|
pub fn StackMeter::curve(self : StackMeter) -> Array[Int64] {
  let result = [0L]
  for i, n in self.distances {
    result.push(result[i] + n)
  }
  result
}

///|
/// Keep the resident set, reset only counters for a warm measurement window.
pub fn StackMeter::begin_measurement(self : StackMeter) -> Unit {
  self.count = 0L
  self.rebuilds = 0L
  self.overflow = 0L
  for i in 0..<self.capacity {
    self.distances[i] = 0L
  }
}

///|
/// Return a copy in least-to-most recent order for a future warm start.
pub fn StackMeter::snapshot(self : StackMeter) -> Array[String] {
  let out = []
  for i in 1..<(self.tail + 1) {
    if self.keys[i] != "" {
      out.push(self.keys[i])
    }
  }
  out
}

///|
pub fn StackMeter::restore(
  capacity : Int32,
  keys : Array[String],
) -> StackMeter raise PlanError {
  if keys.length() > capacity {
    raise Invalid("snapshot exceeds capacity")
  }
  let m = StackMeter::new(capacity)
  for key in keys {
    if m.index.contains(key) {
      raise Invalid("duplicate snapshot key")
    }
    ignore(m.observe(key))
  }
  m.begin_measurement()
  m
}

///|
pub struct StreamPlanner {
  priv limits : Array[Limit]
  priv meters : Array[StackMeter]
  priv ids : Map[String, Int32]
  budget : Int32
  priv mut time : Int64
  priv mut count : Int64
}

///|
pub fn StreamPlanner::new(
  limits : Array[Limit],
  budget : Int32,
) -> StreamPlanner raise PlanError {
  validate_limits(limits, budget)
  if limits.length().to_int64() * (budget.to_int64() + 1L) > 5000000L {
    raise Invalid("streaming state limit")
  }
  let ids : Map[String, Int32] = Map([])
  let meters = []
  for i, l in limits {
    ids[l.tenant] = i
    meters.push(StackMeter::new(l.upper.min(budget)))
  }
  { limits: limits.copy(), budget, meters, ids, time: 0L, count: 0L, }
}

///|
pub fn StreamPlanner::add(
  self : StreamPlanner,
  r : Request,
) -> Unit raise PlanError {
  if r.time < self.time {
    raise Invalid("stream time decreased")
  }
  guard self.ids.get(r.tenant) is Some(id) else {
    raise Invalid("unknown tenant " + r.tenant)
  }
  if self.count >= 9007199254740991L {
    raise Invalid("stream too long")
  }
  ignore(self.meters[id].observe(r.key))
  self.count += 1L
  self.time = r.time
}

///|
pub fn StreamPlanner::problem(self : StreamPlanner) -> Problem {
  {
    limits: self.limits.copy(),
    curves: self.meters.map(m => m.curve()),
    budget: self.budget,
  }
}

///|
pub fn StreamPlanner::begin_measurement(self : StreamPlanner) -> Unit {
  for meter in self.meters {
    meter.begin_measurement()
  }
  self.count = 0L
}

///|
pub fn StreamPlanner::json(self : StreamPlanner) -> Json raise PlanError {
  let p = self.problem()
  let plan = p.compressed().plan(self.budget)
  let tenants : Array[Json] = []
  for i, m in self.meters {
    let q = plan.quotas[i]
    let hits = p.curves[i][q]
    tenants.push({
      "tenant": self.limits[i].tenant,
      "requests": m.requests().to_double(),
      "blocks": q,
      "hits": hits.to_double(),
      "rate": ratio(hits, m.requests()),
      "misses_at_limit": m.misses_at_limit().to_double(),
      "compactions": m.compactions().to_double(),
      "resident": m.resident(),
    })
  }
  {
    "tenants": Json::array(tenants),
    "budget": self.budget,
    "requests": self.count.to_double(),
    "hits": plan.hits.to_double(),
    "rate": ratio(plan.hits, self.count),
    "quotas": counts_json(plan.quotas),
  }
}

///|
test "streaming stack matches unbounded distances after repeated compaction" {
  for cap in 0..<33 {
    let m = StackMeter::new(cap)
    let keys = Array::makei(1024, i => {
      ((i * i + 19 * i + i / 7) % 53).to_string()
    })
    for key in keys {
      ignore(m.observe(key))
    }
    assert_eq(m.curve(), curve(profile(keys), cap))
    assert_eq(m.requests() - m.misses_at_limit(), replay_fast(keys, cap))
    let other = StackMeter::restore(cap, m.snapshot())
    m.begin_measurement()
    for key in keys {
      assert_eq(m.observe(key), other.observe(key))
    }
    assert_eq(m.curve(), other.curve())
  }
}
