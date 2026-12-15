# 知新 · 应用工程

一个懂你的学习搭子，Flutter + SQLite 单机应用。产品定义见 [00](../docs/00-产品定义.md)，数据结构见 [01](../docs/01-ER数据模型.md)，页面与验收见 [02](../docs/02-产品与交互.md)。

## 运行

```bash
flutter pub get
flutter run                 # 接一台 Android 设备或模拟器
flutter build apk --debug   # 出调试包
```

改界面或者逻辑时用热重载，不必每次出包再装到手机。`flutter run` 连上设备之后，改完代码在它的会话里按 `r`，一两秒后新代码就在设备上生效，按 `R` 热重启；模拟器与真机都支持，只有改了原生配置或者新增插件时才需要重新构建安装。

```powershell
pwsh tool/dev.ps1           # 没有设备时先启动第一台 AVD，再执行 flutter run
```

`dev.ps1` 先看 `adb devices` 里有没有已经连上的设备，没有就用 `emulator -list-avds` 里的第一台 AVD 启动模拟器，等到开机完成之后执行 `flutter run`。`-Avd` 指定 AVD，`-Device` 指定设备序列号，`-TimeoutSeconds` 调整等待开机的时间。模拟器单独起进程，脚本退出之后它仍然留着，下一次直接连上。

模拟器按物理像素决定窗口大小、按逻辑像素决定位置，在 Windows 缩放 200% 的屏幕上会开到屏幕上方之外，标题栏拖不到。窗口超出屏幕时，脚本按工作区把它收到右下角，宽高保持 1080:2400 的比例，右边留 64 逻辑像素、下边贴着工作区；窗口本来放得下就不动，`-NoFit` 关掉这一步。

模拟器上的相机是虚拟场景，语音识别走系统服务，数据库、Keystore 与界面行为与手机一致。要验证更接近真实使用的效果，用 USB 连接手机并打开 USB 调试，Android 11 以上也可以用无线调试配对，`adb devices` 能列出之后直接执行 `flutter run`。

Windows 本机跑 `flutter test` 时，zvec 的实现需要一个本机的 C 库。版本与校验和只有一处：`tool/zvec_sdk.json`（当前 zvec 0.9.0）。先执行下面的命令下载、校验并解压，再把打印出来的 `zvec_c_api.dll` 路径写进 `ZVEC_LIBRARY_PATH`：

```powershell
dart run tool/fetch_zvec.dart --target windows-amd64   # 打印 <解压目录>\lib\zvec_c_api.dll
$env:ZVEC_LIBRARY_PATH = "<解压目录>\lib\zvec_c_api.dll"
```

0.9.0 的 Windows 发布包虽然把 `zvec.dll`、`zvec_core.dll` 与 `zvec_ailego.dll` 一起放在 `lib` 目录里，但 `zvec_c_api.dll` 只依赖系统库（`KERNEL32`、`ole32` 等），不需要把它们加进 `PATH`；Android 的发布包同理，APK 里只需要 `libzvec_c_api.so` 一个文件，其余三个不必随包。没有设置 `ZVEC_LIBRARY_PATH` 时，索引契约测试、桥接层冒烟用例与后台 isolate 的用例会跳过并打印原因；CI 的 Linux 任务会用同一个脚本下载并设置好，不受影响。

桥接层 `native/zvec_bridge` 的 C++ 代码由原生资产钩子（`hook/build.dart`）在 `flutter test` 与 `flutter build` 时编译，Windows 需要装有 C++ 工具链的 Visual Studio，Linux 需要 clang 或 gcc；Android 打包由同一套钩子用 NDK 编译，版本跟 Flutter 的默认值一致（28.2.13676358）。

最低 Android 11（API 30），只出 arm64。构建需要 JDK 21 与 Android SDK 36；CI 的版本固定在 [ci.yml](../.github/workflows/ci.yml)。

## 检查

```bash
dart format --output=none --set-exit-if-changed lib test tool hook
flutter analyze
flutter test
```

CI 跑的就是这三条。构建钩子与下载脚本也在格式检查范围内，因为它们与 `lib/` 一起演进而容易被漏掉。测试用 drift 的内存库在 Dart VM 里执行同一套表结构，不必起模拟器；备份与恢复预检的只读副本用 `package:sqlite3` 打开，和执行器是同一个实现。语义索引的契约测试、桥接层冒烟用例与后台 isolate 用例在 `ZVEC_LIBRARY_PATH` 没有设置时跳过并打印原因，CI 的 Linux 任务会设置这个变量。账号与云同步的用例用 `test/support/fake_server.dart` 的进程内假服务端走登录、刷新、备份、提交序列与附件的往返，不访问网络；服务端自己的行为由 `server/` 下的 Go 用例覆盖。

界面用例里的 `preview()` 用来出预览截图：把 `ZHIXIN_UI_PREVIEW_DIR` 设成一个目录再跑对应用例，页面会按 2 倍像素截成 PNG 放进去。测试引擎只带一份占位字体，所有字形都画成方块，所以设了这个变量之后，`test/support/preview_fonts.dart` 会从系统里找一份中文字体（Windows 取微软雅黑，Linux 与 macOS 取 Noto 与苹方，也可以用 `ZHIXIN_PREVIEW_FONT` 指定文件），连同 Flutter 的图标字体与 Forui 的 Inter、Lucide 一起加载，再把两套主题的字族固定到它，截图里的标题、正文与图标才读得出内容；没有设这个变量时不加载任何字体，用例仍按占位字体的宽度判断布局与换行。

## 目录

```
assets/prompts/                              ← 系统提示、上下文说明、请求文本与工具说明，按段落读取
lib/
├── main.dart / app.dart / app_scope.dart   ← 启动、主题、开库与依赖装配
├── app_services.dart                        ← 八组服务（讨论、安排、材料、记忆、设置、数据版本、插件、账号）
├── ai/                                     ← 模型配置、HTTP 客户端、搭子提示词与解析
├── application/                            ← 用例：对话、学习、计划、记忆、设置、账号与云同步、更新检查与反馈
├── data/
│   ├── db/                                 ← drift 表结构与索引（docs/01 的唯一结构来源）、开库、访问协调
│   │   └── drift/queries/                  ← 一张表一个 .drift 文件，由 build_runner 生成类型化方法
│   ├── revisions/                          ← 触发器采集、提交历史、检查点重建、撤销、留存与两类数据包
│   ├── backup/                             ← zip 导出、旧数据版本、暂存校验与分阶段恢复
│   ├── cloud/                              ← 服务端 HTTP 客户端、账号令牌、服务地址、同步状态、发布清单验签与匿名上报状态
│   ├── diagnostics/                        ← 本机崩溃记录与自建 Sentry 上报
│   └── repository/                         ← 讨论、作答、目标、事项、记忆与设置
├── domain/
│   ├── models/                             ← 数据对象、值对象（ClockTime、TimeRange、Score、EvidenceId）与序列化
│   └── rules/                              ← 时间口径、检索切词、记忆范围、下一步建议、版本比较
├── platform/                               ← 应用信息、提示词资源、发布清单签名公钥与许可
├── plugins/
│   ├── runtime/                            ← 清单、插件接口、四个权限门面、运行时与设置读写接口
│   └── persona/                            ← 人格插件：对象与 800 字校验、内置人格、app_meta 存储
└── ui/                                     ← 现在、记录、记录检索、讨论与讨论内查找、材料与材料查找、系统学习、学习中、安排与安排查找、我的、设置、开发者、记忆与记忆查找、账号、云端备份、反馈、关于；页面导航在 navigation.dart，文案在 copy.dart
native/zvec_bridge/                          ← C++ 桥接层：按路径加载 zvec 0.9.0 的 C 库、翻译结构体、把查询结果整理成 JSON；C API 头文件在 third_party/zvec/
hook/build.dart                              ← 原生资产构建钩子：编译上面的桥接层，Dart 侧用 @Native 绑定加载
```

`ai/llm_client.dart` 是模型客户端的入口，只做导出：失败、取消与请求预算在 `ai/llm_failure.dart`，HTTP 收发与 SSE 读取在 `ai/llm_transport.dart`，Responses 的请求组装、流式事件解析与整段响应读取在 `ai/llm_protocol.dart`。`ai/ai_chat_service.dart` 按回答模式装配提示、工具和模型配置，`ai/llm_reply_reader.dart` 将增量或普通响应组装成单步结果，`ai/agent_loop.dart` 按调用顺序执行工具，并将助手消息和配对结果一起追加到续接上下文。工具规格与提案解析位于 `ai/buddy_tools.dart`，工具执行与批量调度位于 `ai/agent_tools.dart`，单步输出上限位于 `ai/llm_config.dart`，作答提问与学习步骤提示在 `ai/buddy_prompts.dart`。

