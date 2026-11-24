import { GroupEvents, GroupChangedListener, GroupChangedPayload } from '../../common/group/GroupEvents'
import { ShelfChipRouter } from '../../common/shelf/ShelfChipRouter'
import BookGroupsDao from '../../database/dao/BookGroupsDao'
import { BookGroups } from '../../database/entities/BookGroups'
// ⚠️ 2026-10-20：`BookType` 已不再使用 —— 顶栏 chip 行整体换成官方 `SegmentButton`
//    （封装见 `componets/common/GlassSegment.ets`）。`BookType` 组件本身保留
//    （`GroupTypeSearch` 等其它地方仍在用）。
import FolderInfoDialog from '../../pages/view/bookShelf/components/dialog/FolderInfoDialog'
import ImmersiveMaterialUtil from '../../common/utils/ImmersiveMaterialUtil'
// ⚠️ 2026-10-20：`runJellyClick` / `showMessage` / `Haptics` 在本文件已无调用点 ——
//   三横按钮搬去 `IndexShelf`、chip 行换成 `GlassSegment`（震动在它内部做）、
//   长按编辑弹窗的调用点随「显示分组」栏一起删除。保留 import 会触发 lint，故移除。
import UiMotion from '../../common/utils/UiMotion'
import { NightMode } from '../../common/utils/NightMode'
// ★ 2026-10-11：分组行三横图标跟随主题色（与 IndexShelf.trailingIconColor 同款语义）
import { ThemeItem } from '../../common/model/Theme'
import { ThemeStorageKey } from '../../common/constants/Theme'
import ShelfPrefs from '../../common/utils/ShelfPrefs'
// 顶栏分段控件（2026-10-20：官方 SegmentButton 封装，带沉浸光感材质）
import { GlassSegment } from '../common/GlassSegment'
// 2026-11-02 第 25 轮（P3 弹窗收口）：所有弹窗打开统一走唯一出口 DialogHost
import { DialogHost } from '../../common/dialog/DialogHost'

/**
 * 分组管理弹窗「停在分组行下面」的位置修正量（vp，**唯一可调点**）。
 *
 * `offset.dy` 是按「弹窗可用区的顶边」算的（SDK `custom_dialog_controller.d.ts:105-115` 原文
 *   「Offset of the dialog box relative to the alignment position.」），
 * 而本行上报的 `shelfGroupRowBottom` 是**窗口坐标**（`units.d.ts:2110-2119`）。
 * 弹窗可用区按官方说明「excludes safe areas」（同文件 `:128`）⇒ 两者差一个顶部安全区，
 * 代码里已用 `AppStorage['topRectHeight']` 相减。
 *
 * ⚠️ 【待验证】这一处是**唯一无法在本机验证**的几何换算：真机上如果面板位置偏高/偏低，
 *   只改这个常量即可（正值往下、负值往上），不要改别的地方。
 */
const GROUP_PANEL_DY_FIX: number = 0

/**
 * 三个 chip 的**原始语义**顺序（下标即语义，永不变化）。
 *
 * 0 = 最近 · 1 = 全部 · 2 = 分组
 * ⚠️ 必须与 `componets/myset/ChipOrderSetting.ets` 里的 `SEM_RECENT/SEM_ALL/SEM_GROUP`
 *   以及 `CHIP_NAMES` **逐字一致**（两处都靠它做语义↔显示下标换算）。
 * 放在模块级而不是 struct 静态成员：`GroupType` 是 `export default struct`，
 * 组件实例内用 `CHIP_NAMES` 会报 `Cannot find name 'GroupType'`。
 */
const CHIP_NAMES: string[] = ['最近', '全部', '分组']

/**
 * 「最近」虚拟 chip 的**高亮哨兵值**（2026-10-19 二修）。
 *
 * ── 为什么必须是这样一个"怪值" ────────────────────────────────────────────
 * `BookType` 判高亮只有一条规则：`index === bookTypeNumber`。
 * 所有真实 chip 传的 `index` 都是**数据库 groupId**（`INTEGER PRIMARY KEY` 自增 ⇒ 恒为正）。
 * ⇒ 只要哨兵取一个**永不可能成为 groupId 的大负数**，就能做到：
 *    「最近」亮 · 所有真实分组灭，且不会误伤任何一格。
 *
 * ── 踩过的坑（务必别再复用 bookTypeNumber 的"口径值"做高亮）──────────────
 * 上一版点「最近」时写 `bookTypeNumber = 2`（那是 `BooksDao.buildWhereClause` 里
 * "不加分组条件 = 全部书"的 **bookGroup 口径**）。而 `BookGroupsDao.initGroupData`
 * 的插入顺序是 `['分组','全部','未分组','本地','书单']` ⇒ **「全部」的 groupId 恰好是 2**
 * ⇒ `2 === 2` ⇒ 点「最近」时「全部」也亮（用户反馈：
 *   「点击最近，进入最近，但是全部还是被选定的状态」）。
 *
 * ── 为什么单独开一个 @State 而不是直接写进 bookTypeNumber ─────────────────
 *   `bookTypeNumber` 在本工程里**身兼两职**：
 *     ① 分组筛选 id（`BooksDao.buildWhereClause` 的 `bookGroup`）；
 *     ② **多个分支判别值**（`=== 1` 分组 / `=== 5` 书单，见 `BookContentRefresh`、
 *        `BookManageDialog`、`BookManagePage` 共 30+ 处）。
 *   把 -9999 写进它会顺着路由流到管理页（`BookManagePage.routeParam.bookTypeNumber`），
 *   那些 `=== 1 / === 5` 的判断全部落空 ⇒ 管理页空白。
 * ⇒ 用独立的 `chipHighlightId` 专供高亮，只影响这一行的显色，零副作用。
 */
