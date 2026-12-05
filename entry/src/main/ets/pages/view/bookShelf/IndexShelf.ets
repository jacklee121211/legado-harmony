import AppRouter, { RouteName, BookManageRouteParam } from '../../../common/router/AppRouter'
import BookBodyContent from './components/BookBodyContent'
// ── 2026-11-29 书架横竖屏切换（用户问题B）────────────────────────────────────
import { display } from '@kit.ArkUI'
import { deviceInfo } from '@kit.BasicServicesKit'
import FoldForm from '../../../common/utils/FoldForm'
import { WindowAbility } from '../../../entryability/WindowAbility'
import { FileHandler } from '../../../common/utils/FileHandler'
import ImmersiveMaterialUtil, { MaterialColumnModifier } from '../../../common/utils/ImmersiveMaterialUtil'
import { showMessage } from '../../../componets/common/promptShow'
import { bookShelfImport } from '../../../database/entities/Books'
import { ThemeItem } from '../../../common/model/Theme'
import { ThemeStorageKey } from '../../../common/constants/Theme'
import { IconTitleVo } from '../../../componetsmodel/IconTitleVo'
import dialogTitleFuction from '../../../componets/common/dialogTitleFuction'
import { ShelfSearchPanel } from './components/dialog/ShelfSearchPanel'
import ShelfPrefs from '../../../common/utils/ShelfPrefs'
// 三横面板（排序 + 列表/宫格）：2026-10-20 三横从 GroupType 搬到本组件后由这里打开
import { GroupManageDialog } from '../../../componets/group/GroupManageDialog'
// 分组管理弹窗（2026-10-22 新增）：复用「移动至分组」组件 + 打开前预取分组
import BookSelectGroupDialog from './components/dialog/BookSelectGroupDialog'
import bookGroupUtils from '../../../common/utils/bookGroupUtils'
import { DialogHost } from '../../../common/dialog/DialogHost'
import { BookGroups } from '../../../database/entities/BookGroups'
import BookGroupsDao from '../../../database/dao/BookGroupsDao'
// 2026-11-05：返回手势（分组域逐级返回）的端口 —— Index.onBackPress 会问它一句
import { ShelfBackRouter } from '../../../common/shelf/ShelfBackRouter'
import { ShelfChipRouter } from '../../../common/shelf/ShelfChipRouter'
import { NightMode, ShelfColors } from '../../../common/utils/NightMode'
// ── Symbol 点击动效令牌 + 全局震动反馈（2026-09-25 新增）──────────────────────
import UiMotion, { runJellyClick } from '../../../common/utils/UiMotion'
import { Haptics } from '../../../common/utils/Haptics'
import { PrivacyUnlockDialog } from './components/dialog/PrivacyUnlockDialog'
import { PrivacyLockManagerDialog } from './components/dialog/PrivacyLockManagerDialog'
import { PrivacyExitConfirmDialog } from './components/dialog/PrivacyExitConfirmDialog'
import { PrivacyMode } from '../../../common/privacy/PrivacyMode'
// 2026-12-05：批量导入的进度弹窗；取消时用 BooksMutation 回滚本次导入（删行 + 派生数据 + 封面 + 沙箱书文件）
import { ImportProgressDialog } from './components/dialog/ImportProgressDialog'
import { BooksMutation } from '../../../common/books/BooksMutation'
import { importableExts } from '../../../common/format/FormatFlags'
// ── 个性化插件屏（2026-10-10 新增）───────────────────────────────────────────
// 2026-11-02 第 26 轮（B⑤）：按 id 现查书籍（移动至需要"此刻"所在分组，不能依赖快照）
import booksDao from '../../../database/dao/BooksDao'
import { Books } from '../../../database/entities/Books'
import { ShelfRefresh } from '../../../common/shelf/ShelfRefresh';

@Component
export default struct IndexShelf {
  @State currentIndex: number = 0
  /**
   * 顶部分类页签。**2026-10-11 起只剩「书架」一个**（用户裁定：删掉漫画/有声书两个入口，
   * 并把「小说」字样改成「书架」）。
   *
   * 为什么删：这两个页签在实现上只是 `Books.bookType` 的 SQL 分区
   * （`BooksDao.ets:134-136` 的 `bookType = type`），**全工程没有任何按 `bookType`
   * 分流的渲染**（`ReaderPage3.ets` 里 grep `bookType` 零命中，点书一律进同一个
   * ReaderKit 文本阅读器）。而：
   *   · 导入白名单只有文本后缀（见 `pickLocalBooks()` 的注释）；
   *   · ReaderKit 的排版参数 `readerCore.ReaderSetting` 只有 13 个字段
   *     （字体/行高/背景/翻页/视口），**没有图片模式、也没有音频模式**
   *     （SDK `…\hms\ets\api\@hms.core.readerservice.readerComponent.d.ets:69-199`）；
   * ⇒ 漫画/有声书页签永远装不进对应内容，是**空入口**。
   *
   * ⚠️ `currentIndex` 仍保留：它就是 `bookType`（导入归类、自建分组的 `groupType` 都用它），
   *    现在恒为 0。
   * 老数据：曾落在 bookType = 1/2 的书与分组由 `BooksDao.migrateBookTypeToShelf()`
   *    一次性搬到 0（删入口不丢书）。
   */
  titleArray: Array<string> = ['书架']
  @State bookTypeNumber: number = 2
  /**
   * 展示形态（列表 / 宫格）。
   *
   * ── 2026-10-19 需求第 2 条 ────────────────────────────────────────────────
   * 用户原话：「默认进入是宫格显示，而不再是列表，并且切换做好持久化，
   *   而不是每次都重置为列表」。
   * ⇒ ① 初值从 `ShelfPrefs` 读（默认宫格，见 `ShelfPrefs.isGrid()`）；
   *   ② 切换时写回 `ShelfPrefs`。
   * 回退：`ShelfPrefs.ENABLED = false` ⇒ 恒返回宫格默认，不读不写持久化。
   *
   * ⚠️ 2026-10-20：切换按钮已从顶栏第一行**搬进三横弹窗**
   *   （`groupTypePanel.ExhibitSection`，用户：「把列表/宫格挪进三横的弹窗里面」）。
   *   弹窗与书架不是父子关系 ⇒ 改走 AppStorage 广播：
   *   弹窗写 `SHELF_EXHIBIT_GRID`，这里 `@Watch` 同步到 `EXHIBIT`。
   */
  @StorageLink('SHELF_EXHIBIT_GRID') @Watch('onGridModeChanged') gridMode: boolean = ShelfPrefs.isGrid()
  /** 由 `gridMode` 驱动的展示形态（唯一渲染源） */
  @State EXHIBIT: string = ShelfPrefs.isGrid() ? '宫格' : '列表'

  /** AppStorage 的宫格开关变了 ⇒ 同步本页的展示形态（弹窗里点「列表/宫格」时触发） */
  onGridModeChanged(): void {
    const next: string = this.gridMode ? '宫格' : '列表'
    if (this.EXHIBIT !== next) {
      this.EXHIBIT = next
    }
  }
  @State @Watch('changeGroup') GROUP: string = '标签'
  /**
   * 右上角「更多」菜单（2026-09-21 精简）。
   * 「下载管理」已删：`DownloadManagementPage` 里是三组硬编码「斗破苍穹」假列表，
   * 全工程 grep `downloadFile|DownloadTask|@ohos.request.download` **零命中**，
   * 页面内的 `switch(index){case 5,6,7: break}` 与「全选」`onClick` 也都是空的。
   *
   * ── 2026-10-19：删掉「导入书单」入口（用户需求第 2 条）──────────────────────
   * 用户原话：「删除导入书单」。
   * ⚠️ 被删掉的实现**保留在文件里**（`openImportListDialog` / `pickBookListLocal` /
   *    `pasteBookImport` / `ImportBookListDialog` 组件），只是没有入口调用它们 ——
   *    按用户要求「只针对入口，具体功能暂时不引用了，屏蔽入口」。
   *    想恢复入口：把 `new IconTitleVo($r('app.media.import_book_svg'), '导入书单')`
   *    加回本数组即可。
   *
   * ⚠️ **2026-10-22 起分发改成按标题匹配**（`changeTheme(title)`）：因为「分组管理」
   *    只在分组状态下出现（`visibleMoreList()`），项数会变 ⇒ 下标不再稳定，
   *    写 `case 0 / case 1` 迟早错位（这正是本节历史上的三次踩坑来源）。
   */
  /**
   * 右上角「更多」菜单项。
   *
   * ── 2026-10-22：图标全部改为**系统符号**（用户要求「全改成 symbol」）────────────
   * 原来三项都是 `Image` 加载的 SVG 位图，而三张源文件规格互不一致
   * （20×20/0.88、16×16/0.88、24×24/**0.65**）⇒ 被 `Image` 强行缩进 20×20 框后
   * 视觉大小与灰度都对不上（`fillColor` 改不了图形自身的 `fill-opacity`）。
   * 详见 `dialogTitleFuction` 文件头的对照表。
   *
   * 符号名**逐个核实自 SDK 真源** `sysResource.js`（317 KB 全表）：
   * ```
   * square_and_arrow_down: 125832677,   ← 书籍导入（方框 + 下箭头 = 导入语义）
   * list_checkmark:        125835983,   ← 批量管理（清单 + 勾选 = 批量勾选语义）
   * folder:                125831897,   ← 分组管理（分组页）
   * ```
   * ⇒ 三项同源（同一套 symbol 字体）、同字号（`dialogTitleFuction` 统一 18）、
   *   同色（与文字共用 `fgColor()`）⇒ 不会再出现"这一项偏大偏灰"。
   *
   * 构造参数：`new IconTitleVo(旧SVG, 文案, 系统符号)` —— 第 1 个传 `undefined`
   * 表示"不再需要旧位图"，渲染时走 `SymbolGlyph` 分支。
   */
  private moreList: IconTitleVo[] = [
    new IconTitleVo(undefined, '书籍导入', $r('sys.symbol.square_and_arrow_down')),
    new IconTitleVo(undefined, '批量管理', $r('sys.symbol.list_checkmark')),
    // ── 2026-10-22 新增「分组管理」（用户需求第 1 条）──────────────────────────
    // 用户原话：「用户在分组状态下，也就是三段开关的分组开关下，点击更多，在书籍导入/
    //   批量管理之下应该增加一个分组管理，点击之后进入移动至分组的弹窗，虽然我们复用
    //   移动至分组的弹窗，但是和移动至分组不一样，我们的弹窗是分组管理…」
    // ⚠️ 本项**只在「分组」状态下出现**（见 `visibleMoreList()`）⇒ 数组下标与
    //   `changeTheme()` 的 case 不再一一对应，所以分发改成**按标题**匹配。
    new IconTitleVo(undefined, '分组管理', $r('sys.symbol.folder')),
  ]

