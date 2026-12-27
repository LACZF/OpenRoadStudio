# OpenROAD Studio 全流程打包与工程框架设计文档

> 状态：**待评审确认**（确认后开始实施）  
> 目标版本：OpenROAD Studio / HarmonyOS PC  
> 关联代码：`ohos/OpenROADViewer`、`tools/install`、`flow/`、`tools/OpenROAD`、`tools/yosys`

---

## 1. 背景、目标与范围

### 1.1 背景

当前 OpenROAD Studio 已具备工作台能力（文件树、编辑器、终端、Git、OpenROAD GUI、搜索/设置等），但运行 ORFS 流程仍依赖设备上的外部环境（`harmonbrew`/宿主机路径、`make`、`bash`、`python3`、PDK、OpenROAD/Yosys/KLayout 等）。新用户无法仅安装 HAP 就完成 RTL → GDS 全流程，也无法通过一个示例工程快速创建自己的工程。

现有 `TermAssets` 已有成熟的 rawfile 资源解包模式：将 `rawfile/term/manifest.txt` 中的 zsh/git/lib 解包到应用沙箱 `filesDir/term`，通过 `orpty.chmod` 赋予可执行权限并以便携环境变量启动。本次设计沿用并扩展这一机制。

### 1.2 目标

1. **全量工具与脚本进包**：把 ORFS RTL → GDS 流程需要的工具、运行库、脚本、PDK 数据打进软件包，安装后在应用沙箱内独立完成全流程，不依赖宿主机 `harmonbrew`/系统工具/网络。
2. **内置可运行示例工程**：打包一个基于 `sky130hd` 的 `gcd`（或同类小型设计）示例工程，首次启动后无需任何配置即可运行 `RTL → GDS` 并产生结果。
3. **工程框架**：支持用户以示例工程为模板创建新工程；工程目录、配置、构建产物、流程状态清晰分离。
4. **外部 PDK / RTL 支持**：支持引用或导入外部 PDK（ORFS platform 目录）和外部 RTL/SDC 文件；权限、路径、校验、缺失恢复均有明确处理。
5. **流程执行体验**：在应用内提供按阶段运行全流程、查看日志/进度、取消任务、查看产物（最终 GDS/DEF/报告）的能力；同时保留终端内 `make` 命令路径。
6. **可维护的资产构建管线**：宿主机侧用脚本生成可复现的资产包、清单（manifest）、校验和，并自动生成体积报告；应用中按版本增量解包。
7. **帮助与离线文档中心**：在帮助菜单/帮助中心提供「工程示例使用指导」，并内置 OpenROAD-flow-scripts、OpenROAD、OpenSTA、Yosys 等离线文档入口，用户无需联网即可查阅。

### 1.3 非目标（本期不做）

- 不修改 ORFS 上游 flow 语义（不改 TclContract / MakefileContract 规则；仅做必要的运行环境适配 patch，且可追踪）。
- 不实现云端/网络下载 PDK、不实现账号/团队协作。
- 不在本期实现自动布局布线结果编辑、版图绘制或自定义 PDK 图形化编辑器。
- 不追求所有 PDK 的所有 `drc`/`lvs` Ruby 版图脚本；Python deck 与 `all` 主流程覆盖为必须。
- 不在本期重构已有编辑器/Git/终端架构。
- 不做在线文档抓取/账号同步；帮助文档随包离线提供，外链在文档内保留但不作为运行依赖。

---

## 2. 现状与约束分析

### 2.1 现有应用能力

- `ohos/OpenROADViewer`：ArkTS 工作台，沙箱目录为 `ctx.filesDir`，应用已声明 `ohos.permission.CUSTOM_SANDBOX` 启动时申请家目录访问；支持系统文件选择器（picker）URI 持久化授权。
- `TermAssets.ets`：已有 rawfile manifest 解包流程，entry 标记 `.ready`，可执行文件 `chmod 0755`，环境通过 `zdotdir`/`LD_LIBRARY_PATH`/`PATH` 注入。
- `liborpty.so`：已具备 `posix_openpt + fork + exec`、`chmod`、`run(cwd,args,binRoot,home,timeout)` 等能力；终端为真实 pty shell。
- 文件/目录访问通过 `LocalFs` 的 realPath 与 picker 授权；git 已支持通过打包 git 执行。

### 2.2 HarmonyOS 沙箱的关键约束

| 约束 | 影响 | 设计对策 |
|---|---|---|
| 应用沙箱内不能依赖宿主机 `/usr/bin/env`、`/bin/bash`、`/storage/Users/...` 路径 | ORFS 脚本 `#!/usr/bin/env bash` / `#!/usr/bin/env python3`、`SHELL := /usr/bin/env bash`、二进制 RUNPATH 指向 harmonbrew 路径均会失败 | 运行时全部放沙箱；解包时重写脚本 shebang；make 命令行覆盖 `SHELL`；统一设置 `LD_LIBRARY_PATH`/`PYTHONHOME`/`PATH`；构建期清理 RUNPATH 依赖 |
| 沙箱可执行文件需在应用私有目录并 chmod | rawfile 不能直接执行，首次启动需解包 | 版本化目录 `files/orfs-runtime/<version>`，原子解包 + `.ready` + 校验 manifest |
| `orpty.run` 为同步阻塞调用，20s 超时 | 无法承载完整 RTL→GDS 长流程的日志流式输出、取消、阶段进度 | 新增异步进程执行模块 `liborfsproc.so`（或扩展 `liborpty`），支持 spawn/stdout/stderr 回调/取消/退出码 |
| 应用文件系统/授权边界 | 外部 PDK/RTL 可能位于 picker 授权目录或家目录 | 统一解析为真实路径；保存 URI + 持久化授权；失效时提示重新选择 |
| HAP 包体积/安装体验 | 工具+多 PDK 体积大，首次解包耗时 | 分组件压缩归档、按需解包、可选裁剪/扩展包、进度界面、磁盘空间预检 |

### 2.3 ORFS 流程对运行环境的真实依赖（现状盘点）

主流程目标 `all: check-yosys check-openroad synth floorplan place cts route finish`。

