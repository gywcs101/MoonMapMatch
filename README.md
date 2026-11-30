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

匹配生成 `report.json` 和 `matched.geojson`。直接用浏览器打开 [离线对照页](viewer/index.html)，选择这两个文件。点击点或输入序号可以核对原始坐标、时间、道路 ID 和偏移距离。“下一个断点”会跳到下一处诊断。页面加载本地脚本和样式，无需地图服务器。

## 作为库使用

在 MoonBit 项目中运行 `moon add gywcs101/MoonMapMatch`，在使用它的包的 `moon.pkg` 中导入 `"gywcs101/MoonMapMatch" @matchlib`。完整的可执行入口见 [examples/basic](examples/basic/main.mbt)。已有路网可重复用于多条轨迹。程序也可以直接传入 `Array[Observation]`，通过 `MatchOptions` 配置候选半径、候选数、断采阈值、速度、最大转移长度及搜索预算。

```moonbit
let network = @matchlib.read_network(network_json)
let points = @matchlib.read_gpx(track_xml)
let report = network.match_track(points)
let geometry = report.to_geojson()
```

## 输入、输出与边界

| 项目 | 支持范围 |
| --- | --- |
| 轨迹 | GPX 1.1 的轨迹段、带表头的 UTF-8 CSV、程序点序列。CSV 用 `longitude,latitude`，可附 `time` 和 `segment`。`time` 为带时区的 ISO 8601 时间或整数 Unix 毫秒，可留空。输出保存 WGS84 坐标、原始顺序、分段标识和毫秒时间。 |
| 路网 | JSON v1 包含 `nodes`、`edges`、`turns`、`uncertain_edges`。有向道路带有端点 ID 和 WGS84 形状，节点 ID 决定连接关系。转向用 `no` 或 `only` 加有序边 ID 表达。距离采用区域等距近似。路网可覆盖单一地区，所有节点须在首节点经度 ±10°、纬度 ±3° 内。 |
| OSM | 区域 PBF、乘用车基本通行权限、双向与单行（含反向）、环岛、节点及一条或多条 via-way 经过的静态限制。条件式限制和解析不唯一的关系列入导入报告，经过识别出的相关道路时结果标记为通行约束待核实。 |
| 结果 | JSON v1 按点保存原始观察、匹配位置或诊断，按相邻点保存有序道路、沿边距离、是否使用时间、以及通行约束状态。`first_point` 和 `last_point` 是零起始索引。GeoJSON 坐标顺序为经度、纬度。连接线为推断结果，断点间留空。 |
| 使用范围 | 适用于区域乘用车历史行程。实时导航、其他交通方式、条件式规则求值、全国路网和浏览器内匹配属于后续范围。 |

## 复现三类验收

```sh
python scripts/fixtures.py
moon build --target native --release
python scripts/check_demo.py --target native --seattle
python scripts/benchmark.py --target native
```

- **西雅图基准**使用 Newson–Krumm 公开的 7,531 个实车观测、路网和人工路线。脚本比较 1 秒原采样与 10 秒、30 秒抽稀，并记录有向路线错加与遗漏距离、覆盖率、进程耗时和峰值内存。
- **西雅图混合输入**从真实轨迹抽取 80 个点，加入缺时、离群点和长断采，保留人为设置的段界。脚本逐个核对索引和断点。终端打印结果目录，将其中 `seattle-mixed` 下的两个文件载入对照页。
- **Monaco OSM**从固定的 2024-01-01 快照重建，验证 8,353 条有向道路与 40 条转向序列。脚本用单行路 `944079968/2+` 构造位置已知的三点轨迹并断言结果。核心测试另覆盖逆行、平行道路、多段禁转及 `only` 中途偏离。

### 西雅图对照结果

Windows、Node.js、发布构建。误差按有向边顺序做长度加权对齐，用错加与遗漏的总长度除以参考路线长度。重复走错时该比例可超过 100%。两组每个间隔的点匹配覆盖率均为 100%，连接覆盖率另计。

| 采样间隔 | HMM / 最近道路误差 | HMM / 最近道路连接覆盖率 | HMM 耗时 | HMM 峰值内存 |
| --- | ---: | ---: | ---: | ---: |
| 1 秒 | 9.58% / 297.87% | 99.80% / 84.91% | 3.876 秒 | 1.91 GiB |
| 10 秒 | 2.68% / 74.78% | 98.14% / 87.78% | 2.863 秒 | 1.80 GiB |
| 30 秒 | 7.00% / 50.55% | 94.42% / 88.45% | 2.879 秒 | 1.80 GiB |

耗时包含读入、构建路网和写出。首尾采用路段 ID 对齐，统计口径与论文不同。单条实车路线可复核算法行为，其他地区的效果取决于路网、采样频率和 GPS 质量。

核心算法依据 [Newson–Krumm 论文](https://www.microsoft.com/en-us/research/publication/hidden-markov-map-matching-noise-sparseness/) 独立实现。本项目使用 MIT 许可证，输入数据、依赖和分发方式见 [第三方来源](THIRD_PARTY.md)。
