# MoonCachePlan

给多个独立的 LRU 缓存分配固定数量的块。输入按时间排列的读请求和每个租户的容量上下界，输出历史总命中数最大的整数配额，并在后续日志中与平分、贪心方案对照。算法库使用 MoonBit，Node.js 负责 CLI 文件读写。Python 只用于校验和实验。

## 安装库

在已有 MoonBit 项目中执行 `moon add clhhhhhh/moon-cache-plan@0.1.0`。旧版 rc1 在 Windows 上编译独立消费项目时可能触发编译器断言。以下仓库示例使用 moonc 1.0.0-rc3 和 Node.js，运行前可用 `moon version --all` 查看工具链。

## 在项目根目录运行

安装 MoonBit 和 Node.js。下面的命令使用仓库中自带的小样例。

~~~sh
moon test --deny-warn
moon test --target js --deny-warn
moon run cmd/main --target js -- curve examples/train.csv A 2
moon run cmd/main --target js -- plan examples/train.csv examples/limits.csv 2
moon run cmd/main --target js -- compare examples/train.csv examples/future.csv examples/limits.csv 2 result.json
python -B tools/oracle.py --check result.json
moon run cmd/main --target js -- rolling examples/train.csv examples/limits.csv 2 3 1
~~~

轨迹表头为 `time,tenant,key`，时间为非负整数且不下降，同一时间按文件顺序处理。约束表头为 `tenant,min,max`，租户名限 ASCII 字母、数字、点、横线、下划线。使用无引号简化 CSV。容量单位是等大小的块，所有配额合计等于预算。每个租户冷启动，租户之间不共享缓存。

compare 最后一个参数是输出文件路径，会覆盖同名文件。结果中的 quotas 与 tenants 逐项对应。plan 不提供未来数据，future_requests 和 future_hits 均为 0。optimal_hits 按预算从 0 开始排列，-1 表示不可行。rolling 后三个参数为预算、训练时长和验证时长，使用左闭右开区间，跳过缺少训练或验证请求的窗口。

示例中 A 循环读取 x 与 y，B 反复读取 z。预算为 2 时，精确解给 A 两块，训练命中 4 次，平分只命中 2 次。下一时段 A 开始循环访问三个键，精确方案命中 0 次，平分仍命中 2 次。部署前需要用独立时段验证。

## 命令速查

在项目根目录执行 `moon run cmd/main --target js --` 后接下表参数。将 T、F、L 分别替换为 `examples/train.csv`、`examples/future.csv`、`examples/limits.csv`。逗号分隔的向量按租户名升序排列。标有 csv 或 json 的命令可以在两种格式之间切换。

| 参数 | 用途 |
|---|---|
| `admit F L 2,0 1,0` | 固定各租户配额与保护块数，比较直接准入和两种频率准入 |
| `adapt T F L 2 3` | 每累计至少三次请求后，用上一窗口调整下一窗口的 LRU 配额 |
| `joint T F L 2 1` | 预算两块，容量步长一块，联合选择租户配额和保护区大小 |
| `plan T L 2` | 按预算求历史最优配额 |
| `stream T L 2` | 分块读取大文件，限制每个租户保留的栈深 |
| `curve T A 2` | 列出 A 从零到两块的命中曲线 |
| `locality T A` | 查看 A 的重用距离分布 |
| `compare T F L 2 result.json` | 对照后续命中，覆盖指定输出文件 |
| `coverage T F L 2` | 检查新键、租户变化和时间边界 |
| `drift T F L 2` | 对照访问频率与距离分布变化 |
| `warm T F L 2` | 用 T 预热后回看 F 的最优配额，不能用作预测成绩 |
| `rolling T L 2 3 1` | 用三个时间单位训练，一个时间单位验证 |
| `backtest T L 2 3 1 csv` | 汇总滚动窗口的回放效果 |
| `audit T L 2 1,1 2` | 检查当前配额 1,1 的调整收益 |
| `migrate T L 2 1,1 1` | 从 1,1 出发，最多迁移一块 |
| `service T L 3 5000,5000` | 两个租户的目标命中率均为 50%，单位为基点 |
| `fair T L 3` | 最大化最低命中率 |
| `capacity T L 4 40 json` | 最多四块，查询达到 40% 命中率需要的容量 |
| `stable T L 2 3 1 csv` | 按三个时间单位分段，最新段权重为一 |
| `tune T L 2 1 2 csv` | 每段一个时间单位，最多使用两段历史，保留末段验证 |
| `deploy T L 2 2 1 1 csv` | 每两单位调整一次，最多迁移一块，最低收益一次命中 |
| `sweep T F L 4 1 csv` | 预算上限四块，步长一块，逐档对照验证集 |
| `cost T L 4 3,12 3 json` | 上限四块，未命中单价为 3 和 12，每块成本为 3，可留空余容量 |

运行 `moon build --target js` 后执行 `python tools/smoke.py` 可复现上表。运行 `python tools/count.py` 统计库与 CLI 的 MoonBit 非空行，排除注释、测试、内嵌 JS 和基准程序。

