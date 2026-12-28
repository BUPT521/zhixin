part of 'theme.dart';

/// 不随主题色改变的底色、表面、描边、文字与错误色，深浅两套各一份。
///
/// 这几档都按近中性灰给出，浅色略偏冷、深色为中性灰，肉眼分不出色相；换主题色时
/// 它们不变，页面与卡片因此保持中性：浅色是灰白画布配纯白卡片，深色是纯黑画布配近黑卡片。
///
/// 表面分五档：画布 [paper]、卡片 [card]、控件面 [raised]、表单面 [field] 与
/// 选中面 [selectedSurface]。输入框与选择框单取比控件面更深一档的
/// [field]；分段轨道、标签底、代码块与骨架条共用 [raised]。描边只留发丝线
/// [border] 与控件轮廓 [inputBorder] 两档。
class _NeutralPalette {
  const _NeutralPalette({
    required this.brightness,
    required this.ink,
    required this.muted,
    required this.paper,
    required this.card,
    required this.border,
    required this.inputBorder,
    required this.raised,
    required this.field,
    required this.selectedSurface,
    required this.error,
    required this.onError,
  });

  final Brightness brightness;

  /// 正文与标题的颜色。
  final Color ink;

  /// 次要文字，例如说明与未选中的导航标签。
  final Color muted;

  /// 页面底色。
  final Color paper;

  /// 卡片、输入框与导航栏的底色。
  final Color card;

  /// 容器描边：对话框、分隔线、表格与玻璃轮廓。
  final Color border;

  /// 控件轮廓：开关关闭时的轨道、Material 的 outline 与玻璃的焦点边。
  final Color inputBorder;

  /// 控件面：分段轨道、标签底、代码块、骨架条与图片占位共用。
  ///
  /// 浅色下比画布与白卡深一档，深色下比近黑卡片亮一档；用来把轨道与标签从
  /// 卡片上托出来，不再用来填满表单。
  final Color raised;

  /// 表单面：输入框与选择框的填充面。
  ///
  /// 与 [card] 的明度差比 [raised] 再大一档，弹窗的磨砂卡片上不画描边也看得清
  /// 边界；次要文字压在上面仍有 4.5∶1（ADR-0171）。
  /// 输入框聚焦不换底色，这一档就是它唯一的样子。
  final Color field;

  /// 选中项的底色；浅色下与卡片同为纯白，深色下比 [raised] 再亮一档。
  final Color selectedSurface;

  /// 错误与危险操作的颜色。
  final Color error;

  /// 压在错误色上的文字颜色。
  final Color onError;
}

const _NeutralPalette _lightNeutral = _NeutralPalette(
  brightness: Brightness.light,
  ink: Color(0xFF111111),
  muted: Color(0xFF5F636A),
  paper: Color(0xFFF0F1F2),
  card: Color(0xFFFFFFFF),
  border: Color(0xFFD5D8DE),
  inputBorder: Color(0xFFC2C6CD),
  raised: Color(0xFFE9EBEF),
  field: Color(0xFFE5E8ED),
  selectedSurface: Color(0xFFFFFFFF),
  error: Color(0xFFBA1A1A),
  onError: Color(0xFFFFFFFF),
);

const _NeutralPalette _darkNeutral = _NeutralPalette(
  brightness: Brightness.dark,
  ink: Color(0xFFECECEE),
  muted: Color(0xFF9D9DA5),
  paper: Color(0xFF000000),
  card: Color(0xFF1A1A1A),
  border: Color(0xFF383A3E),
  inputBorder: Color(0xFF4E5057),
  raised: Color(0xFF26272A),
  field: Color(0xFF303136),
  selectedSurface: Color(0xFF343539),
  error: Color(0xFFFFB4AB),
  onError: Color(0xFF690005),
);

_NeutralPalette _neutral(Brightness brightness) =>
    brightness == Brightness.light ? _lightNeutral : _darkNeutral;

