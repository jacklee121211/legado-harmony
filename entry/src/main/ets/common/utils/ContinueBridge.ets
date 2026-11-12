/**
 * 应用接续（无缝流转）桥接层 —— 完整实现（2026-10-24 第二次大修）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 一、官方要求（全部来自 `devecocli docs` + SDK d.ts 取证）
 * ══════════════════════════════════════════════════════════════════════════
 * · `abilities[].continuable: true`
 * · **API12 起无需任何权限**（同 BundleName 也不需要 AGC 接续服务）
 * · 源端 `onContinue(wantParam)` + `AGREE/REJECT`；API12 起支持 **async** 版本
 * · 对端 `onCreate`/`onNewWant` → `LaunchReason.CONTINUATION`
 * · **接续拉起时框架调 `onWindowStageRestore()` 而非 `onWindowStageCreate()`**
 *   （SDK `UIAbility.d.ts:412-427` NOTE，冷/热启动都一样）
 * · `setMissionContinueState(ACTIVE/INACTIVE)` 控制接续入口是否显示
 * · `context.restoreWindowStage(localStorage)` 必须主线程调用
 * · wantParam 系统保留键：`version` / `targetDevice` / `sessionId`（不可占用）
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 二、书文件怎么过河 —— **必须走分布式数据对象 + Asset**（本次修正的关键）
 * ══════════════════════════════════════════════════════════════════════════
 * ❌ 曾经的错误实现：把书拷进 `context.distributedFilesDir`，对端用同一路径读。
 *    真机日志实证（`docs/日志.md` 21:39:32 / 21:39:45）：
 *      源端 `stageBookFile: ok ... -> /data/storage/el2/distributedfiles/ljcontinue_步步生莲.txt`
 *      对端 `staged path=... exists=false`      ← 同一路径在对端根本不存在
 *    ⇒ `distributedFilesDir` **不是跨设备共享盘**，文件不会自己跑过去。
 *
 * ✅ 官方正确机制（documentId `data-sync-of-distributed-data-object` 原文）：
 *    「**资产同步机制**：在分布式数据对象中，可以使用资产类型 `Asset` 来描述本地
 *      实体资产文件，分布式数据对象跨设备同步时，**该文件会和数据一起同步到其他
 *      设备上**。」
 *    「分布式数据对象加入 session 时，如果它的数据与 session 中的数据不同，则它会
 *      更新 session 中的数据。如果希望加入时得到 session 中的数据，需要将对象的
 *      属性的值设置为 **undefined**（资产类型的属性则是将它的各个属性值设置为
 *      **空字符串**）。」
 *    「对端加入组网的分布式数据对象**不能为临时变量**（on 是异步回调，可能在
 *      onCreate 结束后才执行，临时变量被释放会空指针）。」
 *    「分布式数据对象需要**先激活（setSessionId）再持久化（save）**。」
 *    「跨端迁移场景下，每个分布式数据对象大小不超过 **150KB**」
 *      ⇒ 所以**元数据走 wantParam**（几百字节），对象里只放 Asset 一个根属性。
 *
 * 完整链路：
 *   源端：书 → distributedFilesDir → `commonType.Asset` → create DataObject
 *         → genSessionId → setSessionId → **await save()** → sessionId 塞 wantParam
 *   对端：create 空 DataObject（Asset 各字段空串）→ **先 on('status')** → setSessionId
 *         → 收到 `restored` → 读出 Asset → 拷进自己 filesDir → 交给导入管线
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 三、同步什么（用户 2026-10-24 逐条拍板）
 * ══════════════════════════════════════════════════════════════════════════
 * ✅ **进度**：`spineIndex + domPos` 主坐标，外加 `nodeIndex + charOffset` 备用坐标
 *    （domPos 若被引擎忽略/格式异常，对端用自己重算的 `domPosFor(node,char)` 兜底）
 * ✅ **排版**：`fontName / fontPath / fontWeight / fontColor / themeColor /
 *    themeBgImg / nightMode / flipMode` + 本书背景记录（含模糊）
 *    —— 用户原话：「除了字号和行距，都需要接续」
 * ❌ **字号 `fontSize` / 行距 `lineHeight`** —— 屏幕比例不同，真正影响体验的只有这两个
 * ❌ **`scaledDensity / viewPortWidth / viewPortHeight`** —— 设备度量，绝不能跨设备带
 * ❌ 听书：对端**不理会**，用户要听自己点（用户原话）
 * ❌ 对端字号行距：**完全不碰**，没设置过就用它自己的默认（用户原话）
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 四、进度定位为什么用字符锚点而不是页码/百分比
 * ══════════════════════════════════════════════════════════════════════════
 * 三套翻页模式（仿真/横滑由引擎分页、滚动走像素）+ 两端屏幕尺寸与字号不同
 * ⇒ 页码、像素、章节内百分比全部不可迁移（百分比还会因每页字数不同而指向不同句子）。
 * `ReaderComponentController.startPlay(spineIndex, domPos)` 的 `domPos` 是
 * **与排版解耦的 DOM 位置**（`ReaderPage3.domPosFor(node,char)` =
 * `${2*node+1}=0#${char};@;0`），对端按自己的排版重新分页后，把包含该位置的页
 * 推出来 ⇒ 精度到"块内字符"，跨设备/跨字号/跨翻页模式都成立。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 五、事故教训（勿重蹈）
 * ══════════════════════════════════════════════════════════════════════════
 * ⚠️ 绝不从外部改写别的模块的持久位：曾把 `ReaderSetting_${bookName}` 写成 JSON
 *    字符串（那块存的是 readerSetting **对象**）⇒ 读回来类型错 ⇒ **进书黑屏且
 *    退出重进也黑**。排版信息一律**内存下发**（走 `ReaderRouteParam`）。
 * ⚠️ 背景落库必须走 `ReaderCustomBg.saveBook()`（键 `ReaderBg_<书名>` + 登记覆盖表）。
 */
import { Want, common, AbilityConstant } from '@kit.AbilityKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { distributedDataObject, commonType } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ReaderCustomBg, ReaderBgRecord } from './ReaderCustomBg';
// 皮肤自定义素材的资产通道开关（2026-11-13；纯常量文件，无循环依赖）
import { SKIN_ASSET_TRANSFER_ENABLED, SKIN_PACK_MAX_BYTES, SkinPack } from '../theme/SkinCore';
import { SkinStore } from '../theme/SkinStore';