| 组件 | 位置/现状 | 说明 |
|---|---|---|
| OpenROAD | `tools/install/OpenROAD/bin/openroad`（约 138MB，ELF aarch64 musl 动态链接，未 strip） | 流程核心，链接大量 Qt5/Boost/Abseil/Coin/SCIP/OpenBLAS 等共享库 |
| OpenSTA | `tools/install/OpenROAD/bin/sta`（约 15MB） | 依赖同一运行库 |
| Yosys / abc | `tools/install/yosys/bin/yosys`（约 40MB）、`yosys-abc`（约 27MB） | 逻辑综合 |
| Python3 + 模块 | harmonbrew python3.15；`defaults.py` 依赖 `yaml`；`def2stream.py`/DRC/LVS 依赖 `klayout`/`pya`（site-packages 约 77MB）；其余脚本大多依赖 stdlib | 必须打包 CPython、stdlib、必要 site-packages |
| Shell/构建工具 | 当前依赖 harmonbrew `bash`、`make`、`tclsh`、coreutils 等 | Makefile 要求 bash；脚本调用 `mkdir/cp/rm/find/grep/sed/awk/realpath/dirname/basename/tee/sort/chmod` 等 |
| 流程脚本 | `flow/Makefile`、`flow/scripts/*`、`flow/util/*`、`flow/scripts/memories/*` | 体积小（数 MB），需保留目录相对结构；`variables.mk`、`defaults.py` 等被 Makefile 直接调用 |
| PDK/Platform | `flow/platforms/*`：`sky130hd`(约20MB，含 lib 12MB/lef 2.1MB/gds 3.9MB)、`nangate45`(约10.7MB)、其余平台合计约 800MB | 示例选 `sky130hd`；外部 PDK 采用 ORFS platform 目录契约（见 §6.3） |
| GDS 合并 / DRC / LVS | `flow/util/def2stream.py` 通过 `import pya` 使用 KLayout Python API；`klayout_drc.py`/`klayout_lvs.py` 使用 `klayout.db`/`klayout.rdb` | `all` 的 GDS 输出由 Python KLayout 模块完成，不强制需要 KLayout CLI；Ruby deck 需 CLI，本期作为可选 |
| 示例工程 | `flow/designs/sky130hd/gcd/config.mk` + `constraint.sdc` + `flow/designs/src/gcd/gcd.v` | 小型、完整可跑，适合作为内置示例 |

ORFS 已原生支持工程在 ORFS 树外运行：
`make --file=<flow>/Makefile DESIGN_CONFIG=<project>/config.mk ...`，且提供 `DESIGN_HOME`、`PLATFORM_HOME`、`PLATFORM_DIR`、`WORK_HOME`、`OPENROAD_EXE`、`YOSYS_EXE`、`OPENSTA_EXE`、`PYTHON_EXE`、`KLAYOUT_CMD` 等变量覆盖点，这是工程框架的基础。

---

## 3. 总体架构

```
┌──────────────────────── OpenROAD Studio HAP ─────────────────────────┐
│ ArkUI 工作台                                                          │
│  ├─ ProjectPanel / TemplateGallery（示例工程、创建工程、最近工程）     │
│  ├─ FlowPane（阶段列表、运行/停止、日志、产物、报告）                   │
│  ├─ 现有 Explorer/Editor/Terminal/Git/Diff 等                         │
│  └─ ArkTS 服务层                                                       │
│       ├─ OrfsAssets（runtime/pdk/template 解包、版本、校验）            │
│       ├─ ProjectService（project.json、模板复制、外部 PDK/RTL、校验）   │
│       ├─ OrfsConfig（生成 design-config.mk、环境变量构建）              │
│       └─ FlowRunner（阶段命令编排、日志、取消、状态持久化）             │
├───────────────────────────────────────────────────────────────────────┤
│ NAPI: liborfsproc.so（异步 spawn / 流式日志 / kill / 退出码）           │
│ 现有 liborpty.so（终端/run）、liborrender.so、liborsterm.so             │
└───────────────────────────────────────────────────────────────────────┘
        │ 解包到 filesDir 后 fork/exec（沙箱内）
        ▼
┌──────────────────────── filesDir（应用沙箱）─────────────────────────┐
│ term/                    现有 zsh/git 运行时                           │
│ orfs-runtime/<ver>/      bin/ lib/ python/ share/ flow/ manifest.json  │
│ orfs-pdk/<platform>/     内置 PDK（或位于 orfs-runtime/flow/platforms） │
│ orfs-examples/<id>/      可写示例工程副本                               │
│ projects/<name>/         用户工程（或用户 picker 选择的目录）           │
│ cache/                   解包临时目录（失败可清理）                     │
└───────────────────────────────────────────────────────────────────────┘
        │ 可通过终端或 FlowRunner 执行
        ▼
   bash/make/python3/openroad/yosys/sta → 工程 build/{results,logs,reports,objects}
```

### 3.1 分层职责

1. **资产层**：HAP rawfile 中的压缩资产（runtime、PDK packs、template packs）及 `manifest.json`；由宿主机构建脚本生成。
2. **运行时层**：`OrfsAssets` 解包/校验/版本切换；构造可复现环境变量；提供沙箱内可执行路径。
3. **工程层**：`ProjectService` 管理工程配置、模板实例化、外部 PDK/RTL 绑定与校验；生成 `build/generated/design-config.mk`。
4. **执行层**：`FlowRunner` 调用 `make` 分阶段执行、采集日志、更新阶段状态、管理取消/重试/清理；原生 `liborfsproc.so` 提供异步进程能力。
5. **交互层**：Flow 面板、工程/模板面板、产物打开（GDS/DEF/报告）、终端快捷命令。

---

## 4. 资产打包设计

### 4.1 资产组成与运行时目录

建议运行时根目录（解包后）：

```
orfs-runtime/<runtimeVersion>/
  bin/
    openroad, sta, yosys, yosys-abc, python3, tclsh, bash, make,
    env? (不依赖 /usr/bin/env), busybox/toybox 或按需命令集合,
    orfs-env (环境初始化脚本), orfs-run (终端快捷入口)
  lib/                # openroad/yosys/python/bash 等二进制依赖的 .so 全集
  python/
    lib/python3.15/   # 精简 stdlib
    lib/python3.15/site-packages/  # yaml, klayout, pya（按需裁剪）
  share/              # 运行期数据（terminfo、tcl、模板等）
  flow/
    Makefile
    scripts/
    util/
    platforms/        # 内置 PDK（也可以拆到 orfs-pdk 按需解包）
  manifest.json       # 版本、文件列表、大小、sha256、exec 位、压缩包索引
  .ready              # 解包完成标记（含版本/校验摘要）

orfs-help/<helpVersion>/   # 帮助中心离线文档（可由 rawfile/help 解包）
  index.html / manifest.json / toc.json
  studio/example-guide.html
  orfs/…  openroad/…  opensta/…  yosys/…
```

说明：
- **PDK 存放**：内置 PDK 统一映射为 ORFS platform 目录。逻辑上展示为 `orfs-pdk/<platform>`，物理上可位于 `orfs-runtime/<ver>/flow/platforms/<platform>`（保持 ORFS 默认查找兼容）或独立目录并由环境变量 `PLATFORM_HOME` 指向。推荐独立 `orfs-pdk/<platform>`，由环境注入 `PLATFORM_HOME=<files>/orfs-pdk`，避免 runtime 版本升级导致 PDK 重复打包/丢失。
- **脚本层**：原样保留 `flow/Makefile`、`scripts/`、`util/` 相对结构；另增少量受控适配（见 §5.3）。

### 4.2 组件与体积估算（用于构建期预算）

