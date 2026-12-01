import { display, window,
  SegmentButtonV2Items, SegmentButtonV2ItemOptions } from '@kit.ArkUI';
// 2026-11-04（渲染侧 R-1）：去掉 4 个未使用符号 ——
//   · `CapsuleSegmentButtonV2` 随「背景模糊」视图搬到 `ReaderBlurBlock.ets`（本次抽出）；
//   · `router` / `LengthMetrics` / `promptAction` 是**存量死 import**（全文件零使用，仅命中 import 行
//     与一条提到 `router.getParams()` 的注释）。它们此前没被 MCP 报出来，是因为该 import 是**多行**语句
//     —— 与 §74.6 记录的"多行 import 不报未使用符号"是同一个工具盲点。
// 2026-09-21 精简：以下三个 import 随其唯一使用处（底栏「换源/净化」注释块
// 与不可达的 `sourceView()`/`purificationView()`/`LayoutMoreDialog()` builder）一并移除。
import BookmarkPorts from '../../../common/reader/BookmarkPorts';
import ContinueBookmarks from '../../../common/reader/ContinueBookmarks';
import { bookParser, readerCore, ReadPageComponent } from '@kit.ReaderKit';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError, emitter, deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { ClickUtil, PreferencesUtil } from '@pura/harmony-utils';
import { Books } from '../../../database/entities/Books';
import { WindowAbility } from '../../../entryability/WindowAbility';

import { SleepTimerDialog } from './SleepTimerDialog'
// 目录 / 书签弹窗（2026-09-23 从 `bindSheet` 迁出成 @CustomDialog，理由见该文件头注释）
import { ReaderCatalogDialog } from './ReaderCatalogDialog'
// ── 2026-10-13 拆分：书签从目录弹窗独立出来（两个按钮 + 两个弹窗，用户要求）──
import { ReaderBookmarkDialog } from './ReaderBookmarkDialog'
// 听书面板（2026-09-23 从 `bindSheet` 迁出成 @CustomDialog，理由见该文件头注释）
import { ReaderListenDialog, LISTEN_DIALOG_BOTTOM_GAP } from './ReaderListenDialog'
import { ReaderSettingDialog, SETTING_DIALOG_BOTTOM_GAP } from './ReaderSettingDialog'
// 2026-11-04（渲染侧 R-1）：「背景模糊」区块的**视图**抽到本组件；状态与副作用仍在本页
//   （`bgBlurOn` / `bgBlurRadius` 是页面 @State，写入后还要 `applyTextureBg` + `saveCustomBg`）。
import { ReaderBlurBlock } from './ReaderBlurBlock'
// 2026-11-04（渲染侧 R-2-a）：「字体管理 / 更多材质 / 更多方案」按钮行的**视图**抽到本组件；
//   展示门禁（OfflineMode）与业务门禁（VipManager）仍在本页。
import { ReaderEntryButtonsBlock } from './ReaderEntryButtonsBlock'
// 「保存此颜色方案」确认弹窗（2026-09-26 新增；配方与睡眠定时弹窗同款）
import { ReaderSaveSchemeDialog } from './ReaderSaveSchemeDialog'
import { showMessage } from '../../../componets/common/promptShow'
import BasicDataSource from '../../../common/LazyIDataSource/BasicDataSource';
import BrightnessUtil from '../../../common/utils/BrightnessUtil';
import { TtsEngine, TtsState, TtsSegmentPos } from '../../../tts/TtsEngine';
import BookmarksDao, { BookmarkRow } from '../../../database/dao/BookmarksDao';
// 双端同步 v2（2026-10-05）：槽/水位/键名的唯一登记处（见 SyncConfig 头注释 + 设计文档）
import syncConfig, { SyncPos, SYNC_V2_ENABLED, ratioToIndex, normEx, excerptKey } from '../../../common/utils/SyncConfig';import BooksDao from '../../../database/dao/BooksDao';
// ── 新格式（PDF / DOCX / DOC）支持（2026-10-19）──────────────────────────────
// 解析器：把原始 pdf/docx 变成 ReaderKit 能读的 epub；门禁：doc 只预览
import { BookSourceResolver } from '../../../common/format/BookSourceResolver';
import { FMT_MASTER_ENABLED, extOf } from '../../../common/format/FormatFlags';
import { UnsupportedDoc } from '../../../common/utils/UnsupportedDoc';
import { filePreview } from '@kit.PreviewKit';
import CommonConstants from '../../../common/constants/CommonConstants';
import { TtsPrefs, loadTtsPrefs } from '../../../tts/TtsPrefs';
import ImmersiveMaterialUtil from '../../../common/utils/ImmersiveMaterialUtil';
import { HL_DEV_DEFAULT, HL_ADVANCE_RATIO, HL_INDENT_SLOTS, PROGRESS_UNIT_PER_PCT, PROGRESS_UNIT_MAX, PROGRESS_TIP_W, PROGRESS_TIP_MS, PROGRESS_HOLD_MS, HL_DEF_TOP_PX, HL_DEF_WIDTH_RATIO, HL_DEF_LINE_MUL, HL_LINE_MUL_MIN, HL_LINE_MUL_MAX, HL_BOTTOM_RESERVED_PX, HL_CALIB_KEY, RS_SETTING_VER, SYSTEM_CJK_FONT_NAME } from '../../../common/reader/ReaderConst';
// 2026-11-04（P3 批 A-2）：**排版标定纯计算**已抽到 `common/reader/ReaderCalibMath.ets`
//   （无 `this.`、不写 AppStorage/@State）。本页只保留调用点，公式真源在那边。
import { PageRange, effectiveLineMul, geomSelfContained, geom, cplFor, simulatePage,
  scrollLineHeightFp, scrollIndentFp, arkFontName, selfDrawnFontWeight, scrollFontFamily,
  scrollWeightOffset, scrollTopInsetVp,
  scrollBottomInsetVp, densityVp, textAreaLeftVp,
  SELF_DRAWN_DELTA_VP } from '../../../common/reader/ReaderCalibMath';
// 2026-11-04（P3 批 A-3）：**进度 / 书签 IO 的纯计算与读取投影**已抽到
//   `common/reader/ReaderProgressIo.ets`（无 `this.`、不写 DB/AppStorage、不改 `@State`）。
//   本页只保留调用点；写库 / 发事件 / 改 `@State` 的执行体仍在下方（等 `ReaderSession`）。
// 2026-11-04（P3 批 A-5）：`currentPosition` / `ReaderPosition` 的**唯一调用方**（接续态发布）
//   已搬进 `ReaderSession` ⇒ 本页不再 import 这两个符号（MCP 6133 实测为新增未使用）。
import { parseDomPos, domPosFor, clampProgressUnit, currentPosition, ReaderPosition,
  progressTipX, hasBookmarkInRange } from '../../../common/reader/ReaderProgressIo';
// 2026-11-04（P3 批 A-4）：**阅读会话状态（5 个非 @State 字段）+ 2 个写库函数**已抽到
//   `common/reader/ReaderSession.ets`。本页所有读写点改成 `this.session.xxx`；
//   `pageShow` / `onScrollPos` / `aboutToDisappear` 的调用顺序与时机**一行未动**。
//   `LocateTarget` / `FlipSearch` 两个类型随会话字段搬过去（类型只留一份），此处 import 引用。
// 2026-11-04（P3 批 A-5）：**4 个 `publish*` + 退书结算**也搬进同一个文件；入参打包类型
//   `PublishFacts` 由本页 `publishFacts()` 现取现传（本页仍是这些事实的唯一真源）。
import ReaderSession, { LocateTarget, FlipSearch, PublishFacts } from '../../../common/reader/ReaderSession';
// 2026-11-04（渲染侧 S2-a）：设置的**默认值/编解码/校验**收在纯记录层（可单测）。
//   本页本轮只接"默认值"这一处，字段读写仍在本页（S2-b/c 再逐批迁移，每批可单独回退）。
import { defaultReadSettingRecord, pickReadSettingFields, ReadSettingRecord } from '../../../common/reader/ReadSettingRecord';
// 2026-11-04（渲染侧 S2-b-2）：设置的响应式模型壳。⚠️ 必须是**普通成员**（不加 @State/@Prop/@Link）——
//   官方 `arkts-v1-v2-mixusage` 限制条件 2：「V2->V1，V1不支持用装饰器接收@ObservedV2装饰的class，否则编译报错。」
//   2026-11-04（S2-c(11)）：它已是**唯一真源**；页面读点直接读它，纯函数入参走 `rsProjection` 投影。
import ReadSettingState from '../../../common/reader/ReadSettingState';
import AppRouter, { ReaderRouteParam } from '../../../common/router/AppRouter';
import { BookNormalizer } from '../../../common/utils/BookNormalizer';
import UiMotion, { runJellyClick } from '../../../common/utils/UiMotion';
// 阅读时长记账（2026-10-13 新增）：「真实阅读时长」的唯一写入端，见该文件头注释
import { ReadTimeRecorder } from '../../../common/utils/ReadTimeRecorder';
import { NightMode } from '../../../common/utils/NightMode';
// ── 主题皮肤系统（2026-11-06，P1.4）───────────────────────────────────────────
// SkinCore：元素 key/槽位结构；SkinStore：皮肤包解析与回落（规范 docs/主题皮肤系统-设计规范与交接）
import { SkinElemBorder, SkinElemSize, SkinStore } from '../../../common/theme/SkinStore';
import { SkinAssetType, SkinElementKey, SkinSlot, SkinPack, SKIN_FRAME_INSET_EXTRA_VP_DEFAULT,
  SKIN_INFOBAR_INSET_EXTRA_VP_DEFAULT, SKIN_LEAN_ICON_SIDE_VP, SKIN_TIE_ORDER,
  SKIN_BORDER_STYLE_DASHED, SKIN_PREVIEW_DIR } from '../../../common/theme/SkinCore';
import { skinContentPixelMap } from '../../../common/theme/SkinMedia';
import { SKIN_PREVIEW_BOOK_NAME, SKIN_PREVIEW_MODE_KEY } from '../../../common/theme/SkinPreviewBook';
import { image } from '@kit.ImageKit';
import { TtsControlPanel } from '../../../components/tts/TtsControlPanel';
// ── 自定义背景色（2026-09-25 新增）─────────────────────────────────────────────
// `ReaderCustomBg`：色彩数学 + 按书/全局持久化（文件头有"背景色是渲染还是图片"的取证）；
// `ReaderBgPalette`（无极调色盘）与 `HapticTick`（滑条线性震动）2026-11-04 R-2-b 起
//   只被 `ReaderCustomColorBlock.ets` 使用 —— 页面这两个 import 已随之删除。
import { ReaderCustomBg, ReaderBgRecord, SchemeV3,
  BG_BLUR_TIERS, BG_BLUR_RADIUS_DEFAULT } from '../../../common/utils/ReaderCustomBg';
import { ReaderTexture, ComposeResult } from '../../../common/utils/ReaderTexture';
import { ReaderTextureDialog } from './ReaderTextureDialog';
import { ReaderFontLib } from '../../../common/utils/ReaderFontLib';
import { ReaderFontDialog } from './ReaderFontDialog';
// ── 应用接续 / 无缝流转（2026-10-24）：把当前阅读态登记给 EntryAbility.onContinue ──
// 2026-11-04（P3 批 A-5）：`ContinuePayload` 与 `ContinueBridge.publish` 的唯一调用方
//   （`publishContinueStateWith`）已搬进 `ReaderSession` ⇒ 本页只留 `ContinueBridge`
//   （aboutToAppear 领接续令牌、aboutToDisappear 凭令牌关闸，见 continueSessionToken）。
import { ContinueBridge } from '../../../common/utils/ContinueBridge';
import { ReaderSchemeDialog } from './ReaderSchemeDialog';
// ── 按键翻页（2026-10-07）：音量键翻页，开关在 设置-功能-「音量键翻页」（2026-10-19：原「按键翻页」组已删）──
import { ReaderKeyTurn } from '../../../common/utils/ReaderKeyTurn';
// ── 信息窗电量（2026-10-19 新增）：实时电量（symbol 图标 + 百分比 + 充电状态）──
import { BatteryStatus } from '../../../common/utils/BatteryStatus';
// ── 防窥保护（2026-10-07）：顶栏眼睛图标开关，方案见 utils/AntiPeep.ets ───────
import { AntiPeep } from '../../../common/utils/AntiPeep';
// ── 会员化（2026-09-28）：免费用户点锁定功能 → VIP 弹窗 ─────────────────────
import { VipDialog } from '../../../componets/myCenter/VipDialog';
import { VipManager } from '../../../common/utils/VipManager';
// ── 离线模式（2026-10-13 新增）：隐藏阅读器内依赖网络的入口 ──
import { OfflineMode } from '../../../common/utils/OfflineMode';
import { ReaderCustomColorBlock } from './ReaderCustomColorBlock';
// 设置面板「阅读方式」一行四档（2026-11-05 R-2-c：纯视图抽出，副作用留本页）
import { ReaderReadModeBlock } from './ReaderReadModeBlock';
// ── 上下滚动阅读（2026-10-20 新增：阅读方式第三档）──────────────────────────
// ReaderKit 只有仿真/横滑两档（`flipMode` '0'/'1'，SDK 全文无滚动字段），
// 这一档由我们自己用 ArkUI 铺段落实现，见 `ReaderScrollView.ets` 文件头。
import { ReaderScrollView, SCROLL_PARA_GAP_EM } from './ReaderScrollView';
import { LineStyle, LETTER_SPACING_FP } from './EngineLines';
import { buildChapterNodes } from '../../../tts/ChapterNodes';
// ── EPUB 内媒体索引（v1，2026-11-25）──────────────────────────────────────────
// ReaderKit 不渲染 `<audio>/<video>`（解析阶段丢弃）、动图只画首帧，且不提供"本章有没有
// 媒体"的任何接口 ⇒ 只能自己扫章节 xhtml。取证与边界见 `MediaIndex` 文件头。
import { MediaIndex, ChapterMedia, MediaItem } from '../../../common/media/MediaIndex';
import { MediaCache } from '../../../common/media/MediaCache';
import { ReaderMediaPanel } from './ReaderMediaPanel';
import { ReaderMediaViewer } from './ReaderMediaViewer';
// BookPageIndex 已删除：页码改为纯估算（方案 A，不扫全书）
// ── 无动画阅读（2026-10-26 新增：阅读方式第四档）────────────────────────────
// 与上下滚动是"一母同胞"：同一套自绘排版，只是把"连续行流"按页容量切开。
import { ReaderPageNoAnim, ChapterCacheEntry } from './ReaderPageNoAnim';
// ── 全局震动反馈 + 听书入口解锁（2026-09-25 新增）─────────────────────────────
import { Haptics } from '../../../common/utils/Haptics';
import MySetConstants from '../../../common/constants/MySetConstants';
import { ListenUnlock } from '../../../common/utils/ListenUnlock';
import { ListenSession } from '../../../tts/ListenSession';
// ── 整书进度百分比换算（2026-10-25 新增：dock 滑条由"章节索引"改为"整书百分比"）──
import { ChapterRatio, percentToChapter, chapterToPercent, formatProgressPercent } from './ReaderProgressMap';
// ── PuraX 外屏「极简阅读」（2026-10-24）────────────────────────────────────────
// 判定收口在 `common/utils/OuterScreen.ets`。本页**只订阅** `outerMinimal`，
// 不自己判断形态；`true` 时按用户口径裁掉：听书 / 上一章下一章进度条 / 顶栏 / 设置 / 系统状态栏，
// 保留：目录 / 书签 / 日间夜间自由 / 信息窗（顶部信息窗 + 底部 3 个 dock 图标）。
import { KEY_OUTER_MINIMAL } from '../../../common/utils/OuterScreen';
import FoldForm from '../../../common/utils/FoldForm';
// 2026-11-06：外屏固定版式常量（字号/行距/留白），只在投影出口覆盖一次
import { OuterStyle } from '../../../common/reader/OuterStyle';
// 2026-11-06：折叠重建前的进度内存透传（真机日志：重建时磁盘值落后于内存）
import { ProgressStore, ProgressRecord } from '../../../common/reader/ProgressStore';
// 2026-11-02 第 25 轮（P3 弹窗收口 B3）：弹窗打开统一走唯一出口 DialogHost
import { DialogHost } from '../../../common/dialog/DialogHost'
// 2026-11-04（P3 批 A-5）：本页**不再** import `ReaderPorts` —— 它在本页最后一个写点
//   （`flushReadProgressThenNotifyShelf` → `settleOnExit`）已随函数搬进 `ReaderSession`。
//   ⇒ `ReaderPage3` 对 `books` 事实的写点从 1 处降为 **0 处**（审计点：`ReaderSession` 3 处 +
//   `PdfViewerPage` 1 处，全部经 `ReaderPorts` 窄口）。

interface ParamsObj {
  bookData: Books,
  clickBookCatalogId: number,
  /**
   * 桌面快捷方式「快速听书」带过来的标记（`pages/Index.ets` 的 `openLastReadBook()` 传入）。
   * `true` ⇒ 进入本页后自动开始朗读；`false`/缺省 ⇒ 只阅读（「快速阅读」或正常点书进来）。
   */
  quickListen?: boolean,
  /**
   * 「我的 → 书签」二级菜单点某条书签时带过来的**回跳目标**（2026-09-21 新增）。
   * `bmChapterIndex` = 书签的**目录号**（`bookmarks.chapterIndex`），
   * `bmNode` = 书签的**页首块节点号**（`bookmarks.chapterPos`）。
   * 缺省（undefined）⇒ 不跳转，按书籍自身进度打开。
   */
  bmChapterIndex?: number,
  bmNode?: number,
}

interface themeItem {
  fontColor: string,
  themeColor: string,
  themeBgImg: string,
  /**
   * `true` = 这一格是用户「保存方案」存下来的颜色（2026-09-26 新增），
   * `false` = 内置推荐色。
   * 只有前者会在**自定义开关打开时**显示右上角的小 X（可删除），
   * 开关关着时两者外观完全一致（用户原话：「不开自定义的时候与背景默认的背景无二」）。
   */
  saved: boolean,
  /**
   * 材质格专用（2026-09-25 新增）：非空 = 这一格是**材质**而非纯色，
   * `texId` 对应 `ReaderTexture` 的三位编号，预览图用 `texFile`（rawfile 名）居中裁切显示。
   * 纯色格不写这两个字段（undefined）。
   */
  texId?: number,
  texFile?: string,
  /** 自定义背景格专用（2026-09-27）：非空 = 这一格是用户导入的图片背景 */
  customId?: string,
  customPath?: string,
}

// 2026-11-04（P3 批 A-2）：`PageRange` 随 `simulatePage()` 搬到
//   `common/reader/ReaderCalibMath.ets`（类型只留一份），此处用 import 引用。

// 2026-11-04（P3 批 A-3）：`ReaderPosition` 随 `currentPosition()` 搬到
//   `common/reader/ReaderProgressIo.ets`（类型只留一份），此处用 import 引用。
//   「当前位置」的唯一表示（ReaderKit 坐标，2026-10-24 新增）。

// 2026-11-04（P3 批 A-4）：`LocateTarget` / `FlipSearch` 两个类型已随会话字段搬到
//   `common/reader/ReaderSession.ets`（类型只留一份；上面 import 引入）。
//   两者原来的字段注释（`noFallback` 的"界面点不动像有蒙版"根因说明）一并搬过去。

/**
 * —— ReaderKit domPos 的 X 语义（真机日志 + 原书离线反推，已确证）——
 *
 * domPos 形如 "19=0#43;@;0"  →  X = 子节点索引(1 起)，Y = 节点内字符下标。
 * 对 TXT 书（神墓.txt）逐页观测：页首页尾的 X 全是奇数，且每段推进 2：
 *     1, 11, 17, 25, 31, 39, 47, 55, 63, 71, 81, 93, 101, 111 …
 * 同一章：我们模型 65 个可读段 → 该章观测到 maxDomX = 129 = 2×65 − 1。
 * 结论：**第 k 个渲染块（1 起）的 X = 2k − 1**；偶数 X 是不渲染的块间空节点。
 * （早先日志里"39 → 41 断号"就是这个偶数空节点，并非真的缺段。）
 *
 * 所以 node 与 X 的换算必须成对使用：node = (X−1)/2，X = 2·node + 1。
 */

/**
 * —— 朗读高亮叠加层几何参数 ——
 *
 * 【真机实测结论·2026-09-18】用隐藏 Text 把本页正文交给 ArkUI 排版后，
 * getLayoutManager().getLineMetrics(i) 直接给出了每行的真实度量（px）：
 *     行0(startIndex 0→16)  left=121.5  width=972.0   height=147
 *     行1(startIndex 16→34) left=0      width=1093.5  height=147
 *     行2(startIndex 34→52) left=0      width=1093.5  height=147
 *     行3(startIndex 52→60) left=0      width=486.0   height=147
 * 由此解出（不需要再猜）：
 *  · 字宽 = 972/16 = 60.75px ≈ **1em**（= fontSize×scaledDensity = 18×3.38 = 60.84）
 *    ⇒ 每行位数 = floor(文本宽 / 1em)，与字号严格成反比；
 *  · 文本宽 1137px 时：整行 **18 字**（19 字需 1156px 装不下），段首行因缩进只放 16 字；
 *  · 段首缩进 = **121.5px = 2em = 2 个字位** ✓
 *  · 整行 18 字 与 字号40 截图实测"整行 8 字" 完全自洽（1137/135 = 8.42 → 8）✓
 *  ⇒ 之前的 0.97 是多余的修正，正确值是 **1.0**；之前 cpl 算成 19 正是"对不齐"的根源
 *    （每段多算/少算 1 行，沿页面累积）。
 *
 * 【渲染管线】ReaderKit 的 ReadPageComponent 是原生组件：它用自己的排版引擎把整页
 * **栅格化成纹理**，再由渲染服务（OpenGL/RsSurface）贴出来，并按页缓存
 * （dataId 形如 readerDataId_<spine>_<页>__<全局页>，翻页只是换纹理）。
 * 所以：正文不是 ArkUI 文本节点、无法改字形，只能"叠加"；位置精度只能靠测量。
 *
 * 单位（鸿蒙 / ArkUI 的差别）：
 *  · ReaderKit 的 viewPortWidth / fontSize 是 **px**；ArkUI 的 position/width/height 是 **vp**
 *    ⇒ 按 px 算完再除以 densityPixels。
 *  · ArkUI 的 fontSize/lineHeight/textIndent 在 Text 上按 **fp** 解释，恰好等于
 *    "数值 × scaledDensity px"，与 ReaderKit 一致。
 */
/**
 * 标定模式（开发者开关）默认值：false = 正式模式（只有高亮）。
 * 打开后才会出现红标尺 / 紫色段号 / 参数读数 / 微调按钮；开关状态持久化。
 * 注意：几何**测量**（隐藏 Text + getLineMetrics）不受这个开关影响，始终运行——
 * 高亮本身就是测量驱动的。
 */
// 2026-11-04（P3 批 A-1）：本段的模块级常量已搬到 `common/reader/ReaderConst.ets`（单一真源），
//   值逐字未改；下方用 import 引用。外部重复定义（ReaderPager / CalibMode / MySetPage / ReaderCustomBg）
//   后续逐个改为从同一模块 import。

// 2026-11-04（P3 批 A-2）：`ARK_FONT_*` / `SCROLL_SYS_CJK_WEIGHT_OFFSET` 搬到
//   `common/reader/ReaderCalibMath.ets`（与 `arkFontName()` / `scrollWeightOffset()` 同源），此处用 import 引用。

/**
 * 系统中文黑体的**真实文件路径**（`getFontByName('HarmonyOS Sans SC').path` 实测值）。
 * ⚠️ 不要清空它：`fontPath` 是 `resourceRequest` 字体分支的第一候选路径，
 *   清空会让引擎索要字体时无字节可给 ⇒ 整篇乱码（2026-10-12 真机验证）。
 */
const SYSTEM_CJK_FONT_PATH: string = '/system/fonts/HarmonyOS_Sans_SC.ttf';

/**
 * ⚠️ **绝不要再把系统字体的绝对路径写进 `readerSetting.fontPath`**（2026-10-12 定案）。
 *
 * 真机日志（同一本书，`docs/日志.md`）：
 *   我们：`{"fontName":"鸿蒙黑体","fontPath":"/system/fonts/HarmonyOS_Sans_SC.ttf"}` ⇒ 正文**整篇乱码**；
 *   原版：`{"fontName":"系统字体","fontPath":""}`                                ⇒ 正常。
 *
 * 机理：`fontPath` 非空 ⇒ ReaderKit 判定为**自定义字体场景**，改为通过
 * `on('resourceRequest')` 向应用索要字体字节（本文件 `registerListener()` 处的注释原文）；
 * 系统字体目录一旦读不到 ⇒ 引擎拿不到字形 ⇒ 整篇方框/乱码。
 * 而 `fontPath` 为空时引擎**自己解析** `fontName` 这个族名，不经过我们这条链 ⇒ 稳定。
 *
 * ⇒ 约定：**`fontPath` 只用来承载"用户自己导入的沙箱字体文件"**，
 *   系统字体一律只给 `fontName`（族名）。下面 `migrateReaderSetting()` 的 v2 迁移负责清洗存量值。
 */

/**
 * 目录 / 书签弹窗**底边离屏幕底边的留白**（vp）。
 *
 * 依据用户 2026-09-23 的选择：「改成偏下（离底边留一掌）」——
 * 即 `DialogAlignment.Bottom` 之后再用 `offset.dy` 整体上移这么多（见 `openCatalogDialog()`）。
 * 72 这个数不是随手写的：就是本应用**底部悬浮条**的预算
 * （`ImmersiveMaterialUtil.TAB_BAR_HEIGHT` 56 + `TAB_BAR_BOTTOM_MARGIN` 8 + 8 呼吸位 = 72，
 *  见 `ImmersiveMaterialUtil.ets:240-273`）⇒ 面板底边与底部悬浮胶囊落在同一条视觉基线上。
 * ⚠️ **唯一可调项**：真机觉得还要再高一掌就加大它，想更贴底就减小它（改一处即可）。
 */
const CATALOG_DIALOG_BOTTOM_GAP: number = 72;

/**
 * 阅读器底部 dock 的**条高**（vp）—— 与改造前自绘 `Grid` 的 `height(60)` 一致。
 * ★ 2026-11-02 起 dock 是**自绘胶囊**（顶栏同款：纯 ArkUI 节点 + 显式半透明色，
 *   不读系统亮暗、不用系统材质），所以这个 60 只表示"条高"，圆角就是它的半高 30。
 *   完整依据见 `readerDockBar()` 的注释。
 */
const READER_BAR_HEIGHT: number = 60;

/**
 * 阅读器底部 dock 离**系统底部安全区**的额外留白（vp）—— 与改造前自绘胶囊的
 * `margin({ bottom: 10 })` 一致（现在直接写成 dock 的 `.margin({ bottom })`）。
 */
const READER_BAR_BOTTOM_GAP: number = 10;

// ══════════════════════════════════════════════════════════════════════════════
// 媒体常驻图标（v2，2026-11-26 用户要求）
// ══════════════════════════════════════════════════════════════════════════════
/**
 * 总开关：全屏阅读时右下角是否显示媒体常驻图标。
 *
 * 用户原话：「在全屏阅读下，整个页面没有其他按钮，但是如果是唤出了上边栏，
 *   这个时候全屏的常驻图标需要隐藏，因为会与上边栏里面的资源图标重复」
 *
 * **一键回退**：改 false ⇒ 回到"只有唤出工具栏才看得到媒体入口"的旧行为，
 * 无其它副作用（本段是纯叠加视图，不参与排版与状态机）。
 */
const MEDIA_FAB_ENABLED: boolean = true;
/** 圆钮直径（vp）：与工程既有最小可点尺寸 44vp 同口径 */
const MEDIA_FAB_SIZE_VP: number = 44;
/** 距右侧留白（vp） */
const MEDIA_FAB_SIDE_GAP: number = 16;
/** 距底部安全区额外留白（vp）—— 让开手势条，避免点不到 */
const MEDIA_FAB_BOTTOM_GAP: number = 72;

// ══════════════════════════════════════════════════════════════════════════════
// 阅读方式（2026-10-20 新增第三档：上下滚动）
// ══════════════════════════════════════════════════════════════════════════════
/**
 * 阅读方式三档。**为什么不塞进 `readerCore.ReaderSetting`**：
 * 那是 ReaderKit 的接口，`flipMode` 只认 `'0'`=仿真 / `'1'`=横滑
 * （SDK `@hms.core.readerservice.readerComponent.d.ets:169`，全文无滚动档），
 * 塞 `'2'` 进去引擎会当成非法值。⇒ 与「自定义背景色」同款做法：走**旁路 Preferences**
 * （键 `ReaderMode_<书名>`，按书持久化），`readerSetting.flipMode` 仍只承载 0/1。
 */
const READ_MODE_FLIP_CURL: number = 0;    // 仿真
const READ_MODE_FLIP_SLIDE: number = 1;   // 横滑
const READ_MODE_SCROLL: number = 2;       // 上下滚动（本工程自绘）
/**
 * **第四档：无动画**（2026-10-26 用户要求，已真实接入）。
 *
 * 为什么必须自绘：ReaderKit 的翻页方式只有两档 —— SDK
 * `@hms.core.readerservice.readerComponent.d.ets:169` 原文只声明 `flipMode: string;`
 * 且无枚举注释；`ReaderSetting` 全文 13 个字段（`:69-200`）里**没有任何**
 * 动画开关/时长字段；官方文档（documentId
 * `…/修改翻页方式_字体大小及行间距/reader-setting-other`）原文
 * 「0代表仿真翻页，1代表横滑翻页」 ⇒ **全文没有"无动画"这一档**。
 * ⇒ 与 `READ_MODE_SCROLL`（上下滚动）完全同级的做法：本档由我们自绘，
 *   `readerSetting.flipMode` **不承载**本值（仍只容纳 '0'/'1'）。
 *   实现见 `ReaderPageNoAnim.ets`（把连续行流按页切开，翻页 = 换一个整数）。
 */
const READ_MODE_NONE: number = 3;
/**
 * 设置面板里「阅读方式」这一行的**展示顺序**（2026-10-26 用户指定）：
 * 横滑 → 仿真 → 上下 → 无动画。**不是**数值顺序，改顺序只改这一个数组。
 */
const READ_MODE_OPTIONS: number[] =
  [READ_MODE_FLIP_SLIDE, READ_MODE_FLIP_CURL, READ_MODE_SCROLL, READ_MODE_NONE];
/**
 * 阅读器内容**统一外部等比放大**（2026-10-31 引入，2026-11-01 **改回 1**）。
 *
 * ── 为什么改回 1（2026-11-01，用户拍板）──────────────────────────────────────
 * 缩放以**顶部中点**为基准 ⇒ 屏幕上位置 = 设计位置 × Z，但屏幕高度不变。
 * 手机（屏 844vp、引擎页边距 68vp、底部信息条 790~808vp）代入：
 *   · Z=1    ⇒ 正文底 776vp < 790vp ⇒ 天然落在信息条上方，无需任何位移；
 *   · Z=1.05 ⇒ 正文底 776×1.05 = **815vp > 808vp** ⇒ 正文压过信息条 25vp
 *             ⇒ 旧实现只能用「整页上移 −min(wantUp, maxUp)」避让，而 maxUp 依赖
 *               `calibTopPx`，换到 Pura X 上 maxUp=0 ⇒ 顶不动 ⇒ **底部露窗口底色**。
 * ⇒ **1.05 是所有"位置对不上 / 露底 / 需要补偿"的第一环**；改回 1 后几何精确成立：
 *   引擎排版尺寸 = 窗口尺寸，自绘 inset 就是真实屏幕距离，一台标定可跨设备套用。
 *
 * 如果觉得字小：走官方正路把 `readerSetting.fontSize` 乘 1.05（字号只影响行内排版，
 * 不改变"页面坐标 → 屏幕坐标"的映射，几何仍然精确）；左右边距属于引擎内部，补不回来。
 * ⚠️ PDF 不走这里：PDF 仍走它自己的 `pdfScale()`（满宽/双指缩放）。
 */
const READER_ZOOM: number = 1;
/**
 * 「左右点按互换」接管 ReaderKit 点击时，是否再叠 `monopolizeEvents(true)` 事件独占。
 *
 * ⚠️ 2026-11-11 真机 A/B（M80 / 仿真档）实测结论：**必须保持 false**。
 *   独占闸接在内容 Stack 上时，"按住 → 拖动 → 抬手"的仿真拖拽翻页会被整段吃掉
 *   （同一 `uinput -T -g` 手势：开关关 ⇒ 正常翻一页；开关开且独占 ⇒ 无翻页、
 *    也无 `tapSwap: flipPage` 日志）。只保留父级 `priorityGesture` 一道时，
 *   点按接管正常、拖拽仍归引擎。要复测独占方案，只改这一个常量。
 */
const TAP_SWAP_MONOPOLIZE: boolean = false;

/** 按书保存阅读方式的 Preferences 键前缀 */
const READ_MODE_KEY_PREFIX: string = 'ReaderMode_';
// 2026-12-01 进度重构（步骤 3）：`SCROLL_PERSIST_GAP_MS` 已删除。
//   滚动档落盘的节流现在统一由 `ProgressStore` 内部的 `PERSIST_GAP_MS`(=1200ms，同值) 负责，
//   页面不再自己维护节流计时器（原来那套是"9 个落点各存一份"的来源之一）。

/**
 * 信息窗（含时钟/电量/书签/防窥）里的 symbol 图标**统一字号**（2026-10-19 新增）。
 *
 * 为什么要有这个常量：用户实测反馈「信息窗的电量 symbol 图标有点小，似乎没和其他图标
 * 大小对齐」—— 旧代码里时钟 14、书签 16、防窥 16、电量 14、充电闪电 12，五种字号混排。
 * 现在全部取本常量（16 = 原来书签/防窥的档位，用户认可那两个是"对齐的"）。
 */
const INFO_ICON_SIZE: number = 16;
/** 信息窗文字（时钟/电量百分比/定时）统一字号 —— 原来是 13，保持不变 */
const INFO_TEXT_SIZE: number = 13;

// ══════════════════════════════════════════════════════════════════════════════
// 居中下拉书签手势（2026-10-07 用户需求）
// ══════════════════════════════════════════════════════════════════════════════
/**
 * 全屏阅读（菜单栏隐藏）时，在**屏幕居中区**向下拖拽 ⇒ 整页跟手下移、松手回弹；
 * 位移过阈值即切换本页书签（有则删、无则存，复用顶栏书签图标那一支 `toggleBookmark()`）。
 *
 * ── 左右翻页的手势逻辑（先查清主从关系，2026-10-07 补）─────────────────────
 * · 翻页交互**整块在 ReaderKit 组件内部**，没有任何开关：
 *   官方文档 `开发指南/Reader_Kit_阅读服务/书籍内容交互/手动触发翻页/reader-flip-page`
 *   原文：「Reader Kit的交互能力**已经集成了手指点击和触摸滑动翻页**，如果开发者需要
 *   增加其它翻页场景时（如：耳机播控翻页），可使用手动翻页接口实现自定义翻页场景。」
 *   ⇒ `flipPage()` 只是"额外场景"的补充接口，不是接管内置手势；
 *   `ReaderSetting`（`@hms.core.readerservice.readerComponent.d.ets:69-199`）**只有 13 个
 *   排版字段**（fontName/fontSize/fontWeight/fontColor/fontPath/lineHeight/nightMode/
 *   themeColor/themeBgImg/flipMode/scaledDensity/viewPortWidth/viewPortHeight），
 *   没有任何手势/点击区配置 ⇒ 想在 ArkTS 侧"关掉"内置翻页是做不到的。
 * · 翻页方式只有两档：`flipMode` `'0'=仿真`、`'1'=横滑`
 *   （documentId `…/修改翻页方式_字体大小及行间距/reader-setting-other` 原文注释
 *   「0代表仿真翻页，1代表横滑翻页」）。仿真档的纸张卷曲**不挑方向**，
 *   这就是"下拉也会翻页"的来源。
 * · 主从关系是"**同类型手势父组件优先**"：真机日志实证 ReaderKit 内部那个翻页手势是
 *   **PanGesture**（`…tViewModifier onActionEnd {"offsetX":0,"offsetY":221.26,…"angle":0,
 *   "speed":0}`；`gesture.d.ts:1060/1072` 明确 offsetX/offsetY "Used in **PanGesture**
 *   scenarios"），两侧同为 PanGesture ⇒ 用 `priorityGesture`（官方：
 *   「当父组件使用 priorityGesture 绑定与子组件**同类型**的手势时，父组件优先识别」）
 *   就能让本页下拉先被识别，卷曲不再起手。详见 `build()` 里那两段注释。
 *
 * ── 与既有一镜到底 / 架构是否冲突（逐条取证）──────────────────────────────
 * · **不新增覆盖层**：左右翻页依赖触摸打到 XComponent（工程已知坑：任何盖在它上面的
 *   ArkTS 节点都会把左右点/滑吃掉，见 `build()` 里测量通道那段注释）。故本手势只挂在
 *   **本页根 Stack 的父层**上 —— 父层本来就在命中链上、且不吃子组件命中；
 * · **两道闸**：`priorityGesture`（同类型父优先，主闸）+ `monopolizeEvents(true)`
 *   （官方原文见 `build()` 注释；实测单靠它不够 —— 日志里 ReaderKit 的 pan 仍被接受）；
 * · **一镜到底**：`CardLongTakeDelegate` 的返回手势是
 *   `PanGesture({ direction: PanDirection.Right })`（`CardLongTakeDelegate.ets:53`）——
 *   方向不同；且它在**祖先**层，同类型时子组件优先 ⇒ 本手势不夺它的返回手势。
 *
 * 一键回退：`BM_PULL_ENABLED = false` ⇒ 不挂手势、也不做位移（完全回到改造前）。
 * ⚠️ 待真机验证：①XComponent 原生 surface 是否跟随父层 `translate` 一起合成；
 *   ②`priorityGesture` 是否让轻点（拉菜单/点两侧翻页）变迟钝、横滑翻页是否被推迟
 *   `BM_PULL_DISTANCE`（看日志 `PAN RACC` 是否恢复成每次交互**一条**、`flipOk` 不再出现）。
 */
const BM_PULL_ENABLED: boolean = true;
/** 最大位移（vp）：同时是底部垫层的固定高度 ⇒ 露出的缺口永远被垫层盖住，不透底 */
const BM_PULL_MAX: number = 120;
/** 触发阈值（vp）：松手时位移 ≥ 它才真正切书签 */
const BM_PULL_TRIGGER: number = 64;
/** 跟手阻尼：页面位移 = 手指位移 × 它（1 = 完全 1:1 跟手） */
const BM_PULL_DAMP: number = 0.65;
/** 全局变暗的最大不透明度（随位移线性增长，回弹即恢复） */
const BM_SCRIM_MAX: number = 0.55;
/** 居中起手区（窗口宽的比例，避开左右翻页区） */
const BM_PULL_ZONE_L: number = 0.25;
const BM_PULL_ZONE_R: number = 0.75;
/**
 * 下拉手势的起手距离（vp）：**取 5 = 平台默认值**（SDK `gesture.d.ts:1620` 原文
 * 「**distance**: minimum pan distance to trigger the gesture, in vp. … **Default value:
 * **8** for the stylus and **5** for other input sources」）—— 这个 5vp 正是框架用来
 * 区分"轻点"和"滑动"的界线，跟着它走才不会把"轻点拉菜单/轻点翻页"吃掉。
 * 想更早抢在 ReaderKit 卷曲起手之前（本工程 `ReaderBgPalette.ets:181-183` 用过
 * `distance: 1` 抢 Scroll）可以把这里调小，代价是轻点可能被误判成下拉 ⇒ 需要真机权衡。
 */
const BM_PULL_DISTANCE: number = 5;

/**
 * 「自定义背景色」拖动时，ReaderKit `setPageConfig` 的**最小间隔**（ms）。
 *
 * 为什么需要节流：调色盘与 RGB 滑块是"无极"的，一次拖动每帧都会产生新颜色。
 * `setPageConfig` 会让 ReaderKit **重新排版整页并重出纹理**（见本文件头「渲染管线」注释），
 * 每帧调一次是浪费（真机上会拖慢面板自身的动画）。
 * ⇒ 状态与面板预览**每帧都更新**（所以肉眼是连续的），但真正下发排版最多 60ms 一次，
 *   抬手（`SliderChangeMode.End` / 调色盘 Up）时**强制**再下发一次保证最终色精确落地。
 * 回退：把这里改成 `0` 即恢复"每帧都下发"（与字号/行距滑条的现行做法一致）。
 */
const CUSTOM_BG_APPLY_GAP_MS: number = 60;

/**
 * 推荐字色（2026-09-25 新增，用户设计）。
 * 用户原话：「字体颜色放在现在材质混合现在这个位置，**一行五个，先来两行**，
 *   第一行为**亮色模式下推荐字体**，适应各种亮色，第二行为**暗色模式下推荐字体**，
 *   适应各种暗色。」⇒ 第一行 = 深色系字（在亮背景上清晰），第二行 = 浅色系字
 * （在暗背景上清晰）。点任一枚立即应用并停用自动对比（`applyFontColor`）。
 */
const FONT_ON_LIGHT: string[] = ['#000000', '#3C3C3C', '#4E342E', '#0D47A1', '#1B5E20'];
const FONT_ON_DARK: string[] = ['#FFFFFF', '#CFCFCF', '#F5E6C8', '#FFCC80', '#B3E5FC'];

/** 测量到的一行（px，相对所属段落的 Text 顶部） */
interface MeasuredLine {
  top: number;
  height: number;
  left: number;
  width: number;
}

/** 一个高亮色块（vp，相对阅读页） */
interface Band {
  x: number;
  y: number;
  w: number;
  h: number;
}

// 迁 Navigation 第 3 期：去掉 `@Entry`，并**必须**补 `export default`
// （被 `pages/Index.ets` import 当组件用时没有默认导出会编译报错，第 2 期已在详情页上撞到过）。
@Component
export default struct ReaderPage3 {
  /**
   * **入参**：由 `Index.appRoutes()` 的 NavDestination 构建器注入（替代原来的 `router.getParams()`）。
   *
   * 用普通字段接住、再在 `aboutToAppear` 里读，语义与原来完全一致（不做深拷贝，保持对象引用）。
   * 默认值只是兜底，正常路径一定会传。
   */
  initParam: ReaderRouteParam = { bookData: new Books() };
  /**
   * **组件是否已销毁**（2026-09-22 修复「快速开关第二次必黑屏」）。
   *
   * ── 为什么必须有它 ────────────────────────────────────────────────────────
   * `startPlay()` 是一条 **async 链**：
   *   `init(context)` + `bookParser.getDefaultHandler(path)` → `await Promise.all(...)`
   *   → `registerBookParser()` → `setPageConfig()` → `startPlay()`
   * 而 `aboutToDisappear()` 里的 `off(...)` / `releaseBook()` **不等这条链**。
   *
   * 真机日志（用户提供）里，快速开关时第 5 次会话的表现是：
   *   `openBook` → `✗ [bookparser] Directory does not exist or is not accessible`
   *   → 距进入仅 **86ms** 就退出，且**全程没有 `pageShow`**；
   *   此后再次打开**永远不再有 `pageShow`**（黑屏）。
   * ⇒ 也就是：**`releaseBook()` 已经跑完，而 await 之后的代码才继续执行**，
   *   对着已释放的控制器调 `registerBookParser`，把 ReaderKit 的原生状态搞坏。
   *
   * ── 修法 ──────────────────────────────────────────────────────────────────
   * 在 `await` 之后、动控制器之前检查本标志：已销毁就**什么都不做**。
   * 这样"快速退出"不会把加载截断在半路，也就不需要拦住用户的返回手势
   * （曾试过 `onBackPressed` 拦截，会让黑屏时连手势返回都没了，**已撤回**）。
   */
  private disposed: boolean = false;
  /** 进度同步 v1.1：toast 节流时间戳（2026-10-01） */
  private webSyncToastAt: number = 0
  /** 进度同步 v2.1：双锚写入节流时间戳（2.5s 内不重复取文本+写盘） */
  private webSyncLastWriteAt: number = 0
  /**
   * 进度同步 v1.1 的 emitter 监听回调句柄（2026-10-05，审计 P1-4）。
   * 存下来是为了在 `aboutToDisappear` 用**带回调的** `emitter.off(20261001, cb)` 精确解绑
   * ——只注册不解绑会让闭包连同整个阅读页实例一起驻留（每次开书漏一个）。
   */
  private webSyncListenerCb: ((event: emitter.EventData) => void) | null = null
  /**
   * 应用接续会话令牌（2026-11-06）：`aboutToAppear` 里 `openReaderSession` 领取，
   * `aboutToDisappear` 里凭它关闸 —— 折叠重建时旧页销毁晚于新页进入，
   * 只有"当前代"才能把接续开关关掉（竞态实证与机制见 ContinueBridge 注释）。
   */
  private continueSessionToken: number = -1
  /**
   * 本书书签的**便携快照**（2026-11-09，接续用；`ContinueBookmarks.serialize()` 的产物）。
   *
   * 为什么在页面里缓存：接续发布（`publishContinueState`）是**同步**高频调用
   * （每次翻页 / 每次滚动 / 听书按句），不能在里面 await 查库。
   * 刷新点只有三个：进书装配完（`aboutToAppear` 尾部）、加/删书签之后（`toggleBookmark`）。
   * 空串 = 本书没有可迁移的书签。
   */
  private continueBookmarksJson: string = ''
  @StorageLink('windowWidth') @Watch('onViewportChanged') windowWidth: number = 0;
  @StorageLink('windowHeight') @Watch('onViewportChanged') windowHeight: number = 0;

  /**
   * 阅读器原生组件（`ReadPageComponent`）的**显式尺寸**（vp）。
   *
   * ⚠️⚠️ 这是横竖屏渲染问题的**官方标准解法**，不要再改回 `'100%'`：
   *
   *   官方最佳实践《视频类应用横竖屏切换》
   *   （documentId `最佳实践/影音娱乐/视频类应用横竖屏切换/bpta-landscape-and-portrait-development`）
   *   对原生渲染组件的横竖屏适配，明确要求把尺寸定义成 `@State` 并**绑定具体数值**：
   *     ```
   *     @State xComponentWidth: number = 0;
   *     XComponent({...}).width(this.xComponentWidth).height(this.xComponentHeight)
   *     ```
   *   并在窗口变化回调里更新：
   *     ```
   *     this.windowClass.on('windowSizeChange', (size) => {
   *       this.windowWidth  = this.getUIContext().px2vp(size.width);
   *       this.windowHeight = this.getUIContext().px2vp(size.height);
   *       this.setXComponentSize();   // ← 尺寸状态一变，surface 才重新分配
   *     })
   *     ```
   *
   *   **为什么 `'100%'` 不行**：百分比只是让 ArkUI 按父容器去裁剪/拉伸，
   *   并不会让原生 surface 按新尺寸重新分配 ⇒ 旋转后画面仍是按旧尺寸渲染
   *   （真机实测：竖屏进书再切横屏，左侧正常、右侧留白，
   *     留白宽度正是「旧竖屏宽度 ÷ 新横屏宽度」的差额）。
   *   绑具体数值后，尺寸一变 ArkUI 必然重新布局该原生组件 ⇒ surface 重建。
   *
   *   为什么自绘模式（上下滑动）没这个问题：它走纯 ArkUI 组件，百分比天然会重排。
   */
  @State readerViewW: number = 0;
  @State readerViewH: number = 0;
  /**
   * 是否启用「**手动方向锁 + 顶栏横竖屏按钮**」（2026-10-24 收窄为**仅平板**）。
   *
   * ── 为什么 2in1 被摘出去（用户 2026-10-24 拍板：按官方推荐 + 按我的推荐）──────
   *   PC / 二合一是**自由窗口**设备：窗口宽高由用户拖拽决定，不存在"设备横竖屏"这个
   *   概念。对它 `setPreferredOrientation(LANDSCAPE|PORTRAIT)` 等于**强行改窗口方向** ——
   *   · 用户拖着竖长窗口看书时会突然被转成横屏；
   *   · 官方对 2in1 的推荐是**跟随窗口、不做方向锁**（窗口模式本身已表达方向）；
   *   ⇒ 2in1 上：**不锁方向、不显示旋转按钮**，ReaderKit 直接按当前窗口尺寸排版
   *     （`onViewportChanged` / `applyViewportNow` 已保证窗口一变就重排）。
   *
   * ── 平板为什么保留 ────────────────────────────────────────────────────────
   *   平板是**全屏 + 可自动旋转**的设备，而 ReaderKit 原生 surface 在**自动旋转后
   *   不会重新分配**（真机实证：旋转后仍按竖屏 1840px 渲染进 2800px 窗口 ⇒ 占宽 65.7%）。
   *   所以必须"禁自动旋转 + 由按钮手动切换"，把重建时机掌握在自己手里。
   *
   * 回退：把 `deviceType === 'tablet'` 改回
   *       `deviceType === 'tablet' || deviceType === '2in1'` 即恢复 2in1 也锁方向。
   *
   * ── 2026-11-26 折叠屏（三折叠全展开）────────────────────────────────────
   *   用户口径：横竖屏按钮 = `deviceType !== 'phone'` **或** 三折叠全展开。
   *   ⚠️ 折叠屏 `deviceType` 恒为 `phone`（官方 FAQ `faqs-arkui-340`：「手机设备
   *     （包括普通手机和折叠屏手机）的 DeviceTypes 接口均返回 phone」）
   *     ⇒ 只加 deviceType 判定，三折叠永远看不到这个按钮。
   *
   * ── 2026-11-27 重做：按"单屏/双屏/三屏"三档形态判定 ────────────────────────
   *   用户追认的完整口径（原话见 `FoldForm` 头注释）：
   *     · 单屏 —— **没有**横竖屏按钮；
   *     · 双屏 —— 除 **PuraX Max** 外都没有；
   *     · 三屏 —— **有**（对齐平板）。
   *   ⇒ 判定统一收口到 `FoldForm.hasOrientationButton()`（单一通路），
   *     本文件不再自己拼 deviceType / foldStatus 的组合条件。
   *
   * ⚠️ 2026-11-27 修：这里原来是 `private readonly useManualOrientation`（实例化时
   *   求值一次）。折叠屏的形态会在**页面存活期间**变化（开合设备），readonly 字段
   *   永远停在进页那一刻的值 ⇒ 展开/折起后按钮不跟着变。
   *   改成方法后每次求值都读当前形态。回退：`FoldForm.ENABLED = false`
   *   ⇒ 退回纯 `deviceType === 'tablet'`（与改版前一致）。
   */
  private useManualOrientation(): boolean {
    // 窗口尺寸用于 PuraX Max 一类"长方形大屏"的几何识别
    // （见 FoldForm.PURAX_MAX_RATIO / WIDE_WINDOW_VP）。
    // ⚠️ 2026-11-28：`hasOrientationButton` 入参从 px 改为 **vp**
    //   （短边 ≥600vp 门槛需要真实 vp），这里按工程既有口径用
    //   `display.scaledDensity` 折算（SDK `@ohos.display.d.ts:1340`；
    //   本文件 `:3463` 居中起手区判定同款换算）。
    const w: number = this.windowWidth > 0 ? this.windowWidth : this.settingState.viewPortWidth;
    const h: number = this.windowHeight > 0 ? this.windowHeight : this.settingState.viewPortHeight;
    if (w > 0 && h > 0) {
      let den: number = 1;
      try {
        const d: display.Display = display.getDefaultDisplaySync();
        if (d.scaledDensity > 0) {
          den = d.scaledDensity;
        }
      } catch (e) {
        // 取不到密度：den=1 按 px 传 —— 比例门槛仍准确，宽度门槛会失真（保守方向）
      }
      return FoldForm.hasOrientationButton(deviceInfo.deviceType, w / den, h / den);
    }
    // 极早期窗口数据缺失：只能判 deviceType / 形态档，双屏几何门槛走不了（保守不给）
    return FoldForm.hasOrientationButton(deviceInfo.deviceType);
  }

  /**
   * 折叠形态变化（阅读页存活期间开合设备）⇒ 方向回到**新形态的默认**（2026-11-28）。
   *
   * 场景：G 态/双屏横屏阅读中把设备折回单屏 —— 若保持横屏锁，单屏外屏就会横屏
   *   （真机实证：xt2.log 11:48:28 外屏 Bounds 2442×1140 / Rotation 90 的回归视觉）。
   *   新口径「手机全形态默认竖屏」⇒ 形态一切换就把横屏阅读拉回竖屏。
   *
   * 复用 `rotateReaderTo()`（从按钮 `toggleReaderOrientation` 抽出的无震动翻转通路）
   *   —— 全工程唯一的"方向翻转 + 等翻转 + 排版重建"机械（单一通路原则），
   *   这里只负责判定"该不该翻"，不另起第二条 setPreferredOrientation 通路。
   * 回退：删掉本字段与本方法即可。
   */
  @StorageProp('foldFormMode') @Watch('onReaderFoldFormChanged') readerFoldFormMode: number = 0;

  private onReaderFoldFormChanged(): void {
    // ★ 2026-11-29 修（用户问题2）：**删掉 useManualOrientation 前置闸**。
    //   折回标准形态（form→SINGLE）时窗口已变窄（351vp 级），useManualOrientation()
    //   恒为 false ⇒ 整条回竖被跳过 ⇒ 阅读器的横屏锁残留到标准形态
    //   （用户原话"标准形态还是横屏状态，甚至是整个软件都是横屏"的根源之一）。
    //   单屏态没有横竖屏按钮 ⇒ 回竖目标恒为竖屏；展开态维持原口径（形态一切换回竖）。
    //   窗口窄时的 PORTRAIT(1) 是**普通映射**（F态 2=横屏、五轮日志交叉实证），
    //   无需换位；rotateReaderTo 的终态复核仍会兜底。
    // 手机所有形态默认竖屏（2026-11-28 口径）⇒ 只要当前是横屏就**静默**切回
    // （`rotateReaderTo` 不带 Haptics；震动只属于用户点按钮）。
    // 为什么可以用窗口宽高判断：只要方向锁还是 LANDSCAPE，窗口就不可能是竖的
    // （方向锁未变 ⇒ display/window 不会先翻成竖屏），两种事件到达顺序下
    // curW>curH 都成立 ⇒ 判定可靠。
    const curW: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const curH: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    const curLandscape: boolean = (curW > 0 && curH > 0) ? (curW > curH) : this.readerLandscape;
    if (curLandscape) {
      this.rotateReaderTo(false);
    }
  }
  /** 当前是否横屏（切换按钮的图标与目标方向都依赖它） */
  @State readerLandscape: boolean = false;
  // ⚠️ 亮暗色重构（2026-09-23）：`colorMode` 从 `@StorageLink('colorMode')`（与系统深浅色
  // 共用一个 AppStorage 键，还会被系统回调竞态改写——冷启动后底栏不适配的根因）改为
  // **专用键 `readerColorMode`**：0=夜间、1=日间，仅由本书记忆值（aboutToAppear）和本页
  // 日夜键驱动，与 App 三档/系统深浅色彻底解耦。睡眠定时/听书两个弹窗同订这个键
  // （它们是"建一次"的控制器字段，不能走 @Prop）。全页几十处 `this.colorMode == 0` 无需改动。
  @StorageLink('readerColorMode') colorMode: ConfigurationConstant.ColorMode =
    ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
  // ⚠️ 2026-11-06 改快照（原 @StorageLink）：进书瞬间从 AppStorage 拷贝一次（见
  //    aboutToAppear 开头那段），此后**不再跟随** AppStorage —— 沉浸期内这两个键
  //    被冻结保护，但折叠就地切换实测会被计划外清零，跟随就会把顶栏/dock 排错。
  //    页内对这两个字段零写入，纯读快照。
  @State bottomRectHeight: number = 0
  @State topRectHeight: number = 0
  // `ReaderPadding`（边距）已于 2026-09-21 删除：唯一消费者是 `LayoutMoreDialog()`
  // builder，而它在本文件里不可达（见该处的说明）；且官方 `ReaderSetting` 里
  // 也没有 margin/padding 字段，改它并不会传给 ReaderKit。
  @State isShowSetting: boolean = false
  /**
   * 当前页是否已有书签（驱动顶部栏图标实心/空心）
   *
   * ⚠️ 2026-11-04（P3 批 A-4）：它的查库去重键 `bmProbeKey` 已收进 `this.session.bmProbeKey`；
   *   本字段是 `@State`（驱动渲染）⇒ 按本批判据**留在页面**，不搬进 `ReaderSession`。
   */
  @State isBookmarked: boolean = false

  /**
   * 取「当前页首行」文本 —— 存书签用，按用户口径截取**前 10 个字符**。
   *
   * 两个来源，按优先级：
   *  1) `TtsEngine.currentNodeTexts()` —— 正在朗读时现成的。
   *     ⚠️ 必须先确认它属于**本页所在的 spine**（`currentChapter() === r.spine`）。
   *     旧实现漏了这个判断：若用户在朗读 A 章时翻到 B 章存书签，会把 A 章的
   *     节点文本按 B 章的 `startNode` 取出来 ⇒ 张冠李戴。
   *  2) `TtsEngine.previewNodeTexts(...)` —— **旁路**按需读该章正文并建同一套块节点模型。
   *     这是**纯默读**（不开听书）时的唯一路径。旧实现没有它，所以 `bookText`
   *     恒为空、书签第二行只能退回章节名（真机表现为「第二行全是第一章名 preface」）。
   *
   * 两者返回的都是同一套「ReaderKit 块节点」模型，下标 = `pageRange.startNode`。
   */
  private async currentPageFirstLine(): Promise<string> {
    const r = this.session.pageRange
    if (r === null || r.startNode < 0) {
      return ''
    }
    try {
      let nodes = TtsEngine.currentNodeTexts()
      if (nodes === null || TtsEngine.currentChapter() !== r.spine) {
        nodes = await TtsEngine.previewNodeTexts(this.BookHandler ?? null, r.spine)
      }
      if (nodes === null || r.startNode >= nodes.length) {
        return ''
      }
      const line = (nodes[r.startNode] ?? '').replace(new RegExp('\\s{1,}', 'g'), ' ').trim()
      return line.length > 10 ? line.substring(0, 10) : line
    } catch (e) {
      return ''
    }
  }

  // 2026-11-04（P3 批 A-4）：`lastPersistAt`（进度落库 5 秒节流时间戳）已收进
  //   `this.session.lastPersistAt`。
  //
  //   `persistReadProgress()`（原 630-647 行）与 `checkFinished()`（原 662-677 行）
  //   两个**写库函数**的整段（含各自的"为什么放宽读完口径 / 为什么走窄口"注释）已搬到
  //   `common/reader/ReaderSession.ets`，函数体逐字未改（只把 `this.bookData` 改成显式形参 `book`）。
  //   本页只留调用点，**调用位置与顺序原样**（`pageShow` / `onScrollPos` 各一处）。

  // 2026-11-04（P3 批 A-5）：`flushReadProgressThenNotifyShelf()` 已搬到
  //   `common/reader/ReaderSession.ets`（连"缺口 / 为什么必须 await 落库后再广播 /
  //   调用点"三段说明一起搬过去）。**调用点仍在 `aboutToDisappear()` 原行、仍不 await** ——
  //   转场结束不能被落库拖住；"await 后再广播"是那个方法**内部**的顺序。

  /** 待跳转的书签目标（-1 = 无）。来自 `readStatistics` 二级菜单点击书签时的 params。 */
  private bmJumpIndex: number = -1
  private bmJumpNode: number = -1
  private bmJumpDone: boolean = false

  /**
   * 书签回跳（2026-09-21 新增）。
   *
   * 为什么不能直接 `startPlay(spine, domPos)`：书签表里存的是
   * **目录号**（`bookmarks.chapterIndex`）+ **页首块节点号**（`bookmarks.chapterPos`），
   * 而 `startPlay` 要的是**正文号**（spine）。两者的换算全工程只有
   * `getResourceItemByCatalog()`（`ReaderPage3.ets:3221`）一处 —— 复用即可，
   * 不自己猜映射。
   *
   * 跳转本身复用现成的 `requestLocate()`：它自带
   * `startPlay(spine, domPos)` → 超时 → 逐页逼近兜底，是工程内已验证的定位路径。
   * `silent=true`：跳不到不弹 toast 打扰。
   *
   * 只尝试一次（`bmJumpDone`）：失败也不反复跳，避免和用户翻页打架。
   */
  private tryBookmarkJump(): void {
    if (this.bmJumpDone || this.bmJumpIndex < 0 || this.bmJumpNode < 0) {
      return
    }
    this.bmJumpDone = true
    try {
      const item = this.CatalogList.getData(this.bmJumpIndex)
      if (item === undefined || item === null) {
        hilog.warn(0x0000, 'testTag', 'bmJump: catalog %{public}d 不存在', this.bmJumpIndex)
        return
      }
      const spine = this.getResourceItemByCatalog(item).index
      hilog.info(0x0000, 'testTag', 'bmJump: catalog=%{public}d → spine=%{public}d node=%{public}d',
        this.bmJumpIndex, spine, this.bmJumpNode)
      this.requestLocate(spine, this.bmJumpNode, 0, true, true)
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'bmJump failed')
    }
  }

  /** 书签位置：用**当前页起始节点**作为章内位置。   *  说明：`bookmarks.chapterPos` 在原 Android Legado 里是"章内字符偏移"，
   *  但当前阅读页只保证 `pageRange.startNode`（页首块节点号）稳定可比。
   *  自用场景下取"节点号"即可满足"同页判定 + 列表定位"，
   *  且比拿一个不随翻页更新的 `durChapterPos` 正确得多。 */
  // 2026-11-04（P3 批 A-3）：`hasBookmarkInRange()`（区间包含判定 + 只读 `BookmarkPorts.list()`）
  //   已搬到 `common/reader/ReaderProgressIo.ets`（判定口径与理由的注释一并搬过去），
  //   此处只留调用点。

  /** 同步书签图标状态（只在"页范围"变化时查库，避免每次翻页都查） */
  private async syncBookmarkState(): Promise<void> {
    const r = this.session.pageRange
    // ★ 2026-10-31 坐标同源：目录号必须由**页的 spine** 反推。
    //   书签存的是「目录号 + 页的 spine 节点」；切档瞬间 `durChapterIndex` 可能还没跟上，
    //   直接用它会出现"页在 588、书签按 587 查"的错位（日志 bmProbe idx 与 range 不同章）。
    const pageCatalog: number = r !== null ? this.catalogIndexForSpine(r.spine) : -1
    const idx: number = pageCatalog >= 0 ? pageCatalog : (this.bookData.durChapterIndex ?? 0)
    const s: number = r === null ? -1 : r.startNode
    const e: number = r === null ? -1 : r.endNode
    const key = `${this.bookData.bookName}|${idx}|${s}..${e}`
    if (key === this.session.bmProbeKey) {
      return
    }
    this.session.bmProbeKey = key
    if (r === null) {
      this.isBookmarked = false
      return
    }
    this.isBookmarked = await hasBookmarkInRange(this.bookData.bookName, idx, s, e)
  }

  /** 顶部栏书签图标点击：当前页范围内有则全删、无则存（区间模型，跨档同源） */
  private async toggleBookmark(): Promise<void> {
    const name = this.bookData.bookName
    const r = this.session.pageRange
    if (r === null || name === undefined || name === null || name.length === 0) {
      return
    }
    // ★ 与 `syncBookmarkState` 同源：目录号由页的 spine 反推，保证存/查/比同一坐标系
    const pageCatalog: number = this.catalogIndexForSpine(r.spine)
    const idx: number = pageCatalog >= 0 ? pageCatalog : (this.bookData.durChapterIndex ?? 0)
    const rows: BookmarkRow[] = await BookmarkPorts.list()
    const inRange: BookmarkRow[] = rows.filter((b: BookmarkRow): boolean =>
      b.bookName === name && b.chapterIndex === idx
      && b.chapterPos >= r.startNode && b.chapterPos <= r.endNode)
    if (inRange.length > 0) {
      // 同页可能有多条（历史遗留的"多叠"）⇒ 一次清干净
      for (const b of inRange) {
        await BookmarkPorts.removeByTime(b.time)
      }
      this.isBookmarked = false
      this.getUIContext().getPromptAction().showToast({ message: '已移除书签' })
    } else {
      const chapterName = this.CatalogList.getData(idx)?.catalogName ?? ''
      const ok = await BookmarkPorts.add(name, this.bookData.author ?? '', idx, r.startNode, chapterName,
        await this.currentPageFirstLine(), false)
      this.isBookmarked = ok
      this.getUIContext().getPromptAction().showToast({ message: ok ? '已添加书签' : '添加失败' })
    }
    this.session.bmProbeKey = `${name}|${idx}|${r.startNode}..${r.endNode}`  // 状态已知，避免立刻重复查库
    // 书签变动 ⇒ 接续快照必须跟着变（2026-11-09）：否则刚加的书签要等到重进书才可能被带过去
    this.refreshContinueBookmarks()
  }

  // 2026-09-21 精简：`isShowDownload` / `isShowMoreLayout` / `ParagraphSpacing` /
  // `isShowSource` / `isShowPurification` 五个状态已删除（连同顶栏「刷新/下载/更多」
  // 与底栏「换源/净化」两个注释块）。其中 `ParagraphSpacing` 尤其值得一提：
  // 全文件只有声明、**无任何读写点**，且官方 `ReaderSetting`
  // （`@hms.core.readerservice.readerComponent.d.ets`）里**根本没有段间距字段**
  // ⇒ ReaderKit 不具备该能力，留着只会让人以为段距可调。
  @State isShowListen: boolean = false
  @State isShowContentSetting: boolean = false
  @State isLuminanceFollowSystem: boolean = false //亮度跟随系统
  @State isScreenState: boolean = true //屏幕是否常亮（2026-09-27 新用户默认开启）
  /**
   * 2026-11-02 第 26 轮（R5 修复）：**程序化回退开关值时的"消音"标记**。
   *
   * 这两个 Toggle 用的是 `isOn: $$this.xxx`（**双向绑定**）。用户点「取消」时我们要把值写回原值，
   * 而这次**程序化赋值本身会再触发一次 onChange** ⇒ 又弹一次确认框（且文案按新值反向），
   * 真机上表现为「取消」取消不掉、可无限循环（`82/87-R5-after-cancel.jpeg`、`91-R6-t1.json`）。
   * ⇒ 回退前把"要回退到的值"记在这里，下一次 onChange 若等于它就**吞掉并清标记**。
   * 用**值匹配**而不是时间窗，所以不依赖 onChange 是同步还是下一帧触发。
   */
  private lumRollbackTo: boolean | null = null
  private screenRollbackTo: boolean | null = null
  // 朗读（TTS）状态
  @State ttsState: TtsState = 'stopped'
  @State ttsPrefs: TtsPrefs = loadTtsPrefs()
  /**
   * 听书自动切档的「进入前档位」（-1 = 当前没有因听书切过档）。
   *
   * ⚠️ 2026-10-27 听书改造：仿真/横滑档开听书时自动切到「无动画」，
   *    退出听书时按这个值还原。用普通字段（不是 @State）：它只作内部状态，
   *    参与渲染没有意义，反而会因为无谓的重建引入时序问题。
   */
  private listenForcedFrom: number = -1
  @State ttsChapterTitle: string = ''
  @State ttsSegIndex: number = 0
  @State ttsSegTotal: number = 0
  @State ttsSegText: string = ''
  @State ttsSpineIndex: number = 0
  /**
   * 听书面板控制器。
   *
   * ⚠️⚠️ **必须写成"成员初始化器"，不能改成在方法里 `new`** ——
   *   `$xxx` 是**链接语法**，只有"组件构造上下文"（build / @Builder / **成员初始化器**）
   *   才会被编译器转换成 `@Link` 绑定；写在普通方法里它就只是个**未定义的标识符**，
   *   真机崩溃原文（2026-09-22 日志）：
   *     `Reason:ReferenceError`
   *     `Error message:$isShowListen is not defined`
   *     `at builder entry (entry/src/main/ets/pages/view/Reader/ReaderPage3.ets:3282:23)`
   *     （堆栈里是 `OverlayManager::ShowDialog`）
   *   ⇒ 官方示例也是这个写法（`CustomDialogController` 作为成员字段 + `$xxx`）。
   *
   * · 7 个会变的值全部 `$` 绑成 `@Link`。依据：SDK `component/custom_dialog_controller.d.ts:59-60`
   *   对 `builder` 字段的 NOTE 原文：「To listen for data changes in the builder, use the
   *   **@Link or @Consume** decorator; other decorators, such as **@Prop and @ObjectLink,
   *   do not apply**.」⇒ 绑上之后值**一直保持同步**，不存在"构造时快照"的问题。
   * · 因此控制器**只建一次**、反复 `open()`；不要再"每次打开新建"（那样只能传快照）。
   * · `offset` 依赖 `bottomRectHeight`：真机上它进入阅读页时被**冻结**
   *   （日志 `avoidAreaChange(TYPE_NAVIGATION_INDICATOR) skipped: bottomRectHeight frozen`）
   *   ⇒ 构造时读到的值与整个会话一致，写在 options 里是安全的。
   */
  private listenDialog: CustomDialogController = new CustomDialogController({
    builder: ReaderListenDialog({
      isShowListen: $isShowListen,
      prefs: $ttsPrefs,
      ttsState: $ttsState,
      chapterTitle: $ttsChapterTitle,
      segIndex: $ttsSegIndex,
      segTotal: $ttsSegTotal,
      segText: $ttsSegText,
      onStart: (): void => {
        this.ttsStart();
      },
      onSeekChapter: (delta: number): void => {
        this.ttsSeekChapter(delta);
      },
      onBackToReader: (): void => {
        this.backToTtsAnchor();
      },
      onClosed: (): void => {
        // 语义等同改造前 sheet 的 `onDisappear`：任何关闭方式都回跳到当前朗读处
        this.backToTtsAnchor();
      },
      onOpenSleepTimer: (): void => {
        // 定时入口迁入听书面板（2026-10-07 用户设计）：听书=父窗，定时弹窗=子窗
        this.openSleepTimerDialog();
      },
      // 「停止朗读」（2026-10-19）：面板播放行的停止按钮 ⇒ 走页面完整收尾
      // （`exitListening` 会 `TtsEngine.stop('')` + 复位沉浸锚点 + 停定时刷新器）
      onStopListening: (): void => {
        this.exitListening();
      }
    }),
    autoCancel: true,
    // 与底部页签条同一套底部留白：悬浮、不贴底（sheet 没有 offset 字段，永远贴底）
    alignment: DialogAlignment.Bottom,
    offset: { dx: 0, dy: -(this.bottomRectHeight + LISTEN_DIALOG_BOTTOM_GAP) },
    width: '92%',
    cornerRadius: 20,
    customStyle: false,
    // ★ 2026-11-02（用户拍板）：**不设 `systemMaterial`**。
    //   沉浸光感是"系统按整机模式渲染"的材质 ⇒ 「系统暗 + 阅读器亮」以及一镜到底转场
    //   （书架与阅读页同时可见）时必然被带成暗色，用户看到「比暗色还暗、黑底黑字」。
    //   ⇒ 底色改由**内容层**按**阅读器**的亮暗画顶栏同款半透明实底
    //      （`ReaderListenDialog` → `ImmersiveMaterialUtil.READER_PANEL_*`）。
    //   顺带消除官方「避免材质嵌套」的约束：面板内滑条现在可以有自己的效果。
    // ── 弹窗出入场动效（2026-09-23，弹簧为主）────────────────────────────────
    // SDK `component/custom_dialog_controller.d.ts:205/226`：
    //   `openAnimation?: AnimateParam;` / `closeAnimation?: AnimateParam;`
    // ⚠️ 官方 NOTE（同文件 :32-35）原文：「During animation playback, the page **does not respond
    //   to touch, swipe, or click interactions**」⇒ 弹窗动效要"短" ⇒ 用 `SPRING_FAST`（收敛快）。
    openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
  })

  /**
   * 阅读**设置**面板弹窗（2026-09-23 新增，用户真机反馈「设置没有效果，点击就是正常出现」）。
   *
   * ── 与 `listenDialog` 的两点同、两点不同 ────────────────────────────────────
   * 同：
   * · 控制器也是**成员字段**（`$` 只能用在组件构造上下文，写在方法里会 `ReferenceError`，
   *   真机崩溃原文见上面 `listenDialog` 的注释）——本弹窗虽然不传 `$`，但同理更安全。
   * · `openAnimation` / `closeAnimation` 两项与听书**完全一致**
   *   （弹簧；官方 `custom_dialog_controller.d.ts:205/226`）。
   *   ★ 2026-11-02：`systemMaterial` **已从两家一起下线**（见 `listenDialog` 那一段），
   *   底色改由各弹窗内容层按**阅读器**亮暗画顶栏同款显式色。
   * 不同：
   * · 内容不走 `@Link`，而是把**页面自己的 `@Builder ReaderSettingContent()`** 以
   *   `@BuilderParam` 闭包传进去（官方 FAQ `faqs-arkui-826` 原文见
   *   `ReaderSettingDialog.ets` 文件头）⇒ 字号/行距/亮度的实时刷新仍由本页状态驱动。
   * · 高度**不设**：随内容自适应（`custom_dialog_controller.d.ts:126`）。
   *
   * 遮罩：不写 `maskColor` ⇒ 用默认 `0x33000000`（SDK `:158-169`），与目录/听书一致。
   */
  private settingDialog: CustomDialogController = new CustomDialogController({
    builder: ReaderSettingDialog({
      // ⚠️ 必须是箭头函数闭包，不能写 `content: this.ReaderSettingContent`
      //    （官方 FAQ `faqs-arkui-826` 的父子传法示例就是这个形式）。
      content: (): void => {
        this.ReaderSettingContent()
      }
    }),
    autoCancel: true,
    // 与听书/底部页签条同一套底部留白：悬浮、不贴底
    alignment: DialogAlignment.Bottom,
    offset: { dx: 0, dy: -(this.bottomRectHeight + SETTING_DIALOG_BOTTOM_GAP) },
    width: '92%',
    cornerRadius: 20,
    customStyle: false,
    // ★ 2026-11-02：同样**不设 `systemMaterial`**（理由见 `listenDialog` 那一段）。
    //   设置面板的底色由 `ReaderSettingDialog` 的根节点按 `@StorageLink('readerColorMode')`
    //   画顶栏同款半透明实底 ⇒ 跟随**阅读器**日/夜间，而不是整机模式。
    openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    cancel: (): void => {
      // 点遮罩 / 返回手势关掉时，把底栏图标收回"空心设置"
      this.isShowContentSetting = false
    },
  })
  // 朗读段落高亮叠加层（半透明色块 + 下划线；-1 = 不显示）
  @State hlLeft: number = 0
  @State hlTop: number = -1
  @State hlWidth: number = 0
  @State hlHeight: number = 0
  // 标定模式下的标尺（vp）：横向每条对应一个行位，另加左右文本边界
  @State calibLines: number[] = []
  @State calibLabel: string = ''
  @State calibLeft: number = 0
  @State calibWidth: number = 0
  // 标定：本页每个段落"算出"的起始行 y（vp），以及首个段落的节点号（用于打标号）
  @State calibMarks: number[] = []
  @State calibMarkBase: number = 0
  /** 本页各段"算出的行数"文本，如 "20:3 21:2 22:3"（用于跟真机逐段核对） */
  @State calibCounts: string = ''
  // —— 测量通道：把当前页正文按"一段一个 Text"喂给 ArkUI，读它真实的断行结果 ——
  @State measureParas: string[] = []
  private measureCtrls: TextController[] = []
  private measureSeq: number = 0
  /** 测量到的每段每行矩形（px）；下标 = pageRange.startNode + i */
  private measuredParas: MeasuredLine[][] = []
  private measuredKey: string = ''
  /** 每段的首行缩进（fp）；页首若为"半段延续"则为 0（ReaderKit 不给续段加缩进） */
  @State measureIndents: number[] = []
  // —— 自动校准：行高不再靠调，而是"页高 ÷ 实测每页行数" ——
  @State learnedCapacity: number = 0      // 实测每页行数（取满页最大值）
  @State autoLineMul: number = 0          // 由容量反推出的行高系数（0 = 尚未校准）
  private measurePending: string = ''     // 正在测量的失效键（防重入）
  /** 标定模式（开发者）：设置面板里的开关，持久化 */
  @State devMode: boolean = HL_DEV_DEFAULT
  /** 手动翻页后挂起自动跟随（音频继续读，页面留在你翻到的地方） */
  @State followSuspended: boolean = false
  // —— 悬浮条实时前滚 ——
  // 注意：这两个值只被 scrollMiniBar 读取，**不能是 @State**（每个字都变 ⇒ 整页 build 被反复触发，
  // 手势会被拖累）。用普通字段即可。
  private ttsCharInSentence: number = 0
  private ttsSentenceLen: number = 0
  @State miniTextW: number = 0            // 悬浮条文字宽度（vp）
  @State miniViewW: number = 0            // 悬浮条可视宽度（vp）
  private miniScroller: Scroller = new Scroller()
  /** 最近一次"由我们发起"的跳转时刻：用来区分程序翻页 vs 用户手动翻页 */
  private lastNavMs: number = 0
  /**
   * 阅读锚点（2026-10-31 用户方案）：点书签跳转成功后钉住 (spine,node,char)，
   * 在用户主动翻页/滚动之前，切模式一律以它为准 —— 不让自绘层页首（42）把书签节点（44）
   * 顶掉，避免"切一次退一页"的棘轮。
   */
  private anchorSpine: number = -1
  private anchorNode: number = -1
  private anchorChar: number = 0
  private anchorValid: boolean = false

  // 2026-11-05：沉浸听读层（ImmersiveListenLayer 及其全套分页/跟随状态）整体退役 ——
  // `immersiveActive()` 以 `false && …` 恒不可达（2026-10-28 听书统一锁无动画后写死），
  // 层永不渲染，却仍随每次换章整章分页（onChapter → ensureImmersivePages）。
  // 相关 @State（immPageIdx/immManual/immReady/ttsStarting/pendingStartNode/immPages/
  // immSegSerial/lastAudioPos/wasImmersive）一并删除；听书跟随走 autoFollowTts。
  /**
   * 进书时听书已在播 ⇒ 等**第一次 pageShow**再跑「定位到朗读处」。
   * 为什么不能当场跑：`aboutToAppear` 时 ReaderKit 还在 `startPlay()`，`pageRange` 为 null，
   * 定位必然失败（真机日志：`locate: startPlay 未落位，转翻页搜索 (none)`）。
   */
  private pendingTtsRestoreFollow: boolean = false
  /**
   * **首屏是否已排版出来**（2026-10-09）。
   *
   * 背景：真机日志实证，格式/结构异常的书 ReaderKit 解析会走兜底路径，很慢 ——
   *   原文：`10:24:05.459 init: openBook success` → `10:24:05.814 Engine parse epub or txt
   *   content failed!` → `10:24:10.047 pageShow: …`，**中间 4.59 秒页面全黑**。
   *   用户原话：「有一本书，我们进去黑屏，几秒钟之后才出正文」。
   * ⇒ 在第一个 `pageShow` 到来之前显示「正在排版…」，让用户知道是在干活而不是卡死。
   *   `pageShow` 是 ReaderKit 自己"排版完成"的信号（本文件多处注释已引用该语义）。
   */
  /**
   * **本页实际使用的书籍文件路径**（2026-10-09 转译版接线）。
   * 正常书 = `bookData.bookUrl`；格式异常的书 = `BookNormalizer` 产出的转译版路径。
   * **ReaderKit 与 TTS 必须共用它**，否则两边正文不同源、章号错位。
   */
  private effectiveBookPath: string = ''
  @State firstPageReady: boolean = false
  /**
   * **当前页首的块内字符偏移**（2026-12-01 进度重构新增，重构步骤 2）。
   *
   * ── 为什么必须单独有个字段 ──────────────────────────────────────────────────
   * `scrollInitChar` 只在**切档交接**时写（"把位置交给自绘层"），语义是**输入**；
   * 而本字段是**自绘层实时上报回来的"此刻页码首那个字"**，语义是**输出**。
   * 两者混用会导致：切档后再滚动，`scrollInitChar` 不更新 ⇒ 退出时写回的是切档那一刻的 char。
   *
   * ── 谁写它（三个权威更新点，缺一不可）──────────────────────────────────────
   *   ① 分页档 `pageShow`：从引擎 `data.startDomPos` 解析
   *   ② 自绘档 `applySelfDrawnPos`：直接用上报的 `startChar`
   *   ③ 进书初始化：用 `ProgressStore.load()` 出来的 char
   *      ⚠️ 这一条是防「进书一页没翻就退出」把 char 写回 0（真机日志第 3 次进出已实证：
   *         `23:38:20 写 9` → `23:38:22 又写回 3`，即写回了进书初值）。
   *
   * ── 谁读它 ────────────────────────────────────────────────────────────────
   * `currentPosition()` 的自绘分支（`common/reader/ReaderProgressIo.ets`）与
   * `ProgressStore.save()` 落盘 —— 两者都必须拿到真实 char。
   */
  private liveChar: number = 0

  // ══════════════════════════════════════════════════════════════════════════
  // 上下滚动阅读（2026-10-20 新增：阅读方式第三档）
  //
  // 设计要点（三条硬约束，全部来自用户口径）：
  //   ① 复用沉浸听读那套渲染，不另造排版逻辑；
  //   ② 三种方式互切**进度统一** —— 全靠全工程唯一坐标 `(spine, 块节点, 字符)`：
  //      滚动时把「可视首段」写回 `pageRange`，于是书签/TTS 跟随/双端同步/读完判定
  //      /目录跳转全部**零改动**继续工作；
  //   ③ 不能影响原有功能：分页模式下本页所有分支原样保留（见各处 `scrollModeOn()` /
  //      `selfDrawnModeOn()` 守卫）。
  // ⚠️ 2026-10-26：新增第四档「无动画」（`READ_MODE_NONE`），共用 `scrollSeek*` /
  //   `scrollPage*` / `scrollHl*` / `scrollSpine/scrollNode`（语义是"自绘层状态"），
  //   只有「初始位置」分两套序列号（`scrollInit*` / `noAnimInit*`）。
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 阅读方式：0=仿真 1=横滑 2=上下滚动 3=无动画
   * （按书持久化，见 `READ_MODE_KEY_PREFIX`；2026-11-29 起按形态档分键，
   *   见 `readModeStorageKey()` / `readModeSlotExpanded`）
   */
  @State readMode: number = READ_MODE_FLIP_CURL
  /**
   * 当前动画方式存储档位（2026-11-29 形态双记录，用户问题3）：
   * true=展开档（G态/PuraXMax类，无仿真，键后缀 `_x`）；
   * false=标准档（单屏 + M态双屏共用旧键）。切换档位时旧档值原地保留、
   * 新档值载入（`ensureReadModeAvailable`），互不覆盖。
   */
  private readModeSlotExpanded: boolean = false
  /** 滚动视图初始位置（`scrollInitSerial` 变化 = 重新载入窗口） */
  @State scrollInitSpine: number = 0
  @State scrollInitNode: number = 0
  @State scrollInitSerial: number = 0
  /** 滚动视图定位请求（TTS 跟随 / 目录 / 书签都走这里） */
  @State scrollSeekSpine: number = 0
  @State scrollSeekNode: number = 0
  /**
   * 自绘层定位用的**段内字符偏移**（与 scrollSeekNode 组成精确锚点）。
   * ⚠️ 2026-10-27：分页档的页首常是「上一页延续下来的半段」，只给段号时
   *    indexOfNode 只能落到「该段起始页」⇒ 切到无动画后显示的是**上一页**。
   *    带上字符偏移才能落到「包含页首那个字」的页。
   */
  @State scrollSeekChar: number = 0
  /** 自绘层**初始化**时的字符偏移（切档交接用；与 
oAnimInitNode 配套） */
  @State scrollInitChar: number = 0
  @State scrollSeekSerial: number = 0
  /** 翻一屏请求（音量键翻页在滚动模式下的等价动作） */
  @State scrollPageDir: number = 1
  @State scrollPageReq: number = 0
  /** 滚动模式下的朗读高亮（父页从 TtsEngine 算好再传下去） */
  @State scrollHlSpine: number = -1
  @State scrollHlNode: number = -1
  @State scrollHlFrom: number = -1
  @State scrollHlTo: number = -1
  @State scrollHlSerial: number = 0
  // ── 无动画阅读（2026-10-26 新增：阅读方式第四档）────────────────────────────
  // 与滚动层**共用** `scrollSeek* / scrollPage* / scrollHl* / scrollSpine/scrollNode`：
  // 那些字段的语义就是"自绘层当前的位置与请求"，两档不会同时生效，共用不会串。
  // 只有"初始位置"必须分开 —— 两档各自有自己的载入序列号（切换时只递增目标那一档）。
  /** 无动画层初始位置（`noAnimInitSerial` 变化 = 重新载入窗口） */
  @State noAnimInitSpine: number = 0
  @State noAnimInitNode: number = 0
  @State noAnimInitSerial: number = 0

  // 2026-12-01 进度重构（终态）：`scrollPersistAt` 已删除，节流统一由 `ProgressStore` 负责。
  /**
   * ══════════════════════════════════════════════════════════════════════════
   * **运行时唯一位置真理**：`liveSpine` / `liveNode` / `liveChar`
   * ══════════════════════════════════════════════════════════════════════════
   *
   * ── 为什么是这三个字段，而不是以前那一堆 ────────────────────────────────────
   * 重构前，"此刻读到哪儿"有多份表示：
   *   · `scrollSpine/scrollNode`（自绘档）
   *   · `bookData.localBookDurChapterPos`（分页档，ReaderKit 的 `PageDataInfo`）
   *   · `session.pageRange`（当前页范围）
   *   · `ReaderPosMemory`（TTL 缓存，已删）
   * 于是每次取值都要写一个"按模式分支的瀑布"（旧 `currentPosition()` 有 4 层）——
   * 那正是"补丁叠出来的正常"的根源：**同一事实多份表示 ⇒ 必然分叉**。
   *
   * 终态只保留这一份：**不论分页还是自绘，位置都以 `live*` 为准**。
   * 两个模式的差别只体现在"谁负责更新它"：
   *    · 分页档：`pageShow` 回调（引擎排完版给出的真值）
   *    · 自绘档：`applySelfDrawnPos`（自绘层滚动/翻页上报）
   * 其余所有地方（退书、接续上报、切档、进书恢复）**只读这一份**。
   *
   * ── `bookData.localBookDurChapterPos` 现在是什么角色 ────────────────────────
   * 降级为**边界投影**，只有两个用途，运行期不再读它：
   *   ① 入口：Preferences 里旧版本存下的坐标，作为 `ProgressStore.load()` 取不到时的兜底输入；
   *   ② 出口：`mirrorPrefsProgress()` 写 `BookCurrentData_` 时临时投影进去（Q1=A 兼容）。
   * ⇒ 它不再参与任何"当前在哪"的判断，因此也不会再出现"两份表示谁新"的问题。
   *
   * ── 三个字段的语义（全部 0 基）──────────────────────────────────────────────
   *   `liveSpine`：正文号（ReaderKit 的 `resourceIndex` / 自绘层的 spine）
   *   `liveNode` ：块节点号（`domPos` 里的 `2*node+1` 反解出来那个）
   *   `liveChar` ：块内字符偏移（页首那个字；分页档从 `startDomPos` 的 `#char` 解析）
   */
  private liveSpine: number = 0
  private liveNode: number = 0
  /**
   * 「刚从滚动模式切到分页模式时，我们请求落位的那一段」（-1 = 无）。
   *
   * ⚠️ 为什么需要它（2026-10-20 真机日志实证的真实缺陷）：
   *   切回滚动时若取 `pageRange.startNode`，会**每往返一次退一页** —— 日志里
   *   `switchReadMode` / `locate` 交替出现时节点号是 237 → 235 → 233 → 230。
   *   根因：`startPlay(spine, domPos)` 落位时把目标段放在**页尾**
   *   （日志原文 `locate: landed node=237 char=0 at TAIL in spine=1 [235#50..237#36]`），
   *   于是"页首"永远比我们请求的那段更靠前，下一次再拿页首当滚动起点就继续往前退。
   * ⇒ 记住"请求落位的那一段"，切回滚动时**优先用它**（只要当前页仍覆盖它），
   *   往返就变成幂等的：237 → 分页显示含 237 的那页 → 切回滚动仍是 237。
   *   用户若在分页模式里真翻了页，旧节点不再被当前页覆盖 ⇒ 自动回落到页首，语义正确。
   */
  private pagedRestoreSpine: number = -1
  private pagedRestoreNode: number = -1
  /**
   * 解析器是否已就绪（`startPlay()` 里 `BookHandler` 赋值完成）。
   *
   * ⚠️ 为什么必须是 `@State`：`BookHandler` 是普通字段（`startPlay` 异步赋值），
   * 它变化**不会**触发 `build()` 重估。而滚动视图必须等解析器就绪才能读正文 ——
   * 否则它 `aboutToAppear` 时 `handlerProvider()` 还是 null，会立刻渲染出
   * 「这一章没有可显示的正文」的假错误（真机上就是"进书就报没正文"）。
   */
  @State bookHandlerReady: boolean = false
  /**
   * 本书的媒体索引（v1，2026-11-25）：动图 / 音频 / 视频清单，按章分组。
   *
   * 为什么要有：ReaderKit 引擎既不渲染 `<audio>/<video>`（解析阶段就丢弃 —— 真机日志
   * `Statistics[element:22;text:30;textChar:2111;img:0;…]`，且全程**从不索取** mp3/mp4），
   * 也没有任何"本章有没有媒体"的接口 ⇒ 唯一来源是自己扫章节 xhtml（见 `MediaIndex`）。
   *
   * 边界：纯数据层，不参与排版、不进 ReaderKit 的坐标系；换书时在 `startPlay` 里重置。
   */
  /**
   * 当前章的媒体（**只放当前章**，由 `scanChapterMedia()` 按章填充）。
   *
   * ⚠️⚠️ 必须是 `@State`，不能是普通成员（2026-11-26 真机抓到的真 bug）
   *   ArkUI 只对 `@State`/`@Prop` 等**装饰过的**状态变量做脏检查并触发重渲染；
   *   普通成员变量改了界面**不会刷新**。
   *   旧实现写成 `private bookMedia` ⇒ 扫描确实跑成功了（真机日志：
   *   `MediaIndex: ready: spine=4 items=1`），但右下角/顶栏图标**永远不出现**，
   *   因为渲染条件 `bookMedia.length > 0` 虽然为真，界面却没有被要求重画。
   *   之前"偶尔能显示"是因为翻页等操作碰巧触发了整页重建 —— 属于假象。
   */
  @State bookMedia: ChapterMedia[] = []
  /** 已扫描过的章号（`bookMedia` 只放当前章；同章不重复扫） */
  private mediaSpine: number = -1
  // ── 媒体体系 v1 的 UI 状态（2026-11-25）────────────────────────────────────
  // 为什么用"页外 overlay"而不是改 dock/弹窗：ReaderKit 既无元素坐标也无链接点击回调
  // （见 `MediaIndex` 头注释），正文里贴不了播放器；overlay 是唯一不碰排版与坐标的形态。
  // 回退：把 `this.showMediaPanel/showMediaViewer` 恒置 false（或删掉 build 里那两段）即回到改造前。
  @State showMediaPanel: boolean = false
  @State showMediaViewer: boolean = false
  /** 播放器入参（拆成基本类型，避免 @State 持有 class 实例） */
  @State mediaViewerKind: number = 0
  @State mediaViewerLabel: string = ''
  @State mediaViewerUri: string = ''
  @State mediaViewerPath: string = ''
  /**
   * 当前播放的素材在同页清单里的下标（0 基；-1 = 无）。
   * 播放器里左右滑切换用它做环比计算（见 `switchMedia()`）。
   */
  @State mediaViewerIndex: number = -1
  /**
   * 播放器的**进入来源**（2026-11-26 用户要求区分返回目标）。
   *
   * 0 = 从右下角/顶栏图标**直达**（单素材章）⇒ 关闭回书籍；
   * 1 = 从「本章媒体」列表进入 ⇒ 关闭回列表。
   * 用户原话：「如果是从点击图标进入的播放组件则返回到书籍，
   *   如果是从本章资源列表进入的播放组件，则返回本章资源列表」。
   */
  @State mediaOpenFrom: number = 1
  /**
   * 「关闭播放器」请求信号（2026-11-26）。
   *
   * 来源：`Index` 两个 NavDestination 的 `onBackPressed`（用户按返回/侧滑手势）。
   * 播放器是**本页内部的 overlay**，不是 NavDestination，返回事件原本会被
   * NavDestination 默认消费并 pop 掉整本书（用户原话：「返回手势直接关闭该书籍，
   * 而不是关闭播放组件，这个不对」）。
   * ⇒ 由 Index 消费返回并置一个时间戳，这里 `@Watch` 收到后只关播放器、不动书籍。
   * 为什么用时间戳而不是布尔：连点返回要每次都能生效（布尔第二次不变就不触发 @Watch）。
   */
  @StorageLink('MEDIA_VIEWER_CLOSE_REQ') @Watch('onMediaCloseReq') mediaCloseReq: number = 0
  /**
   * 字体就绪代数（2026-10-20 新增）。
   *
   * ArkUI 侧的自定义字体是**异步注册**的（`Font.registerFont` 返回 void、无完成回调，
   * 见 `ReaderFontLib.ensureRegistered` 注释），注册完成前 `.fontFamily(name)`
   * 解析不到该族名 ⇒ 回落系统默认字形。而原生 `Text` 的参数不变就不会自己重排，
   * 所以必须有一个**可观察的量**在"字体真的可用了"之后变一次，逼滚动层重建行。
   *
   * 传给 `ReaderScrollView` 当 `@Prop fontSerial`，并参与 `LazyForEach` 的行键。
   * 只在换字体 / 开书注册完成时 +1，无性能顾虑。
   */
  @State fontSerial: number = 0

  /** 「正在排版…」占位是否已经显示够久（避免快书时闪一下反而更难看） */
  @State showTypesettingHint: boolean = false
  /**
   * **仅预览格式**（`.doc`）门禁（2026-10-19）。
   *
   * 用户拍板：`.doc`（Word 97-2003 二进制）没有官方解析 API、自研成本极高
   * ⇒ 「仅支持预览，在阅读器层面检测到此类文件，关闭所有预览以外的功能」。
   *
   * 实现：`aboutToAppear` 一进来就判 `BookSourceResolver.isPreviewOnly()`，
   * 为真则**直接 return**（不 init ReaderKit、不注册解析器、不开听书/主题/进度），
   * `build()` 只渲染一张说明卡 + 「用系统预览打开」按钮。
   * ⚠️ 不能只在 8 个入口（`AppRouter.push(RouteName.READER)` 共 8 处）分别拦：
   *    入口还会被桌面快捷方式/统计页/详情页复用，漏一个就会进到半初始化状态。
   */
  @State previewOnlyBody: boolean = false
  /** 转换进度文案（PDF/DOCX 首次打开时显示，如「正在准备 PDF… 12/300」） */
  @State prepText: string = ''
  /** 转换失败原因（非空则显示错误卡） */
  @State prepError: string = ''
  // ── PDF 原地放大（2026-10-19 第三版，用户方案）──────────────────────────────
  // 用户原话：「不进入这个单独的渲染页，就在现在的基础上直接进行放大和缩小，但是只有恢复
  // 100% 才能进入下一页 —— 100% 是通往上下页的门槛」。
  //
  // 实现要点：
  //   · 放大 = 给 `ReadPageComponent` 本体加 `.scale()`/`.translate()`（ReaderKit **没有**任何
  //     缩放 API，SDK `readerComponent.d.ets` 全文只有 flipPage/setPageConfig/scaledDensity）；
  //   · 100% 时**不加任何手势层** ⇒ 阅读器自己的「点左右两侧/滑动翻页」原样生效；
  //   · >100% 时盖一层 `monopolizeEvents(true)` 的透明手势层 ⇒ 阅读器的翻页手势收不到
  //     （官方：独占控制生效后"窗口内其他组件上的事件不会响应"），于是"100% 才能翻页"成立；
  //   · 双击 / 双指 / 重置 都在这层里处理，底部显示百分比与「重置」。
  // 2026-11-03（R3 收尾）：PDF 缩放状态字段 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。
  /** updateHighlight 重入保护（防止 requestLocate 的同步回调形成递归 → 爆栈闪退） */
  private inHighlight: boolean = false
  /** 遮罩色块（测量优先；无测量时回落到模型单块） */
  @State hlBands: Band[] = []
  // ---------- 睡眠定时弹窗（2026-09-22 新增，用户设计）------------------------
  // 图标在顶栏「书签」左侧；点击弹出光感弹窗（章节 1-99 / 时:分 + 取消重置确定）。
  // 底层到点暂停能力早已存在且未被改动：`TtsEngine.setSleepTimer/getSleepStopMs` 等。
  @State sleepStatusText: string = ''
  /**
   * 睡眠定时**是否已设定**（2026-09-25 新增）：驱动顶栏闹钟图标的实心/空心
   * （用户要求：「闹钟…正常设定之后，也应该变幻一下」）。
   * 口径与 `sleepStatusText` 一致：`chapters>0 || minutes>0`（回读引擎，不信本地）。
   */
  @State sleepTimerActive: boolean = false
  /** 剩余量刷新定时器句柄（-1 = 未启动） */
  private sleepTicker: number = -1
  /**
   * 应用是否在前台（`EntryAbility.onForeground/onBackground` 写入，2026-10-07 新增）。
   *
   * **用途：给两个 UI 刷新器做功耗门禁**。阅读页是 NavDestination，退后台/熄屏时组件**仍然存活**，
   * 而 `sleepTicker`(5s) / `infoTicker`(1s) 都是 `setInterval` ⇒ 旧实现会在熄屏后台继续唤醒主线程
   * 并改 `@State`（不可见重渲染）。官方低功耗口径要求「低功耗渲染器…**减少唤醒次数**」
   * （documentId `开发指南/Audio_Kit_音频服务/音频播放/低功耗音频播放/power-saving-for-playback`），
   * 故这两个刷新器只在**前台**跑；回前台时 `@Watch` 会立刻重启并补一次刷新。
   */
  @StorageLink('appForeground') @Watch('onAppForegroundChanged') appForeground: boolean = true
  /**
   * 听书入口是否已解锁（2026-09-25 新增，暗号改名解锁方案）。
   * false ⇒ 底栏只有 目录 / 日夜 / 设置 三个按钮（用户需求）；解锁后永久开放。
   * 改变它的唯一入口是「我的 → 改名」命中暗号（`ListenUnlock.tryUnlock`），
   * 通过 AppStorage（`ListenUnlock.STORAGE_KEY`）广播到这里。
   */
  @StorageLink('listenEntryUnlocked') @Watch('onListenUnlockChanged') listenUnlocked: boolean = false

  onListenUnlockChanged(): void {
    // 解锁位变化（2026-09-27 起**只**影响 Edge TTS 可用性与我的-设置引擎开关；
    // 底栏听书按钮已常驻，不再随解锁增减页签）。当前无需额外动作。
  }
  /**
   * 底栏每个图标的**Q弹缩放值**（2026-09-25 二次调优，借用参考工程 `runJellyClick`）。
   * 为什么不用系统内置 ScaleSymbolEffect：`symbolglyph.d.ts` 的 `symbolEffect`
   * 两个重载（:761/:777）都没有时长/曲线参数 ⇒ 内置节奏定死、真机实测太慢；
   * 自驱 `.scale()` 三段式（压下→过冲→回弹）手感跟手（见 `UiMotion.runJellyClick`）。
   */
  // ⚠️ 2026-10-13 拆分：底栏由 4 格变 5 格（目录 / 书签 / 听书 / 日夜 / 设置）
  //    ⇒ 本数组必须同步到 5 个元素，否则点第 5 格时 `s[pos] = v` 会写越界（缩放不弹）。
  @State barScale: number[] = [1, 1, 1, 1, 1]
  /** 顶栏书签图标的 Q弹缩放值（同上） */
  @State bookmarkScale: number = 1
  /** 顶栏防窥眼睛图标的 Q弹缩放值（同上） */
  @State antiPeepScale: number = 1
  /**
   * 阅读防窥（第 2 层）开关（2026-10-08 拆层）：AppStorage `antiPeepDlpOn` 同名键驱动
   * （顶栏眼睛图标用）。绑的是**有效值**（非 VIP 恒 false，且要求系统防窥开关已开）；
   * 用户意图落盘与两层防护全在 `AntiPeep`（utils/AntiPeep.ets）；默认开。
   * ⚠️ 眼睛**只管第 2 层**（用户 2026-10-08 拍板）：第 1 层防截屏/录屏只在设置页开关。
   */
  @StorageLink('antiPeepDlpOn') antiPeepDlpOn: boolean = false
  /**
   * VIP 解锁位（2026-10-07 会员化：防窥为 VIP 特权，眼睛图标按此显示金标 + 门控）。
   * 键与 VipManager.STORAGE_KEY 同源（编译期字面量），进页时由 VipManager.isVip() 灌初值；
   * 在 VIP 弹窗里开通成功后 VipManager.setVip 广播 ⇒ 本页图标即时解锁。
   */
  @StorageLink('vipUnlocked') vipOn: boolean = false
  /*
   * 离线/精简模式对阅读器的影响（2026-10-13 方案 A 改版）。
   *
   * ⚠️ 本页**不再**持有 `offlineOn` 订阅：按方案 A，阅读器内**所有**入口都属于
   *    「阅读增强」（防窥图标 / 字体管理 / 更多材质 / 更多方案 / 保存方案），
   *    全部离线可用 ⇒ 精简模式下照常显示，不再逐处判 `offlineOn`。
   *    统一判据与一键回退点在 `OfflineMode.showReadingEnhancements()`。
   *    真正需要网络的「下载字体」在 `ReaderFontDialog` 内部单独门控。
   */

  // ── 居中下拉书签手势（2026-10-07 用户需求，常量与取证见文件头 BM_PULL_* 段）────
  /** 当前下拉位移（vp）：驱动内容层 `translate` 与顶部提示条 */
  @State bmPullY: number = 0
  /**
   * 上下滚动模式下的**右滑**位移（vp）—— 2026-10-20 新增。
   *
   * 用户口径：「其他的翻页方式下拉会有一个丝滑的存取书签功能……在上下滚动模式下，
   * 把这个下拉手势变成左右滑动手势，依旧能够快速存取书签，操作逻辑正好扭过来」。
   *
   * 为什么滚动模式必须换轴：分页模式的"下拉"是**抢** ReaderKit 的翻页 pan
   * （见文件头 BM_PULL_* 段的两道闸）；而滚动模式里竖向 pan 属于 `List` 滚动，
   * 抢走它等于把滚动功能弄坏。横向 pan 在滚动模式下**没有任何其它用途**
   * （没有左右翻页），所以扭到横轴既安全又顺手。
   * 复用同一套量纲：`BM_PULL_MAX / BM_PULL_TRIGGER / BM_PULL_DAMP`，手感与分页模式一致。
   */
  @State bmPullX: number = 0
  /** 本次手势是否已通过起手门禁（全屏 + 居中起手），false ⇒ 忽略后续 update/end */
  private bmPullArmed: boolean = false

  // ── 阅读器信息窗（2026-10-07 用户设计）────────────────────────────────────
  // 全屏阅读（菜单栏隐藏）时右上角显示 防窥眼睛 + 定时实时信息。用户拍板：
  // ①非全屏不显示（顶栏已有三个图标）；②不可点击，"像和文字一样被渲染的内容"。
  // 实现性质是 ArkUI 玻璃层：不参与仿真翻页卷纸（翻页动画进行中的零点几秒元素原地不动，
  // 纸从其下方经过；无隧穿/丢内容——内容由状态驱动，任何一页都正确）。字色取
  // `readerSetting.fontColor`（与正文同源，自动跟随材质均色/日夜）。
  /** 设置-功能-「阅读器信息窗」开关（2026-10-19：原「其他」组改名「功能」；Preferences，进场读一次） */
  @State infoWinOn: boolean = false
  /**
   * 左右点按互换（2026-11-09 新增，用户需求）：设置-功能-「左右点按互换」，
   * Preferences 全局键 `setReaderTapSwap`，进场读一次（默认关 = 现状）。
   *
   * 生效面（三档）：
   *   · 无动画档：作为 `tapSwap` 传给 `ReaderPageNoAnim`，由它在**触摸分区**处对调回调；
   *   · 仿真 / 横滑档：ReaderKit **没有**任何点击方向配置（SDK `ReaderSetting` 13 字段 /
   *     `ReaderComponentController` 全部方法都没有），只能由本页用父级
   *     `priorityGesture(TapGesture)` 抢在引擎内置点击之前，再调 `flipPage(isNext)`，
   *     见 `onReaderKitTapZone()` / `tapSwapTakeover()`；
   *   · 上下档：点击本来就不翻页（只拉菜单）⇒ 本开关对它无意义。
   * ⚠️ 只改"点击分区"，**不改滑动方向**（左滑=下一页仍是物理语义）。
   * ⚠️ 关 = 手势 `fingers: 9`（不识别）+ 不接管 ⇒ 与改造前逐字节等价（一键回退）。
   */
  @State tapSwapOn: boolean = false
  /** 定时实时信息文案（时间型 = 秒级倒计时；章节型 = 剩余X章；两者可并存） */
  @State infoTimerText: string = ''
  /** 信息窗秒级刷新句柄（-1 = 未启动；功耗门禁见 syncInfoTicker） */
  private infoTicker: number = -1
  /**
   * 信息窗**左侧**的系统时间文案 `HH:mm:ss`（2026-10-13 新增，用户需求：
   * 「打开后右侧会出现书签/定时/防窥的提示，在左侧增加当前的系统时间」）。
   *
   * 为什么自带一个 `HH:mm:ss` 而不复用状态栏：信息窗只在**全屏阅读**（菜单栏隐藏）时显示，
   * 那时系统状态栏已被 `toggleWindowSystemBar([], …)` 隐藏 ⇒ 屏幕上没有别的钟可看。
   * 走本地时区（`Date` 的 `getHours/getMinutes/getSeconds`）。
   */
  @State infoClockText: string = ''
  /**
   * 信息窗时钟前的小图标：白天 = 太阳、夜间 = 月亮（2026-10-13 用户需求）。
   *
   * 判定用**钟点**而非阅读器日夜模式（`readerSetting.nightMode`）：用户要的是"现在几点"
   * 对应的天色，白天看日间主题的书也该是太阳。区间沿用系统「免打扰/夜间」通行的
   * 18:00–06:00 口径（含 18 点起、不含 6 点）。
   * 随 `infoTicker` 每秒复算 ⇒ 跨过 18:00 / 06:00 时图标自动切换，不需要额外监听。
   */
  @State infoClockIsDay: boolean = true
  /**
   * 信息窗左侧**当前电量**（2026-10-19 新增，用户需求：系统时间后面增加电量显示）。
   * -1 = 还没拿到（不渲染）；0~100 = 百分比。数据源见 `common/utils/BatteryStatus.ets`
   * （`BatteryStatus.start()` 订阅 `usual.event.BATTERY_CHANGED` ⇒ 充电插拔/掉电都实时刷新）。
   */
  @State infoBatterySoc: number = -1
  /** 是否在充电（含已充满）⇒ 图标旁再叠一个闪电 */
  @State infoCharging: boolean = false
  /**
   * 阅读页「显示系统状态栏」（2026-10-19 新增，**全局**设置，设置页在
   * 功能组「显示文件拓展名」下面；Preferences 键 `MySetConstants.SET_READER_STATUS_BAR`）。
   *
   * 开启后的行为（用户拍板）：
   *   · 不再隐藏状态栏，而是显示它，并把状态栏底色设成**全透明**（真穿透，
   *     窗口本来就是 `setWindowLayoutFullScreen(true)`）⇒ 状态栏区域露出阅读背景；
   *   · 信息窗**左侧**（系统时间 + 电量）隐藏 —— 否则与状态栏重复；右侧书签/定时/防窥保留；
   *   · 顶部菜单等用 `readerTopInset()` 让位（不能再用 `topRectHeight`，沉浸期它被冻结成 0）。
   */
  @State readerStatusBarOn: boolean = false

  // ── PuraX 外屏「极简阅读」（2026-10-24 新增）────────────────────────────────
  /**
   * 当前是否处于**外屏极简形态**（PuraX 折叠态 1:1 小方屏）。
   *
   * 由 `common/utils/OuterScreen.ets` 统一计算后写进 `AppStorage('outerMinimal')`。
   * 用 `@StorageProp`（而非 `@State`）⇒ **折叠/展开时本页自动重渲染**，
   * 实现官方要求的「开合连续」：内屏看书时合上手机，阅读器就地切成精简版，进度不丢。
   *
   * ⚠️ 本页所有"精简"分支都只看这一个值；内屏 / 手机 / 平板 / 2in1 恒为 false
   *    ⇒ 所有分支不进入，行为与改动前逐字节一致。
   *
   * 精简内容（用户 2026-10-24 原话逐条对应）：
   *   取消：听书模块、上一章/下一章/进度条、顶部栏、设置模块、显示系统状态栏（开关开着也无效）
   *   保留：目录、书签、日间/夜间/自由、信息窗（顶部信息窗 + 底部 3 个 dock 图标）
   */
  @StorageProp(KEY_OUTER_MINIMAL) @Watch('onOuterMinimalChanged') outerMinimal: boolean = false

  /**
   * 外屏形态**切换时**的就地纠正（折叠 / 展开）。
   *
   * ── 为什么必须有它（否则是个真 bug）──────────────────────────────────────
   * `readerStatusBarOn` 只在 `aboutToAppear` 从 Preferences 读**一次**。
   * 内屏开着「显示系统状态栏」时合上手机 ⇒ 那个值仍是 `true`，
   * 而 `aboutToAppear` 里那段 `setTimeout(… LT_ENTER_DUR + 60)` 不会再跑
   * ⇒ **状态栏会留在外屏上**，违反用户口径「就算这个开关开着，对于外屏也无效」。
   * ⇒ 这里在形态切换时重新下发一次系统栏状态（外屏强制关、展开回内屏按设置恢复）。
   *
   * 同时把已经打开的听书/设置面板收起 —— 外屏不提供这两个入口，
   * 若内屏正开着面板就合上手机，面板会悬在外屏上（`@CustomDialog` 不随 dock 消失）。
   *
   * ⚠️ 刻意**不做**的事：
   *   · 不动 `freezeTopRect()` / `syncAbilityColorMode()` —— 那两个在 `aboutToAppear`
   *     的延迟块里已做过，重复调用会把配色重涂一次（工程反复记过的"屏闪"成因）。
   *   · **不停播**听书 —— 与工程「退出阅读页不停播」的既定口径一致。
   */
  onOuterMinimalChanged(): void {
    // ── （2026-11-06 审计调整）这里**不再**记内存位置 ──────────────────────────
    //   原写点取 `bookData.localBookDurChapterPos`：分页档它够新（每页 pageShow 同步
    //   落盘），自绘档它是**节流滞后值** —— 切沿一记反而把位置更新点
    //   （分页 pageShow / applySelfDrawnPos，2026-11-06 起各自同步 remember）
    //   刚写进内存的新快照**顶旧**。到达切沿时内存本来就已是当前位置，
    //   本写点纯属冗余，删除（单一通路：内存只有两个权威写点）。
    // ── 外屏档位（2026-11-06）──────────────────────────────────────────────
    //   进外屏：记下内屏档位（`auto` 恢复用），然后按 `outerReadMode` 下发；
    //   离外屏：恢复内屏档位 —— 保证外屏的临时选择**不会污染**内屏设置。
    if (this.outerMinimal) {
      if (this.normalReadMode < 0) {
        this.normalReadMode = this.readMode
      }
    } else if (this.normalReadMode >= 0) {
      const back: number = this.normalReadMode
      this.normalReadMode = -1
      // 表单驱动（外屏→内屏）⇒ 绕过锚点，原地交接当前位置（2026-11-29）
      this.switchReadMode(back, true)
      // ⚠️ 不再 return：下面还要收尾（收起残留弹窗），否则展开后目录页会浮在书架上
    }
    this.applyOuterReadMode()
    if (this.outerMinimal) {
      // 外屏：强制不显示系统状态栏（与 aboutToAppear 读取处的短路同源）
      this.readerStatusBarOn = false;
      this.applyReaderSystemBar();
      // 收起可能残留的听书面板
      if (this.isShowListen) {
        this.isShowListen = false;
        this.listenDialog?.close();
      }
      // 收起可能残留的设置面板
      if (this.isShowContentSetting) {
        this.isShowContentSetting = false;
        this.settingDialog?.close();
      }
    } else {
      // 展开回内屏：按设置页的落盘值恢复（幂等；用户没开过就还是 false）
      this.readerStatusBarOn =
        PreferencesUtil.getSync(MySetConstants.SET_READER_STATUS_BAR, false) as boolean;
      this.applyReaderSystemBar();
    }
  }

  /**
   * 只重下发「系统栏显隐」（不碰避让冻结、不碰 Ability 配色）。
   *
   * 抽出来的原因：`aboutToAppear` 的延迟块与 `onOuterMinimalChanged()` 都要用，
   * 且语义必须完全一致（否则会出现"折叠后状态栏颜色/显隐与进场时不同"）。
   * 取值依据与注释见 `aboutToAppear` 里那段延迟块。
   */
  private applyReaderSystemBar(): void {
    if (this.readerStatusBarOn) {
      WindowAbility.getInstance().toggleWindowSystemBar(['status'], this.getUIContext().getHostContext());
      WindowAbility.getInstance().setStatusBarTransparent(
        this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    } else {
      WindowAbility.getInstance().toggleWindowSystemBar([], this.getUIContext().getHostContext());
    }
  }

  // ── 信息窗元素子开关（2026-10-19 新增，用户需求：设置页信息窗为主开关 + 5 个元素子项）──
  // 与设置页（`MySetPage` 的 `syncInfoWinChildRows`）同一批 Preferences 键，进场各读一次。
  /** 时间显示：0 = 关，1 = 时:分，2 = 时:分:秒（**默认 1 = 时:分**，用户 2026-10-19 定稿） */
  @State infoWinTimeMode: number = 1
  /** 电量显示：0 = 关，1 = 仅图标，2 = 图标+百分比（**默认 1 = 仅图标**，用户 2026-10-19 定稿） */
  @State infoWinBatteryMode: number = 1
  @State infoWinBookmarkShow: boolean = true
  @State infoWinAntiPeepShow: boolean = true
  @State infoWinTimerShow: boolean = true
  /** 信息窗「全书页码」（2026-10-31，纯估算方案 A）：`当前页 / 全书页数` */
  @State infoWinPageNoShow: boolean = true
  /** 信息窗位置（2026-10-31 用户拍板）：0 = 顶部（默认）/ 1 = 底部 */
  @State infoWinPos: number = 0
  /**
   * 「正文绝对显示区」调试浮层开关（2026-11-05 新增，用户要求）。
   * 设置页「我的-设置-听书引擎（进阶）」里与 Edge TTS 同一组（暗门解锁后可见），
   * Preferences 键 `MySetConstants.SET_READER_TEXT_AREA_DEBUG`，进场读一次。
   * 打开后在本页盖一层 80% 透明的红色矩形 —— 标的是"正文真正可用的矩形"，
   * 几何见 `DebugTextAreaOverlay()` 的注释。
   */
  @State debugTextAreaOn: boolean = false
  /**
   * 主题皮肤层（2026-11-06，P1.4）：开关 + 皮肤包 id，进场读一次（与 debugTextAreaOn 同口径）。
   * 总开关 `MySetConstants.SET_READER_SKIN_ON` **默认关**（一键回退=关开关，默认外观零变化）；
   * 皮肤包 id 在 AppStorage `readerSkinPackId`（SkinStore 持久化，'' = 全默认外观）。
   * 槽位解析 `resolveSkinSlots()` → 渲染 `SkinLayers()`（规范 §5.1 层序 ②③⑤）。
   */
  @State skinOn: boolean = false
  /**
   * 留白带「等比平铺」开关（2026-11-06，A/B 试验，`SET_READER_SKIN_TILE`，默认关）。
   * 关 = 素材整图 `ImageFit.Fill` 拉进带区（现状，纵向压扁 1.7~5.5 倍）；
   * 开 = 按素材原始宽高比（1200:360）横向铺 N 张瓦片再裁切（比例不失真，一屏单元更少）。
   */
  @State skinTile: boolean = false
  /** 解析后的皮肤槽位（null = 该元素无皮肤 ⇒ 零渲染走默认外观；进场解析一次，规范 §4.1 回落链） */
  @State skinBandTop: SkinSlot | null = null
  @State skinBandBottom: SkinSlot | null = null
  @State skinFrame: SkinSlot | null = null
  @State skinInfoBgTop: SkinSlot | null = null
  @State skinInfoBgBottom: SkinSlot | null = null
  /**
   * 信息条**跃显**贴纸槽位（2026-11-07，`reader.infobar.lean`，规范 §3.1）：
   * 不包裹信息窗的趴伏素材（如小恐龙），锚定在底板/行带外缘；与传统可同时开启（无缝拼接）。
   * 位置（上方/下方）由 `skinLeanPos` 决定，素材不翻转。同样受 `infoWinOn` 门禁。
   */
  @State skinInfoLean: SkinSlot | null = null
  /** 跃显趴伏位置（`SET_READER_SKIN_LEAN_POS`）：0 = 信息窗上方（默认） / 1 = 下方；进场读一次 */
  @State skinLeanPos: number = 0
  /**
   * 信息窗·边框配置（2026-11-10 用户拍板，`reader.infobar.border`，规范 §3.1）：
   * code 通道线框（虚线/实线 + 线粗 + 颜色 + 圆角），**配置型元素**（无素材选择）——
   * on=false 不渲染；与传统底板/跃显相互独立可同开。进场读一次（不热切）。
   */
  private skinInfoBorder: SkinElemBorder | null = null
  /** 正文·边框（2026-11-15，与信息窗·边框同款配置；属正文区域，不受 infoWinOn 门禁） */
  private skinTextBorder: SkinElemBorder | null = null
  /** 元素横向位置表（2026-11-10 跃显方形改版配套，`readerSkinElemPosX`：key → 0~100%） */
  private skinPosXMap: Record<string, number> = {}
  /** 元素大小百分比表（2026-11-12 跃显内容归一配套，`readerSkinElemScale`：key → −100~100，0=标准） */
  private skinScaleMap: Record<string, number> = {}
  /**
   * 跃显内容 PixelMap（2026-11-12 内容归一）：透明边已裁（SkinMedia.skinContentPixelMap，
   * 与素材库缩略图同一实现）；异步装载，null = 未就绪 ⇒ 走方形 Cover 回落（与旧口径一致）。
   */
  @State skinLeanPm: image.PixelMap | null = null
  /**
   * 皮肤元素渲染序（2026-11-08 图层排布，resolveSkinSlots 进场排序一次）：
   * 数组序 = Stack 渲染先后（后渲染者在上）。图层号 1~4（1 最顶）+ 同层固定优先序断 tie。
   * 阅读中途不热切 ⇒ 普通字段即可（无 @State 必要）。
   */
  private skinZOrderElems: string[] = []
  /**
   * 元素上下微调表（2026-11-08，resolveSkinSlots 进场读一次）：key → ±50vp，0 = 原位，
   * 正 = 下移。渲染层在几何/避让算完后整体平移渲染 y（skinOffY 消费；不参与避让）。
   */
  private skinOffsetMap: Record<string, number> = {}
  /**
   * 元素增宽/增高表（2026-11-08，resolveSkinSlots 进场读一次）：信息窗·传统 与 阅读区框
   * 专用，对称增减（中心不动），±50vp；skinSizeOf 消费，渲染兜底最小高度 2vp。
   */
  private skinSizeMap: Record<string, SkinElemSize> = {}

  /** 读元素尺寸增量（表缺 = 0/0 原尺寸） */
  private skinSizeOf(key: string): SkinElemSize {
    const v: SkinElemSize | undefined = this.skinSizeMap[key];
    if (v === undefined || v === null) {
      const zero: SkinElemSize = { dw: 0, dh: 0 };
      return zero;
    }
    return v;
  }

  // ── 阅读区框渲染矩形（含增宽/增高 + 上下微调，2026-11-08；对称增减中心不动）──
  private frameRectW(): number {
    return this.debugAreaWidthVp() + 2 * this.skinFrameExtra()
      + this.skinSizeOf(SkinElementKey.TEXT_FRAME).dw;
  }

  private frameRectH(): number {
    const base: number = this.skinFrameBottomY() - (scrollTopInsetVp() - this.skinFrameExtra());
    return Math.max(2, base + this.skinSizeOf(SkinElementKey.TEXT_FRAME).dh);
  }

  private frameRectX(): number {
    return this.debugAreaLeftVp() - this.skinFrameExtra()
      - this.skinSizeOf(SkinElementKey.TEXT_FRAME).dw / 2;
  }

  private frameRectY(): number {
    return scrollTopInsetVp() - this.skinFrameExtra()
      - this.skinSizeOf(SkinElementKey.TEXT_FRAME).dh / 2
      + this.skinOffY(SkinElementKey.TEXT_FRAME);
  }

  // ── 信息窗底板渲染矩形（含增宽/增高 + 上下微调，key 按 infoWinPos 二选一）──
  private infoRectW(key: string): number {
    return this.debugAreaWidthVp() + 2 * this.skinInfoExtra() + this.skinSizeOf(key).dw;
  }

  private infoRectH(key: string): number {
    return Math.max(2, this.infoWinHeightVp() + this.skinSizeOf(key).dh);
  }

  private infoRectX(key: string): number {
    return this.debugAreaLeftVp() - this.skinInfoExtra() - this.skinSizeOf(key).dw / 2;
  }

  private infoRectYTop(key: string): number {
    return this.infoWinPadTopVp() - this.skinSizeOf(key).dh / 2 + this.skinOffY(key);
  }

  private infoRectYBottom(key: string): number {
    return this.skinViewportHeightVp() - this.infoWinPadBottomVp() - this.infoWinHeightVp()
      - this.skinSizeOf(key).dh / 2 + this.skinOffY(key);
  }

  // ── 正文·边框渲染矩形（2026-11-15，与 reader.text.frame 素材框同基准可对齐叠开）──
  // 外扩复用 skinFrameExtra()（frame 槽位的 insetExtraVp，缺省 16）⇒ 线框与素材框严丝合缝。
  private textBorderRectW(): number {
    return this.debugAreaWidthVp() + 2 * this.skinFrameExtra()
      + this.skinSizeOf(SkinElementKey.TEXT_BORDER).dw;
  }

  private textBorderRectH(): number {
    const base: number = this.skinFrameBottomY() - (scrollTopInsetVp() - this.skinFrameExtra());
    return Math.max(2, base + this.skinSizeOf(SkinElementKey.TEXT_BORDER).dh);
  }

  private textBorderRectX(): number {
    return this.debugAreaLeftVp() - this.skinFrameExtra()
      - this.skinSizeOf(SkinElementKey.TEXT_BORDER).dw / 2;
  }

  private textBorderRectY(): number {
    return scrollTopInsetVp() - this.skinFrameExtra()
      - this.skinSizeOf(SkinElementKey.TEXT_BORDER).dh / 2
      + this.skinOffY(SkinElementKey.TEXT_BORDER);
  }

  /** ③.5 正文·边框（2026-11-15，配置型线框，与信息窗·边框同款配方；线框画在素材框之上） */
  @Builder
  SkinTextBorderLayer() {
    if (this.skinTextBorder !== null && this.skinTextBorder.on) {
      Column()
        .width(this.textBorderRectW())
        .height(this.textBorderRectH())
        .border({
          width: this.skinTextBorder.widthVp,
          color: this.skinTextBorder.color,
          style: this.skinTextBorder.style === SKIN_BORDER_STYLE_DASHED
            ? BorderStyle.Dashed : BorderStyle.Solid
        })
        .borderRadius(this.skinTextBorder.radiusVp)
        .position({ x: this.textBorderRectX(), y: this.textBorderRectY() })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
    }
  }
  /** 信息窗与正文间距（vp，0–40，默认 15；顶部/底部共用） */
  @State infoWinGapVp: number = -4
  @State bookPageCur: number = 0
  @State bookPageTotal: number = 0
  /**
   * 弹窗控制器。**每次打开时新建** —— 因为 SDK 明确
   * 「Custom dialog box parameters **do not support dynamic updates**」
   * （`custom_dialog_controller.d.ts:756` 的 NOTE 原文），
   * 预先建一个再改 `initChapters/initMinutes/statusText` 是不会生效的。
   */
  private sleepDialog: CustomDialogController | null = null
  // 标定可微调项（持久化）
  @State calibTopPx: number = HL_DEF_TOP_PX
  @State calibWidthRatio: number = HL_DEF_WIDTH_RATIO
  @State calibLineMul: number = HL_DEF_LINE_MUL
  // 精确定位状态机（ReaderKit 坐标系：spine / 块节点 / 节点内字符）
  // 2026-11-04（P3 批 A-4）：`pageRange` / `locateTarget` / `flipSearch` 三个字段 +
  //   `lastPersistAt` / `bmProbeKey` 两个节流/去重键一律收进 `ReaderSession`（见该文件头表格）。
  //   本页只读写 `this.session.xxx`；**没有任何一处改变读写时机**（原字段全部非 @State）。
  private session: ReaderSession = new ReaderSession();
  private locateTimer: number = -1;
  // ── 应用接续「句内微调」状态（2026-10-24）──────────────────────────────────
  /** 本次进书是否由接续带落点进来（false ⇒ 微调完全跳过） */
  private continueFineTuneArmed: boolean = false;
  /** 是否已完成（或放弃）微调，保证只做一次，避免和用户翻页打架 */
  private continueFineTuned: boolean = false;
  /** 接续目标坐标（ReaderKit 块节点 / 节点内字符） */
  private continueTargetSpine: number = -1;
  private continueTargetNode: number = -1;
  private continueTargetChar: number = 0;
  private lastFollowNode: number = -1;
  /** 定位 toast 去抖（面板关闭同时走"完成按钮 + onDisappear"两条路径时避免重复提示） */
  private lastLocateToastMs: number = 0;
  //书籍解析用数据
  @State bookData: Books = new Books(); //书籍数据
  /**
   * ── Bug B 修复：阅读页自己消费桌面快捷方式意图 ──────────────────────────
   *
   * 旧实现只在 `pages/Index` 上挂 `@Watch('quickAction')`。但当阅读页已经打开时，
   * `Index` 被压在栈底 —— 它再 `pushUrl` 要么被忽略、要么叠出第二个阅读页，
   * 表现就是用户实测的「在快速阅读界面点快速听书 → 没反应，还是阅读界面」（反向同理）。
   *
   * 正确语义：**已经在读这本书了，就别跳转，就地切换模式** ——
   * 收到 `'listen'` ⇒ 开始朗读；收到 `'read'` ⇒ 停止朗读。
   * 首页 `Index.consumeQuickAction()` 检测到当前栈顶是本页时会直接 return，把消费权交给这里。
   */
  @StorageLink('quickAction') @Watch('onQuickActionInReader') quickAction: string = ''

  private onQuickActionInReader(): void {
    const action = this.quickAction;
    if (action !== 'listen' && action !== 'read') {
      return;
    }
    AppStorage.setOrCreate('quickAction', ''); // 先清标记，保证只消费一次
    if (action === 'listen') {
      if (this.ttsState === 'stopped') {
        // 复用与「快速听书」冷启动相同的"等就绪再播"逻辑
        this.autoStartListenWhenReady(0);
      }
    } else {
      if (this.ttsState !== 'stopped') {
        TtsEngine.stop('');
      }
    }
    // 睡眠定时剩余量：进入阅读页即开始刷新（回读引擎真实状态，不依赖本地状态）
    this.startSleepTicker();
  }

  // ── 睡眠定时（2026-09-22 新增，用户设计）────────────────────────────────
  //
  // 用户需求：「单独做个 symbol 式中图标，放在**书签左面**，点击之后是双滚轮选择
  //   （章节 1-99 / 时和分），真的可以实现功能，**到点暂停**…出现一个光感弹窗…
  //   底部是取消、重置和确定」。
  //
  // 底层能力**早已存在且未被改动**：`TtsEngine.setSleepTimer(chapters, minutes)`
  //   —— 语义（`:692-703`）：`chapters` = **再读 N 章**、`minutes` = **再读 N 分钟**，
  //   任一先到即停；两者都传 0 即取消定时。
  //   回读用 `getSleepChaptersReq()` / `getSleepMinutesReq()` / `getSleepStopMs()`。

  /**
   * 打开定时弹窗（2026-10-07 迁入听书面板：**听书=父窗，定时=子窗**）。
   * 父子协调与「更多材质/更多方案」同款：子进父退（先收听书面板），子关父回
   * （`onClosed` 三条按钮路径 + 控制器 `cancel`（点遮罩/返回键）都会走 reopen，
   * 两者在实际操作中互斥）。顺带 `refreshSleepStatus()` 把真实档位带给滚轮。
   */
  private openSleepTimerDialog(): void {
    this.refreshSleepStatus();
    this.listenDialog.close();
    this.sleepDialog = new CustomDialogController({
      builder: SleepTimerDialog({
        initChapters: TtsEngine.getSleepChaptersReq(),
        initMinutes: TtsEngine.getSleepMinutesReq(),
        statusText: this.sleepStatusText,
        onConfirm: (c: number, m: number): void => {
          this.applySleepTimer(c, m);
        },
        onCancel: (): void => {
        },
        onReset: (): void => {
          this.applySleepTimer(0, 0);
        },
        onClosed: (): void => {
          this.reopenListenDialog();
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '92%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `SleepTimerDialog`
      // 弹窗出入场：弹簧令牌（理由见 `listenDialog` 处的注释）
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        // 点遮罩 / 返回键收起 ⇒ 同样"子退父回"
        this.reopenListenDialog();
      }
    });
    DialogHost.openIf(this.sleepDialog);
  }

  /** 子弹窗（定时）关闭后重新拉起父窗（听书面板） */
  private reopenListenDialog(): void {
    DialogHost.openIf(this.listenDialog)
  }

  /** 把选择结果写进引擎（真正实现"到点暂停"），并刷新文案 */
  applySleepTimer(chapters: number, minutes: number): void {
    TtsEngine.setSleepTimer(chapters, minutes);
    this.refreshSleepStatus();
    if (chapters > 0 || minutes > 0) {
      showMessage(`定时已设：${chapters > 0 ? chapters + ' 章' : ''}${chapters > 0 && minutes > 0 ? ' / ' : ''}${minutes > 0 ? minutes + ' 分钟' : ''}`);
    } else {
      showMessage('定时已取消');
    }
  }

  /**
   * 刷新剩余量文案（回读引擎，**不信本地 `@State`**）。
   * 依据：`getSleepStopMs()` 是绝对截止时刻，`getPlayedMs()` 是已播时长。
   */
  refreshSleepStatus(): void {
    const chapters = TtsEngine.getSleepChaptersReq();
    const minutes = TtsEngine.getSleepMinutesReq();
    // 闹钟图标实心/空心与文案同一口径（2026-09-25：回读引擎，不信本地）
    this.sleepTimerActive = chapters > 0 || minutes > 0;
    if (chapters <= 0 && minutes <= 0) {
      this.sleepStatusText = '';
      return;
    }
    const parts: string[] = [];
    if (chapters > 0) {
      parts.push(`${chapters} 章`);
    }
    if (minutes > 0) {
      // sleepStopMs 是**绝对截止时刻**（墙钟，2026-10-07 起）：设定即定格 deadline，
      // 暂停/看书都走表——旧实现存"累计播放档位"却按绝对时刻展示，恒显"剩 0 分钟"。
      const stopMs = TtsEngine.getSleepStopMs();
      if (stopMs > 0) {
        const leftMs = Math.max(0, stopMs - Date.now());
        parts.push(`剩 ${Math.ceil(leftMs / 60000)} 分钟`);
      } else {
        parts.push(`${minutes} 分钟`);
      }
    }
    this.sleepStatusText = parts.join(' · ');
    // 信息窗秒级刷新的启停对账（定时设定/取消/到点都经这里）
    this.syncInfoTicker();
  }

  /** 每秒刷新一次剩余量（仅在已设定时时才有意义）——**仅前台**跑（功耗门禁，见 appForeground 注释） */
  private startSleepTicker(): void {
    if (this.sleepTicker !== -1 || !this.appForeground) {
      return;
    }
    this.sleepTicker = setInterval((): void => {
      this.refreshSleepStatus();
    }, 5000);
  }

  private stopSleepTicker(): void {
    if (this.sleepTicker !== -1) {
      clearInterval(this.sleepTicker);
      this.sleepTicker = -1;
    }
  }

  /**
   * 前/后台切换（`appForeground` 变化）：后台停刷新器、回前台重启并补一次立即刷新。
   * 两个刷新器都要过一遍 `syncInfoTicker()` —— 它的门禁里含 `appForeground`。
   */
  private onAppForegroundChanged(): void {
    // ★ 2026-10-13 阅读时长：前台才计时。切后台立刻结算并停表、回前台重新起表
    //   （否则熄屏/放后台的时间会被算成"阅读时长"，那是假数据）。
    ReadTimeRecorder.get().onForegroundChange(this.appForeground)
    if (this.appForeground) {
      this.refreshSleepStatus(); // 后台期间没刷，回前台先补一次真实剩余量
      this.startSleepTicker();
    } else {
      this.stopSleepTicker();
      // ★ 2026-12-01 进度重构（步骤 4）：**进后台强制落盘一次**。
      //   进程可能随后被系统回收（`onBackground` 之后不一定有 `onDestroy` 的机会），
      //   而 `save()` 有 1200ms 节流 ⇒ 不补这一笔，最后一段必丢。
      //   ⚠️ 这里**不做**位置计算：位置由 `pageShow`/`applySelfDrawnPos` 持续写入内存，
      //     本方法只负责"把内存里已有的那笔刷到磁盘"（单一职责，不引入第二套取值逻辑）。
      try {
        ProgressStore.flush(this.bookData.bookName);
        hilog.info(0x0000, 'testTag', 'progress flushed on background: book=%{public}s',
          this.bookData.bookName);
      } catch (e) {
        // 兜底失败不得影响前后台切换
      }
    }
    this.syncInfoTicker();
  }

  // ── 阅读器信息窗（2026-10-07）：定时实时信息（秒级）────────────────────────

  /** 组装信息窗的定时文案：时间型 = **墙钟独立倒计时**（时分秒，暂停/看书都走秒）；
   *  章节型 = 剩余X章；两者可并存。sleepStopMs 自 2026-10-07 起为绝对截止时刻。 */
  private computeInfoTimerText(): string {
    const parts: string[] = [];
    const chapters = TtsEngine.getSleepChaptersReq();
    if (chapters > 0) {
      // D4 修正（2026-10-07）：剩余章数**必须与引擎判定同源**。
      // 引擎在 `run()` 章界用「朗读的 spine」判定（`TtsEngine.ets` 的 `sleepStopChapter` 检查），
      // 旧实现在这里用的是**阅读器的当前章** `bookData.durChapterIndex` ⇒ 用户一边听一边翻到
      // 别的章看书时，信息窗的"剩X章"会与真实停止点漂开。面板侧早就是引擎口径
      // （`TtsControlPanel.syncSleepFromEngine` 用 `TtsEngine.currentChapter()`），此处对齐。
      const left = Math.max(0, TtsEngine.getSleepStopChapter() - TtsEngine.currentChapter());
      parts.push(`剩${left}章`);
    }
    const minutes = TtsEngine.getSleepMinutesReq();
    if (minutes > 0 && TtsEngine.getSleepStopMs() > 0) {
      const leftS = Math.max(0, Math.round((TtsEngine.getSleepStopMs() - Date.now()) / 1000));
      const h = Math.floor(leftS / 3600);
      const m = Math.floor((leftS % 3600) / 60);
      const s = leftS % 60;
      const pad2 = (n: number): string => (n < 10 ? '0' + n : '' + n);
      parts.push(`${pad2(h)}:${pad2(m)}:${pad2(s)}`);
    }
    return parts.join(' · ');
  }

  /**
   * 系统时间文案 `HH:mm:ss`（本地时区，2026-10-13 新增）。
   * 用 `Date` 的 `getHours/getMinutes/getSeconds`：都是**本地时间**取值（非 UTC），
   * 与系统状态栏同一时区口径；`padStart`/`pad2` 补齐两位数。
   */
  private computeInfoClockText(): string {
    // 2026-10-19：按「时间显示」三档出文案（0 = 关 ⇒ 空串，调用处 `length > 0` 兜住不渲染）
    if (this.infoWinTimeMode <= 0) {
      return '';
    }
    const d = new Date();
    const pad2 = (n: number): string => (n < 10 ? '0' + n : '' + n);
    if (this.infoWinTimeMode === 1) {
      return `${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
    }
    return `${pad2(d.getHours())}:${pad2(d.getMinutes())}:${pad2(d.getSeconds())}`;
  }

  /**
   * 时钟图标判定：6:00–18:00 为白天（太阳），其余为夜间（月亮）。
   * 边界取「含 6 点、不含 18 点」⇒ `h >= 6 && h < 18`。
   */
  private computeInfoClockIsDay(): boolean {
    const h = new Date().getHours();
    return h >= 6 && h < 18;
  }

  /**
   * 信息窗时钟的 symbol 图标资源。
   * ⚠️ 符号名必须来自真源 `sysResource.js`（symbol 段从第 3372 行起，勿查 hms 侧 11KB 索引）：
   *    `sun: 125832513`、`moon_fill: 125831541` —— 两个都已在该表内实测存在。
   */
  private infoClockIcon(): Resource {
    return this.infoClockIsDay ? $r('sys.symbol.sun') : $r('sys.symbol.moon_fill');
  }

  /**
   * 信息窗电量的图标资源（2026-10-19 新增，2026-10-19 二次修正）。
   *
   * ⚠️ 符号名来自真源 `sdk/default/openharmony/ets/build-tools/ets-loader/sysResource.js`
   *    （该表内 `battery_*` 共 **51** 个符号）：
   *    `battery_5/10/15/20/30/40/50/60/70/80/90/95/100percent` 共 13 档（本方法按"向下取档"）。
   *
   * ★ 用户实测修正（2026-10-19）：「充电之后出现了两个点亮图标，之前的固定显示没丢，
   *   又出现了一个新的充电图标」⇒ 现在**充电就整体替换成充电图标**（不再叠在电量图标旁边），
   *   并且尺寸与其它图标一致（见 `INFO_ICON_SIZE`）。
   *   〜 备用候选（万一 `battery_bolt_fill` 在真机上不是"电池+闪电"的形状）：
   *     `battery_bolt_2_fill` / `battery_bolt_3_fill` / `battery_bolt`。
   */
  private infoBatteryIcon(): Resource {
    if (this.infoCharging) {
      // 充电中（含已充满）：只显示这一个图标（替代电量档位图标）
      return $r('sys.symbol.battery_bolt_fill')
    }
    const s: number = this.infoBatterySoc;
    if (s >= 100) { return $r('sys.symbol.battery_100percent') }
    if (s >= 95) { return $r('sys.symbol.battery_95percent') }
    if (s >= 90) { return $r('sys.symbol.battery_90percent') }
    if (s >= 80) { return $r('sys.symbol.battery_80percent') }
    if (s >= 70) { return $r('sys.symbol.battery_70percent') }
    if (s >= 60) { return $r('sys.symbol.battery_60percent') }
    if (s >= 50) { return $r('sys.symbol.battery_50percent') }
    if (s >= 40) { return $r('sys.symbol.battery_40percent') }
    if (s >= 30) { return $r('sys.symbol.battery_30percent') }
    if (s >= 20) { return $r('sys.symbol.battery_20percent') }
    if (s >= 15) { return $r('sys.symbol.battery_15percent') }
    if (s >= 10) { return $r('sys.symbol.battery_10percent') }
    return $r('sys.symbol.battery_5percent')
  }

  /**
   * 电量文本：百分比（用户要求"支持百分比以及充电状态的显示"）。
   * ⚠️ 本工程已知坑：字符串模板里不要拼 `%` 之外的东西，`Text('${n}%')` 是安全的。
   */
  private infoBatteryText(): string {
    return `${this.infoBatterySoc}%`;
  }

  /**
   * ══════════════════════════════════════════════════════════════════════════
   * 「正文绝对显示区」调试浮层（2026-11-05 新增，用户要求）
   * ══════════════════════════════════════════════════════════════════════════
   * 开关：我的-设置 →「听书引擎（进阶）」组（暗门解锁后可见）→「显示正文绝对显示区（调试）」，
   *       落盘键 `MySetConstants.SET_READER_TEXT_AREA_DEBUG`，本页进场读一次。
   * 视觉：80% 透明红（`#33FF0000` = alpha 0x33；想更红改 33 → 66/99）+ 1vp 实线边。
   *
   * ── 标的是什么（用户定义的"绝对显示区域"）
   *   · 上边 = **首行的上限** = `scrollTopInsetVp()`（= 引擎上留白 88vp）
   *   · 下边 = **尾行的下限** = 屏高 − `scrollBottomInsetVp()`（= 引擎下留白 62vp）
   *   · 左/右 = `textAreaLeftVp()` … `+ textAreaWidthVp()`（文本宽 = viewPortWidth × calibWidthRatio）
   *   依据（`ReaderCalibMath.ets:342-345` 原文）：
   *     「上留白 88vp（RK 首行墨迹 100.1vp − 行内墨迹偏移 ≈12vp）」
   *     「下留白 62vp（把自绘末行推到 RK 的 766vp）」
   *
   * ── 为什么**一套矩形**能覆盖四种翻页方式（自绘 / ReaderKit 都算）
   *   · ReaderKit（仿真 / 横滑）与两个自绘层（上下 / 无动画）**共用同一组 inset**：
   *     本页 build() 里 `ReadPageComponent` 的页面配置与
   *     `ReaderScrollView` / `ReaderPageNoAnim` 的 `topInsetVp` / `bottomInsetVp` /
   *     `sideInsetVp` 全部来自上面那几个函数；
   *   · 三层还共用同一个放大系数与基准点：`.scale({ x: READER_ZOOM, y: READER_ZOOM,
   *     centerX: '50%', centerY: 0 })`（ReaderPage3.ets:7851 / 7937 / 8030）
   *     ⇒ 本浮层也用**同一个** `.scale()`，缩放后自然同步，不会跑偏。
   *
   * ── 信息窗在上/在下、开/关，为什么矩形不变
   *   2026-11-01 换轨后的模型：信息条落在引擎**内建页眉/页脚留白**里，不再驱动正文位移
   *   （官方 FAQ `faqs-reader-3`：「ReadPageComponent 顶部和底部预留了页眉页脚」）。
   *   ⇒ 四种组合（上/下 × 开/关）矩形相同。若你在某一组合下看到正文压出矩形，
   *     那就是该组合相对模型的**真实偏差** —— 正是这层浮层要暴露的东西。
   *
   * ⚠️ 不拦截触摸（`HitTestMode.None`），翻页/点按照常；
   *    放在三层正文之后、「正在排版…」占位之前 ⇒ 只盖正文，不盖菜单与弹窗。
   */
  @Builder
  DebugTextAreaOverlay() {
    Column()
      .width(this.debugAreaWidthVp())
      .height(this.debugAreaHeightVp())
      // 80% 透明 = 20% 不透明红；alpha 十六进制 33
      .backgroundColor('#33FF0000')
      .border({ width: 1, color: 'rgba(255,0,0,0.85)' })
      .position({ x: this.debugAreaLeftVp(), y: scrollTopInsetVp() })
      .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
      .hitTestBehavior(HitTestMode.None)
  }

  /** 浮层左边（vp）—— 与三层共用的同一个函数 */
  private debugAreaLeftVp(): number {
    return textAreaLeftVp(this.projectSetting(), this.windowWidth, this.calibWidthRatio);
  }

  /** 浮层宽度（vp）—— 文本宽（与各层分页/断行用的宽度同源） */
  private debugAreaWidthVp(): number {
    return this.textAreaWidthVp();
  }

  /**
   * 浮层高度（vp）= 屏高 − 上留白 − 下留白。
   * 屏高取 `viewPortHeight`（px，与阅读器引擎同一份视口），换 vp 用 `densityVp()`。
   */
  private debugAreaHeightVp(): number {
    const vhPx: number = this.settingState.viewPortHeight > 0
      ? this.settingState.viewPortHeight : this.windowHeight;
    const vhVp: number = vhPx / densityVp();
    return Math.max(0, vhVp - scrollTopInsetVp() - scrollBottomInsetVp());
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 主题皮肤层（2026-11-06，P1.4/P1.5；规范 docs/主题皮肤系统-设计规范与交接 §5.1）
  // ══════════════════════════════════════════════════════════════════════════
  // 槽位：与 DebugTextAreaOverlay 同一处（三层正文之上、信息窗/菜单之下）：
  //   · 留白带 = 带区按定义无正文 ⇒ 画在正文之上安全；
  //   · 阅读区框 = 1vp 边线落在留白带里（冗余 ≥15.1vp 实测偏差）；
  //   · 信息窗底板画在本槽位（信息窗内容在 build 里更靠后 ⇒ 自然垫在内容之下）。
  // 几何：只调既有函数（debugArea*/scrollTopInsetVp/scrollBottomInsetVp/infoWinRowPadding/
  //   infoWinHeightVp/densityVp），零抄常量（§5.8）。
  // 回退：`SET_READER_SKIN_ON` 关（默认）⇒ skinOn=false ⇒ 零渲染。
  // ⚠️ reader.text.fill 本期不渲染：它必须垫在正文之下（规范 §5.2 方案 A），RK 档由 themeColor 承担。

  /**
   * 是否「VIP 弹窗 → 预览效果」的固定排布预览（2026-11-15 引入，2026-11-16 提成单一通路）。
   *
   * 双重判定（缺一不可）：AppStorage 标志 **+ 书名匹配** —— 标志残留（预览中崩溃/杀进程）
   * 不会污染任何真实书籍；面板预览（`openSkinPreviewBook(fixedLayout=false)`）会主动清标志。
   * ⚠️ 消费点共 3 处：进场 `skinOn` 强制开、`infoWinPos` 强制顶部、`resolveSkinSlots` 换数据源。
   *    别再各写一份内联判定（上一版就是内联两份，改预览口径得改两处，容易漏）。
   */
  private isSkinPreviewMode(): boolean {
    if (AppStorage.get<boolean>(SKIN_PREVIEW_MODE_KEY) !== true) {
      return false;
    }
    if (this.bookData === undefined || this.bookData === null) {
      return false;
    }
    // 判据一：书名（2026-11-15 起的老口径）
    if (this.bookData.bookName === SKIN_PREVIEW_BOOK_NAME) {
      return true;
    }
    // 判据二（2026-11-16 加）：**书路径落在预览沙箱目录**。
    // 为什么加：示例书 2026-11-16 从 txt 换成运行时生成的 EPUB 后，ReaderKit 会给书本
    // 重算一个显示名（书名不再是写死的 `皮肤预览·示例书`）⇒ 只按书名判会**判不中**
    // ⇒ 预览被当成普通书：皮肤整层不渲染、强制排布也失效（真机实测：预览页只剩纯文字）。
    // 路径判据不受书名改写影响，且目录名专属预览（`filesDir/skin_preview/`）。
    const url: string = this.bookData.bookUrl ?? '';
    return url.indexOf('/' + SKIN_PREVIEW_DIR + '/') >= 0;
  }

  /** 皮肤槽位解析（进场一次；v2 按元素模型：每元素独立选择，深浅档按 NightMode 取变体） */
  private resolveSkinSlots(): void {
    this.skinBandTop = null;
    this.skinBandBottom = null;
    this.skinFrame = null;
    this.skinTextBorder = null;
    this.skinInfoBgTop = null;
    this.skinInfoBgBottom = null;
    this.skinInfoLean = null;
    this.skinInfoBorder = null;
    // VIP 预览模式判定（2026-11-15）：标志 + **书名匹配** 双重判定 —— 标志残留（预览中
    // 崩溃）不会污染任何真实书籍；面板预览（fixedLayout=false）会主动清标志。
    // ⚠️ 2026-11-16：判定**提前到总开关门禁之前**。原来先 `if (!this.skinOn) return;`，
    //    而「阅读皮肤」总开关默认关、非 VIP 用户又进不了面板去打开它 ⇒ 拉新预览对真正的
    //    目标用户（非 VIP）渲染出来是**全空白**（预览包一个槽位都没解析）。预览是自带的
    //    演示，必须无视用户自己的开关状态。
    const skinPreviewMode: boolean = this.isSkinPreviewMode();
    if (!this.skinOn && !skinPreviewMode) {
      return;
    }
    const dark: boolean = NightMode.isDarkSurface();
    // 正文·边框（2026-11-15）：配置型，属正文区域 —— 只受总开关门禁，不受 infoWinOn。
    // 2026-11-16：预览模式读预览固定读数（配置型元素不在皮肤包里，只能单独给）。
    this.skinTextBorder = skinPreviewMode
      ? SkinStore.previewBorderFor(SkinElementKey.TEXT_BORDER)
      : SkinStore.elemBorder(SkinElementKey.TEXT_BORDER);
    this.skinBandTop = this.skinSlotOf(SkinElementKey.BAND_TOP, dark, skinPreviewMode);
    this.skinBandBottom = this.skinSlotOf(SkinElementKey.BAND_BOTTOM, dark, skinPreviewMode);
    this.skinFrame = this.skinSlotOf(SkinElementKey.TEXT_FRAME, dark, skinPreviewMode);
    // 信息窗一个选择写 top+bottom 两个键（面板侧镜像），跃显单键，这里分别读。
    // ⚠️ 2026-11-07 门禁（单一通路， SkinLayers 不再重复判）：设置里关闭了「阅读器信息窗」
    //    （SET_INFO_WIN，本文件 aboutToAppear 读进 infoWinOn）⇒ 传统底板与跃显**一律不渲染**。
    //    旧写法只判 infoWinPos —— 关态下底板孤零零画在留白带里（padTop≈50.7vp < 带底 84vp），
    //    而留白带避让只认 infoWinOn ⇒ 两者交叠（用户实测反馈）。
    //    关态修复后语义：设置关 = 信息窗整体不存在（底板+跃显+内容都不画），主题面板侧
    //    同步禁用信息窗组（ReaderSkinPanel，@StorageProp 订阅总线），这里是渲染层的硬保证。
    //    2026-11-16：预览模式无视该开关（同总开关的道理，预览要自带完整效果）。
    if (this.infoWinOn || skinPreviewMode) {
      this.skinInfoBgTop = this.skinSlotOf(SkinElementKey.INFOBAR_BG_TOP, dark, skinPreviewMode);
      this.skinInfoBgBottom = this.skinSlotOf(SkinElementKey.INFOBAR_BG_BOTTOM, dark, skinPreviewMode);
      this.skinInfoLean = this.skinSlotOf(SkinElementKey.INFOBAR_LEAN, dark, skinPreviewMode);
      // 信息窗·边框（2026-11-10）：配置型元素，读整份配置（on=false ⇒ 渲染层跳过）；
      // 与传统/跃显同受 infoWinOn 门禁（设置关 = 信息窗整体不存在）。
      // 2026-11-16：预览模式读预览固定读数。
      this.skinInfoBorder = skinPreviewMode
        ? SkinStore.previewBorderFor(SkinElementKey.INFOBAR_BORDER)
        : SkinStore.elemBorder(SkinElementKey.INFOBAR_BORDER);
    }
    // 图层排布（2026-11-08 拍板；2026-11-10 增边框共六元素）：进场按图层号+同层优先序
    // 排好渲染序（SkinLayers 消费）
    this.skinZOrderElems = this.computeSkinZOrder();
    // 上下微调（2026-11-08）：进场读一次偏移表（skinOffY 消费，0 = 原位）
    this.skinOffsetMap = SkinStore.elemOffsetYMap();
    // 增宽/增高（2026-11-08）：进场读一次尺寸表（skinSizeOf 消费，信息窗/框专用）
    this.skinSizeMap = SkinStore.elemSizeMap();
    // 横向位置（2026-11-10 跃显方形改版）：进场读一次表（skinLeanPosX 消费，0~100%）
    this.skinPosXMap = SkinStore.elemPosXMap();
    // 大小百分比（2026-11-12 跃显内容归一）：进场读一次表（skinLeanScalePct 消费，−100~100）
    this.skinScaleMap = SkinStore.elemScaleMap();
    // 预览固定参数覆盖（2026-11-16）：把开发机的读数盖到用户三表之上（只改本次进场的
    // 内存副本，**不写回** Preferences）—— 横向 85% / 大小标准 / 竖向 +16vp / 趴在上方。
    if (skinPreviewMode) {
      this.skinLeanPos = SkinStore.PREVIEW_LEAN_POS;
      this.skinPosXMap[SkinElementKey.INFOBAR_LEAN] = SkinStore.PREVIEW_LEAN_POS_X;
      this.skinScaleMap[SkinElementKey.INFOBAR_LEAN] = SkinStore.PREVIEW_LEAN_SCALE;
      this.skinOffsetMap[SkinElementKey.INFOBAR_LEAN] = SkinStore.PREVIEW_LEAN_OFF_Y;
    }
    // 跃显内容 PixelMap 异步装载（透明边裁掉 → 内容最长边归一，见 skinLeanRenderW/H）
    this.loadLeanContent();
  }

  /**
   * 皮肤槽位数据源（2026-11-15 VIP 预览）：预览模式 ⇒ 用内置预览包（SkinStore.PREVIEW_PACK_ID，
   * **不写用户选择表**，退出零恢复、崩溃零残留）；预览包没有的 key（如跃显）回落用户选择表。
   */
  private skinSlotOf(key: string, dark: boolean, previewMode: boolean): SkinSlot | null {
    if (previewMode) {
      const s: SkinSlot | null = SkinStore.previewSlotFor(key, dark);
      if (s !== null) {
        return s;
      }
    }
    return SkinStore.selToSlot(SkinStore.elemSel(key), dark);
  }

  /** 装载跃显内容 PixelMap（file:// 自定义素材；预制包 rawfile 走方形 Cover 回落，留 null） */
  private loadLeanContent(): void {
    const p: string = this.skinInfoLean?.resolvedPath ?? '';
    if (!p.startsWith('file://')) {
      this.skinLeanPm = null;
      return;
    }
    skinContentPixelMap(p, 256).then((pm: image.PixelMap): void => {
      this.skinLeanPm = pm;
    }).catch((_e: Object): void => {
      this.skinLeanPm = null;
    });
  }

  /** 阅读区框的四周冗余（vp）：槽位给了用槽位，否则取规范默认 16（≥15.1 实测偏差 + 余量） */
  private skinFrameExtra(): number {
    return this.skinFrame?.insetExtraVp ?? SKIN_FRAME_INSET_EXTRA_VP_DEFAULT;
  }

  /**
   * 阅读区框的下缘 y（vp，2026-11-06 用户反馈修正）。
   * 默认 = 模型底边（屏高−62vp）+ 冗余；**信息条在底部且正在显示时**边框让路——
   * 下缘上抬到信息条上缘 −4vp，不许边框压到信息条（「信息条下移迁就边框」是被否决的方向）。
   * 信息条上缘 = 屏高 − infoWinRowPadding().bottom − infoWinHeightVp()（与底板同一套函数）。
   *
   * ⚠️ 2026-11-06 修：避让条件必须 `infoWinOn && infoWinPos === 1`。
   *    `infoWinPos` 只是"位置偏好"（Preferences 里的上/下），**信息窗关掉时它仍然有值**；
   *    旧写法只判位置 ⇒ 关态也白让出空间（框下缘凭空虚抬 ~12vp）。
   * ⚠️ 2026-11-08 修：底板纵向外扩作废（用户实测否决，规范 §3.1）——框让路边界
   *    回到行带上缘（纵向无外扩）；左右仍与框对齐（skinInfoExtra 口径）。
   */
  private skinFrameBottomY(): number {
    let bottom: number = this.skinViewportHeightVp() - scrollBottomInsetVp() + this.skinFrameExtra();
    if (this.infoWinOn && this.infoWinPos === 1) {
      const infoTop: number = this.skinViewportHeightVp() - this.infoWinPadBottomVp()
        - this.infoWinHeightVp();
      bottom = Math.min(bottom, infoTop - 4);
    }
    return Math.max(bottom, scrollTopInsetVp());
  }

  // ═══ 留白带动态安全区（2026-11-06 用户反馈：留白要避让信息窗与绝对显示区域）═══
  // 规则：顶带 = [0, min(正文区顶, 信息条上缘) − 4]；底带 = [max(正文区底, 信息条下缘) + 4, 屏底]。
  // 边框存在时以其外缘（含 insetExtra）为界；可用高度 < 12vp ⇒ 不渲染（不留一条缝）。
  // ⚠️ 2026-11-06 修：三处避让都必须 `infoWinOn &&`（关态不该让位，否则顶带被砍到 8vp ⇒ 整条不渲染、
  //    底带少 ~18vp、框下缘虚抬）。证据：`infoWinOn` 与 `infoWinPos` 是两个独立状态。
  // ⚠️ 2026-11-08 修：底板纵向外扩作废（用户实测否决，规范 §3.1）⇒ 底板纵向回到 18vp 行带，
  //    避让边界回到行带缘；带区与框/底板的 z 序关系另由图层排布开关（SKIN_TIE_ORDER）兜底。

  /** 顶带可用高度（vp）；0 = 不渲染 */
  private bandTopH(): number {
    let bottomBound: number = scrollTopInsetVp();
    if (this.skinFrame !== null) {
      bottomBound = Math.min(bottomBound, scrollTopInsetVp() - this.skinFrameExtra());
    }
    if (this.infoWinOn && this.infoWinPos === 0) {
      bottomBound = Math.min(bottomBound, this.infoWinPadTopVp());
    }
    bottomBound -= 4;
    return bottomBound < 12 ? 0 : bottomBound;
  }

  /** 底带上缘 y（vp） */
  private bandBottomY(): number {
    let topBound: number = this.skinViewportHeightVp() - scrollBottomInsetVp();
    if (this.skinFrame !== null) {
      topBound = Math.max(topBound, this.skinFrameBottomY());
    }
    if (this.infoWinOn && this.infoWinPos === 1) {
      topBound = Math.max(topBound, this.skinViewportHeightVp() - this.infoWinPadBottomVp());
    }
    return topBound + 4;
  }

  /** 底带可用高度（vp）；< 12 ⇒ 不渲染 */
  private bandBottomH(): number {
    return this.skinViewportHeightVp() - this.bandBottomY();
  }

  /** 视口高（vp，与 debugAreaHeightVp 同一份真源） */
  private skinViewportHeightVp(): number {
    const vhPx: number = this.settingState.viewPortHeight > 0
      ? this.settingState.viewPortHeight : this.windowHeight;
    return vhPx / densityVp();
  }

  /** 信息窗 padding 数值化（Padding 字段是 Length|undefined，算术前必须收敛成 number） */
  private infoWinPadTopVp(): number {
    const v: Length | undefined = this.infoWinRowPadding().top;
    return typeof v === 'number' ? v : 0;
  }

  private infoWinPadBottomVp(): number {
    const v: Length | undefined = this.infoWinRowPadding().bottom;
    return typeof v === 'number' ? v : 0;
  }

  /**
   * 信息条底板的**左右**外扩（vp，2026-11-08 修订，规范 §2.3/§3.1）：
   * 生效槽位（按 infoWinPos 二选一）给了 insetExtraVp 用槽位，否则取默认 16（与阅读区框同值）
   * ⇒ 左右与阅读区框素材严格对齐（全局统一体）。**纵向恒不外扩**（2026-11-07 四边外扩被
   * 用户实测否决：「高度过于夸张，并且没有规避绝对显示区域」）。
   * 传统没选皮肤时也返回默认值 —— 跃显宽度用它保持与框对齐的恒定口径。
   */
  private skinInfoExtra(): number {
    const slot: SkinSlot | null = this.infoWinPos === 0 ? this.skinInfoBgTop : this.skinInfoBgBottom;
    return slot?.insetExtraVp ?? SKIN_INFOBAR_INSET_EXTRA_VP_DEFAULT;
  }

  // ═══ 信息条跃显图标锚点与尺寸（2026-11-10 方形改版；2026-11-12 内容归一，规范 §2.3）═══
  // 上方形态：内容底缘 = 行带顶缘；下方形态：内容顶缘 = 行带底缘。
  // 纵向无外扩 ⇒ 传统底板外缘 = 行带缘，同时开启时天然拼接（无需补偿）。
  // 大小判定 = **内容归一**（2026-11-12 用户拍板）：渲染前按内容边界检测裁掉透明边
  // （SkinMedia.skinContentPixelMap，与素材库缩略图同一实现），**内容最长边归一到
  // SKIN_LEAN_ICON_SIDE_VP（48vp）**——透明边不占尺寸 ⇒ 内容永远贴住信息窗，
  // 渲染框宽高按内容实际比例（横图呈横条、方图呈方形，不做 1:1 强裁）；
  // 「大小」滑条（readerSkinElemScale，0=标准，两端 50%~150%）叠乘。

  /** 信息条带区宽（vp）：与传统底板同宽（左右外扩口径，对齐阅读区框）——位置百分比的基准 */
  private skinLeanW(): number {
    return this.debugAreaWidthVp() + 2 * this.skinInfoExtra();
  }

  /** 跃显内容归一基准边长（vp）：内容最长边 = SKIN_LEAN_ICON_SIDE_VP × 大小滑条缩放 */
  private skinLeanSide(): number {
    return SKIN_LEAN_ICON_SIDE_VP;
  }

  /** 跃显横向位置（0~100%，缺省 50 = 居中；`readerSkinElemPosX` 表进场读一次） */
  private skinLeanPosX(): number {
    const v: number | undefined = this.skinPosXMap[SkinElementKey.INFOBAR_LEAN];
    if (v === undefined || v === null) {
      return 50;
    }
    return Math.max(0, Math.min(100, Math.round(v)));
  }

  /** 跃显大小百分比（−100~100，缺省 0 = 标准；`readerSkinElemScale` 表进场读一次） */
  private skinLeanScalePct(): number {
    const v: number | undefined = this.skinScaleMap[SkinElementKey.INFOBAR_LEAN];
    if (v === undefined || v === null) {
      return 0;
    }
    return Math.max(-100, Math.min(100, Math.round(v)));
  }

  /** 跃显叠乘缩放（0 = ×1 标准；两端 = ×0.5 ~ ×1.5，即最大放大到 150%） */
  private skinLeanScale(): number {
    return 1 + this.skinLeanScalePct() / 200;
  }

  /**
   * 跃显渲染宽（vp）：内容 PixelMap 就绪时按内容比例换算（最长边 = 基准 × 缩放）；
   * 未就绪（异步解码中）或非 file:// 素材（预制包）回落方形（与旧口径一致）。
   * 同步取尺寸走 `PixelMap.getImageInfoSync()`（SDK image.d.ts:4952，@since 12）。
   */
  private skinLeanRenderW(): number {
    const pm: image.PixelMap | null = this.skinLeanPm;
    const base: number = this.skinLeanSide() * this.skinLeanScale();
    if (pm !== null) {
      const info: image.ImageInfo = pm.getImageInfoSync();
      const iw: number = info.size.width;
      const ih: number = info.size.height;
      if (iw > 0 && ih > 0) {
        return iw >= ih ? base : base * iw / ih;
      }
    }
    return base;
  }

  /** 跃显渲染高（vp）：与 skinLeanRenderW 同一套内容比例换算 */
  private skinLeanRenderH(): number {
    const pm: image.PixelMap | null = this.skinLeanPm;
    const base: number = this.skinLeanSide() * this.skinLeanScale();
    if (pm !== null) {
      const info: image.ImageInfo = pm.getImageInfoSync();
      const iw: number = info.size.width;
      const ih: number = info.size.height;
      if (iw > 0 && ih > 0) {
        return iw >= ih ? base * ih / iw : base;
      }
    }
    return base;
  }

  /** 跃显图标 x（vp）：条左缘 + (条宽 − 渲染宽) × 横向位置% */
  private skinLeanX(): number {
    const barLeft: number = this.debugAreaLeftVp() - this.skinInfoExtra();
    return barLeft + (this.skinLeanW() - this.skinLeanRenderW()) * this.skinLeanPosX() / 100;
  }

  /** 跃显（上方形态）锚点 y = 素材底缘落点 */
  private leanTopAnchorY(): number {
    if (this.infoWinPos === 0) {
      return this.infoWinPadTopVp();
    }
    return this.skinViewportHeightVp() - this.infoWinPadBottomVp() - this.infoWinHeightVp();
  }

  /** 跃显（下方形态）锚点 y = 素材顶缘落点 */
  private leanBottomAnchorY(): number {
    if (this.infoWinPos === 0) {
      return this.infoWinPadTopVp() + this.infoWinHeightVp();
    }
    return this.skinViewportHeightVp() - this.infoWinPadBottomVp();
  }

  /**
   * 元素素材的 objectFit（2026-11-08"裁剪器"）：用户自定义导入（file://）=
   * **ImageFit.Cover** —— 等比缩放到盖满元素目标矩形、超出部分中心裁掉，任意比例免预裁
   * （SDK `ets-loader/declarations/enums.d.ts:162-171` Cover 原文
   * 「Keep the aspect ratio to zoom out or zoom in so that both sides of the image are
   * greater than or equal to the display boundary」，@since 7）；预制素材 = Fill（按规范画布设计）。
   */
  private skinImgFit(slot: SkinSlot): ImageFit {
    // 2026-11-13 在线主题库：下载包/接续传包的素材在沙箱（file://）但**按规范画布整体拉伸**，
    // 由 SkinStore.selToSlot 显式给出 fit；缺省仍按路径判据回落（自定义导入 ⇒ Cover）。
    const f: string = slot.fit ?? '';
    if (f === 'fill') {
      return ImageFit.Fill;
    }
    if (f === 'cover') {
      return ImageFit.Cover;
    }
    return (slot.resolvedPath ?? '').startsWith('file://') ? ImageFit.Cover : ImageFit.Fill;
  }

  /** 元素在同层并列时的优先序（小者更靠顶层）；表外 key 视为最底 */
  private skinTieRank(key: string): number {
    const idx: number = SKIN_TIE_ORDER.indexOf(key);
    return idx < 0 ? SKIN_TIE_ORDER.length : idx;
  }

  /**
   * 元素上下微调（vp，2026-11-08）：以元素原位为 0，正 = 下移。
   * 消费点 = 各 Layer builder 的最终渲染 y（几何/避让算完**之后**平移，不改尺寸、不参与避让）。
   */
  private skinOffY(key: string): number {
    const v: number | undefined = this.skinOffsetMap[key];
    if (v === undefined || v === null) {
      return 0;
    }
    return v;
  }

  /**
   * 皮肤元素渲染序（2026-11-08 图层排布开关，规范 §3.1）：返回**渲染先后**排列的 key 数组
   * （Stack 后渲染者在上）⇒ 排序 = 图层号降序（4 最底先画、1 最顶后画），
   * 同号按 skinTieRank 降序。信息窗传统以 INFOBAR_BG_TOP 为图层键（面板组键，bottom 镜像）。
   */
  private computeSkinZOrder(): string[] {
    const reps: string[] = [
      SkinElementKey.BAND_TOP, SkinElementKey.BAND_BOTTOM, SkinElementKey.TEXT_FRAME,
      SkinElementKey.TEXT_BORDER, SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BORDER,
      SkinElementKey.INFOBAR_LEAN
    ];
    const out: string[] = reps.slice();
    out.sort((a: string, b: string): number => {
      const la: number = SkinStore.elemLayer(a);
      const lb: number = SkinStore.elemLayer(b);
      if (la !== lb) {
        return lb - la;
      }
      return this.skinTieRank(b) - this.skinTieRank(a);
    });
    return out;
  }

  // ═══ 留白带「等比平铺」渲染（2026-11-06 A/B 试验，开关 SET_READER_SKIN_TILE）═══
  // 为什么需要：带素材是 1200×360，整图 Fill 进 42~84vp 的带区 ⇒ 纵向被压 1.7~5.5 倍。
  // 平铺模式：每张瓦片保持素材原始比例（宽 = 带高 × 1200/360），横向排满后由 Row 裁切，
  // 单元比例永远正确；代价是一屏看到的单元数变少。开关关 = 与改动前逐像素一致。

  /** 留白带素材画布宽高比（1200×360，规范 §4.3 锁死的画布，不是阅读器对齐常量） */
  private readonly SKIN_BAND_ASPECT: number = 1200 / 360;

  /** 视口宽（vp）—— 与 skinViewportHeightVp 同一份真源（px → vp） */
  private skinViewportWidthVp(): number {
    const vwPx: number = this.settingState.viewPortWidth > 0
      ? this.settingState.viewPortWidth : this.windowWidth;
    return vwPx / densityVp();
  }

  /**
   * 该带槽位是否走平铺：开关开 **且** 是预制包素材。
   * 自定义导入的图片比例未知（用户相册图），平铺会强行按 1200:360 裁 ⇒ 一律仍走整图拉伸。
   */
  private skinTileOn(slot: SkinSlot): boolean {
    if (!this.skinTile) {
      return false;
    }
    const p: string = slot.resolvedPath ?? '';
    return p !== '' && !p.startsWith('file://');
  }

  /** 平铺模式下本带要铺几张瓦片（返回索引数组给 ForEach；Tile 数量 +1 保证右缘无缝） */
  private bandTileIdx(zoneH: number, zoneW: number): number[] {
    const out: number[] = [];
    const tileW: number = zoneH * this.SKIN_BAND_ASPECT;
    if (tileW <= 0) {
      return out;
    }
    const n: number = Math.ceil(zoneW / tileW) + 1;
    for (let i = 0; i < n; i++) {
      out.push(i);
    }
    return out;
  }

  // ── 留白带增宽/增高（2026-11-10 扩围，readerSkinElemSize 表消费）────────────
  // dw 对称（超屏外扩，dw=0 与旧「全宽」逐像素一致）；dh **向正文方向生长**——
  // 顶带顶缘不动向下长、底带底缘不动向上长（可见增量最大，区别于框/信息窗的中心对称）。
  // 增高不参与避让（压到正文属用户显式选择，上下关系由图层定——与上下微调同口径）。

  /** 留白带渲染宽（vp）：视口 + dw */
  private bandRectW(key: string): number {
    return Math.max(2, this.skinViewportWidthVp() + this.skinSizeOf(key).dw);
  }

  /** 留白带渲染 x（vp）：对称外扩（dw 一半左移；dw=0 = 0） */
  private bandRectX(key: string): number {
    return -this.skinSizeOf(key).dw / 2;
  }

  /** 留白带渲染高（vp）：避让安全区 + dh（向正文方向生长），兜底 2vp */
  private bandRectH(key: string, zoneH: number): number {
    return Math.max(2, zoneH + this.skinSizeOf(key).dh);
  }

  /** 留白带渲染 y（vp）：顶带顶缘不动；底带底缘不动（y = zoneY − dh）。均含上下微调 */
  private bandRectY(key: string, zoneY: number, isTop: boolean): number {
    const dh: number = this.skinSizeOf(key).dh;
    return zoneY + this.skinOffY(key) - (isTop ? 0 : dh);
  }

  /**
   * 皮肤层总装（2026-11-08 图层排布重构；2026-11-10 增边框共六元素）：按 `skinZOrderElems`
   * （进场排序一次）顺序渲染进 Stack —— **后渲染者在上** ⇒ 排序 = 图层号降序（1 最顶 → 最后渲染），
   * 同号并列按 SKIN_TIE_ORDER 降序（跃显 > 信息窗·边框 > 信息窗·传统 > 框 > 留白带）。
   * 全部 HitTestMode.None 不挡触摸；回退：`SET_READER_SKIN_ON` 关 ⇒ skinOn=false ⇒ 零渲染。
   */
  @Builder
  SkinLayers() {
    Stack() {
      ForEach(this.skinZOrderElems, (k: string, idx: number) => {
        if (k === SkinElementKey.BAND_TOP) {
          this.SkinBandTopLayer()
        } else if (k === SkinElementKey.BAND_BOTTOM) {
          this.SkinBandBottomLayer()
        } else if (k === SkinElementKey.TEXT_FRAME) {
          this.SkinFrameLayer()
        } else if (k === SkinElementKey.INFOBAR_BORDER) {
          this.SkinInfoBorderLayer()
        } else if (k === SkinElementKey.TEXT_BORDER) {
          this.SkinTextBorderLayer()
        } else if (k === SkinElementKey.INFOBAR_LEAN) {
          this.SkinLeanLayer()
        } else {
          this.SkinInfoBgLayer()
        }
      }, (k: string, idx: number) => idx + '_' + k)
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
  }

  /** ② 顶部留白带（动态安全区：避让信息窗与绝对显示区，<12vp 不渲染；y 含微调+增高） */
  @Builder
  SkinBandTopLayer() {
    if (this.skinBandTop !== null && this.bandTopH() > 0) {
      this.SkinBand(this.skinBandTop, SkinElementKey.BAND_TOP, true, 0, this.bandTopH())
    }
  }

  /** ② 底部留白带（镜像；y 含微调+增高） */
  @Builder
  SkinBandBottomLayer() {
    if (this.skinBandBottom !== null && this.bandBottomH() > 0) {
      this.SkinBand(this.skinBandBottom, SkinElementKey.BAND_BOTTOM, false,
        this.bandBottomY(), this.bandBottomH())
    }
  }

  /**
   * ③ 阅读区框（CODE = 1vp 实线边；IMAGE = 九宫格框图，四角固定不变形）。
   * 下缘走 skinFrameBottomY()：信息条在底部时自动让路，不压信息条。
   */
  @Builder
  SkinFrameLayer() {
    // SVG 与位图同路径渲染（2026-11-13：以前只判 IMAGE ⇒ 规范允许的 svg 装上也看不见）
    if (this.skinFrame !== null && (this.skinFrame.type === SkinAssetType.IMAGE
      || this.skinFrame.type === SkinAssetType.SVG)) {
      this.SkinImage(this.skinFrame,
        this.frameRectW(), this.frameRectH(), this.frameRectX(), this.frameRectY())
    }
    if (this.skinFrame !== null && this.skinFrame.type === SkinAssetType.CODE) {
      Column()
        .width(this.frameRectW())
        .height(this.frameRectH())
        .border({ width: 1, color: this.skinFrame?.color ?? Color.Transparent })
        .position({ x: this.frameRectX(), y: this.frameRectY() })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
    }
  }

  /**
   * ⑤ 信息窗底板·传统（按 infoWinPos 二选一；y 从 infoWinRowPadding() 派生，不抄 padding 数）。
   * ⚠️ 2026-11-08 修订：**只左右外扩** skinInfoExtra()（与阅读区框对齐），**纵向不外扩** ——
   *    2026-11-07 四边外扩被用户实测否决（「高度过于夸张，并且没有规避绝对显示区域」：
   *    纵向外扩后底板下缘 84.7vp 越过框顶缘 72vp）⇒ 底板纵向回到 18vp 行带，天然不越框。
   * ⚠️ 设置关闭信息窗（infoWinOn=false）时底板不渲染 —— 门禁在 resolveSkinSlots()，
   *    此处槽位非空即已过门禁，不重复判。
   */
  @Builder
  SkinInfoBgLayer() {
    if (this.infoWinPos === 0 && this.skinInfoBgTop !== null) {
      if (this.skinInfoBgTop.type === SkinAssetType.IMAGE
        || this.skinInfoBgTop.type === SkinAssetType.SVG) {
        this.SkinImage(this.skinInfoBgTop,
          this.infoRectW(SkinElementKey.INFOBAR_BG_TOP), this.infoRectH(SkinElementKey.INFOBAR_BG_TOP),
          this.infoRectX(SkinElementKey.INFOBAR_BG_TOP), this.infoRectYTop(SkinElementKey.INFOBAR_BG_TOP))
      }
      if (this.skinInfoBgTop.type === SkinAssetType.CODE) {
        Column()
          .width(this.infoRectW(SkinElementKey.INFOBAR_BG_TOP))
          .height(this.infoRectH(SkinElementKey.INFOBAR_BG_TOP))
          .backgroundColor(this.skinInfoBgTop.color ?? Color.Transparent)
          .position({ x: this.infoRectX(SkinElementKey.INFOBAR_BG_TOP),
            y: this.infoRectYTop(SkinElementKey.INFOBAR_BG_TOP) })
          .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
          .hitTestBehavior(HitTestMode.None)
      }
    }
    if (this.infoWinPos === 1 && this.skinInfoBgBottom !== null) {
      if (this.skinInfoBgBottom.type === SkinAssetType.IMAGE
        || this.skinInfoBgBottom.type === SkinAssetType.SVG) {
        this.SkinImage(this.skinInfoBgBottom,
          this.infoRectW(SkinElementKey.INFOBAR_BG_BOTTOM), this.infoRectH(SkinElementKey.INFOBAR_BG_BOTTOM),
          this.infoRectX(SkinElementKey.INFOBAR_BG_BOTTOM),
          this.infoRectYBottom(SkinElementKey.INFOBAR_BG_BOTTOM))
      }
      if (this.skinInfoBgBottom.type === SkinAssetType.CODE) {
        Column()
          .width(this.infoRectW(SkinElementKey.INFOBAR_BG_BOTTOM))
          .height(this.infoRectH(SkinElementKey.INFOBAR_BG_BOTTOM))
          .backgroundColor(this.skinInfoBgBottom.color ?? Color.Transparent)
          .position({
            x: this.infoRectX(SkinElementKey.INFOBAR_BG_BOTTOM),
            y: this.infoRectYBottom(SkinElementKey.INFOBAR_BG_BOTTOM)
          })
          .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
          .hitTestBehavior(HitTestMode.None)
      }
    }
  }

  /**
   * ⑤.3 信息窗·边框（2026-11-10 用户拍板）：code 通道线框（虚线/实线 + 线粗 + 颜色 + 圆角），
   * **配置型元素**（无素材选择，on=false 不渲染）。渲染矩形与传统底板同基准
   * （左右外扩 skinInfoExtra()），增宽/增高/上下微调复用既有表（key = INFOBAR_BORDER，
   * 与传统互不干扰）。与传统/跃显同层并列时的 z 序由 SKIN_TIE_ORDER 断 tie
   * （边框 > 传统：线框叠在包裹素材外缘，两者同开互相都不被盖住）。
   */
  @Builder
  SkinInfoBorderLayer() {
    if (this.skinInfoBorder !== null && this.skinInfoBorder.on) {
      Column()
        .width(this.infoRectW(SkinElementKey.INFOBAR_BORDER))
        .height(this.infoRectH(SkinElementKey.INFOBAR_BORDER))
        .border({
          width: this.skinInfoBorder.widthVp,
          color: this.skinInfoBorder.color,
          style: this.skinInfoBorder.style === SKIN_BORDER_STYLE_DASHED
            ? BorderStyle.Dashed : BorderStyle.Solid
        })
        .borderRadius(this.skinInfoBorder.radiusVp)
        .position({
          x: this.infoRectX(SkinElementKey.INFOBAR_BORDER),
          y: this.infoWinPos === 0
            ? this.infoRectYTop(SkinElementKey.INFOBAR_BORDER)
            : this.infoRectYBottom(SkinElementKey.INFOBAR_BORDER)
        })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
    }
  }

  /**
   * ⑤.6 信息窗跃显图标（2026-11-10 方形改版；2026-11-12 内容归一）：不包裹信息窗的趴伏素材，
   * 纵向位置由 skinLeanPos（0=上方/1=下方）决定（锚点 = 行带外缘，与传统同开时天然拼接）；
   * **大小 = 内容归一**：渲染前裁掉透明边（skinLeanPm），内容最长边 = 48vp × 大小滑条缩放，
   * 内容永远贴住信息窗；横向位置 = `readerSkinElemPosX`（0=条左缘 / 100=条右缘，默认 50 居中）。
   * 内容未就绪/预制包素材回落方形 Cover。只收 IMAGE 通道（图标语义）。
   */
  @Builder
  SkinLeanLayer() {
    if (this.skinInfoLean !== null) {
      if (this.skinLeanPos === 1) {
        // 趴在下方：内容顶缘贴行带/底板底缘（y 含上下微调）
        this.SkinLean(this.skinInfoLean, this.skinLeanRenderW(), this.skinLeanRenderH(),
          this.leanBottomAnchorY() + this.skinOffY(SkinElementKey.INFOBAR_LEAN))
      } else {
        // 趴在上方：内容底缘贴行带/底板顶缘（y = 锚点 − 渲染高 + 微调，可 <0 ⇒ 顶部出屏裁掉）
        this.SkinLean(this.skinInfoLean, this.skinLeanRenderW(), this.skinLeanRenderH(),
          this.leanTopAnchorY() - this.skinLeanRenderH() + this.skinOffY(SkinElementKey.INFOBAR_LEAN))
      }
    }
  }

  @Builder
  SkinLean(slot: SkinSlot | null, w: number, h: number, y: number) {
    if (slot !== null && slot.type === SkinAssetType.IMAGE
      && slot.resolvedPath !== undefined && slot.resolvedPath !== '') {
      // ⚠️ 渲染源必须优先用**裁边后的内容 PixelMap**（skinLeanPm）——渲染框已按内容比例
      // 算好，若仍装原始文件（含透明边），Cover 后内容缩在框中央、底缘悬空，内容归一失效
      // （2026-11-12 自纠：上一版只改了框没改图）。pm 未就绪回落原图 Cover（旧方形口径）。
      Image(this.skinLeanPm !== null ? this.skinLeanPm : this.skinSrc(slot))
        .width(w)
        .height(h)
        .objectFit(this.skinLeanPm !== null ? ImageFit.Contain : this.skinImgFit(slot))
        .position({ x: this.skinLeanX(), y: y })
        .hitTestBehavior(HitTestMode.None)
    }
  }

  /**
   * 留白带（②）：矩形，渲染进调用方算好的动态安全区（zoneY/zoneH）。
   * 增宽/增高（2026-11-10 扩围）走 bandRect*（dw 对称外扩、dh 向正文生长，dw=dh=0 与
   * 旧「全宽原样」逐像素一致）。CODE = color→colorEnd 纵向渐变（无 colorEnd = 纯色）；
   * IMAGE = 素材图（整体拉伸或等比平铺）。
   */
  @Builder
  SkinBand(slot: SkinSlot | null, key: string, isTop: boolean, zoneY: number, zoneH: number) {
    if (slot !== null && slot.type === SkinAssetType.CODE) {
      Column()
        .width(this.bandRectW(key))
        .height(this.bandRectH(key, zoneH))
        .linearGradient({
          angle: 180,
          colors: [
            [slot.color ?? Color.Transparent, 0],
            [slot.colorEnd ?? slot.color ?? Color.Transparent, 1]
          ]
        })
        .position({ x: this.bandRectX(key), y: this.bandRectY(key, zoneY, isTop) })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
    }
    if (slot !== null && (slot.type === SkinAssetType.IMAGE || slot.type === SkinAssetType.SVG)) {
      if (this.skinTileOn(slot)) {
        // 等比平铺：瓦片宽 = 带高 × 1200/360（素材原比例），横向排满由 Row 裁切。
        // 全部 HitTestMode.None（与 SkinImage 同口径，不挡翻页/点按）。
        Row() {
          ForEach(this.bandTileIdx(this.bandRectH(key, zoneH), this.bandRectW(key)), (idx: number) => {
            Image(this.skinSrc(slot))
              .width(this.bandRectH(key, zoneH) * this.SKIN_BAND_ASPECT)
              .height(this.bandRectH(key, zoneH))
              .objectFit(ImageFit.Fill)
              .draggable(false)
          }, (idx: number) => 'tile_' + idx)
        }
        .width(this.bandRectW(key))
        .height(this.bandRectH(key, zoneH))
        .clip(true)
        .position({ x: this.bandRectX(key), y: this.bandRectY(key, zoneY, isTop) })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
      } else {
        this.SkinImage(slot, this.bandRectW(key), this.bandRectH(key, zoneH),
          this.bandRectX(key), this.bandRectY(key, zoneY, isTop))
      }
    }
  }

  /** 素材源：file:// 沙箱路径直接作 src；rawfile 相对路径包 $rawfile（v2 resolvedPath 单源） */
  private skinSrc(slot: SkinSlot): string | Resource {
    const p: string = slot.resolvedPath ?? '';
    return p.startsWith('file://') ? p : $rawfile(p);
  }

  /**
   * IMAGE 通道通用渲染（P2.2 + v2 resolvedPath 单源）。
   * slice 有值 = 九宫格 `.resizable`（SDK `image.d.ts`：EdgeWidths 单位 vp，四角固定边拉伸）；
   * 无 slice = **整体拉伸（ImageFit.Fill）**——素材按"精确铺满目标矩形"设计（留白带的内缘
   * 阴影线必须落在贴正文一侧的边上，Cover 会等比缩放裁掉边缘线，2026-11-06 用户实测
   * 「顶部没覆盖全」即此因），横纵比例失真对渐变/纹理类素材无感。全部 HitTestMode.None。
   */
  @Builder
  SkinImage(slot: SkinSlot | null, w: Length, h: Length, x: number, y: number) {
    if (slot !== null && slot.resolvedPath !== undefined && slot.slice !== undefined) {
      Image(this.skinSrc(slot))
        .width(w)
        .height(h)
        .objectFit(this.skinImgFit(slot))
        .resizable({
          slice: {
            top: slot.slice.top, right: slot.slice.right,
            bottom: slot.slice.bottom, left: slot.slice.left
          }
        })
        .position({ x: x, y: y })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
    }
    if (slot !== null && slot.resolvedPath !== undefined && slot.slice === undefined) {
      Image(this.skinSrc(slot))
        .width(w)
        .height(h)
        .objectFit(this.skinImgFit(slot))
        .position({ x: x, y: y })
        .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
        .hitTestBehavior(HitTestMode.None)
    }
  }

  /**
   * 阅读页顶部让位高度（2026-10-19 新增，配合「显示系统状态栏」）。
   *
   * 为什么不能一直用 `topRectHeight`：进书 620ms 后 `WindowAbility.freezeTopRect()` 会把它
   * **冻结成 0**（隐藏状态栏那一刻 `avoidAreaChange` 归零，冻结是为了不让主页上下跳
   * 38.81vp，见 `WindowAbility` 那段长注释）。所以：
   *   · 状态栏隐藏（默认）⇒ 用 `topRectHeight`（= 0，与改动前完全一致）；
   *   · 状态栏显示 ⇒ 用**系统状态栏高度** `AppStorage['stateHeight']`（`EntryAbility.ets:310`
   *     在启动时按 `AvoidAreaType.TYPE_SYSTEM` 写好的 vp 值，沉浸期不会被清零）。
   *     取不到（0/缺失）时回落到本项目实测值 38.81vp（见 `WindowAbility` 注释里的实测值）。
   */
  private readerTopInset(): number {
    if (!this.readerStatusBarOn) {
      return this.topRectHeight;
    }
    const h: number = AppStorage.get<number>('stateHeight') ?? 0;
    return h > 0 ? h : 38.81;
  }

  /**
   * 信息窗刷新器的启停对账（2026-10-13 改版）。
   *
   * 改版原因：信息窗左侧现在常驻**系统时间**，1 秒一跳 —— 它不依赖睡眠定时，
   * 旧门禁 `infoWinOn && sleepTimerActive && appForeground` 会让"没设定时"时时间不走。
   * 新门禁 = `infoWinOn && appForeground`（功耗门禁保留：只有信息窗真的可见、
   * 且应用在前台才转；后台/退出阅读一律停，见 `onAppForegroundChanged` /
   * `syncInfoTicker` 尾部那处显式清理）。
   *
   * 定时文案（`infoTimerText`）仍按原口径计算：定时没跑时 `computeInfoTimerText()`
   * 返回空串，右侧那一段自然不渲染（见 UI 处 `if (this.infoTimerText.length > 0)`）。
   */
  private syncInfoTicker(): void {
    const need: boolean = this.infoWinOn && this.appForeground;
    if (need && this.infoTicker === -1) {
      this.infoClockText = this.computeInfoClockText();
      this.infoClockIsDay = this.computeInfoClockIsDay();
      this.infoTimerText = this.computeInfoTimerText();
      this.infoTicker = setInterval((): void => {
        this.infoClockText = this.computeInfoClockText();
        this.infoClockIsDay = this.computeInfoClockIsDay();
        this.infoTimerText = this.computeInfoTimerText();
      }, 1000);
    } else if (!need) {
      this.stopInfoTicker();
    }
  }

  /** 停掉信息窗刷新器并清空文案（幂等） */
  private stopInfoTicker(): void {
    if (this.infoTicker !== -1) {
      clearInterval(this.infoTicker);
      this.infoTicker = -1;
    }
    this.infoTimerText = '';
    this.infoClockText = '';
  }

  @State CatalogList: BasicDataSource<bookParser.CatalogItem> = new BasicDataSource<bookParser.CatalogItem>(); //章节数据

  // ══════════════════════════════════════════════════════════════════════════
  // 整书进度滑条（2026-10-25：由"章节索引滑条"改为"整书百分比滑条"）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 进度值（0..`PROGRESS_UNIT_MAX`，1 单位 = 0.1%）—— **唯一的进度状态**。
   *
   * ⚠️⚠️ 2026-10-25 三轮真机教训后，改为**官方 `$$` 双向绑定**（文档原文：
   *   `SliderOptions.value`「从API version 10开始，该属性支持 `$$` 双向绑定变量…
   *    `$$` 运算符为系统组件提供 TS 变量的引用，使 TS 变量和 Slider 组件的 `value`
   *    值保持同步」，官方示例7 / FAQ `faqs-arkui-588` 都是 `value: $$this.xxx`）。
   *
   * 为什么必须用 `$$`（前两版都栽在这里）：
   *   · `value: this.x` 是**单向**参数。拖动时 ArkUI 只改自己内部的值，`this.x` 不变；
   *     一旦这一帧有任何 `@State` 变化导致重建（气泡显隐、数字更新…），框架就会把
   *     **旧的** `this.x` 重新写回 Slider ⇒ thumb 被拽回旧位置 ⇒ 表现为"拖不动/不跟手"。
   *     在 0% 起点尤其明显：`this.x` 一直是 0，于是每帧都被拽回 0。
   *   · 手动在 `onChange` 里回写 `this.x` 也不行：那是"外部改值"，同样会打断拖动状态
   *     （第一版就是"能点、拖不动"）。
   *   · `$$` 由框架负责同步：拖动中 `progressUnit` 自己就跟上了，重建时写回的是**当前值**
   *     ⇒ 既跟手、又允许程序改（引擎翻页回写、点轨道跳转）。
   */
  @State progressUnit: number = 0;
  /** true = 手指正在滑条上（拖动/按住中：不接受引擎回写，避免抢方向盘） */
  @State progressDragging: boolean = false;
  /** 进度气泡显隐（拖动中 + 抬手后 `PROGRESS_TIP_MS` 内显示） */
  @State progressTipShow: boolean = false;
  /** 气泡自动隐藏定时器句柄（-1 = 无） */
  private progressTipTimer: number = -1;
  /** "拖动锁"静默兜底定时器句柄（-1 = 无，见 `armProgressHold`） */
  private progressHoldTimer: number = -1;
  /** 上一次已提交的单位值（去重：点轨道时 Click 与 End 可能连着来两次） */
  private lastCommitUnit: number = -1;
  /** 上一次提交的时刻（去重窗口用） */
  private lastCommitAt: number = 0;
  /** 滑条轨道实测宽度（vp，`onAreaChange` 量出来；给气泡定位用） */
  private progressTrackW: number = 0;

  readerComponentController: readerCore.ReaderComponentController = new readerCore.ReaderComponentController();
  //阅读器设置
  /**
   * 「目录 / 书签」弹窗的记忆：**搜索关键词**（2026-09-22 用户要求）。
   * 「顶部增加搜索栏，**直接参考书籍详情里面的目录的搜索能力**，就够用了」
   * ⚠️ 2026-09-23 弹窗改成 `ReaderCatalogDialog`（@CustomDialog）后，
   *    目录过滤在弹窗自己的 `filteredSource` 里做（见该文件）；本页这份 `catalogKeyword`
   *    只剩"记住上次输入、下次打开回填"的作用（打开时当 `initKeyword` 传进去）。
   */
  @State catalogKeyword: string = ''
  // ⚠️ 2026-10-13 拆分：原 `cdlTab`（目录/书签页签记忆）已删除 —— 目录与书签成了
  //    两个独立弹窗，不再有"上次停在哪个页签"这回事。
  /**
   * **目录**弹窗控制器。**每次打开时新建** —— 与 `sleepDialog` 同理：
   * SDK `custom_dialog_controller.d.ts:756` 的 NOTE 原文
   * 「Custom dialog box parameters **do not support dynamic updates**」
   * ⇒ 预先建好再改传入值不会生效；要传"当前章号 / 日夜模式 / 关键词"就只能每次新建。
   */
  private readerCatalogDialog: CustomDialogController | null = null
  /**
   * **书签**弹窗控制器（2026-10-13 从目录弹窗拆出，与上面那个完全独立）。
   * 同样每次打开新建（理由同上）。
   */
  private readerBookmarkDialog: CustomDialogController | null = null
  /**
   * 设置数据的**只读投影**（`readerCore.ReaderSetting`，13 个字段）。
   *
   * ── 它是什么（2026-11-04 S2-c(11) 换代后）──────────────────────────────────
   * 设置的**真源是下面的 `settingState`（`@ObservedV2` 模型）**；本字段只是它的一份
   * **纯数据副本**，**只能由模型单向写入**（全工程所有写点都是
   * `this.settingState.X = v;` 紧跟 `this.settingState.X = this.settingState.X;`）。
   * 存在的唯一理由：有 25+ 处把"设置"当**参数**交给纯函数/原生接口
   * （`geom()` / `scrollFontFamily()` / `textAreaLeftVp()` / `publishLtPageBg()` …）。
   * 那些函数签名是 `setting: readerCore.ReaderSetting`，而 ArkTS **禁止结构化类型互赋**
   * （`arkts-no-structural-typing`，实测报错）⇒ 不能直接传模型实例；
   * 且 V2 会给模型实例加 `__ob_` 前缀键（官方 FAQ faqs-arkui-1587），交给按 key 处理的代码会漏脏键。
   *
   * ── 为什么不再是 `@State`（曾经是）──────────────────────────────────────────
   * 迁移期它是 `@State readerSetting`，页面 150 个读点都读它，靠"任何写入都触发整页重建"刷新。
   * 现在 150 个读点已全部改读模型（`@Trace` 能驱动 V1 `@Component` 重绘，真机实证见施工记录 §90.4），
   * 于是它**不需要**响应式能力；正文排版的刷新另有专门通道：`@State fontSerial`（字号/行距/字体改动
   * 都会 `++`，见 `applyFontSize()` 注释），配色走 AppStorage（`publishLtPageBg`）。
   *
   * ⚠️ 依赖"模型 → 投影"同步的**只有**这 25+ 处纯函数入参；给模型加字段时若忘了补双写，
   *    纯函数拿到的就是旧值（UI 与引擎仍正确，因为那两处走的是模型/边界出口）。
   *
   * 2026-11-04（渲染侧 S2-a）：默认值由纯记录层 `defaultReadSettingRecord()` 产出，
   * 单测逐字段钉住（`scripts/tests/read-setting-record.test.mjs`），
   * 并与 SDK 声明（`@hms.core.readerservice.readerComponent.d.ets:69-200`）的 13 字段对齐。
   *
   * ⚠️ 字体族名必须写真实族名。平台查询结果（UIContext.getFont().getFontByName）：
   *   'HarmonyOS Sans'    → /system/fonts/HarmonyOS_Sans.ttf     （仅拉丁字形，342KB）
   *   'HarmonyOS Sans SC' → /system/fonts/HarmonyOS_Sans_SC.ttf  family = **鸿蒙黑体**（20MB 全字库）
   * 之前传占位字面量 '系统字体'（归一化成 system）或 'HarmonyOS Sans'，中文都没有字形，
   * 只能走回退 → targetSdkVersion 19→26 后落到 **HarmonyOS Sans Condensed（窄体）**，
   * 表现就是"字体窄窄的"。这里直接指名系统中文黑体族名 **鸿蒙黑体**，并把真实文件路径一并给出。
   */

  /**
   * 设置的**唯一真源**（`@ObservedV2` 响应式模型，13 个字段全部在此）。
   *
   * ⚠️ **普通成员**，绝对不能加 `@State`/`@Prop`/`@Link`：
   *   官方 `arkts-v1-v2-mixusage` 限制条件 2「V1不支持用装饰器接收@ObservedV2装饰的class，否则编译报错」；
   *   限制条件 1 又明确 `@ObservedV2/@Trace`「可以独立在 @Component 中使用」⇒ 这样持有是官方支持的形态。
   * 页面读点直接读它（150 处），V2 的 `@Trace` 会让本组件重绘（真机实证见施工记录 §90.4）；
   * 需要"纯对象"的地方（引擎下发 / 落盘 / 纯函数入参）调 `projectSetting()` 现场投影。
   */
  private settingState: ReadSettingState = new ReadSettingState(defaultReadSettingRecord(
    display.getDefaultDisplaySync().scaledDensity, this.windowWidth, this.windowHeight));

  /**
   * **现场投影**（2026-11-05「投影现场化」）：把模型快照投影成引擎/纯函数要的
   * `readerCore.ReaderSetting`，**不再保留第二份成员拷贝**。
   *
   * 为什么删掉旧的 `rsProjection` 成员：它原来是 `settingState` 的**手工同步副本**
   * （63 处 `this.rsProjection.X = this.settingState.X` 双写）。谁漏同步一次，引擎就按旧值
   * 排版 —— 平板旋转后「无动画」底部溢出（施工记录 §94）就是同款根因。改成现场生成后，
   * 「陈旧快照」在**结构上不可能存在**。
   *
   * ⚠️ **唯一代价**：每次调用 alloc 一个 13 字段对象 ⇒ 只放在"喂纯函数/引擎"的 43 处；
   *   逐字段读一律直接读 `settingState.X`（`@Trace` 本身可观察），不要走这里。
   * ⚠️ 别名/边界语义不变：仍是 `pickReadSettingFields` 的白名单投影（单一裁剪点），
   *   与 `settingForBoundary()` 同源。
   */
  private projectSetting(): readerCore.ReaderSetting {
    const snap: ReadSettingRecord = this.settingState.snapshot();
    // ⚠️ 类型必须写 `Object | null`（不是 `readerCore.ReaderSetting | null`）：
    //   ArkTS 禁止结构化类型互赋，写窄了会报 `arkts-no-structural-typing`
    //   （与 `settingForBoundary()` 同一处坑，见那里的注释）。
    const picked: Object | null = pickReadSettingFields(snap);
    const rs: readerCore.ReaderSetting = (picked === null ? snap : picked) as readerCore.ReaderSetting;
    // ── 外屏：**只在投影里**覆盖版式字段（模型不动，切回内屏立刻恢复用户设置）──────────
    //   外屏 326×326vp，用户内屏的字号/行距搬过来会撑爆页高 ⇒ 固定成 OuterStyle 那一套。
    //   日夜 / 字体 / 字色 / 背景**不覆盖** ⇒ 两种形态天然同步、天然互相接续。
    if (this.outerMinimal) {
      rs.fontSize = OuterStyle.FONT_SIZE;
      rs.lineHeight = OuterStyle.LINE_HEIGHT;
    }
    return rs;
  }
  private screenDensityCallBack: Callback<number> | null = null;
  private BookHandler: bookParser.BookParserHandler | null = null;
  /**
   * 自绘层章节内容缓存（2026-10-31）：键 = spine。
   *
   * 为什么放在父页而不是 `ReaderPageNoAnim` 里：切档时自绘组件会**重挂**（探针里
   * `hChanged=1` 每次切档后都出现一次，`lastHandler` 被重置），组件内的缓存会丢；
   * 父页跨档存活，且 `BookHandler` 归它所有。换解析器（换书）时清空。
   */
  private chapterCache: Map<number, ChapterCacheEntry> = new Map();
  private scrollerForList: ListScroller = new ListScroller();
  @State themeList: themeItem[] = [
    { fontColor: '#000000', themeColor: '#FFFFFF', themeBgImg: '', saved: false },
    { fontColor: '#000000', themeColor: '#c6b6a4', themeBgImg: '', saved: false },
    { fontColor: '#000000', themeColor: '#C5E7CE', themeBgImg: '', saved: false },
    { fontColor: '#FFFFFF', themeColor: '#202224', themeBgImg: '', saved: false },
  ]
  /**
   * 用户「保存方案」存下来的颜色（`#RRGGBB`，**全软件共用**）。
   * 与 `themeList` 一起构成「背景」那一行；渲染顺序 = 4 个内置推荐色 + 这些。
   */
  /** 已保存方案（V3：背景家族 × 字色家族，见 `SchemeV3`；仅用于计数/回调后刷新） */
  @State savedSchemes: SchemeV3[] = []

  // ══════════════════════════════════════════════════════════════════════════
  // 自定义背景色（2026-09-25 新增，用户设计）
  //
  // 用户需求原文（要点）：「设置页里面有背景颜色…现有的背景这一行作为**推荐色**，
  //   然后下一行增加一个滑块——自定义背景色；打开开关后出现**无极调色盘**（左）
  //   与 **RGB 滑块**（右，0-255）；滑动时出**气泡**提示实时数字并**伴随线性震动**；
  //   焦点在于用户的设置…常态化存储与持久化；每本书互不干扰则在底部加『同步全局』，
  //   不点则本书生效，点了则全软件同步生效。」
  //
  // 数据放哪：**不进 `readerCore.ReaderSetting`**（那是 ReaderKit 的接口，只有 13 个
  //   字段，塞不进去也不能塞），改走旁路 Preferences：`ReaderBg_<书名>` + `ReaderBgGlobal`
  //   （见 `common/utils/ReaderCustomBg.ets` 文件头）。
  //   ⚠️ 与 `readerSetting` 一样是**按书**的 —— 这正是"每本书互不干扰"的来源
  //     （`ReaderSetting_<书名>`，本文件 `aboutToAppear` / `registerPageShow`）。
  // ══════════════════════════════════════════════════════════════════════════
  // ── 阅读三模式（2026-10-08 重构）：夜间(0) / 日间(1) / **自由(2)** ──────────
  // 用户口径（2026-10-08 原话）：「日间和夜间是固定的…如果用选择了推荐色或者材质，
  //   那么就不算是真正的日间夜间了…**一旦更改了，就算自由**」；例子：「我选择材质背景
  //   004 + 自定义一个粉色的文字…退出后下次切亮/暗，回到自由应该是 **004 + 粉字**」。
  // ⇒ 三模式**不再从 `customBgOn` 派生**（那一个布尔量只是"背景 = 自定义纯色"，
  //   材质/推荐色/自定义字色全被算成日/夜 ⇒ 切回"自由"拿到的是纯色，与看到的不一致），
  //   改成 `themeMode` 显式记录 + 随 `ReaderBg_<书名>.mode` 按书持久化。
  // ⚠️ 日/夜 = **固定标准**白/黑，切过去**不再清空**"自由那一套"（`on/r/g/b/texId/
  //   customTexId/blur*/fontAuto` + `freeBgHex/freeFontHex`）⇒ 按回自由原样回来。
  /** 0 = 夜间，1 = 日间，2 = 自由（与 `ReaderCustomBg.MODE_*` 同值；-1 只出现在旧记录里） */
  @State themeMode: number = 1
  /** 「自由」那一套的背景纯色（'' = 该套背景是材质，或还没记过 —— 见 `applyFreeColor` 回落） */
  private freeBgHex: string = ''
  /** 「自由」那一套的自定义字色（'' = 自动对比 / 沿用当前字色） */
  private freeFontHex: string = ''

  /**
   * 自定义背景色开关（true = **背景当前就是**自定义纯色）。
   *
   * ⚠️ 2026-10-06 语义拆分（用户实测："点击自定义颜色开关，开启后无论是什么背景，都会被
   *   强制改成自定义颜色背景，此处不对，我们明明有逻辑，用户手动取色之后，点击保存才生效"）：
   *   旧实现里本字段身兼两职 —— 既是"调色盘展开"，也是"背景=自定义色"，而开关一开就
   *   `enterFreeMode() → applyCustomBg(true)` **立刻换背景** ⇒ 材质/推荐色当场让位。
   *   现在拆成两个：
   *     · `customBgOn`   = **已应用**（只有按「保存」或底栏"自由"模式才为 true，会落盘）
   *     · `customEditOn` = **调色盘展开中**（纯 UI 态，不落盘、不碰引擎）
   *   开关 `isOn` 与各调色盘区块的显隐都按"两者之一"判。
   */
  @State customBgOn: boolean = false
  /**
   * 调色盘是否展开（**纯编辑态**：不持久化、不动背景）。
   * 开开关只把它置 true ⇒ 用户可以随便试色，按「保存」才真正生效（`commitCustomColor`）。
   * ⚠️ 它与"自由"模式（底栏三态按钮 → `enterFreeMode`）不是一回事：那个是**应用**语义。
   */
  @State customEditOn: boolean = false
  /** 自定义背景色的 R / G / B，各 0-255（与 RGB 滑块、调色盘、预览块同源） */
  @State customBgR: number = 255
  @State customBgG: number = 255
  @State customBgB: number = 255
  /** 开关打开那一刻的 `ReaderSetting` 原值（关掉时**原样还回去**） */
  private customBgPrevTheme: string = ''
  private customBgPrevFont: string = ''
  private customBgPrevNight: boolean = false
  /** 用户是否**真的动过**这个控件（决定退出时要不要落盘，避免给"没碰过的书"留下覆盖记录） */
  private customBgTouched: boolean = false
  /** 上次真正下发 `setPageConfig` 的时刻（节流用，见 `CUSTOM_BG_APPLY_GAP_MS`） */
  private customBgAppliedAt: number = 0
  // 2026-11-04（R-2-b）：`bgSliderW` / `bgTipCh` / `bgTipX()` / `onCustomBgSliderChange()` 已随
  //   「自定义颜色」块搬进 `ReaderCustomColorBlock.ets`（纯视图层状态，离开该块无意义）。

  // ── 材质背景（2026-09-25 新增，同日按用户意见二次改造）──────────────────────
  // 用户原话：「取消材质混合，没用，直接取消，**自定义就是自定义，背景就是背景
  //   （包括材质），区分开**。」「点击材质，自定义背景色一定会被打开，这是为什么？」
  // ⇒ ①混合模式整体拆除（纹理管线只剩"居中裁切→themeBgImg"一条路）；
  //   ②材质划入**背景家族**：点材质 = 选背景，**不再**顺手打开自定义开关
  //     （自定义颜色开着时点材质 = 退出自定义颜色、落到该材质）；
  //   ③「更多材质」弹窗装下批量材质（rawfile 里 texture_三位.jpg 全量枚举）。
  /** 当前选中的材质编号（texture_001 ⇒ 1；0 = 未用材质，走纯色路径） */
  @State bgTexId: number = 0
  /** 当前选中的自定义背景 id（'' = 未用；与 bgTexId 互斥，都是空 = 纯色） */
  @State bgCustomId: string = ''
  /** 自定义背景库版本号：导入/删除后 +1，驱动色板 ForEach 键变化强制重建 */
  @State customTexSeq: number = 0

  // ── 背景模糊（2026-09-26 新增；同日真机推翻第一版）──────────────────────────
  // 需求：设置面板「自定义颜色」开关之上加「背景模糊」开关 + 强度拖动条，常态化持久化。
  //
  // ── 为什么第一版（引擎背景透明 + 页面底下垫模糊层）被真机否决 ────────────────
  // 背景与文字都由 ReaderKit 引擎内部渲染，ArkUI 插不进"引擎的背景与文字之间"；
  // 第一版让引擎背景画全透明、自己在引擎之下垫模糊层。真机日志（用户 2026-09-26
  // `2.md`）证明引擎画布**不透底**：每次开模糊 `interactive set themeColor {"colorA":0}`
  // （日志 1301/2179/2479 行）⇒ 黑屏；关掉恢复 `{"colorA":1}`（1735 行）⇒ 正常。
  // 真机实测 > 一切 ⇒ 该路径整条拆除。
  //
  // ── 现行方案：把高斯模糊"洗进"图里再交给引擎 ────────────────────────────────
  // 引擎按需来要背景图（resourceRequest），那就**在给图之前先模糊好**：
  // `applyTextureBg` 改用 `ReaderTexture.blurredPath()`（effectKit `Filter.blur`，
  // 官方明示用于"background blurring / frosted glass"）产出的缓存图，
  // 引擎照旧铺图、排字 ⇒ 字永远清晰，等效"模糊层垫在背景之上、文字之下"。
  // 效率（用户拍板）：**分档预生成** —— 强度只有 `BG_BLUR_TIERS` 5 档（0-30 均分），
  // 每档一张磁盘缓存 JPEG，生成一次永久命中；面板用 `CapsuleSegmentButtonV2` 档位
  // 控件选档（用户要求：不用拖块），切档 = 换一个已缓存的文件路径 + 一次引擎重排。
  // 纯色/自定义颜色：纯色模糊仍是同一纯色（数学性质），无需处理、不受影响。
  /** 背景模糊开关（true = 材质图先按当前档位高斯模糊再交给引擎；false = 原图） */
  @State bgBlurOn: boolean = false
  /** 背景模糊强度 = 高斯模糊半径（px，作用于 ≤1440px 的合成图上）。只在 5 档间取值 */
  @State bgBlurRadius: number = BG_BLUR_RADIUS_DEFAULT
  /**
   * 「背景模糊」档位控件的选项（段文本 = 各档半径值）。
   * 创建一次挂成员（V2 `@Param items` 收的是 `@ObservedV2` 对象，反复 new 会丢选中态）。
   */
  private bgBlurSegItems: SegmentButtonV2Items = new SegmentButtonV2Items(
    BG_BLUR_TIERS.map((r: number): SegmentButtonV2ItemOptions => {
      const item: SegmentButtonV2ItemOptions = { text: r.toFixed(0) };
      return item;
    })
  )

  /** 当前强度 → 档位下标（旧记录被 normalize 吸附过 ⇒ 必在表内；兜底回第 0 档） */
  private bgBlurTierIndex(): number {
    const i: number = BG_BLUR_TIERS.indexOf(this.bgBlurRadius)
    return i >= 0 ? i : 0
  }

  /**
   * 背景选择的**焦点**（2026-09-25 用户设计，同日改为"保存键"方案）。
   *
   * 用户的最终裁定：「之前的焦点方案，改成这个**保存按钮**方案」——
   * 自定义颜色**不再拖动即生效**，拖出来的只是草稿，按「保存」才真正应用。
   * ⇒ 圈标的是**最后一次被明确确认的东西**：点推荐色/材质/方案/字色 = 立即应用并落圈；
   *   自定义颜色必须按「保存」才落圈（`'custom'`，圈画在「自定义颜色」行的预览块上）。
   *
   * 取值：'preset' 推荐色 / 'tex' 材质 / 'scheme' 保存方案 / 'font' 推荐字色 /
   *       'custom' 自定义颜色（保存按钮）
   */
  @State bgFocus: string = ''
  /** 焦点落在已保存方案上时，记那条方案的背景色（仅纯色方案用；'scheme' 圈的匹配键之一） */
  private schemeFocusBg: string = ''
  /**
   * 焦点落在已保存方案上时的**方案键**（`ReaderCustomBg.schemeKeyV3`）。
   * V3 起方案可以是纯色/材质/自定义材质 ⇒ 光靠颜色 hex 认不出「用的是哪一条」
   * （旧实现 `schemeFocusBg` 只对纯色方案成立）。弹窗按它给对应卡片画橙圈。
   */
  private schemeFocusKey: string = ''

  // ── 自定义字色（2026-09-25 新增）──────────────────────────────────────────
  // 用户原话：「缺少自定义文字颜色，都是系统的判定，也不对，应该和背景一样，
  //   有**两排推荐颜色**…第一行为亮色模式下推荐字体，第二行为暗色模式下推荐字体，
  //   下面自定义背景颜色改为**自定义颜色**，然后**通过滑块进行切换成背景还是颜色**，
  //   开关前面增加个**保存按钮**。」
  /** 字色是否自动对比（true = 按背景亮度自动黑/白；用户手动选过字色后为 false） */
  @State fontAuto: boolean = true
  /** 调色盘当前编辑的目标：false = 背景色，true = 文字颜色（"背景/文字"滑块） */
  @State fontTarget: boolean = false
  /** 自定义**字色**草稿 R/G/B（0-255）。与背景共用同一个调色盘，按 `fontTarget` 切换 */
  @State customFontR: number = 0
  @State customFontG: number = 0
  @State customFontB: number = 0
  // 2026-11-04（R-2-b）：`bgTipX()` / `onCustomBgSliderChange()` / `draftR/G/B()` / `setDraft()`
  //   已随「自定义颜色」块搬进 `ReaderCustomColorBlock.ets`（纯草稿助手，只有那块在用）。
  //   页面保留：`customBgHex()` / `customFontHex()`（落盘链路）与全部播种点。

  /** 当前自定义背景色的 HEX（预览块 / 落盘都用它） */
  private customBgHex(): string {
    return ReaderCustomBg.hexOf(ReaderCustomBg.make(this.customBgR, this.customBgG, this.customBgB))
  }

  /** 当前自定义**字色**草稿的 HEX（调色盘切到"文字"时编辑它，按「保存」应用） */
  private customFontHex(): string {
    return ReaderCustomBg.hexOf(ReaderCustomBg.make(this.customFontR, this.customFontG, this.customFontB))
  }

  // ── 调色盘草稿读写（2026-09-25 保存键方案）────────────────────────────────
  // 调色盘/RGB 滑条永远只写**草稿**（背景草稿 customBgRGB 或字色草稿 customFontRGB，
  // 按 `fontTarget` 分流）；引擎与持久化只认「保存」按钮的 `commitCustomColor()`。
  // 2026-11-04（R-2-b）：`draftR/G/B()` / `setDraft()` 已搬进 `ReaderCustomColorBlock`
  //   （草稿用 @Link 双向共享，页面写的 6 个播种点直接写字段）。

  /**
   * 「保存」按钮（2026-09-25 用户设计）：把草稿变成正式选择。
   * · 文字目标：`readerSetting.fontColor = 字色草稿`、`fontAuto = false`（自动对比停手）、
   *   下发排版 + 落盘；· 背景目标：走 `applyCustomBg(true)`。
   * 焦点（保存键方案）：确认后圈落到「自定义颜色」行预览块。
   */
  private commitCustomColor(): void {
    Haptics.tap()
    if (this.fontTarget) {
      // 2026-11-04（S2-c 第九批）：fontColor 真源已迁到模型（`ReadSettingState.fontColor`）
      this.settingState.fontColor = this.customFontHex()
      this.fontAuto = false
      // 手动选字色 = 用户改了自己的那一套 ⇒ 模式归自由 + 字色归档（2026-10-08）。
      // `freeBgHex` 只在背景不是材质时跟随现状（材质时它必须是空串，见 applyFreeAppearance）。
      this.themeMode = ReaderCustomBg.MODE_FREE
      this.freeFontHex = this.customFontHex()
      if (this.bgTexId <= 0 && this.bgCustomId.length === 0) {
        this.freeBgHex = this.settingState.themeColor ?? ''
      }
      this.readerComponentController.setPageConfig(this.settingForBoundary())
      this.customBgTouched = true
      this.saveCustomBg()
      this.bgFocus = 'custom'
      showMessage('字色已应用')
      return
    }
    if (!this.customBgOn) {
      // 开关没开也能保存（保存 = 确认使用）：按手动开开关的完整流程走
      this.customBgPrevTheme = this.settingState.themeColor
      this.customBgPrevFont = this.settingState.fontColor
      this.customBgPrevNight = this.settingState.nightMode
      this.customBgOn = true
    }
    // 保存自定义背景色 = 用户改了自己的那一套 ⇒ 模式归自由 + 背景纯色归档（2026-10-08）
    this.themeMode = ReaderCustomBg.MODE_FREE
    this.freeBgHex = this.customBgHex()
    this.bgFocus = 'custom'
    this.applyCustomBg(true)
    showMessage('背景色已应用')
  }

  /**
   * 点了某个**推荐字色**（2026-09-25 新增）：立即生效 + `fontAuto = false`
   * （手动选过字色 ⇒ 自动对比停手，尊重用户的选择）+ 落盘 + 圈落到这一格。
   *
   * ⚠️ 2026-10-06 修复"字体颜色无法变更"：旧写法把本方法整体包进 `animateTo` 闭包
   *   （FontRow 的 onClick），而本方法内含 `setPageConfig`（触发 ReaderKit 重排）——
   *   工程明文规则（`dispatchBarAction` 日/夜切换注释）："setPageConfig 留在闭包外面，
   *   它触发 ReaderKit 重新排版，不该参与动画"。⇒ 现在拆成两段：会插值的 @State 改动
   *   包进动画闭包；引擎下发（`setPageConfig`）与落盘在闭包外同步执行。
   */
  private applyFontColor(hex: string): void {
    const rgb = ReaderCustomBg.parseColor(hex)
    if (rgb === null) {
      return
    }
    this.getUIContext().animateTo(UiMotion.motionParam(UiMotion.SPRING_FAST), () => {
      this.settingState.fontColor = ReaderCustomBg.hexOf(rgb)
      this.fontAuto = false
      this.customFontR = rgb.r
      this.customFontG = rgb.g
      this.customFontB = rgb.b
      this.bgFocus = 'font'
    })
    // 推荐字色 / 自定义字色 = 用户改了自己的那一套 ⇒ 模式归自由 + 字色归档（2026-10-08）
    this.themeMode = ReaderCustomBg.MODE_FREE
    this.freeFontHex = ReaderCustomBg.hexOf(rgb)
    if (this.bgTexId <= 0 && this.bgCustomId.length === 0) {
      this.freeBgHex = this.settingState.themeColor ?? ''
    }
    this.customBgTouched = true
    this.readerComponentController.setPageConfig(this.settingForBoundary())
    this.saveCustomBg()
  }

  /**
   * 「背景」那一行的全部格子 = 4 个内置**推荐色** + **材质格** + 用户「保存方案」存下来的颜色。
   *
  /**
   * 「背景」那一行的全部格子 = 4 个内置**推荐色** + **前 8 个材质**。
   *
   * 2026-09-25 用户改版：①保存方案**移出**背景行（挪到「保存方案」按钮下方自成一块，
   * 且升级为 背景+字色 成对方案）；②材质只进**前八个**（`texture_001..008`），
   * 其余在「更多材质」弹窗里（用户原话：「只要在 rawfile 目录下名字叫做 texture_xxx.jpg
   * 的文件都编译，只是**前八个**进入设置主页，其他的在更多里面」）。
   * ⇒ 4 + 8 = 12 = 正好三行四列，不再需要溢出横向行。
   */
  /**
   * 「背景」那一行里，某一格是否该画选中圈（橙框）。
   *
   * 焦点规则（2026-09-25 用户最终裁定）：**圈 = 最后一次被明确确认的东西**。
   * 自定义颜色必须按「保存」才算确认（'custom'，圈画在自定义行预览块上）；
   * 推荐色 / 材质 / 方案 / 推荐字色点击即应用即确认（圈各自落到对应格子上）。
   */
  private isPresetSelected(item: themeItem): boolean {
    // 自定义背景格：最后一次确认的是这张图
    if (item.customId !== undefined) {
      return this.bgFocus === 'tex' && this.bgCustomId === item.customId
    }
    // 材质选择器格子：最后一次确认的是这个材质
    if (item.texId !== undefined) {
      return this.bgFocus === 'tex' && this.bgTexId === item.texId
    }
    // 内置推荐色：最后一次确认的是它（ themeColor 一致即可判定是哪一枚）
    return this.bgFocus === 'preset' && this.settingState.themeColor == item.themeColor
      && this.settingState.themeBgImg == item.themeBgImg
  }

  /** 「自定义颜色」行此刻是否持焦（最后按了「保存」）——预览圆点亮橙圈用 */
  private isCustomBgFocused(): boolean {
    return this.bgFocus === 'custom'
  }

  /**
   * 调色盘那一坨 UI（开关 isOn / 背景文字滑块 / 预览+保存 / 调色盘本体）此刻是否该亮。
   *
   * ⚠️ 2026-10-08：不能直接用 `customBgOn` —— 日/夜模式下它可能仍是"自由那一套 = 自定义
   *   纯色"的存档标记（模式切换**刻意不清**它），直接读会让标准白底上也显示"自定义颜色已开"
   *   并把调色盘摊开。判定：**编辑态一律显示**（`customEditOn`，用户刚点开开关），
   *   已应用态只在**自由模式**下才算"开着"。
   */
  private customEditVisible(): boolean {
    return this.customEditOn
      || (this.themeMode === ReaderCustomBg.MODE_FREE && this.customBgOn)
  }

  /**
   * 「更多材质」按钮此刻是否该持圈（2026-09-25 用户二轮反馈）。
   * 用户原话：「如果在更多材质中选择预览的十二个背景中的材质，那么这个材质会有选中红圈…
   *   如果以后加入了更多材质，**不在这个预览中，那么这个红框应该框选更多材质这个按钮**」。
   * 判定：焦点在材质上（bgFocus='tex'）且当前材质**不在主页前 8 个预览里**
   * （前 8 个之外都只在「更多材质」弹窗里出现）⇒ 圈画到按钮上。
   */
  private isTexOverflowFocused(): boolean {
    if (this.bgFocus !== 'tex') {
      return false
    }
    // 自定义背景不在预览行里（2026-09-27 精简）⇒ 圈画在「更多材质」按钮上
    if (this.bgCustomId.length > 0) {
      return true
    }
    if (this.bgTexId <= 0) {
      return false
    }
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    const main = ReaderTexture.items(ctx)
    // 预览行只有材质 001-004（2026-09-27 精简）⇒ 之外的圈画到按钮上
    for (let i = 0; i < main.length && i < 4; i++) {
      if (main[i].id === this.bgTexId) {
        return false
      }
    }
    return true
  }

  // ── 背景格布局（2026-09-25 用户改版：一行四个、最多三行、超出横向拖拽）──────

  /** 前 12 个格子按**一行 4 个**分块（最多三行，用户指定） */
  private swatchRows(): themeItem[][] {
    // 2026-09-27 用户裁定：预览**只留两行** —— 第一行 4 个纯色，第二行材质 001-004；
    // 其余（自定义背景、更多材质、保存方案）一律只进各自弹窗，不再挤进预览
    //（自定义背景挤进 4×3 后布局崩了，顺势按新口径精简）。
    const rows: themeItem[][] = [this.themeList.slice()]
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    const all = ReaderTexture.items(ctx)
    const mats: themeItem[] = []
    for (let i = 0; i < 4 && i < all.length; i++) {
      mats.push({
        fontColor: '#000000',
        themeColor: '#9E9E9E',
        themeBgImg: '',
        saved: false,
        texId: all[i].id,
        texFile: all[i].file
      })
    }
    rows.push(mats)
    return rows
  }

  /** 第 13 个起的溢出格子（进横向拖拽行，无限追加） */

  /** ForEach 的 key：两类格子来源不同，必须带来源前缀防撞 */
  private swatchKey(item: themeItem): string {
    // 自定义背景（2026-09-27）：id 唯一（themeColor 全是 #9E9E9E，不加分支会全键碰撞）
    if (item.customId !== undefined) {
      return 'cu-' + item.customId
    }
    if (item.texId !== undefined) {
      return 'tx-' + item.texId
    }
    return 'ps-' + item.themeColor
  }

  /** 格子底图：材质格画 rawfile 纹理预览（**缓存同一 Resource 实例**，防反复解码闪烁），纯色格是空串 */
  private swatchBgImage(item: themeItem): ResourceStr {
    if (item.customId !== undefined && item.customPath !== undefined) {
      return 'file://' + item.customPath
    }
    if (item.texId !== undefined && item.texFile !== undefined) {
      return ReaderTexture.res(item.texFile)
    }
    return item.themeBgImg
  }

  // ── 顶栏/底栏图标的资源解析（2026-09-25）──────────────────────────────────
  // 三个方法的存在理由相同：IDE 资源检查器要求 `$r()` 的参数是**字符串字面量**，
  // 把三元塞进 `$r()` 会报「Unknown resource source '…'」（把状态值当成资源名的误报，
  // 不影响编译与运行）。状态读取发生在 build 期间 ⇒ 状态变化时方法重新求值，
  // 与原内联写法完全等价；`ReplaceSymbolEffect` 的触发绑定不受影响。

  /** 顶栏闹钟图标：设定了定时 = 实心 */
  /**
   * 顶栏防窥眼睛图标（2026-10-07 用户设计）：闭眼 = 防窥已开启，睁眼 = 未开启。
   * 符号名 `eye` / `eye_slash` 在 SDK 符号表
   * `…\sdk\default\openharmony\ets\build-tools\ets-loader\sysResource.js` 查得。
   */
  private antiPeepIcon(): Resource {
    return this.antiPeepDlpOn ? $r('sys.symbol.eye_slash') : $r('sys.symbol.eye')
  }

  /**
   * 阅读防窥（第 2 层）开关（2026-10-07 新增 / 2026-10-08 拆层）。
   * **眼睛只切第 2 层**：用户拍板「点击小眼睛 = 直接开启防窥（第 2 层）」；第 1 层
   * 防截屏/录屏须去设置页手动开（同为 VIP 特权），两层可任意组合。
   * 会员化：本方法只服务已开通 VIP 的用户（调用方先门控，免费用户直接进 VIP 弹窗）。
   * 提示语按**目标值**算（不读 this.antiPeepDlpOn —— setDlp 会同步广播/异步回写该值，
   * 读旧值会把「开启/关闭」说反）。
   *
   * ⚠️ 2026-10-13：开的那一支改走 `AntiPeep.requestDlpOn()`（与设置页同修）。
   *   旧写法 `AntiPeep.setDlp(true)` 在"系统防窥开关没开 + 用户把系统授权页直接返回"时，
   *   每次点击都重新拉起系统页，连点连弹 ⇒ 观感"点不开"。`requestDlpOn` 带引导去重。
   */
  private toggleAntiPeep(): void {
    if (this.antiPeepDlpOn) {
      AntiPeep.setDlp(false)
      showMessage('阅读防窥已关闭')
    } else {
      AntiPeep.requestDlpOn()
      showMessage('阅读防窥已开启')
    }
  }

  // ── 居中下拉书签手势（2026-10-07）────────────────────────────────────────
  /** 窗口宽（vp）：居中起手区判定用（`windowWidth` 是 px） */
  private winWidthVp(): number {
    const d = display.getDefaultDisplaySync().densityPixels
    return this.windowWidth / (d > 0 ? d : 1)
  }

  /** 本页底色：取 `themeColor`（下拉提示条的底色，必须与正文底色一致才看不出接缝）；
   *  空串兜底用工程既有的日夜页底色（同 `:1923` / `:7011` 那两处赋值）。 */
  private pageBaseColor(): string {
    const c = this.settingState.themeColor
    if (c !== undefined && c.length > 0) {
      return c
    }
    return this.colorMode == 0 ? '#202224' : '#FFFFFF'
  }

  /** 起手门禁：全屏（菜单栏隐藏）+ 非一镜到底转场中 + 手指落点在居中区（避开左右翻页区） */
  private bmPullStart(e: GestureEvent): void {
    this.bmPullArmed = false
    if (!BM_PULL_ENABLED || this.isShowSetting) {
      return
    }
    // 2026-11-03（R3 收尾）：isPdfZoomed() 已删除（PDF 放大体系随 PdfViewerPage 独立）
    // 一镜到底转场中不接：此时内容层在 delegate 的缩放/裁切盒里（`CardLongTakeDelegate:142-177`），
    // 再叠一层位移会与飞行几何打架（标志位由 `LongTakeSession:202` 维护）。
    if (AppStorage.get<boolean>(UiMotion.LT_FLAG_TRANSITIONING) === true) {
      return
    }
    const f = e.fingerList
    if (f === undefined || f.length === 0) {
      return
    }
    const w = this.winWidthVp()
    const x = f[0].localX
    if (x < w * BM_PULL_ZONE_L || x > w * BM_PULL_ZONE_R) {
      // ⚠️ hilog 不支持 `%{public}.1f` 这种"带精度的"格式（实测会打印成 `localX=}.1f`、
      //    参数被整段丢掉）⇒ 一律先 `toFixed()` 再用 `%{public}s`。
      hilog.info(0x0000, 'testTag', 'BMPULL start rejected: localX=%{public}s winW=%{public}s',
        x.toFixed(1), w.toFixed(1))
      return
    }
    this.bmPullArmed = true
    // 取证行：起手坐标 + 起手瞬间的位移（判"是否串了左右翻页区 / 是否已经斜了"）
    hilog.info(0x0000, 'testTag',
      'BMPULL armed: localX=%{public}s localY=%{public}s winW=%{public}s offX=%{public}s offY=%{public}s',
      x.toFixed(1), f[0].localY.toFixed(1), w.toFixed(1),
      e.offsetX.toFixed(1), e.offsetY.toFixed(1))
  }

  /** 跟手：位移直接写状态（不包 animateTo ⇒ 与手指同帧） */
  private bmPullUpdate(e: GestureEvent): void {
    if (!this.bmPullArmed) {
      return
    }
    // 2026-10-20：滚动模式跟**横轴**（右滑），分页模式跟纵轴（下拉）—— 见 `bmPullX` 注释
    if (this.scrollModeOn()) {
      const dx: number = e.offsetX > 0 ? e.offsetX : 0
      this.bmPullX = Math.min(dx * BM_PULL_DAMP, BM_PULL_MAX)
      return
    }
    const d: number = e.offsetY > 0 ? e.offsetY : 0
    this.bmPullY = Math.min(d * BM_PULL_DAMP, BM_PULL_MAX)
  }

  /** 回弹（快弹簧，与顶栏图标动效同一套令牌）；过阈值才切书签（提示语由 toggleBookmark 出） */
  private bmPullEnd(): void {
    if (!this.bmPullArmed) {
      return
    }
    this.bmPullArmed = false
    const scroll: boolean = this.scrollModeOn()
    const moved: number = scroll ? this.bmPullX : this.bmPullY
    const hit: boolean = moved >= BM_PULL_TRIGGER
    // 取证行：位移与命中一起看，可判定"手势是否被抢走 / 是否斜了"
    hilog.info(0x0000, 'testTag', 'BMPULL end: axis=%{public}s pull=%{public}s hit=%{public}s',
      scroll ? 'x' : 'y', moved.toFixed(1), String(hit))
    this.getUIContext().animateTo(UiMotion.motionParam(UiMotion.SPRING_FAST), () => {
      this.bmPullY = 0
      this.bmPullX = 0
    })
    if (hit) {
      Haptics.tap()
      this.toggleBookmark()
    }
  }

  /** 手势被取消（多指/系统抢焦）：只回弹，不切书签 */
  private bmPullCancel(): void {
    if (!this.bmPullArmed) {
      return
    }
    this.bmPullArmed = false
    this.getUIContext().animateTo(UiMotion.motionParam(UiMotion.SPRING_FAST), () => {
      this.bmPullY = 0
      this.bmPullX = 0
    })
  }

  /**
   * 下拉书签的**整套覆盖层**（2026-10-07 用户改版：白条 → 全局变暗）：
   *   ① 底部垫层：与页面**同底色**的实色条，盖住内容层下移露出的缺口 ——
   *      本页 NavDestination 是 `Color.Transparent`（`Index.ets:1334`），没有它就会透出下层页面；
   *   ② 全局变暗：整屏黑色蒙层，不透明度随位移线性增长（`BM_SCRIM_MAX`），回弹即恢复；
   *   ③ 提示：书签图标 + 一行文案，压在蒙层之上（所以始终看得清）。
   * 固定高 `BM_PULL_MAX` + `translate(y - BM_PULL_MAX)` ⇒ 无位移时整条在屏幕上方之外。
   * 全部 `HitTestMode.None`（工程已知坑：None 只穿透自身，子节点得逐个设）。
   */
  @Builder
  BookmarkPullHint() {
    // ⚠️ 必须自带 `alignContent: Alignment.TopStart` 的整屏 Stack 包裹：本层是外层
    // `Stack()` 的子节点，而 **Stack 的 alignContent 默认是 `Alignment.Center`**
    // （SDK `stack.d.ts:37/:98`「Default value: **Alignment.Center**」）——
    // 不包这一层，120 高的垫层/提示会被**垂直居中**再叠加 `translate`，
    // 表现就是"白条跑到屏幕中间"（2026-10-07 用户截图为证）。
    Stack({ alignContent: Alignment.TopStart }) {
      // ① 垫层（页面同底色）—— 盖住内容层位移后露出的缺口。
      //    分页模式：贴顶的横条（高 = BM_PULL_MAX），随下拉从屏幕上方滑入；
      //    滚动模式：贴左的竖条（宽 = BM_PULL_MAX），随右滑从屏幕左侧滑入。
      if (this.scrollModeOn()) {
        Column()
          .width(BM_PULL_MAX)
          .height('100%')
          .backgroundColor(this.pageBaseColor())
          .translate({ x: this.bmPullX - BM_PULL_MAX })
          .hitTestBehavior(HitTestMode.None)
      } else {
        Column()
          .width('100%')
          .height(BM_PULL_MAX)
          .backgroundColor(this.pageBaseColor())
          .translate({ y: this.bmPullY - BM_PULL_MAX })
          .hitTestBehavior(HitTestMode.None)
      }

      // ② 全局变暗（不透明度随位移线性增长，回弹即恢复）
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(Color.Black)
        .opacity((this.scrollModeOn() ? this.bmPullX : this.bmPullY) / BM_PULL_MAX * BM_SCRIM_MAX)
        .hitTestBehavior(HitTestMode.None)

      // ③ 提示（图标 + 文案）
      if (this.scrollModeOn()) {
        // 滚动模式：竖条里的提示 —— 靠左、垂直居中，文字保持水平（不旋转，读起来最自然）
        Column({ space: 4 }) {
          SymbolGlyph(this.bookmarkIcon())
            .fontSize(26)
            .fontColor([this.settingState.fontColor])
          Text(this.isBookmarked ? '松开移除' : '松开添加')
            .fontSize(11)
            .fontColor(this.settingState.fontColor)
            .textAlign(TextAlign.Center)
        }
        .width(BM_PULL_MAX)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .padding({ left: 6, right: 6 })
        .translate({ x: this.bmPullX - BM_PULL_MAX })
        .hitTestBehavior(HitTestMode.None)
      } else {
        Column({ space: 4 }) {
          SymbolGlyph(this.bookmarkIcon())
            .fontSize(26)
            .fontColor([this.settingState.fontColor])
          Text(this.isBookmarked ? '松开移除书签' : '松开添加书签')
            .fontSize(11)
            .fontColor(this.settingState.fontColor)
        }
        .width('100%')
        .height(BM_PULL_MAX)
        .justifyContent(FlexAlign.End)
        .padding({ bottom: 10 })
        .translate({ y: this.bmPullY - BM_PULL_MAX })
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .height('100%')
    .hitTestBehavior(HitTestMode.None)
  }

  /** 顶栏书签图标：当前页有书签 = 实心 */
  private bookmarkIcon(): Resource {
    return this.isBookmarked ? $r('sys.symbol.bookmark_fill') : $r('sys.symbol.bookmark')
  }

  /** 底栏设置图标：面板开着 = 实心 */
  private gearIcon(): Resource {
    return this.isShowContentSetting
      ? $r('sys.symbol.gearshape_fill')
      : $r('sys.symbol.gearshape')
  }

  /**
   * 背景格的**公共渲染体**（2026-09-25 抽出）：纯色 / 材质选择格 / 颜色方案 / 材质方案
   * 四种格子共用一套外观（含选中橙圈与删除小 X）。
   * `inScroll` = 是否在横向滚动行里：滚动行固定 60 宽；网格行 `layoutWeight(1)` 等分四列。
   * ⚠️ 与 `ReadModeRow()` 同理：@Builder 里读的是页面自己的 @State（选中态、自定义开关），
   *    由父级重建驱动刷新，`item` 是普通对象参数（每次 allSwatches() 重建时随 key 更新）。
   */
  @Builder
  SwatchCore(item: themeItem, inScroll: boolean) {
    Stack({ alignContent: Alignment.TopEnd }) {
      // 底色层
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(item.themeColor)
      if (item.texId !== undefined || item.customId !== undefined) {
        // 预览图层（2026-09-27 闪动修复）：`sourceSize` 把解码限制在 256px ——
        // 原来整图 1200px 直接解码，硬解失败回软解要 7~20ms（真机日志 09-27 01:00
        // JPEG HW -16/-1 ×4），打开设置页时最大的一张（004，626KB）肉眼可见闪一下。
        Image(this.swatchBgImage(item))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .sourceSize({ width: 256, height: 256 })
      }
      // 边框层（盖在图片之上，与旧"背景图+边框同节点"观感一致）
      Column()
        .width('100%')
        .height('100%')
        .borderWidth(this.isPresetSelected(item) ? 1 : 2)
        .borderColor(this.isPresetSelected(item) ? '#ff6600' : item.themeColor)
        .borderRadius(20)
        .hitTestBehavior(HitTestMode.None)
    }
    .height(30)
    .width(inScroll ? 60 : '100%')
    .layoutWeight(inScroll ? 0 : 1)
    // ⚠️ 圆角必须配 clip（2026-09-29 修"八个预览背景是四直角"）：borderRadius 只圆
    // **自身**的背景/边框，**不裁子节点** —— 旧实现底色层与预览图层都是直角铺满 100%，
    // 从圆角轮廓处溢出去 ⇒ 格子看起来是四直角（只有边框层自己是圆的）。
    // SDK 依据（MCP hover `CommonMethod.clip` 原文）：「Sets whether to clip the areas of
    //   child components that extend beyond this component's bounds, that is, whether to
    //   perform clipping based on **the edge contour of the parent container**.」
    // ⇒ `clip(true)` 按"父容器边缘轮廓"（含 borderRadius 圆角）裁剪子节点。
    // 半径与内部"边框层"取同值 20，保证裁剪轮廓与边框完全重合（不露直角毛边）。
    .borderRadius(20)
    .clip(true)
    .borderStyle(BorderStyle.Solid)
    .onClick(() => {
      Haptics.tap();
      // ── 自定义背景格（2026-09-27，背景家族）：点它 = 应用这张图，同材质语义 ──
      if (item.customId !== undefined) {
        Haptics.tap();
        this.getUIContext().animateTo(UiMotion.motionParam(UiMotion.SPRING_FAST), () => {
          this.pickCustom(item.customId as string)
        })
        return
      }
      // ── 材质选择格（2026-09-25，背景家族）：点它 = 落到该材质，不碰自定义开关 ──
      if (item.texId !== undefined) {
        Haptics.tap();
        this.getUIContext().animateTo(UiMotion.motionParam(UiMotion.SPRING_FAST), () => {
          this.pickTexture(item.texId as number)
        })
        return
      }
      // ── 内置推荐色（背景家族）：点它 = 落到该色，材质标记清零 ──────────────
      Haptics.tap();
      // 焦点（2026-09-25 用户设计）：点了推荐色 ⇒ 圈落到这一格
      this.bgFocus = 'preset'
      // 材质/自定义背景标记清零（推荐色与它们同属背景家族，互斥）
      this.bgCustomId = ''
      this.bgTexId = 0
      // 主题切换过渡动效（2026-09-21）：选中圈三个值是 @State 一级属性，
      // 包进 animateTo 后 borderColor/borderWidth 会插值过渡（SDK 依据见日夜切换处）。
      this.getUIContext().animateTo(UiMotion.motionParam(UiMotion.SPRING_FAST), () => {
        this.settingState.fontColor = item.fontColor
        this.settingState.themeColor = item.themeColor
        // 2026-11-04（S2-c 第六批）：themeBgImg 真源已迁到模型（`ReadSettingState.themeBgImg`）
        this.settingState.themeBgImg = item.themeBgImg
      })
      // ★ 点了推荐色 = 用户改了自己的那一套 ⇒ **模式归自由** + 归档背景纯色/字色 + 落盘。
      //   ⚠️ 必须放在 animateTo 之后：闭包已把三个值改成刚点的推荐色，才能记成新回退点。
      //   ⚠️ 2026-10-08：改为**无条件**调用（旧代码只在 `customBgOn || customEditOn` 时才调
      //     ⇒ 日/夜下点推荐色模式不落盘，退出再进退回标准白/黑，与用户看到的不一致）。
      this.presetPickedWhileCustomBg(item.themeColor, item.fontColor, this.settingState.nightMode)
      this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
      this.readerComponentController.setPageConfig(this.settingForBoundary());
    })
  }

  // ── 推荐字色行（2026-09-25 新增，用户设计）────────────────────────────────

  /** 一行推荐字色：`caption` 说明适配哪类背景；点任一枚立即应用（`applyFontColor`） */
  @Builder
  FontRow(colors: string[], caption: string) {
    Row({ space: 12 }) {
      Text(caption)
        .fontSize(11)
        .width(72)
        .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 0.6)' : 'rgba(19, 19, 19, 0.6)')
      ForEach(colors, (c: string) => {
        Column()
          .width(30)
          .height(30)
          .borderRadius(15)
          .backgroundColor(c)
          .borderWidth(this.bgFocus === 'font' && this.settingState.fontColor === c ? 2 : 1)
          .borderColor(this.bgFocus === 'font' && this.settingState.fontColor === c
            ? '#ff6600'
            : (this.colorMode == 0 ? 'rgba(248, 249, 250, 0.35)' : 'rgba(0, 0, 0, 0.25)'))
          .onClick(() => {
            Haptics.tap();
            this.applyFontColor(c)
          })
          .clickEffect(UiMotion.CLICK)
      }, (c: string) => 'f-' + c)
    }
    .width('100%')
  }

  // ── 已保存方案区（2026-09-25 用户改版：背景+字色成对缩略图，挪到按钮行下方）──


  // ══════════════════════════════════════════════════════════════════════════
  // 阅读页三模式：夜间(0) / 日间(1) / **自由(2)**
  //
  // 演化：2026-09-26 用户提出「增加一个模式，日间，夜间，自由」，当时模式是**派生**的
  //   （`customBgOn ⇒ 自由；否则看 nightMode`）。2026-10-08 用户把口径说清：
  //   「日间和夜间是固定的…如果用选择了推荐色或者材质，那么就不算是真正的日间夜间了…
  //    **一旦更改了，就算自由**」，并给出验收例子「材质背景004 + 自定义粉色文字，
  //    退出后切亮/暗，回到自由必须是 004 + 粉字」。
  // ⇒ 派生口径**作废**（`customBgOn` 只表示"背景 = 自定义纯色"，材质/推荐色/自定义字色
  //   全被算成日/夜），改为 `themeMode` 显式持久化（`ReaderBg_<书名>.mode`）。
  //
  // 三条不变量（改这块代码必须同时满足）：
  //   ① 日/夜 = **固定标准**（白/`#000000` 与 `#202224`/`#ffffff`），任何时候按到都是它；
  //   ② 「自由」= **用户自己那一套**：背景家族（推荐色 / 内置材质 / 自定义材质 / 自定义
  //      纯色）+ 字色家族（自定义字色）；排版三件套（字体文件/字号/行距）**不属于**
  //      三模式，继续走 `ReaderFontLib` + `ReaderSetting_<书名>`（用户原话"除了字体以外"）；
  //   ③ 进出日/夜**绝不清空**"自由那一套"（`on/r/g/b/texId/customTexId/blur*/fontAuto`
  //      + `freeBgHex/freeFontHex`）—— 这是用户那句"再切回来设置就丢了"的根因所在。
  // ══════════════════════════════════════════════════════════════════════════

  /** 当前生效的模式（0 = 夜间，1 = 日间，2 = 自由）—— 唯一事实来源，随书记持久化 */
  private readerMode(): number {
    return this.themeMode
  }

  /**
   * 按一下底栏那一格会切到哪个模式：**日间(1) → 夜间(0) → 自由(2) → 日间(1)**
   * （顺序就是用户原话里的「日间，夜间，自由」）。
   *
   * ⚠️ 代价说清楚：三态循环意味着**总有一个方向要按两下**。这里选的是
   *   「日间→夜间 一下（多数人是入夜才切）、夜间→日间 两下（夜间 → 自由 → 日间）」。
   *   想换顺序只改本方法里的三行即可（例如换成 日间→自由→夜间→日间）。
   */
  private nextReaderMode(): number {
    const m = this.readerMode()
    if (m === 1) {
      return 0
    }
    if (m === 0) {
      return 2
    }
    return 1
  }

  /** 某个模式对应的底栏文案 */
  private readerModeName(mode: number): string {
    if (mode === 2) {
      return '自由'
    }
    return mode === 0 ? '夜间' : '日间'
  }

  /**
   * 只摆**标准日/夜的外观**（**不碰**记录里"自由那一套"）。
   *
   * 与旧实现的差别就是这次修的 bug：旧 `setStandardMode()` 顺手把 `bgTexId = 0`、
   *   `bgCustomId = ''` 清掉再落盘 ⇒ 记录里的"材质 004"被抹掉，回自由不可能还原
   *   （用户实测口径：「切亮/暗，回到自由应该是 004 + 粉字」）。现在**只改屏幕现状**。
   *
   * @param push true = 立刻下发引擎（用户按底栏切模式）；false = 只摆内存字段，
   *   由进书恢复用（`startPlay()` 里的 `setPageConfig` 会带着它下发第一帧）
   */
  private applyStandardAppearance(night: boolean, push: boolean): void {
    // 明确的白/黑选择 = 调色盘一并收起（`customEditOn` 是纯编辑态，见其注释）
    this.customEditOn = false
    this.colorMode = night ? 0 : 1
    // 2026-11-04（S2-c）：nightMode 真源已迁到模型
    this.settingState.nightMode = night
    this.settingState.fontColor = night ? '#ffffff' : '#000000'
    this.settingState.themeColor = night ? '#202224' : '#FFFFFF'
    // 2026-11-04（S2-c 第六批）：themeBgImg 真源已迁到模型（标准白/黑 ⇒ 无背景图）
    this.settingState.themeBgImg = ''
    // 焦点（2026-09-25 用户设计）：标准白/黑 ⇒ 圈落到命中的推荐色上
    this.bgFocus = 'preset'
    if (!push) {
      return
    }
    NightMode.setReaderNight(night)
    this.syncAbilityColorMode()
    this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
    this.readerComponentController.setPageConfig(this.settingForBoundary())
  }

  /**
   * 切到**标准日/夜**（离开「自由」）。
   *
   * ⚠️ 关键：只切模式 + 摆标准色，"自由那一套"**原样留在记录里**
   *   （`customBgRecord()` 的 `on/r/g/b/texId/customTexId/bgHex/fontHex/blur*` 一个都不动）
   *   ⇒ 按回「自由」原样恢复。旧实现边切边清 `bgTexId/bgCustomId`，并把
   *   `readerSetting.fontColor` 写成黑/白随 pageShow 落盘 ⇒ 材质与自定义字色**真丢**
   *   （2026-10-08 用户反馈的根因）。
   */
  private setStandardMode(night: boolean): void {
    this.themeMode = night ? ReaderCustomBg.MODE_NIGHT : ReaderCustomBg.MODE_DAY
    this.applyStandardAppearance(night, true)
    this.customBgTouched = true
    this.saveCustomBg()
  }

  /**
   * 切到「自由」：用记录里存着的**那一整套**（背景家族 + 自定义字色）。
   *
   * ⚠️ 旧实现这里无条件走纯色（`applyCustomBg`）⇒ 记录里的材质 004 被顶掉，
   *   用户看到的"自由"和上次调好的东西对不上（本次修复点之一）。
   */
  private enterFreeMode(): void {
    this.themeMode = ReaderCustomBg.MODE_FREE
    this.customBgTouched = true
    // 调色盘草稿起点 = 记录里存着的色值（旧行为，保留）
    const rec = this.storedCustomBg()
    if (rec !== null) {
      this.customBgR = rec.r
      this.customBgG = rec.g
      this.customBgB = rec.b
    }
    // 第一次进自由（既没材质、也没记过背景纯色）⇒ 以"你现在看到的颜色"为起点，
    // 不会一进来就跳成纯白（旧实现语义，保留）。
    if (this.bgTexId <= 0 && this.bgCustomId.length === 0 && this.freeBgHex.length === 0) {
      this.freeBgHex = this.settingState.themeColor ?? ''
      this.customBgOn = true
    }
    // 焦点：材质 ⇒ 材质格；自定义纯色 ⇒ 调色盘预览块；其余（推荐色）⇒ 推荐色格
    this.bgFocus = (this.bgTexId > 0 || this.bgCustomId.length > 0)
      ? 'tex' : (this.customBgOn ? 'custom' : 'preset')
    this.applyFreeAppearance(true)
    this.saveCustomBg()
  }

  /**
   * 把「自由那一套」摆回屏幕（背景家族三选一 + 自定义字色）。
   *
   * 背景家族互斥（见 `pickTexture` / `pickCustom`）：有材质走材质管线，否则纯色。
   * @param push 语义同 `applyStandardAppearance` 的同名参数
   */
  private applyFreeAppearance(push: boolean): void {
    if (this.bgTexId > 0 || this.bgCustomId.length > 0) {
      this.applyTextureBg()
      return
    }
    this.applyFreeColor(push)
  }

  /**
   * 「自由」里**背景 = 纯色**的生效路径（推荐色与自定义纯色共用这一条）。
   *
   * ⚠️ 刻意**不走** `applyCustomBg()`：那条读的是调色盘草稿 `customBgR/G/B`，且与
   *   `customBgOn`（"这就是自定义纯色"这个 UI 标志）绑在一起；推荐色属于自由但**不是**
   *   自定义纯色 ⇒ 会画错圈，也会把用户点的推荐色换成草稿色。
   *   这里以 `freeBgHex` 为准，为空（旧记录 / 第一次进自由）才回落到草稿色 —— 与历史一致。
   */
  private applyFreeColor(push: boolean): void {
    let rgb = ReaderCustomBg.parseColor(this.freeBgHex)
    if (rgb === null) {
      rgb = ReaderCustomBg.make(this.customBgR, this.customBgG, this.customBgB)
    }
    const dark: boolean = ReaderCustomBg.isDarkBg(rgb)
    const flipped: boolean = (this.colorMode === 0) !== dark
    this.settingState.themeColor = ReaderCustomBg.hexOf(rgb)
    // 2026-11-04（S2-c 第六批）：自由模式纯色 ⇒ 无背景图（同 applyStandardAppearance）
    this.settingState.themeBgImg = ''
    if (this.fontAuto) {
      this.settingState.fontColor = ReaderCustomBg.contrastFont(rgb)
    } else if (this.freeFontHex.length > 0) {
      // 自定义字色：切日/夜时 `readerSetting.fontColor` 被写成黑/白（并随 pageShow 落盘），
      // 真正的那个"粉字"存在 `freeFontHex` 里 ⇒ 回自由必须从这里拿回来。
      this.settingState.fontColor = this.freeFontHex
    }
    this.settingState.nightMode = dark
    this.colorMode = dark ? 0 : 1
    if (!push) {
      return
    }
    NightMode.setReaderNight(dark)
    if (flipped) {
      this.syncAbilityColorMode()
    }
    this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
    this.readerComponentController.setPageConfig(this.settingForBoundary())
  }

  /** 取"本书记录 → 全局记录"里那条（与进书恢复用同一个解析顺序） */
  private storedCustomBg(): ReaderBgRecord | null {
    const name: string = this.bookData.bookName
    if (name === undefined || name === null || name.length === 0) {
      return null
    }
    return ReaderCustomBg.resolve(name)
  }

  /**
   * 应用一条已保存方案 **V3**（背景家族 × 字色家族，用户原话「点它 = 使用该方案」）。
   *
   * 与 V2 的关键差别（2026-10-06 用户诉求："预设颜色、材质、自定义颜色、材质、预设字色、
   * 自定义字色，全能自由搭配，并且被保存成方案"）：
   *   · 背景按 `bgKind` 分别走 纯色 / 内置材质 / 自定义材质 三条**同源**管线 ——
   *     旧实现无条件 `bgTexId = 0; bgCustomId = ''`，方案一用材质必丢；
   *   · 模糊属背景家族 ⇒ 先摆好 `bgBlurOn/bgBlurRadius` 再下背景（否则会拿旧档位出图）；
   *   · 字色按 `fontKind` 覆盖或拨回自动对比。
   * 背景源不存在（材质文件被删）时**只提示、不动当前背景**，绝不静默换成别的样子。
   */
  /** 方案链路诊断日志（2026-10-07 排查「唯一方案点选不生效」临时埋点，统一 SCHEME 前缀） */
  private schemeLog(m: string): void {
    hilog.info(0x0000, 'testTag', 'SCHEME %{public}s', m)
  }

  private applyScheme(e: SchemeV3): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    // 诊断：stateEqual=true 时 applyComposedBg 的幂等守卫会静默跳过下发（用户看到"点了没反应"）
    const curKey: string = ReaderCustomBg.schemeKeyV3(this.currentScheme())
    this.schemeLog('apply in=' + JSON.stringify(e) + ' inKey=' + ReaderCustomBg.schemeKeyV3(e)
      + ' curKey=' + curKey + ' stateEqual=' + (curKey === ReaderCustomBg.schemeKeyV3(e)))
    // 方案与当前样子完全一致 ⇒ 引擎侧幂等守卫会跳过重排（防闪，见 applyComposedBg），
    // 这里不重摆状态，只补"已生效"的回执 + 把橙圈落到该方案（2026-10-07 用户实测
    // "无论如何选择方案A都没有实际应用"的根因：应用是成功的，只是零反馈）。
    if (curKey === ReaderCustomBg.schemeKeyV3(e)) {
      this.bgFocus = 'scheme'
      this.schemeFocusKey = ReaderCustomBg.schemeKeyV3(e)
      Haptics.tap()
      showMessage('当前已是该方案')
      return
    }
    // 先验目标背景是否还在（自定义材质被删是最常见的失效）
    if (e.bgKind === ReaderCustomBg.BG_KIND_TEX) {
      if (ReaderTexture.byId(ctx, e.texId) === null) {
        this.schemeLog('apply abort: tex missing texId=' + e.texId)
        showMessage('这条方案的材质已不存在')
        return
      }
    } else if (e.bgKind === ReaderCustomBg.BG_KIND_CUSTOM) {
      if (ReaderTexture.customById(ctx, e.customTexId) === null) {
        this.schemeLog('apply abort: custom missing id=' + e.customTexId)
        showMessage('这条方案的自定义材质已被删除')
        return
      }
    } else if (ReaderCustomBg.parseColor(e.bgHex) === null) {
      this.schemeLog('apply abort: bad bgHex=' + e.bgHex)
      return
    }
    // ── 字色家族（先摆好：`applyComposedBg` 只在 fontAuto 时自动对比字色）──────────
    if (e.fontKind === ReaderCustomBg.FONT_KIND_HEX) {
      const f = ReaderCustomBg.parseColor(e.fontHex)
      if (f !== null) {
        this.settingState.fontColor = ReaderCustomBg.hexOf(f)
        this.fontAuto = false
        // 「自由那一套」的字色同步归档：切日/夜后回自由要靠它（2026-10-08）
        this.freeFontHex = ReaderCustomBg.hexOf(f)
      }
    } else {
      this.fontAuto = true
      this.freeFontHex = ''
    }
    // 点方案 = 用自定义那一套 ⇒ 模式归「自由」（2026-10-08 用户口径：一改就算自由）
    this.themeMode = ReaderCustomBg.MODE_FREE
    // ── 背景模糊（属背景家族，随方案一起还原）────────────────────────────────────
    this.bgBlurOn = e.blurOn
    this.bgBlurRadius = ReaderCustomBg.snapBlurTier(e.blurRadius)
    // ── 背景家族 ────────────────────────────────────────────────────────────────
    this.customBgOn = false
    this.customEditOn = false
    this.bgCustomId = ''
    this.bgTexId = 0
    // 自由那一套的背景纯色：材质类方案一律空串（材质优先，见 applyFreeAppearance）
    this.freeBgHex = e.bgKind === ReaderCustomBg.BG_KIND_COLOR ? e.bgHex : ''
    this.customBgTouched = true
    // 焦点：点了方案 ⇒ 「更多方案」按钮持圈，且对应卡片画橙圈（键与列表同源）
    this.bgFocus = 'scheme'
    this.schemeFocusKey = ReaderCustomBg.schemeKeyV3(e)
    Haptics.tap()
    if (e.bgKind === ReaderCustomBg.BG_KIND_TEX) {
      this.bgTexId = e.texId
      this.schemeLog('apply branch TEX texId=' + e.texId + ' -> applyTextureBg')
      this.applyTextureBg()
      return
    }
    if (e.bgKind === ReaderCustomBg.BG_KIND_CUSTOM) {
      this.bgCustomId = e.customTexId
      this.schemeLog('apply branch CUSTOM id=' + e.customTexId + ' -> applyTextureBg')
      this.applyTextureBg()
      return
    }
    const rgb = ReaderCustomBg.parseColor(e.bgHex)
    if (rgb === null) {
      return
    }
    this.customBgR = rgb.r
    this.customBgG = rgb.g
    this.customBgB = rgb.b
    this.schemeFocusBg = ReaderCustomBg.hexOf(rgb)
    this.schemeLog('apply branch COLOR hex=' + ReaderCustomBg.hexOf(rgb) + ' -> applyCustomBg')
    this.applyCustomBg(true)
  }

  /**
   * 把"当前看到的样子"打包成一条 V3 方案（「保存方案」存的就是它）。
   *
   * 背景种类按**当前真正生效**的那个判（三者互斥，见 `pickTexture` / `pickCustom`）：
   * `customBgOn`（自定义纯色）> `bgCustomId`（自定义材质）> `bgTexId`（内置材质）> 纯色。
   * ⚠️ 材质在用时 `themeColor` 只是**整图均色近似**，绝不能拿它当背景色存（旧实现就是这么错的）。
   * ⚠️ 2026-10-08：只有**自由模式**下才认"自由那一套"。在日/夜模式下 `bgTexId/bgCustomId`
   *   **仍然留着自由那一套的材质**（刻意不清零，见 `setStandardMode`），若不加这道门，
   *   在标准白底上按「保存方案」会存成"材质 + 黑字" —— 与屏幕看到的不符。
   */
  private currentScheme(): SchemeV3 {
    let bgKind: number = ReaderCustomBg.BG_KIND_COLOR
    let bgHex: string = this.settingState.themeColor
    let texId: number = 0
    let customTexId: string = ''
    if (this.themeMode !== ReaderCustomBg.MODE_FREE) {
      // 日/夜 = 固定标准色，屏幕现状就是 themeColor 那个纯色
      bgKind = ReaderCustomBg.BG_KIND_COLOR
    } else if (this.customBgOn) {
      bgKind = ReaderCustomBg.BG_KIND_COLOR
      // 推荐色的背景色不在草稿里 ⇒ 优先用 `freeBgHex`（为空才回落屏幕现状）
      bgHex = this.freeBgHex.length > 0 ? this.freeBgHex : this.settingState.themeColor
    } else if (this.bgCustomId.length > 0) {
      bgKind = ReaderCustomBg.BG_KIND_CUSTOM
      customTexId = this.bgCustomId
      bgHex = ''
    } else if (this.bgTexId > 0) {
      bgKind = ReaderCustomBg.BG_KIND_TEX
      texId = this.bgTexId
      bgHex = ''
    } else if (this.freeBgHex.length > 0) {
      // 推荐色背景：既不是自定义纯色，也没材质 ⇒ 取自由那一套记下的纯色
      bgHex = this.freeBgHex
    }
    const freeFont: boolean = this.themeMode === ReaderCustomBg.MODE_FREE
      && !this.fontAuto && this.freeFontHex.length > 0
    return {
      bgKind: bgKind,
      bgHex: bgHex,
      texId: texId,
      customTexId: customTexId,
      blurOn: this.bgBlurOn,
      blurRadius: this.bgBlurRadius,
      fontKind: this.fontAuto ? ReaderCustomBg.FONT_KIND_AUTO : ReaderCustomBg.FONT_KIND_HEX,
      fontHex: this.fontAuto ? '' : (freeFont ? this.freeFontHex : this.settingState.fontColor)
    }
  }

  /** 「保存方案」：问一句再存（存的是**背景家族 + 字色家族**整条，见 ReaderCustomBg V3 说明） */
  /**
   * 本次待存的方案快照（打开确认弹窗时生成）——
   * 保证"弹窗里预览什么，落盘的就是什么"，不受弹窗期间状态波动影响。
   */
  private pendingScheme: SchemeV3 | null = null
  private openSaveSchemeDialog(): void {
    // 快照"当前正在用的样子"：背景种类 + 模糊档位 + 字色（V3：不再拿材质均色冒充背景色）
    const s: SchemeV3 = this.currentScheme()
    this.pendingScheme = s
    this.schemeLog('saveDialog snapshot=' + JSON.stringify(s))
    const dlg = new CustomDialogController({
      builder: ReaderSaveSchemeDialog({
        bgKind: s.bgKind,
        bgHex: s.bgHex,
        texId: s.texId,
        customTexId: s.customTexId,
        blurOn: s.blurOn,
        blurRadius: s.blurRadius,
        fontHex: s.fontKind === ReaderCustomBg.FONT_KIND_HEX ? s.fontHex : '',
        onConfirm: (): void => {
          this.commitScheme()
          // ⚠️ 关闭权在页面侧（真机日志定位：弹窗内 controller?.close() 曾失灵，
          //   页面持有的 controller 从未失手，见弹窗文件内说明）
          this.saveSchemeDialog?.close()
        },
        onCancel: (): void => {
          this.saveSchemeDialog?.close()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '86%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `ReaderSaveSchemeDialog`
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    })
    this.saveSchemeDialog = dlg
    DialogHost.openIf(dlg)
  }

  /** 每次新建的控制器（与 `sleepDialog` 同理：弹窗参数不支持动态更新） */
  private saveSchemeDialog: CustomDialogController | null = null

  /** 「更多材质」弹窗控制器（2026-09-25 新增，每次打开新建，参数不支持动态更新） */
  private texDialog: CustomDialogController | null = null

  /** 打开「更多材质」弹窗（rawfile 里全部 texture_三位.jpg，见 ReaderTextureDialog） */
  private openTexDialog(): void {
    this.settingDialog.close()
    this.texDialog = new CustomDialogController({
      builder: ReaderTextureDialog({
        currentId: this.bgTexId,
        currentCustomId: this.bgCustomId,
        onPick: (id: number): void => {
          this.pickTexture(id)
        },
        onPickCustom: (id: string): void => {
          this.pickCustom(id)
        },
        onChanged: (): void => {
          this.customTexSeq++
          // 删除了正在用的自定义背景 ⇒ 回落纯色
          const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
          if (this.bgCustomId.length > 0 && ReaderTexture.customById(ctx, this.bgCustomId) === null) {
            this.bgCustomId = ''
            // 2026-11-04（S2-c 第六批）：在用的自定义背景被删 ⇒ 清背景图（走模型）
            this.settingState.themeBgImg = ''
            this.applyCustomBg(true)
          }
        },
        onClose: (): void => {
          this.texDialog?.close()
          this.texDialog = null
          this.reopenSettings()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '88%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `ReaderTextureDialog`
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        this.texDialog = null
        this.reopenSettings()
      }
    })
    DialogHost.openIf(this.texDialog)
  }

  /** 「更多方案」弹窗控制器（2026-09-25 新增，每次打开新建，参数不支持动态更新） */
  private schemeDialog: CustomDialogController | null = null

  /** 打开「更多方案」弹窗（全部已存方案，四列网格，见 ReaderSchemeDialog） */
  private openSchemeDialog(): void {
    this.settingDialog.close()
    this.schemeLog('openDialog focus=' + this.bgFocus + ' key=' + this.schemeFocusKey
      + ' list=' + JSON.stringify(ReaderCustomBg.loadSchemesV3()))
    this.schemeDialog = new CustomDialogController({
      builder: ReaderSchemeDialog({
        focusKey: this.bgFocus === 'scheme' ? this.schemeFocusKey : '',
        onPick: (e: SchemeV3): void => {
          this.applyScheme(e)
        },
        onClose: (): void => {
          this.schemeDialog?.close()
          this.schemeDialog = null
          this.reopenSettings()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '88%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `ReaderSchemeDialog`
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        this.schemeDialog = null
        this.reopenSettings()
      }
    })
    DialogHost.openIf(this.schemeDialog)
  }

  /** 「VIP 购买」弹窗控制器（2026-09-28 会员化：免费点锁定功能 → 本弹窗） */
  private vipDialog: CustomDialogController | null = null

  /** 打开 VIP 弹窗（先收设置面板，关闭后 reopenSettings——与字体/材质弹窗同款协调） */
  private openVipDialog(): void {
    this.settingDialog.close()
    this.vipDialog = new CustomDialogController({
      builder: VipDialog({
        dark: this.colorMode == 0,
        vipOwned: VipManager.isVip(),
        // ★ 2026-11-02：阅读器宿主 ⇒ 让 `VipDialog` 自己按阅读器亮暗画顶栏同款实底。
        //   不传时默认 `false` = 保持书架/我的等宿主的老行为（材质由宿主 options 提供）。
        readerPanel: true,
        onClose: (): void => {
          this.vipDialog?.close()
          this.vipDialog = null
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '88%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `VipDialog`
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        this.vipDialog = null
        this.reopenSettings()
      }
    })
    DialogHost.openIf(this.vipDialog)
  }

  /** 「保存方案」确认后落盘（数据取 `openSaveSchemeDialog` 的快照，见 V3 说明） */
  private commitScheme(): void {
    const s: SchemeV3 | null = this.pendingScheme
    if (s === null) {
      return
    }
    const r: string = ReaderCustomBg.addSchemeV3(s)
    this.schemeLog('commit result=' + r + ' snapshot=' + JSON.stringify(s))
    if (r === 'ok') {
      this.refreshSavedSchemes()
      showMessage('方案已保存')
    } else if (r === 'dup') {
      showMessage('这个方案已经保存过了')
    } else {
      showMessage(`最多保存 ${ReaderCustomBg.MAX_SCHEMES} 个方案，请先删掉几个`)
    }
  }

  /** 删掉一个保存的方案（右上角小 X）。只删清单，**不动**当前正在用的背景 */
  private removeScheme(e: SchemeV3): void {
    ReaderCustomBg.deleteSchemeV3(e)
    this.refreshSavedSchemes()
    showMessage('已删除')
  }

  private refreshSavedSchemes(): void {
    this.savedSchemes = ReaderCustomBg.loadSchemesV3()
  }

  /** 组装一条持久化记录（= 「自由那一套」完整外观 + **当前生效的模式**） */
  private customBgRecord(): ReaderBgRecord {
    return {
      on: this.customBgOn,
      r: this.customBgR,
      g: this.customBgG,
      b: this.customBgB,
      prevTheme: this.customBgPrevTheme,
      prevFont: this.customBgPrevFont,
      prevNight: this.customBgPrevNight,
      texId: this.bgTexId,
      fontAuto: this.fontAuto,
      blurOn: this.bgBlurOn,
      blurRadius: this.bgBlurRadius,
      customTexId: this.bgCustomId,
      // 三模式（2026-10-08）：模式 + 自由那一套的背景纯色/自定义字色。
      // ⚠️ 这三项与"屏幕现状"无关：日/夜时也要写回**自由那一套**，否则回来是空的。
      mode: this.themeMode,
      bgHex: this.freeBgHex,
      fontHex: this.freeFontHex
    }
  }

  /** 按书落盘（书名取不到时**不写**，绝不写出一条没有归属的记录） */
  private saveCustomBg(): void {
    const name: string = this.bookData.bookName
    if (name === undefined || name === null || name.length === 0) {
      return
    }
    ReaderCustomBg.saveBook(name, this.customBgRecord())
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 字体管理（2026-09-26 新增）：库 = ReaderFontLib，弹窗 = ReaderFontDialog。
  // 「当前用哪支字体」随 readerSetting.fontName/fontPath **按书**持久化（现有机制，
  // migrateReaderSetting 打开时纠正/注册）；加粗走官方 fontWeight（400/700，d.ets:93-99）。
  // ══════════════════════════════════════════════════════════════════════════

  /** 应用字体（弹窗回调）：写 readerSetting → 引擎重排 → 高亮标尺重算 */
  private applyFont(name: string, path: string): void {
    this.markFontOverride()
    // 2026-11-04（S2-c）：字体族名/路径真源已迁到模型（`ReadSettingState.fontName/fontPath`）
    this.settingState.fontName = name
    this.settingState.fontPath = path
    this.readerComponentController.setPageConfig(this.settingForBoundary())
    // ★★ 关键修复（2026-10-20）：ArkUI 侧必须**同步注册**新族名 ★★
    // 缺陷现场：这里原来只有上面三行 —— 引擎拿到了 `fontName/fontPath`（它自己按
    // `resourceRequest` 向应用要字体字节），所以**仿真/横滑正常**；但 ArkUI 原生文本
    // （滚动层 / 沉浸层 / 测量通道）靠 `.fontFamily(name)` 解析族名，**没注册就回落系统
    // 默认字形** ⇒ 表现为「上下滚动模式下自定义字体失效、且比其它模式更黑」。
    // `registerFont` 是异步生效的（SDK 返回 void，无完成回调），所以注册完成后
    // 还要逼一次重排：`fontSerial++` 会改变滚动层的行键 ⇒ `LazyForEach` 重建可见行
    // ⇒ 新字形才真正落到屏幕上。
    // ⚠️ 注册用的是 **ArkUI 族名**（`arkFontName()` 翻译过），不是引擎族名：
    //   引擎名「鸿蒙黑体」在 ArkUI 里解析不到（真机 1s 超时），注册它等于白等一轮。
    ReaderFontLib.ensureRegistered(this.getUIContext(), arkFontName(this.projectSetting()), path, (): void => {
      this.fontSerial++
      this.updateHighlight()
    })
    this.updateHighlight()
  }

  private applyFontSize(v: number): void {
    this.markFontOverride()
    // 2026-11-04（S2-c 样板）：字号的真源已迁到 `@ObservedV2` 模型；
    //   `rsProjection.fontSize` 只是给纯函数入参用的**纯数据副本**（S2-c(11) 起页面读点已全改读模型），
    //   渲染刷新仍靠下面的 `fontSerial++`（与改造前同一机制）。
    this.settingState.fontSize = Math.round(v)
    this.readerComponentController.setPageConfig(this.settingForBoundary())
    // 自绘层重排：上下档 LazyForEach 的行键是 `${key}-f${fontSerial}`
    // （ReaderScrollView.ets:748-753）；不 ++ 就不会重建 ⇒ 字号看着"死的"。
    // 无动画档同时靠 fontSize 的 @Watch 重排。
    this.fontSerial++
    this.schedulePersistReaderSetting()
    // 页码估算随排版变（纯算术，零扫描）
    this.refreshBookPageNo()
    this.updateHighlight()
  }

  private applyLineHeight(v: number): void {
    this.markFontOverride()
    // 2026-11-04（S2-c）：行距真源同字号一样已在模型（`ReadSettingState.lineHeight`）。
    this.settingState.lineHeight = Math.round(v * 10) / 10
    this.readerComponentController.setPageConfig(this.settingForBoundary())
    this.fontSerial++
    this.schedulePersistReaderSetting()
    // 页码估算随排版变（纯算术，零扫描）
    this.refreshBookPageNo()
    this.updateHighlight()
  }

  /**
   * 排版设置落盘（300ms 防抖）。
   *
   * 为什么必须补：`ReaderSetting_<书名>` 原来只在 `migrateReaderSetting` / `pageShow` /
   * `switchReadMode` 三处落盘；自绘两档（上下/无动画）不产生 `pageShow`
   * ⇒ 在自绘档改字号/行距，退出重进读回旧值（真机复现）。
   * 滑条是连续回调，不能每帧写盘 ⇒ 防抖。
   */
  private settingPersistTimer: number = -1

  private schedulePersistReaderSetting(): void {
    if (this.settingPersistTimer >= 0) {
      clearTimeout(this.settingPersistTimer)
    }
    this.settingPersistTimer = setTimeout((): void => {
      this.settingPersistTimer = -1
      this.persistReaderSettingNow()
    }, 300)
  }

  private persistReaderSettingNow(): void {
    const nm: string = this.bookData.bookName
    if (nm === undefined || nm === null || nm.length === 0) {
      return
    }
    PreferencesUtil.putSync(`ReaderSetting_${nm}`, this.settingForBoundary())
  }

  // ── 全书页码（2026-10-31）：信息窗「xx / xx」的数据源 ─────────────────────
  // 口径 = 纯估算（方案 A，2026-10-31）：全书字数 ÷ 每页字数 + 本章字符偏移，
  // 不做逐字排版、不扫全书；字号/行距变化只改两个除数。
  private bookPageStyle(): LineStyle {
    const s: LineStyle = new LineStyle();
    const ctx = this.getUIContext();
    s.fontSizePx = ctx.fp2px(this.settingState.fontSize);
    s.lineHeightPx = ctx.fp2px(scrollLineHeightFp(this.projectSetting()));
    s.letterSpacingPx = ctx.fp2px(LETTER_SPACING_FP);
    s.gapPx = ctx.fp2px(this.settingState.fontSize) * SCROLL_PARA_GAP_EM;
    s.widthPx = ctx.vp2px(this.textAreaWidthVp());
    s.pageHeightPx = Math.max(1, this.settingState.viewPortHeight
      - ctx.vp2px(scrollTopInsetVp() + scrollBottomInsetVp()));
    s.fontFamily = scrollFontFamily(this.projectSetting());
    s.fontWeight = this.settingState.fontWeight + scrollWeightOffset(this.projectSetting());
    s.fontPath = this.scrollFontPath();
    return s;
  }

  // ── 全书页码（纯估算，2026-10-31 方案 A）──────────────────────────────────
  // 口径：总页数 = 全书字数 ÷ 每页字数；当前页 = 前面章节估算页数 + 本章字符偏移 ÷ 每页字数。
  // 全书字数来自 Books.fileSize/wordCount（O(1)），当前章只读一次（~7KB，换章才读），
  // 字号/行距变化只改两个除数 —— 零扫描、零排版、不进开书路径。
  private estSpine: number = -1
  private estChapterChars: number = 0
  private estNodeStart: number[] = []

  /** 清空估算章缓存（换书时调用） */
  private resetPageEstimate(): void {
    this.estSpine = -1
    this.estChapterChars = 0
    this.estNodeStart = []
    this.bookPageCur = 0
    this.bookPageTotal = 0
  }

  /** 位置/排版变化后刷新「全书 xx / xx」——纯估算，不扫全书 */
  private async refreshBookPageNo(): Promise<void> {
    if (!this.infoWinPageNoShow) {
      return
    }
    const r = this.session.pageRange
    if (r === null || this.BookHandler === null) {
      return
    }
    await this.refreshBookPageEstimate(r)
  }

  /** 当前章只读一次（换章才读），算本章字符偏移；翻页/调字号只做算术 */
  private async ensureEstimateChapter(spine: number): Promise<void> {
    if (this.estSpine === spine) {
      return
    }
    this.estSpine = spine
    this.estChapterChars = 0
    this.estNodeStart = []
    const h = this.BookHandler
    if (h === null || spine < 0) {
      return
    }
    try {
      const content: string = await h.getSpineItemContent(spine)
      const catalog = h.getCatalogList() ?? []
      const title = spine < catalog.length ? (catalog[spine].catalogName ?? '') : ''
      const cn = buildChapterNodes(content, title)
      this.estChapterChars = Math.max(1, cn.plain.length)
      this.estNodeStart = cn.nodeStart
    } catch (e) {
      this.estChapterChars = 0
      this.estNodeStart = []
    }
  }

  private async refreshBookPageEstimate(r: PageRange): Promise<void> {
    await this.ensureEstimateChapter(r.spine)
    const style: LineStyle = this.bookPageStyle()
    const ch: number = style.fontSizePx > 0
      ? Math.max(1, Math.floor(style.widthPx / Math.max(1, style.fontSizePx + style.letterSpacingPx)))
      : 1
    const lines: number = style.lineHeightPx > 0
      ? Math.max(1, Math.floor(style.pageHeightPx / style.lineHeightPx))
      : 1
    const perPage: number = Math.max(1, ch * lines)
    let chars: number = 0
    const wc: string = this.bookData.wordCount ?? ''
    const m = wc.match(/\d+(\.\d+)?/)
    if (m !== null) {
      chars = Number(m[0])
      if (wc.indexOf('万') >= 0) {
        chars *= 10000
      }
    }
    if (chars <= 0 && (this.bookData.fileSize ?? 0) > 0) {
      chars = (this.bookData.fileSize ?? 0) / 2.7
    }
    if (chars <= 0) {
      return
    }
    const total: number = Math.max(1, Math.round(chars / perPage))
    const spines: number = this.BookHandler?.getSpineList().length ?? 0
    // 前面章节按章比例估；本章内按字符偏移估（换章才读当前章）
    let before: number = 0
    if (spines > 0) {
      before = total * Math.min(0.999, Math.max(0, r.spine / spines))
    }
    let inChapter: number = 0
    if (this.estChapterChars > 0 && spines > 0) {
      const start: number = (r.startNode >= 0 && r.startNode < this.estNodeStart.length)
        ? this.estNodeStart[r.startNode] : 0
      const off: number = Math.min(this.estChapterChars, Math.max(0, start + Math.max(0, r.startChar)))
      inChapter = (total / spines) * (off / this.estChapterChars)
    }
    this.bookPageCur = Math.max(1, Math.min(total, Math.round(before + inChapter) || 1))
    this.bookPageTotal = total
  }

  /**
   * 用户在本书动了排版（字体/字号/行距）⇒ 本书登记为"字体覆盖"：
   * 「同步全局」时登记表清空，所有书回落全局排版（与背景家族的覆盖表同语义）。
   * 每个页面实例只登记一次（滑条拖动是连续回调，不能每帧写盘）。
   */
  private fontOverrideMarked: boolean = false

  private markFontOverride(): void {
    if (this.fontOverrideMarked) {
      return
    }
    this.fontOverrideMarked = true
    const name: string = this.bookData.bookName
    if (name !== undefined && name !== null && name.length > 0) {
      ReaderFontLib.addFontOverride(name)
    }
  }

  /**
   * 弹窗协调（2026-09-26，用户需求）：开子弹窗先关父弹窗（设置面板），子弹窗关闭再
   * 恢复父弹窗 —— 避免"三层弹窗叠罗汉"。双方都用 SPRING_FAST 弹簧，出入场在同一种
   * 节奏里交接（独立 dialog controller 做不到逐帧 30% 对齐，这是框架边界，观感已协调）。
   */
  private reopenSettings(): void {
    DialogHost.openIf(this.settingDialog)
  }

  /** 字体管理弹窗：controller 每次新建（与「更多材质/保存方案」同款，参数不支持动态更新） */
  private fontDialog: CustomDialogController | null = null

  private openFontDialog(): void {
    if (this.fontDialog !== null) {
      this.fontDialog.close()
      this.fontDialog = null
    }
    this.settingDialog.close()
    this.fontDialog = new CustomDialogController({
      builder: ReaderFontDialog({
        initFontSize: Math.round(this.settingState.fontSize),
        initLineHeight: this.settingState.lineHeight,
        curFontName: this.settingState.fontName,
        onFontSize: (v: number): void => this.applyFontSize(v),
        onLineHeight: (v: number): void => this.applyLineHeight(v),
        onFont: (name: string, path: string): void => this.applyFont(name, path),
        onClose: (): void => {
          this.fontDialog?.close()
          this.fontDialog = null
          this.reopenSettings()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '86%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `ReaderFontDialog`
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        this.fontDialog = null
        this.reopenSettings()
      }
    })
    DialogHost.openIf(this.fontDialog)
  }

  /**
   * 把「保存」按钮确认的背景色**真正生效**：写进 `ReaderSetting` 并让 ReaderKit 重排。
   *
   * 写哪些字段（官方文档 `…/修改阅读设置/自定义页面背景/reader-setting-background` 原文）：
   *   「单独设置背景色。如果有设置背景图片的情况下，背景色通常用于仿真翻页时背面主题色的绘制。
   *     **否则，背景色还会用于渲染阅读页的背景色。**」
   *   ⇒ `themeColor = 选中的颜色`、`themeBgImg = ''`（纯色渲染路径）。
   *
   * 字色 / 夜间模式：同文档原文「更改页面背景色，可能会涉及到字体颜色和深色模式的适配。…」
   *   ⇒ `nightMode` 永远按背景亮度摆正（日夜必须跟底色一致，否则仿真翻页错乱）；
   *     `fontColor` 只在 `fontAuto = true` 时自动对比 —— 用户手动选过字色（推荐字色行 /
   *     自定义字色保存）后 `fontAuto = false`，自动对比**停手**，尊重用户的选择。
   *
   * @param commit true = 按「保存」确认（落盘）；false = 进模式等内部收口（也落盘）
   */
  private applyCustomBg(commit: boolean): void {
    const rgb = ReaderCustomBg.make(this.customBgR, this.customBgG, this.customBgB)
    this.settingState.themeColor = ReaderCustomBg.hexOf(rgb)
    // 2026-11-04（S2-c 第六批）：自定义纯色 ⇒ 无背景图（走模型）
    this.settingState.themeBgImg = ''
    const dark: boolean = ReaderCustomBg.isDarkBg(rgb)
    // 只有"日/夜真的翻了"才去动 Ability 配色：`NightMode.sync()` 会调
    // `ctx.setColorMode()`（一次系统级重涂），绝不能每帧调。
    const flipped: boolean = (this.colorMode === 0) !== dark
    if (this.fontAuto) {
      this.settingState.fontColor = ReaderCustomBg.contrastFont(rgb)
    }
    this.settingState.nightMode = dark
    this.colorMode = dark ? 0 : 1
    NightMode.setReaderNight(dark)
    if (flipped) {
      this.syncAbilityColorMode()
    }
    const now: number = Date.now()
    if (commit || now - this.customBgAppliedAt >= CUSTOM_BG_APPLY_GAP_MS) {
      this.customBgAppliedAt = now
      this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
      this.readerComponentController.setPageConfig(this.settingForBoundary())
    }
    if (commit) {
      this.customBgTouched = true
      this.saveCustomBg()
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 材质背景（2026-09-25）：**背景家族**的一员（纯材质，混合模式已按用户要求拆除）
  //
  // 用户原话：「取消材质混合，没用，直接取消，自定义就是自定义，背景就是背景
  //   （包括材质），区分开。」
  //
  // 生效路径（官方文档取证见 `ReaderTexture.ets` 文件头）：
  //   合成图（按屏幕比例居中裁切）→ 沙箱缓存 → `readerSetting.themeBgImg = 路径`
  //   → `setPageConfig`。`themeColor` 同步设为**整图均色**（官方原文：
  //   「设置背景图片。需要同时设置与背景图片相近的主题颜色，用于仿真翻页时背面主题色的绘制」）。
  //   `nightMode` 按均色亮度摆正；字色只在 `fontAuto` 时自动对比。
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 材质背景的真正生效入口（选中材质时走这里）。
   *
   * 幂等设计（治"每次进设置页闪一下"）：`themeBgImg` 已是目标缓存路径且配色没变时
   * **跳过 setPageConfig** —— 引擎重设同一张图会触发一次可见的重绘闪动。
   */
  private applyTextureBg(): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    this.schemeLog('applyTextureBg bgTexId=' + this.bgTexId + ' bgCustomId=' + this.bgCustomId
      + ' customBgOn=' + this.customBgOn)
    // ── 自定义背景分支（2026-09-27）：来源=沙箱文件，合成/均色/模糊与材质同管线 ──
    if (this.bgCustomId.length > 0) {
      const src = ReaderTexture.customById(ctx, this.bgCustomId)
      if (src === null) {
        this.schemeLog('applyTextureBg custom missing -> 回落纯色')
        // 源图已被删除 ⇒ 回落纯色，绝不让页面挂死
        this.bgCustomId = ''
        // 2026-11-04（S2-c 第六批）：源图已被删除 ⇒ 清背景图并回落纯色（走模型）
        this.settingState.themeBgImg = ''
        this.applyCustomBg(true)
        return
      }
      ReaderTexture.composedPathSrc(ctx, src.path, 'c' + this.bgCustomId,
        display.getDefaultDisplaySync().width, display.getDefaultDisplaySync().height)
        .then((res: ComposeResult): void => { this.applyComposedBg(ctx, res) })
      this.customBgTouched = true
      this.saveCustomBg()
      return
    }
    const tex = ReaderTexture.byId(ctx, this.bgTexId)
    if (tex === null || this.bgTexId <= 0) {
      // 2026-11-04（S2-c 第六批）：材质 id 非法/不存在 ⇒ 清背景图并回落纯色（走模型）
      this.settingState.themeBgImg = ''
      this.applyCustomBg(true)
      return
    }
    ReaderTexture.composedPath(ctx, this.bgTexId,
      display.getDefaultDisplaySync().width, display.getDefaultDisplaySync().height)
      .then((res: ComposeResult): void => { this.applyComposedBg(ctx, res) })
    this.customBgTouched = true
    this.saveCustomBg()
  }

  /**
   * 材质/自定义背景**共用的下游**（2026-09-27 从 applyTextureBg 抽出）：
   * 均色配色 → 字色/夜间联动 → （背景模糊：注入 CSS 版加粗同款分档缓存）
   * → 幂等检查 → setPageConfig → 后台预生成模糊档。
   */
  private async applyComposedBg(ctx: common.UIAbilityContext, res: ComposeResult): Promise<void> {
    if (this.disposed) {
      return
    }
    const avgHex = ReaderCustomBg.hexOf(res.avg)
    const dark: boolean = ReaderCustomBg.isDarkBg(res.avg)
    const flipped: boolean = (this.colorMode === 0) !== dark
    // 字色：自动对比优先；用户手动选过字色时用**自由那一套记下的**字色（`freeFontHex`），
    // 它为空（旧记录 / 从没手选过）才沿用屏幕现状 `readerSetting.fontColor`（2026-10-08）。
    const nextFont = this.fontAuto
      ? ReaderCustomBg.contrastFont(res.avg)
      : (this.freeFontHex.length > 0 ? this.freeFontHex : this.settingState.fontColor)
    // ── 背景模糊（2026-09-26）：把高斯模糊"洗进"图里再交给引擎 ──────────────
    // 真机实测引擎画布不透底（透明主题色 = 黑屏，见 bgBlurOn 注释），故在**给图
    // 之前**按当前档位模糊（分档磁盘缓存：命中零等待，未命中现场生成一次）。
    // 模糊失败回落原图 —— 绝不让页面黑屏。模糊不改变平均色 ⇒ 字色/夜间逻辑复用 res.avg。
    let finalPath: string = res.path
    if (res.path.length > 0 && this.bgBlurOn) {
      finalPath = await ReaderTexture.blurredPath(ctx, res.path, this.bgBlurRadius)
      if (finalPath.length === 0) {
        finalPath = res.path
      }
      // await 期间页面可能已销毁
      if (this.disposed) {
        return
      }
    }
    // 幂等：最终图路径 + 配色全都没变 ⇒ 不再下发 setPageConfig（防闪）
    this.schemeLog('composed in res=' + res.path + ' final=' + finalPath
      + ' avg=' + ReaderCustomBg.hexOf(res.avg) + ' nextFont=' + nextFont + ' dark=' + dark
      + ' | cur img=' + this.settingState.themeBgImg + ' color=' + this.settingState.themeColor
      + ' font=' + this.settingState.fontColor + ' night=' + this.settingState.nightMode)
    if (finalPath.length > 0 && this.settingState.themeBgImg === finalPath
      && this.settingState.themeColor === avgHex
      && this.settingState.fontColor === nextFont
      && this.settingState.nightMode === dark) {
      this.schemeLog('composed IDEMPOTENT-SKIP: 状态已等于目标（点方案时=该方案本已生效）')
      return
    }
    this.settingState.themeBgImg = finalPath
    this.settingState.themeColor = avgHex
    this.settingState.fontColor = nextFont
    this.settingState.nightMode = dark
    this.colorMode = dark ? 0 : 1
    NightMode.setReaderNight(dark)
    if (flipped) {
      this.syncAbilityColorMode()
    }
    this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
    this.readerComponentController.setPageConfig(this.settingForBoundary())
    // ── 后台预生成全部 5 档（含当前档，磁盘命中零成本）⇒ 之后拖动条切档零等待 ──
    if (this.bgBlurOn && finalPath.length > 0) {
      ReaderTexture.preGenerateTiers(ctx, res.path)
    }
  }

  /**
   * 用户点了一个材质格（背景家族）：**不再**顺手打开自定义颜色（用户质问的原话：
   * 「点击材质，自定义背景色一定会被打开，这是为什么？」）。若自定义颜色正开着，
   * 点材质 = 退出自定义颜色、落到该材质。
   */
  private pickTexture(id: number): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    if (ReaderTexture.byId(ctx, id) === null) {
      return
    }
    this.bgCustomId = ''
    this.bgTexId = id
    if (this.customBgOn) {
      // 材质与自定义颜色互斥（同一时间背景只能是一种）：退出自定义，材质顶上
      this.customBgOn = false
    }
    // 选材质 = 用户改了自己的那一套 ⇒ 模式归「自由」，且自由那一套的背景不再是纯色
    this.themeMode = ReaderCustomBg.MODE_FREE
    this.freeBgHex = ''
    // 点材质 = 明确选了背景 ⇒ 调色盘收起（纯编辑态）
    this.customEditOn = false
    this.customBgTouched = true
    // 焦点：点了材质 ⇒ 圈落到这一格
    this.bgFocus = 'tex'
    Haptics.tap()
    this.applyTextureBg()
  }

  /**
   * 点了自定义背景格（2026-09-27，背景家族）：应用这张图，语义与 pickTexture 完全一致
   * （退出自定义颜色、焦点落到格子、走同一合成管线）。
   */
  private pickCustom(id: string): void {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    if (ReaderTexture.customById(ctx, id) === null) {
      return
    }
    this.bgCustomId = id
    this.bgTexId = 0
    if (this.customBgOn) {
      this.customBgOn = false
    }
    // 选自定义材质 = 用户改了自己的那一套 ⇒ 模式归「自由」，背景不再是纯色
    this.themeMode = ReaderCustomBg.MODE_FREE
    this.freeBgHex = ''
    // 点自定义材质 = 明确选了背景 ⇒ 调色盘收起（纯编辑态）
    this.customEditOn = false
    this.customBgTouched = true
    this.bgFocus = 'tex'
    Haptics.tap()
    this.applyTextureBg()
  }

  /**
   * 设置面板里那个「自定义颜色」开关。
   *
   * ⚠️ 2026-10-06 修正（用户实测）：「点击自定义颜色开关，开启后无论是什么背景，都会被强制
   *   改成自定义颜色背景，此处不对，我们明明有逻辑，**用户手动取色之后，点击保存才生效**」。
   *   ⇒ 开开关**只展开调色盘**（`customEditOn = true`），背景一个字节都不动；
   *     真正生效只走「保存」（`commitCustomColor` → `applyCustomBg(true)` → `customBgOn = true`）。
   *   ⇒ 关开关 = 收起调色盘；若此前**已应用**过自定义色，再把背景原样还回去
   *     （材质 / 自定义材质顶回来，否则恢复"进入编辑前"的推荐色快照）。
   *   ⚠️ 唯一"开关一开即生效"的路径是底栏三态按钮的**自由模式**（`enterFreeMode`，
   *     那是用户明确要的"自由"语义），与这里的编辑开关不是一回事。
   */
  private toggleCustomBg(on: boolean): void {
    this.customBgTouched = true
    if (on) {
      this.customEditOn = true
      // 快照"进入编辑前"的背景：关掉时原样还回去（材质/推荐色都不丢）。
      // ⚠️ 2026-10-08：日/夜模式下 `customBgOn` 可能仍留着"自由那一套 = 自定义纯色"的
      //   标记（模式切换**刻意不清**它），所以这里必须**同时判模式** —— 否则在标准白底上
      //   展开调色盘不会拍快照，之后关开关会还原成更早的一套（跨模式串味）。
      if (this.themeMode !== ReaderCustomBg.MODE_FREE || !this.customBgOn) {
        this.customBgPrevTheme = this.settingState.themeColor
        this.customBgPrevFont = this.settingState.fontColor
        this.customBgPrevNight = this.settingState.nightMode
      }
      // 草稿起点 = 记录里存着的色值（第一次进则沿用当前主题色，见 `restoreCustomBg`）
      const rec = this.storedCustomBg()
      if (rec !== null) {
        this.customBgR = rec.r
        this.customBgG = rec.g
        this.customBgB = rec.b
      }
      // ⚠️ 这里**不设 `bgFocus`**：圈 = 最后一次被明确确认的东西（见 `isPresetSelected`
      //   注释），仅仅展开调色盘不算确认 —— 按「保存」才落圈。
      return
    }
    this.customEditOn = false
    // ⚠️ 2026-10-08：只有在**自由模式且背景就是自定义纯色**时才有"还原"这回事。
    //   日/夜模式下 `customBgOn` 只是自由那一套的存档标记，此刻屏幕上没有自定义纯色
    //   ⇒ 关开关只收起调色盘，绝不动标准白/黑（否则一切亮色就被拽回自定义色）。
    if (this.themeMode !== ReaderCustomBg.MODE_FREE || !this.customBgOn) {
      // 只是编辑态（从没保存过）/ 当前是日/夜 ⇒ 关掉无需还原任何东西：背景一直是原样
      return
    }
    this.customBgOn = false
    // ⚠️ 自定义材质（`bgCustomId`）也必须在这里顶回来 —— 旧写法只判 `bgTexId > 0`，
    //   用自定义材质时会掉进 `restorePrevBackground()`（它把 `themeBgImg` 清空）⇒ 材质丢。
    if (this.bgTexId > 0 || this.bgCustomId.length > 0) {
      // 关掉自定义颜色 ⇒ 上次选的材质（背景家族）顶回来（"设置不丢"）
      this.bgFocus = 'tex'
      this.applyTextureBg()
      return
    }
    // 2026-09-25 用户五轮反馈：「点击关闭自定义颜色，现在正在用的自定方案也会被重置，
    //   这个不对，不应该直接被杀死，因为**已经保存的方案是既定的**，不是随意支配的孩子」
    // ⇒ 不再跳标准白/黑，而是**恢复进入自定义之前的那套背景**（prev* 快照原样回来）。
    this.restorePrevBackground()
  }

  /**
   * 恢复「进入自定义颜色之前」的背景（toggleCustomBg(false) 专用）。
   *
   * 开自定义那一刻快照的 prev*（themeColor/fontColor/nightMode）原样还原：
   * 之前用的是保存方案就回到方案、是推荐色就回推荐色 —— 方案是"既定的成年人"，
   * 不被自定义开关随意支配（用户原话）。
   * ⚠️ 「日/夜」三模式按钮仍走 `setStandardMode`（那是明确的白/黑选择，不受影响）。
   */
  private restorePrevBackground(): void {
    const rgb = ReaderCustomBg.parseColor(this.customBgPrevTheme)
    if (rgb === null) {
      // 快照解析不了（极端脏数据）⇒ 退回旧兜底
      this.setStandardMode(this.customBgPrevNight)
      return
    }
    this.settingState.themeColor = ReaderCustomBg.hexOf(rgb)
    // 2026-11-04（S2-c 第六批）：恢复 prev 那一套 = 纯色 ⇒ 无背景图（走模型）
    this.settingState.themeBgImg = ''
    this.settingState.nightMode = this.customBgPrevNight
    this.settingState.fontColor = this.fontAuto
      ? ReaderCustomBg.contrastFont(rgb)
      : this.customBgPrevFont
    this.colorMode = this.customBgPrevNight ? 0 : 1
    // 模式与"自由那一套"同步收口（2026-10-08）：开关关掉 = 屏幕回到 prev* 那一套
    // ⇒ 模式/记录必须跟着走，否则按钮文案与下次进书会与眼睛看到的不一致
    //   （恢复了标准白/黑却仍标着"自由"，或反过来）。标准白/黑 ⇒ 日/夜，其余 ⇒ 自由。
    const hex: string = ReaderCustomBg.hexOf(rgb)
    const std: boolean = ReaderCustomBg.isStandardTheme(hex)
    this.themeMode = std
      ? (ReaderCustomBg.isDarkBg(rgb) ? ReaderCustomBg.MODE_NIGHT : ReaderCustomBg.MODE_DAY)
      : ReaderCustomBg.MODE_FREE
    this.freeBgHex = std ? '' : hex
    if (!this.fontAuto) {
      // prev 那一套的字色（可能为空串 ⇒ `applyFreeColor` 会沿用屏幕现状，安全回落）
      this.freeFontHex = this.customBgPrevFont
    }
    NightMode.setReaderNight(this.customBgPrevNight)
    this.syncAbilityColorMode()
    // 焦点：恢复色恰好是最后一次应用的方案 ⇒ 圈落回「更多方案」按钮；否则落推荐色
    this.bgFocus = (this.schemeFocusBg.length > 0
      && this.schemeFocusBg === hex) ? 'scheme' : 'preset'
    this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
    this.readerComponentController.setPageConfig(this.settingForBoundary())
    this.customBgTouched = true
    this.saveCustomBg()
  }

  /**
   * 用户点了某个**推荐色** ⇒ 落到该推荐色。
   * 材质标记清零（推荐色与材质同属背景家族，互斥）。
   *
   * ⚠️ 2026-10-08：点推荐色也是"用户改了自己的那一套" ⇒ **模式归自由**（用户原话
   *   「选择了推荐色…就不算是真正的日间夜间了…一旦更改了，就算自由」），并把
   *   背景纯色/字色一并归档到 `freeBgHex/freeFontHex`（切日/夜后回自由要靠它们）。
   *   本方法现在由推荐色格**无条件**调用（旧实现只在 `customBgOn || customEditOn`
   *   时才调 ⇒ 日间下点推荐色模式不落盘，退出再进就退回标准白/黑）。
   */
  private presetPickedWhileCustomBg(bgTheme: string, fontColor: string, night: boolean): void {
    this.themeMode = ReaderCustomBg.MODE_FREE
    this.customBgOn = false
    this.freeBgHex = bgTheme
    // 推荐色自带配套字色（`themeList` 就是成对方案）⇒ 自由那一套的字色跟着它走
    this.freeFontHex = fontColor
    // 点推荐色 = 明确选了背景 ⇒ 调色盘收起（纯编辑态）
    this.customEditOn = false
    this.bgCustomId = ''
    this.bgTexId = 0
    this.customBgTouched = true
    this.bgFocus = 'preset'
    this.customBgPrevTheme = bgTheme
    this.customBgPrevFont = fontColor
    this.customBgPrevNight = night
    const rgb = ReaderCustomBg.parseColor(bgTheme)
    if (rgb !== null) {
      const dark = ReaderCustomBg.isDarkBg(rgb)
      const flipped = (this.colorMode === 0) !== dark
      this.settingState.nightMode = dark
      this.colorMode = dark ? 0 : 1
      NightMode.setReaderNight(dark)
      if (flipped) {
        this.syncAbilityColorMode()
      }
    }
    this.saveCustomBg()
  }

  /**
   * 「同步全局」：把当前这条记录写成全软件默认，并清掉各书的覆盖。
   * 2026-09-27 拓展：排版三件套（字体/字号/行距）一并全局化 —— 语义与背景家族相同：
   * 全局记录 + 清空各书覆盖登记表，之后所有书打开时回落到这份全局排版。
   */
  private syncCustomBgGlobal(): void {
    const cleared: number = ReaderCustomBg.syncGlobal(this.customBgRecord())
    let fontCleared: number = 0
    const name: string = this.bookData.bookName
    if (name !== undefined && name !== null && name.length > 0) {
      ReaderFontLib.saveFontGlobal({
        fontName: this.settingState.fontName,
        fontPath: this.settingState.fontPath,
        fontSize: Math.round(this.settingState.fontSize),
        lineHeight: this.settingState.lineHeight
      })
      fontCleared = ReaderFontLib.clearFontOverrides()
      // 本书刚成为全局基准 ⇒ 不再算"覆盖"，之后的改动重新登记
      this.fontOverrideMarked = false
    }
    if (cleared === 0 && fontCleared === 0) {
      showMessage('已设为全部书籍的默认背景与字体排版')
    } else {
      showMessage(`已同步到全部书籍（背景覆盖清除 ${cleared} 本，字体排版覆盖清除 ${fontCleared} 本）`)
    }
  }

  /**
   * 进书恢复态若与某条已存方案**完全一致** ⇒ 焦点/橙圈落到「更多方案」按钮与该卡片
   * （V3 设计原文："当前正在使用的方案画橙圈"）。此前恢复一律落 `bgFocus='tex'/'preset'`，
   * 用户重新进书后打开「更多方案」看不到橙圈，会误以为方案没生效（2026-10-07 实测）。
   * 必须在 `bgTexId/bgCustomId/fontAuto/blur` 都已从记录读回**之后**调用（键依赖这些字段）。
   */
  private markSchemeFocusIfMatched(): void {
    const key: string = ReaderCustomBg.schemeKeyV3(this.currentScheme())
    const list: SchemeV3[] = ReaderCustomBg.loadSchemesV3()
    for (const x of list) {
      if (ReaderCustomBg.schemeKeyV3(x) === key) {
        this.bgFocus = 'scheme'
        this.schemeFocusKey = key
        this.schemeLog('restore matched scheme key=' + key)
        return
      }
    }
  }

  /**
   * 进书时恢复外观（在 `readerSetting` 载入 + 迁移**之后**、`startPlay` **之前**调用）。
   *
   * ── 2026-10-08 重构：**按 `mode` 还原**（原来是"派生模式 + 只认自定义纯色"）──────
   * 解析顺序（`ReaderCustomBg.resolve`）：**本书记录 → 全局记录 → 都没有则维持推荐色**。
   * 记录拿到后：
   *   ① 把「自由那一套」整条读回内存（**与当前处于哪个模式无关** —— 它就是"用户自定义的
   *      那一套"，日/夜时也要留在内存里，否则按回自由就空了）；
   *   ② `themeMode = ReaderCustomBg.modeOf(...)`（旧记录按存量字段推断并即刻归档）；
   *   ③ 自由 ⇒ 摆用户那一套；日/夜 ⇒ 摆**固定标准**白/黑（那一套原样留着）。
   * ⚠️ 这里一律 **push=false**：引擎还没 `startPlay`，第一帧由 `startPlay()` 里的
   *   `setPageConfig(readerSetting)` 下发（与旧实现"只摆字段不下发"一致；材质那条路
   *   例外 —— 它本来就要异步出图，见 `applyTextureBg`）。
   */
  private restoreCustomBg(): void {
    const cur = ReaderCustomBg.parseColor(this.settingState.themeColor)
    if (cur !== null) {
      this.customBgR = cur.r
      this.customBgG = cur.g
      this.customBgB = cur.b
    }
    const name: string = this.bookData.bookName
    if (name === undefined || name === null || name.length === 0) {
      this.themeMode = this.settingState.nightMode ? ReaderCustomBg.MODE_NIGHT : ReaderCustomBg.MODE_DAY
      return
    }
    const rec = ReaderCustomBg.resolve(name)
    this.schemeLog('restore rec=' + (rec === null ? 'null' : JSON.stringify(rec)))
    if (rec === null) {
      // 本书从没写过记录：模式按存量判断 —— 底色不是标准白/黑（例如用户点过推荐色，
      // 那条路径旧实现**不落记录**）也算「自由」，与 2026-10-08 用户口径一致。
      const std: boolean = ReaderCustomBg.isStandardTheme(this.settingState.themeColor)
      this.themeMode = std
        ? (this.settingState.nightMode ? ReaderCustomBg.MODE_NIGHT : ReaderCustomBg.MODE_DAY)
        : ReaderCustomBg.MODE_FREE
      if (this.themeMode === ReaderCustomBg.MODE_FREE) {
        this.freeBgHex = this.settingState.themeColor ?? ''
      }
      // 圈落到命中的推荐色（维持推荐色的书）
      this.bgFocus = 'preset'
      return
    }
    // ── ① 自由那一套整条读回（与模式无关）────────────────────────────────────
    this.customBgOn = rec.on
    this.customBgR = rec.r
    this.customBgG = rec.g
    this.customBgB = rec.b
    this.customBgPrevTheme = rec.prevTheme
    this.customBgPrevFont = rec.prevFont
    this.customBgPrevNight = rec.prevNight
    // 材质状态（2026-09-25）：记录里的三位编号读回（材质属背景家族，on=false 也渲染）
    this.bgTexId = rec.texId
    // 字色自动对比开关读回（2026-09-25：用户手动选过字色的书不再被自动覆盖）
    this.fontAuto = rec.fontAuto
    // 背景模糊读回（2026-09-26）：开关 + 强度。旧记录没有这两个字段，
    // `normalize` 已按"默认关 + 默认强度"补齐（AGENTS.md：改默认值必须同时迁移旧值）。
    this.bgBlurOn = rec.blurOn
    this.bgBlurRadius = rec.blurRadius
    // 自定义背景读回（2026-09-27）：与材质同属背景家族（on=false 也渲染）
    this.bgCustomId = rec.customTexId
    // 自由那一套的背景纯色 / 自定义字色（2026-10-08）
    this.freeBgHex = rec.bgHex
    this.freeFontHex = rec.fontHex
    // ── ② 模式（旧记录 mode=-1 ⇒ 按存量字段推断）──────────────────────────────
    this.themeMode = ReaderCustomBg.modeOf(rec, this.settingState.nightMode,
      this.settingState.themeColor)
    // ── ③ 按模式摆外观 ───────────────────────────────────────────────────────
    if (this.themeMode === ReaderCustomBg.MODE_FREE) {
      // 旧记录（无 `bgHex`）的自由纯色：用**存量主题色**补齐，之后切日/夜再回来才不会
      // 回落到可能已被改过的调色盘草稿（`customBgR/G/B`）。
      if (this.freeBgHex.length === 0 && this.bgTexId <= 0 && this.bgCustomId.length === 0) {
        this.freeBgHex = this.settingState.themeColor ?? ''
      }
      // 材质 ⇒ 材质格；自定义纯色 ⇒ 调色盘预览块；推荐色 ⇒ 推荐色格
      if (this.bgTexId > 0 || this.bgCustomId.length > 0) {
        this.bgFocus = 'tex'
        this.markSchemeFocusIfMatched()
      } else {
        this.bgFocus = this.customBgOn ? 'custom' : 'preset'
        this.markSchemeFocusIfMatched()
      }
      this.applyFreeAppearance(false)
      return
    }
    // 日/夜：**固定标准**白/黑（记录里自由那一套原样留着，按回自由就回来）
    this.applyStandardAppearance(this.themeMode === ReaderCustomBg.MODE_NIGHT, false)
  }

  // 2026-11-04（P3 批 A-5）：`publishLtPageBg()` 已搬到 `common/reader/ReaderSession.ets`
  //   （连"为什么需要 / 调用点"注释一起搬）。本页 7 处调用点原样保留位置，只改成
  //   `this.session.publishLtPageBg(this.readerSetting)` —— 仍**同步**，下一行仍是 `setPageConfig`。

  async aboutToAppear() {

    // ── 避让值快照（2026-11-06，PuraX 外屏接续回内屏的顶栏变高一倍事故）──────────
    //   此刻系统栏还**没**隐藏（隐藏发生在下面 620ms 的沉浸块里），AppStorage 里的
    //   `topRectHeight` / `bottomRectHeight` 是**当前形态的真值** —— 立刻快照进页内。
    //   为什么不能继续用 @StorageLink 跟随：沉浸期内这两个键的唯一合法来源是
    //   `avoidAreaChange`，而它被 freeze 跳过；一旦发生**计划外写入**（实测：折叠
    //   就地切换期间避让值被清零——顶栏胶囊落进 `== 0` 兜底分支 ⇒ 高了一倍、内容
    //   沉底，dock 同理贴到屏幕底），存活中的阅读页会立刻跟着错。
    //   ⇒ 页内改用快照值：进书那一刻是多少，整个阅读生命周期就用多少。
    //     已核对全文件对这两个字段**零写入**（纯读），快照不影响任何其它路径；
    //     书架/Header 等其它消费方保持 @StorageLink 不动（它们在阅读期不可见，
    //     退出时 `restoreTopRect()` 会把冻结的真值还回去）。
    //   ⚠️ 残留已知边界（记录不顺手改）：就地切换后用的是**进入时那一屏**的避让值
    //      （内外两屏的状态栏/手势条高度接近，视觉无感）；要精确跟随形态，需要
    //      "系统栏可见瞬间"才能查到真值（隐藏期间 `getWindowAvoidArea` 恒为 0），
    //      属独立改造，见 `WindowAbility.freezeTopRect()` 注释。
    this.topRectHeight = (AppStorage.get<number>('topRectHeight') ?? 0) as number;
    this.bottomRectHeight = (AppStorage.get<number>('bottomRectHeight') ?? 0) as number;
    hilog.info(0x0000, 'testTag',
      'avoid snapshot: top=%{public}s bottom=%{public}s',
      this.topRectHeight.toFixed(2), this.bottomRectHeight.toFixed(2));

    // ── 锁定当前方向，禁用自动旋转（2026-10-23 方案 B；2026-11-28 口径第三版）────
    //   根因：ReaderKit 原生 surface 在自动旋转后不重新分配 ⇒ 挤压/空白/行距异常
    //   （截图实证：文字占宽度 65.7% = 竖屏 1840px ÷ 横屏 2800px）。
    //   对策：自动旋转全应用禁用（2026-11-28），方向只由顶栏「横竖屏」按钮手动切换
    //   （见 `toggleReaderOrientation()`）；进书瞬间把方向**钉在当前窗口方向**上，
    //   保证阅读期间 ReaderKit surface 与窗口不分叉。
    //   适用面：平板 / 2in1 / 折叠屏的按钮形态（三屏 G 态、PuraX Max 展开）
    //   —— 即 `useManualOrientation()` 为真的全部设备。手机单屏态
    //   `EntryAbility` 已锁 PORTRAIT，进这里也只会把 PORTRAIT 再设一遍（幂等）。
    //   退出阅读页时在 `aboutToDisappear()` 恢复**设备默认方向**（不再恢复自动旋转）。
    if (this.useManualOrientation()) {
      // ── 2026-10-24 修：方向判定改用**应用窗口**宽高，不再用 display ──────────
      //   旧实现 `display.getDefaultDisplaySync()` 的 width/height 是**屏幕**属性，
      //   2in1 窗口化时窗口可以是"竖长条"而屏幕是横的 ⇒ 判反 ⇒ 锁反方向 ⇒
      //   进书第一帧就是横竖错配（正是"横屏渲染异常"的第二个来源）。
      //   `windowWidth`/`windowHeight`（AppStorage，px）才是窗口真实尺寸。
      //   取不到（≤0，极早期）时退回 display，行为与旧版一致。
      const curW: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
      const curH: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
      if (curW > 0 && curH > 0) {
        this.readerLandscape = curW > curH;
      } else {
        const info = display.getDefaultDisplaySync();
        this.readerLandscape = info.width > info.height;
      }
      // ★ 2026-11-29 修（用户问题1"进书强行竖屏"）：进书锁改走 `rotateReaderTo`
      //   验证+换位通路（原先裸发绝对常量）—— XT/XTS 类展开态 WMS 把 PORTRAIT/
      //   LANDSCAPE 常量映射反了（见 WindowAbility.swap 注释），裸发 LANDSCAPE(2)
      //   会落成竖屏 = "进书前横屏、进书变竖屏"。`unlockFirst=false`：进书时窗口
      //   方向与意图一致是常态（锁是上一次阅读会话保留的，见 aboutToDisappear），
      //   先发 UNSPECIFIED 反而会把窗口拽向桌面默认方向再拽回来（两段无谓动画）。
      //   轮询终态复核+换位重试在通路内完成（首次进书即完成本会话的映射校准）。
      this.rotateReaderTo(this.readerLandscape, false, false);
    }
    // ★ 进书第一帧就要把原生组件的显式宽高算好（官方要求绑具体数值，不能用 '100%'）。
    //   否则 readerViewW/H 为 0 ⇒ 组件零尺寸 ⇒ 黑屏/不渲染。
    this.syncReaderViewSize();
    // ★ 组件重新进入 ⇒ 清掉"已销毁"标志（同一次进入里的异步链据此判断是否该继续）。
    this.disposed = false;
    // ⚠️ 仅预览格式（.doc）的门禁**不在这里**——`bookData` 此刻还是字段初值 `new Books()`，
    //    真正赋值在下面 `this.bookData = temp.bookData` 处；门禁放在那里（见其注释）。
    // ★ 2026-10-12：把本页书名与 DB 对齐（改名后 `bookData` 快照是旧名，
    //   而 `pageShow` 会用它写 `LastReadBookName` / `BookCurrentData_` 等按名存储的键）。
    //   不 await：解析失败/慢都不该拖住进页；`resolvedBookName` 为空时调用方回落旧逻辑。
    this.refreshResolvedBookName().catch((e: Error): void => {
      hilog.warn(0x0000, 'testTag', 'refreshResolvedBookName(aboutToAppear) err %{public}s', e.message)
    });
    // 听书入口解锁位（2026-09-25）：AppStorage 里还没有这个键（冷启动）时从 Preferences 回填。
    this.listenUnlocked = ListenUnlock.isUnlocked()
    // 睡眠定时：进页先回读一次引擎真实状态（闹钟图标实心/空心、剩余量文案），
    // 并启动每 5s 的刷新 —— 定时自然到点后图标自动变回空心。
    this.refreshSleepStatus();
    this.startSleepTicker();
    this.isScreenState = PreferencesUtil.getSync(`isScreenState`, this.isScreenState) as boolean
    // ── 亮度 / 常亮 的冷启动恢复（2026-09-21 修复两处真机 bug）──────────────
    // ① 亮度**不持久**：`BrightnessUtil.brightnessMap` 是纯内存 Map
    //    （`common/utils/BrightnessUtil.ets:15-16`，全文件无落盘），
    //    而 `getBrightness()` 拿不到就 `?? -1`（`:35`）。冷启动 Map 必为空 ⇒
    //    下面旧代码恒判为"随系统"，且滑杆被 `HitTestMode.None` 禁用 ⇒
    //    **用户手调的亮度每次重启都丢**。故改为从 Preferences 读回并重新施加。
    // ② 常亮**重启不生效**：`isScreenState` 虽在 aboutToDisappear 落盘，
    //    旧代码只把它读回 @State，**从不调用** `setScreenState` ⇒
    //    开关显示"开"但窗口 keep-screen-on 并未生效。
    const savedBright = PreferencesUtil.getSync('ReaderBrightness', -1) as number
    if (savedBright === -1) {
      this.isLuminanceFollowSystem = true
    } else {
      this.isLuminanceFollowSystem = false
    }
    BrightnessUtil.setBrightness('reader', savedBright)
    BrightnessUtil.setScreenState(this.isScreenState)
    // 诊断（临时）：量同一段文字在不同字体族下的宽度 —— 用于客观判定"fontFamily 到底生效没"
    // ⚠️ 2026-10-23：中文样本**测不出区别**（全角字符在任何字体里都是 1em 宽，
    //    实测 6 个族全返回 547），所以必须**同时用拉丁样本**：
    //    拉丁字母的字宽随字体变化 ⇒ 只要某族的宽度 ≠ 默认族，就证明该族被真正应用了；
    //    若与默认族**完全相同**，说明 ArkUI 根本没认出这个名字（静默回落）。
    try {
      const mu = this.getUIContext().getMeasureUtils();
      const cjk = '声声龙吼，震荡天地';
      const latin = 'Hamburgefonstiv WWW iiii 123';
      const fams: string[] = ['鸿蒙黑体', 'HarmonyOS Sans', 'HarmonyOS Sans SC', '书宋-简', 'NoSuchFontXYZ'];
      const dCjk = mu.measureTextSize({ textContent: cjk, fontSize: 18 });
      const dLat = mu.measureTextSize({ textContent: latin, fontSize: 18 });
      hilog.info(0x0000, 'testTag', 'fontwidth <default> cjk=%{public}s latin=%{public}s',
        String(dCjk.width), String(dLat.width));
      for (let i = 0; i < fams.length; i++) {
        const mc = mu.measureTextSize({ textContent: cjk, fontSize: 18, fontFamily: fams[i] });
        const ml = mu.measureTextSize({ textContent: latin, fontSize: 18, fontFamily: fams[i] });
        // same=1 表示该族与默认族**完全同宽** ⇒ 极可能没被识别（回落默认）
        const same: string = (ml.width === dLat.width && mc.width === dCjk.width) ? 'SAME(回落)' : 'DIFF(生效)';
        hilog.info(0x0000, 'testTag', 'fontwidth %{public}s cjk=%{public}s latin=%{public}s %{public}s',
          fams[i], String(mc.width), String(ml.width), same);
      }
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'fontwidth 测量失败: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    this.registerScreenDensityChange();
    this.registerListener();
    // ⚠️⚠️ `registerTtsCallbacks()` **不能放在这里**（2026-10-09 定位到的真 bug）。
    //   它内部有"进书时回拉听书状态"的逻辑，判据是 `listeningThisBook()`，
    //   而那个判据要读 `this.bookData`；可 `this.bookData` 直到下面
    //   `this.bookData = temp.bookData` 才从 `initParam` 拆出来
    //   ⇒ 在**此处**调用时 `bookData` 还是声明处的默认 `new Books()`（全空）
    //   ⇒ 真机诊断原文（`LTID` 打点）：
    //     `active=true ... myId=-1 myUrl= myTitle= | listenId=112 listenTitle=极品家丁.txt`
    //     会话侧全有值、本页侧全空 ⇒ 判据恒 false ⇒ **正在听的那本也进不了沉浸听读**。
    //   ⇒ 已移到 `bookData` 赋值之后再调用（见下方）。
    // 诊断（临时）：打印平台认定的系统字体清单 —— 用于确定"系统字体"的准确族名，
    // 避免继续靠模糊匹配（此前 '系统字体' 被匹配成了 Condensed 窄体）。
    try {
      const fonts = this.getUIContext().getFont();
      const list = fonts.getSystemFontList();
      hilog.info(0x0000, 'testTag', 'sysfonts(%{public}d): %{public}s',
        list.length, JSON.stringify(list));
      const info = fonts.getFontByName('HarmonyOS Sans');
      hilog.info(0x0000, 'testTag', 'fontinfo HarmonyOS Sans: %{public}s', JSON.stringify(info));
      const infoSC = fonts.getFontByName('HarmonyOS Sans SC');
      hilog.info(0x0000, 'testTag', 'fontinfo HarmonyOS Sans SC: %{public}s', JSON.stringify(infoSC));
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'sysfonts 查询失败: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    // 亮暗色重构 + 屏闪修复（2026-09-23）：原来这里**立刻**冻结顶部避让 + 隐藏系统栏，
    // 与下面的 Ability 配色翻转一起，都发生在入场转场进行中 ⇒ 系统级重涂 + 避让跳变
    // = 用户看到的"打开书籍时底部一闪"（书与 App 异色时最明显）。
    // ⇒ 三件事全部**推迟到入场转场结束后**（见 aboutToAppear 尾部的 setTimeout）；
    //   冻结必须仍先于隐藏（顺序不能反，理由见下）。

    const temp: ReaderRouteParam = this.initParam
    this.bookData = temp.bookData
    // ★ 2026-12-01 进度重构（步骤 3 说明）：这一行**保留**，但它**不再是进度的主来源**。
    //
    // 它做什么：把 Preferences 里整本 `Books` 快照盖到路由传来的对象上 ——
    //   除了进度，还带回 `durChapterIndex/durChapterTitle` 等"非精确"字段。
    //
    // 它与 `ProgressStore` 的关系（**不打架**，优先级已理清）：
    //   · `startPlay` 恢复位置时先问 `ProgressStore.load(bookName)`（RDB 权威 + 内存）；
    //   · **取不到**（新库/RDB 未就绪/该书从未记录）才回退 `bookData.localBookDurChapterPos`
    //     —— 后者正是本行从 Preferences 读进来的那个 `PageDataInfo`。
    // ⇒ 即"RDB 优先，Preferences 兜底"。保留本行也正好覆盖"回退到旧版本再升级回来"的过渡态。
    // 回退：删除本行 ⇒ 老库/RDB 未就绪时可能丢精确位置（不推荐）。
    this.bookData = PreferencesUtil.getSync(`BookCurrentData_${this.bookData.bookName}`, this.bookData) as Books
    // 2026-10-31：DOC/DOCX 已取消支持（老书可能在书架里）——兜底：提示并停在原地。
    // 书架点击的正常入口已由 `UnsupportedDoc.show` 拦截；这里防"接续/快捷方式/外部入口"绕过。
    if (UnsupportedDoc.isUnsupported(this.bookData.bookUrl ?? '')) {
      this.getUIContext().getPromptAction().showToast({ message: 'DOC/DOCX 格式已不再支持，请回书架导出或删除' });
      return;
    }
    // ── 仅预览格式（.doc）门禁（2026-10-19，用户拍板）──────────────────────────
    // ⚠️ 位置很关键：**必须放在 `this.bookData = temp.bookData` 之后**。
    //    本页的 `bookData` 字段初值是 `new Books()`（全空），真正赋值在上面两行；
    //    第一版把门禁放在 aboutToAppear 开头 ⇒ `bookUrl` 还是空串 ⇒ 永远判不出 .doc
    //    （真机日志实证：`.doc` 仍然进了 startPlay 并报 `1017010003 Book file format is unexpected`）。
    // 命中即 return：不 init ReaderKit、不注册解析器、不开听书/主题/进度，build() 只给"仅供预览"卡片。
    if (FMT_MASTER_ENABLED && BookSourceResolver.isPreviewOnly(this.bookData)) {
      this.previewOnlyBody = true;
      hilog.info(0x0000, 'testTag', 'previewOnly enter: %{public}s', this.bookData.bookUrl ?? '');
      return;
    }
    // 普通书再次进入（可能上一本是 doc）⇒ 复位门禁状态
    this.previewOnlyBody = false
    // 2026-11-03（R3 收尾）：PDF 判定与原地缩放体系已整块删除（PDF 一律进 PdfViewerPage）。
    // ★ 清掉「无动画档」标志（2026-10-26）：它决定 `Index.onBackPress()` 要不要吞掉侧滑返回。
    //   若退出时残留 'none'，下一本用其它阅读方式的书**右滑就退不出去**。
    AppStorage.setOrCreate('READER_READ_MODE', '');
    // ★ 2026-10-13 阅读时长：**记账起点就在这里**。
    //   ⚠️ 位置不能上移：本行之前 `this.bookData` 还是字段初始值 `new Books()`（`:1038`），
    //      `id` 为 0 ⇒ `attach(0)` 会被直接拒掉，计时永远不会开始（真机表现为"时长恒为 0"）。
    //   口径：只算**前台停留**（切后台由 `onAppForegroundChanged` 结算并停表），
    //   60 秒心跳落库防被杀丢段；阈值/一键回退见 `ReadTimeRecorder` 头注释。
    ReadTimeRecorder.get().attach(this.bookData.id ?? 0)
    // ★ 2026-12-01 进度重构（步骤 3・用户决策 Q1=A）：注入 Preferences 镜像回调。
    //   ProgressStore 每次真正落盘 RDB 成功后，会把同一条记录回传到这里，
    //   由本页负责写进 `BookCurrentData_<书名>`（保留旧版存储，换"回退旧版本可用"）。
    //   ⚠️ 为什么用闭包而不是让 ProgressStore 直接持 `Books`：`bookData` 是 `@State`，
    //      `aboutToAppear` 会整体替换它（本文件多处注释已记此坑），持引用会拿到空壳。
    //   回退：把本段删掉 / 传 null ⇒ 只写 RDB，不再镜像 Preferences。
    ProgressStore.setPrefsMirror((bookName: string): void => {
      if (bookName === this.bookData.bookName) {
        // 坐标由 `mirrorPrefsProgress` 从唯一真理 `live*` 投影得到，无需再传形参。
        this.mirrorPrefsProgress();
      }
    })
    // ★ 必须**在 bookData 就绪之后**才注册（详见上面那段注释）：
    //   `registerTtsCallbacks()` 末尾会判断"在听的是不是本页这本"并把听书状态回拉，
    //   早于本行调用会因为 `bookData` 为空而恒判 false。
    this.registerTtsCallbacks();
    // 书签回跳目标（见 ParamsObj.bmChapterIndex 注释）；缺省 -1 = 不跳转。
    // 真正的跳转要等 ReaderKit 就绪并产生第一次 pageShow（见 tryBookmarkJump）。
    this.bmJumpIndex = temp.bmChapterIndex ?? -1
    this.bmJumpNode = temp.bmNode ?? -1
    // ⚠️⚠️ 2026-10-23 自愈（事故修复，勿删）⚠️⚠️
    //   事故：应用接续的早期实现（`Index.applyContinueLayout`）用
    //   `PreferencesUtil.putSync(\`ReaderSetting_${name}\`, JSON.stringify({...}))`
    //   把这一整块**覆盖成了 3 个字段的 JSON 字符串** —— 而本处的读取契约是
    //   "存一个 readerSetting **对象**"。于是读回来是个 string ⇒ 下面所有
    //   `readerSetting.fontSize/lineHeight/pagingMode…` 全是 undefined ⇒
    //   引擎收到非法配置 ⇒ **进书黑屏，且已落盘所以退出重进也黑**（用户实测）。
    //   修复：① 源头不再从外部写这块（接续改为走 ReaderRouteParam 内存下发）；
    //        ② 这里做类型体检，读到的不是"带 fontSize/lineHeight 的对象"就
    //          **丢弃并用默认值重建**，让已被污染的书自动恢复。
    const loaded: Object = PreferencesUtil.getSync(`ReaderSetting_${this.bookData.bookName}`,
      this.projectSetting()) as Object;
    let usable: boolean = false;
    if (loaded !== null && loaded !== undefined && typeof loaded === 'object') {
      const cand = loaded as readerCore.ReaderSetting;
      usable = (typeof cand.fontSize === 'number' && typeof cand.lineHeight === 'number');
    }
    if (usable) {
      this.settingState.assignFrom(loaded as readerCore.ReaderSetting);
      // 2026-11-04（S2-c 样板）**真源方向**（易错，务必看清）：
      //   · **运行期**（用户改设置）：模型为准 → 页面快照跟模型；
      //   · **装载期**（读持久位 / 全局字体记录 / 接续参数）：持久位为准 → 模型跟持久位。
      //   本处属装载期，所以是 `模型 = 刚读到的值`。若写成反向（用模型的旧值覆盖），
      //   用户保存的字号每次进书都会被默认值顶掉 —— 那是回归，不是迁移。
      this.settingState.fontSize = this.settingState.fontSize ?? this.settingState.fontSize;
      this.settingState.lineHeight = this.settingState.lineHeight ?? this.settingState.lineHeight;
      // 字体三件套同理（S2-c 第二批）：整体赋值会绕过模型，必须把持久位的值灌回模型。
      this.settingState.fontName = this.settingState.fontName ?? this.settingState.fontName;
      this.settingState.fontPath = this.settingState.fontPath ?? this.settingState.fontPath;
      this.settingState.fontWeight = this.settingState.fontWeight ?? this.settingState.fontWeight;
      // 外观（S2-c 第三批）：nightMode 已迁；themeColor 已迁（第五批）；themeBgImg 已迁（第六批）。
      this.settingState.nightMode = this.settingState.nightMode ?? this.settingState.nightMode;
      this.settingState.themeColor = this.settingState.themeColor ?? this.settingState.themeColor;
      // 背景图（S2-c 第六批）：装载期方向 = 持久位 → 模型（写反则用户存的材质背景每次进书都丢）
      this.settingState.themeBgImg = this.settingState.themeBgImg ?? this.settingState.themeBgImg;
      // 翻页方式（S2-c 第七批）：装载期方向 = 持久位 → 模型。注意它只是**引擎侧投影**，
      //   "读方式"的真源仍是按书持久化的 `ReaderMode_<书名>`（见 `loadReadMode()` 注释），
      //   这里只保证"边界出口拿到的是持久位里那份值"，避免下面 loadReadMode 之前就被默认值顶上。
      this.settingState.flipMode = this.settingState.flipMode ?? this.settingState.flipMode;
      // 设备度量三件套（S2-c 第八批）：装载期先把模型对齐到持久位那份值，
      //   随后 `startPlay()` 的 boot 视口校准与 `refreshScaledDensity()` 会用**设备真值**
      //   再覆盖一次（见 `applyViewportNow()` 注释）。写反会让排版尺寸永久停在旧值。
      this.settingState.scaledDensity = this.settingState.scaledDensity ?? this.settingState.scaledDensity;
      this.settingState.viewPortWidth = this.settingState.viewPortWidth ?? this.settingState.viewPortWidth;
      this.settingState.viewPortHeight = this.settingState.viewPortHeight ?? this.settingState.viewPortHeight;
      // 字色（S2-c 第九批）：装载期 = 持久位 → 模型
      this.settingState.fontColor = this.settingState.fontColor ?? this.settingState.fontColor;
    } else {
      hilog.error(0x0000, 'testTag',
        'readerSetting 持久位类型非法（推测是接续旧版污染），已丢弃并重建默认值。book=%{public}s',
        this.bookData.bookName);
      // 顺手把脏数据覆盖成合法值，避免每次进书都走这里
      PreferencesUtil.putSync(`ReaderSetting_${this.bookData.bookName}`, this.settingForBoundary());
    }
    // ⚠️ readerSetting 是**按书持久化**的 ⇒ 存量值会覆盖上面的新默认值。
    //    所有字段级纠正统一走 migrateReaderSetting()（版本化迁移 + scaledDensity 刷新），
    //    不要再在这里散落 ad-hoc 修正。
    this.migrateReaderSetting();
    // ── 应用接续（2026-10-24）：排版**在内存里**套用 ────────────────────────
    // ⚠️ 必须放在 `migrateReaderSetting()` **之后**：迁移会做版本化纠正，先套接续值
    //    会被迁移覆盖。也**必须**在 `this.readerSetting = ...` 读持久位之后。
    // ✅ 带（用户原话「除了字号和行距，都需要接续」）：
    //    字体 / 字重 / 字色 / 主题色 / 背景 / 日夜 / 翻页模式
    // ❌ 不带：`fontSize` / `lineHeight` —— 屏幕比例不同，真正影响体验的只有这两个；
    //    对端**完全不碰**，没设置过就用它自己的默认值。
    // ❌ 也不带 `scaledDensity` / `viewPortWidth` / `viewPortHeight`（设备度量）。
    // 2026-11-04（S2-c）：装载期方向 —— 接续参数为准 → 同步进模型（模型再回写快照，见下方统一段）
    if (temp.continueFontName !== undefined && temp.continueFontName.length > 0) {
      this.settingState.fontName = temp.continueFontName;
    }
    if (temp.continueFontPath !== undefined && temp.continueFontPath.length > 0) {
      this.settingState.fontPath = temp.continueFontPath;
    }
    if (temp.continueFontWeight !== undefined && temp.continueFontWeight > 0) {
      this.settingState.fontWeight = temp.continueFontWeight;
    }
    if (temp.continueFontColor !== undefined && temp.continueFontColor.length > 0) {
      // 2026-11-04（S2-c 第九批）：接续属装载期，来源为准 → 灌进模型（再同步快照）
      this.settingState.fontColor = temp.continueFontColor;
    }
    if (temp.continueThemeColor !== undefined && temp.continueThemeColor.length > 0) {
      // 2026-11-04（S2-c）：接续属装载期，来源为准 → 灌进模型
      this.settingState.themeColor = temp.continueThemeColor;
    }
    if (temp.continueThemeBgImg !== undefined && temp.continueThemeBgImg.length > 0) {
      // 2026-11-04（S2-c 第六批）：接续属装载期，来源为准 → 灌进模型（再同步快照）
      this.settingState.themeBgImg = temp.continueThemeBgImg;
    }
    if (temp.continueNightMode !== undefined) {
      // 2026-11-04（S2-c）：接续属装载期，来源为准 → 灌进模型
      this.settingState.nightMode = temp.continueNightMode;
    }
    if (temp.continueFlipMode !== undefined && temp.continueFlipMode.length > 0) {
      // ⚠️ 只对**分页两档**回写引擎的 `flipMode`：'0'/'1' 是 ReaderKit 合法取值，
      //   '2'（滚动）/ '3'（无动画）是自绘档，写进引擎会被当非法值。
      if (temp.continueFlipMode === '0' || temp.continueFlipMode === '1') {
        // 2026-11-04（S2-c 第七批）：接续属装载期，来源为准 → 灌进模型（再同步快照）
        this.settingState.flipMode = temp.continueFlipMode;
      }
      // ⚠️⚠️ 只改 `readerSetting.flipMode` **不生效**（2026-10-23 真机日志定案）：
      //   `loadReadMode()`（:3947 调用）优先读**按书持久化**的
      //   `ReaderMode_${bookName}`，`readerSetting.flipMode` 只是 `getSync` 的
      //   **默认值**——B 端只要读过这本书，键已存在 ⇒ 直接返回旧值 ⇒ 接续的
      //   翻页模式被静默丢弃。
      //   修法：接续时把这个持久位一并覆写（这是"接续覆盖本机阅读方式"的语义，
      //   与字号/行距"完全不碰"不冲突——翻页模式属于用户明确要求接续的项）。
      try {
        const mode: number = temp.continueFlipMode === '1'
          ? READ_MODE_FLIP_SLIDE
          : (temp.continueFlipMode === '2' ? READ_MODE_SCROLL
            : (temp.continueFlipMode === '3' ? READ_MODE_NONE : READ_MODE_FLIP_CURL));
        PreferencesUtil.putSync(`${READ_MODE_KEY_PREFIX}${this.bookData.bookName}`, mode);
        this.readMode = mode;
        hilog.info(0x0000, 'ContinueIdx',
          'apply continueFlipMode=%{public}s -> readMode=%{public}d', temp.continueFlipMode, mode);
      } catch (e) {
        hilog.warn(0x0000, 'ContinueIdx', 'apply continueFlipMode failed');
      }
    }
    // ── 自定义背景色的恢复（2026-09-25）──────────────────────────────────────
    // 必须在 `migrateReaderSetting()` **之后**（要读迁移后的 themeColor 当初始值）、
    // 在下面 `startPlay()` **之前**（`startPlay` 里的 `setPageConfig(readerSetting)`
    // 就带着恢复出来的自定义色，第一帧即正确，不会先闪一下推荐色）。
    this.restoreCustomBg();
    // 「保存方案」存下来的颜色清单（全局，一次读入；增删时再刷）
    this.refreshSavedSchemes();
    // ── 阅读方式（2026-10-20 新增第三档「上下滚动」）──────────────────────────
    // 必须在 `migrateReaderSetting()` **之后**（滚动档不改 flipMode，但分页两档要把它
    // 对齐成 '0'/'1'）、在 `startPlay()` **之前**（首帧就要决定渲染谁）。
    this.loadReadMode();
    // ── 进书时校正档位（2026-11-27，三折叠全展开对齐平板）─────────────────────
    // 背景：三折叠全展开时 `readModeOptions()` 会去掉仿真档（见 `isNonPhoneLandscape`），
    //   但 `loadReadMode()` 是**直接**按书持久化值赋值的，不检查"这一档在当前形态下还合不合法"。
    //   ⇒ 用户上次在手机形态用仿真、这次全展开进书，会带着一个不可用的档位进来
    //     （设置面板里选不中它、页面却还在仿真）。
    //   原来只有"窗口尺寸变化"那条路径会校正（`onViewportChanged` → `ensureReadModeAvailable`），
    //   进书这条路径漏了。
    //
    // ⚠️⚠️ **不要在这里调 `ensureReadModeAvailable()` / `switchReadMode()`**：
    //   · `switchReadMode()` 副作用很重（存盘、重建渲染层、`applyReaderSystemBar`），
    //     而且它会读 `session.pageRange` 算初始位置 —— 此刻还没 `startPlay()`，
    //     `pageRange` 是 null ⇒ 会落到"上次读到的章首"而不是本次的落点，
    //     等于**用一次静默切档把接续/进度落点搞丢**。
    //   · 这里只需要"把值校正到合法档"，**不该触发任何切档动作** ——
    //     因为紧接着的 `startPlay()` 本来就会按这个值初始化渲染，不存在"要重建"的问题。
    //   ⇒ 直接改 `readMode`（不调 save/session/系统栏），语义是"本次会话的合法档位"。
    //     不写盘：用户下次回到手机形态时仍是他自己选的仿真，符合"按形态各用各的"。
    if (!this.outerMinimal && !this.readModeOptions().includes(this.readMode)) {
      hilog.info(0x0000, 'testTag',
        'loadReadMode: mode %{public}d unavailable in this form, fallback to flip-slide',
        this.readMode);
      this.readMode = READ_MODE_FLIP_SLIDE;
      // ★ 2026-11-29 修（用户问题3"UI 横滑但翻页仍仿真"）：校正 readMode 时必须
      //   同步 `settingState.flipMode` —— startPlay 用它初始化引擎，只改 readMode
      //   不改 flipMode ⇒ UI 显示横滑、引擎仍按仿真翻页，直到用户再点一次横滑。
      //   （与 loadReadMode 内 11825 的对齐逻辑同源。）
      this.settingState.flipMode = '1';
    }
    // ── 2026-11-06 外屏：**首帧**就落在外屏允许的档位（自绘两档）─────────────
    //   放在 `loadReadMode()` 之后、`startPlay()` 之前：`loadReadMode()` 会按书持久化值
    //   恢复内屏档位（可能是仿真/横滑 = ReaderKit），不改的话 ReaderKit 会先在
    //   326×326vp 的外屏上初始化一次 —— 真机日志实证那正是 `ChapterView loadDataFailed` /
    //   `initChapterViewListener: load failed` 出现的时机。外屏统一落「无动画」（与 dock 同口径）。
    if (this.outerMinimal) {
      this.readMode = this.outerReadMode === 'scroll' ? READ_MODE_SCROLL : READ_MODE_NONE;
      hilog.info(0x0000, 'testTag',
        'outerMinimal first frame -> readMode=%{public}d (skip ReaderKit init)', this.readMode);
    }
    // ── 滚动模式：首屏初始位置 ────────────────────────────────────────────────
    // ⚠️⚠️ 2026-10-24 修「滚动模式接续落点不生效」（真机日志定案）⚠️⚠️
    //
    // 事故（`docs/日志.md` 01:51:09）：对端收到 `spine=50`，却打出了
    //   `loadChapter spine=17/18/19`（窗口中心 = 本机旧位置第 18 章）⇒ 进度不对等。
    // 根因：本块原来只读 `localBookDurChapterPos`（**本机上次读到哪**），
    //   **完全无视接续传来的 `continueSpine` / `continueNode`**。
    //   分页模式的落点走 `startPlay(spine, domPos)`（已修好），
    //   滚动模式走的是**这条独立入口**，之前漏了 ⇒ 所以"只有滚动模式不对等"。
    // 修法：接续进来且有落点（`continueSpine >= 0`）时**优先用接续坐标**；
    //   否则退回持久化进度（原有行为，不变）。
    if (this.selfDrawnModeOn()) {
      const cSpine: number = temp.continueSpine ?? -1;
      // ★ 2026-12-01 进度重构（步骤 3）：读口统一走 `ProgressStore.load()`。
      //   它内部已经是 "CONTINUE 之外：内存与磁盘按 updatedAt 取新者"，
      //   取代了原来 `ReaderPosMemory.recall()`（TTL 5min + 无条件优先）的写法。
      //   `localBookDurChapterPos` 仍是 `startPlay` 之前的兜底来源（同一次进书的旧值）。
      const rec: ProgressRecord | null = ProgressStore.load(this.bookData.bookName);
      let ri: number = rec !== null ? rec.spine
        : (this.bookData.localBookDurChapterPos?.resourceIndex ?? 0);
      let nd: number = rec !== null ? rec.node
        : parseDomPos(this.bookData.localBookDurChapterPos?.startDomPos ?? '')[0];
      // 进书时也要还原**字符偏移**，否则「进书一页没翻就退出」会把 char 写回 0
      //（真机日志第 3 次进出已实证：`23:38:20 写 9` → `23:38:22 又写回 3`）。
      let ch0: number = rec !== null ? rec.char
        : parseDomPos(this.bookData.localBookDurChapterPos?.startDomPos ?? '')[1];
      if (cSpine >= 0) {
        // 接续落点优先（continueNode 由 Index 从 wantParam 带来，备用坐标）
        ri = cSpine;
        const cNode: number = temp.continueNode ?? -1;
        nd = cNode >= 0 ? cNode : parseDomPos(temp.continueDomPos ?? '')[0];
        // 接续同样要还原 char：接续主坐标就是 `continueDomPos`（字符级锚点）
        ch0 = temp.continueChar ?? parseDomPos(temp.continueDomPos ?? '')[1];
        hilog.info(0x0000, 'ContinueIdx',
          'selfDrawn init from CONTINUE: spine=%{public}d node=%{public}d char=%{public}d (local was spine=%{public}d)',
          ri, nd, ch0, this.bookData.localBookDurChapterPos?.resourceIndex ?? 0);
      }
      this.liveSpine = ri;
      this.liveNode = nd;
      // ★ 2026-12-01 进度重构（步骤 2）：进书即对齐 `liveChar`，
      //   保证"一页没翻就退出"写回的是进书那一刻的 char，而不是 0。
      this.liveChar = Math.max(0, Math.floor(ch0));
      // 两档各自有自己的载入序列号：只递增**当前这一档**，否则另一档也会跟着重建窗口
      if (this.readMode === READ_MODE_SCROLL) {
        this.scrollInitSpine = ri;
        this.scrollInitNode = nd;
        this.scrollInitSerial++;
      } else {
        this.noAnimInitSpine = ri;
        this.noAnimInitNode = nd;
        this.noAnimInitSerial++;
      }
      hilog.info(0x0000, 'testTag', 'selfDrawn mode on enter(mode=%{public}d): spine=%{public}d node=%{public}d',
        this.readMode, ri, nd);
    }
    // ── 按键翻页（2026-10-07）：阅读页存活期间才订阅（官方要求"确定响应时才激活"），
    //    音量上=上一页、下=下一页；智控键仅支持的机型生效。退订在 aboutToDisappear。
    //    2026-10-20：滚动模式下"上一页/下一页"没有意义 ⇒ 改成**翻一屏**，
    //    由滚动视图按当前可视行数滚动（键位语义在两种模式下保持一致的手感）。
    //    2026-10-26：无动画档是**分页**语义 ⇒ 就是"翻一页"，同样走 `scrollPageReq`
    //    （两个自绘组件都有 `pageReq`，语义各自解释）。
    ReaderKeyTurn.attachReader((isNext: boolean): void => {
      if (this.selfDrawnModeOn()) {
        this.scrollPageDir = isNext ? 1 : -1;
        this.scrollPageReq++;
        return;
      }
      try {
        this.readerComponentController.flipPage(isNext)
      } catch (e) {
        // 引擎未就绪（开场转场中）时忽略本次按键
      }
    });
    // ── 防窥（2026-10-08 拆层）：兜底取窗口 + 复算两层有效值（眼睛图标随 AppStorage 同步）。
    //    正常路径已由 EntryAbility 启动时初始化（AntiPeep.start），这里是幂等兜底。
    AntiPeep.ensureInit(this.getUIContext().getHostContext() as common.UIAbilityContext);
    // 会员化（2026-10-07）：灌入 VIP 解锁位（@StorageLink vipOn 的初值；与「我的」页同键）
    AppStorage.setOrCreate('vipUnlocked', VipManager.isVip());
    // ── 阅读器信息窗（2026-10-07；2026-10-13 起**默认开**）：开关只在设置页改，进场读一次。
    // ⚠️ 默认值必须与 `MySetPage.ets` 的 `getSync(SET_INFO_WIN, true)` 保持一致，
    //    否则新用户会出现「设置页显示开、阅读页不显示」。
    this.infoWinOn = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN, true) as boolean;
    // 左右点按互换（2026-11-09 新增）：全局开关，进场读一次（与信息窗/状态栏同款口径）。
    // ⚠️ 默认值必须与 `MySetPage.ets` 的 `getSync(SET_READER_TAP_SWAP, false)` 一致，
    //    否则会出现"设置页显示开、阅读页仍按默认方向"。
    this.tapSwapOn = PreferencesUtil.getSync(MySetConstants.SET_READER_TAP_SWAP, false) as boolean;
    hilog.info(0x0000, 'testTag', 'reader tapSwap=%{public}s mode=%{public}d',
      this.tapSwapOn ? 'on' : 'off', this.readMode);
    // 显示系统状态栏（2026-10-19 新增）：全局开关，进场读一次（与信息窗同款口径）。
    // ⚠️ 必须在下面那个 620ms 的"进入沉浸"块之前读到，否则那个块拿不到用户的选择。
    // ⚠️ 2026-10-24 外屏：**强制关**。用户原话「显示系统状态栏（就算这个开关开着，
    //    对于外屏也无效）」—— 外屏只有 326×326vp，状态栏会吃掉宝贵的纵向空间。
    //    这里在读取处直接短路，后面所有消费点（`readerTopInset()` / 系统栏设置 /
    //    信息窗左段显隐）都不用各自判断，单点收口。
    this.readerStatusBarOn = this.outerMinimal
      ? false
      : (PreferencesUtil.getSync(MySetConstants.SET_READER_STATUS_BAR, false) as boolean);
    // 信息窗元素子开关（2026-10-19 新增）：与设置页同一批键、同一套默认值
    // （时间 2 = 时:分:秒；电量/书签/防窥/定时 默认开 ⇒ 默认观感与改动前一致）。
    this.infoWinTimeMode = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_TIME, 1) as number;
    this.infoWinBatteryMode = MySetConstants.infoBatteryMode(
      PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_BATTERY, 1));
    this.infoWinBookmarkShow = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_BOOKMARK, true) as boolean;
    this.infoWinAntiPeepShow = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_ANTIPEEP, true) as boolean;
    this.infoWinTimerShow = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_TIMER, true) as boolean;
    this.infoWinPageNoShow = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_PAGENO, true) as boolean;
    // 信息窗位置/间距（2026-10-31 用户拍板）：设置页改，阅读页进场读一次
    // 信息窗位置（0=顶部 / 1=底部；2026-11-15 VIP 预览一次性覆盖）：预览标志 + 预览书名
    // 双重判定 ⇒ 只影响「VIP 弹窗 → 预览效果」的固定排布（信息窗强制顶部），全程不碰
    // 用户真实设置（全局键不被写）；面板预览与真实书籍走原值。
    if (this.isSkinPreviewMode()) {
      this.infoWinPos = 0;
    } else {
      this.infoWinPos = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_POS, 0) as number;
    }
    this.infoWinGapVp = PreferencesUtil.getSync(MySetConstants.SET_INFO_WIN_GAP, -4) as number;
    // 正文绝对显示区调试浮层（2026-11-05 新增）：与信息窗同款口径，进场读一次
    this.debugTextAreaOn =
      PreferencesUtil.getSync(MySetConstants.SET_READER_TEXT_AREA_DEBUG, false) as boolean;
    if (this.debugTextAreaOn) {
      hilog.info(0x0000, 'testTag',
        'debugArea: x=%{public}s w=%{public}s top=%{public}s bottom=%{public}s h=%{public}s',
        this.debugAreaLeftVp().toFixed(2), this.debugAreaWidthVp().toFixed(2),
        scrollTopInsetVp().toFixed(2), scrollBottomInsetVp().toFixed(2),
        this.debugAreaHeightVp().toFixed(2));
    }
    // 主题皮肤层（2026-11-06 P1.4）：进场读一次 + 槽位解析（默认关 ⇒ 默认外观零变化）
    this.skinOn = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_ON, false) as boolean;
    // VIP 预览（2026-11-16）：**无视总开关**强制开 —— 非 VIP 用户根本进不了主题面板，
    // 「阅读皮肤」总开关对他们恒为默认关（false），而 build 树里 `if (this.skinOn)` 会整层
    // 不建 ⇒ 拉新预览是空白。预览是自带演示，开关状态不该管到它（退出即随书销毁，不落盘）。
    if (this.isSkinPreviewMode()) {
      this.skinOn = true;
    }
    // 留白带等比平铺（2026-11-06 A/B，默认关 = 与改动前一致）
    this.skinTile = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_TILE, false) as boolean;
    // 信息条跃显趴伏位置（2026-11-07，0=信息窗上方 / 1=下方；规范 §2.3 锚点公式）
    this.skinLeanPos = PreferencesUtil.getSync(MySetConstants.SET_READER_SKIN_LEAN_POS, 0) as number;
    this.resolveSkinSlots();
    this.syncInfoTicker();
    // ── 信息窗电量（2026-10-19 新增）：订阅电池变化公共事件 ──────────────────
    // 与 `syncInfoTicker()` 的秒级刷新分工：时间/倒计时走 1s 定时器，电量走系统事件
    // （`usual.event.BATTERY_CHANGED`）⇒ 掉电/插拔充电器立刻反映，不额外耗电轮询。
    // 退书在 `aboutToDisappear` 里 `BatteryStatus.stop()`。
    BatteryStatus.start((soc: number, charging: boolean): void => {
      this.infoBatterySoc = soc;
      this.infoCharging = charging;
    });
    // 标定值要在 readerSetting 载入之后再读（自动行高系数依赖字号/行距）
    this.loadCalib();
    // ── 应用接续（2026-10-24）：对端恢复时按"接续落点"开卷 ──────────────────
    // `continueSpine/continueDomPos` 由 `Index.onContinuePending()` 从源端 wantParam
    // 带过来。有值就优先用它，**而不是**本书持久化的 `localBookDurChapterPos` ——
    // 否则会落到"本机上次读到的地方"，而不是"另一台设备此刻读到的地方"。
    // `domPos` 是字符级 DOM 锚点（与排版无关）⇒ 跨设备、跨字号、跨翻页模式都精确。
    const cSpine: number = temp.continueSpine ?? -1;
    if (cSpine >= 0) {
      // ── 双坐标兜底（用户 2026-10-24 同意）────────────────────────────────
      // 主坐标 `domPos` 是源端引擎产出的字符串；若它为空/格式异常，用备用坐标
      // `nodeIndex + charOffset` 在本机**重新生成**同构 domPos（`domPosFor` 是纯
      // 格式化，与排版无关，两端结果一致）⇒ 不会因为源端字符串异常而落回首页。
      let dp: string = temp.continueDomPos ?? '';
      const nIdx: number = temp.continueNode ?? -1;
      const cOff: number = temp.continueChar ?? 0;
      if (dp.length === 0 && nIdx >= 0) {
        dp = domPosFor(nIdx, cOff);
        hilog.info(0x0000, 'ContinueIdx',
          'startPlay: domPos empty, rebuilt from node=%{public}d char=%{public}d -> %{public}s',
          nIdx, cOff, dp);
      }
      hilog.info(0x0000, 'ContinueIdx',
        'startPlay from CONTINUE: spine=%{public}d domPos=%{public}s node=%{public}d char=%{public}d book=%{public}s',
        cSpine, dp, nIdx, cOff, this.bookData.bookName);
      // 记录接续目标 ⇒ 首帧 pageShow 后做「句内微调」校验（见 tryContinueFineTune）
      this.continueFineTuneArmed = true;
      this.continueFineTuned = false;
      this.continueTargetSpine = cSpine;
      this.continueTargetNode = nIdx;
      this.continueTargetChar = cOff;
      this.startPlay(this.bookData.bookUrl ?? '', cSpine, dp);
    } else {
      // ── 2026-12-01 进度重构（步骤 3）：读口统一走 `ProgressStore.load()` ──────
      //   它内部已按 `updatedAt` 裁决"内存与磁盘谁新"，取代原来
      //   `ReaderPosMemory.recall()`（TTL 5min + 无条件优先于磁盘）的写法 ——
      //   那套在"退出瞬间最后一次上报还没到"时会用旧内存顶掉新磁盘。
      //   无记录（`rec === null`）⇒ 回退 `localBookDurChapterPos` 的旧口径。
      const rec: ProgressRecord | null = ProgressStore.load(this.bookData.bookName);
      const sp: number = rec !== null ? rec.spine
        : (this.bookData.localBookDurChapterPos?.resourceIndex ?? 0);
      const dp: string = rec !== null ? rec.toDomPos()
        : (this.bookData.localBookDurChapterPos?.startDomPos ?? '');
      // ★ 终态：进书即把落点写入**唯一真理** `live*`。
      //   为什么必须在这里也写：`pageShow` 要等引擎排完版才来，若用户"进书立刻退出"
      //   （或排版失败走兜底），`persistFinalPosition` 读的就是 `live*`——
      //   不先对齐就会写出 0/旧值。这是"入口也必须是真理来源"的一致性要求。
      const ps0: number[] = parseDomPos(dp);
      this.liveSpine = sp;
      this.liveNode = ps0[0];
      this.liveChar = ps0[1];
      hilog.info(0x0000, 'ContinueIdx',
        'startPlay from %{public}s: spine=%{public}d domPos=%{public}s book=%{public}s',
        rec !== null ? 'PROGRESS_STORE' : 'LOCAL', sp, dp, this.bookData.bookName);
      this.startPlay(this.bookData.bookUrl ?? '', sp, dp);
    }
    // ── 接续参数**一次性消费**（2026-11-09 修「颜色/落点被重放」）──────────────
    // 事故机理：`temp` 就是 `this.initParam`（`:492` 注释：普通字段接住、**不做深拷贝**，
    //   保持对象引用）⇒ 它就是 `Index` push 时那个 `ReaderRouteParam` 对象，而**全仓没有
    //   任何地方清空 `continue*`**。于是只要本页重建（折叠展开 / 窗口重建 —— 真机日志
    //   实证 `aboutToAppear` 会再跑一次，见上方 `:5133` 与 `ContinueBridge` 代际注释），
    //   源端的日/夜、字色、主题色、以及接续落点就会**再套一遍** ⇒ 用户在本机改过的外观
    //   被无声顶回去（本工程另一分支 `a7dddfc` V9.4.0 就同一现象定过案，那里是整体停用；
    //   这里选更精确的"消费即失效"，正常接续仍照常生效）。
    // 为什么落在这一行：上面三段（自绘首帧落点 `:4992` / 排版字段 `:4907-4958` /
    //   分页 `startPlay :5107-5131`）已把 `continue*` **全部读完**，此后它只剩重放副作用。
    this.consumeContinueParams(temp);
    // ── 应用接续（2026-10-24）：本页进入 ⇒ 向系统声明"可接续" ─────────────────
    // 官方 `setMissionContinueState(ACTIVE)`：非此页时系统不显示接续入口。
    // 2026-11-06 改走**带代际的会话对**：折叠重建时旧页的 aboutToDisappear 晚于
    // 本页到达（真机日志 `.904 true → .159 false`），无代际校验会把 ACTIVE 覆盖回 false
    // ⇒ 进入领令牌、销毁凭令牌关闸（见 ContinueBridge.openReaderSession 注释）。
    this.continueSessionToken = ContinueBridge.openReaderSession(
      this.getUIContext().getHostContext() as common.UIAbilityContext);
    // 接续书签快照（2026-11-09）：进书后刷一次 ⇒ 首次 `publishContinueState` 就带着它。
    // 不 await：书签只服务"下一次接续"，不该挡住首帧。
    this.refreshContinueBookmarks();
    // 桌面快捷方式「快速听书」：等就绪后自动开播（见 autoStartListenWhenReady）
    if (temp.quickListen === true) {
      this.autoStartListenWhenReady(0);
    }
    //修改为设置的主题，需要在初始化阅读器后设置
    // 诊断（临时）：确认 aboutToAppear 的尾部真的执行到了
    // ★ 「正在排版…」占位：延 250ms 才显示（正常书首屏 <250ms，不加延迟会闪一下）
    setTimeout((): void => {
      if (!this.firstPageReady) {
        this.showTypesettingHint = true;
      }
    }, 250);
    hilog.info(0x0000, 'testTag', 'reader: aboutToAppear tail, nightMode=%{public}s',
      String(this.settingState.nightMode));
    // ★ 构建标记（2026-10-31，安装验证用）：装完必须看到这条时间戳变化，
    //   否则说明 hdc 的 "install bundle successfully" 是假成功（版本降级/被拒）。
    hilog.info(0x0000, 'testTag', '===== BUILD V2026-10-31T16:22 =====');
    this.colorMode = this.settingState.nightMode ? 0 : 1
    // ★ 顺序不能反：先把"阅读器在栈顶"立起来，再写夜间开关 ——
    //   `NightMode.desiredDark()` 用 `readerActive` 判断"该走阅读器分支"，
    //   反过来的话（先写开关）会让 `Main` 的 Watch 用"书架页签"的规则算错一次。
    NightMode.setReaderActive(true);
    // 立刻**记录**阅读器的日/夜间（`desiredDark()` 随时可能被问，比如系统配置回调）；
    // 真正的 Ability 配色翻转在下面的延迟块里。
    NightMode.setReaderNight(this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    // ── 屏闪修复（2026-09-23）────────────────────────────────────────────────
    // 系统级三件事推迟到**入场转场结束后**（长take 560ms / 系统转场≈600ms ⇒ 取 620ms）：
    //   ① 冻结顶部避让 → ② 隐藏系统栏（顺序不能反：先冻结再隐藏，否则 avoidAreaChange
    //      会把 topRectHeight 改成 0，主页所有页面都用它做顶部避让 ⇒ 主页上下跳 38.81vp）；
    //   ③ Ability 配色按书的日/夜间翻转（材质/弹窗跟随书页）。
    // 原缺陷：push 当帧就做这三件事 ⇒ 转场中途世界发生系统级重涂与避让跳变（屏闪）。
    setTimeout((): void => {
      if (this.disposed) {
        // 用户在转场期间就退出了：不再进入沉浸态，系统栏保持原样。
        return;
      }
      WindowAbility.getInstance().freezeTopRect();
      // ── 系统栏（2026-10-19 改造：支持「显示系统状态栏」真穿透）────────────────
      // 关（默认，老行为）：`[]` = 状态栏与导航栏全隐藏，阅读页满屏。
      // 开：只显示状态栏（`['status']`；names 是**要显示**的栏，空数组才是全隐藏），
      //     并把它的底色设成全透明 ⇒ 露出我们自己的阅读背景（真穿透）。
      //     导航栏仍然隐藏，底部菜单/悬浮条的布局完全不变。
      // ⚠️ 2026-10-24：具体动作抽到 `applyReaderSystemBar()` —— 折叠到外屏时
      //    `onOuterMinimalChanged()` 要用**同一套**动作把状态栏关掉，
      //    两处必须同源，否则会出现"折叠后状态栏颜色/显隐与进场时不同"。
      this.applyReaderSystemBar();
      this.syncAbilityColorMode();
    }, UiMotion.LT_ENTER_DUR + 60);
  }

  private async startPlay(path: string, resourceIndex: number, domPos: string) {
    // 换书/换解析器 ⇒ 书签锚点作废（新书的进度不沿用上一本）
    this.anchorValid = false;
    // 换书 ⇒ 页码估算缓存作废（方案 A：只清本章缓存，不扫全书）
    this.resetPageEstimate();
    try {
      let context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      // ★★ 2026-10-09「转译版」接线（用户拍板）★★
      //   格式/编码异常的书 ReaderKit 会 `Engine parse ... failed` ⇒ 零目录 + 首屏 4.6 秒黑屏。
      //   这里先问 `BookNormalizer`：命中缓存直接给转译版路径；没缓存且我们自己能切出章节
      //   就返回 null（不折腾，走原文件）；切不出才现场规整并缓存（**只新增文件，不动原书**）。
      //   ⚠️ 换路径之后 **TTS 也必须用同一个路径**（见 `effectiveBookPath`），
      //      否则 ReaderKit 按转译版排版、TTS 按原文件取正文 ⇒ 章号/正文对不上。
      let usePath: string = path;
      // ── 新格式（PDF / DOCX）：先转成 ReaderKit 能读的 epub（2026-10-19）────────
      // 为什么必须在 `BookNormalizer` **之前**：
      //   `BookNormalizer` 只处理纯文本（`TEXT_EXTS=['.txt']`，见其 :97），PDF/DOCX 交给它只会得到
      //   "没缓存且切不出章节"的结论；而 `BookSourceResolver` 会命中缓存或现场转换（带进度）。
      // 为什么转换失败要**提前 return** 而不是继续走原逻辑：
      //   把 pdf/docx 直接丢给 `getDefaultHandler` 只会触发引擎兜底（历史实测黑屏 4.6s + 零目录），
      //   所以这里给出明确错误卡（`prepError`），让用户知道是"这本打不开"而不是"软件坏了"。
      if (FMT_MASTER_ENABLED) {
        try {
          const converted: string | null = await BookSourceResolver.ensureReadable(
            context, this.bookData, (p) => {
              this.prepText = '正在准备 ' + extOf(path).replace('.', '').toUpperCase()
                + '… ' + p.done + '/' + p.total;
            });
          if (converted !== null && converted.length > 0) {
            usePath = converted;
            this.prepText = '';
            hilog.info(0x0000, 'testTag', 'startPlay: 新格式 → %{public}s', usePath);
          } else if (BookSourceResolver.epubPathFor(context, this.bookData) !== null) {
            // 属于"需要转换"的格式但转换失败
            this.prepText = '';
            this.prepError = BookSourceResolver.lastError.length > 0
              ? BookSourceResolver.lastError : '这本文件暂不支持打开';
            hilog.error(0x0000, 'testTag', 'startPlay: 转换失败 %{public}s', this.prepError);
            return;
          }
        } catch (e) {
          hilog.warn(0x0000, 'testTag', 'startPlay: resolver err %{public}s',
            e instanceof Error ? e.message : String(e));
        }
      }
      try {
        const norm = await BookNormalizer.ensure(context, this.bookData);
        if (norm !== null && norm.path.length > 0) {
          usePath = norm.path;
          hilog.info(0x0000, 'testTag', 'startPlay: 使用转译版 %{public}s (toc=%{public}d)',
            usePath, norm.toc.length);
        }
      } catch (e) {
        hilog.warn(0x0000, 'testTag', 'BookNormalizer.ensure failed: %{public}s',
          e instanceof Error ? e.message : String(e));
      }
      this.effectiveBookPath = usePath;
      // ★★ 2026-10-23 修「非冷启动二次进书被拉抻」的**唯一根因**（真机日志铁证）★★
      //
      // ── 现象 ────────────────────────────────────────────────────────────────
      //   冷启动 → 竖屏进书（正常）→ 退回书架 → **书架横置** → 横屏进书 ⇒ 整页被横向拉抻。
      //   反过来（先横屏进书、退回、书架竖置后竖屏进书）同样复现。
      //   冷启动第一次进书永远正常 —— 因为那时 `readerSetting` 里还没有上一次的残留值。
      //
      // ── 根因（`docs/日志.md` 同机复现，2026-10-23 21:10:04 那次）─────────────────
      //     `startPlay: viewPort=1840 x 2800 , window=2800 x 1840`
      //                ↑ 竖屏旧值（错）      ↑ 横屏新值（对）
      //     `setPageConfig width is 1244.444`   ← 第一次（对）
      //     `setPageConfig width is 817.7778`   ← 第二次把旧值又写回去了（错）
      //   即：**书架已经识别横屏（window 对），但排版视口用的是上一次进书的竖屏值。**
      //   引擎按 2800 宽排版、却画进 1840 宽的表面 ⇒ 横向拉抻。
      //
      // ── 为什么 `@Watch` 救不了 ───────────────────────────────────────────────
      //   `readerSetting.viewPortWidth/Height` 全工程只有两处赋值：
      //     · `applyViewportNow()`（由 `@Watch('onViewportChanged')` 驱动）
      //     · `windowSizeCb`（由 `WindowAbility.onWindowSizeChange` 的 150ms 防抖驱动）
      //   两者都只在"窗口尺寸**发生变化**"时触发。而第二次进书时**窗口尺寸早就稳定了**
      //   （书架期间就转好了），所以进书瞬间 `@Watch` 一次都不会触发 ⇒
      //   `readerSetting` 全程停留在**上一次进书**的尺寸上。
      //   ⇒ 修法必须**在 `startPlay` 之前主动校准一次**，不能指望监听。
      //
      // ── 取值口径 ─────────────────────────────────────────────────────────────
      //   `windowWidth/windowHeight`（AppStorage，单位 **px**）由
      //   `WindowAbility.initWindowSize()` 在启动时就写入、`onWindowSizeChange` 持续维护
      //   ⇒ 进书瞬间它一定已是**当前真实窗口**尺寸（日志里 `window=2800 x 1840` 即为证）。
      //   `ReaderSetting.viewPortWidth/Height` 官方口径也是 **px**
      //   （documentId `…/readerCore_阅读核心能力/reader-read-core`：「排版视口宽度，单位：px」）。
      //   取不到（≤0，极早期）时不覆盖，保持原值（与旧行为一致，不引入新风险）。
      const bootW: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
      const bootH: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
      if (bootW > 0 && bootH > 0) {
        if (this.settingState.viewPortWidth !== bootW
          || this.settingState.viewPortHeight !== bootH) {
          hilog.info(0x0000, 'testTag',
            'startPlay: viewPort STALE %{public}d x %{public}d -> corrected to %{public}d x %{public}d',
            this.settingState.viewPortWidth, this.settingState.viewPortHeight, bootW, bootH);
          this.settingState.viewPortWidth = bootW;
          this.settingState.viewPortHeight = bootH;
        }
        // 方向状态与密度同源刷新：`aboutToAppear` 里已调 `syncReaderViewSize()` 更新组件尺寸，
        // 这里补齐 `readerSetting` 一侧，保证两者**同一时刻指向同一对值**（防撕裂）。
        this.refreshScaledDensity();
      }
      // 诊断（2026-10-19）：新版式排查用 —— 页图被渲染成"原始像素尺寸"时，第一嫌疑是 viewPort 传错单位
      hilog.info(0x0000, 'testTag',
        'startPlay: viewPort=%{public}d x %{public}d , window=%{public}d x %{public}d , bookPath=%{public}s',
        this.settingState.viewPortWidth, this.settingState.viewPortHeight,
        this.windowWidth, this.windowHeight, usePath);
      let initPromise: Promise<void> = this.readerComponentController.init(context);
      let defaultHandler: Promise<bookParser.BookParserHandler> = bookParser.getDefaultHandler(usePath);
      let result: [bookParser.BookParserHandler, void] = await Promise.all([defaultHandler, initPromise]);
      // ★★ 关键守卫（2026-09-22 修复黑屏）★★
      // `init` / `getDefaultHandler` 是异步的，等待期间用户完全可能已经退出阅读页
      // ⇒ `aboutToDisappear` 里的 `releaseBook()` 已经跑过了。
      // 此时若继续往下调 `registerBookParser` 等，就是在操作**已释放的控制器**，
      // 真机表现为 `[bookparser] Directory does not exist or is not accessible`
      // 并且此后**永远不再产生 `pageShow`**（黑屏）。
      // 所以这里必须先确认组件还活着。详见 `disposed` 字段注释。
      if (this.disposed) {
        hilog.info(0x0000, 'testTag',
          'startPlay: 组件已销毁（快速退出），跳过 registerBookParser/startPlay，避免损坏 ReaderKit 状态');
        return;
      }
      const prevHandler = this.BookHandler;
      this.BookHandler = result[0];
      // 换解析器（换书）⇒ 章节内容缓存作废，避免把上一本的章节带到新书
      if (prevHandler !== null && prevHandler !== result[0]) {
        this.chapterCache.clear();
      }
      // 解析器就绪 ⇒ 允许挂载滚动视图（见 `bookHandlerReady` 字段注释）。
      // ⚠️ 必须放在这里（而不是 startPlay 开头）：此时 `getSpineItemContent()` 才可用。
      this.bookHandlerReady = true;
      // ★ 2026-12-01 进度重构（步骤 3）：把"本书正文总数"注入 ProgressStore，
      //   供其 `save()` 做越界防御 —— 防 bookParser 单例串台时把别的书的章号写进本书进度
      //   （工程已确认该解析器是全局共享的，见 `TtsEngine.ets:1624-1627` 自认注释）。
      try {
        ProgressStore.setSpineTotal(this.bookData.bookName, this.BookHandler?.getSpineList().length ?? 0);
      } catch (e) {
        // 取不到就不设上界（不能因为取不到就把进度写入全部禁掉）
      }
      // 换书 ⇒ 正文号↔目录号 的映射缓存作废（见 catalogIndexForSpine）
      this.spineToCatalog = null;
      this.catalogToSpine = null;
      // ⚠️ 必须直注册默认 handler（2026-09-27 回退）：委托型 handler（加粗 CSS 注入）
      //   在**第二次进阅读器**时会让引擎策略层停摆（内容排版/截图完成但
      //   onPageDataNeedUpdate 不再触发 ⇒ Draw Cur Page 不执行 ⇒ XComponent 无帧黑屏，
      //   真机日志 2026-09-27 01:57）。加粗（正文）暂无安全注入点，诚实搁置。
      this.readerComponentController.registerBookParser(this.BookHandler);
      this.session.publishLtPageBg(this.projectSetting())   // 七轮：发布内容页外观给飞行层（见 ReaderSession 注释）
      this.readerComponentController.setPageConfig(this.settingForBoundary());
      // 应用接续观测（2026-10-24）：**真正下发给引擎**的落点是什么。
      // 与 `startPlay from CONTINUE/LOCAL` 那两行对起来看，就能区分
      // 「参数没传到」/「传到了但引擎按自己的排版重算」两种失败。
      // ⚠️ 2026-11-06：**自绘两档（上下/无动画）不驱动 ReaderKit 引擎**。
      //   真机日志（PuraX 外屏冷启动）：mode=3 时照调引擎 startPlay，
      //   ReaderKit 立刻 `loadDataFailed: Book parser is not initialized`
      //   + `onGetPageDataFailed`（`load failed, errorCode is: 4`）——
      //   自绘档的正文由 NoAnimReader/ReaderScrollView 渲染，引擎这次调用
      //   纯属空转，还每次外屏首启刷一遍错误。
      //   引擎的首次 startPlay 推迟到真正需要分页档时：
      //   `switchReadMode`(自绘→分页) → `requestLocate` → `startPlayAt`，
      //   那条链此刻 BookHandler 已注册（上方 registerBookParser），可正常落位。
      if (this.selfDrawnModeOn()) {
        hilog.info(0x0000, 'testTag',
          'engine.startPlay skipped: self-drawn mode (scroll/none render by themselves)');
      } else {
        hilog.info(0x0000, 'ContinueIdx',
          'engine.startPlay: spine=%{public}d domPos=%{public}s', resourceIndex || 0, domPos);
        this.readerComponentController.startPlay(resourceIndex || 0, domPos);
      }
      const catalogs: bookParser.CatalogItem[] = this.BookHandler?.getCatalogList() || [];
      this.CatalogList.pushAllData(catalogs); //获取目录列表
      // ── 媒体索引（v2，2026-11-26 事故后重做）────────────────────────────────
      // ⚠️ 这里**不再扫全书**。v1 在这里 `void MediaIndex.build(...)` 逐章串行扫 784~1217 章，
      //    主线程被占 4.2~6.2 秒 ⇒ `THREAD_BLOCK_6S` 被 AMS 杀进程，中途切章还把
      //    ReaderKit `libbookparser.so` 搞出 SIGSEGV。现场日志见
      //    `_dsh_shots\2026-11-25-ux-issue\hilog-live.log`。
      // 现在：**当前章由 `pageShow` 驱动按需扫**（见 `scanChapterMedia()`），开书零开销。
      this.bookMedia = [];
      this.mediaSpine = -1;
      // 单源目录（M3，2026-10-05）：把手机端目录**标题**发布成快照，供电脑端 `GET /toc` 用。
      // 电脑端拿这份标题列表，在**与 /book 完全同一串解码文本**上按顺序定位 ⇒ 两端章号/百分比
      // 首次真正对齐（旧实现各切各的，只能靠 12~20 字模糊匹配）。字符偏移由服务端算（见
      // WifiBookServer.locateToc），因为只有服务端同时持有"目录标题"和"正在下发的正文串"。
      // P3 批 A-5：取标题的循环从 `publishBookToc` 移到此处（同一时刻、同一取数口径），
      //   写盘与比较逻辑在 `ReaderSession.publishBookToc(bookName, titles)`。
      // ⚠️ 必须**自带 try/catch**（2026-11-04 复查补）：原来这整段（含 `totalCount()` /
      //   `getData(i)` / 书名读取）在 `publishBookToc` **自己的** try 里，出错只打一行
      //   `publishBookToc failed: …` 就返回；若裸露在此处，它会落进下面 `startPlay` 的
      //   大 catch —— 那个 catch 会**提示并退回书架**（"绝不把用户留在黑屏里"）⇒
      //   目录快照发布失败会把用户踢出阅读页，属行为变化。日志文案与原来逐字一致。
      try {
        const tocTitles: string[] = [];
        const tocCount: number = this.CatalogList.totalCount();
        for (let ti = 0; ti < tocCount; ti++) {
          tocTitles.push(this.CatalogList.getData(ti)?.catalogName ?? '');
        }
        this.session.publishBookToc(this.bookData?.bookName ?? '', tocTitles);
      } catch (e) {
        hilog.error(0x0000, 'testTag', `publishBookToc failed: ${(e as Error).message}`)
      }
      // 注：目录过滤数据源已随弹窗改造搬到 `ReaderCatalogDialog` 内部 ——
      //     它在每次打开时从 `CatalogList.getOriginDataArray()` 重新构建，这里不需要再同步。
      hilog.info(0x0000, 'testTag', 'catalog list length: ' + this.CatalogList.totalCount());
      // 整书进度滑条（2026-10-25）：目录刚就绪 ⇒ 立刻把 thumb 摆到"上次读到哪"。
      // 为什么不只靠 `pageShow` 回写：首次 `pageShow` 可能早于目录 push 完成，
      // 那时 `totalCount()=0` 会直接 return ⇒ thumb 停在 0（用户反馈"第二次进来都是 0"）。
      this.syncSliderPctFromPosition();
      this.checkWebSyncAnchor(resourceIndex || 0);   // 进度同步 v1（2026-10-01）：web 端锚点检查
      this.registerWebSyncListener();                // v1.1：阅读中电脑翻章 → toast 知会
    } catch (err) {
      hilog.error(0x0000, 'testTag', `failed to startPlay, Code is ${err.code}, message is ${err.message}`);
      // ★★ 2026-10-09 用户反馈「有的书进入之后是黑屏」—— 根因与处理都在这里 ★★
      //
      // 真机日志原文（`D:\Arkts\3.8.11\miaoyueKey\日志.md`，10-09 10:19）：
      //   `E  failed to startPlay, Code is 1017010004, message is File is not exist`
      //   （`101701xxxx` 属 **bookParser**；1017010004 = 文件不存在。）
      //
      // 成因：本地书的文件被删/被移走后（例如经 web 传输清理过、或当初是用临时 URI 导入的），
      //   ReaderKit 打不开书；而这里**原来只打一行日志就结束** ⇒ 页面停在空内容上
      //   ⇒ 用户看到的就是**黑屏**（而且反复点也没反应）。
      //
      // ⇒ 修法：明确告知 + **退回书架**，绝不把用户留在黑屏里。
      //   这类失败不可恢复（文件真没了），提示用户重新导入，不要假装能继续。
      const code = err !== undefined && err !== null ? (err as BusinessError).code : -1;
      const msg = err !== undefined && err !== null ? (err as BusinessError).message : '';
      // ⚠️ 文案必须说实话：`1017010004` 的字面是 "File is not exist"，但真机上它**经常是误报**。
      //   同一份日志里 bookparser 先打了真因：
      //     `OpenBook failed,the <private> type is not support.`
      //     `Open book failed, error encoding is <private>.`
      //   ⇒ 真实原因是 **ReaderKit 不支持这个文件的格式/编码**（别的阅读器宽容所以能读），
      //     而不是磁盘上没这个文件。用户按"文件不存在"的提示去删了重导，当然没用。
      const tip: string = code === 1017010004
        ? '打不开这本书：格式或文本编码不受支持'
        : ('打开书籍失败：' + msg);
      this.getUIContext().getPromptAction().showToast({ message: tip });
      // 稍等一拍让 toast 先上屏，再退栈（否则页面一销毁 toast 可能被吞掉）
      setTimeout((): void => {
        AppRouter.pop();
      }, 260);
    }
  }

  /**
   * 进度同步 v1（章节级，2026-10-01 专项）：开书后检查 web 端写回的阅读锚点。
   *
   * 数据流：web 阅读器翻章时 POST /sync → WifiBookServer 写 `WebSync_<书名>`
   * （JSON {title, ts}）→ 本方法在开书 1.2s 后（引擎与目录已就绪）读取：
   * ts 比 `WebSyncSeen_<书名>`（已处理标记）新 ⇒ AlertDialog 询问"跳转到该章？"。
   * 跳转 = 在目录列表按标题匹配章节 index → `startPlay(index, 0)`（引擎现成 API）。
   * 用户忽略 ⇒ 写入 Seen 标记，同一锚点不再打扰。
   * 整链 try/catch 包死：任何异常静默（阅读主流程零回归风险）。
   * 精度说明：v1 章节级（标题匹配）；页级需 domPos↔字符偏移换算（v2）。
   */
  /**
   * 进度同步 v1.1（2026-10-01）：手机**正开着这本书**时，电脑翻章的即时知会。
   * WifiBookServer 收到 web /sync 写锚点后同进程 emitter.emit(20261001)；
   * 此处监听 → 匹配当前书名 → toast 知会（30s 节流，不打断阅读——
   * 用户想跳转：重新打开本书走锚点弹窗，或直接用目录）。
   * 页级/双向跳转的完整互通在 v2（domPos↔字符偏移换算）。
   */
  private registerWebSyncListener(): void {
    try {
      // ⚠️ 2026-10-05（审计 P1-4）：`emitter.on` 是**进程级**全局监听（SDK
      // `@ohos.events.emitter.d.ts:31-35`「global event subscription and publishing
      // capabilities **within a process**」），原来**只注册不解绑** ⇒ 每次开书都多一个
      // 监听，闭包持有整个阅读页实例（含 CatalogList / anchorNodeCache 整章节点文本）
      // ⇒ 内存与句柄随开书次数累积。
      // 现在把回调存进字段，`aboutToDisappear` 里用 **带回调的 off** 精确解绑
      // （`off(eventId)` 那种重载会把**其他**还活着的阅读页监听一起摘掉，
      //  签名见 `@ohos.events.emitter.d.ts:182 off(eventId: number, callback: Callback<EventData>)`）。
      if (this.webSyncListenerCb !== null) {
        return
      }
      const ev: emitter.InnerEvent = { eventId: 20261001 }
      const cb = (event: emitter.EventData): void => {
        try {
          if (this.disposed) {
            return
          }
          const p = (event.data ?? {}) as Record<string, string>
          if (p === null || p === undefined) {
            return
          }
          const name: string = p['name'] ?? ''
          const title: string = p['title'] ?? ''
          if (name === '' || name !== (this.bookData?.bookName ?? '')) {
            return
          }
          // v2：先过"值不值得提示"的判定（水位 + 同章阈值都在 SyncConfig 里）——
          // 电脑只是同章内挪了不到一页 ⇒ 这里直接返回（顺带推进水位），不打扰阅读。
          if (SYNC_V2_ENABLED) {
            const ownTitle: string = this.bookData?.durChapterTitle ?? ''
            const node: number = this.session.pageRange?.startNode ?? 0
            const ownRatio: number = this.anchorNodeCount > 0 ? node / this.anchorNodeCount : -1
            if (syncConfig.pendingWebPos(name, ownTitle, ownRatio) === null) {
              return
            }
          }
          const now: number = Date.now()
          if (now - this.webSyncToastAt < 30000) {
            return
          }
          this.webSyncToastAt = now
          this.getUIContext().getPromptAction().showToast({
            message: `电脑读到了「${title.slice(0, 16)}」章`
          })
        } catch (e) {
          hilog.error(0x0000, 'testTag', `webSync listener failed: ${(e as Error).message}`)
        }
      }
      this.webSyncListenerCb = cb
      emitter.on(ev, cb)
    } catch (err) {
      hilog.error(0x0000, 'testTag', `webSync listener setup failed: ${(err as Error).message}`)
    }
  }

  /** 解绑同步监听（`aboutToDisappear` 调用；必须用带回调的 off，见 registerWebSyncListener 注释） */
  private unregisterWebSyncListener(): void {
    if (this.webSyncListenerCb === null) {
      return
    }
    try {
      emitter.off(20261001, this.webSyncListenerCb)
    } catch (err) {
      hilog.error(0x0000, 'testTag', `webSync listener off failed: ${(err as Error).message}`)
    }
    this.webSyncListenerCb = null
  }

  /**
   * 双锚提取（进度同步 v2）：按 pageRange 取「页首行 / 页末行」各约 40 字摘录。
   * 文本来源与 currentPageFirstLine 同款两级：TtsEngine.currentNodeTexts()
   * （朗读中且同章）→ previewNodeTexts 旁路（默读）。摘录做空白规整，
   * 与 web 端 normEx 同口径 ⇒ 两端可互查定位。
   */
  /**
   * v3.21 优化：节点文本**按章缓存**（`anchorNodeCache`）——默读时旧实现每次翻页
   * 都走 previewNodeTexts 旁路重解析整章（重且异步竞态：连续翻页时旧请求后返回
   * 覆盖新锚 ⇒ 锚停留在很早的位置，用户实测"总出现第三章"）。现在同章翻页
   * 直接复用缓存（零旁路开销、无竞态），跨章才重建。
   */
  private anchorNodeCacheSpine: number = -1
  private anchorNodeCache: string[] | null = null
  /**
   * 本章块节点总数（双端同步 v2 用）：与 `pageRange.startNode` 一起算 **章内位置比例 posRatio**
   * ⇒ 跨端定位时文本锚匹配不到，还能按比例落到大致同一位置（设计文档 §3 R4）。
   */
  private anchorNodeCount: number = 0

  private async webSyncAnchors(): Promise<string[]> {
    const r = this.session.pageRange
    if (r === null || r.startNode < 0) {
      return ['', '']
    }
    try {
      let nodes = TtsEngine.currentNodeTexts()
      if (nodes === null || TtsEngine.currentChapter() !== r.spine) {
        if (this.anchorNodeCacheSpine === r.spine && this.anchorNodeCache !== null) {
          nodes = this.anchorNodeCache
        } else {
          nodes = await TtsEngine.previewNodeTexts(this.BookHandler ?? null, r.spine)
          this.anchorNodeCacheSpine = r.spine
          this.anchorNodeCache = nodes
        }
      }
      if (nodes === null || nodes.length === 0) {
        return ['', '']
      }
      // v2：记下本章节点总数（算 posRatio 用；两端都用"比例"而不是各自的索引）
      this.anchorNodeCount = nodes.length
      // 摘录长度 40，与网页端 `pageAnchors()`（`top.slice(0,40)`）对齐；
      // v2 规定"规整化"口径两端一致 = 去**全部**空白（web 端 `normEx` 同款），
      // 手机这里保留单空格仅用于**显示**，匹配时统一走 `SyncConfig.normEx`。
      const norm = (s: string): string => s.replace(new RegExp('\\s{1,}', 'g'), ' ').trim()
      const startNode: string = nodes[Math.min(r.startNode, nodes.length - 1)] ?? ''
      const endNode: string = nodes[Math.min(r.endNode, nodes.length - 1)] ?? ''
      const topRaw = startNode.slice(r.startChar, r.startChar + 40)
      const botRaw = endNode.slice(Math.max(0, r.endChar - 40), r.endChar + 2)
      return [norm(topRaw), norm(botRaw)]
    } catch (e) {
      return ['', '']
    }
  }

  // 2026-11-04（P3 批 A-5）：`publishBookToc()` 已搬到 `common/reader/ReaderSession.ets`
  //   （连"为什么只发布标题 / 为什么交给服务端算偏移"注释一起搬）。
  //   唯一结构性变化：原来方法内部自己循环 `this.CatalogList` 取标题，现在由**调用点**在
  //   同一时刻建好数组传入（取数时机与内容逐项一致，`totalCount()` 早退口径改由数组长度判定）。

  /**
   * pageShow 挂点：把手机当前位置写进**手机自己的位置槽**（v2 双端同步，见 SyncConfig）。
   * v3.21 两点加固：
   * ① **2.5s 节流**——pageShow 高频触发，旧实现每页都异步取文本+写盘（重且竞态）；
   * ② **ts 单调**——slot.ts 取 max(now, 存量 ts)：即使竞态让旧请求后落盘，
   *    也不会把时间戳拉回去（旧锚永远赢不了新锚的 seen 比对）。
   */
  private writeWebSyncAnchors(): void {
    const now: number = Date.now()
    if (now - this.webSyncLastWriteAt < 2500) {
      return
    }
    this.webSyncLastWriteAt = now
    this.webSyncAnchors().then((a: string[]): void => {
      try {
        if (a[0] === '' && a[1] === '') {
          return
        }
        const name: string = this.bookData?.bookName ?? ''
        if (name === '') {
          return
        }
        // ── 双端同步 v2（2026-10-05）：写**手机自己的槽**，不再与电脑共用键 ──────────
        // v1 的 `WebSync_<书名>` 是"一槽两用"：手机写、电脑也写 ⇒ 谁后写谁赢、
        // 对方的待消费提示被顶掉（审计 H1）。v2 各写各的槽：
        //   `SyncPos_phone_<书名>`（本方法） / `SyncPos_web_<书名>`（服务端代网页写）
        const chCount: number = this.CatalogList.totalCount()
        const chIndex: number = this.bookData.durChapterIndex ?? 0
        const nodeCount: number = this.anchorNodeCount
        // ts 单调（v2 单写者也要）：`webSyncAnchors()` 是异步的，连续翻页时**旧请求可能后返回**，
        // 若直接写 `Date.now()`，槽的 ts 会回退 ⇒ 网页侧的"已消费水位"（记的是较新的 ts）
        // 会把随后真正的更新误判为"已消费"而不提示。
        const prevTs: number = syncConfig.readPhonePos(name).ts
        const pos: SyncPos = {
          v: 2,
          // 序号由 `syncConfig.writePhonePos` → `stamp()` 统一分配（手机进程全局单调）
          seq: 0,
          chTitle: this.bookData.durChapterTitle ?? '',
          chIndex: chIndex,
          chCount: chCount,
          ratio: chCount > 0 ? chIndex / chCount : -1,
          topEx: a[0],
          botEx: a[1],
          posRatio: nodeCount > 0 ? (this.session.pageRange?.startNode ?? 0) / nodeCount : -1,
          ts: Math.max(Date.now(), prevTs),
          writer: 'phone'
        }
        if (SYNC_V2_ENABLED) {
          syncConfig.writePhonePos(name, pos)
        } else {
          // 回退路径（开关关闭）：保持 v1 行为不变，便于一键比较/回退
          let ts: number = pos.ts
          try {
            const prevRaw = PreferencesUtil.getSync(`WebSync_${name}`, '') as string
            if (prevRaw !== '' && prevRaw !== null) {
              const prev = JSON.parse(prevRaw) as Record<string, number | string>
              ts = Math.max(ts, Number(prev['ts'] ?? 0))
            }
          } catch (e) {
            // 存量读不到就用 now
          }
          const payload: Record<string, number | string> = {
            'topEx': a[0],
            'botEx': a[1],
            'title': pos.chTitle,
            'chapterIndex': chIndex,
            'ts': ts,
            'src': 'phone'
          }
          PreferencesUtil.putSync(`WebSync_${name}`, JSON.stringify(payload))
          PreferencesUtil.putSync(`WebSyncSeen_${name}`, ts)
        }
      } catch (e) {
        hilog.error(0x0000, 'testTag', `webSync anchor write failed: ${(e as Error).message}`)
      }
    })
  }

  /**
   * 按章节标题在目录里找**目录下标**（数字优先："第N章"；标题互含兜底）。
   * 与 `anchorJump` 的章定位同口径，抽出来给两处共用。
   *
   * 用途：**电脑端书签/锚点**。网页端的 `chapterIndex` 是它自己按空行分段 + 标题正则
   * 切出来的章下标（`WifiBookServer.ets:723-727`），与手机端目录下标是两套坐标系
   * （审计 H3）⇒ 只能按标题匹配，不能当索引用。
   *
   * @returns 目录下标；找不到返回 -1
   */
  private catalogIndexByTitle(title: string): number {
    const t0: string = (title ?? '').trim()
    if (t0 === '') {
      return -1
    }
    const total: number = this.CatalogList.totalCount()
    const numM = t0.match(/第(\d+)[章节回卷]/)
    const wantNum = numM !== null ? parseInt(numM[1]) : -1
    if (wantNum >= 0) {
      for (let i = 0; i < total; i++) {
        const t: string = this.CatalogList.getData(i)?.catalogName ?? ''
        if (t === '') {
          continue
        }
        const tm = t.match(/第(\d+)[章节回卷]/)
        if (tm !== null && parseInt(tm[1]) === wantNum) {
          return i
        }
      }
    }
    // 标题互含兜底：网页传的 `chapterName` 是"该章首段正文前 30 字"（通常是标题行本身），
    // 手机目录名是 ReaderKit 的 catalogName ⇒ 取前 8 字双向包含判断
    const key: string = t0.slice(0, 8)
    for (let i = 0; i < total; i++) {
      const t: string = this.CatalogList.getData(i)?.catalogName ?? ''
      if (t === '') {
        continue
      }
      if (t.indexOf(key) >= 0 || key.indexOf(t.slice(0, 8)) >= 0) {
        return i
      }
    }
    return -1
  }

  /**
   * 摘录 → 引擎位置（node/char）：在目标章块节点文本中做规整化子串匹配，
   * 命中后经 domPosFor 还原引擎 domPos ⇒ startPlay 精确落位（行级）。
   * 章定位：数字优先（"第N章"），标题互含兜底。
   *
   * ⚠️ 2026-10-05 修（审计 H4）：这里原先把**目录下标**直接当 **spine 号**用
   * （`spine = i` → `previewNodeTexts(spine)` / `startPlay(spine, …)`）。官方文档
   * 原文（documentId `API参考/Reader_Kit_阅读服务/ArkTS_API/bookParser_书籍解析能力/reader-book-parser`）：
   *   「CatalogItem 对应一个目录节点，而 SpineItem 对应一个内容资源文件，**两者并不总是一一对应的**」
   * ⇒ epub/多级目录书会跳到错误的章。现改为与 `jumpToCatalogItem`（`:6301`）、
   *   `jumpToBookmark`（`:6341`）同款的 `getResourceItemByCatalog(item).index` 换算。
   */
  private async anchorJump(excerpt: string, title: string, ratio: number = -1,
    posRatio: number = -1): Promise<void> {
    // 匹配键 12 → **20 字**（2026-10-05 收紧：键太短时重复句子会命中错处；显示仍用短摘录）
    const key = excerptKey(excerpt, 20)
    const total: number = this.CatalogList.totalCount()
    // ① 章定位：标题匹配优先（数字优先 + 前 8 字互含）
    let catalogIdx: number = this.catalogIndexByTitle(title)
    // ② 章定位兜底：跨端比例（两端切分不同，索引不可用，比例可换算）
    if (catalogIdx < 0 && ratio >= 0 && total > 0) {
      catalogIdx = ratioToIndex(ratio, total)
    }
    if (catalogIdx < 0) {
      this.getUIContext().getPromptAction().showToast({ message: '未能定位该进度' })
      return
    }
    const catalogItem = this.CatalogList.getData(catalogIdx)
    if (catalogItem === undefined || catalogItem === null) {
      this.getUIContext().getPromptAction().showToast({ message: '未能定位该进度' })
      return
    }
    // 目录下标 → spine 号（二者不总一一对应，必须换算）
    const spine: number = this.getResourceItemByCatalog(catalogItem).index
    const nodes = await TtsEngine.previewNodeTexts(this.BookHandler ?? null, spine)
    if (nodes === null || nodes.length === 0) {
      this.readerComponentController.startPlay(spine, `${spine}`)
      return
    }
    // ③ 章内定位：文本锚优先（行级最准）；**多个命中时取离"比例推算位置"最近的那个**
    //    （2026-10-05 收紧：旧实现取首个命中，重复句子会落到本章靠前的位置）
    const targetNode: number = posRatio >= 0 ? ratioToIndex(posRatio, nodes.length) : -1
    let bestNode: number = -1
    let bestChar: number = 0
    let bestDist: number = -1
    if (key !== '') {
      for (let n = 0; n < nodes.length; n++) {
        const normed = normEx(nodes[n] ?? '')
        const hit = normed.indexOf(key)
        if (hit < 0) {
          continue
        }
        const dist: number = targetNode >= 0 ? Math.abs(n - targetNode) : 0
        if (bestNode < 0 || dist < bestDist) {
          bestNode = n
          bestChar = hit
          bestDist = dist
          if (targetNode >= 0 && dist === 0) {
            break
          }
        }
      }
    }
    if (bestNode >= 0) {
      // 规整化偏移 ≈ 原文偏移（差异仅为被压缩的空白，行级可接受）
      this.readerComponentController.startPlay(spine, domPosFor(bestNode, bestChar))
      return
    }
    // ④ 章内兜底：跨端章内比例 → 块节点号
    if (posRatio >= 0) {
      this.readerComponentController.startPlay(spine, domPosFor(ratioToIndex(posRatio, nodes.length), 0))
      return
    }
    this.readerComponentController.startPlay(spine, `${spine}`)
  }

  private checkWebSyncAnchor(defaultIndex: number): void {
    try {
      const name: string = this.bookData?.bookName ?? ''
      if (name === '') {
        return
      }
      setTimeout((): void => {
        try {
          // ── v2 路径（2026-10-05，用户确认的结构化方案）────────────────────────
          // 判据全部交给 `SyncConfig.pendingWebPos`：水位按 **webId** 分别记（多台电脑互不干扰）、
          // 同章且位置差 < 一页则不打扰（只推进水位），手机自己的槽结构上不可能自弹。
          if (SYNC_V2_ENABLED) {
            this.checkWebSyncAnchorV2(name)
            return
          }
          // ── v1 回退路径（开关关闭时保持原行为，便于一键比较/回退）────────────
          const raw = PreferencesUtil.getSync(`WebSync_${name}`, '') as string
          if (raw === '' || raw === null) {
            return
          }
          const obj = JSON.parse(raw) as Record<string, number | string>
          const ts: number = Number(obj['ts'] ?? 0)
          const title: string = String(obj['title'] ?? '')
          // v3.20 双锚：web/手机同写的"页首行、页末行"摘录（行级定位键）
          const topEx: string = String(obj['topEx'] ?? '')
          const botEx: string = String(obj['botEx'] ?? '')
          // ── 写者判定（2026-10-05 修"幽灵弹窗"，审计 H2/P0-1）────────────────
          // `src` 由手机写锚点时写死为 'phone'（`:2619`），服务端写网页锚点时记为 'web'。
          // 这里**必须先判写者**：手机自己刚写回去的锚点不该弹"电脑端阅读进度"。
          // （`ts > seen` 那道水位只保证"没提示过"，它拦不住自写自读。）
          const src: string = String(obj['src'] ?? '')
          if (src === 'phone') {
            return
          }
          const seen = Number(PreferencesUtil.getSync(`WebSyncSeen_${name}`, 0) as number)
          if (ts <= seen || (topEx === '' && botEx === '' && title === '')) {
            return
          }
          const nl: string = String.fromCharCode(10)
          const ui = this.getUIContext()
          ui.showAlertDialog({
            title: '电脑端阅读进度',
            // v3.20 双锚（用户设计）：电脑页首/页末各显示一句，用户手动选跳哪个
            message: `电脑读到：${title !== '' ? `「${title.slice(0, 16)}」` : ''}` +
              `${topEx !== '' ? `${nl}页首：${topEx.slice(0, 18)}` : ''}` +
              `${botEx !== '' ? `${nl}页末：${botEx.slice(0, 18)}` : ''}`,
            primaryButton: {
              value: topEx !== '' ? '跳到页首' : '知道了',
              action: (): void => {
                PreferencesUtil.putSync(`WebSyncSeen_${name}`, ts)
                if (topEx !== '') {
                  this.anchorJump(topEx, title)
                }
              }
            },
            secondaryButton: {
              value: botEx !== '' ? '跳到页末' : '取消',
              action: (): void => {
                PreferencesUtil.putSync(`WebSyncSeen_${name}`, ts)
                if (botEx !== '') {
                  this.anchorJump(botEx, title)
                }
              }
            },
            cancel: (): void => {
              PreferencesUtil.putSync(`WebSyncSeen_${name}`, ts)
            }
          })
        } catch (e) {
          hilog.error(0x0000, 'testTag', `webSync check failed: ${(e as Error).message}`)
        }
      }, 1200)
    } catch (err) {
      hilog.error(0x0000, 'testTag', `webSync anchor setup failed: ${(err as Error).message}`)
    }
  }

  /**
   * 双端同步 v2：开书时的"电脑端阅读进度"提示（设计文档 §3 R2/R3）。
   * 判据与水位都在 `SyncConfig.pendingWebPos()`；这里只负责**展示**与**跳转**。
   * 跳转优先级：① `topEx/botEx` 文本锚（`anchorJump` 内）→ ② `ratio` 定位章
   * → ③ `posRatio` 定位章内位置（见 `anchorJump`）。
   */
  private checkWebSyncAnchorV2(name: string): void {
    const ownTitle: string = this.bookData?.durChapterTitle ?? ''
    const node: number = this.session.pageRange?.startNode ?? 0
    const ownPosRatio: number = this.anchorNodeCount > 0 ? node / this.anchorNodeCount : -1
    const pending = syncConfig.pendingWebPos(name, ownTitle, ownPosRatio)
    if (pending === null || pending === undefined) {
      return
    }
    const pos: SyncPos = pending.pos
    const id: string = pending.id
    const nl: string = String.fromCharCode(10)
    /**
     * 三按钮（2026-10-05 用户反馈"没有忽略按钮"）：
     * 原来用 `AlertDialogParamWithButtons`（**只有** primary/secondary 两个按钮，SDK
     * `alert_dialog.d.ts:965-1000`），忽略只能靠右上角 ✕/返回 ⇒ 用户根本看不到"忽略"。
     * 改用 `AlertDialogParamWithOptions.buttons: Array<AlertDialogButtonOptions>`
     * （SDK `alert_dialog.d.ts:1006` + `:1016`，`@since 10`）⇒ 三个并列按钮；
     * 官方注释也写明"超过两个按钮建议用 auto 方向（自动竖向排布）"（`:1017-1021`），
     * 故 `buttonDirection` 用默认 AUTO。
     */
    this.getUIContext().showAlertDialog({
      title: '电脑端阅读进度',
      message: `电脑读到：${pos.chTitle !== '' ? `「${pos.chTitle.slice(0, 16)}」` : ''}` +
        `${pos.topEx !== '' ? `${nl}页首：${pos.topEx.slice(0, 18)}` : ''}` +
        `${pos.botEx !== '' ? `${nl}页末：${pos.botEx.slice(0, 18)}` : ''}`,
      buttons: [
        {
          value: '跳到页首',
          action: (): void => {
            syncConfig.setWatermark(name, id, pos.seq)
            this.anchorJump(pos.topEx, pos.chTitle, pos.ratio, pos.posRatio)
          }
        },
        {
          value: '跳到页末',
          action: (): void => {
            syncConfig.setWatermark(name, id, pos.seq)
            this.anchorJump(pos.botEx, pos.chTitle, pos.ratio, pos.posRatio)
          }
        },
        {
          value: '忽略',
          action: (): void => {
            // 忽略 = 消费这一版（水位推进到该 seq）。语义（用户确认）：
            // "对方**再有新的**进展会再提示一次"，而不是永久静默 —— 否则手机永远不知道
            // 电脑后来读到了 100 章，同步等于失效。
            syncConfig.setWatermark(name, id, pos.seq)
            hilog.info(0x0000, 'testTag', 'webSync ignored: seq=%{public}d', pos.seq)
          }
        }
      ],
      cancel: (): void => {
        // 点弹窗外/返回键：同样按"忽略"处理（否则会出现"没选任何按钮但水位没推进"的悬空态，
        // 下次进来又弹同一个）
        syncConfig.setWatermark(name, id, pos.seq)
      }
    })
  }

  /**
   * `readerSetting` 的字段级纠正与版本迁移（按书）。
   *
   * **为什么必须有这个函数**：`readerSetting` 用 `ReaderSetting_<书名>` 按书持久化，
   * 读取时 `getSync(key, 默认值)` 是**存量值优先于新默认值** ⇒ 只要本地存过一份，
   * 代码里改默认值就永远不会作用到这本老书（HANDOFF §4 坑 6 真机实测：
   * 卸载重装才正常）。而 `readerCore.ReaderSetting` 的 13 个字段里没有版本字段，
   * 只能在对象外旁路存版本号。
   *
   * 两件事：
   *  ① `scaledDensity` **每次都从系统刷新** —— 它是系统/设备属性（文本缩放因子），
   *     不是用户偏好，持久化它本身就是错的：系统缩放变化后旧值会把新值盖回去。
   *     官方文档 `开发指南/Reader_Kit_阅读服务/书籍内容排版/修改阅读设置/监听文本缩放因子变化/reader-setting-scaled-density`
   *     要求「更新 ReaderSetting 的 scaledDensity 属性，触发 setPageConfig 重新进行页面排版」。
   *  ② 版本化迁移：`ver < RS_SETTING_VER` 时按序补齐。
   */
  private migrateReaderSetting(): void {
    let changed = false;
    // ① scaledDensity：以系统当前值为准（设备属性，不随书持久化）
    const sysScaled = display.getDefaultDisplaySync().scaledDensity;
    if (sysScaled > 0 && this.settingState.scaledDensity !== sysScaled) {
      hilog.info(0x0000, 'testTag', 'rs-migrate: scaledDensity %{public}s -> %{public}s',
        String(this.settingState.scaledDensity), String(sysScaled));
      // 2026-11-04（S2-c 第八批）：迁移属"装载期"，设备真值 → 模型 → 快照
      this.settingState.scaledDensity = sysScaled;
      changed = true;
    }

    // ② 版本化迁移
    const verKey = `ReaderSettingVer_${this.bookData.bookName}`;
    const ver = PreferencesUtil.getSync(verKey, 0) as number;
    if (ver < RS_SETTING_VER) {
      // v0 → v1：字体族名占位字面量 → 真实族名。
      // 旧值 '系统字体' / 'system' / 'HarmonyOS Sans' 会被排版引擎模糊匹配成
      // HarmonyOS Sans Condensed（窄体）。全项目 grep 确认 UI **不提供**
      // fontName / fontPath 自定义入口（只有 fontSize/lineHeight/主题/翻页/nightMode 可改），
      // 故此处纠正不会覆盖任何用户选择。
      if (ver < 1) {
        const fn = this.settingState.fontName;
        // ⚠️ 'HarmonyOS Sans' 已是字体管理弹窗里的合法系统字体（2026-09-26），不再当占位值重置
        if (fn === undefined || fn === null || fn.length === 0 || fn === '系统字体'
          || fn === 'system') {
          // 2026-11-04（S2-c）：迁移写点也要走模型（迁移属"装载期"，值以迁移结果为准）
          this.settingState.fontName = SYSTEM_CJK_FONT_NAME;
          // ⚠️ 2026-10-12：这里**原来会写系统字体绝对路径**，正是乱码的源头之一
          //   （旧书迁到 v1 时被种下 `fontPath=/system/fonts/…`）。
          //   现在只给族名，路径留空；下面的 v2 迁移会再把存量脏值清一遍。
          changed = true;
          hilog.info(0x0000, 'testTag', 'rs-migrate: v0->v1 fontName -> 鸿蒙黑体');
        }
      }
      // v1 → v2（2026-10-12 二次修订）：**保证 `fontPath` 有值**。
      //   初版这里写的是"把系统字体路径清空"，那是**错的方向**：真机日志（19:55:23，
      //   卸载重装后）证明清空后引擎照样按 `fontName` 来索要 `鸿蒙黑体.ttf`，
      //   而字体分支只认 `fontPath` ⇒ 回 0 字节 ⇒ 整篇乱码。
      //   ⇒ 现在反过来：只要为空就补上系统中文黑体的真实路径，与 `loadFontBytes()`
      //     的入参解析形成双保险。
      if (ver < 2 && (this.settingState.fontPath === undefined
        || this.settingState.fontPath === null || this.settingState.fontPath.length === 0)) {
        this.settingState.fontPath = SYSTEM_CJK_FONT_PATH;
        changed = true;
        hilog.info(0x0000, 'testTag', 'rs-migrate: v1->v2 restore fontPath %{public}s',
          SYSTEM_CJK_FONT_PATH);
      }
      PreferencesUtil.putSync(verKey, RS_SETTING_VER);
    }

    // ④ 全局排版回填（2026-09-27「同步全局」拓展）：本书不在字体覆盖登记表里
    //    且存在全局排版记录 ⇒ 应用全局的 字体/字号/行距。背景家族由 ReaderBgGlobal
    //    在 restoreCustomBg 里管，两者互不掺和。必须在下方 ensureRegistered 之前
    //    （回填进来的沙箱字体也要注册到 ArkUI 测量通道）。
    const bookName: string = this.bookData.bookName
    if (bookName !== undefined && bookName !== null && bookName.length > 0
      && !ReaderFontLib.fontInOverride(bookName)) {
      const g = ReaderFontLib.loadFontGlobal()
      if (g !== null) {
        // 2026-11-04（S2-c）：字体三件套 + 字号 / 行距真源都在模型，这里同步两处
        this.settingState.fontName = g.fontName
        // 全局记录里若 fontPath 为空，补系统中文黑体路径（与 v2 迁移同策略）
        this.settingState.fontPath =
          (g.fontPath === undefined || g.fontPath === null || g.fontPath.length === 0)
            ? SYSTEM_CJK_FONT_PATH : g.fontPath
        this.settingState.fontSize = g.fontSize
        this.settingState.lineHeight = g.lineHeight
        changed = true;
      }
    }

    // 字体管理（2026-09-26）：本书若用沙箱导入字体，先注册到 ArkUI 侧
    // （高亮测量通道 / 沉浸层按 fontName 渲染，走 @ohos.font；引擎侧走 resourceRequest 不依赖此）
    // 2026-10-20：注册是异步的，完成后再逼一次重排 —— 否则首帧可能抢在注册之前，
    // 而滚动层的 List 项参数不变就不会自己重排 ⇒ 字体永久停在系统默认字形。
    ReaderFontLib.ensureRegistered(this.getUIContext(), arkFontName(this.projectSetting()),
      this.settingState.fontPath, (): void => {
        this.fontSerial++
      });
    // ③ 有改动才回写（pageShow 也会写，这里保证"打开即纠正"能落地）
    if (changed) {
      PreferencesUtil.putSync(`ReaderSetting_${this.bookData.bookName}`, this.settingForBoundary());
    }
  }

  /**
   * [已删除 2026-09-23] `colorModeChange()` Watch —— 它原来挂在 `@StorageLink('colorMode')`
   * 与系统深浅色共用的键上，是"冷启动后切夜间底栏不适配"竞态的根源。
   * 现在本页 `colorMode` 为私有状态：持久化由 `dispatchBarAction(2)`（日夜键）与
   * `aboutToAppear`（进书恢复）直接负责；Ability 配色由 `syncAbilityColorMode()` 负责。
   */

  /**
   * 阅读页 4 条 Slider（底栏「本章」+ 设置面板「亮度/字号/行距」）的**已选段颜色**。
   *
   * 原先是写死的 `'rgba(0, 0, 0, 0.04)'`（一层极淡的黑，用来"让轨道几乎贴在材质上"）。
   * 它**不在** `syncAbilityColorMode()` 能管的范围内 —— `selectedColor` 是我们显式设的，
   * 系统不会替我们做深浅色适配 ⇒ 夜间（深底）下等于不可见。
   * ⇒ 夜里换成同量级的**淡白**，亮暗两档观感对称。
   * 未选段（轨道）颜色我们没设 ⇒ 跟随系统配色，`syncAbilityColorMode()` 已经把它带成深色。
   */
  private sliderSelectedColor(): string {
    return this.colorMode == 0 ? 'rgba(255, 255, 255, 0.16)' : 'rgba(0, 0, 0, 0.04)';
  }

  /**
   * 把「本页日夜模式」下发给 **App 级夜间开关 + UIAbility 配色** —— 唯一的收口点。
   *
   * ── 为什么必须有（真机截图 + SDK/官方原文，完整取证见 `common/utils/NightMode.ets`）──
   * 阅读页夜间时，只有 `backgroundColor` 三元的节点会变色，**"系统画的底色"不会**：
   *   · 进度胶囊（多一层 `backgroundBlurStyle(COMPONENT_ULTRA_THICK)`）⇒ 浅底白字 ❌
   *   · 底部四页签 / 目录弹窗（沉浸光感 `systemMaterial`）      ⇒ 浅底白字 ❌
   * 因为 `BlurStyleOptions.colorMode` 默认 `ThemeColorMode.SYSTEM`
   * （SDK `…\ets\component\common.d.ts:7058-7071`），而 `ImmersiveOptions`
   * （SDK `…\ets\api\@ohos.arkui.uiMaterial.d.ts:306-429`）**六个字段里没有 colorMode**
   * ⇒ 只能靠 `UIAbilityContext.setColorMode()` 这一个官方开关把整个 Ability 带成深色
   *   （官方 documentId `最佳实践/深色模式适配/bpta-dark-mode-adaptation`：
   *    「应用内提供手动控制深浅色的开关供用户自行选择：…调用 setColorMode() 方法将
   *      ColorMode 设置为 COLOR_MODE_DARK…COLOR_MODE_LIGHT，这样就可以完成对应用
   *      深浅色的手动控制。」）。
   *
   * ⚠️ 2026-09-23 起**不再由本页独占**：用户追加要求「夜间模式下书架的背景还是白色」
   *   ⇒ 夜间开关升级成 **App 级**（`NightMode`），书架页也要跟着深色。
   *   本页只负责两件事：① 把"读者此刻的日夜选择"写进 `NightMode`；
   *   ② 声明"阅读器在栈顶"。真正下发什么配色由 `NightMode.desiredDark()` 统一算。
   */

  /**
   * 亮暗色取证（2026-11-01）：把"阅读器日/夜间 vs 系统深浅色 vs 材质实际生效色"打出来。
   * 用于定位「系统深色 + 阅读页亮色 ⇒ 进度条/设置弹窗黑底黑字」这个偶发 bug。
   */
  private logThemeProbe(when: string): void {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const sysDark: boolean = ctx.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      const readerDark: boolean = this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      const storageDark: boolean = (AppStorage.get<boolean>(NightMode.KEY) ?? false) as boolean;
      hilog.info(0x0000, 'testTag',
        'THEMEPROBE[%{public}s] readerDark=%{public}s sysDark=%{public}s appStorageDark=%{public}s desiredDark=%{public}s isDarkSurface=%{public}s readerActive=%{public}s readerNight=%{public}s',
        when, readerDark ? 'Y' : 'N', sysDark ? 'Y' : 'N', storageDark ? 'Y' : 'N',
        NightMode.desiredDark() ? 'Y' : 'N', NightMode.isDarkSurface() ? 'Y' : 'N',
        (AppStorage.get<boolean>('readerActive') ?? false) ? 'Y' : 'N',
        (AppStorage.get<boolean>('readerNight') ?? false) ? 'Y' : 'N');
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'THEMEPROBE failed');
    }
  }
  private syncAbilityColorMode(): void {
    this.logThemeProbe('before-sync');
    // 亮暗色重构（2026-09-23）：阅读器日/夜间**只**声明到 NightMode 的阅读器分支，
    // 不再写 App 级夜间开关（旧的 `NightMode.set()` 已删除）——书架跟不跟，由三档裁决。
    NightMode.setReaderNight(this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    NightMode.sync(this.getUIContext().getHostContext() as common.UIAbilityContext);
    // 显示系统状态栏时（2026-10-19）：状态栏图标色必须跟着阅读器日/夜间走，
    // 否则「浅色纸 + 白色图标」会看不见。`NightMode.sync()` 只管内容色，
    // 状态栏底色（透明）由这里一并复设，避免只改一半。
    this.logThemeProbe('after-sync');
    if (this.readerStatusBarOn) {
      WindowAbility.getInstance().setStatusBarTransparent(
        this.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
  }

  /**
   * 注册屏幕密度变化回调。
   */
  registerScreenDensityChange() {
    this.screenDensityCallBack = (data: number) => {
      let displaySync = display.getDefaultDisplaySync();
      let scaledDensity = displaySync.scaledDensity;
      if (scaledDensity !== this.settingState.scaledDensity) {
        // ── 2026-11-06 折叠屏：**不再 pop 整本书**（真机日志实证）────────────
        //   PuraX 外屏密度 3.0 / 内屏 2.55，每次开合必跨 ⇒ 原来一折叠就把阅读页 pop 掉，
        //   于是「合上就地切精简版」这条设计在折叠屏上从未生效，全是销毁重建。
        //   折叠机上改为：就地刷新密度 + 按新视口重排（书不退）。
        //   2in1 拖窗口跨 DPI 的自毁兜底**保持不变**（一键回退：删掉这个 isFoldable 分支即可）。
        if (display.isFoldable()) {
          // ⚠️ hilog 不支持带精度的格式（`%.4{public}f` 实测打成乱码，见本文件
          //    BMPULL 那条注释）⇒ 一律先 toFixed 再 %{public}s。
          hilog.info(0x0000, 'testTag',
            'density change on foldable: refresh in place (no pop) %{public}s -> %{public}s',
            this.settingState.scaledDensity.toFixed(3), scaledDensity.toFixed(3));
          this.refreshScaledDensity();
          this.applyViewportNow('density-change-foldable');
        } else {
          AppRouter.pop();
        }
      }
    }
    display.on('change', this.screenDensityCallBack);
  }

  /**
   * **本页当前书名与 DB 对齐后的真值**（2026-10-12 新增）。
   *
   * 背景：`this.bookData` 是路由传入的 `@Prop` 快照，用户在书架**改名后它仍是旧名**。
   * 而 `pageShow` 会把这个名字写进多个"以书名为键"的 Preferences
   * （`BookCurrentData_` / `ReaderSetting_` / `LastReadBookName`）——
   * 写回旧名会让「书架听书圆形按钮」查不到书（`BooksDao.getLastReadBook()` 用
   * `LastReadBookName` 回查 `books` 表），迷你栏就显示旧名（用户反馈的现象）。
   *
   * `pageShow` 是**同步回调不能 await** ⇒ 这里做**缓存**：进页时异步查一次，
   * 广播刷新时再对账。查不到（书还没入库等）时保持空串，调用方回落旧逻辑。
   */
  private resolvedBookName: string = ''

  /** 异步把 `resolvedBookName` 与 DB 对齐（按 id 查，id 是主键不受改名影响） */
  private async refreshResolvedBookName(): Promise<void> {
    const id: number = this.bookData.id ?? -1
    if (id < 0) {
      return
    }
    try {
      const rows: Books[] = await BooksDao.getBookByIds([id])
      if (rows.length > 0 && (rows[0].bookName ?? '') !== '') {
        this.resolvedBookName = rows[0].bookName
      }
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'refreshResolvedBookName err %{public}s',
        e instanceof Error ? e.message : String(e))
    }
  }

  /**
   * 扫**当前章**的媒体（v2，2026-11-26 事故后重做）。
   *
   * ── 为什么只扫当前章（不是优化，是事故修复）
   * v1 扫全书：真实书 784~1217 章、主线程占 4.2~6.2 秒 ⇒ 系统判 `THREAD_BLOCK_6S`
   * 直接杀进程；中途切章还让 ReaderKit `libbookparser.so` 空指针崩溃。
   * 单章一次 `getSpineItemContent` 实测 ≈6ms（5 秒/784 章），完全无感。
   * 用户明确表态：全书清单「毫无意义，完全不重要」⇒ 永久不做。
   *
   * ── 三条护栏
   * ① **同章不重扫**：`mediaSpine === spine` 直接返回（翻页回来不重复扫）；
   * ② **handler 身份校验**：把调用时刻的 handler 与当前 `BookHandler` 一起传给
   *    `MediaIndex.scanChapter`，`await` 回来不等则丢弃（v1 崩溃的直接修复）；
   * ③ **写状态前再验一次** `disposed` 与 `mediaSpine`，防止"慢扫描回来后覆盖新章"。
   */
  private scanChapterMedia(spine: number): void {
    if (this.disposed || spine < 0 || spine === this.mediaSpine) {
      return;
    }
    const handler: bookParser.BookParserHandler | null = this.BookHandler;
    if (handler === null) {
      return;
    }
    // 立刻记下"正在扫这一章"，避免同一章的多次 pageShow 触发多次扫描
    this.mediaSpine = spine;
    // ★ 换章先清空（2026-11-26 用户实测要求：「没有素材就别显示图标，便于直观认知
    //   哪一页有素材」）。旧实现在扫描**回来之后**才改 `bookMedia`，中间这段空窗里
    //   右下角/顶栏图标还是**上一章**的 ⇒ 用户在新章看到的图标多半是残影，
    //   点开才提示"本章没有动图、音频或视频"。
    //   清空是同步的、O(1)（只是换数组引用），scanChapterMedia 本身是异步的，
    //   所以"清空→扫描回来再填"不会闪烁：真的没有就一直空着，真的有一点完立刻出现。
    //   ⚠️ 只在这一处清（单一通路）；`then` 分支里的赋值负责填。
    this.bookMedia = [];
    void MediaIndex.scanChapter(handler, this.BookHandler, spine)
      .then((cm: ChapterMedia | null): void => {
        // ★ 护栏③：期间可能已换书/已销毁/已翻到别的章 ⇒ 结果作废
        if (this.disposed || this.BookHandler !== handler || this.mediaSpine !== spine) {
          return;
        }
        if (cm === null) {
          // 本章没有媒体：清空，入口图标随之消失
          this.bookMedia = [];
          return;
        }
        // 章名走**唯一真源** `CatalogList`（与顶栏 `durChapterTitle` 同口径）
        cm.title = this.CatalogList.getData(this.bookData.durChapterIndex)?.catalogName ?? ('第 ' + (spine + 1) + ' 章');
        this.bookMedia = [cm];
        hilog.info(0x0000, 'MediaIndex', 'ready: spine=%{public}d items=%{public}d',
          spine, cm.items.length);
      })
      .catch((e: Error): void => {
        hilog.warn(0x0000, 'MediaIndex', 'scanChapter rejected: %{public}s', e.message);
      });
  }

  private registerPageShow(): void {
    this.readerComponentController.on('pageShow', (data: readerCore.PageDataInfo): void => {
      // ── 自绘层（滚动 / 无动画）：**忽略引擎的页**（2026-10-20，2026-10-26 扩档）──
      // 自绘档下 ReaderKit 仍在下面跑（为的是切回仿真/横滑时零等待），它照旧会
      // 产出 pageShow。但此刻"页"已经不是用户看到的东西了 —— 位置由自绘层上报
      // （`onSelfDrawnPos()`）。若不在这里早退，引擎的页首会把自绘层的坐标覆盖掉，
      // 表现为：滚动/翻页时进度/书签/目录号乱跳，退出重进还会跳回引擎那一页。
      // 只保留一个作用：首屏信号（让「正在排版…」占位有机会撤掉）。
      if (this.selfDrawnModeOn()) {
        if (!this.firstPageReady) {
          this.firstPageReady = true;
        }
        return;
      }
      // ★ 2026-12-01 进度重构（终态）：分页档也把位置写进**唯一真理** `live*`。
      //   以前这里只写 `bookData.localBookDurChapterPos`，导致"分页档的位置"和
      //   "自绘档的位置"住在两个地方，取值时必须按模式分支（旧 `currentPosition()`
      //   的 4 层瀑布）——那正是"补丁叠出来的正常"的根源。
      //   ⚠️ 现在**不再**写 `localBookDurChapterPos`：它已降级为"仅入口输入 /
      //   Preferences 镜像输出"的边界投影，运行期唯一真理只有 `live*`。
      //   引擎回报的 `startDomPos` 格式为 `X=0#char;@;0`，`parseDomPos` 返回
      //   `[块节点号, 块内字符]`；旧实现只用 node 部分、把 char 丢了 ⇒ 退书写出去 char 恒 0。
      const pp: number[] = parseDomPos(data.startDomPos ?? '');
      this.liveSpine = data.resourceIndex;
      this.liveNode = pp[0];
      this.liveChar = pp[1];
      // 媒体（v2）：按当前章**按需扫**，同章只扫一次（护栏见 `scanChapterMedia`）。
      // 放在这里而不是 `startPlay`：① 章号是引擎排完版给出的真值，不是我们猜的；
      // ② 首屏排版早已完成，6ms 的单章扫描不影响任何感知。
      this.scanChapterMedia(data.resourceIndex);
      // ★ 2026-12-01 进度重构（步骤 3）：分页档的**位置权威更新点**统一走 ProgressStore。
      //   它内部：内存立即更新 + RDB 按 PERSIST_GAP_MS(1200ms) 节流写。
      //   这一次调用同时取代了重构前**两条并存通路**：
      //     · `ReaderPosMemory.remember(...)`（写内存，TTL 5min 且无条件优先于磁盘）
      //     · `pageShow` 里 `putSync(BookCurrentData_)`（自己再写一遍 Preferences）
      //   那两条正是"9 个落点各存一份"的主要来源。`ReaderPosMemory.ets` 已随本步删除。
      const ps: number[] = parseDomPos(data.startDomPos ?? '');
      ProgressStore.save(this.bookData.bookName, data.resourceIndex, ps[0], ps[1]);
      // 应用接续观测（2026-10-24）：引擎**实际落点**。与 `engine.startPlay` 一比即知
      // 接续的 domPos 有没有被采纳（若两者 spine 相同但 domPos 不同 ⇒ 引擎重算了）。
      hilog.info(0x0000, 'ContinueIdx',
        'engine.pageShow: spine=%{public}d startDomPos=%{public}s',
        data.resourceIndex, data.startDomPos);
      // ── 应用接续「句内微调」（2026-10-24）─────────────────────────────────
      // 引擎的 `startPlay(spine, domPos)` 只保证"目标所在的那一页被推出来"，1
      // 实际落点会被**吸附到 B 端自己的页边界**（真机日志：
      //   请求 `13=0#0`(node 6) → 回调 `1=0#0`(node 0)）。
      // 若 B 的页边界离目标很远，用户会看到"接续到了，但读的那句在屏幕外/页尾"。
      // ⇒ 首帧校验：目标若**不在**本页范围内，用工程既有的 `requestLocate()`
      //   再做一次精确落位（它自带 startPlay + 超时逐页逼近 + 结果校验，
      //   书签回跳/TTS 跟随都用这条链，是已验证路径）。
      this.tryContinueFineTune(data);
      // 应用接续（2026-10-24）：每次翻页把"此刻读到哪儿"登记到 AppStorage，
      // 供 `EntryAbility.onContinue()` 打包进 wantParam（不落盘，微秒级）。
      this.session.publishContinueState(this.publishFacts());
      this.bookData.durChapterTitle = this.CatalogList.getData(this.bookData.durChapterIndex)?.catalogName ?? this.bookData.durChapterTitle;
      this.bookData.totalChapterNum = this.CatalogList.totalCount();
      // ── 空书名守卫（2026-10-05，审计 H12）───────────────────────────────────
      // 这几个键都以书名为后缀：书名为空时键会退化成 `BookCurrentData_`（无后缀），
      // **多本空名书会共用同一份进度/设置**。`WebSync_` 那两处本来就有守卫，这里补齐。
      // ⚠️ 只守**落盘**，不 return —— pageShow 后半段还有书签状态/目录号同步/读完判定，
      //    跳过它们会让阅读器自身状态错乱（`writeWebSyncAnchors` 内部已有自己的空名守卫）。
      const bkName: string = this.bookData.bookName ?? ''
      if (bkName !== '') {
        // ⚠️ 2026-12-08 去掉了一处**重复写入**：旧实现在这里先
        //   `putSync(\`BookCurrentData_${bkName}\`, this.bookData)`，
        //   下面又会 `putSync(\`BookCurrentData_${writeName}\`, this.bookData)`。
        //   书没改名时两个名字逐字相同 ⇒ 一次翻页 **两遍 putSync + 两遍 flush**
        //   （`PreferencesUtil.putSync` 内部同步 `flush()`）。
        //   下面那条是**唯一需要的**（`writeName` 已含改名对账，语义更全）⇒ 只留它。
        //   回退：把这一行加回来即可（无副作用，只是多一次 IO）。
        // ★「最后阅读的书」标记 —— 桌面快捷方式「快速听书 / 快速阅读」据此定位目标书。
        //   为什么不用数据库的 `durChapterTime`：**当前阅读页从不写该字段**
        //   （本文件对 durChapterTime 的引用数为 0，只有旧阅读页 ReaderPage2 会写），
        //   实测导致快捷方式永远取不到书。这里在每次翻页时顺手记两个键，读的时候回查 books 表。
        //   同时记 name + url，避免同名不同源的书串台。
        //
        // ⚠️ 2026-10-12：**不在本页改名后把旧名写回去**。
        //   本页的 `bookData` 是路由传入的 `@Prop` 快照，用户在书架改名后它**仍是旧名**；
        //   而 `BooksDao.getLastReadBook()` 是拿这个键去 `books` 表 `equalTo('bookName', …)`
        //   回查的（`BooksDao.ets:546-553`）⇒ 写回旧名会让"书架听书圆形按钮"查不到书
        //   （或取到名字与实际不符的记录，迷你栏就显示旧名 —— 用户反馈
        //   「改名后 minibar 显示旧名」正是这条链）。
        //   ⇒ 改用**预先对账好的缓存**（`resolvedBookName`，见 `refreshResolvedBookName()`）：
        //     `pageShow` 是**同步回调**，不能在这里 await 查库；所以在
        //     `aboutToAppear` / `onPageShow` 以及广播刷新时异步查一次并缓存。
        const writeName: string = this.resolvedBookName !== '' ? this.resolvedBookName : bkName
        if (writeName !== bkName) {
          hilog.info(0x0000, 'testTag',
            'pageShow: book renamed, use fresh name %{public}s (page snapshot was %{public}s)',
            writeName, bkName)
          this.bookData.bookName = writeName
        }
        // ★ 2026-12-01 进度重构（步骤 3 补充）：**这里不再写 `BookCurrentData_`**。
        //   进度（含 `localBookDurChapterPos`）已统一由 `ProgressStore` 负责：
        //     `pageShow` 末尾的 `ProgressStore.save(...)` → 落盘成功后经 `prefsMirror`
        //     回调 → `mirrorPrefsProgress()` 写 Preferences（Q1=A 保留镜像）。
        //   旧实现在这里**每次翻页直接 putSync 一次**（无节流），与 ProgressStore 的
        //   1200ms 节流写**节奏不同** ⇒ 两份 Preferences 值会分叉（谁后写谁赢，不可控）。
        //   ⇒ 本段只保留**非进度**的两个键：
        //     · `LastReadBookName/Url`（桌面快捷方式、书架听书按钮定位"最后读的书"）
        //     · `ReaderSetting_`（排版设置，与进度无关）
        //   回退：把 `putSync(\`BookCurrentData_${writeName}\`, this.bookData)` 加回来。
        PreferencesUtil.putSync('LastReadBookName', writeName)
        PreferencesUtil.putSync('LastReadBookUrl', this.bookData.bookUrl ?? '')
        //  保存阅读器设置。
        PreferencesUtil.putSync(`ReaderSetting_${writeName}`, this.settingForBoundary())
      } else {
        hilog.warn(0x0000, 'testTag', 'pageShow: bookName is empty, skip per-book persist')
      }
      // ── 进度同步 v2（2026-10-01，用户设计）：页首/页末双锚写给 web 端 ──
      this.writeWebSyncAnchors();
      // ReaderKit 页内容范围（唯一坐标来源）：startDomPos/endDomPos 是字符级的页内容映射
      const s = parseDomPos(data.startDomPos);
      const e = parseDomPos(data.endDomPos);
      const endAfter = e[0] > s[0] || (e[0] === s[0] && e[1] >= s[1]);
      const range: PageRange = {        spine: data.resourceIndex,
        startNode: s[0],
        startChar: s[1],
        endNode: endAfter ? e[0] : s[0],
        endChar: endAfter ? e[1] : s[1]
      };
      this.session.pageRange = range;
      // 书签锚点：用户主动翻页（非程序定位）且新页不再覆盖锚点 ⇒ 释放锚点
      if (this.anchorValid && Date.now() - this.lastNavMs > 500
        && !this.rangeCovers(range, this.anchorNode, this.anchorChar)) {
        this.anchorValid = false;
      }
      // 全书页码（纯估算方案 A）：位置变了就刷新，只做算术，不扫全书
      this.refreshBookPageNo();
      // ── PDF：把 spine + domPos 反推成"第几页"（2026-10-19）─────────────────
      // 我们的 PDF epub 是「一章 = FMT_PDF_PAGES_PER_CHAPTER 张页图」，每张图是一个顶层节点，
      // 且 ReaderKit 的 domPos 节点号是 **2×图片下标**（真机探测日志：第 1 张 `0#0;@;0`、
      // 第 2 张 `2#0;@;0`）⇒ 图片下标 = floor(node / 2)。
  // 2026-11-03（R3 收尾）：spine→PDF 页码反推 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。
      // ★ 目录号必须跟随**真实翻页**（2026-09-21 真机日志取证）。
      //   在此之前 `syncCatalogIndex()` 全工程只有**一个**调用点 —— `:852` 的
      //   TTS `onChapter` 回调。也就是说**纯默读时目录号永不推进**，
      //   `durChapterIndex` 一直停在打开这本书时的值 ⇒ 书签记到旧章（真机表现为
      //   第二行显示第一章名 "preface"）、进度百分比与「读完」判定全错。
      //   日志证据：`pageShow: spine=0 …` → `pageShow: spine=1 …`（spine 在推进），
      //   而 `catalog list length: 765` 说明目录本身是有 765 项的。
      this.syncCatalogIndex(range.spine);
      // 目录号刚变过 ⇒ 章节名也要跟着刷新（否则 `:651` 用的是本页 startPlay 之前的旧值）
      this.bookData.durChapterTitle =
        this.CatalogList.getData(this.bookData.durChapterIndex)?.catalogName ?? this.bookData.durChapterTitle;
      // 翻页后刷新书签图标状态（实心/空心）。用 pageRange 的真实位置而不是
      // `bookData.durChapterPos`（后者未必随翻页更新）。
      this.syncBookmarkState();
      // 整书进度滑条（2026-10-25）：把真实位置回写成百分比 ⇒ thumb 跟随阅读进度。
      // ⚠️ 内部自带"拖动中跳过"的门闩（否则手指还在拖、引擎把旧位置写回去 ⇒ thumb 被拽走）。
      this.syncSliderPctFromPosition();
      // 从「我的 → 书签」点进来时的回跳（只尝试一次，见 tryBookmarkJump）
      this.tryBookmarkJump();
      // 「读完」判定（2026-09-21）：读到**最后一章的最后一页**即写入 `finishedTime`。
      this.session.checkFinished(this.bookData);
      // ★ 补写「阅读进度 + 最后阅读时间」到数据库（5 秒节流）。
      //   当前阅读页此前**从不写** `books.durChapterTime` ⇒「我的 → 读过」恒为 0、
      //   书架"最近阅读"排序失效。详见 `BooksDao.stampReadProgress` 的注释。
      this.session.persistReadProgress(this.bookData);
      // 节点模型一致性自检：只统计"当前朗读章"的观测，避免上一章的 pageShow 污染
      if (range.spine === TtsEngine.currentChapter()) {
        TtsEngine.reportObservedMaxNode(range.endNode);
      }
      hilog.info(0x0000, 'testTag', 'pageShow: spine=%{public}d %{public}s..%{public}s | %{public}s',
        range.spine, data.startDomPos, data.endDomPos, TtsEngine.parityHint());
      // 【T2-1 取证】PageDataInfo.state 一直未被读取。SDK 声明它带四态
      // （@hms.core.readerservice.readerComponent.d.ets:496-533
      //   PAGE_WAITING=1 / PAGE_LOADING=2 / PAGE_ON_SHOW=3 / OPEN_BOOK_FAIL=4），
      // 而官方文档《阅读进度通知》说 on('pageShow')「在页面排版成功展示后触发」。
      // 两者表述有张力 → 先加观测取证，不改行为；真机上确认实际出现的取值后再定策略。
      hilog.info(0x0000, 'testTag', 'pageShow-state: state=%{public}d nodeType=%{public}s offset=%{public}d',
        data.state, data.nodeType, data.pageOffset);
      // 手动翻页检测：这次 pageShow 不是我们发起的跳转/搜索 ⇒ 是用户自己翻的。
      // ⚠️ 只靠 locateTarget/flipSearch 判断会误判：跳转超时(700ms)会先清掉 locateTarget，
      // 等 pageShow 迟到时就变成"没请求过" ⇒ 误挂起跟随、而且一挂就不再解除（页面定死）。
      // 所以再加一道"最近 2.5s 内我们发起过跳转"的时间窗。
      const requested = this.session.locateTarget !== null || this.session.flipSearch !== null
        || (Date.now() - this.lastNavMs < 2500);
      this.updateHighlight();
      this.onPageShowLocate(range);
      // ★ 首屏已排版出来 ⇒ 撤掉「正在排版…」占位（第一个 pageShow 即 ReaderKit 排版完成的信号）
      if (!this.firstPageReady) {
        this.firstPageReady = true;
        hilog.info(0x0000, 'testTag', 'first pageShow: 排版完成，撤掉占位');
      }
      // ★★ 2026-10-09：进书时若听书已在播，**在第一次 pageShow 之后**把阅读器定位到朗读处 ★★
      //
      // 为什么要等 pageShow 而不是在 `registerTtsCallbacks()` 里直接做：
      //   `aboutToAppear` 那一刻 ReaderKit 的 `startPlay()` 还没跑完、`pageRange` 还是 null，
      //   此时发定位请求必然"未落位"（真机日志原文：
      //     `locate: startPlay ok spine=174 pos=11=0#0;@;0`
      //     `locate: startPlay 未落位，转翻页搜索 (none)`）。
      //   而 pageShow 是 ReaderKit 自己"排版完成"的信号 ⇒ 只有这时定位才有效。
      //
      // 为什么必须做：光把 `ttsState` 拉回来，**底下的 ReaderKit 页并没有翻到朗读处**
      //   ⇒ 高亮落在错误的页上（用户反馈"进度高亮还是慢"）。
      //   这里复用阅读器**自己的**跟随链路 `autoFollowTts()`（走 `requestLocate`），
      //   不再自造第二套定位。
      if (this.pendingTtsRestoreFollow) {
        this.pendingTtsRestoreFollow = false;
        this.autoFollowTts();
        hilog.info(0x0000, 'testTag',
          'tts restore-follow on first pageShow: spine=%{public}d',
          TtsEngine.currentChapter());
      }
      if (!requested && TtsEngine.getState() === 'playing' && !this.followSuspended) {
        const seg = TtsEngine.currentSegment();
        if (seg !== null && seg.spineIndex === range.spine
          && !this.rangeCovers(range, seg.nodeIndex, seg.charStart)) {
          this.followSuspended = true;
          hilog.info(0x0000, 'testTag',
            'follow: suspended by manual turn (page=[%{public}d#%{public}d..%{public}d#%{public}d], audio=node %{public}d)',
            range.startNode, range.startChar, range.endNode, range.endChar, seg.nodeIndex);
        }
      } else if (this.followSuspended) {
        // 页面又落回朗读位置 ⇒ 自动解除挂起（避免一旦误判就永久定死）
        const seg2 = TtsEngine.currentSegment();
        if (seg2 !== null && seg2.spineIndex === range.spine
          && this.rangeCovers(range, seg2.nodeIndex, seg2.charStart)) {
          this.followSuspended = false;
          hilog.info(0x0000, 'testTag', 'follow: resumed (page covers audio again)');
        }
      }
      // 验证用：把本页正文交给 ArkUI 重新排版，与 ReaderKit 的页边界对账
      this.refreshMeasure(range);
    });
  }

  /**
   * 视口尺寸变化（旋转 / 分屏 / 折叠展开）—— 2026-10-23 新增。
   *
   * ── 为什么必须有它（真机日志铁证）──────────────────────────────────────────
   *   日志里出现过**尺寸与方向不同步**的一次排版下发：
   *     `w=817.77 h=1244.44  ori=landscape`   ← 宽高还是竖屏值，方向却已是横屏
   *   而正常横屏应为 `w=1244.44 h=817.77 ori=landscape`。
   *   引擎按"横屏"处理却拿到竖屏尺寸 ⇒ **整页内容被挤压**
   *   （用户现象：竖屏偶尔被挤压，横屏再竖屏就好）。
   *   根因：`readerSetting.viewPortWidth/Height` 只在某几个入口里被更新，
   *   旋转瞬间若走了别的 `setPageConfig()` 入口（本文件有 30+ 处），
   *   带的就是**上一次的旧尺寸**。
   *
   * ── 做法（2026-10-24 修订）─────────────────────────────────────────────────
   *   ① @Watch 里**只做计时器合流**，不同步任何状态（原①"立即写 readerSetting"
   *      在撕裂态下等于把**错的**尺寸写进去，已废弃）；
   *   ② 合流后 `applyViewportNow()` **重新从 AppStorage 读一对值**，
   *      同一时刻写进 `readerSetting` + 原生组件显式宽高，并刷新密度与方向状态；
   *   ③ 重排本身仍做 **180ms 防抖 + 450ms 兜底**（日志实证一次旋转会连推
   *      6 次 config、每次重排整本书 ⇒ 卡顿 + 闪），只在稳定后重排一次。
   */
  onViewportChanged(): void {
    // ⚠️⚠️ 2026-10-24 修「平板横屏渲染异常」的**核心一处**：@Watch 里绝不能再直接取宽高。
    //
    // ── 根因：撕裂尺寸（torn state）──────────────────────────────────────────
    //   `windowWidth` / `windowHeight` 是**两个独立的 AppStorage 键**，而 AppStorage
    //   没有"批量写"，`WindowAbility.onWindowSizeChange` 只能分两次 set：
    //     AppStorage.setOrCreate('windowWidth',  size.width)    ← 第一次
    //     AppStorage.setOrCreate('windowHeight', size.height)   ← 第二次
    //   本组件两个字段**都挂了 @Watch** ⇒ 一次旋转会**先**回调一次，此刻
    //   `windowWidth` 已是新值、`windowHeight` 还是旧值。
    //   旧实现在那次回调里立刻 `syncReaderViewSize(newW, oldH)` 并把
    //   `readerSetting.viewPortHeight` 写成旧值 ⇒ 原生组件被摆成
    //   「**新的宽 + 旧的（竖屏）高**」 ⇒ 横屏下高度按竖屏算 = 内容被裁切/压扁。
    //   这就是用户报的「平板端横屏状态下渲染异常」的代码级解释
    //   （与另一路"surface 不重新分配"是两个独立成因，两者都已处理）。
    //
    // ── 做法 ─────────────────────────────────────────────────────────────────
    //   ① @Watch 里**只重置计时器**，不同步任何状态；
    //   ② 0ms 后执行：两个键在同一个同步回调里连续写入 ⇒ 宏任务必然排在两者之后，
    //      此时读到的一定是**同一时刻的一对值**；
    //   ③ 一次旋转无论触发 2 次还是 6 次 @Watch，最终只 `applyViewportNow()` 一次。
    if (this.viewportSyncTimer !== -1) {
      clearTimeout(this.viewportSyncTimer);
    }
    this.viewportSyncTimer = setTimeout(() => {
      this.viewportSyncTimer = -1;
      this.applyViewportNow('watch');
      // 横竖/折叠态变化后，当前档位可能已不可用（平板横屏没有仿真档）⇒ 退到横滑
      this.ensureReadModeAvailable();
    }, 0);
  }

  /**
   * 把「当前真实窗口尺寸」一次性应用到阅读器：视口参数 + 原生组件显式尺寸 + 方向/密度状态。
   *
   * **所有入口统一走这里**（@Watch 合流、手动切方向后的轮询），保证任何路径下
   * 算出来的尺寸都来自**同一时刻的两个值**，不会再出现撕裂组合。
   */
  private applyViewportNow(tag: string): void {
    // 重新从 AppStorage 读，而不是用 `this.windowWidth` 字段
    // （@StorageLink 本地字段与 AppStorage 之间存在时序差，详见 registerListener 注释）
    const w: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const h: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    if (w <= 0 || h <= 0) {
      return;
    }
    // ① 立即同步视口参数，保证之后任何 setPageConfig 都自带正确尺寸
    //   2026-11-04（S2-c 第八批）：运行期口径 = **外部真值（窗口）→ 模型 → 快照**。
    //   注意这不是"用户改设置"，但来源仍是页面之外的系统真值，所以与装载期同向；
    //   绝不能写成"模型 → 窗口"（那会让排版尺寸永远停在进书那一刻）。
    this.settingState.viewPortWidth = w;
    this.settingState.viewPortHeight = h;
    // ①' 密度跟着刷新（旋转 / 2in1 窗口缩放后 scaledDensity 可能变，
    //    旧实现只在字段初始化时算一次 ⇒ 一直是旧值，px↔vp 换算基准就错了）
    this.refreshScaledDensity();
    // ①'' 方向状态由**真实窗口宽高**派生，不再依赖本地布尔翻转（防按钮与实际画面脱钩）
    this.syncReaderLandscape();
    // ② **官方标准解法**：同步原生组件的显式宽高（vp）
    //    尺寸状态一变 ⇒ ArkUI 重新布局 `ReadPageComponent` ⇒ 原生 surface 按新尺寸
    //    重新分配（这是修好"挤压/留白"的关键，详见 `readerViewW` 的注释）。
    this.syncReaderViewSize(w, h);
    // ③ 重排防抖：一次旋转只重排一次
    if (this.viewportTimer !== -1) {
      clearTimeout(this.viewportTimer);
    }
    this.viewportTimer = setTimeout(() => {
      this.viewportTimer = -1;
      this.pushViewportConfig(tag + '-180');
    }, 180);
    // ④ 二次兜底：180ms 时 ArkUI 可能**还没完成**新尺寸布局，稳定后再补推一次
    //    （`setPageConfig` 幂等，尺寸没变不会重出纹理）
    if (this.viewportRetryTimer !== -1) {
      clearTimeout(this.viewportRetryTimer);
    }
    this.viewportRetryTimer = setTimeout(() => {
      this.viewportRetryTimer = -1;
      this.pushViewportConfig(tag + '-450');
    }, 450);
  }

  /**
   * 原生阅读组件的尺寸绑定方式（2026-10-24 A/B 开关）。
   *
   * `true`  = **官方 ReaderKit 方式**：`.width('100%').height('100%')` 跟随父容器，
   *           由 ReaderKit 自己按 surface 实测尺寸排版（官方示例即如此）。
   * `false` = 旧做法：绑死 `readerViewW/H`（按窗口 px 手算的 vp 数值）。
   *
   * 真机表现对比见 `build()` 里 ReadPageComponent 处的长注释。
   * 回退只需改这一个布尔。
   */
  private readonly sizeByPercent: boolean = true;

  /** 原生组件宽度（见 `sizeByPercent`） */
  private compWidth(): Length {
    return this.sizeByPercent ? '100%' : this.readerViewW;
  }

  /** 原生组件高度（见 `sizeByPercent`） */
  private compHeight(): Length {
    return this.sizeByPercent ? '100%' : this.readerViewH;
  }

  /**
   * 刷新 ReaderKit 的 `scaledDensity`（2026-10-24 新增）。
   * ReaderKit 的 `viewPortWidth` / 字号都以 **px** 为基准，密度变了而这里不更新，
   * 引擎换算出来的物理尺寸就会整体偏移（横屏 / 2in1 拖动窗口后尤其明显）。
   */
  private refreshScaledDensity(): void {
    try {
      const d = display.getDefaultDisplaySync();
      const sd: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
      if (this.settingState.scaledDensity !== sd) {
        // 2026-11-04（S2-c 第八批）：设备真值 → 模型 → 快照（同 applyViewportNow 的口径）
        this.settingState.scaledDensity = sd;
        hilog.info(0x0000, 'testTag', 'refreshScaledDensity -> %{public}f', sd);
      }
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'refreshScaledDensity failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /**
   * 把 `readerLandscape` 同步成**真实窗口**的宽高比（2026-10-24 新增）。
   *
   * 旧实现只在 `aboutToAppear` 和按钮点击时赋值 ⇒ 一旦系统侧旋转没成功、
   * 或用户用系统手势/外接键盘触发旋转，`readerLandscape` 就与真实方向**永久脱钩**：
   * 图标反向、点一次"转过去"实际是转回来，表现就是「切换按钮异常」。
   */
  private syncReaderLandscape(): void {
    const w: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const h: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    if (w <= 0 || h <= 0) {
      return;
    }
    const land: boolean = w > h;
    if (this.readerLandscape !== land) {
      this.readerLandscape = land;
      hilog.info(0x0000, 'testTag', 'syncReaderLandscape -> %{public}s', String(land));
    }
  }
  /** 把当前 `readerSetting`（已含最新视口尺寸）下发给 ReaderKit */
  private pushViewportConfig(tag: string): void {
    try {
      this.readerComponentController.setPageConfig(this.settingForBoundary());
      hilog.info(0x0000, 'testTag',
        'viewport config pushed(%{public}s) w=%{public}d h=%{public}d',
        tag, this.settingState.viewPortWidth, this.settingState.viewPortHeight);
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'pushViewportConfig(%{public}s) failed: %{public}s',
        tag, e instanceof Error ? e.message : String(e));
    }
  }

  /**
   * 同步原生阅读器组件的**显式尺寸**（px → vp）。
   *
   * 官方最佳实践要求：原生渲染组件的宽高必须绑 `@State` 具体数值，
   * 并在窗口尺寸变化回调里更新 —— 这样 ArkUI 才会重新布局该组件、
   * 原生 surface 才会按新尺寸重新分配（详见 `readerViewW` 字段注释）。
   *
   * @param pxW 窗口宽度（px），不传则从 AppStorage 取
   * @param pxH 窗口高度（px），不传则从 AppStorage 取
   */
  private syncReaderViewSize(pxW?: number, pxH?: number): void {
    const w: number = pxW !== undefined && pxW > 0
      ? pxW : ((AppStorage.get<number>('windowWidth') ?? 0) as number);
    const h: number = pxH !== undefined && pxH > 0
      ? pxH : ((AppStorage.get<number>('windowHeight') ?? 0) as number);
    if (w <= 0 || h <= 0) {
      return;
    }
    const vpW: number = this.getUIContext().px2vp(w);
    const vpH: number = this.getUIContext().px2vp(h);
    // 只在真的变了才赋值，避免无意义重渲染
    if (this.readerViewW !== vpW) {
      this.readerViewW = vpW;
    }
    if (this.readerViewH !== vpH) {
      this.readerViewH = vpH;
    }
    hilog.info(0x0000, 'testTag',
      'syncReaderViewSize: %{public}d x %{public}d px -> %{public}d x %{public}d vp',
      w, h, vpW, vpH);
  }

  /** 视口重排防抖计时器（见 `onViewportChanged()`） */
  private viewportTimer: number = -1;
  /** 视口重排二次兜底计时器（见 `applyViewportNow()` ④） */
  private viewportRetryTimer: number = -1;
  /**
   * `windowWidth` / `windowHeight` 两个 `@Watch` 的**合流计时器**（2026-10-24 新增）。
   * 0ms 即可：两个键在同一个同步回调里连续写入，宏任务必然在两者都落定后执行。
   * 详见 `onViewportChanged()` 的根因注释。
   */
  private viewportSyncTimer: number = -1;
  /** 手动切方向后「等真实尺寸翻转」的轮询计数（见 `waitForOrientationFlip()`） */
  private rotatePollTimer: number = -1;
  private rotatePollAttempt: number = 0;
  /** 终态复核定时器（-1 = 空闲）：轮询结束后 600ms 再核一次稳定终态
   *  （四轮真机实锤：换位设备上"UNSPECIFIED 先到横屏、LANDSCAPE(2) 迟到掰回竖屏"，
   *   轮询可能恰好抓到横屏瞬间而提前判成功 ⇒ 必须复核稳定终态） */
  private rotateSettleTimer: number = -1;
  /** 本次转向通路是否先发 UNSPECIFIED 解锁（进书锁=false，换位重试沿用同策略） */
  private rotateUnlockFirst: boolean = true;
  /**
   * 注册到 `WindowAbility` 的尺寸变化回调句柄（2026-10-24 新增）。
   * 存成字段是为了在 `aboutToDisappear` 里用**同一个引用**精确注销
   * （见 `WindowAbility.offWindowSizeChange()` 的注释：不注销会导致陈旧回调堆积）。
   */
  private windowSizeCb: (() => void) | null = null;
  /** 折叠态监听句柄 + 悬停标记 + 切换保护截止时间（2026-11-01） */
  private foldStatusCb: ((s: display.FoldStatus) => void) | null = null;
  private foldHover: boolean = false;
  private foldGuardUntil: number = 0;
  /**
   * 系统避让区变化回调（2026-11-01 新增，对齐官方最佳实践
   * `最佳实践/多设备功能开发/多设备适配屏幕差异/bpta-multi-device-screen-diff`）。
   *
   * 官方原文：「系统避让区可能会发生变化，例如窗口从全屏模式切换至悬浮窗模式，
   * 需要使用 `on('avoidAreaChange')` 监听系统避让区的尺寸变化，避让区尺寸变化时，
   * 应依据适配规则重新计算内容区域的尺寸」。
   * 存字段同样是为了用同一引用精确注销。
   */
  private avoidAreaCb: ((data: window.AvoidAreaOptions) => void) | null = null;

  /**
   * 手动切换横竖屏（2026-10-23 用户设计：防窥左侧的 symbol 按钮，**仅平板**）。
   *
   * ── 为什么只要"切方向 + 同步显式尺寸"，不需要销毁重建 ────────────────────
   *   前几轮走过两条弯路，都失败且副作用严重，**不要再回去**：
   *     ✗ 只推 `setPageConfig`：日志显示尺寸/方向全对（1244.44 × 817.78 landscape），
   *       画面照样挤压留白 —— 因为它只改排版参数，改不了原生 surface 的分配尺寸。
   *     ✗ 销毁重建组件 / 换新 `ReaderComponentController`：surface 确实重来了，
   *       但新 controller 是全新实例，背景图与材质等设置全丢（用户实测
   *       「背景变了、材质没了，像被陌生渲染接手」），反复切换还会把 ReaderKit
   *       原生状态搞坏 ⇒ 黑屏。
   *
   *   ✓ 正解（官方标准做法）：把原生组件的宽高绑成 `@State` **具体数值**
   *     （`.width(this.readerViewW)`，**不是** `'100%'`），窗口尺寸一变就更新它 ——
   *     ArkUI 会重新布局该原生组件，surface 自然按新尺寸重新分配，
   *     而 controller 与所有设置（背景/材质/字体）全部保留。
   *     依据：官方最佳实践《视频类应用横竖屏切换》
   *     （documentId `最佳实践/影音娱乐/视频类应用横竖屏切换/bpta-landscape-and-portrait-development`）
   *     「将播放窗口的尺寸定义为 @State 状态，并设置到 XComponent 组件上」
   *     「在监听窗口变化的回调中，动态调整 XComponentWidth 和 XComponentHeight」。
   *
   * ── 流程（2026-10-24 重做：不再靠固定 sleep 猜时机）────────────────────────
   *   ① 切方向（`setPreferredOrientation`）并**等它的 Promise resolve**；
   *   ② `waitForOrientationFlip()` **轮询真实窗口宽高**（100ms × 至多 12 次 = 1.2s），
   *      确认"真的翻过来了"才继续 —— 转得慢不会误判、转得快不白等；
   *   ③ 确认后统一走 `applyViewportNow()`：一次性写视口 + 原生组件显式宽高 + 密度 + 方向状态，
   *      内部再带 180ms 主推 + 450ms 兜底（幂等）。
   *   超时（1.2s 仍未翻转）也按**当时的真实尺寸**同步一次，绝不把状态卡死。
   *
   * 回退：把顶栏那个 `SymbolGlyph` 的 `if (this.useManualOrientation)` 删掉即恢复
   *   "没有切换按钮"（此时阅读页仍锁定方向，只是没法手动转）。
   */
  private toggleReaderOrientation(): void {
    if (!this.useManualOrientation()) {
      return;
    }
    // ── 防抖：上一次旋转还在"轮询确认"中 ⇒ 忽略本次点击（2026-11-28 真机修复）──
    //   首轮真机日志（XTS）实证：用户连续快速点击产生 PORTRAIT/LANDSCAPE 两个方向
    //   的请求**在同一秒内打架**，最终窗口停在不确定的方向 = 用户看到的"点不动"。
    //   轮询期间 `rotatePollTimer >= 0`（每次轮询回调开头清 -1，结束/超时归 -1），
    //   以它为"旋转进行中"信号最准确；窗口上限 1.2s，防抖窗口自然收敛。
    //   回退：删掉本 if 即恢复可连点。
    if (this.rotatePollTimer !== -1) {
      hilog.warn(0x0000, 'MYPROBE', 'toggle ignored: rotation in progress');
      return;
    }
    Haptics.tap();
    // ── 2026-10-24 重做：目标方向取「**真实窗口**宽高比」的反面 ────────────────
    //   旧实现用 `!this.readerLandscape` 做目标 —— 而 `readerLandscape` 只在
    //   `aboutToAppear` 与上一次点击时赋值，一旦系统侧旋转没成功（或用户用系统手势、
    //   外接键盘触发过旋转），它与真实方向就**永久脱钩**：
    //   按钮显示"横屏"其实已是竖屏 ⇒ 点一下的目标仍是横屏 ⇒ 系统收到"已经是横屏了"
    //   ⇒ 画面不动，用户看到的就是「切换按钮点了没反应 / 切反了」。
    //   现在目标一律由**当前真实窗口**推导，永远自洽。
    const curW: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const curH: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    const curLandscape: boolean = (curW > 0 && curH > 0) ? (curW > curH) : this.readerLandscape;
    this.rotateReaderTo(!curLandscape);
  }

  /**
   * 无感转向通路（2026-11-28 从 `toggleReaderOrientation` 抽出）。
   *
   * 为什么单独抽：阅读页存活期间**折叠形态变化**也要自动把方向拉回竖屏
   *   （`onReaderFoldFormChanged`），那是系统事件驱动的转向 —— 用户没点按钮，
   *   **不该震一下**（Haptics 属于按钮交互）。抽出后按钮=震动+翻转，形态变化=静默翻转，
   *   翻转机械（乐观状态 + 清轮询 + setOrientationDirect + waitForOrientationFlip）
   *   两处完全同一条通路，不出现第二条方向变更实现。
   */
  private rotateReaderTo(targetLandscape: boolean, isRetry: boolean = false,
    unlockFirst: boolean = true): void {
    // 乐观更新图标状态（`syncReaderLandscape()` 会在尺寸真正翻转后再校正一次）
    this.readerLandscape = targetLandscape;
    // 记住本次通路的解锁策略：进书锁（unlockFirst=false）的换位重试也保持直锁
    this.rotateUnlockFirst = unlockFirst;
    // 清掉上一次可能还在跑的轮询与终态复核
    if (this.rotatePollTimer !== -1) {
      clearTimeout(this.rotatePollTimer);
      this.rotatePollTimer = -1;
    }
    if (this.rotateSettleTimer !== -1) {
      clearTimeout(this.rotateSettleTimer);
      this.rotateSettleTimer = -1;
    }
    this.rotatePollAttempt = 0;
    // ★ 探针（2026-11-28 真机"横竖屏按钮点不动"排查）：
    //   首轮云真机日志显示 XT 上点击后系统只有 PORTRAIT 请求、从无 LANDSCAPE ——
    //   无探针无法区分"onClick 没触发 / useManualOrientation 静默 return / 系统拒绝"。
    //   本行 + 下面的两步法日志，下轮真机日志可直接定位失效环节。收尾可关。
    hilog.warn(0x0000, 'MYPROBE',
      'rotateReaderTo target=%{public}s window=%{public}dx%{public}d form=%{public}d retry=%{public}s unlock=%{public}s',
      String(targetLandscape), this.windowWidth, this.windowHeight, FoldForm.form() as number,
      String(isRetry), String(unlockFirst));
    // ① **两步法**（unlockFirst=true，2026-11-28 真机修复）：先 UNSPECIFIED 解锁、
    //   再锁目标方向。真机（XT 三折叠 G 态）发现：app 处于 PORTRAIT 锁、窗口被系统
    //   限成 M 态竖窗时，直接 setPreferredOrientation(LANDSCAPE) **系统不响应**；
    //   先发 UNSPECIFIED 解除当前锁、紧接锁目标，绕过"锁态→锁态"直达限制。
    //   进书锁传 unlockFirst=false（见 aboutToAppear 注释：锁通常已是同方向，无需解锁）。
    //   回退：调用方传 true 即恢复恒两步。
    // ② **错向自适应重试**（2026-11-29 四轮真机实锤，见 WindowAbility.swap 注释）──
    //   三折叠 WMS 把 PORTRAIT/LANDSCAPE 常量映射反了：发 LANDSCAPE(2) 系统转竖屏
    //   （用户看到"有动画但被打断"——打断者是我们自己的第二个请求）。
    //   轮询终态与意图相反 ⇒ 置位 swap 并用换位后的常量**自动重试一次**（isRetry 防
    //   无限循环）。普通设备首轮即成功，重试分支永不触发 ⇒ 零回归。
    const lockStep: Promise<void> = WindowAbility.getInstance().setOrientationDirect(
      targetLandscape ? window.Orientation.LANDSCAPE : window.Orientation.PORTRAIT);
    const chain: Promise<void> = unlockFirst
      ? WindowAbility.getInstance().setOrientationDirect(window.Orientation.UNSPECIFIED)
        .then((): Promise<void> => lockStep)
      : lockStep;
    chain.then((): void => {
      // 轮询等「窗口尺寸真的翻过来」，翻到了才同步尺寸与排版参数
      this.waitForOrientationFlip(targetLandscape, isRetry);
    }).catch((e: Error): void => {
      hilog.warn(0x0000, 'MYPROBE', 'rotateReaderTo failed: %{public}s', e.message);
      this.syncReaderLandscape();
    });
  }

  /**
   * 轮询等待窗口尺寸真的翻转到目标方向（2026-10-24 新增）。
   *
   * ── 为什么必须轮询，而不是固定 sleep ──────────────────────────────────────
   *   `setPreferredOrientation()` 只表示"请求已受理"，**不保证已经转完**
   *   （窗口模式受限、系统策略、分屏等都可能拒绝或延迟）。固定 420ms 有两个坏处：
   *     · 转得慢的设备 → 420ms 时尺寸还是旧值 ⇒ 把旧尺寸同步给原生组件 ⇒ 挤压；
   *     · 转得快的设备 → 白等 420ms，用户看到明显的空窗期。
   *   轮询到"真的翻了"立刻同步，既正确又快。
   *
   * ── 上限 ─────────────────────────────────────────────────────────────────
   *   100ms × 12 = **1.2s**；超时也照样同步一次（拿当时的真实值），不会卡死状态。
   */
  private waitForOrientationFlip(targetLandscape: boolean, isRetry: boolean = false): void {
    if (this.disposed) {
      return;
    }
    const w: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const h: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    const nowLandscape: boolean = (w > 0 && h > 0) ? (w > h) : this.readerLandscape;
    if (nowLandscape === targetLandscape || this.rotatePollAttempt >= 12) {
      // ★ 错向自适应（2026-11-29 四轮真机实锤）：终态与意图**相反** ⇒ 本机 WMS 把
      //   方向常量映射反了（三折叠展开态：发 LANDSCAPE(2) 系统转竖屏）。置位 swap 并
      //   用换位后的常量自动重试一次；重试仍失败就按真实尺寸同步（不无限循环）。
      //   普通设备终态必然与意图一致 ⇒ 本分支永不触发（零回归）。
      const mismatched: boolean = nowLandscape !== targetLandscape;
      if (mismatched) {
        hilog.warn(0x0000, 'MYPROBE',
          'orientation flip MISMATCH final: target=%{public}s now=%{public}s retry=%{public}s',
          String(targetLandscape), String(nowLandscape), String(isRetry));
      }
      // 尺寸已翻转 ⇒ 一次性应用（内部含 180/450ms 两次幂等重推）
      this.applyViewportNow('afterRotate');
      if (!isRetry) {
        // ★ 终态复核（600ms 后）：轮询可能恰好抓到"UNSPECIFIED 先到的横屏"瞬间而
        //   提前判成功，随后迟到的 LANDSCAPE(2) 再掰回竖屏（xt.log 10:18:43 实测时序）
        //   ⇒ 稳定终态必须复核一次；不一致 ⇒ 置位 swap + 换位常量重试。
        if (this.rotateSettleTimer !== -1) {
          clearTimeout(this.rotateSettleTimer);
        }
        this.rotateSettleTimer = setTimeout((): void => {
          this.rotateSettleTimer = -1;
          if (this.disposed) {
            return;
          }
          const sw: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
          const sh: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
          const stableLandscape: boolean = (sw > 0 && sh > 0) ? (sw > sh) : this.readerLandscape;
          if (stableLandscape !== targetLandscape) {
            hilog.warn(0x0000, 'MYPROBE',
              'orientation settle MISMATCH -> swap + retry (target=%{public}s stable=%{public}s)',
              String(targetLandscape), String(stableLandscape));
            WindowAbility.markOrientationSwapped();
            this.rotateReaderTo(targetLandscape, true, this.rotateUnlockFirst);
          }
        }, 600);
      } else if (mismatched) {
        hilog.warn(0x0000, 'testTag',
          'waitForOrientationFlip: 换位重试后仍未翻转（target=%{public}s, now=%{public}s），按当前真实尺寸同步',
          String(targetLandscape), String(nowLandscape));
      }
      return;
    }
    this.rotatePollAttempt++;
    this.rotatePollTimer = setTimeout(() => {
      this.rotatePollTimer = -1;
      this.waitForOrientationFlip(targetLandscape, isRetry);
    }, 100);
  }

  private registerListener(): void {
    this.registerPageShow();
    // ⚠️ 必须注册「自定义字体」资源回调（官方文档《修改阅读设置/自定义字体》）：
    // 一旦设置了 fontPath，排版引擎会判定为自定义字体场景，并通过该接口向应用索要字体字节；
    // 此前只 off 未 on ⇒ 引擎拿不到字体 ⇒ 回退到默认字体（API 26 下正是 Condensed 窄体）。
    try {
      this.readerComponentController.on('resourceRequest', this.resourceRequest);
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'on(resourceRequest) 注册失败: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    // ⚠️⚠️ 2026-10-24：回调**必须先存字段再注册** —— 退出时要用同一个引用精确注销。
    //   旧实现直接写内联箭头函数，退出时无从注销，`WindowAbility.sizeCallbacks` 只增不减，
    //   于是"进过几次阅读页就堆积几个陈旧回调"，退出后它们仍在跑并且对着已释放的
    //   controller 调 `setPageConfig` ⇒ 排版参数被多个陈旧实例反复覆盖 ⇒ 挤压/留白。
    //   真机日志实证：退出阅读页后 1.2s 仍出现 `syncReaderViewSize`（见
    //   `WindowAbility.offWindowSizeChange()` 的注释）。
    this.windowSizeCb = (): void => {
      // 折叠过渡保护：500ms 内只延后，不立即重排（见 registerFoldWatch 注释）
      if (Date.now() < this.foldGuardUntil) {
        setTimeout((): void => {
          if (this.windowSizeCb !== null) {
            this.windowSizeCb();
          }
        }, 520);
        return;
      }
      // ⚠️ 2026-10-23 修「竖屏偶尔整页被挤压」：**必须读 AppStorage 里的最新值**，
      //   不能用 `this.windowWidth` —— 它是 `@StorageLink`，其本地字段的同步更新
      //   与监听器回调之间存在时序差，旋转瞬间可能读到**旋转前的旧值**
      //   ⇒ 把旧宽高 push 给排版引擎 ⇒ 整本书按错的尺寸排版 = 用户看到的"被挤压"。
      //   （横屏再竖屏能恢复：那一圈会重新走一次测量，正好覆盖掉脏值。）
      //   另外 `WindowAbility.onWindowSizeChange` 现在已做 **150ms 防抖 + 安全区重算**，
      //   回调触发时尺寸与 `topRectHeight`/`bottomRectHeight` 都已是稳定值。
      const w: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
      const h: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
      if (w <= 0 || h <= 0) {
        return;
      }
      if (this.settingState.viewPortWidth != w ||
        this.settingState.viewPortHeight != h) {
        // 当窗口大小更改时，更新当前页面视区大小。
        // 2026-11-04（S2-c 第八批）：外部真值（窗口）→ 模型 → 快照，再由边界出口下发
        this.settingState.viewPortWidth = w;
        this.settingState.viewPortHeight = h;
        try {
          this.readerComponentController.setPageConfig(this.settingForBoundary());
        } catch (e) {
          console.error('onWindowSizeChange, error ' + JSON.stringify(e));
        }
      }
    };
    WindowAbility.getInstance().onWindowSizeChange(this.windowSizeCb);
    // ★ 2026-11-01：折叠形态识别 + 切换保护（官方 `bpta-multi-device-screen-diff`）：
    //   官方原文：「适配折叠设备屏幕…还需关注两个特殊点：**开合连续**和**悬停态**」；
    //   并明确「display 提供的折叠状态监听接口…建议使用在某些应用功能的适配上，
    //   比如适配设备悬停态…但**不能用于页面布局**的开合连续适配」。
    //   ⇒ 这里只做**识别 + 抑制重排风暴**，布局仍由 `windowSizeChange` 驱动。
    this.registerFoldWatch();

    // ── 避让区监听（官方最佳实践 `bpta-multi-device-screen-diff` 要求）──────────
    //   官方原文：「系统避让区可能会发生变化，例如窗口从全屏模式切换至悬浮窗模式，
    //   需要使用 `on('avoidAreaChange')` 监听……避让区尺寸变化时，应依据适配规则
    //   重新计算内容区域的尺寸」。
    //   这里只做"视口自检"：窗口 px 尺寸与 readerSetting.viewPort* 不一致就立即重排，
    //   避免历史问题「窗口已变、排版还是旧尺寸」（`startPlay: viewPort=1840x2800,
    //   window=2800x1840`）。
    this.avoidAreaCb = (data: window.AvoidAreaOptions): void => {
      hilog.info(0x0000, 'testTag',
        'avoidAreaChange type=%{public}d -> viewport self-check', data.type);
      setTimeout(() => {
        this.viewportSelfCheck();
      }, 0);
    };
    const cb: (data: window.AvoidAreaOptions) => void = this.avoidAreaCb;
    window.getLastWindow(getContext(this) as common.UIAbilityContext)
      .then((win: window.Window) => {
        try {
          win.on('avoidAreaChange', cb);
        } catch (e) {
          hilog.warn(0x0000, 'testTag',
            'on(avoidAreaChange) failed: %{public}s', JSON.stringify(e));
        }
      })
      .catch((e: BusinessError) => {
        hilog.warn(0x0000, 'testTag', 'getLastWindow failed: %{public}s', e.message);
      });
  }

  /**
   * 视口自检（2026-11-01）：窗口像素尺寸 ≠ `readerSetting.viewPort*` ⇒ 立即重排。
   * 触发点：`avoidAreaChange`。窗口尺寸变化本身由 `windowSizeCb` 覆盖。
   */
  private async viewportSelfCheck(): Promise<void> {
    try {
      const win: window.Window = await window.getLastWindow(
        getContext(this) as common.UIAbilityContext);
      const rect: window.Rect = win.getWindowProperties().windowRect;
      if (rect.width <= 0 || rect.height <= 0) {
        return;
      }
      if (Math.abs(rect.width - this.settingState.viewPortWidth) > 1 ||
        Math.abs(rect.height - this.settingState.viewPortHeight) > 1) {
        hilog.info(0x0000, 'testTag',
          'viewport self-check: %{public}dx%{public}d -> %{public}dx%{public}d',
          this.settingState.viewPortWidth, this.settingState.viewPortHeight,
          rect.width, rect.height);
        this.applyViewportNow('selfcheck');
      }
    } catch (e) {
      hilog.warn(0x0000, 'testTag',
        'viewportSelfCheck failed: %{public}s', JSON.stringify(e));
    }
  }

  /**
   * ReaderKit 资源回调（官方实现范式）。
   * 排版引擎按路径索取资源时，这里把字节还给它：
   *  · **字体**（.ttf/.otf/.woff2）：见下方 `resolveFontFile()`（2026-10-12 重写）
   *  · **背景图**（.jpg/.jpeg/.png，2026-09-25 材质功能新增）：
   *    ⚠️ 根因修复 —— 旧版这里 `!isFont` 直接回空字节，引擎要背景图时拿到的就是空
   *    ⇒ 材质背景全部回落成纯色（用户实测「每个都变成纯色了」）。
   *    现在图片请求：① 先试 rawfile（`themeBgImg` 直接传 rawfile 名的场景）
   *    ② 再按请求的绝对/沙箱路径读（材质合成图就存在沙箱缓存里）。
   *    ⚠️ 图片分支用的是**请求参数 filePath**（每次请求各不相同）。
   */
  private resourceRequest: bookParser.CallbackRes<string, ArrayBuffer> =
    (filePath: string): ArrayBuffer => {
      hilog.info(0x0000, 'testTag', 'resourceRequest: %{public}s', filePath);
      if (filePath.length === 0) {
        return new ArrayBuffer(0);
      }
      const lower = filePath.toLowerCase();
      const isFont = lower.indexOf('.ttf') !== -1 || lower.indexOf('.otf') !== -1
        || lower.indexOf('.woff2') !== -1;
      const isImage = lower.indexOf('.jpg') !== -1 || lower.indexOf('.jpeg') !== -1
        || lower.indexOf('.png') !== -1;
      if (!isFont && !isImage) {
        return new ArrayBuffer(0);
      }
      // ── 字体分支（2026-10-12 重写，见 loadFontBytes 头注释）──────────────
      if (isFont) {
        return ReaderPage3.loadFontBytes(
          this.getUIContext(),
          this.getUIContext().getHostContext() as common.UIAbilityContext,
          this.projectSetting(), filePath);
      }
      // ── 背景图分支（2026-09-25）：按请求路径给字节 ──────────────────────────
      if (isImage) {
        // ① rawfile（themeBgImg 传 rawfile 文件名的场景）
        try {
          const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
          const v: Uint8Array = ctx.resourceManager.getRawFileContentSync(filePath);
          if (v.byteLength > 0) {
            hilog.info(0x0000, 'testTag', 'resourceRequest: img rawfile ok %{public}d bytes',
              v.byteLength);
            return v.buffer as ArrayBuffer;
          }
        } catch (e) {
          // rawfile 里没有：继续走绝对/沙箱路径
        }
        // ② 沙箱 / 绝对路径（材质合成图）
        try {
          const st = fs.statSync(filePath);
          const f = fs.openSync(filePath, fs.OpenMode.READ_ONLY);
          const buf = new ArrayBuffer(st.size);
          fs.readSync(f.fd, buf);
          fs.closeSync(f);
          hilog.info(0x0000, 'testTag', 'resourceRequest: img file ok %{public}d bytes (%{public}s)',
            st.size, filePath);
          return buf;
        } catch (e) {
          hilog.error(0x0000, 'testTag', 'resourceRequest: 读取背景图失败 %{public}s (%{public}s)',
            e instanceof Error ? e.message : String(e), filePath);
          return new ArrayBuffer(0);
        }
      }
      // 字体分支已在上面 `isFont` 处分流到 `loadFontBytes()`，这里不可达
      return new ArrayBuffer(0);
    };

  /**
   * 把字体字节喂给排版引擎（**2026-10-12 重写，修"整篇乱码"**）。
   *
   * ── 旧实现错在哪 ──────────────────────────────────────────────────────────
   * 旧代码**完全忽略入参 `filePath`**，只读 `this.readerSetting.fontPath`：
   *   `getRawFileContentSync(this.readerSetting.fontPath)` / `fs.statSync(this.readerSetting.fontPath)`
   * 它只在「引擎要的文件恰好等于 `fontPath` 那个文件」时碰巧成功 ——
   * 原注释自己也标注了这是「**单字体的历史巧合**」。
   *
   * ── 真机日志（`docs/日志.md` 19:55:23，卸载重装后）─────────────────────────
   *   `resourceRequest: 鸿蒙黑体.ttf`                      ← 引擎按 **fontName** 拼名来要
   *   `E resourceRequest: 读取字体失败 No such file or directory. Stat failed, path is:`
   * 引擎要的是 `鸿蒙黑体.ttf`，而旧代码拿 `fontPath`（当时已为空串）去 stat ⇒ 必然失败
   * ⇒ 回 0 字节 ⇒ 引擎无字形 ⇒ **整篇方框/乱码**。
   *
   * ── 官方契约（`devecocli docs read` 原文）──────────────────────────────────
   * documentId `开发指南/Reader_Kit_阅读服务/书籍内容排版/修改阅读设置/自定义字体/reader-setting-font`：
   *   「当排版引擎检测到是自定义字体场景时，会通过接口请求字体资源。开发者需要
   *     **根据返回的文件路径**，判断是否为请求字体资源。如果是，则根据字体资源
   *     所在的路径，返回对应的 ArrayBuffer。」
   * ⇒ **必须按入参 `filePath` 解析**，不能只认 `fontPath`。这是官方明确要求的写法。
   *
   * ── 解析顺序（逐级兜底，任一级成功即返回）──────────────────────────────────
   *   ① `fontPath` 本身（用户导入的沙箱/rawfile 字体 —— 官方文档的两种存放路径）
   *   ② 引擎要的文件名当 rawfile 名（工程内置字体）
   *   ③ 引擎要的文件名当绝对/沙箱路径
   *   ④ **按名字查系统字体表**（`getFontByName` 反查真实文件路径）——
   *      这一级专治「引擎拿 `fontName` 拼 `.ttf` 来要系统字体」的场景。
   */
  private static loadFontBytes(ui: UIContext, ctx: common.UIAbilityContext,
    setting: readerCore.ReaderSetting, filePath: string): ArrayBuffer {
    // 候选路径（去重，按优先级）
    const candidates: string[] = [];
    const add = (p: string): void => {
      if (p !== undefined && p !== null && p.length > 0 && candidates.indexOf(p) < 0) {
        candidates.push(p);
      }
    };
    add(setting.fontPath);
    add(filePath);
    // ④ 系统字体表反查：引擎给的名字可能不带路径（如 '鸿蒙黑体.ttf'），
    //    去掉扩展名后按族名查真实路径。FontInfo.path 是系统给出的绝对路径。
    const nameOnly: string = filePath.replace(/\.[a-zA-Z0-9]{1,5}$/, '');
    const lookup = (n: string): void => {
      try {
        const info = ui.getFont().getFontByName(n);
        if (info !== undefined && info !== null && info.path !== undefined && info.path.length > 0) {
          add(info.path);
        }
      } catch (e) {
        // 查不到就继续兜底
      }
    };
    lookup(nameOnly);
    // 同文件的两个名字：族名查不到时试 'HarmonyOS Sans SC'（getFontByName 实测
    // 'HarmonyOS Sans SC' 的 family 才是 '鸿蒙黑体'，两个名字都试一遍最稳）
    if (nameOnly !== 'HarmonyOS Sans SC') {
      lookup('HarmonyOS Sans SC');
    }
    // 逐级尝试
    for (const p of candidates) {
      // rawfile（工程内置字体名，如 'fonts/SourceHanSerifCN-VF.ttf'）
      try {
        const v: Uint8Array = ctx.resourceManager.getRawFileContentSync(p);
        if (v.byteLength > 0) {
          hilog.info(0x0000, 'testTag', 'font bytes: rawfile ok %{public}d (%{public}s)',
            v.byteLength, p);
          return v.buffer as ArrayBuffer;
        }
      } catch (e) {
        // 不是 rawfile：继续
      }
      // 绝对 / 沙箱路径
      try {
        const st = fs.statSync(p);
        const f = fs.openSync(p, fs.OpenMode.READ_ONLY);
        const buf = new ArrayBuffer(st.size);
        fs.readSync(f.fd, buf);
        fs.closeSync(f);
        hilog.info(0x0000, 'testTag', 'font bytes: file ok %{public}d (%{public}s)', st.size, p);
        return buf;
      } catch (e) {
        // 继续下一个候选
      }
    }
    hilog.error(0x0000, 'testTag',
      'font bytes: ALL candidates failed, engine asked %{public}s, fontPath=%{public}s',
      filePath, setting.fontPath);
    return new ArrayBuffer(0);
  }

  aboutToDisappear(): void {
    // 退出前把还没落盘的排版设置写掉（300ms 防抖计时器可能还在跑）
    if (this.settingPersistTimer >= 0) {
      clearTimeout(this.settingPersistTimer)
      this.settingPersistTimer = -1
    }
    this.persistReaderSettingNow()
    // ★ 应用接续（2026-10-24）：离开阅读页 ⇒ 声明"不可接续"。
    //   ⚠️ 只关开关、**不删阅读态** —— 键回落场景：用户读到某处 → 退回书架 →
    //      立刻发起接续。旧实现在这里 `clear()` 会让那条路直接 REJECT，
    //      而留一份几百字节的 AppStorage 快照毫无代价（真正的门禁是 mission state）。
    //   2026-11-06 改走带代际的 close：折叠重建时本回调可能**晚于**新页的进入到达，
    //   只有本页仍是"当前代"（令牌未被新页顶掉）才真正关闸，否则跳过
    //   （真机日志实证：`.904 新页 true → .159 旧页 false`，用户在看书接续入口却是关的）。
    ContinueBridge.closeReaderSession(this.getUIContext().getHostContext() as common.UIAbilityContext,
      this.continueSessionToken);
    // ★ 2026-10-24：清掉本页所有延时/轮询计时器
    //   （尺寸合流 viewportSyncTimer + 重排防抖 viewportTimer + 兜底 viewportRetryTimer
    //    + 旋转轮询 rotatePollTimer）。
    //   为什么必须清：这些回调都会去调 `pushViewportConfig()` / `syncReaderViewSize()`，
    //   而 `aboutToDisappear` 之后 `releaseBook()` 会释放控制器 ⇒ 迟到的回调
    //   对着已释放的控制器 `setPageConfig` 会报错刷日志（历史上有过这类噪声）。
    if (this.viewportSyncTimer !== -1) {
      clearTimeout(this.viewportSyncTimer);
      this.viewportSyncTimer = -1;
    }
    if (this.viewportTimer !== -1) {
      clearTimeout(this.viewportTimer);
      this.viewportTimer = -1;
    }
    if (this.viewportRetryTimer !== -1) {
      clearTimeout(this.viewportRetryTimer);
      this.viewportRetryTimer = -1;
    }
    if (this.rotatePollTimer !== -1) {
      clearTimeout(this.rotatePollTimer);
      this.rotatePollTimer = -1;
    }
    // ★ 2026-10-24：注销尺寸变化回调（**必须与 registerListener 的注册配对**）。
    //   不注销的后果见 `WindowAbility.offWindowSizeChange()` 注释：
    //   陈旧回调会对着已释放的 controller 调 `setPageConfig`，排版参数被反复覆盖。
    if (this.windowSizeCb !== null) {
      WindowAbility.getInstance().offWindowSizeChange(this.windowSizeCb);
      this.windowSizeCb = null;
    }
    // ★ 2026-11-01：注销避让区监听（与 registerListener 里的 `win.on` 配对）。
    //   不注销同样会堆积陈旧回调（对着已释放的页面调 applyViewportNow）。
    if (this.avoidAreaCb !== null) {
      const cb: (data: window.AvoidAreaOptions) => void = this.avoidAreaCb;
      window.getLastWindow(getContext(this) as common.UIAbilityContext)
        .then((win: window.Window) => {
          try {
            win.off('avoidAreaChange', cb);
          } catch (e) {
            hilog.warn(0x0000, 'testTag',
              'off(avoidAreaChange) failed: %{public}s', JSON.stringify(e));
          }
        })
        .catch(() => {
        });
      this.avoidAreaCb = null;
    }
    // ★ 退出阅读页**不再重锁方向**（2026-11-29 用户问题1口径："跟着软件状态走"）──
    //   旧实现（2026-11-28）按设备默认强掰：phone→PORTRAIT / 其它→LANDSCAPE。
    //   实测这会把"阅读器里手动切成的横屏"在退出时掰回竖屏 ⇒ 再进书又是竖屏
    //   （PuraXMax/G态上"强行进入竖屏"的直接根源），XT/XTS 反向映射下更会
    //   横竖来回翻。现在**保留阅读器最后锁定的方向**作为软件状态：
    //   · 手机单屏态：无按钮、进书即锁 PORTRAIT ⇒ 保留 = 竖屏（行为不变）；
    //   · 平板 / 2in1 / 展开态：保留用户最后选的方向，再进书即同方向；
    //   · 折回标准形态的全局回竖由 `Index.onFoldFormChanged`（SINGLE → 解锁交还
    //     系统策略）负责，不在此处。
    //   回退：恢复下面注释掉的三行即回"设备默认强掰"行为。
    //   if (this.useManualOrientation()) {
    //     WindowAbility.getInstance().setOrientationDirect(deviceInfo.deviceType === 'phone'
    //       ? window.Orientation.PORTRAIT : window.Orientation.LANDSCAPE);
    //   }
    // 2026-11-03（R3 收尾）：`PDF_ZOOM_ACTIVE` 已不存在（PDF 放大体系删除）
    // ★ 同理清掉「无动画档」标志（2026-10-26）：它决定 `Index.onBackPress()` 要不要
    //   吞掉侧滑返回。若退出时残留 'none'，下一本用其它阅读方式的书**右滑就退不出去**。
    AppStorage.setOrCreate('READER_READ_MODE', '');
    // ★ 2026-10-13 阅读时长：先结算并停表（放在最前 —— 后面的 releaseBook / disposed
    //   都会让后续代码不再执行，记账不能依赖它们之后）。
    ReadTimeRecorder.get().detach()
    // ★ 2026-12-08 新增：退出前**补最后一笔精确位置**（本方法此前完全不写 `BookCurrentData_`）。
    //   ⚠️ 必须排在下面 `flushReadProgressThenNotifyShelf` **之前**：
    //      那个方法内部用 `ReaderPorts.snapshotOf(book)` 取坐标写 RDB，
    //      先补齐内存里的 `localBookDurChapterPos` 才能让 RDB 的
    //      `localSpine`/`localDomPos` 与 Preferences 一致（单一写点、两份不打架）。
    this.persistFinalPosition();
    // ★ 退出阅读 ⇒ 最终进度落库 + 广播书架刷新（2026-10-07）：
    //   书架只认 `BOOK_IS_BOOK_REFRESHING` 广播重查，而本页原先只写库不广播、
    //   宿主 Index 的 onPageShow 又不因 NavDestination pop 触发 ⇒ 回书架不重排。
    //   await 落库后再广播的原因见 ReaderSession.flushReadProgressThenNotifyShelf 注释。
    // ★ 本行**不 await**（P3 批 A-5 原样保留）：转场结束不能被落库拖住。
    this.session.flushReadProgressThenNotifyShelf(this.bookData);
    // ★ 页面销毁：两个 UI 刷新器必须显式停掉（2026-10-07）。
    //   旧实现只在「退出听书」(`exitListening`) 里停 sleepTicker，而 `aboutToDisappear`
    //   既没停 sleepTicker 也没停 infoTicker ⇒ 组件销毁后回调仍可能打到已销毁页面上。
    this.stopSleepTicker();
    this.stopInfoTicker();
    // ★ 恢复系统状态栏 / 导航栏（2026-09-22 真机反馈修复：**退出阅读页后状态栏不回来**）
    //
    // ── 症状 ────────────────────────────────────────────────────────────────
    // 用户报告：「一旦进入某一本书，整个页面就会上移…返回到书架书架也被上移了，状态栏没了」
    //
    // ── 根因（迁 Navigation 之后 API 不再被调用）─────────────────────────────
    // 进入阅读页时在 `aboutToAppear` 里隐藏了系统栏：
    //   `WindowAbility.getInstance().toggleWindowSystemBar([], …)`（本文件 :609）
    // 而对应的**恢复**调用原本寄生在 `pages/Index.ets` 的 `onPageShow()`
    // （`Index.ets:148` 与 `:176`）：
    //   `toggleWindowSystemBar(['status', 'navigation'], …)`
    //
    // ⚠️ 但第 3 期把阅读页迁成了 `NavDestination`（`Index.ets:328` 的
    //    `NavDestination(){ ReaderPage3(...) }`）。`Index` 是 `@Entry` 根页面，
    //    `NavDestination` 压栈时它**不会被隐藏** ⇒ **`Index.onPageShow()` 再也不会触发**
    //    （`onPageShow` 是 `@Entry` 页面专属生命周期，只有页面级显示/隐藏才回调）。
    //    `aboutToAppear` 也只在 `Index` 首次创建时跑一次。
    //    ⇒ 隐藏生效、**恢复永远不执行**，状态栏一去不回。
    //
    // 为何"整页上移"：`EntryAbility.ets:195-203` 注册了 `avoidAreaChange` 监听 ——
    // 系统栏隐藏后 `TYPE_SYSTEM` 的 `topRect.height` 变成 0，被写进 `topRectHeight`
    // （`AppStorage`），而各页面正是用 `topRectHeight` 做顶部避让
    // （`ComponetModifier.ColumnModifier:12`、`IndexShelf:165`、`Header:104`…）
    // ⇒ 避让归零，内容整体上移、顶到屏幕最上沿。
    // 窗口本身一直是全屏（`EntryAbility.ets:161` 启动即 `setWindowLayoutFullScreen(true)`），
    // 所以避让**完全依赖** `topRectHeight` 这个值 —— 它归零就必然上移。
    //
    // ── 为什么恢复系统栏 + 还回避让值（2026-09-22 二次修正：改为存旧值）────────
    // 最初只调 `setWindowSystemBarEnable(['status','navigation'])`，指望系统派发
    // `avoidAreaChange` 让它用真实高度重算 `topRectHeight`。功能上可行，但有两个毛病：
    //   ① 那个事件是**异步**的，退出动画期间避让还没纠正完 ⇒ 用户看到"先跳一下再归位"；
    //   ② 主页因此会上下跳 38.81vp（用户原话：「明显有个上下跳的感觉很割裂」）。
    // 现在改成：进入时 `freezeTopRect()` 存下旧值，这里原样还回去 —— **不做重算**
    // ⇒ 与 `EntryAbility.toVp()` 的 px→vp 算法零偏差，也没有异步窗口期。
    // 同时 `EntryAbility` 的 `avoidAreaChange` 监听会在沉浸期跳过更新（否则会打破冻结）。
    //
    // ── 屏闪修复（2026-09-23）：系统栏恢复 + 顶部避让解冻**已迁出**本方法 ────────
    // 原来在这里（= 返回转场开始的那一刻）就恢复系统栏并解冻避让 ⇒ 退出动画进行中
    // 世界发生系统级跳变（用户实测：书与 App 异色时"关闭书籍回位"的屏闪更明显）。
    // 现在推迟到 `pages/Index.ets` 阅读分支 NavDestination 的 `onDisAppear`
    // （返回转场结束、页面真正销毁之后）执行，与 Ability 配色还原同批；
    // 冻结/恢复的设计依据（存旧值原样还回、不做重算）保持不变。
    PreferencesUtil.putSync(`isScreenState`, this.isScreenState)
    // 自定义背景色的**兜底落盘**（2026-09-25）：正常路径上每次抬手都已经写过一次
    // （`applyCustomBg(true)`），这里只覆盖"拖到一半直接退出/被系统杀"的极端情况。
    // `customBgTouched` 保证**没碰过这个控件的书不会留下覆盖记录** ——
    // 否则每本书都会有一条 `{on:false}`，把"同步全局"的效果挡在门外。
    if (this.customBgTouched) {
      this.saveCustomBg()
    }
    // 亮度落盘（见 aboutToAppear 的说明）：随系统时 getBrightness 返回 -1，正好是"跟随系统"的哨兵值。
    PreferencesUtil.putSync('ReaderBrightness', BrightnessUtil.getBrightness('reader'))
    // ★ 退出阅读页后把**窗口亮度**交还给系统（`-1` = 跟随系统）。
    //   与上面状态栏恢复是**同一个根因**：这行原本寄生在 `Index.onPageShow()`
    //   （`Index.ets:146`），而阅读页迁成 NavDestination 后 Index 不再隐藏、
    //   `onPageShow` 不再触发 ⇒ 阅读页里调过的亮度会一直残留到整个 App。
    //   落盘（上一行）与交还窗口亮度是两件事，**都要做**：
    //   落盘保住用户的选择，交还窗口让书架/我的等页面回到系统亮度。
    BrightnessUtil.setBrightness('default', -1)
    // ★★ 第一件事就置"已销毁"，让正在等待的 `startPlay()` 异步链立刻失效 ★★
    // 必须在任何 `releaseBook()` 之前 —— 否则那条链可能在释放之后才继续执行，
    // 对着已释放的控制器调 `registerBookParser`，正是黑屏的成因。见 `disposed` 注释。
    this.disposed = true;
    // 按键翻页退订（2026-10-07）：退书立即交还系统音量键（官方要求"确定响应时才激活"）
    ReaderKeyTurn.detachReader();
    // 信息窗电量退订（2026-10-19）：退书即停订阅，避免回调闭包驻留整个 App 生命周期
    BatteryStatus.stop();
    // 信息窗秒级刷新停止（2026-10-07）
    if (this.infoTicker !== -1) {
      clearInterval(this.infoTicker);
      this.infoTicker = -1;
    }
    // 解绑进度同步的进程级监听（2026-10-05，审计 P1-4）：`emitter.on` 不解绑会让
    // 闭包连同本实例（CatalogList / anchorNodeCache）一起驻留，开书次数越多漏得越多。
    // 放在 `disposed = true` 之后：即使有事件在途，回调体也会先被 `disposed` 拦掉。
    this.unregisterWebSyncListener();
    // ── 屏闪修复（2026-09-23）：Ability 配色还原**已迁出**本方法 ────────────────
    // 原来在这里（返回转场开始）就 `setReaderActive(false)+sync` ⇒ 退出动画中途
    // Ability 配色翻转，正在缩回的深色书面被系统级重涂闪成浅色（用户实测明显）。
    // 现在 `setReaderActive(false)` + `NightMode.sync()` 推迟到 Index 阅读分支的
    // `onDisAppear`（返回转场结束后）执行；`restoreAbilityColorMode()` 已删除。
    display.off('change', this.screenDensityCallBack);
    // 控制器未完成初始化（`BookHandler` 尚未拿到）时，`off`/`releaseBook` 都是对
    // 一个**尚未就绪**的控制器操作，容易把原生状态机带进非法状态 ⇒ 跳过。
    // 这种情况下 `startPlay()` 的异步链会因为上面 `disposed = true` 而自行退出，
    // 不会留下半初始化状态。
    if (this.BookHandler) {
      this.readerComponentController.off('pageShow');
      this.readerComponentController.off('resourceRequest');
      // ⚠️ 2026-10-09 二次定案：**必须无条件释放**，不要"听书进行中就跳过"。
      //
      // 我上一版为了保住 TtsEngine 的解析器，在这里加过 `if (TtsEngine.getState() === 'stopped')`。
      // 真机结果（用户 2026-10-09 第三轮）：「进入任何书籍都是黑屏」——
      //   不释放会让**下一本书注册不上** `registerBookParser`，
      //   此后永远不再产生 `pageShow`（本文件 `startPlay()` 的注释里记着同一个机理）。
      //   当轮日志：9 次 `aboutToDisappear: 听书进行中 ⇒ 跳过 releaseBook` 之后书就全黑了。
      //
      // ⇒ 解析器失效的问题改由 **TtsEngine 侧自愈**解决（`reopenOwnHandler()`：
      //   `getSpineItemContent` 失败就按记录的 bookPath 重开一份再重试一次）。
      //   这样两边都不牺牲：书能正常换，听书也不断。
      this.readerComponentController.releaseBook();
    } else {
      hilog.info(0x0000, 'testTag',
        'aboutToDisappear: 书籍尚未加载完成（快速退出），跳过 off/releaseBook');
    }
    if (this.locateTimer >= 0) {
      clearTimeout(this.locateTimer);
      this.locateTimer = -1;
    }
    // 离开阅读页时结束朗读 —— 2026-10-09 起**默认改为继续播**（书架听书 dock 需求）。
    //
    // 旧实现（本行原文）：
    //   「离开阅读页时结束朗读（避免回调引用已销毁页面；后台收听留待后续版本）」
    //   `TtsEngine.stop('');`
    // 「避免回调引用已销毁页面」这个理由现在由两条显式解绑解决，不必再靠停播：
    //   ① `clearReaderPositionProvider()` —— 那个闭包捕获了本页实例；
    //   ② `setCallbacks(ListenSession.headless())` —— 换成不引用任何页面的实现。
    // 解析器侧：本页的 `releaseBook()` 释放的是**阅读组件当前的书**
    //   （SDK `@hms.core.readerservice.readerComponent.d.ets:280` 原文 "release current book."），
    //   而 TtsEngine 现在用自己的 handler（`startStandalone` / `ListenLauncher`），
    //   两者互不影响 —— 这是用户 2026-10-09 拍板的"乙"方案。
    //
    // 一键回退：`ListenSession.KEEP_PLAYING_ON_LEAVE_READER = false` ⇒ 回到上面旧行为。
    // ★ 2026-12-01 听书落盘：**无条件**复位"阅读页宿主"标志。
    //   为什么不能只在 `getState() !== 'stopped'` 分支里复位：
    //   若用户离开阅读页时听书**已停**，那个分支不会执行 ⇒ 标志残留 true
    //   ⇒ 之后从书架点圆形按钮开播时，引擎以为"还有阅读页在管"，**永远不会落盘**
    //   （表现为"书架听书的进度还是不保存"）。这是本功能最容易漏的一个边界。
    TtsEngine.setPageHostAttached(false);
    if (ListenSession.KEEP_PLAYING_ON_LEAVE_READER) {
      TtsEngine.clearReaderPositionProvider();
      // 仍在播才换 headless 回调；已停了就别覆盖（避免把"已停止"又镜像成 active）
      if (TtsEngine.getState() !== 'stopped') {
        TtsEngine.setCallbacks(ListenSession.headless());
        // ★ 2026-10-09：返回书架时把听书 dock **强制复位成圆形**。
        //   真机截图 + 日志实证的错位：HDS 的迷你栏几何在页面 pop 后回到了折叠态，
        //   而我们的 `listenExpanded` 还停在 true ⇒ 展开容器里画着圆形内容、
        //   书名条还挂着（用户截图里那个"空了一大块的道具"）。
        //   `Index` 侧对 `listenExpanded` 挂了 @Watch，会据此调
        //   `applyMiniBarStyle(COLLAPSE)` 把 HDS 也钉到折叠态。
        ListenSession.setExpanded(false);
      }
    } else {
      TtsEngine.stop('');
    }
  }

  // ---------- 朗读（TTS）接线 ----------
  private registerTtsCallbacks(): void {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    TtsEngine.init(context);
    // 阅读器当前位置提供者：开始/恢复播放时锚定"当前页页首"（ReaderKit 坐标）
    TtsEngine.setReaderPositionProvider((): TtsSegmentPos | null => {
      const r = this.session.pageRange;
      if (r === null) {
        return null;
      }
      const pos: TtsSegmentPos = {
        spineIndex: r.spine,
        nodeIndex: r.startNode,
        charStart: r.startChar
      };
      return pos;
    });
    TtsEngine.setCallbacks(ListenSession.wrap({
      onState: (s: TtsState): void => {
        // ★ 只认"在听的是本页这本"的状态（2026-10-09）。
        //   否则在听《神墓》时打开《鬼墓》，《神墓》的状态变化会把《鬼墓》也带进听书 UI。
        //   ⚠️ 为什么停止路径不会被这条守卫挡掉：`ListenSession.wrap()` 是**先**调本回调、
        //      后调 `mirrorState()`；所以 `'stopped'` 到达时 `bookUrl` 还在，判定依旧成立，
        //      `ttsState` 能正常置回 `'stopped'`，随后 `end()` 才清空 url。
        if (!this.listeningThisBook()) {
          return;
        }
        this.ttsState = s;
        // ★ 听书开始 ⇒ 自动切到「无动画」（幂等，playing/paused 反复触发不会重复切）
        //   只在真正开播时切，暂停不切（用户可能只是歇一会儿，页面上别乱动）
        if (s === 'playing') {
          this.enterListenMode();
        }
        if (s === 'stopped') {
          this.ttsSegText = '';
          this.ttsSegTotal = 0;
          this.followSuspended = false;
          // ★ 听书结束 ⇒ 还原进入前的档位，并定位回"刚才朗读到的那一段"
          this.exitListenMode();
        }
        this.updateHighlight();
      },
      onChapter: (spineIndex: number, title: string): void => {
        this.ttsSpineIndex = spineIndex;
        this.ttsChapterTitle = title;
        // 只同步目录下标；真正的翻章（startPlay）由定位流程按精确坐标执行
        this.syncCatalogIndex(spineIndex);
      },
      onSegment: (segIndex: number, total: number, text: string): void => {
        this.ttsSegIndex = segIndex;
        this.ttsSegTotal = total;
        this.ttsSegText = text;
        this.ttsCharInSentence = 0;
        this.ttsSentenceLen = text.length;
        // 应用接续（2026-10-24）：听书每推进一句就刷新接续落点。
        // 官方体验建议要求同步「阅读**及听书**进度」，这是听书侧唯一的可靠打点
        // （`onProgress` 是句内逐字符，太密；这里按句触发，频率刚好）。
        this.session.publishListenState(this.publishFacts());
        this.scrollMiniBar(0);
        this.updateHighlight();
        // 页级自动跟随：朗读推进到当前页之外时才翻页（silent，不弹 toast）
        this.autoFollowTts();
      },
      onProgress: (charInSentence: number, sentenceLen: number): void => {
        this.ttsCharInSentence = charInSentence;
        this.ttsSentenceLen = sentenceLen;
        this.scrollMiniBar(sentenceLen > 0 ? charInSentence / sentenceLen : 0);
      },
      onToast: (msg: string): void => {
        this.getUIContext().getPromptAction().showToast({ message: msg });
      }
    }));

    // ★ 2026-10-09「天然同步」补点：进入本页时引擎**可能已经在播**
    //   （用户在书架点了圆形听书 → 走本页的快速听书链路；或从本页返回书架后仍在播、
    //    现在又点开这本书）。此时必须把页面状态从引擎**拉一次**。
    //
    // 为什么必须显式拉：`ttsState` 的初值是 `'stopped'`（本文件 `@State ttsState`），
    //   而它只在引擎的 `onState` 回调里被写。播放中状态**没有变化** ⇒ 不会重新回调
    //   ⇒ 不拉的话页面会停在 `'stopped'`：迷你条不出现、
    //   书架与阅读器显示的就不是同一个状态（正是用户要的"一模一样"反例）。
    const curState: TtsState = TtsEngine.getState();

    // ⚠️ 同样必须叠加"在听的是不是本页这本"：在听 A 时打开 B，
    //   B 不能把 A 的听书状态当成自己的（否则状态会串台）。
    if (curState !== 'stopped' && this.listeningThisBook()) {
      this.ttsState = curState;
      this.ttsSpineIndex = TtsEngine.currentChapter();
      this.ttsChapterTitle = TtsEngine.getChapterTitle();
      this.syncCatalogIndex(this.ttsSpineIndex);
      this.updateHighlight();
      // 底下的 ReaderKit 页还需要翻到朗读处 —— 但必须等第一次 pageShow（那时排版才完成），
      // 这里只置旗标，真正的定位在 pageShow 回调里跑（见那里的注释）。
      this.pendingTtsRestoreFollow = true;
      hilog.info(0x0000, 'testTag',
        'tts state restored on enter: state=%{public}s spine=%{public}d',
        curState, this.ttsSpineIndex);
    }
  }

  /** 退出听书：停止朗读，回到普通阅读模式 */
  private exitListening(): void {
    this.followSuspended = false;
    TtsEngine.stop('');
    // 停掉「睡眠定时剩余量」的刷新定时器（避免销毁后回调引用已销毁页面）
    this.stopSleepTicker();
  }

  /** #1：上次悬浮条滚动动画的发起时刻（ms），用于让动画时长贴合字符回调的真实间隔 */
  private miniScrollAt: number = 0;

  /**
   * 悬浮条按句内字符进度前滚。
   *
   * **#1 修复（"滚动动画生硬/诡异"）**
   * 旧实现固定 `duration: 160, Curve.Linear`。而进度回调来自
   * `TtsEngine` 的**逐字符**回传（`onProgress`，仅在句内字符变化时触发），
   * 间隔约 170~300ms 且随字词长度/语速抖动。
   * ⇒ 固定 160ms 的动画总是**先跑完、再静止等待**下一次回调，
   *    观感就是"走一小段 → 停一下 → 再走"的顿挫（用户描述的"生硬、诡异"）。
   *
   * 修法：**让本次动画时长等于距上次调用的真实间隔**（夹在 80~500ms）。
   * 这样动画恰好持续到下一次回调到来，逐段首尾相接 ⇒ 连续匀速滚动。
   * 曲线仍用 `Curve.Linear` —— 因为真实运动本来就是匀速（语速恒定），
   * 用缓动反而会在每个字符步进处产生"急起急停"。
   * 换句时调用方传 `ratio = 0`，此时不补间（`duration: 0`）立即归位，
   * 并重置节奏基准，避免把上一句的间隔带过来。
   */
  /**
   * 迷你条字幕前滚：把「当前读到的那几个字」推到**视口左侧约 35%** 处。
   *
   * ⚠️⚠️ 2026-10-27 修复「字幕跟不上朗读」（用户原话：不是跟着进度对齐的那种）：
   *    旧公式是 `r * (textW - viewW)` —— 按「可滚动距离」的比例滚，而不是按「文本绝对位置」。
   *    举例：文本 1000px、视口 200px ⇒ maxOff = 800；读到 50%（实际位置 500px）时只滚 400px
   *    ⇒ **恒定滞后**（文本越长滞后越多，最长可差半个视口）。
   *    正确做法：目标位置 = `r * textW`（文本绝对位置），再左移一点余量，
   *    让当前字落在视口左 35% 处 —— 既能看到刚读过的几个字，又能提前看到后面。
   */
  private scrollMiniBar(ratio: number): void {
    const maxOff = this.miniTextW - this.miniViewW;
    if (maxOff <= 0) {
      return;
    }
    const r = Math.max(0, Math.min(1, ratio));
    const now = Date.now();
    let dur = 160;
    if (r <= 0 || this.miniScrollAt === 0) {
      dur = 0;                                   // 换句/首次：立即归位，不要拖
    } else {
      const gap = now - this.miniScrollAt;
      dur = Math.max(80, Math.min(500, gap));    // 贴合真实回调间隔
    }
    this.miniScrollAt = now;
    // 目标：当前字符绝对位置 − 视口 35%（留出上下文），再夹到合法滚动区间
    const target: number = r * this.miniTextW - this.miniViewW * 0.35;
    const x: number = Math.max(0, Math.min(maxOff, target));
    try {
      this.miniScroller.scrollTo({
        xOffset: x,
        yOffset: 0,
        animation: { duration: dur, curve: Curve.Linear }
      });
    } catch (e) {
      // 滚动器尚未绑定
    }
  }

  /**
   * 悬浮条主按钮：跟随被挂起 ⇒ 一下「回当前进度」；否则 暂停/续播/开播。
   *
   * ⚠️ 2026-10-27 语义修正（用户反馈「从本页」和「从此页开始」两个按钮很奇怪）：
   *    挂起态的主按钮原来是 `playFromCurrentPage()`（**从当前页开始读**，等于改读书的位置），
   *    但那与「跟随被挂起」这个状态的用户意图相反 —— 用户是翻走看了几眼，
   *    想要的是**跳回朗读正在读的地方**继续看。
   *    ⇒ 改成：解除挂起 + `requestLocate(当前朗读段)`。
   *    "从当前页开始读"仍由旁边的「从本页」按钮负责，两个动作彻底分开。
   */
  private miniBarPrimary(): void {
    if (this.followSuspended) {
      this.followSuspended = false;
      const seg = TtsEngine.currentSegment();
      if (seg !== null) {
        this.lastNavMs = Date.now();
        this.requestLocate(seg.spineIndex, seg.nodeIndex, seg.charStart, true);
        hilog.info(0x0000, 'testTag', 'listen: back to audio pos %{public}d#%{public}d',
          seg.spineIndex, seg.nodeIndex);
      }
      return;
    }
    if (this.ttsState === 'playing') {
      TtsEngine.pause();
      return;
    }
    if (this.ttsState === 'paused') {
      TtsEngine.resume();
      return;
    }
    // ★ stopped 分支（2026-10-07 补）：旧实现写成 `else → TtsEngine.resume()`，而
    //   `TtsEngine.resume()` 在**非 paused** 状态会直接 `return`（`TtsEngine.ets:988-1001`）
    //   ⇒ 表现为"点了没反应"。这条路径原先就存在（全书读完 / 播控中心停止后再按悬浮条），
    //   本轮的睡眠定时到点（暂停中被停）让它**更容易撞上**，故一并修掉。
    //   语义与听书面板对齐：面板在 stopped 时走 `onStart`（`TtsControlPanel.ets:807-816`），
    //   这里同样按"从阅读器当前页页首开始朗读"处理。
    this.ttsStart();
  }

  /**
   * 【听书】从指定段开始朗读 —— 听书状态下点击正文任意一行触发（气泡「从此处听书」）。
   *
   * 与 `playFromCurrentPage()` 的区别：后者固定取"当前页首段"，这里由用户点哪段读哪段。
   * ⚠️ 必须先清 `followSuspended`：用户主动指定了新位置，之前的"手动翻走"挂起语义已失效，
   *    不清的话下一句 `autoFollowTts()` 会直接 return，看起来像"点了没反应"。
   * ⚠️ `lastNavMs` 也要刷新：否则 `applySelfDrawnPos()` 会把随后的定位翻页误判成手动滚动。
   */
  private playFromNode(spine: number, node: number): void {
    this.followSuspended = false;
    this.lastNavMs = Date.now();
    this.lastFollowNode = node;
    hilog.info(0x0000, 'testTag', 'listen: play-from-line spine=%{public}d node=%{public}d',
      spine, node);
    TtsEngine.seekToChapter(spine, node, 0);
    // 暂停态下点"从此处听书"应当直接续播（与点正文的直觉一致）
    if (TtsEngine.getState() === 'paused') {
      TtsEngine.resume();
    }
  }

  /** 从阅读器当前页页首重新开始朗读（停掉旧流，重新合成播放） */
  private playFromCurrentPage(): void {
    this.followSuspended = false;
    const r = this.session.pageRange;
    if (r === null) {
      this.ttsStart();
      return;
    }
    if (TtsEngine.getState() === 'stopped') {
      this.ttsStart();
      return;
    }
    hilog.info(0x0000, 'testTag', 'play-from-page: spine=%{public}d node=%{public}d char=%{public}d',
      r.spine, r.startNode, r.startChar);
    this.lastFollowNode = r.startNode;
    this.lastNavMs = Date.now();
    TtsEngine.seekToChapter(r.spine, r.startNode, r.startChar);
  }

  /**
   * spine 号 → 目录号 的映射缓存（懒建一次）。`null` = 尚未建立。
   * 换书时（`startPlay` 重新拿到 `BookHandler`）必须重置。
   */
  private spineToCatalog: Map<number, number> | null = null
  /** 目录号 → spine 号（2026-10-25 新增，与上面那张成对建立，见 `ensureSpineMaps`） */
  private catalogToSpine: Map<number, number> | null = null

  /**
   * 正文号（spine）→ 目录号 的换算。
   *
   * 两者是**不同坐标系**：目录项靠 `catalogItem.resourceFile` 与 `spineItem.href`
   * 关联，全工程原有的换算只有反方向的 `getResourceItemByCatalog()`。
   *
   * 为什么必须缓存：`syncCatalogIndex()` 自 2026-09-21 起被 `pageShow`
   * **每翻一页**调用一次，而原实现每次都要 `getSpineList()` 并遍历整个目录
   * （真机日志：`catalog list length: 765`）⇒ 每页重复分配/解析整个目录数组。
   * 而这个映射在一本书内是常量，建一次即可。
   *
   * 匹配语义与旧实现**完全一致**：同一 spine 取**目录中第一个**匹配的项。
   */
  private catalogIndexForSpine(spineIndex: number): number {
    this.ensureSpineMaps()
    return this.spineToCatalog?.get(spineIndex) ?? -1
  }

  /** 章标题：spine → 目录号映射后取 catalogName（2026-10-31；不要直接用 catalog[spine]） */
  private chapterTitleForSpine(spineIndex: number): string {
    const idx: number = this.catalogIndexForSpine(spineIndex)
    const list = this.BookHandler?.getCatalogList() ?? []
    return idx >= 0 && idx < list.length ? (list[idx].catalogName ?? '') : ''
  }

  /**
   * **目录号 → 正文号**（2026-10-25 新增，整书进度滑条用）。
   *
   * 为什么不复用 `getResourceItemByCatalog()`（`:10880` 附近）：
   * 那个方法**匹配不上时会静默回退到 `spineList[0]`（第 1 章）**
   * （原文：`else if (spineList.length > 0) { return spineList[0] }`）。
   * 章节跳转偶尔踩到它，用户只当"跳错了章"；但百分比跳转是连续动作，
   * 一旦踩到就会出现"拖到 80% 突然回到开头"这种极难排查的现象。
   * ⇒ 这里返回 **-1 表示"这一章没有可用的正文文件"**，由调用方提示并停在原地。
   *
   * @returns spine 号；找不到返回 -1（**绝不猜测**）
   */
  private spineForCatalogIndex(catalogIdx: number): number {
    this.ensureSpineMaps()
    const s = this.catalogToSpine?.get(catalogIdx)
    return s === undefined ? -1 : s
  }

  /**
   * 一次性建立 **spine ⇄ 目录** 双向映射（懒建，一本书内常量）。
   *
   * 为什么两份都要：`pageShow` 每翻一页要"正文号 → 目录号"（同步目录号/标题），
   * 滑条跳转要"目录号 → 正文号"（去 startPlay）。两次都遍历整个目录（765 项）太浪费。
   */
  private ensureSpineMaps(): void {
    if (this.spineToCatalog !== null) {
      return
    }
    const m = new Map<number, number>()
    const r = new Map<number, number>()
    try {
      const spines = this.BookHandler?.getSpineList() ?? []
      const catalog = this.BookHandler?.getCatalogList() ?? []
      const hrefToSpine = new Map<string, number>()
      for (let s = 0; s < spines.length; s++) {
        const h = spines[s].href ?? ''
        if (h.length > 0 && !hrefToSpine.has(h)) {
          hrefToSpine.set(h, s)
        }
      }
      for (let i = 0; i < catalog.length; i++) {
        const h = catalog[i].resourceFile ?? ''
        const s = h.length > 0 ? hrefToSpine.get(h) : undefined
        if (s !== undefined) {
          // 反向（目录→正文）：**第一个**匹配的目录项优先（与旧实现一致）
          if (!m.has(s)) {
            m.set(s, i)
          }
          // 正向（目录→正文）：同一目录号只认第一个命中的 spine
          if (!r.has(i)) {
            r.set(i, s)
          }
        }
      }
    } catch (e) {
      // 忽略：建不出映射就退化为"不同步目录号 / 滑条跳转提示失败"
    }
    this.spineToCatalog = m
    this.catalogToSpine = r
  }

  /**
   * 同步目录下标（章节滑杆/标题用）。
   * 调用点：① 朗读换章（`onChapter`）；② **每次 `pageShow`**（2026-09-21 新增，
   * 修复"纯默读时目录号永不推进"⇒ 书签/进度/读完判定全部失准）。
   */
  private syncCatalogIndex(spineIndex: number): void {
    try {
      const i = this.catalogIndexForSpine(spineIndex)
      if (i >= 0) {
        this.bookData.durChapterIndex = i
      }
    } catch (e) {
      // 忽略
    }
  }

  // ---------- 精确定位（ReaderKit 坐标系：spine / 块节点 / 节点内字符） ----------
  // 2026-11-04（P3 批 A-3）：`parseDomPos()` / `domPosFor()`（ReaderKit 坐标 ↔ 块节点号/字符的
  //   双向换算，纯字符串算术）已搬到 `common/reader/ReaderProgressIo.ets`，
  //   这里只留调用点。⚠️ 换算式必须成对使用（node = (X−1)/2，X = 2·node+1），
  //   见本文件 `FlipSearch` 上方那段 "ReaderKit domPos 的 X 语义" 说明。

  /** 当前页范围是否覆盖目标位置（含边界字符级校验） */
  /**
   * 定位"命中"判定（2026-10-28 修「点书签后一路播放翻页动画」）。
   *
   * ⚠️⚠️ 为什么不能直接用 `rangeCovers`：
   *    `rangeCovers` 要求 `(node, char)` 落在 `[startNode#startChar, endNode#endChar]` 内。
   *    而**书签 / 章节跳转 / 电脑端书签**的 `char` 恒为 **0**；
   *    当目标段正好是「页首的续段」（`startChar > 0`，即该段从上一页延续过来）时，
   *    `startChar <= 0` 为假 ⇒ 判成**没落位** ⇒ 走 `beginSearch` **逐页翻页逼近**
   *    （上限 60 页）⇒ 用户看到的就是「屏幕一路仿真/横滑翻到目标页」。
   *    自绘档不走这条路（`requestLocate` 有独立分支直接 seek），所以它反而"立即过去"，
   *    与用户观察完全吻合。
   *
   * ⇒ 对"只要到某个段"的定位（`char <= 0`），段号落在本页范围内就算命中。
   */
  private locateHit(r: PageRange, node: number, char: number): boolean {
    if (char <= 0) {
      return r.startNode <= node && r.endNode >= node;
    }
    return this.rangeCovers(r, node, char);
  }
  private rangeCovers(r: PageRange, node: number, char: number): boolean {
    const startOk = r.startNode < node || (r.startNode === node && r.startChar <= char);
    const endOk = r.endNode > node || (r.endNode === node && r.endChar >= char);
    return startOk && endOk;
  }

  private rangeText(): string {
    const r = this.session.pageRange;
    if (r === null) {
      return 'none';
    }
    return `spine=${r.spine} [${r.startNode}#${r.startChar}..${r.endNode}#${r.endChar}]`;
  }

  /** 定位提示（600ms 去抖，避免同一次关闭动作弹两次） */
  private toastLocate(msg: string): void {
    const now = Date.now();
    if (now - this.lastLocateToastMs < 600) {
      return;
    }
    this.lastLocateToastMs = now;
    this.getUIContext().getPromptAction().showToast({ message: msg });
  }

  /**
   * 定位到目标位置（ReaderKit 坐标）。
   * 三级策略：
   *   1) startPlay(spine, domPos) —— 官方"恢复阅读进度"的用法，支持段中位置；
   *   2) 若未产生 pageShow 或在超时内没落到位 → 翻页搜索兜底（按 (节点,字符) 逐页逼近）；
   *   3) 搜索到上限即如实告知"未精确对齐"，绝不假报成功。
   */
  /**
   * 应用接续「句内微调」（2026-10-24）。
   *
   * ── 为什么需要 ────────────────────────────────────────────────────────────
   * 引擎的 `startPlay(spine, domPos)` 只保证"**目标所在的那一页**被推出来"，
   * 实际落点会被吸附到 **B 端自己的页边界**。真机日志（`docs/日志.md` 00:09:51）：
   *   请求 `domPos=13=0#0`（node 6） → 回调 `startDomPos=1=0#0`（node 0）
   * 章节对了，但如果目标落在页尾/屏幕外，用户会觉得"没接上"。
   *
   * ── 做法（复用工程既有定位链，不另造轮子）──────────────────────────────────
   * 首帧 `pageShow` 拿到真实页范围（`startDomPos`..`endDomPos`）后校验：
   * · 目标在页内 ⇒ 收工（这是最常见情况，不产生任何额外跳动）；
   * · 目标不在页内 ⇒ 调 `requestLocate(spine, node, char, true, true)`，
   *   它自带 `startPlay` + 超时逐页逼近 + 结果校验（书签回跳 / TTS 跟随 /
   *   沉浸层交接全都走这条链，是工程内已验证路径）。
   *
   * ── 安全约束 ──────────────────────────────────────────────────────────────
   * · 只做**一次**（`continueFineTuned`），绝不和用户手动翻页抢方向盘；
   * · 只对"接续进来的这次进书"生效（`continueFineTuneArmed`）；
   * · 滚动模式不参与（滚动由 `requestLocate` 自己分流，这里只处理分页档）；
   * · `silent = true`：不弹「已定位到第 N 段」，接续不该有额外提示音/弹窗。
   */
  private tryContinueFineTune(data: readerCore.PageDataInfo): void {
    if (!this.continueFineTuneArmed || this.continueFineTuned) {
      return;
    }
    if (this.selfDrawnModeOn()) {
      // 自绘层的位置由自己的 seek 负责，不做分页微调（滚动 / 无动画同理）
      this.continueFineTuned = true;
      return;
    }
    // 只认接续目标所在章节的首帧，别的章的 pageShow（引擎预排版）不参与
    if (data.resourceIndex !== this.continueTargetSpine) {
      return;
    }
    this.continueFineTuned = true;
    // 用本帧真实范围构造 PageRange（不依赖 `this.session.pageRange` 的赋值时机）
    const s: number[] = parseDomPos(data.startDomPos ?? '');
    const e: number[] = parseDomPos(data.endDomPos ?? '');
    const range: PageRange = {
      spine: data.resourceIndex,
      startNode: s[0],
      startChar: s[1],
      endNode: e[0],
      endChar: e[1]
    };
    const covered: boolean = this.rangeCovers(range, this.continueTargetNode, this.continueTargetChar);
    hilog.info(0x0000, 'ContinueIdx',
      'fineTune: target=node%{public}d/char%{public}d page=node%{public}d#%{public}d..node%{public}d#%{public}d covered=%{public}s',
      this.continueTargetNode, this.continueTargetChar,
      range.startNode, range.startChar, range.endNode, range.endChar, String(covered));
    if (covered) {
      return; // 目标就在这一页里，收工
    }
    // 不在页内 ⇒ 精确重定位（自带超时逐页逼近兜底）
    this.requestLocate(this.continueTargetSpine, this.continueTargetNode,
      this.continueTargetChar, true, true);
  }

  private requestLocate(spine: number, node: number, char: number, silent: boolean,
    noFallback: boolean = false): void {
    const n = Math.max(0, node);
    const c = Math.max(0, char);
    // ── 自绘层（滚动 / 无动画）：同一套坐标，只是执行者换成自绘组件 ────────────
    // 这是"四种方式进度统一"的关键接缝：目录跳转、书签回跳、TTS 跟随、沉浸层交接
    // 全都调本方法，这里按当前阅读方式分流 ⇒ 上层调用方**一行都不用改**。
    if (this.selfDrawnModeOn()) {
      this.session.locateTarget = null;
      this.session.flipSearch = null;
      this.lastNavMs = Date.now();
      this.scrollSeekSpine = spine;
      this.scrollSeekNode = n;
      // ⚠️ 必须带字符偏移：否则只按段号落到「该段起始页」（页首半段时会退到上一页）
      this.scrollSeekChar = c;
      this.scrollSeekSerial++;
      if (!silent) {
        this.toastLocate(`已定位到第 ${n + 1} 段`);
      }
      return;
    }
    const cur = this.session.locateTarget;
    if (cur !== null && cur.spine === spine && cur.node === n && cur.char === c) {
      return; // 同一目标已在定位中，重复触发直接忽略
    }
    this.session.flipSearch = null;
    const target: LocateTarget = {
      spine: spine, node: n, char: c, silent: silent, noFallback: noFallback
    };
    // 目标已经在当前页可见：不重排页面（避免无谓跳动），直接确认
    const cur0 = this.session.pageRange;
    if (cur0 !== null && cur0.spine === spine && this.rangeCovers(cur0, n, c)) {
      this.updateHighlight();
      if (!silent) {
        this.toastLocate(`已定位到第 ${n + 1} 段`);
      }
      return;
    }
    this.session.locateTarget = target;
    this.lastNavMs = Date.now();
    hilog.info(0x0000, 'testTag', 'locate: → spine=%{public}d node=%{public}d char=%{public}d cur=%{public}s',
      spine, n, c, this.rangeText());
    this.startPlayAt(spine, domPosFor(n, c));
    this.armLocateTimeout(target);
  }

  private startPlayAt(spine: number, domPos: string): void {
    try {
      this.readerComponentController.startPlay(spine, domPos)
        .then((): void => {
          hilog.info(0x0000, 'testTag', 'locate: startPlay ok spine=%{public}d pos=%{public}s', spine, domPos);
        })
        .catch((e: BusinessError): void => {
          hilog.warn(0x0000, 'testTag', 'locate: startPlay rejected %{public}s', JSON.stringify(e));
        });
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'locate: startPlay throw');
    }
  }

  /** startPlay 可能被引擎忽略（同章/段中位置不重排）而不产生 pageShow：超时转兜底 */
  private armLocateTimeout(target: LocateTarget): void {
    if (this.locateTimer >= 0) {
      clearTimeout(this.locateTimer);
    }
    this.locateTimer = setTimeout((): void => {
      this.locateTimer = -1;
      if (this.session.locateTarget !== target) {
        return;
      }
      this.session.locateTarget = null;
      if (target.noFallback) {
        // 便利定位（如「我的 → 书签」回跳）不做逐页逼近：
        // 连续重排几十页会让界面长时间无法操作（真机表现为"点不动、像有蒙版"）。
        hilog.info(0x0000, 'testTag', 'locate: startPlay 未落位且 noFallback ⇒ 停在当前章');
        this.finishLocate(target, false);
        return;
      }
      const r = this.session.pageRange;
      hilog.warn(0x0000, 'testTag', 'locate: startPlay 未落位，转翻页搜索 (%{public}s)', this.rangeText());
      if (r !== null) {
        this.beginSearch(target, r);
      } else if (!target.silent) {
        this.toastLocate('暂无法获取阅读位置，请稍后重试');
      }
    }, 700);
  }

  /** pageShow 驱动定位状态机 */
  private onPageShowLocate(r: PageRange): void {
    const t = this.session.locateTarget;
    if (t !== null) {
      if (r.spine === t.spine && this.locateHit(r, t.node, t.char)) {
        // 诊断：目标落在页首/页中/页尾——用于确知 startPlay 的落点语义
        const where = r.startNode === t.node
          ? (r.startChar === t.char ? 'HEAD' : 'HEAD-partial')
          : (r.endNode === t.node ? 'TAIL' : 'MIDDLE');
        this.session.locateTarget = null;
        hilog.info(0x0000, 'testTag', 'locate: landed node=%{public}d char=%{public}d at %{public}s in %{public}s',
          t.node, t.char, where, this.rangeText());
        this.finishLocate(t, true);
        return;
      }
      // startPlay 没把我们送到目标位置 → 逐页逼近（便利定位则直接放弃，避免卡住界面）
      this.session.locateTarget = null;
      if (t.noFallback) {
        hilog.info(0x0000, 'testTag', 'locate: 未落位且 noFallback ⇒ 停在当前章');
        this.finishLocate(t, false);
        return;
      }
      this.beginSearch(t, r);
      return;
    }
    if (this.session.flipSearch !== null) {
      this.stepSearch(r);
    }
  }

  private beginSearch(t: LocateTarget, r: PageRange): void {
    const after = t.node > r.endNode || (t.node === r.endNode && t.char > r.endChar);
    if (!after && r.startNode <= 0 && r.startChar <= 0) {
      // 已在章首仍要往前：不存在
      this.finishLocate(t, false);
      return;
    }
    const s: FlipSearch = {
      target: t, dir: after ? 1 : -1, flips: 0, fixes: 0,
      lastNode: r.startNode, lastChar: r.startChar
    };
    this.session.flipSearch = s;
    this.flipOnce();
  }

  private stepSearch(r: PageRange): void {
    const s = this.session.flipSearch;
    if (s === null) {
      return;
    }
    if (r.startNode === s.lastNode && r.startChar === s.lastChar) {
      return; // 页位置未变化：渲染还没落位，等下一次 pageShow
    }
    s.lastNode = r.startNode;
    s.lastChar = r.startChar;
    if (r.spine === s.target.spine && this.locateHit(r, s.target.node, s.target.char)) {
      this.session.flipSearch = null;
      this.finishLocate(s.target, true);
      return;
    }
    if (s.flips >= 60 || s.fixes >= 3) {
      this.session.flipSearch = null;
      this.finishLocate(s.target, false);
      return;
    }
    const after = s.target.node > r.endNode
      || (s.target.node === r.endNode && s.target.char > r.endChar);
    const dir = after ? 1 : -1;
    if (dir !== s.dir) {
      s.fixes++;
    }
    s.dir = dir;
    this.flipOnce();
  }

  private flipOnce(): void {
    const s = this.session.flipSearch;
    if (s === null) {
      return;
    }
    s.flips++;
    this.lastNavMs = Date.now();
    setTimeout((): void => {
      if (this.session.flipSearch !== s) {
        return;
      }
      try {
        this.readerComponentController.flipPage(s.dir > 0);
      } catch (e) {
        this.session.flipSearch = null;
      }
    }, 120);
  }

  private finishLocate(t: LocateTarget, ok: boolean): void {
    if (ok) {
      // 定位成功（含"点文本框回到朗读处"）⇒ 解除手动翻页的挂起，恢复自动跟随
      this.followSuspended = false;
    }
    if (this.locateTimer >= 0) {
      clearTimeout(this.locateTimer);
      this.locateTimer = -1;
    }
    this.updateHighlight();
    if (t.silent) {
      return;
    }
    if (ok) {
      this.toastLocate(`已定位到第 ${t.node + 1} 段`);
    } else {
      this.toastLocate('未精确对齐，已停在朗读附近');
    }
  }

  /**
   * 面板"完成"/点文本显示器/手势返回/点遮罩：回到当前朗读处。
   * 锚定优先用文本框内容在当前章节点里就地匹配（文本框就是"用户看到的这一句"），
   * 失败时回落到引擎记录的句级坐标。
   */
  private backToTtsAnchor(): void {
    if (TtsEngine.getState() === 'stopped') {
      return;
    }
    let seg = TtsEngine.currentSegment();
    if (seg === null) {
      return;
    }
    const shown = this.ttsSegText.trim();
    if (shown.length > 0) {
      const located = TtsEngine.locateText(shown, seg.nodeIndex, seg.charStart);
      if (located !== null) {
        seg = located;
      }
    }
    this.requestLocate(seg.spineIndex, seg.nodeIndex, seg.charStart, false);
  }

  /** 句级自动跟随：目标离开当前页范围才翻页 */
  /** 自动跟随被跳过的原因（只在原因变化时打一条日志，方便一次定位"为什么不跟随"） */
  private followSkipReason: string = ''

  private noteFollowSkip(reason: string): void {
    if (this.followSkipReason !== reason) {
      this.followSkipReason = reason;
      hilog.info(0x0000, 'testTag', 'follow: skipped (%{public}s)', reason);
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 听书自动切档（2026-10-27）
  // ══════════════════════════════════════════════════════════════════════════
  // 设计：仿真/横滑档（ReaderKit 排版的 Chromium 引擎）开听书 → 自动切到「无动画」
  //      → 退出听书 → 还原原档并定位回"刚才朗读到的那一段"。
  //
  // 为什么这样做（真机实证）：
  //   ① 自绘档的高亮是 `Span.textBackgroundStyle` **直接画在正文里**，天然贴合
  //      （曾经的「沉浸听读层」`ImmersiveListenLayer` 即为此而生，2026-11-05 已整体退役）。
  //   ② 无动画档的听书跟随（`autoFollowTts` → `requestLocate`）已验证可自动翻页。

  /**
   * 听书开始 ⇒ 自动切到「无动画」。
   *
   * ⚠️ 幂等：`onState` 会在 playing/paused 反复触发，必须用 `listenForcedFrom` 去重，
   *    否则每次暂复都会重新切一次档（视觉上疯狂重建页面）。
   * ⚠️ 判据是 `noAnimModeOn()` 而**不是** `selfDrawnModeOn()`：
   *    上下档在听书状态下也统一切过来（用户要求"全系统一"），
   *    只有已经是无动画才跳过。
   * ⚠️ PDF 不支持无动画（`switchReadMode` 里有拦截，这里提前 return 更干净）。
   */
  private enterListenMode(): void {
    if (this.listenForcedFrom >= 0) {
      return; // 已经切过
    }
    if (this.noAnimModeOn()) {
      return; // 目标态就是无动画
    }
    // （PDF 拦截已随 R3 删除：PDF 不进本页）
    const prev: number = this.readMode;
    this.listenForcedFrom = prev;
    hilog.info(0x0000, 'testTag', 'listen: auto switch readMode %{public}d → %{public}d (noAnim)',
      prev, READ_MODE_NONE);
    this.switchReadMode(READ_MODE_NONE);
    this.rearmListenFollow();
  }

  /**
   * 听书结束 ⇒ 还原进入前的档位，并定位到「刚才朗读到的那一段」所在页。
   *
   * ⚠️ 定位必须**延后一帧**：`switchReadMode` 内部有异步的位置交接
   *    （自绘→分页会走 `startPlay`），立刻 `requestLocate` 会被随后的交接覆盖。
   */
  private exitListenMode(): void {
    if (this.listenForcedFrom < 0) {
      return;
    }
    const back: number = this.listenForcedFrom;
    this.listenForcedFrom = -1;
    // 先抓当前位置：切档会重置 pageRange，之后再取就拿不到了
    const seg = TtsEngine.currentSegment();
    const segSpine: number = seg !== null ? seg.spineIndex : -1;
    const segNode: number = seg !== null ? seg.nodeIndex : -1;
    const segChar: number = seg !== null ? seg.charStart : 0;
    hilog.info(0x0000, 'testTag', 'listen: restore readMode %{public}d → %{public}d, anchor=%{public}d#%{public}d',
      READ_MODE_NONE, back, segSpine, segNode);
    this.switchReadMode(back);
    if (segSpine >= 0 && segNode >= 0) {
      setTimeout((): void => {
        this.requestLocate(segSpine, segNode, segChar, true);
      }, 0);
    }
  }

  /**
   * 切档后**重挂跟随**（解除 `followSuspended`）。
   *
   * ⚠️⚠️ 为什么必须做（2026-10-27 用户实测：仿真档听书切到无动画后不自动翻页）：
   *    切档会挂载自绘层 → `onAreaChange` → `applySelfDrawnPos()`，那里的逻辑是
   *      `navRecently = Date.now() - lastNavMs < 1500`，
   *    而切档**不经过** `requestLocate`，`lastNavMs` 是旧的 ⇒ `navRecently = false`；
   *    此时"朗读段"通常不在刚重建出来的这一页范围内 ⇒ 被判定成
   *    「用户手动翻走了」⇒ `followSuspended = true` ⇒ `autoFollowTts()` 首行直接 return
   *    ⇒ **自动翻页永久停摆**（直到用户点浮条"回到朗读"）。
   *    ⇒ 切档完成（下一宏任务）后显式清掉挂起 + 刷新 `lastNavMs`。
   */
  private rearmListenFollow(): void {
    setTimeout((): void => {
      this.followSuspended = false;
      this.lastNavMs = Date.now();
      hilog.info(0x0000, 'testTag', 'listen: follow rearmed (suspended cleared)');
    }, 0);
  }

  private autoFollowTts(): void {
    if (!this.ttsPrefs.autoFollow) {
      this.noteFollowSkip('设置里“跟随翻页”是关的');
      return;
    }
    if (this.followSuspended) {
      this.noteFollowSkip('已被手动翻页挂起');
      return; // 用户手动翻走了：不再把它拽回朗读位置（想看朗读处点 sheet 文本框，想从此页读点浮条按钮）
    }
    const seg = TtsEngine.currentSegment();
    if (seg === null) {
      this.noteFollowSkip('还没有朗读位置');
      return;
    }
    const r = this.session.pageRange;
    if (r !== null && r.spine === seg.spineIndex && this.rangeCovers(r, seg.nodeIndex, seg.charStart)) {
      this.lastFollowNode = seg.nodeIndex;
      this.noteFollowSkip('');
      return; // 已在当前页，无需翻页
    }
    if (this.session.locateTarget !== null || this.session.flipSearch !== null) {
      this.noteFollowSkip('上一次定位还在进行');
      return;
    }
    if (r !== null && r.spine === seg.spineIndex && seg.nodeIndex === this.lastFollowNode) {
      this.noteFollowSkip('同一节点重复回调');
      return;
    }
    this.followSkipReason = '';
    this.lastFollowNode = seg.nodeIndex;
    this.requestLocate(seg.spineIndex, seg.nodeIndex, seg.charStart, true);
  }

  /** 面板"开始朗读"：从阅读器当前页页首开始（ReaderKit 坐标） */
  /**
   * 桌面快捷方式「快速听书」的自动开播等待器。
   *
   * 为什么需要等待：`ttsStart()` 首行是 `if (this.BookHandler === null) { toast('书籍尚未解析完成'); return; }`，
   * 而书籍解析是异步的 —— 在 `aboutToAppear` 里直接调用会白弹一次 toast 且不播。
   * 这里每 300ms 重试，最多约 10 秒（33 次）；超时**静默放弃**，
   * 用户仍可手动点悬浮条的播放按钮（不打扰）。
   *
   * 同时也要求 `pageRange` 就绪，否则 `ttsStart()` 会退回到"从上次章节开头读"，
   * 与"从上次位置继续"的预期不符。
   */
  private autoStartListenWhenReady(attempt: number): void {
    if (this.ttsState !== 'stopped') {
      return; // 已在播（用户抢先手动开始）
    }
    if (this.BookHandler !== null && this.session.pageRange !== null) {
      this.ttsStart();
      return;
    }
    if (attempt >= 33) {
      return; // 超时：静默放弃
    }
    setTimeout(() => {
      this.autoStartListenWhenReady(attempt + 1);
    }, 300);
  }

  private ttsStart(): void {
    if (this.BookHandler === null) {
      this.getUIContext().getPromptAction().showToast({ message: '书籍尚未解析完成' });
      return;
    }
    this.followSuspended = false;
    let spineIndex: number;
    let startNode = -1;
    let startChar = 0;
    const r = this.session.pageRange;
    if (r !== null) {
      spineIndex = r.spine;
      startNode = r.startNode;
      startChar = r.startChar;
    } else {
      const item = this.CatalogList.getData(this.bookData.durChapterIndex);
      if (item === null || item === undefined) {
        this.getUIContext().getPromptAction().showToast({ message: '章节信息异常，请重新进入本书' });
        return;
      }
      spineIndex = this.getResourceItemByCatalog(item).index;
    }
    this.ttsSpineIndex = spineIndex;
    this.lastFollowNode = startNode;
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    // 2026-10-09：改走 `startStandalone`（TtsEngine **自开**解析器），理由见该方法注释
    //   —— 本页 `aboutToDisappear` 的 `releaseBook()` 不再影响听书续播。
    // 一键回退：改回 `TtsEngine.start(context, this.BookHandler, …)`（旧签名原样保留）。
    // ⚠️ 用 `beginExclusive` 而不是 `begin`（2026-10-12，用户反馈"可以同时读多本书"）：
    //   在听 A 时进 B 点听书 ⇒ 这里会**先显式停掉 A** 再登记 B，杜绝"旧会话被静默
    //   替换、音频却还在走"的中间态。根因链与判据见 `ListenSession.beginExclusive()`。
    ListenSession.beginExclusive(this.bookData.bookName, this.bookData.bookUrl ?? '',
      this.bookData.id ?? -1);
    // ⚠️ 必须用 effectiveBookPath（可能指向转译版），否则与 ReaderKit 排版的正文不同源
      TtsEngine.startStandalone(context, this.effectiveBookPath, spineIndex, this.ttsPrefs,
      this.bookData.bookName, startNode, startChar)
      .catch((e: Object) => {
        hilog.error(0x0000, 'testTag', 'tts start failed: %{public}s', JSON.stringify(e));
      });
  }

  /** 面板上一章/下一章 */
  private ttsSeekChapter(delta: number): void {
    if (TtsEngine.getState() === 'stopped') {
      return;
    }
    // ★ 上限钳位（2026-11-29 四轮真机实锤）：越界目标 = "全书朗读完毕"收尾链 =
    //   会话终结。与 `ListenDock.seekChapter` 同一语义（单一通路见 TtsEngine.chapterCount）。
    const cur: number = TtsEngine.currentChapter();
    let target: number = Math.max(0, cur + delta);
    const total: number = TtsEngine.chapterCount();
    if (total > 0 && target > total - 1) {
      target = total - 1;
      if (delta > 0 && target === cur) {
        return;
      }
    }
    TtsEngine.seekToChapter(target);
  }

  // ---------- 朗读段落高亮（叠加层，ReaderKit 无高亮 API） ----------
  /**
   * 依据"当前页字符区间 + 当前朗读节点/字符"推算段落在本页的行区间：
   * 逐字符模拟 ReaderKit 的排版（块节点强制换行，每行 cpl 个字符），
   * 得到目标节点的首行与被页尾截断的末行，换算成叠加色块的 y/height。
   * cpl 与文本区顶部偏移由真机截图标定（见 HL_* 常量）。
   */
  /**
   * 标定标尺：与 updateHighlight 用完全相同的换算，把"我们认为的行位"画出来，
   * 与 ReaderKit 实际渲染的文字对照，一张截图即可反解出三个几何常量。
   * 同时把全部输入参数写在左上角，所以截图本身自带证据（不依赖日志）。
   */
  // ---------- 测量通道：用 ArkUI 自己量断行，和 ReaderKit 的页边界对账 ----------
  /**
   * 把当前页的正文按"一段一个 Text"重建后丢给隐藏 Text 去排版，
   * 再读 getLayoutManager() 的真实行数与每行字符区间。
   * 这一步只做**验证**：判断 ArkUI 的断行规律与 ReaderKit 是否同源。
   */
  private refreshMeasure(r: PageRange): void {
    const nodes = TtsEngine.currentNodeTexts();
    if (nodes === null || r.endNode < r.startNode || TtsEngine.currentChapter() !== r.spine) {
      // 没有文本（TTS 尚未启动）或 TTS 章与当前页不是同一章 ⇒ 无法测量
      this.measureParas = [];
      this.measureCtrls = [];
      this.measureIndents = [];
      return;
    }
    const paras: string[] = [];
    for (let n = r.startNode; n <= r.endNode && n < nodes.length; n++) {
      const text = nodes[n];
      const from = n === r.startNode ? r.startChar : 0;
      const to = n === r.endNode ? Math.min(r.endChar, text.length - 1) : text.length - 1;
      paras.push(from <= to ? text.substring(from, to + 1) : '');
    }
    const ctrls: TextController[] = [];
    for (let i = 0; i < paras.length; i++) {
      ctrls.push(new TextController());
    }
    // 段首缩进：只有"从该段第 0 字开始"的段才有；页首若是半段延续则没有缩进。
    // （之前对每一段都加缩进 ⇒ 续段多出一行 ⇒ 整页下半部被压下一行，正是观察到的现象）
    const indents: number[] = [];
    for (let i = 0; i < paras.length; i++) {
      const isContinuation = i === 0 && r.startChar > 0;
      indents.push(isContinuation ? 0 : this.settingState.fontSize * HL_INDENT_SLOTS);
    }
    this.measureParas = paras;
    this.measureCtrls = ctrls;
    this.measureIndents = indents;
    const seq = ++this.measureSeq;
    // 等 ArkUI 完成本帧排版后再读布局结果
    setTimeout((): void => {
      if (seq !== this.measureSeq) {
        return;
      }
      this.readMeasure(r, seq);
    }, 120);
  }

  /** 测量用文本区宽度（vp） */
  private textAreaWidthVp(): number {
    const disp = display.getDefaultDisplaySync();
    const densityPx = disp.densityPixels > 0 ? disp.densityPixels : 1;
    const vw = this.settingState.viewPortWidth > 0 ? this.settingState.viewPortWidth : this.windowWidth;
    return Math.max(1, vw * this.calibWidthRatio) / densityPx;
  }

  private readMeasure(r: PageRange, seq: number): void {
    const nodes = TtsEngine.currentNodeTexts();
    if (nodes === null || this.measureCtrls.length !== this.measureParas.length) {
      return;
    }
    const g = geom(this.projectSetting(), effectiveLineMul(this.autoLineMul, this.calibLineMul));
    const fontPx = g[2];
    const lh = g[3];
    const vw = this.settingState.viewPortWidth > 0 ? this.settingState.viewPortWidth : this.windowWidth;
    const textW = Math.max(1, vw * this.calibWidthRatio);
    const cpl = cplFor(textW, fontPx);
    // 我们模型的逐段行数
    const sim = simulatePage(nodes, r, cpl);
    const arkCnt: number[] = [];
    let arkTotal = 0;
    let simTotal = 0;
    for (let i = 0; i < this.measureCtrls.length; i++) {
      const lm = this.measureCtrls[i].getLayoutManager();
      const c = lm !== undefined && lm !== null ? lm.getLineCount() : -1;
      arkCnt.push(c);
      if (c > 0) {
        arkTotal += c;
      }
      const s = sim[i * 2 + 1] - sim[i * 2] + 1;
      simTotal += s;
      if (c > 0 && c !== s) {
        hilog.info(0x0000, 'testTag',
          'measure-diff: node=%{public}d ark=%{public}d sim=%{public}d len=%{public}d head=%{public}s',
          r.startNode + i, c, s, this.measureParas[i].length, this.measureParas[i].substring(0, 14));
      }
    }
    hilog.info(0x0000, 'testTag',
      'measure: spine=%{public}d page=[%{public}d#%{public}d..%{public}d#%{public}d] cpl=%{public}d '
        + 'ark=%{public}s sim=%{public}s arkTot=%{public}d simTot=%{public}d',
      r.spine, r.startNode, r.startChar, r.endNode, r.endChar, cpl,
      JSON.stringify(arkCnt), this.calibCounts, arkTotal, simTotal);
    // 末段的逐行字符区间：用来判断页尾到底断在行首还是行中
    const last = this.measureCtrls.length - 1;
    if (last >= 0) {
      const lm = this.measureCtrls[last].getLayoutManager();
      if (lm !== undefined && lm !== null) {
        const cnt = lm.getLineCount();
        const parts: string[] = [];
        for (let i = 0; i < cnt; i++) {
          parts.push(JSON.stringify(lm.getLineMetrics(i)));
        }
        hilog.info(0x0000, 'testTag', 'measure-last: node=%{public}d lines=%{public}d %{public}s',
          r.endNode, cnt, parts.join(' | '));
      }
    }
    // 缓存每段每行的真实矩形 —— 遮罩不再自己数行
    const measured: MeasuredLine[][] = [];
    for (let i = 0; i < this.measureCtrls.length; i++) {
      const lm = this.measureCtrls[i].getLayoutManager();
      const lines: MeasuredLine[] = [];
      if (lm !== undefined && lm !== null) {
        const cnt = lm.getLineCount();
        for (let j = 0; j < cnt; j++) {
          const m = lm.getLineMetrics(j);
          const ln: MeasuredLine = {
            top: m.topHeight, height: m.height, left: m.left, width: m.width
          };
          lines.push(ln);
        }
      }
      measured.push(lines);
    }
    this.measuredParas = measured;
    this.measuredKey = this.measureKeyFor(r);
    // —— 自动校准行高：行高 = 页高 ÷ 实测每页行数 ——
    // 满页的行数就是当前排版下的每页容量；取观察到的最大值（单调递增，坏页不会把它拉小）。
    if (arkTotal > this.learnedCapacity) {
      this.learnedCapacity = arkTotal;
      this.recomputeAutoPitch();
      this.saveCalib();
      // 行高变了 ⇒ 用新行高重排一次再读（第二遍 derived 与现值相等，不会循环）
      this.measurePending = '';
      this.refreshMeasure(r);
      return;
    }
    this.measurePending = '';
    // 用真实矩形重算遮罩
    this.updateHighlight();
  }

  /**
   * 用 ArkUI 报的每行真实矩形生成遮罩色块（逐行贴合文字，含标点压缩/避头尾的真值）。
   * @returns true = 已用测量值覆盖了遮罩
   */
  private applyMeasuredHighlight(r: PageRange, seg: TtsSegmentPos): boolean {
    const mp = this.measuredParas;
    if (this.measuredKey.length === 0 || mp.length === 0) {
      return false;
    }
    const i = seg.nodeIndex - r.startNode;
    if (i < 0 || i >= mp.length) {
      return false;
    }
    const lines = mp[i];
    if (lines.length === 0) {
      return false;
    }
    // 该段之前所有段落的累计高度（px）
    let before = 0;
    for (let k = 0; k < i; k++) {
      const ls = mp[k];
      if (ls.length > 0) {
        const lastLine = ls[ls.length - 1];
        before += lastLine.top + lastLine.height;
      }
    }
    const disp = display.getDefaultDisplaySync();
    const densityPx = disp.densityPixels > 0 ? disp.densityPixels : 1;
    const vw = this.settingState.viewPortWidth > 0 ? this.settingState.viewPortWidth : this.windowWidth;
    const textW = Math.max(1, vw * this.calibWidthRatio);
    // 文本区左边界（px）—— 必须加上它！之前漏了 ⇒ 色块整体左移，"左侧顶格"
    const leftPx = Math.max(0, (vw - textW) / 2);
    const vh = this.settingState.viewPortHeight > 0 ? this.settingState.viewPortHeight : this.windowHeight;
    const bands: Band[] = [];
    for (let j = 0; j < lines.length; j++) {
      const ln = lines[j];
      const yPx = this.calibTopPx + before + ln.top;
      if (yPx + ln.height > vh) {
        break; // 超出页面底部不再画
      }
      const b: Band = {
        x: (leftPx + ln.left) / densityPx,
        y: yPx / densityPx,
        w: ln.width / densityPx,
        h: ln.height / densityPx
      };
      bands.push(b);
    }
    if (bands.length === 0) {
      return false;
    }
    this.hlBands = bands;
    hilog.info(0x0000, 'testTag',
      'hl(measured): node=%{public}d lines=%{public}d first=(%{public}s,%{public}s) h=%{public}s',
      seg.nodeIndex, bands.length, bands[0].x.toFixed(1), bands[0].y.toFixed(1), bands[0].h.toFixed(1));
    return true;
  }

  private updateCalibRuler(): void {
    if (!this.devMode) {
      this.calibLines = [];
      this.calibMarks = [];
      this.calibCounts = '';
      this.calibLabel = '';
      return;
    }
    const g = geom(this.projectSetting(), effectiveLineMul(this.autoLineMul, this.calibLineMul));
    const densityPx = g[0];
    const scale = g[1];
    const fontPx = g[2];
    const lh = g[3];
    const vw = this.settingState.viewPortWidth > 0 ? this.settingState.viewPortWidth : this.windowWidth;
    const vh = this.settingState.viewPortHeight > 0 ? this.settingState.viewPortHeight : this.windowHeight;
    const textW = Math.max(1, vw * this.calibWidthRatio);
    const cpl = cplFor(textW, fontPx);
    const leftPx = Math.max(0, (vw - textW) / 2);
    const topPx = this.calibTopPx;
    const usable = Math.max(lh, vh - HL_BOTTOM_RESERVED_PX - topPx);
    const capacity = Math.max(1, Math.floor(usable / lh));
    const count = Math.min(64, capacity);
    const lines: number[] = [];
    for (let i = 0; i <= count; i++) {
      lines.push((topPx + i * lh) / densityPx);
    }
    this.calibLines = lines;
    this.calibLeft = leftPx / densityPx;
    this.calibWidth = textW / densityPx;
    // 本页每个段落"算出"的起始行 y —— 用来对照"标号该落在哪一段的第一行"
    const r = this.session.pageRange;
    const nodes = TtsEngine.currentNodeTexts();
    const marks: number[] = [];
    let base = 0;
    let counts = '';
    if (r !== null && nodes !== null && r.endNode >= r.startNode) {
      const pairs = simulatePage(nodes, r, cpl);
      const n = Math.floor((pairs.length - 1) / 2);
      for (let i = 0; i < n; i++) {
        marks.push((topPx + pairs[i * 2] * lh) / densityPx);
        counts += `${r.startNode + i}:${pairs[i * 2 + 1] - pairs[i * 2] + 1} `;
      }
      base = r.startNode;
      hilog.info(0x0000, 'testTag', 'calib page lines=%{public}d counts=%{public}s',
        pairs[pairs.length - 1], counts);
    }
    this.calibMarks = marks;
    this.calibMarkBase = base;
    this.calibCounts = counts;
    this.calibLabel = `字号 ${this.settingState.fontSize}  行距 ${this.settingState.lineHeight.toFixed(1)}`
      + `  dens ${densityPx.toFixed(2)}  scale ${scale.toFixed(2)}\n`
      + `font ${fontPx.toFixed(1)}px  line ${lh.toFixed(1)}px  每行 ${cpl} 字`
      + `  实测每页 ${this.learnedCapacity > 0 ? this.learnedCapacity : '—'} 行\n`
      + `左 ${leftPx.toFixed(0)}  宽 ${textW.toFixed(0)}  顶 ${topPx.toFixed(0)}`
      + `  行高系数 ${effectiveLineMul(this.autoLineMul, this.calibLineMul).toFixed(3)}`
      + (this.autoLineMul > 0 ? '(自动)' : '(手调)') + `  宽比 ${this.calibWidthRatio.toFixed(3)}`;
  }

  /** 测量/几何的失效键：页区间 + 排版参数，任一变化都要重新测量 */
  private measureKeyFor(r: PageRange): string {
    return `${r.spine}:${r.startNode}:${r.startChar}:${r.endNode}:${r.endChar}`
      + `:${this.settingState.fontSize}:${this.settingState.lineHeight.toFixed(1)}`
      + `:${effectiveLineMul(this.autoLineMul, this.calibLineMul).toFixed(3)}:${this.calibWidthRatio.toFixed(3)}`;
  }

  /** 由"实测每页行数"反推行高系数：行高 = 页高 / 每页行数 */
  private recomputeAutoPitch(): void {
    if (this.learnedCapacity <= 0) {
      return;
    }
    const g = geomSelfContained(this.projectSetting());
    const vh = this.settingState.viewPortHeight > 0 ? this.settingState.viewPortHeight : this.windowHeight;
    const targetPitch = (vh - this.calibTopPx) / this.learnedCapacity;
    const derived = targetPitch / Math.max(1, this.settingState.lineHeight * g);
    // ⚠️ 护栏（2026-09-20 实测）：阅读器可用页高会被系统/避让区改变（实测从 2848px 掉到 2150px），
    // 此时"页高÷行数"会把系数压到 0.79 一类的不合理值 → 行距被压塌、整页只占一半、底部大片空白。
    // 因此只在**合理区间**内采纳自动校准，超出则回退到手调值/默认值。
    if (derived >= HL_LINE_MUL_MIN && derived <= HL_LINE_MUL_MAX) {
      this.autoLineMul = derived;
      hilog.info(0x0000, 'testTag',
        'autocalib: capacity=%{public}d pitch=%{public}spx lineMul=%{public}s (采纳)',
        this.learnedCapacity, targetPitch.toFixed(1), derived.toFixed(3));
    } else {
      this.autoLineMul = 0;
      hilog.info(0x0000, 'testTag',
        'autocalib: capacity=%{public}d pitch=%{public}spx lineMul=%{public}s 超出合理区间[%{public}s,%{public}s] → 弃用，回退 %{public}s',
        this.learnedCapacity, targetPitch.toFixed(1), derived.toFixed(3),
        HL_LINE_MUL_MIN.toFixed(2), HL_LINE_MUL_MAX.toFixed(2), this.calibLineMul.toFixed(3));
    }
  }

  /**
   * 确保当前页已有测量数据；没有就发起一次测量。
   * 之前只在 pageShow 里发起 ⇒ "打开书后直接按播放、没翻页"时永远不测量，
   * 色块回落到模型单块（行高偏大 19% ⇒ 第二段起覆盖到下一段）。
   */
  private ensureMeasured(r: PageRange): void {
    const key = this.measureKeyFor(r);
    if (this.measuredParas.length > 0 && this.measuredKey === key) {
      return;
    }
    if (this.measurePending === key) {
      return;
    }
    this.measurePending = key;
    this.refreshMeasure(r);
  }

  // ---------- 标定值持久化 + 微调 ----------
  private loadCalib(): void {
    try {
      const raw = PreferencesUtil.getSync(HL_CALIB_KEY, '') as Object;
      if (typeof raw !== 'string' || (raw as string).length === 0) {
        return;
      }
      const o = JSON.parse(raw as string) as Record<string, Object>;
      const t = o['topPx'];
      const w = o['widthRatio'];
      const m = o['lineMul'];
      const c = o['cap'];
      if (typeof t === 'number' && Number.isFinite(t as number)) {
        this.calibTopPx = t as number;
      }
      if (typeof w === 'number' && Number.isFinite(w as number)) {
        this.calibWidthRatio = w as number;
      }
      if (typeof m === 'number' && Number.isFinite(m as number)) {
        this.calibLineMul = m as number;
      }
      if (typeof c === 'number' && Number.isFinite(c as number) && (c as number) > 0) {
        this.learnedCapacity = Math.round(c as number); // 上次实测的每页行数
      }
      const d = o['dev'];
      if (typeof d === 'number') {
        this.devMode = (d as number) > 0;
      }
      this.recomputeAutoPitch();
      hilog.info(0x0000, 'testTag', 'calib loaded: topPx=%{public}s widthRatio=%{public}s lineMul=%{public}s',
        this.calibTopPx.toFixed(0), this.calibWidthRatio.toFixed(3), this.calibLineMul.toFixed(3));
    } catch (e) {
      // 用默认值
    }
  }

  private saveCalib(): void {
    const t = Math.round(this.calibTopPx);
    const w = Math.round(this.calibWidthRatio * 1000) / 1000;
    const m = Math.round(this.calibLineMul * 1000) / 1000;
    const json = `{"topPx":${t},"widthRatio":${w},"lineMul":${m},"cap":${this.learnedCapacity},`
      + `"dev":${this.devMode ? 1 : 0}}`;
    PreferencesUtil.putSync(HL_CALIB_KEY, json);
    hilog.info(0x0000, 'testTag', 'calib saved: %{public}s', json);
    this.updateHighlight();
  }

  /** 微调：top=首行锚点(px) / w=文本宽比例 / line=行高系数 */
  private nudge(what: string, delta: number): void {
    if (what === 'top') {
      this.calibTopPx = Math.max(0, Math.round(this.calibTopPx + delta));
    } else if (what === 'w') {
      this.calibWidthRatio = Math.min(1, Math.max(0.5,
        Math.round((this.calibWidthRatio + delta) * 1000) / 1000));
    } else {
      this.calibLineMul = Math.min(1.5, Math.max(0.7,
        Math.round((this.calibLineMul + delta) * 1000) / 1000));
    }
    this.saveCalib(); // 立即持久化并重算
  }

  private resetCalib(): void {
    this.calibTopPx = HL_DEF_TOP_PX;
    this.calibWidthRatio = HL_DEF_WIDTH_RATIO;
    this.calibLineMul = HL_DEF_LINE_MUL;
    this.saveCalib();
  }

  private updateHighlight(): void {
    // 重入保护：updateHighlight ←→ requestLocate/finishLocate 之间有同步回调，
    // 一旦形成环就会爆栈（真机日志：RangeError: Stack overflow! → PROCESS_KILL）。
    if (this.inHighlight) {
      return;
    }
    this.inHighlight = true;
    try {
      this.updateHighlightInner();
    } finally {
      this.inHighlight = false;
    }
  }

  private updateHighlightInner(): void {
    this.updateCalibRuler();
    // ── 自绘层（滚动 / 无动画）：高亮画在自绘组件的 Text 内部，这里不参与逐行矩形计算 ──
    // （`hlBands`/`hlTop` 那套是"栅格化页面上叠色块"，自绘层没有栅格页，
    //   也不需要测量通道 ⇒ 直接算句内字符区间交给自绘组件。）
    if (this.selfDrawnModeOn()) {
      this.clearHighlight();
      this.updateScrollHighlight();
      return;
    }
    const r = this.session.pageRange;
    if (r === null || this.ttsState === 'stopped') {
      this.clearHighlight();
      return;
    }
    const seg = TtsEngine.currentSegment();
    const nodes = TtsEngine.currentNodeTexts();
    if (seg === null || nodes === null || seg.spineIndex !== r.spine
      || !this.rangeCovers(r, seg.nodeIndex, seg.charStart)) {
      this.clearHighlight();
      return;
    }
    // 首选：用 ArkUI 报的每行真实矩形（含标点压缩/避头尾），逐行贴合
    if (this.applyMeasuredHighlight(r, seg)) {
      this.hlTop = -1;
      this.hlHeight = 0;
      return;
    }
    // 还没有测量数据（例如"打开书直接按播放、从未翻页"）⇒ 主动发起测量
    this.ensureMeasured(r);
    this.hlBands = [];
    const g = geom(this.projectSetting(), effectiveLineMul(this.autoLineMul, this.calibLineMul));
    const densityPx = g[0];
    const scale = g[1];
    const fontPx = g[2];
    const lh = g[3];
    const vw = this.settingState.viewPortWidth > 0 ? this.settingState.viewPortWidth : this.windowWidth;
    const textW = Math.max(1, vw * this.calibWidthRatio);
    const cpl = cplFor(textW, fontPx);
    const pairs = simulatePage(nodes, r, cpl);
    const idx = seg.nodeIndex - r.startNode;
    if (idx < 0 || idx * 2 + 1 >= pairs.length) {
      this.clearHighlight();
      return;
    }
    const top = pairs[idx * 2];
    let bottom = pairs[idx * 2 + 1];
    if (top < 0 || bottom < top) {
      this.clearHighlight();
      return;
    }
    // 每页最多能放几行（由文本区高 / 行高决定）——超出即裁到页内，避免"遮罩溢出页面"
    const vh0 = this.settingState.viewPortHeight > 0 ? this.settingState.viewPortHeight : this.windowHeight;
    const capacity = Math.max(1,
      Math.floor((vh0 - this.calibTopPx - HL_BOTTOM_RESERVED_PX) / Math.max(1, lh)));
    if (top >= capacity) {
      this.clearHighlight();
      return;
    }
    if (bottom >= capacity) {
      bottom = capacity - 1;
    }
    const yPx = this.calibTopPx + top * lh;
    let hPx = (bottom - top + 1) * lh;
    const vh = vh0;
    const maxY = vh - HL_BOTTOM_RESERVED_PX;
    if (yPx + hPx > maxY && maxY > yPx) {
      hPx = maxY - yPx;
    }
    // px → vp：ArkUI 的 position / width / height 数字单位是 vp
    this.hlLeft = Math.max(0, (vw - textW) / 2) / densityPx;
    this.hlWidth = textW / densityPx;
    this.hlTop = yPx / densityPx;
    this.hlHeight = Math.max(lh, hPx) / densityPx;
    hilog.info(0x0000, 'testTag',
      'hl: node=%{public}d char=%{public}d line=%{public}d..%{public}d cpl=%{public}d '
        + 'font=%{public}s lh=%{public}s topPx=%{public}s dens=%{public}s scale=%{public}s '
        + 'lineMul=%{public}s wRatio=%{public}s topVp=%{public}s hVp=%{public}s',
      seg.nodeIndex, seg.charStart, top, bottom, cpl,
      fontPx.toFixed(1), lh.toFixed(1), this.calibTopPx.toFixed(0),
      densityPx.toFixed(2), scale.toFixed(2),
      this.calibLineMul.toFixed(3), this.calibWidthRatio.toFixed(3),
      this.hlTop.toFixed(1), this.hlHeight.toFixed(1));
  }

  private clearHighlight(): void {
    if (this.hlTop !== -1) {
      this.hlTop = -1;
    }
    if (this.hlHeight !== 0) {
      this.hlHeight = 0;
    }
    if (this.hlBands.length !== 0) {
      this.hlBands = [];
    }
  }

  // 2026-09-24 记录：这里**一度**放过一套自绘的"一镜到底返回"逻辑（配合封面层与
  // 共享元素转场）。两次真机尝试均不成立 ⇒ **已全部撤除**，返回仍是原来那一句
  // `AppRouter.pop()`。想做的效果与两次失败的取证另见
  // `docs/shelf-to-reader-longtake-spec.md`（供后续重做）。

  build() {
    // ── 居中下拉书签（2026-10-07）：外层 = **手势宿主 + 提示条**，永不移动 ──────────
    //   内层 = 原根 Stack（整页内容，含菜单浮层），下拉时整体 `translate` 下移。
    //   拆两层的原因：手势的 `offsetY` 是"相对手指按下点"的位移（`gesture.d.ts:1072`），
    //   与组件自身 transform 无关；但把**宿主**与**被移动的内容**分开，
    //   可确保提示条不跟着动（它就是用来盖住缺口的），也让命中链保持原样。
    Stack() {
      Stack() {
      // 不可见测量通道：一段一个 Text，交给 ArkUI 真实排版，只用于读断行结果（getLayoutManager）。
      // ⚠️ 必须放在 ReadPageComponent **之前**（z 序之下）：HitTestMode.None 只让容器自身退出命中
      // 测试，它的**子节点仍会参与**——之前放在上面，这些隐藏 Text 把左右点击/滑动都吃掉了，
      // 导致"左右点/滑翻页失效"（日志里表现为命中链路只到 Stack、到不了 XComponent）。
      if (this.measureParas.length > 0) {
        Column() {
          ForEach(this.measureParas, (p: string, i: number) => {
            Text(p, { controller: this.measureCtrls[i] })
              .fontSize(this.settingState.fontSize)
              // 字体管理（2026-09-26）：测量通道必须与引擎渲染同字体，否则换字体后
              // 高亮/沉浸层的行高测量错位。导入字体由 migrateReaderSetting 里的
              // ensureRegistered 注册到 ArkUI（@ohos.font）。
              .fontFamily(scrollFontFamily(this.projectSetting()))
              .fontWeight(this.settingState.fontWeight + scrollWeightOffset(this.projectSetting()))
              .lineHeight(this.settingState.lineHeight * this.settingState.fontSize * effectiveLineMul(this.autoLineMul, this.calibLineMul))
              .textIndent(this.measureIndents.length > i ? this.measureIndents[i] : 0)
              .width('100%')
              .fontColor(Color.Transparent)
              .hitTestBehavior(HitTestMode.None)
          }, (p: string, i: number) => `mp-${this.measureSeq}-${i}`)
        }
        .width(this.textAreaWidthVp())
        .position({ x: this.calibLeft, y: 0 })
        .opacity(0)
        .hitTestBehavior(HitTestMode.None)
      }

      // ── 仅预览格式（.doc）：不创建 ReadPageComponent（2026-10-19）─────────────
      // 不创建组件 = 引擎不会被初始化，翻页/选词/排版全部无从触发，天然满足
      // 「关闭所有预览以外的功能」。下方的说明卡（`PreviewOnlyPanel`）替代它。
      if (!this.previewOnlyBody) {
        // PDF 原地放大（2026-10-19 用户方案）已随 R3 删除：PDF 一律进 PdfViewerPage。
        //
        // ── 尺寸绑定方式：**改为跟随官方 ReaderKit 示例**（2026-10-24）─────────────
        // 官方文档（documentId `…/ReadPageComponent_阅读页组件/reader-api-readpagecomponent`）
        // 明确写：本组件「支持适配不同的设备屏幕尺寸（Phone、PC/2in1、Tablet，
        // **包括横竖屏适配**）」，而**官方示例并没有给它绑死宽高**，只套了
        // `Stack() { ReadPageComponent({...}) }.width('100%').height('100%')`。
        //
        // 之前我们套用的是《视频类应用横竖屏切换》那篇（bpta-landscape-and-portrait-
        // development）—— 那是给 **XComponent / 视频** 的最佳实践，不是 ReaderKit 的用法。
        // 把"按窗口 px 手算出 vp 数值再绑给原生组件"这套挪到 ReaderKit 上，
        // 会让 **ArkUI 的布局尺寸** 与 **引擎自己测得的 surface 尺寸** 互相打架，
        // 正是"横屏被压到左侧 65.7% / 右侧巨量留白"的形态
        // （65.7% = 竖屏宽 1840 ÷ 横屏宽 2800，两个方向的值被混用了一帧）。
        //
        // ⇒ 现在默认走官方方式（`sizeByPercent = true`）：组件跟随父容器 100%，
        //   让 ReaderKit 自己按 surface 实测尺寸排版；我们只负责把**正确的 px 视口**
        //   通过 `setPageConfig` 告诉它（单位见官方：viewPortWidth/Height 单位 px）。
        // 回退：把 `sizeByPercent` 改 false ⇒ 恢复"绑死 readerViewW/H 数值"的旧做法，
        //   用于真机 A/B 对比。
        ReadPageComponent({
          controller: this.readerComponentController,
          readerCallback: (err: BusinessError, data: readerCore.ReaderComponentController) => {
            this.readerComponentController = data;
          }
        })
          .width(this.compWidth())
          .height(this.compHeight())
          // 2026-10-31：非 PDF 走外部等比放大（READERKIT_ZOOM），顶部中点为基准；
          //   PDF 保持原来的满宽/双指缩放（中心缩放）。
          .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
          .translate({ y: this.readerKitInfoWinShiftY() })
      } else {
        this.PreviewOnlyPanel()
      }

      // ── PDF 100% 时的"双击放大"：**不再挂双击手势**（2026-10-19 修卡顿）────────
      // 用户反馈：「其他格式点屏幕中间弹 dock 很丝滑，PDF 明显不够丝滑，震感也滞怠」。
      // 官方文档给了原因（原文）：
      //   · `…/基础手势/TapGesture/ts-basic-gestures-tapgesture`
      //     「当组件同时绑定双击和单击手势且双击手势先绑定时，**单击手势会有 300ms 的延时**。」
      //   · `FAQ/UI框架/UI界面/priorityGesture监听点击事件导致Tabs页面卡顿的问题/faqs-arkui-1274`
      //     「加了 priorityGesture 监听双击事件后，单次点击后程序会**等待一定时间**判断是否连续点击，
      //       导致切换卡顿」；修改建议：「**先判定单击**跳转事件，跳转之后再判定双击」。
      // ⇒ 删掉这里的 TapGesture(count:2) 层，双击判定改到我们自己的单击回调里（见下方 content Stack
      //    的 `.onClick`：先立即弹 dock/震动，再按时间戳判第二次点击）。单击恢复零延迟。
      // （下方 >100% 的手势层不受影响：那时不存在单击交互，双击=回 100% 依旧是手势。）
  // 2026-11-03（R3 收尾）：捏合层 + >100% 独占手势层 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。
  // 2026-11-03（R3 收尾）：百分比 + 重置浮层 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。

      // ── 上下滚动阅读层（2026-10-20 新增：阅读方式第三档）────────────────────
      // 位置：**盖在 `ReadPageComponent` 之上、菜单/弹窗之下**。
      //  · 为什么不替换掉 `ReadPageComponent`：它在下方保持存活，切回仿真/横滑时是
      //    "换一层"而不是"重建引擎" ⇒ 三种方式互切零黑屏、零重排版等待；
      //  · 自绘组件自带句内高亮（`Span.textBackgroundStyle`），天然满足"边听边看"
      //    （曾经的沉浸听读层 2026-11-05 已整体退役）。
      // 排版参数（字体/字号/行高/缩进/背景）全部取自 `readerSetting` 与标定值，
      // 与引擎**同源**，所以几种方式看起来是同一本书、同一个版式。
      if (this.scrollModeOn() && this.bookHandlerReady) {
        ReaderScrollView({
          fontName: scrollFontFamily(this.projectSetting()),
          fontSize: this.settingState.fontSize,
          fontWeight: selfDrawnFontWeight(this.projectSetting()),
          fontColor: this.settingState.fontColor,
          lineHeightFp: scrollLineHeightFp(this.projectSetting()),
          indentFp: scrollIndentFp(this.projectSetting()),
          bgColor: this.settingState.themeColor,
          bgUri: this.scrollBgUri(),
          sideInsetVp: this.outerMinimal ? OuterStyle.SIDE_INSET_VP : textAreaLeftVp(this.projectSetting(), this.windowWidth, this.calibWidthRatio),
          // 顶部：与分页模式正文首行严格对齐（同时让出阅读器信息窗）
          // 底部：只让出手势条 ⇒ 整块正文区域整体下移（见两个方法的注释）
          topInsetVp: this.outerMinimal ? OuterStyle.TOP_INSET_VP : scrollTopInsetVp(),
          bottomInsetVp: this.outerMinimal ? OuterStyle.BOTTOM_INSET_VP : scrollBottomInsetVp(),
          initSpine: this.scrollInitSpine,
          initNode: this.scrollInitNode,
          initChar: this.scrollInitChar,
          initSerial: this.scrollInitSerial,
          seekSpine: this.scrollSeekSpine,
          seekNode: this.scrollSeekNode,
          seekChar: this.scrollSeekChar,
          seekSerial: this.scrollSeekSerial,
          pageDir: this.scrollPageDir,
          pageReq: this.scrollPageReq,
          hlSpine: this.scrollHlSpine,
          hlNode: this.scrollHlNode,
          hlFrom: this.scrollHlFrom,
          hlTo: this.scrollHlTo,
          hlSerial: this.scrollHlSerial,
          // 字体就绪代数：自定义字体异步注册完成后 +1 ⇒ 逼可见行重建，
          // 让 .fontFamily 用上刚注册好的族名（见 ReaderScrollView.rowKey 注释）
          fontSerial: this.fontSerial,
          // 字重补偿：系统中文黑体（可变字体）减一档才与引擎的默认实例一致
          weightOffset: scrollWeightOffset(this.projectSetting()),
          // 解析器用闭包读：`BookHandler` 是异步赋值的普通字段，
          // 直接按值传会永远拿到构造那一刻的 null。
          handlerProvider: (): bookParser.BookParserHandler | null => this.BookHandler,
          // 章标题按 spine→目录映射取（修庆余年 747/748 偏移；上下档与无动画档同源）
          chapterTitleProvider: (spine: number): string => this.chapterTitleForSpine(spine),
          spineCountProvider: (): number => {
            const spines: bookParser.SpineItem[] = this.BookHandler?.getSpineList() ?? [];
            return spines.length;
          },
          onPos: (spine: number, node: number, endNode: number, startChar: number, endChar: number): void => {
            this.onSelfDrawnPos(spine, node, endNode, startChar, endChar);
          },
          onTap: (): void => {
            this.isShowSetting = true;
          },
          onReady: (): void => {
            this.onSelfDrawnReady();
          }
        })
          .width('100%')
          .height('100%')
          // 2026-10-31：自绘两档与 ReaderKit 同一放大系数/同一基准（顶部中点）
          // —— 保证四档显示区域比例一致；段距/字号/分页布局不变，只是视觉等比放大。
          .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
      }

      // ── 无动画阅读层（2026-10-26 新增：阅读方式第四档）──────────────────────
      // 位置与滚动层**同一 z 位**（盖在 `ReadPageComponent` 之上、菜单/弹窗之下），
      // 两者互斥（`readMode` 是单值）⇒ 不会同时存在。
      // 与滚动层是"一母同胞"：段模型 / 版式参数 / 段间距 / 分页算法全部同源
      // （见 `ReaderPageNoAnim.ets` 文件头），所以两档互切时版式不跳。
      // 差别只有一处：本层把"连续行流"按页切开，翻页 = 换一个整数，**没有任何动画**。
      if (this.noAnimModeOn() && this.bookHandlerReady) {
        ReaderPageNoAnim({
          fontName: scrollFontFamily(this.projectSetting()),
          // ⚠️ 引擎排行与渲染都要这个路径；不传的话自定义字体在自绘层会用默认字体
          fontPath: this.scrollFontPath(),
          fontSize: this.settingState.fontSize,
          fontWeight: selfDrawnFontWeight(this.projectSetting()),
          fontColor: this.settingState.fontColor,
          lineHeightFp: scrollLineHeightFp(this.projectSetting()),
          indentFp: scrollIndentFp(this.projectSetting()),
          // 段间距系数与滚动层**必须是同一个值**（两档互切时段落疏密不能变）
          gapEm: SCROLL_PARA_GAP_EM,
          bgColor: this.settingState.themeColor,
          bgUri: this.scrollBgUri(),
          sideInsetVp: this.outerMinimal ? OuterStyle.SIDE_INSET_VP : textAreaLeftVp(this.projectSetting(), this.windowWidth, this.calibWidthRatio),
          topInsetVp: this.outerMinimal ? OuterStyle.TOP_INSET_VP : scrollTopInsetVp(),
          bottomInsetVp: this.outerMinimal ? OuterStyle.BOTTOM_INSET_VP : scrollBottomInsetVp(),
          initSpine: this.noAnimInitSpine,
          // ★ 章节内容缓存（2026-10-31）：父页持有，跨组件重挂保留；只有缓存未命中
          //   才让自绘层去调 `getSpineItemContent`（见 ReaderPageNoAnim.loadChapter 注释）。
          chapterCacheGet: (spine: number): ChapterCacheEntry | null => {
            const c = this.chapterCache.get(spine);
            return c === undefined ? null : c;
          },
          chapterCachePut: (spine: number, nodes: string[], isTitle: boolean[]): void => {
            this.chapterCache.set(spine, { nodes: nodes, isTitle: isTitle });
          },
          initNode: this.noAnimInitNode,
          initChar: this.scrollInitChar,
          initSerial: this.noAnimInitSerial,
          seekSpine: this.scrollSeekSpine,
          seekNode: this.scrollSeekNode,
          seekChar: this.scrollSeekChar,
          seekSerial: this.scrollSeekSerial,
          pageDir: this.scrollPageDir,
          pageReq: this.scrollPageReq,
          hlSpine: this.scrollHlSpine,
          hlNode: this.scrollHlNode,
          hlFrom: this.scrollHlFrom,
          hlTo: this.scrollHlTo,
          hlSerial: this.scrollHlSerial,
          fontSerial: this.fontSerial,
          weightOffset: scrollWeightOffset(this.projectSetting()),
          // dock 展开时关掉本层横向手势 —— 否则会抢走 dock 进度滑条
          // 的横向拖动（与本页下拉书签手势 `fingers: 9` 同一套做法，见该处注释）。
          gestureEnabled: !this.isShowSetting,
          // 左右点按互换（2026-11-09 新增）：只影响**触摸分区**的左右回调，滑动方向不变。
          tapSwap: this.tapSwapOn,
          handlerProvider: (): bookParser.BookParserHandler | null => this.BookHandler,
          // 章标题按 spine→目录映射取（修庆余年 747/748 偏移；上下档与无动画档同源）
          chapterTitleProvider: (spine: number): string => this.chapterTitleForSpine(spine),
          spineCountProvider: (): number => {
            const spines: bookParser.SpineItem[] = this.BookHandler?.getSpineList() ?? [];
            return spines.length;
          },
          onPos: (spine: number, node: number, endNode: number, startChar: number, endChar: number): void => {
            this.onSelfDrawnPos(spine, node, endNode, startChar, endChar);
          },
          // ★ 听书状态：正文每行可点 ⇒ 弹「从此处听书」气泡（气泡本体在组件内画）
          listenActive: this.ttsState !== 'stopped',
          onPlayFrom: (spine: number, node: number): void => {
            this.playFromNode(spine, node);
          },
          onTap: (): void => {
            this.isShowSetting = true;
          },
          onTapNext: (): void => {
            // 用户主动翻页 ⇒ 书签锚点失效（之后切档按当前位置走）
            this.anchorValid = false;
            // 右 1/3 点击 = 下一页（组件内部已 `Haptics.tap()`）——
            // 复用"翻一页"同一条请求通道，避免出现第二种翻页入口
            this.scrollPageDir = 1;
            this.scrollPageReq++;
          },
          onTapPrev: (): void => {
            this.anchorValid = false;
            this.scrollPageDir = -1;
            this.scrollPageReq++;
          },
          onReady: (): void => {
            this.onSelfDrawnReady();
          }
        })
          .width('100%')
          .height('100%')
          // 2026-10-31：与 ReaderKit / 上下同一放大系数、同一顶部中点基准
          .scale({ x: READER_ZOOM, y: READER_ZOOM, centerX: '50%', centerY: 0 })
      }

      // ── 正文绝对显示区调试浮层（2026-11-05，设置页开关；几何见 DebugTextAreaOverlay）──
      // 位置：三层正文（ReaderKit / 上下 / 无动画）**之上**、占位与菜单**之下**
      // ⇒ 只给正文打红框，不会把 dock/弹窗也染红。
      if (this.debugTextAreaOn) {
        this.DebugTextAreaOverlay()
      }

      // ── 主题皮肤层（2026-11-06 P1.4，总开关 SET_READER_SKIN_ON 默认关）─────────
      // 与调试浮层同槽位（规范 §5.1 层序 ②③⑤）：留白带/阅读区框/信息窗底板，
      // HitTestMode.None 不挡触摸；关开关 = 零渲染 = 改动前外观（一键回退）。
      if (this.skinOn) {
        this.SkinLayers()
      }

      // ── 转换进度 / 转换失败（2026-10-19，PDF/DOCX 首次打开）──────────────────
      // 为什么要有它：PDF 首次打开要逐页渲染（实测 ≈53ms/页，300 页约 16 秒），
      // 这段时间若只显示「正在排版…」用户会以为卡死；这里给出「n/N 页」的真实进度。
      if (this.prepError.length > 0) {
        Column({ space: 16 }) {
          Text('这本打不开').fontSize(18).fontWeight(700).fontColor($r('app.color.text_primary'))
          Text(this.prepError)
            .fontSize(13).lineHeight(20).textAlign(TextAlign.Center)
            .fontColor($r('app.color.text_secondary')).padding({ left: 32, right: 32 })
          Button('返回书架').fontSize(14).height(40).width(160)
            .backgroundColor($r('app.color.sub_btn_bg')).fontColor($r('app.color.sub_btn_fg'))
            .onClick(() => {
              AppRouter.pop();
            })
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.page_bg'))
      } else if (this.prepText.length > 0) {
        Column({ space: 14 }) {
          LoadingProgress().width(48).height(48).color($r('app.color.text_secondary'))
          Text(this.prepText).fontSize(13).fontColor($r('app.color.text_secondary'))
          Text('首次打开需要为每一页生成页面图，之后秒开')
            .fontSize(11).fontColor($r('app.color.text_tertiary')).margin({ top: 4 })
        }
        .width('100%').height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor($r('app.color.page_bg'))
      }

      // 朗读段落高亮：首选"逐行真实矩形"（由 ArkUI getLayoutMetrics 测得）
      if (this.hlBands.length > 0) {
        ForEach(this.hlBands, (b: Band, i: number) => {
          Column()
            .width(b.w)
            .height(b.h)
            .backgroundColor('rgba(0, 125, 255, 0.16)')
            .border({ width: { bottom: 2 }, color: 'rgba(0, 125, 255, 0.8)' })
            .borderRadius(3)
            .position({ x: b.x, y: b.y })
            .hitTestBehavior(HitTestMode.None)
        }, (b: Band, i: number) => `hb-${i}-${b.y.toFixed(1)}`)
      } else if (this.hlTop >= 0 && this.hlHeight > 0) {
        // 回落：没有测量数据时用模型单块
        Column()
          .width(this.hlWidth)
          .height(this.hlHeight)
          .backgroundColor('rgba(0, 125, 255, 0.16)')
          .border({ width: { bottom: 2 }, color: 'rgba(0, 125, 255, 0.8)' })
          .borderRadius(4)
          .position({ x: this.hlLeft, y: this.hlTop })
          .hitTestBehavior(HitTestMode.None)
      }

      // ── 「正在排版…」占位（2026-10-09）──────────────────────────────────────
      // 为什么需要：格式/结构异常的书 ReaderKit 解析走兜底路径，真机实测 **4.59 秒**
      //   才出第一个 `pageShow`，这期间页面全黑，看起来像卡死/黑屏（用户反馈原话）。
      //   这里给一个明确的"在干活"信号。
      // 为什么延 250ms 才显示：正常书首屏 <250ms，不加延迟的话占位会闪一下更难看。
      // 命中条件：`firstPageReady`（首个 pageShow）为假 **且** 已超过 250ms。
      // ⚠️ 2026-10-20：滚动模式下**也要**显示这个占位。
      //   滚动视图要等 `bookHandlerReady` 才挂载、挂载后还要异步读三章正文，
      //   这段窗口里底下只有 `ReadPageComponent` 的首帧（黑）⇒ 不显示占位就是黑屏。
      //   正文一上屏 `onScrollReady()` 会把 `firstPageReady` 置真，占位随即消失。
      if (!this.firstPageReady && this.showTypesettingHint) {
        Column({ space: 14 }) {
          LoadingProgress()
            .width(48)
            .height(48)
            // ★ 2026-11-02 漏网之鱼：这两处原来读 `NightMode.isDarkSurface()`（**整机/App 级**夜间），
            //   而现在整页 UI 跟的是**阅读器**的 `colorMode` ⇒ 「系统暗 + 阅读器亮」时会闪一块黑屏
            //   （用户最早抱怨的"先黑屏"就是这个观感）。改成与正文同源的**阅读器**配色。
            .color(this.colorMode == 0 ? 'rgba(248,249,250,0.85)' : 'rgba(0,0,0,0.65)')
          Text('正在排版…')
            .fontSize(14)
            .fontColor(this.colorMode == 0 ? 'rgba(248,249,250,0.75)' : 'rgba(0,0,0,0.6)')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        // ★★ 2026-10-09 用户反馈修复：**这一层必须是不透明的** ★★
        //   症状原文：「进入还是先黑屏，然后都出内容了才看到正在排版」。
        //   原因：本层原来**透明** ⇒ 底下 `ReadPageComponent` 的 surface 首帧未上屏时是**黑**的，
        //     直接透上来，于是先看到黑、等 surface 出画才看见「正在排版…」。
        //   ⇒ 铺一个不透明的**阅读底色**（日间=白、夜间=深）把黑顶掉。
        //     用户原话：「把这个黑屏换成白屏，这样也能看到正在排版的字样」。
        //   ★ 2026-11-02：底色改用 `pageBaseColor()`（= 正文底色同一来源，含自定义背景色），
        //     不再读 `NightMode.isDarkSurface()`。
        .backgroundColor(this.pageBaseColor())
        // 不拦截触摸：排版期间用户仍可以点返回
        .hitTestBehavior(HitTestMode.None)
      }

      // 几何标定标尺（HL_CALIB_MODE）：红线=我们认为的每个行位，绿线=我们认为的文本左右边界。
      // 与真实文字对照即可反解 top / 左右留白 / 行高；左上角文字是本次全部输入参数。
      if (this.devMode && this.calibLines.length > 0) {
        Column().width(1).height('100%').backgroundColor('rgba(0,200,0,0.9)')
          .position({ x: this.calibLeft, y: 0 }).hitTestBehavior(HitTestMode.None)
        Column().width(1).height('100%').backgroundColor('rgba(0,200,0,0.9)')
          .position({ x: this.calibLeft + this.calibWidth, y: 0 }).hitTestBehavior(HitTestMode.None)
        ForEach(this.calibLines, (y: number, idx: number) => {
          Column()
            .width(this.calibWidth)
            .height(1)
            .backgroundColor(idx % 5 === 0 ? 'rgba(255,0,0,0.95)' : 'rgba(255,0,0,0.45)')
            .position({ x: this.calibLeft, y: y })
            .hitTestBehavior(HitTestMode.None)
        }, (y: number, idx: number) => `calib-${idx}-${y}`)
        // 段落标号：每个标号画在"我们算出的该段第一行"位置，标号数字 = 真实节点号。
        // 对齐正确时，标号应压在对应段落首行的左侧。
        ForEach(this.calibMarks, (y: number, idx: number) => {
          Text(`${this.calibMarkBase + idx}`)
            .fontSize(11)
            .fontColor('rgba(200,0,200,1)')
            .backgroundColor('rgba(255,255,255,0.7)')
            .position({ x: Math.max(0, this.calibLeft - 26), y: y - 14 })
            .hitTestBehavior(HitTestMode.None)
        }, (y: number, idx: number) => `mark-${idx}-${y}`)
        Text(this.calibLabel)
          .fontSize(9)
          .fontColor('rgba(255,0,0,1)')
          .backgroundColor('rgba(255,255,255,0.75)')
          .padding(2)
          .position({ x: 2, y: 2 })
          .hitTestBehavior(HitTestMode.None)
      }

      // ── 阅读器信息窗（2026-10-07 用户设计）：仅全屏（菜单栏隐藏）且开关开启时显示 ──
      // 右侧：定时实时信息（时间型=秒级倒计时 / 章节型=剩余X章，可并存）+ 防窥眼睛；
      // 本页有书签时，书签图标出现在**定时左侧**（2026-10-07 用户需求）。
      // 左侧：当前**系统时间** `HH:mm:ss`（2026-10-13 新增，用户需求）。
      // 用户拍板：①非全屏不显示（顶栏已有三个图标）；②不可点击（"像和文字一样被渲染
      //   的内容"）⇒ 整层与全部子节点逐个 HitTestMode.None（工程已知坑：None 只穿透
      //   自身，子节点照样吃触摸）。字色随正文（readerSetting.fontColor 与正文同源）。
      // 位置与顶栏图标同一视觉基线（topRectHeight+12，左右各 20）。
      // 2026-11-06 外屏：信息条**整条不显示**（用户拍板：外屏 326×326vp 上它没有存在价值）。
      //   开关值 `infoWinOn` 一个字节都不动 ⇒ 切回内屏原样恢复。
      if (!this.isShowSetting && this.infoWinOn && !this.outerMinimal) {
        // 一行两段：左 = 系统时间，右 = 书签/定时/防窥。
        // ⚠️ 结构保证左对齐：Row 内两段都是 `layoutWeight(1)` 的等分格，
        //   左格内容靠 Start、右格内容靠 End ⇒ 右段外观与改版前（整行 End + 满宽）
        //   **完全一致**，不会因插入左侧元素而整体左移。
        Row() {
          // ── 信息窗「内容带」（2026-11-05 调试新增，用户要求）─────────────────
          // 开「我的-设置 → 听书引擎（进阶）→ 显示正文绝对显示区（调试）」时，
          // 这一整条也盖 80% 透明红覆膜 + 1vp 红边（色值与正文红框同为 `#33FF0000`），
          // 用来肉眼确认**信息窗真正的落位与高度**。
          //
          // 为什么必须再套一层：外层 `Row` 是 `.height('100%')` + Top/Bottom 对齐，
          // 直接给它上色会糊满整屏；这一层只 **hug 内容**（高度 = 图标/文字行高），
          // 宽度 100%（左右各留 `infoWinRowPadding()`，2026-11-07 起与正文绝对显示区严格等宽）
          // ⇒ 得到一条干净的带子。缩进：本层是后加的，内部两段**故意没有重新缩进**，避免无关 diff。
          //
          // ⚠️ 2026-11-07 用户反馈「内容顶部对齐、不居中」：外层 Row 的 Top/Bottom 只是**钉位**
          //   （把整条带钉在 padTop / padBottom 上，与皮肤底板同位），内容在带内的居中由本层负责 ——
          //   高度显式取 `infoWinHeightVp()`（= 皮肤底板同一高度，18vp）+ `VerticalAlign.Center`，
          //   图标/文字在底板带内垂直居中，不再贴上缘。
          //
          // ⚠️ 这只是**调试浮层**：`debugTextAreaOn` 为假时背景是 `Color.Transparent`、
          //   边框宽度 0 ⇒ 与改动前完全一致（零风险）。
          // ⚠️ 信息窗关掉（`infoWinOn=false`）时不渲染，所以也不会有这条覆膜。
          Row() {
          // ── 左段：系统时间 + 电量（2026-10-19：状态栏开启时整段隐藏）────────────
          // ⚠️ 用户拍板：`显示系统状态栏` 开启后，状态栏本身就有时间与电量
          //   ⇒ 这里再显示一遍是重复信息，**只藏左段**，右段（书签/定时/防窥）照旧。
          Row({ space: 4 }) {
            if (!this.readerStatusBarOn) {
              // 时间显示（2026-10-19：受子开关控制，0 = 关 ⇒ 文案为空，整段不渲染）
              if (this.infoClockText.length > 0) {
              // 图标与文字同色同透明度，跟正文一致（与右侧书签/防窥图标同规格）
              // `ReplaceSymbolEffect` + triggerValue：从太阳切到月亮（或反之）时播放形变动效
              SymbolGlyph(this.infoClockIcon())
                .fontSize(INFO_ICON_SIZE)
                .fontColor([this.settingState.fontColor])
                .opacity(0.9)
                .symbolEffect(new ReplaceSymbolEffect(), this.infoClockIsDay ? 1 : 0)
                .hitTestBehavior(HitTestMode.None)
              Text(this.infoClockText)
                .fontSize(INFO_TEXT_SIZE)
                .fontColor(this.settingState.fontColor)
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
            }
            // ── 电量（2026-10-19 新增；三档循环，见「电量显示」子开关）─────────────
            // 2 = 图标 + 百分比；1 = **仅图标**（用户要求"点击依次是 图标+百分比 / 图标 / 关闭"）；
            // 0 = 关闭（整段不渲染）。**充电时图标整体替换成充电图标**（不再叠两个图标）。
            // `infoBatterySoc < 0` = 还没拿到值 ⇒ 整段不渲染（不显示 "0%" 这种假数据）。
            if (this.infoWinBatteryMode > 0 && this.infoBatterySoc >= 0) {
              SymbolGlyph(this.infoBatteryIcon())
                .fontSize(INFO_ICON_SIZE)
                .fontColor([this.settingState.fontColor])
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
              if (this.infoWinBatteryMode >= 2) {
                Text(this.infoBatteryText())
                  .fontSize(INFO_TEXT_SIZE)
                  .fontColor(this.settingState.fontColor)
                  .opacity(0.9)
                  .hitTestBehavior(HitTestMode.None)
              }
            }
            }
          }
          .justifyContent(FlexAlign.Start)
          .layoutWeight(1)
          .hitTestBehavior(HitTestMode.None)

          // ── 右段：书签 / 定时 / 防窥（各自受子开关控制，2026-10-19）──────────
          Row({ space: 8 }) {
            // 书签联动的**实时性来源**：`isBookmarked` 是 @State，翻页时由
            // `pageShow → syncBookmarkState()` 刷新、点顶栏/下拉手势时由 `toggleBookmark()`
            // 立即改写 ⇒ 本行随状态直接重渲染，不存在"要等翻页/其他操作才刷新"的延迟。
            if (this.infoWinBookmarkShow && this.isBookmarked) {
              SymbolGlyph(this.bookmarkIcon())
                .fontSize(INFO_ICON_SIZE)
                .fontColor([this.settingState.fontColor])
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
            }
            // 2026-11-06 外屏：计时项只在**渲染层**过滤 —— 开关 `infoWinTimerShow` 一个字节都不动，
            //   否则切回内屏就丢用户设置（外屏没有听书入口，显示计时也没有可用场景）。
            if (this.infoWinTimerShow && !this.outerMinimal && this.infoTimerText.length > 0) {
              Text(this.infoTimerText)
                .fontSize(INFO_TEXT_SIZE)
                .fontColor(this.settingState.fontColor)
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
            }
            // 会员化（2026-10-07）：防窥为 VIP 特权 ⇒ 非会员不显示该状态图标
            // （信息窗只做"呈现"，不给免费用户展示一个用不了的静默图标）。
            // ⚠️ 2026-10-13 方案 A：防窥是**纯系统能力**（AntiPeep 无网络依赖）⇒
            //   精简模式下保留（否则把一项 VIP 权益藏起来不卖）。开关见
            //   `OfflineMode.showReadingEnhancements()`（改 false 可一键全部隐藏）。
            if (this.infoWinAntiPeepShow && this.vipOn && OfflineMode.showReadingEnhancements()) {
              SymbolGlyph(this.antiPeepIcon())
                .fontSize(INFO_ICON_SIZE)
                .fontColor([this.settingState.fontColor])
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
            }
            // 全书页码（2026-10-31，纯估算方案 A）：放在防窥后面，`当前页 / 全书页数`
            if (this.infoWinPageNoShow && this.bookPageTotal > 0) {
              Text(`${this.bookPageCur} / ${this.bookPageTotal}`)
                .fontSize(INFO_TEXT_SIZE)
                .fontColor(this.settingState.fontColor)
                .opacity(0.9)
                .hitTestBehavior(HitTestMode.None)
            }
          }
          .justifyContent(FlexAlign.End)
          .layoutWeight(1)
          .hitTestBehavior(HitTestMode.None)
          }
          // ↓ 上面那个 Row 是「内容带」：只给调试用，关掉时完全不可见。
          //   2026-11-07：高度 = infoWinHeightVp()（与皮肤底板同一 18vp 带）+ 内容垂直居中。
          .width('100%')
          .height(this.infoWinHeightVp())
          .alignItems(VerticalAlign.Center)
          .backgroundColor(this.debugTextAreaOn ? '#33FF0000' : Color.Transparent)
          .border({ width: this.debugTextAreaOn ? 1 : 0, color: 'rgba(255,0,0,0.85)' })
          .hitTestBehavior(HitTestMode.None)
        }
        // ⚠️ 必须显式撑满高度 + 顶部对齐：Stack 子元素默认垂直居中（2026-10-07 真机实测：
        //   信息窗曾跑到屏幕右侧正中），撑满后内容钉在顶部。
        .alignItems(this.infoWinPos === 0 ? VerticalAlign.Top : VerticalAlign.Bottom)
        .width('100%')
        .height('100%')
        .padding(this.infoWinRowPadding())
        .hitTestBehavior(HitTestMode.None)
      }

      // 朗读迷你条：面板关闭时仍可见/可控（点文本回面板，点按钮暂停/续播）
      // ⚠️ 叠加 `listeningThisBook()`：在听《神墓》时打开《鬼墓》，
      //   《鬼墓》必须是**纯普通阅读模式**，不该出现别人的朗读浮条（用户 2026-10-09 要求）。
      // ⚠️ 2026-10-24 PuraX 外屏：迷你条同样属于「听书模块」⇒ 外屏不渲染（不停播）。
      // ★ 2026-11-06 改：外屏**放开**。外屏没有听书面板（`openListenDialog()` 外屏直接 return），
      //   迷你条是唯一的 ▶/⏸ 入口 —— 用户明确要"合盖后能暂停"。
      if (this.ttsState !== 'stopped' && this.listeningThisBook()) {
        this.TtsMiniBar()
      }

      Column() {
        if (this.isShowSetting) { // 阅读器-上方弹框
          // ── 顶部栏（2026-10-24 PuraX 外屏：**整条取消**）────────────────────
          // 用户原话（逐条对应）：「顶部栏模块」取消。
          // 为什么外屏可以不要它：
          //   · 外屏 326×326vp，这一条（返回 + 章节名 + 防窥 + 书签）要吃掉一整行；
          //   · 退出改由**系统侧滑/返回键** → 落到 `Index` 的极简卡片（用户已拍板）；
          //   · 书签仍有 dock 那一格；章节名仍有「目录」弹窗；
          //   · 防窥是 VIP 入口，外屏不卖这项权益（用户未列入保留项）。
          // ⚠️ 信息窗**不受影响** —— 它是另一层（见下方 `!this.isShowSetting && this.infoWinOn`），
          //    用户明确要求保留「顶部信息窗」。
          // ⚠️ 缩进刻意保持原样（不整体右移），理由同 `Index.ets` 同款：可审阅的最小 diff。
          if (!this.outerMinimal) {
          Column() {
            Row({ space: 8 }) {
              Image($r("app.media.ic_public_return_left"))
                .fillColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
                .width(24)
                .onClick(() => {
                  Haptics.tap();
                  // 入栈/出栈必须成对：本页现在由 NavPathStack 推入（见 Index.appRoutes）
                  AppRouter.pop()                })

              Text(`${this.CatalogList.getData(this.bookData.durChapterIndex ?? 0)?.catalogName ?? ''}`
                .replace(new RegExp('\\s{1,}', 'g'), ' ')
                .replaceAll('=', ''))
                .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')

              // ── 横竖屏切换（2026-10-23 用户设计；2026-10-24 收窄为**仅平板**）──
              // 位置：**防窥左侧**（用户指定）。**仅平板显示**。
              //   · 手机：`EntryAbility` 已锁竖屏，`useManualOrientation` 恒 false。
              //   · 2in1：自由窗口设备，窗口宽高由用户拖拽，**不需要也不应该**旋转锁 ——
              //     官方推荐跟随窗口，编排交给 `applyViewportNow()`。
              // 图标：`sys.symbol.rectangle_portrait_rotate`（SDK `toolchains/id_defined.json`
              //   实证存在）。横屏时点它转竖屏、竖屏时点它转横屏，图标不随状态变
              //   （语义就是"旋转屏幕"，比换图标更直观，也避免用户误以为是两种功能）。
              // 为什么要这个按钮：平板阅读页**锁定了方向**（禁止自动旋转）——
              //   因为 ReaderKit 原生 surface 在自动旋转后不重新分配，会出现挤压/空白；
              //   改由本按钮手动切换，切换时机可控，可主动重建组件。
              // 回退：删掉这个 `if (this.useManualOrientation()) { … }` 整块即可。
              if (this.useManualOrientation()) {
                SymbolGlyph($r('sys.symbol.rectangle_portrait_rotate'))
                  .fontSize(22)
                  .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
                  .margin({ right: 12 })
                  // 热区与防窥/书签同款 44×44（依据见下面防窥眼睛那处注释）
                  .responseRegion({ x: -11, y: -11, width: 44, height: 44 })
                  .onClick(() => {
                    this.toggleReaderOrientation();
                  })
              }

              // ── 媒体入口（v2，2026-11-26 事故后重做）─────────────────────────
              // 为什么一个顶栏图标：ReaderKit 不渲染 `<audio>/<video>`、动图只画首帧，
              //   正文里既没有可点的东西也没有坐标接口（取证见 `MediaIndex` 头注释）
              //   ⇒ 只能给一个章级入口。
              // ★ 只显示**本章有媒体**时（`bookMedia` 由 `scanChapterMedia` 按章填充），
              //   所以"翻到有媒体的那一章，图标才出现"，纯文字章完全看不到 ⇒ 零常驻视觉。
              // 图标 `sys.symbol.play_circle` 已核对 `sysResource.js` 真源（125831173）。
              if (this.bookMedia.length > 0) {
                SymbolGlyph($r('sys.symbol.play_circle'))
                  .fontSize(22)
                  .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
                  .margin({ right: 12 })
                  // 热区与防窥/书签同款 44×44（依据见下方防窥眼睛那处注释）
                  .responseRegion({ x: -11, y: -11, width: 44, height: 44 })
                  .onClick(() => {
                    this.openMediaPanel()
                  })
              }

              // ── 防窥入口（2026-10-07 用户设计）：顶栏依次 防窥/书签 ──────────────
              // 睁眼 = 未开启，闭眼 = 已开启；**点击只切第 2 层（阅读防窥）**——
              // 2026-10-08 用户拍板：第 1 层防截屏/录屏只在设置页手动开，眼睛不碰它。
              // 规格与书签完全同款：SymbolGlyph 22、
              // ReplaceSymbolEffect 形变动效、runJellyClick Q弹缩放。
              // ⚠️ 定时入口已迁入听书面板顶栏（2026-10-07 用户设计：与听书功能同源，
              //   面板=父窗、定时弹窗=子窗），顶栏不再保留闹钟图标。
              // 会员化（2026-10-07）：防窥为 VIP 特权 —— 未开通时图标左侧挂 VIP 金标，
              //   点击弹 VIP 弹窗（门控范式与「更多材质/更多方案」一致）；已开通则正常切换。
              // ⚠️ 2026-10-13 方案 A：VIP 金标 + 眼睛整块在精简模式下**保留**
              //   （防窥是纯系统能力，离线可用；藏了等于这项权益没法卖）。
              if (OfflineMode.showReadingEnhancements()) {
              if (!this.vipOn) {
                Text('VIP')
                  .fontSize(9)
                  .fontWeight(600)
                  .fontColor('#B8860B')
                  .backgroundColor('rgba(255, 215, 0, 0.28)')
                  .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                  .borderRadius(4)
              }
              SymbolGlyph(this.antiPeepIcon())
                .fontSize(22)
                .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
                .symbolEffect(new ReplaceSymbolEffect(), this.antiPeepDlpOn ? 1 : 0)
                .scale({ x: this.antiPeepScale, y: this.antiPeepScale })
                .margin({ right: 12 })
                // ── 点击热区放大到 44×44（2026-10-08 真机日志定位）────────────────
                // 依据：2026-10-08 15:50:33 那次点击**命中链里只有 Stack、没有 SymbolGlyph**
                // （`日志.md:1813/1819`），说明手指落在 22vp 字形本体之外 —— 官方通用属性
                // `responseRegion(value: Array<Rectangle> | Rectangle): T`
                // （SDK `component/common.d.ts:17299-17311`，@since 8）原文：
                // 「Sets one or more touch targets. … The default touch target is the
                //   entire component.」（默认热区 = 组件本体）
                // 现在 22vp 字形 → 四周各外扩 11vp 的 44×44 命中区：左侧吃掉标题方向、
                // 右侧吃掉 12vp 图标间距（与书签字形留 1vp 余量，两者热区不重叠）；
                // 上下各 11vp 刚好落在本行 padding 的 12vp 内。观感完全不变。
                .responseRegion({ x: -11, y: -11, width: 44, height: 44 })
                .onClick(() => {
                  Haptics.tap();
                  // 会员化（2026-10-07）：未开通 ⇒ 一律进 VIP 弹窗（免费用户开不了防窥，
                  //   所以这里也不出「已开启/已关闭」提示）
                  if (!this.vipOn) {
                    this.openVipDialog()
                    return
                  }
                  runJellyClick((v: number) => {
                    this.antiPeepScale = v
                  })
                  this.toggleAntiPeep();
                })
              }

              // ── 书签入口（2026-09-21）──────────────────────────────────────
              // 位置按用户要求：顶部栏**最右侧**（章节名之后）。搜索图标后续加在它左侧。
              // 实心 = 当前页已有书签；点击切换（有则删、无则存）。
              // 存的 `bookText` = **当前页首行前 10 个字符**，取自
              //   `TtsEngine.currentNodeTexts()[pageRange.startNode]`（页首节点文本）。
              SymbolGlyph(this.bookmarkIcon())
                .fontSize(22)
                .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
                // 符号形变动效（2026-09-21）。SDK 原文（`…\ets\component\symbolglyph.d.ts`）：
                //   `symbolEffect(symbolEffect: SymbolEffect, triggerValue?: number)`（`:777`，`@since 12`）
                //   `@param { number } [triggerValue] - Value that, when changed, initiates the
                //    animation of the SymbolGlyph component.`
                //   `ReplaceEffectType.SEQUENTIAL` 原文：「The current symbol disappears before a
                //    new symbol appears. This is the default symbol replacement effect type.」
                // ⚠️ 为什么不用 `isActive`：官方对 isActive 的说明是「**true**: playing.
                //    **false**: not playing. Default value: **false**」——不传就永远不播。
                //    所以这里走 triggerValue 重载，并直接绑一个**由状态派生**的数字：
                //    收藏状态一变这个数就变，动效自然触发，且不需要额外状态。
                .symbolEffect(new ReplaceSymbolEffect(), this.isBookmarked ? 1 : 0)
                .scale({ x: this.bookmarkScale, y: this.bookmarkScale })
                // 热区同上（44×44，依据与取值见防窥眼睛那处注释）：书签是本行最后一个图标，
                // 右侧本来还有 20vp 行内边距全是死区 ⇒ 同样是"看着点到了却没反应"的高发点。
                .responseRegion({ x: -11, y: -11, width: 44, height: 44 })
                .onClick(() => {
                  Haptics.tap();
                  runJellyClick((v: number) => {
                    this.bookmarkScale = v
                  })
                  this.toggleBookmark();
                })

              // 顶栏「刷新 / 下载 / 更多」三个按钮已于 2026-09-21 删除。
              // 原因（三重）：① 整块本来就是 `/* */` 注释掉的**死代码**；
              //   ② 即使去掉注释，`refresh` 与 `more` 的 `onClick` 也是**空函数体**；
              //   ③ 它们下游的 `DownloadDialog()` / `DownloadSettingDialog` 是**假下载**
              //      （Checkbox 无绑定、「取消」无 onClick、「确定」只弹 1 秒 toast），
              //      且全工程 grep `downloadFile|DownloadTask|@ohos.request.download` 零命中。
            }
            .padding({
              top: 12,
              left: 20,
              right: 20,
              bottom: 12
            })
            .width("100%")

            // `NetworkInput()` 输入框已于 2026-09-21 删除（原本就是整块注释掉的死代码）。

            // ★ 原这里有一条 `Divider()`（2026-09-22 用户反馈「顶栏的**底边有个黑条**」）。
            //   顶栏改成**有边界的悬浮胶囊**之后，这条默认色实心分隔线就多余了 ——
            //   胶囊自己的圆角边界已经足够表达分隔，这条线反而成了"黑条"。
            //   （与底栏同样的处理：底栏那条 Divider 也已移除，见下方注释。）
          }
          .padding({ top: this.topRectHeight == 0 ? 40 : 0 })
          // 顶栏改「悬浮胶囊」（2026-09-22 用户选 A）。
          //   · 宽度 80% + 四圆角 16 ⇒ 居中悬浮，两侧露出阅读内容
          //   · clip(true) 必须，否则子内容溢出圆角
          //
          // ⚠️ 2026-09-22 修正：上一版我把这里写成
          //   `.attributeModifier(new MaterialColumnModifier(Color.Transparent, true))`
          //   ⇒ 顶栏变成**完全透明**，用户反馈「太透明了，完全不对」。
          //   原因：该修饰器在材质分支里**什么都不做**（它设计给"弹窗内容层"，
          //   指望调用方的 `CustomDialogControllerOptions.systemMaterial` 提供材质）。
          //   阅读页顶栏**不是弹窗**，没有那一层 ⇒ 结果纯透明。
          //
          // ⚠️ 更根本：官方「开启沉浸光感」原文
          //   「沉浸光感开启后，除了弹窗类组件或方法、Slider、Toggle，其他组件
          //    **仅在以下区域中生效**：Navigation/NavDestination **标题栏**，
          //    或横向 Tabs 中 barPosition 为 BarPosition.End 的底部 TabBar 中。」
          //   ⇒ 阅读页这条件自绘顶栏**不在生效范围**（真机日志会打
          //     `Material inactive: out of scope. Use component in navigation title bar or Tabbar.`）
          //   ⇒ 这里**拿不到**真材质，只能用**半透明底色**模拟悬浮胶囊观感：
          //     既有明确边界、又能透出下方正文。
          .width('90%')
          .borderRadius(16)
          .clip(true)
          .backgroundColor(this.colorMode == 0
            ? 'rgba(31, 31, 31, 0.86)'
            : 'rgba(250, 250, 250, 0.90)')
          .margin({ top: this.topRectHeight == 0 ? 24 : 8 })
          // ── 菜单栏出入场：弹簧曲线（2026-09-23 用户拍板「弹簧为主」）──────────────
          // 原来是写死的 `{ duration: 500 }`；现在统一从 `UiMotion` 取（一处改全局生效）：
          //   `TransitionEffect.move` = **位移（transform）**，符合官方《动画帧率优化》原文
          //   「使用**图形变换属性**变化组件，而**不是直接修改布局属性**…降低丢帧率」。
          // 回退：`UiMotion.MOTION_ENABLED = false` ⇒ 参数变 `{ duration: 0 }`（无动画）。
          .transition(TransitionEffect.move(TransitionEdge.TOP).animation(UiMotion.transitionParam()))
          }

          Blank(1).onClick(() => {
            Haptics.tap();
            // ── PDF 双击放大：**第二下点击落在这里**（2026-10-19 实测修正）──────────
            // 真机现象：双击放大"失效"。原因是第一下点击已经弹出 dock ⇒ 屏幕被这块 `Blank`
            // 盖住接收点击，第二下落到这里（关 dock），而不会回到 content Stack 的 onClick。
            // ⇒ 两处 onClick（开 dock / 关 dock）都必须做"两次点击配成双击"的判定。
  // 2026-11-03（R3 收尾）：Blank 单击里的双击放大判定 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。
            this.isShowSetting = false
            // ★ 2026-09-23 用户反馈修复：「设置页点开之后，点击阅读器主屏幕，消失，再点主屏幕
            //   **还是设置页**，这个逻辑不对」。原因：关闭菜单时只置了 `isShowSetting`，
            //   设置面板的展开态 `isShowContentSetting` 一直留着 ⇒ 再打开菜单时它还是展开的。
            //   ⇒ 关菜单的同时把设置面板也收起（要看得重新点「设置」）。
            // ⚠️ 2026-09-23 二次修改：设置面板现在是 `@CustomDialog`（`settingDialog`）
            //   ⇒ 光置 false 不够，**必须同时 close()**，否则菜单关了弹窗还浮在上面。
            if (this.isShowContentSetting) {
              this.isShowContentSetting = false
              this.settingDialog?.close()
            }
          })

          // ── 阅读器-下方「进度胶囊」（2026-10-24 PuraX 外屏：**整块取消**）──────────
          // 用户原话：「上一章下一章进度条这个模块」取消。
          // 为什么外屏可以不要它：翻页靠点按/滑动正文，跳章仍有「目录」弹窗 ⇒ 这一条是纯冗余，
          // 而它要吃掉外屏 326×326vp 里整整一行高度（滑条 + 两个文字按钮）。
          // ⚠️ 缩进刻意保持原样（不整体右移），理由同 `Index.ets` 同款：可审阅的最小 diff。
          if (!this.outerMinimal) {
          // 阅读器-下方弹框
          Column({ space: 20 }) {
            // 原来这里有一条 `Divider()` 横贯整条底栏。2026-09-21 底栏改成**悬浮胶囊**后，
            // 这条默认色的实心分隔线显得很突兀 —— 真机截图反馈「听书点开后有个黑色线条」
            // （面板打开时底栏露出来，这条线就特别明显）。
            // 胶囊自己的圆角边界已经足够表达分隔，故移除。

            // 底栏「换源 / 净化」两个按钮已于 2026-09-21 删除。它们整块是 `/* */` 注释掉的
            // **死代码**，而 `sourceView()` / `purificationView()` 两个 builder 的**唯一调用点**
            // 就在这段注释里（删掉后它们也不可达，已一并移除）。
            // 顺带说明为什么不该恢复「换源」：`sourceView.ets` 里「共搜索到24个书源」与
            // 6 张卡片的书名/评分/最新章节全是写死的；「净化」连数据层都不存在
            // （全工程无净化规则表/DAO）。

            Row({ space: 16 }) {
              Text("上一章")
                .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
                .onClick(() => {
                  Haptics.tap();
                  if (this.bookData.durChapterIndex > 0) {
                    this.bookData.durChapterIndex--
                    this.jumpToCatalogItem(this.CatalogList.getData(this.bookData.durChapterIndex))
                  }
                })

              // ── 整书进度滑条（2026-10-25 重做：章节索引 → 整书百分比）────────────
              // 旧实现是 `value: durChapterIndex / min:0 / max: totalCount-1 / step:1`，
              // 只在 `SliderChangeMode.End` 跳章 ⇒ 拖动时正文纹丝不动，松手也只到**章首**。
              // 现在改成"整书百分比 0..100，0.1% 一格"：
              //   · 拖动中：**只更新气泡文字**（纯 ArkUI 状态，零引擎调用）⇒ 天然跟手、不卡；
              //   · 抬手：`commitProgressSeek()` 一次跳到"该百分比对应的章 + 章内段落"。
              // 为什么拖动中不跳：一次 `startPlay` 要让原生引擎重排整章，快速滑动时必然堆帧、
              //   闪、卡（用户 2026-10-25 拍板「松手才跳」，与微信读书/掌阅同形态）。
              Stack({ alignContent: Alignment.Start }) {
                Slider({
                  // ⚠️ `$$` 双向绑定（官方示例7 / FAQ faqs-arkui-588 的标准写法）：
                  //   拖动中框架自己把值同步进 `progressUnit`，程序改 `progressUnit` 也会
                  //   反映到 Slider。**不要**改回 `this.progressUnit`，也不要手写回写 ——
                  //   见 `progressUnit` 的注释（两种写法都会让 thumb 在拖动中被拽回去）。
                  value: $$this.progressUnit,
                  // ⚠️ 0..1000 是**常量**区间 ⇒ 不再有旧实现那种 "目录未加载 ⇒ max=-1 < min=0"
                  //   的非法配置（那曾导致单章节书拖动崩溃，见 git 历史 2026-09-26 jscrash）。
                  min: 0,
                  max: PROGRESS_UNIT_MAX,
                  // 整数步进（1 单位 = 0.1%）。官方文档：`step` 取值范围 [0.01, max-min]，
                  // 浮点 step 会引入 35.70000076293945 这类残差（FAQ `faqs-arkui-1280`
                  // 《解决Slider精度问题》）⇒ 这里用整数单位，彻底绕开浮点。
                  step: 1,
                  style: SliderStyle.InSet
                })
                  .selectedColor(this.sliderSelectedColor())
                  .blockSize({ width: 30, height: 30 })
                  // 沉浸光感（2026-09-23 二次定案，滑条用 `sliderMaterial()`）。
                  // 官方《沉浸式系统材质视效》原文：「沉浸式系统材质支持设置**交互形变**和
                  // **点光源**效果…点光源…手指触摸组件时会产生**流光跟随**效果」；
                  // 「沉浸式系统材质**默认自带阴影效果（applyShadow 为 true）**，优先于 shadow 通用属性」。
                  // ⇒ 原来 `controlMaterial()` 开了 `interactive:true`（弹性形变）+ 默认阴影 true
                  //   = 拖动时形变 + 一团暗影（用户说的"裤子反穿"）；现在三项显式写死：
                  //   `applyShadow:false` + `interactive:false` + `lightEffect:{}`（只留流光）。
                  // 另注：材质的"底/框"去不掉（官方：材质**接管组件的背景、边框、阴影**）。
                  // ⚠️ 2026-10-23 向下兼容鸿蒙6（API 20）：**不要用 `.systemMaterial(...)`**。
                  //   `systemMaterial(material: SystemUiMaterial | undefined)` 是 **API 26.0.0**
                  //   才有（SDK `…\openharmony\ets\component\common.d.ts:22642` `@since 26.0.0`），
                  //   声明式语法编译成裸调用 `Slider.systemMaterial(...)`
                  //   ⇒ 鸿蒙6 上 `undefined is not callable` ⇒ 阅读页闪退。
                  //   ⚠️ 传 `undefined` 也救不了：`sliderMaterial()` 关闭时返回 undefined，
                  //      但方法调用本身仍然发生 ⇒ 必须整条搬进 modifier 回调。
                  //   ✅ 本次改造**没有换掉 Slider**（也没自绘轨道）就是为了保住这条降级链：
                  //      `sliderMaterialModifier()` 在 API<26 上自动挂空实现（`NoopSliderModifier`），
                  //      与书架 dock 的 `floatingTabBarAvailable()` 是同一套运行时门控。
                  .attributeModifier(ImmersiveMaterialUtil.sliderMaterialModifier())
                  // ★ 材质那层"底"是滑条自己的框画的 ⇒ 做成圆角胶囊 + 左右内缩，
                  //   让它看起来就是"轨道本身"（见 sliderMaterial() 的注释）
                  .borderRadius(20)
                  .padding({ left: 8, right: 8 })
                  .width('100%')
                  // 关系统气泡：官方 FAQ `faqs-arkui-1198` 场景二明确「滑动中气泡内容实时更新」
                  // 需自己实现（`showTips(false)` + 自绘 Text），本工程 RGB 滑条已是同款做法。
                  .showTips(false)
                  // 量轨道宽度给气泡定位（`Area.width` 单位 vp，见 `common.d.ts` `onAreaChange`）
                  .onAreaChange((oldArea: Area, newArea: Area) => {
                    this.progressTrackW = Number(newArea.width)
                  })
                  .onChange((value: number, mode: SliderChangeMode) => {
                    this.onProgressSliderChange(value, mode)
                  })

                // 气泡：显示"37.4% + 第 N/M 章 · 章节名"。纯 Text，不涉及任何 API26 组件。
                // ⚠️ 2026-10-25 真机教训：**不要用 `if (show)` 控制显隐**。
                //   拖动开始那一刻插入/移除子节点 = 结构变化，会让正在进行的 Slider 手势
                //   重建（表现为"拖不动"）。改成"常驻 + `opacity` 控制"，全程只是属性变化。
                Column({ space: 2 }) {
                  Text(formatProgressPercent(this.progressUnit / PROGRESS_UNIT_PER_PCT))
                    .fontSize(13)
                    .fontWeight(600)
                    .fontColor('#FFFFFF')
                  Text(this.progressTipTitle())
                    .fontSize(10)
                    .fontColor('rgba(255,255,255,0.86)')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .width(PROGRESS_TIP_W)
                .alignItems(HorizontalAlign.Center)
                .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                .backgroundColor('rgba(0, 0, 0, 0.78)')
                .borderRadius(8)
                .position({ x: progressTipX(this.progressTrackW, this.progressUnit), y: -54 })
                .opacity(this.progressTipShow ? 1 : 0)
                .animation({ duration: 120, curve: Curve.EaseOut })
                // 气泡只负责显示，绝不能吃掉落手指（否则滑条拖不动）
                .hitTestBehavior(HitTestMode.None)
              }
              .layoutWeight(1)

              Text("下一章")
                .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
                .onClick(() => {
                  Haptics.tap();
                  if (this.bookData.durChapterIndex < this.CatalogList.totalCount() - 1) {
                    this.bookData.durChapterIndex++
                    this.jumpToCatalogItem(this.CatalogList.getData(this.bookData.durChapterIndex))
                  }
                })
            }
            .padding({
              // ⚠️ 2026-09-23 修正：原来这里是 `bottom: '10%'` —— 那是给"下面还有四图标
              //   Grid"留的间距。四图标搬去真 Tabs 之后，这个百分比内边距就把整行
              //   **顶到了胶囊最上面**（用户反馈「内容向上对齐」）⇒ 改成上下对称的固定内边距。
              left: 24, right: 24, top: 12, bottom: 12
            })
            .width("100%")

          }
          // ── 这块自绘胶囊现在**只剩「进度行」**（四图标已搬去下面的真 Tabs；
          //    「设置内容」2026-09-23 已搬进 `@CustomDialog`，见 `settingDialog`）──────────
          // ⚠️ 它**仍然拿不到真材质**：官方 FAQ 原文「位于 Navigation **内容区**中的 **Column**
          //   组件…**不生效**沉浸光感效果」（日志 `Material inactive: out of scope.`）
          //   ⇒ 只能继续用官方 FAQ `faqs-arkui-1101` 场景四的「重叠 + 毛玻璃」模拟：
          //     半透明底色 + `backgroundBlurStyle` + 圆角 + 轻投影 + 四周留白。
          //   ⇒ 拿不到真材质（做成 @CustomDialog 的话，遮罩会盖住顶栏的返回/定时/书签
          //     ⇒ 不能套目录那套）。用户 2026-09-23 选 A：**用通用属性调到最像**。
          // ★ 2026-09-23「向材质面板看齐」（用户选 A：用通用属性模拟到最像）──────────
          // 取色依据 —— 用户真机截图（1320×2848）实测像素：
          //   · 目录弹窗（**真材质**）内部空白区 = R235 ~ R241
          //   · 旧自绘胶囊（改动前）= **R198 ~ R199** ⇒ 明显偏灰偏暗，这就是"效果不统一"
          //   · 阅读页底色 ≈ R249
          // ⇒ 材质面板 ≈ 底色上盖一层**接近不透明**的浅色 + 强模糊：
          //   本次把底色 alpha 0.72 → **0.92**、模糊档 ULTRA_THIN → **ULTRA_THICK**，
          //   渲染结果从 R198 抬到 ≈R240，与材质面板同档。
          //   官方依据（FAQ「组件不在沉浸光感生效范围」）给的替代方案正是这条：
          //   「若无法满足生效范围要求，可改用 backgroundColor 等通用属性替代材质效果。」
          //   `BlurStyle` 枚举取值见 `component/common.d.ts:6614-6755`
          //   （`COMPONENT_ULTRA_THIN = 8` … `COMPONENT_ULTRA_THICK = 12`，@since 11）。
          .backgroundColor(this.colorMode == 0 ? 'rgba(28, 28, 30, 0.92)' : 'rgba(248, 249, 250, 0.92)')
          // ⚠️⚠️ 2026-11-02 漏网之鱼（用户真机：「上下章节进度条依旧材质不对变黑」）⚠️⚠️
          //   模糊材质的**蒙版颜色**默认跟**整机**深浅色走 —— SDK 原文
          //   （`component/common.d.ts`）：
          //     `backgroundBlurStyle(value: BlurStyle, options?: BackgroundBlurStyleOptions)`
          //     「…封装了不同的模糊半径、**蒙版颜色**、蒙版透明度、饱和度、亮度。」
          //     `BackgroundBlurStyleOptions.colorMode?: ThemeColorMode;`
          //     「Color mode used for the foreground blur. **Default value: ThemeColorMode.SYSTEM**」
          //     `ThemeColorMode.SYSTEM = 0`「System color mode.」
          //   ⇒ 不写 options 时，「系统暗 + 阅读器亮」下这层蒙版就是**暗的**，
          //     压在上面那行 `backgroundColor` 上 ⇒ 整条进度胶囊发黑（用户看到的"变黑"）。
          //   ⇒ 显式把 colorMode 绑到**阅读器**档位（与顶栏/dock 同一原则：不跟整机）。
          .backgroundBlurStyle(BlurStyle.COMPONENT_ULTRA_THICK, {
            colorMode: this.colorMode == 0 ? ThemeColorMode.DARK : ThemeColorMode.LIGHT
          })
          .borderRadius(24)
          .margin({ left: 12, right: 12, bottom: 10 })
          // 轻投影（`shadow` 是通用属性）。刻意比材质自带阴影淡很多 ——
          // 用户反馈过底部阴影太重，见 `ImmersiveMaterialUtil.tabBarMaterial()` 里的 applyShadow:false。
          .shadow({ radius: 18, color: 'rgba(0, 0, 0, 0.10)', offsetX: 0, offsetY: 4 })
          // 出入场统一走 UiMotion 弹簧令牌（原 `{ duration: 500 }`）
          .transition(TransitionEffect.move(TransitionEdge.BOTTOM).animation(UiMotion.transitionParam()))
          }
          // ── 底部 dock：**顶栏同款自绘胶囊**（2026-11-02 定案）──────────────────
          // 【历史】曾经为了拿沉浸光感材质，这里换过「真 Tabs」→「HdsTabs」两版。
          //   两版都被真机否掉：材质的 bar 底色与 `gradientMask` 蒙层**跟随全局主题**
          //   （官方默认蒙层 浅 `#CCF1F3F5` / 深 `#99000000`，且「蒙层高度不可设置为 0」）
          //   ⇒ 「系统暗 + 阅读器亮」以及一镜到底转场时必然被带成暗色。
          // 【现在】完全照抄**顶栏**（唯一从来不被污染的控件）：纯 ArkUI 节点 + 显式颜色，
          //   不读 `NightMode.isDarkSurface()`、不用任何系统材质。实现与逐项依据见
          //   `readerDockBar()` 的注释（圆角/留白/颜色值都在那里）。
          //
          // 【5 个页签 = 5 个动作，2026-10-13 由 4 个拆分而来】
          //   动作：0=目录 1=书签 2=听书 3=日夜 4=设置
          //   ⚠️ 动作 id 与页签位置**一一对应**（pos === action），下面 `ReaderBarItem(action, pos)`
          //      两套编号现在数值相同，但语义仍不同 —— 别合并成一个参数。
          //   ⚠️ 动作由每个图标自己的 `onClick` 派发，**不要**改成 Tabs 的 `onTabBarClick`
          //      （真机实测：一次点击派发多次且第一个 index 恒为 0 ⇒ 点听书/设置都弹目录）。
          this.readerDockBar()
        }
      }.width("100%").height("100%").enabled(this.isShowSetting)
      // ★ 2026-11-01 层级实验：把整块菜单/dock 提到 ReaderKit 的 XComponent 之上，
      //   避免 surface 与材质/底板重叠（官方材质采不到 surface 内容）。
      .zIndex(9)
      .padding({
        // ⚠️ 2026-10-19：改用 `readerTopInset()` —— 显示系统状态栏时状态栏是可见的，
        //    沉浸期 `topRectHeight` 被冻结成 0，顶部菜单会压到状态栏下面。
        top: this.readerTopInset(),
      })
      }
      .width('100%')
      .height('100%')
      // 下拉跟手位移（只动 transform，符合工程既有的《动画帧率优化》口径）
      // 2026-10-20：滚动模式跟横轴（右滑存取书签），分页模式跟纵轴（下拉）
      .translate({ x: this.bmPullX, y: this.bmPullY })
      .onClick(() => {
        // ── 左右点按互换（2026-11-09 新增）：开关打开且处于分页两档时，**全部点击**都归
        //    下面那个 priorityGesture 统一处理（含"中间弹 dock"）⇒ 这里必须让位，
        //    否则点左右两区会同时"翻页 + 弹 dock"。开关关时本分支不成立，行为与改造前逐字节一致。
        if (this.tapSwapTakeover()) {
          return
        }
        Haptics.tap();
        // ── PDF 双击放大（2026-10-19 修卡顿后挪到这里）────────────────────────
        // 官方建议（`faqs-arkui-1274`）：「先判定单击事件，跳转之后再判定是否双击」。
        // 所以这里**先立即执行单击动作**（弹 dock + 震动，零延迟），再用时间戳判第二次点击；
        // 命中双击就把刚才那次"弹 dock"撤掉、直接进 150%，全程没有任何手势识别器在等第二次点击。
  // 2026-11-03（R3 收尾）：content 单击里的双击放大判定 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。
        // 点击拉起菜单栏功能
        this.isShowSetting = true
      })
      // ── 左右点按互换（2026-11-09 新增）────────────────────────────────────
      // 为什么是**父级 priorityGesture(TapGesture)**：ReaderKit 的点按翻页在组件内部，
      // 默认法则「父子都绑同类手势时子组件优先」（官方《多层级手势事件》）⇒ 普通 onClick
      // 只有中间区能收到；换成父级 priorityGesture 后，官方原文保证：
      // 「当父组件以 priorityGesture 的形式绑定手势时，父组件所绑定的手势优先级高于子组件…
      //   子组件的点击手势不会触发」——这才有机会把方向换成我们指定的。
      // `distanceThreshold: 5` 取平台默认值（同 bmPull 的 `BM_PULL_DISTANCE` 依据）：
      // 手指移动超过 5vp 即判**不是点击** ⇒ 横滑/仿真的拖拽翻页仍原样交给 ReaderKit。
      // `fingers: 9` = 开关关闭时永不识别（工程既有"关手势"做法），不影响任何现有交互。
      .priorityGesture(
        TapGesture({ count: 1, fingers: this.tapSwapFingers(), distanceThreshold: 5 })
          .onAction((e: GestureEvent): void => {
            this.onReaderKitTapZone(e)
          })
      )
      // 事件独占第二道闸（与 bmPull 同款组合）：官方原文「设置了独占控制的组件上的事件如果
      // 首先响应，则本次交互只允许此组件上设置的事件响应，窗口内其他组件上的事件不会响应」
      // —— 本项目实测过"单靠 priorityGesture 不够"（下拉 pan 14 次里仍有 1 次被引擎抢到），
      // 所以点击接管时再叠一道，保证引擎内置点击不会同帧也响应。开关关 = false = 默认值。
      // ⚠️⚠️ 2026-11-11 真机 A/B 实测（M80 / 仿真）：把本闸接在**外层内容 Stack** 上时，
      //   「按住 → 拖动 → 抬手」的仿真拖拽翻页被整段吃掉（同一手势：开关关 = 正常翻页，
      //   开关开 = 既不翻页也没有 `tapSwap: flipPage` 日志）——独占一旦生效，本次交互内
      //   引擎内部的 pan 也不响应。⇒ 默认**关**（`TAP_SWAP_MONOPOLIZE=false`），
      //   只保留 priorityGesture 一道；需要复测时改这一个常量即可。
      .monopolizeEvents(TAP_SWAP_MONOPOLIZE && this.tapSwapTakeover())

      // 下拉覆盖层（垫层 + 全局变暗 + 提示），见 `BookmarkPullHint()`
      this.BookmarkPullHint()

      // ── 媒体常驻图标（v2，2026-11-26 用户要求）────────────────────────────
      // 用户原话：「在全屏阅读下，整个页面没有其他按钮，但是如果是唤出了上边栏，
      //   这个时候全屏的常驻图标需要隐藏，因为会与上边栏里面的资源图标重复」
      // ⇒ 两个入口、**互斥显示**：
      //   · 全屏阅读（工具栏收起）⇒ 右下角常驻圆钮（本段）
      //   · 唤出上边栏（`isShowSetting`）⇒ 顶栏那个图标（见 `ReaderHeaderBar` 一带），本段隐藏
      //
      // 为什么锚在**右下角**：
      //   · 拇指自然落点，单手可达（左上/右上要倒手）；
      //   · 右下角通常是正文末行的右侧留白区，压字概率最低；
      //   · 横竖屏切换时"右下"的相对语义不变，不需要按方向重算坐标。
      //
      // 让位：`bottomRectHeight` 是导航条/手势条高度（本页既有口径，见 `barBottomMargin` 一带），
      //   加 `MEDIA_FAB_BOTTOM_GAP` 保证不被手势条压住；右侧 `MEDIA_FAB_SIDE_GAP` 同理。
      //
      // 回退：`MEDIA_FAB_ENABLED` 置 false（或删掉本段 if）⇒ 回到"只有顶栏入口"的行为。
      if (MEDIA_FAB_ENABLED && this.bookMedia.length > 0 && !this.isShowSetting
        && !this.showMediaPanel && !this.showMediaViewer) {
        Stack() {
          SymbolGlyph($r('sys.symbol.play_circle'))
            .fontSize(24)
            .fontColor(['#FFFFFF'])
        }
        .width(MEDIA_FAB_SIZE_VP)
        .height(MEDIA_FAB_SIZE_VP)
        .borderRadius(MEDIA_FAB_SIZE_VP / 2)
        // 半透明深底：正文有深浅两种主题，纯图标在浅底上会看不见
        .backgroundColor('#66000000')
        .position({
          right: MEDIA_FAB_SIDE_GAP,
          bottom: this.bottomRectHeight + MEDIA_FAB_BOTTOM_GAP
        })
        .onClick(() => {
          this.openMediaPanel()
        })
      }

      // ── 媒体体系 v1（2026-11-25）：全览面板 + 播放器 ────────────────────────
      // 放在本 Stack 的最上层：面板/播放器必须能点（不能设 HitTestMode.None），
      // 且**不进 ReaderKit 的排版与坐标系**（正文里贴播放器做不到，取证见 `MediaIndex`）。
      // 回退：删掉这两段 if（或把两个 @State 恒置 false）⇒ 回到改造前，零残留。
      if (this.showMediaPanel) {
        Stack({ alignContent: Alignment.Bottom }) {
          // 遮罩：点空白处关闭（声明在面板之前 ⇒ z 序在下面，不挡面板自身的点击）
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor('rgba(0,0,0,0.35)')
            .onClick(() => {
              this.showMediaPanel = false
            })
          ReaderMediaPanel({
            chapters: this.bookMedia,
            // 当前章：用与"恢复进度"同源的那个字段（`localBookDurChapterPos.resourceIndex`，
            // 见本文件其它恢复链路），面板只拿它做高亮，不参与任何定位/写库。
            currentSpine: this.liveSpine,
            onClose: (): void => {
              this.showMediaPanel = false
            },
            onPlay: (it: MediaItem): void => {
              this.openMedia(it)
            }
          })
        }
        .width('100%')
        .height('100%')
      }

      if (this.showMediaViewer) {
        ReaderMediaViewer({
          kind: this.mediaViewerKind,
          label: this.mediaViewerLabel,
          uri: this.mediaViewerUri,
          filePath: this.mediaViewerPath,
          // 顶部让位状态栏（用户要求「往下一点，别压状态栏」）。
          // 复用本页**唯一**的顶部安全区口径 `readerTopInset()`（沉浸态冻结值的完整说明见
          // `PdfViewerPage.ets:568-581`），不要在播放器内部自己读 AppStorage。
          topInset: this.readerTopInset(),
          // 同页素材切换（2026-11-26 用户要求）：当前章 items 的总数与下标（1 基显示）
          totalInChapter: this.bookMedia.length > 0 ? this.bookMedia[0].items.length : 0,
          indexInChapter: this.mediaViewerIndex + 1,
          onSwitch: (delta: number): void => {
            this.switchMedia(delta)
          },
          onClose: (): void => {
            this.closeMediaViewer()
          }
        })
          .width('100%')
          .height('100%')
      }
    }
    .width('100%')
    .height('100%')
    // 事件独占（2026-10-07）：官方原文（documentId
    // `…/触摸交互控制/事件独占控制/ts-universal-attributes-monopolize-events`）
    // 「设置了独占控制的组件上的事件**如果首先响应**，则本次交互只允许此组件上设置的
    //   事件响应，窗口内其他组件上的事件不会响应」⇒ 本页下拉手势一响应，本次交互内
    //   其他组件（含 ReaderKit 的翻页手势）都不再响应；轻点不会触发我们的 pan ⇒
    //   轻点翻页/拉菜单照旧。与上面的 priorityGesture 是两道闸（实测单靠本闸不够：
    //   日志里 ReaderKit 的 pan 仍被接受过）。
    .monopolizeEvents(true)
    // 居中下拉手势（2026-10-07 三轮定案：**priorityGesture**）：
    // 真机日志（`日志.md` 2026-10-08 13:40:07~25）实证 —— 每次下拉都有**两个** pan 识别器被接受
    // （`PAN RACC, T: Stack` 成对出现，间隔 ~12ms），ReaderKit 自己的那个先被接受：
    //   · 07.237 `AnimationPageAnim onActionStart` + `flip_PageAnim …targetPage` +
    //     `StatusManager setPageStatus 5` + OpenGL `Set start pos` ⇒ **卷曲立刻开始**；
    //   · 07.250 才是我的 `BMPULL armed`；
    //   · 松手 08.340 `…tViewModifier onActionEnd {"offsetX":0,"offsetY":221.26,…,"angle":0,
    //     "speed":0}` ⇒ 它是 **PanGesture**（`gesture.d.ts:1060/1072`：offsetX/offsetY
    //     "Used in **PanGesture** scenarios"；angle/speed 全 0 ⇒ 不是 Swipe）；
    //   · 14 次下拉里 `flipOk` 13 次 false、**1 次 true** ⇒ 偶尔真翻页（用户报的现象）。
    // 官方口径（documentId `…/添加交互响应/添加手势响应/绑定手势方法/arkts-gesture-events-binding`）
    // 原文：「当父组件使用 priorityGesture 绑定与子组件**同类型**的手势时，**父组件优先识别**
    // 通过 priorityGesture 绑定的手势」——两边都是 PanGesture ⇒ 改成 priorityGesture 后
    // 本页下拉先被识别，ReaderKit 的 pan 在本次交互内不再被接受（卷曲不会起手）。
    // 方向仍是 `PanDirection.Down`：横向滑动时我们的 pan 达不到方向条件即失败，
    // ReaderKit 的 pan 随即接管 ⇒ 左右翻页不受影响（代价：横滑判定晚 `BM_PULL_DISTANCE`）。
    .priorityGesture(
      // ⚠️ 2026-10-19（用户实测："缩放模式下只有上划可用，下划失效"）：
      // 光在 `bmPullStart` 里 return 不够 —— `priorityGesture` **优先识别**，即使回调什么都不做，
      // 它照样把"向下拖"从这个手势层手里拿走 ⇒ 下划永远到不了平移逻辑。
      // 这里放大态把指头数改成 9（单指/双指都触发不了）⇒ 等价于"放大态关闭下拉书签"；
      // 100% 时仍是 `fingers: 1`，下拉书签行为完全不变。
      PanGesture({
        // ⚠️⚠️ 2026-10-25 修「进度滑条向右拖不动」的**根因**（真机 + 日志实证）：
        //   本手势是**整页**的 `priorityGesture`（同类型手势**父级优先识别**），
        //   而滚动模式下它的方向被扭成了 `PanDirection.Right`（见下面 direction 的注释）
        //   ⇒ **全页任何"向右"的横滑都被它先抢走**，再加上根容器的 `monopolizeEvents(true)`
        //   （官方：「一旦首先响应，本次交互内其他组件的事件不会响应」）
        //   ⇒ dock 里的进度滑条：
        //        · 向左拖 → 本手势方向不匹配、识别失败 → 滑条拿到 ✅
        //        · 向右拖 → 本手势识别成功并独占 → 滑条**一条 onChange 都收不到** ❌
        //   真机日志铁证（`progress: onChange`）：从轨道往右拖只有 `mode=0/2`、`unit` 不变；
        //   往左拖正常出现数值变化。
        //   ⇒ 修法：**dock 展开时把本手势关掉**（`fingers: 9` 让单指/双指都触发不了，
        //     与"PDF 放大态关闭下拉书签"完全同一套做法，工程内已验证）。
        //   为什么关得合理：dock 展开时用户就是在操作 dock（滑条/上一章/下一章/四个页签），
        //   此时不该再让"下拉加书签"抢手势；要加书签先点一下正文收起 dock 即可。
        fingers: this.isShowSetting ? 9 : 1,
        // 2026-10-20：滚动模式扭到**横轴（右滑）** —— 见 `bmPullX` 注释。
        // 竖轴在滚动模式下属于 `List` 滚动，抢走它会把滚动功能弄坏。
        direction: this.scrollModeOn() ? PanDirection.Right : PanDirection.Down,
        distance: BM_PULL_DISTANCE
      })
        .onActionStart((e: GestureEvent): void => {
          this.bmPullStart(e)
        })
        .onActionUpdate((e: GestureEvent): void => {
          this.bmPullUpdate(e)
        })
        .onActionEnd((): void => {
          this.bmPullEnd()
        })
        .onActionCancel((): void => {
          this.bmPullCancel()
        })
    )
  }

  /**
   * 阅读设置面板的**内容**（2026-09-23 从"底栏胶囊内换内容"搬出来的，代码逐字搬移）。
   *
   * ── 为什么搬 ──────────────────────────────────────────────────────────────
   * 用户反馈：「听书的效果不错，但是设置没有效果，点击就是正常出现」+「听书除了弹窗以外
   * 会有个全局变暗的遮罩，但是设置不会」。
   * 根因：设置原本不是"出入场"，只是同一个底栏胶囊里把**进度行换成设置行**
   * （旧代码 `if (!this.isShowContentSetting) { 进度行 } else { 设置行 }`）⇒ 只能是硬切，
   * 而且页内节点永远拿不到真材质。
   * ⇒ 现在改成 `@CustomDialog`（`settingDialog`），与目录/听书完全一致：
   *   **默认遮罩（0x33000000）+ 弹簧出入场 + 顶栏同款显式底色**。
   *   （2026-11-02：原先第 3 项是"真材质"，已下线 —— 材质由系统按整机模式渲染。）
   *
   * ── 为什么 UI 代码不用搬状态 ───────────────────────────────────────────────
   * 本 @Builder 由 `ReaderSettingDialog` 用 `@BuilderParam` 接收（写法 `content: () => {
   * this.ReaderSettingContent() }`）。官方 FAQ（documentId
   * `FAQ/UI框架/组件使用/BuilderParam如何接收父组件的状态变量/faqs-arkui-826`）原文：
   *   「使用 @BuilderParam 装饰器接收父组件传递过来的自定义构建函数，并且在子组件中调用
   *    this.customView() 就能看到父组件的自定义内容，**状态变量改变时也能更新**。」
   * ⇒ 字号/行距/亮度的实时刷新仍由**本页**的状态驱动，不需要任何 @Link 透传。
   *
   * ⚠️ 与听书面板的关键差异：听书面板是**独立组件**，它的数据必须走 `@Link`
   *   （SDK `custom_dialog_controller.d.ts:59-60`：builder 里 `@Prop`/`@ObjectLink` 不生效）。
   *   这里 UI 挂在**本页**的 @Builder 上，不是弹窗自己的参数字段 ⇒ 不受该限制。
   */
  @Builder
  ReaderSettingContent() {
    Column({ space: 12 }) {
      Row({ space: 5 }) {
        Text('亮度')
          // ★ 2026-11-02 漏网之鱼（用户真机：「设置页亮度、随系统、常亮丧失对比度，字体变色」）：
          //   这三处 `Text` 原来**一个 fontColor 都没设** ⇒ 走系统默认字体色
          //   （跟**整机**深浅色）⇒ 面板现在跟**阅读器**走，系统暗 + 阅读器亮时
          //   就是「浅底 + 白字」= 对比度全丢。同面板其它行都是 `colorMode` 三元，漏了这三处。
          .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
        Slider({
          // ⚠️ 2026-10-25 修「点个别背景格震动反馈不一样」的根因（真机日志实证）：
          //   `BrightnessUtil.getBrightness('reader')` 在"随系统"时返回 **-1**（见
          //   `common/utils/BrightnessUtil.ets:35` `return brightness ?? -1`），而本滑条
          //   `min: 0` ⇒ 初值是**非法值**。SDK 原文（`…\ets\component\slider.d.ts:117-120`，
          //   `SliderChangeMode.End` 的 NOTE）：「The trigger occurs when an invalid value is
          //   restored to the default value, that is, when the value is set to **less than min**
          //   or greater than max.」
          //   ⇒ 页面每次重渲染（点背景格就会重渲染）都会把这个 -1 "恢复成默认值"，
          //     并回调一次 `onChange(mode=End)` ⇒ 那里的 `Haptics.tick()` 多震一次。
          //   真机日志（2026-10-25 10:52:18.212）原文：
          //     `BRISLIDE onChange value=0 mode=2 follow=true`
          //     `HAPFIRE >>> … at tick entry … ReaderPage3.ets:8915`
          //   ⇒ 传值前 clamp 到 [min, max]，非法值不再出现，End 不再被触发。
          value: Math.max(0, BrightnessUtil.getBrightness('reader')),
          max: 1,
          min: 0,
          step: 0.01,
          style: SliderStyle.InSet
        })
          .selectedColor(this.sliderSelectedColor())
          .blockSize({ width: 30, height: 30 })
        // 沉浸光感（2026-09-21）。官方原文（`…/组件适配沉浸光感/…`「滑动条（Slider）」）：
        //   「传入的材质参数**仅作为开启沉浸光感的开关标记**，不影响实际视觉效果，
        //     实际使用组件内部预设的视觉参数，主要影响滑块大小、滑块样式、阴影等；
        //     传入 undefined 时沉浸光感不生效，恢复为原先的 Slider 样式。」
        // ★ 滑条**不设材质**（2026-11-02 起这条不再是硬约束：弹窗层已没有系统材质，
        //   但仍保持不设 —— 省 GPU，且观感与改造前一致，用户没提过要滑条光效）。
        //   历史上的硬约束原文（《沉浸光感功耗优化》）：「同一子树中只需在**最外层**设置一次
        //   沉浸式系统材质，内层节点不应再设置」；真机实测内层滑条再设会出现黑色圆形蒙版。
        .borderRadius(20)
        .padding({ left: 8, right: 8 })
          .layoutWeight(1)
          .hitTestBehavior(this.isLuminanceFollowSystem ? HitTestMode.None : HitTestMode.Default)
          .onChange((value) => {
            Haptics.tick();
            if (!this.isLuminanceFollowSystem) {
              BrightnessUtil.setBrightness('reader', value)
            }
          })
        Text('随系统')
          // ★ 2026-11-02：同上（漏了 fontColor ⇒ 跟整机字体色，面板跟阅读器 ⇒ 丢对比度）
          .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
        Toggle({ type: ToggleType.Switch, isOn: $$this.isLuminanceFollowSystem })
          .onChange((value) => {
            // ── 2026-11-02 第 26 轮修复（R5，真机实测）：**"取消"原来取消不掉** ───────────
            // 现象（真机 `82-R5-lum-confirm.jpeg` vs `87-R5-after-cancel.jpeg`）：点「取消」后弹窗
            //   不关，而是**以反向文案再弹一次**（"关闭后…" → "开启后…"），可无限循环 ⇒ 用户退不出去。
            // 机制：`$$` 是**双向绑定**，取消时 `this.isLuminanceFollowSystem = prev` 这次**程序化赋值
            //   会再次触发 onChange** ⇒ 又走一遍确认框（此时 value=prev ⇒ 文案反向）。
            // 修法：记下"我刚程序化回退到的值"，下一次 onChange 若恰好等于它就**直接吞掉**；
            //   按**值**匹配（不按时间窗），所以不依赖 onChange 是同步还是下一帧触发。
            if (this.lumRollbackTo !== null && value === this.lumRollbackTo) {
              this.lumRollbackTo = null
              return
            }
            this.lumRollbackTo = null
            Haptics.tap();
            // 2026-10-31：防误触 —— 先弹确认，确定才生效；取消回退开关
            const prev: boolean = !value;
            // 2026-11-02 第 25 轮（P3 B3）：全局 `AlertDialog.show` 已废弃，改用 UIContext 作用域的同一套系统弹窗
            // 证据：SDK `api/@ohos.arkui.UIContext.d.ts:4715` `showAlertDialog(options): void`（外观/参数与原全局 API 一致）
            this.getUIContext().showAlertDialog({
              title: '亮度跟随系统',
              message: value ? '开启后，阅读亮度跟随系统设置。' : '关闭后，阅读亮度使用固定值。',
              primaryButton: {
                value: '确定',
                action: () => {
                  this.isLuminanceFollowSystem = value;
                  BrightnessUtil.setBrightness('reader', value ? -1 : 0.3);
                }
              },
              secondaryButton: {
                value: '取消',
                action: () => {
                  this.lumRollbackTo = prev;
                  this.isLuminanceFollowSystem = prev;
                }
              },
              cancel: () => {
                this.lumRollbackTo = prev;
                this.isLuminanceFollowSystem = prev;
              }
            });
          })
        Text('常亮')
          // ★ 2026-11-02：同上（用户原话里的「常量」就是这一格「常亮」）
          .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
        Toggle({ type: ToggleType.Switch, isOn: $$this.isScreenState })
          .onChange((value) => {
            // 2026-11-02 第 26 轮修复（R5）：同「亮度跟随系统」—— 吞掉程序化回退引发的那次 onChange，
            //   否则「取消」会以反向文案无限重弹（真机 `90-R6…` / `91-R6-t1.json` 复现）。
            if (this.screenRollbackTo !== null && value === this.screenRollbackTo) {
              this.screenRollbackTo = null
              return
            }
            this.screenRollbackTo = null
            Haptics.tap();
            // 2026-10-31：防误触 —— 先弹确认，确定才生效；取消回退开关
            const prev: boolean = !value;
            // 2026-11-02 第 25 轮（P3 B3）：全局 `AlertDialog.show` 已废弃，改用 UIContext 作用域的同一套系统弹窗
            // 证据：SDK `api/@ohos.arkui.UIContext.d.ts:4715` `showAlertDialog(options): void`（外观/参数与原全局 API 一致）
            this.getUIContext().showAlertDialog({
              title: '屏幕常亮',
              message: value ? '开启后，阅读时屏幕保持常亮。' : '关闭后，屏幕按系统设置息屏。',
              primaryButton: {
                value: '确定',
                action: () => {
                  this.isScreenState = value;
                  BrightnessUtil.setScreenState(value);
                }
              },
              secondaryButton: {
                value: '取消',
                action: () => {
                  this.screenRollbackTo = prev;
                  this.isScreenState = prev;
                }
              },
              cancel: () => {
                this.screenRollbackTo = prev;
                this.isScreenState = prev;
              }
            });
          })
      }

      // 「字号/行距」滑条与档位 2026-09-26 迁入「字体管理」弹窗（ReaderFontDialog）。

      // 「字体管理」入口 + 「更多材质」「更多方案」按钮（2026-09-26 用户改版）：
      // 「把字体甚至原有的字号、间距都提取到一个新的弹窗中，新的入口就在标定模式这一行，
      //   替换标定模式的位置，叫做字体管理」；标定模式开关移到 我的-设置（解锁后可见，
      //   见 MySetPage），devMode 仍控制本面板的标定功能区（下方 if (this.devMode) 原样）。
      // ⚠️ 2026-10-13 方案 A：字体管理 / 更多材质 / 更多方案**保留**在精简模式。
      //   「导入字体 / 更多材质 / 更多方案」是 VIP 权益且**全部本地**（字体走
      //   `ReaderFontLib` 无网络依赖，材质是 rawfile）⇒ 藏了等于这三项卖不出去。
      //   真联网的「下载字体」在弹窗内部单独门控（见 `ReaderFontDialog`）。
      if (OfflineMode.showReadingEnhancements()) {
        // 2026-11-04（渲染侧 R-2-a）：这一行**视图**已抽到 `ReaderEntryButtonsBlock.ets`
        //   （原区间 `:9194-9262`）。抽出的只是"长什么样 + 点了哪个按钮"；
        //   ① `OfflineMode.showReadingEnhancements()` 这个**展示门禁留在这里**；
        //   ② `VipManager.isVip()` 这个**业务门禁留在回调里**（组件不依赖 VipManager）；
        //   ③ 原各按钮第一句 `Haptics.tap()` 由 `onBeforeAct` 承担，顺序仍是"触感 → 打开弹窗"。
        ReaderEntryButtonsBlock({
          colorMode: this.colorMode,
          texFocused: this.isTexOverflowFocused(),
          schemeFocused: this.bgFocus === 'scheme',
          onBeforeAct: (): void => {
            Haptics.tap();
          },
          onFont: (): void => {
            this.openFontDialog()
          },
          onTex: (): void => {
            // 会员化（2026-09-28）：「更多材质」为 VIP 特权，免费用户 → VIP 弹窗
            if (!VipManager.isVip()) {
              this.openVipDialog()
              return
            }
            this.openTexDialog()
          },
          onScheme: (): void => {
            // 会员化（2026-09-28）：「更多方案」为 VIP 特权，免费用户 → VIP 弹窗
            if (!VipManager.isVip()) {
              this.openVipDialog()
              return
            }
            this.openSchemeDialog()
          }
        })
      }

      // 我们算出来的几何（标定模式）：与截图/日志逐项对照
      if (this.devMode) {
        Text(this.calibLabel.length > 0 ? this.calibLabel : '几何标定中…')
          .fontSize(11)
          .fontColor('#D24A00')
          .width('100%')
          .maxLines(3)

        // 本页逐段行数（节点号:行数）——用于直接跟屏幕上数出来的行数核对
        Text(`逐段行数 ${this.calibCounts.length > 0 ? this.calibCounts : '—'}`)
          .fontSize(11)
          .fontColor('#0A6E0A')
          .width('100%')
          .maxLines(3)

        Row({ space: 6 }) {
          // ★ 2026-11-02：开发者可选（`if (this.devMode)`）标定键也补齐显式字色 ——
          //   原来只有蓝底没有字色 ⇒ 系统暗 + 阅读器亮时是浅底白字。与上面「亮度」行同一类漏网。
          Text('首行').fontSize(12).width(28)
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
          Text('-8').fontSize(13).padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
            .borderRadius(10).backgroundColor('rgba(0,125,255,0.12)')
            .onClick(() => { Haptics.tap(); this.nudge('top', -8) })
          Text('+8').fontSize(13).padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
            .borderRadius(10).backgroundColor('rgba(0,125,255,0.12)')
            .onClick(() => { Haptics.tap(); this.nudge('top', 8) })
          Text('行高').fontSize(12).width(28)
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
          Text('-.02').fontSize(13).padding({ left: 7, right: 7, top: 4, bottom: 4 })
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
            .borderRadius(10).backgroundColor('rgba(0,125,255,0.12)')
            .onClick(() => { Haptics.tap(); this.nudge('line', -0.02) })
          Text('+.02').fontSize(13).padding({ left: 7, right: 7, top: 4, bottom: 4 })
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
            .borderRadius(10).backgroundColor('rgba(0,125,255,0.12)')
            .onClick(() => { Haptics.tap(); this.nudge('line', 0.02) })
        }

        Row({ space: 6 }) {
          Text('宽比').fontSize(12).width(28)
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
          Text('-.005').fontSize(13).padding({ left: 7, right: 7, top: 4, bottom: 4 })
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
            .borderRadius(10).backgroundColor('rgba(0,125,255,0.12)')
            .onClick(() => { Haptics.tap(); this.nudge('w', -0.005) })
          Text('+.005').fontSize(13).padding({ left: 7, right: 7, top: 4, bottom: 4 })
            .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
            .borderRadius(10).backgroundColor('rgba(0,125,255,0.12)')
            .onClick(() => { Haptics.tap(); this.nudge('w', 0.005) })
          Text(`首行${this.calibTopPx.toFixed(0)} 行高×${this.calibLineMul.toFixed(3)} 宽比${this.calibWidthRatio.toFixed(3)}`)
            .fontSize(11).fontColor('#D24A00').layoutWeight(1).maxLines(2)
          Text('重置').fontSize(12).fontColor('#D24A00')
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .borderRadius(10).backgroundColor('rgba(210,74,0,0.12)')
            .onClick(() => { Haptics.tap(); this.resetCalib() })
        }
      }

      // ══ 背景选择（2026-09-25 用户改版）══════════════════════════════════════
      // 用户原话：「取消背景这两个字，**一行四个，最多三行**，如果方案超过 3*4，
      //   那么**最后一行**按照当前这个左右可以拖拽无限数量的方式。」
      // ⇒ 去掉「背景」标签；前 12 格 = 一行四个、最多三行（`swatchRows()` 分块）；
      //   第 13 格起 = 横向滚动行（`swatchOverflow()`，无限追加）。
      //   格子顺序不变：纯色（推荐色）→ 材质 → 保存的方案（颜色方案 → 材质方案）。
      Column({ space: 8 }) {
        ForEach(this.swatchRows(), (row: themeItem[], ri: number) => {
          Row({ space: 8 }) {
            ForEach(row, (item: themeItem) => {
              this.SwatchCore(item, false)
            }, (item: themeItem): string => this.swatchKey(item))
          }
          .width('100%')
        }, (row: themeItem[], ri: number): string => 'brow' + ri + '-' + this.customTexSeq)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      // ══ 推荐字色（2026-09-25 新增，用户设计）════════════════════════════════
      // 位置：原「材质混合」开关处（用户指定）。两行 × 5 枚 = 一行五个（用户指定）。
      // 点任一枚 = 立即应用 + `fontAuto=false`（自动对比停手）+ 圈落到这一格。
      Column({ space: 6 }) {
        this.FontRow(FONT_ON_LIGHT, '日间字色推荐')
        this.FontRow(FONT_ON_DARK, '夜间字色推荐')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)

      // ══ 背景模糊（2026-09-26 定稿：0-30 五档 + CapsuleSegmentButtonV2 档位控件）══
      // 用户需求：「在自定义颜色开关之上，增加背景模糊功能开关，样式对齐自定义颜色…
      //   常态化存储及持久化」；强度「限制 0-30，五个档位平均一点」，控件「不用拖块，
      //   用那种档位滑块」。
      // 实现：模糊"洗进"材质图里再交给引擎（引擎画布不透底，真机实测见 bgBlurOn 注释）；
      //   强度 5 档（6/12/18/24/30）每档一张磁盘缓存图（首次未命中现场生成一次，
      //   其余档后台预生成），选档 = 换一个缓存文件 + 一次引擎重排。
      // 控件取证：`CapsuleSegmentButtonV2`（SDK `@ohos.arkui.advanced.SegmentButtonV2.d.ets:1110`，
      //   @since 18，工程 API 26 覆盖；官方文档
      //   `API参考/ArkUI_方舟UI框架/ArkTS组件/系统预置UI组件库/SegmentButtonV2/
      //   ohos-arkui-advanced-segmentbuttonv2`：调用点为
      //   `{ items, selectedIndex, $selectedIndex?, onItemClicked? }`）。
      //   ⚠️ 不用 V1 `SegmentButton`：其 `options` 是 `@ObjectLink`，而本面板挂在
      //   `@CustomDialog` 的 `@BuilderParam` 上 —— SDK `custom_dialog_controller.d.ts:57-60`
      //   原文「To listen for data changes in the builder, use the @Link or @Consume
      //   decorator; other decorators, such as @Prop and @ObjectLink, do not apply.」
      //   ⇒ V1 版在弹窗 builder 里绑定不生效，V2 全普通参数 + 回调，无此限制。
      // 行结构 / 标签字色 / Toggle 样式（'#007DFF'）与下面「自定义颜色」行完全一致。
      // 纯色/自定义颜色：纯色模糊仍是同一纯色，无需换图（texId=0 时开关只改状态）。
      // 回退：关掉开关即回原图路径；磁盘缓存在 cacheDir/readerbg/blur，可整体删除。
      // ── 2026-11-04（渲染侧 R-1）：**视图**已抽到 `ReaderBlurBlock.ets` ──────────
      // 抽出的是"长什么样 + 拨动/选档两个事实"，**不是状态也不是副作用**：
      //   · 开关值 `bgBlurOn`、档位 `bgBlurRadius` 仍是本页 `@State`（单一真源在本页）；
      //   · 两段 `onChange` / `$selectedIndex` 的**语句顺序原样**搬进下面两个回调：
      //     触感 → 写状态 → 条件换图（`applyTextureBg`）→ 落盘（`saveCustomBg`）。
      // 这样时序一行未动，且组件拿不到 `applyTextureBg/saveCustomBg`（依赖单向）。
      ReaderBlurBlock({
        colorMode: this.colorMode,
        bgBlurOn: this.bgBlurOn,
        items: this.bgBlurSegItems,
        selectedIndex: this.bgBlurTierIndex(),
        onToggle: (value: boolean): void => {
          Haptics.tap();
          this.bgBlurOn = value
          // 材质背景要换图（模糊版 ⇄ 原图）；纯色模糊 = 原样，无需动引擎。
          // ⚠️ 2026-10-06 修复（用户实测："用自定义材质时档位失效、关掉也无效"）：
          //   条件必须**同时**判自定义材质（`bgCustomId`）—— 自定义材质走的是
          //   `bgCustomId` + `bgTexId = 0`（见 `pickCustom`），旧写法只判 `bgTexId > 0`
          //   ⇒ 用自定义材质时开关进不了 `applyTextureBg()`。
          //   真机日志证据（`Downloads\2.md`）：预设材质依次生成并发布了
          //   `blur/t1_1320x2848_r30|r18|r12|r6.jpg` 四张缓存图，而自定义材质只有
          //   `blur/cu1791301678558_1320x2848_r6.jpg` 一张，之后再无任何
          //   `LTBOOK publish page bg` ⇒ 档位/关开都没有重新下发。
          // ⚠️ 2026-10-08 再补一道：必须**同时**处于自由模式 —— 日/夜模式下
          //   `bgTexId/bgCustomId` 仍存着"自由那一套的材质"（刻意不清，见 setStandardMode），
          //   不判模式的话，在标准白底上调模糊会把材质图**顶到屏幕上**。
          if (this.themeMode === ReaderCustomBg.MODE_FREE
            && (this.bgTexId > 0 || this.bgCustomId.length > 0)) {
            this.applyTextureBg()
          }
          this.saveCustomBg()
        },
        onPickTier: (index: number): void => {
          Haptics.tap();
          this.bgBlurRadius = BG_BLUR_TIERS[index]
          // 选档即换图（磁盘缓存命中零等待；未命中的档现场生成一次）
          // ⚠️ 同开关：必须同时判自定义材质（`bgCustomId`）与**自由模式**
          //   （2026-10-06 用户实测 + 2026-10-08 模式收口，详见上面开关处注释）。
          if (this.themeMode === ReaderCustomBg.MODE_FREE
            && (this.bgTexId > 0 || this.bgCustomId.length > 0)) {
            this.applyTextureBg()
          }
          this.saveCustomBg()
        }
      })

      // ══ 自定义颜色（2026-11-04 渲染侧 R-2-b：**视图**已抽到 `ReaderCustomColorBlock.ets`）══
      // ⚠️ 草稿（6 个 RGB + `fontTarget`）真值仍在**页面**，组件用 `@Link` 双向共享；
      //   生效 / 落盘 / 持圈 / 会员门禁全部回页面执行 —— 为什么不是"草稿搬进组件"（方案 ii）
      //   的取证与取舍见该组件文件头。
      ReaderCustomColorBlock({
        customBgR: $customBgR,
        customBgG: $customBgG,
        customBgB: $customBgB,
        customFontR: $customFontR,
        customFontG: $customFontG,
        customFontB: $customFontB,
        fontTarget: $fontTarget,
        colorMode: this.colorMode,
        editVisible: this.customEditVisible(),
        focused: this.isCustomBgFocused(),
        isVip: VipManager.isVip(),
        onToggleCustom: (on: boolean): void => {
          this.toggleCustomBg(on)
        },
        onOpenVip: (): void => {
          this.openVipDialog()
        },
        onCommit: (): void => {
          this.commitCustomColor()
        }
      })

      // ── 底部按钮行（2026-09-25 用户四轮反馈统一）：同步全局**不再隐藏** ─────────
      // 用户原话：「全局同步不再隐藏，在自定义颜色没有开启的时候，与翻页按钮并存，
      //   此时…布局是居中对齐，如果开启自定义颜色，则按钮对齐保存方案按钮，三个按钮居中对齐」
      // ⇒ 一个居中 Flex：关 = [同步全局][翻页]；开 = [同步全局][翻页][保存方案]。
      // ⚠️ 2026-10-06（V3）：**「保存方案」改为常显** —— 方案已能表达材质/自定义材质
      //   （`SchemeV3`），而"材质背景 + 任意字色"这种搭配恰恰要在**没开自定义颜色**时保存；
      //   旧条件（只在 customBgOn/customEditOn 时显示）等于把这条路堵死（用户实测反馈）。
      Flex({
        wrap: FlexWrap.Wrap,
        alignItems: ItemAlign.Center,
        justifyContent: FlexAlign.Center
      }) {
        Button('同步全局')
          .fontSize(13)
          .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
          .backgroundColor(this.colorMode == 0
            ? 'rgba(248, 249, 250, 0.16)'
            : 'rgba(19, 19, 19, 0.06)')
          .borderRadius(18)
          .height(34)
          .padding({ left: 12, right: 12 })
          .margin({ right: 10, top: 4, bottom: 4 })
          .clickEffect(UiMotion.CLICK)
          .onClick(() => {
            Haptics.tap();
            this.syncCustomBgGlobal()
          })
        // ⚠️ 2026-10-26：原来这里的「阅读方式」单按钮（点击循环切换）已**挪到下一行**
        //   （见下方 `this.ReadModeRow()`），这一行只剩 [同步全局][保存方案]。
        // ⚠️ 2026-10-13 方案 A：「保存方案」**保留**在精简模式 —— 方案完全存在本地
        //   （`ReaderCustomBg` 走 Preferences），零网络依赖，且是 VIP 权益。
        //    「同步全局」与「保存方案」**不改对齐代码** —— 本 Flex 已是
        //    `justifyContent: FlexAlign.Center`，少一个按钮后这两个会自动重新居中
        //    （原注释 `:7345` 记的正是这个居中布局意图）。
        if (OfflineMode.showReadingEnhancements()) {
        Button('保存方案')
          .fontSize(13)
          .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
          .backgroundColor(this.colorMode == 0
            ? 'rgba(248, 249, 250, 0.16)'
            : 'rgba(19, 19, 19, 0.06)')
          .borderRadius(18)
          .height(34)
          .padding({ left: 12, right: 12 })
          .margin({ right: 10, top: 4, bottom: 4 })
          .clickEffect(UiMotion.CLICK)
          .onClick(() => {
            Haptics.tap();
            this.openSaveSchemeDialog()
          })
        }
      }
      .width('100%')

      // ══ 阅读方式（2026-10-26 用户要求：单按钮拆成一行四档）════════════════════
      // 用户原话：「底部有个点击切换阅读方式的按钮…把这个按钮拆解，挪到下一行展开，
      //   然后分别是横滑、仿真、上下、无动画。无动画是占位的，注释上，方便后续接入，
      //   然后其他的是真实」。
      // ⇒ 旧「点一下循环一档」的胶囊按钮**取消**，换成一行四格**直接选**
      //   （点一次就到目标档，不用循环试），顺序由 `READ_MODE_OPTIONS` 定。
      // 2026-11-05（R-2-c）：**视图**已抽到 `ReaderReadModeBlock.ets`；
      //   档位列表 / 文案 / 切换副作用仍全在本页（`readModeOptions()` /
      //   `readModeOptionLabel()` / `switchReadMode()`）⇒ 唯一实现不变。
      ReaderReadModeBlock({
        readMode: this.readMode,
        colorMode: this.colorMode,
        modes: this.readModeOptions(),
        labels: this.readModeOptions().map((m: number): string => this.readModeOptionLabel(m)),
        onPick: (m: number): void => {
          this.switchReadMode(m);
          // 2026-10-31：选完动画档直接关设置弹窗，避免误触/停留
          this.settingDialog?.close();
          // 同步把底栏「设置」图标收回空心态，否则下次要点两次才能再开
          this.isShowContentSetting = false;
          this.getUIContext().getPromptAction().showToast({ message: this.readModeOptionLabel(m) });
        }
      })
    }.padding({
      left: 20, right: 20,
      // ★ 2026-09-23 用户：「（仿真翻页按钮）与容器贴底，加一点点间距」
      bottom: 12
    })
  }

  /**
   * 「阅读方式」一行四档（**2026-10-26 用户要求，替代原来的单按钮循环切换**）。
   *
   * 2026-11-05（R-2-c）：**整个 @Builder 已搬进 `ReaderReadModeBlock.ets`**。
   *   为什么搬：它是纯视图（选中态 + 两组颜色 + 点击回调），副作用全在页面
   *   （`switchReadMode()` 19 处调用、关面板、收回底栏图标、toast）⇒ 搬视图零风险。
   *   搬走后本页不再需要 `Color` 直写高亮色 —— 已在组件里，仍与面板其它行同源
   *   （日间深字 / 夜间浅字 + `#007DFF` 选中）。
   *   档位顺序与文案**没搬**：仍是本页 `readModeOptions()` / `readModeOptionLabel()`
   *   （后者还被 toast 复用）⇒ 单一实现，不产生第二份。
   */
  /** 阅读方式四档的按钮文案（四档都是真实档，2026-10-26 起「无动画」已接入） */
  private readModeOptionLabel(m: number): string {
    if (m === READ_MODE_FLIP_SLIDE) {
      return '横滑';
    }
    if (m === READ_MODE_SCROLL) {
      return '上下';
    }
    if (m === READ_MODE_NONE) {
      return '无动画';
    }
    return '仿真';
  }

  /**
   * 打开**目录**弹窗（2026-09-23 从 `bindSheet` 改成 `@CustomDialog`）。
   *
   * ── 2026-10-13 拆分（用户要求）──────────────────────────────────────────────
   * 原来「目录 / 书签」共用一个按钮 + 一个弹窗（弹窗里两个页签）。
   * 现在拆成**两个按钮 + 两个弹窗**：本方法只管目录，书签见 `openBookmarkDialog()`。
   * 搜索栏与目录过滤**原样保留在目录弹窗里**（用户原话「效果不变，搜索不变」）。
   *
   * ⚠️ **每次打开都新建控制器**：`CustomDialogControllerOptions` 的参数**不支持动态更新**，
   *    SDK `custom_dialog_controller.d.ts:756` 的 NOTE 原文
   *    「Custom dialog box parameters **do not support dynamic updates**」
   *    ⇒ 预先建好再改传入值不会生效；要传"当前章号 / 日夜模式 / 关键词"就只能每次新建。
   *    （本页 `openSleepTimerDialog()` 是同款做法。）
   * 关闭动作：关自己一律走 `this.readerCatalogDialog?.close()`；点章节由回调按
   *    **改造前的原始顺序**收尾（先跳转、后关窗）。
   */
  // ══════════════════════════════════════════════════════════════════════════
  // 媒体体系 v2（2026-11-26 事故后重做）：**当前章**面板 + 播放器
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 打开「本章媒体」面板。
   *
   * 数据来自 `scanChapterMedia()`（翻页时按需扫当前章，见其注释）；本方法只读不扫。
   * 本章没有媒体时**图标根本不会显示**（`bookMedia.length === 0`），所以这里的
   * toast 只是"扫描还没回来就被点了"的兜底，正常路径用户碰不到。
   */
  openMediaPanel(): void {
    if (this.bookMedia.length === 0) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: '本章没有动图、音频或视频' })
      } catch (e) {
        // 无 UI 上下文：忽略（与工程其它 toast 同口径）
      }
      return
    }
    Haptics.tap()
    // ── 单素材直达（2026-11-26 用户要求）────────────────────────────────────
    // 用户原话：「如果该页面只有一个资源，点击图标，进入本章媒体列表，然后选择播放，
    //   是不是多此一举？如果本章媒体列表只有一个，点击直接就进入播放组件就很舒服，
    //   如果有多个媒体，则进入本章媒体列表供用户选择」。
    // ⇒ 只有 1 条时跳过列表直接播；>=2 条才列表。
    // ⚠️ 直达时 `showMediaPanel` 保持 false（压根没进过列表），
    //   关闭播放器才回书籍 —— 与"从列表进入则回列表"的分支见 `closeMediaViewer()`。
    const items: MediaItem[] = this.bookMedia[0].items
    if (items.length === 1) {
      this.mediaOpenFrom = 0  // 0 = 图标直达
      void this.openMedia(items[0])
      return
    }
    this.mediaOpenFrom = 1  // 1 = 从列表进入
    this.showMediaPanel = true
  }

  /** 面板里点某条媒体 ⇒ 取字节落盘（`MediaCache`）⇒ 打开播放器 */
  async openMedia(item: MediaItem): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext
    const path: string = await MediaCache.ensure(
      this.BookHandler, ctx, item.spineIndex, item.href, this.effectiveBookPath)
    if (path.length === 0) {
      try {
        this.getUIContext().getPromptAction().showToast({ message: '这段媒体读不出来（书内资源缺失）' })
      } catch (e) {
        // 忽略
      }
      return
    }
    this.showMediaPanel = false
    this.mediaViewerKind = item.kind
    this.mediaViewerLabel = item.label
    this.mediaViewerPath = path
    this.mediaViewerUri = MediaCache.uriOf(path)
    // ⚠️ 不能用 `bookMedia.indexOf(item)`：`MediaItem` 是 class，
    //   ArkTS 不支持 structural typing（编译报 `arkts-no-structural-typing`）。
    //   匹配口径用 (kind, href) —— 同一章内这两者唯一（`MediaIndex` 已按此去重）。
    // ⚠️ 索引是**章内 items 下标**，不是 `bookMedia`（章数组）的下标：
    //   用户说的"同页有三个素材"= 当前这一章的 `items` 有三个（见 `switchMedia`）。
    const items: MediaItem[] = this.bookMedia.length > 0 ? this.bookMedia[0].items : []
    let idx: number = 0
    for (let i = 0; i < items.length; i++) {
      if (items[i].kind === item.kind && items[i].href === item.href) {
        idx = i
        break
      }
    }
    this.mediaViewerIndex = idx
    this.showMediaViewer = true
    // 播放器打开 ⇒ 关掉一镜到底的右滑返回，把左右滑让给"切换同页素材"
    // （消费端 `CardLongTakeDelegate.mediaViewerOpen`，双保险：fingers=9 + 回调期禁）
    AppStorage.setOrCreate('MEDIA_VIEWER_OPEN', true)
    hilog.info(0x0000, 'MediaPanel', 'open: kind=%{public}d label=%{public}s uri=%{public}s',
      item.kind, item.label, this.mediaViewerUri)
  }

  /**
   * 播放器里左右滑 ⇒ 在同页素材间**循环**切换。
   *
   * 用户原话：「本页有三个素材，我点击第二个，然后左滑会切换第三个，右滑会切换第一个」
   *   ⇒ 语义是环比，不是到边界停。
   * ⚠️ 切换必须**重建播放器元数据**（kind/uri/label 都变）：只改 uri 会让
   *   视频节点继续用旧 src（`VideoOptions.src` 也是构造参数），
   *   所以复用 `openMedia()` 那条"取字节→落盘→置状态"的完整链路，而不是就地改字段。
   * 回退：删掉本方法与播放器里的 `PanGesture` 即回到"只有关闭按钮"。
   */
  private switchMedia(delta: number): void {
    // ⚠️ 切换范围是**当前章的 items**（同页素材），不是 `bookMedia`（章数组）
    if (this.bookMedia.length === 0) {
      return
    }
    const items: MediaItem[] = this.bookMedia[0].items
    const n: number = items.length
    if (n <= 1) {
      return
    }
    const next: number = (this.mediaViewerIndex + delta + n) % n
    hilog.info(0x0000, 'MediaPanel', 'switch: %{public}d -> %{public}d (of %{public}d)',
      this.mediaViewerIndex, next, n)
    void this.openMedia(items[next])
  }

  /**
   * 返回键/侧滑 ⇒ **只关播放器**（2026-11-26 用户要求）。
   *
   * 入口是 `Index` 两个 NavDestination 的 `onBackPressed`：它在播放器打开时
   * 消费返回并置 `MEDIA_VIEWER_CLOSE_REQ`，本方法收到后走正常的关闭链路
   * （按进入来源决定回书籍还是回列表）。
   * ⚠️ 不能在这里顺手收面板：`closeMediaViewer()` 已经处理了面板与来源分流。
   */
  private onMediaCloseReq(): void {
    if (!this.showMediaViewer) {
      return
    }
    hilog.info(0x0000, 'MediaViewer', 'close by back gesture');
    this.closeMediaViewer()
  }

  /**
   * 关闭播放器 ⇒ **回到媒体列表**（不是回阅读页）。
   *
   * 用户原话（2026-11-26）：「gif播放组件的关闭在右上角，好难碰到…然后支持点击关闭，
   *   **关闭后返回到之前那个资源列表**」。
   * ⚠️ 这里**必须把 `showMediaPanel` 重新置 true**：`openMedia()` 打开播放器前把面板关了
   *   （避免两层叠着），如果关播放器时只置 `showMediaViewer=false`，用户会直接落回**阅读页**，
   *   想再听一个就得重新点 FAB 一遍 —— 真机实测就是这个表现。
   * 回阅读页的唯一入口是**面板自己的「关闭」**（`onClose` 只置 `showMediaPanel=false`）。
   */
  closeMediaViewer(): void {
    this.showMediaViewer = false
    this.mediaViewerUri = ''
    this.mediaViewerPath = ''
    this.mediaViewerIndex = -1
    // 播放器关闭 ⇒ 放开一镜到底的右滑返回（否则退出阅读时右滑永远不生效）
    AppStorage.setOrCreate('MEDIA_VIEWER_OPEN', false)
    // ── 返回目标按**进入来源**分流（2026-11-26 用户要求）─────────────────────
    // 用户原话：「如果是从点击图标进入的播放组件则返回到书籍，
    //   如果是从本章资源列表进入的播放组件，则返回本章资源列表」。
    // 0 = 图标直达 ⇒ 压根没进过列表 ⇒ 直接回书籍（不能弹一个用户从没见过的列表）；
    // 1 = 列表进入 ⇒ 回列表继续选。
    if (this.mediaOpenFrom === 1 && this.bookMedia.length > 0) {
      this.showMediaPanel = true
    } else {
      this.showMediaPanel = false
    }
  }

  openCatalogDialog(): void {
    this.readerCatalogDialog = new CustomDialogController({
      builder: ReaderCatalogDialog({
        // 目录数据：传**浅拷贝**（元素仍是同一批对象引用，弹窗里靠引用相等判断"当前章"）
        catalogItems: this.CatalogList.getOriginDataArray().slice(),
        currentChapterIndex: this.bookData.durChapterIndex,
        colorMode: this.colorMode,
        initKeyword: this.catalogKeyword,
        onKeywordChange: (kw: string): void => {
          this.catalogKeyword = kw
        },
        onPickCatalogItem: (item: bookParser.CatalogItem, index: number): void => {
          // 顺序与改造前的 `ListItem.onClick` 完全一致：
          // ① 记当前章号（**全书目录**下标，不是过滤后的序号）② 跳章 ③ 关弹窗
          this.bookData.durChapterIndex = index
          this.jumpToCatalogItem(item)
          this.readerCatalogDialog?.close()
        }
      }),
      autoCancel: true,
      // ── 位置：偏下但**不贴底**（2026-09-23 用户选择「改成偏下（离底边留一掌）」）──────────
      // 证据：`alignment?: DialogAlignment`（`custom_dialog_controller.d.ts:104`，@since 7），
      //   枚举原文「Vertical bottom alignment.」= `DialogAlignment.Bottom`；
      //   `offset?: Offset`（同文件 @since 7）官方原文
      //   「Offset of the dialog box relative to the alignment position.」
      //   ⇒ 底部对齐后再把整个面板上移 `CATALOG_DIALOG_BOTTOM_GAP` vp（留白见该常量注释）。
      alignment: DialogAlignment.Bottom,
      offset: { dx: 0, dy: -CATALOG_DIALOG_BOTTOM_GAP },
      width: '92%',
      // ⚠️ **刻意不写 height**：弹窗高度改由**内容节点**决定
      //    （`ReaderCatalogDialog` 根 Column 的 `.height(...)`：不输入 560 / 输入中 440），
      //    这样键盘弹起时才能把面板**收矮**，给顶部留出摄像头安全区。
      //    证据①：`custom_dialog_controller.d.ts:126`「If the width and height of the dialog box
      //      are not set, the dialog box automatically adapts its width to the grid system and its
      //      height to the custom content node.」
      //    证据②：同文件 :26-30 的 class 级 NOTE —— 系统键盘避让只保证"塞得进键盘上方"
      //      （「it reduces its height to fit」），**不会**替我们留顶部安全区。
      //      真机截图实测（2026-09-23）：面板固定 560vp + 键盘弹起 ⇒ 顶边 ≈ −28vp，压住摄像头。
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `ReaderCatalogDialog`
      // 弹窗出入场：弹簧令牌（理由见 `listenDialog` 处的注释）
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    })
    DialogHost.openIf(this.readerCatalogDialog)
  }

  /**
   * 打开**书签**弹窗（2026-10-13 拆分出来，与目录完全独立）。
   *
   * ── 与目录弹窗的三点已知异同（都是刻意的）──────────────────────────────────
   * ① **没有搜索栏**：搜索针对目录章节名（「搜索不变」指的是目录那套照旧）；
   * ② **右侧「顶部 / 定位 / 底部」竖向 dock 保留**（用户明确要求两个弹窗都有），
   *    在本书签列表里作用于书签行，语义见 `ReaderBookmarkDialog.BookmarkDock()`；
   * ③ 面板高度常量与目录弹窗**共用一份**（`CATALOG_PANEL_HEIGHT`）⇒ 两窗等高。
   *
   * ⚠️ 同样**每次打开新建控制器**（理由同上：options 不支持动态更新）。
   * 关闭动作：点书签由 `jumpToBookmark()` 内部收尾（其含"章节已不存在"早退分支，
   *   早退时**不关窗**），与拆分前行为一致。
   */
  openBookmarkDialog(): void {
    this.readerBookmarkDialog = new CustomDialogController({
      builder: ReaderBookmarkDialog({
        bookName: this.bookData.bookName,
        currentChapterIndex: this.bookData.durChapterIndex,
        totalChapterNum: this.bookData.totalChapterNum,
        colorMode: this.colorMode,
        onPickBookmark: (row: BookmarkRow): void => {
          // `jumpToBookmark()` 内部自带"章节已不存在"的早退分支（早退时**不关**弹窗），
          // 关窗动作也留在那边，保证与拆分前行为一致。
          this.jumpToBookmark(row)
        }
      }),
      autoCancel: true,
      // 位置/宽度/底色/动效与目录弹窗**逐项一致**：两个弹窗是一对，观感必须同一套。
      alignment: DialogAlignment.Bottom,
      offset: { dx: 0, dy: -CATALOG_DIALOG_BOTTOM_GAP },
      width: '92%',
      cornerRadius: 20,
      customStyle: false,
      // ★ 2026-11-02：不设 `systemMaterial`（理由见 `listenDialog` 那一段）；底色见 `ReaderBookmarkDialog`
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    })
    DialogHost.openIf(this.readerBookmarkDialog)
  }

  /**
   * 打开听书面板。
   *
   * ⚠️ 这里**只负责"置位 + open()"**：控制器建在 `listenDialog` 字段的初始化器里，
   *   原因见那段注释（`$xxx` 在普通方法里不会变成 @Link，会直接崩）。
   */
  openListenDialog(): void {
    // ── PuraX 外屏：听书面板不可达（2026-10-24）──────────────────────────────
    // 外屏 dock 已没有听书格（见 `Tabs` 的 `outerMinimal` 分支），这里再兜一道：
    // 防止任何残留路径（如快速听书快捷方式在外屏拉起）把面板弹出来。
    if (this.outerMinimal) {
      return
    }
    this.isShowListen = true
    DialogHost.openIf(this.listenDialog)
  }

  /**
   * 底部页签条的**单个页签内容**（真 Tabs 的 `tabBar` builder）。
   *
   * `action` = **动作 id**（0=目录 1=听书 2=日/夜/自由 3=设置），
   * `pos` = **页签位置**（未解锁时听书格缺失，pos 与 action 不再相等）。
   * 点按由每个图标自己的 `onClick` → `dispatchBarAction(action)` 派发（见下）。
   *
   * ── 2026-09-25 全部换成 SymbolGlyph（用户要求「四个图标不全都是 symbol，请使用 symbol」）──
   * 符号名全部在 SDK 符号表
   *   `…\Sdk\23\previewer\common\resources\entry\resources.txt` 查得（沿用本工程
   *   "表里的 name == `sys.symbol.<name>` 后缀" 的核名规则，不猜名字）：
   *   `list_bullet`(目录) / `book_badge_speaker`(听书：书+喇叭) /
   *   `sun_max`(日) `moon`(夜) `paintpalette`(自由，工程已用) / `gearshape`/`gearshape_fill`(设置)。
   * ── 点击动效 ──
   *   `.scale()` + `runJellyClick` 三段式Q弹（2026-09-25 二次调优：系统内置
   *   ScaleSymbolEffect 节奏定死、真机实测太慢，借参考工程同款实现，见 UiMotion）。
   *   设置格保留 `gearshape ↔ gearshape_fill` 的替换动效表达"面板开着"（状态语义）。
   */
  @Builder
  ReaderBarItem(action: number, pos: number) {
    Column() {
      if (action === 0) {
        SymbolGlyph($r('sys.symbol.list_bullet'))
          .fontSize(24)
          .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
          .scale({ x: this.barScale[pos], y: this.barScale[pos] })
      } else if (action === 1) {
        // ── 书签格（2026-10-13 新增）────────────────────────────────────────
        // 符号名已核：`sys.symbol.bookmark` / `bookmark_fill` 都在 SDK 符号表
        // （`sysResource.js` 实测 `bookmark: 125831605` / `bookmark_fill: 125831606`）。
        // 用**空心** bookmark：本格是"打开书签列表"，不是"当前页是否已加书签"的
        // 状态指示 —— 后者是右上角那个图标（`bookmarkIcon()`），两处语义不同，别混。
        SymbolGlyph($r('sys.symbol.bookmark'))
          .fontSize(24)
          .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
          .scale({ x: this.barScale[pos], y: this.barScale[pos] })
      } else if (action === 2) {
        SymbolGlyph($r('sys.symbol.book_badge_speaker'))
          .fontSize(24)
          .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
          .scale({ x: this.barScale[pos], y: this.barScale[pos] })
      } else if (action === 5) {
    // ── 外屏翻页档位格（2026-11-06，仅外屏出现在 dock）──────────────
    //   符号 rectangle_split_2x1 已在 SDK 符号表核实存在（sysResource.js 命中）。
    //   点击在「无动画 <-> 上下」之间切；外屏只保留这两档。
    SymbolGlyph($r('sys.symbol.rectangle_split_2x1'))
      .fontSize(24)
      .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
      .scale({ x: this.barScale[pos], y: this.barScale[pos] })
  } else if (action === 3) {
        // ── 三模式图标（2026-09-26 用户要求加「自由」）────────────────────────
        // 沿用改造前的**「显示目标」**约定（见下段注释）：日间时显示「夜间」、
        // 夜间时显示「自由」、自由时显示「日间」。想改成"显示当前模式"
        // 只需把 `nextReaderMode()` 换成 `readerMode()`（一处两行）。
        if (this.nextReaderMode() === 2) {
          SymbolGlyph($r('sys.symbol.paintpalette'))
            .fontSize(24)
            .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
            .scale({ x: this.barScale[pos], y: this.barScale[pos] })
        } else if (this.nextReaderMode() === 1) {
          SymbolGlyph($r('sys.symbol.moon'))
            .fontSize(24)
            .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
            .scale({ x: this.barScale[pos], y: this.barScale[pos] })
        } else {
          SymbolGlyph($r('sys.symbol.sun_max'))
            .fontSize(24)
            .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
            .scale({ x: this.barScale[pos], y: this.barScale[pos] })
        }
      } else {
        // 设置格：保留"面板开着 = 实心"的状态表达（对齐改造前 fill 图标行为），
        // 动效走 ReplaceSymbolEffect（状态一变播替换动画），点击另有 Q弹缩放。
        SymbolGlyph(this.gearIcon())
          .fontSize(24)
          .fontColor([this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)'])
          .symbolEffect(new ReplaceSymbolEffect(), this.isShowContentSetting ? 1 : 0)
          .scale({ x: this.barScale[pos], y: this.barScale[pos] })
      }
      Text(this.readerBarLabel(action))
        .fontColor(this.colorMode == 0 ? 'rgba(248, 249, 250, 1)' : 'rgba(19, 19, 19, 1.00)')
    }
    .justifyContent(FlexAlign.Center)
    .height('100%')
    // 每格等分胶囊宽度（原 `Tabs` / `HdsTabs` 的页签就是等分；`outerMinimal` 的 3 格同理会等分 3 份）
    .layoutWeight(1)
    .clickEffect(UiMotion.CLICK)
    // ★★ 动作**由每个图标自己派发**（2026-09-23 真机修复）★★
    //   不要改回 `Tabs.onTabBarClick()`：真机实测一次点击它**会派发多次，且第一个
    //   派发的 index 恒为 0** ⇒ 点"听书/设置"弹出来的都是目录（用户两轮反馈）。
    //   为什么 builder 内部收得到点击：本工程 `pages/Index.ets:207-212` 就在 tabBar
    //   builder 里挂了 `LongPressGesture` 且真机有效 ⇒ 命中测试正常到达 builder 内容。
    .onClick(() => {
      Haptics.tap();
      // Q弹缩放只弹被点的这一格（数组整体重赋值确保 @State 观察到变化）
      runJellyClick((v: number) => {
        const s = this.barScale.slice();
        s[pos] = v;
        this.barScale = s;
      })
      this.dispatchBarAction(action)
    })
  }

  /**
   * 底部 dock 的**动作序列**（2026-10-24 PuraX 外屏新增）。
   *
   * 正常（内屏 / 手机 / 平板 / 2in1）：`[0,1,2,3,4]` = 目录/书签/听书/日夜/设置 ——
   *   **与改动前的 5 格逐一对应，顺序完全一致**。
   * 外屏：`[0,1,3]` = 目录/书签/日夜（去掉听书 2 与设置 4）。
   *
   * ⚠️ 返回的是**动作 id**，页签位置由 `ForEach` 的下标 `i` 提供 ——
   *   两套编号语义不同（见 `ReaderBarItem` 注释），别合并。
   */
  /**
   * 外屏翻页档位（2026-11-06）：`auto` / `flip` / `curl` / `scroll` / `none`。
   *
   * 为什么要独立一份：内屏用户的档位存 `readMode`（`@State`），外屏如果直接覆盖它，
   * 切回内屏就丢设置。⇒ 外屏只写 `outerReadMode`（AppStorage 镜像），
   * **有效档位** = `auto` 时用内屏档位，否则用外屏选择。这就是"同一组数据 + 投影"。
   */
  // ⚠️ 用实例字段而不是 AppStorage：AppStorage 键有硬预算（审计 ratchet 只许降，当前 80）。
  //    持久化留待与外屏其它偏好一起收口（同一个 Preferences 文件），不影响折叠切换（切形态不重建本页）。
  @State outerReadMode: string = 'none'

  /** 进入外屏前记下的内屏档位（`auto` 恢复用） */
  private normalReadMode: number = -1

  /** 外屏有效档位（number，喂 `switchReadMode`） */
  private effectiveOuterReadMode(): number {
    // 外屏只保留自绘两档（ReaderKit 两档在 326vp 窗口显示不完整，见 cycleOuterReadMode 注释）
    return this.outerReadMode === 'scroll' ? READ_MODE_SCROLL : READ_MODE_NONE
  }

  /** 把有效档位真正下发（听书中强制无动画，退出时由 TTS 链路恢复） */
  private applyOuterReadMode(): void {
    if (!this.outerMinimal || this.ttsState !== 'stopped') {
      return
    }
    const want: number = this.effectiveOuterReadMode()
    if (want !== this.readMode) {
      // 表单驱动（内屏→外屏）⇒ 绕过锚点，原地交接当前位置（2026-11-29）
      this.switchReadMode(want, true)
    }
  }

  /** dock 第 5 格：在 自动 → 横滑 → 仿真 → 上下 → 无动画 之间循环 */
  private cycleOuterReadMode(): void {
    // 听书中档位被锁在无动画，循环按钮不生效（否则用户会以为坏了）
    if (this.ttsState !== 'stopped') {
      this.getUIContext().getPromptAction().showToast({ message: '听书中已锁定无动画' })
      return
    }
    // 外屏只保留自绘两档（用户拍板）：ReaderKit 两档在 326vp 窗口显示不完整（真机日志实证 ChapterView loadDataFailed），
    // 所以外屏不再跟随内屏，只在 上下 <-> 无动画 之间切。
    const order: string[] = ['none', 'scroll']
    const cur: number = order.indexOf(this.outerReadMode)
    const next: string = order[(cur < 0 ? 0 : cur + 1) % order.length]
    this.outerReadMode = next
    Haptics.tap()
    this.applyOuterReadMode()
  }

  private barActions(): number[] {
    return this.outerMinimal ? [0, 1, 3, 2, 5] : [0, 1, 2, 3, 4]
  }

  /**
   * 底部页签条文案（与改造前 `Grid` 里的 `Text` 一致）。
   *
   * ⚠️ 入参是**动作 id**（不是页签位置）：第 2 格（日/夜/自由）沿用改造前的
   * **「显示目标」**约定 —— 日间时写「夜间」、夜间时写「自由」、自由时写「日间」。
   */
  private readerBarLabel(action: number): string {
    if (action === 0) {
      return '目录'
    }
    if (action === 1) {
      return '书签'
    }
    if (action === 2) {
      return '听书'
    }
    if (action === 3) {
      return this.readerModeName(this.nextReaderMode())
    }
    // 外屏翻页档位格（2026-11-06）：显示**当前**档位，点一下在 无动画 <-> 上下 之间切。
    //   ⚠️ 之前这里掉到 `return '设置'` 兜底，所以外屏第 5 格一直写着「设置」。
    if (action === 5) {
      return this.outerReadMode === 'scroll' ? '上下' : '无动画'
    }
    return '设置'
  }

  /**
   * 底部页签条的**动作分发**（0=目录 1=听书 2=日夜 3=设置）。
   *
   * 逻辑**原样搬自**改造前那四个 `GridItem` 的 `onClick`（行为未改）。
   * ⚠️ 调用方**只有** `ReaderBarItem()` 里每个图标自己的 `onClick` ——
   *    **不要**改回 `Tabs.onTabBarClick()`：真机实测（2026-09-22 两轮反馈）：
   *    一次点击 `onTabBarClick` 会派发多次，且**第一个派发的 index 恒为 0**，
   *    ⇒ 点"听书/设置"弹出来的都是目录。
   */
  private dispatchBarAction(index: number): void {
    hilog.info(0x0000, 'testTag', 'readerBarAction: index=%{public}d', index)
    // ── PuraX 外屏：听书(2) / 设置(4) 两个动作不可达（2026-10-24）──────────────
    // dock 在外屏只渲染 0/1/3 三格，正常点不到这两格；这里兜一道，
    // 保证"即使有人改错了 tabBar 配置"也不会在外屏弹出听书面板/设置面板。
    if (this.outerMinimal && index === 4) {
      return
    }
    // ── 外屏第 5 格：翻页档位循环（2026-11-06）──────────────────────────────
    //   档位取值沿用 `outerReadMode`：auto / flip / curl / scroll / none，
    //   auto = 跟随内屏选择（默认）。听书中由 `applyOuterReadMode()` 锁定无动画。
    if (index === 5) {
      this.cycleOuterReadMode();
      return;
    }
    if (index === 0) {
      // 目录（**2026-10-13 拆分后只剩目录**，书签见下面 index===1）—— @CustomDialog
      this.openCatalogDialog()
    } else if (index === 1) {
      // 书签（2026-10-13 从目录弹窗独立出来的第二个弹窗）
      this.openBookmarkDialog()
    } else if (index === 2) {
      // 听书面板（@CustomDialog，见 `openListenDialog()`）
      // 2026-11-06 外屏（用户拍板方案 A）：外屏**不新起听书**，只能跟随内屏已开始的会话。
      //   · 已在播 ⇒ 复用迷你条同一个入口 `miniBarPrimary()`（暂停/续播/回进度语义一致）
      //   · 未开始 ⇒ 提示回内屏开始（外屏没有听书面板，别让用户点了没反应）
      if (this.outerMinimal) {
        if (this.ttsState === 'stopped' || !this.listeningThisBook()) {
          this.getUIContext().getPromptAction().showToast({ message: '请在内屏开始听书' })
          return
        }
        Haptics.tap()
        this.miniBarPrimary()
        return
      }
      this.openListenDialog()
    } else if (index === 3) {
      // ── 三模式循环：日间 → 夜间 → 自由 → 日间（2026-09-26 加上「自由」）──────────
      // 起因（用户原话）：「我们设置一个背景色之后…如果点击日间或者夜间切换，就没了，
      //   这次设置就丢了」；解决方案是用户提的：「增加一个模式，日间，夜间，**自由**」。
      // ⚠️ 2026-10-08 语义收口：切日/夜**只切模式 + 摆标准白/黑**，"自由那一套"（`on/r/g/b/
      //   texId/customTexId/bgHex/fontHex/blur*`）在记录里**一个字节都不动**
      //   （旧实现顺手清 `bgTexId/bgCustomId` 并把字色写成黑/白落盘 ⇒ 材质与自定义字色真丢），
      //   按回「自由」由 `enterFreeMode()` → `applyFreeAppearance()` 原样摆回来。
      //
      // 过渡动效依据（保留改造前的取证）：`animateTo(value: AnimateParam, event: () => void)`
      //   （`…\ets\api\@ohos.arkui.UIContext.d.ts:4703`，`@since 10`）官方 @param 原文：
      //   「Closure function that displays the animation. The system automatically inserts
      //     the transition animation if the state changes in the closure function.」
      // 本页大量 `.fontColor(this.colorMode == 0 ? … : …)` / `.fillColor(…)` 都由 `colorMode` 派生，
      // 包进闭包后**颜色会插值过渡**。
      // `setPageConfig` 留在闭包外面（它触发 ReaderKit 重新排版，不该参与动画）——
      // 由 `setStandardMode()` / `applyFreeColor()` 各自负责调用。
      const next = this.nextReaderMode()
      if (next === 2) {
        // 自由：把**用户那一套**（背景家族 + 自定义字色）摆回来（首次没记录就以当前
        // 看到的颜色为起点）。
        // ⚠️ 这一支**刻意不包 `animateTo`**：`enterFreeMode()` 里会 `setPageConfig`
        //   （ReaderKit 重排版）与 `syncAbilityColorMode()`（`ctx.setColorMode()`
        //   一次**系统级重涂**）。把系统级重涂放进动画闭包里正是本工程反复记过的
        //   "屏闪"成因（见 `ReaderPage3.aboutToAppear` 尾部的延迟块注释）
        //   ⇒ 底色本来就是整页换，硬切反而干净。
        this.customBgPrevTheme = this.settingState.themeColor
        this.customBgPrevFont = this.settingState.fontColor
        this.customBgPrevNight = this.settingState.nightMode
        this.enterFreeMode()
      } else {
        // 日/夜：颜色会插值过渡（`.fontColor/.fillColor` 都由 `colorMode` 派生）。
        // `setPageConfig` 留在闭包外面：它触发 ReaderKit 重新排版，不该参与动画。
        this.getUIContext().animateTo(UiMotion.motionParam(), () => {
          this.colorMode = next === 0 ? 0 : 1
          this.settingState.nightMode = next === 0
          this.settingState.fontColor = next === 0 ? '#ffffff' : '#000000'
          this.settingState.themeColor = next === 0 ? '#202224' : '#FFFFFF'
        })
        // 收口：模式落盘（`mode` = 0/1，自由那一套原样保留）、Ability 配色、
        // `setPageConfig` 都在这里，且都在动画闭包之外。
        this.setStandardMode(next === 0)
      }
    } else {
      // 设置面板（@CustomDialog，见 `settingDialog` 字段 + `openSettingDialog()`）
      this.toggleSettingDialog()
    }
  }

  /**
   * 「设置」开关（2026-09-23 从"翻 `isShowContentSetting` 换胶囊内容"改成"开/关弹窗"）。
   *
   * 改造前：`this.isShowContentSetting = !this.isShowContentSetting`
   *   ⇒ 只是把底栏胶囊里的**进度行换成设置行** ⇒ 没有出入场、没有遮罩（用户真机反馈）。
   * 现在：设置内容搬进 `@CustomDialog`（默认遮罩 + 弹簧 + 顶栏同款显式底色），
   *   `isShowContentSetting` 退化为**纯图标态**（实心/空心），不再影响布局。
   */
  private toggleSettingDialog(): void {
    // ── PuraX 外屏：设置面板不可达（2026-10-24）──────────────────────────────
    // 用户口径：「设置模块」取消。外屏 dock 已没有设置格（见 `Tabs` 的 `outerMinimal` 分支），
    // 这里再兜一道，防止任何残留路径把设置面板弹出来。
    if (this.outerMinimal) {
      return
    }
    if (this.isShowContentSetting) {
      this.isShowContentSetting = false
      this.settingDialog?.close()
      // ★ 2026-11-01：面板关闭后再重申一次系统栏状态（切档就在这个面板里操作，
      //   见 `switchReadMode` 里的同一段注释）。幂等，不碰避让/配色。
      this.applyReaderSystemBar()
    } else {
      this.isShowContentSetting = true
      this.logThemeProbe('open-setting');
      DialogHost.openIf(this.settingDialog)
    }
  }

  // `sourceView()` / `purificationView()` / `DialogString()` 三个 @Builder 已于 2026-09-21 删除 ——
  // 它们的**唯一调用点**在底栏「换源 / 净化」注释块里，随该块一起移除后即为不可达代码。

  // ---------- 沉浸听读（可选模式）：自绘章节窗口 + 句内高亮在文字内部 ----------
  /**
   * **在听的是不是手里这本书**（2026-10-09 新增，用户 bug 修复）。
   *
   * 真机 bug 原文：「我在听神墓，但是我点击鬼墓，显示的效果还是神墓…
   *   然后在鬼墓中点击关闭听书，直接黑屏」。
   * 根因：`TtsEngine` / 沉浸层是**全局**的，与"当前打开哪本书"无关
   *   ⇒ 任何一本书只要引擎在播就进沉浸听读，渲染的还是**另一本**的正文。
   *
   * 判据：`ListenSession.bookUrl()`（开播时落的 bookUrl）与本页的 `bookData.bookUrl` 相等。
   * `bookUrl` 为空时一律判 false（绝不用"空 == 空"误判成同一本）。
   */
  private listeningThisBook(): boolean {
    if (!ListenSession.isActive()) {
      return false;
    }
    // ① 首选：**书 id**（数据库主键数字，不受路径归一化/空白影响）
    const myId: number = this.bookData.id ?? -1;
    if (myId >= 0 && ListenSession.bookId() === myId) {
      return true;
    }
    const listeningUrl: string = ListenSession.bookUrl();
    const myUrl: string = this.bookData.bookUrl ?? '';
    // ② 次选：bookUrl 精确比对（trim）
    if (listeningUrl.length > 0 && myUrl.length > 0
      && listeningUrl.trim() === myUrl.trim()) {
      return true;
    }
    // ③ 兜底：按书名比（听 A 打开 A → 沉浸；听 A 打开 B → 普通，语义仍成立）
    const listeningTitle: string = ListenSession.bookTitle();
    const myTitle: string = this.bookData.bookName;
    const byName: boolean = listeningTitle.length > 0 && listeningTitle === myTitle;
    if (byName) {
      // 诊断：记住是哪一级命中的，真机上据此判断判据是否退化
      hilog.warn(0x0000, 'testTag',
        'listeningThisBook by NAME (id=%{public}d/%{public}d url=%{public}s/%{public}s title=%{public}s)',
        myId, ListenSession.bookId(), listeningUrl, myUrl, myTitle);
    }
    return byName;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 自绘阅读层：上下滚动（第三档）+ 无动画（第四档）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 当前是否处于「上下滚动」阅读方式。
   *
   * 三道门禁都必须是**排除项**：
   *  · PDF：正文是整页图（`ReadPageComponent` 渲染），滚动它没有意义，只能原地缩放；
   *  · `.doc` 仅预览：压根没有正文；
   *  · 转换失败：有错误卡要显示。
   *
   * ⚠️ 2026-10-26：本方法保持**只认滚动档**，不要改成 `isSelfDrawnModeOn()`。
   *   两者语义不同（滚动 vs 分页-自绘），误合并会把滚动的横轴手势、
   *   沉浸层关闭条件等一堆分支带偏。需要"两种自绘"时请用下面那个。
   */
  private scrollModeOn(): boolean {
    return this.readMode === READ_MODE_SCROLL
      && !this.previewOnlyBody
      && this.prepError.length === 0;
  }

  /**
   * 当前是否处于「无动画」阅读方式（2026-10-26 新增第四档）。
   *
   * 门禁与滚动档**逐项相同**（PDF / .doc 预览 / 转换失败都不支持）——
   * 理由：无动画是把正文按页切开自绘，PDF 的正文是整页图、.doc 压根没正文。
   * 注：PDF 当前走独立页 `PdfViewerPage`（`FormatFlags.FMT_PDF_USE_PDFVIEW = true`），
   * 本章根本不会出现在本页；这两道门是给「关掉 PdfView 回退旧方案」留的保险。
   */
  private noAnimModeOn(): boolean {
    return this.readMode === READ_MODE_NONE
      && !this.previewOnlyBody
      && this.prepError.length === 0;
  }

  /**
   * 当前是否处于**任一自绘阅读层**（滚动 / 无动画）。
   *
   * 用途：凡是"引擎的页不算数、位置由自绘层上报"的地方都用它
   * （`pageShow` 早退、`requestLocate` 分流、`currentPosition`、接续微调…）。
   * 但凡涉及**手势轴向 / 沉浸层关闭**这类与"滚动"强绑定的判断，仍用 `scrollModeOn()`。
   */
  private selfDrawnModeOn(): boolean {
    return this.scrollModeOn() || this.noAnimModeOn();
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 左右点按互换（2026-11-09 新增，用户需求）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 当前是否由**我们**接管"左右点按"（只对 ReaderKit 的仿真/横滑两档有意义）。
   *
   * 为什么必须接管：ReaderKit 的点按翻页整块在原生组件内部，SDK/官方文档**没有任何**
   * 方向或点击区配置（`ReaderSetting` 13 字段、`ReaderComponentController` 全部方法、
   * `ReadPageComponent` 两个参数都没有；`flipMode` 只能选仿真/横滑）。
   * 所以换方向只能：父级 `priorityGesture(TapGesture)` 抢在本组件之前识别
   * （官方《多层级手势事件》原文「当父组件以 priorityGesture 的形式绑定手势时，
   *  父组件所绑定的手势优先级高于子组件…子组件的点击手势不会触发」），
   * 再由本页调 `flipPage(isNext)` 让引擎照常出翻页动效。
   *
   * 关闭条件（任一命中即不接管 = 行为与改造前完全一致）：
   *   · 开关关（默认）；
   *   · 自绘两档（上下/无动画）：触摸分区归自绘层，父级手势会把它抢走 ⇒ 必须让位；
   *   · 仅预览 / 转换中 / 转换失败：没有可翻的正文；
   *   · dock 展开：此时屏幕被菜单层的 `Blank` 盖住，且要保证菜单内的按钮照旧可点。
   */
  private tapSwapTakeover(): boolean {
    return this.tapSwapOn
      && !this.selfDrawnModeOn()
      && !this.previewOnlyBody
      && this.prepError.length === 0
      && this.prepText.length === 0
      && !this.isShowSetting;
  }

  /**
   * `priorityGesture` 的手指档位：接管时 1；否则 9 = **永不识别**。
   * `fingers: 9` 是工程既有的"关手势"做法（见 bmPull 的 `fingers: this.isShowSetting ? 9 : 1`、
   * 以及 `ReaderPageNoAnim` 的 `gestureEnabled` 注释）——单指/双指都触发不了，等价于没挂。
   */
  private tapSwapFingers(): number {
    return this.tapSwapTakeover() ? 1 : 9;
  }

  /** 点击分区宽度（vp）：内容 Stack 满宽 = 窗口宽（`windowWidth` 单位 px，见 WindowAbility） */
  private tapZoneWidthVp(): number {
    const w: number = this.windowWidth > 0 ? this.windowWidth : 0;
    return w > 0 ? w / densityVp() : 0;
  }

  /**
   * ReaderKit 两档的点击接管回调（只有 `tapSwapTakeover()` 为真时手势才会被识别）。
   *
   * 分区与自绘档**同源**（左 32% / 中 36% / 右 32%，见 `ReaderPageNoAnim` 的触摸分区）；
   * 互换后：左 1/3 = 下一页、右 1/3 = 上一页、中 1/3 = 唤出 dock（与改造前一致）。
   * ⚠️ 左右对调是**本开关的语义**，不是把引擎的方向改了 —— 引擎只负责"按给定方向翻"。
   */
  private onReaderKitTapZone(e: GestureEvent): void {
    if (!this.tapSwapTakeover()) {
      return;
    }
    // ⚠️ 不要写 `GestureEvent["fingerList"]`：ArkTS 禁用索引访问类型（`arkts-no-aliases-by-index`），
    //    这里靠推断即可（同款写法见 `ReaderPageNoAnim` 的 `onBodyLongPress`）。
    const fl = e.fingerList;
    const xVp: number = fl.length > 0 ? fl[0].localX : 0;
    const wVp: number = this.tapZoneWidthVp();
    const ratio: number = wVp > 0 ? xVp / wVp : 0.5;
    Haptics.tap();
    if (ratio < 0.32) {
      // 互换后：左 1/3 = 下一页
      this.flipByReaderKitTap(true);
    } else if (ratio > 0.68) {
      // 互换后：右 1/3 = 上一页
      this.flipByReaderKitTap(false);
    } else {
      // 中 1/3 = 唤出 dock（与改造前 onClick 的行为一致）
      this.isShowSetting = true;
    }
  }

  /**
   * 走引擎翻页（与音量键翻页同一条通道：`ReaderKeyTurn.attachReader` 里也是 `flipPage(isNext)`）。
   * 引擎未就绪（开场转场中/排版中）时会抛错——静默忽略本次，与音量键的做法一致。
   */
  private flipByReaderKitTap(isNext: boolean): void {
    try {
      this.readerComponentController.flipPage(isNext);
      hilog.info(0x0000, 'testTag', 'tapSwap: flipPage next=%{public}s', isNext ? 'true' : 'false');
    } catch (e) {
      // 引擎未就绪，忽略
    }
  }

  /** 读本书记忆的阅读方式（按书持久化；PDF 强制回分页） */
  private loadReadMode(): void {
    // ★ 2026-11-29 形态双记录（用户问题3）：先定"当前形态属于哪个存储档"再取键。
    //   展开档（G态/PuraXMax类，无仿真）与标准档（单屏 + M态双屏，共用）各记各的；
    //   展开档无记忆时默认横滑（用户口径："标准态选仿真，展开后因为没有仿真了，
    //   默认变成横滑"）。
    this.readModeSlotExpanded = this.isPhoneExpandedNoSim();
    const m: number = this.readSlotLegalMode();
    this.readMode = m;
    // 分页两档要和引擎的 `flipMode` 对齐（滚动/无动画档不改它，保留上次的分页偏好）
    // 2026-11-04（S2-c 第七批）：属**装载期派生** —— 来源是持久位/默认值推出的 `m`，
    //   方向仍是"来源 → 模型"，再由模型同步回快照（写反会让引擎拿到旧的翻页方式）。
    if (m === READ_MODE_FLIP_CURL || m === READ_MODE_FLIP_SLIDE) {
      this.settingState.flipMode = m === READ_MODE_FLIP_SLIDE ? '1' : '0';
    }
    hilog.info(0x0000, 'testTag', 'readMode loaded: %{public}d (flipMode=%{public}s slot=%{public}s)',
      m, this.settingState.flipMode, String(this.readModeSlotExpanded));
    // 无动画档要吞掉系统侧滑返回（见 `ReaderSession.publishReadModeFlag` 注释）
    this.session.publishReadModeFlag(this.readMode === READ_MODE_NONE);
  }

  /**
   * 手机是否处于「展开无仿真」形态（G态 / PuraXMax 类，2026-11-29 新增）。
   * 与 `isNonPhoneLandscape()` 的手机分支同源（`hasOrientationButton` 单一通路），
   * 但数据源**优先 AppStorage 窗口宽高**（aboutToAppear 早期 @StorageLink 字段
   * 可能未同步，见进书方向锁同款教训）。平板 / 2in1 恒 false（保持旧的单键行为）。
   * M 态双屏（712×776，比例 1.09 不过 1.3 门槛）⇒ false ⇒ **跟随标准档**（用户口径）。
   */
  private isPhoneExpandedNoSim(): boolean {
    if (deviceInfo.deviceType !== 'phone') {
      return false;
    }
    const w: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const h: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    if (!(w > 0 && h > 0)) {
      return false;
    }
    const d: display.Display = display.getDefaultDisplaySync();
    const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
    return FoldForm.hasOrientationButton(deviceInfo.deviceType, w / den, h / den);
  }

  /** 当前形态档的持久化键：标准档 = 旧键（历史值不迁移），展开档 = 旧键 + `_x` */
  private readModeStorageKey(): string {
    const base: string = `${READ_MODE_KEY_PREFIX}${this.bookData.bookName}`;
    return this.readModeSlotExpanded ? `${base}_x` : base;
  }

  /**
   * 读**当前档位键**里的阅读方式并做合法性收敛（loadReadMode 与形态切换共用）。
   * 展开档无记忆默认**横滑**（用户口径）；标准档无记忆沿用 flipMode 推导（旧行为）。
   */
  private readSlotLegalMode(): number {
    const fallback: number = this.readModeSlotExpanded
      ? READ_MODE_FLIP_SLIDE
      : (this.settingState.flipMode === '1' ? READ_MODE_FLIP_SLIDE : READ_MODE_FLIP_CURL);
    let m: number = fallback;
    try {
      m = PreferencesUtil.getSync(this.readModeStorageKey(), fallback) as number;
    } catch (e) {
      m = fallback;
    }
    // 合法值集合（2026-10-26：加第四档「无动画」）
    if (m !== READ_MODE_FLIP_CURL && m !== READ_MODE_FLIP_SLIDE
      && m !== READ_MODE_SCROLL && m !== READ_MODE_NONE) {
      m = READ_MODE_FLIP_CURL;
    }
    // （PDF 读模式回落已随 R3 删除）
    // 2026-10-31：EPUB/MOBI/AZW3 等只保留原生两档（仿真/横滑）；老书存过 2/3 ⇒ 回落到横滑。
    // 听书内部仍可程序化进无动画（`switchReadMode(READ_MODE_NONE)` 不经过这里）。
    if (!this.selfDrawnFormatAllowed() && (m === READ_MODE_SCROLL || m === READ_MODE_NONE)) {
      hilog.info(0x0000, 'testTag', 'readMode: 非TXT不支持自绘阅读（%{public}d），回落到横滑', m);
      m = READ_MODE_FLIP_SLIDE;
    }
    return m;
  }

  /** 落盘阅读方式（写入**当前形态档**的键 —— 双记录互不覆盖的关键） */
  private saveReadMode(m: number): void {
    const name: string = this.bookData.bookName;
    if (name === undefined || name === null || name.length === 0) {
      return;
    }
    try {
      PreferencesUtil.putSync(this.readModeStorageKey(), m);
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'saveReadMode failed');
    }
  }

  /**
   * 2026-10-31：只有 TXT 提供「上下 / 无动画」；EPUB/MOBI/AZW/AZW3 只保留原生仿真/横滑。
   * 听书不受影响：`enterListenMode()` 内部仍程序化切 `READ_MODE_NONE`（用户看不到/调不了）。
   */
  private selfDrawnFormatAllowed(): boolean {
    return extOf(this.bookData.bookUrl ?? '') === '.txt';
  }

  /**
   * 「平板族形态」的 TXT 阅读方式是否**去掉仿真档**。
   *
   * ── 口径演进 ──────────────────────────────────────────────────────────────
   *   · 2026-10-31：非手机 + **横屏** 时去仿真（平板竖屏保留）；
   *   · 2026-11-27：三折叠全展开（G 态）视同非手机，再走横屏判定；
   *   · 2026-11-28 **真机口径升级（当前有效）**：G 态与 PuraX Max 类长方形展开态
   *     **任何方向**都去仿真 —— 首轮真机验证发现旧口径在 G 态**竖持/竖屏默认态**
   *     仍露出仿真（用户原话：「三折叠全展开下不应该有仿真翻页方式」，
   *     PuraX Max 展开竖屏默认态同样残留）。
   *
   * ── 判定单一通路 ──────────────────────────────────────────────────────────
   *   手机上"平板族形态"直接复用**横竖屏按钮的显示形态集合**
   *   （`FoldForm.hasOrientationButton('phone', …)` = G 态 ∪ PuraXMax 类双门槛）——
   *   按钮出现在哪、仿真就去到哪，两个口径天然一致，不另造第二套判定。
   *   平板 / 2in1 保持 2026-10-31 口径（横屏才去，竖屏保留），用户未要求变更。
   */
  private isNonPhoneLandscape(): boolean {
    const w: number = this.windowWidth > 0 ? this.windowWidth : this.settingState.viewPortWidth;
    const h: number = this.windowHeight > 0 ? this.windowHeight : this.settingState.viewPortHeight;
    if (deviceInfo.deviceType === 'phone') {
      // 手机：平板族形态（G 态 / PuraX Max 类）⇒ 任何方向去仿真；其余（单屏/M 态窄窗）保留
      if (!(w > 0 && h > 0)) {
        return false;
      }
      const d: display.Display = display.getDefaultDisplaySync();
      const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
      return FoldForm.hasOrientationButton(deviceInfo.deviceType, w / den, h / den);
    }
    // 平板 / 2in1：横屏才去仿真（2026-10-31 拍板，不变）
    return w > 0 && h > 0 && w > h;
  }

  /**
   * 设置面板「阅读方式」选项：非 TXT 只显示 横滑/仿真（顺序与 `READ_MODE_OPTIONS` 一致）。
   * 2026-10-31 用户拍板：**手机以外 + 横屏** 时 TXT 去掉「仿真」，只留 横滑 / 上下 / 无动画。
   */
  private readModeOptions(): number[] {
    if (this.selfDrawnFormatAllowed()) {
      if (this.isNonPhoneLandscape()) {
        return [READ_MODE_FLIP_SLIDE, READ_MODE_SCROLL, READ_MODE_NONE];
      }
      return READ_MODE_OPTIONS;
    }
    return [READ_MODE_FLIP_SLIDE, READ_MODE_FLIP_CURL];
  }

  /** 当前档位若已不在可选列表里（例如平板横屏去掉了仿真），退到横滑。 */
  private ensureReadModeAvailable(): void {
    // ★ 2026-11-29 形态双记录（用户问题3）：展开档/标准档发生切换时 ——
    //   旧档的值一直写在旧档键里（`saveReadMode` 恒写当前档键，互不覆盖），
    //   这里翻档位、读出新档记忆并走 `switchReadMode` 重通路（引擎/面板/落盘全同步，
    //   这正是"UI 横滑但翻页仍仿真"脱节的正解）。M 态双屏 isPhoneExpandedNoSim()=false
    //   ⇒ 跟随标准档（用户口径确认共用）。听书期间不切（无动画锁死），档位记忆仍翻转。
    //   触发时机：窗口稳定后的 `@Watch` 路径（本方法唯一调用点），窗口尺寸已收敛，
    //   档位判定用的是稳定值。
    if (deviceInfo.deviceType === 'phone') {
      const expandedNow: boolean = this.isPhoneExpandedNoSim();
      if (expandedNow !== this.readModeSlotExpanded) {
        this.readModeSlotExpanded = expandedNow;
        const m: number = this.readSlotLegalMode();
        hilog.info(0x0000, 'testTag',
          'readMode slot -> expanded=%{public}s, load %{public}d (cur %{public}d)',
          String(expandedNow), m, this.readMode);
        if (m !== this.readMode && this.ttsState === 'stopped') {
          // 表单驱动（折叠形态档切换）⇒ 绕过锚点，原地交接当前位置（2026-11-29）
          this.switchReadMode(m, true);
        }
        return;
      }
    }
    if (!this.readModeOptions().includes(this.readMode)) {
      // 表单驱动（档位合法性兜底）⇒ 绕过锚点（2026-11-29）
      this.switchReadMode(READ_MODE_FLIP_SLIDE, true);
    }
  }

  /**
   * 切换阅读方式（0=仿真 1=横滑 2=上下滚动）。
   *
   * ── 进度怎么做到"不丢" ──────────────────────────────────────────────────
   * 三种方式共用一套坐标 `(spine, 块节点, 字符)`：
   *  · 分页 → 滚动：把当前 `pageRange`（页首）交给滚动视图当初始位置；
   *  · 滚动 → 分页：把滚动上报的 `(scrollSpine, scrollNode)` 交给 `requestLocate()`，
   *    由它 `startPlay(spine, domPos)` 让引擎翻到同一段。
   * ⇒ 来回切都在同一段上，不存在"切一次跳一章"。
   */
  /**
   * 切换阅读方式（0=仿真 1=横滑 2=上下滚动）。
   *
   * ── 进度怎么做到"不丢" ──────────────────────────────────────────────────
   * 三种方式共用一套坐标 `(spine, 块节点, 字符)`：
   *  · 分页 → 滚动：把当前 `pageRange`（页首）交给滚动视图当初始位置；
   *  · 滚动 → 分页：把滚动上报的 `(scrollSpine, scrollNode)` 交给 `requestLocate()`，
   *    由它 `startPlay(spine, domPos)` 让引擎翻到同一段。
   * ⇒ 来回切都在同一段上，不存在"切一次跳一章"。
   *
   * ── `keepCurrentPosition`（2026-11-29 用户问题"展开/折叠后进度变了"）────────
   *   `false`（默认）= 用户主动点选 ⇒ 沿用书签锚点语义（没翻页前切档回到锚点进度）；
   *   `true` = **表单驱动**的切档（折叠形态切换 / 内外屏切换 / 档位合法性兜底）
   *   ⇒ **绕过锚点、原地交接当前位置**。锚点是"进页那一刻"的位置，用户在外屏
   *   滚动/翻页后锚点早已过时（日志实锤：xt2 08:02:31 展开瞬间，目标被锚点
   *   node=12 顶掉，用户实际读到 node=6 ⇒ 进度回跳）。形态变化不是用户操作，
   *   "跟着软件状态走" ⇒ 位置必须原地保持。
   */
  private switchReadMode(next: number, keepCurrentPosition: boolean = false): void {
    if (next === this.readMode) {
      return;
    }
    // ⚠️⚠️ 听书模式**锁死无动画**（2026-10-27 用户实测的漏网之鱼）
    // ──────────────────────────────────────────────────────────────────────
    // 漏洞现场：横滑档开听书 → 自动切到无动画 → 此时在设置里还能手动切回横滑
    //   ⇒ 页面回到 ReaderKit，而听书高亮走的是**旧的栅格色块方案**（`hlBands`），
    //     既不跟手也不沉浸，等于把已经淘汰的实现又顶上来。
    // 约定：听书期间只有「无动画」是合法档位。
    //   · 用户点其它档 ⇒ 直接失败 + 提示（不静默改，避免"点了没反应"）；
    //   · 退出听书时 `exitListenMode()` 会自己调本方法还原原档，
    //     那一刻 `ttsState` 已被 `onState('stopped')` 置回，不会撞上这道拦截。
    if (this.ttsState !== 'stopped' && next !== READ_MODE_NONE) {
      try {
        this.getUIContext().getPromptAction().showToast({
          message: '听书模式固定使用无动画，关闭听书后会自动切回'
        });
      } catch (e) {
        // toast 失败不影响拦截
      }
      hilog.info(0x0000, 'testTag', 'switchReadMode blocked by listen mode: %{public}d → %{public}d',
        this.readMode, next);
      return;
    }
    // （PDF 切档拦截已随 R3 删除）
    const prev: number = this.readMode;
    this.readMode = next;
    this.saveReadMode(next);
    // 切档后立刻刷新"是否要吞掉系统侧滑返回"的标志（见 `ReaderSession.publishReadModeFlag` 注释）
    this.session.publishReadModeFlag(this.readMode === READ_MODE_NONE);
    hilog.info(0x0000, 'testTag', 'switchReadMode %{public}d → %{public}d', prev, next);
    // ★ 2026-11-01 修「切换动画档后状态栏冒出来且不消失」：
    //   系统栏显隐原先**只在进页那一刻**下发一次（`aboutToAppear` 的延迟块）与
    //   内外屏切换时下发（`onOuterMinimalChanged`）。切档会重建 ReaderKit/自绘层，
    //   期间系统栏被重置回“显示”后**没有任何代码再藏回去** ⇒ 开关是关的也照样露出来。
    //   这里重申一次不变量：**阅读页在栈顶 ⇒ 系统栏按开关隐藏**。
    //   `applyReaderSystemBar()` 是幂等的（只发 `setWindowSystemBarEnable`，
    //   不碰避让冻结与 Ability 配色），重复调用无副作用。
    this.applyReaderSystemBar();

    const prevSelf: boolean = prev === READ_MODE_SCROLL || prev === READ_MODE_NONE;
    const nextSelf: boolean = next === READ_MODE_SCROLL || next === READ_MODE_NONE;
    // ★ 书签锚点（2026-10-31）：用户没主动翻页前，切档一律回到书签进度。
    //   ⚠️ 2026-11-29：表单驱动的切档（keepCurrentPosition=true）**绕过锚点**——
    //   折叠/展开/内外屏切换不是用户操作，锚点（进页位置）早已过时，
    //   覆盖当前位置 = 用户看到的"展开或折叠后进度变了"（xt2 日志实锤）。
    const useAnchor: boolean = this.anchorValid && this.anchorSpine >= 0
      && !keepCurrentPosition;
    if (useAnchor) {
      hilog.info(0x0000, 'testTag',
        'switchReadMode: use bookmark anchor spine=%{public}d node=%{public}d',
        this.anchorSpine, this.anchorNode);
    }

    if (nextSelf && !prevSelf) {
      // ── 分页 → 自绘层（滚动 / 无动画）：以"当前页首"为起点 ──────────────────
      // 两档共用同一段算法：坐标同源，只是交给不同的自绘层当初始位置。
      const r = this.session.pageRange;
      // ★ 终态：分页档位置也住在 `live*`（`pageShow` 持续更新），不再读
      //   `localBookDurChapterPos` —— 后者已降级为"仅入口输入/镜像输出"的边界投影。
      let spine: number = r !== null ? r.spine : this.liveSpine;
      let node: number = r !== null ? r.startNode : this.liveNode;
      // ⚠️ 反"往回跑"：刚从自绘层切过来、且当前页仍覆盖我们上次请求的那一段 ⇒ 用它。
      //    （理由与实测数据见 `pagedRestoreSpine` 字段注释）
      if (r !== null && this.pagedRestoreSpine === r.spine && this.pagedRestoreNode >= 0
        && this.rangeCovers(r, this.pagedRestoreNode, 0)) {
        node = this.pagedRestoreNode;
        hilog.info(0x0000, 'testTag',
          'switchReadMode: keep requested node %{public}d (page start was %{public}d)',
          node, r.startNode);
      }
      this.pagedRestoreSpine = -1;
      this.pagedRestoreNode = -1;
      // ★ 锚点优先于"当前页首"：书签在 [44..46] 页首，切到无动画时不能被 42 页首顶掉
      if (useAnchor) {
        spine = this.anchorSpine;
        node = this.anchorNode;
      }
      // ⚠️ 2026-10-27 同时交接**字符偏移**：
      //   只给段号时，新档会落到「该段**起始**的那一页」；而分页档的页首常常是
      //   「上一页延续下来的半段」⇒ 切到无动画后显示的是上一页（用户反馈的观感）。
      //   带上 `r.startChar` 才能落到「包含页首那个字」的同一页。
      this.scrollInitChar = useAnchor ? Math.max(0, this.anchorChar)
        : Math.max(0, r !== null ? r.startChar : 0);
      // ★ 2026-12-01 自查修正：切档时**同步对齐 `liveChar`**。
      //   否则「切到自绘档 → 还没收到第一次位置上报就退出」时，
      //   `persistFinalPosition` 走自绘分支读到的是**上一段会话残留的 liveChar**
      //   ⇒ 退出重进落到错误的段内位置。`scrollInitChar` 是"输入给自绘层"，
      //   `liveChar` 是"当前真实位置"，两者在交接这一刻必须同值。
      this.liveChar = this.scrollInitChar;
      // 终态：`liveSpine/liveNode/liveChar` 是**唯一**位置真理（分页/自绘共用）
      this.liveSpine = spine;
      this.liveNode = node;
      // 交接本身是程序行为：给锚点一个 500ms 宽限，首次位置上报不会被误判成"用户滚动"
      this.lastNavMs = Date.now();
      if (next === READ_MODE_SCROLL) {
        this.scrollInitSpine = spine;
        this.scrollInitNode = node;
        this.scrollInitSerial++;
      } else {
        this.noAnimInitSpine = spine;
        this.noAnimInitNode = node;
        this.noAnimInitSerial++;
      }
      // 分页侧的定位/搜索全部作废（否则迟到的 pageShow 会把状态又写回去）
      this.session.locateTarget = null;
      this.session.flipSearch = null;
      if (this.locateTimer >= 0) {
        clearTimeout(this.locateTimer);
        this.locateTimer = -1;
      }
      this.clearHighlight();
    } else if (!nextSelf && prevSelf) {
      // ── 自绘层 → 分页：让引擎定位到自绘层的位置 ────────────────────────────
      if (next === READ_MODE_FLIP_CURL || next === READ_MODE_FLIP_SLIDE) {
        // 2026-11-04（S2-c 第七批）：运行期 = 模型为准 → 快照（必须在下行边界出口之前）
        this.settingState.flipMode = next === READ_MODE_FLIP_SLIDE ? '1' : '0';
        try {
          this.readerComponentController.setPageConfig(this.settingForBoundary());
        } catch (e) {
          hilog.warn(0x0000, 'testTag', 'switchReadMode setPageConfig failed');
        }
        const nm: string = this.bookData.bookName;
        if (nm !== undefined && nm !== null && nm.length > 0) {
          PreferencesUtil.putSync(`ReaderSetting_${nm}`, this.settingForBoundary());
        }
      }
      // 自绘层 → 分页：让引擎定位到自绘位置。
      // ⚠️ 先把 `pageRange` 清空：`requestLocate()` 会先判"目标是否已在当前页内"，
      //    而此刻的 pageRange 还是**自绘层的可视范围**，不清就会误判"已可见"而跳过翻页。
      let spine: number = this.liveSpine;
      let node: number = this.liveNode;
      // ★ 锚点优先：自绘层页首（42）不能把书签节点（44）顶掉
      if (useAnchor) {
        spine = this.anchorSpine;
        node = this.anchorNode;
      }
      // 记住这次请求落位的那一段：切回自绘层时优先用它，避免"每往返一次退一页"
      // （实测与机理见 `pagedRestoreSpine` 字段注释）
      this.pagedRestoreSpine = spine;
      this.pagedRestoreNode = node;
      this.session.pageRange = null;
      this.requestLocate(spine, node, useAnchor ? this.anchorChar : 0, true, true);
    } else if (nextSelf && prevSelf) {
      // ── 自绘层 ↔ 自绘层（滚动 ⇄ 无动画）──────────────────────────────────
      // 同一套坐标、同一份版式 ⇒ 直接把现有位置交给目标层即可，**不碰引擎**。
      // 这正是用户要的"天然自然过渡"：两边版式参数由同一批方法算出，页边界由同一套
      // `EngineLines` 行数据切，所以落在同一段上，不跳。
      let spine: number = this.liveSpine;
      let node: number = this.liveNode;
      if (useAnchor) {
        spine = this.anchorSpine;
        node = this.anchorNode;
        this.scrollInitChar = Math.max(0, this.anchorChar);
      }
      // ★ 2026-12-01 终态：切档后立即把 `live*` 对齐成**交接后的真实起点**。
      //   为什么要同时写 spine/node/char 三个：`live*` 是唯一真理，
      //   "切档 → 新层还没上报 → 用户退出"这段窗口里，`persistFinalPosition`
      //   只能读到 `live*`；只对齐 char 会让 spine/node 停在切换前的旧值。
      this.liveSpine = spine;
      this.liveNode = node;
      this.liveChar = Math.max(0, this.scrollInitChar);
      if (next === READ_MODE_SCROLL) {
        this.scrollInitSpine = spine;
        this.scrollInitNode = node;
        this.scrollInitSerial++;
      } else {
        this.noAnimInitSpine = spine;
        this.noAnimInitNode = node;
        this.noAnimInitSerial++;
      }
      hilog.info(0x0000, 'testTag',
        'switchReadMode: self-drawn handover spine=%{public}d node=%{public}d', spine, node);
      // 交接本身是程序行为：给锚点一个 500ms 宽限
      this.lastNavMs = Date.now();
    } else {
      // ── 分页 → 分页（0↔1）：只改引擎 flipMode ─────────────────────────────
      if (next === READ_MODE_FLIP_CURL || next === READ_MODE_FLIP_SLIDE) {
        // 2026-11-04（S2-c 第七批）：运行期 = 模型为准 → 快照（必须在下行边界出口之前）
        this.settingState.flipMode = next === READ_MODE_FLIP_SLIDE ? '1' : '0';
        try {
          this.readerComponentController.setPageConfig(this.settingForBoundary());
        } catch (e) {
          hilog.warn(0x0000, 'testTag', 'switchReadMode setPageConfig failed');
        }
        const nm: string = this.bookData.bookName;
        if (nm !== undefined && nm !== null && nm.length > 0) {
          PreferencesUtil.putSync(`ReaderSetting_${nm}`, this.settingForBoundary());
        }
      }
    }
    this.updateHighlight();
  }

  /** 自绘层首屏已上屏 ⇒ 撤掉「正在排版…」占位（滚动 / 无动画共用） */
  /**
   * 阅读器底部 dock —— **顶栏同款自绘胶囊**（2026-11-02 定案，删掉 `HdsTabs` 与原生 `Tabs` 两个分支）。
   *
   * ── 为什么改成这样（用户真机反复验证 + 代码取证）──────────────────────────────
   * 顶栏是**唯一从来不被污染**的控件，它的实现就是答案：纯 ArkUI 节点 + 显式颜色 ——
   * `this.colorMode == 0 ? 'rgba(31, 31, 31, 0.86)' : 'rgba(250, 250, 250, 0.90)'`。
   * 它**不读** `NightMode.isDarkSurface()`、**不用**系统材质 ⇒ 既跟阅读器日/夜间，
   * 又不会被「全局亮暗 / 一镜到底转场」带偏，且在四档阅读方式里都正常显示。
   * 而 `HdsTabs` 的 bar 底色与 `gradientMask` 蒙层默认值都跟随**全局主题**
   * （官方默认蒙层 浅 `#CCF1F3F5` / 深 `#99000000`，且「蒙层高度不可设置为 0」）
   * ⇒ 「系统暗 + 阅读器亮」时必然被系统带成暗色。
   * 这里用的**就是顶栏那两个色值**（用户认可的观感基准，不要自创色值）。
   *
   * ── 纯色半透明 ⇒ 仿真/横滑档也画得出来（写清，别再走回材质）──────────────────
   * 那两档的正文是 `ReadPageComponent` 的 XComponent surface。**采不到 surface 内容**的是
   * 「材质 / 模糊 / gradientMask」这类需要采样背景的效果；纯色半透明不需要采样，直接合成在
   * surface 之上 ⇒ 顶栏已证明（它在四档里都正常）。
   * ⇒ 这一版同时解决了「仿真 / 横滑档 dock 看不到底板」的历史问题。
   *
   * ── 几何（逐项对齐原 `HdsTabsFloatingStyle`，观感不偏移）──────────────────────
   *   · `.height(READER_BAR_HEIGHT)`（60）+ `.borderRadius(30)` + `.clip(true)` ⇒ 半高胶囊；
   *   · 左右各 16vp（原 `barSideMargin: 16`）⇒ `.width('calc(100% - 32vp)')`（父 Column 居中）；
   *   · 底部留 `bottomRectHeight + READER_BAR_BOTTOM_GAP`（原 `barBottomMargin`）；
   *   · 5 个图标项仍由 `barActions()` + `ReaderBarItem(a, i)` 渲染，**交互一行未改**
   *     （点击仍由每个图标自己的 `onClick` 派发，见 `ReaderBarItem` 的注释）。
   *
   * `calc` 取证：documentId `API参考/ArkUI_方舟UI框架/ArkTS组件/通用属性/布局与边框/尺寸设置/ts-universal-attributes-size`
   *   「从API version 10开始，该接口支持calc计算特性」，官方示例
   *   `.size({ width: 'calc(50% + 50vp)', height: 'calc(50%)' })`（% 与 vp 混算）。
   * ⚠️ 不要改成 `width('100%')` + 左右 margin：同文档 margin 一节原文「设置组件的外边距属性。
   *    在计算位置时外边距视为组件大小的一部分」⇒ 100% 再加 32vp 会横向溢出。
   */
  @Builder
  readerDockBar() {
    Row() {
      ForEach(this.barActions(), (a: number, i: number) => {
        this.ReaderBarItem(a, i)
      }, (a: number) => 'readerbar-' + a)
    }
    .height(READER_BAR_HEIGHT)
    // 左右各留 16vp（原 `HdsTabsFloatingStyle.barSideMargin: 16`）
    .width('calc(100% - 32vp)')
    .borderRadius(30)
    .clip(true)
    // ★ 与顶栏**完全相同的两个色值**（`ReaderPage3` 顶栏胶囊那两行）
    .backgroundColor(this.colorMode == 0
      ? 'rgba(31, 31, 31, 0.86)'
      : 'rgba(250, 250, 250, 0.90)')
    // 底部留白：系统底部安全区 + 与顶栏同口径的 10vp 间隙
    .margin({ bottom: this.bottomRectHeight + READER_BAR_BOTTOM_GAP })
    .transition(TransitionEffect.move(TransitionEdge.BOTTOM).animation(UiMotion.transitionParam()))
  }
  /**
   * 折叠形态识别 + 切换保护（2026-11-01，官方 pta-multi-device-screen-diff）。
   *
   * · 识别：display.getFoldStatus() 初值 + display.on('foldStatusChange') 持续更新；
   *   只用来说明“当前是否悬停态”（官方：折叠监听只用于功能适配，**不用于布局**）。
   * · 保护：形态切换瞬间窗口会连续抖动（foldStatusChange → foldDisplayModeChange →
   *   windowSizeChange），期间**推迟一次重排**，避免多次 setPageConfig/重章造成卡顿或
   *   “切到一半”的中间态。保护窗口 500ms，之后由 windowSizeCb 正常补一次。
   */
  private registerFoldWatch(): void {
    try {
      this.foldHover = display.getFoldStatus() === display.FoldStatus.FOLD_STATUS_HALF_FOLDED;
    } catch (e) {
    }
    this.foldStatusCb = (s: display.FoldStatus): void => {
      this.foldHover = s === display.FoldStatus.FOLD_STATUS_HALF_FOLDED;
      this.foldGuardUntil = Date.now() + 500;
      hilog.info(0x0000, 'testTag',
        'foldStatusChange status=%{public}d hover=%{public}s guard=500ms',
        s as number, this.foldHover ? 'Y' : 'N');
    };
    try {
      display.on('foldStatusChange', this.foldStatusCb);
      hilog.info(0x0000, 'testTag', 'foldStatusChange subscribed, hover=%{public}s',
        this.foldHover ? 'Y' : 'N');
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'foldStatusChange subscribe failed');
    }
  }
  private onSelfDrawnReady(): void {
    if (!this.firstPageReady) {
      this.firstPageReady = true;
      hilog.info(0x0000, 'testTag', 'selfDrawn: 首屏已上屏，撤掉排版占位');
    }
    // ★ 2026-11-01 版式探针（真机取证）：把自绘矩形的全部输入打出来，
    //   用于解释"同一套 vp 常量在 PuraX / 平板上首行仍偏低"这类跨设备差异。
    try {
      const dv: number = densityVp();
      hilog.info(0x0000, 'testTag',
        'LAYOUTPROBE mode=%{public}d vp=%{public}sx%{public}s density=%{public}s topInset=%{public}s bottomInset=%{public}s topRect=%{public}s bottomRect=%{public}s infoPos=%{public}d calibTopPx=%{public}s',
        this.readMode,
        (dv > 0 ? this.settingState.viewPortWidth / dv : 0).toFixed(2),
        (dv > 0 ? this.settingState.viewPortHeight / dv : 0).toFixed(2),
        dv.toFixed(3),
        scrollTopInsetVp().toFixed(2),
        scrollBottomInsetVp().toFixed(2),
        this.topRectHeight.toFixed(2),
        this.bottomRectHeight.toFixed(2),
        this.infoWinPos,
        this.calibTopPx.toFixed(1));
      hilog.info(0x0000, 'testTag',
        'FONTPROBE rk: name=%{public}s path=%{public}s weight=%{public}d size=%{public}s lh=%{public}s | sd: family=%{public}s path=%{public}s lhFp=%{public}s',
        this.settingState.fontName,
        this.settingState.fontPath,
        this.settingState.fontWeight,
        this.settingState.fontSize.toFixed(2),
        this.settingState.lineHeight.toFixed(3),
        scrollFontFamily(this.projectSetting()),
        this.scrollFontPath(),
        scrollLineHeightFp(this.projectSetting()).toFixed(2));
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'LAYOUTPROBE failed');
    }
  }

  /**
   * 自绘层（滚动 / 无动画）上报"可视首段/末段" ⇒ 写回全工程唯一坐标。
   *
   * 这是**自绘档下的 `pageShow` 等价物**：下面这一串调用与 `registerPageShow()` 里
   * 分页分支做的事一一对应（目录号跟随、书签图标、读完判定、进度落库、双端同步），
   * 所以自绘档下书签/TTS 跟随/统计/双端同步**无需任何改动**就能工作。
   *
   * ⚠️ 两档共用本方法：上报的语义完全一样（"当前可视首段/末段"），
   *    差别只在触发时机 —— 滚动是 `onScrollIndex`，无动画是"换页后"。
   */
  private onSelfDrawnPos(spine: number, node: number, endNode: number,
    startChar: number, endChar: number): void {
    if (!this.selfDrawnModeOn()) {
      return;
    }
    // ⚠️⚠️ 2026-10-26 修「无动画档右滑把书划走 / 页面被关闭」的**真正根因** ⚠️⚠️
    //
    // 真机日志原文（`Documents\日志` 17:13:52.005，紧跟在一次翻页点击之后）：
    //   `FIX THIS APPLICATION ERROR: @Component 'ReaderPage3': State variable 'bookData'
    //    has changed during render! It's illegal to change @Component state while build
    //    (initial render or re-render) is on-going. Application error!`
    //
    // 机理：本方法的调用方是**自绘组件的位置上报**，而它有两个非事件型触发点：
    //   ① `@Watch('onPageReqChange')`（点右侧 1/3 / 音量键 ⇒ 父页 `scrollPageReq++`）——
    //      `@Watch` 回调**运行在状态更新的渲染周期内**；
    //   ② `onAreaChange`（首帧/换页后布局）—— 运行在**布局阶段**。
    //   两者都在"渲染/布局进行中"，而下面这一串会写 `this.bookData`（`durChapterTitle`）
    //   与 `this.session.pageRange` 等 `@State` ⇒ ArkUI 判为非法 → Application error → 页面被拆。
    //   向右滑（回上一页）更容易跨章回退、命中 `durChapterTitle` 重新赋值 ⇒ 只有右滑复现，
    //   与用户描述「从右向左正常、从左向右误触关闭」完全吻合。
    //
    // 修法：把这一串**整体挪出渲染帧**（`setTimeout(0)` = 下一个宏任务，此时
    //   build/layout 已结束，写 @State 合法）。进度落盘本来就是节流的（`SCROLL_PERSIST_GAP_MS`），
    //   推迟一帧对「退出重进的位置」「书签」「双端同步」都没有可感知影响。
    //   ⚠️ 不要改回同步调用 —— 那不是"偶发"，是必现的非法状态写入。
    const delaySpine: number = spine;
    const delayNode: number = node;
    const delayEnd: number = endNode;
    const delayStartChar: number = startChar;
    const delayEndChar: number = endChar;
    setTimeout((): void => {
      this.applySelfDrawnPos(delaySpine, delayNode, delayEnd, delayStartChar, delayEndChar);
    }, 0);
  }

  /**
   * `onSelfDrawnPos()` 的**实际落库部分**（必须在渲染帧之外运行，见上方注释）。
   *
   * 拆成独立方法是为了让"何时写状态"与"写什么"分开：
   * 调用方只允许经 `setTimeout(0)` 进来。
   */
  private applySelfDrawnPos(spine: number, node: number, endNode: number,
    startChar: number, endChar: number): void {
    if (!this.selfDrawnModeOn()) {
      return;
    }
    this.liveSpine = spine;
    this.liveNode = node;
    // ★ 2026-12-01 进度重构（步骤 2）：自绘档的**字符偏移权威更新点**。
    //   这是"用户此刻可看到的首字"的唯一真值来源（两个自绘层 `reportAt` 都传真值：
    //   `ReaderPageNoAnim.ets:691` / `ReaderScrollView.ets:863` 的 `charFrom`）。
    //   ⚠️ 必须在这里写（而不是只在切档时写 `scrollInitChar`）：
    //     `scrollInitChar` 是"交给自绘层的输入"，滚动之后就不再有意义了。
    this.liveChar = Math.max(0, Math.floor(startChar));
    const range: PageRange = {
      spine: spine, startNode: node, startChar: Math.max(0, startChar),
      // endChar 兜底：上报方没给（<=0）时仍用「到段尾」的大值，避免页末段被误判出页
      endNode: endNode >= node ? endNode : node,
      endChar: endChar > 0 ? endChar : Number.MAX_SAFE_INTEGER
    };
    this.session.pageRange = range;
    // 书签锚点：用户主动滚动/翻页后新页不再覆盖锚点 ⇒ 释放（程序定位后的 1.5s 内不释放）
    if (this.anchorValid && Date.now() - this.lastNavMs > 500
      && !this.rangeCovers(range, this.anchorNode, this.anchorChar)) {
      this.anchorValid = false;
    }
    // 全书页码（纯估算方案 A）：自绘层位置变了也刷新，只做算术
    this.refreshBookPageNo();
    // 目录号跟随（滚动跨章时标题/滑杆跟着走）
    this.syncCatalogIndex(spine);
    this.bookData.durChapterTitle =
      this.CatalogList.getData(this.bookData.durChapterIndex)?.catalogName ?? this.bookData.durChapterTitle;
    this.syncBookmarkState();
    this.session.checkFinished(this.bookData);
    this.session.persistReadProgress(this.bookData);
    this.writeWebSyncAnchors();
    // ★ 2026-12-01 进度重构（步骤 3）：自绘档的**位置权威更新点**统一走 ProgressStore。
    //   一次 `save` 同时完成：内存立即更新 + RDB 按 PERSIST_GAP_MS 节流写。
    //   取代了两条并存通路：
    //     · `ReaderPosMemory.remember(...)`（写内存，TTL 5min 且无条件优先于磁盘）
    //     · 下面那段 `persistScrollProgress`（自己再 putSync 一遍 Preferences）
    //   ⚠️ 节流节奏与原 `SCROLL_PERSIST_GAP_MS` 同值（ProgressStore 内部 PERSIST_GAP_MS=1200），
    //     所以"落盘频率"与重构前一致，不引入可感知行为变化。
    // 终态：位置真理 `live*` 已在方法开头更新，这里把同一份坐标交给 ProgressStore
    //   （内存立即更新 + RDB 按 1200ms 节流写）。不再有"两份坐标谁新"的问题。
    ProgressStore.save(this.bookData.bookName, spine, node, Math.max(0, startChar));
    // 手动滚动 ⇒ 暂停自动跟随（与分页模式的 followSuspended 同一语义：
    // 用户自己翻走了就别把他拽回去；点浮条「回到朗读」立即解除）
    //
    // ⚠️ 必须叠加「最近没发起过跳转」这道时间窗，否则**自动跟随会把自己挂起**：
    //   `autoFollowTts()` → `requestLocate()` → 滚动视图 `scrollToIndex` 是**动画**滚动，
    //   动画中间帧的可视范围本来就不含朗读段 ⇒ 这里会判成"用户手动滚走了"，
    //   置 `followSuspended = true`，而 `autoFollowTts()` 首行就是 `if (followSuspended) return`
    //   ⇒ 跟随从此彻底停摆（真机表现为"读着读着就不跟了"）。
    //   1500ms 覆盖动画时长 + 一次回调间隔，足够区分"程序滚动"与"用户滚动"。
    const navRecently: boolean = Date.now() - this.lastNavMs < 1500;
    if (!navRecently && TtsEngine.getState() === 'playing' && !this.followSuspended) {
      const seg = TtsEngine.currentSegment();
      if (seg !== null && (seg.spineIndex !== spine
        || seg.nodeIndex < node || seg.nodeIndex > range.endNode)) {
        this.followSuspended = true;
        hilog.info(0x0000, 'testTag',
          'follow: suspended by manual scroll (view=[%{public}d#%{public}d..%{public}d], audio=%{public}d#%{public}d)',
          spine, node, range.endNode, seg.spineIndex, seg.nodeIndex);
      }
    }
    // 媒体（2026-11-26 补）：自绘档（滚动 / 无动画）的**按章扫描入口**。
    //
    // ── 为什么必须补在这里（用户实测抓到的真问题）
    //   `scanChapterMedia()` 原先只挂在 `pageShow` 上，而 `pageShow` 在自绘档
    //   **开头就 return 了**（见 `registerPageShow` 里 `selfDrawnModeOn()` 那段早退）。
    //   后果有两面：
    //     ① 从分页档切到滚动档后，`bookMedia` 停在**上一章**的媒体上
    //        ⇒ 纯文字章照样显示右下角图标，点开才说"本章没有动图、音频或视频"
    //        —— 用户原话：「没有的话就隐藏这个图标，便于直观认知哪一页有素材」；
    //     ② 直接在滚动档进书，则**永远不扫描**，有素材的章也没有图标。
    //   ⇒ 自绘档的位置权威更新点就是本方法，扫描挂在这里与分页档口径一致。
    //
    // ⚠️ 扫描器自带三道护栏（同章不重扫 / handler 身份校验 / 回来再验章号），
    //   这里**每次**滚动事件调用是安全的：`mediaSpine === spine` 会立刻早退，
    //   单章扫描实测 ≈6ms 且是异步，不会卡滚动。
    this.scanChapterMedia(spine);
    // 应用接续（2026-10-24）：**每次**滚动事件都刷新接续态。
    // ⚠️ 不能挂在 `persistScrollProgress()` 里 —— 那个被 `SCROLL_PERSIST_GAP_MS`
    //   节流，快速滚动时接续会上报旧位置（真机日志 01:18:00 实证：上报成了章首）。
    //   这里只写 AppStorage（微秒级、不落盘），不需要节流。
    this.session.publishContinueState(this.publishFacts());
  }

  /**
   * ══════════════════════════════════════════════════════════════════════════
   * **全工程唯一的「当前位置」出口**（2026-10-24 新增）
   * ══════════════════════════════════════════════════════════════════════════
   *
   * ── 为什么必须有它 ────────────────────────────────────────────────────────
   * 本页的"当前位置"曾经有**三套表示、三套更新时机**，任何新功能接进来都要先
   * 猜"该读哪一个"——接续功能就因此踩坑（真机日志 01:18:00：滚动模式上报成了章首）。
   *
   * | 状态 | 更新时机 | 能否代表"用户此刻在哪" |
   * |---|---|---|
   * | `scrollSpine` / `scrollNode` | 滚动模式**每次**滚动事件（`onScrollPos` 开头） | ✅ 滚动模式**实时**位置 |
   * | `bookData.localBookDurChapterPos` | 分页模式每次 `pageShow`；滚动模式只在**节流**落盘时 | ⚠️ 滚动模式是**滞后**值 |
   * | `pageRange` | 两种模式都更新，但是**页范围**不是单点 | ⚠️ 只适合"目标是否在页内"判断 |
   *
   * ── 谁应该调它 ────────────────────────────────────────────────────────────
   * 任何"需要知道用户此刻读到哪儿"的功能，**一律调本方法**，不要直接读上面三个字段：
   * · 应用接续（`publishContinueState`）✅ 已迁移
   * · 书签新增 / 双端同步锚点 / 阅读统计 / TTS 回跳
   *   （这些目前各自读 `pageRange` 或 `localBookDurChapterPos`，**属历史实现**，
   *     行为已验证，暂不强改；但**新增功能必须走本方法**。）
   *
   * ── 分模式取值 ────────────────────────────────────────────────────────────
   * · **自绘层（滚动 / 无动画）**：读 `scrollSpine` / `scrollNode`（实时，未被节流）
   * · **分页模式**：读 `localBookDurChapterPos`（`pageShow` 每翻一页就更新，够实时）
   * · 两者都拿不到 ⇒ 兜底 `pageRange` 的页首；再不行 ⇒ `(0,0,0)`
   *
   * ⚠️ 不要在这里做节流/缓存：调用方语义就是"要此刻的准确位置"。
   *
   * 2026-11-04（P3 批 A-3）：方法体（纯投影）搬到 `common/reader/ReaderProgressIo.ets`
   *   的 `currentPosition()`，本页只留上面这份口径说明与调用点。
   */

  // 2026-11-04（P3 批 A-5）：`publishContinueState` / `publishListenState` /
  //   `publishContinueStateWith` 三个**接续态发布**方法已搬到
  //   `common/reader/ReaderSession.ets`（连"带什么 / 不带什么 / 为什么必须报 readMode"注释一起搬）。
  //   本页 3 处调用点（`pageShow` / `onScrollPos` 尾部 / TTS `onSentence`）位置与时机原样，
  //   只改成 `this.session.publishContinueState(this.publishFacts())` 这种显式入参写法。
  //
  //   `publishFacts()` 是本页新增的**唯一**入参打包处（把 `@State` 与自绘层实时位置
  //   在同一时刻读成 `PublishFacts`）；本页仍是这些事实的**唯一真源**。

  /**
   * 出站发布用的页面事实快照（P3 批 A-5）。
   *
   * 只做"当次调用读到的值"打包，**不是**第二份状态：`@State bookData` 在 `aboutToAppear`
   * 会被整体替换（`:4202` / `:4203`），所以绝不把它交给 `ReaderSession` 持有。
   */
  private publishFacts(): PublishFacts {
    return {
      book: this.bookData,
      setting: this.projectSetting(),
      readMode: this.readMode,
      selfDrawn: this.selfDrawnModeOn(),
      scrollSpine: this.liveSpine,
      scrollNode: this.liveNode,
      // 2026-12-01 进度重构（步骤 2）：接续上报也要带真实字符偏移，
      // 否则对端 `domPos` 的 char 恒 0、落到「该段起点那一页」。
      scrollChar: this.liveChar,
      bookmarksJson: this.continueBookmarksJson
    };
  }

  /**
   * 刷新**接续用的书签快照**（2026-11-09）。
   *
   * 与 `syncBookmarkState()` 分工：那个刷的是"当前页书签图标亮不亮"（单页区间），
   * 这个刷的是"整本书有哪些书签"（跨设备迁移用）。两者数据源同一条窄口 `BookmarkPorts`。
   * 失败一律吞掉并把快照置空 —— 接续少带书签是**降级**，不能因此拖坏翻页主链。
   */
  private async refreshContinueBookmarks(): Promise<void> {
    const name: string = this.bookData.bookName ?? '';
    if (name.length === 0) {
      this.continueBookmarksJson = '';
      return;
    }
    try {
      const rows: BookmarkRow[] = await BookmarkPorts.list();
      this.continueBookmarksJson = ContinueBookmarks.serialize(rows, name);
    } catch (e) {
      this.continueBookmarksJson = '';
      hilog.warn(0x0000, 'ContinueBm', 'refresh failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /**
   * 接续参数**一次性消费**（2026-11-09）：把 `continue*` 从路由参数对象上抹掉。
   *
   * 依据：`temp`（`:4800`）与 `this.initParam`（`:492`）是**同一个对象引用**，
   * 且 `Index.appRoutes()` 用的是 `pushPath({param})` 存下来的那个对象 ⇒ 在这里写入
   * 等于把"栈里那份参数"改掉，后续重建拿到的是**已消费**版本。
   *
   * 三条收益（都是可观测的）：
   * ① 重建不再重放源端外观（日/夜、字色、主题色、背景图）与接续落点；
   * ② `continueFlipMode` 不会每次重建都覆写一遍 `ReaderMode_<书名>`（那是持久位）；
   * ③ 日志只剩一条 `consumeContinueParams: cleared`，可用来区分"首次接续 / 重建"。
   *
   * 回退方式：删掉本方法的调用点（`aboutToAppear` 里那一行 `this.consumeContinueParams(temp)`）
   * 即退回 2026-11-09 之前的行为；本方法无其它调用方，留着也无副作用。
   */
  private consumeContinueParams(p: ReaderRouteParam): void {
    if (p === undefined || p === null) {
      return;
    }
    // 判据用"核心两字段都在"：真正的接续 payload 一定同时带 spine 与 nightMode
    // （Index 侧逐字段赋值，缺省也会写成 0/false），非接续进入两者都是 undefined。
    if (p.continueSpine === undefined && p.continueNightMode === undefined) {
      return;
    }
    p.continueSpine = undefined;
    p.continueDomPos = undefined;
    p.continueNode = undefined;
    p.continueChar = undefined;
    p.continueFontName = undefined;
    p.continueFontPath = undefined;
    p.continueFontWeight = undefined;
    p.continueFontColor = undefined;
    p.continueThemeColor = undefined;
    p.continueThemeBgImg = undefined;
    p.continueNightMode = undefined;
    p.continueFlipMode = undefined;
    hilog.info(0x0000, 'ContinueIdx', 'consumeContinueParams: continue* cleared (one-shot)');
  }

  /**
   * 设置的**边界投影**（2026-11-04 渲染侧 S2-b-1 / S2-b-2 / S2-c）：交给 ReaderKit 引擎 / 写进持久位之前的唯一出口。
   *
   * ── 为什么要有它 ────────────────────────────────────────────────────────────
   * 本页有 **16 处** `setPageConfig(...)` 与 **6 处** `putSync('ReaderSetting_<书名>', ...)`，
   * 它们都在"把设置交给外部"这一侧。设置的真源是 `@ObservedV2` 模型（`settingState`），
   * 但**模型实例绝不能直接交给引擎或 Preferences**：
   *   · 引擎要的是 `readerCore.ReaderSetting` 纯接口对象；
   *   · Preferences 会由平台侧序列化，而 V2 会生成 `__ob_` 前缀键
   *     （官方 FAQ `faqs-arkui-1587`）⇒ 写出脏数据（本工程历史上已被污染过一次）。
   * ⇒ 把所有边界收敛到这**一个**方法。
   *
   * ── 当前实现（S2-c(10) 起，脚手架已拆）───────────────────────────────────────
   * 13 个字段全部以模型为准 ⇒ **不再需要** `syncFromExcept(...)` 把页面快照回灌进来
   * （那一步在迁移期是必需的，迁完就变成"陈旧快照盖掉模型"的隐患，已删除）。
   * 这里只做 `snapshot()`（逐字段拷贝的纯对象，天然不含 `__ob_`）+ 白名单兜底。
   */
  private settingForBoundary(): readerCore.ReaderSetting {
    // ⚠️ 不能写 `const snap: readerCore.ReaderSetting = snapshot()`：`snapshot()` 返回记录层的
    //   `ReadSettingRecord`，ArkTS 禁止结构化类型互赋（实测报 `arkts-no-structural-typing`）。
    //   ⇒ 类型声明用 `ReadSettingRecord`，最后统一 `as readerCore.ReaderSetting`。
    const snap: ReadSettingRecord = this.settingState.snapshot();
    const picked: Object | null = pickReadSettingFields(snap);
    // `picked === null` 只在"13 字段类型不合规"时发生；`snapshot()` 逐字段显式拷贝，
    // 类型由模型声明保证 ⇒ 事实上不可达。真到了这里也返回**同一份纯对象**（绝不返回模型实例）。
    return (picked === null ? snap : picked) as readerCore.ReaderSetting;
  }

  /**
   * **同步**把 `(spine,node,char)` 对齐进 `bookData.localBookDurChapterPos`。
   *
   * ── 为什么必须同步（2026-12-01 自查发现并修复的时序缺陷）───────────────────
   * `ProgressStore.writeRdb()` 是**异步**的（`executeSql` 返回 Promise），
   * 它的 Preferences 镜像回调也在 `.then()` 里晚一拍才跑。
   * 而 `aboutToDisappear()` 在 `persistFinalPosition()` 之后**同步**接着调
   * `flushReadProgressThenNotifyShelf()` → `ReaderPorts.snapshotOf(book)`，
   * 后者读的正是 `book.localBookDurChapterPos`。
   *
   * 若不在写点同步对齐，时序会变成：
   * ```
   * ① ProgressStore.save(force)  → UPDATE localSpine = 新值   （异步1）
   * ② snapshotOf() 读到【旧值】  → UPDATE localSpine = 旧值   （异步2）
   * ③ 异步1、2 在同一连接上 FIFO ⇒ 旧值覆盖新值
   * ```
   * ⇒ RDB 最终留下旧值。进程内靠内存（`ProgressStore.mem`）救回，
   * **但进程重启/被系统杀后内存没了，读 RDB 就是旧值 ⇒ 仍然退页**。
   * 这正是本次重构要根治的病，不能自己又造一遍。
   *
   * ── 为什么用 `PageDataInfo` 而不是直接改字段 ────────────────────────────────
   * `localBookDurChapterPos` 的类型是 ReaderKit 的 `readerCore.PageDataInfo`，
   * `snapshotOf()` / `startPlay()` 都按它取 `resourceIndex` 与 `startDomPos`
   * （`ReaderPorts.ets:81-82`）。构造方式与 `mirrorPrefsProgress` 完全一致。
   *
   * ⚠️ 2026-12-01 终态：本方法**只剩一个调用点**（`mirrorPrefsProgress`）。
   *   位置真理已统一为 `live*`，运行期不再有任何地方读 `localBookDurChapterPos`，
   *   所以不需要在"写点上同步对齐"（那套时序补丁已随之消失）。
   *   它现在只是"把 `live*` 投影成旧版本能读的 `PageDataInfo`"。
   */
  private projectLiveToPageDataInfo(): void {
    try {
      const pd = new readerCore.PageDataInfo('', '');
      pd.resourceIndex = this.liveSpine;
      pd.startDomPos = domPosFor(this.liveNode, Math.max(0, Math.floor(this.liveChar)));
      pd.endDomPos = pd.startDomPos;
      pd.pageOffset = 0;
      pd.pageHeaderContent = '';
      pd.pageFooterContent = '';
      pd.state = readerCore.PageState.PAGE_ON_SHOW;
      this.bookData.localBookDurChapterPos = pd;
      this.bookData.totalChapterNum = this.CatalogList.totalCount();
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'projectLiveToPageDataInfo failed');
    }
  }

  /**
   * **Preferences 兼容镜像**（2026-12-01 进度重构终态）。
   *
   * ── 它现在只做一件事：把一条进度写进 Preferences 的 `BookCurrentData_<书名>` ──
   * 为什么保留：用户决策 **Q1=A** —— 保留旧版存储，换取「回退旧版本 App 仍能读进度」。
   * 为什么不再写 RDB：RDB 的 `localSpine/localDomPos` 已由 `ProgressStore` 统一负责
   *   （单一写口）。本函数**只镜像**，绝不成为第二套真源。
   *
   * ── 谁调它 ────────────────────────────────────────────────────────────────
   * 由 `ProgressStore.setPrefsMirror(...)` 注入的回调调用（见 `aboutToAppear`），
   * 触发时机 = `ProgressStore` 每次**真正落盘 RDB 成功**之后 ⇒ 两份存储节奏一致。
   *
   * ── 坐标从哪来 ─────────────────────────────────────────────────────────────
   * 从**唯一真理** `live*` 投影（`projectLiveToPageDataInfo`）。因为运行期没人再读
   * `localBookDurChapterPos`，所以这里改它不再有"改晚了被别处读到旧值"的风险
   * —— 那是重构中间态才存在的时序问题，终态已从结构上消失。
   *
   * ⚠️ 仍同步写 `LastReadBookName` / `LastReadBookUrl`：桌面快捷方式与书架听书按钮
   *   靠它们定位"最后读的书"（`BooksDao.getLastReadBook()`），与进度镜像同一时机更新。
   */
  private mirrorPrefsProgress(): void {
    const name: string = this.bookData.bookName;
    if (name === undefined || name === null || name.length === 0) {
      return;
    }
    try {
      // 先把 `live*` 投影成旧版本认识的 `PageDataInfo`（Preferences 里存的是整个 Books）
      this.projectLiveToPageDataInfo();
      PreferencesUtil.putSync(`BookCurrentData_${name}`, this.bookData);
      PreferencesUtil.putSync('LastReadBookName', name);
      PreferencesUtil.putSync('LastReadBookUrl', this.bookData.bookUrl ?? '');
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'mirrorPrefsProgress failed');
    }
  }

  /**
   * 退出阅读页前**补最后一笔精确位置**（2026-12-08 新增；2026-12-01 步骤 4 改为单一通路）。
   *
   * ── 补什么缺口 ──────────────────────────────────────────────────────────────
   * `ProgressStore.save()` 有 `PERSIST_GAP_MS`(1200ms) 节流 ⇒ 退出若正好落在节流窗口内，
   * 最后一次位置**不会**落盘（真机实证：停在 `page=6/25 node=28` 退出，落盘却是段 23）。
   * 这里用 `ProgressStore.save(..., force=true)` 强制写一笔，确保"退出重进回到同一页"。
   *
   * ── 取哪个位置当"最后一笔" ──────────────────────────────────────────────────
   * 一律走 `currentPosition()`（全工程唯一的"此刻读到哪儿"出口）：
   *   自绘档读实时 `scrollSpine/scrollNode/liveChar`；分页档读 `localBookDurChapterPos`。
   * **不要**在这里直接读某一个字段 —— 那正是历史上"三套表示各读各的"踩过的坑。
   *
   * ── 为什么不再自己 putSync Preferences ──────────────────────────────────────
   * 步骤 3 起 Preferences 镜像由 `ProgressStore.prefsMirror` 统一负责（Q1=A）：
   *   `save(force=true)` → RDB 落盘成功 → 自动镜像 Preferences。
   * ⇒ 本方法只调一次 `save`，两条存储都由同一个写口驱动（单一通路）。
   *
   * ── 与 RDB 章号的关系 ──────────────────────────────────────────────────────
   * 紧随其后的 `flushReadProgressThenNotifyShelf()` 仍写 RDB 的**章号/时间**（`snapshotOf`），
   * 它读的 `localBookDurChapterPos` 在 `mirrorPrefsProgress` 里已被对齐到最新坐标
   * ⇒ 章号与精确坐标同源，不打架。
   *
   * 回退：删掉 `aboutToDisappear()` 里对本方法的调用即可（无其它调用方）。
   */
  private persistFinalPosition(): void {
    const name: string = this.bookData.bookName ?? '';
    if (name.length === 0) {
      return;
    }
    try {
      // ★ 终态：位置只有一个来源 `live*`，不再需要按模式分支、也不再需要 `pageRange` 兜底。
      const pos: ReaderPosition = currentPosition(this.liveSpine, this.liveNode, this.liveChar);
      if (pos.spine < 0) {
        return;
      }
      // ★ 单一写口：force=true 绕过节流，RDB + Preferences 都由 ProgressStore 驱动。
      //   终态说明：不再需要"先同步对齐 bookData"那步 —— `stampReadProgress` 已不写
      //   `localSpine/localDomPos`，`snapshotOf` 也不再有人消费这两个字段，
      //   所以"后写的旧值覆盖新值"这条路径从结构上不存在了（详见 `BooksDao.stampReadProgress` 注释）。
      ProgressStore.save(name, pos.spine, pos.node, pos.char, true);
      hilog.info(0x0000, 'testTag',
        'persistFinalPosition: spine=%{public}d node=%{public}d char=%{public}d book=%{public}s',
        pos.spine, pos.node, pos.char, name);
    } catch (e) {
      // 退出路径上的兜底失败不得阻断返回
      hilog.warn(0x0000, 'testTag', 'persistFinalPosition failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /**
   * 滚动模式下的朗读高亮：直接算出「当前句在本段内的字符区间」交给滚动视图，
   * 由它在 `Text` 内部用 `Span.textBackgroundStyle` 画 —— 与沉浸层同一套画法，
   * 但**不需要**测量通道、不需要逐行矩形，天然贴合。
   */
  private updateScrollHighlight(): void {
    const seg = TtsEngine.currentSegment();
    const nodes = TtsEngine.currentNodeTexts();
    if (seg === null || nodes === null || this.ttsState === 'stopped'
      || !this.listeningThisBook()) {
      if (this.scrollHlFrom !== -1) {
        this.scrollHlSpine = -1;
        this.scrollHlNode = -1;
        this.scrollHlFrom = -1;
        this.scrollHlTo = -1;
        this.scrollHlSerial++;
      }
      return;
    }
    const text: string = seg.nodeIndex >= 0 && seg.nodeIndex < nodes.length ? nodes[seg.nodeIndex] : '';
    let from: number = Math.max(0, Math.min(seg.charStart, text.length));
    let to: number = from;
    const s: string = this.ttsSegText.trim();
    if (s.length > 0) {
      let at: number = text.indexOf(s, Math.max(0, seg.charStart - 6));
      if (at < 0) {
        at = text.indexOf(s);
      }
      if (at >= 0) {
        from = at;
        to = Math.min(text.length, at + s.length);
      }
    }
    this.scrollHlSpine = seg.spineIndex;
    this.scrollHlNode = seg.nodeIndex;
    this.scrollHlFrom = from;
    this.scrollHlTo = to;
    this.scrollHlSerial++;
  }

  /**
   * 自绘排版层要用的**字体文件路径**（给引擎 `FontCollection.loadFontSync` 注册）。
   *
   * ⚠️ 与 `readerSetting.fontPath` 的语义**不同**：
   *   · 用户选了自定义字体 ⇒ 用那个路径；
   *   · 否则（系统黑体）⇒ 返回 `SYSTEM_CJK_FONT_PATH`，让引擎能真加载到那个 ttf。
   *
   * 为什么必须给路径：引擎的 `FontCollection` 与 ArkUI 的字体注册**互不相通**，
   * 只给族名而不 `loadFontSync` ⇒ 引擎回落默认字体 ⇒ 字宽不同 ⇒ **断行全错**
   * （证据：`@ohos.graphics.text.d.ts:1335-1349`「the custom font effect can be displayed
   *   only when the value of name is set in fontFamilies in TextStyle」）。
   */
  private scrollFontPath(): string {
    const p: string = this.settingState.fontPath;
    if (p !== undefined && p !== null && p.length > 0 && p !== SYSTEM_CJK_FONT_PATH) {
      return p;
    }
    return SYSTEM_CJK_FONT_PATH;
  }

  /**
   * 滚动模式文本区**顶部**（vp）—— 与分页模式的正文首行**严格对齐**。
   *
   * 用户反馈（2026-10-20）：「正文整体向下一行，主要是要把阅读器信息窗让出来，
   * 和正常模式的正文顶部对齐，现在直接贯穿信息显示窗了」。
   *
   * 取值就是引擎/标定算出来的那个"正文首行顶部" `calibTopPx`（px，实测默认 230，
   * 会自动校准覆盖），除以 density 转 vp。分页模式的高亮叠加层用的也是它
   * （见 `updateHighlightInner()` 里 `yPx = this.calibTopPx + top * lh`）
   * ⇒ 两种模式的正文第一行落在**同一条像素线**上，切模式时不会"文字整体跳一下"。
   *
   * 顺带解决信息窗：信息窗画在 `readerTopInset() + 12` 处、高度约 16~18vp，
   * 而 `calibTopPx/density ≈ 68vp` 远在它下面 ⇒ 正文不再贯穿信息窗。
   */
  /**
   * 自绘档（上下 / 无动画）的【顶部 inset 微调】，单位 vp。
   *
   * ⚠️ 2026-10-27 真机 10 张截图（同一章连续 5 页 × 两种模式）逐带实测定案：
   *    同一章首，章标题顶部 **ReaderKit 384px / 我们 419px** ⇒ 我们低了约 35px。
   *    35px ÷ 3.375 ≈ 10.4vp ⇒ 当时减 10vp（把自绘整体上移）。
   *
   * ⚠️ 2026-10-31 用户再反馈 + 六张截图逐行实测（信息窗 y176..220）：
   *    无动画首行墨迹顶 222（离信息窗底仅 2px，紧贴）；上下首行直接和 176..220 重叠；
   *    ReaderKit 同页（段中）首行约 272、段首 329 ⇒ 我们比 ReaderKit 高了约 50px。
   *    50px ÷ 3.375 ≈ 15vp ⇒ **trim 10 → -5**（顶部 inset 58 → 73vp），把自绘页顶下推到
   *    与 ReaderKit 正文首行同一线；1.05 缩放下 ReaderKit 272×1.05≈286，自绘 73vp×1.05
   *    + 行内偏移≈286，仍然对齐。
   *
   * 调大 ⇒ 正文整体上移；调小 ⇒ 下移。改这一个值即可整体校准。
   */
  private readonly SELF_DRAWN_TOP_TRIM_VP: number = -5;

  /**
   * ══════════════════════════════════════════════════════════════════════════
   * 基准模型（2026-11-01 换轨，取代下方"三个旋钮"那一套）
   * ══════════════════════════════════════════════════════════════════════════
   * 自绘矩形 = 引擎矩形 + **一个 δ**：
   *
   *   marginVp = calibTopPx / density   （标定值；无标定时用下面的 58vp 兜底）
   *   顶 inset = marginVp + δ
   *   底 inset = marginVp − δ
   *   ⇒ 高度 = 屏高 − 2·marginVp，**与信息条位置无关**
   *
   * 依据（真机实测 + 官方原文）：
   *   1. 探针 MEASURE：行距 17.6~18.2vp、顶留白 55~62vp（手机/Pura X/平板三台一致）；
   *   2. 官方 FAQ `faqs-reader-3`：`ReadPageComponent` 顶部和底部预留了页眉页脚
   *      ⇒ 上下留白对称、不可配；`ReaderSetting` 13 个字段里没有 margin/inset。
   *
   * 为什么不再按信息条分支：信息条本来就落在引擎页脚留白里（底 776vp 之后），
   * 旧实现"下态整页上移"会把顶边一起推上去 ⇒ PuraX 上露底。现在两态等高、零位移。
   *
   * δ 是**唯一旋钮**（vp）：正 = 正文整体下移，负 = 上移；自绘与 ReaderKit 同步跟随。
   * ══════════════════════════════════════════════════════════════════════════
   */
  private readonly SELF_DRAWN_MARGIN_FALLBACK_VP: number = 58;

  /**
   * ══════════════════════════════════════════════════════════════════════════
   * 自绘两档（上下 / 无动画）显示区矩形：**只有下面三个旋钮**，别再绕圈
   * ══════════════════════════════════════════════════════════════════════════
   *
   * 【矩形是什么】自绘组的 `topInsetVp` / `bottomInsetVp`（见下方
   * `scrollTopInsetVp()` / `scrollBottomInsetVp()`），最终落成固定视口的上下
   * padding，`ReaderPageNoAnim.syncTextArea()` 里 `areaH = 组件高 − top − bottom`
   * 就是每页正文区。**矩形 = 这两个 inset，跟 scale / translate 完全无关。**
   *
   * 【唯一入口】
   *   · SELF_DRAWN_TOP_TRIM_VP → 顶边基线（base = calibTopPx/density ≈ 68vp）
   *   · SELF_DRAWN_BOTTOM_PAD_VP → 底边留白 ⇒ **决定显示区高度**
   *   · SELF_DRAWN_DOWN_VP → 整块上下移动（顶 +N / 底 −N，**高度不变**）
   *
   * 【高度公式（这份屏 1320×2848 ⇒ 屏高 844vp，Z=1.05）】
   *   areaH = 屏高 − (base − TRIM) − (bottomRect+8) − PAD − 顶部额外收（仅信息条在顶部时）
   *         = 844 − 73 − 36 − 37 − (顶部 ? 13 : 0)
   *   ⇒ **底部信息窗 areaH = 698vp；顶部信息窗 areaH = 685vp**
   *   （换设备要按该屏屏高/base 重算，公式不变）
   *
   * 【两态隔离（2026-10-31 用户拍板，取代此前的“两态等高”）】
   *   · 顶边（首行）两态对齐 —— 都用 topNormal + DOWN；
   *   · 信息条在**底部**：areaH 698（底边让到信息条上方 15vp）；
   *   · 信息条在**顶部**：底边再多收 13vp ⇒ areaH **685**（顶部对齐、底部减高）。
   *   ⇒ 两态行数允许不同；切信息条位置时**顶边不动**，只动底边。
   *
   * 【⛔ 别再试这些（都试过、都无效）】
   *   1) 用 `.scale()` / `.translate()` 去挪自绘矩形 —— 只放大/移动内容，矩形不动；
   *   2) 把 ReaderKit 的 ±7/−6 平移塞进自绘的 inset —— 那是「整组件平移」，不是矩形；
   *   3) 用 ÷1.05 去"补偿"底边 —— 底部 inset 已含 1.05 换算（见 bottomShifted）；
   *   4) 只改上 inset 想"下移" —— 那会改高度；要下移只用 DOWN。
   * ══════════════════════════════════════════════════════════════════════════
   */
  private readonly SELF_DRAWN_BOTTOM_PAD_VP: number = 37;
  /**
   * 信息条在**顶部**时，底边额外多收的 vp（2026-10-31 用户拍板）。
   * 目的：顶部信息窗那态底部少 13vp（698 → 685），顶边不动（顶部对齐、底部减高）。
   * 底部信息窗那态不加这个值，保持 698。
   */
  private readonly SELF_DRAWN_TOP_MODE_EXTRA_PAD_VP: number = 13;
  /**
   * 信息条在**顶部**时，自绘矩形整体**上移**的 vp（2026-10-31 用户实测）。
   * 只作用顶部态：顶 inset −N、底 inset +N ⇒ **高度仍是 685vp 不变**，只是整块往上挪。
   * 底部信息窗那态不受影响（仍 698vp）。
   */
  private readonly SELF_DRAWN_TOP_MODE_UP_VP: number = 20;

  /** 自绘矩形底 inset 的"基础留白"（含位置差异）：顶部态 +13vp，底部态不变。 */
  private selfDrawnBottomPadVp(): number {
    const extra: number = this.infoWinPos === 0 ? this.SELF_DRAWN_TOP_MODE_EXTRA_PAD_VP : 0;
    return this.SELF_DRAWN_BOTTOM_PAD_VP + extra;
  }
  /**
   * 自绘矩形整体下移量（vp）：顶 inset +N、底 inset −N ⇒ **高度不变**，只整体下移。
   * 2026-10-31 用户实测 15vp；调它不会改变显示区高度，也不会影响底部信息窗让位。
   */
  private readonly SELF_DRAWN_DOWN_VP: number = 15;

  /** 顶部信息窗的默认间距（vp）：实测约 15vp，滑条默认 15 = 不改现状（2026-10-31） */
  private readonly INFO_WIN_GAP_DEFAULT_VP: number = 15;

  /** 信息窗行高度（vp）：图标/文字行高，底部信息窗让位用（2026-10-31） */
  private infoWinHeightVp(): number {
    return 18
  }

  /**
   * 信息窗行的内边距：顶部贴状态栏，底部贴手势条上方 + 8vp（2026-10-31 用户拍板）。
   *
   * ⚠️ 2026-11-06 用户反馈「信息条太宽」⇒ 左右不再写死 20vp，改为**与正文绝对显示区同源**：
   *   左右 = `debugAreaLeftVp()`（= textAreaLeftVp()）。
   * ⚠️ 2026-11-07 用户反馈「信息窗比绝对显示区窄」⇒ **取消 6vp 内嵌**（2026-11-06 加的
   *   「让图标不贴圆角描边」余量），内容带与皮肤底板（x = debugAreaLeftVp()、
   *   宽 = debugAreaWidthVp()）及调试红框（绝对显示区）**三方严格等宽等位**。
   *   ⚠️ 单一通路：改对齐只改这里 + 底板的 x/width 两处，别在别处再抄一份数字。
   */
  private infoWinRowPadding(): Padding {
    const side: number = this.debugAreaLeftVp();
    if (this.infoWinPos === 0) {
      return { top: this.readerTopInset() + 12, left: side, right: side }
    }
    return { bottom: this.bottomRectHeight + 8, left: side, right: side }
  }

  /**
   * ReaderKit 整页位移（px）—— 基准模型下**只剩 δ**。
   *
   * 2026-11-01 换轨：官方 FAQ `faqs-reader-3` 原文
   * 「ReadPageComponent 顶部和底部预留了页眉页脚，呈现效果为顶部和底部有空白」
   * ⇒ 信息条本来就落在引擎预留的页脚/页眉空白里，**不再需要让位平移**。
   * 旧实现（上态 −7vp、下态按信息条高度上移再 +6vp）已删除；
   * 若某机型仍需微调，只改 `SELF_DRAWN_DELTA_VP` 一个数（自绘与引擎同时跟随）。
   */
  private readerKitInfoWinShiftY(): number {
    // （PDF 整页位移分支已随 R3 删除）
    const d: number = densityVp();
    return SELF_DRAWN_DELTA_VP * d
  }

  /**
   * 滚动视图的背景图 URI（'' = 纯色）。
   * `readerSetting.themeBgImg` 是**沙箱绝对路径**，ArkUI 的 `Image` 不能直接吃
   * （官方 FAQ `faqs-arkui-154`）⇒ 这里转成 `file://` URI 再传下去。
   */
  private scrollBgUri(): string {
    const p: string = this.settingState.themeBgImg;
    if (p === undefined || p === null || p.length === 0) {
      return '';
    }
    try {
      return fileUri.getUriFromPath(p);
    } catch (e) {
      hilog.warn(0x0000, 'testTag', 'scrollBgUri failed: %{public}s', p);
      return '';
    }
  }

  /** 朗读迷你条：底部悬浮，当前句（随语速前滚）+ 播放/暂停（已翻走时变「从此页开始」）+ 展开面板 */
  @Builder
  TtsMiniBar() {
    Row({ space: 10 }) {
      // 主按钮：已手动翻走 ⇒ 一次点击就从当前页开始；否则 暂停/续播
      if (this.followSuspended) {
        SymbolGlyph($r('sys.symbol.play_fill'))
          .fontSize(22)
          .fontColor(['#FFFFFF'])
          .onClick(() => {
            Haptics.tap();
            this.miniBarPrimary();
          })
      } else if (this.ttsState === 'playing') {
        SymbolGlyph($r('sys.symbol.pause_fill'))
          .fontSize(22)
          .fontColor(['#FFFFFF'])
          .onClick(() => {
            Haptics.tap();
            this.miniBarPrimary();
          })
      } else {
        SymbolGlyph($r('sys.symbol.play_fill'))
          .fontSize(22)
          .fontColor(['#FFFFFF'])
          .onClick(() => {
            Haptics.tap();
            this.miniBarPrimary();
          })
      }

      if (this.followSuspended) {
        // ⚠️ 2026-10-27 文案修正：这里是"跟随被手动翻页挂起后，跳回朗读所在位置"，
        //    不是"从这里开始读"。旧文案「从此页开始」会让人以为改读当前页，
        //    与它的实际行为（`miniBarPrimary()` → `requestLocate(朗读段)`）不符。
        Text('回当前进度')
          .fontSize(11)
          .fontColor('rgba(255,255,255,0.85)')
          .backgroundColor('rgba(255,255,255,0.18)')
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .borderRadius(8)
          .onClick(() => {
            Haptics.tap();
            this.miniBarPrimary();
          })
      }

      // 当前句：横向 Scroll + 按句内字符进度自动前滚
      // ── 迷你条文案：显示「正在朗读的章节名」，不再跟句内进度滚动（2026-10-27）──────
      // 用户原话："字幕是死的，完全没懂，感觉意义不大，把这个字幕显示改成正在读的章节算了"。
      // 实现用 ArkUI 原生跑马灯（marqueeOptions，@since 18，本项目 API20 线内）：
      //   · 章节名**放得下** ⇒ TextOverflow.MARQUEE 不会启动滚动，静态显示；
      //   · 章节名**放不下** ⇒ 自动缓慢循环滚动（loop: -1），看得全也不挤。
      // 这样不需要我们自己算字符宽度、也不需要 scrollMiniBar 维护偏移。
      Text(this.ttsChapterTitle.length > 0 ? this.ttsChapterTitle : '正在朗读')
        .fontSize(13)
        .fontColor('#FFFFFF')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.MARQUEE })
        .marqueeOptions({
          start: true,
          step: 1.5,        // 每帧前进像素（越小越慢，1.5 大约 40px/s）
          loop: -1,         // -1 = 无限循环
          fromStart: true,
          delay: 900,       // 起始停顿，先让人看清开头
          fadeout: true     // 两端淡出，滚动衔接不突兀
        })
        .layoutWeight(1)
        .onClick(() => {
          Haptics.tap();
          // 点迷你条 → 打开听书面板
          this.openListenDialog();
        })

      // 「从本页」：从当前正在看的这一页开始读（原箭头位置，改为大一点的文字按钮，更好点）
      Text('从本页')
        .fontSize(11)
        .fontColor('rgba(255,255,255,0.9)')
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .borderRadius(10)
        .backgroundColor('rgba(255,255,255,0.18)')
        .onClick(() => {
          Haptics.tap();
          this.playFromCurrentPage();
        })

      // 退出听书：停止朗读 → 沉浸层消失，回到普通阅读模式
      // ── 触控区放大（2026-10-12 用户反馈：「X 关闭按钮点击区域太小了，放大一些」）──
      // 旧实现只有 `fontSize(16)` 的图标本体（约 16×16vp），远低于可用性下限；
      // 用户实测"不好点击"。这里**保持视觉不变**（图标仍 16fp），
      // 用 `padding` 把**命中区**撑到约 32×32vp（图标 16 + 上下左右各 8）。
      // ⚠️ 不用 `.width/.height` 直接写死：padding 方案在视觉上不影响布局重心，
      //    且 SpacingUtility 的默认间距仍由外层 `space: 10` 控制。
      SymbolGlyph($r('sys.symbol.xmark'))
        .fontSize(16)
        .fontColor(['rgba(255,255,255,0.85)'])
        .padding({ left: 8, right: 8, top: 8, bottom: 8 })
        .onClick(() => {
          Haptics.tap();
          this.exitListening();
        })
    }
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .borderRadius(24)
    // ── 2026-09-23 用户第二轮要求：「听书悬浮窗**恢复之前版本**（纯蓝），
    //    再加点高光/阴影之类的质感就行」──────────────────────────────────────
    // 上一版做的"磨砂蓝"（半透明 + 强模糊）用户不要了 ⇒ 恢复原来的实蓝 0.88；
    // 质感改用**阴影 + 边缘高光**表达（不再改底色与模糊）：
    //   · 蓝色投影：让悬浮条"浮"在正文之上
    //   · 0.5vp 淡白描边：模拟材质边缘的那道高光
    .backgroundColor(this.colorMode == 0 ? 'rgba(0, 110, 235, 0.88)' : 'rgba(0, 125, 255, 0.88)')
    .border({ width: 0.5, color: 'rgba(255, 255, 255, 0.35)' })
    .shadow({ radius: 18, color: 'rgba(0, 96, 220, 0.42)', offsetX: 0, offsetY: 5 })
    .width('86%')
    .position({ bottom: 24 + this.bottomRectHeight, left: '7%' })
    // ── 迷你条的出入场（2026-09-23 新增，弹簧为主）─────────────────────────────
    // 它由 `if (this.ttsState !== 'stopped')` 控制显隐 ⇒ 加转场即可；
    // 用**透明度 + 8vp 位移**（都是 transform/opacity，符合官方《动画帧率优化》
    // 「使用图形变换属性…不是直接修改布局属性」）。
    .transition(TransitionEffect.asymmetric(
      TransitionEffect.opacity(0).combine(TransitionEffect.translate({ y: 12 })),
      TransitionEffect.opacity(0)
    ).animation(UiMotion.transitionParam()))
  }

  // `DownloadDialog()` / `LayoutMoreDialog()` 两个 @Builder 已于 2026-09-21 删除 ——
  // 前者唯一调用点在顶栏「下载」注释块里、且 `DownloadSettingDialog` 是假下载；
  // 后者全工程 `grep "this.LayoutMoreDialog()"` **零命中**（唯一调用点在另一个页面 ReaderPage2）。

  /**
   * 去掉页面过渡动画，加快阅读器的页面访问速度
   */
  pageTransition() {
    PageTransitionEnter({ duration: 0, curve: Curve.Sharp });
    PageTransitionExit({ duration: 0, curve: Curve.Sharp });
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 整书进度滑条（2026-10-25）
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 滑条 `onChange` 的唯一入口 —— **拖动中只显示气泡，抬手才动引擎**。
   *
   * ══════════════════════════════════════════════════════════════════════════
   * 三轮真机教训（2026-10-25），别再走回头路
   * ══════════════════════════════════════════════════════════════════════════
   * ① **`value` 必须用 `$$` 双向绑定**，且**不要**在 `onChange` 里手写 `progressUnit`：
   *    · `value: this.x`（单向）⇒ 拖动中任何 `@State` 变化触发重建时，框架把**旧**值写回
   *      ⇒ thumb 被拽回 ⇒ "拖不动"（在 0% 起点最明显：`x` 恒为 0，每帧被拽回 0）。
   *    · 手动回写 `x` ⇒ 等于"外部改值" ⇒ 打断拖动状态 ⇒ "能点、拖不动"。
   *    · `$$` 由框架同步 ⇒ 重建时写回的是**当前值** ⇒ 跟手。
   * ② **任何** `onChange` 事件都要打开"拖动锁"`progressDragging`，且**不能**在 `Click`
   *    里提前关掉 —— 手指落在轨道上（不是 thumb 上）时 ArkUI 先报 `Click`，
   *    若此时解锁，跳转落地后的引擎回写会把 thumb 拽到引擎落点 ⇒ "不跟手"。
   * ③ 官方文档对 `onChange` 的语义说明（`ts-basic-components-slider`）：
   *    「Begin和End状态在点击时触发，Moving和Click状态在value值变化时触发。
   *      连贯拖动动作不触发Click状态。」
   *    ⇒ 连续拖动只会来 Begin/Moving/End；`Click` 只出现在"点轨道"那一下。
   */
  private onProgressSliderChange(value: number, mode: SliderChangeMode): void {
    const u: number = clampProgressUnit(Math.round(Number.isFinite(value) ? value : 0));
    // 诊断打点：真机上"跟手/不跟手"的争议全靠这几行区分（Begin=0/Moving=1/End=2/Click=3）。
    // 只打非 Moving（Moving 一秒几十条，会把日志冲掉）。
    if (mode !== SliderChangeMode.Moving) {
      hilog.info(0x0000, 'testTag', 'progress: onChange mode=%{public}d unit=%{public}d hold=%{public}s',
        mode, u, String(this.progressDragging));
    }
    // ★ 任何触摸事件先上锁（含 Click）—— 见上方教训 ②
    this.progressDragging = true;
    this.armProgressHold();
    this.showProgressTip();

    if (mode === SliderChangeMode.End) {
      // 抬手：提交 + **立即解锁**（让引擎回写把 thumb 校准到真实落点）
      this.commitProgressSeek(u);
      this.releaseProgressHold();
      return;
    }
    if (mode === SliderChangeMode.Click) {
      // 点轨道：立刻跳一次（保住"点击即跳"的既有手感），但**锁不放** ——
      // 手指很可能还按着继续拖，此时绝不能允许引擎回写打断拖动。
      this.commitProgressSeek(u);
      return;
    }
    // Begin / Moving：`$$` 已把值同步进 `progressUnit`，这里什么都不用做
  }

  /**
   * 续期"拖动锁"（每次 onChange 都调用）。
   * `End` 不来时（点轨道后直接拖、或系统吞了抬起事件）由它兜底解锁。
   */
  private armProgressHold(): void {
    if (this.progressHoldTimer >= 0) {
      clearTimeout(this.progressHoldTimer);
    }
    this.progressHoldTimer = setTimeout((): void => {
      this.progressHoldTimer = -1;
      this.progressDragging = false;
    }, PROGRESS_HOLD_MS);
  }

  /** 立即解锁（抬手时用） */
  private releaseProgressHold(): void {
    if (this.progressHoldTimer >= 0) {
      clearTimeout(this.progressHoldTimer);
      this.progressHoldTimer = -1;
    }
    this.progressDragging = false;
  }

  // 2026-11-04（P3 批 A-3）：`clampProgressUnit()`（夹到 [0, PROGRESS_UNIT_MAX]）与
  //   `progressTipX()`（进度气泡横向位置）都是"只吃入参"的纯数值换算，已搬到
  //   `common/reader/ReaderProgressIo.ets`，此处只留调用点。

  /** 显示气泡，并（重新）开始 `PROGRESS_TIP_MS` 后自动隐藏的计时 */
  private showProgressTip(): void {
    this.progressTipShow = true;
    if (this.progressTipTimer >= 0) {
      clearTimeout(this.progressTipTimer);
    }
    this.progressTipTimer = setTimeout((): void => {
      this.progressTipTimer = -1;
      this.progressTipShow = false;
    }, PROGRESS_TIP_MS);
  }

  /** 气泡第二行：「312/765 · 章节名」 */
  private progressTipTitle(): string {
    const total: number = this.CatalogList.totalCount();
    if (total <= 0) {
      return '目录加载中…';
    }
    const pct: number = this.progressUnit / PROGRESS_UNIT_PER_PCT;
    const pos: ChapterRatio = percentToChapter(pct, total);
    const name: string = (this.CatalogList.getData(pos.chapterIndex)?.catalogName ?? '')
      .replace(new RegExp('\\s{1,}', 'g'), ' ')
      .replaceAll('=', '');
    if (name === '') {
      return `${pos.chapterIndex + 1}/${total} 章`;
    }
    return `${pos.chapterIndex + 1}/${total} · ${name}`;
  }

  /**
   * 抬手：把百分比提交成一次真实跳转。
   *
   * 顺序很重要 —— **先更新目录号**（目录/书签/标题/「读完」判定都看它），再发定位请求。
   */
  private commitProgressSeek(unit: number): void {
    const total: number = this.CatalogList.totalCount();
    if (total <= 0) {
      // 目录未就绪：不跳、不报错（旧实现在这里会把非法值写进 durChapterIndex 并崩溃）
      this.toastLocate('目录还没加载完，请稍后再试');
      return;
    }
    const pct: number = clampProgressUnit(unit) / PROGRESS_UNIT_PER_PCT;
    const pos: ChapterRatio = percentToChapter(pct, total);
    const idx: number = pos.chapterIndex;
    const item = this.CatalogList.getData(idx);
    if (item === undefined || item === null) {
      this.toastLocate('章节信息异常，请重新进入本书');
      return;
    }
    // 去重：点轨道时 `Click` 与 `End` 可能连着来两次（同值同位置），只跳一次。
    // 400ms 窗口足够覆盖"一次手势的两条事件"，又不会误吞用户 0.4 秒后的再次点击。
    const now: number = Date.now();
    if (unit === this.lastCommitUnit && now - this.lastCommitAt < 400) {
      return;
    }
    this.lastCommitUnit = unit;
    this.lastCommitAt = now;
    Haptics.tick();
    this.bookData.durChapterIndex = idx;
    this.bookData.durChapterTitle = item.catalogName ?? this.bookData.durChapterTitle;
    hilog.info(0x0000, 'testTag', 'progress: commit pct=%{public}s → catalog=%{public}d ratio=%{public}s',
      formatProgressPercent(pct), idx, pos.ratio.toFixed(3));
    this.seekToChapterRatio(idx, pos.ratio);
  }

  /**
   * 跳到「第 `catalogIdx` 章的第 `ratio`（0..1）个位置」。
   *
   * 三种阅读方式的落点策略：
   *   · 分页（仿真/横滑）⇒ `requestLocate(spine, node, 0, silent, **noFallback**)`；
   *   · 上下滚动     ⇒ 同一个 `requestLocate`（它自己分流到 `scrollSeek*`）；
   *   · PDF          ⇒ 一章 = `FMT_PDF_PAGES_PER_CHAPTER` 张页图，按页定位。
   *
   * ⚠️ `noFallback = true` 是本方法的**关键**：定位没落准时的兜底是
   *    「每 120ms 翻一页、最多 60 次」（`beginSearch`/`flipOnce`），最坏 7 秒连续重排。
   *    滑条跳转必须"宁可差一点、也不要卡住"（与「我的→书签」回跳同一档）。
   */
  private async seekToChapterRatio(catalogIdx: number, ratio: number): Promise<void> {
    const item = this.CatalogList.getData(catalogIdx);
    if (item === undefined || item === null) {
      return;
    }
    // 目录号 → 正文号：走精确映射表（**不用** getResourceItemByCatalog 的"回退第 1 章"）
    const spine: number = this.spineForCatalogIndex(catalogIdx);
    if (spine < 0) {
      this.toastLocate('这一章没有可用的正文文件，已停在原地');
      return;
    }
  // 2026-11-03（R3 收尾）：PDF 按页定位（seekToChapterRatio） —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。
    // ── 正文：章内比例 → 块节点号 ────────────────────────────────────────────
    // 节点数与 ReaderKit 的块节点 1:1（`tts/ChapterNodes.buildChapterNodes`），
    // 所以「第 ratio 个位置」= `round(ratio × (节点数−1))`，落点误差在 1~2 屏内。
    const nodes: string[] | null = await TtsEngine.previewNodeTexts(this.BookHandler ?? null, spine);
    if (nodes === null || nodes.length === 0) {
      // 拿不到节点模型 ⇒ 退回"跳到章首"（与改造前行为一致，不会更差）
      if (this.selfDrawnModeOn()) {
        this.requestLocate(spine, 0, 0, true);
      } else {
        this.startPlayAt(spine, '');
      }
      return;
    }
    const node: number = Math.max(0, Math.min(nodes.length - 1,
      Math.round(ratio * (nodes.length - 1))));
    this.requestLocate(spine, node, 0, true, true);
    // 朗读中手动跳进度：朗读跟随阅读（与 `jumpToCatalogItem` 同款）
    if (TtsEngine.getState() !== 'stopped') {
      TtsEngine.seekToChapter(spine, node, 0);
    }
  }

  /**
   * 引擎翻页后，把"真实位置"回写到滑条（thumb 跟随阅读进度）。
   *
   * ⚠️ 拖动中**必须跳过**：否则手指还在拖、引擎把旧位置写回来 ⇒ thumb 被拽走。
   * 章内比例用「页首块节点 / 本章节点总数」，节点总数取 `webSyncAnchors()` 顺手缓存的
   * `anchorNodeCache`（同章翻页零开销）；缓存还没建好时退化为"章首"（即按章计）。
   */
  private syncSliderPctFromPosition(): void {
    if (this.progressDragging) {
      return;
    }
    const total: number = this.CatalogList.totalCount();
    if (total <= 0) {
      return;
    }
    const idx: number = this.bookData.durChapterIndex ?? 0;
    const r: PageRange | null = this.session.pageRange;
    let ratio: number = 0;
    if (r !== null && this.anchorNodeCache !== null && this.anchorNodeCacheSpine === r.spine
      && this.anchorNodeCache.length > 1) {
      ratio = Math.min(1, Math.max(0, r.startNode / (this.anchorNodeCache.length - 1)));
    }
    const pct: number = chapterToPercent(idx, ratio, total);
    // ⚠️ 取整到 0.1% 单位：Slider 的 `value` 必须是 `step` 的整数倍，
    //   写一个任意浮点（如 4.7123）会让内部吸附算错（见 `PROGRESS_UNIT_PER_PCT` 注释）。
    const u: number = clampProgressUnit(Math.round(pct * PROGRESS_UNIT_PER_PCT));
    this.progressUnit = u;
  }

  /**
   * 跳转到指定的章节
   *
   * @param catalogItem 书籍目录节点
   */
  private async jumpToCatalogItem(catalogItem: bookParser.CatalogItem) {
    // 入口判空（2026-09-26）：滑块/上下章在目录未就绪时可能拿到 undefined item，
    // 直接走到 getResourceItemByCatalog 会读 undefined.resourceFile 二次崩溃。
    if (catalogItem === undefined || catalogItem === null) {
      this.getUIContext().getPromptAction().showToast({ message: '章节信息异常，请重新进入本书' });
      return;
    }
    // 根据目录项获取章节的索引
    const resourceIndex = this.getResourceItemByCatalog(catalogItem).index;
    // ── 自绘层（滚动 / 无动画）：跳章交给自绘组件 ──────────────────────────────
    // 分页模式走 `startPlayAt()`（让引擎重排那一章）；自绘层没有"引擎的页"可翻，
    // 直接 `requestLocate(spine, 0, 0)` —— 它会分流到当前自绘组件并定位到章首。
    // ⚠️ 这里**不能**再调 `startPlayAt()`：那会让引擎偷偷换页，而自绘层的
    //    `pageRange` 由自己上报，两边会各说各话（表现为进度忽前忽后）。
    if (this.selfDrawnModeOn()) {
      this.requestLocate(resourceIndex, 0, 0, true);
      if (TtsEngine.getState() !== 'stopped') {
        TtsEngine.seekToChapter(resourceIndex);
      }
      return;
    }
    // 跳转到指定章节。
    // ⚠️ 改走 `startPlayAt()`：`startPlay` 返回 Promise，官方声明会抛 BusinessError
    // （如 `1016910001 Invalid spine item`，见
    // `@hms.core.readerservice.readerComponent.d.ets`），直接调用会产生**未捕获的 rejection**。
    // `startPlayAt()` 是工程内已有的带 `.catch` 封装（精确定位流程同款），行为等价、只多一条日志。
    // 【待验证/未改】匹配不上时 `getResourceItemByCatalog()`（本文件末尾）会**静默**回退
    // `spineList[0]`（第 1 章）⇒ 点第 300 章可能跳到第 1 章且无提示。
    // 这属于行为变更，需用户确认后再改（见审计报告）。
    this.startPlayAt(resourceIndex, '');
    // 朗读中手动跳章：朗读跟随阅读
    if (TtsEngine.getState() !== 'stopped') {
      TtsEngine.seekToChapter(resourceIndex);
    }
  }

  /**
   * 点书签 → 跳到该位置并关闭弹窗。
   *
   * 复用现成的**精确跳转链路**：目录号 →（`getResourceItemByCatalog`）→ 正文号 →
   * `requestLocate(spine, node, char, silent)`（自带 `startPlay` + 超时翻页逼近兜底）。
   * 与「我的 → 书签」点击走的是同一套坐标、同一条链路，保证两处行为一致。
   *
   * 由 `ReaderBookmarkDialog` 的 `onPickBookmark` 回调进来（书签列表本身也由弹窗自己加载）。
   * ⚠️ 关窗放在**这里**（而不是回调方）：`item` 不存在时上面会 `return`（早退、只弹 toast），
   *    改造前就是这个语义 —— 早退时弹窗**不关**。
   */
  private jumpToBookmark(row: BookmarkRow): void {
    let idx = row.chapterIndex ?? 0
    let pos = row.chapterPos ?? 0
    // ── 电脑端书签（chapterIndex/chapterPos = -1，坐标系未知，审计 H3/H6）──────────
    // 网页端的章号是它自己的切分口径，原样当目录下标会**跳到错误的章**甚至越界
    // （`:6313` 旧实现）；现在改按 `chapterName`（网页传的是该章首段正文）做标题匹配。
    if (idx < 0) {
      idx = this.catalogIndexByTitle(String(row.chapterName ?? ''))
      pos = 0
      if (idx < 0) {
        this.getUIContext().getPromptAction().showToast({
          message: '这条书签来自电脑端，手机端未能匹配到章节'
        })
        return
      }
    }
    const item = this.CatalogList.getData(idx)
    if (item === undefined || item === null) {
      this.getUIContext().getPromptAction().showToast({ message: '章节已不存在' })
      return
    }
    const spine = this.getResourceItemByCatalog(item).index
    hilog.info(0x0000, 'testTag', 'bmJump(dialog): catalog=%{public}d → spine=%{public}d node=%{public}d',
      idx, spine, pos)
    // 2026-10-13 拆分：书签已独立成 `ReaderBookmarkDialog` ⇒ 关**书签**弹窗。
    // 同时兜底关一下目录弹窗（正常情况下它为 null，`?.` 无副作用）——
    // 防的是"两个弹窗控制器都非空"的异常态把面板留在屏幕上。
    this.readerBookmarkDialog?.close()
    this.readerCatalogDialog?.close()
    // ⚠️ 必须 noFallback：书签的 char 是 0，落位判定一旦不中就会触发逐页翻页逼近
    //    （用户实测：点远处书签，屏幕一路播放翻页动画翻过去，最长 60 页）。
    this.requestLocate(spine, pos, 0, false, true)
    // ★ 钉住书签锚点（用户方案）：切档时优先用它，避免自绘层页首把书签节点顶掉。
    this.anchorSpine = spine
    this.anchorNode = pos
    this.anchorChar = 0
    this.anchorValid = true
  }

  // 2026-11-03（R3 收尾）：pdfScale（PDF 满宽基准） —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。

  // 2026-11-03（R3 收尾）：缩放入口与状态广播 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。

  // 2026-11-04（P3 批 A-5）：`publishReadModeFlag()` 已搬到 `common/reader/ReaderSession.ets`
  //   （连"为什么必须走 AppStorage / 取值只有 'none' 与 '' 两种"注释一起搬）。
  //   ⚠️ 判定仍在**本页**：`this.readMode === READ_MODE_NONE` 用的是本页模块常量，且
  //   `noAnimModeOn()` 的口径（多"非预览格式 + 无转换错误"两条件）**不能**顶替这个判定。

  // 2026-11-03（R3 收尾）：平移夹取/软边界/回弹 —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。

  // 2026-11-03（R3 收尾）：resetPdfZoom（唯一出口已不存在） —— PDF 已统一进 PdfViewerPage，此段不可达，已删除。

  /**
   * **仅预览格式（.doc）说明卡**（2026-10-19）。
   *
   * 用户拍板：「在阅读器层面，检测到此类文件，关闭所有预览以外的功能，用户点击显示效果为
   * 该格式仅供预览」。所以这里只有三样东西：说明、去系统预览、返回。
   * 不显示任何阅读设置/听书/目录/进度入口 —— 因为 `.doc` 既不支持排版也不支持取正文。
   */
  @Builder
  PreviewOnlyPanel() {
    Column({ space: 18 }) {
      Blank().layoutWeight(1)
      Text('该格式仅供预览')
        .fontSize(20)
        .fontWeight(700)
        .fontColor($r('app.color.text_primary'))
      Text((this.bookData.bookName ?? '该文件') + '\n\n.doc 是 Word 97-2003 的二进制格式，'
        + '暂不支持正文排版；因此在本页里换字体、调字号、主题、目录、听书、进度记录都不适用。\n'
        + '如需完整阅读，请用 Word/WPS 另存为 .docx 后再导入。')
        .fontSize(13)
        .lineHeight(20)
        .textAlign(TextAlign.Center)
        .fontColor($r('app.color.text_secondary'))
        .padding({ left: 32, right: 32 })
      Button('用系统预览打开')
        .fontSize(15)
        .height(44)
        .width(200)
        .backgroundColor($r('app.color.sub_btn_bg'))
        .fontColor($r('app.color.sub_btn_fg'))
        .onClick(() => {
          this.openSystemPreview();
        })
      Button('返回书架')
        .fontSize(14)
        .height(40)
        .width(160)
        .backgroundColor(Color.Transparent)
        .fontColor($r('app.color.text_secondary'))
        .onClick(() => {
          AppRouter.pop();
        })
      Blank().layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.page_bg'))
  }

  /**
   * 调 PreviewKit 打开系统预览（`.doc` 的唯一可用路径，官方 `@hms.filemanagement.filepreview.d.ts:63`）。
   * 失败只 toast，不抛。
   */
  private openSystemPreview(): void {
    try {
      const path: string = this.bookData.bookUrl ?? '';
      if (path.length === 0) {
        showMessage('文件路径为空');
        return;
      }
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const info: filePreview.PreviewInfo = {
        title: this.bookData.bookName ?? '文档',
        uri: fileUri.getUriFromPath(path),
        mimeType: 'application/msword'
      };
      filePreview.openPreview(ctx, info).catch((e: BusinessError): void => {
        hilog.error(0x0000, 'testTag', 'openPreview err %{public}s', JSON.stringify(e));
        showMessage('系统预览打开失败：' + (e.message ?? '未知错误'));
      });
    } catch (e) {
      showMessage('系统预览打开失败');
    }
  }

  /**
   * 根据目录项获取章节位置信息
   *
   * @param catalogItem 书籍目录节点
   * @returns 返回找到的章节位置信息或默认的空章节位置信息
   */
  private getResourceItemByCatalog(catalogItem: bookParser.CatalogItem): bookParser.SpineItem {
    // 获取目录项中的内容文件引用，如果没有则默认为空字符串
    let resourceFile = catalogItem.resourceFile || '';

    // 获取默认处理程序中的书脊内容列表，如果没有则默认为空数组
    let spineList: bookParser.SpineItem[] = this.BookHandler?.getSpineList() || []

    // 过滤书脊内容列表，找出href与内容文件引用匹配的章节位置信息
    let resourceItemArr = spineList.filter(item => item.href === resourceFile);

    // 如果找到了匹配的章节位置信息，则返回第一个匹配的章节位置信息
    if (resourceItemArr.length > 0) {
      hilog.info(0x0000, 'testTag', 'getResourceItemByCatalog get resource ', resourceItemArr[0]);
      let resourceItem = resourceItemArr[0];
      return resourceItem;
      // 如果没有找到匹配的章节位置信息，但书脊内容列表有项，则返回书脊内容列表的第一项
    } else if (spineList.length > 0) {
      hilog.info(0x0000, 'testTag', 'getResourceItemByCatalog get resource in resourceList', spineList[0]);
      return spineList[0];
      // 如果书脊内容列表为空，则返回一个空的章节位置信息对象
    } else {
      hilog.info(0x0000, 'testTag', 'getResourceItemByCatalog get resource in escape');
      return {
        idRef: '',
        index: 0,
        href: '',
        properties: ''
      };
    }
  }
}