const RECENT_CHIP_ID: number = -9999

@Component
export default struct groupTypeComponent {
  @State globalPositionY: Length = 0
  /** 分组行尾部三横按钮的 Q弹缩放值（2026-09-25，`runJellyClick` 自驱 `.scale()`） */
  @State groupRowScale: number = 1

  // 2026-11-04（P4b 批 C-5）：`editChipGroup` / `openChipEditDialog` / `reopenChipEditDialog` 已删除 ——
  //   自定义分组自 2026-10-20 起不再进顶栏（`chipLabels()` 只返回系统三项），长按编辑入口随之消失；
  //   全仓 grep 确认零调用方（`reopenChipEditDialog` 唯一的引用来自将被删的对话框本身）。

  // 2026-11-03（P10/L3）：openWorksCoverDialog（书单封面样式）已删除 —— 书单功能整体移除后无调用方。
  /** App 级夜间开关：只为触发重绘（取色走 `ShelfColors`），理由见 `IndexShelf` 同名字段 */
  @StorageLink(NightMode.KEY) nightOn: boolean = false
  /**
   * 隐私域会话态订阅（2026-11-10 整改）：
   * · 渲染：`chipLabels()` 读本字段，进/出域立即切成单项标题/恢复三段；
   * · 选中态：域切换时 `onPrivacyChanged()` 把 `chipSel` 收敛到合法值
   *   （旧实现只换 labels，`curIndex` 停在 1/2 ⇒ 单段控件无高亮）；
   * · 隐私域内点击 chip 直接 return（它不是导航控件，只是域标题）。
   */
  @StorageProp('privacyModeOn') @Watch('onPrivacyChanged') privacyModeOn: boolean = false
  /** 隐私域标题（改名后立即刷新，不再每次 build 调 Preferences） */
  @StorageProp('privacyTitle') privacyTitle: string = '隐私模式'
  // ★ 2026-10-11：主题颜色（与 IndexShelf.ets:164 同款），给"三横"图标跟随主题色用。
  @StorageProp(ThemeStorageKey.THEME) theme: ThemeItem = {} as ThemeItem
  @Link @Watch('changeRefresh')currentIndex: number
  // 2026-11-04（P4b 批 C-5）：原 `@Link groupCoverShow:boolean` 已删 —— 面板路径删除后它在组件内零读写，
  //   父级 `BookBodyContent` 的 `@State groupCoverShow` 也一并删除（同批）。
  @Link GROUP:string
  @State groupList:BookGroups[] = []
  /**
   * 当前分组 id（`@Link` 与 IndexShelf 双向）。
   *
   * ⚠️ 2026-11-05 加 `@Watch`：**外部也会改它**（返回手势在 `IndexShelf.handleBackGesture()`
   *   里把「根分组 → 全部」，以及"回上一级分组"），而 chip 的选中态/高亮是**本组件自己的
   *   @State**（`chipSel` / `chipHighlightId`）⇒ 只改 `bookTypeNumber` 会出现
   *   用户报的现象：「内容变成全部了，但顶部标签还停在分组」。
   *   ⇒ 用 `@Watch` 反查分组、回写 chip 三件套（高亮 id / 分段下标 / 哨兵名），
   *     让"任何来源的 bookTypeNumber 变化"都能让 chip 跟得上（单一真源仍是 bookTypeNumber）。
   */
  @Link @Watch('onBookTypeNumberChanged') bookTypeNumber:number
  /**
   * 「最近」虚拟 chip 状态（2026-10-19 需求第 3 条）。
   *
   * ── 为什么是 `@Link` 而不是 `@Prop` ────────────────────────────────────────
   * 本行要能**写回**它（点「最近」= 切到该 chip），@Prop 是单向副本写不生效
   * （`BookFolder.openGroup` 的注释里记过同款坑）。
   *
   * ── 「最近」为什么不进数据库 ──────────────────────────────────────────────
   * 用户：「新增的最近和全部的区别是，全部以后是默认排序，最近继承现有的点击之后
   *   所看书籍上移…最近只有一种排序就是最近↓」。
   * 若把它做成 `book_groups` 里的一行，会污染两处**硬编码白名单**：
   *   · `GroupType.sortSystemChips()` 的 `order = ['全部','本地','书单','分组','未分组']`
   *   · `isLockedUnit()` / `groupTypePanel.BASE_UNIT_NAMES`
   * 且「最近」的查询口径是"全部书 + 锁死排序"，与任何真实分组都不同。
   * ⇒ 做成**纯 UI 层虚拟 chip**，只存在于本行，零数据库迁移。
   */
  @StorageLink('SHELF_RECENT_CHIP') onRecentChip: boolean = true
  /**
   * 分组行**高亮基准**（2026-10-19 二修，专供 `BookType.index === chipHighlightId`）。
   *
   * 与 `bookTypeNumber` 分离的原因见 `RECENT_CHIP_ID` 的注释：
   * `bookTypeNumber` 身兼"筛选 id + 分支判别值"两职，塞哨兵值会污染管理页。
   * 取值：停在「最近」⇒ `RECENT_CHIP_ID`；否则 = 当前分组的真实 groupId。
   */
  @State chipHighlightId: number = -9999
  /**
   * 分段控件的选中下标（2026-10-20 新增，**必须是独立 `@State`**）。
   *
   * ⚠️ 为什么不能直接传 `this.chipSelectedIndex()`：
   *   `@Prop` 只在**父组件 build 重跑**时重新取值，而 `chipSelectedIndex()` 是普通方法，
   *   框架**追踪不到它内部读了 `onRecentChip` / `chipHighlightId`**（不是直接的状态读取）
   *   ⇒ 传进去的值永不更新 ⇒ "点击后功能生效但按钮不切换"。
   *   这与主题页 `modeSel` 是**同一个坑**，两处一起修。
   * ⇒ 下标提升成 `@State`：`onChipClicked()` / `aboutToAppear()` 里显式同步。
   */
  @State chipSel: number = 0
  /**
   * 排序变更信号（透传给 `BookContent`）。
   *
   * ⚠️ 2026-10-19：排序区块最终放在**分组管理面板**里（`groupTypePanel.SortSection`），
   * 因为需求原话是「在**隐藏分组下面**新建一个区域」——隐藏分组只存在于那个面板中。
   * 本组件保留这个 `@Link` 只为把同一份状态透传给 `BookContent`（书架列表），
   * 真正递增发生在 `groupTypePanel.selectSort()/resetSort()`（写 AppStorage）。
   */
  @StorageLink('SHELF_SORT_TICK') sortTick: number = 0
  /**
   * 内容区左右滑动请求切档（2026-10-21 新增）。
   *
   * `BookBodyContent` 在书籍区域上挂了 `PanGesture`，松手时把「+1 / -1」写进本键；
   * 本组件 `@Watch` 收到后按当前下标偏移一档。
   *
   * ⚠️ 为什么用 AppStorage 而不是回调：手势在 `BookBodyContent`（孙子层），
   *   而选中态由本组件持有，中间还隔着 `@BuilderParam` 链路 ⇒ 走公共通道最可靠
   *   （与 `SHELF_RECENT_CHIP` / `SHELF_SORT_TICK` 同一套做法）。
   */
  @StorageLink('SHELF_CHIP_STEP') @Watch('onChipStep') chipStep: number = 0
  /**
   * 「跳到指定 chip」请求（2026-10-21 新增）。
   *
   * 用途：分组页的「返回分组列表」悬浮按钮（`BookContentRefresh`）需要**直接跳到**
   * 「分组」chip（下标 2），而不是相对 ±1 偏移 ⇒ 单独一条通道。
   * 与 `chipStep` 同样用「处理完复位成 -1」保证可重复触发（`@Watch` 只在值变化时跑）。
   */
  @StorageLink('SHELF_CHIP_GOTO') @Watch('onChipGoto') chipGoto: number = -1
  /**
   * 顶栏三段按钮排列（2026-10-21 新增）。
   *
   * 设置页「首页三段按钮排序」写这个键（`ChipOrderSetting.applyOrder`），
   * 本组件 `@Watch` 收到后重算显示下标 —— 因为**排列变了，同一语义项的位置也变了**
   * （例如「分组」从第 3 格跑到第 1 格，`chipSel` 必须跟着改，否则高亮会跳错格）。
   */
  @StorageLink('SHELF_CHIP_ORDER') @Watch('onChipOrderChanged') chipOrderKey: string = '0,1,2'
  @State @Watch('changeRefresh') shelfGroupsTick: number = 0
  /**
   * 2026-11-03（双轨收口）：由 `GroupEvents` 事件驱动刷新（替代 AppStorage 计数器 + @StorageLink）。
   * 语义不变：意图命中就把 tick 加一 ⇒ 上面的 `@Watch` 回调照旧触发重查。
   */
  private shelfListener: GroupChangedListener = (p: GroupChangedPayload): void => {
    if (p.refreshGroups) { this.shelfGroupsTick++ }
  }
  /**
   * 分组管理弹窗控制器。
   * ⚠️ **每次展开都新建**（`openGroupPanel()` 里 `new CustomDialogController`）：
   *   SDK `custom_dialog_controller.d.ts:756` NOTE 原文「Custom dialog box parameters
   *   **do not support dynamic updates**」⇒ 要传"当前大类 index / 当前分组列表 / 当前位置"
   *   就只能新建（同 `ReaderPage3.openCatalogDialog()`）。
   *   新建的代价是不能用 `$xxx`（`@Link` 语法在方法里会 `ReferenceError`），
   *   所以参数一律走普通 `@Prop` 的"打开瞬间快照" —— 这正好是本面板需要的语义。
   */
  // 2026-11-04（P4b 批 C-3）：原 groupPanelDialog 字段已删 —— 宿主化后打开时 new、关闭走 closeCurrent()
  /**
   * **定向**切某个系统 chip（2026-11-05 定稿）：只给"明确要动 chip"的调用方用
   * （目前唯一调用方 = `IndexShelf` 的返回手势：根分组 →「全部」）。
   *
   * ⚠️ 为什么不做成 `@Watch(bookTypeNumber)` 全局同步（试过，已废弃）：
   *   chip 的选中态是本组件 @State，而 `bookTypeNumber` 会被很多路径改（进分组、
   *   点书、刷新…）。全局同步 = 每次改都动 chip ⇒ 进文件夹时自定义 id 不在 chip 序列里，
   *   下标换算落错 ⇒ 用户看到"标签乱跳"。
   *   ⇒ 只有显式调用本方法时才动 chip，其它路径一概不碰。
   *
   * @returns true = 已找到该 chip 并完成切（内容 + 高亮一起变）
   */
  selectSystemChipByName(name: string): boolean {
    const hit = this.groupList.find((g: BookGroups): boolean =>
      g.isSystem && (g.groupName ?? '') === name)
    if (hit === undefined || hit.groupId === undefined) {
      return false
    }
    this.onRecentChip = false
    this.GROUP = name === '分组' ? '分组' : '标签'
    this.bookTypeNumber = hit.groupId
    this.chipHighlightId = hit.groupId
    this.chipSel = this.chipSelectedIndex()
    AppStorage.setOrCreate<string>('SHELF_CURRENT_GROUP_NAME', name)
    ShelfPrefs.setCurrentChipId(hit.groupId)
    return true
  }

