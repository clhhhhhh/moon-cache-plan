///|
/// Integer units per miss, supplied by the caller. The budget is an
/// upper bound here; the remaining APIs require exact budget usage.
pub struct CostModel {
  priv problem : Problem
  priv weighted : Problem
  priv frontier : Frontier
  priv traffic : Array[Int32]
  priv prices : Array[Int32]
  priv base_cost : Int64
  minimum : Int32
  maximum : Int32
}

///|
pub struct CostItem {
  name : String
  quota : Int32
  hits : Int64
  requests : Int32
  price : Int32
  miss_cost : Int64
  block_cost : Int64
}

///|
pub struct CostReport {
  selected : Int32
  unused : Int32
  block_price : Int32
  miss_cost : Int64
  block_cost : Int64
  total : Int64
  hits : Int64
  items : Array[CostItem]
  equal_cost : Int64
  hit_optimal_cost : Int64
  lower_price : Int64
  upper_price : Int64?
}

///|
pub fn cost_model(
  trace : Array[Request],
  limits : Array[Limit],
  maximum : Int32,
  prices : Array[Int32],
) -> CostModel raise PlanError {
  if prices.length() != limits.length() {
    raise Invalid("one miss price per tenant required")
  }
  let groups = group(trace, limits)
  let p = prepare(groups, limits, maximum)
  let curves = []
  let mut minimum = 0
  let mut base_cost = 0L
  for i, price in prices {
    if price < 0 {
      raise Invalid("negative miss price")
    }
    let rate = price.to_int64()
    let amount = groups[i].length().to_int64() * rate
    if amount > 9007199254740991L - base_cost {
      raise Invalid("miss cost exceeds exact JSON range")
    }
    base_cost += amount
    minimum += limits[i].lower
    curves.push(p.curves[i].map(h => h * rate))
  }
  let weighted : Problem = { ..p, curves, }
  let frontier = weighted.compressed()
  {
    problem: p,
    weighted,
    frontier,
    traffic: groups.map(g => g.length()),
    prices: prices.copy(),
    base_cost,
    minimum,
    maximum,
  }
}

///|
/// Integer block prices that preserve a selected optimum. At equality
/// the smaller budget wins, hence the upper price uses strict inequality.
pub fn CostModel::price_range(
  self : CostModel,
  budget : Int32,
) -> (Int64, Int64?)? raise PlanError {
  if budget < self.minimum || budget > self.maximum {
    raise Invalid("budget outside model")
  }
  let values = self.frontier.scores
  let mut lower = 0L
  let mut upper : Int64? = None
  for b in self.minimum..<budget {
    let gain = values[budget] - values[b]
    if gain <= 0L {
      return None
    }
    let bound = (gain - 1L) / (budget - b).to_int64()
    upper = Some(
      match upper {
        None => bound
        Some(u) => u.min(bound)
      },
    )
  }
  for b in (budget + 1)..<(self.maximum + 1) {
    let extra = (b - budget).to_int64()
    let gain = values[b] - values[budget]
    lower = lower.max((gain + extra - 1L) / extra)
  }
  if upper is Some(u) && lower > u {
    return None
  }
  Some((lower, upper))
}

