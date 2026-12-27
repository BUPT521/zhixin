# 知新 · 应用工程

一个懂你的学习搭子，Flutter + SQLite 的本机优先应用。产品定义见 [00](../docs/00-产品定义.md)，数据结构见 [01](../docs/01-ER数据模型.md)，页面与验收见 [02](../docs/02-产品与交互.md)。

## 运行

```bash
flutter pub get
flutter run                 # 接一台 Android 设备或模拟器
flutter build apk --debug   # 出调试包
```

崩溃报告与匿名使用统计共用一个开关、默认关闭（[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 决定 4），只有用户打开这个开关且构建时传入 `SENTRY_DSN`（[发布](#发布)一节的同名构建参数）时才会初始化 GlitchTip 并真正上传。`tool/build_debug.ps1` 会读取环境变量 `SENTRY_DSN` 或参数 `-SentryDsn` 并传给 `--dart-define=SENTRY_DSN`，同时在 `build/debug/build.md` 里只记“已配置/未配置”而不写 DSN 的值；没有配置时构建仍可安装使用，错误只留在本机 `diagnostics.json`，脚本会给出警告。直接用 `flutter run` 或 `flutter build apk --debug` 调试时如果要看远端事件，需要自行加 `--dart-define=SENTRY_DSN=...`；发版流程缺少 DSN 时仍然直接失败。本机诊断文件里的条目在符合上报条件时会带待报标记，如果当次上报通道尚未就绪或交给 SDK 失败则保留，下次启动初始化上报通道后由 `CrashLog.replayPendingReports` 补报，成功后清除标记；Android 原生 SDK 已接收的离线事件由 SDK 自己缓存并在网络恢复后重发；关闭上报或未同意须知时不记录待报。

```powershell
pwsh tool/dev.ps1           # 没有设备时先启动第一台 AVD，再执行 flutter run
```

`dev.ps1` 先看 `adb devices` 里有没有已经连上的设备，没有就用 `emulator -list-avds` 里的第一台 AVD 启动模拟器，等到开机完成之后执行 `flutter run`。`-Avd` 指定 AVD，`-Device` 指定设备序列号，`-TimeoutSeconds` 调整等待开机的时间。模拟器单独起进程，脚本退出之后它仍然留着，下一次直接连上。

模拟器按物理像素决定窗口大小、按逻辑像素决定位置，在 Windows 缩放 200% 的屏幕上会开到屏幕上方之外，标题栏拖不到。窗口超出屏幕时，脚本按工作区把它收到右下角，宽高保持 1080:2400 的比例，右边留 64 逻辑像素、下边贴着工作区；窗口本来放得下就不动，`-NoFit` 关掉这一步。

模拟器上的相机是虚拟场景，数据库、Keystore 与界面行为与手机一致。要验证更接近真实使用的效果，用 USB 连接手机并打开 USB 调试，Android 11 以上也可以用无线调试配对，`adb devices` 能列出之后直接执行 `flutter run`。

Windows 本机跑 `flutter test` 时，zvec 的实现需要一个本机的 C 库。版本与校验和只有一处：`tool/zvec_sdk.json`（当前 zvec 0.9.0）。先执行下面的命令下载、校验并解压，再把打印出来的 `zvec_c_api.dll` 路径写进 `ZVEC_LIBRARY_PATH`：

```powershell
dart run tool/fetch_zvec.dart --target windows-amd64   # 打印 <解压目录>\lib\zvec_c_api.dll
$env:ZVEC_LIBRARY_PATH = "<解压目录>\lib\zvec_c_api.dll"
```

0.9.0 的 Windows 发布包虽然把 `zvec.dll`、`zvec_core.dll` 与 `zvec_ailego.dll` 一起放在 `lib` 目录里，但 `zvec_c_api.dll` 只依赖系统库（`KERNEL32`、`ole32` 等），不需要把它们加进 `PATH`；Android 的发布包同理，APK 里只需要 `libzvec_c_api.so` 一个文件，其余三个不必随包。没有设置 `ZVEC_LIBRARY_PATH` 时，索引契约测试、桥接层冒烟用例与后台 isolate 的用例会跳过并打印原因；CI 的 Linux 任务会用同一个脚本下载并设置好，不受影响。

桥接层 `native/zvec_bridge` 的 C++ 代码由原生资产钩子（`hook/build.dart`）在 `flutter test` 与 `flutter build` 时编译，Windows 需要装有 C++ 工具链的 Visual Studio，Linux 需要 clang 或 gcc；Android 打包由同一套钩子用 NDK 编译，版本跟 Flutter 的默认值一致（28.2.13676358）。

最低 Android 11（API 30），只出 arm64。构建需要 JDK 21、Android SDK 36 与 Android NDK 28.2.13676358；CI 的版本固定在 [ci.yml](../.github/workflows/ci.yml)。

## 检查

```bash
dart run build_runner build
dart format --output=none --set-exit-if-changed lib test tool hook integration_test
flutter analyze
flutter test
```

生成结果随源文件提交，改了表结构或 `lib/data/db/drift/queries/` 下的 `.drift` 文件之后要先重新生成，`app_database.g.dart` 与查询文件的生成结果一起入库。CI（[app-verify.yml](../.github/workflows/app-verify.yml)）的静态检查任务依次执行 `dart run build_runner build`、`git diff --exit-code`、`git status --porcelain` 的空检查、`dart run tool/build_schema_samples.dart --check`、上面的格式检查与 `flutter analyze`；`git status --porcelain` 一项用来覆盖还没有 `git add` 的新生成文件，`dart run tool/build_schema_samples.dart --check` 核对 `test/data/samples/` 下的样本库与脚本一致，单元测试里的 `test/data/db/schema_samples_test.dart` 用同一个函数再核对一次。单元测试任务先下载并校验 zvec 原生库、设置 `ZVEC_LIBRARY_PATH`，再用 `dart run tool/test_shards.dart --shard <片号> --total 5` 选出这一片的用例文件，分成五片并行执行；本机执行同一条命令并加 `--run` 可以只跑一片。`tool/check_test_durations.dart` 从 JSON 报告核对单个用例文件不超过 150 秒、每片不超过 360 秒，外层另有 420 秒硬超时。本地按 [CONTRIBUTING 第 7 节](../CONTRIBUTING.md#7-提交前的检查) 以全量四分钟以内、单个用例文件 100 秒为目标，改哪个目录先跑对应子集缩短反馈，提交前仍跑全量。测试用 drift 的内存库在 Dart VM 里执行同一套表结构，不必起模拟器；备份与恢复预检的只读副本用 `package:sqlite3` 打开，和执行器是同一个实现。语义索引的契约测试、桥接层冒烟用例与后台 isolate 用例在 `ZVEC_LIBRARY_PATH` 没有设置时跳过并打印原因，CI 的 Linux 任务会设置这个变量。账号与云同步的用例用 `test/support/fake_server.dart` 的进程内假服务端走登录、刷新、云端备份、行级游标同步与附件的往返，不访问网络；服务端自己的行为由 `server/` 下的 Go 用例覆盖。

界面用例里的 `preview()` 用来出预览截图：把 `ZHIXIN_UI_PREVIEW_DIR` 设成一个目录再跑对应用例，页面会按 2 倍像素截成 PNG 放进去。测试引擎只带一份占位字体，所有字形都画成方块，所以设了这个变量之后，`test/support/preview_fonts.dart` 会从系统里找一份中文字体（Windows 取微软雅黑，Linux 与 macOS 取 Noto 与苹方，也可以用 `ZHIXIN_PREVIEW_FONT` 指定文件），连同 Flutter 的图标字体与 Forui 的 Inter、Lucide 一起加载，再把两套主题的字族固定到它，截图里的标题、正文与图标才读得出内容；没有设这个变量时不加载任何字体，用例仍按占位字体的宽度判断布局与换行。

合成大库性能基线默认跳过，设置 `ZHIXIN_LARGE_LIB_BENCH=1` 后运行 `flutter test test/evaluation/large_library_bench_test.dart -r expanded`，生成空库与含 400 道题、约 480 万字符讲义和 160 MiB 附件的固定种子数据集，量出冷/热打开、学习库列表、索引刷新、导出与预检的耗时、RSS 峰值与临时磁盘峰值；数字与复现说明见 [S2 第 5.1 节](../docs/S2后客户端实现审查.md#51-合成大库基线2026-12-17)。

真机测量入口是 `integration_test/image_compress_device_bench_test.dart`（原生图片压缩与旧纯 Dart 实现对照）和 `integration_test/index_rebuild_device_bench_test.dart`（单一混合 collection 的本地重建）。两者通过 `flutter drive --profile` 运行并输出一行 JSON，同时把结果写入 `build/integration_response_data.json`；命令、采样口径、PLK110 上的结果与已知边界见[真机测量与复验记录](../docs/真机测量与复验记录-2026-12-23.md)。主机侧可直接运行的合集在 `test/evaluation/index_rebuild_bench_test.dart`，默认跳过，设置 `ZHIXIN_INDEX_BENCH=1` 与 `ZVEC_LIBRARY_PATH` 后运行。

## 目录

```
assets/prompts/                              ← 系统规则、请求文本与工具说明（buddy_system.md、buddy_prompts.md、buddy_tools.md），按段落读取
lib/
├── main.dart / app.dart / app_scope.dart   ← 启动、主题、开库与依赖装配
├── app_composition.dart / app_maintenance.dart / app_space_coordinator.dart ← 应用根装配、首帧后的索引与同步维护、账号空间切换
├── app_services.dart                        ← 七组服务（对话、学习、学习库、记忆、设置、数据、账号）
├── ai/                                     ← 模型配置、HTTP 客户端、搭子提示词、过渡期 8 项扁平工具与代理循环
├── application/                            ← 用例：对话、学习、计划、端侧 PDF 与 PPTX 解析、按页 PDF 精细解析、检索、记忆、人格清单、设置、账号、行级同步、云端备份、撤销、更新检查与反馈
├── data/
│   ├── db/                                 ← drift 表结构与索引（docs/01 的唯一结构来源）、开库、访问协调、版本核对与写入事务
│   │   └── drift/queries/                  ← 一张表一个 .drift 文件，由 build_runner 生成类型化方法
│   ├── backup/                             ← .zhixin.zip 导出与恢复：备份清单、包服务、恢复阶段记录与暂存校验（备份包不加密）
│   ├── cloud/                              ← 服务端 HTTP 客户端、账号令牌、服务地址、同步偏好、发布清单验签与匿名上报状态
│   ├── diagnostics/                        ← 本机崩溃记录与自建 Sentry 上报
│   ├── repository/                         ← 材料、讨论、题目、作答、事项、记忆、设置、操作回执与同步仓储
│   └── vector/                             ← 单一 zvec 文档混合 collection：C 库桥接、嵌入编码、索引存储与后台 isolate
├── domain/
│   ├── models/                             ← 数据对象、值对象（ClockTime、TimeRange、Score、EvidenceId）与序列化；对话人格对象与 800 字校验
│   └── rules/                              ← 时间口径、检索切词、记忆范围、掌握度、版本比较、schema 与同步协议版本；四个内置人格
├── platform/                               ← 应用信息、提示词资源、发布清单签名公钥、应用路径与旧布局清理
└── ui/
    ├── design/                             ← 主题令牌与两套主题、色板、刻度组件（zhixin_ticks.dart）与时间条、动效与转场、玻璃与着色器、页头与底栏、按钮与表单、对话框与短提示
    ├── shared/                             ← 页面骨架、卡片与分组、标签、提示、占位与加载、搜索框、缩略图与看图器、Markdown 渲染、文案与格式
    └── features/                           ← 三栏（对话、学习库、我的）与二级页：统一查找、题目页、讨论页、材料与材料阅读页、记忆与记忆查找、账号、云端备份、设置、开发者、语义索引、模型代理密钥、反馈、关于、法务文本与引导；页面导航在 navigation.dart
native/zvec_bridge/                          ← C++ 桥接层：按路径加载 zvec 0.9.0 的 C 库、翻译结构体、把查询结果整理成 JSON；C API 头文件在 third_party/zvec/
hook/build.dart                              ← 原生资产构建钩子：编译上面的桥接层，Dart 侧用 @Native 绑定加载
```

`ai/llm_client.dart` 是模型客户端的入口，只做导出：失败、取消与请求预算在 `ai/llm_failure.dart`，HTTP 收发与 SSE 读取在 `ai/llm_transport.dart`，Responses 的请求组装、流式事件解析与整段响应读取在 `ai/llm_protocol.dart`。`ai/ai_chat_service.dart` 按回答模式装配提示、工具和模型配置，`ai/llm_reply_reader.dart` 将增量或普通响应组装成单步结果，`ai/agent_loop.dart` 按调用顺序执行工具，并将助手消息和配对结果一起追加到续接上下文。过渡期 8 项业务工具的扁平 JSON Schema、参数校验与提案解析位于 `ai/buddy_tools.dart`，工具注册表与批量调度位于 `ai/agent_tools.dart`，各模式开放的工具集合位于 `ai/buddy_capabilities.dart`，读取预算位于 `ai/agent_tools.dart` 的 `AgentReadBudget`，单步输出上限位于 `ai/llm_config.dart`，提问与作答的请求说明在 `ai/buddy_prompt.dart`。

提示词的规则、上下文说明、请求文本与工具说明在 `assets/prompts/`，分成 `buddy_system.md`、`buddy_prompts.md` 与 `buddy_tools.md` 三份，每份按 `## 键名` 分段，`pubspec.yaml` 注册为 asset；`platform/prompt_assets.dart` 在启动时读取一次，`ai/prompt_text.dart` 负责解析与取段，`ai/buddy_prompt_builder.dart` 只按请求类型选取段落并替换占位符。工具说明与过渡期 8 项扁平工具一一对应，另有只用于设置页连接测试的 `submit_probe`，不计入业务工具。回答质量评测样例在 `test/evaluation/answer_quality_cases.dart`，模拟响应回放按 [02 第 8.4 节](../docs/02-产品与交互.md#84-回答质量对照评测) 记录。

`application/service_runtime.dart` 是服务共用的运行环境：时间口径、数据代次、附件目录与模型调用失败的本机记录。应用根只装配一次，整库恢复与清空之后数据代次递增，服务读到的是新值，不必给每个服务各传一个闭包；测试从 `test/support/service_runtime.dart` 取同一份装配。

学习库的列表与标签筛选在 `records_page.dart`，标签的新建与改名在 [ui/shared/goal_dialog.dart](lib/ui/shared/goal_dialog.dart)，事项的编辑表单与写入动作在 `plan_dialogs.dart`、`plan_actions.dart` 与 `plan_entry.dart`（1.0.0 取消独立 `GoalPage` 与全部事项页，事项按需打开操作面板）；讨论消息与四类卡片展示位于 `discussion_message.dart` 与 `discussion_cards.dart`。页面继续负责加载数据与执行用户操作，行与卡片只接收已加载的数据并把操作交回页面。

### S3 收尾项

S2 已按现行结构完成表、同步与检索的切换；S3 完成三栏导航、题目页与讨论页分工等页面改造、同步恢复交互与法务定稿，并按期复验 [02 第 8 章](../docs/02-产品与交互.md#8-验收标准) 的 V1–V10、A1–A7 与专项回归，补测流体云、分屏拖拽、深色与大字号二级页，并在定稿服务端法律文本之后回填实测数据。原生压缩与单一混合索引重建的真机测量已在 2026-12-23 完成，结果见[真机测量与复验记录](../docs/真机测量与复验记录-2026-12-23.md)。按分层边界改动界面与数据层时，以 [`architecture_test.dart`](test/architecture_test.dart) 核对分层与依赖方向。

## 数据

- 本地库是 schema 43，共 14 张表：11 张参与 Sync v2 同步的业务表（`setting`、`tag`、`material`、`material_page`、`question`、`attempt`、`conversation`、`message`、`plan_item`、`memory` 与 `link`）与 3 张本机辅助表（`app_meta`、`sync_outbox`、`action_receipt`），另有 12 个索引；表清单与字段以 [01-ER数据模型](../docs/01-ER数据模型.md) 为准，建表、索引与取值集合只在 `lib/data/db/drift/tables.dart` 声明（索引用 `@TableIndex`），恢复预检与结构测试都对照实际建库结果。业务表主键是 UUIDv7 文本，由仓库在插入前用 `lib/domain/rules/uuid_v7.dart` 的 `newUuidV7()` 生成，按主键排序与按写入顺序一致；材料页按 `material_page|<材料编号>|<页码>` 生成 UUIDv5 主键，`tag`、`setting` 与 `link` 同样用确定性 UUIDv5 主键，两台设备独立建立的同一条关联在同步后合为一行。标签名称保存在同步表 `tag`，常用状态记在 `is_pinned`；标签、来源与待办关联统一由 `link` 的 `tag`、`origin` 与 `about` 三种关联种类表达，关联行按 `(kind, source_table, source_id, target_table, target_id)` 生成 UUIDv5；对象引用用 `lib/domain/models/zhixin_link.dart` 的 `ZhixinLink` 生成与解析，链接目标被删除后由界面显示“来源已删除”。账号级设置与人格写在 `setting`，本机空间状态、相机开关与本机模型设置留在 `app_meta`。材料来源类型（含 `pptx`）、题目掌握度、作答模型结论、消息角色与帮助种类、待办状态在领域层使用枚举。同步表按字符串保存枚举值，取值范围由客户端维护，读取时将无法识别的值视为 `unknown`。
- 数据库是应用私有目录里的一个 SQLite 文件，保存 14 张表，附件字节按内容哈希存放为 `assets/<哈希前两位>/<完整哈希>`，主库在首次建表前设置 `PRAGMA auto_vacuum = INCREMENTAL`。真机与本地文件测试由 `openZhixinDatabase` 在独立的后台隔离区打开文件并挂载 `DriftIsolate` 与 `NativeDatabase.opened`，由 `DatabaseGate` 协调共享与独占访问；空库直接创建当前结构，非空库必须符合 schema 43 与同步协议 v2。版本不符时停止打开并保留原库与附件，见 [ADR-0170](../docs/adr/0170-仅支持当前数据结构与协议.md)。
- 仓库的常规查询和写入在 `lib/data/db/drift/queries/` 中定义，一张表一个 `.drift` 文件，由 `build_runner` 生成类型化方法并随源文件入库，改表或改查询之后要重新运行 `dart run build_runner build`。检索里的字面命中按 `instr` 与命中位置判断的整段查询仍用手写 SQL，其余查询都在 `.drift` 文件里（[ADR-0024](../docs/adr/0024-关键词检索并入zvec.md)）。写入统一经 `WriteTransactions` 在命令事务中完成：业务行写回的同时把涉及的行登记进 `sync_outbox`，可撤销的关键操作另写一条 `action_receipt`（保留 72 小时，含逆向恢复载荷、摘要与来源消息），除此之外不再保存提交历史、检查点或触发器。
- 检索由 `lib/application/search_index_service.dart` 统一组织：业务库的 `instr` 字面匹配、zvec 单一文档混合 collection 的全文检索与可选向量语义召回经 `EvidenceRepository.verify` 按范围与来源版本核对后融合，名次倒数融合的平滑常数为 60。collection 目录名是 `documents`，位于应用私有目录的 `vector_index/` 下；全文、标量与向量写入同一个 collection，未配置嵌入模型时只写全文与预过滤字段，配置以后，查找页经 `EvidenceService.userSearchWindow` 发起的普通查询只在本机执行，可同时使用本机向量。联网的查询向量由用户点按“按意思找”或已授权的回答检索触发，结果融合与分页不再发送搜索词（[ADR-0187](../docs/adr/0187-普通查找与远程语义查询的发送范围.md)）。嵌入模型从服务端模型列表读取，查询请求携带 `purpose=query`、索引请求携带 `purpose=document`，索引键包含模型、维度与文本处理版本 `zhixin-text-v5`（取 `lib/domain/rules/embedding.dart` 的 `semanticTextVersion` 常量，B16 由 `zhixin-text-v4` 升到 v5 后旧 collection 按新索引键失效重建）；换模型、换维度或改切片规则时按新索引键清掉旧 collection 并整份重建。刷新先按来源版本与片段数比对已有条目，只重写或重算变化的来源并清理过期来源；对新增或改动的页，先在全文阶段写入无向量的片段并确认成功，再嵌入并以同一主键写入向量，嵌入失败时保留全文，恢复后只补缺向量的来源。内容在嵌入期间再次变化时，向量写入前的版本核对会丢弃迟到结果，下一次刷新按新版本重写。`semanticPageChunks` 按正文里的“备注”标记还原 PPTX 正文组与演讲者备注组的边界，两组各自切片、分别向量化，仍挂在同一页并引用到同一页（schema 42 起不再持久化语义块列）；空页不进入索引。原生 MultiQuery 也已通过 `VectorStore.searchHybrid` 接通，`SearchIndexService.nativeHybrid` 默认关闭，供后续端到端对照后再决定是否切换。提交回调带出改到的表与行标识，`AppMaintenance` 合并待处理来源，安静 3 秒后只更新受影响的来源，解析不出定位或代次、发送范围变化时退回全量。启动、整库恢复、清空与每 6 小时维护做全量核对；刷新按来源窗口读取正文与分块，写入与删除片段数累计到阈值才整理，并分别记录刷盘与整理耗时。索引可由业务库完整重建，结构损坏时删除并重建，只在本机诊断记录里留一条 `semantic_index` 说明。释放或关闭索引时先使在途刷新与检索失效，保留并等待正在进行的打开任务，过期句柄由打开流程自行关闭一次；后台线程回执后继续等待隔离区真正退出，之后调用方才能删除或重建同一路径。清空全部记录时释放句柄并删除 `vector_index/`，索引不进入数据包。zvec 0.9.0 由 `lib/data/vector/zvec_vector_index.dart` 通过 `native/zvec_bridge` 的 C++ 桥接层调用（[ADR-0112](../docs/adr/0112-zvec接入改用自建C++桥接层.md)），版本与 SHA-256 在 `tool/zvec_sdk.json`，由 `tool/fetch_zvec.dart` 下载。
- 嵌入向量由服务端代理来源计算，索引仍只在本机。服务端按无状态方式代理请求，不保存原文与向量（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 1）。刷新时先把同一段正文按 SHA-256 归并，再为全部片段请求嵌入；`lib/application/embedding_client.dart` 已删除向量查找调用与写缓存头，只请求 `POST /v1/llm/embeddings`，查询请求带 `purpose=query`、文档请求带 `purpose=document`，不再发送 `X-Zhixin-Embedding-Cache`。`lib/application/embedding_batch.dart` 统一全量与增量刷新的同步嵌入批次：生产参数为每批最多 20 条、8000 字符、并发 4、每批最多两次尝试，失败后逐条回退，遇到来源不可用时停止本轮其余请求；2026-12-20 的实测与推导见 [嵌入同步批量参数实测](../docs/嵌入同步批量参数实测.md)，成功路径的输入 Token 不因批量变大而减少。换模型后旧向量空间不再可用，本机按新索引键重建并重新生成向量。记忆召回不另建索引，`lib/application/memory_recall.dart` 在业务库筛除已删除与已过期的条目之后，按与当前提问的字面及二元组相关性、更新时间排序，置顶且未过期的条目优先占用常驻预算，口径见 [ADR-0124](../docs/adr/0124-单集合混合检索、记忆统计简化与能力原生化.md) 与 [ADR-0155](../docs/adr/0155-求助线程显式化、取消防剧透与墓碑一致.md)。
- 材料按页保存，支持 Markdown、纯文本、Word（`.docx`）、PowerPoint（`.pptx`）、图片、手动录入与 PDF：`material` 保存来源类型、目录摘要、总页数与阅读进度 `last_read_page`，`material_page` 按页从 1 起保存正文与可选页图。[文本导入](lib/application/text_import.dart)支持 `.txt`、`.md` 和 `.markdown`，每份文件上限为 4 MiB。纯文本按空行分段，Markdown 按标题分段，每个片段不超过 1800 个码位。普通短标题存入可查找的页标签，连续标题、长标题和没有正文的标题完整保留在页正文中。`.docx` 由 `lib/application/docx_import.dart` 拆成片段，原文件哈希与正文片段一起入库，引用显示为“第 N 个片段”，这类材料不能手工加页。`.pptx` 由 `lib/application/pptx_import.dart` 按 `presentation.xml` 的幻灯片顺序每张存为一页，提取标题、形状文字、表格文字与备注，备注在页正文末尾以“备注”标记单独成块，切片时按同一标记还原正文组与备注组，空页与纯图片页保留空正文，单份上限 16 MiB；DOCX 与 PPTX 共用 `lib/application/ooxml.dart` 的 ZIP 校验、关系解析与 XML 限额读取。PDF 由 `lib/application/pdf_import.dart` 调用 `pdfrx 3.7.0` 的 PDFium `chromium/8125` 逐页读取现有文字层与书签；`MaterialService.importPdf` 在本机解析，无需登录或扣积分。账号同步和云端备份可以上传整份原件。页面没有文字层时保存空正文，原文件按内容哈希存入 `assets/`，首次导入单份上限为 512 MiB 和 5000 页 且可取消。PDF 阅读页的“按范围精细解析与进度”按连续缺页分组请求，在本机逐页保存进度，按成功页结算（[ADR-0142](../docs/adr/0142-教材分段解析与成功页结算.md)）。“精细解析这一页”经确认后调用 `MaterialService.refinePdfPage`，当前账号缺少原件时先上传整份 PDF，再携带 `page_from`、`page_to` 调用 `POST /v1/materials/pdf/parse`；客户端随请求发送 `X-Zhixin-PDF-Reuse: 1`，服务端核对原件后按相同解析配置复用已生成的长期共享解析结果，只返回请求页范围并按新识别成功的页结算（[ADR-0157](../docs/adr/0157-同一原件的跨账号逐页解析复用.md)、[ADR-0167](../docs/adr/0167-PDF解析结果作为长期共享资源.md)）；成功后替换对应 `material_page.content`、更新可选页图与撤销回执，失败保留轻量正文。已计费回执按账号、文件哈希与页范围暂存在 `pdf_parse_cache/`，本机写入成功后才删除（[ADR-0132](../docs/adr/0132-材料轻量解析改用端侧PDFium并保留云端PaddleOCR精细解析.md)）。添加一页遇到已有页码时拒绝写入，用户明确更正一页时改写 `material_page.content` 与 `updated_at` 并写一条 72 小时内可撤销的回执。讨论可以带入材料与页码，回答里的引用先按页码取回原文、逐字核对，对不上的标为未核实，更正之后旧摘录不再作为依据。
- 用户从学习库、提问输入条或系统分享中[保存文本文件](lib/application/material_service.dart)时，知新在本机保留原始字节，材料记录通过 `source_file_name` 和 `source_file_hash` 保存文件名并关联原件。阅读和查找使用提取或更正后的正文，提问时搭子按页读取正文。原件随账号数据同步，导出本机备份时按哈希校验并写入数据包。直接分享的文字和原先没有文件的材料仍按正文保存。用户分享文件后选择“带入新讨论”时，知新只预填正文。
- 图片与附件按内容哈希先写入临时文件再落盘改名为 `assets/<哈希前两位>/<完整哈希>`，附件不再有元数据表，直接以内容寻址目录为索引，题目与消息保存哈希引用，界面读取时从磁盘补回 `question_images/` 缓存，同一个哈希只保存一份。图片缓存按各同步表的 `image_hash` 与 `image_hashes_json` 列清理和补建，删除前复核引用，并跳过已写入缓存但事务尚未提交的文件。客户端通过 `PRAGMA table_info` 查找同步表中以 `_hash` 或 `_hashes_json` 结尾的附件列。孤立清理与 `.zhixin.zip` 打包保留未删除、仍在回收站保留期内或仍待同步确认的行引用的附件，同步上传和补下载只检查未删除行，拉取时跳过本机未知表和未知列中的附件（`lib/data/attachment_store.dart`、`lib/data/asset_store.dart`）。
- 学习记录与题目分开建模：`conversation` 是一次连续对话工作区，`updated_at` 随新消息、切换题目与更改关联标签而推进，挂有 `attempt_id` 的讨论是某次作答的专属求助线程，只显示该次作答的帮助与批改消息；`question` 是独立的题库与错题实体，可以从工作区提案、拍题或材料页直接创建并重做，来源与关联写在 `link` 的 `origin` 与 `about` 里，不设外键；`attempt` 保存作答文字与图片、提交时刻、对错、提示或讲解的交付记录与 `grading_json`；`message` 同时承载讨论消息与归属于求助线程的帮助与批改卡片，结构化信息放在 `structured_json` 的 `proposals` 里，不再持有题目与作答外键。新题由 [QuestionRepository](lib/data/repository/question_repository.dart) 显式写入 `mastery = unrated`，与用户选定的“未掌握”分开保存。只记对错时保留原有掌握度。对错留空且没有选择新档位时，复习日期和间隔也保持原样。SM-2 只计算 `interval_days` 与 `next_review_at`，具体规则见 [01 第 3.1 节](../docs/01-ER数据模型.md#31-题目状态掌握度与复习队列)。`plan_item` 只保存标题、`todo`/`done` 两态与可选开始日期 `start_at`，与题目或材料的关联写在 `link` 的 `about` 里，首屏待办把人工待办与到期复习题合并展示并按 `link` 的 `about` 关联题目去重。1.0.0 不再记录学习时长与专注计时，`study_log`、每日截止小时与知识标签两表均已随 schema 42 删除，`learning_goal`、`question.tags` 与来源列随 schema 43 改为 `tag` 与 `link` 关联。
- 页面数据跟随写入更新：事务提交成功之后按涉及的表发布一次通知，`LiveView` 订阅的读取随之重跑，回滚的写入与没有净变化的写入不发布；整库恢复、清空与换库之后按全部表补发一次，订阅继续有效。通知按表发送，一张表被写入时读它的页面各重读一次，口径见 [ADR-0014](../docs/adr/0014-流式查询与版本通知.md)。
- 本机只有一种备份包 `.zhixin.zip`，由 `lib/data/backup/data_package_service.dart` 导出与恢复：包内是 `manifest.json`（`format_version`、`schema_version`、`app_version`、`exported_at`、`asset_count`、附件路径到 SHA-256 的映射 `assets` 与引用核对报告 `reference_report`）、保存 14 张表的 `zhixin.db`（用 `VACUUM INTO` 生成）与 `assets/` 下仍被引用的附件；导出时清空 `sync_outbox`、`action_receipt` 与 `sync_generation`、`sync_last_seq`、`sync_restore_pending` 三个游标键，诊断记录与密钥不入包。恢复要求显式声明 `format_version=1`、`schema_version=43` 并提供引用报告，先解包并核对包大小与条目预算（[ADR-0120](../docs/adr/0120-抛弃类Git本地版本引擎改用行级增量同步与单一备份.md)），再在暂存库校验结构、必需列、附件清单与引用（`manifest.json` 的 `reference_report` 与暂存库复核出的外键、`link` 悬空问题只写进恢复报告，不拒绝整包），校验通过后进入确认与替换；替换前把当前库、`question_images/` 与 `assets/` 快照到回滚目录并把阶段写入 `RestoreJournal`，正式库关闭后原子替换库与附件，失败时回滚，进程中断时下次启动按阶段记录恢复（`restore_validation.dart`、`restore_journal.dart`）。恢复成功后清空 `sync_outbox` 与 `action_receipt`、游标归零并写入 `sync_restore_pending`，下一次同步要用户确认后按本机内容重建云端；不再有版本库备份、恢复点或命名版本。备份包不提供口令加密（[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 决定 6，取代 [ADR-0128](../docs/adr/0128-本地备份包的认证加密.md)），导出入口明确提示包未加密，任何拿到该文件的人都能读出学习记录、材料与设置，需要长期保存时由用户自行保管；应用不保存、不上传口令，也没有找回入口。
- 单独阅读时，用户从“我的”选择“另存阅读副本”，解压 `zhixin-reading.zip` 后打开 `index.html`。`lib/data/backup/reading_copy.dart` 在独立 isolate 中用只读事务逐条写出当前空间的讨论、材料与笔记、题目和作答，按记录关系生成页内链接，按哈希核对本机原件。正文和附件沿用备份包的大小与条目预算，缺件时由用户选择是否只保留已有内容。副本未加密，不能用来恢复，也不读取云端或调用模型（[ADR-0186](../docs/adr/0186-离线阅读副本与整库备份的用途.md)）。

## 界面

1.0.0 的底栏为“对话、学习库、我的”（[02 第 2.1 节](../docs/02-产品与交互.md#21-主导航)、[界面重设计](../docs/界面重设计方案.md)、[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md)）。打开落在对话首屏（`now_page.dart`），从上到下是问候语、新对话引导与常驻输入条、待办区块与最多三条最近讨论；学习库（`records_page.dart`）默认落在讨论页签，页签顺序为讨论、材料、题目，三个页签共用常用标签筛选条，标题栏右侧是新增与查找；标签的新建与改名从标签筛选条进入，材料页签支持导入材料与“新建笔记”，材料详情提供“编辑笔记”。题目页（`learning_page.dart` 及 `learning_question_*.dart`）支持只记对错、按需添加作答文字与图片（最多 4 张）、请求提示或完整讲解、请求 AI 批改与自行改判。打开题目后可以直接展开历次作答。批改后，用户可以直接采纳明确的对错判定、改判或只保存作答。掌握度由用户选择，可以留空、清除或采纳建议。题目页还支持添加标签、存为笔记与查看相似题。讨论页（`discussion_page.dart`、`discussion_chat.dart`）负责提问、聊天、材料追问、提案与“转存为笔记（材料）”，作答入口在消息流的题目卡上；材料阅读页保留页内查找、更正与“就这一页提问”。我的账号卡三行，下接学习数据、备份与同步、个性与设置、关于四组。查找范围为全部、讨论、材料、题目、记忆。记忆查找的已删除筛选与回执撤销仅覆盖部分场景，不能代替回收站验收；页面与交互的现行口径以 02 与设计文档为准。

S2 二级页包括题目页（`learning_page.dart`、`learning_question_parts.dart`、`learning_question_widgets.dart`）、讨论页（`discussion_page.dart`、`discussion_chat.dart`、`discussion_cards.dart`）、拍题（`camera_capture_page.dart`、`question_crop_page.dart`）、材料阅读页（`materials_page.dart`）、统一查找（`search_page.dart`、`search_results_view.dart`）、记忆与记忆查找、账号（`account_page.dart`、`account_sections.dart`）、云端备份（`cloud_backup_page.dart`）、设置（`settings_page.dart`）、开发者模式（`developer_page.dart`）、语义索引（`embedding_settings_page.dart`）、模型代理密钥（`model_api_keys_page.dart`）、反馈、关于、法务文本（`legal_document.dart`）与首次启动引导。

界面组件与主题由 Forui 0.28.1 提供，底栏三栏与详情页共用 `ZhixinHeader`、内容区最大宽度及页面边距（`ZhixinHeader` 内部内容区同样包一层 `PageWidth` 与水平 `SafeArea`），包括讨论页与框选题目的详情页统一使用 `DetailScaffold`，普通滚动区域通过 `ZhixinSpace.pageInsets` 或贴合悬浮顶栏的 `ZhixinSpace.scrollInsets` 设定边距。详情页自建列表控制器时把控制器传给 `DetailScaffold.primaryScrollController`，三个主栏自建控制器时传给 `TabScaffold.primaryScrollController`，一页里同时挂着多个可滚动区域的（学习库的讨论、材料与题目页签）只传当前页签的控制器，状态栏点击回顶因此对主栏与详情页都生效。带页签的列表页（学习库）共用 `TabbedPageFrame`：标题栏固定为“学习库”，右侧两枚动作胶囊放查找与新增，页签是讨论、材料与题目，标签筛选条在页签下方并在三页签之间共享，题目页签另有标签、掌握度与到期三个行内筛选入口，标题栏不再放刷新。底栏页面（对话、学习库、我的）使用 `TabScaffold`：它们外面已经有一层带底栏的 `FScaffold`（见 `home_shell.dart`），键盘弹出时由它让出一次键盘高度，页面自己的骨架不再按键盘缩放，否则内容会被扣掉两个键盘高度，输入区与发送按钮被裁掉，键盘上方只剩一条空白。Android 端在原生 `MainActivity`、`styles.xml`、`main.dart` 与 `zhixinSystemOverlayStyle` 四层同时开启 Edge-to-Edge 透明状态栏与导航栏，并关闭系统对比度强加遮罩；组件通过 `context.reduceMotion` 同时读取 Android `disableAnimations` 与 iOS `reduceMotion`。组件的字号、颜色、留白和圆角从 `context.zhixin` 读取，Forui、Markdown 与 Material 控件的色值都由 `ui/design/theme.dart` 生成；按钮、输入框、选择框、列表项、卡片与折叠面板的默认样式也在这份 Forui 主题里配一次，开关的轨道、圆钮与禁用态由 `ZhixinSwitch` 自绘、色值从同一份色板取，页面不必各写一遍。页面文字不指定字族，中文与西文都跟随手机系统字体，Forui 的每一档文字也在主题里逐档去掉字族，因为指定自定义字族时中文会回落到思源黑体、绕过厂商的系统字体，而且回退字重只有常规与粗体两档，中间的档位会被就近取成粗体，所以字重只保留常规与强调两档，字距取 0；只有时间与计数保留 Forui 自带 Inter 的等宽数字，材料阅读页的大号页码与“我的”页的额度读数为同一套 Inter 的细体（wght 300），不新增字体。悬浮控制层的液态玻璃材质（统一采用 `ClipRSuperellipse` / `RSuperellipse` 超椭圆几何）与连续滑块物理引擎集中定义在 [ui/design/zhixin_glass.dart](lib/ui/design/zhixin_glass.dart)（`ZhixinGlass`、`ZhixinLiquidGlass`、`ZhixinGlassDecoration` 与 `ZhixinSlotSliderController`）：`ZhixinBottomBar`（含水平安全区与键盘 `Tab` / `Enter` / `Space` 焦点导航）、`ZhixinHeader`（左侧独立圆形玻璃返回按钮与右侧单枚或成组玻璃胶囊，滚动后只在标题后淡入垂直渐变羽化而不再画全宽毛玻璃与发丝底线）、对话首屏 `DialogueHeader` 的查找按钮、`zhixin_toast.dart`、`ZhixinMenu`、`ZhixinSelect`（`ZhixinGlass.selectStyle`）、`ZhixinSheet`（半透明磨砂渐变）、长按快捷菜单卡片、`DiscussionScrollToBottomButton`（无 `Opacity` 合成层）与引导页 `OnboardingPage` 底部悬浮胶囊共用同一套面层换算、切面高光、暗色轮廓与纯净外投影：面层颜色按自发光、透射率与色度增益三项由背景算出（`ZhixinGlass.faceTransfer`、`ZhixinGlass.faceColorFilter`），参数与切面构成参考 [liquid_glass_renderer](https://github.com/whynotmake-it/flutter_liquid_glass) 对 iOS 27 常规玻璃的公开拟合（MIT），按参数自绘、不引入该包，取舍与代价见 [ADR-0107](../docs/adr/0107-液态玻璃按公开拟合参数自绘.md)，毛玻璃按玻璃短边从 2.1 到 8（面板层封顶在 4.5，因为底板已经压了一层 0.72 以上的卡片色，模糊只透出两成上下）、再套这组颜色矩阵，上下两壁各一条 1.2 宽的切面高光，高光消失处留 0.75 宽的暗色轮廓，顶壁内阴影与加色高光由 `shaders/zhixin_glass_surface.frag` 在启动时编译、按 Flutter 超椭圆的有符号距离与像素法线逐点计算（胶囊走圆角矩形的精确解，法线用两个物理像素以上的差分，圆弧与超椭圆弧接缝处的法线因此连续；两套八分之一角参数在 45 度接缝上相差约 0.27，接缝两侧各一个逻辑像素内把距离与法线各混合一次（法线不在混合后的距离上差分，否则会被沿接缝的梯度拽偏），高光走到四角是连续渐隐的），外缘轮廓仍是 Skia 描边，着色器不可用时退回描边与渐变，系统开启“减少透明度”或“高对比度”时自动退回不透明实色卡片，而 `GroupCard`、题目与材料正文以及 Markdown 回答区始终使用实色底面与正文色。


按钮、输入框、列表、卡片与表单优先使用 Forui，对话框和短提示分别通过 `showZhixinDialog` 和 `showToast` 打开。自己画的按钮与入口统一用 `PressScale` 做按下反馈（整块缩到 0.94 到 0.96，只改绘制不改布局，松手回弹；按钮不区分长按，长按只留给有长按动作的列表行），底栏一按下就抬起滑动胶囊，玻璃按钮连玻璃一起缩，按下之后的回弹与分段控件、页内页签一致。开关统一用 [ui/design/zhixin_switch.dart](lib/ui/design/zhixin_switch.dart) 的 `ZhixinSwitch`：轨道与圆钮自绘，比 Material 的默认尺寸小一档，拨动时圆钮沿轨道滑过去、途中略微拉长再收回，时长与曲线取 `ZhixinMotion.springSnappy`，与分段控件、底栏选中块同一条弹簧；标签与说明排在左边，整行都可以按；只有开关、没有可见标签时传 `semanticsLabel` 给读屏一个名称。一张清单里同时选多项时用 [ui/design/zhixin_checkbox.dart](lib/ui/design/zhixin_checkbox.dart) 的 `ZhixinCheckbox`，它带触觉反馈，单个是/否仍用开关；深浅色这类三档互斥选项在引导页与设置页都用 `ZhixinSegmented`，不再一处用分段、另一处用下拉，主题色仍用一行圆形色块。短提示由 [ui/design/zhixin_toast.dart](lib/ui/design/zhixin_toast.dart) 的 `ZhixinToaster` 与 `ZhixinToastClearance` 在应用根部管理：基础边距在 [ui/design/theme.dart](lib/ui/design/theme.dart) 的 `zhixinToasterStyle` 中设为 `ZhixinSpace.lg`，无底部操作区的详情页贴近底部安全区，有悬浮底栏、对话首屏底部输入条、讨论输入条、引导底栏或拍照/框选底部操作栏时自动按当前可见路由及前台栏目底部控制层与软键盘实际占用高度上移避让，并通过 `showRawFToast` 包入固定 48 高的 `ZhixinLiquidGlass` 胶囊（开启毛玻璃时跳过淡入透明度合成层，避免闪烁）；停留时间按平台的输入方式分开，手机上 3 秒自动收起，桌面上保留 Forui 默认的 5 秒，带操作按钮的提示两边都停 5 秒。底部面板通过 `showZhixinSheet` 打开，日期与时间选择分别通过 `showZhixinDatePicker` 与 `showZhixinTimePicker` 打开，其中 iOS 端使用滚轮面板，Android 与桌面端的日期选择使用 [ui/design/date_time_dialogs.dart](lib/ui/design/date_time_dialogs.dart) 里由 Forui 月历组成的日期对话框、时间选择仍使用 Material 选择器，颜色、圆角与按钮样式由同一主题提供。`GroupCard` 里的行只按内容取高，面板把内容放进 `Flexible` 之后两行的抽屉跟着内容停住，不会铺满整屏、在下面留一大片空白。抽屉的标题与页名同档，下面可以再给一句说明，标题行右侧放这一张面板自己的动作；里面的单选项统一用 [ui/design/zhixin_sheet_options.dart](lib/ui/design/zhixin_sheet_options.dart) 的 `ZhixinSheetSection` 与 `ZhixinSheetOption`，选中项行尾画对勾并铺一层很淡的主色底，与浮层菜单的选中写法一致，不再在行首画圆点。弹出菜单与下拉选择（`ZhixinMenu` 与 [ui/design/zhixin_select.dart](lib/ui/design/zhixin_select.dart) 的 `ZhixinSelect`）共用 `ZhixinGlass` 悬浮玻璃浮层，内部列表行保持透明底面以透出毛玻璃；互斥的视图切换使用 `ZhixinSegmented`，等宽布局下复用 `ZhixinSlotSliderController` 连续跟手滑块：点击按柔性反馈弹簧平滑落位（末尾轻微过冲），横向拖动时滑块微幅浮起为液态玻璃透镜并伴随速度拉伸、边缘橡皮筋回弹以及文字图标色值随距离连续插值，静息态就是一块玻璃透镜，面层颜色由轨道底色按同一套换算得出（`ZhixinGlass.faceOn`），不额外采样背景，每一项按下去时由 `PressScale` 收缩几个百分点，选中滑块同时与底栏一样浮起（放大几个百分点、投影拉开，位置不动），松开或切换之后回弹回位，当前项再按不收缩；缩放与浮起只改绘制、不改版面，系统要求减少动态效果时按下与松开直接到终态。业务图标统一从 [Lucide 图标库](https://lucide.dev/icons/) 选取，通过 `FLucideIcons` 引用；底栏三栏也用同一套线条字形，选中态只靠颜色与玻璃胶囊区分，不准备选中与未选中两套图标。

提问输入条只有一份：对话首屏与讨论页共用 [ui/design/zhixin_composer.dart](lib/ui/design/zhixin_composer.dart) 的 `ComposerFrame` 与 `ComposerBar`，两者都采用 26 圆角实色白胶囊，各自悬浮叠加在对话首屏与讨论页滚动列表底端（位于底栏上方；弹出软键盘时，停靠位与键盘上沿的交界处用二阶连续曲线平滑衔接，常规悬浮布局通过合成层平移跟随键盘，既不逐帧重排阴影与整页顶栏，也不会在落回停靠位时骤停，不沉到屏幕底边再跳回，也不随上方待办卡片变化）与讨论页消息流底端，并动态向滚动列表同步底部留白，滑动页面时内容从输入条下方经过，聚焦时外框不换描边；左侧的“添加内容”入口、输入框与圆形发送（发送中换成停止）和上方附加行都共用这一套组件，页面不再各自画外框或换按钮尺寸。这个入口打开 [ui/features/attachment_entry.dart](lib/ui/features/attachment_entry.dart) 的抽屉，给拍摄照片、从相册选择与从文件选择三项：图片按原来的取图与框选流程随这条提问发送，文件先经材料服务存成材料，再把第一处加入带入来源，回答按页读到，发送后带入自动清除。

测试里单独构建页面时，外层要补 `FTheme`；页面里会弹提示的，还要补 `FToaster`。少了这两层，页面读不到主题，提示也找不到宿主。

动效与加载按 [动画流畅性优化方案](../docs/动画流畅性优化方案.md) 第 5 节执行，新增页面照下面七条写，不再另立一套：

1. 逐帧变化的透明度只用 `FadeTransition`，不用 `Opacity` 组件；逐帧位移的子树先包 `RepaintBoundary`，让动画只动合成层。`FadeIn`、`ExpandReveal` 与 `TabSlideStack` 已经把这三件事做在组件里，页面直接用。
2. 动画期间不改布局：分段选中只让滑块位移、开关切换只让圆钮在轨道上位移，颜色跟着一起插值，边框宽度与字重固定，不让整块重新布局。
3. 切栏、切页签与推入页面时读取立刻发起，回填前调用 `context.afterTransition()`，结果等过渡结束再交给界面；已有数据时返回不重播淡入，也不显示转圈。
4. 常驻但不可见的内容一律包 `TickerMode(enabled: false)`；底栏与页内页签用 `TabSlideStack` 常驻，切换只换显示，输入、筛选、滚动位置与各页签的状态因此不丢。底栏与页签按整幅页宽滑入滑出，其余位移不超过 24 像素。切栏只走底栏的点按与拖动，底栏不传 `TabSlideStack.onSwipe`，页面区域的横拖全部留给内容与列表行自己的左右滑快捷动作，因为页面先接走横拖会让行跟着偏移、切栏也常常切不成。`TabSlideStack` 的划动留给首次启动引导的两步，口径如下：拖动途中按手指位移换算进度，松手按划过的比例（约三分之一页宽）与同方向的滑动速度（300 逻辑像素每秒）决定切过去还是退回，上一趟落位还没走完时再划一次从手指按下的位置接着走、翻页按手指从已经定下的那一页起划了多远算，第二下不会被丢掉，点选相隔一栏以上的切换途中也可以接手，到头的一侧与调用方挡住的一侧只跟一小段、松手弹回，页面里能横向滚动的内容先接走横拖；划到的那一栏由调用方把 `index` 换过去，组件不自己改，调用方没换就直接弹回当前栏。引导用 `canSwipeTo` 挡住还不能去的一步，被挡住时只跟一小段。页内页签不接划动，只按 `ZhixinSegmented` 点击切换。
5. 页面路由的过渡在 `ThemeData.pageTransitionsTheme` 里配一次（Android 用系统的预测性返回，普通推入与退回用淡入加右移 24 像素；iOS 与 macOS 保留系统滑回手势；桌面淡入加右推 24 像素），各页不再各写一套；减少动态效果时直接给终态。`MaterialPageRoute` 照常写，过渡由主题统一决定。
6. 首帧之后才读到的内容（就地说明、账号页的本机空间、筛选条件行、忙碌指示、登录与找回密码两套表单、验证码一栏、回执卡、购买面板的“继续上次购买”、开发者页的可选模型与讨论页的状态行）一律用 `ExpandReveal` 展开，高度与透明度一起走，下面的内容跟着让位，不再整块跳一下；`InlineNotice` 与 `BusyLine` 已经把这段做在组件里，页面直接用，同一句说明在显示期间换字不重播。状态标签、页签上的说法与“显示已完成/收起已完成”这类换字用 `AnimatedLabel`，宽度跟着新文字平顺变化。讨论时间线追加的消息、记忆卡、建议卡与回执淡入并上移几个像素，条目按身份带稳定 key，读取更早的讨论、重新订阅与流式回答收尾换成正式消息时不重播；题目页的帮助卡在一次求助开始生成时淡入上移，生成结束换成保存后的正文不重播。分组卡片里等数据才出现的一行用 `GroupReveal`：收起时不占位置，卡片也不在它上面留一条分隔线。随骨架一起换上的内容不需要这段，骨架本身已经占住了版面。
7. 讨论页回答与题目页“搭子的帮助”共用 [ui/shared/streaming_reply.dart](lib/ui/shared/streaming_reply.dart) 的 `StreamingReplyBuffer`：按帧合并分片、转发 `AnswerProgress` 阶段，并在流结束时留出至多两百二十毫秒的末尾渐显排空窗口（主动停止、出错、空正文或开启减少动态效果时立即落定），窗口从最后一次分片起算，收尾请求之后迟到的分片会重新计时，末尾不会被提前截断；排空期间隐藏新落库的助手气泡与关联卡片并等落定后只让引用与复制入口轻柔出现，讨论页自动跟随滚到底部时避开手指拖动与贴底零偏移。首字前与思考、查阅资料阶段由 `StreamingWaitingIndicator` 给出阶段提示，末尾三点呼吸与收尾淡出均在 `CustomPainter` 内绘制，不额外叠放透明度图层；已开启正常动效的流式正文交给 [ui/shared/streaming_markdown.dart](lib/ui/shared/streaming_markdown.dart) 的 `StreamingMarkdownBody`，沿用 `Plusparse` 与 `GptMarkdownConfig` 缓存已落定段落，对短时突发分片均匀铺开，并对中文按字、西文按词、行内代码与块级元素做平滑渐显或展开入场，开启减少动态效果时直接走静态渲染。

首读占位一律用 `ListSkeleton`（与卡片同高的静态块），页面不再用居中转圈：转圈只占一行，内容读完之后下方整体下移，页面跟着跳动。详情页在骨架期间保留标题栏，列表页按将要出现的卡片高度摆好灰条。只有没有版面可占位的等待仍用 `PageLoading`，即相机预览与照片解码两处：Forui 的圆形指示默认取正文字号，手机上只有 18，看上去只是一个图标，所以这里定成 36 的直径并取主色；按钮、列表行与照片上的指示仍用 `sm`、`xs`，大小跟着所在控件走。应用启动不转圈：`StartupSplash` 在与原生启动图相同的底色中央摆同一个蓝底双色新芽图标，图标边长按 Android 12 及以上的启动图算成 288 × 56 / 108，第一帧压过一秒半才露出这一页，看上去只是启动图多停了一会儿，对话首屏出现时底色不变。登录之后换到账号空间、退出登录与删号之后换回本机空间，应用作用域会重新装配、重新开库，那一段没有版面可摆，停的也是这一页。这类差异在 Forui 的样式里改，界面里的 Material 只保留底部面板与日期时间选择两处，同一种“正在读取”因此只有一套组件。

页面之间的跳转统一经 [ui/features/navigation.dart](lib/ui/features/navigation.dart) 的一页一个函数打开，页面不互相 import，路由也只在这个文件里构造；`PlanPage` 只保留事项详情入口，不参与底栏切栏，事项详情由二级入口打开。讨论页顶栏是标题、返回与更多菜单，下方胶囊条呈现标签与材料，作答入口在消息流的题目卡上；回答进度通知默认启用，首次问答时申请权限，开关位于“设置 → 学习”；题目页顶栏按来处写轮次或“题目”，更多菜单提供编辑题目、添加或调整掌握度、存为笔记与删除题目，查看完整讲解在底部操作条上；材料阅读页顶栏是材料名与更多菜单。回答卡片已经写明本地规则并给出重新回答与登录入口时，页面不再重复一条同样内容的错误说明。页面与分节级的忙碌指示统一用 [ui/shared/workspace_widgets.dart](lib/ui/shared/workspace_widgets.dart) 的 `BusyLine`，即在操作区上方摆一条 `FProgress`；按钮里与列表行尾的等待仍用 `FCircularProgress`，大小跟着所在控件走，页面不再手写 `Padding` 包一条进度条，也不在已经加载的内容区中间另摆一个转圈。错误与失败说明统一用 `InlineNotice`（可带重试），表单字段的就地校验文字保留在字段旁。确认框统一经 `confirmZhixin` 与 `showZhixinAlert` 打开，按钮形状与取消文案不再由调用方各写一份。对话框的遮罩与长按快捷菜单一致：整屏模糊的雾度取 `ZhixinGlass.modalBackdropSigma`，模糊按动画分成四档复用现成的滤镜（`ZhixinGlass.dialogBarrierFilter`），关闭时不再逐帧新建高斯核，系统开启“减少透明度”时只压暗；卡片的底面与长按快捷菜单同取一份磨砂卡片（`ZhixinGlass.dialogStyle`），圆角同为 `ZhixinRadius.feature`，卡片自己不再补一次背景模糊。用户动作的回执分开呈现：一次性的结果只给短提示，走 `showToast`，可以撤销的走 `showActionToast`，不写进页面状态；要在页面上停一会儿的进度与要更正的说明走 `InlineNotice`，失败用错误描边与警示图标，进度与提示用中性描边；同一页同一类动作不混用两种。文案集中在 [ui/shared/copy.dart](lib/ui/shared/copy.dart)（角色名、页签名与空态句式），时钟与日期格式、设备标识的脱敏与文件大小的写法集中在 [ui/shared/format.dart](lib/ui/shared/format.dart)，间距与圆角从 `ZhixinSpace`、`ZhixinRadius` 取，两张独立卡片之间留 `space.sm`，收进同一张 `GroupCard` 的行由卡片画分隔线、不再另留间距，画面过渡、按下反馈与展开收起的时长与曲线只从 [ui/design/motion.dart](lib/ui/design/motion.dart) 取，滚动到指定位置与等待的时长由调用处给出。输入防抖、卡片分隔线与就地说明在 [ui/shared/workspace_widgets.dart](lib/ui/shared/workspace_widgets.dart)，查找页的分页与结果状态用 [ui/shared/search_state.dart](lib/ui/shared/search_state.dart) 的 `SearchState` 与 [application/paged_result.dart](lib/application/paged_result.dart) 的 `PagedResult`、`kSearchPageSize`。学习库与记忆这类由数据层推送的列表统一用 [ui/shared/live_view.dart](lib/ui/shared/live_view.dart) 的 `LiveView` 订阅：写入、撤销、导入与换库之后的重读由数据层推送，页面不再在保存或跳转返回后自己重读（[ADR-0014](../docs/adr/0014-流式查询与版本通知.md)）；账号摘要只读一次，由页面在读到时取用。读取没有完成时不提供下拉刷新这类手势：数据本来就跟着写入回来，手势重跑的是同一条读法，恢复交给内容区的 `InlineNotice` 与“重试”，已经显示的内容保持不动。对话人格与账号级设置读同步表 `setting`，本机空间状态、相机开关与本机模型设置仍读不形成提交的 `app_meta`；设置页与“对话与学习风格”面板每次打开时重新读取，对话首屏在人格切换后重新加载，整库恢复与清空之后也按新状态重读。

从对话首屏和学习库标题栏都能打开[查找页](lib/ui/features/search_page.dart)，按全部、讨论、材料、题目或记忆查找。即使当时没有命名、添加标签或转存笔记，日后仍能在本机凭几个字找到原来的讨论。[讨论结果](lib/ui/features/records_search_panel.dart)显示命中的原话、说话人和时间，点按后直接定位到这条消息，可以接着阅读前后的解释和补充。只有标题符合时，结果标明“按标题找到”，点按后打开整条讨论。

从[材料结果](lib/ui/features/materials_page.dart)可以回到对应页。只有标题或页标签符合时，结果会说明找到它的原因。原句仍在当前正文中时，阅读页会标出它的位置。搜索高亮只说明找到了这段文字，回答中的引文仍需另行核对。有本机 PDF 原件时，可以切换到“原件”查阅排版、图表和公式。从讨论转存的笔记按来源列出用户原话或搭子回答的摘录，点按后定位到原消息。用户返回查找页时，知新会核对刚才读过的内容，原文有更正或已删除时重新查找。

查找结果中每道题只占一行，摘录会注明原文出自题名、题干、参考解法、自己的作答或搭子的反馈。同一道题有多处符合时，用户可以按原句、提交次序和时间选择要看的内容。[历史作答](lib/ui/features/question_source_sheet.dart)分开显示当时的作答、搭子的反馈和批改建议。用户当时没有确认对错，结果就显示“未判定”。查看作答或参考解法时不会新建或改写草稿，用户可以从原文继续打开原题。

查找结果中的[已选来源](lib/ui/features/selected_sources.dart)可以在发送前展开核对和逐条移除。一条记录只保留最后选中的摘录，最多带入五条。[摘录位置](lib/domain/models/source_excerpt.dart)包括来源版本和原文范围，题目与作答还区分具体栏目。读取时按当前正文核对，避免长文开头替代用户选中的末句。摘录不进入文件补读、同题作答查询或重答的已读页范围，用户另外指定的材料与当前题目仍按原有授权处理。

用户在[长期记忆列表](lib/ui/features/memory_page.dart)和[记忆查找结果](lib/ui/features/memory_search_panel.dart)中点按记忆正文可以编辑，点按[来源](lib/ui/features/memory_origins.dart)可以回看当时的讨论、材料页、题目或作答。一条记忆可以有多个来源，消息和作答显示各自的发生时间。查看历史作答时，知新只展示这一次提交的内容，用户可以继续打开原题，当前草稿会保留。

用户删除原记录后，笔记和记忆的正文仍可查看和编辑，知新会隐藏对应的摘录和跳转入口。原记录恢复后，用户可以再次点按来源回看。读取来源失败时，知新会暂时隐藏摘录，用户可以单独重试读取来源。

查找页、材料选择器和讨论与材料的页内查找共用 `ZhixinSearchField`，填充色、圆角和高度与表单输入框一致，聚焦时保持原有描边。输入框左侧显示放大镜，输入后右侧出现清除按钮，命中计数、上一处、下一处与关闭按钮在输入框下方展开。首次读取时内容区用 `ListSkeleton` 占位，已有结果时再次查询才显示线性进度。学习库和查找页共用 [ZhixinChip](lib/ui/design/zhixin_chip.dart) 显示筛选条件。学习库题目页签在标签条下方提供标签、掌握度与到期三个入口，屏幕高度不足时接在标签条末尾，点按后打开 [单选面板](lib/ui/features/records_filter_sheet.dart)，选中即生效并收起。查找页在范围条下方列出当前范围可用的筛选条件，题目、材料与讨论使用 [记录筛选面板](lib/ui/features/records_search_filter_sheet.dart)，记忆使用 [记忆筛选面板](lib/ui/features/memory_filter_sheet.dart)。选中后，入口显示当前条件，行尾提供“清除”。没有命中时的空态卡里写清原因并给“清除筛选”。查找页与主列表的分页都由 `AutoLoadMore` 在滚到离底部一屏以内时自动读下一页，`LoadMoreFooter` 只作为读取失败或用户不想等时的兜底，页面不要求用户手动点“加载更多”。

列表与分组：同一类入口共用一个 `GroupCard`，行用 `GroupRow`。分组入口与学习库的题目、材料、讨论与记忆这类主列表收进这一层，同一节一张卡片，日期分组各一张卡片，行间不再留 `SizedBox` 间距，分隔线由卡片统一画；统一查找页的结果改为按范围分组、细线分隔，不套卡片，命中字用主色加粗；行首的大图标用 `GroupRow.leading`，状态标签与摘要行用 `subtitleWidget`，行收进卡片之后 `ZhixinInteractiveRow` 传 `clipRadius: BorderRadius.zero`，由外层卡片负责圆角。行首图标、行尾箭头都可以省略：只读的步骤预览不画箭头，浮层菜单的选项只有文字与选中对勾。浮层菜单里的选项与分组行取同一套字号与留白（`GroupMenuRow`），点按、焦点与键盘顺序仍由 Forui 的菜单项承担，返回键与点外面收起的行为不变。列表行的手势统一用 [ui/design/zhixin_list_actions.dart](lib/ui/design/zhixin_list_actions.dart) 的 `ZhixinInteractiveRow`，主列表与对应的查找结果页给同一套长按预览菜单与左右滑动作，进入查找结果后手势不失效；学习库的题目与讨论标题用 `ZhixinHero` 共享元素，返回时跟着手指还原。底栏一级页用 `TabScaffold`，带返回按钮的二级页一律用 `DetailScaffold`。整块内容为空时用 `EmptyCard`：列表、查找结果与详情页主体的空态都套一张卡片，筛选之后为空用 `EmptyCard.filtered`，卡里写明原因并给“清除筛选”；浮层与对话流里不套卡，仍用 `EmptyState`，某一节的小列表为空用 `EmptyHint`。

对话框与表单：折叠区用 `forui.FAccordion`；日期选择统一用 [ui/design/zhixin_form.dart](lib/ui/design/zhixin_form.dart) 的 `ZhixinDateField`，字段标题、outline 小按钮、日历图标与可选清除动作只写一份，选择与日期这类没有内建错误行的字段用 `ZhixinFormField` 包一层；密码输入统一用同一份 `ZhixinPasswordField`，标签、锁定图标与右侧明文切换只写一份，登录、注册、找回密码、删除账号与申请 API Key 都用它；字段的校验问题写在字段旁（文本字段用 `FTextField.error`），保存按钮保持可点、点按后统一校验，服务端或整表失败才在表单底部用 `InlineNotice`。区块标题右侧的动作一律用 `SectionLink`；同一张卡片里两组内容之间的分隔线用 `CardDivider`，分组列表的行间与浮层里的动作分隔用 `HairlineDivider`，不再直接写 `Divider`。读取失败用 `InlineNotice(onRetry:)`，不在说明下面另放一个“重试”按钮。

## 外观

设置页的“深浅色”可以选跟随系统、浅色或深色，“主题色”可以在一行六个圆形色块里选蓝色、苔绿、紫、玫红、橙或石墨，两项选择都立即生效，不必重启。点选之后分段滑块、按下的回弹与色块的对勾先走完，整棵树再换主题：换主题那一帧要重建整页，与这几下动效挤在一起就能看出卡，所以 `ThemePreferenceController.select` 接一段延迟，到点才换值，而两个文件在点选那一刻就已经写好。设置页与引导外观这一步先把本页的选中态换成新选的一档，保存失败时退回控制器当前的值并在原处说明。取值分别写在应用私有目录的 `theme_mode` 与 `theme_accent` 两个文件里，不随数据包导出或恢复：主题要在数据库打开之前的第一帧生效，外观也只是这台手机上的偏好；两个文件分开保存，换深浅色不影响选中的主题色，换主题色也不影响深浅色。主题色默认蓝色，文件缺失、内容为空或存下的名称不认识时都回到蓝色，读取与回退在 `ZhixinAccent.parse` 与 `ThemePreferenceController.loadAccent` 里做。深色沿用浅色的颜色角色，只改底色的灰度、主色取值与强调色的明度；相机的取景与框选手柄压在图片上，保留黑白叠加层。

色板与主题在 [lib/ui/design/theme.dart](lib/ui/design/theme.dart) 这一个库里分成四个 part 文件：令牌在 `theme_tokens.dart`，主色家族与提醒色在 `theme_palette.dart`，Forui 与 Material 两套主题分别在 `theme_forui.dart` 与 `theme_material.dart`，页面仍只 import `theme.dart`。色板本身分成两部分：`_NeutralPalette` 是固定的中性色，深浅各一份，不随主题色改变；`ZhixinAccent` 给出六个主题色的浅色与深色主色，主色家族与提醒色由 `_palette` 按亮度与主题色派生。页面与组件读 `context.zhixin.colors`，不写死色值，也不缓存旧主题的 const 或 static 颜色；切换时 `foruiThemesFor` 与 `materialThemesFor` 给出该主题色的两套 Forui 与 Material 主题，MaterialApp 与 FTheme 随之重建，生成过的主题按“主题色加亮度”缓存，换回来时直接取。浅色画布为 `#F0F1F2`、卡片为 `#FFFFFF`、控件面为 `#E9EBEF`、表单面为 `#E5E8ED`，深色画布为 `#000000`、卡片为 `#1A1A1A`、控件面为 `#26272A`、表单面为 `#303136`、选中面为 `#343539`，页面、卡片、控件面、表单面、描边与文字在任何主题色下都不带色相（[ADR-0171](../docs/adr/0171-加深表单面并取消描边按钮.md)）；分段控件选中项不再取固定的 `surfaceSelected`，面层颜色由轨道底色换算得出，浅色下接近白、深色下比轨道亮一档，切换时不会出现比轨道更暗的一块。卡片不画描边，浅色与深色都靠填充色与页面的明度差分出层次，相邻表面不会并成一片；对话框、失败说明与浮现菜单另带 1px 描边或玻璃轮廓，信息说明与参考依据这类卡片色底不另画边；输入框、选择框与搜索框是同一种外观，圆角取 `ZhixinSpace.fieldHeight` 的一半（[ZhixinRadius.field](lib/ui/design/theme_tokens.dart)），单行两端是半圆、多行按同一档收圆角，任何状态都不画可见描边、也不随聚焦换底色，只有校验错误与禁用两态改颜色，选择框收起时与输入框是同一块面、右侧下箭头表明可以展开；填充面跟着所在底面走，卡片里的表单取比卡片暗一档的灰、深色下比卡片亮一档，直接排在页面底色上的表单与搜索框取卡片色，登录、注册与找回密码的表单不再套卡片；按钮高度取 `ZhixinSpace.buttonHeight` 的 44，输入框取 `ZhixinSpace.fieldHeight` 的 52，分段与选择控件取 `ZhixinSpace.controlHeight` 的 48，控件里的字取 `ZhixinTextStyles.control` 的 15，按钮标签取 `labelLarge` 的 14、`sm` 取 12.5，按钮与输入框按同一比例，一块面里的一行字看上去才不空；提问输入条同样不随聚焦换描边；开关关闭时的轨道取同一档描边色，浅色下在浅灰卡片上也能看出轨道，开启时换成主色。随主题色变的只有主色家族：主色用在按钮、链接、开关、选中指示、Markdown 链接与引用条上，主色浅底与容器用在下拉框、分段、标签和 Markdown 表头的底色上。六个主题色的浅色与深色主色依次是蓝色 `#2563EB`／`#5B9BFF`、苔绿 `#245C48`／`#6FCF97`、紫 `#7C3AED`／`#A78BFA`、玫红 `#BE185D`／`#F472B6`、橙 `#C2410C`／`#FB923C`、石墨 `#18181B`／`#E4E4E7`。

主色家族在 OKLCH 里派生，混色与调明度都保留主色的色相，换成别的主题色不会串到邻近的色相上。浅色下主色浅底取主色在白色上的 8%，主色容器取 15%，容器上的文字把主色压暗 0.10 的明度，压在主色上的文字是白色；深色下主色浅底取主色在黑色上的 15%、主色容器取 30%，明度都不低于 0.33，浅底在纯黑页面与深灰卡片上都分得出来，容器上的文字把主色提亮 0.10，压在主色上的文字把主色压暗 0.10，压暗之后不足 4.5:1 时继续压暗到够为止。石墨是无彩色，主色家族直接取抬高的表面、卡片与正文色，不按色相生成。提醒色默认琥珀 `#A94C08`（深色 `#F0B070`），用在草稿与优先这类需要留意的状态上；主题色为橙时提醒色改用紫色 `#7C3AED`（深色 `#A78BFA`），避免草稿标签与主按钮同色，这条规则写在生成函数里，页面不判断。错误色只表示错误与危险操作，不随主题色改变。

刻度组件集中在 [ui/design/zhixin_ticks.dart](lib/ui/design/zhixin_ticks.dart)：`ZhixinTicks` 是基础刻度，`ZhixinMasteryTicks` 仅在题目有明确评价时显示四格掌握度刻度，`ZhixinReviewTicks` 画每轮十格；颜色、刻度尺寸与文字从主题令牌取，页面不写死色值，读屏按旁边的文字朗读。

`app/test/ui/theme_test.dart` 按六个主题色乘浅深两套核对：主按钮文字与容器文字压在主色和容器上不低于 4.5:1，主色作为文字压在页面与卡片上不低于 4.5:1，链接悬停与容器文字悬停留出下限，深色浅底在页面与卡片上分得出来，换主题色时中性色与错误色逐个不变，蓝色主题的色值与换主题色之前的基线逐项一致。Forui 的悬停、按下与禁用态由基色按明度与透明度派生，色相不变；Forui 的描边统一取输入框描边色，比卡片描边深一档；Material 开关关闭时的轨道取卡片描边色、开启时取主色，圆钮压在两种轨道上都分得出来。回答正文的 Markdown 与日期时间选择器读 Material 的色板，这个色板由同一份色板直接构造，不走 `ColorScheme.fromSeed`，表面与容器的色调不会被主色染色。

## 模型

客户端只有“知新服务”一种模型来源，即服务端的模型代理；模型名默认 `zhixin-chat`，与后台配置的对外模型名一致，嵌入模型从服务端列表里选。对话固定走 OpenAI 的 Responses，地址由当前知新服务地址拼出 `/v1/llm` 再加 `/responses`，访问令牌代替 key，令牌过期时先刷新再重试；令牌与地址由 `lib/application/account_service.dart` 在每次请求前补进配置，不写进 Keystore，也不在发请求时保存。未登录或登录失效时不发模型请求，讨论页与题目页不写本地回答，只说明原因并给出登录与重试入口；除正式批改外，服务端拒绝工具声明时只补一条正文，回答下方说明这次没有引用、下一步建议与记忆；模型配置读取失败按未配置处理，不沿用上一次读到的配置。上游提供方与模型的更换由管理员在服务端后台完成，客户端不受影响，取舍见 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md)、[ADR-0050](../docs/adr/0050-客户端统一为知新服务.md)、[ADR-0052](../docs/adr/0052-客户端改用OpenAI现行请求格式.md) 与 [ADR-0117](../docs/adr/0117-模型失败不再写本地规则回答.md)。

账号页的“积分明细与消费设置”列出服务端公布的统一价目、当天免费余额、已用购买积分、预留积分与近期任务回执。应用内先使用个人免费积分，购买积分可选仅用免费、逐次询问或自动使用，后台语义索引默认不使用购买积分，用户可以另行授权并为前台操作保留免费积分。个人 API 密钥只使用购买积分，用户可以在密钥页设置单把密钥的每日上限。购买积分按自然日累计后向上取整，任务明细里的小数是计量用量，不能逐行取整后相加。计价与结算规则见 [ADR-0182](../docs/adr/0182-用户积分定价、同模型路由与成本统计.md)。

每次提问、提示、讲解、批改、向量请求或 PDF 解析有独立的任务编号，同一任务内的工具续接和分页请求各有步骤编号，传输重试沿用原步骤编号。服务端要求用户授权时，应用显示预计用量与整轮上限，用户同意后才会重发同一步，下一次操作需要重新授权。PDF 精细解析在上传后先按页估算并列出可复用页，确认后只提交选定范围，预算上限适用于所有分批请求。服务端报告任务冲突时，应用按原编号查询回执并停止重发。

请求走一个传输层，线格式只有 Responses 一种，请求体的组装与流式解析直接写在 `ai/llm_protocol.dart` 里。系统提示发 `instructions`，消息发 `input` 条目：用户与助手消息是 `message`，条目的内容块用 `input_text` 与 `input_image`，模型发起的工具调用是 `function_call`，客户端执行后的结果是 `function_call_output`，两者按 `call_id` 配对；工具声明用扁平的 `{type:function,name,description,parameters}`，`tool_choice` 取 `auto`、`none` 或 `{type:function,name}`。输出上限用 `max_output_tokens`，取上下文上限的四分之一、最高 32768，与服务端允许的范围一致；请求带 `store: false`，也不发送 `temperature` 与 `top_p`，采样参数由上游模型的默认值决定（[ADR-0055](../docs/adr/0055-模型调用协议与上限统一.md)）。客户端不按模型名追加提供方的私有字段。普通请求、流式请求与短时繁忙的自动重试在基础等待 600 毫秒或上游 `Retry-After` 上增加最多 20% 的随机抖动，之后仍由整轮预算截断，重试判据、次数与给用户的失败提示不变。

流式响应按 SSE 规范读取：一个事件可以由多行 `data:` 组成，空行才分发，注释行标记传输层仍然存活而跳过负载，`event:`、`id:`、`retry:` 字段不影响负载，首行带 BOM 也能读。评估过 `sse`、`flutter_client_sse`、`simple_sse` 等现成包，都不能同时满足“POST 流、逐行超时与取消、无空行收尾时 flush”，因此保留自研解析器。收到响应头后传输层单独维护 `livenessTimeout`（默认 15 秒），收到注释心跳或合法非输出事件时只延长存活时限，首个有效输出期限、有效输出空闲期限与整轮预算保持不变（[ADR-0119](../docs/adr/0119-流式链路取消、写期限、心跳与首字思考暂存.md)）。增量按事件名分支：正文取 `response.output_text.delta` 的 `delta`，工具参数取 `response.function_call_arguments.delta` 并按 `output_index` 累积，`response.output_item.done` 用事件顶层的 `output_index` 归位，给出的完整参数覆盖先前的分片，正文条目只在这次流一条正文增量都没收到时才补发文字，避免把同一段正文收两遍，结束由 `response.completed` 判定，`response.incomplete` 的 `incomplete_details.reason` 为 `max_output_tokens` 时按截断保留已经生成的正文并提示，其余原因按服务端错误处理并带上原因，`response.refusal.delta` 与整段响应里的 `refusal` 按拒答处理、提示用户换一种问法，`response.failed` 与流内 `error` 事件按服务端错误处理，其余事件忽略。服务端省略 `event:` 时按负载里的 `type` 判断。非 2xx 的响应体会读出服务端自己的说明，便于定位额度、模型名与登录状态的问题；上游提供方拒绝服务端 key 时服务端只回统一的 `upstream_failed`，不转发提供方的错误正文。

[提示词](assets/prompts/buddy_system.md)按[本轮求助](lib/ai/buddy_prompt_builder.dart)选用普通讨论、简要提示、完整讲解或正式批改的规则。普通求解先给答案，用户只问一步就讲清这一步。人格只调整讲法。记忆可以帮助选择讲法，提及往事还要考虑当下是否合适。作答记录能说明对错与应用内的求助情况，无法据此断定用户独立完成。

回答正文使用 Markdown。过渡期的 8 项业务工具各有分工。`search_sources` 检索本机来源，`search_memories` 检索未删除且未过期的全局长期记忆，`read_material_page` 读取本轮命中的原文页及已授权邻页，`get_attempts` 查某道题的历次作答，`propose_questions` 批量提交题目提案，`grade_attempt` 提交正式批改，`update_memory` 提交新增、修改或删除长期记忆提案，`propose_citations` 提交带材料、页码与原文的引用（待上游模型完成正文内联 `[S1]` 评测后退役，见 [ADR-0166](../docs/adr/0166-工具分型、记忆确认收口与提案批处理.md)）。工具直接声明业务 JSON Schema，没有 `input[].text` 的知识包壳，每项工具的参数、限制与返回值由 `ai/buddy_tools.dart` 与 `assets/prompts/buddy_tools.md` 共同定义，各模式开放哪些工具由 `BuddyCapabilities` 决定。参数有误时该次调用返回说明，本轮提案在回答成功完成之后才写入或展示；`update_memory` 不接受 `source` 参数，修改与删除只接受本轮看过的记忆编号，新增的相似记忆查重由应用服务与确认条承接，记忆的适用范围和时间写在正文里，明确的有效期另存为 `valid_until`，`is_pinned` 控制是否常驻，记忆的出处由应用关联。上游模型偶发的正文 DSML 工具标记在服务端上游适配层解析成标准 `function_call` 事件，客户端只按标准结构化工具调用与正文增量处理（[ADR-0156](../docs/adr/0156-服务端瘦身、两扇门与开放门纯付费及隐私同版修订.md) 决定 5）。每轮的停止条件、材料范围与保存边界见 [00 第 9 节](../docs/00-产品定义.md#9-回答与工具调用)。

回答与记忆分开保存：模型发起的记忆新增、修改与删除均进入待确认状态，用户点“记下”或确认后才写入，点“不记”收起；新增命中相似旧记忆时在确认条提供“合并到已有记忆”入口，修改显示改动前后，删除显示原文。写入在同一事务里登记 `sync_outbox` 与一条 `action_receipt`，每张已写入的卡片对应它自己的回执，回执在 72 小时内可以一键撤销。回答里的 Markdown 外链图片不自动加载，只显示可点击的提示，用户点击后才交给系统浏览器打开。

开发者页面可以填写模型名、上下文上限与图片开关，应用据此估算输入容量并预留输出空间；连接测试用一次最小工具请求检查登录、模型名与工具调用能否返回可解析的参数（`submit_probe`），地址由当前知新服务地址拼出。

没有配置、断网或调用失败时，讨论、题目、作答、事项与记忆仍可查看与记录；回答区不写本地规则回答，说明失败原因并给出重试入口，没有模型时不生成待办建议。

## 账号与云同步

账号可选。`lib/data/cloud/server_client.dart` 是服务端的最小 HTTP 客户端，只拼路径、解 JSON 与把错误统一成 `ServerProblem`；账号会话、令牌刷新、邮箱验证、找回密码、退出登录、删除账号与“知新服务”配置在 `lib/application/account_service.dart`，令牌与设备标识只写 Android Keystore（`lib/data/cloud/account_store.dart`），服务地址与开发者模式写设备级的 `device.json`，自动同步开关与上次登录的账号、实例写账号同步级的 `sync.json`（`lib/data/cloud/device_preferences_store.dart` 与 `lib/data/cloud/sync_preferences_store.dart`），两者都在应用私有目录，不进入数据库、数据包与整库备份；同步游标在库里的 `app_meta`（`sync_last_seq` 与 `sync_generation`），导出 `.zhixin.zip` 时清空、恢复后归零并写下 `sync_restore_pending`，由用户确认后重建云端，游标不随备份恢复。没有保存地址时使用 `device_preferences_store.dart` 里的编译时默认值，正式包指向项目组的第一套实例，本地联调用 `--dart-define=ZHIXIN_SERVER_URL=...` 覆盖；开发者模式默认隐藏，在[关于页](lib/ui/features/about_page.dart)连点版本号七次才写到 `device.json`，解锁之后设置页底部出现一行入口，点开是独立的[开发者页面](lib/ui/features/developer_page.dart)。在开发者页面保存地址前，客户端调用目标实例的 `/readyz` 同时核对就绪状态、同步协议版本 `zhixinSyncProtocolVersion` 与备份库版本 `zhixinSchemaVersion`；地址只在开发者页面里显示与修改，账号页与“我的”的账号卡不再显示地址（[ADR-0108](../docs/adr/0108-服务与模型设置集中到开发者模式.md)、[ADR-0109](../docs/adr/0109-开发者模式改为隐藏入口与独立页面.md)）。登录用户可以在开发者页面里签发和撤销模型代理密钥，见 [ADR-0064](../docs/adr/0064-客户端开发者模式.md)。正式包只接受 https 地址，明文 http 只在显式开启 `ZHIXIN_ALLOW_INSECURE_SERVER` 的联调构建里可用；带令牌的服务端请求不跟随跨域重定向，同源重定向才继续。会话、进行中的刷新与同步游标都绑定到服务实例来源与账号，切换账号后丢弃旧身份的响应，并按目标账号自己的设置和游标继续同步，首次上传本机记录前要确认。设备安全存储同时保存当前会话和其他账号的会话，切换服务实例时移除所有登录凭据，详见 [ADR-0175](../docs/adr/0175-同一设备保存多个账号会话.md)。

用户注册时先用六位验证码确认邮箱，验证通过后才建立账号。验证码由邮件送达，服务端只保存带有签发标识的摘要。登录卡的“忘记密码”切换到分两步的重设表单，先填邮箱收验证码，验证码发出之后在同一张卡里填写验证码与新密码；重设成功之后服务端作废该账号的全部会话，本机只移除该账号的登录凭据。删除账号要先在确认框里重新输入当前密码，服务端回 401 `invalid_credentials` 时只提示密码错误并保留当前登录；“清除全部数据”在输入当前密码后调用服务端的清除云端数据接口，服务端回 409 时提示稍后重试，成功后清空本机当前空间与云端记录并保留账号与登录状态；退出登录、删除本机空间与删除账号的做法与之并列，删号会连同云端数据一起删除。账号页同时读 `/v1/llm/quota` 显示今日已用与每日额度，开发者页在模型名下方列出服务端 `/v1/llm/models` 返回的聊天模型，语义索引页列出可选的嵌入模型；这些读取失败只给一行说明，不影响本机功能、备份与同步。《用户须知》与《隐私政策》联网时优先从服务端的 `/legal/terms` 与 `/legal/privacy` 读取（应用内文档页带 `Accept: text/markdown` 渲染），断网或服务端不可用时回退随包内置的同一版离线正文，两者由 `tool/sync_legal_assets.dart` 从服务端源文件生成并由 `test/docs/legal_assets_test.dart` 核对一致（[ADR-0111](../docs/adr/0111-用户须知改由服务端提供.md)、[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 决定 4）；应用内这一页的标题由顶栏给出，正文开头与页名相同的一级标题在渲染之前去掉，浏览器直接打开的同一份正文仍保留那一行，去掉之后正文从标题栏下方让出一档空白开始读。

用户从“我的”或账号页进入“云端备份”。Android 设备上，用户可以点备份行尾的“更多”或长按该行，选择“另存到设备”，在系统文件选择器中保存原来的 `.zhixin.zip` 文件。另存会使用网络流量，备份包包含学习记录和附件，未加密，请妥善保管。应用只校验下载的字节，不解包、不替换本机记录，也不删除云端备份。云端列表中的 `schema_version` 与本机数据库结构版本不同时，点按该行只会另存，应用版本号不影响这个判断。列表未注明结构版本时，用户仍可选择另存，也可通过恢复预检判断能否恢复。

`lib/application/cloud_backup_service.dart` 按账号列出、下载与删除备份。上传时，`DataPackageService.exportPackageTo()` 在应用私有目录生成与“导出本地备份”相同的临时包，按文件流写入数据库和附件，随后分块计算 SHA-256，由 `server_client.dart` 按文件流发送，服务端按保留份数删除最旧的备份。下载时，`backupDownloadTo` 将响应流写入临时文件，按所选备份的字节数和 SHA-256 校验，校验失败时不交给保存器或恢复流程。用户选好保存位置后，Android 从临时文件分块写入。保存成功、取消或失败后应用清理临时包，等待用户选择保存位置时切换账号也会清理上一个账号的临时包。

用户选择恢复时，`DataPackageService.inspectPackageFile()` 按文件路径读取 ZIP，在系统临时目录中隔离解压数据库和附件，预检结果只传递路径、清单哈希与字节数。用户确认后，应用再次核对长度与哈希，按路径复制并替换数据库。用户取消确认、预检失败或恢复结束后，应用清理暂存目录。云端备份下载与本地恢复的文件上限均为 1 GiB，由 `lib/domain/rules/package_budget.dart` 定义，与服务端的 `ZHIXIN_MAX_BACKUP_BYTES` 同值。恢复预检还会由 `PackageBudget` 按 ZIP 条目元数据核对附件大小、累计解压量与压缩比。附件随同步按内容哈希上传，服务端按账号累计字节，超过账号总量配额时返回 413 `storage_full`，页面显示已用量与上限并停止本轮上传，不逐个重试。页面在 `lib/ui/features/account_page.dart` 与 `lib/ui/features/cloud_backup_page.dart`。

同步走行级游标协议 Sync v2，同步协议版本为 `zhixinSyncProtocolVersion`（2），客户端的数据库结构版本为 `zhixinSchemaVersion`（43），备份容器版本为 1，代码在 `lib/application/sync_service.dart` 与 `lib/data/repository/sync_repository.dart`。每轮同步先调 `GET /v2/sync/state` 取服务端的 `head`、`generation`、`schema_version` 与 `sync_protocol_version`，协议或结构版本不一致时抛出 `SyncSchemaMismatch` 并提示升级；随后按内容哈希把本机仍在引用、服务端还没有的附件上传至服务端，超过 16 MiB 的附件使用分片续传。常规同步把 `sync_outbox` 里的待推送行按表依赖顺序分批推送（`POST /v2/sync/push`，每批最多 200 行且不超过 16 MiB，单行超限直接报错），回执核对每行的表名、主键、`server_seq` 与 `applied`（Dart 侧映射为 `accepted`），只有当前行仍与发送时相同才出队；推送之后用 `GET /v2/sync/pull` 按 `after_seq` 与 `generation` 分页拉取行与墓碑，实现在一个事务里写回业务行与 `deleted_at` 并推进游标，分页不完整或游标变化时整轮失败并保留原游标；最后下载本机缺少或校验不通过的附件。本机游标保存在 `app_meta` 的 `sync_last_seq` 与 `sync_generation`，库里没有提交、引用、快照或检查点；服务端按 `updated_at` 做行级 LWW，删除写墓碑并清空 `payload`，协议细节见 [01 第 8 章](../docs/01-ER数据模型.md#8-服务端同步表与协议sync-v2)。

首次同步在 `sync_generation` 为 0 且本机有待推送行时要求用户确认，确认后先推送再拉取；服务端按 `GET /v2/sync/state` 返回的 `head` 与 `generation` 对齐，检测到云端 `generation` 与本机不同或本机 `sync_last_seq` 超过服务端 `head` 时暂停自动同步并抛出 `SyncGenerationChanged`，提示用户先备份本机数据、核对云端内容。整库 `.zhixin.zip` 恢复之后游标归零并写入 `sync_restore_pending`，下一次同步先由用户确认“云端会改成恢复后的内容”，确认后以 `POST /v2/sync/rebaseline` 上传当前全量业务行，服务端清空该账号旧行、递增 `generation` 并按新基线重排 `server_seq`，本机用 `finishRebaseline` 记下新的 `head` 与 `generation` 并清掉恢复标记。清除全部数据或删除账号时一并清除对应空间的游标，切换账号保留原空间的游标；同步失败只记一条说明与本机诊断，本机读写不受影响。

同步请求带本机设备标识 `X-Device-Id`。设备名册走 `GET /v1/sync/devices` 与 `PUT /v1/sync/devices`：`GET` 按最近出现时间返回账号名册，账号页的“设备”一节列出名册、本机标识与最近同步时间；改名走 `PUT`，别名去掉首尾空白之后 0 至 64 个字符，留空表示清除，未知设备返回 404。同步成功之后 `SyncService` 拉一次名册并缓存在内存里，名册读取失败只影响显示，不阻塞同步；附件按内容哈希随同步上传与下载，服务端回收附件之后，本机仍在引用的文件在下一轮同步开始时按哈希补传。

`lib/application/sync_service.dart` 只依赖账号服务、`RawDatabase` 与附件存储，不换库、不清空；同步行写回在事务里完成并触发对应表的通知与 `LiveView` 重读，与普通写入共用数据库独占区。写入后延迟 750 毫秒安排同步，连续写入从首次编辑起最多等待 10 秒。普通同步只检查待推行引用的附件，前台按[跨设备更新规则](../docs/02-产品与交互.md)检查云端位置，账号页可以手动“立即同步”；同步期间暂停排期并等待当前一轮结束，换账号或换服务实例时正在进行的同步按身份代次判为失效。自动同步开关保存在 `sync.json`，账号页在首次开启时确认同步会把本机记录推送到该账号；同步结束后账号页与“我的”页显示最近一次同步结果、待推送行数与上次同步时间。

## 使用统计

匿名遥测在 `lib/application/active_report_service.dart`，本机状态在 `lib/data/cloud/telemetry_store.dart`：安装标识首次启动时随机生成并保存在应用私有目录的 `telemetry.json`，不进入数据库、数据包与整库备份；应用根在首帧之后的空闲任务里调用一次，回到前台与低频维护时再次检查，登录与未登录设备每个服务端自然日各最多成功上报一次活跃，每次尝试失败静默重试一次并写本机诊断。未登录设备把活跃、版本、平台与当天用过的功能位发给 `/v1/telemetry/active`，登录设备把同样的内容发给 `/v1/telemetry/device`；前者同时写匿名安装活跃与全设备日活，后者只写全设备日活与功能位，不写匿名安装活跃或账号活跃，登录只用于选择接口，不写入遥测。服务端在成功响应里回传采用的服务器自然日与剩余秒数，客户端保存该自然日与换算到本机时钟的截止时刻，不按设备本地日期跳过或重复发送；请求进行中新增的功能位在本轮成功后继续补发，当天稍后只补报尚未发送的增量。`telemetry.json` 只保存白名单功能枚举、当天用过的集合、已发送集合、上报日期与自然日截止时刻；八项功能统一在进入功能入口时记录，不记次数、顺序、时长、内容或页面路径。首次启动用一次说明讲清采集内容与用途，设置页“诊断与隐私”一张卡片里是“匿名使用统计与崩溃报告”开关，同时控制匿名统计与崩溃诊断上报，默认关闭，内测包与公开包同一口径（[ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 决定 4）；关闭、未看首次说明或未同意当前须知时不记录也不上报，已经上报的记录保留。现行条款版本为 10，旧同意用户重新确认；隐私文本里的功能名单、全设备日活与保存期限保持同步，口径见 [ADR-0019](../docs/adr/0019-留存统计用匿名上报.md)、[ADR-0138](../docs/adr/0138-匿名遥测恢复版本平台并统计功能使用.md) 与 [ADR-0139](../docs/adr/0139-全设备日活与统一功能入口口径.md)。

## 对话人格与原生能力

1.0.0 架构取消了插件体系：`lib/plugins/` 已整体移除，插件清单、权限门面、插件页与 `plugin.enabled.*` 键都已移除（[ADR-0124](../docs/adr/0124-单集合混合检索、记忆统计简化与能力原生化.md)）。人格设定收归“个性与设置”（见 [02 第 3.13 节](../docs/02-产品与交互.md#313-对话人格与系统分享)），系统分享与分屏拖拽由主工程的原生接收通道直接处理，不要求用户先到独立页面启用或授权。

- 人格模型与内置人格在领域层：`lib/domain/models/persona.dart` 定义 `Persona` 与按码位计数的 800 字校验，超过时由 `validatePersonaText` 说明超出的字数，不静默截断；`lib/domain/rules/builtin_personas.dart` 是四个内置人格（温和讲题、简短直接、苏格拉底追问、先立提纲）；`lib/application/persona_catalog.dart` 按 `setting` 表的 `persona.item.<人格 id>` 与 `persona.active` 读写账号级人格设置，内置人格与默认值不预写，启用人格时写入标识、停用写入空对象，整库恢复与清空之后重新读取；`SettingsPersonaStore` 把设置仓接到 `PersonaStore` 接口，读写走写事务并登记同步待推队列，目录只经 `SettingsServices.personas` 访问。
- 管理入口在“我的 → 对话与学习风格”与设置页的“学习”一节，打开 [ui/features/persona_dialog.dart](lib/ui/features/persona_dialog.dart) 选择内置风格或停用，也可以粘贴别人分享的纯文本、新建、编辑与删除自定义风格，文本超过 800 个码位时由校验说明超出的字数。人格段落由 `ai/buddy_prompt_builder.dart` 拼在核心规则之后、当前时间与记忆之前，启用人格时另有一条规则说明用户本轮说明、人格与记忆讲解偏好的顺序与边界；停用后下一次请求不再带人格段落，读取到超长文本时用 `truncateCodePoints` 兜底。

## 发布

### 签名

正式安装包由 GitHub Actions 构建。发版任务从受保护的 `signing` 环境读取下列四项密钥配置，还原 keystore，
再生成 `android/key.properties`。如果缺少其中任意一项，发版任务会在“检查签名 secrets”步骤停止，
不会产出 debug 签名的安装包。

| Secret | 内容 |
|---|---|
| `PROD_RELEASE_KEYSTORE_BASE64` | keystore 文件的 base64，用 `base64 -w0 release.jks`（macOS 用 `base64 -i release.jks`）生成 |
| `PROD_RELEASE_KEYSTORE_PASSWORD` | keystore 口令 |
| `PROD_RELEASE_KEY_ALIAS` | 密钥别名 |
| `PROD_RELEASE_KEY_PASSWORD` | 密钥口令 |
| `SENTRY_DSN` | 自建 GlitchTip 项目 DSN，例如 `https://<key>@zhixin.chensiyuan.work/errors/1`；只用于错误上报，缺失时发版失败 |

keystore 与口令由发版人保管，仓库与本机工程目录都不放：CI 把还原出来的 keystore 写到 runner 的临时目录，
`key.properties` 里用绝对路径引用它，发版结束随 runner 一起销毁。发版任务在构建之后用 `apksigner` 核对证书
与已发布的 0.6.0 安装包的证书 SHA-256 指纹一致，并核对 APK 里 arm64 目录下的 zvec C 库与桥接层动态依赖，随后对包体记录版本、提交与 SHA-256，再用 Ed25519 与 ML-DSA-65 私钥签发清单。发版任务还把仓库 Secret
`SENTRY_DSN` 通过 `--dart-define` 传给 `flutter build apk`（[release.yml](../.github/workflows/release.yml) 的“构建 release APK”步骤）；缺失 DSN 时这一步直接失败。自建实例是运行在 `https://zhixin.chensiyuan.work/errors/` 的 GlitchTip 7.0.1，兼容 `sentry_flutter` 的错误事件协议，项目 DSN 带 `/errors/1` 路径前缀；事件字段仍按 [ADR-0006](../docs/adr/0006-诊断报告的采集范围.md) 脱敏。GlitchTip 不接收 Sentry sessions，所以初始化时 `enableAutoSessionTracking = false`；`tracesSampleRate = 0`、`sendDefaultPii = false`、原生崩溃处理关闭与 `beforeSend = prepareCrashReport` 保持不变（[ADR-0136](../docs/adr/0136-错误上报改用自建GlitchTip.md)）。发版任务先复用 [app-verify.yml](../.github/workflows/app-verify.yml) 的静态检查与单元测试，通过之后再构建。

### 发布清单签名

客户端只根据每条记录的 `key_id` 选择可信密钥清单中仍有效的 Ed25519 公钥，缺少编号或可信密钥时拒绝更新。服务端用 Ed25519 与 ML-DSA-65 双签，并在分发之前用可信密钥文件验证整套清单。发版人需要在仓库外分别生成两把独立的密钥，原有 Ed25519 密钥继续使用，首次配置时才执行下面的 Ed25519 命令。发版人应在安全的密钥管理系统中保存两把私钥的备份。

```bash
openssl genpkey -algorithm Ed25519 -out release-signing.pem
openssl pkey -in release-signing.pem -pubout -out release-signing.pub.pem
base64 -w0 release-signing.pem   # 结果存入 signing 环境的 PROD_RELEASE_SIGNING_KEY_BASE64
```

`lib/platform/release_signing_key.dart` 只读取构建参数 `RELEASE_TRUST_JSON` 中的可信密钥清单，不内嵌 PEM 公钥。CI 从 `PROD_RELEASE_SIGNING_KEY_BASE64` 提取原始 32 字节 Ed25519 公钥（标准 base64）并与 `RELEASE_TRUST_JSON` 里 `RELEASE_KEY_ID` 对应的 `ed25519_public_key` 核对配对后，对安装包 SHA-256 的 64 个小写十六进制 ASCII 字节签名，末尾不加换行；`cmd/signrelease` 还会核对该私钥（通过环境变量 `RELEASE_SIGNING_KEY_BASE64` 传入）与传入的条目签名配对。发版人另需在安全终端用 `openssl rand -base64 32` 生成独立的随机种子，将结果存入受保护的 `signing` 环境密钥 `PROD_RELEASE_MLDSA_SEED`（发版任务以 `RELEASE_MLDSA_SEED` 传入 `signrelease`）。在本地通过环境变量 `RELEASE_MLDSA_SEED` 提供种子，在仓库的 `server/` 目录执行 `go run ./cmd/signrelease public`，将输出的公钥存入仓库变量 `RELEASE_MLDSA_PUBLIC_KEY`。该 ML-DSA-65 公钥仅用于服务端双签与发版前可信清单核对，不再通过 `--dart-define` 传入客户端构建。缺少配置或密钥不配对时发版失败。本地构建若没有提供 `RELEASE_TRUST_JSON`，客户端不会提示更新。

清单外层还有一个 `manifest` 对象，用同一把 Ed25519 私钥与 ML-DSA-65 私钥给整份清单签名，字段是 `key_id`、`sequence`、`valid_until`、`signature` 与 `ml_dsa_signature`；每条记录的 `key_id` 与 `manifest.key_id` 相同。发版人要在仓库设置里配置变量 `RELEASE_KEY_ID`（例如 `release-2026-12`），发版任务把它传给 `signrelease`，序号取 `github.run_number`，有效期取当前 UTC 时间加 90 天，缺失 `RELEASE_KEY_ID` 时发版失败。服务端只接受同时具备记录签名与外层签名的清单：启动时用 `ZHIXIN_RELEASE_TRUST_FILE` 指向的可信密钥文件核对密钥有效期与撤销状态，再用 `ZHIXIN_RELEASE_STATE_FILE` 记录的历史状态判断序号、内容与构建号是否回退；缺少外层签名、已过有效期或疑似回放的清单记警告并停止下发，签名不可信或格式错误时拒绝启动。

可信密钥文件在仓库外维护，服务端部署到 `/opt/zhixin/release-trust.json`，格式如下，`ed25519_public_key` 是 32 字节原始公钥的标准 base64，可用 `openssl pkey -pubin -in release-signing.pub.pem -outform DER | tail -c 32 | base64 -w0` 取得，`ml_dsa_public_key` 取 `RELEASE_MLDSA_PUBLIC_KEY`：

```json
{
  "keys": [
    {
      "id": "release-2026-12",
      "ed25519_public_key": "…32 字节原始公钥的 base64…",
      "ml_dsa_public_key": "…ML-DSA-65 公钥字节的 base64…",
      "not_before": "2026-12-01T00:00:00Z",
      "not_after": "2028-12-01T00:00:00Z",
      "revoked_at": "2027-06-01T00:00:00Z"
    }
  ]
}
```

`not_before` 与 `not_after` 必填且 `not_before` 早于 `not_after`，`revoked_at` 可选，到达之后对应密钥撤销。同一份内容还要作为仓库变量 `RELEASE_TRUST_JSON` 配置，发版任务会把它通过 `--dart-define=RELEASE_TRUST_JSON` 随包带进客户端，并在构建前核对其中包含 `RELEASE_KEY_ID` 对应的密钥、公钥长度正确且 ML-DSA-65 公钥与 `RELEASE_MLDSA_PUBLIC_KEY` 一致。客户端按清单条目的 `key_id` 选择密钥，`key_id` 为空时逐把尝试当前有效密钥，拒绝未生效、已过期或已撤销的密钥；不包含当前密钥的构建会把新清单按签名不匹配处理，所以 `RELEASE_TRUST_JSON` 与服务器的可信密钥文件必须同步更新。客户端不验证 `manifest` 外层签名与 `valid_until`，这两项由服务端在分发之前核对；客户端逐条验证 Ed25519 记录签名，`ml_dsa_public_key` 与 `ml_dsa_signature` 字段读到也忽略。

发布签名的密钥编号必须与服务端信任文件和客户端 `RELEASE_TRUST_JSON` 中的有效条目一致。轮换签名密钥时，先核对信任清单中的新公钥和有效期，再切换 `RELEASE_KEY_ID` 并重新签发清单。撤销密钥前须确认现网清单已使用新密钥签名。

发版人启动工作流时填写最终 HTTPS 地址、建议的最低版本与更新说明，工作流生成带 `manifest` 的 `releases.json` 并与哈希和签名文件一同上传。部署时先为服务端配置可信密钥文件与状态文件，再用构件中的 `releases.json` 原样替换清单并重启服务。修改清单中的任何一项都需要重新签名。服务端不向客户端下发缺少任一签名的记录，客户端按清单中的 `key_id` 选取可信公钥核对 Ed25519 记录签名，缺少密钥编号或签名时拒绝更新。浏览器负责下载，系统安装器负责核对 APK 签名，客户端没有核对浏览器下载的文件字节。详见 [ADR-0127](../docs/adr/0127-发布清单双签名与密钥迁移.md) 与 [ADR-0154](../docs/adr/0154-1.0.0前进一步精简范围并保留zvec.md) 决定 6。


正式包在 Actions 里手动运行 [release.yml](../.github/workflows/release.yml)（“发版”）；版本号按 [03 第 3 节](../docs/03-团队分工与协作.md#3-交付节奏)递增，取值以本目录 `pubspec.yaml` 的 `version` 一行为准，只由发版人（见 [03 第 2 节](../docs/03-团队分工与协作.md#2-角色)）在发包前修改；开发包的版本名带 `-dev` 且按 `com.zhixin.app.dev` 另装一个应用，“我的”页的“关于”显示构建时写入的构建名与构建号，不另存版本常量；许可页同时列出知新自身的 MIT 许可与第三方组件许可，知新自身的许可从 `platform/app_license.dart` 读取，测试会核对它与仓库根目录的 `LICENSE` 同文。

PDFium 依赖的版本由 `pubspec.lock` 锁定为 `pdfrx 3.7.0`、`pdfrx_engine 0.10.7`、`pdfium_flutter 0.4.4` 与 `pdfium_dart 0.4.4`，`pdfium_dart` 构建钩子下载 bblanchon/pdfium-binaries 的 `chromium/8125` 并按 `lib/src/pdfium_archive_integrity.dart` 中固定的 SHA-256 校验归档（Android `arm64-v8a` 归档为 `pdfium-android-arm64.tgz`，SHA-256 `0495e57163429937caaee1bdd9b07924a7098dbd51d1b97645d124e349f097b4`）。Android 仍由 `ndk.abiFilters` 只保留 `arm64-v8a`。`platform/pdfium_license.dart` 把 PDFium 的 BSD-3-Clause 与 Apache-2.0 许可原文加入关于页的许可列表；四个 Dart 包的 MIT 许可由 Flutter 许可页从 pub 包自动收集。