  /**
   * 域切换 ⇒ chip 选中态收敛。
   * 进域：单项控件下标 0；出域：按恢复后的 bookTypeNumber/onRecentChip 反查。
   * （IndexShelf 的 @Watch 会先把 bookTypeNumber 恢复成进入前的值，本回调随后执行。）
   */
  /**
   * `bookTypeNumber` 被外部改（返回手势 / IndexShelf 的隐私域视图归一化）⇒
   * 回写 chip 三件套。
   *
   * 2026-11-10 真机验收修（退出隐私后内容回分组、chip 却亮「全部」）：
   * 进/出域时 `privacyModeOn` 与 `bookTypeNumber` 的 @Watch 到达顺序不保证。
   * 旧写法在 `onBookTypeNumberChanged` 里遇到 privacyModeOn 仍为 true 就直接 return，
   * `chipHighlightId` 停在上一次的值（2=全部）⇒ 随后 `onPrivacyChanged` 只重算下标、
   * 不重算高亮基准 ⇒ 反查成「全部」。
   * 现在两个回调都调用同一个 sync：先按当前视图重算 `chipHighlightId`，再算下标。
   */
  private syncChipWithView(): void {
    if (this.privacyModeOn) {
      this.chipSel = 0;
      return;
    }
    if (this.onRecentChip) {
      this.chipHighlightId = RECENT_CHIP_ID;
    } else {
      const mapped: BookGroups | undefined = this.systemChipById(this.bookTypeNumber);
      if (mapped !== undefined && mapped.groupId !== undefined) {
        this.chipHighlightId = mapped.groupId;
      } else {
        // 2026-11-10：自定义分组 / 未分组 / 本地 / 书单内部导航 —— bookTypeNumber 不在
        // chip 序列里，旧写法直接把高亮基准设成它，chipSelectedIndex 反查失败后兜底落到
        // 「最近」（真机表现：分组里进任意分组，顶部 chip 跳到最近）。
        // 这正是 2026-11-05 selectSystemChipByName 注释警告过的坑（"进文件夹时自定义 id
        // 不在 chip 序列里，下标换算落错 ⇒ 标签乱跳"，当时为此废弃了全局同步）。
        // ⇒ 高亮停在「分组」（分组子树内导航不动 chip）。
        const groupChip: BookGroups | undefined = this.systemChipByName(CHIP_NAMES[2]);
        if (groupChip !== undefined && groupChip.groupId !== undefined) {
          this.chipHighlightId = groupChip.groupId;
        }
        // groupList 未就绪 ⇒ 保持原值，下一次回调会再算
      }
    }
    this.chipSel = this.chipSelectedIndex();
  }

