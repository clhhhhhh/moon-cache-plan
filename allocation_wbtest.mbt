///|
test "compare with all feasible quotas" {
  for seed in [7, 42, 2026] {
    let mut state = seed
    fn draw(bound : Int32) -> Int32 {
      state = (state * 25173 + 13849) & 65535
      state % bound
    }
    for _ in 0..<100 {
      let t = 1 + draw(4)
      let groups = Array::makei(t, _ => {
        Array::makei(draw(21), _ => draw(5).to_string())
      })
      let mut budget = 0
      let limits : Array[Limit] = Array::makei(t, i => {
        let upper = draw(6)
        let lower = draw(upper + 1)
        budget += lower + draw(upper - lower + 1)
        { tenant: i.to_string(), upper, lower, }
      })
      let plan = prepare(groups, limits, budget).solve().plan(budget)
      let q = Array::make(t, 0)
      let mut best = -1L
      let mut answer = []
      fn search(i : Int32, left : Int32, hits : Int64) -> Unit raise PlanError {
        if i < 0 {
          if left == 0 && hits > best {
            best = hits
            answer = q.copy()
          }
          return
        }
        for c in limits[i].lower..<(limits[i].upper.min(left) + 1) {
          q[i] = c
          search(i - 1, left - c, hits + replay(groups[i], c))
        }
      }
      search(t - 1, budget, 0L)
      assert_eq(plan.hits, best)
      assert_eq(plan.quotas, answer)
    }
  }
}
