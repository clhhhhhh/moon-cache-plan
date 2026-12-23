"""Reproduce admission and rolling experiments against frozen joint-results.json."""
from collections import OrderedDict
import json
from pathlib import Path
import subprocess
import sys
import tempfile
from experiment import CLI, synthetic, twitter


def run(*args):
    return json.loads(subprocess.check_output(
        ["node", "--max-old-space-size=4096", CLI, *map(str, args)]))


def verify_windows(rows, result, budget):
    caches = [OrderedDict() for _ in range(4)]
    offset = hits = 0
    previous = None
    for step in result["windows"]:
        live = step["live"]
        quotas = live["quotas"]
        end = step["end"]
        assert offset == step["offset"] < end <= len(rows)
        assert end == len(rows) or rows[end-1][0] < rows[end][0]
        assert sum(quotas) == budget
        if previous is not None:
            assert live["moved"] == sum(max(x-y, 0) for x,y in zip(quotas, previous))
        previous = quotas
        for cache, capacity in zip(caches, quotas):
            while len(cache) > capacity:
                cache.popitem(last=False)
        counts = [0]*4
        for _, i, key in rows[offset:end]:
            cache = caches[i]
            if key in cache:
                counts[i] += 1
                cache.move_to_end(key)
            elif quotas[i]:
                cache[key] = None
                if len(cache) > quotas[i]:
                    cache.popitem(last=False)
        assert counts == live["hits"]
        hits += sum(counts)
        offset = end
    assert offset == len(rows) and hits == result["adaptive"]


def verify_admission(rows, plan, admit_ties):
    """Independent sketch and OrderedDict simulation, with unsigned wrap."""
    hits = 0
    mask = (1 << 32) - 1
    for tenant, (capacity, protected) in enumerate(zip(plan["quotas"], plan["protected_blocks"])):
        if not capacity:
            continue
        width = 4 * capacity
        table = bytearray(4 * width)
        cold, hot = OrderedDict(), OrderedDict()
        age = bytes(x//2 for x in range(256))

        def indexes(key):
            h = 2166136261
            for ch in str(key):
                h = ((h ^ ord(ch)) * 16777619) & mask
            for row in range(4):
                h = ((h ^ (h >> 16)) * 2246822519) & mask
                h = ((h ^ (h >> 13)) * 3266489917) & mask
                h ^= h >> 16
                yield row*width + h % width

        seen = 0
        for _, i, key in rows:
            if i != tenant:
                continue
            if seen and seen % (10*capacity) == 0:
                table = table.translate(age)
            seen += 1
            cells = list(indexes(key))
            for j in cells:
                table[j] = min(15, table[j]+1)
            if key in hot:
                hits += 1
                hot.move_to_end(key)
            elif key in cold:
                hits += 1
                del cold[key]
                hot[key] = None
                if len(hot) > protected:
                    cold[hot.popitem(last=False)[0]] = None
            else:
                if len(hot) + len(cold) == capacity:
                    score = min(table[j] for j in cells)
                    victim = min(table[j] for j in indexes(next(iter(cold))))
                    if score < victim or (score == victim and not admit_ties):
                        continue
                    cold.popitem(last=False)
                cold[key] = None
    return hits




def measure(rows, base, window):
    budget = base["budget"]
    split = base["train_requests"]
    plan = base["plans"]["joint"]
    assert len(rows) - split == base["future_requests"]
    assert rows[split-1][0] < rows[len(rows)*7//10][0] == rows[split][0]
    with tempfile.TemporaryDirectory() as folder:
        a, b, l = [Path(folder)/name for name in ("train", "future", "limits")]
        l.write_text("tenant,min,max\n"+"".join(f"{i},0,{budget}\n" for i in range(4)))
        with a.open("w") as train, b.open("w") as future:
            for f in (train, future):
                f.write("time,tenant,key\n")
            for n, (t,i,k) in enumerate(rows):
                (train if n < split else future).write(f"{t},{i},{k}\n")
        admission = run("admit", b, l, ",".join(map(str, plan["quotas"])),
                        ",".join(map(str, plan["protected_blocks"])))
        assert admission["plain"] == plan["future_hits"]
        for key in ("tiny", "ties"):
            assert verify_admission(rows[split:], plan, key == "ties") == admission[key]
        rolling = run("adapt", a, b, l, budget, window)
        assert rolling["fixed"] == base["plans"]["exact"]["future_hits"]
        verify_windows(rows[split:], rolling, budget)
        return dict(admission=admission, window=window, rolling=rolling)


base = json.loads(Path("reports/joint-results.json").read_text())
results = {kind: measure(list(synthetic(kind, 42)), base[kind], 1024)
           for kind in ("uniform", "cycle", "hot", "shift")}
if len(sys.argv) > 1:
    results["twitter"] = measure(list(twitter(Path(sys.argv[1]))), base["twitter"], 32768)
print(json.dumps(results, indent=2))