///|
/// Compare exact objective values at all feasible capacities. Local
/// marginal returns need not decrease, so stopping on a loss is unsound.
pub fn CostModel::choose(
  self : CostModel,
  block_price : Int32,
) -> CostReport raise PlanError {
  if block_price < 0 {
    raise Invalid("negative block price")
  }
  let price = block_price.to_int64()
  if price * self.maximum.to_int64() > 9007199254740991L - self.base_cost {
    raise Invalid("combined cost exceeds exact JSON range")
  }
  let mut selected = self.minimum
  let mut total = 9223372036854775807L
  for b in self.minimum..<(self.maximum + 1) {
    let cost = self.base_cost - self.frontier.scores[b] + price * b.to_int64()
    if cost < total {
      selected = b
      total = cost
    }
  }
  let plan = self.frontier.plan(selected)
  let items : Array[CostItem] = []
  let mut hits = 0L
  let mut miss_cost = 0L
  let mut block_cost = 0L
  for i, q in plan.quotas {
    let n = self.traffic[i]
    let h = self.problem.curves[i][q]
    let misses = n.to_int64() - h
    let rate = self.prices[i]
    let mc = misses * rate.to_int64()
    let bc = price * q.to_int64()
    hits += h
    miss_cost += mc
    block_cost += bc
    items.push({
      name: self.problem.limits[i].tenant,
      quota: q,
      hits: h,
      requests: n,
      price: rate,
      miss_cost: mc,
      block_cost: bc,
    })
  }
  if total != miss_cost + block_cost {
    raise Invalid("cost decomposition failed")
  }
  let equal = AllocationQueue::new(self.problem, false).advance(selected)
  let best_hits = self.problem.compressed().plan(selected)
  let mut equal_cost = self.base_cost + block_cost
  let mut hit_optimal_cost = equal_cost
  for i, row in self.weighted.curves {
    equal_cost -= row[equal.quotas[i]]
    hit_optimal_cost -= row[best_hits.quotas[i]]
  }
  guard self.price_range(selected) is Some((lower_price, upper_price)) else {
    raise Invalid("empty price interval")
  }
  if price < lower_price || (upper_price is Some(ceiling) && price > ceiling) {
    raise Invalid("selected price does not support optimum")
  }
  {
    selected,
    unused: self.maximum - selected,
    block_price,
    miss_cost,
    block_cost,
    total,
    hits,
    items,
    equal_cost,
    hit_optimal_cost,
    lower_price,
    upper_price,
  }
}

///|
pub fn CostItem::json(self : CostItem) -> Json {
  {
    "tenant": self.name,
    "quota": self.quota,
    "hits": self.hits.to_double(),
    "requests": self.requests,
    "miss_price": self.price,
    "miss_cost": self.miss_cost.to_double(),
    "block_cost": self.block_cost.to_double(),
    "total": (self.miss_cost + self.block_cost).to_double(),
  }
}

///|
pub fn CostReport::json(self : CostReport) -> Json {
  {
    "selected_blocks": self.selected,
    "unused_blocks": self.unused,
    "block_price": self.block_price,
    "miss_cost": self.miss_cost.to_double(),
    "block_cost": self.block_cost.to_double(),
    "total": self.total.to_double(),
    "hits": self.hits.to_double(),
    "equal_at_same_budget": self.equal_cost.to_double(),
    "max_hits_at_same_budget": self.hit_optimal_cost.to_double(),
    "price_floor": self.lower_price.to_double(),
    "price_ceiling": optional_hits(self.upper_price),
    "tenants": Json::array(self.items.map(i => i.json())),
  }
}

///|
pub fn CostReport::csv(self : CostReport) -> String {
  let out = StringBuilder()
  out.write_string(
    "tenant,quota,requests,hits,misses,price_per_miss,price_per_block,miss_cost,block_cost,total",
  )
  for i in self.items {
    let misses = i.requests.to_int64() - i.hits
    out.write_string("\n\{i.name},\{i.quota},\{i.requests},\{i.hits},\{misses}")
    out.write_string(
      ",\{i.price},\{self.block_price},\{i.miss_cost},\{i.block_cost},\{i.miss_cost+i.block_cost}",
    )
  }
  out.to_string()
}

///|
test "weighted costs and price intervals agree with enumeration" {
  let l = parse_limits("tenant,min,max\nA,0,3\nB,0,3")
  let data = parse_trace(
    "time,tenant,key\n0,A,x\n1,A,y\n2,A,x\n3,A,y\n4,B,y\n5,B,y",
  )
  let m = cost_model(data, l, 4, [3, 12])
  for price in 0..<17 {
    let r = m.choose(price)
    let mut cheapest = 9999L
    let mut size = 10
    for a in 0..<4 {
      for b in 0..<4 {
        if a + b > 4 {
          continue
        }
        let h = replay(["x", "y", "x", "y"], a)
        let k = replay(["y", "y"], b)
        let cost = (4L - h) * 3L + (2L - k) * 12L + ((a + b) * price).to_int64()
        if cost < cheapest || (cost == cheapest && a + b < size) {
          cheapest = cost
          size = a + b
        }
      }
    }
    assert_eq(r.selected, size)
    assert_eq(r.total, cheapest)
  }
  assert_eq(m.choose(3).selected, 1)
  assert_eq(m.choose(12).selected, 0)
}
