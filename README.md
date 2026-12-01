# MoonMapMatch

MoonBit 实现的离线 GPS 轨迹匹配库。输入普通乘用车的历史 GPS 点和区域道路网，输出按行驶顺序排列的有向道路、原始点与吸附点的偏差，以及需要人工核对的缺口。可用于车队行程归档、巡检线路复核和 GIS 工具集成。

## 上手

使用支持 MoonOSM 0.1.3 的 MoonBit 工具链。本项目验证过 `moonc 1.0.0-rc1+3c0520448` 和 `moon 0.1.20261126`。原生构建需要系统 C 工具链，Windows 需在配置了 Windows SDK 的 Visual Studio 开发终端运行。下载和基准脚本需要 Python 3，Linux 峰值内存计量使用 GNU time。

```sh
moon update
moon check
moon test
moon build --target native --release
moon run --target native examples/basic
python scripts/check_demo.py --target native
```

也可用 Node.js 执行 JavaScript 构建，将构建、测试和演示命令中的目标改为 `js`。两个 CLI 通过以下命令调用，输入文件和输出目录可换成实际路径。

```sh
moon run --target native cmd/main -- match --roads network.json --track trip.gpx --out result
moon run --target native cmd/prepare-osm -- region.osm.pbf network.json import-report.json
```

匹配生成 `report.json`、`matched.geojson` 和 `observations.geojson`。在 QGIS 等 GIS 中同时加载两个 GeoJSON 图层，以观测 ID 核对原始点、吸附点和路线。路线的 `first_point`、`last_point` 对应点图层的 `observation_id`。点图层以 `kind` 区分 `original` 和 `snapped`，包含孤立点和未匹配点。直接用浏览器打开 [离线对照页](viewer/index.html)，选择 JSON 报告与路线 GeoJSON，也能核对观测信息和输入诊断。

整数时间默认按 Unix 毫秒读取。时间列为 Unix 秒时传 `--time-unit s`。可用 `--radius-m`、`--transition-limit-m` 和 `--search-budget` 调整搜索。较大 PBF 可在 `prepare-osm` 命令末尾传 `--max-entities N`，默认上限为 200 万个节点、道路和关系合计。提高上限会增加内存占用。

使用 `--utc-offset-minutes` 指定行程途经区域在该日期的 UTC 偏移量，例如 UTC+8 为 `480`，UTC 为 `0`。一次匹配使用同一偏移量。跨夏令时切换的行程可按偏移量分段处理。

## 作为库使用

在 MoonBit 项目中运行 `moon add gywcs101/MoonMapMatch`，在使用它的包的 `moon.pkg` 中导入 `"gywcs101/MoonMapMatch" @matchlib`。完整的可执行入口见 [examples/basic](examples/basic/main.mbt)。已有路网可重复用于多条轨迹。程序也可以直接传入 `Array[Observation]`，通过 `MatchOptions` 配置候选半径、候选数、断采阈值、速度、最大转移长度及搜索预算。

```moonbit
let network = @matchlib.read_network(network_json)
let points = @matchlib.read_gpx(track_xml)
let report = network.match_track(points)
let geometry = report.to_geojson()
let observations = report.observations_geojson()
```

## 输入、输出与边界

| 项目 | 支持范围 |
| --- | --- |
| 轨迹 | GPX 1.0 和 1.1 的轨迹段、带表头的 UTF-8 CSV、程序点序列。CSV 坐标列支持 `longitude,latitude` 和 `lon,lat`（经度也可写作 `lng`），可附 `time`（或 `timestamp`）和 `segment`。结构完整的 GPX 可跳过缺失、无效或越界的轨迹点坐标，保持原有点序号。没有时区的 GPX 时间进入输入诊断，相关连接使用几何模式。XML 截断和 CSV 引号未闭合会报告输入错误。只含规划路线或独立航点的 GPX 需要导出实际记录的轨迹。 |
| 路网 | JSON v1 包含 `nodes`、`edges`、`turns`、`uncertain_edges`。有向道路带有端点 ID 和 WGS84 形状，节点 ID 决定连接关系。转向用 `no` 或 `only` 加有序边 ID 表达。距离采用区域等距近似。路网可覆盖单一地区，所有节点须在首节点经度 ±10°、纬度 ±3° 内。 |
| OSM | 区域 PBF、乘用车静态通行权限（含前向、后向）、双向与单行（含反向）、环岛、有明确禁行或默认阻挡乘用车的节点，以及节点和 via-way 静态转向限制。对节点转向支持同一车辆层级的按星期重复的单时段条件（含跨午夜）与 `none` 例外。只有相邻观测时间覆盖的整个区间处于同一规则状态才求值。跨开关时刻、缺时、缺偏移量、节假日、多时段表达式或其他动态道路权限使用静态基准并报告待核实。 |
| 结果 | JSON v1 按点保存原始观察、匹配位置或诊断，按相邻点保存有序道路、沿边距离、是否使用时间和通行约束状态。`first_point` 和 `last_point` 是零起始索引。CLI 的 `source_records` 对应 CSV 逻辑记录号（表头为 1）或 GPX 点序号。`input_issues` 保存拒绝或降级的记录及原始字段。坏坐标中断路线，坏时间和有位移的重复时间使用几何模式，时间倒序保留断点。GeoJSON 坐标顺序为经度、纬度。 |
| 使用范围 | 适用于区域乘用车历史行程，输入使用 WGS84 和同一地区的道路网络。 |