| 组件 | 估算体积（未压缩） | 备注 |
|---|---:|---|
| OpenROAD + STA | ~153MB | 可 strip 减小；依赖库另计 |
| Yosys + abc | ~68MB | |
| 运行库（Qt/Boost/Abseil/Coin/SCIP/OpenBLAS 等） | 约 150–300MB | 需 `readelf -d` 递归收集实际 NEEDED 集合 |
| Python3 + stdlib + yaml + klayout/pya | 约 120–180MB | stdlib 可裁剪到流程所需模块；klayout 约 77MB |
| bash/make/tclsh/coreutils | 约 20–40MB | 可优先精简命令集合 |
| flow 脚本（不含 designs） | < 10MB | |
| 帮助/离线文档（ORFS/OpenROAD/OpenSTA/Yosys + 示例指南，转换后 HTML） | 约 5–15MB | 源文档约 10MB，剔除非必要图片/测试后更小 |
| 内置 PDK `sky130hd` | ~20MB | 示例所需 |
| 其余 PDK（`nangate45` ~11MB、`asap7` ~223MB、`sky130hs` ~109MB、`gf180` ~110MB、`ihp-sg13g2` ~96MB、`sky130ram` ~214MB、`gt2n` ~16MB 等） | 全量约 800MB | 作为扩展 PDK pack，是否全量进包见待确认项 |

构建脚本必须输出实际体积报告；压缩归档后需实测 HAP 体积与安装时间。默认推荐策略：
- **核心包**：完整 runtime + `sky130hd` + `nangate45` + 示例工程；
- **PDK 包**：其余 ORFS 公共平台作为可选 `pdk-pack-<name>` 资产（可随同一 HAP 提供或按构建 profile 选择性打入），由 manifest 控制按需解包；
- 若最终要求“全部 PDK 都在同一安装包”，构建 profile 支持 `full-pdk` 一次性打入并给出体积/首次解包耗时评估。

### 4.3 压缩与解包格式

- HAP rawfile 中按 `runtime`、`pdk/<name>`、`examples/<id>` 分块存放压缩归档（`.tar.gz` 或带自定义清单的压缩块），避免一次解包全部大文件；`manifest.json` 描述每个归档的大小、sha256、解压后目录、exec 位。
- 需要原生解压能力：在 `liborfsproc.so`（或独立 `liborfsassets.so`）中集成 zlib/minizip 或调用打包的 `tar/gzip`（推荐原生 zlib，避免启动提前依赖外部二进制）；解压过程在后台线程执行，分批回调进度，避免阻塞 ArkUI 主线程。
- 解压策略：
  1. 计算所需磁盘空间，不足时提示清理/更换位置；
  2. 解压到 `cache/<component>.tmp-<uuid>`；
  3. 完成并校验文件数/sha256 摘要后原子 rename 到目标版本目录；
  4. 写入 `.ready`；失败清理临时目录并允许重试；
  5. 只解包当前工程所需组件（runtime 必需；PDK 在打开工程/首次运行流程时按需解包；template 按需）。

### 4.4 宿主机资产构建管线

新增 `ohos/orfs-assets/`（或 `ohos/packaging/orfs/`）脚本目录与 Makefile 目标：

```
ohos/orfs-assets/
  collect_runtime.py      # 收集二进制、依赖 .so 闭包、脚本、python 运行库
  collect_pdk.py          # 收集 flow/platforms/<platform> 并生成 pdk manifest
  export_example.py       # 从 flow/designs 导出示例模板
  build_help.py           # 转换/打包离线帮助文档（Markdown/RST → HTML + 目录 + 图片）
  patch_runtime.py        # shebang/配置适配、文档/测试剔除、符号 strip 策略
  pack_assets.py          # 压缩归档 + manifest.json + 体积校验
  verify_runtime.py       # 在宿主 staging 目录模拟沙箱环境运行 smoke
```

构建流程：
1. 从 `tools/install` 取 OpenROAD/STA/Yosys 二进制；用 `readelf -d` 递归解析共享库依赖，复制到 runtime `lib/`，排除不可用的绝对 RUNPATH 依赖；若 musl 加载仍受 RUNPATH 影响，使用 `patchelf` 或通过 `LD_LIBRARY_PATH` + smoke test 验证。
2. 收集 CPython（stdout 需确认可移植前缀配置），复制 stdlib 与 `yaml`/`klayout`/`pya`；设置运行时 `PYTHONHOME`/`PYTHONPATH` 指向解包目录，避免引用 `/storage/Users/...`。
3. 收集 bash/make/tclsh 及所需 coreutils/toybox 命令；测试在干净环境（仅 runtime `PATH`/`LD_LIBRARY_PATH`/`PYTHONHOME`）下可运行。
4. 复制 `flow/` 的 `Makefile`、`scripts/`、`util/`（不含 `designs/`、`test/`、大体积非运行时文档、无用 log/object）；对脚本 `#!/usr/bin/env bash`、`#!/usr/bin/env python3` 等 shebang 做可追踪适配（见 §5.3）。
5. 复制/导出 PDK、示例模板；生成工程示例使用指南，并把 ORFS/OpenROAD/OpenSTA/Yosys 文档转换/整理为离线帮助包（记录工具文档对应的版本/commit），生成 `manifest.json` 与 sha256。
6. 在宿主 staging 目录解包并运行最小 smoke：`bash --version`、`make --version`、`python3 -c "import yaml, klayout"`、`openroad -version`、`yosys -V`、以及后续 `gcd` 全流程回归。
7. 产物输出到 `ohos/OpenROADViewer/entry/src/main/resources/rawfile/orfs/`（或按 profile 拆包），并更新 HAP 构建脚本。

Makefile 目标建议：`ohos-orfs-assets`、`ohos-orfs-assets-full`、`ohos-orfs-verify`、`ohos-viewer`（后置依赖 assets 检查）。

---

## 5. 运行时解包与环境设计

### 5.1 版本与生命周期

- runtime、PDK、template 各自有版本号，写入 manifest；runtime 版本来自 ORFS/工具版本摘要（如 `orfs-<shortHash>-tools-<id>`）。
- 解包根：`filesDir/orfs-runtime/<runtimeVersion>/`、`filesDir/orfs-pdk/<platform>/`、`filesDir/orfs-examples/<id>/`。
- 升级应用时：新 runtime 解包到新版本目录，旧版本在下次启动或设置中清理；工程 manifest 记录创建时的 `runtimeVersion` 和 `templateVersion`，升级不自动改写用户工程，仅提示可用新 runtime 运行。
- 建议在设置页提供“运行时状态/占用空间/清理缓存/重新解包”入口。

### 5.2 运行环境构造（`OrfsEnv`）

FlowRunner 和终端执行 ORFS 命令时统一注入：

