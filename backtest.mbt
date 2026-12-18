///|
pub struct Trial {
  span : TimeWindow
  training : Int32
  requests : Int32
  exact : Array[Int32]
  equal : Array[Int32]
  greedy : Array[Int32]
  moved : Int32
  exact_hits : Int64
  equal_hits : Int64
  greedy_hits : Int64
  per_tenant : Array[Int64]
  traffic : Array[Int32]
}

///|
pub struct Backtest {
  trials : Array[Trial]
  names : Array[String]
  requests : Int64
  exact_hits : Int64
  equal_hits : Int64
  greedy_hits : Int64
  moved : Int64
  wins : Int32
  losses : Int32
  ties : Int32
}

///|
fn ratio(a : Int64, b : Int64) -> Json {
  if b == 0L {
    Json::null()
  } else {
    Json::number(a.to_double() / b.to_double())
  }
}

///|
fn counts_json(a : Array[Int32]) -> Json {
  Json::array(a.map(x => Json::number(x.to_double())))
}

///|
pub fn Trial::json(self : Trial) -> Json {
  {
    "start": self.span.start.to_string(),
    "cut": self.span.cut.to_string(),
    "end": self.span.stop.to_string(),
    "training": self.training,
    "requests": self.requests,
    "exact": counts_json(self.exact),
    "equal": counts_json(self.equal),
    "greedy": counts_json(self.greedy),
    "moved": self.moved,
    "exact_hits": self.exact_hits.to_int(),
    "equal_hits": self.equal_hits.to_int(),
    "greedy_hits": self.greedy_hits.to_int(),
    "tenant_hits": counts_json(self.per_tenant.map(v => v.to_int())),
    "tenant_requests": counts_json(self.traffic),
  }
}

///|
pub fn Backtest::json(self : Backtest) -> Json {
  let totals : Array[Json] = []
  for i, name in self.names {
    let mut hits = 0L
    let mut traffic = 0L
    let mut high = 0
    let mut low = 2147483647
    let mut changes = 0
    let mut before = -1
    for t in self.trials {
      hits += t.per_tenant[i]
      traffic += t.traffic[i].to_int64()
      high = high.max(t.exact[i])
      low = low.min(t.exact[i])
      if before >= 0 && before != t.exact[i] {
        changes += 1
      }
      before = t.exact[i]
    }
    totals.push({
      "name": name,
      "hits": hits.to_int(),
      "requests": traffic.to_int(),
      "rate": ratio(hits, traffic),
      "min_blocks": low,
      "max_blocks": high,
      "quota_changes": changes,
    })
  }
  {
    "windows": Json::array(self.trials.map(t => t.json())),
    "tenants": Json::array(totals),
    "requests": self.requests.to_int(),
    "exact_rate": ratio(self.exact_hits, self.requests),
    "equal_rate": ratio(self.equal_hits, self.requests),
    "greedy_rate": ratio(self.greedy_hits, self.requests),
    "miss_reduction_vs_equal": ratio(
      self.exact_hits - self.equal_hits,
      self.requests - self.equal_hits,
    ),
    "wins_vs_equal": self.wins,
    "losses_vs_equal": self.losses,
    "ties_vs_equal": self.ties,
    "blocks_moved": self.moved.to_double(),
  }
}

///|
pub fn Backtest::csv(self : Backtest) -> String {
  let s = StringBuilder()
  s.write_string(
    "start,cut,end,training,requests,exact_hits,equal_hits,greedy_hits,moved",
  )
  for name in self.names {
    s.write_string(",blocks_\{name},requests_\{name},hits_\{name}")
  }
  for t in self.trials {
    s.write_string(
      "\n\{t.span.start},\{t.span.cut},\{t.span.stop},\{t.training},\{t.requests}",
    )
    s.write_string(
      ",\{t.exact_hits},\{t.equal_hits},\{t.greedy_hits},\{t.moved}",
    )
    for i, q in t.exact {
      s.write_string(",\{q},\{t.traffic[i]},\{t.per_tenant[i]}")
    }
  }
  s.to_string()
}

///|
/// Evaluate all policies on the same disjoint validation windows.
/// Repeated quotas reuse the same simulation within each tenant and window.
pub fn backtest(
  trace : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  history : Int64,
  horizon : Int64,
) -> Backtest raise PlanError {
  validate_limits(limits, budget)
  let spans = time_windows(trace, history, horizon)
  if spans.is_empty() {
    raise Invalid("no nonempty train and holdout pairs")
  }
  if spans.length().to_int64() * limits.length().to_int64() > 1000000L {
    raise Invalid("too many tenant windows")
  }
  let trials : Array[Trial] = []
  let mut requests = 0L
  let mut exact_hits = 0L
  let mut equal_hits = 0L
  let mut greedy_hits = 0L
  let mut moved = 0L
  let mut wins = 0
  let mut losses = 0
  let mut ties = 0
  for span in spans {
    let train = group(trace[span.left:span.mid].to_owned(), limits)
    let p = prepare(train, limits, budget)
    let exact = p.compressed().plan(budget).quotas
    let equal = p.baseline(greedy=false).quotas
    let greedy = p.baseline(greedy=true).quotas
    let future = group(trace[span.mid:span.right].to_owned(), limits)
    let actual = []
    let mut a = 0L
    let mut b = 0L
    let mut c = 0L
    for i, keys in future {
      let x = replay_fast(keys, exact[i])
      let y = if equal[i] == exact[i] { x } else { replay_fast(keys, equal[i]) }
      let z = if greedy[i] == exact[i] {
        x
      } else if greedy[i] == equal[i] {
        y
      } else {
        replay_fast(keys, greedy[i])
      }
      actual.push(x)
      a += x
      b += y
      c += z
    }
    let churn = if trials.is_empty() {
      0
    } else {
      let (removed, _) = movement(trials[trials.length() - 1].exact, exact)
      removed
    }
    let n = span.right - span.mid
    trials.push({
      span,
      training: span.mid - span.left,
      requests: n,
      exact,
      equal,
      greedy,
      moved: churn,
      exact_hits: a,
      equal_hits: b,
      greedy_hits: c,
      per_tenant: actual,
      traffic: future.map(x => x.length()),
    })
    moved += churn.to_int64()
    requests += n.to_int64()
    exact_hits += a
    equal_hits += b
    greedy_hits += c
    if a > b {
      wins += 1
    } else if a < b {
      losses += 1
    } else {
      ties += 1
    }
  }
  {
    trials,
    names: limits.map(l => l.tenant),
    requests,
    exact_hits,
    equal_hits,
    greedy_hits,
    moved,
    wins,
    losses,
    ties,
  }
}

///|
test "weighted rolling hit rate with uneven volume" {
  let rows = parse_trace("time,tenant,key\n0,A,x\n1,A,x\n1,A,x\n1,A,x\n2,A,x")
  let report = backtest(rows, [{ tenant: "A", lower: 0, upper: 1, }], 1, 1L, 1L)
  assert_eq(report.requests, 4L)
  assert_eq(report.exact_hits, 2L)
  assert_eq(report.ties, 2)
  assert_eq(report.moved, 0L)
}
