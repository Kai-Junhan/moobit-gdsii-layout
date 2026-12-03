# moobit-gdsii-layout

用 MoonBit 读取、写入和展开 GDSII 层级版图。可检查单元关系，从某个顶层单元提取带实例路径的几何，并将支持的模型重新写成可被独立工具读取的 GDSII 文件。

## 快速运行

使用 MoonBit `1.0.0-rc1+3c0520448`（`moon 0.1.20261126`）和 Node.js 24。在项目根目录执行：

```sh
moon build --target js --release
node scripts/gds.mjs inspect examples/chip.gds
node scripts/gds.mjs inventory examples/chip.gds TOP
node scripts/gds.mjs flatten examples/chip.gds TOP
node scripts/gds.mjs query examples/chip.gds TOP 1 0 1200 1000 2000 1400 150
```

示例含三个单元。顶层放置两个 TILE，每个 TILE 是 4×3 的 UNIT 阵列。展开得到 48 个多边形、24 条路径、24 个文字对象。多边形面积之和为 10,560,000 DBU²，包围盒为 (0, −100) 至 (8500, 4400) DBU。[随附预览](examples/chip.svg)仅画多边形。

`inventory INPUT TOP [MAX_WORK]` 适合确定后续要查询的图层和数据类型。示例返回 3 个可达单元定义、27 个单元实例和 4 条图层记录。每条记录列出 `layer`、`datatype`、`kind` 和十进制字符串 `count`。对 `text` 类型，`datatype` 对应 TEXTTYPE。计数包含重合实例。

```sh
node scripts/gds.mjs create examples/chip.json examples/rebuilt.gds
node scripts/gds.mjs roundtrip examples/chip.gds examples/normalized.gds
node scripts/render-svg.mjs examples/chip.gds TOP examples/preview.svg
```

三个写文件命令均要求目标路径尚不存在。命令失败时返回非零状态和 JSON 错误。`inspect` 输出 `library` 和 `top_cells`，`create` 接收其中的 `library` 对象。可为 `flatten` 追加一个正整数工作预算，例如 `flatten examples/chip.gds TOP 5000`。

## 按窗口查询

`query INPUT TOP LAYER DATATYPE MIN_X MIN_Y MAX_X MAX_Y [MAX_WORK] [--geometry]` 返回指定图层和数据类型下、世界坐标包围盒与闭合窗口相交的完整多边形。窗口用 DBU，可输入小数。结果含来源单元、实例路径和访问计数。查询按单元缓存子树和多边形的包围盒，对 AREF 的行列范围分块剪枝，也会在单元内跳过包围盒远离窗口的多边形，省去逐顶点变换。

默认以多边形包围盒判断相交。加 `--geometry` 后，候选还需通过实际多边形的边界接触或奇偶填充内点判断，可过滤斜边和凹陷留下的包围盒误命中。两种模式均包含边界接触，并返回完整多边形。几何判断使用 Double 坐标，极接近边界的结果受浮点精度影响。

```sh
node scripts/gds.mjs query examples/chip.gds TOP 1 0 1200 1000 2000 1400 150 --geometry
node scripts/render-svg.mjs examples/chip.gds TOP examples/window.svg --window 1 0 1300 1100 1900 1300 150
```

窗口预览使用相同的几何查询。SVG 按给定窗口裁剪显示，保留命中多边形的完整顶点和实例路径。窗口的宽和高均须大于零。无命中时生成空白预览。

PATH 与 TEXT 仍可用 `flatten` 查看。查询检查循环、深度和预算，失败时返回错误。大窗口或密集重叠阵列仍可能触发预算。

对同一顶层和图层执行一组抽检时，将窗口写成 JSON 数组。例如保存以下内容为 `windows.json`。

```json
[
  {"min_x": 1300, "min_y": 1100, "max_x": 1900, "max_y": 1300},
  {"min_x": 3700, "min_y": 2100, "max_x": 4300, "max_y": 2300}
]
```

```sh
node scripts/gds.mjs query-batch examples/chip.gds TOP 1 0 windows.json 150 --geometry
```

返回的 `results` 与窗口一一对应，每项包含命中与工作量计数。预算适用于整个批次。

如果需要同时查看多个图层，将图层和数据类型写入 `layers.json`，例如 `[{"layer":1,"datatype":0},{"layer":2,"datatype":0}]`。使用同一个窗口文件运行：

```sh
node scripts/gds.mjs query-layers examples/chip.gds TOP layers.json windows.json 200 --geometry
```

每个窗口返回所有选中图层的多边形。每个多边形保留自己的图层、数据类型和实例路径。