| 变量 | 值/说明 |
|---|---|
| `PATH` | `<runtime>/bin` 优先，后接系统 `/system/bin` 等最小集合 |
| `LD_LIBRARY_PATH` | `<runtime>/lib` |
| `PYTHONHOME` / `PYTHONPATH` | `<runtime>/python` / `<runtime>/python/lib/python3.15` + site-packages |
| `TMPDIR` | `<project>/build/tmp`（确保可写，避免依赖系统 `/tmp`） |
| `HOME` | 应用允许的沙箱 home（保持与现有终端一致） |
| `LANG` / `LC_ALL` | `C` / `C.UTF-8`（保证 Make/正则/Tcl 解析稳定） |
| `FLOW_HOME` | `<runtime>/flow` |
| `PLATFORM_HOME` | `<pdkRoot>`（内置 `files/orfs-pdk`；或 runtime flow/platforms） |
| `PLATFORM_DIR` | 外部 PDK 时指向外部 platform 目录（见 §6.3） |
| `DESIGN_HOME` | `<project>` |
| `WORK_HOME` | `<project>/build` |
| `OPENROAD_EXE` / `OPENSTA_EXE` / `YOSYS_EXE` | runtime `bin` 内绝对路径 |
| `PYTHON_EXE` | `<runtime>/bin/python3`（绝对路径） |
| `SHELL` | `<runtime>/bin/bash`（make 命令行覆盖，避免 Makefile 内 `SHELL := /usr/bin/env bash`） |
| `KLAYOUT_CMD` | 可选：runtime 内包装脚本/CLI；`all` 不强制，Python deck 使用 klayout 模块 |
| `NUM_CORES` | 默认设备可用核数/上限（可配置，见 §11） |
| `QT_QPA_PLATFORM` | 非 GUI 阶段按需设 `minimal`/`offscreen`（若 OpenROAD 启动检查）；GUI 仍走现有 viewer 机制 |

**关键点：**
- `orpty.run`/`FlowRunner` 传入环境时需合并而非清空基础 env（保留 HOME、授权相关变量）；所有路径必须为真实绝对路径。
- `flow/Makefile` 的 `SHELL := /usr/bin/env bash` 需通过 make 命令行参数 `SHELL=<runtime>/bin/bash` 覆盖；同时 `UNSET_AND_MAKE` 内部 `bash -c`、`synth.sh`、`flow.sh` 等依赖 `PATH` 中的 `bash`。
- 所有直接以 `#!/usr/bin/env ...` 启动的脚本在资产准备/解包阶段重写 shebang 为解包后的绝对解释器路径（bash/python3）；重写记录在 manifest 的 patched 字段，避免误改非脚本文件。

### 5.3 ORFS 脚本适配清单（受控 patch）

| 适配点 | 方式 |
|---|---|
| 脚本 shebang | 构建期或解包期将 `#!/usr/bin/env bash` / `#!/usr/bin/env python3` 替换为解包路径下的解释器绝对路径（解包路径已知时执行，manifest 记录） |
| Makefile `SHELL` | 命令行 `SHELL=<runtime>/bin/bash`；必要时仅在打包副本中提供 runtime-aware 覆盖（不修改上游源码语义） |
| `realpath`/`dirname`/`basename` 等 | 打包对应工具进入 runtime `bin`，确保 `PATH` 命中 |
| Python 路径 | `PYTHONHOME`/`PYTHONPATH` 指向 runtime；确认 stdlib 与 klayout/yaml 正常 import |
| OpenROAD/Yosys 动态库 | `LD_LIBRARY_PATH` + 依赖闭包；所有路径相对解包根 |
| `KLAYOUT_CMD` | 主流程 GDS 合并依赖 Python `pya`；若 CLI 不可用，Python deck 仍可用；Ruby deck 在 UI 中提示需要外部/可选 KLayout CLI |
| 工作目录/临时文件 | `WORK_HOME=<project>/build`、`TMPDIR=<project>/build/tmp`；避免引用 `~/.klayout` 等宿主机路径 |

### 5.4 异步进程执行（原生模块）

现有 `liborpty.so` 的 `run` 为同步阻塞、20s 超时，不适合完整流程。设计新增 `liborfsproc.so`（或扩展现有库）：

- 能力：`spawn(token, argvOrCommand, cwd, envPairs)`、`cancel(token, SIGTERM/SIGKILL)`、`exit`/`stdout`/`stderr` 批量回调（通过 NAPI Threadsafe Function 或 `EventHandler`）、`stat`/exitCode。
- 特性：
  - fork + exec（直接 exec `bash`/`make`，不经系统 `/usr/bin/env`）；
  - stdout/stderr 管道，后台线程 `poll/select` 读，按 16–64KB 或 50ms 批量回传 ArkTS，避免逐行跨线程开销；
  - 支持设置工作目录、环境变量、进程组（取消时杀进程组，包含子 make/openroad/yosys）；
  - 输出同时落盘到 `build/logs/flow-<timestamp>.log`（ArkTS 或原生流式追加）；
  - 进程退出后回收 waitpid，返回退出码/信号/耗时/峰值内存（若可取）；
  - 退出码与超时策略由 FlowRunner 处理（不设固定 20s 超时，可配置取消）。
- 可复用 `orpty` 的 fork/exec/chmod 基础设施，但独立事件接口避免影响终端热路径。

---

## 6. 工程框架设计

### 6.1 工程目录结构

用户工程（示例模板复制后的形态）：

```
<project-root>/
  project.json              # 应用侧元数据（版本、模板来源、PDK/RTL 引用方式）
  config.mk                 # ORFS design config（用户可编辑，路径相对工程）
  constraint.sdc            # 设计约束（可被 config.mk 引用）
  rtl/                      # 工程内 RTL（.v/.sv/.json，可多文件/子目录）
  pdk/                      # 可选：导入到工程内的外部 PDK 副本（platform 目录）
  docs/README.md            # 工程说明/复现命令
  build/                    # 生成/构建目录（WORK_HOME）
    generated/design-config.mk
    results/  logs/  reports/  objects/  tmp/
```

说明：
- `build/` 全部生成物，可安全删除；不纳入 Git 跟踪（模板含 `.gitignore`）。
- `config.mk` 保持 ORFS 风格，路径以 `.`/`$(CURDIR)` 或工程相对路径为主，便于用户在编辑器/终端直接修改。
- 外部 PDK/RTL 默认引用（不复制），也提供“复制到工程”选项；复制后的工程可脱离原路径独立运行。

### 6.2 `project.json` 示例

```json
{
  "schemaVersion": 1,
  "id": "gcd-sky130hd-demo",
  "name": "gcd-demo",
  "designName": "gcd",
  "createdFrom": "template:sky130hd-gcd",
  "createdAt": 1760000000000,
  "runtimeVersion": "orfs-...",
  "platform": {
    "name": "sky130hd",
    "source": "builtin",
    "platformDir": "",
    "uri": ""
  },
  "rtl": [
    { "source": "project", "path": "rtl/gcd.v" }
  ],
  "configPath": "config.mk",
  "flowVariant": "base"
}
```

- 外部 PDK：`source: "external"`，保存真实路径 `platformDir` 与可选 picker `uri`；`platform.name` 来自其 `config.mk` 的 `PLATFORM` 或目录名。
- 外部 RTL：`source: "external"`，保存文件/目录真实路径与 URI；支持多个条目。
- 所有字段 ArkTS 用明确 class 映射；`project.json` 读写走 `LocalFs`。