  /**
   * 隐私模式菜单项（2026-11-10）：**每次按当前标题现造**。
   * 旧实现把 `PrivacyLock.title()` 写在 `moreList` 字段初始化器里 ⇒ 组件构造时快照，
   * 设置页改名后菜单仍是旧名（`@StorageProp('privacyTitle')` 才订阅得到变化）。
   */
  private privacyMenuItem(): IconTitleVo {
    return new IconTitleVo(undefined, this.privacyTitle, $r('sys.symbol.eye_slash'))
  }

  /**
   * 「分组」状态判定（2026-10-22）：三段开关停在「分组」上。
   *
    * `bookTypeNumber === 1` 就是「分组」这个系统单元的 groupId ——
    * 依据 `BookGroupsDao.initGroupData()` 的插入顺序 `['分组','全部','未分组']`
    * ⇒ 分组=1 / 全部=2 / 未分组=3，与 `BookContentRefresh` 里
    * `bookTypeNumber === 1` 判「分组页」的口径**完全一致**。
    * 「最近」态下 `bookTypeNumber` 保持上次的值 ⇒ 必须同时排除 `onRecentChip`。
    *
    * ⚠️ 号段契约（2026-11-10 定稿，见 docs/分组id保留号段-契约与迁移-2026-11-10.md）：
    *   groupId 1~5 是**系统语义保留位**（查询层按值分发"全部/未分组/本地"特殊行为），
    *   自建分组一律 ≥6（`BookGroupsDao.nextCustomGroupId()` 显式分配 + 存量迁移兜底）。
    *
    * ⚠️ 2026-11-05（用户真机 BUG④）：**进到任意自定义分组里也要能开「分组管理」**。
    *   用户原话：「分组管理应该应用到任何的分组内，而不是只在祖架构、根目录」。
    *   自定义分组的 id 从 6 起（1~5 保留）⇒ 判据放宽成
    *   `=== 1 || >= 5`（`未分组`/`本地`/`书单` 这些系统单元仍不算"分组语境"）。
   *   ⚠️ 本方法**只**决定「更多」菜单里是否出现「分组管理」这一项（唯一调用点是
   *   `visibleMoreList()`），不影响任何渲染分支 —— 所以放宽是安全的。
   */
  private inGroupState(): boolean {
    if (this.onRecentChip) {
      return false
    }
    return this.bookTypeNumber === 1 || this.bookTypeNumber >= 5
  }

  /**
   * 当前实际渲染的「更多」菜单项（分组管理只在分组状态下出现）。
   *
   * 隐私态（2026-11-09 P3，设计 §4）：完全独立的一份菜单 ——
   *   · 书籍导入消失（隐私域不做导入，设计拍板）；
   *   · 批量管理保留（跟随隐私域：只勾隐私域内书籍，WHERE 域口径自动生效）；
   *   · 新增「密码管理」与「退出隐私模式」。
   * 正常态：既有逻辑（分组管理只在分组态出现）+ 隐私模式入口。
   */
  private visibleMoreList(): IconTitleVo[] {
    // 2026-11-09 复查：改读观察态字段 this.privacyModeOn（渲染只读观察态规范），
    // 不再直读 PrivacyStore.isOn()——否则进/出域不重渲染（GroupType/皮肤面板同教训）。
    if (this.privacyModeOn) {
      return [
        new IconTitleVo(undefined, '批量管理', $r('sys.symbol.list_checkmark')),
        new IconTitleVo(undefined, '密码管理', $r('sys.symbol.lock')),
        new IconTitleVo(undefined, '退出隐私模式', $r('sys.symbol.eye'))
      ]
    }
    if (this.inGroupState()) {
      return this.moreList.concat([this.privacyMenuItem()])
    }
    return this.moreList
      .filter((it: IconTitleVo): boolean => it.title !== '分组管理')
      .concat([this.privacyMenuItem()])
  }
  /**
   * 「⋯」菜单的内容层材质修饰器（2026-10-19）。
   *
   * 第二参数 `true` = **调用方已在 options 里给了 `systemMaterial`** ⇒ 材质生效时
   * 内容层一个背景属性都不设（官方：「主动设置的背景色、背景模糊…不生效」）；
   * 夜间 / 设备不支持材质时自动落回 `ShelfColors.surface()` 实底，不会透明露底。
   * 语义与全局弹窗（`BookInfoDialogs` 等）完全一致 —— 这就是"统一风格"的落点。
   */
  private menuSurface: MaterialColumnModifier =
    new MaterialColumnModifier(ShelfColors.surface(), true)
  changeGroup() {
    if (this.GROUP === '分组') {
      this.bookTypeNumber = 1
    } else {
      this.bookTypeNumber = 2
    }
  }


  // ══════════════════════════════════════════════════════════════════════════
  // 排序（2026-10-19，需求第 3 / 6 条）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 当前是否停在「最近」这个**虚拟 chip** 上。
   *
   * ── 「最近」是什么（与用户逐条敲定）──────────────────────────────────────
   * 用户原话：「新增的最近和全部的区别是，全部以后是默认排序，最近继承现有的
   *   点击之后所看书籍上移…最近只有一种排序就是最近↓，然后其他的标签包括后续用户
   *   自定义的标签分组都会随着排序进行排序。」
   * ⇒ · 「最近」**不是数据库里的分组**，它不落 `book_groups` 表（避免污染既有
   *      `sortSystemChips` 五要素白名单与 `isLockedUnit` 判定）；
   *    · 它是一个**虚拟 chip**：选中时把查询口径置成「全部书（bookGroup=2）」
   *      且排序**锁死**为「最近阅读降序」；
   *    · 其余 chip（全部 / 自定义分组…）走 `ShelfPrefs` 里的排序档。
   *
   * 初值：需求「首次安装默认都是在最近」⇒ `ShelfPrefs.isRecentChip()`（默认 true）。
   *
   * ⚠️ 2026-10-19：改用 `@StorageLink('SHELF_RECENT_CHIP')` 而不是纯 `@State`。
   *   原因：排序面板挂在**分组管理弹窗**（`groupTypePanel`）里，它与本页不是父子关系，
   *   一旦用户在里面排序就必须同时把「最近」退掉 —— 只有 AppStorage 这条公共通道能做到。
   *   `@StorageLink` 的初值就是首次创建该 key 时的值 ⇒ 从持久化恢复。
   */
  @StorageLink('SHELF_RECENT_CHIP') onRecentChip: boolean = ShelfPrefs.isRecentChip()
  /**
   * 排序变更信号（自增触发子组件重查）。
   *
   * 为什么不直接用 `BOOK_IS_BOOK_REFRESHING`：那个信号是"**数据**变了"，
   * 会连带重取 `bookCount` 等；排序变化只是"**顺序**变了"，用独立信号更精确。
   * `BookContent` 已加同名 `@StorageLink`，见那边的注释。
   */
  @StorageLink('SHELF_SORT_TICK') sortTick: number = 0
  /**
   * 小艺「带我去导入页」触发信号（2026-10-26 新增，端插件 foreground 通道）。
   *
   * 链路：`entryability/InsightIntentExecutorImpl.ets` 收到 `OpenImportPage` 意图
   *   → 写 `quickAction = 'tab:0'` + `pendingShelfAction = 'import'`
   *   → `pages/Index.ets` 的 `consumeQuickAction()` 切到书架页签后写本键（时间戳）
   *   → 本组件 `@Watch` 收到 ⇒ 直接拉起本地导入选择器（复用 `pickLocalBooks()`）。
   *
   * ⚠️ 用**时间戳**而不是布尔：`@Watch` 只在值变化时触发，
   *   连点两次「带我去导入」时布尔值 `true→true` 不触发，时间戳则每次都变。
   * 一键回退：删除本字段与 `onShelfTriggerImport` 即可，`Index` 侧写键无人消费，无副作用。
   */
  @StorageLink('shelfTriggerImport') @Watch('onShelfTriggerImport') shelfTriggerImport: number = 0

