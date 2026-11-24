import bookListManage from './bookManage/bookListManage';
import { BooksMutation } from '../../../../common/books/BooksMutation'
import { CountLabel } from '../../../../common/shelf/CountLabel'
import ImmersiveMaterialUtil from '../../../../common/utils/ImmersiveMaterialUtil'
import { GroupTree } from '../../../../common/group/GroupTree'
import { GroupStore } from '../../../../common/group/GroupStore'
import { GroupEvents, GroupChangedListener, GroupChangedPayload } from '../../../../common/group/GroupEvents'
// 2026-11-02 第 24 轮：批量隐藏改走唯一写入口（那条路才会发 GroupEvents）
import { GroupMutation } from '../../../../common/group/GroupMutation'
import { DialogHost } from '../../../../common/dialog/DialogHost'
import { gKey, bKey, USE_SEPARATED_KEYS, isGroupKey, idOfKey } from '../../../../common/manage/SelectionKeys'
import { Haptics } from '../../../../common/utils/Haptics';
import { ShelfCollection } from '../../../../common/shelf/ShelfCollection'
import {showMessage} from '../../../../componets/common/promptShow'
import confirmDialogExample from '../../../../componets/common/confirmDialog';
import BookFolderManages from './bookManage/BookFolderManages';
import hideDialogExample from '../../../../componets/common/hideDialog';
import booksDao from '../../../../database/dao/BooksDao';
import { Books } from '../../../../database/entities/Books';
import { buttonList } from '../../../../componets/dataList/buttonList';
import booksUtil from '../../../../common/utils/booksUtils';
import BookSelectGroupDialog from '../components/dialog/BookSelectGroupDialog';
import BookGroupsDao from '../../../../database/dao/BookGroupsDao';
import { BookGroups } from '../../../../database/entities/BookGroups';
import bookGroupUtil from '../../../../common/utils/bookGroupUtils';
import { PrivacyStore } from '../../../../common/privacy/PrivacyStore';
import Header from '../../../../componets/common/Header';
// ── 2026-10-25：书单功能整体删除（用户口径「书单功能早就没了，能删就删了吧」）──────
//   随之移除的四个 import：
//     `AddToBookListDialog`（加入书单弹窗）、`WorksBookLists`（书单卡片列表）、
//     `worksListsDao`、`WorksLists` 实体、`worksListsUtils`。
//   ⇒ 管理页从此只有两路：分组（`bookTypeNumber === 1`）与书籍（其余）。
import { ThemeItem } from '../../../../common/model/Theme';
import { ThemeStorageKey } from '../../../../common/constants/Theme';
import AppRouter, { BookManageRouteParam } from '../../../../common/router/AppRouter';
import { NightMode, ShelfColors } from '../../../../common/utils/NightMode';
// ── 分享/碰一碰（2026-09-30 回填；2026-10-25 收口到 BookShareBridge）──────────
// 官方取证见 `common/share/BookShareBridge.ets` 文件头（docId + SDK 行号）。
// ⚠️ 本页**不再自己调 harmonyShare.on/off**：注册/注销统一由 bridge 持有，
//    否则「本页 + 长按弹窗」两处注册会撞上官方未文档化的同窗口双注册行为。
import { systemShare } from '@kit.ShareKit';
import { common } from '@kit.AbilityKit';
import {
  BookShareBridge,
  buildSelection,
  ShareSelection
} from '../../../../common/share/BookShareBridge';
import ShareGuideTip from '../../../../common/share/ShareGuideTip';
import { FileHandler } from '../../../../common/utils/FileHandler';
import UiMotion, { runJellyClick } from '../../../../common/utils/UiMotion';
// ── 底部操作栏迁 HDS 悬浮页签（2026-10-12 用户要求「直接改，改成HDS」）────────────
// 材质 `systemMaterialEffect` 是 HDS 组件专属（SDK `@hms.hds.hdsBaseComponent.d.ets:5380`
// 的 `HdsTabsFloatingStyle`），普通组件的 `CommonMethod` 上没有对应字段
// （`…\ets\component\common.d.ts` 只有 `backgroundBlurStyle` / `backgroundEffect`）。
// ⇒ 要与书架 dock 完全同款，必须用同一个 HdsTabs 悬浮栏实现。
import {
  HdsTabs,
  HdsTabsAttribute,
  HdsTabsController,
  HdsTabsFloatingStyle,
  hdsMaterial
} from '@kit.UIDesignKit';
// 2026-10-23 向下兼容鸿蒙6（API 20）：HDS 悬浮页签能力的运行时版本闸门
import HdsCompat, { HdsFloatingStyleModifier } from '../../../../common/utils/HdsCompat';
// 手势划选（2026-10-25）：勾选状态广播（全选 / 划选 / 刷新回填都走它）
import { bumpSelectionVersion } from './bookManage/ManageBrush'
import ThreeActionDialog from '../../../../componets/common/ThreeActionDialog';
// 设备类型分流（2026-10-25 平板/2in1 dock 适配）：`deviceType` = phone / tablet / 2in1
import { deviceInfo } from '@kit.BasicServicesKit';
// 页签栏目标宽度要按屏宽算（`manageBarWidth()`）⇒ 需要 `display`。
import { display } from '@kit.ArkUI';
import { ShelfRefresh } from '../../../../common/shelf/ShelfRefresh';

/**
 * 管理跳转页面
 *
 * 迁 Navigation 第 4 期：去掉 `@Entry` + 补 `export default`，
 * 参数由 `Index.appRoutes()` 经 `initParam` 注入（原来是 `router.getParams()`）。
 */
/** 本页在 `BookShareBridge` 里的宿主标识（碰一碰/隔空传送监听的持有权） */
const OWNER_MANAGE: string = 'BookManagePage'

@Component
export default struct BookManagePage {
  /**
   * 由 `Index.appRoutes()` 注入；未注入时用零值占位
   * （原来这里会直接崩，因为 `router.getParams()` 返回 undefined 时取属性就抛了）。
   *
   * ⚠️ 字段名**不能**叫 `initParam` —— 编译器原文告警：
   *    「Methods, properties and accessors in structures decorated by '@Component'
   *      and '@ComponentV2' cannot have name as 'initParam'.」
   * 所以新建的页面一律用 `routeParam`。
   */
  routeParam: BookManageRouteParam = { currentIndex: 0, EXHIBIT: '', bookTypeNumber: 0 }
  @State currentIndex: number = 0
  @State EXHIBIT: string = ''
  @State bookTypeNumber:number = 0
  @StorageLink('topRectHeight') topRectHeight: number = 0
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0
  @State isAddShelfShow:boolean = false
  @State topTitle:string = '置顶'
  @State bookList:Books[] = []
  @State checkLists: Record<number, boolean> = {}
  @State checkListNumber:number[] = []
  @State bookGroups:BookGroups[] = [] // 分组
  /**
   * 同类型**全部分组**（已 `fillRealBookIds`、未按层级过滤）—— 2026-11-03 用户口径：
   * 批量管理的「共N本」= **子树累计**（"选中它 = 选中这么多本"），需要后代分组参与求和。
   * 子层批量会把 `bookGroups` 过滤成"本级 + 直属子级"，孙级只能从本字段取。
   */
  @State allGroupsForCount:BookGroups[] = []
  /** 2026-11-01：是否从「最近」进入（批量管理按页初始化） */
  @State onRecentChip: boolean = false
  // 2026-10-25：`worksLists`（书单）随书单功能删除
  @State @Watch('getGroupList') shelfGroupsTick: number = 0
  /**
   * 2026-11-03（双轨收口）：由 `GroupEvents` 事件驱动刷新（替代 AppStorage 计数器 + @StorageLink）。
   * 语义不变：意图命中就把 tick 加一 ⇒ 上面的 `@Watch` 回调照旧触发重查。
   */
  private shelfListener: GroupChangedListener = (p: GroupChangedPayload): void => {
    if (p.refreshGroups) { this.shelfGroupsTick++ }
  }
  // 主题颜色
  @StorageProp(ThemeStorageKey.THEME) theme: ThemeItem = {} as ThemeItem
  /** App 级深浅色：订阅只为深浅切换时触发重绘（取色走 `ShelfColors`） */
  @StorageLink(NightMode.KEY) nightOn: boolean = false
  /**
   * 判定「置顶 / 取消置顶」按钮该显示哪个文字（用户口述规则，见 `manageTop()` 十修注释）。
   *
   * 规则：选中项**全部已置顶** ⇒ 「取消置顶」；**只要有一个未置顶**（含混合）⇒ 「置顶」。
   * （⇒ 混合选择点一下 = **全部置顶**，不是"逐个反转"。）
   *
   * ══════════════════════════════════════════════════════════════════════════
   * 2026-10-12 十修：修掉旧实现的两个计数问题
   * ══════════════════════════════════════════════════════════════════════════
   * ① **用 `filter` 当循环**：旧写法 `this.bookList.filter((item)=>{ ...计数... })`
   *    —— `filter` 的返回值被丢弃，靠回调里的副作用累加 `allTopNumber`。
   *    能跑但语义错位（`filter` 是筛选、不是遍历），后来者极易误改成
   *    `allTopNumber = this.bookList.filter(...)` 而破坏逻辑 ⇒ 改成 `for` 明确遍历。
   * ② **可能重复计数**：旧写法在内层又写了一次"匹配就 ++"，
   *    若同一 id 在数据里出现多条（列表重查/去重不严时可能），
   *    `allTopNumber` 会 > `checkListNumber.length` ⇒ `===` 判定失败
   *    ⇒ 明明全已置顶却显示「置顶」（点下去变成"再置顶一次"，用户看到"没反应"）。
   *    修法：对每个选中 id **只判断一次**，命中即 `break`（一个 id 最多 +1）。
   */
  selectIsAllTop(){
    if (this.checkListNumber.length <= 0){
      this.topTitle = '置顶'
      return
    }
    let allTopNumber = 0
    // 2026-11-10：按**键的正负号**区分分组/书（不再按当前页面猜——隐私根/子分组页
    //   分组与书籍同排可勾，旧判据 bookTypeNumber===1 会把分组当书，永远判成"未置顶"）。
    for (const keyStr of Object.keys(this.checkLists)) {
      const key: number = Number(keyStr)
      if (!this.checkLists[key]) {
        continue
      }
      const id: number = idOfKey(key)
      let hit = false
      if (isGroupKey(key)) {
        for (const item of this.allGroupsForCount) {
          if (item.isTop && item.groupId === id && !item.isSystem) {
            hit = true
            break
          }
        }
        if (!hit) {
          for (const item of this.bookGroups) {
            if (item.isTop && item.groupId === id && !item.isSystem) {
              hit = true
              break
            }
          }
        }
      } else {
        for (const item of this.bookList) {
          if (item.isTop && item.id === id) {
            hit = true
            break
          }
        }
      }
      if (hit) {
        allTopNumber++
      }
    }
    // 全部已置顶 ⇒ 取消置顶；否则（含混合）⇒ 置顶
    if (allTopNumber >= this.checkListNumber.length) {
      this.topTitle = '取消置顶'
    } else {
      this.topTitle = '置顶'
    }
  }
  //书籍
  /**
   * 重查书籍列表（`isTop DESC` 排序，见 `BooksDao.searchPage:220-234`）。
   *
   * ⚠️ 2026-10-12 十一修：同 `getWorkLists()` —— 改为可 await。
   *   `pageSize=0` ⇒ 全量（`BooksDao.searchPage` 约定）：管理页必须列出全部书籍，
   *   旧实现 (1,100) 在批量导入超过 100 本时只显示前 100 本。
   */
  async getBookList(): Promise<void> {
    // 2026-11-01 二修：书籍区只放**本分组自己的书**（用户：21 是分组，不该把它的书
    //   摊到书籍区；点分组本身就等于选中它里面的所有书）。
    //   子分组的书仍参与"选父 → 分享"的范围（由 currentSelection 的 subtree 展开负责）。
    // 2026-11-03（Ⅲ-1）：查询口径统一走 `ShelfCollection`（最近 = 全部书 + 最近降序锁死）
    const col: ShelfCollection = ShelfCollection.resolve(this.onRecentChip, this.bookTypeNumber)
    const val: Books[] = await booksDao.searchPage({
      type:this.currentIndex,
      bookGroup: col.bookGroup,
      sortKey: col.sortKey,
      sortDir: col.sortDir,
      scope: PrivacyStore.isOn() ? 'privacy' : 'normal'
    },1,0)
    this.bookList = val
  }
  //分组
  // 2026-10-06：「共N本」按 books.bookGroup 现算（book_groups.bookIds 是陈旧冗余列，
  // 真机实测自建分组恒显示"共0本"，证据见 bookGroupUtil.fillRealBookIds 注释）。
  //
  // ⚠️ 2026-10-12 十一修：本方法**本来就是 async 且 await 到底**（正确样板），
  //    本次只把调用处补上 await（旧调用处裸调 `this.getGroupList()` 同样不等待）。
  async getGroupList(): Promise<void>{
    const privacy: boolean = PrivacyStore.isOn()
    const scope = privacy ? 'privacy' : 'normal'
    const val: BookGroups[] = await BookGroupsDao.search({
      type: this.currentIndex
    })
    await bookGroupUtil.fillRealBookIds(val, this.currentIndex, scope)
    // 2026-11-03：留一份**未按层级过滤**的全量（已 fill）供"子树累计"计数用
    this.allGroupsForCount = val.slice()
    // 2026-11-01：过滤"孤儿分组" —— 父级不在结果里（已删/被隐藏）时 GroupTree 会把它
    //   当根级返回，批量管理与移动至都会凭空多出一个同名根分组（真机 212 现象）。
    {
      const known: number[] = []
      for (const g of val) {
        if (g.groupId !== undefined) {
          known.push(g.groupId)
        }
      }
      const kept: BookGroups[] = []
      for (const g of val) {
        const pid: number = g.parentId ?? 0
        if (pid !== 0 && known.indexOf(pid) < 0) {
          continue
        }
        if ((g.groupId ?? -1) === pid) {
          continue
        }
        // 2026-11-10：按**隐藏子树**取分组——父分组隐藏后，自身 show 仍为 true 的子分组
        // 也属于隐私内容；只看 g.show 会让它在正常批量管理里漏出来。
        const gid: number = g.groupId ?? -1
        const inHiddenTree: boolean = !g.show
          || (gid > 0 && GroupStore.hiddenIds().indexOf(gid) >= 0)
        if (privacy ? !inHiddenTree : inHiddenTree) {
          continue
        }
        kept.push(g)
      }
      val.length = 0
      for (const g of kept) {
        val.push(g)
      }
    }
    // 2026-11-01：根目录批量管理**只显示顶层自定义分组**（用户：根目录没必要显示子分组，
    //   要在子层处理就进去处理）。子层（>=5）仍按子树过滤；隐私根同口径。
    if (this.bookTypeNumber === 1 || (privacy && this.bookTypeNumber <= 2)) {
      const topOnly: BookGroups[] = []
      for (const g of val) {
        if ((g.parentId ?? 0) === 0) {
          topOnly.push(g)
        }
      }
      val.length = 0
      for (const g of topOnly) {
        val.push(g)
      }
    }
    // 2026-11-03（用户口径）：父层批量**只到"本级 + 直属子级"**，不穿透到孙级。
    //   为什么：本分组在这里是"全选"角色，子级是可选目标；孙级属于"子级的内部"，
    //   选中子级就等于选中它内部全部（计数用子树累计表达），再把它列出来既冗余又误导
    //   （旧实现用 `subtreeIds` ⇒ 真机上进入「1」能看到孙级 111）。
    if (this.bookTypeNumber >= 5) {
      const keepIds: number[] = [this.bookTypeNumber]
      for (const g of val) {
        if ((g.parentId ?? 0) === this.bookTypeNumber && g.groupId !== undefined) {
          keepIds.push(g.groupId)
        }
      }
      const sub: BookGroups[] = []
      for (const g of val) {
        if (g.groupId !== undefined && keepIds.indexOf(g.groupId) >= 0) {
          sub.push(g)
        }
      }
      val.length = 0
      for (const g of sub) {
        val.push(g)
      }
    }
    // 2026-11-01：按「父 → 其子 → 孙 → 下一个父」的 DFS 顺序展开（原来平铺，层级看不出来）
    const tree: GroupTree = this.treeOf(val)
    const out: BookGroups[] = []
    // 2026-11-03：父层批量里**本分组排第一**（它是"全选"行），其余按 DFS
    if (this.bookTypeNumber >= 5) {
      for (const g of val) {
        if (g.groupId === this.bookTypeNumber) {
          out.push(g)
        }
      }
    }
    const walk = (pid: number): void => {
      for (const g of tree.childrenOf(pid)) {
        if (out.indexOf(g) < 0) {
          out.push(g)
        }
        walk(g.groupId ?? -1)
      }
    }
    walk(0)
    // 兜底：父级不在本次列表里的（数据异常）追加到末尾，避免漏显示
    for (const g of val) {
      if (out.indexOf(g) < 0) {
        out.push(g)
      }
    }
    this.bookGroups = out
  }
  /**
   * 注入路由参数（迁 Navigation 第 4 期）。
   *
   * 原来这三个值是在**字段初始化器**里 `(router.getParams() as routerParams).xxx` 取的。
   * 迁后参数改由 `Index.appRoutes()` 经 `initParam` 传入，而字段初始化器执行时
   * `routeParam` 已就绪，理论上也能直接读；这里放 `aboutToAppear` 是为了与其它
   * 已迁移页面（`BookDetailPage` / `ReaderPage3`）保持**同一种注入惯例**。
   */
  aboutToAppear(): void {
    GroupEvents.subscribe(this.shelfListener)
    this.currentIndex = this.routeParam.currentIndex
    this.EXHIBIT = this.routeParam.EXHIBIT
    this.bookTypeNumber = this.routeParam.bookTypeNumber
    // 2026-11-01：入口态（最近/全部/分组/未分组）
    this.onRecentChip = this.routeParam.onRecentChip ?? false
    this.pageInit().catch((e: Error): void => { console.error('[GRP] pageInit failed: ' + e.message) })
    GroupEvents.subscribe(this.groupChangedListener)
    // ── 碰一碰 / 隔空传送（2026-10-25 收口到 BookShareBridge）──────────────────
    // 官方要求：进入可分享页面注册、离开页面（含退后台）注销。
    // 能力闸门在 bridge 内部按「设备类型 + sdkApiVersion」逐设备判定
    // （平板 knockShare 要 API23，`canIUse` 判不出来 —— 取证见 bridge 文件头证据 3/4）；
    // 不支持的设备会**静默跳过**，不影响系统分享面板这条老路径。
    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext
    BookShareBridge.get().acquire(OWNER_MANAGE, ctx).catch((e: Error): void => {
      console.error('share acquire failed: ' + e.message)
    })
  }