### 6.3 外部 PDK 支持

#### 6.3.1 PDK 契约

沿用 ORFS Platform 目录（参考 `docs/contrib/PlatformBringUp.md`）：

```
<platform-dir>/
  config.mk            # 必需：PLATFORM、TECH_LEF、SC_LEF、LIB_FILES、GDS_FILES、PDN/TAP/ROUTE 等参数
  lef/…  lib/…  gds/…  # 必需数据（或由 config.mk 指向外部绝对/相对路径）
  *.lyt / *.lyp / fill.json / rcx rules / drc/lvs *.py / cdl/…  # 按变量使用
```

校验器 `PdkValidator`：
- 读取平台目录 `config.mk`（通过 runtime `make` 解析变量，或在 ArkTS/脚本预检），确认 `PLATFORM`、`TECH_LEF`、`SC_LEF`、`LIB_FILES`、`GDS_FILES`、`PLATFORM_DIR` 下目标文件存在且可读；
- 给出明确缺失项列表（如缺失 `.lib`/`.lef`/`.gds`、`config.mk` 不存在、PDK 名称冲突）；
- 可选轻量 dry-run：调用 runtime `make` 生成/解析变量做最终确认（不运行全流程）。

#### 6.3.2 使用方式

1. **内置 PDK**：`source=builtin`，`PLATFORM_DIR=<files>/orfs-pdk/<name>`；从 manifest 确认已解包，否则触发按需解包。
2. **引用外部 PDK**：用户在 UI 选择目录或输入授权路径；应用解析 realPath/URI、调用 `activateUris/persistUri` 确保持久授权；`config.mk` 中保持 `PLATFORM = <name>`，并在生成 wrapper 中设置 `PLATFORM_DIR=<external real path>`（优先于 ORFS 默认查找）。外部目录被移走/授权失效时给出修复入口（重新选择/切换到工程副本）。
3. **导入到工程**：将外部 platform 目录复制到 `<project>/pdk/<name>/`（可选递归复制，注意大文件提示与进度），转为工程内相对模式，实现自包含工程。
4. 外部 PDK 与内置重名时：以显式 `PLATFORM_DIR` 覆盖，或要求用户为外部 PDK 设置独立目录名/`PLATFORM` 值。

### 6.4 外部 RTL/SDC 支持

- 选择单个/多个 `.v/.sv/.json` 文件或目录；也可指向 SDC 文件。
- 两种模式：
  - **引用**：记录外部真实路径/URI；生成 wrapper 时追加到 `VERILOG_FILES`/`SDC_FILE`；授权失效时提示重新绑定。
  - **导入**：复制到 `<project>/rtl/`（或 `<project>/constraints/`），工程内相对引用。
- 路径含空格/特殊字符需安全处理：wrapper 中通过 Make `$(abspath ...)`/引号规则生成；FlowRunner 参数以 argv 数组传递，不手工拼接字符串。
- 同一设计可以混合工程内 RTL + 外部 IP 目录；UI 显示来源标签与缺失状态。

### 6.5 生成的 `design-config.mk`（解耦用户配置与外部资源）

每次运行/打开工程时由 `ProjectService` 生成 `<project>/build/generated/design-config.mk`（不修改用户 `config.mk`）：

```make
# Auto-generated by OpenRoad Studio; do not edit.
PROJECT_DIR := <escaped project real path>
DESIGN_DIR  := $(PROJECT_DIR)
DESIGN_HOME := $(PROJECT_DIR)
export DESIGN_HOME

include $(PROJECT_DIR)/config.mk

# 外部 PDK（仅当 source=external 或工程内 pdk）
export PLATFORM_DIR := <escaped platform dir>

# 外部 RTL / 约束按需追加
export VERILOG_FILES += <resolved external/imported files...>
export SDC_FILE := <resolved sdc...>
```

注意事项：
- ORFS Makefile 支持 `DESIGN_CONFIG` 指向树外文件并 `include $(DESIGN_CONFIG)`；由 wrapper 推导的 `DESIGN_DIR` 设置优先于 Makefile 中的 `?=`。
- 用户 `config.mk` 中如已写 `PLATFORM_DIR`/`VERILOG_FILES`，生成逻辑需明确覆盖顺序（外部绑定覆盖/追加；UI 展示最终解析结果并在设置/日志中可视化），避免“改了不生效”。
- 生成文件仅包含确定性内容，便于 Git diff/问题复现；每次同步前重新生成。

### 6.6 工程创建/模板机制

- 模板清单 `rawfile/orfs/templates/index.json`：
  - `id`、`name`、`description`、`platform`、`designName`、`files[]`、`sha256`、`templateVersion`、`preview`（可选）。
- 内置示例模板 `sky130hd-gcd` 来自 `flow/designs/sky130hd/gcd` 与 `flow/designs/src/gcd/gcd.v`，改写为工程布局：
  - `config.mk`（`PLATFORM=sky130hd`、`DESIGN_NAME=gcd`、`VERILOG_FILES=$(PROJECT_DIR)/rtl/gcd.v`、`SDC_FILE=$(PROJECT_DIR)/constraint.sdc`、`DESIGN_HOME=$(PROJECT_DIR)` 等）
  - `constraint.sdc`、`rtl/gcd.v`、`project.json`、`README.md`、`.gitignore`。
- 首次启动/点击“打开示例”时，从 template pack 解包到可写目录 `filesDir/orfs-examples/sky130hd-gcd/`（如果尚无 `.ready`）；模板原始副本保持只读缓存，用户工程创建时从缓存复制。
- “从示例创建新工程”流程：
  1. 选择模板（默认 sky130hd-gcd）；
  2. 选择目标位置/工程名（默认 workspace 下 `<name>/`，或 picker 选择外部目录）；
  3. 预检磁盘空间、同名冲突；
  4. 复制模板文件到临时目录，写入 `project.json`（新 id/name/createdFrom/runtimeVersion），用户修改 `DESIGN_NAME` 时同步更新 `config.mk`（仅改变量，不改 RTL；提示需保证顶层模块一致）；
  5. 原子 rename 完成；记录最近工程历史（复用 HistoryStore/Preferences）；打开工程并显示 Flow 面板；
  6. 可一键“打开示例工程”直接体验；示例副本可随时重置/重新解包。
- 模板升级不覆盖用户已创建工程；支持“从新模板重建/对比”作为后续扩展。

---

## 7. 示例工程（打包内容与验收基线）

- 选择：`sky130hd` + `gcd`（体积小、流程完整）。
- 来源：`flow/designs/sky130hd/gcd/config.mk`、`flow/designs/sky130hd/gcd/constraint.sdc`、`flow/designs/src/gcd/gcd.v`；PDK `flow/platforms/sky130hd/`（约 20MB）。
- 模板内容（约 40KB + PDK 20MB 共享）：
  - `rtl/gcd.v`
  - `constraint.sdc`
  - `config.mk`（适配工程路径变量）
  - `project.json`
  - `README.md`（说明结构、预置命令、修改 RTL/SDC、如何切换 PDK）
