"""Compare four fixed policies and independently replay the selected quotas."""
from collections import OrderedDict
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from experiment import CLI, synthetic, twitter


def reference(rows, quotas, sizes):
    queues = [(OrderedDict(), OrderedDict()) for _ in quotas]
    hits = 0
    for _, i, key in rows:
        cold, hot = queues[i]
        if key in hot:
            hits += 1
            hot.move_to_end(key)
        elif key in cold:
            hits += 1
            del cold[key]
            hot[key] = True
            if len(hot) > sizes[i]:
                cold[hot.popitem(last=False)[0]] = True
        elif quotas[i]:
            cold[key] = True
            if len(cold) + len(hot) > quotas[i]:
                cold.popitem(last=False)
    return hits


def evaluate(rows, budget, stride):
    cut = rows[len(rows)*7//10][0]
    with tempfile.TemporaryDirectory() as folder:
        a, b, l = [Path(folder)/name for name in ("train", "future", "limits")]
        l.write_text("tenant,min,max\n"+"".join(f"{i},0,{budget}\n" for i in range(4)))
        with a.open("w") as train, b.open("w") as future:
            for f in (train, future):
                f.write("time,tenant,key\n")
            for t, i, k in rows:
                (train if t < cut else future).write(f"{t},{i},{k}\n")
        result = json.loads(subprocess.check_output([
            "node", "--max-old-space-size=4096", CLI, "joint", a, b, l, str(budget), str(stride)]))
    plans = result["plans"]
    assert plans["joint"]["train_hits"] >= plans["exact"]["train_hits"]
    split = result["train_requests"]
    for plan in plans.values():
        q, k = plan["quotas"], plan["protected_blocks"]
        assert sum(q) == budget and all(0 <= x <= max(y-1, 0) for x, y in zip(k, q))
        assert reference(rows[:split], q, k) == plan["train_hits"]
        assert reference(rows[split:], q, k) == plan["future_hits"]
    return result


if __name__ == "__main__":
    results = {kind: evaluate(list(synthetic(kind, 42)), 64, 1)
               for kind in ("uniform", "cycle", "hot", "shift")}
    if len(sys.argv) > 1:
        results["twitter"] = evaluate(list(twitter(Path(sys.argv[1]))), 1024, 64)
    print(json.dumps(results, indent=2))
