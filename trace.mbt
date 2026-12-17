///|
fn rows(text : String, header : String) -> Array[Array[String]] raise PlanError {
  let lines = text.trim().to_owned().split("\n").to_array()
  if lines[0].trim().to_owned() != header {
    raise Invalid("bad header")
  }
  let out = []
  for i in 1..<lines.length() {
    let cells = lines[i]
      .trim()
      .to_owned()
      .split(",")
      .map(s => s.trim().to_owned())
      .to_array()
    if cells.length() != 3 || cells.any(s => s == "" || s.contains("\"")) {
      raise Invalid("bad row " + (i + 1).to_string())
    }
    out.push(cells)
  }
  out
}

///|
pub fn parse_limits(text : String) -> Array[Limit] raise PlanError {
  let out : Array[Limit] = []
  for i, r in rows(text, "tenant,min,max") {
    let a = @string.parse_int(r[1][:]) catch {
      _ => raise Invalid("bad min row " + (i + 2).to_string())
    }
    let b = @string.parse_int(r[2][:]) catch {
      _ => raise Invalid("bad max row " + (i + 2).to_string())
    }
    out.push({ tenant: r[0], lower: a, upper: b, })
  }
  out.sort_by((a, b) => a.tenant.compare(b.tenant))
  out
}

///|
pub fn parse_trace(text : String) -> Array[Request] raise PlanError {
  let out : Array[Request] = []
  let mut prev = 0L
  for i, r in rows(text, "time,tenant,key") {
    let t = @string.parse_int64(r[0][:]) catch {
      _ => raise Invalid("bad time row " + (i + 2).to_string())
    }
    if t < prev {
      raise Invalid("time order row " + (i + 2).to_string())
    }
    prev = t
    out.push({ time: t, tenant: r[1], key: r[2], })
  }
  out
}

///|
pub fn group(
  trace : Array[Request],
  limits : Array[Limit],
) -> Array[Array[String]] raise PlanError {
  let ids : Map[String, Int32] = Map([])
  let groups : Array[Array[String]] = Array::makei(limits.length(), _ => [])
  for i, l in limits {
    ids[l.tenant] = i
  }
  for r in trace {
    guard ids.get(r.tenant) is Some(index) else {
      raise Invalid("unknown tenant " + r.tenant)
    }
    groups[index].push(r.key)
  }
  groups
}

///|
test "trace preserves order" {
  let l = parse_limits("tenant,min,max\nB,0,2\nA,0,2")
  let g = group(parse_trace("time,tenant,key\n1,A,01\n1,A,1"), l)
  assert_eq(g[0], ["01", "1"])
}