- 预期运行命令（FlowRunner 生成）：
  ```sh
  <runtime>/bin/make --file=<runtime>/flow/Makefile \
    DESIGN_CONFIG=<project>/build/generated/design-config.mk \
    WORK_HOME=<project>/build FLOW_HOME=<runtime>/flow \
    PLATFORM_HOME=<pdkRoot> DESIGN_HOME=<project> \
    SHELL=<runtime>/bin/bash \
    OPENROAD_EXE=<runtime>/bin/openroad OPENSTA_EXE=<runtime>/bin/sta \
    YOSYS_EXE=<runtime>/bin/yosys PYTHON_EXE=<runtime>/bin/python3 \
    all
  ```
- 预期产物：`build/results/sky130hd/gcd/base/6_final.gds`、`6_final.def`、`6_final.v`、`6_final.sdc`、`6_final.spef`（如启用）、`build/reports/sky130hd/gcd/base/…`、`build/logs/…`、`build/objects/…`。
- 首次运行前置：runtime 解包完成、sky130hd PDK 解包完成、工程生成文件就绪；Flow 面板显示各阶段状态与日志。

---

## 8. 流程执行与 UI 集成设计

### 8.1 阶段编排（FlowRunner）

- 阶段列表：`synth`（含 yosys dependencies/canonicalize）、`floorplan`、`place`、`cts`、`route`、`finish`（fill/report/merge GDS）；可选 `clean_<stage>`、`clean_all`、`drc`/`lvs`（Python deck 可用时）。
- 两种运行方式：
  - **Run All**：按阶段顺序分别调用 `make DESIGN_CONFIG=... <stage>`（或直接 `make all` 但阶段可观测性差）；推荐分阶段调用，利用 Make 增量与已有产物跳过、便于显示阶段完成/失败和单阶段重跑。
  - **Run Stage**：运行指定目标（如 `route`、`finish`）；前置阶段产物不足时由 Make 依赖自动构建或提示。
- 状态机：`idle → preparing(runtime/pdk/config) → running(stage) → succeeded/failed/cancelled`；状态持久化到 `build/flow-state.json`（记录阶段、开始/结束时间、退出码、日志路径、artifact 摘要）。
- 日志：实时流式追加到 `build/logs/flow-<stage>.log`，FlowPane 显示最近 N 行并可打开完整日志文件；确保 ArkTS 不一次性承载超大日志（环形缓冲/分页读）。
- 取消/清理：取消发送 SIGTERM 到进程组，超时后 SIGKILL；清理 `build/tmp`、处理残留 `.tmp.log`；提供 `clean stage/clean_all` 按钮。
- 产物/报告：列出 `results/`/`reports/` 文件，可点击在编辑器/OpenROAD GUI/KLayout（若具备）打开；GDS/DEF 大小与时间摘要。
- 环境/版本检查：运行前校验 runtime marker、PDK 文件存在、外部授权、config 生成成功；缺失时给出可操作提示。

### 8.2 UI 入口

- 左侧/顶部增加 **Projects** 或 **Flow** 入口（与现有活动栏图标一致风格）：
  - 工程列表：最近工程、打开示例工程、新建工程（从模板）、打开外部目录工程；
  - Flow 面板：当前工程信息（platform/designName/PDK 来源/RTL 来源）、阶段列表与状态、Run All/Stop/重跑单阶段、日志区、结果/报告快捷入口；
  - 工程设置：平台选择（内置/外部 PDK）、RTL/SDC 管理（引用/导入）、`config.mk` 快捷打开、重新生成/校验、清理构建产物。
- 与现有工作台集成：打开工程时 Explorer 根可设为工程目录（可切换整个 workspace 根或保持当前根），编辑器直接编辑 `config.mk`/RTL/`constraint.sdc`；终端注入 runtime 环境并在工程目录启动或提供 `orfs-env` 辅助脚本，用户也可在终端直接 `make ...` 复现。

### 8.3 终端快捷路径

- runtime `bin/` 提供 `orfs-env`（打印/导出环境变量）和 `orfs-run`（解析当前工程并调用 FlowRunner 同等 make 命令）。
- 终端 `.zshenv`/`.zshrc` 可在不干扰用户环境的前提下追加 runtime `PATH`；运行 `orfs-run` 或手工 `make --file=...` 可工作。
- 文档中给出示例工程的终端命令，便于高级用户脱离 UI 调试。

### 8.4 帮助与文档中心

#### 8.4.1 入口与按钮

- **顶部 Help 菜单**新增以下条目（保持现有菜单风格，点击后打开对应文档标签页）：
  - `Example Project Guide`（工程示例使用指导）
  - `OpenROAD-flow-scripts Documentation`
  - `OpenROAD Documentation`
  - `OpenSTA Documentation`
  - `Yosys Documentation`
  - 现有 `Allow home folder access...`、`Settings`、`Keyboard shortcuts`、`About OpenRoad Studio` 保留
- **入口形态（已确认）**：按用户确认复用现有 Help 菜单，仅在 Help 中新增条目，不新增独立帮助中心页；每个条目点击后在编辑器标签区打开离线文档标签（`TabKind.HELP`），标题栏标明“Offline docs”。
- 文档页以 WebView 离线页面呈现（加载解包后的本地 HTML，启用文件访问），支持正文内链跳转与代码/表格阅读；外部 URL 仅作为文档文本保留，不阻塞离线阅读。
- 示例指南内容涵盖快速开始、工程结构、运行/查看结果、修改示例、创建新工程、外部 PDK/RTL、终端命令与常见问题。

#### 8.4.2 文档内容与来源

| 文档入口 | 来源 | 打包形态 |
|---|---|---|
| 工程示例使用指导 | 新增 `ohos/help/example-guide.md`（随应用版本维护，中文为主 + 命令/路径示例） | 构建期转 HTML 放入 `help/studio/example-guide.html` |
| OpenROAD-flow-scripts Documentation | 仓库 `docs/`（`docs/tutorials/*`、`docs/user/*`、`docs/contrib/*`、`docs/index.md` 等） | 构建期转换并重写内部链接/图片路径 |
| OpenROAD Documentation | `tools/OpenROAD/docs/`（以及需要时 `tools/OpenROAD/README.md`） | 同上，按目录生成导航 |
| OpenSTA Documentation | OpenSTA 文档源（`tools/OpenROAD/src/sta/doc`/README 或项目公开文档对应版本；若源码中无完整文档则随包附生成/整理的离线手册与命令索引） | 同上，记录版本来源 |
| Yosys Documentation | `tools/yosys/docs/`（RST 文档树）与 `tools/yosys/README.md` | 构建期 RST→HTML（docutils/sphinx 或最小转换器），保留命令参考/单元库索引 |
| OpenROAD Studio 内置文档 | 运行/工程/故障排查说明（可与示例指南合并） | 同上 |