  /** chip 行里语义 1=全部 / 2=分组 的系统档位（按 isSystem+名字识别） */
  private systemChipByName(name: string): BookGroups | undefined {
    return this.groupList.find((g: BookGroups): boolean =>
      g.isSystem && g.groupName === name)
  }

  /** bookTypeNumber 是否对应 chip 行真实档位（全部/分组；最近走哨兵不在这查） */
  private systemChipById(id: number): BookGroups | undefined {
    return this.groupList.find((g: BookGroups): boolean =>
      g.isSystem && (g.groupName === CHIP_NAMES[1] || g.groupName === CHIP_NAMES[2])
      && g.groupId === id)
  }

  onBookTypeNumberChanged(): void {
    this.syncChipWithView();
  }

  onPrivacyChanged(): void {
    this.syncChipWithView();
  }

  aboutToAppear(): void {
    GroupEvents.subscribe(this.shelfListener)
    // 2026-11-05：注册 chip 端口（唯一调用方 = IndexShelf 返回手势「根分组 → 全部」）
    ShelfChipRouter.register((name: string): boolean => this.selectSystemChipByName(name))
    // 高亮基准初始化（2026-10-19 二修）：与 `IndexShelf.aboutToAppear` 恢复出的状态对齐
    //   · 停在「最近」 ⇒ 哨兵；否则用当前分组 id。
    //   为什么不用 `onRecentChip` 直接推导 highlightId：它只是个布尔，推不出"停在哪个分组"；
    //   而 `bookTypeNumber` 在「最近」态下**保持上次的值不变**（我们不再写 2），
    //   所以这里只能按 `onRecentChip` 二选一。
    this.chipHighlightId = this.onRecentChip ? RECENT_CHIP_ID : this.bookTypeNumber
    // 分段控件下标同步（2026-10-20）：必须是 @State，见 chipSel 的注释
    this.chipSel = this.chipSelectedIndex()
    this.getGroupList()
  }
  changeRefresh(){
    this.getGroupList()
  }
  getGroupList(){
    BookGroupsDao.search({
      type:this.currentIndex
    }).then((val)=>{
      this.groupList = this.sortSystemChips(val)
      // 分组列表到位后重算一次下标（「全部」「分组」的 groupId 要靠 groupList 才能反查）
      this.chipSel = this.chipSelectedIndex()
      // 上报当前分组名（「返回分组列表」悬浮按钮显示用，2026-10-21）
      AppStorage.setOrCreate<string>('SHELF_CURRENT_GROUP_NAME', this.currentGroupName())
    })
  }