/// 可选的六个主题色。每个值只有主色的浅色与深色两个取值，主色家族与提醒色
/// 都由 [_palette] 按这两个取值派生，页面不各自判断。
enum ZhixinAccent {
  blue('蓝', Color(0xFF2563EB), Color(0xFF5B9BFF)),
  moss('苔绿', Color(0xFF245C48), Color(0xFF6FCF97)),
  violet('紫', Color(0xFF7C3AED), Color(0xFFA78BFA)),
  rose('玫红', Color(0xFFBE185D), Color(0xFFF472B6)),
  orange('橙', Color(0xFFC2410C), Color(0xFFFB923C)),
  graphite('石墨', Color(0xFF18181B), Color(0xFFE4E4E7));

  const ZhixinAccent(this.label, this.light, this.dark);

  /// 设置页色块的无障碍标签与说明里用的名称。
  final String label;

  /// 浅色外观的主色。
  final Color light;

  /// 深色外观的主色。
  final Color dark;

  /// 读取保存的主题色名称；空值与不认识的名称都回到默认的蓝色。
  static ZhixinAccent parse(String? stored) {
    for (final accent in values) {
      if (accent.name == stored) return accent;
    }
    return blue;
  }

  /// 深浅两套外观都要用的色值，对外只按亮度给出。
  Color primaryFor(Brightness brightness) =>
      brightness == Brightness.light ? light : dark;

  /// 这个主题色是石墨这类无彩色时，主色家族直接取中性灰。
  bool get _achromatic => this == graphite;
}

const ZhixinAccent kDefaultAccent = ZhixinAccent.blue;

const _tagRadius = Radius.circular(6);
const _inlineRadius = Radius.circular(8);
const _blockRadius = Radius.circular(10);
const _controlRadius = Radius.circular(12);
const _cardRadius = Radius.circular(20);
const _featureRadius = Radius.circular(24);

/// 12 与 16 两档的常量形式：控件内边距这类 `const` 样式要在编译期取到它们，
/// 与 [ZhixinSpace] 的 getter 共用同一个取值，数字只写在这里。
const double _mdValue = 12;
const double _lgValue = 16;

/// 列表项、入口卡片与空态内容区共用的横向内边距，与卡片内边距 [ZhixinSpace.lg]
/// 同取 [_lgValue]；几种卡片里文字的起始位置因此一致，同等宽度的卡片换一种也
/// 读不到跳变。
const double kCardInset = _lgValue;

/// 控件内容与描边之间的横向留白；按钮、输入框与选择框同取这一档，与
/// [ZhixinSpace.md] 同取 [_mdValue]，并排时文字到框边的距离一样。
const double _controlPadH = _mdValue;

/// 带图标的按钮里图标与标签之间的间隔。
const double _controlGap = 6;

/// 页面里的字号与颜色；从 Forui 主题的应用扩展读取。
extension ZhixinThemeContext on BuildContext {
  ZhixinTheme get zhixin => forui.FTheme.of(this).extension<ZhixinTheme>();

  /// 当前是否为浅色外观。
  ///
  /// 深浅两套的判定只从 Forui 主题取这一处：玻璃、面板、开关与底栏原先有的读
  /// Material 的 `Theme.brightness`，有的读 Forui 的 `FTheme.colors.brightness`，
  /// 两者应当同值，但页面里出现两种写法之后，改主题来源时要跟着找两遍。
  bool get isLight =>
      forui.FTheme.of(this).colors.brightness == Brightness.light;
}

/// 页面与表单共用的字号、行高与字重。
class ZhixinTextStyles {
  const ZhixinTextStyles({
    required this.headlineMedium,
    required this.headlineSmall,
    required this.pageTitle,
    required this.titleLarge,
    required this.titleMedium,
    required this.titleSmall,
    required this.bodyLarge,
    required this.bodyMedium,
    required this.bodySmall,
    required this.caption,
    required this.questionStem,
    required this.materialBody,
    required this.labelLarge,
    required this.labelMedium,
    required this.labelSmall,
    required this.labelCompact,
    required this.rowTitle,
    required this.sectionTitle,
    required this.control,
    required this.figures,
    required this.figureSmall,
    required this.displayFigure,
    required this.figureLarge,
    required this.figureMedium,
  });