/** 一次接续要带过去的东西（元数据走 wantParam） */
export interface ContinuePayload {
  /** 书名（本工程 bookName **含扩展名**） */
  bookName: string;
  /** 书文件路径（源端沙箱路径；对端用于二次校验） */
  bookUrl: string;
  /** 章节标题（提示用） */
  chapterTitle: string;
  /** 章节索引（= spineIndex） */
  spineIndex: number;
  /** 主坐标：字符级 DOM 锚点 */
  domPos: string;
  /** 备用坐标：块节点下标（0 基） */
  nodeIndex: number;
  /** 备用坐标：节点内字符偏移 */
  charOffset: number;
  /** 字体族名 */
  fontName: string;
  /** 字体文件路径 */
  fontPath: string;
  /** 字重（加粗） */
  fontWeight: number;
  /** 字色 */
  fontColor: string;
  /** 主题色 */
  themeColor: string;
  /** 背景图/材质 */
  themeBgImg: string;
  /** 日/夜：true = 夜间 */
  nightMode: boolean;
  /** 翻页模式（仿真/横滑/滚动） */
  flipMode: string;
  /** 本书自定义背景记录 JSON（含模糊参数；超长不带） */
  bgJson: string;
  /**
   * 本书书签（JSON 数组 `ContinueBookmark[]`，见 `common/reader/ContinueBookmarks.ets`）。
   * 空串 = 没有可迁移的书签。体积上限 24KB（wantParam 总上限 <100KB）。
   */
  bookmarks: string;
  /**
   * 皮肤便携快照 JSON（`SkinContinuity.toJson()`；空串 = 未采集）。
   * 只含"能对着内置包名重建"的部分 —— 自定义素材（本机沙箱路径）一律剔除。
   */
  skin: string;
  /** 皮肤便携快照签名（对端据此判断"一致则跳过、不一致才写"，见 `SkinContinuity.align`） */
  skinSig: string;
  /**
   * **设置包** JSON（`SettingsContinuity.toJson()`，2026-11-13；空串 = 未采集）。
   * 与皮肤包分开两条通道：皮肤包 = 主题-阅读器里的皮肤像素；设置包 = 设置页的开关/档位
   * （信息窗整套、左右点按互换、音量键翻页、显示系统状态栏、显示文件拓展名、App 主题色）。
   */
  settings: string;
  /**
   * **下载主题包**元数据（2026-11-13 接续传包；空串/0 = 源端没在用下载包）。
   * 源端用的是 `source = local` 的主题包时，把 zip 作为资产一起传（见 `skinPackZip`），
   * 目标端按 `packId` 检查本地是否已装同版本，没有才安装 —— 离线也能保持一致。
   */
  packId: string;
  /** 包内容版本（与 `SkinPack.version` 一致） */
  packVer: number;
  /** 包 zip 的 sha256（安装时强校验） */
  packSha: string;
  /** 包显示名（日志/提示用） */
  packName: string;
  /**
   * 是否携带**阅读外观**（字体/颜色/日夜/翻页模式）。
   * PDF 阅读页没有 `ReaderSetting` ⇒ 发 false，对端据此**不套**视觉字段
   * （否则 `nightMode:false` 会把对端的阅读器强行切回日间）。
   * 老版本源端不带这个键 ⇒ `restoreFromWant` 按 **true** 兜底（保持原行为）。
   */
  hasVisual: boolean;
  /** PDF 当前页（**0 基**页码；-1 = 不是 PDF 或没有页码） */
  pdfPage: number;
  /** PDF 总页数（仅日志/边界校验；0 = 未知） */
  pdfPageCount: number;
  /** 分布式数据对象 sessionId（书文件靠它过河） */
  sessionId: string;
  /** true = 源端当时在听书（仅日志/后续策略；对端不自动播） */
  listenMode: boolean;
}

/**
 * 分布式数据对象的形状。
 * ⚠️ 只有一个根属性 `bookAsset` —— 官方限制「跨端迁移场景下每个分布式数据对象
 *    不超过 150KB」，元数据一律走 wantParam，对象里只放资产引用。
 * · 2026-11-13 增 `skinAssets`（缺口 A，**默认不开**）：皮肤"相册导入素材"走同一条
 *   资产通道（官方「文件资产迁移」：文件 → distributedFilesDir → Asset → DDO 根属性 →
 *   save(targetDevice)）。`Assets = Array<Asset>`（SDK `@ohos.data.commonType.d.ts:150-156`，
 *   `@since 11`；DDO 侧数组同步官方要求 API 20+，本机 API 26）。
 *   150KB 限的是**对象数据**，资产文件本体随对象单独同步（书文件实测 5.9MB 可过，
 *   见 `docs/日志.md` 23:45:19 `onAssetRestored: size=5950220`）。
 */
interface ContinueDataObject {
  bookAsset: commonType.Asset;
  /**
   * 皮肤自定义素材：**一图一个根属性**（`skinAsset0..5`），不是数组。
   *
   * ⚠️ 2026-11-13 真机两轮实测（两台真机，日志 `docs/日志.md` 01:49:58 / 01:53:09）：
   *  · 写成 `skinAssets: commonType.Assets` 数组（官方声明 API20+ 支持）时，
   *    **资产对象过河了、文件没过来** —— 对端能读到 `name/path/uri/size`（9.35MB），
   *    但 `fs.accessSync(该 path)` 为 false ⇒ 文件本体没同步到本机；
   *    （两次对照：`skinAssets=[]` 时连对象都拿不到；`skinAssets=undefined` 时对象到了、文件没到）
   *  · 同一份代码里 `bookAsset`（**单个** Asset 根属性）每次都正常过河（6.12MB 实测）。
   * ⇒ 改回官方「API20 之前的多资产写法」原文：「如需同步多个资产，可将每个资产作为
   *   分布式数据对象的一个根属性实现」（documentId `guides/…/分布式数据对象跨设备数据同步_(ArkTS)`）。
   */
  skinAsset0?: commonType.Asset;
  skinAsset1?: commonType.Asset;
  skinAsset2?: commonType.Asset;
  skinAsset3?: commonType.Asset;
  skinAsset4?: commonType.Asset;
  skinAsset5?: commonType.Asset;
  /**
   * 下载主题包的 zip（2026-11-13）：**单个** Asset 根属性（同 `bookAsset` 的已验证写法）。
   * 源端没在用下载包 ⇒ 不填（DDO 形状与旧版一致）；目标端声明空槽位，等源端覆盖。
   */
  skinPackZip?: commonType.Asset;
}

const TAG: string = 'ContinueBridge';
const DOMAIN: number = 0x0000;

export class ContinueBridge {
  // ── AppStorage 键（统一 CONTINUE_ 前缀）──────────────────────────────────
  /** 待消费的接续数据（Index 订阅） */
  static readonly KEY_PENDING: string = 'CONTINUE_PENDING';
  /** 源端"当前阅读/听书态"（onContinue 从这里取） */
  static readonly KEY_LIVE: string = 'CONTINUE_LIVE';
  /** 源端"当前是否处于可接续页面"（onContinue 的最后一道防线） */
  static readonly KEY_ACTIVE: string = 'CONTINUE_READER_ACTIVE';
  /** 对端：Asset 已就绪后的**本机**文件路径（Index 轮询它） */
  static readonly KEY_ASSET_PATH: string = 'CONTINUE_ASSET_PATH';
  /**
   * 对端：皮肤自定义素材的落地映射（JSON `Record<传输名, 本机绝对路径>`，2026-11-13 缺口 A）。
   * 由 `onAssetRestored` 写、`SkinContinuity.apply` 按传输名查；整份接续消费完随 payload 清空。
   */
  static readonly KEY_SKIN_ASSETS: string = 'CONTINUE_SKIN_ASSETS';
  /**
   * 对端：接续传过来的**主题包 zip** 的本机路径（2026-11-13；'' = 没带/还没到）。
   * `Index.continueOpenReader` 轮询它 → `SkinInstaller.installZipFile()` 装完再对齐皮肤。
   */
  static readonly KEY_PACK_ZIP: string = 'CONTINUE_PACK_ZIP';

  /** wantParam 自定义键前缀（避开系统保留键 version/targetDevice/sessionId） */
  private static readonly W_PREFIX: string = 'ljContinue';
  /** 背景 JSON 体积上限 */
  private static readonly BG_JSON_MAX: number = 4000;
  /** 皮肤自定义素材落地目录（与主题面板「相册导入」同源：`filesDir/skins/custom/lib`） */
  private static readonly SKIN_LIB_SUB: string = '/skins/custom/lib';
  /** 暂存文件名前缀 */
  private static readonly STAGE_PREFIX: string = 'ljcontinue_';

  /**
   * 源端持有的分布式数据对象。
   * ⚠️ 必须是类成员（官方：不能是临时变量，异步回调可能在作用域结束后才触发）。
   */
  private static srcObject: distributedDataObject.DataObject | null = null;
  /** 对端持有的分布式数据对象（同上，必须常驻） */
  private static dstObject: distributedDataObject.DataObject | null = null;