  /**
   * 五个系统基础单元（2026-10-01 用户定义，**位置锁定**，顺序恒为）：
   *   全部 → 本地 → 书单 → 分组 → 未分组
   * 用户自建分组/书单按原相对顺序排在后面。
   * ⚠️ 实现必须是"按 isSystem+名字识别后**重建整个数组**"：上一版在 filter 出的子集里
   * `rest.indexOf(all)`（all 已被滤掉 ⇒ -1 ⇒ splice 位置错乱 + 全部丢失）——真机 18:2x
   * 复现"全部没了、书单改名后才出现全部"（改名后名字不再等于'书单'、works 找不到 ⇒ 走了
   * 原序分支）。这版对缺名系统行做兜底（找到几个排几个），customs 永远不会吞掉系统行。
   *
   * ══ 2026-10-20「终极简化」：本行**只留三个系统 chip，且不再显示自定义分组** ══
   * 用户原话：
   *   · 「所有的自定义分组创建后都不会在未分组后面进行显示了，只展示在分组里面」
   *   · 「其实未分组也可以删除，因为在分组中有未分组的置顶目录」
   * ⇒ 顶栏固定为：**最近 / 全部 / 分组**（「最近」由调用方单独渲染，见 build()）。
   *   · 「未分组」——删除（它的内容在「分组」页里有置顶目录）；
   *   · 「书单」「本地」——2026-10-19 已屏蔽，本次维持；
   *   · **自定义分组一律不进本行**（只在「分组」页的分组卡片列表里出现）。
   *
   * 恢复方法：把 `TOP_CHIP_NAMES` 加回 '未分组' 即可；要恢复自定义分组在顶栏，
   * 把下面 `customs` 那段重新 push 进 `result`（原实现见 git 历史）。
   */
  private sortSystemChips(list: BookGroups[]): BookGroups[] {
    // 2026-11-03（P10/L3）：「书单」已从单位名清单移除 —— 它的数据行在本工程从未创建
    //   （真机 DB ook_groups 只有 全部/分组/未分组/本地 四条 isSystem 行），书单功能本体也已删除。
    const order: string[] = ['全部', '分组', '未分组']
    const systems: BookGroups[] = []
    for (const name of order) {
      // 2026-11-03（P10/L3）：「书单」分支已删除 —— 本工程从未创建过 `书单` 这行 isSystem 数据
      //   （真机 DB `book_groups` 只有 全部/分组/未分组/本地 四条），书单功能本体也已在
      //   2026-10-25 整体移除（`worksListsDao` / `works_lists` 表 / `WorksBookLists` 组件）。
      // ── 2026-10-19 需求第 4 条：「本地」入口屏蔽 ──────────────────────────
      // 用户原话：「以前我们是有书源功能的，现在只有本地，所以这个功能意义就不大了，
      //   我们可以直接把入口屏蔽掉也行。筛选能力作为保留完全可以。」
      // ── 2026-10-20：删除「未分组」chip ─────────────────────────────────────
      // 用户原话：「其实未分组也可以删除，因为在分组中有未分组的置顶目录」。
      // ⇒ 只删**顶栏入口**；`bookGroup = 3`（未分组）的筛选口径与
      //   `BookFolder` 里那张置顶的「未分组」卡片**都不动**，随时可恢复。
      if (name === '未分组') {
        continue
      }
      const hit = list.find((g: BookGroups) => g.isSystem && g.groupName === name)
      if (hit !== undefined) {
        systems.push(hit)
      }
    }
    // ── 2026-10-20：自定义分组**不再拼进顶栏** ─────────────────────────────────
    // 用户原话：「所有的自定义分组创建后都不会在未分组后面进行显示了，只展示在分组里面」。
    // ⇒ 这里只返回 systems（最近 / 全部 / 分组），customs 一律丢弃。
    //   （`customs` 的过滤逻辑仍保留在上面注释里作参考，实际不再参与结果。）
    return systems
  }

  /** 五个系统基础单元识别（锁定改名/删除/长按编辑，见各入口守卫） */
  private isLockedUnit(item: BookGroups): boolean {
    return item.isSystem && ['全部', '分组', '未分组'].includes(item.groupName ?? '')
  }

  // 2026-11-04（P4b 批 C-5）：`openGroupPanel` / `closeGroupPanel` 已删除 —— 全仓零调用方
  //   （三横入口在 `IndexShelf.openSortPanel`，本组件的面板路径 2026-10-20 起就不再被调用。）

  /**
   * 顶栏 chip 的文字色（2026-10-20 二修）。
   *
   * 为什么不用 `$r('sys.color.font_primary')`：那是系统蓝黑色，
   * `SegmentButton` 的默认值就是它 —— 真机上表现为"黑字 + 蓝色选中块"，
   * 与我们的主题渐变完全不搭（用户截图反馈"效果很差"的直接原因之一）。
   * ⇒ 选中态用**主题主色**（与改造前 `BookType` 的选中态一致），
   *   未选中态用次级黑/白（保证在橙底上可读）。
   */
  private chipFontColor(selected: boolean): ResourceColor {
    if (selected) {
      return this.theme.mainColor
    }
    return NightMode.isDarkSurface()
      ? 'rgba(248, 249, 250, 0.72)'
      : 'rgba(0, 0, 0, 0.62)'
  }

  /**
   * 内容区滑动请求切档（2026-10-21）。
   *
   * `chipStep` 是「+1 / -1」的**请求值**（不是累计计数）——
   * `BookBodyContent` 每次滑动都写同一个 ±1，所以这里用 `@Watch` 触发即可。
   * ⚠️ 不能把 `chipStep` 当计数器自增：`@Watch` 只在**值变化**时触发，
   *   连续两次左滑都是 +1 ⇒ 第二次不会触发。修法：每次处理完把值**复位成 0**，
   *   这样下一次 ±1 又构成"值变化"。
   */
  onChipStep(): void {
    const step: number = this.chipStep
    if (step === 0) {
      return
    }
    // 先复位，保证下一次同样方向的滑动也能触发（见上面注释）
    this.chipStep = 0
    const next: number = this.chipSel + step
    const max: number = this.chipLabels().length - 1
    if (next < 0 || next > max) {
      return
    }
    this.onChipClicked(next)
  }