## 导出版图片段

```sh
node scripts/gds.mjs extract examples/chip.gds TOP 1 0 1300 1100 1900 1300 window.gds 150
```

`extract INPUT TOP LAYER DATATYPE MIN_X MIN_Y MAX_X MAX_Y OUTPUT [MAX_WORK]` 用实际几何判断相交，并把命中的完整多边形写入名为 `TOP`（对应命令中的顶层单元名）的单一单元。输出保留源单位、世界坐标、图层、数据类型和多边形属性。所有命中以 BOUNDARY 写入，包括源 BOX。窗口只用于选择多边形，实例路径可通过同窗口的 `query --geometry` 查看。无命中时写入空单元。

每个结果坐标必须已是原 DBU 网格上的 Int32 整数，超范围或分数坐标会带实例路径报错。直角旋转直接变换坐标。一般旋转和分数阵列间距仍使用 Double，计算结果若有小数，导出会失败。输出上限为 16 MiB 和 100 万条记录，目标路径须尚不存在。

## MoonBit API

包路径为 `gdsii-layout/src`。本地依赖者可调用 `parse`、`write`、`validate`、`top_cells`、`flatten`、`query_polygon_window`、`extract_polygon_window`、`polygon_area` 和 `polygon_bounds`。其中 `extract_polygon_window` 返回可交给 `write` 的 Library。二进制编解码、语义检查与层级几何都在 `src/`。Node.js 负责命令行文件输入和输出。gdstk 与 NumPy 用于独立测试。

`query_polygon_windows` 适用于对同一顶层、图层和数据类型查询多个区域。批量 API 只建立一次单元包围盒索引，按输入顺序返回结果，包括空窗口与重复窗口。`work_used` 是 `index_work_used` 与各窗口工作量之和，其中每个窗口至少计一个工作单位。预算不足时整批返回错误。

当一个窗口要对照多个图层时，`query_polygon_windows_on_layers` 接收一组 `LayerFilter::new(layer, datatype)`。每个窗口返回所有选中图层的完整命中，同一轮层级遍历处理各图层。结果保留原遍历顺序，图层过滤条件不可重复。

`layout_inventory` 按图层、数据类型和元素种类统计所选顶层下的实例数量。它在引用图上计算每个单元的总引用次数，只遍历可达的定义，保留重叠和重复实例的计数。统计使用任意精度整数，JSON 用十进制字符串保存这些计数。

- 支持 BOUNDARY、BOX、PATH、TEXT、SREF、AREF 与支持元素的属性。读入时检查记录长度、类型、必需字段、坐标和引用目标。遇到不支持的记录会明确报错。
- 读入兼容 `ENDLIB` 后补零至下一个 2048 字节边界的文件。写入采用固定时间戳和确定记录顺序，省略尾部填充。原始时间戳及跨元素类型的原记录顺序不会保留。
- 展开用数据库单位（DBU）。`user_unit` 表示 1 DBU 对应的用户单位数，`precision` 表示 1 DBU 对应的米数。阵列步距按位移除以列数或行数计算，允许分数步距。
- AREF 原点和端点均按有符号 Int32 DBU 编码，两点间位移可以超出 Int32。普通阵列的 JSON 继续用 `column_span` 和 `row_span`。较宽的阵列用 `array_endpoints` 保存绝对 `column` 和 `row` 端点，此时两个 span 字段均为零。MoonBit 调用方可用 `Reference::with_array_endpoints` 自动选择表示。
- 支持相对旋转、缩放、镜像和嵌套阵列。绝对 STRANS 标记可读写，展开遇到该标记会报错。展开检查循环、深度和工作量，工作量按单元实例、元素和顶点计数。
- PATH 输出中心线、宽度和端部扩展，负 WIDTH 表示宽度随层级不变。包围盒与面积只统计多边形，重叠部分按元素分别计入。无多边形时包围盒是 `null`。
- 默认输入上限 16 MiB、记录上限 100 万、展开深度 64、展开工作量 100 万。此版本覆盖上述 GDSII 子集，完整记录集、路径轮廓和版图规则检查尚未实现。

## 测试与许可

```sh
moon test --target js
moon test --target wasm-gc
python -m pip install -r tests/requirements.txt
python scripts/acceptance.py
```

验收程序检查格式、两个后端、示例构建、解析、展开、回写、SVG 结构、错误退出和 gdstk 双向互读。详细结果与输入文件置于 `validation/runs/`。见[验收手册](docs/验收手册.md)和[实现与来源](SOURCES.md)。

项目使用 [Apache-2.0](LICENSE)。