- 转换脚本 `build_help.py` 负责：读取源文档 → 生成静态 HTML/目录树/TOC/图片资源 → 重写相对链接与锚点 → 记录 `sourceVersion`（工具版本/commit）→ 输出 `manifest.json`（标题、入口 id、文件列表、sha256）。
- 帮助包与 runtime 版本对齐：更新工具/flow 版本时重新生成帮助包，manifest 标明对应工具版本，设置/帮助中心显示“文档版本”。
- **工程示例使用指导内容大纲**：
  1. 快速开始（首次启动、解包进度、打开示例工程）；
  2. 示例工程结构说明（`config.mk`、`constraint.sdc`、`rtl/gcd.v`、`build/` 产物、`project.json`）；
  3. 运行完整流程（Run All 与分阶段运行、日志查看、取消/重跑）；
  4. 查看结果（`results/.../6_final.gds`、`6_final.def`、`reports/`，如何用应用内/外部查看器打开）；
  5. 修改示例并重新运行（改 RTL/SDC/约束/`CORE_UTILIZATION` 等变量）；
  6. 基于示例创建新工程（模板选择、目标目录、改名/设计名、路径说明）；
  7. 使用外部 PDK 与外部 RTL/SDC（引用 vs 导入、授权/路径校验、失败排查）；
  8. 终端复现命令（`orfs-env`/`orfs-run` 与等价 `make` 命令）；
  9. 常见问题（解包中断/磁盘不足、运行时未就绪、PDK 文件缺失、阶段失败定位日志、内存/核数配置）。

#### 8.4.3 文档打包与离线约束

- 帮助文档作为独立小资产随 HAP 提供（可按需从 `rawfile/help/` 解包到 `files/orfs-help/<helpVersion>/` 或直接以 rawfile 离线加载，统一由 `HelpCenter` 管理路径与版本）；不访问网络。
- 图片只保留文档引用到的必要资源；大量非帮助用的上游文档/测试/脚本不进入帮助包，控制体积。
- 文档渲染不依赖编辑器 `TextArea`（避免只读代码视图无法阅读）；复用统一 WebView 容器并支持返回/目录/搜索。文档标签页状态可保留在最近阅读中（Preferences，可选）。

---

## 9. 权限、完整性与安全设计

- **沙箱与执行**：全部解包到应用可写目录；运行期路径不得依赖 `/storage/Users`、harmonbrew、`/usr/bin/env`；`CUSTOM_SANDBOX` profile 与现有启动授权策略保持一致。
- **外部资源授权**：
  - 通过系统 picker 选择 PDK/RTL 时使用现有 `activateUris/persistUri` 模式保存 URI 与授权；
  - `project.json` 同时保存真实路径（运行时用）与 URI（重新授权用）；
  - 授权失效时不崩溃、不清空工程配置，标记资源缺失并给出“重新选择路径/改用工程副本”按钮；
  - 路径必须校验存在性/类型，防止将 PDK 文件当作工程配置写入。
- **资产完整性**：
  - manifest 记录每个组件 `version`、`sha256`、文件数、解压后大小、exec 位；解包后写入 `.ready`（包含组件版本与校验摘要）；
  - 升级/损坏检测：marker 缺失或版本不符则重新解包；设置页可手动校验/重新解包。
- **不联网**：运行流程与解包不依赖网络；Python subprocess 不携带代理/网络配置误用；清理 `RUNFILES` 等无关环境变量。
- **资源隔离**：每个工程独立 `WORK_HOME=build/`；取消/清理不致影响其他工程；不要删除 runtime/PDK 共享缓存以外的用户目录。

---

## 10. 性能与容量策略

1. **首次解包**：
   - runtime 核心（约 400–600MB 解压后）首次解包在后台进行，显示进度/可取消；示例工程打开前仅解包 runtime + sky130hd；
   - 其余 PDK 首次选用时按需解包；模板首次使用时解包。
2. **HAP 体积**：
   - 二进制 strip、删除运行不需要的 docs/tests/headers/静态库（如 `libOpenSTA.a`）；
   - Python stdlib 精简并排除未使用 site-packages；
   - 资产压缩归档，并在构建期打印体积报告（runtime/PDK/example 分别统计）。
3. **运行性能/内存**：
   - `NUM_CORES` 默认取可用 CPU 数的安全上限（可配置，默认建议 ≤4，避免 PC 同时运行 DevEco 卡顿）；观察 gcd 全流程峰值内存，必要时降低并行或给出警告；
   - FlowRunner 日志批量回传 + 落盘，不将完整日志保存在 ArkUI 状态；
   - 避免一次性加载大 GDS/LEF 到 ArkTS；结果文件只通过外部/现有查看器打开。
4. **失败恢复**：解包中断、make 被取消、外部授权失效均可重试；build 目录可独立清理。

---

## 11. 测试与验收计划

### 11.1 宿主机资产构建验证

- 资产脚本在 staging 目录生成 runtime；在隔离环境（仅 runtime `PATH`/`LD_LIBRARY_PATH`/`PYTHONHOME`）下验证：
  - `bash --version`、`make --version`、`python3 -c "import yaml, klayout"`、`openroad -version`、`yosys -V`；
  - 脚本 `synth.sh`/`flow.sh`/`run_command.py` 可执行且 shebang 正确；
  - `flow` 脚本无路径指向 `/storage/Users` 等宿主机路径（除 manifest/测试外）。
- `sky130hd/gcd` 使用打包 runtime + 打包 PDK + 示例模板在 staging 跑通完整 `all`（可作为构建回归门禁）。

### 11.2 真机 E2E

| # | 用例 | 验收标准 |
|---|---|---|
| 1 | 全新安装/清除数据后打开示例工程 | 自动后台解包 runtime + sky130hd，显示进度，无阻塞卡死；打开工程成功 |
| 2 | 示例工程 Run All | 依次完成 synth/floorplan/place/cts/route/finish，生成 `6_final.gds`/`6_final.def`，日志可查看，阶段状态正确 |
| 3 | 分阶段运行/重跑/取消 | 可单阶段运行；中途停止能终止进程树并更新状态；再次运行可继续/重跑 |
| 4 | 从示例创建新工程 | 复制模板、生成 `project.json`/config、打开新工程，修改 RTL/SDC 后可运行得到结果 |
| 5 | 外部 PDK 引用 | picker 选择外部 ORFS platform 目录，校验通过后以 `PLATFORM_DIR` 运行；授权失效时提示并可重新绑定 |
| 6 | 外部 PDK 导入工程 | 复制到 `pdk/` 后可脱离原目录运行 |
| 7 | 外部 RTL/SDC 引用与导入 | 引用外部 RTL 能参与综合；导入后相对路径工程可独立运行；含空格路径正常 |
| 8 | 升级/重新解包/磁盘不足 | runtime 版本切换、清理缓存、重启后 marker 复用；磁盘不足有明确提示 |
| 9 | 终端路径 | 终端内 `orfs-env`/`make` 路径与 Flow 面板一致，可复现流程命令 |
| 10 | 回归现有工作台 | 编辑器、终端、Git、OpenROAD GUI、搜索等现有功能不回归 |
| 11 | 帮助与文档中心 | Help 菜单/帮助中心各按钮可打开对应离线文档；示例指南步骤可读、命令可复制；ORFS/OpenROAD/OpenSTA/Yosys 文档目录/内链可用，断网可阅读；文档版本显示正确 |
| 12 | 帮助上下文跳转 | 示例工程/Flow 面板/错误提示可跳转到示例指南对应章节；帮助页搜索与返回目录正常 |

