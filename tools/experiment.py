"""Run from project root after moon build --target js."""
import csv
import hashlib
import json
from pathlib import Path
import random
import subprocess
import tempfile
import sys

CLI = Path("_build/js/debug/build/cmd/main/main.js")
BLOB = "7a07994fb562b17e64622c36857291e353748ef2"


def synthetic(kind, seed):
    rng = random.Random(seed)
    for i in range(20000):
        tenant = i % 4
        span = (8, 20, 36, 80)[tenant]
        if kind == "uniform":
            key = rng.randrange(1000)
        elif kind == "cycle":
            key = (i // 4) % span
        elif kind == "hot":
            key = rng.randrange(10) if rng.random() < .8 else rng.randrange(10, 1000)
        else:
            key = rng.randrange(span if i < 14000 else (80, 36, 20, 8)[tenant])
        yield i, tenant, key


def twitter(path):
    blob = path.read_bytes()
    digest = hashlib.sha1(b"blob %d\0" % len(blob) + blob).hexdigest()
    if digest != BLOB:
        raise ValueError("wrong trace revision")
    with path.open() as f:
        next(f)
        for row in csv.reader(f):
            key = int(row[1])
            yield int(row[0]), key % 4, key


def run(rows, budget):
    cut = rows[len(rows)*7//10][0]
    with tempfile.TemporaryDirectory() as d:
        a,b,l,out = [Path(d)/name for name in ("a","b","l","result")]
        l.write_text("tenant,min,max\n"+"".join(f"{i},0,{budget}\n" for i in range(4)))
        with a.open("w") as train, b.open("w") as future:
            for stream in train, future:
                stream.write("time,tenant,key\n")
            for t,i,k in rows:
                stream = train if t < cut else future
                stream.write(f"{t},{i},{k}\n")
        subprocess.run(["node","--max-old-space-size=4096",CLI,"compare",a,b,l,str(budget),out],check=True)
        result = json.loads(out.read_text())
    plans = result["plans"]
    assert max(p["train_hits"] for p in plans.values()) == plans["exact"]["train_hits"]
    return [result["train_requests"],result["future_requests"],*(p[k] for k in ["train_hits","future_hits"] for p in [plans["exact"],plans["equal"],plans["greedy"]])]


if __name__ == "__main__":
    with Path("reports/experiments.csv").open("w",newline="") as f:
        writer = csv.writer(f, lineterminator="\n")
        writer.writerow("kind,seed,budget,train,future,dp_train,equal_train,greedy_train,dp_future,equal_future,greedy_future".split(","))
        for kind in ["uniform","cycle","hot","shift"]:
            for seed in [7,42,2026]:
                writer.writerow([kind,seed,64,*run(list(synthetic(kind,seed)),64)])
        if len(sys.argv)>1:
            writer.writerow(["twitter-shards",0,1024,*run(list(twitter(Path(sys.argv[1]))),1024)])
