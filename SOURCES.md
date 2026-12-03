# 实现与来源

## 可独立核验的核心

| 部分 | MoonBit 实现 | 证据 |
| --- | --- | --- |
| GDSII 二进制 | 大端记录边界、Int32 XY、基 16 浮点数、ASCII、元素字段、确定性写回 | `src/binary.mbt`、`src/parser.mbt`、`src/writer.mbt`；已知字节向量与 gdstk 双向互读 |
| 层级模型 | 单元索引、引用检查、顶层选择、属性保留及错误定位 | `src/model.mbt`、`src/validation.mbt`；属性往返、无效引用及坏流检查 |
| 几何展开 | 单元变换合成、阵列父坐标步距、稳定实例路径、顶点面积与包围盒、预算与循环检测 | `src/geometry.mbt`；已知手算结果、多个种子生成的独立几何对照 |

变换顺序为先在局部坐标镜像，再旋转并缩放，最后平移。当父变换包含镜像时，子旋转角在合成时反号。AREF 的端点位移已经位于父坐标系，只对实例的局部几何施加该引用的旋转和镜像，阵列位移随父变换进入世界坐标。示例、手算断言和 gdstk 对照分别验证这套语义。

窗口查询位于 `src/window.mbt`。对选定图层和数据类型，从单元定义构建保守子树包围盒；将阵列行列范围按长边二分，用四个极端位置界定分块范围；仅进入候选块，在叶节点用实际变换后的顶点包围盒确认命中。缓存限制在一次请求中，避免可变版图模型导致缓存失效。单元、元素、顶点和分块检查计入工作预算。索引框为浮点运算留有余量，最终命中检查使用实际顶点。KLayout 的区域受限递归迭代器是已有同类能力的对照来源。可选的几何过滤位于 `src/window_intersection.mbt`，逐段收紧线段在窗口内的参数范围，并以奇偶射线穿越数判断窗口角点是否落在环内。额外边数计入预算。gdstk 的布尔交集用于独立对照有面积的窗口。

## 参考与许可

- gdstk 的 GDSII 文档和公开源码用于核对记录与变换语义。项目核心实现是 MoonBit，测试使用 gdstk 1.0.2 和 NumPy 独立生成输入并回读输出。gdstk 采用 Boost Software License 1.0。参考快照保留在本地研究目录，配套原始许可证和 SHA256 清单。
- MoonBit Core 提供数学、JSON 及标准类型。运行时不需要安装 gdstk 或 NumPy。MoonBit Core 使用 Apache-2.0。
- 项目包含 AI 辅助实现和文档。参赛者应可按上表和测试代码追溯空间变换、错误分支及对照方式。许可文件采用 Apache 官方 2.0 全文，项目权利人署名待本人确认。

主要参考

- [gdstk Library 文档](https://heitzmann.github.io/gdstk/library/gdstk.Library.html)
- [gdstk 项目及许可证](https://github.com/heitzmann/gdstk)
- [LayoutEditor GDSII 文档](https://layouteditor.org/layout/file-formats/gdsii)，用于核对 2048 字节尾部零填充
- [KLayout RecursiveShapeIterator](https://www.klayout.de/doc/code/class_RecursiveShapeIterator.html)
- [MoonBit Core](https://github.com/moonbitlang/core)
- [Apache License 2.0](https://www.apache.org/licenses/LICENSE-2.0)

## 生态重合复核

2026 年 12 月 3 日，Mooncakes 搜索 GDSII 返回 0 项，GDS 返回的 BioSeqs 与版图无直接关系。GitHub 的 GDSII MoonBit 检索找到 [tanglong2001-2/moonbit-gdsii](https://github.com/tanglong2001-2/moonbit-gdsii)，其 README、目录和公开 API 须纳入选题比较。现有仓库在 2026 年 10 月已公开。两者分别实现的功能有显著重合，详见[选题复核](docs/选题复核.md)。