---

## 12. 风险与对策

| 风险 | 影响 | 对策 |
|---|---|---|
| OpenROAD 动态库依赖 Qt/Boost/Abseil 等上百个 .so，RUNPATH/版本复杂 | 打包后启动失败/缺库 | 构建期 `readelf -d` 递归闭包 + staging 隔离环境 smoke；必要时 patchelf；保留依赖清单 |
| CPython 前缀/site-packages 路径硬编码 | `import yaml/klayout` 失败 | `PYTHONHOME`/`PYTHONPATH` 指向解包目录，staging 验证；记录 python 构建配置 |
| `/usr/bin/env`/shebang 不可用 | `make`/脚本执行失败 | 解包重写 shebang + make 命令行 `SHELL`；构建后扫描残留 shebang/RUNPATH |
| 包体积过大/首次解包慢 | 安装/启动体验差 | 核心/扩展 PDK 分块按需解包、strip/裁剪、压缩、进度 UI；构建期体积门限 |
| 沙箱不支持 fork/exec 之外的某些 shell 能力或文件系统语义 | 流程脚本异常 | 沿用已验证的 `liborpty` fork/exec 模式；staging/真机早期跑通 `gcd`；必要时受控 patch flow 脚本（可追踪） |
| 设备内存/CPU 有限，综合/布局布线耗时或 OOM | 流程失败 | `NUM_CORES` 可配置、日志/内存监控、失败提示；示例选小设计 `gcd`；阶段可清理重启 |
| 外部 PDK/RTL 授权或路径变化 | 无法运行 | URI+真实路径双存、授权重激活、缺失状态 UI、导入副本模式 |
| 流程变体/平台扩展导致 PDK 体积膨胀 | 后续维护困难 | PDK 契约 + 独立 pack + manifest 版本化；不修改上游 flow 语义 |

---

## 13. 实施阶段建议（确认后执行）

1. **阶段 A：资产构建与运行时最小闭环**
   - 建立 `ohos/orfs-assets` 管线：收集 runtime（openroad/sta/yosys/abc/python/bash/make/coreutils/依赖库/klayout+yaml）、flow 脚本、sky130hd PDK；生成 manifest/压缩包；
   - 实现 `OrfsAssets` 解包与 `OrfsEnv`；在真机/沙箱跑通 `openroad -version`、`yosys -V`、`python3 import yaml/klayout`。
2. **阶段 B：示例工程跑通全流程（先命令行/原生执行）**
   - 实现 `liborfsproc.so` 异步进程；导出示例模板；用打包 runtime+PDK+模板运行 `sky130hd/gcd` 的 `all`，产出 `6_final.gds`；
   - 固化 shebang/env 适配 patch 与回归脚本。
3. **阶段 C：工程框架与外部资源**
   - `project.json` model、模板目录/创建工程、生成 `design-config.mk`、PDK/RTL 引用/导入/校验/授权处理、最近工程。
4. **阶段 D：FlowPane 与工作台集成**
   - 阶段运行/停止/日志/产物/报告、终端 `orfs-env`/`orfs-run`、设置页运行时管理；
   - 帮助中心/Help 菜单与离线文档打包：编写示例指南、`build_help.py` 转换 ORFS/OpenROAD/OpenSTA/Yosys 文档、WebView 帮助阅读器与上下文链接。
5. **阶段 E：扩展 PDK 包与性能优化**
   - 其余 PDK 的 pack 化/按需解包、裁剪/体积优化、全量回归、真机 E2E 与文档。

---

## 14. 已确认决策（2026-12-27 用户确认）

| # | 决策点 | 确认方案 | 实施说明 |
|---|---|---|---|
| 1 | 内置 PDK 范围 | 支持全部打包或部分打包配置，**默认全部打包** | `ohos/orfs-assets/build_assets.py --pdks all|core|平台列表`，默认 `all`（打包 `flow/platforms` 全部公共 PDK）；本次 HAP 按默认全量生成 |
| 2 | 示例设计 | `sky130hd/gcd` | 已打包为 `orfs-examples/sky130hd-gcd` 并真机验证全流程 |
| 3 | 外部 PDK 默认方式 | 支持“引用（不复制）”+“导入工程副本”，默认引用 | Flow 面板提供 External PDK / Import PDK；外部 RTL/SDC 支持引用与导入 |
| 4 | KLayout 支持范围 | 打包 Python 模块（`pya`/`klayout.db`）支撑 GDS 合并与 Python 脚本，不打包 CLI | runtime 已包含 `klayout`/`pya`，真机完成 `def2stream.py` GDS 合并 |
| 5 | 流程入口形态 | Flow 侧边面板（分阶段/日志/产物入口）+ 终端命令 | Flow 面板已实现阶段运行/停止/日志/Project 操作；终端可用 runtime `orfs-*` 等价命令 |
| 6 | 工程默认创建位置 | 应用 workspace 下，可选择外部 picker 目录 | 示例直接打开；新建工程复制到 `files/projects/<name>`，支持打开外部工程目录 |
| 7 | 资产压缩/解包方式 | 分组件压缩归档 + 后台解包 + 按需组件 | 分组件 tar.gz 分块放入 rawfile，原生 shell 解包到 `filesDir/orfs-*`；本次实现方案以应用内 tar 解包替代原生 zlib（避免额外原生依赖） |
| 8 | 首次体验 | 首次打开示例时后台解包 runtime/PDK，显示进度 | 已实现惰性解包与进度显示（真机 runtime/pdks/example/help 解包通过） |
| 9 | 帮助文档形式与语言 | 示例指南中文为主；ORFS/OpenROAD/OpenSTA/Yosys 转离线 HTML | `build_help.py` 生成离线文档包；真机帮助标签可读，文档版本与 runtime 版本对齐 |
| 10 | 帮助入口形态 | 复用已有 Help 菜单，**仅在 Help 中增加条目**，不做独立帮助中心页 | 已在 Help 菜单增加 5 个条目（示例指南 + 四套文档） |

实施状态（真机验证）：
- 内置 runtime（OpenROAD/OpenSTA/Yosys/bash/make/Python+Tcl 脚本/klayout Python）、全部 PDK、示例工程、离线帮助均已完成打包与解包。
- 示例 `sky130hd/gcd` 已在设备端完成 `synth → floorplan → place → cts → route → finish`，生成 `6_final.gds`/`6_final.def` 等结果。
- 已验证“New From Example”创建 `gcd-project`、Help 菜单打开示例指南与 ORFS/OpenROAD/OpenSTA/Yosys 离线文档。