提示词的规则、上下文说明、请求文本与工具说明在 `assets/prompts/`，按 `## 键名` 分段，`pubspec.yaml` 注册为 asset；`platform/prompt_assets.dart` 在启动时读取一次，`ai/prompt_text.dart` 负责解析与取段，`ai/buddy_prompt_builder.dart` 只按请求类型选取段落并替换占位符，工具说明从同一份资源读取（将在 S2 随 `buddy_tools.dart` 一并切换为 8 项扁平工具）。回答质量评测样例在 `test/evaluation/answer_quality_cases.dart`，真实模型对照按 [02 第 8.4 节](../docs/02-产品与交互.md#84-回答质量对照评测) 记录。

`application/service_runtime.dart` 是服务共用的运行环境：时间口径、数据代次、附件目录与模型调用失败的本机记录。应用根只装配一次，保存每日截止小时、整库恢复与清空之后，服务读到的是新值，不必给每个服务各传一个闭包；测试从 `test/support/service_runtime.dart` 取同一份装配。

安排页的三个表单集中在 `plan_dialogs.dart`，讨论消息与引用展示位于 `discussion_message.dart`，周视图拆在 `plan_week_view.dart`。页面继续负责加载数据与执行用户操作，周视图只接收已加载的周数据，并把选周与点击交回页面。

### 下一阶段的模块化建议

建议先在现有 Flutter 工程内按业务职责收窄接口。`AppServices` 提供八组服务入口，`AppScope` 负责依赖装配、连接替换、时间口径刷新、数据代次与附件维护，仓库字段对页面不可见，整库恢复、导入、导出与恢复点操作已经下沉到 `data/backup/data_version_service.dart`，截止小时由 `application/time_policy_controller.dart` 统一缓存与刷新，撤销经应用层 `application/undo_service.dart` 收口，语义索引配置经 `application/embedding_settings.dart` 保存与应用。下一步的收益主要来自把读路径的失败表达继续往统一的结果类型收，以及把 `plan_page.dart` 的页签继续拆开（[ADR-0014](../docs/adr/0014-流式查询与版本通知.md) 的页面重读已经换成订阅）。

1. **安排页按事项与目标订阅读取。** `plan_page.dart` 处理页面订阅与页签切换，`PlanService.watchOverview` 读取未完成事项（含已暂缓）、已完成数量与目标。事项页按页读取已完成事项，系统学习计划从首页入口进入。布局需求与验收见 [02](../docs/02-产品与交互.md)。
2. **随后收拢讨论与作答的回答入口。** `BuddyTimeline` 已经共用消息与回执展示，讨论和作答仍分别维护模型请求、失败兜底与写回流程，可以先共用回答请求的取消、失败分类和数据代次检查，同时让两个用例继续各自保存讨论消息、作答帮助与判断。`LlmClient` 的请求格式与流式解码适合按协议整理，`AgentLoop` 继续统一控制整轮预算、重试和工具调用顺序；这一批以无模型可用、停止生成、工具续接及恢复后拒绝旧回答为验收场景。
3. **给查找和引用建立明确入口。** 记录页继续使用 `SearchService` 的筛选与分页，模型上下文通过 `ContextService` 取得限定范围的材料、历史与记忆；两处共享来源标识、原文校验和索引失效规则。材料更正、改归属、撤销与恢复之后，测试应验证旧命中退出检索，同时验证独立复查期间的旧答案仍受访问限制。
4. **在业务接口可独立测试后收窄存储接口。** 应用根只承担装配，版本服务集中持有连接切换、提交回执与恢复后的数据刷新，业务用例通过所属仓库和命令事务写入。建库以 `lib/data/db/drift/tables.dart` 的表类为唯一结构来源，索引也声明在表类上，恢复预检与文档测试都对照实际建库结果；变更时同时核对外键、版本触发器、附件哈希与恢复回滚。

[`architecture_test.dart`](test/architecture_test.dart) 核对事项与目标页签的依赖方向。独立 Dart package 会增加公开 API、代码生成与测试的维护成本，等某部分有第二个使用方或独立发布需求时再评估。首批的任务指令随首批完成已经删除，要求与结论以本节为准。

## 数据

> **S1 至 S2 架构过渡说明**：代码层当前仍在 schema 36 基线上运行以便过渡内测（`0.6.0-beta`）；按 [ADR-0120](../docs/adr/0120-抛弃类Git本地版本引擎改用行级增量同步与单一备份.md) 至 [0125](../docs/adr/0125-行级游标同步v2与云端PDF解析计费边界.md) 定稿的 1.0.0 新架构（见 [01-ER数据模型](../docs/01-ER数据模型.md)，schema 37 与 Sync v2）将于 S2 切换代码实施，包括独立 `question` 表、防双算 `study_log`、`knowledge_tag`（UUIDv5）、扁平 `memory` 配不按设备聚类 `memory_usage`、移除 `data/revisions/`、单一 zvec 混合 collection 以及消除 `PrefetchService` 与冗余服务分组。下文保留当前代码结构的事实描述，S2 切表完成后同步简化。

- 业务表主键是 UUIDv7 文本，由仓库在插入前用 `lib/domain/rules/uuid_v7.dart` 的 `newUuidV7()` 生成：前 48 位是毫秒时间戳，同一毫秒内的 12 位序号递增，按主键排序与按写入顺序一致，两台设备各自生成的标识也不会相撞；外键列、版本明细的 `row_key`、撤销与恢复的定位、检查点投影与两类数据包都按这个文本标识，`profile` 仍固定为 1，提交编号、检查点编号与恢复点编号仍是整数（[ADR-0018](../docs/adr/0018-业务表主键改用UUIDv7.md)）。
- 数据库是应用私有目录里的一个 SQLite 文件，保存业务表、提交历史与附件元数据（`asset_object`），附件字节则按内容哈希存放在同级目录 `assets/<哈希前两位>/<完整哈希>` 中（[ADR-0103](../docs/adr/0103-附件改按内容哈希存文件.md)），表清单、字段与当前版本见 [01](../docs/01-ER数据模型.md)。主库在首次建表前设置 `PRAGMA auto_vacuum = INCREMENTAL` 以便后续渐进回收页空间；真机与本地文件测试通过 `openZhixinDatabase` 在独立的后台隔离区中打开文件并挂载 `DriftIsolate` 与 `NativeDatabase.opened`，打开前若检测到旧版本（schema 33 及以上）会自动在后台短任务隔离区完成无损升级并迁出附件。全库投影编码、摘要重算、检查点压缩、同步快照构建、完整性检查以及当前数据包导出均在该后台隔离区顺序执行，导入解码、版本库备份及暂存库预检则运行在 `Isolate.run` 短任务隔离区中，从而避免界面线程阻塞；SQLite 使用随包的 `sqlite3`，内存单元测试继续使用 `AppDatabase.memory()`；表结构在 `lib/data/db/drift/tables.dart`，生成文件入库，改表后要跑 `dart run build_runner build`。一条讨论就是一条学习记录，题目由首条用户消息与图片派生，作答直接挂在记录上；事项只保存一段说明，系统学习的步骤就是事项，计划只保存材料范围、顺序与继续位置。备份、恢复校验与版本包里的库副本同样用 `sqlite3` 打开，不再经过 sqflite（[ADR-0012](../docs/adr/0012-结束sqflite与drift并存.md)）。
- 仓库的常规查询和写入在 `lib/data/db/drift/queries/` 中定义，一张表一个文件，在生成时检查表名、列名、参数和可空性。生成读取在共享访问获准后选择连接，生成写入复用命令事务。执行器只保留“执行语句、读回行、开事务”三件事与生成查询两个方法，按表名拼条件的旧接口已经删除。检索里四类字面命中的整段查询仍用手写 SQL（`instr` 与命中位置的子串判断生成查询表达不了；范围规则与存在性判断共用一个表达式），其余查询都在 `.drift` 文件里，字面检索的取舍见 [ADR-0024](../docs/adr/0024-关键词检索并入zvec.md)；版本引擎、备份、恢复校验与撤销按 [ADR-0011](../docs/adr/0011-仓库查询改用drift生成代码.md) 继续使用原生 SQL，口径收敛见 [ADR-0021](../docs/adr/0021-实现口径统一与重构残留清理.md)。
- 同一个执行器上只开一个 `AppDatabase`：真机由 `openZhixinDatabase` 在后台隔离区打开一次并经 `DatabaseGate` 协调访问（跨隔离区读写与关库通过 `runWithRealAsync` 在根调度器上推进异步续体并保持调用方错误边界），恢复预检在短任务隔离区另开副本时调用 `openZhixinDatabaseInCurrentIsolate`，避免嵌套派生隔离区，结构元数据复用 `schemaMetadata` 这一个实例而不打开连接。执行整库恢复、清空数据或备份替换之前，先在 `DatabaseGate.exclusive` 内调用关闭流程并等待后台数据库隔离区完全退出、释放文件句柄（外层已持有独占锁时 `closeExclusive` 保留该状态直到新库打开完成），再完成文件替换并重开连接与通知重读；`openZhixinDatabase` 在后台隔离区退出或打开失败时直接返回原始错误并清理隔离区，同时通过 `unwrapDatabaseError` 解包 `DriftRemoteException`，使唯一约束判定与诊断错误码保持一致。drift 自带的“开了多个库”告警按运行时类型计数，多设备用例与没来得及关的库都会让它触发，测试里改由 `test/support/drift_warning_guard.dart` 按执行器判断，同一个执行器上出现第二个库直接让用例失败。
- 表结构与索引只写在 `lib/data/db/drift/tables.dart`（索引用 `@TableIndex`），`schema.dart` 不再有手写 DDL，只提供从表类派生的表名、必需列与索引名，恢复预检与文档测试都对照实际建库结果。值集合只在表类旁维护一份常量，建库 CHECK 由它生成。会话入口、会话状态、事项来源、材料种类与记忆的来源和状态在领域层是枚举，库里存字符串，读到未知值时回落 `unknown` 而不是顶成某个真实取值。
- 关键词检索并入 zvec 索引，业务库不再有 FTS5 表、关键词触发器与 `MATCH` 查询。索引拆成两个 collection：文本 collection 的 schema 固定，片段的正文写进 `content` 字段并建全文索引，只发全文查询；向量 collection 只存向量、来源键、来源版本、片段号、文本哈希与预过滤字段，不存正文。检索时两路各取候选，由应用层按名次倒数融合（RRF，平滑常数 60），向量 collection 不存正文，命中之后按当前记录重新计算摘要。没有配置嵌入模型时只有文本 collection，关键词检索照常可用；配置之后加上向量 collection，查询向量取不到时只用文本这一路并在结果里标出本次只按关键词，换模型只重建这一份（[ADR-0024](../docs/adr/0024-关键词检索并入zvec.md)、[ADR-0030](../docs/adr/0030-服务端不建检索索引.md)）。字面命中仍由业务库的 `instr` 按原字符匹配。
- 索引保存在应用私有目录的 `vector_index/` 下：文本 collection 在 `text/`，向量 collection 在 `vector/`，各自一个 collection 目录与一个同名状态文件，状态文件记录模型键、维度、文本处理版本、数据代次、刷新统计与可发送范围签名；向量这一份按嵌入模型键分目录，模型、维度或文本处理版本改变时换目录并删除旧目录，正文不重写。来源表有净变化的提交之后等 3 秒补建，启动、整版恢复与导入之后也补建；检索索引“已处理到的提交编号”记在库里的 `revision_cursor` 非阻塞位置（`search.index`），不再写进两份状态文件，刷新只读该位置之后 `revision_change` 涉及的材料页、消息与作答，删除行按旧行还原来源键、改动行按主键读回当前来源，只重写与重算这些来源，正文与向量两份 collection 都写成功才推进位置，刷新结束时再比一次 `HEAD`，期间又有提交时自动补跑一次。数据代次（`HEAD` 所在提交的 `generation`）变化、历史裁剪或可发送范围变化时把位置归零并退回全量扫描，普通写入不推进代次，只补变化的来源；同一版本内产生的旧状态文件仍然能读，里面多出来的提交编号在解析时忽略。索引里的向量与片段都能从业务库重建，结构损坏时删除并重建，界面不弹窗，只在本机诊断记录里留一条 `semantic_index` 类的说明；文本 collection 打不开或被占用时关键词与语义检索一起按不可用处理，向量 collection 打不开时关键词一路照常可用，字面命中不受影响；清空全部记录时先释放两份句柄再删除 `vector_index/`，索引不进入数据包（[ADR-0022](../docs/adr/0022-语义索引改用zvec.md)、[ADR-0030](../docs/adr/0030-服务端不建检索索引.md)）。两份 collection 都由 `lib/data/vector/zvec_vector_index.dart` 通过 `native/zvec_bridge` 的 C++ 桥接层调用 zvec 0.9.0（[ADR-0112](../docs/adr/0112-zvec接入改用自建C++桥接层.md)）：Dart 侧只负责 FFI 调用、值类型与 JSON 解码，SDK 的版本与 SHA-256 在 `tool/zvec_sdk.json`，原生库由 `tool/fetch_zvec.dart` 在构建或测试前下载。旧的单 collection 目录不再读取，随清空本机数据一起删除，开发阶段不写迁移。
- 记忆召回另用一个纯文本的 collection，目录是应用私有目录下的 `memory_index/`，与语义索引目录同级：每次召回先按 `memory` 表同步有效且未过期的条目，正文或更新时间变了才重写，删除与过期的一并清理，再以来源键列表把排序限制在本次候选之内；只取全文一路，不调用嵌入来源。记忆索引读到哪里也登记在 `revision_cursor` 的非阻塞位置（`memory.index`），只用于记录进度，落后不会漏掉内容；索引打不开时退回原来的二元组排序，索引不进数据包与版本库备份，清空全部记录时随 `vector_index/` 一起删除（[ADR-0026](../docs/adr/0026-记忆召回改用zvec全文索引.md)）。
- 向量缓存按账号保存在服务端，索引仍只在本机。索引刷新先把同一段正文按 SHA-256 归并，再向知新服务批量查找已经算过的向量（`POST /v1/llm/embeddings/lookup`，返回小端序 FP16 的 base64，解码后按现有方式归一化），只对未命中的片段发嵌入请求，因此换机、索引重建与在模型之间来回切换不必重算已经算过的部分。查找只对知新服务的来源发出，本机哈希没有这个接口，旧服务端返回 404 之后本次会话不再尝试，网络失败与 5xx 退回整批嵌入，401、403 与 429 按来源不可用停下本次更新。写缓存只在登录且自动同步开启时声明，嵌入请求带 `X-Zhixin-Embedding-Cache: 1` 之后服务端才保存，检索查询的嵌入不带这个头（[ADR-0030](../docs/adr/0030-服务端不建检索索引.md)）。
- 讨论按记录标识打开，可以没有目标归属，也可以只有图片消息；图片按内容哈希先写入临时文件并落盘改名为 `assets/<哈希前两位>/<完整哈希>`，主库的 `asset_object` 只保留长度与创建时间，消息只保存哈希引用，界面读取时从磁盘文件把临时缓存补回 `question_images/`，同一个哈希只保存一份。
- 材料按页保存，讨论可以带入材料与页码；回答里的引用先按页码取回原文、逐字核对，对不上的标为未核实，用户纠正后旧摘录不再作为依据。也可以直接导入 .docx：原文件按内容哈希与正文片段在同一条提交里写入，片段按 1 起编号，引用显示“第 N 个片段”，这类材料不能手工添加一页。纯文本文件（.txt 与 .md）走同一个导入入口，解析在 `lib/application/text_import.dart`：纯文本按空行分段，Markdown 按标题分片段并把标题记成片段标签，单个片段不超过 1800 个码位，超过 4 MB 的文件整份不读，读出来的片段与 Word 一样按页编号、按页引用。添加一页遇到已有页码时拒绝写入，不覆盖已经校对过的原文；用户明确更正一页时改写内容，修改前后的整行随这次提交留在历史里，保存后提示条可以撤销，材料详情按页列出更正记录。
- 系统学习按材料范围保存步骤与继续位置，每一步是学习事项，完成状态在系统学习与事项详情共用。
- 学习判断只保存来源、结论与依据：`assessment(kind=model)` 是模型判断，`assessment(kind=user)` 是用户填写的核对依据，两者都不标记是否核对；用户自评由作答记录中的帮助、独立性与延迟情况推出，独立性只采信用户的三选一，未选择时记为未说明，对错可以暂不判断；`attempt.delayed` 区分当场完成与隔一段时间后重做。
- 普通求助只写讨论、记忆与下一步建议；用户可以选择目标，随后保存待办或立即开始。
- 题目不关联知识点；一次作答的对错由用户选择，可以暂不判断，应用内帮助、独立性选择与提交时刻分别记录。
- 客户端本地库版本号 `zhixinSchemaVersion` 与同步协议版本号 `zhixinSyncProtocolVersion` 分开演进（[ADR-0102](../docs/adr/0102-表结构变化改走升级路径.md)）。打开本地库之前，`upgradeClientDatabaseIfNeeded` 检查 `user_version`：schema 33 与 schema 34 的非空旧库通过只读抽取业务投影、设置、同步游标与旧 `asset_chunk` 附件，经纯函数变换写入开启增量回收的临时库并核对行数、主键、外键、完整性与全部附件后原子替换原库（同时将附件迁入 `assets/` 目录），升级失败保留原库并抛出 `ClientSchemaUpgradeFailed`，高于当前版本的库拒绝降级并抛出 `ClientSchemaDowngradeUnsupported`；仅更早无转换路径的开发版本（早于 schema 33）仍由 Drift 走显式兜底重建。两类导出恢复包继续只接受当前 `zhixinSchemaVersion`（此前按 [ADR-0002](../docs/adr/0002-本地数据不做迁移.md) 一律清库的规则自 schema 35 起仅保留给无法转换的早期版本与旧包拒绝入口）。
- 每次业务写入形成一条提交，当前数据对应本机 `HEAD`。`GuardedDatabase` 把独立写入与命令事务统一收进同一个入口，触发器采集新增、修改、删除与外键级联，提交时按表和主键合并为净变化；附件字节先原子写入 `assets/`，业务行、`asset_object`、版本明细与 `HEAD` 在同一个事务提交，异常时事务回滚、盘上无主文件留待宽限期后清理。版本化表拒绝 `REPLACE`，新增表必须登记版本分类；提交身份由 `uid` 表示，界面在动作开始时生成一次、同一次动作重试时沿用，写入层按 `revision_commit.uid` 的唯一索引先查，已存在就返回原提交，推送与服务端去重也按它判断，不再有两分钟窗口（[ADR-0053](../docs/adr/0053-标识按身份顺序指纹分工并收拢提交标识.md)），界面回执指向所属提交。撤销提交可以再撤销，含义是重做：沿 `reverted_commit_id` 的回指链判断层数，重做按原提交的变化正向写回、回执不恢复，提交类型仍是 `undo`（[ADR-0044](../docs/adr/0044-撤销提交可以再撤销.md)）。查看、比较、命名、撤销与重做都从最近的检查点重建，恢复优先按保留的净变化反向写入有差异的行（增量恢复），只在起点被裁掉或明细不完整时重建两份投影，恢复与导入推进数据代次，单项撤销只限当前代次，并核对相关字段在目标提交之后是否又被修改。记忆页的新增、修改与删除同样形成提交，提示条可以撤销；数据版本页与撤销入口共用同一套结构判断，不能撤销或重做的提交在列表里直接禁用并写出原因。数据版本页有“检查数据完整性”入口，一次跑完“从最近的检查点把变更明细重放到 `HEAD`、重放摘要与 `HEAD` 记录及按当前表重算的摘要比对”，再核对附件，结果写明“通过”或者第几处不一致与处理建议；远端提交在列表里写“来自另一台设备 · 设备标识前 8 位 · 某时某分”，时间取 `authored_at`、没有时退回 `created_at`，本机提交不写来源。设置页的每日截止小时保存成一条提交，保存与撤销后应用根重新读取设置，设置页与归属日口径立即使用新值。
- 页面数据跟随写入更新：版本引擎在提交收尾把这次净变化涉及的表（连带 `revision_commit`、`revision_change`、`revision_state`）交给 `GuardedDatabase`，事务提交成功之后、独占区释放之前发布一次，回滚的写入与没有净变化的写入不发布。应用服务经 `ServiceRuntime.watch` 给出整屏读法，`GuardedDatabase.watch` 用 `DatabaseGate` 的共享访问重跑读取并只回填最新一次结果；整库恢复、清空、导入与单项撤销之后按全部表补发一次，换连接之后订阅继续有效。通知按表发送，一张表被写入时读它的页面各重读一次，粒度与代价见 [ADR-0014](../docs/adr/0014-流式查询与版本通知.md)。
- 暂停目标的操作形成一条可撤销的提交。历史裁剪或清理之后，消息里指向已删除提交的回执去掉提交编号，清理作为一条普通提交写入，没有失效回执时不形成提交。历史裁剪前先重建校验新基线；留存按时间优先：最近 14 天的提交全部保留，更早的按 256 MB 历史预算裁剪，保留天数与自动裁剪下界键 `revision_auto_retention_from` 保存在 `app_meta`（避免重启后重复裁剪）；提交超过 500 条或历史字节（提交变更明细与检查点压缩后长度之和）超过 256 MB 时，自动裁剪在空闲检查点之后触发，与手动裁剪共用同一套边界。裁剪与清理后的页空间回收只看历史字节预算与释放行情况，不再因图片或附件多而触发整库重建，启用 `PRAGMA auto_vacuum = INCREMENTAL` 的库通过 `PRAGMA incremental_vacuum` 渐进归还空闲页；盘上未被引用且超过 24 小时宽限期的孤立附件文件由垃圾回收和启动维护清理，`AssetStore.currentHashes` 直接查声明过的引用列而不再读取整库投影。
- 导出分为两类：当前数据包只含业务投影与写入 `assets/` 子路径下仍被引用的附件，导入时先落盘附件文件再追加一条提交；版本库备份与恢复点在暂存处生成 `VACUUM INTO` 数据库快照并与全部仍在引用的 `assets/<2位>/<hash>` 文件一起打包成 zip，包含 `HEAD`、历史、命名版本与附件，恢复前先校验完整性、`HEAD`、重建结果与全部附件哈希，通过后再在独占关库之后把新库与新 `assets/` 目录写入临时位置并原子切换（出错则回滚恢复）。两个恢复入口先预检再确认：本机版本恢复列出新增、修改与删除的数量，数据包恢复列出包内 `HEAD`、提交与命名版本数以及当前库规模；整库恢复在替换之前把当前状态连同 `assets/` 保存成一份版本库备份，写入应用私有目录的 `restore_points/`，恢复成功后保留，数据版本页可以回到恢复前，最多保留最近 5 份，恢复点写不出来时本次恢复不执行。两类数据包都排除诊断记录与密钥。导出与备份前按数据库引用核对附件，缺图或哈希不符时中止并列出缺项；版本库恢复前核对完整性、`HEAD`、重建结果与检查点、变更明细和当前投影引用的附件。整库恢复成功后补记的“恢复旧备份”提交只用于把这次恢复推到服务端，本机数据在换库时已经就位，重放跳过它的明细，比较与恢复预览退回检查点重建，补记时另写一份恢复后状态的检查点（[ADR-0097](../docs/adr/0097-整库恢复补记提交只用于同步.md)）；补记的差异以服务端已经确认的投影为基准，服务端序列没有的行按新增写全，其他设备从空库回放不会缺父行（[ADR-0098](../docs/adr/0098-恢复补记提交以服务端已知状态为基准.md)）。备份版本库与上传云端备份之前还会自动跑一次完整性检查，发现不一致时先说明第几处不一致与处理建议，再由用户决定取消还是继续，继续不会改动本机数据，但备份里可能缺内容。
- 备份、旧格式数据包与恢复点原先各写一遍校验：现在共用一个暂存库校验（结构版本、对象白名单、`integrity_check`、外键与必需列），旧格式包与版本库备份都走它，完整性检查统一用 `integrity_check`，不再手抄业务查询。

## 界面


界面组件与主题由 Forui 0.28.1 提供，底栏四栏与详情页共用 `ZhixinHeader`、内容区最大宽度及页面边距（`ZhixinHeader` 内部内容区同样包一层 `PageWidth` 与水平 `SafeArea`），包括讨论页与框选题目的详情页统一使用 `DetailScaffold`，普通滚动区域通过 `ZhixinSpace.pageInsets` 或贴合悬浮顶栏的 `ZhixinSpace.scrollInsets` 设定边距。详情页自建列表控制器时把控制器传给 `DetailScaffold.primaryScrollController`，四个主栏自建控制器时传给 `TabScaffold.primaryScrollController`，一页里同时挂着多个可滚动区域的（记录的材料页签、安排的两个页签）只传当前页签的控制器，状态栏点击回顶因此对主栏与详情页都生效。带页签的列表页（记录、安排）共用 `TabbedPageFrame`：标题栏固定为页名，右侧的动作胶囊放搜索与筛选，页签下面是当前页签的节标题与列表，新建与导入动作放在节标题右侧，标题栏不再放刷新。底栏页面（现在、记录、安排、我的）使用 `TabScaffold`：它们外面已经有一层带底栏的 `FScaffold`（见 `home_shell.dart`），键盘弹出时由它让出一次键盘高度，页面自己的骨架不再按键盘缩放，否则内容会被扣掉两个键盘高度，输入区与发送按钮被裁掉，键盘上方只剩一条空白。Android 端在原生 `MainActivity`、`styles.xml`、`main.dart` 与 `zhixinSystemOverlayStyle` 四层同时开启 Edge-to-Edge 透明状态栏与导航栏，并关闭系统对比度强加遮罩；组件通过 `context.reduceMotion` 同时读取 Android `disableAnimations` 与 iOS `reduceMotion`。组件的字号、颜色、留白和圆角从 `context.zhixin` 读取，Forui、Markdown 与 Material 控件的色值都由 `ui/theme.dart` 生成；按钮、输入框、选择框、列表项、卡片与折叠面板的默认样式也在这份 Forui 主题里配一次，开关的轨道、圆钮与禁用态由 `ZhixinSwitch` 自绘、色值从同一份色板取，页面不必各写一遍。页面文字不指定字族，中文与西文都跟随手机系统字体，Forui 的每一档文字也在主题里逐档去掉字族，因为指定自定义字族时中文会回落到思源黑体、绕过厂商的系统字体，而且回退字重只有常规与粗体两档，中间的档位会被就近取成粗体，所以字重只保留常规与强调两档，字距取 0；只有时间与计数保留 Forui 自带 Inter 的等宽数字。浅色使用纯白页面与纯白卡片，深色使用纯黑页面与中性深灰卡片，深浅两套的页面、卡片、描边与文字都不带色相；描边分两类，卡片、列表项、分隔线、底栏、对话框与面板用浅的 `outlineVariant`，输入框、选择框、复选框与 outline 按钮用深一档的 `outline`。主色是蓝色，只出现在按钮、链接、选中态、开关与强调卡片上，底栏的选中指示块与标签底用主色浅底 `primarySoft`，草稿与需要留意的状态使用橙黄的提醒色。悬浮控制层的液态玻璃材质（统一采用 `ClipRSuperellipse` / `RSuperellipse` 超椭圆几何）与连续滑块物理引擎集中定义在 [ui/zhixin_glass.dart](lib/ui/zhixin_glass.dart)（`ZhixinGlass`、`ZhixinLiquidGlass`、`ZhixinGlassDecoration` 与 `ZhixinSlotSliderController`）：`ZhixinBottomBar`（含水平安全区与键盘 `Tab` / `Enter` / `Space` 焦点导航）、`ZhixinHeader`（左侧独立圆形玻璃返回按钮与右侧单枚或成组玻璃胶囊，滚动后只在标题后淡入垂直渐变羽化而不再画全宽毛玻璃与发丝底线）、首页 `NowHeader` 的左右两枚圆形入口、`zhixin_toast.dart`、`ZhixinMenu`、`ZhixinSelect`（`ZhixinGlass.selectStyle`）、`ZhixinSheet`（半透明磨砂渐变）、长按快捷菜单卡片、`DiscussionScrollToBottomButton`（无 `Opacity` 合成层）与引导页 `OnboardingPage` 底部悬浮胶囊共用同一套面层换算、切面高光、暗色轮廓与纯净外投影：面层颜色按自发光、透射率与色度增益三项由背景算出（`ZhixinGlass.faceTransfer`、`ZhixinGlass.faceColorFilter`），参数与切面构成参考 [liquid_glass_renderer](https://github.com/whynotmake-it/flutter_liquid_glass) 对 iOS 27 常规玻璃的公开拟合（MIT），按参数自绘、不引入该包，取舍与代价见 [ADR-0107](../docs/adr/0107-液态玻璃按公开拟合参数自绘.md)，毛玻璃按玻璃短边从 2.1 到 8（面板层封顶在 4.5，因为底板已经压了一层 0.72 以上的卡片色，模糊只透出两成上下）、再套这组颜色矩阵，上下两壁各一条 1.2 宽的切面高光，高光消失处留 0.75 宽的暗色轮廓，顶壁内阴影与加色高光由 `shaders/zhixin_glass_surface.frag` 在启动时编译、按 Flutter 超椭圆的有符号距离与像素法线逐点计算（胶囊走圆角矩形的精确解，法线用两个物理像素以上的差分，圆弧与超椭圆弧接缝处的法线因此连续；两套八分之一角参数在 45 度接缝上相差约 0.27，接缝两侧各一个逻辑像素内把距离与法线各混合一次（法线不在混合后的距离上差分，否则会被沿接缝的梯度拽偏），高光走到四角是连续渐隐的），外缘轮廓仍是 Skia 描边，着色器不可用时退回描边与渐变，系统开启“减少透明度”或“高对比度”时自动退回不透明实色卡片，而 `GroupCard`、题目与材料正文以及 Markdown 回答区始终维持纯白/纯黑高对比度。


按钮、输入框、列表、卡片与表单优先使用 Forui，对话框和短提示分别通过 `showZhixinDialog` 和 `showToast` 打开。自己画的按钮与入口统一用 `PressScale` 做按下反馈（整块缩到 0.94 到 0.96，只改绘制不改布局，松手回弹；按钮不区分长按，长按只留给有长按动作的列表行），底栏一按下就抬起滑动胶囊，玻璃按钮连玻璃一起缩，按下之后的回弹与分段控件、页内页签一致。开关统一用 [ui/zhixin_switch.dart](lib/ui/zhixin_switch.dart) 的 `ZhixinSwitch`：轨道与圆钮自绘，比 Material 的默认尺寸小一档，拨动时圆钮沿轨道滑过去、途中略微拉长再收回，时长与曲线取 `ZhixinMotion.springSnappy`，与分段控件、底栏选中块同一条弹簧；标签与说明排在左边，整行都可以按；只有开关、没有可见标签时传 `semanticsLabel` 给读屏一个名称。一张清单里同时选多项时用 [ui/zhixin_checkbox.dart](lib/ui/zhixin_checkbox.dart) 的 `ZhixinCheckbox`，它带触觉反馈，单个是/否仍用开关；深浅色这类三档互斥选项在引导页与设置页都用 `ZhixinSegmented`，不再一处用分段、另一处用下拉，主题色仍用一行圆形色块。短提示由 [ui/zhixin_toast.dart](lib/ui/zhixin_toast.dart) 的 `ZhixinToaster` 与 `ZhixinToastClearance` 在应用根部管理：基础边距在 [ui/theme.dart](lib/ui/theme.dart) 的 `zhixinToasterStyle` 中设为 `ZhixinSpace.lg`，无底部操作区的详情页贴近底部安全区，有悬浮底栏、首页底部输入条、讨论输入条、引导底栏或拍照/框选底部操作栏时自动按当前可见路由及前台栏目底部控制层与软键盘实际占用高度上移避让，并通过 `showRawFToast` 包入固定 48 高的 `ZhixinLiquidGlass` 胶囊（开启毛玻璃时跳过淡入透明度合成层，避免闪烁）；停留时间按平台的输入方式分开，手机上 3 秒自动收起，桌面上保留 Forui 默认的 5 秒，带操作按钮的提示两边都停 5 秒。底部面板通过 `showZhixinSheet` 打开，日期与时间选择分别通过 `showZhixinDatePicker` 与 `showZhixinTimePicker` 打开，其中 iOS 端使用滚轮面板，Android 与桌面端的日期选择使用 [ui/zhixin_calendar.dart](lib/ui/zhixin_calendar.dart) 的紧凑日历对话框 `ZhixinDatePickerDialog`、时间选择仍使用 Material 选择器，颜色、圆角与按钮样式由同一主题提供。`GroupCard` 里的行只按内容取高，面板把内容放进 `Flexible` 之后两行的抽屉跟着内容停住，不会铺满整屏、在下面留一大片空白。抽屉的标题与页名同档，下面可以再给一句说明，标题行右侧放这一张面板自己的动作；里面的单选项统一用 [ui/zhixin_sheet_options.dart](lib/ui/zhixin_sheet_options.dart) 的 `ZhixinSheetSection` 与 `ZhixinSheetOption`，选中项行尾画对勾并铺一层很淡的主色底，与浮层菜单的选中写法一致，不再在行首画圆点。弹出菜单与下拉选择（`ZhixinMenu` 与 [ui/zhixin_select.dart](lib/ui/zhixin_select.dart) 的 `ZhixinSelect`）共用 `ZhixinGlass` 悬浮玻璃浮层，内部列表行保持透明底面以透出毛玻璃；互斥的视图切换使用 `ZhixinSegmented`，等宽布局下复用 `ZhixinSlotSliderController` 连续跟手滑块：点击按柔性反馈弹簧平滑落位（末尾轻微过冲），横向拖动时滑块微幅浮起为液态玻璃透镜并伴随速度拉伸、边缘橡皮筋回弹以及文字图标色值随距离连续插值，静息态就是一块玻璃透镜，面层颜色由轨道底色按同一套换算得出（`ZhixinGlass.faceOn`），不额外采样背景，每一项按下去时由 `PressScale` 收缩几个百分点，选中滑块同时与底栏一样浮起（放大几个百分点、投影拉开，位置不动），松开或切换之后回弹回位，当前项再按不收缩；缩放与浮起只改绘制、不改版面，系统要求减少动态效果时按下与松开直接到终态。业务图标统一从 [Lucide 图标库](https://lucide.dev/icons/) 选取，通过 `FLucideIcons` 引用；底栏四栏也用同一套线条字形，选中态只靠颜色与玻璃胶囊区分，不准备选中与未选中两套图标。

提问输入条只有一份：首页与讨论页共用 [ui/zhixin_composer.dart](lib/ui/zhixin_composer.dart) 的 `ComposerFrame` 与 `ComposerBar`，两者都采用 28 圆角实色白胶囊，各自悬浮叠加在首页滚动列表底端（位于底栏上方，弹出软键盘时贴着键盘上沿升起，从而保持位置固定、不随上方待办卡片变化）与讨论页消息流底端，并动态向滚动列表同步底部留白，滑动页面时内容从输入条下方经过，聚焦时外框不换描边；左侧的“添加内容”入口、输入框内的语音输入和圆形发送（发送中换成停止）与上方附加行都共用这一套组件，页面不再各自画外框或换按钮尺寸。这个入口打开 [ui/attachment_entry.dart](lib/ui/attachment_entry.dart) 的抽屉，给拍摄照片、从相册选择与从文件选择三项：图片按原来的取图与框选流程随这条提问发送，文件先经材料服务存成材料，再把第一处加入带入来源，回答按页读到，发送后带入自动清除。

测试里单独构建页面时，外层要补 `FTheme`；页面里会弹提示的，还要补 `FToaster`。少了这两层，页面读不到主题，提示也找不到宿主。

动效与加载按 [动画流畅性优化方案](../docs/动画流畅性优化方案.md) 第 5 节执行，新增页面照下面七条写，不再另立一套：

1. 逐帧变化的透明度只用 `FadeTransition`，不用 `Opacity` 组件；逐帧位移的子树先包 `RepaintBoundary`，让动画只动合成层。`FadeIn`、`ExpandReveal`、`TabSlideStack` 与 `SlideSwap` 已经把这三件事做在组件里，页面直接用。
2. 动画期间不改布局：分段选中只让滑块位移、开关切换只让圆钮在轨道上位移，颜色跟着一起插值，边框宽度与字重固定，不让整块重新布局。
3. 切栏、切页签与推入页面时读取立刻发起，回填前调用 `context.afterTransition()`，结果等过渡结束再交给界面；已有数据时返回不重播淡入，也不显示转圈。
4. 常驻但不可见的内容一律包 `TickerMode(enabled: false)`；底栏与页内页签用 `TabSlideStack` 常驻，换周这类同一块位置换内容用 `SlideSwap`，切换只换显示，输入、筛选、滚动位置与 `MaterialList` 的状态因此不丢。底栏、页签与换周按整幅页宽滑入滑出，其余位移不超过 24 像素。切栏只走底栏的点按与拖动，底栏不传 `TabSlideStack.onSwipe`，页面区域的横拖全部留给内容与列表行自己的左右滑快捷动作，因为页面先接走横拖会让行跟着偏移、切栏也常常切不成。`TabSlideStack` 的划动留给首次启动引导的两步，口径如下：拖动途中按手指位移换算进度，松手按划过的比例（约三分之一页宽）与同方向的滑动速度（300 逻辑像素每秒）决定切过去还是退回，上一趟落位还没走完时再划一次从手指按下的位置接着走、翻页按手指从已经定下的那一页起划了多远算，第二下不会被丢掉，点选相隔一栏以上的切换途中也可以接手，到头的一侧与调用方挡住的一侧只跟一小段、松手弹回，页面里能横向滚动的内容先接走横拖；划到的那一栏由调用方把 `index` 换过去，组件不自己改，调用方没换就直接弹回当前栏。引导用 `canSwipeTo` 挡住还不能去的一步，被挡住时只跟一小段。页内页签不接划动，只按 `ZhixinSegmented` 点击切换。
5. 页面路由的过渡在 `ThemeData.pageTransitionsTheme` 里配一次（Android 用系统的预测性返回，普通推入与退回用淡入加右移 24 像素；iOS 与 macOS 保留系统滑回手势；桌面淡入加右推 24 像素），各页不再各写一套；减少动态效果时直接给终态。`MaterialPageRoute` 照常写，过渡由主题统一决定。
6. 首帧之后才读到的内容（就地说明、账号页的本机空间与确认登录方式、数据版本页后出现的三节、筛选条件行、忙碌指示、登录与找回密码两套表单、验证码一栏、回执卡、购买面板的“继续上次购买”、开发者页的可选模型与讨论页的状态行）一律用 `ExpandReveal` 展开，高度与透明度一起走，下面的内容跟着让位，不再整块跳一下；`InlineNotice` 与 `BusyLine` 已经把这段做在组件里，页面直接用，同一句说明在显示期间换字不重播。状态标签、页签上的说法与“显示已完成/收起已完成”这类换字用 `AnimatedLabel`，宽度跟着新文字平顺变化。讨论时间线追加的消息、记忆卡、建议卡与回执淡入并上移几个像素，条目按身份带稳定 key，读取更早的讨论、重新订阅与流式回答收尾换成正式消息时不重播；学习页的帮助卡在一次求助开始生成时淡入上移，生成结束换成保存后的正文不重播。分组卡片里等数据才出现的一行用 `GroupReveal`：收起时不占位置，卡片也不在它上面留一条分隔线。随骨架一起换上的内容不需要这段，骨架本身已经占住了版面。
7. 讨论页回答与学习页“搭子的帮助”共用 [ui/streaming_reply.dart](lib/ui/streaming_reply.dart) 的 `StreamingReplyBuffer`：按帧合并分片、转发 `AnswerProgress` 阶段，并在流结束时留出至多两百二十毫秒的末尾渐显排空窗口（主动停止、出错、空正文或开启减少动态效果时立即落定），窗口从最后一次分片起算，收尾请求之后迟到的分片会重新计时，末尾不会被提前截断；排空期间隐藏新落库的助手气泡与关联卡片并等落定后只让引用与复制入口轻柔出现，讨论页自动跟随滚到底部时避开手指拖动与贴底零偏移。首字前与思考、查阅资料阶段由 `StreamingWaitingIndicator` 给出阶段提示，末尾三点呼吸与收尾淡出均在 `CustomPainter` 内绘制，不额外叠放透明度图层；已开启正常动效的流式正文交给 [ui/streaming_markdown.dart](lib/ui/streaming_markdown.dart) 的 `StreamingMarkdownBody`，沿用 `Plusparse` 与 `GptMarkdownConfig` 缓存已落定段落，对短时突发分片均匀铺开，并对中文按字、西文按词、行内代码与块级元素做平滑渐显或展开入场，开启减少动态效果时直接走静态渲染。

首读占位一律用 `ListSkeleton`（与卡片同高的静态块），页面不再用居中转圈：转圈只占一行，内容读完之后下方整体下移，页面跟着跳动。详情页在骨架期间保留标题栏，列表页按将要出现的卡片高度摆好灰条。一级界面切进来时已经在后台读过首屏的二级页面直接用结果，不再摆骨架。只有没有版面可占位的等待仍用 `PageLoading`，即相机预览与照片解码两处：Forui 的圆形指示默认取正文字号，手机上只有 18，看上去只是一个图标，所以这里定成 36 的直径并取主色；按钮、列表行与照片上的指示仍用 `sm`、`xs`，大小跟着所在控件走。应用启动不转圈：`StartupSplash` 在与原生启动图相同的底色中央摆同一株幼苗，高度按 Android 12 及以上的启动图算成 288 × 56 / 108，第一帧压过一秒半才露出这一页，看上去只是启动图多停了一会儿，首页出现时底色不变。登录之后换到账号空间、退出登录与删号之后换回本机空间，应用作用域会重新装配、重新开库，那一段没有版面可摆，停的也是这一页。这类差异在 Forui 的样式里改，界面里的 Material 只保留底部面板与日期时间选择两处，同一种“正在读取”因此只有一套组件。

页面之间的跳转统一经 [ui/navigation.dart](lib/ui/navigation.dart) 的一页一个函数打开，页面不互相 import，路由也只在这个文件里构造；`PlanPage` 的底栏入口与 `PlanPage.detail` 详情入口分开，详情不参与切栏。讨论页的标题栏放“开始作答”，状态行只排目标、材料、查找与一个更多操作菜单，一行放不下时换行；回答卡片已经写明本地规则并给出重新回答与登录入口时，页面不再重复一条同样内容的错误说明。页面与分节级的忙碌指示统一用 [ui/workspace_widgets.dart](lib/ui/workspace_widgets.dart) 的 `BusyLine`，即在操作区上方摆一条 `FProgress`；按钮里与列表行尾的等待仍用 `FCircularProgress`，大小跟着所在控件走，页面不再手写 `Padding` 包一条进度条，也不在已经加载的内容区中间另摆一个转圈。错误与失败说明统一用 `InlineNotice`（可带重试），表单字段的就地校验文字保留在字段旁。确认框统一经 `confirmZhixin` 与 `showZhixinAlert` 打开，按钮形状与取消文案不再由调用方各写一份。对话框的遮罩与长按快捷菜单一致：整屏模糊的雾度取 `ZhixinGlass.modalBackdropSigma`，模糊按动画分成四档复用现成的滤镜（`ZhixinGlass.dialogBarrierFilter`），关闭时不再逐帧新建高斯核，系统开启“减少透明度”时只压暗；卡片的底面与长按快捷菜单同取一份磨砂卡片（`ZhixinGlass.dialogStyle`），圆角同为 `ZhixinRadius.feature`，卡片自己不再补一次背景模糊。用户动作的回执分开呈现：一次性的结果只给短提示，走 `showToast`，可以撤销的走 `showActionToast`，不写进页面状态；要在页面上停一会儿的进度与要更正的说明走 `InlineNotice`，失败用错误描边与警示图标，进度与提示用中性描边；同一页同一类动作不混用两种。文案集中在 [ui/copy.dart](lib/ui/copy.dart)（角色名、页签名与空态句式），时钟与日期格式、设备标识的脱敏与文件大小的写法集中在 [ui/format.dart](lib/ui/format.dart)，间距与圆角从 `ZhixinSpace`、`ZhixinRadius` 取，两张独立卡片之间留 `space.sm`，收进同一张 `GroupCard` 的行由卡片画分隔线、不再另留间距，画面过渡、按下反馈与展开收起的时长与曲线只从 [ui/motion.dart](lib/ui/motion.dart) 取，滚动到指定位置与等待预读的时长由调用处给出。输入防抖、卡片分隔线与就地说明在 [ui/workspace_widgets.dart](lib/ui/workspace_widgets.dart)，查找页的分页与结果状态用 [ui/search_state.dart](lib/ui/search_state.dart) 的 `SearchState` 与 [application/paged_result.dart](lib/application/paged_result.dart) 的 `PagedResult`、`kSearchPageSize`。记录、安排、材料与记忆这类由数据层推送的列表统一用 [ui/live_view.dart](lib/ui/live_view.dart) 的 `LiveView` 订阅：写入、撤销、导入与换库之后的重读由数据层推送，页面不再在保存或跳转返回后自己重读（[ADR-0014](../docs/adr/0014-流式查询与版本通知.md)）；账号摘要与预读结果只读一次，由页面在读到时取用。读取没有完成时不提供下拉刷新这类手势：数据本来就跟着写入回来，手势重跑的是同一条读法，恢复交给内容区的 `InlineNotice` 与“重试”，已经显示的内容保持不动。插件页与人格页读的是不形成提交的 `app_meta`，仍用 [ui/data_version_watcher.dart](lib/ui/data_version_watcher.dart) 在整库恢复与清空之后重读。

查找与筛选在界面层只有一个入口：记录与安排页签上方的搜索入口、记录、安排、记忆三个查找页、材料选择器，以及当前讨论与材料详情两处页内查找都用 `ZhixinSearchField`，外框与表单输入框同一种填充面、同一种胶囊圆角与高度、不随聚焦换描边，输入框左侧固定放大镜、右侧在非空时给清除按钮，命中计数、上一处、下一处与关闭排在输入框下方的展开行里，不再与输入框挤在同一行；首查时内容区用 `ListSkeleton` 占位，读取中的线性指示只用于已有结果时的再次查询。记录、安排、记忆的整页查找与记录、安排两个列表页共用同一种筛选写法：标题栏右侧一枚筛选按钮打开底部面板，面板里按组列出单选，选中一项即生效并收起，标题行右侧给“清除”；记录列表的作答状态与目标归属用 [ui/records_filter_sheet.dart](lib/ui/records_filter_sheet.dart)，记录查找的查找范围用 [ui/records_search_filter_sheet.dart](lib/ui/records_search_filter_sheet.dart)，安排列表与安排查找共用同一份 `PlanFilter` 与 [ui/plan_filter_sheet.dart](lib/ui/plan_filter_sheet.dart)，记忆查找用 [ui/memory_filter_sheet.dart](lib/ui/memory_filter_sheet.dart)。筛过之后标题栏那一枚筛选按钮在玻璃底座内呈现主色实心胶囊与对应的前景色图标（`ZhixinHeaderAction.active`），内容区第一行用 [ui/filter_condition_line.dart](lib/ui/filter_condition_line.dart) 的 `FilterConditionLine` 写一句“当前筛选：…”，行尾给“清除”，列表页与查找页因此是同一种看得到的筛选状态；没有命中时的空态卡里也写清原因并给“清除筛选”。查找页与主列表的分页都由 `AutoLoadMore` 在滚到离底部一屏以内时自动读下一页，安排页展开“已完成”之后的续读也一样，`LoadMoreFooter` 只作为读取失败或用户不想等时的兜底，页面不要求用户手动点“加载更多”。

列表与分组：同一类入口共用一个 `GroupCard`，行用 `GroupRow`。分组入口与记录、材料、安排、记忆这类主列表，以及四个查找页的结果列表都收进这一层，同一节一张卡片，日期分组各一张卡片，行间不再留 `SizedBox` 间距，分隔线由卡片统一画；行首的大图标用 `GroupRow.leading`，状态标签与摘要行用 `subtitleWidget`，行收进卡片之后 `ZhixinInteractiveRow` 传 `clipRadius: BorderRadius.zero`，由外层卡片负责圆角。行首图标、行尾箭头都可以省略：只读的步骤预览不画箭头，浮层菜单的选项只有文字与选中对勾。浮层菜单里的选项与分组行取同一套字号与留白（`GroupMenuRow`），点按、焦点与键盘顺序仍由 Forui 的菜单项承担，返回键与点外面收起的行为不变。列表行的手势统一用 [ui/zhixin_list_actions.dart](lib/ui/zhixin_list_actions.dart) 的 `ZhixinInteractiveRow`，主列表与对应的查找结果页给同一套长按预览菜单与左右滑动作，进入查找结果后手势不失效；记录、讨论、学习、系统学习与材料的标题用 `ZhixinHero` 与目标页配对，返回时共享元素跟着手指还原。底栏一级页用 `TabScaffold`，带返回按钮的二级页一律用 `DetailScaffold`。整块内容为空时用 `EmptyCard`：列表、查找结果与详情页主体的空态都套一张卡片，筛选之后为空用 `EmptyCard.filtered`，卡里写明原因并给“清除筛选”；浮层与对话流里不套卡，仍用 `EmptyState`，某一节的小列表为空用 `EmptyHint`。

对话框与表单：折叠区用 `forui.FAccordion`；日期选择统一用 [ui/zhixin_form.dart](lib/ui/zhixin_form.dart) 的 `ZhixinDateField`，字段标题、outline 小按钮、日历图标与可选清除动作只写一份，选择与日期这类没有内建错误行的字段用 `ZhixinFormField` 包一层；密码输入统一用同一份 `ZhixinPasswordField`，标签、锁定图标与右侧明文切换只写一份，登录、注册、找回密码、删除账号与申请 API Key 都用它；字段的校验问题写在字段旁（文本字段用 `FTextField.error`），保存按钮保持可点、点按后统一校验，服务端或整表失败才在表单底部用 `InlineNotice`。区块标题右侧的动作一律用 `SectionLink`；同一张卡片里两组内容之间的分隔线用 `CardDivider`，分组列表的行间与浮层里的动作分隔用 `HairlineDivider`，不再直接写 `Divider`。列表为空用 `EmptyCard`，查找未开始或没有命中的整块说明同样用 `EmptyCard`（筛过之后为空用 `EmptyCard.filtered`），页面里某一节的小列表为空用 `EmptyHint`，浮层与对话流里不套卡、仍用 `EmptyState`，读取失败用 `InlineNotice(onRetry:)` 而不在说明下面另放一个“重试”按钮。

一级界面切进来时，[application/prefetch_service.dart](lib/application/prefetch_service.dart) 在后台读它下面几个二级界面的首屏（[ADR-0033](../docs/adr/0033-一级界面预读二级页面首屏.md)）：记忆页与数据版本页各一屏，设置页的诊断与匿名统计两个开关，云端备份列表（只在登录之后），账号与云同步页的首屏（与“我的”的账号卡共用同一份账号、同步状态与额度），“这周能做什么”的当前周结果，人格与插件页的 `app_meta`，以及记录查找与安排查找的范围选项。开发者页面不预读，打开时自己读。预读只在对应的一栏切进来之后开始，首页启动时不读这些内容；结果保留 5 分钟，页面打开时先用这一份结果，`LiveView` 的 `initial` 因此不必先摆骨架，随后按各页原来的读法继续订阅或刷新。设置、云端备份与账号只取用一次，之后再打开按当前状态重新读。学习、讨论、材料详情、系统学习与事项详情按具体条目打开，进入一级界面时还不知道要打开哪一条，仍在打开时读。

## 外观

设置页的“深浅色”可以选跟随系统、浅色或深色，“主题色”可以在一行六个圆形色块里选蓝色、苔绿、紫、玫红、橙或石墨，两项选择都立即生效，不必重启。点选之后分段滑块、按下的回弹与色块的对勾先走完，整棵树再换主题：换主题那一帧要重建整页，与这几下动效挤在一起就能看出卡，所以 `ThemePreferenceController.select` 接一段延迟，到点才换值，而两个文件在点选那一刻就已经写好。设置页与引导外观这一步先把本页的选中态换成新选的一档，保存失败时退回控制器当前的值并在原处说明。取值分别写在应用私有目录的 `theme_mode` 与 `theme_accent` 两个文件里，不随数据包导出或恢复：主题要在数据库打开之前的第一帧生效，外观也只是这台手机上的偏好；两个文件分开保存，换深浅色不影响选中的主题色，换主题色也不影响深浅色。主题色默认蓝色，文件缺失、内容为空或存下的名称不认识时都回到蓝色，读取与回退在 `ZhixinAccent.parse` 与 `ThemePreferenceController.loadAccent` 里做。深色沿用浅色的颜色角色，只改底色的灰度、主色取值与强调色的明度；相机的取景与框选手柄压在图片上，保留黑白叠加层。

色板与主题在 [lib/ui/theme.dart](lib/ui/theme.dart) 这一个库里分成四个 part 文件：令牌在 `theme_tokens.dart`，主色家族与提醒色在 `theme_palette.dart`，Forui 与 Material 两套主题分别在 `theme_forui.dart` 与 `theme_material.dart`，页面仍只 import `theme.dart`。色板本身分成两部分：`_NeutralPalette` 是固定的中性色，深浅各一份，不随主题色改变；`ZhixinAccent` 给出六个主题色的浅色与深色主色，主色家族与提醒色由 `_palette` 按亮度与主题色派生。页面与组件读 `context.zhixin.colors`，不写死色值，也不缓存旧主题的 const 或 static 颜色；切换时 `foruiThemesFor` 与 `materialThemesFor` 给出该主题色的两套 Forui 与 Material 主题，MaterialApp 与 FTheme 随之重建，生成过的主题按“主题色加亮度”缓存，换回来时直接取。浅色的页面是灰白画布、卡片为纯白，深色的页面是纯黑、卡片是中性深灰，页面、卡片、拔高的表面、描边与文字在任何主题色下都不带色相；分段控件选中项不再取固定的 `surfaceSelected`，面层颜色由轨道底色换算得出，浅色下接近白、深色下比轨道亮一档，切换时不会出现比轨道更暗的一块。卡片不画描边，浅色与深色都靠填充色与页面的明度差分出层次，相邻表面不会并成一片；对话框、失败说明与浮现菜单另带 1px 描边或玻璃轮廓，信息说明与参考依据这类卡片色底不另画边；输入框、选择框与搜索框是同一种外观，圆角取 `ZhixinSpace.fieldHeight` 的一半（[ZhixinRadius.field](lib/ui/theme_tokens.dart)），单行两端是半圆、多行按同一档收圆角，任何状态都不画可见描边、也不随聚焦换底色，只有校验错误与禁用两态改颜色，选择框收起时与输入框是同一块面、右侧下箭头表明可以展开；填充面跟着所在底面走，卡片里的表单取比卡片暗一档的灰、深色下比卡片亮一档，直接排在页面底色上的表单与搜索框取卡片色，登录、注册与找回密码的表单不再套卡片；按钮高度取 `ZhixinSpace.controlHeight` 的 48，输入框取 `ZhixinSpace.fieldHeight` 的 52，控件里的字取 `ZhixinTextStyles.control` 的 15，按钮与输入框按同一比例，一块面里的一行字看上去才不空，按钮 `sm` 取 13；提问输入条同样不随聚焦换描边；开关关闭时的轨道取同一档描边色，浅色下在白色卡片上也能看出轨道，开启时换成主色。随主题色变的只有主色家族：主色用在按钮、链接、开关、选中指示、Markdown 链接与引用条上，主色浅底与容器用在下拉框、分段、标签和 Markdown 表头的底色上。六个主题色的浅色与深色主色依次是蓝色 `#2563EB`／`#5B9BFF`、苔绿 `#245C48`／`#6FCF97`、紫 `#7C3AED`／`#A78BFA`、玫红 `#BE185D`／`#F472B6`、橙 `#C2410C`／`#FB923C`、石墨 `#18181B`／`#E4E4E7`。

主色家族在 OKLCH 里派生，混色与调明度都保留主色的色相，换成别的主题色不会串到邻近的色相上。浅色下主色浅底取主色在白色上的 8%，主色容器取 15%，容器上的文字把主色压暗 0.10 的明度，压在主色上的文字是白色；深色下主色浅底取主色在黑色上的 15%、主色容器取 30%，明度都不低于 0.33，浅底在纯黑页面与深灰卡片上都分得出来，容器上的文字把主色提亮 0.10，压在主色上的文字把主色压暗 0.10，压暗之后不足 4.5:1 时继续压暗到够为止。石墨是无彩色，主色家族直接取抬高的表面、卡片与正文色，不按色相生成。提醒色默认琥珀 `#B45309`（深色 `#F0B070`），用在草稿与优先这类需要留意的状态上；主题色为橙时提醒色改用紫色 `#7C3AED`（深色 `#A78BFA`），避免草稿标签与主按钮同色，这条规则写在生成函数里，页面不判断。错误色只表示错误与危险操作，不随主题色改变。

`app/test/ui/theme_test.dart` 按六个主题色乘浅深两套核对：主按钮文字与容器文字压在主色和容器上不低于 4.5:1，主色作为文字压在页面与卡片上不低于 4.5:1，链接悬停与容器文字悬停留出下限，深色浅底在页面与卡片上分得出来，换主题色时中性色与错误色逐个不变，蓝色主题的色值与换主题色之前的基线逐项一致。Forui 的悬停、按下与禁用态由基色按明度与透明度派生，色相不变；Forui 的描边统一取输入框描边色，比卡片描边深一档；Material 开关关闭时的轨道取卡片描边色、开启时取主色，圆钮压在两种轨道上都分得出来。回答正文的 Markdown 与日期时间选择器读 Material 的色板，这个色板由同一份色板直接构造，不走 `ColorScheme.fromSeed`，表面与容器的色调不会被主色染色。

## 模型

客户端只有“知新服务”一种模型来源，即服务端的模型代理，开发者页面提供模型名、上下文上限与图片开关；模型名默认 `zhixin-chat`，与后台配置的对外模型名一致，嵌入模型从服务端列表里选。对话固定走 OpenAI 的 Responses，地址由当前知新服务地址拼出 `/v1/llm` 再加 `/responses`，访问令牌代替 key，令牌过期时先刷新再重试；令牌与地址由 `lib/application/account_service.dart` 在每次请求前补进配置，不写进 Keystore，也不在发请求时保存，聊天与嵌入共用每日免费额度和购买积分，额度用完时按服务端给出的原因分别说明：免费额度与积分都用完、积分不足时给购买积分入口或等次日恢复，实例预算用完与余额正在同步时只说明稍后重试（[ADR-0071](../docs/adr/0071-核销只读已结算用量与额度用完的原因.md)、[ADR-0073](../docs/adr/0073-余额副本的快照、刷新与放行原因.md)）。未登录或登录失效时不发模型请求，讨论与学习页不写本地回答，只说明原因并给出登录与重试入口；系统学习遇到没有可用步骤的批次时保留前面已生成的步骤、说明缺页并禁止保存，不再按页补齐；服务端拒绝工具声明时仍只补一条正文，回答下方说明这次没有引用、下一步建议与记忆；模型配置读取失败按未配置处理，不沿用上一次读到的配置。上游提供方与模型的更换由管理员在服务端后台完成，客户端不受影响，取舍见 [ADR-0009](../docs/adr/0009-API后端采用Go与分层框架.md)、[ADR-0050](../docs/adr/0050-客户端统一为知新服务.md)、[ADR-0052](../docs/adr/0052-客户端改用OpenAI现行请求格式.md) 与 [ADR-0117](../docs/adr/0117-模型失败不再写本地规则回答.md)。

请求走一个传输层，线格式只有 Responses 一种，请求体的组装与流式解析直接写在 `ai/llm_protocol.dart` 里。系统提示发 `instructions`，消息发 `input` 条目：用户与助手消息是 `message`，条目的内容块用 `input_text` 与 `input_image`，模型发起的工具调用是 `function_call`，客户端执行后的结果是 `function_call_output`，两者按 `call_id` 配对；工具声明用扁平的 `{type:function,name,description,parameters}`，参数放在 `input` 的 `input_text` 里，`tool_choice` 取 `auto`、`none` 或 `{type:function,name}`。输出上限用 `max_output_tokens`，取上下文上限的四分之一、最高 32768，与服务端允许的范围一致；请求带 `store: false`，也不发送 `temperature` 与 `top_p`，采样参数由上游模型的默认值决定（[ADR-0055](../docs/adr/0055-模型调用协议与上限统一.md)）。客户端不按模型名追加提供方的私有字段。

流式响应按 SSE 规范读取：一个事件可以由多行 `data:` 组成，空行才分发，注释行标记传输层仍然存活而跳过负载，`event:`、`id:`、`retry:` 字段不影响负载，首行带 BOM 也能读。评估过 `sse`、`flutter_client_sse`、`simple_sse` 等现成包，都不能同时满足“POST 流、逐行超时与取消、无空行收尾时 flush”，因此保留自研解析器。收到响应头后传输层单独维护 `livenessTimeout`（默认 15 秒），收到注释心跳或合法非输出事件时只延长存活时限，首个有效输出期限、有效输出空闲期限与整轮预算保持不变（[ADR-0119](../docs/adr/0119-流式链路取消、写期限、心跳与首字思考暂存.md)）。增量按事件名分支：正文取 `response.output_text.delta` 的 `delta`，工具参数取 `response.function_call_arguments.delta` 并按 `output_index` 累积，`response.output_item.done` 用事件顶层的 `output_index` 归位，给出的完整参数覆盖先前的分片，正文条目只在这次流一条正文增量都没收到时才补发文字，避免把同一段正文收两遍，结束由 `response.completed` 判定，`response.incomplete` 的 `incomplete_details.reason` 为 `max_output_tokens` 时按截断保留已经生成的正文并提示，其余原因按服务端错误处理并带上原因，`response.refusal.delta` 与整段响应里的 `refusal` 按拒答处理、提示用户换一种问法，`response.failed` 与流内 `error` 事件按服务端错误处理，其余事件忽略。服务端省略 `event:` 时按负载里的 `type` 判断。非 2xx 的响应体会读出服务端自己的说明，便于定位额度、模型名与登录状态的问题；上游提供方拒绝服务端 key 时服务端只回统一的 `upstream_failed`，不转发提供方的错误正文。

回答正文使用 Markdown，模型可以用 `read_material_page` 读取本轮检索命中的原文，用 `search_memory` 按查询或编号读记忆，并在收到工具结果后继续回答。`add_memory`、`update_memory`、`delete_memory` 维护长期记忆，`propose_next_steps`、`propose_citations`、`propose_study_steps` 与 `propose_assessment` 提交其余附带数据；这些内容暂存在本轮，参数有误时丢弃对应提案，普通回答有完整正文即可结束。修改与删除只接受本轮看过的记忆编号，新增前先返回没看过的相似候选供模型合并。Responses 通过 `call_id` 配对 `function_call` 与 `function_call_output`。上游偶发把工具调用写成 DSML 标记放在正文里，`ai/dsml_tool_calls.dart` 把它读回结构化调用并从正文删掉标记，参数套在 `input_text` 列表里时同样能读出，读不出调用时只删标记并保留正文（[Issue #21](https://github.com/BUPT521/zhixin/issues/21)）。每轮的停止条件、材料范围与保存边界见 [00 第 9 节](../docs/00-产品定义.md#9-回答与工具调用)。

回答与记忆分开保存：用户明确说出的记忆在回答落库后单独写入，回答下方给一张可以撤销的卡片，写入失败只提示并保留待确认卡片，不回滚正文；模型推断的记忆先出确认卡片，点「记下」才写入，点「不记」收起。修改与删除同样先出卡片，修改显示改动前后，删除显示原文；用户明确说出的修改与删除由程序核对原话后直接执行。记忆写入形成一条提交，回执保存提交编号，讨论页可以按提交撤销；撤销后卡片回到待确认，同一批写入的多条记忆一起撤销。接受建议后创建的学习事项在同一条提交里记下已接受标题，回执同样指向这次提交。回答里的 Markdown 外链图片不自动加载，只显示可点击的提示，用户点击后才交给系统浏览器打开。

设置页可以填写模型的上下文上限，应用据此估算输入容量并预留输出空间。连接测试用一次最小工具请求检查登录与模型名能否返回可解析的工具参数。

没有配置、断网或调用失败时，讨论、题目、尝试、事项与记忆仍可查看与记录；回答区不写本地规则回答，说明失败原因并给出重试入口，下一步建议仍由本地规则给出。

## 账号与云同步

账号可选。`lib/data/cloud/server_client.dart` 是服务端的最小 HTTP 客户端，只拼路径、解 JSON 与把错误统一成 `ServerProblem`；账号会话、令牌刷新、邮箱验证、找回密码、退出登录、删除账号与“知新服务”配置在 `lib/application/account_service.dart`，令牌与设备标识只写 Android Keystore（`lib/data/cloud/account_store.dart`），服务地址与开发者模式写设备级的 `device.json`，自动同步开关、上次同步的账号与实例、同步状态与冲刷时刻写账号同步级的 `sync.json`（`lib/data/cloud/device_preferences_store.dart` 与 `lib/data/cloud/sync_preferences_store.dart`），两者都在应用私有目录，不进入数据库、数据包与整库备份；同步的两个位置在库里的 `revision_cursor`，随整库备份一起恢复，数据包不含它。没有保存地址时使用 `device_preferences_store.dart` 里的编译时默认值，正式包指向项目组的第一套实例，本地联调用 `--dart-define=ZHIXIN_SERVER_URL=...` 覆盖；开发者模式默认隐藏，在[关于页](lib/ui/about_page.dart)连点版本号七次才写到 `device.json`，解锁之后设置页底部出现一行入口，点开是独立的[开发者页面](lib/ui/developer_page.dart)。在开发者页面保存地址前，客户端调用目标实例的 `/readyz` 同时核对就绪状态、同步协议版本 `zhixinSyncProtocolVersion` 与备份库版本 `zhixinSchemaVersion`；地址只在开发者页面里显示与修改，账号页与“我的”的账号卡不再显示地址（[ADR-0108](../docs/adr/0108-服务与模型设置集中到开发者模式.md)、[ADR-0109](../docs/adr/0109-开发者模式改为隐藏入口与独立页面.md)）。登录用户可以在开发者页面里签发和撤销模型代理密钥，见 [ADR-0064](../docs/adr/0064-客户端开发者模式.md)。正式包只接受 https 地址，明文 http 只在显式开启 `ZHIXIN_ALLOW_INSECURE_SERVER` 的联调构建里可用；带令牌的服务端请求不跟随跨域重定向，同源重定向才继续。会话、进行中的刷新与同步位置都绑定到服务实例来源与账号，换实例或换账号时旧响应按身份代次丢弃并暂停自动同步，首次把本机记录上传到某个账号前要确认。

注册时先用发到邮箱的六位验证码确认，注册出来的账号邮箱已是确认状态；内测之前创建、还没有确认的旧账号在账号页显示未验证，并提供发送与确认验证码的入口，验证码只以六位数字邮件送达，服务端存 HMAC；未确认时找回密码收不到重设验证码。登录卡的“忘记密码”切换到分两步的重设表单，先填邮箱收验证码，验证码发出之后在同一张卡里填写验证码与新密码；重设成功之后服务端作废该账号的全部会话，本机清掉登录状态并回到登录表单。删除账号要先在确认框里重新输入当前密码，服务端回 401 `invalid_credentials` 时只提示密码错误并保留当前登录；“清除云端数据”调用 `DELETE /v1/cloud`，服务端回 409 时提示稍后重试，成功后页面显示完成状态并询问是否恢复自动同步。账号页同时读 `/v1/llm/quota` 显示今日已用与每日额度，设置页在“知新服务”来源下列出 `/v1/llm/models` 返回的允许模型；这两处读取失败只给一行说明，不影响本机功能、备份与同步。《用户须知》与《隐私政策》由服务端的 `/legal/terms` 与 `/legal/privacy` 提供，应用内文档页带 `Accept: text/markdown` 读取并渲染，读不到时只给重新加载与用浏览器打开，不退回内置旧文本（[ADR-0111](../docs/adr/0111-用户须知改由服务端提供.md)）；应用内这一页的标题由顶栏给出，正文开头与页名相同的一级标题在渲染之前去掉，浏览器直接打开的同一份正文仍保留那一行，去掉之后正文从标题栏下方让出一档空白开始读。

云端备份在 `lib/application/cloud_backup_service.dart`：上传时用与“备份版本库”相同的 `VACUUM INTO` 数据库快照加 `assets/` 文件打包生成 zip，上传前同样跑一次完整性检查、发现不一致时先说明再由用户决定是否继续，在文件上分块算出 SHA-256 之后由 `server_client.dart` 按文件流发送，不在内存里读整包，服务端按保留份数删除最旧的；列表、下载与删除都按账号隔离，下载由 `backupDownloadTo` 边收边写临时文件、核对响应头里的哈希与字节数，服务端拒绝、超时或校验不符时删掉临时文件，成功之后再交给本机已有的预检、确认与恢复点流程替换数据库，用完删除。云端备份入口与两个导入入口都在读取之前看包大小，上限 256 MiB 写在 `lib/domain/rules/package_budget.dart`，与服务端的 `ZHIXIN_MAX_BACKUP_BYTES` 同值，超过时不读进内存。附件随同步上传，服务端按账号累计字节，超过账号总量配额时返回 413 `storage_full`，页面显示已用量与上限并停止本轮上传，不逐个重试。页面在 `lib/ui/account_page.dart` 与 `lib/ui/cloud_backup_page.dart`，从“我的”页的账号卡、设置页模型段与数据版本页进入。

增量同步在 `lib/application/sync_service.dart` 与同目录的三个 part：`sync_snapshot.dart`（首次同步、快照重建与登记）、`sync_devices.dart`（设备名册）、`sync_refs.dart`（命名版本）。第一次同步先拉取服务端已有的全部提交并在本机应用，被远端提交触及过的表与主键整行跳过，只把本机独有的行作为基线上传，之后只推送新提交，全新设备不上传任何内容（[改进方案 3.6](../docs/数据版本系统对照git的改进方案.md)）；同步提交统一核对 `zhixinSyncProtocolVersion`，当服务端已存日志属于旧协议版本并返回 `schema_rebaseline` 时抛出 `SyncLogRebaselineRequired` 引导用户确认重基线，重基线会递增服务端的 `generation`，其余设备下一次同步检测到代次变化（保存在 `sync.json` 的 `log_generation`）后会自动重置游标并按新基线重新对齐；拉取到的远端提交经 `RevisionService.applyRemoteCommit` 在本机生成一条同样净变化的提交，撤销与数据版本页照常可用，远端提交的 uid 沿用到本机，拉取时按 uid 判断远端提交是否已经应用，重复下发不会叠加；推送时提交的 `uid` 就是提交身份，服务端按它永久去重；同步空闲且本机无待推送提交时，客户端另通过快照登记 `asset_hashes` 或 `PUT /v1/sync/assets` 将仍在引用的业务附件哈希清单上报服务端供宽限回收（Z11）。推送结束且本机没有待推送提交时，最后一条提交带上整库摘要；拉取到带摘要的最新一条、并且本机没有待推送提交时比较，不一致就在账号页显示“本机与云端不一致”并给一个“以本机为准重建云端”入口：清空账号的服务端提交序列之后把本机当前投影整份上传，另记一条 `cloud_sync_digest` 诊断（[ADR-0045](../docs/adr/0045-同步两端的一致性摘要.md)）。拉取时被远端取代的本机格子登记在 `sync_shadow`，推送时按格去掉被遮蔽的部分再推剩余，剩余为空的提交不推但推送位置照常前进，维护列 `updated_at` 不记冲突（[ADR-0040](../docs/adr/0040-数据版本的提交身份与同步变基.md)）。附件按内容哈希随提交上传与下载，拉取时核对哈希；某份附件已经被服务端回收时，下载返回的 404 不中断这一轮同步：`AssetStore.withoutMissingAssets` 把引用它的变化去掉引用之后照常应用（材料行的文件名与文件哈希成对置空，消息的图片数组去掉缺的项），并记一条 `cloud_sync_asset_missing` 诊断，这一轮不比较整库摘要（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md) 决定第 6 条）；服务端位置变化返回 409 时先拉取再重推，同一字段两台设备同时修改时后到达的覆盖先到达的，取舍见 [ADR-0023](../docs/adr/0023-首次同步上传基线.md)。应用根在提交之后延迟几秒排一次同步，账号页可以手动立即同步；同步失败只记一条说明与本机诊断，本机读写不受影响。

云端历史被压缩时，首次同步不再从第 1 条回放，改为按 `head` 返回的 `earliest_seq` 与 `snapshot` 下载快照，按附件哈希与整库摘要核对之后导入成一条 `baseline` 提交与一份 `initial` 检查点，两个同步位置分别写成快照位置与本机重建提交编号（[ADR-0046](../docs/adr/0046-客户端按快照浅克隆与重新克隆.md)）；没有压缩、需要按整条序列回放时先在一个事务里预检整条序列，遇到约束失败就整笔回滚，服务端登记过快照时改按快照重建（本机有改动时先确认，`SyncSnapshotProblem` 的 code 为 `replayFailed`），没有快照时抛 `SyncReplayProblem` 并说明这不是网络问题（[ADR-0099](../docs/adr/0099-首次同步回放失败改用快照重建.md)）；已经有同步位置的设备在拉取途中收到 410 `history_compacted` 时先抛出 `SyncSnapshotProblem`（code 为 `confirmationRequired`），账号页与“我的”页按代码确认之后按快照重新克隆；服务端在 `head` 里声明压缩打开（`compact` 为真）、一轮同步成功、没有待推送提交并且服务端快照落后于服务端位置时，客户端才在收尾时把当前投影压缩上传并登记为快照，压缩关闭时不上传，服务端据此压缩提交序列。

同步请求带本机设备标识 `X-Device-Id` 与能力声明 `X-Sync-Capabilities: snapshot`，服务端据此维护账号的设备名册，压缩提交序列之前按名册判断有没有设备还没升级（[ADR-0047](../docs/adr/0047-快照附件回收与压缩前的客户端门槛.md)、[ADR-0048](../docs/adr/0048-设备名册与提交来源的别名.md)）。同步成功之后 `SyncService` 拉一次 `GET /v1/sync/devices` 并把名册缓存在内存里，数据版本页按远端提交里的设备标识查别名，查不到时仍然写标识前 8 位；账号页的“设备”一节列出名册、本机标识与最近同步时间，改名走 `PUT /v1/sync/devices`，别名去掉首尾空白之后 0–64 个字符，留空表示清除。名册读取失败只影响显示，不阻塞同步。

`lib/application/sync_service.dart` 与它的 part 只依赖 `GuardedDatabase`、版本服务与账号服务，不换库、不清空；远端提交的应用走 `GuardedDatabase.command`，因此与普通写入共用数据库独占区、表通知与版本通知。同步的两个位置在库里的 `revision_cursor`（`sync.pushed` 与 `sync.server_head`），带“账号编号 + 实例来源”的 `scope`：退出登录、删除账号与重设密码只把推送位置改成不阻塞、位置与 `scope` 保留，重新登录同一身份时从原位置继续增量同步；清除云端数据时两个位置与恢复标记一并删除，下一次同步按首次基线重建。整库恢复把库换成备份那一刻的内容之后，本机补记一条 `restore` 提交（恢复前后的差异，含删除），下一轮手动同步先确认“云端会改成恢复后的内容”，确认之后跳过拉取、只把这条差异推上去，两个位置收敛到当前服务端位置与本机 `HEAD`，待对齐期间自动同步不排期。

## 使用统计

不登录时的匿名活跃上报在 `lib/application/active_report_service.dart`，本机状态在 `lib/data/cloud/telemetry_store.dart`：安装标识首次启动时随机生成并保存在应用私有目录的 `telemetry.json`，不进入数据库、数据包与整库备份；应用根在首帧之后的空闲任务里调用一次，每天最多成功一次，失败静默重试一次并写本机诊断。登录之后再启动直接跳过，登录用户的活跃由服务端按请求日期统计。首次启动用一次说明讲清采集内容与用途，设置页“诊断与隐私”一张卡片里另有“匿名使用统计”开关，默认开启、可以关闭；关闭之后不再上报，已经上报的记录保留，口径见 [ADR-0019](../docs/adr/0019-留存统计用匿名上报.md)。

## 对话人格与原生能力（原“插件”位置说明）

1.0.0 架构已取消第一方插件运行时（`plugins/runtime/`、`PluginsPage` 与 `plugin.enabled.*`，见 [ADR-0124](../docs/adr/0124-单集合混合检索、记忆统计简化与能力原生化.md)）：人格设定收归“个性与设置”（见 [02 第 3.13 节](../docs/02-产品与交互.md#313-对话人格与系统分享) 与 [02 第 8.3 节](../docs/02-产品与交互.md#83-能力分享与人格验收)），系统分享与分屏拖拽直接由主工程原生接收通道处理。现存 `lib/plugins/` 目录与对应壳层将在 S2 代码重构中清理迁移。

- 运行时基础设施在 `lib/plugins/runtime/`。`plugin_manifest.dart` 是不可变清单，字段为标识、名称、版本、说明、类型与四项权限，`validatePluginManifest` 返回可以直接显示的错误；人格插件声明任意一项权限都算不合格。`plugin.dart` 是 `FirstPartyPlugin` 接口，暴露 `manifest`，能力插件从 `start(PluginAccess)` 进入。`plugin_access.dart` 是网络、读数据、提交草稿与调用模型四个门面，未声明的权限在调用点抛 `PluginPermissionDenied`，不做静默降级；已经声明但本期没有接入的能力抛 `PluginCapabilityUnavailable`。`plugin_runtime.dart` 注册插件、读写启停状态、拒绝未知标识，并通过 `activePersonaPrompt` 给出当前人格段落。`plugin_metadata_store.dart` 是运行时依赖的设置读写窄接口，生产实现是 `lib/data/repository/plugin_metadata_store.dart` 里的 `SettingsPluginMetadataStore`。
- 目录规则：运行时基础设施放 `lib/plugins/runtime/`，单个插件放 `lib/plugins/<插件标识>/`。插件目录不 import `data/` 与 `ui/`，不持有数据库连接，也不依赖 Flutter；`test/architecture_test.dart` 对这三个边界逐条检查。
- 人格插件在 `lib/plugins/persona/`。`persona.dart` 定义 `Persona` 与按码位计数的 800 字校验，超过时由 `validatePersonaText` 说明超出的字数，不静默截断；`builtin_personas.dart` 是两个内置人格；`persona_catalog.dart` 读写 `app_meta` 并切换当前启用项；`persona_plugin.dart` 是人格插件的清单与本体，清单不声明权限。人格段落由 `ai/buddy_prompt_builder.dart` 拼在核心规则之后、当前时间与记忆之前，启用人格时另有一条规则说明用户本轮说明、人格与记忆讲解偏好的顺序与边界；停用后下一次请求不再带人格段落，读取到超长文本时用 `truncateCodePoints` 兜底。
- 设置键写在 `app_meta`：`persona.items` 保存人格 JSON 列表，`persona.active` 保存当前启用人格（空串表示未启用），`plugin.enabled.<插件标识>` 保存启停状态（`1` 或 `0`，没有写过时默认启用）。写入经 `SettingsRepository.setMetadata`，不形成提交，也不进数据版本页；整库备份包含 `app_meta`，恢复或清空之后下一轮回答与重新打开的页面都读恢复后的状态，当前数据包不包含这些设置。
- 本期做运行时骨架、人格插件、“我的”页的“插件”与“人格”两个入口以及四条调用点检查；能力插件与 B 站读取、第三方插件、沙箱与服务端分享码留到 M3。插件不保存第三方账号的密码、Cookie 或令牌，也不把学习内容发给第三方工具服务。

## 发布

### 签名

正式包只在 Actions 里出，本机不出。CI 用仓库 Secrets 里的四项配置还原 keystore，
再生成 `android/key.properties`；四项缺一项，发版任务会在“检查签名 secrets”一步直接失败，
不会悄悄打出一个 debug 签名的包。

| Secret | 内容 |
|---|---|
| `RELEASE_KEYSTORE_BASE64` | keystore 文件的 base64，用 `base64 -w0 release.jks`（macOS 用 `base64 -i release.jks`）生成 |
| `RELEASE_KEYSTORE_PASSWORD` | keystore 口令 |
| `RELEASE_KEY_ALIAS` | 密钥别名 |
| `RELEASE_KEY_PASSWORD` | 密钥口令 |

keystore 与口令由发版人保管，仓库与本机工程目录都不放：CI 把还原出来的 keystore 写到 runner 的临时目录，
`key.properties` 里用绝对路径引用它，发版结束随 runner 一起销毁。发版任务在构建之后用 `apksigner` 核对证书
不是 debug 证书，并对包体记录版本、提交与 SHA-256，随后用 Ed25519 私钥产出发布清单的哈希与签名材料。

### 发布清单签名

发布清单里的每一版安装包另有一把 Ed25519 签名密钥，签名对象是安装包 SHA-256 的小写十六进制字符串，应用据此确认安装包没有被替换；清单里的下载地址、版本号与更新说明不在签名范围内，由 HTTPS 保护。安装包本身由系统安装器在覆盖安装前核对签名。私钥的 PKCS8
编码以 base64 放在仓库 Secret `RELEASE_SIGNING_KEY_BASE64` 里，CI 在发版任务的“签名与清单”一步用它签名；
这一项与 keystore 的四项一样，缺失时发版任务直接失败，不会产出一份没有签名的清单片段。密钥的生成与保管
由发版人完成，命令如下：

```bash
openssl genpkey -algorithm Ed25519 -out release-signing.pem
openssl pkey -in release-signing.pem -pubout -out release-signing.pub.pem
base64 -w0 release-signing.pem   # 结果填入仓库 Secret RELEASE_SIGNING_KEY_BASE64
```

签名对象是安装包 SHA-256 的小写十六进制字符串本身，共 64 个 ASCII 字节，不加换行，也不签文件内容；
CI 用 `openssl pkeyutl -sign -rawin` 对这段字符串生成 64 字节签名，再转成 base64 写进 `app-release.apk.sig`，
同时产出 `app-release.apk.sha256`，两个文件与安装包一起上传为构件，并在 step summary 里给出可以直接填进
发布清单的 JSON 片段。公钥以常量形式内置在应用里：把 `release-signing.pub.pem` 的内容原样填进
`lib/platform/release_signing_key.dart` 的常量，或者构建时用
`--dart-define=RELEASE_PUBLIC_KEY_PEM="-----BEGIN PUBLIC KEY-----…"` 传入，两种方式取其一。更新检查核对 HTTPS 地址和 SHA-256 格式，并使用随包公钥对哈希字符串验签；检查阶段不下载安装包，验签通过即提示更新，用户确认后由系统浏览器下载一次，系统安装器核对签名后覆盖安装。签名、公钥或哈希缺失时，应用不提示更新。官方发版任务核对签名私钥是否与仓库内置公钥配对。启动后的自动检查与设置页的“检查更新”走同一套流程，本次启动只自动
检查一次。私钥与 keystore 一样只由发版人保管，不进仓库与本机工程目录；换密钥意味着旧版本应用无法验证
新清单，发版说明要写明这一点，并在应用内置公钥的下一次发版里同步更新。


正式包在 Actions 里手动运行 [release.yml](../.github/workflows/release.yml)（“发版”），用仓库 Secrets 里的签名配置生成；本机不出正式包。版本号按 [03 第 3 节](../docs/03-团队分工与协作.md#3-交付节奏)递增，取值以本目录 `pubspec.yaml` 的 `version` 一行为准，只由发版人（见 [03 第 2 节](../docs/03-团队分工与协作.md#2-角色)）在发包前修改；开发包的版本名带 `-dev` 且按 `com.zhixin.app.dev` 另装一个应用，“我的”页的“关于”显示构建时写入的构建名与构建号，不另存版本常量；许可页同时列出知新自身的 MIT 许可与第三方组件许可，知新自身的许可从 `platform/app_license.dart` 读取，测试会核对它与仓库根目录的 `LICENSE` 同文。