  /// 时刻、时长与计数用的等宽数字。
  final TextStyle figures;

  /// 页码与答题序号这类 13 sp 的等宽数字；比 [figures] 小一档，随正文排。
  final TextStyle figureSmall;

  /// 材料页页首的大号页码：44 sp、细字重、收紧字距，仍用等宽数字。
  final TextStyle displayFigure;

  /// 账号卡里额度这类主要读数：24 sp、细字重、较紧的行高，仍用等宽数字。
  final TextStyle figureLarge;

  /// 同步时间这类次级读数：16 sp、中等字重；比正文里的 [figures] 大一档。
  final TextStyle figureMedium;

  final TextStyle headlineMedium;
  final TextStyle headlineSmall;

  /// 一级页面标题栏的标题与关于页的应用名；首页的“知新”同用这一档。
  final TextStyle pageTitle;

  final TextStyle titleLarge;

  /// 列表行与入口卡片的标题：15 sp、常规字重；入口标题取 w600 时由调用方 copyWith。
  final TextStyle rowTitle;

  /// 内容页里一个区块的标题：15 sp、w600，用于对话首屏的区块与题目页的折叠段。
  ///
  /// 设置类页面在分组卡片上方的小标题是分组说明，另取 [labelLarge] 配次要文字色。
  final TextStyle sectionTitle;

  final TextStyle titleMedium;
  final TextStyle titleSmall;
  final TextStyle bodyLarge;
  final TextStyle bodyMedium;
  final TextStyle bodySmall;

  /// 辅助说明、来源与元信息这类 13 sp 的小字。
  ///
  /// 业务页面原先各自用 `bodySmall.copyWith(fontSize: 13)` 写出来，字号与行高
  /// 因此有 12、13 两种叫法；这一档与 [bodySmall] 分开，叫法不再借用正文小号。
  final TextStyle caption;

  /// 题卡上的题干，18 sp、中等字重。
  final TextStyle questionStem;

  /// 材料阅读页的讲义正文，17 sp、较宽的行高。
  final TextStyle materialBody;

  final TextStyle labelLarge;

  /// 紧凑的文字动作与查找分组标题：12.5 sp，与 Forui 小按钮的标签同高。
  final TextStyle labelCompact;

  final TextStyle labelMedium;
  final TextStyle labelSmall;

  /// 输入框、选择框与分段控件里的文字：比正文大一档，与控件高度
  /// [ZhixinSpace.controlHeight] 和输入框高度 [ZhixinSpace.fieldHeight] 按同一比例，
  /// 一块面里的一行字看上去才不空；按钮的标签单独取 [labelLarge] 的 14。
  final TextStyle control;
}

/// 页面需要的颜色角色；色值来自 [_Palette]，与 Material 的 `ColorScheme` 同名同值。
class ZhixinColors {
  const ZhixinColors({
    required this.primary,
    required this.onPrimary,
    required this.onSurface,
    required this.error,
    required this.onError,
    required this.secondary,
    required this.onSurfaceVariant,
    required this.outline,
    required this.outlineVariant,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.primarySoft,
    required this.surface,
    required this.surfaceContainerHigh,
    required this.field,
    required this.skeleton,
    required this.surfaceSelected,
    required this.pressed,
    required this.card,
    required this.attention,
    required this.attentionContainer,
    required this.onAttentionContainer,
  });

  /// 需要用户留意的状态，例如未提交的草稿与优先事项；与 [secondary] 同值。
  final Color attention;

  /// 留意状态的浅底，用在草稿与优先标签上。
  final Color attentionContainer;

  /// 压在 [attentionContainer] 上的文字颜色。
  final Color onAttentionContainer;

  /// 主色，用在按钮、链接、开关与选中状态上。
  final Color primary;

  /// 压在主色上的文字与图标，例如首页当前活动卡。
  final Color onPrimary;
  final Color onSurface;
  final Color error;
  final Color onError;

