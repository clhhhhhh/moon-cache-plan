///|
pub fn rolling(
  trace : Array[Request],
  limits : Array[Limit],
  budget : Int32,
  history : Int64,
  horizon : Int64,
) -> Array[Json] raise PlanError {
  validate_limits(limits, budget)
  let out : Array[Json] = []
  for span in time_windows(trace, history, horizon) {
    let report = compare(
      trace[span.left:span.mid].to_owned(),
      trace[span.mid:span.right].to_owned(),
      limits,
      budget,
    )
    out.push({
      "start": span.start.to_string(),
      "cut": span.cut.to_string(),
      "end": span.stop.to_string(),
      "report": report,
    })
  }
  out
}

///|
pub struct TimeWindow {
  start : Int64
  cut : Int64
  stop : Int64
  left : Int32
  mid : Int32
  right : Int32
}

///|
pub fn time_windows(
  trace : Array[Request],
  history : Int64,
  horizon : Int64,
) -> Array[TimeWindow] raise PlanError {
  if history <= 0L || horizon <= 0L || trace.is_empty() {
    raise Invalid("empty or invalid window")
  }
  let mut left = 0
  let mut mid = 0
  let mut end = 0
  let mut start = trace[0].time
  let mut cut = start + history
  let out : Array[TimeWindow] = []
  if cut < start {
    raise Invalid("window overflow")
  }
  for i, r in trace {
    if r.time < 0L || (i > 0 && trace[i - 1].time > r.time) {
      raise Invalid("invalid timestamp")
    }
  }
  while cut <= trace[trace.length() - 1].time {
    let stop = cut + horizon
    if stop <= cut {
      raise Invalid("window overflow")
    }
    while left < trace.length() && trace[left].time < start {
      left += 1
    }
    while mid < trace.length() && trace[mid].time < cut {
      mid += 1
    }
    while end < trace.length() && trace[end].time < stop {
      end += 1
    }
    if mid == end {
      let skip = (trace[mid].time - cut) / horizon * horizon
      cut += skip
      start += skip
      continue
    }
    if left < mid {
      out.push({ start, cut, stop, left, mid, right: end, })
    }
    cut = stop
    start += horizon
  }
  out
}

///|
test "time gaps" {
  let rows = parse_trace(
    "time,tenant,key\n0,A,x\n1,A,x\n1000000,A,y\n1000001,A,z",
  )
  assert_eq(
    rolling(rows, [{ tenant: "A", lower: 0, upper: 2, }], 1, 1L, 1L).length(),
    2,
  )
}
