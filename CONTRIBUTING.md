# 提交约定

> 本文适用于 4 人、每人每周 8 小时的开发节奏。

---

## 1. 标题格式

```
<类型>: <中文说明>
```

类型与中文说明之间用半角冒号加一个空格分隔，写清做了什么，不写“更新文件”“修改若干处”这类笼统说法；默认不写正文，长度不超过 30 个汉字，句末不加句号。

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

`feat` 只用于装到手机上能看见的功能，文档、材料与生成脚本算 `docs` 或 `chore`，应用代码就位之后，功能改动才用 `feat`；拿不准是 `docs` 还是 `chore` 时，看别人交付的东西有没有变，变了是 `docs`，只是工具变了是 `chore`。

## 3. 一次提交只做一件事

一次提交的范围以能用一句标题说清楚为准，说不清就拆。同一个决定跨多份文件（比如统一“30 秒录入”口径）可以是一个提交；顺手改的排版、顺手清理的临时文件要拆出去，单独一个 `style` 或 `chore`。“docs: 更新若干文档”这类标题等于没有说明改动，不要提交。

## 4. 源文件与产物

- 仓库已经公开，提交内容会立即公开。个人信息（姓名、电话、邮箱、学号）、API key、真实学习记录与未脱敏截图都不进仓库。
- 申报材料、访谈记录与问卷原文放在仓库之外的私有目录；仓库里只保留结论、数字与可公开的设计说明。
- 提交前检查临时文件、生成物与本地配置，不要用 `git add -A` 带入无关文件。

## 5. 分支与推送