  /** 收到「带我去导入」信号 ⇒ 拉起本地导入（300ms 后再等一帧，确保书架已渲染） */
  onShelfTriggerImport(): void {
    if (this.shelfTriggerImport === 0) {
      return;
    }
    Haptics.tap();
    this.pickLocalBooks().catch((e: Error): void => {
      console.error('shelfTriggerImport pickLocalBooks failed: ' + e.message);
    });
  }
  /** 三横（≡）按钮的 Q弹缩放（2026-10-20 从 `GroupType` 搬到本组件） */
  @State sortScale: number = 1
  // 2026-11-04（P4b 批 C-4）：原 sortPanelDialog 字段已删 —— 宿主化后每次打开 new、关闭走 closeCurrent()
  //   （每次新建 的原有语义保持不变，仍是新实例）

  /**
   * 打开「显示设置」面板（排序 + 列表/宫格）。
   *
   * ⚠️ 2026-10-20：三横已移到本组件，所以这里自己 new 控制器。
   *   每次都新建：SDK `custom_dialog_controller.d.ts:756` NOTE
   *   「Custom dialog box parameters **do not support dynamic updates**」，
   *   而且"每次进入记录一个排序快照"正是靠新实例的 `aboutToAppear` 实现
   *   （见 `groupTypePanel.aboutToAppear` 的快照逻辑）。
   */
  private openSortPanel(): void {
    DialogHost.open(new CustomDialogController({
      builder: GroupManageDialog({
        // 分组列表已不再在面板里渲染（用户：「显示分组和隐藏分组也不在需要了」），
        // 传空数组即可 —— 面板只读 `curSortKey/curSortDir/isGridMode` 这些全局态。
        showGroupList: [],
        currentIndex: this.currentIndex,
        onClose: (): void => {
          DialogHost.closeCurrent()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '90%',
      customStyle: false,
      cornerRadius: 20,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        // 遮罩/返回键：同样必须真的 close（工程既有约定，见 GroupType 同款注释）
        DialogHost.closeCurrent()
      },
    }))
  }

  /**
   * 冷启动时从持久化恢复「当前选中的 chip」（2026-10-19 需求第 3 条）。
   *
   * ── 为什么必须在 aboutToAppear 里显式恢复，而不是靠 @StorageLink 的初值 ────
   * `@StorageLink(key) x: T = init` 的 `init` **只在 AppStorage 中该 key 尚不存在时**
   * 用于创建它；页面重建（切 tab、返回书架）时 key 已存在，初值表达式**不会再求值**。
   * 而 `ShelfPrefs` 是磁盘持久化 —— 两者不是一个东西：
   *   冷启动 ⇒ AppStorage 是空的 ⇒ 会走初值 ✓
   *   但若用户上次停在「某分组」而这次冷启动，`isRecentChip()` 只能推出 true/false，
   *   **推不出具体的 groupId** ⇒ 必须从 `ShelfPrefs.getCurrentChipId()` 显式还原。
   * 官方依据（`@StorageLink` 语义）：documentId
   *   `API参考/ArkUI_方舟UI框架/ArkTS组件/状态管理与渲染控制/状态管理V1装饰器/
   *    StorageLink_AppStorage双向数据同步/ts-state-management-storagelink`，原文：
   *   「若AppStorage中**已存在**该键名对应的属性，则@StorageLink装饰变量的本地初始值
   *     将被AppStorage中对应属性的值**覆盖**；若AppStorage中不存在该键名对应的属性，
   *     则以@StorageLink装饰变量的本地初始值在AppStorage中创建对应属性。」
   * ⇒ 与上面分析一致：已存在时不会用我们的初值。
   */
  aboutToAppear(): void {
    const savedChip: number | undefined = ShelfPrefs.getCurrentChipId()
    if (savedChip === undefined) {
      // 上次停在「最近」（或首次安装）⇒ 保持默认
      this.onRecentChip = true
    } else {
      this.onRecentChip = false
      this.bookTypeNumber = savedChip
    }
    // 2026-11-05：把"返回手势"的处理权交给书架（`Index.onBackPress` 会问它一句）
    ShelfBackRouter.register((): boolean => this.handleBackGesture())
  }

  aboutToDisappear(): void {
    // 卸载时注销：闭包持有本组件，不清会留下已销毁组件
    ShelfBackRouter.unregister()
  }

  /**
   * 返回手势（2026-11-05，用户口径）：
   * · 在**任意分组内**（自定义分组 id 从 5 起）⇒ 回到**上一层**分组；
   * · 在**根分组**（`bookTypeNumber === 1`）⇒ 切到「全部」（`2`）；
   * · 其它页签（最近/全部等）⇒ **不接管**，走系统默认（退出应用）。
   *
   * 为什么"根分组 → 全部"这一档要加：祖架构（分组列表）是书架的"一级页面"，
   * 直接从它退到桌面太突兀；给根加一层缓冲，符合"返回 = 退一层"的直觉。
   *
   * ⚠️ 父级查找走 DAO 且在 `async` 里完成：`onBackPress` 是同步回调，
   *   这里先**立即**返回 true（本次返回被消费，不会漏给系统导致退桌面），
   *   再异步把 `bookTypeNumber` 改成父级 —— 改状态本身会驱动页面刷新，无需等待。
   */
  private handleBackGesture(): boolean {
    const cur: number = this.bookTypeNumber
    if (cur === 1) {
      // 2026-11-05：走**定向端口**让 chip 与内容一起切到「全部」
      //   （chip 的选中态是 GroupType 的 @State，本页改不到；见 ShelfChipRouter 文件头）。
      //   端口没注册（极端情况）时退回"只改内容"，至少不把返回漏给系统。
      if (!ShelfChipRouter.selectSystemChip('全部')) {
        this.bookTypeNumber = 2
      }
      return true
    }
    if (cur >= 5) {
      this.goUpOneGroup(cur).catch((e: Error): void => {
        console.error('goUpOneGroup failed: ' + e.message)
      })
      return true
    }
    return false
  }

  /** 把当前分组切到它的父级；父级为 0（顶层分组）则回到根分组（1） */
  private async goUpOneGroup(curId: number): Promise<void> {
    const all: BookGroups[] = await BookGroupsDao.search()
    let parent: number = 0
    for (const g of all) {
      if ((g.groupId ?? -1) === curId) {
        parent = g.parentId ?? 0
        break
      }
    }
    this.bookTypeNumber = parent > 0 ? parent : 1
  }

  // 2026-11-04（P4b 批 C-6）：整条「导入书单」链已删除 —— `openImportListDialog`（零调用方）、
  //   `pickBookListLocal` 与 `pasteBookImport`（只被它回调）；组件 `ImportBookListDialog` 一并删文件。
  //   判据：`node scripts/audit-dead-open-methods.mjs` 报它零调用 + 全仓 grep 复核。
  /** 书架搜索浮窗（2026-09-22 新增，见搜索按钮处的说明） */
  @State isShowShelfSearch: boolean = false
  /** 顶部搜索/更多图标的 Q弹缩放值（2026-09-25，`runJellyClick` 自驱 `.scale()`） */
  @State searchScale: number = 1
  @State moreScale: number = 1
  /** 横竖屏切换图标的 Q弹缩放值（与搜索/更多同款动效，2026-11-29） */
  @State orientScale: number = 1
  /** 窗口宽高（px，AppStorage 实时值）：方向切换按钮可见性与目标方向判定用 */
  @StorageProp('windowWidth') winW: number = 0
  @StorageProp('windowHeight') winH: number = 0
  /**
   * 书架搜索弹窗控制器（2026-09-22 从 `bindSheet` 改成 `@CustomDialog`）。
   *
   * `@CustomDialog` 由 `offset` 直接控制位置、不受 sheet 锚定行为限制，
   * 且能通过 `systemMaterial` 拿到**真沉浸光感材质**（sheet 拿不到）。
   * 配方与已验证的「长按书籍弹窗 / 加入书单 / 睡眠定时」完全一致。
   */
  shelfSearchDialog: CustomDialogController | null = new CustomDialogController({
    builder: ShelfSearchPanel({
      onClose: () => {
        this.shelfSearchDialog?.close()
      }
    }),
    cancel: () => {
      this.isShowShelfSearch = false
    },
    autoCancel: true,
    // 用户要求：放大镜浮窗**居中**
    alignment: DialogAlignment.Center,
    width: '92%',
    // ⚠️ 2026-09-22 用户真机反馈：放大镜弹窗**居中效果完美**，但「高度差点，增加 15%」
    //   432 x 1.15 ≈ **497**（取 500 便于阅读）
    height: 465,
    cornerRadius: 20,
    customStyle: false,
    systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
  })
  @StorageLink('topRectHeight') topRectHeight: number = 0
  @StorageProp('APP_INDEX_SCROLLABLE') APP_INDEX_SCROLLABLE: boolean = false
  /**
   * App 级夜间开关（只为**触发本组件的重绘**而订）。
   * 真正取色一律走 `ShelfColors.*()`（它内部读同一个开关）—— 若只订状态而颜色还是
   * 写死的浅色，夜间下本页不会重绘；若只靠函数而不订状态，值变了也不会重绘。
   * 两者必须同时存在。规则见 `common/utils/NightMode.ets`。
   */
  @StorageLink(NightMode.KEY) nightOn: boolean = false
  @State bookImport: bookShelfImport[] = []
  // 主题颜色
  @StorageProp(ThemeStorageKey.THEME) theme: ThemeItem = {} as ThemeItem
  /**
   * 隐私域会话态订阅（2026-11-10 起同时承担**视图归一化**）。
   *
   * · 渲染：`visibleMoreList()` 读 `this.privacyModeOn`，进/出域菜单立即切换；
   * · 视图：任何出口（更多弹窗 / 底部面包屑）只调 `PrivacyMode.enter/exit()`，
   *   本页 `@Watch` 统一把内容切到隐私根（全部书 + 隐藏分组）或恢复进入前的正常视图。
   *   这样「域状态」与「视图状态」不会像旧实现那样各写各的。
   */
  @StorageProp('privacyModeOn') @Watch('onPrivacyModeChanged') privacyModeOn: boolean = false
  /** 隐私标题（改名后菜单/面包屑/chip 立即刷新，设计 §1 的 @StorageLink 语义） */
  @StorageProp('privacyTitle') privacyTitle: string = '隐私模式'
  /** 进入隐私域前的正常视图（退出时恢复；只在本次进域期间有效） */
  private normalViewBookType: number = 2
  private normalViewRecent: boolean = false
  private privacyViewSaved: boolean = false

  /**
   * 域切换 ⇒ 视图归一化（唯一落点）。
   * · 进域：保存正常视图，强制 `全部书 + 非最近`，内容由 BookContentRefresh 按域渲染；
   * · 出域：恢复进入前的视图（分组/全部/最近），恢复正常域数据。
   */
  onPrivacyModeChanged(): void {
    if (this.privacyModeOn) {
      if (!this.privacyViewSaved) {
        this.normalViewBookType = this.bookTypeNumber
        this.normalViewRecent = this.onRecentChip
        this.privacyViewSaved = true
      }
      this.onRecentChip = false
      // GROUP 的 @Watch 会把 bookTypeNumber 置 2；随后这行保证即便 watch 未触发也对
      this.GROUP = '标签'
      this.bookTypeNumber = 2
      return
    }
    if (this.privacyViewSaved) {
      this.privacyViewSaved = false
      const backId: number = this.normalViewBookType
      this.onRecentChip = this.normalViewRecent
      this.GROUP = backId === 1 ? '分组' : '标签'
      this.bookTypeNumber = this.normalViewRecent ? this.bookTypeNumber : backId
    }
  }
  // 2026-11-03（P13/B3）：「网址导入」dialogController 已删除 —— 2026-10-22 起书籍导入直接走 pickLocalBooks()，
  //   本 controller 全仓零 open（只声明不打开）。
  tabsController: TabsController = new TabsController();
  // 2026-11-04（P4b 批 C-6 收尾）：原 `scrollController: Scroller` 已删 —— 随「导入书单」链一起失效（MCP 6133 确认未使用）

  /**
   * 书架顶部**三个图标**（🔍 搜索 / ≡ 排序 / ⋯ 更多）的颜色。
   *
   * ── 2026-10-22 改回**中性色**（用户要求）────────────────────────────────────
   * 用户原话：「我需要优化的是书架顶部的三个图标，搜索，排序，更多这三个」+
   *   「正常日间黑色，夜间白色就行」。
   *
   * ── 改造前为什么"顺色、看不清"（实测数字）───────────────────────────────────
   * 旧实现日间返回 `this.theme.mainColor`（2026-10-11 那版的"跟随主题色"），
   * 而这三个图标压在**玻璃胶囊**上：`ImmersiveMaterialUtil.glassOptions()` 的
   * `color: 'rgba(255, 255, 255, 0.35)'` 叠在页面顶部**主题渐变**（起点就是 `mainColor`）上
   * ⇒ 底色本身就被主题色染过一遍，再拿同一个 `mainColor` 画图标，等于**同色压同色**。
   *
   * 按 WCAG 2.x 公式实算（玻璃层先与主题色 alpha 合成，再算对比度）：
   *
   * | 主题 | 胶囊实际底色 | 旧（主题色） | 改为黑色 |
   * |---|---|---|---|
   * | 粉 | `#FFBAC6` | **1.30:1** | **13.10:1** |
   * | 红 | `#F58585` | **1.54:1** | **8.59:1** |
   * | 黄 | `#FFBA59` | **1.30:1** | **12.43:1** |
   * | 蓝 | `#69B4FF` | **1.54:1** | **9.54:1** |
   * | 绿 | `#71CDA7` | **1.42:1** | **10.98:1** |
   *
   * 图标门槛 3:1 —— 旧实现**五套主题全部不达标**（最低 1.30:1），这就是用户说的"顺色"。
   *
   * ── 现在 ──────────────────────────────────────────────────────────────────
   * 日间近黑 / 夜间近白，与 `ShelfColors.icon()` 同一档（该方法是全工程图标的既有基准，
   * 其注释已记录"夜间不给色会画成黑色 ⇒ 深色底上完全看不见"这个真机教训）：
   *   · 日间 `rgba(19, 19, 19, 0.88)` —— 与主题色的色相无关，任何主题下都 ≥ 8.5:1；
   *   · 夜间 `rgba(248, 249, 250, 0.88)` —— 深色渐变上 14:1 级别。
   *
   * ⚠️ 这里**不再跟随主题色**。想要"主题感"，主题色已经通过整页渐变 + 三段开关的选中态
   *   表达了；顶部功能图标属于"工具"，用中性色换取可读性是正确的取舍。
   *
   * 回退：把方法体改回 `return NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : this.theme.mainColor`
   *   即恢复 2026-10-11 那版"跟随主题色"的行为。
   */
  private trailingIconColor(): string {
    return ShelfColors.icon()
  }

  build() {
    Column() {
      // ── 状态栏避让的**显式占位**（2026-11-03 顶栏几何修复·收尾）────────────────────
      // 历史：这里原来是一个 `Flex`，里面塞「0 尺寸 Row + 两条 bindSheet」当弹窗锚点，
      //   靠 `.padding({ top: topRectHeight })` 撑出状态栏高度。
      // P9 删掉那个**唯一子节点**后，Flex 成了空容器 ⇒ ArkUI 不再把 padding(top) 撑成实际高度，
      //   顶栏整体上移 63px、胶囊高度 115→46（真机 A/B：`[63,195]` → `[63,132]`）。
      // ⇒ 现在改成**显式高度**的占位 Row：高度不再依赖"容器里有没有子节点"，
      //   同时 WebDAV 那套死代码（锚点/sheet/builder/状态）保持删除。
      // 真机复验（同一台 Mate 80 Pro Max）：胶囊回到 `[63,195][313,310]`，与 P8 逐像素一致。
      Row()
        .width('100%')
        .height(this.topRectHeight === 0 ? 30 : this.topRectHeight)

      Tabs({
        barPosition: BarPosition.Start,
        controller: this.tabsController,
        index: this.currentIndex
      }) {
        ForEach(this.titleArray, () => {
          TabContent() {
            Column() {
              BookBodyContent({
                currentIndex: this.currentIndex,
                EXHIBIT: this.EXHIBIT,
                GROUP: this.GROUP,
                bookTypeNumber: this.bookTypeNumber,
                // ── 2026-10-19：「最近」虚拟 chip 状态 + 排序信号 ──────────────
                // 「最近」= 全部书 + 锁死最近阅读降序；其余 chip 走 ShelfPrefs 的排序档。
                onRecentChip: this.onRecentChip,
                sortTick: this.sortTick,
                // 搜索/更多图标：下移到「最近阅读」行尾（2026-09-29，见 build() 同日注释）
                trailingActions: (): void => {
                  this.ShelfTopActions()
                }
              })
            }
          }
        })
      }
      .layoutWeight(1)
      .barWidth(0)
      .barHeight(0)
      .onChange((index) => {
        this.tabsController.changeIndex(index)
        console.log('index:' + index)
        this.currentIndex = index
      })
      // ★★ 2026-10-11 二修：**撤掉 pageBg 兜底白底**（上一版把它当成"白条"的修法，判断错了）★★
      //
      // 上一版（HEAD 5a770c3）写道：「去掉 pageBg 兜底 ⇒ 底部手势条出现白条蒙版（渐变 0.2 后
      // 重复着色）」——真凶不是这个，证据两条：
      //   ① 官方对 `linearGradient.colors` 的原文（documentId
      //      `API参考/…/通用属性/视效与模糊/颜色渐变/ts-universal-attributes-gradient-color`）：
      //      「repeating7+ | boolean | 设置渐变颜色是否在组件范围内循环重复填充。**默认值：false**。
      //        false：渐变效果**仅在指定范围内显示一次**。」
      //      本组件**没有**设 `repeating: true` ⇒ 0.2 之后一路是 `secondColor`，**不存在重复着色段**。
      //   ② 真机截图逐行采样（`screenshot_20261010_210433`，橙主题）：y=660 到 y=2460 恒为
      //      (254,236,224)=#ffece0，2000+px 无任何周期性变化 ⇒ 实测与官方默认值一致。
      //
      // 真凶在 HDS 页签那一侧：悬浮页签**自带一层底部渐变蒙层**（`gradientMask`，浅色模式默认
      // `#CCF1F3F5` 铺满屏幕最底 72vp），已在 `Index.ets` 的 `hdsFloatingStyle()` 里关掉
      // （那里有完整证据链与像素验算）。所以这里恢复"渐变贯通"的观感 —— 也就是
      // 35ee995 那一版（= 用户截图那一版）的样子，与"我的"页同款。
      .scrollable(this.APP_INDEX_SCROLLABLE)
    }
    .height('100%')
    // ★ 恢复（35ee995 那一版原本就有；上一版连带删掉时记的是"多余"）：让整页渐变（含底部
    //   手势条区）一并铺进系统安全区。35ee995 之后它是与"无兜底底色"配套存在的 ⇒ 一起恢复。
    .expandSafeArea([SafeAreaType.SYSTEM])
    // ── 页面主题渐变（书架整页的底色）────────────────────────────────────────
    // 日间：主题 mainColor → secondColor（用户可选 5 套浅色主题）。
    // 夜间：换成中性深灰渐变 —— `themeManager` 那 5 套**全是浅色**
    // （`common/constants/Theme.ets:5-9`，如 `#ffece0`），直接沿用会让整页发白。
    // 取值与规则见 `ShelfColors.gradientStart/End()`。
    .linearGradient({
      direction: GradientDirection.Bottom, // 渐变方向
      // ⚠️ 这里**不是**重复着色（旧注释抄自官方示例片段，那段示例同时设了 `repeating: true`）：
      //    官方原文「repeating7+ … 默认值：false。false：渐变效果只在指定范围内显示一次」
      //    ⇒ 0 → 0.2 之间是 mainColor → secondColor 的渐变，0.2 以下**恒为 secondColor**。
      //    真机实测吻合（截图 y=660 起恒为 #ffece0，见上方"二修"注释的采样数字）。
      colors: [[ShelfColors.gradientStart(this.theme.mainColor), 0],
        [ShelfColors.gradientEnd(this.theme.secondColor), 0.2]]
    })
    // ★ 底部圆角（35ee995 那一版起就有，与上面的 expandSafeArea 配套）
    .borderRadius({ bottomRight: 5, bottomLeft: 5 })
  }

  /**
   * 右上角「⋯」的 `bindMenu` 内容。
   *
   * ⚠️ **夜间必须自己铺一层不透明深底**（2026-09-23 用户真机截图红圈反馈）。
   *
   * 根因：`bindMenu` 的**菜单面板底色是浮层自带的**，`MenuOptions` 只有
   *   `title?` / `showInSubWindow?` 两个字段（SDK `component/common.d.ts`），
   *   **没有任何颜色/材质开关**；而官方对 `MaterialState.DEFAULT` 的原文
   *   （documentId `API参考/…/ohos_arkui_uiMaterial_系统材质_/arkts-apis-uimaterial`）说
   *   「弹出框Dialog…**在组件本身未设置背景颜色、模糊参数和阴影参数时**默认开启沉浸式系统材质」
   *   —— 沉浸材质不认应用配色（`ImmersiveOptions` 六个字段里没有 colorMode，
   *   SDK `…\ets\api\@ohos.arkui.uiMaterial.d.ts:306-429`）⇒ 夜里那层还是浅色磨砂。
   *
   * 做法：给内容根节点上色 —— 内容会把菜单面板**绝大部分**盖住。
   *   · 日间：`Color.Transparent` ⇒ 与改造前**逐像素一致**（不改动原有观感）
   *   · 夜间：`#1F1F1F`（与各弹窗夜间面板同色）+ 圆角 12
   * 【待验证】菜单面板四周还有系统自带的少量内边距，夜间可能残留一圈浅色描边。
   *   真机若确实看得见，改法只有一条：把 `bindMenu` 换成 `bindPopup` +
   *   `CustomPopupOptions.popupColor`（SDK 该接口确有 `popupColor`/`radius`/`shadow` 字段，
   *   可完全接管底色），代价是 `bindMenu` → `bindPopup` 要自己维护显隐 `@State`。
   */
  /**
   * 「最近阅读」行尾部的 搜索 / 更多 两个图标（2026-09-29 自顶部行下移，见 build() 同日注释）。
   * 经 `BookBodyContent.trailingActions`（@BuilderParam）渲染在那一行的尾部空位；
   * `this` 绑定 IndexShelf（箭头函数闭包）⇒ 弹窗 / 菜单 / 动效状态全部还是本组件的。
   */
  /**
   * 书架方向切换按钮是否可见（2026-11-29 用户问题B）。
   * 判据与阅读页横竖屏按钮**同源**（`FoldForm.hasOrientationButton` 单一通路）：
   * 平板 / 2in1 恒显示；手机上仅"展开大屏"形态（三折叠 G 态 / PuraXMax 类）显示——
   * 旧规则"手机不允许横竖屏"已不适用新适配（用户原话："三折叠全展开、puraXmax
   * 都需要展开后的适应横竖屏"）。M 态双屏 / 单屏 / 外屏不显示（与阅读页一致）。
   * 窗口 px→vp 用 `display.scaledDensity`（工程既有口径）。
   */
  private shelfOrientationToggleVisible(): boolean {
    if (deviceInfo.deviceType !== 'phone') {
      return true;
    }
    if (!(this.winW > 0 && this.winH > 0)) {
      return false;
    }
    const d: display.Display = display.getDefaultDisplaySync();
    const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
    return FoldForm.hasOrientationButton('phone', this.winW / den, this.winH / den);
  }

  @Builder
  ShelfTopActions() {
    Row({ space: 16 }) {
      // ── 搜索按钮（2026-09-25 换 SymbolGlyph；点击 Q弹缩放见 runJellyClick）────
      // 符号名 `magnifyingglass` 在 SDK 符号表
      //   `…\Sdk\23\previewer\common\resources\entry\resources.txt` 查得，不猜名字。
      // 颜色沿用 `ShelfColors.icon()`（日/夜双档，替代原 SVG 的显式染色；
      //   夜间不染色的坑见原注释，现在由 icon() 统一保证）。
      SymbolGlyph($r('sys.symbol.magnifyingglass'))
        .fontSize(20)        // ★ 2026-10-11：24→20，与下面"全部/本地"那行三横字号统一
        .fontColor([this.trailingIconColor()])
        .scale({ x: this.searchScale, y: this.searchScale })
        .onClick(() => {
          Haptics.tap();
          runJellyClick((v: number) => {
            this.searchScale = v
          })
          // ★ 2026-09-22：改为**本地书架搜索浮窗**（用户要求）。
          //   用户原话：「书架顶部搜索是假的，进入之后是假的，直觉删除，保留搜索按钮，
          //   点击后直接出现浮窗搜索，可以搜索书名，支持拼音，首字母，汉字等多种搜索模式」。
          //   原来这里 `AppRouter.push(RouteName.SEARCH)` 去的是 `SearchBook.ets`，
          //   而那一页是**搜网络书源**的（`taskSearchBook` 在线搜索），
          //   对"找我自己书架上的书"来说是假的（`SearchBook` 页面本身保留 ——
          //   它的在线搜书能力另有用途，本次只是不再从书架入口进它）。
          this.isShowShelfSearch = true
          DialogHost.openIf(this.shelfSearchDialog)
        })
        .clickEffect(UiMotion.CLICK)
        // ★★ 2026-09-22 改为 @CustomDialog（用户拍板「既然能统一，那就全 @CustomDialog」）★★
        //   原因：sheet 的 `preferType: SheetType.CENTER` 真机**毫无变化**
        //   （试过 detents / height / preferType 四种组合都不居中），
        //   而 `@CustomDialog` 由 `offset` **直接控制位置**，不受 sheet 锚定行为限制；
        //   这条路已在本工程验证成功三次（长按弹窗 / 加入书单 / 睡眠定时）。
        //   而且 `@CustomDialog` 还能拿到**真沉浸光感材质**（sheet 拿不到）。

      // ══ 三横（≡）：只用来排序 + 列表/宫格 ═══════════════════════════════════
      // 2026-10-20「终极简化」：从 `GroupType` 尾部搬到这里。
      // 用户原话：「…下面一行的未分组后面接着搜索，搜索之后是三横…三横之后是更多」。
      // ⇒ 本行的图标顺序固定为：🔍 → ≡ → ⋯（与用户指定一致）。
      SymbolGlyph($r('sys.symbol.line_3_horizontal'))
        .fontSize(20)
        .fontColor([this.trailingIconColor()])
        .scale({ x: this.sortScale, y: this.sortScale })
        .onClick(() => {
          Haptics.tap();
          runJellyClick((v: number) => {
            this.sortScale = v
          })
          this.openSortPanel()
        })
        .clickEffect(UiMotion.CLICK)

      // ── 横竖屏切换（2026-11-29 用户问题B）────────────────────────────────────
      // 仅"按钮形态"（平板/2in1/三折叠G态/PuraXMax类展开）可见，判据见
      // `shelfOrientationToggleVisible()`（与阅读页按钮同源）。
      // 图标沿用阅读页同款 `sys.symbol.rectangle_portrait_rotate`；点击翻转
      // **窗口方向**（目标取当前窗口宽高比的反面），走
      // `WindowAbility.ensureOrientation` 全局验证通路（换位重试/终态复核内建）。
      // 书架/设置页布局自动跟随断点，无需任何回调。
      if (this.shelfOrientationToggleVisible()) {
        SymbolGlyph($r('sys.symbol.rectangle_portrait_rotate'))
          .fontSize(20)
          .fontColor([this.trailingIconColor()])
          .scale({ x: this.orientScale, y: this.orientScale })
          .onClick(() => {
            Haptics.tap();
            runJellyClick((v: number) => {
              this.orientScale = v
            })
            WindowAbility.ensureOrientation(!(this.winW > this.winH));
          })
          .clickEffect(UiMotion.CLICK)
      }

      // ── 更多按钮（2026-09-25 换 SymbolGlyph；点击 Q弹缩放见 runJellyClick）────
      // 符号名 `more`（横向三点）同表查得；`more_fill` 也在表里（未用）。
      SymbolGlyph($r('sys.symbol.more'))
        .fontSize(20)        // ★ 2026-10-11：24→20，与下面"全部/本地"那行三横字号统一
        .fontColor([this.trailingIconColor()])
        .scale({ x: this.moreScale, y: this.moreScale })
        .bindMenu(this.MenuBuilder(), {
          // ★ 2026-10-19：**菜单的系统材质**——全局统一的材质来源。
          // 官方：「菜单支持通过 ContextMenuOptions 中的 systemMaterial 字段设置沉浸光感效果」
          // （documentId `开发指南/…/组件适配沉浸光感/arkts-immersive-light-sense-component-adaptation`）。
          // `feedbackMaterial()` 就是工程里给「即时反馈类（Toast / 菜单）」准备的那一档（THICK /
          // 按算力收敛），与全局弹窗走同一套决策点 ⇒ 观感对齐。
          // 一键回退：把 `ImmersiveMaterialUtil.ENABLED` 改 false ⇒ 这里返回 undefined
          //   ⇒ 组件回落到内容层 `menuSurface` 的实底色，与改造前一致。
          systemMaterial: ImmersiveMaterialUtil.feedbackMaterial(),
          // 圆角与内容层一致（官方默认 20vp，这里显式写死，避免不同设备/版本漂移）
          borderRadius: 20,
        })
        // 2026-11-03（P9/L4）：「书籍导入」自 2026-10-22 起**直接走 pickLocalBooks()**（用户要求去掉二级菜单）
        //   ⇒ isShowImport 再没有被置 true 的地方，这个「本地/网盘/网址导入」sheet 及其 builder 都是死代码，已删除。
        .onClick(() => {
          Haptics.tap();
          runJellyClick((v: number) => {
            this.moreScale = v
          })
        })
        .clickEffect(UiMotion.CLICK)
    }
  }

  @Builder
  MenuBuilder() {
    Column() {
      ForEach(this.visibleMoreList(), (item: IconTitleVo, index) => {
        dialogTitleFuction({
          title: item.title,
          // 2026-10-22：改传**系统符号**（`symbol` 优先于旧 `icon`，见 dialogTitleFuction）
          symbol: item.symbol,
          // 2026-10-22：分隔线按**实际渲染条数**判最后一项（分组状态下多一项「分组管理」）
          isBorder: this.visibleMoreList().length !== index + 1,
          // 菜单内容已铺半透明深底（见本 @Builder 的注释）⇒ 文字/图标同步转浅
          nightStyle: NightMode.isDarkSurface()
        })
          .onClick(() => {
            Haptics.tap();
            // 2026-10-22：改传**标题**而非下标 —— 项数随状态变化，下标会错位
            this.changeTheme(item.title)
          })
      }, (item: IconTitleVo): string => item.title)
    }
    // ── 2026-10-19：材质改走**官方的菜单系统材质**，不再自己手画底 ──────────────
    // 用户原话：「更多点击之后出现的这个菜单弹窗…不是和我们全局一样的风格…应该就是换个材质的问题」。
    // 根因：全局弹窗（@CustomDialog）走的是 `systemMaterial`（沉浸光感），而这里是自己拼的
    //   「半透明面底 + COMPONENT_ULTRA_THICK」，所以观感对不上。
    // 官方两条原文：
    //   ① 「菜单支持通过 ContextMenuOptions 中的 systemMaterial 字段设置沉浸光感效果」
    //      （documentId `开发指南/…/组件适配沉浸光感/arkts-immersive-light-sense-component-adaptation`）；
    //   ② 同一篇：「沉浸光感开启后，**主动设置的背景色、背景模糊等自定义样式属性不生效**」
    //      ⇒ 想拿到材质就必须把 `backgroundColor` / `backgroundBlurStyle` 让出来，不能并存。
    //   `MenuOptions extends ContextMenuOptions`（SDK `common.d.ts:15637`），
    //   而 `systemMaterial?: SystemUiMaterial;` @since 26.0.0（同文件 `:15594`）。
    // ⇒ 内容层交给 `MaterialColumnModifier`：材质生效时**一个背景属性都不设**；
    //   夜间/材质不可用时自动落回实底色，绝不会透明露底（见该修饰器 `applyNormalAttribute`）。
    .borderRadius(20)
    .attributeModifier(this.menuSurface)
  }

  // 2026-11-03（P13/B3）：`DialogInput` 已删除 —— 它唯一的调用方是「网址导入」dialogController，
  //   而该入口在 2026-10-22 去掉二级菜单后已不可达（`dialogController` 全仓零 open）。
  @Builder
  // 书架搜索浮窗（2026-09-22 新增）：按书名/作者在**本地库**里过滤
  ShelfSearchDialog() {
    Column() {
      ShelfSearchPanel({
        onClose: () => {
          this.isShowShelfSearch = false
        }
      })
    }
    // ── 独立四圆角悬浮（2026-09-22 用户要求）──────────────────────────────
    // 用户原话：「书架放大镜的 sheet **底部粘连**，并且太高了，缩短 40%」。
    // sheet 侧已设为 `backgroundColor: Color.Transparent`，
    // 所以这里必须由**内容层**提供「留白 + 圆角 + 实底」：
    //   · `margin` 左右 16 / 底 12 ⇒ 面板与屏幕边缘的视觉留白（**去掉底部粘连**）
    //   · `padding` 16 ⇒ 圆角保护（内容不被 r=20 的圆弧压住）
    .backgroundColor(ShelfColors.card())
    .borderRadius(20)
    .padding(16)
    .margin({ left: 16, right: 16, bottom: 12 })
    .height('100%')
  }


  changeTheme(title: string) {
    // 右上角更多（**按标题分发**，2026-10-22 起；项数会随状态变化，下标不可靠）
    switch (title) {
      case '书籍导入':
        // 书籍导入 → **直接衔接本地导入**（用户要求：去掉二级菜单，化繁为简）。
        // 原来这里 `isShowImport = true` 弹出一个「本地导入/网盘导入/网址导入」二级菜单，
        // 而其中「网盘导入」是空壳、「网址导入」的 `ConfirmCallback` 从未赋值
        // （输完网址点确定只关弹窗）⇒ 只剩本地导入是真功能，直接做掉。
        this.pickLocalBooks()
        break
      case '批量管理':
        // ── 2026-10-19：原 case 2「批量管理」前移到 case 1 ────────────────────
        // 因为「导入书单」（原 case 1）的入口已按用户需求删除，索引整体前移一位。
        // 迁 Navigation 第 4 期：管理页已改为 NavDestination，改走路由门面。
        AppRouter.push(RouteName.BOOK_MANAGE, {
          currentIndex: this.currentIndex,
          EXHIBIT: this.EXHIBIT,
          bookTypeNumber: this.bookTypeNumber,
          // 2026-11-01：把「最近」态带进批量管理（最近 = 全部书 + 最近阅读排序）
          onRecentChip: this.onRecentChip
        } as BookManageRouteParam)
        break
      case '分组管理':
        // 2026-10-22 新增（用户需求第 1 条）：复用「移动至分组」弹窗，进**分组管理模式**
        this.openGroupManageDialog().catch((e: Error): void => {
          console.error('openGroupManageDialog failed: ' + e.message)
        })
        break
      // ── 2026-11-09：隐私模式入口（隐私模式 P2）────────────────────────────────
      // 标题动态（privacyTitle），按前缀匹配防改名后 case 失联。
      default:
        if (title === this.privacyTitle || title === IndexShelf.DEFAULT_PRIVACY_TITLE) {
          this.enterPrivacyMode()
        } else if (title === '密码管理') {
          this.openPrivacyLockManager()
        } else if (title === '退出隐私模式') {
          this.confirmExitPrivacy()
        }
        break
    }
  }

  /** 隐私模式默认标题（与 PrivacyLock.DEFAULT_TITLE 同值；避免引依赖环的本地镜像） */
  private static readonly DEFAULT_PRIVACY_TITLE: string = '隐私模式'

  /**
   * 进入隐私模式（2026-11-09 P2；2026-11-10 收口）：打开解锁层，**认证与进域分离**——
   * 弹窗只回调「已验证」，由本页调 `PrivacyMode.enter()`（状态 + 一次 structure 刷新），
   * 视图由 `onPrivacyModeChanged()` 统一归一化。
   * ⚠️ 打开瞬间 new 新 controller（SDK：弹窗参数不支持动态更新，工程统一口径）。
   */
  private enterPrivacyMode(): void {
    Haptics.tap();
    const surface = new MaterialColumnModifier(NightMode.isDarkSurface() ? '#2C2C2E' : Color.White, true);
    const controller = new CustomDialogController({
      builder: PrivacyUnlockDialog({
        surface: surface,
        onVerified: (): void => {
          controller.close()
          PrivacyMode.enter()
        },
        onCancel: (): void => {
          controller.close()
        }
      }),
      autoCancel: false,
      alignment: DialogAlignment.Center,
      width: '80%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        controller.close()
      }
    })
    controller.open()
  }

  /**
   * 密码管理弹窗（2026-11-09 P3）：隐私态更多弹窗「密码管理」。
   * 成功修改 ⇒ closeCurrent + toast；打开即 new 新 controller（参数不动态更新）。
   */
  private openPrivacyLockManager(): void {
    const surface = new MaterialColumnModifier(NightMode.isDarkSurface() ? '#2C2C2E' : Color.White, true);
    const controller = new CustomDialogController({
      builder: PrivacyLockManagerDialog({
        surface: surface,
        onChanged: (msg: string): void => {
          controller.close()
          showMessage(msg)
        },
        onCancel: (): void => {
          controller.close()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '80%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        controller.close()
      }
    })
    controller.open()
  }

  /** 退出隐私模式（更多弹窗通道①；确认弹窗后回正常域） */
  private confirmExitPrivacy(): void {
    const surface = new MaterialColumnModifier(NightMode.isDarkSurface() ? '#2C2C2E' : Color.White, true);
    const controller = new CustomDialogController({
      builder: PrivacyExitConfirmDialog({
        surface: surface,
        onConfirm: (): void => {
          controller.close()
          PrivacyMode.exit()
          showMessage('已退出隐私模式')
        },
        onCancel: (): void => {
          controller.close()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '80%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        controller.close()
      }
    })
    controller.open()
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 「分组管理」弹窗（2026-10-22 新增，用户需求第 1 条）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 打开分组管理：**复用 `BookSelectGroupDialog`**，只把 `isManageMode` 置 true。
   *
   * ── 为什么与 `BookInfoDialogs.openMoveGroupDialog()` 一样"打开瞬间新建 controller"──
   * SDK `custom_dialog_controller.d.ts:756` NOTE 原文「Custom dialog box parameters
   * **do not support dynamic updates**」⇒ 参数（含 `isManageMode`）只在创建时固化；
   * 而且每次打开都重新预取分组（`prefetchGroups`）⇒ 首帧就有完整列表、且是当次最新。
   *
   * ── 三条关闭路径（与工程统一口径一致）────────────────────────────────────────
   *   · 「取消」按钮 ⇒ 弹窗回调 `onClose` ⇒ 本方法 close 它（关闭权归持有 controller 的一侧）；
   *   · 遮罩 / 返回键 ⇒ options 的 `cancel` ⇒ 同样 close；
   *   · 新建分组成功后 ⇒ `onGroupCreated` ⇒ close 旧实例 → 重新预取 → new → open
   *     （与 `openMoveGroupDialog` 的「真开真关」完全同款，理由见那边注释）。
   *   · 删除/解散成功后 ⇒ `BookSelectGroupDialog.afterGroupChanged()` 也走 `onGroupCreated`
   *     这条通道重开（分组列表已变，必须重建实例才看得到）。
   */
  private groupManageDialog: CustomDialogController | null = null

  // ── 2026-11-01：单书「移动至」改为页面级打开（避免二级弹窗状态绑定失效）────────
  @StorageLink('SHELF_MOVE_BOOK_ID') @Watch('onMoveBookRequest') moveBookId: number = 0
  private bookMoveDialog: CustomDialogController | null = null

  private onMoveBookRequest(): void {
    if (this.moveBookId === undefined || this.moveBookId <= 0) {
      return
    }
    const bookId: number = this.moveBookId
    // 2026-11-01 修「单书弹窗偶发缺未分组」：默认值不能是 3（未分组）。
    //   冷启动时书数据可能还没就绪 ⇒ 读到 undefined，旧默认 3 会让弹窗误以为
    //   "书本来就在未分组里"从而隐藏该行。未知一律按 0 处理。
    //
    // ── 2026-11-02 第 26 轮（B⑤ 修复）：**不再从 AppStorage 读"当前分组"** ─────────
    // 真机取证（dev-verify `2026-11-07-move-probe/s1..s4.log`，探针 `[MOVE-DLG]`）：
    //   书实际所在 vs 传进弹窗的 oldGroupId —— 四次**没有一次对得上**：
    //     恶汉在「1」(5)  → 传 0   ⇒ 弹窗无「当前」标记
    //     恶汉在「111」(29)→ 传 5   ⇒ 「1」被标成当前、**不可点**（"移回上一级"被堵）
    //     恶汉在「2」(6)   → 传 29  ⇒ 标记消失
    //     佣兵天下在「13」(11) → 传 6 ← **上一本书的移动目标**（跨书污染）
    //   根因：`BookInfoDialogs` 写的是 `this.bookData.bookGroup` —— 那是**创建瞬间的 book 快照**，
    //   移动之后不刷新，于是"慢一拍"，还有可能串到别的书上。
    //   ⇒ 改成**按 id 现查数据库**（`getBookByIds`），彻底不依赖任何快照。
    //   同时删掉 `SHELF_MOVE_BOOK_GROUP` 这个 AppStorage 键的读（写侧也一并删，见 BookInfoDialogs）。
    AppStorage.setOrCreate<number>('SHELF_MOVE_BOOK_ID', 0)
    this.moveBookId = 0
    this.openPageBookMoveDialog(bookId, 0).catch((e: Error): void => {
      console.error('openPageBookMoveDialog failed: ' + e.message)
    })
  }

  private async openPageBookMoveDialog(bookId: number, oldGroupFallback: number): Promise<void> {
    // 现查这本书**此刻**所在的分组（书可能刚被移动过；快照一律不可信）
    let oldGroup: number = oldGroupFallback
    try {
      const fresh: Books[] = await booksDao.getBookByIds([bookId])
      if (fresh.length > 0) {
        oldGroup = fresh[0].bookGroup ?? oldGroupFallback
      }
    } catch (e) {
      console.error('openPageBookMoveDialog: query bookGroup failed: ' + JSON.stringify(e))
    }
    const groups: BookGroups[] = await bookGroupUtils.prefetchGroups(this.currentIndex)
    this.bookMoveDialog = new CustomDialogController({
      builder: BookSelectGroupDialog({
        Ids: bookId,
        oldGroupId: oldGroup,
        currentIndex: this.currentIndex,
        isMoveStatus: 0,
        presetGroups: groups,
        moveGroup: (): void => {
          this.bookMoveDialog?.close()
          this.bookMoveDialog = null
          ShelfRefresh.books()
          ShelfRefresh.groups()
        },
        onClose: (): void => {
          this.bookMoveDialog?.close()
          this.bookMoveDialog = null
        }
      }),
      height: 400,
      width: '92%',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      cancel: (): void => {
        this.bookMoveDialog?.close()
        this.bookMoveDialog = null
      }
    })
    DialogHost.openIf(this.bookMoveDialog)
  }

  private async openGroupManageDialog(): Promise<void> {
    const groups: BookGroups[] = await bookGroupUtils.prefetchGroups(this.currentIndex)
    const dlg = new CustomDialogController({
      builder: BookSelectGroupDialog({
        // 本模式下点「未分组」无反馈、点其它分组弹三选一（见组件内 isManageMode 注释）
        isManageMode: true,
        // 没有选定书籍 ⇒ 不传 Ids / oldGroupId（保持默认 0，两个分支都不会用到）
        currentIndex: this.currentIndex,
        // 分组管理不"移动"，`moveGroup` 不会被调用；给空实现保持签名完整
        moveGroup: (): void => {},
        onClose: (): void => {
          this.groupManageDialog?.close()
          this.groupManageDialog = null
        },
        // 新建分组 / 删除 / 解散成功后：真开真关（重新预取分组再开）
        onGroupCreated: (): void => {
          this.groupManageDialog?.close()
          this.groupManageDialog = null
          this.openGroupManageDialog().catch((e: Error): void => {
            console.error('openGroupManageDialog after change failed: ' + e.message)
          })
        },
        presetGroups: groups
      }),
      height: 400,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      // 材质与「移动至分组」弹窗完全同款（内容层已让出背景，见 BookSelectGroupDialog 的 surface）
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        this.groupManageDialog?.close()
        this.groupManageDialog = null
      }
    })
    this.groupManageDialog = dlg
    DialogHost.open(dlg)
  }

  /**
   * 本地导入：拉起文件选择器 → 拷贝进沙箱 → 刷新书架。
   *
   * 为什么抽成方法：「书籍导入」现在**直接**走这里（用户要求去掉二级菜单），
   * 不再经过「本地导入 / 网盘导入 / 网址导入」那一层。
   *
   * 支持的后缀由 `FormatFlags.importableExts()` 统一给出：默认仍与 ReaderKit 官方列表一致
   * （`txt / epub / mobi / azw / azw3`，官方 documentId
   * `开发指南/Reader_Kit_阅读服务/Reader_Kit简介/reader-introduction`）；
   * 2026-10-19 起可含 `pdf / docx / doc`（受 `FMT_MASTER_ENABLED` 等开关控制，关掉即回退）。
   */
  private async pickLocalBooks(): Promise<void> {
    try {
      const fileResult = await FileHandler.documentPickerFile(undefined, importableExts())
      if (fileResult.length === 0) {
        return
      }
      // ★ 2026-12-05：多本走进度弹窗（挡住操作 + 可取消）；单本仍走下面的无弹窗路径。
      if (fileResult.length > 1) {
        await this.pickLocalBooksBatch(fileResult)
        return
      }
      // ⚠️ 2026-09-24 导入竞态修复：必须**逐本 await** 到"拷贝+写库"真正完成，
      // 全部结束后再刷书架。旧实现 forEach 不等待 + 固定 500ms 定时器盲刷，
      // 批量导入时写库还没跑完就查了库 ⇒ 书架只出现一部分，重启才恢复。
      let okCount = 0
      for (const item of fileResult) {
        const ok = await FileHandler.CopyFile(item, this.currentIndex)
        if (ok) {
          okCount++
        }
      }
      if (okCount > 0) {
        showMessage(`已导入 ${okCount} 本书籍`)
        // 写库已在上面 await 完成，这里可以**立即**刷新，不再需要延时。
        ShelfRefresh.books()
      }
    } catch (e) {
      showMessage('导入失败：' + (e instanceof Error ? e.message : String(e)))
    }
  }

  /** 批量导入期间「取消」是否已被请求（见 `pickLocalBooksBatch`） */
  private importCancelRequested: boolean = false

  /** 本批已入库的书（取消时按相反顺序清掉） */
  private importBatch: Books[] = []

  /** 导入 URI → 显示用文件名（最后一个 `/` 之后，解掉百分号编码） */
  private importDisplayName(uri: string): string {
    const raw: string = uri.substring(uri.lastIndexOf('/') + 1)
    try {
      return decodeURIComponent(raw)
    } catch (e) {
      return raw
    }
  }

  /**
   * 批量导入（2 本及以上，2026-12-05）：进度弹窗挡住操作，可随时取消。
   *
   * ── 为什么单本不走这里 ─────────────────────────────────────────────────────
   * 单本导入很快，弹窗只会在屏幕上闪一下；原来的无弹窗路径（`pickLocalBooks`）原样保留。
   *
   * ── 「取消」的语义（用户 2026-12-05 口径）───────────────────────────────────
   * 不是「导入多少算多少」，而是**清掉本次导入**：正在处理的这一本先跑完（拷贝 / 取封面
   * 不能中途打断），然后按相反顺序对本次入库的每一本走系统「删除书籍」同一条写入口
   * （`BooksMutation.remove`：书架行 + 按书名的派生数据 + 封面文件 + 沙箱里的书文件）。
   *
   * ── 弹窗延迟 250ms 才出现 ──────────────────────────────────────────────────
   * 新的封面提取很快（真机实测 6 本共约 80ms），小批量一眨眼就导完；立刻弹窗只会在屏幕上
   * 闪一下。250ms 内跑完的批次不弹窗（与改动前体验一致），超过才弹窗挡操作并提供取消。
   *
   * ── 进度数据走 AppStorage ──────────────────────────────────────────────────
   * `importDone / importTotal / importName / importCancelling` 四个键由这里写、
   * `ImportProgressDialog` 用 `@StorageLink` 读（弹窗构造参数不支持动态更新，规范铁律 9）。
   */
  private async pickLocalBooksBatch(fileResult: string[]): Promise<void> {
    this.importCancelRequested = false
    this.importBatch = []
    AppStorage.setOrCreate('importTotal', fileResult.length)
    AppStorage.setOrCreate('importDone', 0)
    AppStorage.setOrCreate('importName', '')
    AppStorage.setOrCreate('importCancelling', false)
    const surface = new MaterialColumnModifier(NightMode.isDarkSurface() ? '#2C2C2E' : Color.White, true)
    const controller = new CustomDialogController({
      builder: ImportProgressDialog({
        surface: surface,
        onCancel: (): void => {
          this.importCancelRequested = true
          AppStorage.setOrCreate('importCancelling', true)
        }
      }),
      autoCancel: false,
      alignment: DialogAlignment.Center,
      width: '80%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      cancel: (): void => {
        // 返回键 = 点「取消导入」（系统随后会自己把弹窗关掉，导入循环照常回滚）
        this.importCancelRequested = true
        AppStorage.setOrCreate('importCancelling', true)
      }
    })
    // 弹窗延迟出现：250ms 内导完的批次不弹（见方法注释）
    let dialogShown: boolean = false
    let finished: boolean = false
    const showTimer: number = setTimeout((): void => {
      if (!finished) {
        DialogHost.open(controller)
        dialogShown = true
      }
    }, 250)
    let failed: number = 0
    try {
      for (const item of fileResult) {
        if (this.importCancelRequested) {
          break
        }
        AppStorage.setOrCreate('importName', this.importDisplayName(item))
        const ok = await FileHandler.CopyFileTracked(item, this.currentIndex, (book: Books): void => {
          this.importBatch.push(book)
        })
        if (!ok) {
          failed++
        }
        AppStorage.setOrCreate('importDone', this.importBatch.length + failed)
      }
    } finally {
      finished = true
      clearTimeout(showTimer)
      // 无论中途是否抛异常，状态都要收尾；弹窗（若已弹出）也由这里关
      if (this.importCancelRequested) {
        // 回滚：与系统「删除书籍」同一条写入口
        // （删行 + 清按书名的派生数据 + 删封面文件 + 删沙箱里的书文件）
        for (let i = this.importBatch.length - 1; i >= 0; i--) {
          const id: number = this.importBatch[i].id ?? -1
          if (id > 0) {
            try {
              await BooksMutation.remove([id])
            } catch (e) {
              console.error('import cancel: rollback book failed id=' + id + ': ' + JSON.stringify(e))
            }
          }
        }
        ShelfRefresh.books()
      }
      if (dialogShown) {
        controller.close()
      }
    }
    if (this.importCancelRequested) {
      // 一本都还没导入就取消时，不说「已清除 0 本」
      showMessage(this.importBatch.length > 0
        ? `已取消导入，本次导入的 ${this.importBatch.length} 本已清除`
        : '已取消导入')
    } else if (this.importBatch.length > 0) {
      showMessage(`已导入 ${this.importBatch.length} 本书籍`)
      // 写库已在上面 await 完成，这里可以**立即**刷新，不再需要延时。
      ShelfRefresh.books()
    } else {
      showMessage('导入失败')
    }
  }

  // 2026-11-04（P4b 批 C-6）：`pasteBookImport` 已删除 —— 唯一调用方是死方法 `openImportListDialog`。
}