## 分段缓存与联合优化

首次访问进入试用区，再次访问晋升到保护区。保护区满时，最久未访问的保护块降回试用区。新键只从试用区淘汰旧键。两区共享空闲容量。

joint 在每个合法容量保留普通 LRU，并在步长的整数倍、容量边界、平分和原精确解对应的容量上尝试 25%、50%、75%、90% 保护区，块数向下取整。每个容量选训练命中最多的策略，并列时保留较小保护区。动态规划在这些候选中求最优。步长 1 覆盖所有整数容量。分段回放累计超过 2.5 亿次请求时会报错，可提高步长。验证期从空缓存开始，配额和保护区均冻结。

执行 `moon build --target js` 后运行 `python -B tools/joint.py _build/data/twitter.csv`。运行 `python -B tools/policies.py _build/data/twitter.csv` 可核对准入和滚动调额，输出与 `reports/policy-results.json` 对照。省略路径可只跑四组合成数据。Python 使用独立的 OrderedDict 回放核对训练和验证命中数。[完整配额和实测结果](reports/joint-results.json)对应下表，各列为验证期命中次数。

| 负载 | 平分 LRU | 优化配额 LRU | 平分加分段选择 | 联合方案 |
|---|---:|---:|---:|---:|
| 均匀 | 101 | 91 | 106 | 108 |
| 周期 | 1492 | 4436 | 1492 | 4436 |
| 双区热点 | 4474 | 4474 | 4795 | 4794 |
| 热点迁移 | 3684 | 2461 | 3699 | 2461 |
| Twitter 模拟分区 | 192836 | 192860 | 195077 | 195082 |

合成数据使用种子 42、预算 64、步长 1。Twitter 使用预算 1024、步长 64。相对平分 LRU，分段选择贡献了 2241 次额外命中，联合调整配额再增加 5 次。该轨迹此前用于原型分析，仍需要新轨迹验证泛化效果。热点迁移时，历史最优配额在验证期落后于平分，建议先做滚动回测。

## 频率准入和滚动配额

在热点迁移样例里，滚动调额比固定配额多命中 1602 次。在 Twitter 模拟分区中，两种频率准入都降低了命中数。两项实验使用不同的对照组，详见[实验过程与逐窗口分析](docs/policies.md)和[原始记录](reports/policy-results.json)。

## 算法与限制

Fenwick 树标记每个键的最近出现位置。重用距离小于容量时命中。对直方图求前缀和可得到所有容量的命中数。按租户逐组做背包动态规划，并从预算终点回溯。并列时依次优先减小末尾租户的配额。最低保障需要用下界明确指定。

N 条请求、T 个租户、预算 B，曲线计算耗时 O(N log N + TB)，求解最坏 O(TB²)，回溯表空间 O(TB)。限制为每租户 5000 万条请求、500 万个预算状态、5000 万次估计转移。CLI 在内存中加载文件，实际可用规模还取决于堆内存。不处理 TTL、可变大小对象和共享淘汰队列。

[算法说明](docs/算法.md) · [库接口](pkg.generated.mbti) · [实验记录](reports/experiments.csv) · [计时数据](reports/timings.csv)

## 实验复现

~~~sh
moon build --target js
python -B tools/experiment.py _build/data/twitter.csv
node --max-old-space-size=4096 _build/js/debug/build/cmd/bench/bench.js > reports/timings.csv
python -B tools/charts.py
~~~

请先将 [libCacheSim 示例轨迹](https://github.com/1a1a11a/libCacheSim/blob/develop/data/twitter_cluster52.csv) 保存为上面的输入文件。脚本检查 Git blob 校验值，未提供文件参数时只跑合成实验。脚本会改写实验结果。计时输出请使用 UTF-8 或 ASCII，Windows PowerShell 5 可用管道接 Set-Content reports/timings.csv -Encoding ascii。绘图需要 matplotlib。

公开轨迹共 100 万条记录，按对象编号模 4 模拟分区，同一对象固定归属一个分区，忽略原始字节大小和未来访问列。按请求数约 70% 切分，同一时间戳归入同一侧。预算 1024 块，后 301269 条请求中精确方案命中 192860 次，平分 192836 次，贪心 192848 次。分区是人工构造的，不能据此推断真实租户节省的内存。

合成实验包含均匀、周期、双区热点和热点迁移。周期负载确定性生成，三次结果相同。热点迁移后平分胜出。计时使用 Windows、Node 24.18.0、JS 调试构建，每组预热一次后记录五次。每次用链表 LRU 复核训练命中数，计时不包含生成输入的开销。

## 许可

Apache-2.0。算法背景见[重用距离研究](https://www.cs.rochester.edu/~cding/Documents/Publications/toplasDPLA.pdf)及[缓存分区研究](https://digitalcommons.mtu.edu/michigantech-p/739/)。公开轨迹仅用作外部输入，未随仓库分发。

![Benchmark results](reports/results.png)
