///|
/// Four rows of saturating frequency counters. Halving limits stale popularity.
priv struct Sketch {
  width : Int32
  cells : Array[Int32]
  mut remaining : Int32
  period : Int32
}

///|
fn Sketch::new(cap : Int32) -> Sketch {
  let width = cap * 4
  {
    width,
    cells: Array::make(width * 4, 0),
    remaining: cap * 10,
    period: cap * 10,
  }
}

///|
fn Sketch::frequency(self : Sketch, key : String, record : Bool) -> Int32 {
  if record {
    if self.remaining == 0 {
      for i, x in self.cells {
        self.cells[i] = x / 2
      }
      self.remaining = self.period
    }
    self.remaining -= 1
  }
  let mut h = 2166136261U
  for ch in key {
    h = (h ^ ch.to_int().reinterpret_as_uint()) * 16777619U
  }
  let mut value = 15
  for row in 0..<4 {
    h = (h ^ (h >> 16)) * 2246822519U
    h = (h ^ (h >> 13)) * 3266489917U
    h = h ^ (h >> 16)
    let i = row * self.width +
      (h % self.width.reinterpret_as_uint()).reinterpret_as_int()
    if record && self.cells[i] < 15 {
      self.cells[i] += 1
    }
    value = value.min(self.cells[i])
  }
  value
}
