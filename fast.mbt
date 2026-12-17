///|
/// LRU with intrusive links indexed by cache slot. Recycle evicted slots.
pub fn replay_fast(
  keys : Array[String],
  capacity : Int32,
) -> Int64 raise PlanError {
  if capacity < 0 {
    raise Invalid("negative cache capacity")
  }
  if capacity == 0 {
    return 0L
  }
  let size = capacity.min(keys.length())
  let prev = Array::make(size, -1)
  let next = Array::make(size, -1)
  let ids = Array::make(size, "")
  let slots : Map[String, Int32] = Map([])
  let mut head = -1
  let mut tail = -1
  let mut hits = 0L
  for key in keys {
    let slot = match slots.get(key) {
      Some(i) => {
        hits += 1L
        if i == head {
          continue
        }
        let before = prev[i]
        let after = next[i]
        next[before] = after
        if after < 0 {
          tail = before
        } else {
          prev[after] = before
        }
        i
      }
      None => {
        let i = if slots.length() < size {
          slots.length()
        } else {
          let old = tail
          slots.remove(ids[old])
          tail = prev[old]
          if tail >= 0 {
            next[tail] = -1
          } else {
            head = -1
          }
          old
        }
        ids[i] = key
        slots[key] = i
        i
      }
    }
    prev[slot] = -1
    next[slot] = head
    if head >= 0 {
      prev[head] = slot
    } else {
      tail = slot
    }
    head = slot
  }
  hits
}

///|
test "slot recycling" {
  let seq = Array::makei(2000, i => ((i * i + 7 * i) % 43).to_string())
  for cap in 0..<50 {
    assert_eq(replay_fast(seq, cap), replay(seq, cap))
  }
}
