# iOS 风格与双端适配设计方案

> 状态：阶段性实施记录（第一、二批界面与交互已大体落地，第三批与部分 iOS 系统读取项待排期/待修；1.0.0 只面向 Android 发布，iOS 工程脚手架、上架合规与真机适配延后到 1.0.0 之后评估）。1.0.0 架构重构已移除 `study_plan`、`study_log` 与 `speech_to_text`，本文涉及的旧页面（如 `study_plan_page.dart`）与语音输入权限说明不再适用。页面清单、底栏与页签名自 2026-12-21 起以 [02 第 2 章](02-产品与交互.md#2-页面与入口) 与 [ADR-0154](adr/0154-1.0.0前进一步精简范围并保留zvec.md) 为准：底栏为“对话、学习库、我的”三栏，学习库分“讨论、材料、题目”三个页签，讨论页、题目页与材料阅读页等为二级页面（此前 [ADR-0131](adr/0131-界面改为今天学习库我的三栏与刻度设计.md) 的“今天、学习库、我的”口径已被取代）。本文是刻度界面重构前的阶段性实施记录，文中落点文件按实施当时记录，视觉、材质与动效规则继续适用。
> 范围：`app/lib/ui` 视觉材质、底栏导航、动效曲线、触觉反馈、面板/确认框、滚动与键盘交互，以及 iOS 上架合规、原生通道与系统生态接入。
> 原则：**视觉与流体质感全端向 iOS HIG 看齐，底层交互肌肉记忆按 iOS / Android 分流**；保持既有性能边界（重绘边界隔离、切栏不重建、减少动态效果直达终态）。

---

## 0. 执行状态

| 编号 | 阶段 | 条目 | 状态 | 对应落点 |
|---|---|---|---|---|
| D1-1 | 第一批 | 统一触觉反馈语言 `ZhixinHaptics` | 已做（iOS 警示震动待 D3-1 改接通知反馈） | `app/lib/ui/design/haptics.dart` 及高频交互点 |
| D1-2 | 第一批 | 弹簧物理动效工具（高阻尼微润曲线） | 已做 | `app/lib/ui/design/motion.dart`、`zhixin_segmented.dart` |
| D1-3 | 第一批 | iOS 风格半透明毛玻璃底栏与手势分流 | 待修 | `app/lib/ui/features/home_shell.dart`、`app/lib/ui/design/motion.dart`（缺 iOS 系统“降低透明度”原生通道读取） |
| D1-4 | 第一批 | iOS 风格毛玻璃卡片 Sheet 与精致拖拽条 | 待修 | `app/lib/ui/design/zhixin_sheet.dart`、`app/lib/ui/design/motion.dart`（缺 iOS 系统“降低透明度”原生通道读取） |
| D1-5 | 第一批 | iOS 破坏性确认底部 Action Sheet 分流 | 已做 | `app/lib/ui/design/zhixin_dialog.dart` |
| D1-6 | 第一批 | 讨论/学习列表交互式收起键盘与双端滚动物理 | 已做（待 iOS 真机实测状态栏回顶） | `buddy_timeline.dart`、`learning_page.dart`、`app.dart`、`motion.dart`、`workspace_widgets.dart`、`materials_page.dart`、`memory_search_page.dart`、`plan_search_page.dart`、`records_search_page.dart` |
| D2-1 | 第二批 | 顶部导航栏滚动毛玻璃 + 三栏标题折叠 | 待修 | `zhixin_header.dart`、`workspace_widgets.dart`、`records_page.dart`、`plan_page.dart`（视觉与折叠已做，顶栏毛玻璃同样缺 iOS 系统“降低透明度”原生通道读取；落点按重构前页面记录，现行三栏页面见 [02 第 2.1 节](02-产品与交互.md#21-主导航)） |
| D2-2 | 第二批 | 列表长按预览菜单（Context Menu）与行内滑动动作（Swipe Actions） | 待修 | `zhixin_list_actions.dart`、`records_page.dart`、`materials_list.dart`、`plan_items_tab.dart`、`plan_goals_tab.dart`、`memory_page.dart`（菜单与滑动已做，预览背景模糊同样缺 iOS 系统“降低透明度”原生通道读取） |
| D2-3 | 第二批 | 共享元素转场（拍题缩略图、接着来条目、材料阅读页） | 已做 | `motion.dart`、`now_page.dart`、`materials_list.dart`、`materials_page.dart`、`discussion_message.dart`、`discussion_chat.dart`、`learning_page.dart`、`camera_capture_page.dart`、`question_crop_page.dart` |
| D2-4 | 第二批 | iOS 日期/时间选择器滚轮分流 | 已做 | `date_time_dialogs.dart` |
| D2-5 | 第二批 | 多段高度 Sheet（Detents） | 已做（底层页面微缩已下线，见 [ADR-0110](adr/0110-浮层打开时不再缩放底层页面.md)） | `zhixin_sheet.dart`、`share_intake_sheet.dart`、`goal_picker.dart`、`material_picker.dart` |
| D3-0 | 第三批 | iOS 上架合规（IAP 内购、备案资质、更新跳转、加密与隐私清单） | 待排期 | `quota_purchase_controller.dart`、`update_notice.dart`、`Info.plist`、`PrivacyInfo.xcprivacy`、[积分规则](积分规则.md)、[计量与计费审查](archive/2026/计量与计费审查.md) |
| D3-1 | 第三批 | iOS 工程脚手架、Keychain 生命周期、目录保护、无网重试与权限说明 | 待排期 | `app/ios/`、`Info.plist`、首次启动引导与原生辅助通道 |
| D3-2 | 第三批 | iOS 系统扩展接收（Share Extension 与选中文字 Action Extension） | 待排期 | `share_intake_channel.dart`、`app/ios/` |
| D3-3 | 第三批 | 双端桌面与锁屏小组件（WidgetKit / Glance） | 待排期 | App Group 快照（“接下来”待办 + 拍题直达 + 继续上次） |
| D3-4 | 第三批 | 灵动岛与实时活动（Live Activities）/ Android 实时进度通知 | 待排期 | 服务端续传与 APNs 推送、`BGProcessingTask` 索引、学习计时 |
| D3-5 | 第三批 | App Intents（快捷指令/Action Button）与 Core Spotlight 搜索 | 待排期 | 一键拍题、用户主动开启的学习记录与记忆全局检索 |
| D3-6 | 第三批 | Android 原生通道与依赖的 iOS 对应实现（导出、SQLite 与 zvec） | 待排期 | `data_package_export.dart`、`pubspec.yaml`、CI 缓存配置 |

---

## 1. 现状与总体策略

知新现有视觉体系已经与 iOS HIG 高度契合：
- 中性灰阶底色（浅色画布 `#F0F1F2` / 卡片与选中面 `#FFFFFF` / 控件面 `#E9EBEF` / 表单面 `#F3F4F6`；深色画布 `#000000` / 卡片 `#1A1A1A` / 控件面 `#26272A` / 选中面 `#343539` / 表单面 `#202123`，表面与按下蒙层的现行取值见 [ADR-0146](adr/0146-中性灰收拢为四级表面.md) 与 [ADR-0147](adr/0147-表单面与控件面分档.md)）；
- `44×44pt` 最小触控热区、二级页标题居中；
- `pageTransitionsTheme` 已按平台区分 Android 预测性返回与 iOS `CupertinoPageTransitionsBuilder`，`app/lib/ui/design/zhixin_switch.dart` 也按平台在 iOS 端分流使用 `CupertinoSwitch` 并在其余端保留 Material 3 `Switch`。

本次升级在保留全部既有性能与测试契约的前提下，分三批补齐 iOS 级体验、双端原生适配与 iOS 上架合规：

---

## 2. 第一批：高性价比核心质感与双端基础（立即实施）

### 2.1 统一触觉反馈语言（`ZhixinHaptics`）
新增 `app/lib/ui/design/haptics.dart`，将全应用触觉反馈收口为语义化方法，只在触屏移动平台（iOS / Android）生效，避免桌面/测试环境报错：
- `selection()`：轻微“咔哒”感（`HapticFeedback.selectionClick`），用于底栏切栏、分段控件切换（`ZhixinSegmented`）、开关切换（`ZhixinSwitch`）。
- `light()`：轻碰撞（`HapticFeedback.lightImpact`），用于 Sheet 弹出、撤销回执成功、拍题/框选确认。
- `medium()`：中等碰撞（`HapticFeedback.mediumImpact`），用于完成打卡、提交作答、云同步完成。
- `warning()`：当前暂用 `HapticFeedback.heavyImpact`（重击震动），用于危险/破坏性确认操作（清空记录、删除记忆）；因为 iOS 原生的警示反馈属于 `UINotificationFeedbackGenerator(.warning)` 通知类震动且触感不同，所以需在 D3-1 接入 `app/ios/` 工程时一并改为平台通道实现。

### 2.2 轻量弹簧物理动效（`ZhixinMotion` 扩展）
在不破坏 `motion_test` 既有约束（克制、不花哨、减少动态效果直达终态）的前提下，在 `app/lib/ui/design/motion.dart` 中引入基于 `SpringSimulation` 的物理曲线 `ZhixinSpringCurve`：
- 提供三档克制的高阻尼弹簧：`flex`（阻尼比约 0.78，用于按下、底栏与分段选中的回弹，末尾过冲约 2%）、`springSnappy`（零过冲，用于菜单与弹层落位）与 `springGentle`（临界阻尼，用于面板与展开过渡，停下不过冲但速度衰减比贝塞尔更自然）。
- 仅用于绘制/平移类轻量控件，保持 `RepaintBoundary` 隔离，不引发整页重绘。

### 2.3 iOS 风格半透明毛玻璃底栏与手势分流
改造 `app/lib/ui/features/home_shell.dart` 的 `_BottomBar`：
- **视觉材质**：采用 iOS 经典半透明毛玻璃（`ClipRect` + `BackdropFilter(sigmaX: 20, sigmaY: 20)` + 高透底色：浅色约 `0.82` 不透明度，深色约 `0.78` 不透明度），顶部配 `0.5pt` 发丝分隔线。当 `context.reduceTransparency` 为真时自动退回实色，兼顾性能与可读性；不过 Flutter 未暴露 iOS 系统的“降低透明度”开关，所以 `app/lib/ui/design/motion.dart` 当前仅以“减少动态效果或高对比度（`MediaQuery.highContrastOf`）”作为兜底判断，真实读取 `UIAccessibility.isReduceTransparencyEnabled` 标记为待修，留待 D3-1 补齐 iOS 平台通道。
- **底部安全区**：正确吃进 `MediaQuery.paddingOf(context).bottom`，贴合 iPhone Home Indicator 与 Android 手势导航条。
- **选中动效与触觉**：图标切换带轻微弹簧微弹（`0.92 → 1.0`）与色彩平滑过渡，切换触发 `ZhixinHaptics.selection()`。
- **双端手势分流**：底栏三栏按底栏的点按与拖动切换，主页面的 `TabSlideStack` 不传 `onSwipe`，页面区域的横拖留给内容与列表行自己的左右滑快捷动作；iOS 左边缘右滑返回照旧，两端口径一致。整个应用里仍接这一层横滑的只有首次启动引导的两步。

### 2.4 iOS 风格毛玻璃卡片 Sheet
升级 `app/lib/ui/design/zhixin_sheet.dart`：
- 顶部 `20pt` 大圆角 + 毛玻璃半透明容器 + `0.5pt` 顶部高光描边，并在 `context.reduceTransparency` 为真时退回实色（同样依赖 D3-1 补齐 iOS“降低透明度”原生读取，当前状态记为待修）；
- 顶部居中的 iOS 风格精致拖拽条（`36×4.5pt` 圆角胶囊）；
- 弹出时触发 `ZhixinHaptics.light()`，统一安全区与边距规范。

### 2.5 危险操作确认的双端分流
升级 `app/lib/ui/design/zhixin_dialog.dart` 的 `confirmZhixin`：
- 当 `destructive == true` 且运行在 iOS 平台时，自动呈现 iOS 原生风格的底部 **Action Sheet**（`CupertinoActionSheet`：标题、说明正文、红色破坏性确认项 + 底部独立“取消”块），同时触发 `ZhixinHaptics.warning()`；
- Android 与桌面端继续使用现有的 `FDialog` 居中确认框；普通非破坏性确认两端保持一致。

### 2.6 滚动物理与交互式收起键盘
- 在 `app/lib/ui/features/buddy_timeline.dart` 和 `app/lib/ui/features/learning_page.dart` 的消息/学习列表开启 `keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag`，手指轻滑聊天区即可跟手收起键盘；同时 `app/lib/ui/features/learning_page.dart` 仅在存在未保存输入草稿时通过 `PopScope` 拦截退出，草稿干净时保留 iOS 左边缘右滑返回手势。
- 在 `app/lib/app.dart` 显式配置 `_ZhixinScrollBehavior`，确保 iOS / macOS 端保留橡皮筋弹性回弹（`BouncingScrollPhysics`），Android 端保留 Material 3 拉伸越界效果。
- 点击状态栏一键回顶由 `app/lib/ui/design/motion.dart` 中的 `PrimaryScrollScope` 与 `app/lib/ui/shared/workspace_widgets.dart` 中的 `_ScrollTrackedScaffold` 共同承担。因为页面骨架使用 `forui.FScaffold` 而非自带状态栏回顶的 Material `Scaffold`，且 `TabSlideStack` 会让多个主栏与二级页签同时驻留在树上，所以由 `PrimaryScrollScope` 为每个页签隔离独立的 `PrimaryScrollController` 并监听 `WidgetsBindingObserver.handleStatusBarTap()`，仅当页签处于当前激活态、所属路由处于栈顶且仅绑定单一垂直滚动视图时才执行平滑回顶；自建列表滚动控制器的详情页（`materials_page.dart`、`memory_search_page.dart`、`plan_search_page.dart`、`records_search_page.dart`）则通过 `DetailScaffold.primaryScrollController` 接入（`discussion_chat.dart` 为倒序消息流，不按顶部回顶处理）。该逻辑已补齐自动化测试，待 `app/ios/` 就位后在 iOS 真机上实测确认。

---

## 3. 第二批：视觉纵深与高频手势效率（后续迭代）

1. **毛玻璃顶栏与主 Tab 标题折叠**：三个主 Tab（今天、学习库、我的）采用自定义折叠顶栏，标题与二级页同一档（`20pt` 半粗 `w600`、`0` 字距），靠左呈现，随列表从顶栏下方穿底滚动时顶栏收成紧凑高度、标题移到居中并浮现毛玻璃紧凑标题栏；顶栏毛玻璃通过 `context.reduceTransparency` 决定是否退回实色，真实读取 iOS 系统“降低透明度”待 `D3-1` 补齐原生通道（当前状态记为待修）。
2. **Context Menu 与 Swipe Actions**：为学习库（题目、材料、讨论）与目标页、全部事项的列表行增加长按预览菜单（卡片微放大 + 背景模糊）及行内左右滑快捷动作（右滑继续作答/完成，左滑归属/删除）；长按预览的背景模糊同样依赖 `context.reduceTransparency`（当前状态记为待修，待 `D3-1` 补齐原生通道）。
3. **共享元素转场**：拍题缩略图 → 裁剪/看图页、今天页“接着来”条目 → 讨论页或题目页、`材料标题` → 材料阅读页；`ZhixinHero` 显式启用 `transitionOnUserGestures: true`，保证 iOS 边缘右滑返回时共享元素随手势连续还原而不是松手后瞬移回原位。
4. **iOS 原生日期/时间选择器与紧凑日历**：`date_time_dialogs.dart` 在 iOS 端分流使用滚轮面板（`CupertinoDatePicker`），面板内的“取消 / 确定”操作改用无水波纹的 `CupertinoButton`；Android 与桌面端的日期选择则通过 `zhixin_calendar.dart` 的 `ZhixinDatePickerDialog` 提供与知新设计系统统一的紧凑日历对话框。
5. **多段高度 Sheet（Detents）**：支持半屏/全屏两段吸附与跟手拖拽切换；打开面板时底层页面保持原尺寸，不跟随面板缩放（[ADR-0110](adr/0110-浮层打开时不再缩放底层页面.md)）。

---

## 4. 第三批：双端系统生态融合与上架准备（iOS 发版阶段）

### 4.0 上架合规（D3-0）
1. **积分购买改为 Apple 应用内购买（IAP）**：`app/lib/application/quota_purchase_controller.dart` 当前通过拉起支付宝完成付款，而模型积分属于应用内消费的数字内容，依据 App Store 审核指南 3.1.1 在 iOS 端必须走 Apple 应用内购买（IAP），且中国区无法取得外部支付链接豁免。因为该项牵连客户端购买流程、服务端收据核验与退款通知处理、积分商品价格对齐 Apple 价格档位，以及 30% / 15% 平台分成对[积分规则](积分规则.md)与[计量与计费审查](archive/2026/计量与计费审查.md)口径的影响，所以必须独立成项并优先排期。
2. **中国区上架合规材料**：中国区 App Store 要求在提审前填写应用 ICP 备案号，并为带生成式 AI 功能的应用提供大模型备案或登记证明；两项材料审批周期较长，需在发版排期前尽早启动办理。
3. **应用内更新提示改造**：`app/lib/ui/features/update_notice.dart` 当前主按钮为“打开下载地址”，点击后会把外部安装包链接交给系统浏览器；在 iOS 上架包中必须改为跳转 App Store 应用页面，或者在 iOS 端直接不显示该弹窗。
4. **加密出口合规**：应用引入 `cryptography` 且全站使用 HTTPS，提审时需要在 `Info.plist` 中声明 `ITSAppUsesNonExemptEncryption` 并按实际加密算法用途完成出口合规申报。
5. **隐私清单与隐私标签**：在 iOS 工程中补齐 `PrivacyInfo.xcprivacy`，按 Apple 规范声明 `sentry_flutter`、文件时间戳、UserDefaults 等必需原因 API（Required Reason API）的用途理由，并在 App Store Connect 如实填写隐私标签。
6. **登录方式与账号注销核对（当前合规）**：应用当前仅提供邮箱登录，因此暂不强制提供“通过 Apple 登录”，但后续一旦新增微信等第三方登录方式，就必须同步提供“通过 Apple 登录”；应用内已经实现账号注销功能，符合 App Store 审核要求。

### 4.1 iOS 工程脚手架、系统行为与权限规范（D3-1）
1. **工程脚手架与 Keychain 生命周期**：补齐 `app/ios/` 工程与 `flutter_secure_storage` Keychain 访问组配置。由于 iOS 卸载应用后 Keychain 中的数据不会自动清除，重装后会出现本机 SQLite 数据库已不存在而旧令牌与设备标识仍滞留 Keychain 的状态，因此必须在首次启动时检测全新安装或本地库缺失并主动清空 Keychain；如果后续需要由小组件或后台任务读取这些凭证，还须预先配置合理的 Keychain 访问级别。
2. **文件目录隔离与数据保护级别**：可从主库重建的 `zvec` 语义索引文件应当标记排除出 iCloud 备份，避免占用用户云空间；主数据库文件需设置合理的文件保护级别（如首次解锁后可访问），否则设备锁屏状态下后台任务读写数据库会失败。
3. **国行 iPhone 首次启动无线数据授权重试**：国行设备首次冷启动时系统会弹出“允许使用无线数据”询问框，在用户点选允许之前发出的网络请求会直接失败，因此首次启动引导中的用户须知与登录请求需要支持自动重试或给出明确的重试提示。
4. **Just-in-time 权限说明与 `Info.plist` 补全**：相机与相册权限继续保持使用时就地引导，并在 `Info.plist` 写明清晰用途；`speech_to_text` 与语音输入已随 1.0.0 移除，不再需要语音识别权限说明。
5. **iPad 与 Mac 兼容策略前置定调**：提审前需明确是否支持 iPad 与 Apple Silicon Mac；如果不做 iPad 版面适配，应关闭 iPad 目标或锁定全屏运行，并且因为 Apple Silicon Mac 默认允许直接安装 iPhone 应用，所以在未经过 Mac 实机测试前建议在 App Store Connect 中关闭该选项。
6. **补接第一、二批原生通道**：在 `app/ios/` 补充读取 `UIAccessibility.isReduceTransparencyEnabled` 的通道供 `motion.dart` 调用（修复 `D1-3`、`D1-4`、`D2-1` 与 `D2-2`），并将 `ZhixinHaptics.warning()` 在 iOS 端的实现替换为 `UINotificationFeedbackGenerator(.warning)`。

### 4.2 iOS 系统扩展接收（D3-2）
1. **Share Extension**：通过 App Group 共享目录与 `app/lib/platform/share_intake_channel.dart` 对接，支持从相册、微信、Safari 直接分享题目图片与文档进知新。
2. **Action Extension（“选中文字 → 知新”）**：Android 端已经通过 `PROCESS_TEXT` 接入系统文本选区菜单，iOS 端需要对应补做 Action Extension，才能在系统其他应用中选中文字后直接送入知新。

### 4.3 双端桌面与锁屏小组件（D3-3）
- iOS WidgetKit + Android Glance 在桌面与锁屏展示“接下来”待办，并提供拍题直达与继续上次入口。
- 因为 iOS 小组件运行在独立扩展进程中且无法直接访问主应用容器内的数据库，所以主应用在待办与学习进度变化时需同步把快照写入 App Group 共享目录，供小组件直接读取。

### 4.4 灵动岛、实时活动与后台约束（D3-4）
- **先定后台方案再做界面**：iOS 应用退到后台数秒后便会被系统挂起，正在建立的流式回答连接会中断，端上语义索引也会停止，而 Live Activities 本身并不赋予应用持续在后台运行的权限，挂起后只能依赖服务端 APNs 推送刷新活动状态。
- **双路配套机制**：AI 长回答后台生成需要服务端先支持断点续传与完成推送；大文档端上语义索引需要改用 `BGProcessingTask` 在系统允许的后台处理窗口推进；系统学习专注计时与前述任务状态再通过实时活动与灵动岛呈现在锁屏与顶部胶囊区。

### 4.5 App Intents 与 Core Spotlight 搜索（D3-5）
- **App Intents**：支持动作按钮与 Siri 一键拍题。
- **Core Spotlight 全局检索**：由于将用户的学习记录与个人记忆写入系统全局搜索索引涉及隐私暴露风险，默认应当保持关闭，仅在用户主动在设置页开启开关后再建立与更新 Spotlight 索引。

### 4.6 Android 原生通道与依赖的 iOS 对应实现（D3-6）
1. **导出数据包实现补齐**：`app/lib/platform/data_package_export.dart` 当前依赖 `app/android/app/src/main/kotlin/com/zhixin/app/MainActivity.kt` 中注册的 `save` 方法，iOS 端缺少对应实现会在导出时直接抛出 `MissingPluginException`；iOS 端需补充系统文件存储界面或分享面板实现，或者统一改由 `file_picker` 等跨端保存能力承接。
2. **SQLite 随包版本保障**：`app/pubspec.yaml` 当前在 `hooks.user_defines.sqlite3` 中仅配置 Android 使用 `sqlite3` 自带库，其余平台（含 iOS）均回退到系统自带 SQLite；由于客户端 SQL 查询依赖 `RETURNING` 与 `UPSERT`（要求 SQLite 3.35 以上），而系统 SQLite 版本会随 iOS 大版本变动，因此建议 iOS 端同样配置随包打包 `sqlite3` 自带库，或者在工程与文档中锁定最低支持的 iOS 系统版本并核对所需 SQL 能力。
3. **`zvec` iOS 原生库构建缓存**：iOS 的 zvec 原生库在首次构建时会从 GitHub Releases 下载，与此前 `sqlite3` 在 CI 中遇到的偶发 504 属于同一类构建风险，CI 流水线需要提前配置依赖缓存或镜像。下载与校验已由 [fetch_zvec.dart](../app/tool/fetch_zvec.dart) 按 [zvec_sdk.json](../app/tool/zvec_sdk.json) 统一，iOS 还差把 XCFramework 放进 Runner 的 podspec 与签名流程（[ADR-0112](adr/0112-zvec接入改用自建C++桥接层.md)）。