  /// 提醒色，与 [attention] 同值。
  final Color secondary;
  final Color onSurfaceVariant;

  /// 主色容器：选中芯片、用户气泡与输入区用它作底。
  final Color primaryContainer;

  /// 压在 [primaryContainer] 上的文字颜色。
  final Color onPrimaryContainer;

  /// 主色浅底：底栏指示块、标签底。
  final Color primarySoft;

  /// 容器描边：对话框、面板、分隔线与玻璃轮廓；比 [outline] 浅。
  final Color outlineVariant;

  /// 控件色：开关关闭时的轨道与 Material 的 outline；比 [outlineVariant] 深。
  final Color outline;

  final Color surface;

  /// 标签底、分段轨道、未选中的筛选胶囊、代码块、骨架条与图片占位共用的控件面。
  final Color surfaceContainerHigh;

  /// 输入框与选择框的填充面，与卡片的明度差比 [surfaceContainerHigh] 大一档。
  ///
  /// 表单直接排在页面底色上时由调用方改用卡片色，不在这里另设一档。
  final Color field;

  /// 首读骨架里灰条的颜色：在卡片色上叠一成正文色。
  ///
  /// 不取控件面：轨道与标签可以很淡，骨架条却要让人看出那里正在等内容；
  /// 叠一成正文色后，深浅两套外观下与卡片的对比都在 1.2 以上。
  final Color skeleton;

  /// 分段控件、底栏与侧栏选中项的底色；浅色与卡片同白，深色比控件面亮一档。
  final Color surfaceSelected;

  /// 按下与悬停蒙层：列表行、按钮、开关整行、菜单项与玻璃动作共用。
  ///
  /// 浅色叠正文色 6%，深色叠 10%，都从下面的画布、卡片、控件面或玻璃透出，
  /// 不再按控件各写一个固定灰或不透明度。
  final Color pressed;

  final Color card;
}

/// 页面留白的几档取值；页面与公共组件只从这里取，不再各写一套数字。
class ZhixinSpace {
  const ZhixinSpace();

  /// 分段控件、选择框与日期对话框里按钮的高度：整条与控件同高，排在同一行时
  /// 上下对齐。
  ///
  /// 取 48 而不是更常见的 44，是因为控件里的文字比正文大一档（[ZhixinTextStyles.control]
  /// 的 15），高度与字号按同一比例走，一条分段控件看上去才不空。
  static const double controlHeight = 48;

  /// 按钮的内容区高度：比 [controlHeight] 低一档。
  ///
  /// 按钮的标签比控件里的文字小一档（14 对 15），高度跟着收一档，一枚按钮与一块
  /// 输入框并排时才不会显得比输入框还厚；整页的按钮因此都比同一行的输入框窄一圈。
  static const double buttonHeight = 44;

  /// 单行输入框、搜索框与选择框等高，放大字号或输入多行时按内容增高。
  static const double fieldHeight = controlHeight;

  /// 页面左右边距的常量形式；主题之外的地方（底栏与标题栏的样式）也取这一档。
  /// [page] 与它是同一个取值。
  static const double pageInset = 24;

  /// 同一行里图标与文字、标签与标签之间。
  double get xs => 4;

  /// 同一张卡片里相邻两行之间；页面上竖直排列的两个条目（各自独立的卡片）之间也取这一档。
  double get sm => 8;

  /// 比 [sm] 小一点的间隔：历史记录、更正记录与步骤这类逐行排列的列表里相邻两行之间。
  /// 原来散在各页的 `sm - 2` 与 `xs + 2` 也归到这一档。
  double get tight => 6;

  /// 表单里相邻两行之间；和 [sm] 同值，单独一档方便以后调整。
  double get gap => 8;

  /// 列表里相邻两张卡片之间、卡片内边距的短边；与 [_mdValue] 同值。
  double get md => _mdValue;

  /// 卡片内边距；与 [_lgValue] 同值，列表项的横向内边距 [kCardInset] 也取这一档。
  double get lg => _lgValue;

