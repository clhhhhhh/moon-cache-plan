///|
pub fn curve(p : Profile, cap : Int32) -> Array[Int64] raise PlanError {
  if cap < 0 || cap > 5000000 {
    raise Invalid("capacity limit")
  }
  let out = [0L]
  for i in 0..<cap {
    out.push(out[i] + (if i < p.hist.length() { p.hist[i] } else { 0L }))
  }
  out
}

///|
test "5465 LRU checks" {
  let alphabet = ["x", "y", "z"]
  let mut cases = 1
  for n in 0..<7 {
    for seed in 0..<cases {
      let mut x = seed
      let keys = []
      for _ in 0..<n {
        keys.push(alphabet[x % 3])
        x = x / 3
      }
      let h = curve(profile(keys), 4)
      for c in 0..<5 {
        assert_eq(h[c], replay(keys, c))
      }
    }
    cases *= 3
  }
}