  /**
   * 排列变化时的处理（2026-10-21 新增）。
   *
   * 只做一件事：**重算显示下标**。
   * 因为 `chipSel` 是"选中项在 `SegmentButton` 里的位置"，
   * 而位置由排列决定 ⇒ 排列一改，同一个选中项就换了位置。
   * 不重算的话，用户改完排序回到书架会看到"高亮跳到了别的格子上"。
   */
  onChipOrderChanged(): void {
    this.chipSel = this.chipSelectedIndex()
  }

  /**
   * 处理「跳到指定 chip」请求（2026-10-21）。
   * 与 `onChipStep` 同一套复位策略：处理完置回 -1，下一次写同样的值也能触发。
   *
   * ⚠️ 2026-10-21：**入参改语义** —— `BookContentRefresh` 的「返回分组列表」按钮
   *   传的是**语义下标** 2（=分组），不是显示位置。因为用户可在设置页任意排列，
   *   「分组」可能在任意一格 ⇒ 必须先换算成显示下标再走 `onChipClicked`。
   */
  onChipGoto(): void {
    const semantic: number = this.chipGoto
    if (semantic < 0) {
      return
    }
    this.chipGoto = -1
    if (semantic > 2) {
      return
    }
    this.onChipClicked(this.chipDisplayIndexOf(semantic))
  }
  /**
   * 当前所在**真实分组**的名字（2026-10-21 新增，同日二修）。
   *
   * 供「返回分组列表」悬浮按钮显示"我在哪个分组"（如 `< 开心  返回分组列表`）。
   *
   * ── 二修：必须排除系统单元 ────────────────────────────────────────────────
   * 用户反馈：「在全部里面，也有这个显示，这不需要，只在进入分组列表下面的**子分组**中
   *   才有显示，而且显示的文字，< 后面应该是打开的子分组名称，比如 `< 开心 返回分组列表`。」
   * 根因：`groupList` 里同时含系统单元（全部/分组）和真实分组（未分组/开心/快乐…），
   *   旧实现只按 groupId 反查 ⇒ 停在「全部」时也能查到名字「全部」⇒ 按钮误显示。
   * ⇒ 现在**额外排除系统单元**（`isSystem === true`）：只有用户自建的子分组才返回名字。
   *   这样「全部」「分组」都不显示按钮，「未分组」「开心」「快乐」才显示。
   *
   * ⚠️ 「未分组」在库里是 `isSystem = true`（见 `BookGroupsDao.initGroupData`），
   *   但它**确实是"装书的子分组"**（分组页里那张置顶卡片），用户点进去也该能返回
   *   ⇒ 单独放行它（白名单 `ALLOW_SYSTEM_AS_SUBGROUP`）。
   */
  private currentGroupName(): string {
    if (this.onRecentChip || this.chipHighlightId === RECENT_CHIP_ID) {
      return ''
    }
    const hit = this.groupList.find((g: BookGroups) => g.groupId === this.chipHighlightId)
    if (hit === undefined) {
      return ''
    }
    const name: string = hit.groupName ?? ''
    // 系统单元里只有「未分组」算"可进入的子分组"（分组页里有它的置顶卡片）
    if (hit.isSystem && name !== '未分组') {
      return ''
    }
    return name
  }


  // ══════════════════════════════════════════════════════════════════════════
  // SegmentButton 的「文案 / 选中下标 / 点击」三件套（2026-10-20 新增）
  // ══════════════════════════════════════════════════════════════════════════

  /**
   * 顶栏三个 chip 的文案，**按用户配置的排列返回**（2026-10-21 新增）。
   *
   * 用户原话：「首页三段按钮排序…调整三个按钮的排序…六种组合…
   *   并且用户应用后，这个开关下面会显示当前的排列。」
   *
   * ── 关键：语义下标 ≠ 显示下标 ──────────────────────────────────────────────
   * · **语义下标**（`CHIP_NAMES` 的索引）：0=最近 / 1=全部 / 2=分组 —— 恒定不变，
   *   `onChipClicked()`、`chipSelectedIndex()` 全部按它工作。
   * · **显示下标**：用户在设置页排出来的顺序，只影响渲染位置。
   * ⇒ 本方法把语义顺序按 `ShelfPrefs.getChipOrder()` 重排后返回；
   *   点击时再用 `chipSemanticIndexAt(显示下标)` 反查回语义下标。
   *
   * ⚠️ 只含**系统单元**：用户已定「所有的自定义分组创建后都不会在未分组后面进行显示了，
   *   只展示在分组里面」⇒ 自定义分组不参与本数组。
   */
  private chipLabels(): string[] {
    // ── 隐私域（2026-11-09 P2/P3，设计 §4）────────────────────────────────
    // 隐私模式下整条 chip 变单项：显示隐私标题（用户可自定义）。数据口径由查询域参数切换。
    // 2026-11-10：改读 `this.privacyTitle`（@StorageProp 订阅）——旧实现调
    // `PrivacyLock.title()` 方法，框架不追踪，改名后要等其它状态变化才刷新。
    if (this.privacyModeOn) {
      return [this.privacyTitle];
    }
    const order: number[] = ShelfPrefs.getChipOrder()
    const out: string[] = []
    for (const semantic of order) {
      out.push(CHIP_NAMES[semantic])
    }
    return out
  }

  /**
   * 显示下标 → 语义下标（2026-10-21 新增）。
   *
   * `SegmentButton` 回传的是**显示位置**；而所有业务逻辑都按语义下标工作
   * （0=最近 / 1=全部 / 2=分组）⇒ 必须在这里换算。
   * 例：用户排成「分组·最近·全部」，则点第 0 格 → 语义 2（分组）。
   */
  private chipSemanticIndexAt(displayIndex: number): number {
    const order: number[] = ShelfPrefs.getChipOrder()
    if (displayIndex < 0 || displayIndex >= order.length) {
      return -1
    }
    return order[displayIndex]
  }