  /// 页面左右边距；标题栏、分段条、卡片与底栏都取这一档，内容区的两侧
  /// 因此在整屏上下对齐。标题栏里的图标按可点区域居中，图标离屏边 [page] + 6。
  double get page => pageInset;

  /// 空态与对话框这类需要松一些的内边距。
  double get xl => 24;

  /// 相邻两节之间。
  double get section => 28;

  /// 一节标题上方的留白：比 [section] 少一档，接在上一节内容后面。
  double get sectionTop => 24;

  /// 内容区的最大宽度；平板与横屏上居中，不把一行拉得过长。
  double get maxWidth => 720;

  EdgeInsets pageInsets({double? top, double? bottom}) =>
      EdgeInsets.fromLTRB(page, top ?? md, page, bottom ?? section);

  /// 与 [pageInsets] 相同，并把 [MediaQuery.paddingOf] 的悬浮顶栏/状态栏与可选
  /// 悬浮底栏/底部安全区高度一并计入滚动容器内边距，让内容在顶栏和底栏背后
  /// 穿过时保持毛玻璃透底效果。
  EdgeInsets scrollInsets(
    BuildContext context, {
    double? top,
    double? bottom,
    bool includeTop = true,
    bool includeBottom = false,
  }) {
    final padding = MediaQuery.paddingOf(context);
    return EdgeInsets.fromLTRB(
      page,
      (top ?? md) + (includeTop ? padding.top : 0),
      page,
      (bottom ?? section) + (includeBottom ? padding.bottom : 0),
    );
  }
}

/// 胶囊圆角：两端收成半圆，按控件高度取一半。
///
/// 主题之外的地方（画布绘制、`const` 形状与默认参数）也取这一档，例如液态玻璃
/// 的预热几何与查找框的日期胶囊。这一档只对 48 高以内的控件等于半圆；比控件更高
/// 的容器（悬浮底栏）取 [kCapsuleRadius]。
const BorderRadius kPillRadius = BorderRadius.all(
  Radius.circular(ZhixinSpace.controlHeight / 2),
);

/// 任意高度的胶囊圆角：取值远大于控件短边，绘制时按短边折半，两端因此总是完整
/// 半圆。
///
/// 底栏比 48 高的控件高出一截，取 [kPillRadius] 会把它裁成圆角矩形：两侧各留一段
/// 直边，看起来不再是胶囊。底栏自身、选中胶囊与槽位按下时的底色都取这一档，高度
/// 随字号变化时仍然收成半圆。
const BorderRadius kCapsuleRadius = BorderRadius.all(Radius.circular(999));

/// 输入框、选择框与搜索框的圆角：取输入框高度的一半，单行时两端是完整半圆，
/// 多行文本框按同一档收圆角，不再另算一套。
///
/// 搜索框与表单里的输入框共用这一档：两者都是“往里打字的一块面”，形状一致之后
/// 页面上只剩一种输入外观，不再出现一排圆角半圆、一排圆角方框。
const BorderRadius kFieldRadius = BorderRadius.all(
  Radius.circular(ZhixinSpace.fieldHeight / 2),
);

/// 标签、控件、列表卡片与强调卡片的圆角。
class ZhixinRadius {
  const ZhixinRadius();

  /// 标签与小按钮。
  BorderRadius get tag => const BorderRadius.all(_tagRadius);

  /// 行内动作、状态标签与答题行的高亮底。
  BorderRadius get inline => const BorderRadius.all(_inlineRadius);

  /// 正文里的代码块、提示块与来源卡。
  BorderRadius get block => const BorderRadius.all(_blockRadius);

  /// 按钮、分段控件、图片缩略图与卡片里再套的一块面。
  BorderRadius get control => const BorderRadius.all(_controlRadius);

  /// 输入框、选择框与搜索框：单行两端是半圆，多行按同一档圆角。
  BorderRadius get field => kFieldRadius;

