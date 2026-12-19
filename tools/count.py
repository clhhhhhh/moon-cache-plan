from pathlib import Path

total=0
for p in list(Path('.').glob('*.mbt'))+list(Path('cmd/main').glob('*.mbt')):
 if p.name.endswith(('_test.mbt','_wbtest.mbt')):continue
 blocks=p.read_text(encoding="utf8").split('///|')
 n=sum(1 for b in blocks if not b.strip().startswith('test "') for line in b.splitlines() if line.strip() and not line.strip().startswith(('//','#|')))
 total+=n
 print(p,n)
print(total)