`main` 保持能构建，单人、小改动直接提交到 `main`，不为了走流程开 PR。两个人同时改同一批文件，或者一件事超过一天才做完时，开 `feat/<一句话>` 或 `fix/<一句话>` 分支。并发工作的合并按 [AGENTS 第 2 节](AGENTS.md#2-提交与推送检查通过再提交提交之后立即推送) 由负责集成的人执行，分支所有者在合入后清理自己的分支。已经推到 `main` 的提交不改写，`--force` 只用于自己未推送的提交。清理个人信息等必须改写已推送的历史时，先做本地全量备份并通知其他人重新克隆，再强推。

## 6. 破坏性变更

开发阶段允许调整接口、设置和数据格式，见 [ADR-0001](docs/adr/0001-开发阶段不向下兼容.md)。本机库升级按 [ADR-0102](docs/adr/0102-表结构变化改走升级路径.md) 执行，旧数据包与备份的恢复范围见 [01 第 7 章](docs/01-ER数据模型.md#7-导出恢复与版本)。

破坏性变更要同步更新测试与文档，并按第 7 节检查；提交正文说明原因、影响范围与数据处置，发版说明列出升级、重新导入或重填设置的操作。

## 7. 提交前的检查

1. `git status`：没有 `.tmp-*`、`__pycache__`、`~$*.docx` 这类文件。
2. `git diff --cached`：确认没有个人信息、API key、真实学习记录与未脱敏截图；申报材料与访谈原文不随仓库提交。
3. 标题读一遍，确认三个月后仍认得出改了什么。
4. 动了 `app/`：先 `cd app` 执行 `dart run build_runner build`，把 `app_database.g.dart` 与 `lib/data/db/drift/queries/` 下 `.drift` 文件的生成结果一起提交；再执行与 CI 相同的三条命令，全部通过之后再推送，即 `dart format --output=none --set-exit-if-changed lib test tool hook integration_test`、`flutter analyze`、`flutter test`。CI（[ci.yml](.github/workflows/ci.yml)）把检查拆成“静态检查”与“单元测试”两个任务：前者重新生成后核对生成结果与提交一致（`git diff --exit-code` 与 `git status --porcelain`，覆盖还没有 `git add` 的新文件），随后执行 `dart run tool/build_schema_samples.dart --check` 核对 `test/data/samples/` 下的结构版本样本与生成脚本一致，再跑格式检查与 `flutter analyze`；后者用 `dart run tool/fetch_zvec.dart --target linux-amd64` 下载并校验 zvec 的原生库、设置 `ZVEC_LIBRARY_PATH` 之后跑 `flutter test`，桥接层 `native/zvec_bridge` 的 C++ 由原生资产钩子在测试前编译，需要本机 C++ 工具链（CI 的 Linux 任务是 gcc，Windows 本机是 MSVC）。改了表结构、`tool/build_schema_samples.dart` 或 `test/data/samples/schema_*.sql` 之后，先在 `app/` 下执行不带 `--check` 的同一条命令重新生成样本并一起提交，`test/data/db/schema_samples_test.dart` 会在单元测试里用同一个函数再核对一次。本地在 Windows 上跑测试前改用 `dart run tool/fetch_zvec.dart --target windows-amd64`，把打印出的 DLL 路径设置给 `ZVEC_LIBRARY_PATH`。CI 的时长门禁是单个用例文件从开始装载到最后一个用例结束不超过 150 秒、每片从开始跑测试到全部结束不超过 360 秒，另有 420 秒外层硬超时；本地仍按全量四分钟以内、单文件 100 秒的目标控制，超过时先拆分最慢的文件，不要靠增加重试或放宽超时掩盖。用例总量增大之后，工作流用 `dart run tool/test_shards.dart --shard <片号> --total 4` 选出这一片的用例文件，分成四片并行，每片仍按这两条门禁核对；分片只决定这一片跑哪些文件，不减少用例。本机执行同一条命令并加 `--run` 就只跑这一片，一次跑全量容易超时的时候按片执行，每片跑完再跑下一片。不能用 `flutter test --total-shards` 代替这一步：它把每份文件里的用例按序号均分，每片仍然要装载全部用例文件，装载开销随片数增加。新用例按所属流程放进 `test/ui/` 下对应的 `workspace_*_test.dart`，不要继续往最长的文件里追加。
5. 动了 `server/`：`cd server` 后先把 `ZHIXIN_TEST_DATABASE_URL` 设为允许重建表的专用 PostgreSQL 测试库（未设置时依赖 PostgreSQL 的业务用例会跳过），再执行 `gofmt -l .`（应当没有输出）、`go mod tidy -diff`、`go vet ./...`、`go test -race ./...`，与 CI 的服务端任务一致。改动 `schema.sql` 或查询文件后重新运行 `sqlc`，改动 OpenAPI 后重新运行 `oapi-codegen`，生成文件随对应的源文件提交；两个工具的版本统一由 `server/go.mod` 的 `tool` 指令锁定，两条命令都在 `server/` 下执行：`go tool oapi-codegen -config api/cfg.yaml api/openapi.yaml`、`go tool sqlc generate`。改了 [api/openapi.yaml](server/api/openapi.yaml) 时，服务端处理函数与客户端调用放进同一个 push。
6. 动了文档（`docs/`、根目录 `README.md`、`AGENTS.md`、`CONTRIBUTING.md`、`app/README.md`、`server/README.md`、`server/运维手册.md`）或法律正文（`server/internal/server/terms.md`、`privacy.md`、`app/lib/platform/onboarding_store.dart`）：CI 的“文档与 ADR 索引检查”（[docs-check.yml](.github/workflows/docs-check.yml)）核对 ADR 编号唯一、ADR 索引与上述文档里的相对链接都存在，并核对服务端 `legalTextVersion`、客户端 `kTermsVersion` 与两份正文“第 N 版”同版；提交前先把新增或改动的相对链接目标确认一遍，链接写错时这个任务会列出文件与行号。发版 workflow 通过 `workflow_call` 先调用这组检查（`docs` 作业），`build-release` 依赖它，文档或链接错误会在构建 APK 之前失败。

## 8. 行尾与编码

仓库统一 UTF-8 + LF，由 `.gitattributes` 的 `* text=auto eol=lf` 保证，不要手动转换行尾。Windows 上如果又出现 `LF will be replaced by CRLF` 警告，说明 `.gitattributes` 没生效，先查它，不要改 `core.autocrlf`。

## 9. 提交模板

在仓库根目录执行一次：

```powershell
git config commit.template "$(git rev-parse --show-toplevel)/.gitmessage"
```

之后 `git commit` 会自动带出 `.gitmessage`，按提示填标题、删掉注释行即可。模板是本机配置，换机器或重新 clone 之后要再执行一次。