  /// 整行入口的胶囊圆角：短提示与顶栏动作这类只有一层、高度不定的控件按短边
  /// 折半，两端是完整半圆。
  BorderRadius get pill => kPillRadius;

  /// 列表与内容卡片。
  BorderRadius get card => const BorderRadius.all(_cardRadius);

  /// 首页当前活动与输入区这类一页只出现一次的卡片。
  BorderRadius get feature => const BorderRadius.all(_featureRadius);
}

/// Forui 主题上的应用扩展：页面读它，不再读 Material 的 `Theme.of`。
class ZhixinTheme extends ThemeExtension<ZhixinTheme> {
  const ZhixinTheme({
    required this.text,
    required this.colors,
    this.space = const ZhixinSpace(),
    this.radius = const ZhixinRadius(),
    this.motion = const ZhixinMotion(),
  });

  final ZhixinTextStyles text;
  final ZhixinColors colors;

  final ZhixinSpace space;
  final ZhixinRadius radius;
  final ZhixinMotion motion;

  /// PDF 原件在阅读器中与背景分开的纸张投影。
  BoxShadow get pdfPageShadow => BoxShadow(
    color: Colors.black.withValues(alpha: 0.14),
    blurRadius: 8,
    offset: const Offset(0, 2),
  );

  /// 直接铺在页面底色上的卡片外壳：卡片色填充加 [ZhixinRadius.card] 圆角。
  ///
  /// 不画描边也不画投影，与 [forui.FCard] 一致：浅色靠白卡压在灰白画布上分层，
  /// 深色靠近黑卡片压在纯黑画布上分层（ADR-0165）。
  ShapeDecoration get cardDecoration => ShapeDecoration(
    color: colors.card,
    shape: RoundedSuperellipseBorder(borderRadius: radius.card),
  );

  @override
  ThemeExtension<ZhixinTheme> copyWith() => this;

  @override
  ThemeExtension<ZhixinTheme> lerp(
    covariant ThemeExtension<ZhixinTheme>? other,
    double t,
  ) => other is ZhixinTheme && t >= 0.5 ? other : this;
}

