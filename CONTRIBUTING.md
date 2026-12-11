# 提交约定

> 本文适用于 4 人、每人每周 8 小时的开发节奏。没有 PR 模板、没有行数上限、没有评审矩阵。

---

## 1. 标题格式

```
<类型>: <中文说明>
```

半角冒号加一个空格，说“做了什么”，不说“更新文件”或者“修改若干处”；一条标题说完，默认不写正文，不超过 30 个汉字，句末不加句号。

## 2. 类型

| 类型 | 用在哪 |
|---|---|
| `feat` | 应用功能，装到手机上能看见的新东西 |
| `fix` | 修 bug |
| `docs` | `.md`、口径修订、本地交付件说明 |
| `style` | 不影响内容的排版、行距、封面 |
| `refactor` | 结构变了、行为没变 |
| `test` | 测试用例 |
| `chore` | 脚本、构建、依赖、仓库配置 |

判断类型时有两条判据。`feat` 只给装到手机上能看见的功能，文档、材料与生成脚本算 `docs` 或 `chore`，应用代码就位之后，功能改动才用 `feat`。拿不准是 `docs` 还是 `chore` 时，看别人交付的东西有没有变：变了是 `docs`，只是工具变了是 `chore`。

## 3. 一次提交只做一件事

判据是能用一句标题说清楚，说不清就拆。同一个决定跨多份文件（比如统一“30 秒录入”口径）可以是一个提交；顺手改的排版、顺手清理的临时文件要拆出去，单独一个 `style` 或 `chore`。“docs: 更新若干文档”这类提交等于没写，不要提交。

## 4. 源文件与产物

- 仓库已经公开，提交内容会立即公开。个人信息（姓名、电话、邮箱、学号）、API key、真实学习记录与未脱敏截图都不进仓库。
- 申报材料、访谈记录与问卷原文放在仓库之外的私有目录；仓库里只保留结论、数字与可公开的设计说明。
- 临时文件、生成物与本地配置在提交前检查，不要用 `git add -A` 带入无关文件。

## 5. 分支与推送

`main` 保持能构建，单人、小改动直接提交到 `main`，不为了走流程开 PR。两个人同时改同一批文件，或者一件事超过一天才做完时，开 `feat/<一句话>` 或 `fix/<一句话>` 分支。并发工作的合并改为由负责集成的人收齐本地和远端各成员已完成的分支，按 [AGENTS 第 2 节](AGENTS.md#2-提交与推送检查通过再提交提交之后立即推送) 合入 `main`，分支所有者在合入后清理自己的分支。已经推到 `main` 的提交不改写，`--force` 只用于自己未推送的提交。清理个人信息等必须改写已推送的历史时，先做本地全量备份并通知其他人重新克隆，再强推；其他情况不 `--force`。

## 6. 破坏性变更

开发阶段（1.0.0 之前）不承诺向下兼容，记录见 [ADR-0001](docs/adr/0001-开发阶段不向下兼容.md)。数据库结构、数据包与备份格式、设置键、内部接口、路由与页面流程、提示词与工具协议、文档结构都可以直接改，不需要为旧版本保留迁移函数、兼容分支、废弃别名或双写路径。

破坏性重构的判断标准是产品是否更好，不是改动了多少文件。允许删除、重命名、合并与替换已经被引用的名称，也允许在一次提交里同时改动数据层、界面与文档；不为了少改几处而保留旧结构。

不承诺兼容不等于可以降低检查标准。破坏性重构仍要更新测试、文档与数据重建说明，保证 `main` 能构建，并按第 7 节执行检查；提交正文写清改动原因、影响范围与数据处置，发版说明写清是否需要重新导入、哪些本机设置要重填。

## 7. 提交前的检查

1. `git status`：没有 `.tmp-*`、`__pycache__`、`~$*.docx` 混进来。
2. `git diff --cached`：确认没有个人信息、API key、真实学习记录与未脱敏截图；申报材料与访谈原文不随仓库提交。
3. 标题读一遍：三个月后还认得出吗。
4. 动了 `app/`：先 `cd app` 执行 `dart run build_runner build`，把 `app_database.g.dart` 与 `.drift` 文件的生成结果一起提交；再执行 CI 的同一组三条命令，全部通过之后再推送，即 `dart format --output=none --set-exit-if-changed lib test tool hook`、`flutter analyze`、`flutter test`。CI（[ci.yml](.github/workflows/ci.yml)）把检查拆成“静态检查”与“单元测试”两个任务：前者重新生成并用 `git diff --exit-code` 核对生成结果与提交一致，再跑格式检查与 `flutter analyze`；后者用 `dart run tool/fetch_zvec.dart --target linux-amd64` 下载并校验 zvec 的原生库、设置 `ZVEC_LIBRARY_PATH` 之后跑 `flutter test`，桥接层 `native/zvec_bridge` 的 C++ 由原生资产钩子在测试前编译，需要本机 C++ 工具链（CI 的 Linux 任务是 gcc，Windows 本机是 MSVC）；本地检查不通过，推上去也不会通过，`main` 红着不算“能构建”。本地调试先跑改动对应的目录，例如只改界面跑 `flutter test test/ui`，只改数据层跑 `flutter test test/data test/application`；提交前仍然要跑全量 `flutter test`，子集只用来缩短反馈，不能代替全量。全量测试控制在四分钟以内，单个用例文件不超过 100 秒；超过时先拆分最慢的文件，不要靠增加重试或放宽超时掩盖。用例总量超过一台 CI 机器四分钟能跑完的量之后，工作流用 `flutter test --total-shards 3` 把用例分成三片并行，每片仍按这两条上限核对；分片只改变哪台机器跑哪些用例，不减少用例。`flutter test` 的分片是在每份用例文件内部按用例序号均分，不是按文件切开，所以每片都要装载全部文件，片数加上去只减少运行时间，启动与装载的开销每片各付一次。新用例按所属流程放进 `test/ui/` 下对应的 `workspace_*_test.dart`，不要继续往最长的文件里追加。改了表结构或 `lib/data/db/drift/queries/` 下的 `.drift` 文件却没有重新生成，CI 会在生成核对这一步失败。
5. 动了 `server/`：`cd server` 后执行 `gofmt -l .`（应当没有输出）、`go mod tidy -diff`、`go vet ./...`、`go test ./...`，与 CI 的服务端任务一致。改动 `schema.sql` 或查询文件后重新运行 `sqlc`，改动 OpenAPI 后重新运行 `oapi-codegen`，生成文件随对应的源文件提交；两个工具的版本统一由 `server/go.mod` 的 `tool` 指令锁定，两条命令都在 `server/` 下执行：`go tool oapi-codegen -config api/cfg.yaml api/openapi.yaml`、`go tool sqlc generate`。改了 [api/openapi.yaml](server/api/openapi.yaml) 时，服务端处理函数与客户端调用放进同一个 push。

## 8. 行尾与编码

仓库统一 UTF-8 + LF，由 `.gitattributes` 的 `* text=auto eol=lf` 保证，不要手动转换行尾。Windows 上如果又出现 `LF will be replaced by CRLF` 警告，说明 `.gitattributes` 没生效，先查它，不要改 `core.autocrlf`。

## 9. 提交模板

在仓库根目录执行一次：

```powershell
git config commit.template "$(git rev-parse --show-toplevel)/.gitmessage"
```

之后 `git commit` 会自动带出 `.gitmessage`，按提示填标题、删掉注释行即可。模板是本机配置，换机器或重新 clone 之后要再执行一次。
