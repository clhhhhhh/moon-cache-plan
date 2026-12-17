///|
pub(all) struct Request {
  time : Int64
  tenant : String
  key : String
}

///|
pub(all) struct Limit {
  tenant : String
  lower : Int32
  upper : Int32
}

///|
pub(all) struct Plan {
  quotas : Array[Int32]
  hits : Int64
}

///|
pub(all) suberror PlanError {
  Invalid(String)
}

///|
pub fn validate_limits(
  limits : Array[Limit],
  budget : Int32,
) -> Unit raise PlanError {
  if limits.is_empty() || budget < 0 {
    raise Invalid("empty limits or negative budget")
  }
  let mut low = 0L
  let mut high = 0L
  for i, l in limits {
    if l.lower < 0 ||
      l.upper < l.lower ||
      l.tenant == "" ||
      (i > 0 && limits[i - 1].tenant >= l.tenant) {
      raise Invalid("invalid bounds or unordered tenants")
    }
    low += l.lower.to_int64()
    high += l.upper.to_int64()
  }
  if low > budget.to_int64() || high < budget.to_int64() {
    raise Invalid("infeasible budget")
  }
}

///|
test "zero budget" {
  validate_limits([{ tenant: "A", lower: 0, upper: 1, }], 0)
}
