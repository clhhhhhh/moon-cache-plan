///|
/// Two intrusive queues share a slot pool. Queue zero admits new keys.
/// Unused protected slots can be borrowed until a second touch promotes a key.
pub fn replay_slru(
  keys : Array[String],
  capacity : Int32,
  protected_blocks : Int32,
) -> Int64 raise PlanError {
  if capacity < 0 ||
    protected_blocks < 0 ||
    (protected_blocks > 0 && protected_blocks >= capacity) {
    raise Invalid("reserve at least one probation block")
  }
  if protected_blocks == 0 {
    return replay_fast(keys, capacity)
  }
  let n = capacity.min(keys.length())
  let prev = Array::make(n, -1)
  let next = Array::make(n, -1)
  let ids = Array::make(n, "")
  let hot = Array::make(n, false)
  let head = [-1, -1]
  let tail = [-1, -1]
  let slots : Map[String, Int32] = Map([])
  fn detach(i : Int32, q : Int32) -> Unit {
    let a = prev[i]
    let b = next[i]
    if a < 0 {
      head[q] = b
    } else {
      next[a] = b
    }
    if b < 0 {
      tail[q] = a
    } else {
      prev[b] = a
    }
  }
  fn attach(i : Int32, q : Int32) -> Unit {
    hot[i] = q == 1
    prev[i] = -1
    next[i] = head[q]
    if head[q] < 0 {
      tail[q] = i
    } else {
      prev[head[q]] = i
    }
    head[q] = i
  }
  let mut count = 0
  let mut hits = 0L
  for key in keys {
    match slots.get(key) {
      Some(i) => {
        hits += 1L
        if hot[i] {
          if i != head[1] {
            detach(i, 1)
            attach(i, 1)
          }
        } else {
          detach(i, 0)
          if count == protected_blocks {
            let old = tail[1]
            detach(old, 1)
            attach(old, 0)
          } else {
            count += 1
          }
          attach(i, 1)
        }
      }
      None => {
        let i = if slots.length() < n {
          slots.length()
        } else {
          let old = tail[0]
          detach(old, 0)
          slots.remove(ids[old])
          old
        }
        slots[key] = i
        ids[i] = key
        attach(i, 0)
      }
    }
  }
  hits
}

///|
test "scan resistance and demotion" {
  let keys = ["a", "a", "b", "c", "a", "c", "d", "e", "c"]
  assert_eq(replay_slru(keys, 2, 1), 4L)
  assert_eq(replay_slru(keys, 2, 0), replay(keys, 2))
  assert_eq(replay_slru(keys, 0, 0), 0L)
}
