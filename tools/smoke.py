"""Exercise the command examples in README against the built CLI."""
import csv
import json
import re
import subprocess
import tempfile
from pathlib import Path

cli = Path("_build/js/debug/build/cmd/main/main.js").resolve()
files = dict(zip("TFL", [str(Path("examples", name + ".csv").resolve())
                         for name in ("train", "future", "limits")]))
commands = re.findall(r"^\| `([^\n`]+)` \|", Path("README.md").read_text(encoding="utf8"), re.M)
reports = {}
with tempfile.TemporaryDirectory() as folder:
    for line in commands:
        args = [files.get(token, token) for token in line.split()]
        out = subprocess.check_output(["node", cli, *args], cwd=folder, encoding="utf8")
        name = args[0]
        if name == "compare":
            out = Path(folder, "result.json").read_text(encoding="utf8")
        if name == "curve" or args[-1] == "csv":
            rows = list(csv.reader(out.splitlines()))
            assert len(rows) >= 2 and all(len(row) == len(rows[0]) for row in rows), name
            reports[name] = rows
        else:
            reports[name] = json.loads(out)
    assert len(reports) == 23
    assert reports["adapt"]["fixed"] == 0
    assert reports["admit"]["plain"] == 0
    assert reports["joint"]["plans"]["joint"]["train_hits"] == 4
    assert reports["stream"]["quotas"] == [2, 0]
    assert reports["coverage"]["future_requests_on_new_keys"] == 2
    assert reports["cost"]["total"] == 27
    assert reports["curve"][-1][2] == "4"
    bad = subprocess.run(["node", cli, "coverage", files["T"], files["T"], files["L"], "2"],
                         capture_output=True, cwd=folder)
    assert bad.returncode == 2 and b"holdout" in bad.stderr
    # One tenant switches from a single hot key to a two-key cycle.
    # Capacity one should lose every hit after the switch.
    trace = Path(folder, "switch.csv")
    for keys, expected in [(["x"] * 100, [0, 99, 99]),
                           (["x"] * 100 + ["y", "z"] * 50, [0, 99, 197])]:
        with trace.open("w", newline="", encoding="utf8") as stream:
            writer = csv.writer(stream)
            writer.writerow(["time", "tenant", "key"])
            for t, key in enumerate(keys, 1):
                writer.writerow([t, "A", key])
                if t % 100 == 0:
                    writer.writerow([t, "B", key])
        output = subprocess.check_output(["node", cli, "curve", trace, "A", "2"], text=True)
        rows = list(csv.reader(output.splitlines()))
        assert [int(row[2]) for row in rows[1:]] == expected, rows
print("23 CLI examples and overlapping holdout rejection passed")
