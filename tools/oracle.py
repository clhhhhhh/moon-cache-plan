"""Small independent LRU and exhaustive allocation oracle. Python 3.10+."""
import argparse
import csv
from itertools import product
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def read(name):
    with (ROOT / "examples" / name).open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def hits(keys, capacity):
    recent = []
    total = 0
    for key in keys:
        if key in recent:
            total += 1
            recent.remove(key)
        recent.insert(0, key)
        del recent[capacity:]
    return total


def distances(keys):
    # Deliberately use a backwards search instead of Fenwick.
    result = []
    for i, key in enumerate(keys):
        seen = set()
        for j in range(i - 1, -1, -1):
            if keys[j] == key:
                result.append(len(seen))
                break
            seen.add(keys[j])
        else:
            result.append(None)
    return result


def small_checks():
    cases = 0
    for length in range(7):
        for seq in product("xyz", repeat=length):
            d = distances(seq)
            for c in range(5):
                expected = sum(x is not None and x < c for x in d)
                if hits(seq, c) != expected:
                    raise ValueError((seq, c))
                cases += 1
    return cases


def demo():
    limits = sorted(read("limits.csv"), key=lambda row: row["tenant"])
    names = [row["tenant"] for row in limits]
    budget = 2
    bounds = [range(int(row["min"]), int(row["max"]) + 1) for row in limits]
    train, future = read("train.csv"), read("future.csv")
    if max(int(r["time"]) for r in train) >= min(int(r["time"]) for r in future):
        raise ValueError("overlapping windows")

    def curves(rows):
        return [[hits([r["key"] for r in rows if r["tenant"] == name], c)
                 for c in range(budget + 1)] for name in names]

    def score(table, quotas):
        return sum(row[c] for row, c in zip(table, quotas))

    table = curves(train)
    feasible = [q for q in product(*bounds) if sum(q) == budget]
    best = min(feasible, key=lambda q: (-score(table, q), q[::-1]))

    def baseline(greedy):
        q = [r.start for r in bounds]
        while sum(q) < budget:
            eligible = [i for i, r in enumerate(bounds) if q[i]+1 in r]
            def priority(i):
                if greedy:
                    return table[i][q[i]] - table[i][q[i]+1]
                return q[i]
            q[min(eligible, key=priority)] += 1
        return q

    plans = {"exact": list(best), "equal": baseline(False), "greedy": baseline(True)}
    validation = curves(future)
    return {"tenants": names, "budget": budget, "train_requests": len(train),
            "future_requests": len(future), "hits_by_capacity": table,
            "plans": {name: {"quotas": q, "train_hits": score(table, q),
                             "future_hits": score(validation, q)} for name, q in plans.items()}}


def check(expected, actual, path="result"):
    if type(actual) is not type(expected):
        raise ValueError(f"{path}: wrong type {type(actual).__name__}")
    if isinstance(expected, dict):
        for key, value in expected.items():
            if key not in actual:
                raise ValueError(f"{path}: missing {key}")
            check(value, actual[key], f"{path}.{key}")
    elif isinstance(expected, list):
        if len(expected) != len(actual):
            raise ValueError(f"{path}: incorrect length")
        for i, value in enumerate(expected):
            check(value, actual[i], f"{path}[{i}]")
    elif actual != expected:
        raise ValueError(f"{path}: expected {expected!r}, got {actual!r}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", type=Path)
    args = parser.parse_args()
    result = demo()
    check(json.loads((ROOT / "examples/expected.json").read_text(encoding="utf-8")), result)
    if args.check:
        check(result, json.loads(args.check.read_text(encoding="utf-8-sig")))
    print(f"OK: {small_checks()} independent LRU checks and demo" +
          (" including supplied JSON" if args.check else ""))
    print(json.dumps(result, ensure_ascii=False, indent=2))
