# iOS 风格与双端适配设计方案

> 范围：`app/lib/ui` 视觉材质、底栏导航、动效曲线、触觉反馈、面板/确认框、滚动与键盘交互，以及后续 iOS 系统生态接入。
> 原则：**视觉与流体质感全端向 iOS HIG 看齐，底层交互肌肉记忆按 iOS / Android 分流**；保持既有性能边界（重绘边界隔离、切栏不重建、减少动态效果直达终态）。

---

## 0. 执行状态

| 编号 | 阶段 | 条目 | 状态 | 对应落点 |
|---|---|---|---|---|
| D1-1 | 第一批 | 统一触觉反馈语言 `ZhixinHaptics` | 已做 | `app/lib/ui/haptics.dart` 及高频交互点 |
| D1-2 | 第一批 | 弹簧物理动效工具（高阻尼微润曲线） | 已做 | `app/lib/ui/motion.dart`、`zhixin_segmented.dart` |
| D1-3 | 第一批 | iOS 风格半透明毛玻璃底栏与手势分流 | 已做 | `app/lib/ui/home_shell.dart` |
| D1-4 | 第一批 | iOS 风格毛玻璃卡片 Sheet 与精致拖拽条 | 已做 | `app/lib/ui/zhixin_sheet.dart` |
| D1-5 | 第一批 | iOS 破坏性确认底部 Action Sheet 分流 | 已做 | `app/lib/ui/zhixin_dialog.dart` |
| D1-6 | 第一批 | 讨论/学习列表交互式收起键盘与双端滚动物理 | 已做 | `buddy_timeline.dart`、`learning_page.dart`、`app.dart` |
| D2-1 | 第二批 | 顶部导航栏滚动毛玻璃 + 四栏大标题折叠（Sliver Large Title） | 已做 | `zhixin_header.dart`、`workspace_widgets.dart`、`records_page.dart`、`plan_page.dart`（四个主 Tab 与详情页） |
| D2-2 | 第二批 | 列表长按预览菜单（Context Menu）与行内滑动动作（Swipe Actions） | 已做 | `zhixin_list_actions.dart`、`records_page.dart`、`materials_list.dart`、`plan_items_tab.dart`、`plan_goals_tab.dart`、`memory_page.dart` |
| D2-3 | 第二批 | 共享元素转场（拍题缩略图、继续上次卡片、材料详情） | 已做 | `motion.dart`、`now_page.dart`、`materials_list.dart`、`materials_page.dart`、`discussion_message.dart`、`discussion_chat_sections.dart`、`learning_page.dart`、`study_plan_page.dart`、`camera_capture_page.dart`、`question_crop_page.dart` |
| D2-4 | 第二批 | iOS 日期/时间选择器滚轮分流 | 已做 | `date_time_dialogs.dart` |
| D2-5 | 第二批 | 卡片堆叠 Sheet 底层页面微缩放（Scaled Background）与多段高度（Detents） | 已做 | `zhixin_sheet.dart`、`home_shell.dart`、`navigation.dart`、`share_intake_sheet.dart`、`goal_picker.dart`、`material_picker.dart` |
| D3-1 | 第三批 | iOS 工程脚手架、Keychain 存储与 Just-in-time 权限说明 | 待排期 | `app/ios/`、`Info.plist` |
| D3-2 | 第三批 | iOS Share Extension（App Group 对接系统分享接收） | 待排期 | `share_intake_channel.dart`、`app/ios/` |
| D3-3 | 第三批 | 双端桌面与锁屏小组件（WidgetKit / Glance） | 待排期 | “接下来”待办 + 拍题直达 + 继续上次 |
| D3-4 | 第三批 | 灵动岛与实时活动（Live Activities）/ Android 实时进度通知 | 待排期 | AI 长回答后台生成、系统学习计时、语义索引进度 |
| D3-5 | 第三批 | App Intents（快捷指令/Action Button）与 Core Spotlight 搜索 | 待排期 | 一键拍题、学习记录与记忆全局检索 |

---

## 1. 现状与总体策略

知新现有视觉体系已经与 iOS HIG 高度契合：
- 中性灰阶底色（浅色 `#F5F5F7` / 纯白卡片 `#FFFFFF`；深色纯黑 `#000000` / 抬升灰阶 `#151517`、`#1E1E20`、`#2F2F2F`）；
- `44×44pt` 最小触控热区、二级页标题居中；
- `pageTransitionsTheme` 已按平台区分 Android 预测性返回与 iOS `CupertinoPageTransitionsBuilder`。

本次升级在保留全部既有性能与测试契约的前提下，分三批补齐 iOS 级体验与双端原生适配：

---

## 2. 第一批：高性价比核心质感与双端基础（立即实施）

### 2.1 统一触觉反馈语言（`ZhixinHaptics`）
新增 `app/lib/ui/haptics.dart`，将全应用触觉反馈收口为语义化方法，只在触屏移动平台（iOS / Android）生效，避免桌面/测试环境报错：
- `selection()`：轻微“咔哒”感（`HapticFeedback.selectionClick`），用于底栏切栏、分段控件切换（`ZhixinSegmented`）、开关切换（`ZhixinSwitch`）。
- `light()`：轻碰撞（`HapticFeedback.lightImpact`），用于 Sheet 弹出、撤销回执成功、拍题/框选确认。
- `medium()`：中等碰撞（`HapticFeedback.mediumImpact`），用于完成打卡、提交作答、云同步完成。
- `warning()`：警示反馈（`HapticFeedback.heavyImpact`），用于危险/破坏性确认操作（清空记录、删除记忆）。

