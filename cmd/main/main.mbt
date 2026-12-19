///|
extern "js" fn read(path : String) -> String =
  #| p=>require('node:fs').readFileSync(p,'utf8').replace(/^\uFEFF/,'')

///|
extern "js" fn save(path : String, data : String) -> Unit =
  #| (p,d)=>require('node:fs').writeFileSync(p,d)

///|
extern "js" fn fail(message : String) -> Unit =
  #| message => {console.error(message);process.exitCode=2}

///|
fn main {
  run_cli() catch {
    @p.Invalid(reason) => fail(reason)
    _ => fail("invalid integer or command argument")
  }
}

///|
fn run_cli() -> Unit raise {
  match @env.args()[2:] {
    ["adapt", a, b, l, c, w] =>
      println(
        @p.adaptive_replay(
          @p.parse_trace(read(a)),
          @p.parse_trace(read(b)),
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
          @string.parse_int(w[:]),
        ).stringify(),
      )
    ["admit", a, l, quotas, sizes] => {
      let limits = @p.parse_limits(read(l))
      let groups = @p.group(@p.parse_trace(read(a)), limits)
      let q = []
      let k = []
      for x in quotas.split(",") {
        q.push(@string.parse_int(x))
      }
      for x in sizes.split(",") {
        k.push(@string.parse_int(x))
      }
      if q.length() != limits.length() || k.length() != limits.length() {
        raise @p.Invalid("one quota and protected size per tenant required")
      }
      let mut plain = 0L
      let mut ties = 0L
      let mut tiny = 0L
      for i, t in limits {
        if q[i] < t.lower || q[i] > t.upper {
          raise @p.Invalid("quota outside limits")
        }
        plain += @p.replay_slru(groups[i], q[i], k[i])
        ties += @p.replay_slru(
          groups[i],
          q[i],
          k[i],
          tiny=true,
          admit_ties=true,
        )
        tiny += @p.replay_slru(groups[i], q[i], k[i], tiny=true)
      }
      let report : Json = {
        "ties": ties.to_int(),
        "plain": plain.to_int(),
        "tiny": tiny.to_int(),
      }
      println(report.stringify())
    }
    ["joint", a, b, l, c, s] =>
      println(
        @p.joint(
          @p.parse_trace(read(a)),
          @p.parse_trace(read(b)),
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
          @string.parse_int(s[:]),
        ).stringify(),
      )
    ["audit", a, l, c, quotas, k] => {
      let q = []
      for token in quotas.split(",") {
        q.push(@string.parse_int(token))
      }
      println(
        @p.audit(
          @p.parse_trace(read(a)),
          @p.parse_limits(read(l)),
          q,
          @string.parse_int(c[:]),
          @string.parse_int(k[:]),
        )
        .json()
        .stringify(),
      )
    }
    ["capacity", a, l, c, t, format] => {
      let report = @p.capacity_report(
        @p.parse_trace(read(a)),
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
        @string.parse_int(t[:]),
      )
      match format {
        "csv" => println(report.csv().trim())
        "json" => println(report.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["backtest", a, l, c, h, s, format] => {
      let report = @p.backtest(
        @p.parse_trace(read(a)),
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
        @string.parse_int64(h[:]),
        @string.parse_int64(s[:]),
      )
      match format {
        "csv" => println(report.csv())
        "json" => println(report.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["stream", path, l, c] => {
      let planner = @p.StreamPlanner::new(
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
      )
      scan_file(path, planner)
      println(planner.json().stringify())
    }
    ["warm", a, b, l, c] => {
      let planner = @p.StreamPlanner::new(
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
      )
      scan_file(a, planner)
      planner.begin_measurement()
      scan_file(b, planner)
      println(planner.json().stringify())
    }
    ["migrate", a, l, c, quotas, k] => {
      let limits = @p.parse_limits(read(l))
      let problem = @p.prepare(
        @p.group(@p.parse_trace(read(a)), limits),
        limits,
        @string.parse_int(c[:]),
      )
      let q = []
      for token in quotas.split(",") {
        q.push(@string.parse_int(token))
      }
      println(problem.migrate(q, @string.parse_int(k[:])).json().stringify())
    }
    ["service", a, l, c, targets] => {
      let q = []
      for token in targets.split(",") {
        q.push(@string.parse_int(token))
      }
      println(
        @p.service_plan(
          @p.parse_trace(read(a)),
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
          q,
        )
        .json()
        .stringify(),
      )
    }
    ["fair", a, l, c] =>
      println(
        @p.fair_plan(
          @p.parse_trace(read(a)),
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
        )
        .json()
        .stringify(),
      )
    ["drift", a, b, l, c] =>
      println(
        @p.drift(
          @p.parse_trace(read(a)),
          @p.parse_trace(read(b)),
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
        )
        .json()
        .stringify(),
      )
    ["locality", a, name] =>
      println(
        @p.locality(
          @p.parse_trace(read(a)).filter(x => x.tenant == name).map(x => x.key),
        )
        .json()
        .stringify(),
      )
    ["stable", a, l, c, h, w, format] => {
      let history = @p.split_history(
        @p.parse_trace(read(a)),
        @string.parse_int64(h[:]),
        @string.parse_int(w[:]),
      )
      let r = @p.stable_plan(
        history,
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
      )
      match format {
        "csv" => println(r.csv())
        "json" => println(r.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["tune", a, l, c, h, k, format] => {
      let history = @p.split_history(
        @p.parse_trace(read(a)),
        @string.parse_int64(h[:]),
        1,
      )
      let settings = @p.policy_grid(@string.parse_int(k[:]), [1, 2, 4])
      let r = @p.select_policy(
        history,
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
        settings,
      )
      match format {
        "csv" => println(r.csv())
        "json" => println(r.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["deploy", a, l, c, h, k, g, format] => {
      let r = @p.deploy(
        @p.parse_trace(read(a)),
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
        @string.parse_int64(h[:]),
        @string.parse_int(k[:]),
        @string.parse_int64(g[:]),
      )
      match format {
        "csv" => println(r.csv())
        "json" => println(r.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["sweep", a, b, l, c, s, format] => {
      let r = @p.sweep(
        @p.parse_trace(read(a)),
        @p.parse_trace(read(b)),
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
        @string.parse_int(s[:]),
      )
      match format {
        "csv" => println(r.csv())
        "json" => println(r.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["cost", a, l, c, prices, b, format] => {
      let q = []
      for token in prices.split(",") {
        q.push(@string.parse_int(token))
      }
      let model = @p.cost_model(
        @p.parse_trace(read(a)),
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
        q,
      )
      let r = model.choose(@string.parse_int(b[:]))
      match format {
        "csv" => println(r.csv())
        "json" => println(r.json().stringify())
        _ => raise @p.Invalid("expected csv or json")
      }
    }
    ["coverage", a, b, l, c] =>
      println(
        @p.coverage_report(
          @p.parse_trace(read(a)),
          @p.parse_trace(read(b)),
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
        ).stringify(),
      )
    ["rolling", a, l, c, h, s] =>
      println(
        Json::array(
          @p.rolling(
            @p.parse_trace(read(a)),
            @p.parse_limits(read(l)),
            @string.parse_int(c[:]),
            @string.parse_int64(h[:]),
            @string.parse_int64(s[:]),
          ),
        ).stringify(),
      )
    ["compare", a, b, l, c, out] => {
      let future = @p.parse_trace(read(b))
      if future.is_empty() {
        raise @p.Invalid("empty future")
      }
      let report = @p.compare(
        @p.parse_trace(read(a)),
        future,
        @p.parse_limits(read(l)),
        @string.parse_int(c[:]),
      )
      save(out, report.stringify())
    }
    ["plan", a, l, c] =>
      println(
        @p.compare(
          @p.parse_trace(read(a)),
          [],
          @p.parse_limits(read(l)),
          @string.parse_int(c[:]),
        ).stringify(),
      )
    ["curve", a, name, c] => {
      let keys = @p.parse_trace(read(a))
        .filter(r => r.tenant == name)
        .map(r => r.key)
      let h = @p.curve(@p.profile(keys), @string.parse_int(c[:]))
      println("capacity,requests,hits,misses,miss_rate")
      for i, x in h {
        let n = keys.length()
        let miss = n - x.to_int()
        let rate = if n == 0 {
          "null"
        } else {
          (miss.to_double() / n.to_double()).to_string()
        }
        println("\{i},\{n},\{x},\{miss},\{rate}")
      }
    }
    _ =>
      raise @p.Invalid(
        "compare TRAIN FUTURE LIMITS BUDGET OUT | plan TRAIN LIMITS BUDGET | curve TRAIN TENANT CAP",
      )
  }
}