  aboutToDisappear(): void {
    GroupEvents.unsubscribe(this.shelfListener)
    // 离开可分享页面必须注销监听，否则会出现"在别的页面碰一碰却发出本页选中的书"
    BookShareBridge.get().release(OWNER_MANAGE)
    GroupEvents.unsubscribe(this.groupChangedListener)
  }

  /**
   * 2026-11-02 P2-3（S6）：结构变更（groupIds 为空）⇒ 选中集立即清空，禁止用旧 id 写库。
   *
   * ★ 2026-11-02 第 24 轮（D4）修补：原来只清 `checkLists / allCheck / bumpSelectionVersion()`，
   *   **没清 `checkListNumber`** —— 而底部按钮（`:1131-1134`）、`manageTop`、`openMoveGroup`
   *   读的正是 `checkListNumber`（它只由 `dataCheckList()` 从 `checkLists` 重新推导，`:1535-1544`）。
   *   后果：事件到达后到 `refreshData()` 那 500ms 之间（`manageDelete` 的 `setTimeout`），
   *   用户若点「移动至 / 置顶」，仍会拿**已删除的旧 id** 写库 —— 正是 S6 要禁止的事。
   *   ⇒ 这里补一次 `dataCheckList()`：它是**选中集的唯一收敛点**（同时把 `checkListNumber`
   *     置空、清 false 残留键、并同步分享快照 `syncShareSelection()`），不再各写各的。
   */
  private groupChangedListener = (p: GroupChangedPayload): void => {
    if (p.changedGroupIds.length === 0) {
      this.checkLists = {}
      this.allCheck = false
      bumpSelectionVersion()
      this.dataCheckList()
      console.log(`[GRP-EVENT] 结构变更 → 已清空选中集 (v=${p.version})`)
    }
  }

  // 2026-11-03（Ⅲ-1）：改 async —— 内部 getBookList 需要 await（避免先渲染空列表再跳的闪动）
  async pageInit(): Promise<void> {
    // 2026-11-01：进入页面先清空上一页的勾选状态（否则子目录会沿用父页的全选，
    //   表现为"全选一直亮着"且分享范围被放大成整个父目录）
    this.checkLists = {}
    this.allCheck = false
    // 2026-11-01：从「最近」进入 ⇒ 批量管理按"全部书"处理（最近 = 全部书 + 最近阅读排序）
    // 2026-11-03（Ⅲ-1）：归一规则收敛到 `ShelfCollection.batchEntryGroup()`
    if (this.onRecentChip) {
      this.bookTypeNumber = ShelfCollection.batchEntryGroup(true, this.bookTypeNumber)
      await this.getBookList()
      this.isMoveStatus = 0
      return
    }
    if (PrivacyStore.isOn() && this.bookTypeNumber <= 2) {
      // 2026-11-10：隐私根 = 隐藏分组树 + 全部隐私书（双数据源，与书架隐私根同构）。
      await this.getGroupList()
      await this.getBookList()
      this.isMoveStatus = 0
      return
    }
    if (this.bookTypeNumber === 1) {
      this.getGroupList()
      this.isMoveStatus = 1
    } else if (this.bookTypeNumber >= 5) {
      // 2026-11-01：自定义分组内 ⇒ 子树区块 + 该组书籍（双数据源）
      this.getGroupList()
      this.getBookList()
      this.isMoveStatus = 0
    } else {
      // 2026-10-25：书单分支（`=== 5`）随书单功能删除
      this.getBookList()
      this.isMoveStatus = 0
    }
  }