ZhixinTextStyles _textStyles(_Palette palette) {
  TextStyle style({
    required double fontSize,
    required double height,
    required double letterSpacing,
    FontWeight weight = FontWeight.w400,
  }) => TextStyle(
    // 不指定字族，中文与西文都跟随手机系统字体：指定自定义字族时，中文会
    // 回落到思源黑体，绕过厂商的系统字体，而且回退字重往往只有常规与粗体
    // 两档，w500、w600 会被就近取成粗体，整屏显得处处都粗。预览截图时由
    // [debugPreviewFontFamily] 固定成测试里加载的真实字体，见 theme.dart。
    fontFamily: debugPreviewFontFamily,
    fontFamilyFallback: _previewFallback,
    fontSize: fontSize,
    height: height,
    letterSpacing: letterSpacing,
    fontWeight: weight,
    color: palette.ink,
  );

  // 只有时间与计数用 Inter 的等宽数字，其余文字跟随系统字体。
  final figures =
      style(
        fontSize: 14,
        height: 1.3,
        letterSpacing: 0,
        weight: FontWeight.w600,
      ).copyWith(
        fontFamily: forui.FTypeface.defaultFontFamily,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  final figureSmall = style(fontSize: 13, height: 1.3, letterSpacing: 0)
      .copyWith(
        fontFamily: forui.FTypeface.defaultFontFamily,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  final displayFigure =
      style(
        fontSize: 44,
        height: 1.0,
        letterSpacing: -1,
        weight: FontWeight.w300,
      ).copyWith(
        fontFamily: forui.FTypeface.defaultFontFamily,
        fontFeatures: const [FontFeature.tabularFigures()],
      );

  final figureLarge = figures.copyWith(
    fontSize: 24,
    height: 1.2,
    fontWeight: FontWeight.w300,
  );

  final figureMedium = figures.copyWith(
    fontSize: 16,
    height: 1.3,
    fontWeight: FontWeight.w500,
  );

  return ZhixinTextStyles(
    figures: figures,
    figureSmall: figureSmall,
    displayFigure: displayFigure,
    figureLarge: figureLarge,
    figureMedium: figureMedium,
    // 一屏一个的主标题，例如首页没有当前活动时的“提出一个问题”。
    headlineMedium: style(
      fontSize: 30,
      height: 1.26,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    headlineSmall: style(
      fontSize: 24,
      height: 1.33,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    pageTitle: style(
      fontSize: 22,
      height: 1.3,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    titleLarge: style(
      fontSize: 20,
      height: 1.3,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    rowTitle: style(fontSize: 15, height: 1.55, letterSpacing: 0),
    sectionTitle: style(
      fontSize: 15,
      height: 1.43,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    titleMedium: style(
      fontSize: 16,
      height: 1.5,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    titleSmall: style(
      fontSize: 14,
      height: 1.43,
      letterSpacing: 0,
      weight: FontWeight.w400,
    ),
    bodyLarge: style(fontSize: 16, height: 1.55, letterSpacing: 0),
    bodyMedium: style(fontSize: 14, height: 1.5, letterSpacing: 0),
    bodySmall: style(fontSize: 12, height: 1.5, letterSpacing: 0),
    caption: style(fontSize: 13, height: 1.5, letterSpacing: 0),
    questionStem: style(
      fontSize: 18,
      height: 1.55,
      letterSpacing: 0,
      weight: FontWeight.w500,
    ),
    materialBody: style(fontSize: 17, height: 1.75, letterSpacing: 0),
    labelLarge: style(
      fontSize: 14,
      height: 1.43,
      letterSpacing: 0,
      weight: FontWeight.w600,
    ),
    labelCompact: style(
      fontSize: 12.5,
      height: 1.43,
      letterSpacing: 0,
      weight: FontWeight.w500,
    ),
    labelMedium: style(
      fontSize: 12,
      height: 1.33,
      letterSpacing: 0,
      weight: FontWeight.w400,
    ),
    labelSmall: style(
      fontSize: 11,
      height: 1.45,
      letterSpacing: 0,
      weight: FontWeight.w400,
    ),
    control: style(fontSize: 15, height: 1.4, letterSpacing: 0),
  );
}

ZhixinColors _colors(_Palette palette) => ZhixinColors(
  primary: palette.brand,
  onPrimary: palette.onAccent,
  onSurface: palette.ink,
  error: palette.error,
  onError: palette.onError,
  secondary: palette.attention,
  onSurfaceVariant: palette.muted,
  outline: palette.inputBorder,
  outlineVariant: palette.border,
  primaryContainer: palette.brandContainer,
  onPrimaryContainer: palette.onBrandContainer,
  primarySoft: palette.brandLight,
  surface: palette.paper,
  surfaceContainerHigh: palette.raised,
  field: palette.field,
  skeleton: Color.alphaBlend(palette.ink.withValues(alpha: 0.1), palette.card),
  surfaceSelected: palette.selectedSurface,
  pressed: palette.ink.withValues(
    alpha: palette.brightness == Brightness.light ? 0.06 : 0.10,
  ),
  card: palette.card,
  attention: palette.attention,
  attentionContainer: palette.attentionLight,
  onAttentionContainer: palette.onAttentionLight,
);

/// 一个主题色在某个亮度下的派生结果：色板、页面颜色与字号。
///
/// Forui 主题与 Material 主题从同一份取用，两套主题构建时不再各自把色板、
/// [_colors] 与 [_textStyles] 再算一遍。
typedef _Tokens = ({
  _Palette palette,
  ZhixinColors colors,
  ZhixinTextStyles text,
});

final Map<(ZhixinAccent, Brightness), _Tokens> _tokenCache = {};

_Tokens _tokensFor(ZhixinAccent accent, Brightness brightness) =>
    _tokenCache.putIfAbsent((accent, brightness), () {
      final palette = _palette(_neutral(brightness), accent);
      return (
        palette: palette,
        colors: _colors(palette),
        text: _textStyles(palette),
      );
    });
