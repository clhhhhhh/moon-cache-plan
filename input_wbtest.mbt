///|
test "invalid constraints" {
  for
    data in [
      "A,1,0", "A,0,1\nA,0,1", "A,-1,2", "A B,1,3", "A,0x1,2", "A,0,9999999999999999999",
    ] {
    let bad = try {
      ignore(parse_limits("tenant,min,max\n" + data))
      false
    } catch {
      _ => true
    }
    assert_true(bad)
  }
}

///|
test "wrong timestamps" {
  for data in ["1,A,x\n0,A,y", "-2,A,x", "0,A,", "0,B,Y,Z"] {
    let bad = try {
      ignore(parse_trace("time,tenant,key\n" + data))
      false
    } catch {
      _ => true
    }
    assert_true(bad)
  }
}