  // ── 2026-10-25：整块删除「加入书单」弹窗 ──────────────────────────────────
  // 用户口径：「书单功能早就没了，能删就删了吧」。
  // 原实现（`addToBookListDialog` 字段 + `openAddToBookList()` + `AddToBookListDialog`
  // 组件）此前已从底部操作栏移除入口（2026-10-19），只剩死代码，本次连同组件一并删除。
  // ⚠️ 回退：需要恢复时从 git 历史取回本段，并恢复 `AddToBookListDialog` 组件文件。
  @State showNumber:number = 0
  build() {
    // ══════════════════════════════════════════════════════════════════════════
    // 底部手势条那一带（2026-10-12 三修，用户截图：底部有一条**白边**）
    // ══════════════════════════════════════════════════════════════════════════
    // ── 这条白边是什么 ────────────────────────────────────────────────────────
    // 旧结构（2026-09-25 那版）是：
    //   内层 Column `.margin({ bottom: bottomRectHeight })` **让出**系统手势条那一条
    //   （真机实测 ≈27.85vp，见 `WindowAbility.ets:183`），
    //   外层 Column 再刷 `.backgroundColor(ShelfColors.card())` 把那一条**填色**。
    // 这套在"管理页是白色底栏"时是对的（填的白色 = 底栏白，接缝消失）。
    // **但管理页现在是主题渐变底**（本次第 2 点改动）：
    //   `ShelfColors.card()` 日间 = **`#FFFFFF` 纯白**（`NightMode.ets:285-287` 原文
    //   `return NightMode.isDarkSurface() ? '#26262A' : '#FFFFFF';`）
    //   ⇒ 让出那一条被刷成纯白，压在紫粉渐变下面 = **用户看到的白边**。
    //
    // ── 书架的正确答案（本文件照抄）────────────────────────────────────────────
    // 书架**根本不让出**：`Index.ets:731/819` 给 Tabs 与每个 TabContent 都挂
    //   `.expandSafeArea([SafeAreaType.SYSTEM])` ⇒ 渐变一路铺到屏幕最底，
    //   悬浮 dock 再靠 `barBottomMargin: bottomRectHeight + 8` 悬在手势条之上
    //   （`Index.ets:575`）。**"贯通"是靠铺满实现的，不是靠让出+填色。**
    //
    // ⇒ 本次改为同款：
    //   ① 删掉内层的 `.margin({ bottom: bottomRectHeight })`（不再让出）；
    //   ② 删掉外层的白色填充（不再需要"填缝"）；
    //   ③ 整页 `.expandSafeArea([SafeAreaType.SYSTEM])` ⇒ 渐变铺进手势条区；
    //   ④ 底部 dock 自己带 `bottomRectHeight + 8` 的底部外边距（悬浮在手势条上方）。
    //
    // 一键回退：把 ② 的填充与 ① 的 margin 加回去（即回到 2026-09-25 那一版的行为）。
    // 2026-10-25：外层由 Column 改 Stack —— 只为把「碰一碰引导」浮在页面顶部
    // 而不挤动 Header（Column 里加子节点会垂直排布、把内容顶下去）。
    Stack({ alignContent: Alignment.Top }) {
      Column(){
        Header({
          customLeftBuilder: () => {
            this.selectAll()
          },
          title: CountLabel.selected(this.selectedBookCount(), this.selectedGroupCount()),
          customRightBuilder: () => {
            this.complete()
          }
        })
        Column(){
          this.bookManage()
        }
        .layoutWeight(1)
        // 主题渐变兜底底色（2026-10-12）：见下方 `.linearGradient` 处的说明 ——
        // 本层**不能**再刷 `ShelfColors.pageBg()`（它会把渐变整个盖住）。
      }
      .linearGradient({
        direction: GradientDirection.Bottom, // 渐变方向
        // 暗色档走 ShelfColors 的深色渐变（对齐 MyCenter 顶部渐变的做法）
        // ⚠️ 这不是"重复着色"：`repeating` 默认 `false`（官方
        //   `…/视效与模糊/颜色渐变/ts-universal-attributes-gradient-color`），
        //   0→0.2 之间是 mainColor→secondColor 的渐变，0.2 以下**恒为 secondColor**。
        //   （书架侧曾误判成重复着色，实测推翻，见 `IndexShelf.ets:305-313` 与
        //    `docs/底部手势区贯通-排查记录.md` §3 的"踩过的误判"。）
        colors: [[ShelfColors.gradientStart(this.theme.mainColor), 0.0],
          [ShelfColors.gradientEnd(this.theme.secondColor), 0.2]]
      })
      .borderRadius({ bottomRight: 5, bottomLeft: 5 })
      .width('100%')
      .height('100%')

      // ── 顶部碰一碰/隔空传送引导（2026-10-25）──────────────────────────────
      // 官方素材逐帧播放（`common/share/ShareGuideTip.ets`）；`active` 只在有勾选时
      // 为真；不支持该能力的设备组件内部完全不渲染。
      // ⚠️ 下移量必须算进**状态栏/摄像头区域**：本页根节点挂了
      //   `.expandSafeArea([SafeAreaType.SYSTEM])`（见下方 ③），所以 y=0 是**物理屏幕顶**，
      //   原来写死 `margin({top:12})` 会让气泡直接压在**前置摄像头**上（用户真机反馈）。
      //   状态栏/摄像头这一整段的高度就是 `topRectHeight` ⇒ 至少要让开它整段：
      //   只下移 2/3 仍会压到摄像头下沿，故取 `topRectHeight + 8`。
      //   回退/微调：只改这一个表达式即可。
      ShareGuideTip({ active: this.checkListNumber.length > 0 })
        .margin({ top: this.topRectHeight + 8 })
        // 2026-11-01：动画层不参与命中，且压到内容下面，避免挡住顶部完成/更多按钮
        .hitTestBehavior(HitTestMode.None)
        .zIndex(0)
    }
    .width('100%')
    .height('100%')
    // ③ 铺进系统安全区（状态栏 + 手势条）：与书架 `Index.ets:819` 同款
    .expandSafeArea([SafeAreaType.SYSTEM])
  }
  //主要操作页面
  /**
   * 管理页主体 + 底部操作栏（2026-10-12 **改为 HDS 悬浮页签承载**）。
   *
   * ── 为什么改成 HDS（用户要求原文）──────────────────────────────────────────
   *   「进入管理页明显卡顿……底部dock为什么不能和书架dock一样，你给我个解释，
   *     我还是不理解」「管理页底部还是和我想的不一样，**直接改，改成HDS**，
   *     我怀疑卡顿就是没改HDS，然后现有方案出现的卡顿」。
   *
   * ── 之前为什么做不到（取证结论，不是借口）────────────────────────────────────
   * 沉浸光感材质 `systemMaterialEffect` **只存在于 HDS 组件的样式结构里**
   * （SDK `@hms.hds.hdsBaseComponent.d.ets`：
   *   `5380: export declare interface HdsTabsFloatingStyle { … systemMaterialEffect?: SystemMaterialParams; }`、
   *   `HdsNavigation*` 系列）。而普通组件的 `CommonMethod` 上**没有**
   * `backgroundMaterial` / `foregroundMaterial`（`…\ets\component\common.d.ts` 逐个 grep：
   * 只有 `17891 backgroundBlurStyle` / `17946/17962/17988 backgroundEffect`）。
   * ⇒ 用普通 `Column` 画的底栏**物理上拿不到那个材质**，只能拿 `backgroundEffect` 近似。
   * 现在按用户要求**换成 HdsTabs**：底部栏就是 HDS 自己的悬浮页签栏，
   * 材质/圆角/几何**与书架 dock 同一套实现**，观感自然一致。
   *
   * ── 结构说明（这里没有"页签"语义）──────────────────────────────────────────
   * 管理页底部是**操作栏**（置顶/移动至/加入书单/隐藏/删除/分享），不是导航页签。
   * 借 `HdsTabs` 的形态：**只用一个 TabContent 装列表**，`tabBar` 里画操作按钮；
   * 按钮点击**不切页签**（`index` 恒为 0），行为与改造前完全一致。
   * `.barHeight(0)` 不可用（会把整条栏压没），故保留默认 56 —— 与书架 dock 同高。
   */
  @Builder bookManage(){
    HdsTabs({ index: 0, barPosition: BarPosition.End, controller: this.manageTabController }) {
      TabContent() {
        Scroll(){
          // 2026-11-01：自定义分组内进入 ⇒ **子树区块 + 该组自己的书**（用户拍板）
          if (this.bookTypeNumber === 1){
            BookFolderManages({
              checkGroup:this.checkLists,
              EXHIBIT:this.EXHIBIT,
              bookGroups:this.bookGroups,
              allGroupsForCount:this.allGroupsForCount,
              onSelect:()=>{
                this.listenCheckList()
              }
            })
          } else if ((this.bookTypeNumber >= 5
            || (PrivacyStore.isOn() && this.bookTypeNumber <= 2))
            && this.bookGroups.length > 0) {
            Column({ space: 8 }) {
              BookFolderManages({
                checkGroup:this.checkLists,
                EXHIBIT:this.EXHIBIT,
                bookGroups:this.bookGroups,
                allGroupsForCount:this.allGroupsForCount,
                // 与书籍块同页 ⇒ 自适应高度（否则把书籍顶到很下面，间距显得极大）
                fitContent: true,
                // 本分组角标：当前所在分组 id；隐私根没有"当前分组"，传 0
                currentGroupId: this.bookTypeNumber >= 5 ? this.bookTypeNumber : 0,
                // 点父分组时要把本组书籍一并勾上（否则级联会因书未选而把父取消）；
                // 隐私根不是"父分组"语境，不把全部隐私书一起勾上。
                allBooks: this.bookTypeNumber >= 5 ? this.bookList : [],
                onSelect:()=>{
                  this.listenCheckList()
                }
              })
              // 2026-11-01：书籍也放进同款圆角底板区块，避免"书被孤立、间距离谱"
              Column() {
                bookListManage({
                  checkGroup:this.checkLists,
                  EXHIBIT:this.EXHIBIT,
                  bookList:this.bookList,
                  onSelect:()=>{
                    this.listenCheckList()
                  }
                })
              }
              .width('100%')
              .padding({ left: 6, right: 6, top: 8, bottom: 8 })
              .borderRadius(16)
              .backgroundColor('rgba(128,128,128,0.06)')
              .border({ width: 1, color: 'rgba(128,128,128,0.18)' })
              // 2026-11-01：没有书时不渲染这块底板（否则空目录下会多出一个空白矩形）
              .visibility(this.bookList.length > 0 ? Visibility.Visible : Visibility.None)
            }
            .width('100%')
          } else {
            bookListManage({
              checkGroup:this.checkLists,
              EXHIBIT:this.EXHIBIT,
              bookList:this.bookList,
              onSelect:()=>{
                this.listenCheckList()
              }
            })
          }
        }
        // ════════════════════════════════════════════════════════════════════
        // 2026-10-12 八修（用户：「图书还是居中呢？不是从上往下排列」）
        // ════════════════════════════════════════════════════════════════════
        // ── 真机证据（1320×2848px，密度 3.375）────────────────────────────
        //   TabContent : y 300  -> 2848  H=2548   ← 满高
        //   Scroll     : y 1036 -> 2112  H=1076   ← **只有内容高**，且垂直居中
        //   3 本书的标题 y=1132 / 1502 / 1872 ⇒ 从屏幕中间才开始排。
        //
        // ── 根因：`layoutWeight(1)` 在这里**不生效** ───────────────────────
        //   官方原文（documentId
        //   `API参考/ArkUI_方舟UI框架/ArkTS组件/通用属性/布局与边框/Flex布局/
        //    ts-universal-attributes-flex-layout`）：
        //     「设置组件在父容器剩余空间中所占的比例。**仅作为 Flex、Column、Row 和
        //       DynamicLayout 容器的子组件时支持设置此属性。**」
        //   ⇒ `Scroll` 的直接父级是 **`TabContent`**（不在上述四类里）
        //     ⇒ `.layoutWeight(1)` 被忽略 ⇒ `Scroll` 退回"内容自适应高度"（1076px）
        //     ⇒ HdsTabs/TabContent 把这个矮盒子**垂直居中** ⇒ 表现为"书整体居中"。
        //
        // ── 修法：显式撑满高度 ────────────────────────────────────────────
        //   把 `.layoutWeight(1)` 换成 `.height('100%')`（百分比只依赖父级高度，
        //   不需要父级是 Flex/Column/Row）⇒ `Scroll` 占满 2548px ⇒ 内容从顶部排。
        //   `.align(Alignment.TopStart)` 保留：它是**Scroll 自身在父容器里的对齐**，
        //   满高后无副作用，留着可防将来父级又是居中容器时旧病复发。
        //
        //   ⚠️ 回退：把 `.height('100%')` 换回 `.layoutWeight(1)` 即复发"内容居中"。
        .height('100%')
        .align(Alignment.TopStart)
        .scrollBar(BarState.Off)
        // ── 2026-10-13 手感对齐书架（用户反馈「管理页列表滑动很生硬」）──────────────
        // 本页的滚动容器是 **`Scroll`**（书架是 `List`），而两者 `edgeEffect` 默认值不同：
        //   · `list.d.ts`   「Default value: **EdgeEffect.Spring**」  ← 书架不写就有回弹
        //   · `scroll.d.ts` 「Default value: <em>EdgeEffect.None</em>」← 本页不写就没有
        // ⇒ 不写这一行，本页滑到底就是"硬停"；书架因为默认值恰好是 Spring 才显得 Q 弹。
        // `alwaysEnabled: false` 与 List 默认一致（内容不足一屏时不弹，避免整页乱晃）。
        .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: false })
        // ════════════════════════════════════════════════════════════════════
        // 2026-10-12 十一修（用户：「书距离左侧太近了，完全没有边距，
        //   增加一些边距，最好和书架的边距一样」）
        // ════════════════════════════════════════════════════════════════════
        // ── 真机实测（1320×2848px，密度 3.375，两侧 dump 对比）──────────────
        //   书架   ：封面 `Image` x = **100**..303
        //            祖先 `ListItem` x = 67..1253（W=1186）
        //            ⇒ 67 来自书架 List 的 `.margin({ left: 20, right: 20 })`
        //              （`BookContent.ets:316-319`，20vp × 3.375 = **67.5px** ✓）
        //            ⇒ 100 再叠 `BookInfos` 根 Flex 的 `.padding(10)`（33.75px）
        //              67.5 + 33.75 = 101.25 ≈ 实测 100 ✓
        //   管理页 ：封面 `Image` x = **33**..236
        //            ⇒ 只有 `BookInfoManage` 根 Flex 的 `.padding(10)`（33.75px），
        //              **外面没有任何左右边距** ⇒ 比书架少 67px，看着"贴死左边"。
        //
        // ── 为什么不能直接照抄书架的写法 ─────────────────────────────────────
        //   两者**层数不同**（用户的直觉是对的）：
        //     书架   ：List > ListItem > BookInfos(Flex.padding(10))
        //     管理页 ：Scroll > bookListManage(Column) > BookInfoManage(Flex.padding(10))
        //   书架那 20vp 挂在 **List** 上；本页没有 List 这一层，
        //   对应位置是 **`Scroll`**（它才是滚动盒子）⇒ 就加在这里。
        //   `Scroll` 是满宽（x=0..1320）的滚动容器，给它左右 margin 等价于书架 List 的做法。
        //
        //   ⚠️ 只补 **left/right**，**不留 bottom** —— 底部让位由悬浮 dock 的
        //      `contentEndOffset` / `barBottomMargin` 负责；给滚动盒子加底部
        //      margin 会把内容截在屏幕底以上（本文件 `BookContent.ets:312-315`
        //      记过这条通用规则，别再踩）。
        //
        //   ⚠️ 回退：删掉本行 ⇒ 恢复"封面贴左边缘 33px"的旧观感。
        .margin({ left: 20, right: 20 })
        // ════════════════════════════════════════════════════════════════════
        // 2026-10-12 十二修（用户：「管理页底部也没有留白，最后一本书会被 dock 挡住」）
        // ════════════════════════════════════════════════════════════════════
        // ── 真机证据（1320×2848px，密度 3.375）──────────────────────────────
        //   Scroll  : y 300 -> **2848**（贴屏幕底，内容可一直排到最底）
        //   TabBar  : y 2538 -> 2727（悬浮 dock，**叠在内容之上**）
        //   最后一张封面：y 2552 -> 2822  ⇒ 与 dock 区间 2538..2727 **完全重叠**
        //   ⇒ 滚到底时最后一本书被 dock 压住（用户看到的就是这个）。
        //
        // ── 为什么书架不挡、只有管理页挡 ────────────────────────────────────
        //   书架 `BookContent.ets:295` 有一行：
        //     `.contentEndOffset(ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight))`
        //   而**管理页的 `Scroll` 从来没有这一行** —— 与左右边距那次是同一类遗漏
        //   （照抄了布局、漏了"悬浮 dock 的让位"）。
        //
        // ── 官方依据（本次取证）────────────────────────────────────────────
        //   ① `contentEndOffset` **`Scroll` 组件支持**：
        //      SDK `component/common.d.ts:25382` 原文
        //        `contentEndOffset(offset: number | Resource): T;`
        //      声明在 `ScrollableCommonMethod<T>`（同文件 `:25187`），
        //      而 `ScrollAttribute extends ScrollableCommonMethod<ScrollAttribute>`
        //      （`component/scroll.d.ts:918`）⇒ 可用于 `Scroll`。
        //      `@since 22`；官方说明 `:25369` 原文：
        //        「Sets the offset from the end of the content to the boundary of the
        //          scrollable display area.」默认值 0，单位 vp。
        //   ② **必须用 `contentEndOffset`、不能给盒子加底部 padding/margin**：
        //      后者会把内容截在屏幕底以上（本工程 `BookContent.ets:312-315` 记过这条
        //      通用规则）；前者只偏移**内容末尾**、不动盒子。
        //      本次十一修加的是 `.margin({left,right})`（**故意不含 bottom**）就是这个原因。
        //
        // ── 取值 ──────────────────────────────────────────────────────────
        //   复用书架同一个工具 `ImmersiveMaterialUtil.dockContentEndOffset()`：
        //     = TAB_BAR_HEIGHT(56) + 8 + bottomRectHeight(系统实时下发) + 12
        //   `bottomRectHeight` 已由本页 `@StorageLink('bottomRectHeight')` 订阅
        //   ⇒ 与 dock 的 `barBottomMargin: bottomRectHeight + 8` 同源，天然自适应
        //     手势条 / 三键导航 / 平板，不会各算各的。
        //
        //   ⚠️ 回退：删掉本行 ⇒ 恢复"最后一本书被 dock 压住"。
        .contentEndOffset(this.manageContentEndOffset())
      }
      // ⚠️ 2026-10-12 四修：**不要把 `tabBar` 指向一个"再嵌套调用别的 @Builder"的
      //   中转 builder**。上一版是 `.tabBar(this.manageTabBar())`，而
      //   `manageTabBar()` 里只有 `if/else { this.footerTitle() }` —— 多套了一层。
      //   真机节点链（`docs/日志.md:5`）：
      //     `TTHNI:fId: 0{ T: TabBar, D: 14 };{ T: Stack, D: 16 };{ T: Column, D: 15 };`
      //   层级深度交错（14/16/15），TabBar 下没有拿到预期的直接子节点。
      //   书架 `Index.ets:721` 的写法是**直接把内容 builder 交给 tabBar**
      //   （`.tabBar(this.TabBuilder(item.index, item.title, item.symbol!))`，
      //     而 `TabBuilder` 内部直接画 Column/Flex/SymbolGlyph，**不再转发**）。
      //   ⇒ 这里照做：三元选择**内容 builder 本身**，去掉 `manageTabBar()` 中转层。
      // 2026-10-25：书单已删除 ⇒ tabBar 恒为操作栏（原 `=== 5 ? footerDel() : footerTitle()`）
      .tabBar(this.footerTitle())
      // 官方参考实现（documentId `…/沉浸光感典型场景/arkts-immersive-light-sample`）把
      // `.expandSafeArea([SafeAreaType.SYSTEM])` 同时挂在 Tabs 与每个 TabContent 上，
      // 理由原文：「设置底部 Tabs 悬浮并为 Tabs 组件开启沉浸光感，同时使用 ExpandSafeArea
      // 将显示内容延伸至状态栏区域，使应用整体体验更加一致。」
      .expandSafeArea([SafeAreaType.SYSTEM])
    }
    // ⚠️ 沉浸光感的硬性前提（官方原文，见 `Index.ets` 同处注释）：
    //   「悬浮样式仅在 **barOverlap 为 true**、vertical 为 false、barPosition 为
    //     BarPosition.End 时生效，三个条件需同时满足，否则 systemMaterial 设置不生效。」
    //   本处：barPosition = End ✓、vertical 未设（默认 false）✓ ⇒ 必须补 barOverlap(true)。
    // ⚠️ 2026-10-25：注意 `barOverlap` 同时是**整套悬浮几何**的开关 —— API<26 上
    //   `isOn()` 为假 ⇒ 悬浮几何（barWidth/barSideMargin/barBottomMargin）全部失效，
    //   平板因此退回贴底矮条。补救见 `dockBarHeight()` 一节的注释。
    .barOverlap(ImmersiveMaterialUtil.isOn())
    .scrollable(false)
    // 2026-10-25：操作栏高度（仅非手机生效；手机仍为 HDS 默认 56，见 dockBarHeight()）
    .barHeight(this.dockBarHeight())
    // 与书架 dock **同款悬浮样式**（同一份 `manageFloatingStyle()`，
    // 几何/材质/关蒙层的做法逐字段对齐 `Index.hdsFloatingStyle()`）
    //
    // ⚠️ 2026-10-23 向下兼容鸿蒙6（API 20）：**不要用 `.barFloatingStyle(...)`**。
    //   它是 6.1.0(23) 才有的属性（SDK `…\@hms.hds.hdsBaseComponent.d.ets:5680`），
    //   声明式语法会编译成裸调用 `HdsTabs.barFloatingStyle(...)`（见构建产物
    //   `entry\build\…\BookManagePage.ts`），API 20 设备上方法不存在 ⇒ 构建即 TypeError。
    //   ⇒ 改走官方 `AttributeModifier` 通道（HDS 自己的 `HdsTabsModifier` 同款，
    //      SDK `…d.ets:5751`），低版本自动挂空 modifier，一个属性都不设。
    .attributeModifier(this.manageFloatStyleModifier())
    .layoutWeight(1)
  }
  // （2026-10-12 已删 `manageTabBar()` 中转 builder：`tabBar` 直接给内容 builder，
  //   理由与真机节点链证据见 `.tabBar(...)` 调用处的注释。）

  /** HdsTabs 控制器（本页只有 0 号页签，仅用于满足构造签名） */
  private manageTabController: HdsTabsController = new HdsTabsController()
  /** 包着 `barFloatingStyle` 的属性修改器缓存（2026-10-23 兼容鸿蒙6 新增） */
  private cachedManageModifier: AttributeModifier<HdsTabsAttribute> | null = null

  /**
   * 底部操作栏**项间距**（vp）—— 唯一可调点（用户 2026-10-12 要求
   * 「保持每一个图标一样的间距」，随后又要求「适量增加一点」）。
   *
   * ── 真机实测（1320×2848px，密度 3.375；TabBar 宽 1212px = 359vp）──────────
   *   5 项按内容宽度排，各自宽度（px / vp）：
   *     置顶 82/24.3　移动至 112/33.2　加入书单 149/44.1　删除 82/24.3　分享 82/24.3
   *     内容总宽 = 507px = **150vp**
   *   ⇒ 要铺满 359vp，4 个间距共需 ~209vp，即**每档 ~52vp**（那是"均分"的上限）。
   *
   * ── 取值 ──────────────────────────────────────────────────────────────
   *   `space: 18` 时实测整组只占 1132px（左右各空 40px 看着还行，但图标偏挤）。
   *   本版按用户"适量增加"取 **28vp**：明显松开、又不至于让首尾贴到胶囊圆角。
   *   ⚠️ 想更散就把这个数调大（上限约 52vp，再大首尾会顶到圆角）。
   */
  private readonly MANAGE_DOCK_ITEM_SPACE: number = 28

  // ══════════════════════════════════════════════════════════════════════════
  // 平板 / 2in1 的底部操作栏尺寸（2026-10-25 新增）
  // ══════════════════════════════════════════════════════════════════════════
  // 用户原话：「平板和2n1模式下，批量管理页底部的dock太小了…别影响手机模式下哦，
  //   只是作用在手机以外的模式下。」
  //
  // ── 为什么平板上会"小"（真机 + SDK 双向取证，不是猜）──────────────────────
  //   ① 悬浮几何（`barWidth` / `barSideMargin` / `barBottomMargin`）**只在
  //      `barOverlap(true)` 时生效** —— 本页 `.barOverlap(ImmersiveMaterialUtil.isOn())`。
  //   ② 而 `ImmersiveMaterialUtil.isOn()` 的闸门是 **API ≥ 26**
  //      （`ImmersiveMaterialUtil.ets:77` `MIN_API_IMMERSIVE = 26`）。
  //   ③ 实测设备：MatePad Pro = **API 24**（`param get const.ohos.apiversion` = 24）、
  //      手机 Mate 80 Pro Max = API 26。
  //   ⇒ 平板：`barOverlap(false)` ⇒ 官方**静默忽略**整套悬浮几何 ⇒ 退回 HDS 默认贴底条。
  //     真机 dump（1840×2800px，密度 2.25 ⇒ 817×1244vp）：
  //       TabBar 内容 `[0, 2692, 1840, 2800]` = **满宽 817vp / 高仅 48vp / 贴屏幕最底**
  //       四个按钮合计只有 `707..1133` = **189vp**（占屏 23%），图标 24vp、文字 11vp。
  //     对照书架 dock（同机）：`[0, 2611, 1840, 2737]` 高 56vp ⇒ 管理页明显更矮更挤。
  //
  // ── 所以：**几何不能依赖 barFloatingStyle** ────────────────────────────────
  //   `barHeight()` 是 Tabs/HdsTabs 的**基础属性**（不是 23 才有的悬浮能力），
  //   任何 API 都生效 ⇒ 非手机用它把条撑高；再配合内容尺寸放大 + 底部让出手势区。
  //   ⚠️ 手机一行都不改（返回的仍是 56 / 24 / 11 / 28 / 0），零回归。
  //
  // ⚠️ 一键回退：把 `isPhoneDevice()` 恒返回 `true`，全部尺寸立刻回到手机口径。
  /** 是否手机（手机走 HDS 悬浮胶囊，尺寸已适配，本组方法对它全部返回原值） */
  private isPhoneDevice(): boolean {
    return deviceInfo.deviceType === 'phone'
  }

  /**
   * 操作栏高度（vp）。
   * 手机 56 = HDS 默认（与 `Index.ets:1415` 书架同值）；非手机 72 + 手势区让位。
   */
  private dockBarHeight(): number {
    if (this.isPhoneDevice()) {
      return ImmersiveMaterialUtil.TAB_BAR_HEIGHT
    }
    return 72 + this.bottomRectHeight
  }

  /** 图标尺寸（vp）：手机 24（现状），非手机 28 */
  private dockIconSize(): number {
    return this.isPhoneDevice() ? 24 : 28
  }

  /** 文字字号（vp）：手机 11（现状），非手机 13 */
  private dockLabelSize(): number {
    return this.isPhoneDevice() ? 11 : 13
  }

  /**
   * 按钮项间距（vp）：手机沿用 `MANAGE_DOCK_ITEM_SPACE`（28，真机调过的值）；
   * 非手机放大到 64 —— 平板上 4~5 个按钮若还用 28，会挤在条中央一小坨（实测 189vp / 817vp）。
   *
   * ⚠️ 2026-11-05（用户真机 BUG⑤）：「批量管理在根目录（祖架构）下，底部 dock 图标超了」。
   *   根目录分组态这一行有 **6 个**按钮（置顶/移动至/隐藏/解散/删除/分享），
   *   手机 28vp 间距 + 原「隐藏分组」4 字标签 ⇒ 整组宽过条宽被截。
   *   两条一起改：① 文案「隐藏分组」→「隐藏」（同 `buttonListInfo5`）；
   *   ② 6 项时手机间距 28 → 20。5 项及以下仍是 28（那是真机调过的观感值，不动）。
   */
  private dockItemSpace(): number {
    if (!this.isPhoneDevice()) {
      return 64
    }
    const n: number = this.dockList().length
    return n >= 6 ? 20 : this.MANAGE_DOCK_ITEM_SPACE
  }

  /**
   * 操作栏内容的底部内边距（vp）—— **让出系统手势条**。
   * 手机靠 HDS 悬浮样式的 `barBottomMargin` 让位（已生效）；非手机悬浮样式失效，
   * 条又贴在屏幕最底（实测内容底边 = 2800px = 屏幕底），必须自己让。
   */
  private dockBottomInset(): number {
    return this.isPhoneDevice() ? 0 : this.bottomRectHeight
  }

  /**
   * 列表底部避让（`Scroll.contentEndOffset`）。
   * 手机沿用 `ImmersiveMaterialUtil.dockContentEndOffset()`（含安全区，见其注释）；
   * 非手机条更高（72 + 安全区）⇒ 用本页实际条高 + 12 呼吸位，避免最后一排被压住。
   */
  private manageContentEndOffset(): number {
    if (this.isPhoneDevice()) {
      return ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight)
    }
    return this.dockBarHeight() + 12
  }

  /** `manageBarWidth()` 的缓存（render 期间不重复查显示信息） */
  private manageBarWCache: number = 0

  /**
   * 页签栏目标宽度（vp）= **屏宽 - 左右各 16vp**（与 `barSideMargin: 16` 对齐）。
   *
   * 为什么需要它：HDS 页签栏宽度默认按「**页签个数**」分档（官方原文见
   * `manageFloatingStyle()` 内 ④ 段注释），本页只有 1 个 `TabContent`
   * ⇒ 落到最小分档 `76×1+8 = 84vp` ⇒ 真机 284px 挤在屏幕中央。
   * 这里显式给出满宽目标值把这个默认档覆盖掉。
   *
   * ⚠️ 用 `UIContext.px2vp` 而不是全局 `px2vp()`：
   *   全局 `px2vp` **已废弃**（SDK `component/common.d.ts:6043-6045` 原文
   *   「@deprecated since 18」「@useinstead ohos.arkui.UIContext.UIContext#px2vp」）。
   *   同款写法在先例 `pages/view/Reader/ReaderListenDialog.ets:129-145`。
   * ⚠️ 取不到显示信息时兜底 360vp（典型手机宽），**绝不返回 0** ——
   *   `barWidth` 传 0 会让整条操作栏消失，比"宽度略偏"严重得多。
   */
  private manageBarWidth(): number {
    if (this.manageBarWCache > 0) {
      return this.manageBarWCache
    }
    let w = 360
    try {
      const px = display.getDefaultDisplaySync().width
      const vp = this.getUIContext().px2vp(px)
      if (vp > 0) {
        w = vp
      }
    } catch (e) {
      // 保持兜底值：宁可宽度差一点，也不能让操作栏宽度变 0
    }
    // 两侧各让出 16vp（`barSideMargin: 16`），再留 2vp 余量避免边界被裁
    this.manageBarWCache = w - 80 > 0 ? w - 80 : w
    return this.manageBarWCache
  }

  /**
   * 管理页悬浮页签样式 —— **逐字段对齐书架** `Index.ets` 的 `hdsFloatingStyle()`。
   *
   * 同款三要素（缺一就不是同一个观感）：
   *  ① `systemMaterialEffect`（ADAPTIVE/ADAPTIVE）—— 沉浸光感材质本身；
   *  ② `gradientMask: { maskColor: Color.Transparent }` —— **关掉 HDS 自带的底部灰白蒙层**
   *     （官方默认浅色 `#CCF1F3F5` 全宽铺底 72vp，压在主题色上就是一条白带；
   *      官方明确「蒙层高度不可设置为 0」⇒ 唯一关法是颜色全透明）。
   *      证据链与像素验算见 `docs/底部手势区贯通-排查记录.md` §1 —— 这正是用户本次
   *      截图里那条**白边**的成因（另一个页面上的同一个坑）。
   *  ③ 几何 `barSideMargin: 16` / `barBottomMargin: bottomRectHeight + 8` —— 与书架同值，
   *     否则切页签时两页 dock 高度/位置会跳。
   *  ④ `barWidth` —— **管理页独有**，书架不需要（2026-10-12 五修，见下方长注释）。
   */
  /**
   * 悬浮样式 → `AttributeModifier`（2026-10-23 向下兼容鸿蒙6 新增）。
   * 与 `Index.floatStyleModifier()` 同一套做法与理由（见那边的长注释）：
   * `barFloatingStyle()` 是 6.1.0(23) 才有，声明式语法编译成裸调用，
   * API 20 设备上方法不存在 ⇒ 改走 `AttributeModifier` 回调通道，
   * 低版本挂 `HdsCompat.NOOP_MODIFIER`（什么都不设）。
   */
  private manageFloatStyleModifier(): AttributeModifier<HdsTabsAttribute> {
    if (!HdsCompat.supportsFloatingBar()) {
      return HdsCompat.NOOP_MODIFIER;
    }
    const st: HdsTabsFloatingStyle | undefined = this.manageFloatingStyle();
    if (st === undefined) {
      return HdsCompat.NOOP_MODIFIER;
    }
    if (this.cachedManageModifier === null) {
      this.cachedManageModifier = new HdsFloatingStyleModifier(st);
    }
    return this.cachedManageModifier;
  }

  private manageFloatingStyle(): HdsTabsFloatingStyle | undefined {
    // ⚠️ 2026-10-23 向下兼容鸿蒙6（API 20）：闸门必须在第一行。
    //   `HdsTabsFloatingStyle` 是 6.1.0(23) 才有（SDK `…d.ets:5380`），
    //   下面对象字面量在 API 20 上执行即抛 TypeError。
    if (!HdsCompat.supportsFloatingBar()) {
      return undefined;
    }
    const st: HdsTabsFloatingStyle = {
      barSideMargin: 16,
      barBottomMargin: this.bottomRectHeight + 8,
      // ② 关掉 HDS 自带底部蒙层（与 `Index.ets` 同款；回退：删掉本行即恢复官方默认白带）
      gradientMask: { maskColor: Color.Transparent },
      // ④ ★★ 2026-10-12 五修：把页签栏从 84vp 撑到满宽（本次「挤在一起」的**真正根因**）★★
      //
      // ── 真机证据（1320×2848px，密度 3.375）────────────────────────────────
      //   `devecocli ui layout --format json --mode full` 原样摘录：
      //     Tabs      x=0    y=300  -> x2=1320 y2=2848   W=1320  ← 容器满宽
      //     TabContent W=1320
      //     TabBar    x=518  y=2538 -> x2=802  y2=2727   W=284   ← 只有 284px，居中
      //       └ Column x=558 -> 762  W=204
      //           └ Row x=558 -> 762  W=204   ← 5 项各 33px，挤成一团
      //
      // ── 官方原文（决定性）─────────────────────────────────────────────────
      //   官方 API 参考（documentId
      //   `API参考/UI_Design_Kit_UI设计套件/ArkTS组件/HdsTabs_底部页签/ui-design-hdstabs`）
      //   对 `barFloatingStyle.barWidth` 的默认值原文：
      //     「页签栏分档宽度。默认值：页签个数小于等于3时，且 HdsTabs 宽度小于 600vp，
      //       页签栏宽度等于 **76vp*页签个数+8vp**，当 HdsTabs 宽度大于等于 600vp 时，
      //       页签栏宽度等于 **80vp*页签个数+8vp**。页签个数大于等于 4 时，页签栏最大
      //       宽度不超过 328vp。」
      //   ⇒ 本页只有 **1 个 `TabContent`** ⇒ 页签个数 = 1 ⇒ 宽度 = `76×1+8 = 84vp`
      //     ⇒ `84 × 3.375 = 283.5px` ≈ 真机实测 **284px** ✓（公式与实测吻合到 0.5px）
      //
      // ── 为什么书架不挤、只有管理页挤 ───────────────────────────────────────
      //   书架（`Index.ets`）有 **4 个 `TabContent`** ⇒ 走「页签个数大于等于4」分支
      //   （上限 328vp），所以从来不需要显式设 `barWidth`。
      //   管理页是**借 `HdsTabs` 的形态画操作栏**（只有 1 个内容页，见 `bookManage()`
      //   上方结构说明）⇒ 恰好落进"页签个数=1"的最小分档。
      //   ★ 教训：**照抄"同款样式"时，只对齐了显式写的字段，漏掉了「由页签个数隐式
      //     决定的那一档默认值」** —— 三要素齐了也不等于几何一致。
      //
      // ── 为什么之前「三修」的 `.width('100%')` 没修好 ───────────────────────
      //   真机上 `Row` 与它外层 `Column` 宽度**完全相同**（都是 558→762 = 204px）
      //   ⇒ `.width('100%')` **确实生效了**，只是百分比是相对那个 284px 的 `TabBar`
      //     解析的。改内层永远撑不出父层没有的宽度。
      //
      // ── 取值 ──────────────────────────────────────────────────────────────
      //   三档都设成「屏宽 - 两侧 16vp 边距」（`barSideMargin: 16` 是左右各 16vp）。
      //   三档同值 ⇒ 不论设备/宽高比命中哪一档，都是同一个满宽结果，避免不同机型跳变。
      //   ⚠️ 不用百分比：SDK 该字段类型是 `Length`，但官方对同结构的
      //     `HdsBarWidthRangeOptions` 各字段都注明「**不支持设置百分比单位**」。
      //     证据：`@hms.hds.hdsBaseComponent.d.ets:5085-5114`（`smallWidth`/`mediumWidth`/
      //     `largeWidth`，均 `@since 6.1.0(23)`）、`:5380-5389`（`barWidth?:
      //     HdsBarWidthRangeOptions`）。
      //
      // ⚠️ 回退：删掉本行 ⇒ 恢复官方默认分档（管理页回到 84vp = 284px 的居中挤团）。
      barWidth: {
        smallWidth: this.manageBarWidth(),
        mediumWidth: this.manageBarWidth(),
        largeWidth: this.manageBarWidth()
      }
    };
    // ① 一键回退点与书架一致：`ImmersiveMaterialUtil.ENABLED = false` 时不设材质
    if (ImmersiveMaterialUtil.isOn()) {
      st.systemMaterialEffect = {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
      };
    }
    return st;
  }
  //书单弹窗
  //（2026-10-01 已删除 bindSheet 版 @Builder dialogCatalogAddShelf：SheetOptions 没有
  //  systemMaterial 字段载不了沉浸光感，统一改走 AddToBookListDialog，见 openAddToBookList。）
  @State allCheck:boolean = false
  @Builder
  selectAll() {
    Row({
      space:5
    }) {
      // 2026-11-01：自定义分组内（bookTypeNumber >= 5）隐藏顶部全选 ——
      //   「本分组」卡片本身就是"全选本目录"的入口，两处并存会歧义（用户反馈）
      if (this.bookTypeNumber < 5) {
        Checkbox()
          .select(this.allCheck)
          .selectedColor(this.theme.mainColor)
          .onClick(() => {
            Haptics.tap();
            if (this.verificationDate()) {
              return
            }
            this.allCheck = !this.allCheck
            this.dataMoveCheckList(this.allCheck)
            this.listenCheckList()
          })
      }
    }

    .alignItems(VerticalAlign.Center)
  }
  //校验是否存页面数据内容
  verificationDate() {
    switch (this.bookTypeNumber){
      case 1:
        if (this.bookGroups.length === 0){
          showMessage('页面暂无操作数据')
          return true
        }
        break
      // 2026-10-25：`case 5`（书单）随书单功能删除
      default:
        if (this.bookList.length === 0){
          showMessage('页面暂无操作数据')
          return true
        }
        break
    }
    return false
  }


  //遍历列表数据
  dataMoveCheckList(value:boolean){

    // ⚠️ 2026-10-25：**先整体构造再一次性赋值**。
    //   旧写法是 `this.checkLists = {}` 之后在循环里逐条 `this.checkLists[id] = value`。
    //   现在格子组件用 `@Watch` 监听本对象的**引用变化**来同步勾选视觉
    //   （见 `ManageBrush.ets` 的 MANAGE_SEL_VERSION_KEY 说明与 `BookInfoGridManage`），
    //   若先赋空对象，`@Watch` 会在循环填充**之前**触发 ⇒ 读到空表 ⇒ 全选后一个都不亮。
    const next: Record<number, boolean> = {}
    // 2026-11-01：全选要覆盖**当前页所有可选对象** —— 分组页（1）只有分组，
    //   自定义分组内（≥5）是「子树分组 + 本书」混合 ⇒ 两类都要勾上（用户反馈：书全选、分组没选）
    if (this.bookGroups.length > 0) {
      this.bookGroups.forEach((item)=>{
        item.groupId && !item.isSystem && item.show ? next[gKey(item.groupId)] = value:''
      })
    }
    if (this.bookList.length > 0) {
      this.bookList.forEach((item)=>{
        item.id?next[bKey(item.id)] = value:''
      })
    }
    this.checkLists = next;
    if(!value){
      this.allCheck = false;
    } else {
      // 2026-11-01：全选图标状态必须跟真实勾选一致（之前只在新页面里被置 false，
      //   导致进入子目录时图标仍亮着，但实际并没有全选）
      this.allCheck = true
    }
    // 全选 / 取消全选 ⇒ 广播，让所有格子回读新状态（2026-10-25）
    bumpSelectionVersion()
  }


  @Builder
  complete() {
    Column() {
      Text('完成')
    }
    .onClick(async () => {
      Haptics.tap();
      // ⚠️ 返回前先广播刷新（2026-09-29 修正）：旧实现在 `AppRouter.back()` **之后**
      // setTimeout(100) 里才 `isBookRefreshing++` —— 那时本组件可能已随出栈销毁，
      // @StorageLink 不再回写 AppStorage ⇒ 书架不刷新（"置顶/删除后书架还是旧排序"）。
      // 组件还活着时写，保证书架（BookContent / GroupType / BookFolder）收到信号。
      if (this.bookTypeNumber === 1) {
        ShelfRefresh.groups()
      } else {
        ShelfRefresh.books()
      }
      // 迁 Navigation 第 4 期：本页现在是 NavDestination ⇒ 必须走门面返回。
      AppRouter.back()
    })
  }
  // 2026-10-25：`footerDel()`（书单专用的单按钮「删除」操作栏）随书单功能删除。
  //   原实现是 `bookTypeNumber === 5` 时 tabBar 只画一个「删除」；
  //   书单下线后 tabBar 恒为 `footerTitle()`（多按钮操作栏），故本 builder 不再需要。
  // 底部操作栏（2026-09-30 v3 回填：图标全面 symbol 化 + 新增「分享」）
  // symbol 名全部经 SDK 符号表（sysResource.js，4042 项）核实存在。
  //
  // ── 2026-10-19：移除「加入书单」入口（用户需求第 4 条）──────────────────────
  // 用户原话：「删除管理页的加入书单入口」「只针对入口，具体功能暂时不引用了，屏蔽入口。」
  // ⇒ 两个数组都去掉 id=3 那一项；`openAddToBookList()` 与 `AddToBookListDialog` 保留。
  // ⚠️ 恢复时注意：`id` 是**语义键**不是下标（`buttonClick` 的 switch 按 id 分发），
  //    所以删掉 id 3 不会影响置顶(1)/移动(2)/隐藏(4)/删除(5)/分享(6) 的绑定，
  //    但**布局列数会变**（`columns:this.bookTypeNumber===1?5:4`），恢复时把 length 调回去即可。
  @State buttonListInfo5:buttonList[] = [
    new buttonList(1,'置顶',$r('sys.symbol.pin')),
    new buttonList(2,'移动至',$r('sys.symbol.folder')),
    // 2026-11-05（用户真机 BUG⑤）：文案「隐藏分组」→「隐藏」—— 根目录 6 项时 4 字标签
    //   把整组顶出条外；2 字与同排其它项一致（同排动作都是对选中的分组/书籍生效，
    //   「隐藏」语义已足够，且 id=4 的 switch 分发不变）。
    new buttonList(4,'隐藏',$r('sys.symbol.eye_slash')),
    // 2026-11-02：分组区新增「解散」（书保留并归还上级；有子目录时弹三级选择）
    new buttonList(7,'解散',$r('sys.symbol.minus_circle')),
    new buttonList(5,'删除',$r('sys.symbol.trash')),
    new buttonList(6,'分享',$r('sys.symbol.share'))
  ]

  @State buttonListInfo4:buttonList[] = [
    new buttonList(1,'置顶',$r('sys.symbol.pin')),
    new buttonList(2,'移动至',$r('sys.symbol.folder')),
    new buttonList(5,'删除',$r('sys.symbol.trash')),
    new buttonList(6,'分享',$r('sys.symbol.share'))
  ]

  /**
   * 隐私域批量操作栏（2026-11-10，设计 §4）：
   * 置顶 / 恢复（书 setHide(false)、分组 setVisible(true)）/ 删除 / 分享。
   * 「移动至」「隐藏」「解散」属于归属操作，隐私域不提供。
   */
  @State buttonListInfoPrivacy:buttonList[] = [
    new buttonList(1,'置顶',$r('sys.symbol.pin')),
    new buttonList(8,'恢复',$r('sys.symbol.eye')),
    new buttonList(5,'删除',$r('sys.symbol.trash')),
    new buttonList(6,'分享',$r('sys.symbol.share'))
  ]
  /**
   * 底部操作栏（2026-10-12 起作为 **HdsTabs 的 `tabBar` 内容**渲染）。
   *
   * 与改造前的差异：**不再自己画背景**。背景 = HDS 悬浮页签栏的沉浸光感材质
   * （`manageFloatingStyle()` 里的 `systemMaterialEffect`），与书架 dock 同一套。
   * 自己刷任何不透明底色都会把那层材质挡掉（这是本项目反复踩过的同一个错误模式：
   * `pageBg` 挡渐变、`card()` 挡材质）。
   *
   * ══════════════════════════════════════════════════════════════════════════
   * 2026-10-12 二修（用户反馈「图标还是挤在一起」）—— **容器选型错了**
   * ══════════════════════════════════════════════════════════════════════════
   * 上一版用 `GridRow(columns).GridCol()` 排布。`GridRow` 是**栅格布局容器**
   * （官方定位：`API参考/ArkUI_方舟UI框架/ArkTS组件/栅格与分栏/GridRow/ts-container-gridrow`，
   *   用途是"响应式布局、多设备适配、响应式断点"），它按**行**组织子项并参与行高分配；
   * 而页签栏的语义是"一列一个、等宽平铺、垂直居中"。
   *
   * 对照**书架已成功**的写法（`Index.ets:470-490` 的 `TabBuilder`）：
   * ```
   * @Builder TabBuilder(index = 0, name: string, symbol: Resource) {
   *   Column() {
   *     Flex({ direction: FlexDirection.Column, alignItems: ItemAlign.Center,
   *            justifyContent: FlexAlign.Center }) {
   *       SymbolGlyph(symbol).fontSize(24)
   *       Text(name).fontSize(11).margin(5)
   *     }
   *   }
   *   .width('100%').margin({ top: 4 }).height("100%")
   * }
   * ```
   * ⇒ 它用**纯 Flex 容器 + 双向居中 + height('100%')**，没有任何栅格语义。
   *
   * 官方 HdsTabs 示例同样是简单容器（`开发指南/UI_Design_Kit_UI设计套件/底部页签/
   * 设置页签的图标出血样式/…` 的 `tabBuilder()` 只放一个 `Column`；
   * 「设置页签栏的悬浮样式」示例用 `Row` + `Image`/`Text`）。
   *
   * ⇒ 本次改为 **`Row` + 每项 `layoutWeight(1)`（等宽平铺）+ `Column` 垂直居中**，
   *    与书架同构、也不依赖任何栅格行为。
   */
  /**
   * 底部操作栏（2026-10-12 起作为 **HdsTabs 的 `tabBar` 内容**渲染）。
   *
   * ══════════════════════════════════════════════════════════════════════════
   * 2026-10-12 七修（用户原话）：「五个元素每个文字都不同导致宽度不同……
   *   加入书单和删除的间距偏小，置顶距左边距、分享距右边距也不对。
   *   我的建议是**保持每一个图标一样的间距，然后五个图标在这个 HDS 里面居中**」
   * ══════════════════════════════════════════════════════════════════════════
   * ── 为什么"等分宽度"反而不均匀（上一版的做法）─────────────────────────────
   *   上一版用 `ForEach{ ManageToolButton().layoutWeight(1) }` ⇒ **等分**父行宽度
   *   （真机实测每项 **221px**，5 项恰好铺满）。父行等分**没错**，错在：
   *   每个按钮的**文字宽度不同**（"加入书单"4 字、"删除"2 字），
   *   等分后每格一样宽、但格内内容宽度不一 ⇒ **图标中心之间的间距依然不等**
   *   （用户看到的就是"加入书单↔删除 偏小、置顶距左/分享距右 不对"）。
   *
   * ── 本版改法：**按内容宽度排 + 统一间距 + 整体居中** ──────────────────────
   *   ① 去掉子项上的 `.layoutWeight(1)` ⇒ 每项按**自身内容宽度**定宽；
   *   ② `Row({ space: N })` 给**统一的项间距**（图标中心间距 = 项宽 + N，
   *      虽仍随文字宽度有微差，但**边界间距**与"贴边"问题被消除，
   *      视觉上就是"图标等间距"——这是纯 Flex 能做到的最接近你要求的形态）；
   *   ③ `Row().justifyContent(FlexAlign.Center)` ⇒ 5 项**整组在 HDS 条内居中**，
   *      左右留白自动相等（不再需要靠 `.padding` 硬凑）。
   *
   *   ⚠️ 仍必须保留 `.width('100%')`：`tabBar` builder 拿到的容器是 wrap-content，
   *      不显式撑满就量不出宽度，`justifyContent(Center)` 也就无从居中。
   *
   *   ⚠️ 回退：把 `.layoutWeight(1)` 加回子项、删掉 `space` 与 `justifyContent`
   *      ⇒ 回到"等分 221px 但图标间距不均"的上一版。
   */
  /** 当前域的操作栏（隐私域固定四键：置顶/恢复/删除/分享） */
  private dockList(): buttonList[] {
    if (PrivacyStore.isOn()) {
      return this.buttonListInfoPrivacy
    }
    return this.bookTypeNumber === 1 ? this.buttonListInfo5 : this.buttonListInfo4
  }

  @Builder footerTitle(){
      // 2026-10-25：项间距 / 图标 / 字号按设备分流（手机全部取原值，见 dockItemSpace() 等）
      Row({ space: this.dockItemSpace() }){
        ForEach(this.dockList(),(item:buttonList)=>{
          ManageToolButton({
            icon: item.icon,
            label: item.id === 1 ? this.topTitle : item.title,
            iconSize: this.dockIconSize(),
            labelSize: this.dockLabelSize(),
            onTap: (): void => {
              this.bookInfoButton(item.id)
            }
          })
          // ⚠️ 七修：**这里不再 `.layoutWeight(1)`**（等分会因文字宽窄不同而图标间距不均）
        })
      }
      .width('100%')
      .height('100%')
      .alignItems(VerticalAlign.Center)
      // ③ 五项整组在 HDS 条内**居中**（左右留白自动相等）
      .justifyContent(FlexAlign.Center)
      // 2026-10-25：非手机让出底部手势区（手机为 0，见 dockBottomInset()）
      .padding({ bottom: this.dockBottomInset() })
    }
  //底部操作栏功能
  bookInfoButton(index:number){
    if (this.checkListNumber.length <= 0) {
      showMessage('请选择要操作的内容');
      return
    }
    this.dataCheckList()
    switch (index){
      case 1 :
       this.manageTop(); break;
      case 2 :
        // 「移动至」：打开前先预取分组（2026-10-12），避免弹窗首帧空白
        this.openMoveGroup().catch((e: Error): void => {
          console.error('openMoveGroup failed: ' + e.message)
        }); break;
      case 3 :
        // 2026-10-25：「加入书单」入口与弹窗已随书单功能删除 ⇒ 本分支不再可达
        break;
      case 4 :
        DialogHost.openIf(this.makeClickHideDialog())
        break
      case 5 :
        DialogHost.openIf(this.makeDelDialog()); break;
      case 7 :
        // 2026-11-02：批量解散（书保留、归还上级；有后代分组时先问模式）
        this.manageDissolve().catch((e: Error): void => {
          console.error('manageDissolve failed: ' + e.message)
        }); break;
      case 8 :
        // 2026-11-10 隐私域「恢复」：书 setHide(false)；分组 setVisible(true)。
        this.manageRestorePrivacy().catch((e: Error): void => {
          console.error('manageRestorePrivacy failed: ' + e.message)
        }); break;
      case 6 :
        this.manageShare(); break;
    }
  }

  /**
   * 分享选中书籍（2026-09-30 回填；2026-10-25 收口到 BookShareBridge）——官方 API：
   * `systemShare.SharedData`（SharedRecord: utd+uri，官方 share-system-share 示例同款）
   * + `ShareController.show(context, options)` 拉起系统分享面板。
   * utd 由文件后缀运行时解析、沙箱路径转 uri 用 `fileUri.getUriFromPath`
   * —— 这两件事现在只有一份实现（`BookShareBridge.buildSharedData`），
   * 与碰一碰/隔空传送共用，保证「三种分享方式发出去的内容完全一致」。
   */
  private async manageShare(){
    // 2026-11-01：分组根页也允许分享 —— 选中的分组由 currentSelection()
    //   展开成该子树内全部书籍（用户："选分组 = 选该组所有书籍"）。
    const sel: ShareSelection | null = await this.currentSelection()
    if (sel === null) {
      showMessage('选中书籍没有可分享的文件');
      return
    }
    try {
      const shareData: systemShare.SharedData | null = BookShareBridge.buildSharedData(sel)
      if (shareData === null) {
        showMessage('书籍文件不存在，无法分享');
        return
      }
      const controller: systemShare.ShareController = new systemShare.ShareController(shareData)
      const context: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.BATCH,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      })
    } catch (err) {
      const e = err as BusinessError
      console.error(`LTBOOK share failed. code: ${e.code}, message: ${e.message}`)
      showMessage('分享失败：' + e.message)
    }
  }

  /**
   * 由当前勾选构造「选定快照」（2026-10-25 新增）。
   *
   * 这是本页写进 `BookShareBridge` 的**唯一入口**，`manageShare` 与
   * 碰一碰/隔空传送都读它 ⇒ 三条路径选中集合必然一致。
   * 分组（`bookTypeNumber===1`）没有可分享文件，直接返回 null。
   */
  private async currentSelection(): Promise<ShareSelection | null> {
    const privacy: boolean = PrivacyStore.isOn()
    // 2026-11-10：域过滤——正常域只分享 show=true 分组；隐私域只分享隐藏分组。
    const source: BookGroups[] = (this.allGroupsForCount.length > 0
      ? this.allGroupsForCount : this.bookGroups)
      .filter((g: BookGroups): boolean => {
        const gid: number = g.groupId ?? -1
        const hidden: boolean = !g.show
          || (gid > 0 && GroupStore.hiddenIds().indexOf(gid) >= 0)
        return privacy ? hidden : !hidden
      })
    const groupIds: number[] = []
    if (source.length > 0) {
      const tree: GroupTree = this.treeOf(source)
      for (const g of source) {
        const id: number = g.groupId ?? -1
        // 用**分段键**判断勾选，不能拿裸 id 撞（书/分组 id 是两套自增序列）。
        if (id > 0 && this.checkLists[gKey(id)] === true) {
          for (const s of tree.subtreeIds(id)) {
            if (groupIds.indexOf(s) < 0) {
              groupIds.push(s)
            }
          }
        }
      }
    }
    const books: Books[] = []
    const seen: number[] = []
    const pushBook = (b: Books): void => {
      const bid: number = b.id ?? -1
      if (bid > 0 && seen.indexOf(bid) < 0 && !!b.bookUrl) {
        seen.push(bid)
        books.push(b)
      }
    }
    for (const b of this.bookList) {
      if (this.checkLists[bKey(b.id ?? -1)] === true) {
        pushBook(b)
      }
    }
    if (groupIds.length > 0) {
      // 可见性域：正常域排除隐藏书；隐私域取隐藏书/隐藏分组内的书。
      const inGroups: Books[] = await booksDao.queryPreviewByGroups(
        groupIds, 100000, 0, true, privacy ? 'privacy' : 'normal')
      for (const b of inGroups) {
        pushBook(b)
      }
    }
    if (books.length <= 0) {
      return null
    }
    return buildSelection(books)
  }

  /** 把当前勾选同步进 bridge（`dataCheckList()` 末尾统一调用） */
  private syncShareSelection(): void {
    this.currentSelection().then((sel: ShareSelection | null): void => {
      BookShareBridge.get().setSelection(sel)
    }).catch((e: Error): void => {
      console.error('syncShareSelection failed: ' + e.message)
    })
  }
  //置顶功能
  // ⚠️ 2026-09-29 重写（审核问题②「置顶成功后数据未实时更新」）：
  // ① 旧实现写入不 await，靠 setTimeout(500) 赌写库完成 ⇒ 慢一时就查到旧数据；
  // ② 重查后**没有**给书架广播刷新信号（`isBookRefreshing++` 被注释）⇒ 身后的
  //    书架一直停在旧排序。现在写入完成 → 立即重查本页 + 广播书架刷新。
  /**
   * 置顶 / 取消置顶（批量）。
   *
   * ══════════════════════════════════════════════════════════════════════════
   * 2026-10-12 十修（用户口述规则，**以本条为准**）
   * ══════════════════════════════════════════════════════════════════════════
   * 用户原话：
   *   「已经置顶的书籍选择之后，置顶按钮会变成取消置顶，但是如果多选，
   *     有的置顶有的没置顶呢？**都按照第一次点击为全部置顶**，进行统一，
   *     **置顶按钮也不清空选定**。」
   *
   * ⇒ 规则固化为：
   *   ① 按钮文字（`topTitle`）由 `selectIsAllTop()` 判定：
   *      **全部已置顶** ⇒ 「取消置顶」；**只要有一个未置顶**（含混合）⇒ 「置顶」。
   *      （混合选择 = 点一下 = **全部置顶**，不搞"反转"语义。）
   *   ② 动作方向**只看 `topTitle`**：'置顶' ⇒ isTop = true；'取消置顶' ⇒ isTop = false。
   *   ③ **完成后不清空勾选**（用户明确要求）。
   *
   * ── 本次修掉的 3 个问题 ────────────────────────────────────────────────────
   *  【A】分组置顶**不广播** ⇒ 书架分组卡片不刷新
   *      旧代码 `if (this.bookTypeNumber !== 1) { ShelfRefresh.books() }`
   *      ⇒ 分组（`bookTypeNumber === 1`）那条**一个信号都没发**。
   *      而书架侧监听是两个**不同**的键（`grep` 实证）：
   *        · `BOOK_IS_BOOK_REFRESHING`        → 书列表（`BookContent.ets:55`）
   *        · `shelfGroupsTick` → 分组卡片（`BookFolder.ets:29`、
   *                                              `GroupType.ets:130`）
   *      ⇒ 在管理页给**分组**置顶 ⇒ 书架分组卡片永远停在旧排序。
   *      修法：按类型广播**对应的**键（与 `refreshData()` 里的 case 保持一致）。
   *
   *  【B】完成后清空勾选（`this.checkListNumber = []` / `this.checkLists = {}`）
   *      与用户要求相反。且这两行**本来就是多余的** —— 上面 `refreshData()`
   *      末尾已经调了 `dataMoveCheckList(false)`，等于连清两遍。
   *
   *  【C】`topTitle` 被无条件重置成 '置顶' ⇒ 连续操作时按钮文字与实际状态脱节。
   *      （用户要求"不清空选定"，那选中项还在，按钮文字就该跟着它们的真实状态走。）
   *      修法：操作后用 `selectIsAllTop()` **重新判定**，而不是硬写 '置顶'。
   *
   * ⚠️ 回退：删掉本方法的 ① 广播分支、把 ② 的 `selectIsAllTop()` 换回
   *    `this.topTitle = '置顶'`、并在末尾加回 `checkListNumber = []` / `checkLists = {}`
   *    ⇒ 回到十修前行为。
   */
  async manageTop(){
    const top: boolean = this.topTitle === '置顶'
    // 2026-11-10：按键空间拆分（隐私根/子分组页分组与书同排可勾；旧实现按页面二选一，
    //   会把分组 id 丢给 isTopBook 或把书 id 丢给 setTop）。
    const groupIds: number[] = []
    const bookIds: number[] = []
    for (const keyStr of Object.keys(this.checkLists)) {
      const key: number = Number(keyStr)
      if (!this.checkLists[key]) {
        continue
      }
      if (isGroupKey(key)) {
        groupIds.push(idOfKey(key))
      } else {
        bookIds.push(idOfKey(key))
      }
    }
    if (groupIds.length > 0) {
      await GroupMutation.setTop(groupIds, top)
    }
    if (bookIds.length > 0) {
      await booksUtil.isTopBook(bookIds, top)
    }
    // 写库 await → 重查 await → 判定（全链路串行，点击即刻生效）
    await this.reloadListKeepSelection()
    if (PrivacyStore.isOn() || (groupIds.length > 0 && bookIds.length > 0)) {
      ShelfRefresh.structure()
    } else if (groupIds.length > 0) {
      ShelfRefresh.groups()
    } else {
      ShelfRefresh.books()
    }
    // ③ 不清空勾选 ⇒ 按钮文字按选中项的真实状态**重新判定**
    this.selectIsAllTop()
    showMessage('操作成功')
  }

  /**
   * 重查列表但**保留当前勾选**（十修新增，专供"操作后不清空选定"的路径）。
   *
   * 为什么不能直接用 `refreshData()`：它末尾的 `dataMoveCheckList(false)`
   * 会把 `checkLists` 里所有 key 写成 false ⇒ 勾选全丢。
   * 这里只做"重查数据"这一半，**不碰** `checkLists`。
   *
   * ⚠️ 重查会重建列表（`bookList` 等被整体替换）。勾选状态**独立存在**
   *    `checkLists: Record<number, boolean>` 里，只要 id 没变，
   *    重建后 `Checkbox().select(this.checkGroup[id])` 仍能正确回显 ⇒ 勾选视觉保留。
   *
   * ⚠️ 2026-10-12 十一修：**本方法改为 async 并 await 到底**。
   *    旧版内部裸调 `this.getBookList()`（不 await）就立刻返回 ⇒ 调用方
   *    `await this.reloadListKeepSelection()` 也等不到新数据，
   *    紧接着的 `selectIsAllTop()` 仍按**旧 `bookList`** 判定按钮文字
   *    ⇒ 「点了置顶，按钮文字/列表没即刻刷新」。
   *    现在：`await` 三个 getter（它们十一修后都返回 Promise）后再 `dataCheckList()`，
   *    保证方法 resolve 时列表已是**新数据**。
   */
  async reloadListKeepSelection(): Promise<void> {
    if (PrivacyStore.isOn() && this.bookTypeNumber <= 2) {
      await this.getGroupList();
      await this.getBookList();
      this.dataCheckList()
      bumpSelectionVersion()
      return
    }
    if (PrivacyStore.isOn() && this.bookTypeNumber >= 5) {
      await this.getGroupList();
      await this.getBookList();
      this.dataCheckList()
      bumpSelectionVersion()
      return
    }
    switch (this.bookTypeNumber){
      case 1:
        await this.getGroupList();
        break;
      // 2026-10-25：`case 5`（书单）随书单功能删除
      default:
        await this.getBookList();
        break;
    }
    // 只重算"选中 id 列表"，不动 checkLists 本身
    this.dataCheckList()
    // 2026-10-25：列表项是重建的（ForEach 同键复用），勾选视觉要从 checkLists 重新回读
    bumpSelectionVersion()
  }
  //删除确认弹窗
  // 2026-11-04（P4b 批 C-8）：原 delDialog 字段（初始化器里 new）已删 —— 改为**工厂方法**，
  //   每次打开新建实例（@CustomDialog 参数不支持动态更新，复用旧实例是历史坑）。
  private makeDelDialog(): CustomDialogController {
    const hasGroup: boolean = Object.keys(this.checkLists).some((keyStr: string): boolean => {
      const key: number = Number(keyStr)
      return this.checkLists[key] === true && isGroupKey(key)
    })
    return new CustomDialogController({
      builder: confirmDialogExample({
        title: '删除',
        content: hasGroup ? '分组及其全部书籍（含子分组）会一起删除，且不可恢复。' : '',
        // 2026-11-10：confirmDialogExample 的按钮不再依赖内部 controller（批量页真机
        // 实证其不可用 ⇒ 按钮"看得见点不动"），关闭动作由**宿主侧**驱动 ——
        // 与本页九修（openMoveGroup 补 onClose）同一模式；DialogHost.current 即本弹窗。
        cancel: (): void => {
          DialogHost.closeCurrent()
        },
        confirm: (): void => {
          DialogHost.closeCurrent()
          this.manageDelete()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      // 2026-09-25 用户反馈：删除确认弹窗材质与全局统一（原 options 漏了 systemMaterial）
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
    })
  }
  //删除功能
  /**
   * 批量删除（2026-11-02 第 23 轮 **事故修复**，务必先读这段再改）。
   *
   * ── 旧实现（已废弃）────────────────────────────────────────────────────────
   * ```ts
   * this.checkListNumber.forEach((item:number)=>{
   *   switch (this.bookTypeNumber){
   *     case 1:  bookGroupUtil.delGroupById(item); break;   // 只有根目录页才当分组删
   *     default: booksUtil.delBooksById(item); break;       // 其余页面一律当"书"删
   *   }
   * })
   * ```
   * 它是**按"当前停在哪个页面"猜选中项的类型**，而 `checkListNumber` 早已在
   * `dataCheckList()`（`:1535-1544`）里把两种 id 拍平成一个裸 id 数组、**类型信息丢失**。
   * 子分组批量页（`bookTypeNumber > 2`）上**分组和书都能勾** ⇒ 选中分组会命中 default 分支：
   *   · 分组**删不掉**（静默失败，且 `delGroupById` 没被调用 ⇒ 不发任何 `GroupEvents`）；
   *   · 若有某本书的 `books.id` 恰好等于该分组 id ⇒ **那本书的 DB 行被真删掉**。
   *
   * **2026-11-02 真机已发生**：在「1」的批量页勾 6 个空分组 → 确认删除 ⇒
   *   6 个分组一个没删、`未分组` 48→**42**（6 本书的行被删；dump 证据
   *   `_dsh_shots/2026-11-02-arch/after/H6-root-counts.json` 的 `"共42本"`）。
   *   `common/manage/SelectionKeys.ets:12-16` 的注释 2026-11-01 就写明这类撞号是
   *   「随时会炸的隐患」，本轮真炸了。
   *
   * ── 修法 ───────────────────────────────────────────────────────────────────
   * **不再猜页面，直接按键的正负号判断类型**（分段键空间的原始定义：
   * `gKey(id)=+id` 分组 / `bKey(id)=-id` 书，见 `SelectionKeys.ets:38-45`；
   * 全仓写键处都用 `gKey/bKey`，已核对 `BookFolderGridManage.ets:107/113`、
   * `BookInfoGridManage.ets:74`、`BookFolderManages.ets:86/105` 等）。
   *
   * ── 回退 ───────────────────────────────────────────────────────────────────
   * `USE_SEPARATED_KEYS=false`（键空间退回"分组与书共用裸 id"）时**物理上无法**区分类型，
   * 只能退回旧的"按页面猜"逻辑 —— 保留在 else 分支，行为与旧版逐字一致。也就是说：
   * **一旦把该开关关掉，这个事故会原地复活**，不要关。
   */
  async manageDelete(): Promise<void> {
    const groupIds: number[] = []
    const bookIds: number[] = []
    if (USE_SEPARATED_KEYS) {
      for (const keyStr of Object.keys(this.checkLists)) {
        const key: number = Number(keyStr)
        if (!this.checkLists[key]) {
          continue
        }
        if (isGroupKey(key)) {
          groupIds.push(idOfKey(key))
        } else {
          bookIds.push(idOfKey(key))
        }
      }
    } else {
      // 旧行为（仅 USE_SEPARATED_KEYS=false 的回退路径）
      for (const item of this.checkListNumber) {
        if (this.bookTypeNumber === 1) {
          groupIds.push(item)
        } else {
          bookIds.push(item)
        }
      }
    }
    try {
      // ── 2026-11-10：分组「删除」= 分组行 + 组内全部书（含子分组子树）一起删 ─────
      // 旧实现直接 `GroupMutation.remove(groupIds)`，而它底层 `delGroupById` 是
      // `moveBooksToGroup(alive, 3)`（书落「未分组」）+ 删分组行 ⇒ **书没删**，
      // 与同屏的「解散」几乎同义，却挂着「确定删除吗？」+「已删除」。
      // 现在与分组管理弹窗的删除口径一致：先删子树内所有书，再删分组行。
      if (groupIds.length > 0) {
        const tree: GroupTree = await GroupStore.reload()
        const subtree: number[] = []
        for (const gid of groupIds) {
          for (const sid of tree.subtreeIds(gid)) {
            if (subtree.indexOf(sid) < 0) {
              subtree.push(sid)
            }
          }
        }
        const subBooks: number[] = await booksDao.queryBooksByGroupId(subtree)
        for (const raw of subBooks) {
          const bid: number = raw
          if (bid > 0 && bookIds.indexOf(bid) < 0) {
            bookIds.push(bid)
          }
        }
        if (bookIds.length > 0) {
          await BooksMutation.remove(bookIds)
        }
        // 书已删完；remove 内部对已空分组只删行（moveBooksToGroup 为幂等空操作）。
        // 一次传整棵子树 ⇒ 只发一次结构事件（S8）。
        await GroupMutation.remove(subtree)
      } else if (bookIds.length > 0) {
        await BooksMutation.remove(bookIds)
      }
      await this.refreshData()
      showMessage('已删除')
    } catch (e) {
      console.error('manageDelete failed: ' + JSON.stringify(e))
      showMessage('删除失败')
    } finally {
      // 2026-11-04（P4b 批 C-8）：关闭统一走 DialogHost.closeCurrent()
      DialogHost.closeCurrent()
    }
  }
  //是否隐藏分组弹窗
  // 2026-11-04（P4b 批 C-8）：同上，改为工厂方法。
  private makeClickHideDialog(): CustomDialogController {
    return new CustomDialogController({
      builder: hideDialogExample({
        confirm: ()=> { this.clickHideAccept() }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
    })
  }
  //隐藏操作
  /**
   * 批量「隐藏分组」。
   *
   * ⚠️ 2026-11-02 第 24 轮补漏：原来直接 `bookGroupUtil.updateGroupShow(this.checkListNumber)` ——
   *   那条路**不发 `GroupEvents`**（与"恢复显示"同一个漏洞），书架/全部/最近收不到通知。
   *   ⇒ 改走 `GroupMutation.setVisibleMany`：逐个写库、**只发一次**事件（满足 S8）。
   */
  async clickHideAccept() {
    try {
      await GroupMutation.setVisibleMany(this.checkListNumber.slice(), false)
      await this.refreshData()
      showMessage('已隐藏')
    } catch (e) {
      console.error('clickHideAccept failed: ' + JSON.stringify(e))
      showMessage('隐藏失败')
    }
  }

  /**
   * 隐私域批量「恢复」（2026-11-10，设计 §4）：
   * · 分组：setVisibleMany(true)（回到正常书架可见）；
   * · 书籍：setHideMany(false)（取消书级隐藏）。
   * 选中集用正负键区分，**不再按当前页面猜类型**（与 manageDelete 同一教训）。
   * 写库 await 完成后才重查 + 广播 + 提示（规范：广播必须在 DB 提交之后）。
   */
  async manageRestorePrivacy(): Promise<void> {
    const groupIds: number[] = []
    const bookIds: number[] = []
    for (const keyStr of Object.keys(this.checkLists)) {
      const key: number = Number(keyStr)
      if (!this.checkLists[key]) {
        continue
      }
      if (isGroupKey(key)) {
        groupIds.push(idOfKey(key))
      } else {
        bookIds.push(idOfKey(key))
      }
    }
    if (groupIds.length === 0 && bookIds.length === 0) {
      showMessage('请选择要恢复的内容')
      return
    }
    try {
      if (groupIds.length > 0) {
        await GroupMutation.setVisibleMany(groupIds, true)
      }
      // 书级隐藏（hide=1）才可 setHide(false)；hide=0 的隐私书是被隐藏分组带进来的，
      // 只能靠恢复分组（否则 setHide(false) 是空操作却报成功）。
      const directHideIds: number[] = []
      for (const bid of bookIds) {
        const hit: Books | undefined = this.bookList.find(
          (b: Books): boolean => (b.id ?? -1) === bid)
        if (hit === undefined || !hit.hide) {
          continue
        }
        const gid: number = hit.bookGroup ?? -1
        const groupHidden: boolean = gid > 0 && GroupStore.hiddenIds().indexOf(gid) >= 0
        // 分组隐藏的书，setHide(false) 不会让它回到正常书架 ⇒ 视为跳过，提示恢复分组
        if (!groupHidden) {
          directHideIds.push(bid)
        }
      }
      if (directHideIds.length > 0) {
        await BooksMutation.setHideMany(directHideIds, false)
      }
      const skipped: number = bookIds.length - directHideIds.length
      await this.refreshData()
      ShelfRefresh.structure()
      showMessage(skipped > 0 ? '已恢复；部分书籍由隐藏分组隐藏，请恢复对应分组' : '已恢复显示')
    } catch (e) {
      console.error('manageRestorePrivacy failed: ' + JSON.stringify(e))
      showMessage('恢复失败')
    }
  }

  //操作状态
  @State isMoveStatus:number = 0
  /**
   * 「移动至」弹窗（2026-10-12 改为**打开时新建 controller + 预取分组**）。
   *
   * 与 `BookInfoDialogs.openMoveGroupDialog()` 同款改动，理由也相同：
   * 弹窗的分组列表原本在它自己的 `aboutToAppear()` 里**异步**查，弹窗打开瞬间是空的
   * ⇒ 用户看到"分组要过一会儿才刷出来"（用户原话：「此时未分组还没被刷新出来，
   * 过一会儿才刷新出来」「我的建议是增加实时刷新联动，不要脱节」）。
   *
   * ⇒ 这里在 `open()` **之前** await 预取，经 `presetGroups` 传进弹窗，首帧即成型。
   * 同时符合规范 §4.4「参数动态更新无效 ⇒ 打开瞬间 new 一个新 controller」。
   */
  private bookMoveGroup: CustomDialogController | null = null
  private async openMoveGroup(): Promise<void> {
    const groups: BookGroups[] = await bookGroupUtil.prefetchGroups(this.currentIndex)
    const dlg = new CustomDialogController({
      builder: BookSelectGroupDialog({
        moveGroup: (): void => {
          setTimeout((): void => {
            this.refreshData()
          }, 500)
          this.bookMoveGroup?.close()
          this.bookMoveGroup = null
        },
        // ══════════════════════════════════════════════════════════════════════
        // 2026-10-12 九修：「取消」按钮点了没反应（用户反馈）
        // ══════════════════════════════════════════════════════════════════════
        // ── 根因 ──────────────────────────────────────────────────────────────
        //   `BookSelectGroupDialog` 的「取消」按钮**只调 `this.onClose()`**，
        //   自己不 close（见该文件 `:180-185`；`this.controller?.close()` 在
        //   `@CustomDialog` 子组件里是空操作 —— 这条已在 `RenameBookDialog` 上真机确认）。
        //   ⇒ **关闭动作完全依赖调用方传进来的 `onClose`**。
        //   书架 `BookInfoDialogs.openMoveGroupDialog()` 传了（`:552-556`），
        //   而**管理页这里原来根本没传 `onClose`** ⇒ 它取默认空实现
        //   （`BookSelectGroupDialog.ets:36-38` 的 `onClose: () => void = () => {}`）
        //   ⇒ 点「取消」什么都不发生。
        //
        // ── 为什么书架正常、只有管理页坏 ───────────────────────────────────────
        //   这正是「统一弹窗取消键」那一轮排查的**遗漏页**：当时改的是
        //   `BookInfoDialogs` / `FolderInfoDialog` / `BookManageDialog` 这些
        //   **弹窗宿主**，而管理页是**整页宿主**（`BookManagePage`），不在那批里。
        //   ⇒ 教训：统一规范落地时，**要把"整页宿主"也列进清单**，
        //     不能只扫文件名带 Dialog 的。
        //
        // ── 修法 ──────────────────────────────────────────────────────────────
        //   与书架逐字对齐：`onClose` 里**先真正 close 子弹窗** → 再清引用。
        //   （管理页是整页、背后没有父弹窗要恢复，所以不需要书架的 `childDialogClosed()`。）
        //   ⚠️ 顺序不能反：先置空引用就再也没有人能 close 它了 —— 那正是
        //     `BookInfoDialogs.ets:545-551` 记录过的 "只置空、根本没关" 的老坑。
        //
        //   ⚠️ 取消时**不调 `refreshData()`**：见 `openAddToBookList()` 处
        //     关于"取消不该清除勾选"的说明（九修同批修复）。
        onClose: (): void => {
          this.bookMoveGroup?.close()
          this.bookMoveGroup = null
        },
        // 新建分组成功后真开真关（2026-10-13，与书架 `BookInfoDialogs` 同款修复）：
        // 旧实现靠弹窗自己 `setTimeout → getGroupList()`，而那时实例已被 close 销毁
        // ⇒ 新分组不显示；且重开时 `presetGroups` 是创建瞬间的旧快照。
        onGroupCreated: (): void => {
          this.bookMoveGroup?.close()
          this.bookMoveGroup = null
          this.openMoveGroup().catch((e: Error): void => {
            console.error('openMoveGroup after create failed: ' + e.message)
          })
        },
        oldGroupId: this.bookTypeNumber,
        currentIndex: this.currentIndex,
        Ids: this.checkListNumber,
        isMoveStatus: this.isMoveStatus,
        presetGroups: groups
      }),
      height: 400,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      // 遮罩 / 返回键：与「取消」按钮同一条收尾路径。
      // ⚠️ 原来这里只有 `this.bookMoveGroup = null` —— **只置空、没 close**，
      //    与 `BookInfoDialogs` 修过的那个坑一模一样，本次一并补齐。
      cancel: (): void => {
        this.bookMoveGroup?.close()
        this.bookMoveGroup = null
      }
    })
    this.bookMoveGroup = dlg
    DialogHost.open(dlg)
  }

  //刷新数据方法
  //
  // ⚠️ 2026-10-12 十一修：**改为 async 并 await 三个 getter**。
  //   旧版裸调（不 await）⇒ 本方法同步返回时列表还是旧数据，调用方若紧接着读
  //   `bookList` 判定状态就会拿到旧值（`manageTop` 已改为走 `reloadListKeepSelection()`，
  //   本方法主要供删除/隐藏/取消等路径使用；这里同样 await 以保持一致语义）。
  //   ⚠️ 注意末尾 `dataMoveCheckList(false)` 会**清空勾选** —— 这是本方法的既定语义，
  //     "操作后要保留勾选"的路径请改用 `reloadListKeepSelection()`。
  async refreshData(): Promise<void> {
   if (PrivacyStore.isOn() && this.bookTypeNumber <= 2) {
     // 隐私根：隐藏分组树 + 隐私书列表，两套数据都要重查
     await this.getGroupList();
     await this.getBookList();
     this.dataMoveCheckList(false)
     this.dataCheckList()
     ShelfRefresh.structure()
     return
   }
   if (PrivacyStore.isOn() && this.bookTypeNumber >= 5) {
     // 隐私域子分组：本组隐藏子分组 + 本组隐私书（双数据源）
     await this.getGroupList();
     await this.getBookList();
     this.dataMoveCheckList(false)
     this.dataCheckList()
     ShelfRefresh.structure()
     return
   }
   switch (this.bookTypeNumber){
     case 1:
       await this.getGroupList();
       ShelfRefresh.groups()
       break;
       // 2026-10-25：`case 5`（书单）随书单功能删除
       default:
         await this.getBookList();
         // 2026-11-01：恢复广播（原来被注释）—— 删除/移动/隐藏后书架必须立即刷新，
         //   否则要退出重进甚至重启才看得到（用户反复反馈过的问题）。
         ShelfRefresh.books()
         break;
   }
   this.dataMoveCheckList(false)
   this.dataCheckList()
  }

  //将checkLists取key值转换为string[]
  dataCheckList(){
    const keys = Object.keys(this.checkLists)
      .filter(key => this.checkLists[Number(key)])
      .map(key => Number(key));
    // 2026-11-01：键空间已分段（分组正 / 书籍负），解码成纯 id 供既有操作复用
    const ids: number[] = []
    for (const k of keys) {
      ids.push(k < 0 ? -k : k)
    }
    this.checkListNumber = ids
    // 2026-11-01：清掉值为 false 的键（对 UI/分享无意义，长会话里只会越积越多）。
    //   ArkTS 禁止 `delete`（`arkts-no-delete`）⇒ 重建一个新对象。
    const pruned: Record<number, boolean> = {}
    for (const k of keys) {
      pruned[k] = true
    }
    this.checkLists = pruned
    // ★ 2026-10-25：勾选的**唯一收敛点**（单选/全选/刷新后回填都经过这里）
    //   ⇒ 碰一碰/隔空传送的选定快照在这里同步，三条分享路径选中的书必然一致。
    this.syncShareSelection()
  }
  //判断checkLists变化值当key的值为false移除当前值
  /** 2026-11-01：分组是否勾选（正数键） */
  private groupOn(gid: number): boolean {
    return this.checkLists[gKey(gid)] ?? false
  }

  /** 2026-11-01：书籍是否勾选（负数键；兼容旧的裸 id 写法） */
  private bookOn(bid: number): boolean {
    return (this.checkLists[bKey(bid)] ?? false) || (this.checkLists[bid] ?? false)
  }

  /** 2026-11-02：批量解散的模式选择弹窗（每次新建实例，参数不可动态更新） */
  private dissolveModeDialog: CustomDialogController | null = null

  /**
   * 2026-11-02：**批量解散**（书保留，归还各自上级分组）。
   * 规则（用户拍板）：所选分组里**任意一个有后代分组** ⇒ 先问「一起解散 / 子组保留」；
   * 全都无后代 ⇒ 直接按"保留子目录"（等价于只删本行、书升父级）。
   */
  /**
   * 2026-11-02 架构收敛 P1-3：**统一建树出口** —— 本页不再散落 `GroupTree.build(...)`。
   * 2026-11-10 真机验收修正：建树出口保留，但**严禁把本页列表灌进全局真源**。
   *
   * 旧实现 `GroupStore.apply(list)` 会用本页（可能**残缺**的）列表整体覆盖真源
   * `_groups/_tree/_hiddenIds` 并重算隐藏集合：
   * · 根批量页的列表只含**顶层**分组 ⇒ 隐藏子树里的 22 掉出 `hiddenIds`；
   * · 分享选集（currentSelection）的列表按域过滤 ⇒ 另一套残缺；
   * ⇒ 书架侧 `inHiddenTree(22)=false`（2 的页面里子分组行消失）且隐私可见性子句退化
   *   （22 页查不到书），直到下一次 `GroupStore.refresh()` 全量重读才"自愈"——
   *   正是真机"行/书交替消失又出现"的完整链路。
   * ⇒ 改为**纯函数** `GroupTree.build(list)`：本页行为逐字节不变（apply 之后 tree()
   *   本来就是拿同一份 list 建的树），只去掉对全局状态的副作用。
   * 全仓 `GroupStore.apply` 的外部调用点就此清零，真源唯一写口回到 `refresh()/apply()` 内部。
   */
  private treeOf(list: BookGroups[]): GroupTree {
    return GroupTree.build(list)
  }
  private async manageDissolve(): Promise<void> {
    const gids: number[] = []
    let hasDescendant: boolean = false
    // 2026-11-02 真机 bug：根目录批量页的 `bookGroups` **只含顶层分组**（无子节点），
    //   用它算 `subtreeIds` 恒为 1 ⇒ 一律走"子组保留"，三级窗永远不出现。
    //   ⇒ 判定必须查**全量分组**（与弹窗内口径一致）。
    const all: BookGroups[] = await BookGroupsDao.search()
    const tree: GroupTree = this.treeOf(all)
    for (const id of this.checkListNumber) {
      for (const g of all) {
        if ((g.groupId ?? -1) === id) {
          gids.push(id)
          if (tree.subtreeIds(id).length > 1) {
            hasDescendant = true
          }
          break
        }
      }
    }
    if (gids.length === 0) {
      showMessage('请选择分组')
      return
    }
    if (!hasDescendant) {
      this.runDissolve(gids, 'keepChildren')
      return
    }
    this.dissolveModeDialog = new CustomDialogController({
      builder: ThreeActionDialog({
        title: `解散 ${gids.length} 个分组`,
        hintPrimary: '一起解散：子分组内的书全部上提到上级分组',
        hintSecondary: '子组保留：子分组上提一级，书籍不受影响',
        primaryText: '一起解散',
        secondaryText: '子组保留',
        cancelText: '取消',
        onPrimary: (): void => { this.runDissolve(gids, 'collapse') },
        onSecondary: (): void => { this.runDissolve(gids, 'keepChildren') },
        onCancel: (): void => { this.dissolveModeDialog = null }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25
    })
    DialogHost.openIf(this.dissolveModeDialog)
  }

  private async runDissolve(gids: number[], mode: string): Promise<void> {
    try {
      // ── 2026-11-02 第 24 轮（D2+D3）：批量解散走 `dissolveGroups` ────────────────
      // 旧写法 for 循环 `dissolveGroup(gid, mode)` 有两个毛病：
      //   ① `dissolveGroup` 以前完全不发事件 ⇒ 解散后 S6 的"选中集失效"永远不触发；
      //   ② 现在它发事件了，若仍逐个调用就会 N 个分组发 N 次 ⇒ 违反 S8。
      // `dissolveGroups` = 逐个原子解散（各自预检/回滚）+ **最后只 emit 一次**。
      // 2026-11-03（A2）：走唯一写入口 dissolveMany（关掉底层 emit，由 afterChange 刷真源 + 只发一次）
      await GroupMutation.dissolveMany(gids, mode)
      showMessage(mode === 'collapse' ? '已解散（书籍已上提）' : '已解散（子分组已上提）')
      ShelfRefresh.books()
      ShelfRefresh.groups()
      this.pageInit().catch((e: Error): void => { console.error('[GRP] pageInit failed: ' + e.message) })
    } catch (e) {
      console.error('runDissolve failed: ' + JSON.stringify(e))
      showMessage('解散失败')
    }
  }

  /** 分组层级（沿 parentId 上溯，1 = 顶层） */
  private depthOfGroup(g: BookGroups): number {
    let d: number = 1
    let pid: number = g.parentId ?? 0
    let guard: number = 0
    while (pid !== 0 && guard < 12) {
      d++
      guard++
      let next: number = 0
      for (const x of this.bookGroups) {
        if ((x.groupId ?? -1) === pid) {
          next = x.parentId ?? 0
          break
        }
      }
      pid = next
    }
    return d
  }

  /**
   * 2026-11-01：(a) 由「子项勾选」反推父分组 —— 深的先算，保证祖先读到的是子级最新结果。
   * 规则：某分组下所有直属子分组 + 直属书**全部选中** ⇒ 该分组选中，否则取消。
   */
  private cascadeGroupSelection(): void {
    if (this.bookGroups.length === 0) {
      return
    }
    const ordered: BookGroups[] = this.bookGroups.slice()
    ordered.sort((a: BookGroups, b: BookGroups): number => this.depthOfGroup(b) - this.depthOfGroup(a))
    for (const g of ordered) {
      const gid: number = g.groupId ?? -1
      if (gid <= 0 || g.isSystem) {
        continue
      }
      let hasChild: boolean = false
      let allOn: boolean = true
      for (const c of this.bookGroups) {
        if ((c.parentId ?? 0) === gid && c.groupId !== undefined) {
          hasChild = true
          if (!this.groupOn(c.groupId)) {
            allOn = false
            break
          }
        }
      }
      if (allOn) {
        for (const b of this.bookList) {
          if ((b.bookGroup ?? 0) === gid) {
            hasChild = true
            if (!this.bookOn(b.id ?? -1)) {
              allOn = false
              break
            }
          }
        }
      }
      if (hasChild) {
        this.checkLists[gKey(gid)] = allOn
      }
    }
  }

  /** 2026-11-01：已选**本页可见**书籍数（子分组的书不铺开，故不在此计入） */
  private selectedBookCount(): number {
    let n: number = 0
    for (const b of this.bookList) {
      if (this.bookOn(b.id ?? -1)) {
        n++
      }
    }
    return n
  }

  /**
   * 已选**子分组**数（点分组 = 选中其整棵子树内的书，故单列显示）。
   *
   * 2026-11-03（Ⅱ-5，用户拍板）：**本分组自己不计入 y** —— 本分组那一步本质是
   * 「本页全选/反选 + 其全部书籍总和的显示」，它不是"被选中的一个子分组"。
   * 所以 z 只数**本页可见的子分组**（根级时即全部自定义顶层分组）。
   */
  private selectedGroupCount(): number {
    let n: number = 0
    for (const g of this.bookGroups) {
      const gid: number = g.groupId ?? -1
      if (gid > 0 && !g.isSystem && gid !== this.bookTypeNumber && this.groupOn(gid)) {
        n++
      }
    }
    return n
  }

  /** 本页所有可选对象是否都已选中（决定顶部全选图标） */
  private isEverythingSelected(): boolean {
    let any: boolean = false
    for (const g of this.bookGroups) {
      if (g.groupId !== undefined && !g.isSystem && g.groupId > 0) {
        any = true
        if (!this.groupOn(g.groupId)) {
          return false
        }
      }
    }
    for (const b of this.bookList) {
      any = true
      if (!this.bookOn(b.id ?? -1)) {
        return false
      }
    }
    return any
  }

  listenCheckList() {
    // 2026-11-01：先按树反推父分组，再同步数组与全选图标
    this.cascadeGroupSelection()
    // 级联改了 checkLists，但卡片勾选圈是在广播后回读的 ⇒ 必须发一次版本信号，
    // 否则"勾满子项后父卡片不亮"（真机日志：checkLists 已是 true，卡片仍不亮）
    bumpSelectionVersion()
    this.dataCheckList()
    this.selectIsAllTop()
    this.allCheck = this.isEverythingSelected()
  }
}

/**
 * 管理页底部操作按钮（2026-09-30 抽取；2026-10-12 适配 HdsTabs 页签栏）。
 *
 * 组成：symbol 图标 + 文字标签 + 独立 Q弹（`runJellyClick` 自驱 scale）+ 统一震动。
 * 抽成子组件是为了每个按钮有**独立的弹跳状态**（父组件用数组下标更新不触发 V1 渲染）。
 *
 * ══════════════════════════════════════════════════════════════════════════
 * 2026-10-12 二修：**尺寸与对齐改为对齐书架 `TabBuilder`（已成功的参照物）**
 * ══════════════════════════════════════════════════════════════════════════
 * 书架 `Index.ets:470-490`（真机验证过、不挤）的取值：
 *   · `SymbolGlyph.fontSize(24)`、`Text.fontSize(11)`、`Text.margin(5)`
 *   · 外层 `Flex(direction: Column, alignItems: Center, justifyContent: Center)`
 *   · 容器 `.width('100%').height('100%')`
 *
 * 本组件与之的**唯一实质差异**：多一个 `layoutWeight(1)` 由父 `Row` 给（等分宽度）。
 * ⇒ `width('100%')` 必须**删掉**：在 `layoutWeight` 已经决定宽度的前提下再声明
 *   `width('100%')`，宽度约束会与 flex 分配打架（复用旧代码留下的写法）。
 *   ⚠️ **2026-10-12 五修：这一条当时只写在注释里、代码没删，本次真机复核才发现**
 *   —— 上面「挤」的直接原因有两层：外层 `TabBar` 只有 284px（见 `manageFloatingStyle()`
 *   ④ 段），内层这里又让 5 项各自停在最小宽度。两层都要修，只修一层仍挤。
 *   真机证据（`devecocli ui layout --format json --mode full` 快照，临时 dump 已清理）：
 *   `TabBar` W=284、每项 W=33。
 * ⇒ 同时删掉上一版为"迁就栅格"而缩小的尺寸（22/11/2），**回到书架的 24/11/5**
 *   —— 既然容器语义已经对齐，尺寸就不该另行发明一套。
 */
@Component
struct ManageToolButton {
  icon: Resource = $r('sys.symbol.pin')
  label: string = ''
  /**
   * 图标尺寸（vp）。默认 24 = 书架 `TabBuilder` 的真机口径（手机现状，不许动）。
   * 2026-10-25 新增：平板/2in1 上由父级传 28（平板 dock 太小的补救，见 `dockIconSize()`）。
   */
  iconSize: number = 24
  /** 文字字号（vp）。默认 11 = 手机现状；平板/2in1 传 13。 */
  labelSize: number = 11
  onTap: () => void = (): void => {}
  @State jellyScale: number = 1

  build() {
    Column() {
      Flex({
        direction: FlexDirection.Column,
        alignItems: ItemAlign.Center,
        justifyContent: FlexAlign.Center
      }) {
        SymbolGlyph(this.icon)
          .fontSize(this.iconSize)
          .fontColor([ShelfColors.icon()])
          .scale({ x: this.jellyScale, y: this.jellyScale })
        Text(this.label)
          .fontSize(this.labelSize)
          .fontColor(ShelfColors.icon())
          .margin({ top: 5 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
    }
    // ⚠️ 2026-10-12 五修：**这里不能写 `.width('100%')`**（本次真机复核时删掉的）。
    //   本组件的宽度由父 `Row` 的 `.layoutWeight(1)` 分配（等分 5 份）。
    //   若这里再声明 `width('100%')`，宽度约束会与 flex 分配打架：
    //   5 个各按父宽 100% 参与测量，最终每项停在**最小内容宽**
    //   —— 真机 dump 实测每项 33px（`Row` 宽 204px / 5 项的最小宽度之和），
    //      正是"5 个图标挤成一团"的直接来源。
    //   （旧代码的注释早已写明「必须删掉」，但代码里一直没删，本次补齐。）
    //   真机原始数据（当时用 `devecocli ui layout --format json --mode full` 取的，临时
    //   dump 文件已清理，结论记录在 `docs/底部手势区贯通-排查记录.md` 同款排查流程里）：
    //     TabBar   W=284（应满宽 1320）；Row W=204；每项 W=33。
    //
    // 2026-10-12 六修（垂直居中）：**用 `.justifyContent(FlexAlign.Center)`，
    //   绝不能加 `.margin({ top: 4 })`**。这一条是踩过坑后按真机数据定的：
    //
    //   书架 `Index.ets:488` 确实写了 `.margin({ top: 4 })`，但**不能照抄到这里** ——
    //   书架的 Column 是"内容自适应高度 + 顶部留 4vp"；而**本组件**的 Column 处在
    //   `Row` 的 `layoutWeight(1)` 分配格子里、且被 `.height('100%')` 拉满，
    //   此时 `.margin({top:4})` 的 4vp 会**叠加在 100% 高度之外** ⇒ 整个盒子被下推
    //   4vp 并溢出父格子。真机 dump 实测（同一次会话的快照）：
    //     Row          y 2551 -> 2714
    //     item Column  y 2564 -> 2727   ← 底边 2727 与 TabBar 底边齐平（溢出，被裁）
    //     icon 2575->2656 / text 2672->2716 ⇒ 内容中心 2645.5，比 TabBar 中心 2632.5
    //                                         **低 13px**（肉眼就是"整体下沉"）
    //   ⇒ 去掉 margin，改回 `justifyContent(FlexAlign.Center)`，
    //     让"图标+文字"这组内容在**满高盒子内**真正垂直居中。
    //   ✅ 修后真机复核（同密度 3.375）：三个按钮的墨迹中心 2631 / 2633 / 2633.5，
    //      药丸中心 2632 ⇒ **居中误差 ≤1px**；各按钮墨迹都在 2567..2695 区间。
    //
    //   ⚠️ 同批去掉标签 `.fontWeight(500)`：书架用默认字重，字重会改变文字行盒高度，
    //      使内容整体高度与书架不同 ⇒ 居中落点也不同。
    //   ⚠️ 回退：把下面两行换成 `.margin({ top: 4 }).height('100%')`
    //      即回到"整体下沉 13px"的中间态。
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      Haptics.tap()
      runJellyClick((v: number) => {
        this.jellyScale = v
      })
      this.onTap()
    })
  }
}

