///|
extern "js" fn now() -> Double =
  #| () => performance.now()

///|
fn main raise {
  println(
    "requests,tenants,budget,run,parse_ms,profile_ms,solve_ms,replay_ms,hits",
  )
  for
    (n, t, b) in [
      (10000, 4, 64),
      (100000, 4, 64),
      (1000000, 4, 64),
      (10000, 2, 16),
      (10000, 2, 64),
      (10000, 2, 256),
      (10000, 8, 16),
      (10000, 8, 64),
      (10000, 8, 256),
      (10000, 32, 16),
      (10000, 32, 64),
      (10000, 32, 256),
    ] {
    let limits : Array[@p.Limit] = Array::makei(t, i => {
      tenant: (100 + i).to_string(),
      lower: 0,
      upper: b,
    })
    let text = StringBuilder()
    text.write_string("time,tenant,key")
    for i in 0..<n {
      let id = i % t
      let key = i / t % (8 + id * 3)
      text.write_string("\n\{i},\{100+id},\{key}")
    }
    let data = text.to_string()
    for run in 0..<6 {
      let a = now()
      let keys = @p.group(@p.parse_trace(data), limits)
      let b1 = now()
      let p = @p.prepare(keys, limits, b)
      let c = now()
      let plan = p.solve().plan(b)
      let d = now()
      let mut actual = 0L
      for i, q in plan.quotas {
        actual += @p.replay_fast(keys[i], q)
      }
      let end = now()
      assert_eq(actual, plan.hits)
      if run > 0 {
        println(
          "\{n},\{t},\{b},\{run},\{b1-a},\{c-b1},\{d-c},\{end-d},\{actual}",
        )
      }
    }
  }
}