  /**
   * 语义下标 → 显示下标（2026-10-21 新增）。
   * 用于把"当前选中哪一格"换算成 `SegmentButton` 认的显示位置。
   */
  private chipDisplayIndexOf(semanticIndex: number): number {
    const order: number[] = ShelfPrefs.getChipOrder()
    const i: number = order.indexOf(semanticIndex)
    return i >= 0 ? i : 0
  }

  /**
   * 当前选中项在 `SegmentButton` 里的**显示下标**（2026-10-21 改写）。
   *
   * 映射规则：
   *   · `onRecentChip === true` 或 `chipHighlightId === RECENT_CHIP_ID` ⇒ 语义 0（最近）
   *   · 否则按 groupList 里「全部」「分组」的 groupId 匹配 ⇒ 语义 1 / 2
   *   · 都对不上（例如停在某个自定义分组）⇒ 兜底语义 0
   * 得到**语义下标**后再用 `chipDisplayIndexOf()` 换算成显示位置
   * （因为用户可在设置页任意排列，语义 ≠ 显示）。
   */
  private chipSelectedIndex(): number {
    // 隐私域只有一项（域标题），下标恒 0；不要用正常域的语义下标（旧实现会停在 1/2，
    // 单段控件拿不到合法下标 ⇒ 无选中胶囊）。
    if (this.privacyModeOn) {
      return 0;
    }
    if (this.onRecentChip || this.chipHighlightId === RECENT_CHIP_ID) {
      return this.chipDisplayIndexOf(0)
    }
    // 语义 1 = 全部 / 语义 2 = 分组
    for (let semantic = 1; semantic <= 2; semantic++) {
      const name: string = CHIP_NAMES[semantic]
      const hit = this.groupList.find((g: BookGroups) =>
        g.isSystem && g.groupName === name)
      if (hit !== undefined && hit.groupId === this.chipHighlightId) {
        return this.chipDisplayIndexOf(semantic)
      }
    }
    return this.chipDisplayIndexOf(0)
  }

  /**
   * 点了第 `index` 个 chip（`index` 是**显示位置**，2026-10-21 起可变）。
   *
   * ⚠️ 关键：入参是 `SegmentButton` 的显示下标，必须先换算成**语义下标**
   *   （0=最近 / 1=全部 / 2=分组）再分发，否则用户一改排列就点错功能。
   *
   * 语义与改造前**逐条对齐**：
   *   0 最近 ⇒ `onRecentChip = true` + 高亮基准置哨兵 + 持久化 undefined
   *   1 全部 ⇒ 退出最近 + `bookTypeNumber = 全部.groupId` + 持久化
   *   2 分组 ⇒ 退出最近 + `GROUP='分组'` + `bookTypeNumber = 分组.groupId` + 持久化
   */
  private onChipClicked(displayIndex: number): void {
    // 隐私域的单段 chip 是域标题，不是导航控件；旧实现会把它映射成语义 chip
    // （通常是「最近」），静默改变当前视图。
    if (this.privacyModeOn) {
      return;
    }
    const semantic: number = this.chipSemanticIndexAt(displayIndex)
    if (semantic < 0) {
      return
    }
    if (semantic === 0) {
      // 2026-10-20：`chipSel` 必须**无条件**更新 —— 早先这里 `if (this.onRecentChip) return`
      // 会跳过赋值，导致"已经是最近时再点最近"不刷新（虽无视觉变化，但保持状态一致）
      this.onRecentChip = true
      this.chipHighlightId = RECENT_CHIP_ID
      this.chipSel = this.chipDisplayIndexOf(0)
      // ★ 2026-10-21：清空分组名 —— 「最近」不是子分组，不应显示「返回分组列表」按钮
      AppStorage.setOrCreate<string>('SHELF_CURRENT_GROUP_NAME', '')
      ShelfPrefs.setCurrentChipId(undefined)
      return
    }
    // 真实系统单元（全部 / 分组）
    const name: string = CHIP_NAMES[semantic]
    const hit = this.groupList.find((g: BookGroups) => g.isSystem && g.groupName === name)
    if (hit === undefined || hit.groupId === undefined) {
      return
    }
    this.onRecentChip = false
    // 2026-11-03（Ⅱ-5）：`GROUP` 是**运行期哨兵**（只在 `IndexShelf:172` 比一次，不持久化）。
    // 用户要求"以后统一叫分组"，故哨兵值由旧称改为 `'分组'`；
    // 语义仍等价「分组视图 / 标签视图」，非"文件系统目录"。
    this.GROUP = (name === '分组') ? '分组' : '标签'
    this.bookTypeNumber = hit.groupId
    this.chipHighlightId = hit.groupId
    // ★ 2026-10-20：同步分段控件下标（缺这句 = "功能生效但按钮不动"）
    // ★ 2026-10-21：用 `chipDisplayIndexOf` 换算成**显示位置**
    this.chipSel = this.chipDisplayIndexOf(semantic)
    // 上报当前分组名（2026-10-21：供「返回分组列表」按钮显示）
    AppStorage.setOrCreate<string>('SHELF_CURRENT_GROUP_NAME', this.currentGroupName())
    ShelfPrefs.setCurrentChipId(hit.groupId)
  }

