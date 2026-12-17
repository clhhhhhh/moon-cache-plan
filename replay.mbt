///|
pub fn replay(keys : Array[String], capacity : Int32) -> Int64 raise PlanError {
  if capacity < 0 {
    raise Invalid("negative capacity")
  }
  if capacity == 0 {
    return 0L
  }
  let recent : Array[String] = []
  let mut hits = 0L
  for key in keys {
    let mut pos = 0
    while pos < recent.length() && recent[pos] != key {
      pos += 1
    }
    if pos < recent.length() {
      hits += 1
    } else if pos < capacity {
      recent.push(key)
    } else {
      pos -= 1
    }
    while pos > 0 {
      recent[pos] = recent[pos - 1]
      pos -= 1
    }
    recent[0] = key
  }
  hits
}

///|
test "move hit to front" {
  assert_eq(replay(["a", "b", "a", "c", "a"], 2), 2L)
}
