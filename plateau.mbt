///|
/// Each constant interval of a tenant curve contributes one sliding
/// maximum over the previous row. Equal scores favor the newest index,
/// which means fewer blocks assigned to the current tenant.
fn extend_plateau(
  previous : Array[Int64],
  current : Array[Int64],
  choice : Array[Int32],
  queue : Array[Int32],
  low : Int32,
  high : Int32,
  gain : Int64,
  prev_low : Int32,
  prev_high : Int32,
) -> Unit {
  let mut head = 0
  let mut tail = 0
  let last = (prev_high + high).min(previous.length() - 1)
  for b in (prev_low + low)..<(last + 1) {
    while head < tail && queue[head] < b - high {
      head += 1
    }
    let entering = b - low
    if entering <= prev_high {
      while head < tail && previous[queue[tail - 1]] <= previous[entering] {
        tail -= 1
      }
      queue[tail] = entering
      tail += 1
    }
    if head < tail {
      let k = queue[head]
      let value = previous[k] + gain
      if value > current[b] {
        current[b] = value
        choice[b] = b - k
      }
    }
  }
}

///|
/// Compute the exact frontier using constant-gain intervals. Memory is
/// bounded by the same state cap as prepare. Scores use Int64 throughout.
pub fn Problem::compressed(self : Problem) -> Frontier raise PlanError {
  let size = self.budget + 1
  let mut prev = Array::make(size, -1L)
  let queue = Array::make(size, 0)
  let choices = []
  let mut total = 0L
  let mut prev_low = 0
  let mut prev_high = 0
  prev[0] = 0L
  for i, l in self.limits {
    let curve = self.curves[i]
    let next = Array::make(size, -1L)
    let row = Array::make(size, -1)
    let mut c = l.lower
    let limit = l.upper.min(self.budget - prev_low)
    while c <= limit {
      let start = c
      let gain = curve[start]
      c += 1
      while c <= limit && curve[c] == gain {
        c += 1
      }
      let stop = c - 1
      let last = (prev_high + stop).min(self.budget)
      total += (last - prev_low - start + 1).to_int64()
      if total > 50000000L {
        raise Invalid("compressed transition limit")
      }
      extend_plateau(
        prev, next, row, queue, start, stop, gain, prev_low, prev_high,
      )
    }
    choices.push(row)
    prev_low += l.lower
    prev_high = (prev_high + limit).min(self.budget)
    prev = next
  }
  { scores: prev, choices, }
}

///|
test "flat frontier avoids quadratic transition bound" {
  let p = prepare(
    [["a", "a"], ["b", "b"]],
    [
      { tenant: "a", lower: 0, upper: 20000, },
      { tenant: "b", lower: 0, upper: 20000, },
    ],
    20000,
  )
  let f = p.compressed()
  assert_eq(f.plan(20000).quotas, [19999, 1])
  assert_eq(f.scores[20000], 2L)
}

///|
test "compressed tie resolution across all reachable budgets" {
  for seed in 1..<51 {
    let seq = Array::makei(4, j => {
      Array::makei(60, i => {
        ((seed * i * i + j * i + seed) % (j + 8)).to_string()
      })
    })
    let limits : Array[Limit] = Array::makei(4, i => {
      tenant: i.to_string(),
      lower: i,
      upper: i + 10,
    })
    let p = prepare(seq, limits, 30)
    let fast = p.compressed()
    let slow = p.solve()
    assert_eq(fast.scores, slow.scores)
    for b in 6..<31 {
      assert_eq(fast.plan(b).quotas, slow.plan(b).quotas)
    }
  }
}