### 2.2 轻量弹簧物理动效（`ZhixinMotion` 扩展）
在不破坏 `motion_test` 既有约束（克制、不花哨、减少动态效果直达终态）的前提下，在 `app/lib/ui/motion.dart` 中引入基于 `SpringSimulation` 的物理曲线 `ZhixinSpringCurve`：
- 提供两档克制的高阻尼弹簧：`springSnappy`（微欠阻尼，用于分段滑块、底栏选中态微弹）与 `springGentle`（临界阻尼，用于面板与展开过渡，停下不过冲但速度衰减比贝塞尔更自然）。
- 仅用于绘制/平移类轻量控件，保持 `RepaintBoundary` 隔离，不引发整页重绘。

### 2.3 iOS 风格半透明毛玻璃底栏与手势分流
改造 `app/lib/ui/home_shell.dart` 的 `_BottomBar`：
- **视觉材质**：采用 iOS 经典半透明毛玻璃（`ClipRect` + `BackdropFilter(sigmaX: 20, sigmaY: 20)` + 高透底色：浅色约 `0.82` 不透明度，深色约 `0.78` 不透明度），顶部配 `0.5pt` 发丝分隔线；开启系统“减少动态效果 / 降低透明度”时自动退回实色，兼顾性能与可读性。
- **底部安全区**：正确吃进 `MediaQuery.paddingOf(context).bottom`，贴合 iPhone Home Indicator 与 Android 手势导航条。
- **选中动效与触觉**：图标切换带轻微弹簧微弹（`0.92 → 1.0`）与色彩平滑过渡，切换触发 `ZhixinHaptics.selection()`。
- **双端手势分流**：在 iOS 平台（`TargetPlatform.iOS`），关闭首页主内容区的左右横滑切底栏（`onSwipe: null`），避免与 iOS 左边缘右滑返回及后续列表行 Swipe Actions 冲突；Android 保持现有横滑切栏体验。

### 2.4 iOS 风格毛玻璃卡片 Sheet
升级 `app/lib/ui/zhixin_sheet.dart`：
- 顶部 `20pt` 大圆角 + 毛玻璃半透明容器 + `0.5pt` 顶部高光描边；
- 顶部居中的 iOS 风格精致拖拽条（`36×4.5pt` 圆角胶囊）；
- 弹出时触发 `ZhixinHaptics.light()`，统一安全区与边距规范。

### 2.5 危险操作确认的双端分流
升级 `app/lib/ui/zhixin_dialog.dart` 的 `confirmZhixin`：
- 当 `destructive == true` 且运行在 iOS 平台时，自动呈现 iOS 原生风格的底部 **Action Sheet**（`CupertinoActionSheet`：标题、说明正文、红色破坏性确认项 + 底部独立“取消”块），同时触发 `ZhixinHaptics.warning()`；
- Android 与桌面端继续使用现有的 `FDialog` 居中确认框；普通非破坏性确认两端保持一致。

### 2.6 滚动物理与交互式收起键盘
- 在 `app/lib/ui/buddy_timeline.dart` 和 `app/lib/ui/learning_page.dart` 的消息/学习列表开启 `keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag`，手指轻滑聊天区即可跟手收起键盘。
- 在 `app/lib/app.dart` 显式配置双端 `ScrollBehavior`，确保 iOS 端保留橡皮筋弹性回弹（`BouncingScrollPhysics`）与点击状态栏一键回顶，Android 端保留 Material 3 拉伸越界效果。

---

## 3. 第二批：视觉纵深与高频手势效率（后续迭代）

1. **毛玻璃顶栏与主 Tab 大标题折叠**：四个主 Tab（现在、记录、安排、我的）采用 `SliverAppBar` / 自定义 Sliver 大标题（`32pt Bold`），向上滚动平滑折叠为居中毛玻璃紧凑标题栏。
2. **Context Menu 与 Swipe Actions**：为记录、材料、事项、目标列表行增加长按预览菜单（卡片微放大 + 背景模糊）及行内左右滑快捷动作（右滑继续作答/完成，左滑归属/删除）。
3. **共享元素转场**：拍题缩略图 → 裁剪/看图页、首页“继续上次”卡片 → 讨论/学习页。
4. **iOS 原生日期/时间选择器**：`date_time_dialogs.dart` 在 iOS 端分流使用滚轮/内联日历（`CupertinoDatePicker`）。
5. **层叠缩放 Sheet（Scaled Background）与多段高度（Detents）**：支持底层页面轻微后退缩放（`0.94`）与半屏/全屏两段吸附。

---

## 4. 第三批：双端系统生态融合（iOS 发版阶段）

1. **iOS 工程与权限规范**：补齐 `app/ios/` 工程、`flutter_secure_storage` Keychain 组配置，相机/麦克风/相册权限全部采用 Just-in-time 引导并撰写清晰的 `Info.plist` 权限说明。
2. **iOS Share Extension**：通过 App Group 共享目录与 `share_intake_channel.dart` 对接，支持从相册、微信、Safari 直接分享题目与文档进知新。
3. **双端桌面小组件**：iOS WidgetKit + Android Glance，在桌面与锁屏展示“接下来”待办与拍题一键直达。
4. **灵动岛与实时活动（Live Activities）**：承载 AI 长回答后台生成状态、系统学习专注计时与大文档语义索引进度。
5. **App Intents 与 Core Spotlight**：支持动作按钮/Siri 一键拍题，以及 iOS 全局下拉搜索直达学习记录与记忆。