  /**
   * 分组行尾部"三横"图标颜色。
   *
   * ⚠️ 2026-10-22：本方法**当前没有任何调用点**（三横按钮已搬到 `IndexShelf` 右侧动作区，
   *   见 `IndexShelf.ShelfTopActions()`），属遗留死代码，保留只为"想恢复时不用重写"。
   *
   * ⚠️ 它与 `IndexShelf.trailingIconColor()` **已不再同款**：那一处 2026-10-22 按用户要求
   *   改成了**中性色**（`ShelfColors.icon()`，日间黑/夜间白），因为"跟随主题色"在玻璃胶囊上
   *   实测只有 1.30~1.54:1（远低于图标门槛 3:1，用户反馈"顺色、看不清"）。
   *   若将来把三横搬回本组件，**请直接用 `ShelfColors.icon()`**，不要用本方法。
   */
  private groupIconColor(): string {
    return NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.88)' : this.theme.mainColor
  }

  aboutToDisappear(): void {
    GroupEvents.unsubscribe(this.shelfListener)
    // 2026-11-05：注销 chip 端口（闭包持有本组件，不清会留下已销毁组件）
    ShelfChipRouter.unregister()
  }

  build() {
    // ── 2026-09-23 结构简化（用户：「点击展开分组管理…首先这个模块没有沉浸光感材质，
    //    也就是 CustomDialog，其次没有展开动画」）────────────────────────────────
    // 原来这里是 `if (this.groupCoverShow) { Stack{ 面板 + 手画 Rect 遮罩 } } else { 本行 }`：
    //   · 遮罩是手画的 `Rect().fill('rgba(0, 0, 0, 0.45)')`，材质一点没有（面板根节点写死白底）；
    //   · 展开是纯 `if`，**没有任何 `.transition()`** ⇒ 硬切。
    // ⇒ 现在展开的面板搬进 `@CustomDialog`（`GroupManageDialog`），三样一块到位：
    //   真材质（弹窗 options 的 `systemMaterial`）+ 默认遮罩（`0x33000000`）+ 弹簧展开动画。
    //   本行**始终渲染**（不再被面板顶掉），`groupCoverShow` 退化为"面板是否打开"的镜像标志。
    Flex(
      {
        alignItems: ItemAlign.Center,
        justifyContent: FlexAlign.SpaceBetween
      }
    ) {
      // ══ 2026-10-20：chip 行整体换成官方 **SegmentButton（胶囊类）** ══════════
      // 用户原话：「顶部这三个，最近，全部，分组，可不可以换个组件？…我发现了一个组件，
      //   很好…这个也是沉浸光感的，和我们的dock很像，你去找找呗，官方应该有实例。」
      // ⇒ 组件 = `SegmentButton`（封装在 `componets/common/GlassSegment.ets`），
      //   材质 = `ImmersiveMaterialUtil.segmentMaterial()`（真沉浸光感）。
      //
      // ── 为什么不再用 ForEach + BookType ──────────────────────────────────────
      // `SegmentButton` 自己管"选中项胶囊 + 跟手拖拽动效 + 等分宽度"，比我们手画的
      // `BookType`（每个 chip 各自 `.backgroundColor`）更接近系统观感，且支持光感。
      // ⚠️ 代价：**不支持横向滚动、宽度等分**（官方：「不支持通用属性…根据按钮个数
      //   平均分配每个按钮宽度」）。当前只有 3 项（最近/全部/分组），用户已确认可接受。
      //
      // ── 选中态怎么映射（关键）───────────────────────────────────────────────
      // 旧实现用 `chipHighlightId`（哨兵 -9999 = 最近 / 真实 groupId）判亮。
      // `SegmentButton` 只认**下标**，所以这里换算：
      //   · `chipItems` 的顺序 = [最近, 全部, 分组]（系统单元，自定义分组已不进顶栏）；
      //   · `chipSelectedIndex()` 把 `chipHighlightId` 反查成下标。
      GlassSegment({
        labels: this.chipLabels(),
        // ★ 2026-10-20：传 **@State 变量** `chipSel`，不再传方法调用 `this.chipSelectedIndex()`
        //   （方法返回值框架追踪不到 ⇒ 按钮永远停在初值，与主题页 `modeSel` 同一个坑）
        selected: this.chipSel,
        // 文字色必须显式给主题色：`SegmentButton` 默认用 `sys.color.font_primary`（系统蓝黑），
        // 压在主题渐变彩带上既不像截图也压不住底色（2026-10-20 二修，见 GlassSegment 头注释）。
        fontColor: this.chipFontColor(false),
        selectedFontColor: this.chipFontColor(true),
        onChange: (index: number): void => {
          this.onChipClicked(index)
        }
      })
      .layoutWeight(1)
      // ★ 2026-10-21：**去掉左右内边距**（原来是 `left:15, right:8`）。
      //   用户反馈：「三段开关距离左屏幕远，但是三图标又距离右屏幕近…建议整体往左一点，
      //   两边距离一样」。
      //   根因：外层 `BookBodyContent` 已有 `.padding({left:15, right:15})`，
      //   这里再叠加 `left:15` ⇒ 左侧实际间距 **30vp**，而右侧只有外层 15vp ⇒ 明显不对称。
      //   ⇒ 本层不再加任何水平内边距，左右都只由外层 15vp 决定 ⇒ 两边严格相等。
      //   （`right:8` 那个"给三横图标让位"的旧用意已不存在：三横已搬到外层右侧动作区。）
      // ══ 高度上报（保留）══════════════════════════════════════════════════════
      // 旧实现把这一串挂在"胶囊 Column"上，换成 `SegmentButton` 后材质由组件自己管，
      // 但**实测高度上报必须保留** —— `BookContentRefresh` 靠 `shelfGroupRowH` 给列表让位，
      // 删了会导致第一行书被顶栏压住（2026-09-23 真机踩过）。
      .onAreaChange((_o: Area, n: Area) => {
        AppStorage.setOrCreate('shelfGroupRowH', Number(n.height))
      })
    }
  }
}