## 复现验收

```sh
python scripts/fixtures.py
moon build --target native --release
python scripts/check_demo.py --target native --seattle --bremen
python scripts/benchmark.py --target native
```

- **西雅图基准**使用 Newson–Krumm 公开的 7,531 个实车观测、路网和人工路线。脚本比较 1 秒原采样与 10 秒、30 秒抽稀，并记录有向路线错加与遗漏距离、覆盖率、进程耗时和峰值内存。
- **西雅图混合输入**从真实轨迹抽取 80 个点，加入缺时、离群点和长断采，保留人为设置的段界。脚本逐个核对索引和断点。终端打印结果目录，将其中 `seattle-mixed` 下的两个文件载入对照页。
- **Monaco OSM**从固定的 2024-01-01 快照重建，验证 8,353 条有向道路和 44 条禁行或转向序列。脚本用单行路 `944079968/2+` 构造位置已知的三点轨迹并断言结果。
- **街区混合案例**从仓库自制的 PBF 开始，校验方向权限、路桩、带条件例外的静态禁转、通行待核实标记、Unix 秒、重复时间和坏坐标断开。打开输出目录中的 `city-mixed` 可逐条复核。核心测试另用直线相隔约 133 米但需绕行约 1.42 公里的路网校验稀疏采样。
- **Bremen OSM**使用固定的 2024-01-01 快照，生成 256,147 条有向边及 1,979 条禁行或转向序列。`bremen-mixed` 用从真实道路几何采样的合成轨迹验证禁转绕行、缺时与坏记录。检查 `bremen-import.json` 可追溯导入诊断。
- **终版互操作案例**在同一份自制 PBF 和坐标上复跑 `city-during`、`city-outside`、`city-boundary` 和 `city-untimed`，核对直行、绕行和待核实状态。`gpx-recovered` 同时保留坏坐标前后的有效区间和源记录号，可在 GIS 中叠加载入该目录的两个 GeoJSON。

### 西雅图对照结果

Windows、Node.js、发布构建。误差按有向边顺序做长度加权对齐，用错加与遗漏的总长度除以参考路线长度。重复走错时该比例可超过 100%。两组每个间隔的点匹配覆盖率均为 100%，连接覆盖率另计。

| 采样间隔 | HMM / 最近道路误差 | HMM / 最近道路连接覆盖率 | HMM 耗时 | HMM 峰值内存 |
| --- | ---: | ---: | ---: | ---: |
| 1 秒 | 9.58% / 297.87% | 99.80% / 84.91% | 4.944 秒 | 1.91 GiB |
| 10 秒 | 3.17% / 82.92% | 98.14% / 90.17% | 3.827 秒 | 1.80 GiB |
| 30 秒 | 7.00% / 53.14% | 94.42% / 90.84% | 3.629 秒 | 1.80 GiB |

耗时包含读入、构建路网和写出。首尾采用路段 ID 对齐，统计口径与论文不同。单条实车路线可复核算法行为，其他地区的效果取决于路网、采样频率和 GPS 质量。

核心算法依据 [Newson–Krumm 论文](https://www.microsoft.com/en-us/research/publication/hidden-markov-map-matching-noise-sparseness/) 独立实现。本项目使用 MIT 许可证，输入数据、依赖和分发方式见 [第三方来源](THIRD_PARTY.md)。
