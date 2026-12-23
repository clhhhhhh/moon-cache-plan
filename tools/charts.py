"""Generate the result figure from measured data and the CLI."""
import csv
import statistics
import subprocess
import io
import matplotlib
matplotlib.use("Agg")
from matplotlib import pyplot as plt

with open("reports/timings.csv") as f:
    samples = list(csv.DictReader(f))
assert len(samples) == 60
with open("reports/experiments.csv") as f:
    trials = list(csv.DictReader(f))
fig, axes = plt.subplots(1, 3, figsize=(15, 4.5), layout="constrained")
colors = ["#145B79", "#DC6E35", "#358369", "#855EA8"]
for i, name in enumerate(["A", "B"]):
    output = subprocess.check_output(["node","_build/js/debug/build/cmd/main/main.js",
                                      "curve","examples/train.csv",name,"2"], text=True)
    rates = [1-float(r["miss_rate"]) for r in csv.DictReader(io.StringIO(output))]
    axes[0].plot(range(3),rates,"o-",label=name,color=colors[i])
axes[0].set(title="Demo | training hit ratio",xlabel="Allocated blocks",xticks=[0,1,2],ylim=(0,1))
axes[0].legend()
groups = list(dict.fromkeys(r["kind"] for r in trials))
for j, key in enumerate(["train","future"]):
    gains = [100*statistics.mean((int(r["dp_"+key])-int(r["equal_"+key]))/int(r[key])
                 for r in trials if r["kind"]==g) for g in groups]
    axes[1].barh([i+j*.35 for i in range(len(groups))],gains,height=.33,label=key,color=colors[j])
axes[1].set_yticks([i+.175 for i in range(len(groups))],groups)
axes[1].set(title="Exact minus equal",xlabel="Hit ratio difference (percentage points)")
axes[1].axvline(0,color="gray",lw=.7)
axes[1].legend()
for j,k in enumerate(["parse_ms","profile_ms","solve_ms","replay_ms"]):
    sizes = [10000,100000,1000000]
    times = [statistics.median(float(r[k]) for r in samples if int(r["requests"])==n and r["tenants"]=="4") for n in sizes]
    print(k,times)
    axes[2].loglog(sizes,times,"o-",color=colors[j],label=k[:-3])
axes[2].set(title="4 tenants | 64 blocks",xlabel="Requests",ylabel="Median milliseconds")
axes[2].legend()
for ax in axes:
    ax.spines[["top","right"]].set_visible(False)
fig.savefig("reports/results.png",dpi=140)