  // ══════════════════════════════════════════════════════════════════════════
  // 接续可用性开关（官方 setMissionContinueState）
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 声明"本应用此刻是否允许被接续"。
   * 进入阅读页/听书 → ACTIVE；离开 → INACTIVE。系统层面直接不显示入口。
   * ⚠️ 部分设备（如不支持分布式业务的 Wearable）该接口不生效 ⇒ onContinue 里仍有
   *    `isActive()` 兜底。
   */
  static setMissionActive(ctx: common.UIAbilityContext | null, active: boolean): void {
    AppStorage.setOrCreate(ContinueBridge.KEY_ACTIVE, active);
    if (ctx === null) {
      return;
    }
    const state: AbilityConstant.ContinueState = active
      ? AbilityConstant.ContinueState.ACTIVE
      : AbilityConstant.ContinueState.INACTIVE;
    try {
      ctx.setMissionContinueState(state).then(() => {
        hilog.info(DOMAIN, TAG, 'setMissionContinueState: %{public}s', String(active));
      }).catch((e: Object) => {
        // 接续过程中 scb 可能已断（真机日志 `AMC1558 scb call ... err`），属预期，不阻断
        hilog.warn(DOMAIN, TAG, 'setMissionContinueState failed: %{public}s',
          e instanceof Error ? e.message : String(e));
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setMissionContinueState throw: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  static isActive(): boolean {
    return AppStorage.get<boolean>(ContinueBridge.KEY_ACTIVE) === true;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 接续会话代际（2026-11-06，真机日志实证的竞态）
  // ══════════════════════════════════════════════════════════════════════════
  // 现场真机日志：折叠展开重建阅读页时，新页 aboutToAppear 先 setMissionActive(true)
  // （`.904 setMissionContinueState: true`），**旧页**的 aboutToDisappear 后到，
  // 又把它写回 false（`.159 setMissionContinueState: false`）⇒ 用户明明在看书，
  // 系统接续入口却是关闭态。两个写入方没有代际校验，"谁最后写谁赢"变成了
  // "谁销毁得慢谁赢"。
  // ⇒ 本页进入时领一个**令牌**，销毁时只有**当前代**的令牌才能关闸；过期令牌
  //   只记日志、不覆盖。`setMissionActive()` 仍是唯一系统调用通路（单一通路）。
  /** 接续会话代际计数（单调递增） */
  private static missionSeq: number = 0;
  /** 当前持有 ACTIVE 的会话令牌；-1 = 无归属 */
  private static missionOwner: number = -1;

  /**
   * 阅读页进入：登记为当前接续会话并置 ACTIVE。
   * @returns 本次会话令牌 —— aboutToDisappear 时必须原样传回 `closeReaderSession`
   */
  static openReaderSession(ctx: common.UIAbilityContext | null): number {
    const token: number = ++ContinueBridge.missionSeq;
    ContinueBridge.missionOwner = token;
    ContinueBridge.setMissionActive(ctx, true);
    hilog.info(DOMAIN, TAG, 'openReaderSession: token=%{public}d', token);
    return token;
  }

  /**
   * 阅读页销毁：**只有最新一代**才允许把接续开关关掉。
   * 折叠重建时旧页的销毁回调会晚于新页的进入回调到达（见上方竞态说明），
   * 过期令牌的 close 只记日志、不写系统。
   *
   * 与旧 `leaveReader` 的口径一致：这里**只关开关、不删阅读态**（KEY_LIVE 快照保留）
   * —— 键回落场景「读到某处 → 退回书架 → 立刻接续」靠它不 REJECT；
   * 真正的门禁是 mission state。
   */
  static closeReaderSession(ctx: common.UIAbilityContext | null, token: number): void {
    if (token !== ContinueBridge.missionOwner) {
      hilog.info(DOMAIN, TAG,
        'closeReaderSession: stale token %{public}d (owner=%{public}d), skip',
        token, ContinueBridge.missionOwner);
      return;
    }
    ContinueBridge.missionOwner = -1;
    ContinueBridge.setMissionActive(ctx, false);
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 源端：登记当前阅读态
  // ══════════════════════════════════════════════════════════════════════════

  static publish(p: ContinuePayload): void {
    if (p.bookName.length === 0) {
      return;
    }
    AppStorage.setOrCreate(ContinueBridge.KEY_LIVE, JSON.stringify(p));
  }

  static live(): ContinuePayload | null {
    const raw: string = AppStorage.get<string>(ContinueBridge.KEY_LIVE) ?? '';
    return ContinueBridge.parse(raw);
  }

  /**
   * 源端（**PDF 阅读页**）：登记"读到第几页"（2026-11-09 新增）。
   *
   * ── 为什么 PDF 必须单独一个发布入口，而不是复用阅读页那套 ──────────────────
   * `PdfViewerPage` 没有 `ReaderSetting`（那是 ReaderKit 文本引擎的设置）⇒ 外观字段全空，
   * 并把 `hasVisual` 置 false。否则 `nightMode:false` 会被对端当成"源端是日间"强行套用，
   * 把用户在对端的夜间阅读器切回日间 —— 这是必须显式表达的差异，不能靠"空串碰巧不覆盖"。
   * 进度坐标也换成**页码**（`PdfViewerPage` 的 `pageIndex`，落库在 `books.durChapterIndex`）。
   *
   * @param page 当前页（**0 基**）；<0 = 还没打开好 ⇒ 不发布
   * @param pageCount 总页数（0 = 未知，仅日志用）
   * @param bookmarksJson `ContinueBookmarks.serialize()` 的产物（PDF 书签 = 页码书签，同样可迁移）
   */
  static publishPdf(bookName: string, bookUrl: string, chapterTitle: string,
    page: number, pageCount: number, bookmarksJson: string): void {
    if (bookName.length === 0 || page < 0) {
      return;
    }
    const p: ContinuePayload = {
      bookName: bookName,
      bookUrl: bookUrl,
      chapterTitle: chapterTitle,
      // PDF 没有 spine/块节点概念 ⇒ 显式 -1/空，让任何误走阅读页的分支都回退"本机进度"
      spineIndex: -1,
      domPos: '',
      nodeIndex: -1,
      charOffset: 0,
      // 外观一律空 + hasVisual=false（见方法注释）
      fontName: '',
      fontPath: '',
      fontWeight: 0,
      fontColor: '',
      themeColor: '',
      themeBgImg: '',
      nightMode: false,
      flipMode: '',
      bgJson: '',
      bookmarks: bookmarksJson,
      // PDF 页里看不到皮肤，带过去只会平白改对端阅读器的外观 ⇒ 不带
      skin: '',
      skinSig: '',
      settings: '',
      // PDF 页不走皮肤系统 ⇒ 也不传主题包（fillWantParam 侧仍会按"正在用的下载包"补，
      // 但 PDF 接续时对端本来就不会应用皮肤，这里显式置空避免误导）
      packId: '',
      packVer: 0,
      packSha: '',
      packName: '',
      hasVisual: false,
      pdfPage: page,
      pdfPageCount: pageCount,
      sessionId: '',
      listenMode: false
    };
    ContinueBridge.publish(p);
    hilog.info(DOMAIN, TAG, 'publishPdf: book=%{public}s page=%{public}d/%{public}d bm=%{public}d bytes',
      bookName, page, pageCount, bookmarksJson.length);
  }

  /** 源端：把阅读态灌进 `wantParam`（不含 sessionId，那个由 createSession 补） */
  static fillWantParam(wantParam: Record<string, Object>): ContinuePayload | null {
    const p: ContinuePayload | null = ContinueBridge.live();
    if (p === null || !ContinueBridge.isActive()) {
      hilog.info(DOMAIN, TAG, 'fillWantParam: reject (live=%{public}s active=%{public}s)',
        String(p !== null), String(ContinueBridge.isActive()));
      return null;
    }
    const pre: string = ContinueBridge.W_PREFIX;
    wantParam[pre + 'BookName'] = p.bookName;
    wantParam[pre + 'BookUrl'] = p.bookUrl;
    wantParam[pre + 'ChapterTitle'] = p.chapterTitle;
    wantParam[pre + 'Spine'] = p.spineIndex;
    wantParam[pre + 'DomPos'] = p.domPos;
    wantParam[pre + 'Node'] = p.nodeIndex;
    wantParam[pre + 'Char'] = p.charOffset;
    wantParam[pre + 'FontName'] = p.fontName;
    wantParam[pre + 'FontPath'] = p.fontPath;
    wantParam[pre + 'FontWeight'] = p.fontWeight;
    wantParam[pre + 'FontColor'] = p.fontColor;
    wantParam[pre + 'ThemeColor'] = p.themeColor;
    wantParam[pre + 'ThemeBgImg'] = p.themeBgImg;
    wantParam[pre + 'NightMode'] = p.nightMode;
    wantParam[pre + 'FlipMode'] = p.flipMode;
    wantParam[pre + 'BgJson'] = p.bgJson;
    wantParam[pre + 'Bm'] = p.bookmarks;
    wantParam[pre + 'Skin'] = p.skin;
    wantParam[pre + 'SkinSig'] = p.skinSig;
    wantParam[pre + 'Settings'] = p.settings;
    wantParam[pre + 'Visual'] = p.hasVisual;
    wantParam[pre + 'PdfPage'] = p.pdfPage;
    wantParam[pre + 'PdfPages'] = p.pdfPageCount;
    wantParam[pre + 'Listen'] = p.listenMode;
    // 接续传包（2026-11-13）：源端正在用的**下载包**元数据（内置包不传，两端 rawfile 都有）。
    // ⚠️ 没有 zip 副本时**连元数据也不发** —— 否则目标端会白等 6s（等一个永远不会到的包）
    // 再走降级，用户看到的是"卡一下 + 主题包未同步"。
    const usedPack: SkinPack | null = SkinStore.localPackInUse();
    const usedZip: string = SkinStore.zipOfInUse();
    if (usedPack !== null && usedZip.length > 0) {
      wantParam[pre + 'PackId'] = usedPack.id;
      wantParam[pre + 'PackVer'] = usedPack.version ?? 0;
      wantParam[pre + 'PackSha'] = usedPack.sha256 ?? '';
      wantParam[pre + 'PackName'] = usedPack.name;
      hilog.info(DOMAIN, TAG, 'fillWantParam: pack=%{public}s v=%{public}d zip=%{public}s',
        usedPack.id, usedPack.version ?? 0, usedZip);
    }
    hilog.info(DOMAIN, TAG,
      'fillWantParam: book=%{public}s spine=%{public}d node=%{public}d char=%{public}d domPos=%{public}s listen=%{public}s',
      p.bookName, p.spineIndex, p.nodeIndex, p.charOffset, p.domPos, String(p.listenMode));
    return p;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 源端：书文件 → Asset → 分布式数据对象 → sessionId
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 把书文件拷进 `distributedFilesDir` 并构造 `commonType.Asset`。
   * @returns Asset；失败 undefined（调用方仍可只传元数据，对端会提示缺书）
   */
  static buildAsset(ctx: common.UIAbilityContext, bookUrl: string, bookName: string): commonType.Asset | undefined {
    if (bookUrl.length === 0) {
      return undefined;
    }
    try {
      if (!fs.accessSync(bookUrl)) {
        hilog.warn(DOMAIN, TAG, 'buildAsset: source not found %{public}s', bookUrl);
        return undefined;
      }
      const dir: string = ctx.distributedFilesDir;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      // ⚠️⚠️ 2026-10-23 关键修正（真机日志定案）：**不能给暂存文件加前缀**。
      //
      // 事故（`docs/日志.md` 23:45:19）：
      //   `onAssetRestored: name=ljcontinue_神墓.txt ... size=5950220`   ← 文件到了
      //   `importContinueBook: CopyFile ok=true`                          ← 导入成功
      //   `importContinueBook: relookup hits=0`                           ← 但查不到
      // 根因：`FileHandler.CopyFile()`（FileHandler.ets:69）用
      //   `dstPath = filesDir + '/' + file.name` 当目标名 ⇒ 加了 `ljcontinue_` 前缀后，
      //   书在 B 端被存成 `ljcontinue_神墓.txt`、入库名也是它 ⇒ 与源端 `神墓.txt`
      //   对不上 ⇒ `isExistBooks(url,name)` 命中 0 ⇒ 兜底 `getLastReadBook()` 拿了
      //   别的书 ⇒ 弹「没有这本书」。
      // 修法：暂存文件**直接用书名本身**（本工程 bookName 已含扩展名），
      //   这样 CopyFile 落地后文件名/书名/路径与源端完全一致。
      const safe: string = bookName.replace(/[\\/:*?"<>|]/g, '_');
      const dst: string = dir + '/' + safe;
      fs.copyFileSync(bookUrl, dst);
      const st = fs.statSync(dst);
      const asset: commonType.Asset = {
        name: safe,
        uri: fileUri.getUriFromPath(dst),
        path: dst,
        createTime: String(st.ctime),
        modifyTime: String(st.mtime),
        size: String(st.size)
      };
      hilog.info(DOMAIN, TAG, 'buildAsset: ok %{public}s (size=%{public}s)', dst, asset.size);
      return asset;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'buildAsset failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return undefined;
    }
  }

  /**
   * 源端（2026-11-13，缺口 A）：把皮肤"相册导入素材"拷进 `distributedFilesDir`，
   * 构造成 `commonType.Assets` 交给同一个分布式数据对象的 `skinAssets` 根属性。
   *
   * ⚠️ 只在 `SKIN_ASSET_TRANSFER_ENABLED` 打开时才会被调用（`EntryAbility.onContinue` 侧
   * 由 `SkinContinuity.customPathsInUse()` 直接短路返回空数组）；返回 undefined ⇒ DDO
   * 形状与旧版**逐字节一致**，书籍传输通道零改动。
   *
   * 文件名沿用源端原名（`<元素key>_<时间戳>.png`）—— 对端按同名落地，payload 的
   * `cust[{k,n}]` 里的 `n` 就是它。不做重命名是为了让日志/文件一眼对上元素。
   */
  static buildSkinAssets(ctx: common.UIAbilityContext,
    paths: string[]): commonType.Assets | undefined {
    if (!SKIN_ASSET_TRANSFER_ENABLED || paths.length === 0) {
      return undefined;
    }
    try {
      const dir: string = ctx.distributedFilesDir;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const out: commonType.Assets = [];
      for (let i = 0; i < paths.length; i++) {
        const src: string = paths[i];
        if (!fs.accessSync(src)) {
          hilog.warn(DOMAIN, TAG, 'buildSkinAssets: source missing %{public}s', src);
          continue;
        }
        const name: string = ContinueBridge.baseName(src);
        if (name.length === 0) {
          continue;
        }
        const dst: string = dir + '/' + name;
        fs.copyFileSync(src, dst);
        const st = fs.statSync(dst);
        const asset: commonType.Asset = {
          name: name,
          uri: fileUri.getUriFromPath(dst),
          path: dst,
          createTime: String(st.ctime),
          modifyTime: String(st.mtime),
          size: String(st.size)
        };
        out.push(asset);
      }
      hilog.info(DOMAIN, TAG, 'buildSkinAssets: staged %{public}d/%{public}d',
        out.length, paths.length);
      return out.length > 0 ? out : undefined;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'buildSkinAssets failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return undefined;
    }
  }

  /**
   * 源端（2026-11-13 接续传包）：把"正在使用的**下载**主题包"的 zip 拷进 `distributedFilesDir`
   * 并构造成**单个** Asset（与 `bookAsset` 同一套已验证写法）。
   *
   * · 文件名固定 `<id>_v<ver>.zip`（目标端按 `packId` 校验 id，不靠文件名猜内容）；
   * · 体积超过 `SKIN_PACK_MAX_BYTES`（50MB）直接放弃 —— 目标端会走"主题库下载"兜底；
   * · 返回 undefined ⇒ DDO 少一个根属性，与旧版行为一致（对端按降级处理）。
   */
  static buildPackZipAsset(ctx: common.UIAbilityContext, pack: SkinPack): commonType.Asset | undefined {
    try {
      const src: string = SkinStore.localZipPath(pack.id, pack.version ?? 0);
      if (!fs.accessSync(src)) {
        hilog.warn(DOMAIN, TAG, 'buildPackZipAsset: zip missing %{public}s', src);
        return undefined;
      }
      const size: number = fs.statSync(src).size;
      if (size <= 0 || size > SKIN_PACK_MAX_BYTES) {
        hilog.warn(DOMAIN, TAG, 'buildPackZipAsset: skip (size=%{public}d)', size);
        return undefined;
      }
      const dir: string = ctx.distributedFilesDir;
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const name: string = pack.id + '_v' + String(pack.version ?? 0) + '.zip';
      const dst: string = dir + '/' + name;
      fs.copyFileSync(src, dst);
      const st = fs.statSync(dst);
      const asset: commonType.Asset = {
        name: name,
        uri: fileUri.getUriFromPath(dst),
        path: dst,
        createTime: String(st.ctime),
        modifyTime: String(st.mtime),
        size: String(st.size)
      };
      hilog.info(DOMAIN, TAG, 'buildPackZipAsset: ok %{public}s (size=%{public}s)', dst, asset.size);
      return asset;
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'buildPackZipAsset failed: %{public}s', String(e));
      return undefined;
    }
  }

  /**
   * 源端：创建分布式数据对象并**持久化到对端设备**，返回 sessionId（'' = 失败）。
   *
   * ── 官方要求（documentId `最佳实践/跨端迁移/应用接续数据迁移/bpta-continue-data`）──
   * 「① 在 onContinue() 中使用 create() 创建分布式数据对象，把要迁移的数据填充进去；
   *   ② genSessionId() 生成组网 id，setSessionId() 激活；
   *   ③ 使用 **save()** 接口将已激活的分布式数据对象**持久化，确保源端退出后
   *      对端依然可以获取到数据**；
   *   ④ 将 sessionId 通过 want 传给对端。」
   * 「必须先 setSessionId 再 save。」
   * 「源端迁移后要退出的应用，应 **await** save() 执行完毕（API12 起 onContinue 有 async 版本）。」
   *
   * ── ⚠️⚠️ save() 的参数是对端 deviceId，不是 'local'（真机日志定案）──────────
   * 官方示例原文（同文档「基础数据迁移 · 源端保存迁移数据」）：
   *   `await this.distributedObject.save(wantParam.targetDevice as string)`
   * SDK `@ohos.data.distributedDataObject.d.ts`：
   *   `save(deviceId: string)` —
   *   「ID of the device where the data is **saved**. The default value is `local`」
   *
   * 真机事故（`docs/日志.md` 23:39:22）：传 `'local'` 时——
   *   A端 `createSession: ok sessionId=3670086053`（本地建成功）
   *   B端 `joinSession: setSessionId ok 3670086053`（也加入成功）
   *   B端 **再无任何 `dstObject status=` 事件**，9 秒后 `importContinueBook: asset timeout`
   * 原因：数据只持久化在 A 本机；A 接续后退出 ⇒ 组网里没有数据 ⇒ B 永远等不到 restored。
   * ⇒ 必须传 `targetDevice`（系统在 onContinue 的 wantParam 里预置的对端 networkId），
   *   数据才会落到 B，A 退出后 B 仍可恢复 —— 这才是官方那句"确保源端退出后对端依然
   *   可以获取到数据"的真实含义。
   *
   * @param targetDevice 对端 networkId（来自 `wantParam.targetDevice`）
   * @param skinAssets 皮肤自定义素材（2026-11-13 缺口 A；undefined = 不带/通道未启用）。
   *   ⚠️ 书文件缺失（`asset === undefined`）时**整条 session 都不建** ⇒ 皮肤素材也不传，
   *   对端按 `cust` 条目走降级（回落默认外观 + 提示），不会把死路径写进选择表。
   * @param packZip 下载主题包 zip（2026-11-13 接续传包；undefined = 没在用下载包/zip 缺失）
   */
  static async createSession(ctx: common.UIAbilityContext,
    asset: commonType.Asset | undefined, skinAssets: commonType.Assets | undefined,
    targetDevice: string, packZip?: commonType.Asset): Promise<string> {
    if (asset === undefined) {
      return '';
    }
    if (targetDevice.length === 0) {
      // 拿不到对端 deviceId 就**不能**用 'local' 硬顶（那等于没传，A 退出即丢）
      hilog.error(DOMAIN, TAG, 'createSession: targetDevice empty, cannot persist to peer');
      return '';
    }
    try {
      const source: ContinueDataObject = { bookAsset: asset };
      // 缺口 A：一图一个根属性（见 `ContinueDataObject` 注释）。最多 6 张 = 6 个元素各 1 张。
      if (skinAssets !== undefined && skinAssets.length > 0) {
        if (skinAssets.length > 0) {
          source.skinAsset0 = skinAssets[0];
        }
        if (skinAssets.length > 1) {
          source.skinAsset1 = skinAssets[1];
        }
        if (skinAssets.length > 2) {
          source.skinAsset2 = skinAssets[2];
        }
        if (skinAssets.length > 3) {
          source.skinAsset3 = skinAssets[3];
        }
        if (skinAssets.length > 4) {
          source.skinAsset4 = skinAssets[4];
        }
        if (skinAssets.length > 5) {
          source.skinAsset5 = skinAssets[5];
        }
      }
      // 主题包（2026-11-13）：单个 Asset 根属性；**必须在 create 之前**赋值，
      // 否则对象已经按旧形状建好，后加属性不会同步（与 skinAsset0..5 同一时序要求）。
      if (packZip !== undefined) {
        source.skinPackZip = packZip;
      }
      const sessionId: string = distributedDataObject.genSessionId();
      const obj = distributedDataObject.create(ctx, source);
      ContinueBridge.srcObject = obj;
      obj.setSessionId(sessionId);
      // 官方：save(对端 deviceId) —— 持久化到对端，确保 A 退出后 B 仍能恢复
      await obj.save(targetDevice);
      hilog.info(DOMAIN, TAG, 'createSession: ok sessionId=%{public}s target=%{public}s',
        sessionId, targetDevice);
      return sessionId;
    } catch (e) {
      // ⚠️ 不要用 String(e)：BusinessError 不是 Error 实例，String() 只会得到
      //   `[object Object]`（真机日志就是这么把 401 参数错误吞掉的）。
      const be = e as BusinessError;
      const code: string = (be !== undefined && be !== null && be.code !== undefined)
        ? String(be.code) : '?';
      const msg: string = (be !== undefined && be !== null && be.message !== undefined)
        ? String(be.message) : String(e);
      hilog.error(DOMAIN, TAG, 'createSession failed: code=%{public}s msg=%{public}s', code, msg);
      return '';
    }
  }

  /** 源端：接续结束后释放对象（A 端退出前调用，失败无所谓） */
  static releaseSource(): void {
    if (ContinueBridge.srcObject === null) {
      return;
    }
    try {
      ContinueBridge.srcObject.setSessionId('');
    } catch (e) {
      // 忽略
    }
    ContinueBridge.srcObject = null;
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 对端：加入 session 并等 Asset 落地
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 对端：从 `want.parameters` 还原元数据（不含 Asset，Asset 走 DataObject）。
   */
  static restoreFromWant(want: Want): ContinuePayload | null {
    const params: Record<string, Object> | undefined = want.parameters;
    if (params === undefined || params === null) {
      return null;
    }
    const pre: string = ContinueBridge.W_PREFIX;
    const bookName: string = ContinueBridge.str(params[pre + 'BookName']);
    if (bookName.length === 0) {
      hilog.info(DOMAIN, TAG, 'restoreFromWant: not a continuation want');
      return null;
    }
    const p: ContinuePayload = {
      bookName: bookName,
      bookUrl: ContinueBridge.str(params[pre + 'BookUrl']),
      chapterTitle: ContinueBridge.str(params[pre + 'ChapterTitle']),
      spineIndex: ContinueBridge.num(params[pre + 'Spine']),
      domPos: ContinueBridge.str(params[pre + 'DomPos']),
      nodeIndex: ContinueBridge.num(params[pre + 'Node']),
      charOffset: ContinueBridge.num(params[pre + 'Char']),
      fontName: ContinueBridge.str(params[pre + 'FontName']),
      fontPath: ContinueBridge.str(params[pre + 'FontPath']),
      fontWeight: ContinueBridge.num(params[pre + 'FontWeight']),
      fontColor: ContinueBridge.str(params[pre + 'FontColor']),
      themeColor: ContinueBridge.str(params[pre + 'ThemeColor']),
      themeBgImg: ContinueBridge.str(params[pre + 'ThemeBgImg']),
      nightMode: ContinueBridge.bool(params[pre + 'NightMode']),
      flipMode: ContinueBridge.str(params[pre + 'FlipMode']),
      bgJson: ContinueBridge.str(params[pre + 'BgJson']),
      bookmarks: ContinueBridge.str(params[pre + 'Bm']),
      skin: ContinueBridge.str(params[pre + 'Skin']),
      skinSig: ContinueBridge.str(params[pre + 'SkinSig']),
      settings: ContinueBridge.str(params[pre + 'Settings']),
      packId: ContinueBridge.str(params[pre + 'PackId']),
      packVer: ContinueBridge.num(params[pre + 'PackVer']),
      packSha: ContinueBridge.str(params[pre + 'PackSha']),
      packName: ContinueBridge.str(params[pre + 'PackName']),
      // ⚠️ 老版本源端不写这个键 ⇒ **默认 true**（维持"外观照旧同步"的老行为）；
      //    只有明确写了 false（PDF 源端）才跳过外观。
      hasVisual: params[pre + 'Visual'] === undefined ? true : ContinueBridge.bool(params[pre + 'Visual']),
      pdfPage: ContinueBridge.num(params[pre + 'PdfPage']),
      pdfPageCount: ContinueBridge.num(params[pre + 'PdfPages']),
      sessionId: ContinueBridge.str(params[pre + 'Session']),
      listenMode: ContinueBridge.bool(params[pre + 'Listen'])
    };
    // Asset 路径先清空，等 DataObject restored 再填（避免读到上一轮的残留）
    AppStorage.setOrCreate(ContinueBridge.KEY_ASSET_PATH, '');
    AppStorage.setOrCreate(ContinueBridge.KEY_SKIN_ASSETS, '');
    AppStorage.setOrCreate(ContinueBridge.KEY_PACK_ZIP, '');
    AppStorage.setOrCreate(ContinueBridge.KEY_PENDING, JSON.stringify(p));
    hilog.info(DOMAIN, TAG,
      'restoreFromWant: book=%{public}s spine=%{public}d node=%{public}d char=%{public}d session=%{public}s listen=%{public}s',
      p.bookName, p.spineIndex, p.nodeIndex, p.charOffset, p.sessionId, String(p.listenMode));
    return p;
  }

  /**
   * 对端：加入源端建的 session，等 Asset 同步过来。
   *
   * 官方三条 ⚠️ 全部照做：
   *  ① 创建的空对象**所有属性设空**（资产类型 = 各字段空字符串），否则会**倒灌**
   *     覆盖源端数据；
   *  ② `on('status')` 必须在 `setSessionId()` **之前**注册，否则会错过 `restored`；
   *  ③ 对象不能是临时变量（存类成员 `dstObject`）。
   */
  static joinSession(ctx: common.UIAbilityContext, sessionId: string): void {
    if (sessionId.length === 0) {
      hilog.warn(DOMAIN, TAG, 'joinSession: empty sessionId, skip');
      return;
    }
    try {
      const emptyAsset: commonType.Asset = {
        name: '', uri: '', path: '', createTime: '', modifyTime: '', size: ''
      };
      const empty: ContinueDataObject = { bookAsset: emptyAsset };
      // 缺口 A：对端声明 6 个**资产槽位**，每个都按官方写法给"各个属性空字符串"
      // （不是 undefined、也不是空数组 —— 那份写法会把文件同步搞没，见 `ContinueDataObject` 注释）。
      if (SKIN_ASSET_TRANSFER_ENABLED) {
        empty.skinAsset0 = ContinueBridge.emptyAsset();
        empty.skinAsset1 = ContinueBridge.emptyAsset();
        empty.skinAsset2 = ContinueBridge.emptyAsset();
        empty.skinAsset3 = ContinueBridge.emptyAsset();
        empty.skinAsset4 = ContinueBridge.emptyAsset();
        empty.skinAsset5 = ContinueBridge.emptyAsset();
      }
      // 主题包槽位（2026-11-13）：**总是声明**（空字段），源端没带就保持空 ⇒ 不装包。
      empty.skinPackZip = ContinueBridge.emptyAsset();
      const obj = distributedDataObject.create(ctx, empty);
      ContinueBridge.dstObject = obj;
      // ② 先注册监听
      obj.on('status', (_sessionId: string, _networkId: string,
        status: 'online' | 'offline' | 'restored') => {
        hilog.info(DOMAIN, TAG, 'dstObject status=%{public}s', status);
        if (status !== 'restored') {
          return;
        }
        ContinueBridge.onAssetRestored(ctx);
      });
      // ① + 激活
      obj.setSessionId(sessionId);
      hilog.info(DOMAIN, TAG, 'joinSession: setSessionId ok %{public}s', sessionId);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'joinSession failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /**
   * `restored` 回调：把同步过来的 Asset 落成**本机可读路径**并广播给 Index。
   *
   * Asset 的 `path` / `uri` 在同步后指向系统为本应用落地的实体文件；
   * 这里按 path → uri 的顺序尝试，谁存在用谁（不同版本行为有差异，做双保险）。
   */
  private static onAssetRestored(ctx: common.UIAbilityContext): void {
    const obj = ContinueBridge.dstObject;
    if (obj === null) {
      return;
    }
    // 缺口 A：皮肤素材**先**落地（书文件缺失时也要尽量把皮肤恢复到位）
    try {
      ContinueBridge.stageSkinAssets(ctx, ContinueBridge.collectSkinAssets(obj));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'onAssetRestored: stage skin assets failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    // 接续传包（2026-11-13）：主题包 zip 也先落地（Index 装完包再对齐皮肤）
    try {
      ContinueBridge.stagePackZip(ctx, obj);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'onAssetRestored: stage pack zip failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
    try {
      const asset = obj['bookAsset'] as commonType.Asset;
      if (asset === undefined || asset === null) {
        hilog.warn(DOMAIN, TAG, 'onAssetRestored: no bookAsset');
        return;
      }
      hilog.info(DOMAIN, TAG,
        'onAssetRestored: name=%{public}s path=%{public}s uri=%{public}s size=%{public}s',
        asset.name, asset.path, asset.uri, asset.size);
      let local: string = '';
      if (asset.path !== undefined && asset.path.length > 0 && fs.accessSync(asset.path)) {
        local = asset.path;
      } else if (asset.uri !== undefined && asset.uri.length > 0) {
        const p: string = asset.uri.startsWith('file://')
          ? asset.uri.substring('file://'.length) : asset.uri;
        if (fs.accessSync(p)) {
          local = p;
        }
      }
      if (local.length === 0) {
        hilog.warn(DOMAIN, TAG, 'onAssetRestored: asset file not readable');
        return;
      }
      AppStorage.setOrCreate(ContinueBridge.KEY_ASSET_PATH, local);
      hilog.info(DOMAIN, TAG, 'onAssetRestored: ready %{public}s', local);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'onAssetRestored failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  /** 对端：导入完成后退出 session 并释放（避免对象泄漏，单应用上限 16 个） */
  static releaseTarget(): void {
    if (ContinueBridge.dstObject === null) {
      return;
    }
    try {
      ContinueBridge.dstObject.setSessionId('');
    } catch (e) {
      // 忽略
    }
    ContinueBridge.dstObject = null;
    AppStorage.setOrCreate(ContinueBridge.KEY_ASSET_PATH, '');
    AppStorage.setOrCreate(ContinueBridge.KEY_SKIN_ASSETS, '');
    // ⚠️ 刻意**不**清 `KEY_PACK_ZIP`：本方法可能在"缺书导入"之后、装包之前调用，
    //    清掉会让 `Index` 的等包分支白等 6s。包路径由 `clearPending()`（用完即丢）统一清理。
  }

  /**
   * 对端（缺口 A）：把同步过来的皮肤素材落成本机文件，并记 `传输名 → 绝对路径` 映射。
   *
   * 落点与主题面板「相册导入」同源（`filesDir/skins/custom/lib`）⇒ `SkinContinuity.apply`
   * 写回 `customPath = file:// + 绝对路径` 后，渲染侧 `selToSlot` 直接可用，不需要第二套路径规则。
   * 任何一步失败只跳过该图（该元素随后由 `apply` 走降级），**不阻断**书文件恢复。
   */
  /** 构造一个"全字段空字符串"的资产（官方要求对端资产槽位这么声明，才会被源端数据覆盖） */
  private static emptyAsset(): commonType.Asset {    const a: commonType.Asset = {
      name: '', uri: '', path: '', createTime: '', modifyTime: '', size: ''
    };
    return a;
  }

  /** 从对端 DDO 收集 6 个皮肤素材槽位里有内容的那些（`name` 非空才算有） */
  private static collectSkinAssets(obj: distributedDataObject.DataObject): commonType.Asset[] {
    const out: commonType.Asset[] = [];
    const slot = (a: commonType.Asset | undefined): void => {
      if (a !== undefined && a !== null && a.name !== undefined && a.name.length > 0) {
        out.push(a);
      }
    };
    slot(obj['skinAsset0'] as commonType.Asset);
    slot(obj['skinAsset1'] as commonType.Asset);
    slot(obj['skinAsset2'] as commonType.Asset);
    slot(obj['skinAsset3'] as commonType.Asset);
    slot(obj['skinAsset4'] as commonType.Asset);
    slot(obj['skinAsset5'] as commonType.Asset);
    return out;
  }

  /**
   * 对端（2026-11-13 接续传包）：把同步过来的主题包 zip 落成本机文件并广播路径。
   * 落点 `filesDir/skins_inbox/`（与已安装目录 `skins/` 分开，装不装由 Index 决定）。
   * 任何一步失败只记日志 —— 皮肤对齐会走缺口 D 的降级，不阻断开书。
   */
  private static stagePackZip(ctx: common.UIAbilityContext,
    obj: distributedDataObject.DataObject): void {
    const a = obj['skinPackZip'] as commonType.Asset;
    if (a === undefined || a === null || a.name === undefined || a.name.length === 0) {
      hilog.info(DOMAIN, TAG, 'stagePackZip: no pack zip (source not using downloaded pack)');
      return;
    }
    let src: string = '';
    if (a.path !== undefined && a.path.length > 0 && fs.accessSync(a.path)) {
      src = a.path;
    } else if (a.uri !== undefined && a.uri.length > 0) {
      const p: string = a.uri.startsWith('file://')
        ? a.uri.substring('file://'.length) : a.uri;
      if (fs.accessSync(p)) {
        src = p;
      }
    }
    if (src.length === 0) {
      hilog.warn(DOMAIN, TAG, 'stagePackZip: asset file not readable (name=%{public}s)', a.name);
      return;
    }
    try {
      const dir: string = ctx.filesDir + '/skins_inbox';
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const dst: string = dir + '/' + a.name;
      fs.copyFileSync(src, dst);
      AppStorage.setOrCreate(ContinueBridge.KEY_PACK_ZIP, dst);
      hilog.info(DOMAIN, TAG, 'stagePackZip: ready %{public}s (size=%{public}s)',
        dst, String(fs.statSync(dst).size));
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'stagePackZip failed: %{public}s', String(e));
    }
  }

  /** 对端：接续主题包 zip 的本机路径（'' = 没带/还没到） */
  static packZipPath(): string {
    return AppStorage.get<string>(ContinueBridge.KEY_PACK_ZIP) ?? '';
  }

  private static stageSkinAssets(ctx: common.UIAbilityContext,
    assets: commonType.Asset[]): void {    if (!SKIN_ASSET_TRANSFER_ENABLED) {
      return;
    }
    if (assets === undefined || assets === null || assets.length === 0) {
      hilog.warn(DOMAIN, TAG, 'stageSkinAssets: no skinAssets (old source or not carried)');
      return;
    }
    const dir: string = ctx.filesDir + ContinueBridge.SKIN_LIB_SUB;
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'stageSkinAssets: mkdir failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return;
    }
    const map = {} as Record<string, string>;
    let ok: number = 0;
    for (let i = 0; i < assets.length; i++) {
      const a: commonType.Asset = assets[i];
      if (a === undefined || a === null) {
        continue;
      }
      let local: string = '';
      try {
        const p: string = a.path ?? '';
        const u: string = a.uri ?? '';
        const q: string = u.startsWith('file://') ? u.substring('file://'.length) : u;
        // 2026-11-13 真机实测：资产**对象**能过河（name 有值），但 path/uri 在 restored 瞬间
        // 可能还读不到 —— 系统落文件比对象恢复稍慢。第 3 条按**同一分布式目录 + 同名**兜底，
        // 这正是源端 `buildSkinAssets()` 落的目录（两端 distributedFilesDir 是同一个逻辑目录）。
        const byName: string = ctx.distributedFilesDir + '/' + (a.name ?? '');
        if (p.length > 0 && fs.accessSync(p)) {
          local = p;
        } else if (q.length > 0 && fs.accessSync(q)) {
          local = q;
        } else if ((a.name ?? '').length > 0 && fs.accessSync(byName)) {
          local = byName;
        }
      } catch (e) {
        local = '';
      }
      if (local.length === 0) {
        hilog.warn(DOMAIN, TAG,
          'stageSkinAssets: asset not readable name=%{public}s path=%{public}s uri=%{public}s size=%{public}s',
          a.name ?? '', a.path ?? '', a.uri ?? '', a.size ?? '');
        continue;
      }
      const name: string = (a.name !== undefined && a.name.length > 0)
        ? a.name : ContinueBridge.baseName(local);
      if (name.length === 0) {
        continue;
      }
      const dst: string = dir + '/' + name;
      try {
        fs.copyFileSync(local, dst);
        map[name] = dst;
        ok++;
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'stageSkinAssets: copy failed %{public}s (err=%{public}s)',
          name, e instanceof Error ? e.message : String(e));
      }
    }
    AppStorage.setOrCreate(ContinueBridge.KEY_SKIN_ASSETS, JSON.stringify(map));
    hilog.info(DOMAIN, TAG, 'stageSkinAssets: %{public}d/%{public}d ready', ok, assets.length);
  }

  /**
   * 目标端（缺口 A）：按**传输名**取已落地素材的绝对路径（'' = 没有 ⇒ 调用方降级）。
   * 与 `stageSkinAssets()` 写侧成对，是这张映射表**唯一**的读入口。
   */
  static skinAssetPathOf(name: string): string {
    if (name.length === 0) {
      return '';
    }
    const raw: string = AppStorage.get<string>(ContinueBridge.KEY_SKIN_ASSETS) ?? '';
    if (raw.length === 0) {
      return '';
    }
    try {
      const map = JSON.parse(raw) as Record<string, string>;
      if (map === undefined || map === null) {
        return '';
      }
      const v: string | undefined = map[name];
      return (v === undefined || v === null) ? '' : v;
    } catch (e) {
      return '';
    }
  }

  /**
   * 目标端（缺口 A）：素材是否已经落地（映射表非空）。
   * `Index.continueOpenReader` 的等待闸门用它判断"要不要再等一会儿"。
   */
  static skinAssetsReady(): boolean {
    const raw: string = AppStorage.get<string>(ContinueBridge.KEY_SKIN_ASSETS) ?? '';
    return raw.length > 0 && raw !== '{}';
  }

  /** 取文件名（剥 `file://` 前缀与目录） */
  private static baseName(filePath: string): string {
    let p: string = filePath;
    if (p.startsWith('file://')) {
      p = p.substring('file://'.length);
    }
    const i: number = p.lastIndexOf('/');
    return i >= 0 ? p.substring(i + 1) : p;
  }

  /**
   * 读取待消费的接续数据 —— **不**清除标记。
   *
   * ⚠️ 2026-10-23 改为「读不清」（原来是读走即清）：
   *   `restoreWindowStage()` 会销毁重建 AceContainer（真机日志
   *   `window destroy` / `AceContainer Destroy begin`）。如果旧 Index 已经
   *   `consume` 掉标记、push 了阅读页，紧接着容器被销毁 ⇒ 新 Index 里标记已被清空
   *   ⇒ **页面丢了，停在书架**。
   *   ⇒ 现在标记保留，直到**跳转成功**才由 `clearPending()` 清掉；
   *     新旧 Index 谁先到都能再试一次（Index 侧有 `continueHandled` 防重复 push）。
   */
  static peekPending(): ContinuePayload | null {
    const raw: string = AppStorage.get<string>(ContinueBridge.KEY_PENDING) ?? '';
    return ContinueBridge.parse(raw);
  }

  /** 跳转成功 / 明确放弃后才清标记 */
  static clearPending(): void {
    AppStorage.setOrCreate(ContinueBridge.KEY_PENDING, '');
    // 接续参数用完即丢：主题包 zip 的落地路径也在这里清（2026-11-13）。
    // ⚠️ 不能在 `releaseTarget()` 里清 —— 那条路径发生在"目标端原来没有这本书"的导入之后、
    // `continueOpenReader()` 装包**之前**，清早了会让装包分支白等 6s 再降级。
    AppStorage.setOrCreate(ContinueBridge.KEY_PACK_ZIP, '');
  }

  /** 兼容旧调用：等价于 peek（不清除） */
  static consumePending(): ContinuePayload | null {
    return ContinueBridge.peekPending();
  }

  /**
   * 对端：把带过来的**背景记录**落库。
   * ⚠️ 必须走 `ReaderCustomBg.saveBook()`（键 `ReaderBg_<书名>` + 登记覆盖表）。
   */
  static saveBgIfAny(p: ContinuePayload): void {
    if (p.bgJson.length === 0 || p.bgJson.length > ContinueBridge.BG_JSON_MAX) {
      return;
    }
    try {
      const rec = JSON.parse(p.bgJson) as ReaderBgRecord;
      if (rec === null || rec === undefined) {
        return;
      }
      ReaderCustomBg.saveBook(p.bookName, rec);
      hilog.info(DOMAIN, TAG, 'saveBgIfAny: ok for %{public}s', p.bookName);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'saveBgIfAny failed: %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  // ── 小工具（wantParam 的值是 Object，必须逐类型收敛）────────────────────
  private static str(v: Object | undefined): string {
    if (v === undefined || v === null) {
      return '';
    }
    return typeof v === 'string' ? v as string : String(v);
  }

  private static num(v: Object | undefined): number {
    if (v === undefined || v === null) {
      return 0;
    }
    if (typeof v === 'number') {
      return v as number;
    }
    const n: number = Number(v as string);
    return Number.isFinite(n) ? n : 0;
  }

  private static bool(v: Object | undefined): boolean {
    if (v === undefined || v === null) {
      return false;
    }
    if (typeof v === 'boolean') {
      return v as boolean;
    }
    return String(v) === 'true';
  }

  private static parse(raw: string): ContinuePayload | null {
    if (raw.length === 0) {
      return null;
    }
    try {
      const p = JSON.parse(raw) as ContinuePayload;
      if (p === null || p === undefined || typeof p.bookName !== 'string'
        || p.bookName.length === 0) {
        return null;
      }
      return {
        bookName: p.bookName,
        bookUrl: typeof p.bookUrl === 'string' ? p.bookUrl : '',
        chapterTitle: typeof p.chapterTitle === 'string' ? p.chapterTitle : '',
        spineIndex: typeof p.spineIndex === 'number' ? p.spineIndex : 0,
        domPos: typeof p.domPos === 'string' ? p.domPos : '',
        nodeIndex: typeof p.nodeIndex === 'number' ? p.nodeIndex : 0,
        charOffset: typeof p.charOffset === 'number' ? p.charOffset : 0,
        fontName: typeof p.fontName === 'string' ? p.fontName : '',
        fontPath: typeof p.fontPath === 'string' ? p.fontPath : '',
        fontWeight: typeof p.fontWeight === 'number' ? p.fontWeight : 0,
        fontColor: typeof p.fontColor === 'string' ? p.fontColor : '',
        themeColor: typeof p.themeColor === 'string' ? p.themeColor : '',
        themeBgImg: typeof p.themeBgImg === 'string' ? p.themeBgImg : '',
        nightMode: p.nightMode === true,
        flipMode: typeof p.flipMode === 'string' ? p.flipMode : '',
        bgJson: typeof p.bgJson === 'string' ? p.bgJson : '',
        bookmarks: typeof p.bookmarks === 'string' ? p.bookmarks : '',
        skin: typeof p.skin === 'string' ? p.skin : '',
        skinSig: typeof p.skinSig === 'string' ? p.skinSig : '',
        settings: typeof p.settings === 'string' ? p.settings : '',
        packId: typeof p.packId === 'string' ? p.packId : '',
        packVer: typeof p.packVer === 'number' ? p.packVer : 0,
        packSha: typeof p.packSha === 'string' ? p.packSha : '',
        packName: typeof p.packName === 'string' ? p.packName : '',
        hasVisual: p.hasVisual !== false,
        pdfPage: typeof p.pdfPage === 'number' ? p.pdfPage : -1,
        pdfPageCount: typeof p.pdfPageCount === 'number' ? p.pdfPageCount : 0,
        sessionId: typeof p.sessionId === 'string' ? p.sessionId : '',
        listenMode: p.listenMode === true
      };
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'parse payload failed');
      return null;
    }
  }
}
