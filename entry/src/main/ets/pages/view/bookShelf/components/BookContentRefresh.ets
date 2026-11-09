/**
 * @author 2008
 * @datetime 2024/7/23 12:18
 * @className: BookContentRefresh
 */
import { GroupEvents, GroupChangedListener, GroupChangedPayload } from '../../../../common/group/GroupEvents'
import { showMessage } from '../../../../componets/common/promptShow'
import { CountLabel } from '../../../../common/shelf/CountLabel'
import RefreshComponent from '../../../../componets/common/RefreshComponent'
import BookFolder from '../BookFolder'
// 2026-10-25：书单功能整体删除（用户口径「书单功能早就没了，能删就删了吧」）
//   ⇒ 原来的 `import WorksBookLists from '../Shelf/WorksBookLists'` 一并移除。
import BookContent from './BookContent'
// 「返回分组列表」悬浮按钮（2026-10-21）：震动 + Q弹 + 玻璃材质
import { Haptics } from '../../../../common/utils/Haptics'
import UiMotion, { runJellyClick } from '../../../../common/utils/UiMotion'
import ImmersiveMaterialUtil from '../../../../common/utils/ImmersiveMaterialUtil'
import { NightMode } from '../../../../common/utils/NightMode'
import { ThemeStorageKey } from '../../../../common/constants/Theme'
import { ThemeItem } from '../../../../common/model/Theme'
// ── 2026-11-01 多级分组：左下角常驻「新建分组」按钮（复用现有弹窗与动效）──────────
import addBookTypeDialog, { AddGroupChannel } from '../../../../componets/common/addBookTypeDialog'
import { BookGroups } from '../../../../database/entities/BookGroups'
import { Books } from '../../../../database/entities/Books'
import BooksDao from '../../../../database/dao/BooksDao'
import FolderInfoDialog from './dialog/FolderInfoDialog'
import FolderCard, { FolderCell } from './FolderCard'
import BookGroupsDao from '../../../../database/dao/BookGroupsDao'
import bookGroupUtils from '../../../../common/utils/bookGroupUtils'
import { GroupMutation } from '../../../../common/group/GroupMutation'
import { GroupTree } from '../../../../common/group/GroupTree'
import { FilteredTree } from '../../../../common/group/FilteredTree'
import { GroupStore } from '../../../../common/group/GroupStore'
import ShelfPrefs from '../../../../common/utils/ShelfPrefs'
import { resolveCoverSource, resolveBookCover } from '../../../../common/utils/CoverSource'
// P4-U1（2026-11-02）：分组+书籍同域滚动的双轨开关
// 2026-11-02 第 25 轮（P3 弹窗收口）：所有弹窗打开统一走唯一出口 DialogHost
import { DialogHost } from '../../../../common/dialog/DialogHost'
import { PrivacyMode } from '../../../../common/privacy/PrivacyMode'
import { PrivacyExitConfirmDialog } from './dialog/PrivacyExitConfirmDialog'
import { ShelfRefresh } from '../../../../common/shelf/ShelfRefresh';
import { groupCardKeyOf } from '../../../../common/group/GroupCardKey';

/** 路径条上的一格（2026-11-01）：id=1 的「分组」是虚拟根，其余是真实分组 */
interface PathChip {
  id: number
  name: string
}

@Component
export default struct BookContentRefresh {
  @State @Watch('changeRefreshing')isRefreshing: boolean = false
  // 2026-10-25：`BOOK_IS_BOOK_WORKS_BOOK_LIST`（书单刷新键）随书单功能删除
  /** 「分组 / 全部 / 未分组 / 本地」那一栏的**实测高度**（`GroupType` 上报）——用于给列表让位 */
  @StorageLink('shelfGroupRowH') shelfGroupRowH: number = 0
  @State counter: number = 0
  @State RefreshingTitle: string = '松开刷新'
  @Prop currentIndex: number = 0
  @Link EXHIBIT: string
  @Link GROUP: string
  @Prop searchValue: string
  @Link @Watch('onFolderChanged') bookTypeNumber:number
  /**
   * 「最近」chip 状态（2026-10-19 四修新增）。
   *
   * 用 `@StorageLink` 直连而不是 @Prop 逐层透传：它的真实载体是 AppStorage
   * （`SHELF_RECENT_CHIP`），排序面板（在分组管理弹窗里）也会改它，
   * 那条链路不经过本组件 ⇒ 只有 AppStorage 能保证三处看到同一个值。
   */
  @StorageLink('SHELF_RECENT_CHIP') onRecentChip: boolean = true
  /**
   * 当前所在分组的名字（2026-10-21 新增）。
   *
   * 用于「返回分组列表」悬浮按钮上显示"我在哪个分组"。
   * 由 `GroupType` 在切档 / 查完分组列表后写入 AppStorage；
   * 空串 = 不在任何具体分组内（最近 / 全部 / 分组列表页）。
   */
  @StorageLink('SHELF_CURRENT_GROUP_NAME') currentGroupName: string = ''
  /** 「返回分组列表」按钮的 Q弹缩放（规范 §1 三件套） */
  @State backScale: number = 1
  // ── 2026-11-01 多级分组：左下角「新建分组」按钮 ──────────────────────────
  /** 「+」按钮 Q弹缩放 */
  @State addScale: number = 1
  /** 新建分组的输入通道（与 `addBookTypeDialog` 共用 AppStorage key） */
  @StorageLink(AddGroupChannel.KEY_TEXT) newGroupName: string = ''
  // ── 2026-11-01 多级分组：路径条 + 子分组行 ─────────────────────────────
  /** 当前路径（首格是虚拟根「分组」id=1，后面是真实分组，根 → 当前） */
  @State pathChips: PathChip[] = []
  /** 当前分组的直属子分组（进入父组后以横滑卡片行展示） */
  @State childGroups: BookGroups[] = []
  /** 子分组卡片 2×2 预览用的书（每组最多 2 本） */
  @State childPreviews: Books[] = []
  /** 请求序号：异步重算的竞态保护（旧请求返回时丢弃） */
  private folderToken: number = 0
  // 2026-11-01：分组/书籍刷新广播 → 当前页重算（修「删除/新建子分组后不实时刷新」）
  @State @Watch('onShelfRefresh') groupRefreshing: number = 0
  @State @Watch('onShelfRefresh') bookRefreshing: number = 0
  /**
   * 2026-11-03（双轨收口）：由 `GroupEvents` 事件驱动刷新（替代 AppStorage 计数器 + @StorageLink）。
   * 语义不变：意图命中就把 tick 加一 ⇒ 上面的 `@Watch` 回调照旧触发重查。
   */
  private shelfListener: GroupChangedListener = (p: GroupChangedPayload): void => {
    if (p.refreshGroups) { this.groupRefreshing++ }
    if (p.refreshBooks) { this.bookRefreshing++ }
  }

  private onShelfRefresh(): void {
    this.onFolderChanged()
  }
  // ── 2026-11-01：长按任意层级的子分组 → 与主栏同款分组弹窗 ──────────────────
  @State dialogGroupData: BookGroups = new BookGroups()
  // 2026-11-04（P4b 批 C-3）：原 `groupInfoDialog` 字段已删 —— 宿主化后打开时 new、关闭走 closeCurrent()

  private openChildGroupDialog(g: BookGroups): void {
    this.dialogGroupData = g
    DialogHost.open(new CustomDialogController({
      builder: FolderInfoDialog({
        itemData: this.dialogGroupData,
        cancel: (): void => {
          DialogHost.closeCurrent()
        },
        reopen: (): void => {
          this.onFolderChanged()
        }
      }),
      autoCancel: true,
      width: '100%',
      alignment: DialogAlignment.Bottom,
      offset: { dx: 0, dy: -10 },
      customStyle: false,
      cornerRadius: 20,
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }

  /**
   * 退出隐私模式确认（2026-11-09 P3，退出双通道②的确认框）。
   * 用通用输入弹窗件 commonInputDialog 太重；这里直接 DialogHost 打开一个
   * 双按钮确认卡（结构对齐隐私解锁层/素材操作窗的轻确认样式）。
   */
  private confirmExitPrivacy(): void {
    DialogHost.open(new CustomDialogController({
      builder: PrivacyExitConfirmDialog({
        onConfirm: (): void => {
          DialogHost.closeCurrent()
          PrivacyMode.exit()
          showMessage('已退出隐私模式')
        },
        onCancel: (): void => {
          DialogHost.closeCurrent()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      width: '80%',
      cornerRadius: 20,
      customStyle: false,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      cancel: (): void => {
        DialogHost.closeCurrent()
      }
    }))
  }
  /** 新建分组时的父级（0 = 根级；分组内新建 = 当前分组 id） */
  private newGroupParentId: number = 0
  @State checkGroup:Record<number, boolean> = {}
  /** 主题主色（悬浮按钮实底用） */
  @StorageProp(ThemeStorageKey.THEME) theme: ThemeItem = {} as ThemeItem
  /** 底部安全区实测高（悬浮按钮让位用，见 dockContentEndOffset） */
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0

  // ⚠️ 2026-11-02 第 25 轮（D9 清理）：删掉了 `shouldShowBackToGroups()`（+ 上方 12 行判定注释）。
  //   它是 2026-10-21「返回分组列表」悬浮按钮的显示条件，2026-11-01 面包屑上线后
  //   **再没有任何调用点**（MCP `check` 一直报 `6133: declared but never read`）。
  //   判定条件本身已由面包屑的渲染条件承担（`bookTypeNumber > 2 && !onRecentChip`，见 build()）。

  /**
   * 返回分组列表。
   *
   * 语义 = 回到「分组」系统单元那一页（`bookTypeNumber = 1`），
   * 与点顶栏「分组」chip **完全等价**（走 `SHELF_CHIP_STEP` 不行，那是±1 偏移；
   * 这里直接广播一个"跳到分组页"的请求，由 `GroupType` 落到 `onChipClicked(2)`）。
   */
  private backToGroupList(): void {
    Haptics.tap()
    runJellyClick((v: number) => {
      this.backScale = v
    })
    // 2 = 「分组」chip 的下标（`chipLabels()` = ['最近','全部','分组']）
    // 隐私域没有 chip 导航：面包屑根格直接回隐私根（全部隐私书 + 隐藏分组树）。
    if (this.privacyModeOn) {
      this.bookTypeNumber = 2
      return
    }
    AppStorage.setOrCreate<number>('SHELF_CHIP_GOTO', 2)
  }
  changeRefreshing(){
    if (this.isRefreshing) {
      switch (this.bookTypeNumber){
        case 1:
          ShelfRefresh.groups()
          break;
        // 2026-10-25：`case 5`（书单）随书单功能一起删除
        default:
          ShelfRefresh.books()
          break
      }
    }
  }
  /**
   * 左下角常驻「新建分组」按钮（2026-11-01）。
   * 只在分组卡片页显示（`bookTypeNumber === 1` 且不在「最近」态）。
   * 风格与「返回分组列表」胶囊完全同源：主题主色实底 + 圆角 18 + Q弹 + `clickEffect`。
   */
  @Builder
  addGroupButton() {
    Row() {
      SymbolGlyph($r('sys.symbol.plus_circle'))
        .fontSize(20)
        .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#FFFFFF'])
    }
    // 2026-11-01：固定 38×38 正圆（原 left12/right14 非对称 padding 会拉成椭圆）
    .width(38)
    .height(38)
    .justifyContent(FlexAlign.Center)
    .borderRadius(19)
    .backgroundColor(this.theme.mainColor)
    .scale({ x: this.addScale, y: this.addScale })
    .clickEffect(UiMotion.CLICK)
    .onClick(() => {
      this.openAddGroupDialog(0)
    })
  }

  /** 新建分组弹窗（复用 `addBookTypeDialog`：拒空名/重名，与「移动至」同款材质与动效） */
  // 2026-11-04（P4b 批 C-3）：原 `addGroupDialog` 字段（初始化器里 new）已删 ——
  //   宿主化后每次打开时 new、关闭走 DialogHost.closeCurrent()；`keepOpen` 契约不变。

  private openAddGroupDialog(parentId: number = 0): void {
    this.newGroupParentId = parentId
    Haptics.tap()
    runJellyClick((v: number) => {
      this.addScale = v
    })
    this.newGroupName = ''
    DialogHost.open(new CustomDialogController({
      builder: addBookTypeDialog({
        // 2026-11-01：连续创建 —— 保存后弹窗不关闭，方便一次建多个分组
        //   （addBookTypeDialog 自带 keepOpen 契约：确定后调 confirm 但不关自己）
        keepOpen: true,
        cancel: (): void => {
          DialogHost.closeCurrent()
        },
        confirm: (): void => {
          this.createGroupFromDialog()
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 20,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST)
    }))
  }

  /** 确认新建：空名/同级重名拦截 → `addGroup(parentId)` → 广播刷新 + 重算路径 */
  private async createGroupFromDialog(): Promise<void> {
    const name: string = (this.newGroupName ?? '').trim()
    if (name === '') {
      showMessage('分组名称不能为空')
      return
    }
    const parentId: number = this.newGroupParentId
    const groups: BookGroups[] = await BookGroupsDao.search({ type: this.currentIndex })
    for (const g of groups) {
      if (!g.isSystem && (g.parentId ?? 0) === parentId && (g.groupName ?? '').trim() === name) {
        showMessage(`已存${name}分组`)
        return
      }
    }
    const ng: BookGroups = new BookGroups()
    ng.groupName = name
    ng.groupType = this.currentIndex
    ng.parentId = parentId
    // 2026-11-03（A2b）：走唯一写入口（刷真源 + 发一次结构事件）；
    // 原来裸调 addGroup 只写库，读真源的页面要重进才看得到新分组
    await GroupMutation.createGroup(ng)
    this.newGroupName = ''
    ShelfRefresh.groups()
    await this.onFolderChanged()
    showMessage(`已添加${name}分组`)
  }

  // ── 2026-11-01 多级分组：路径条 / 子分组行 ──────────────────────────────
  aboutToAppear(): void {
    GroupEvents.subscribe(this.shelfListener)
    this.onFolderChanged()
  }

  /**
   * 层级变化：重算路径条 + 直属子分组。
   * 触发：① `bookTypeNumber` 变化（@Watch）；② 新建分组后手动调用。
   * 口径：`bookTypeNumber <= 1`（分组根 / 全部）或「最近」态 ⇒ 清空。
   */
  /**
   * 层级变化：重算路径条 + 直属子分组。
   * 触发：① `bookTypeNumber` 变化（@Watch）；② 新建分组后手动调用；③ 进/出隐私域。
   *
   * ── 2026-11-10 域态（设计 §3/§4 的"隐藏分组树"）─────────────────────────────
   * 正常域：`bookTypeNumber <= 2 / 最近` ⇒ 清空；否则显示 `show=true` 的子分组。
   * 隐私域：`bookTypeNumber <= 2` 是**隐私根**（不是清空）——
   *   · 根层列出 `show=false` 的顶层隐藏分组；
   *   · 进入隐藏分组后继续列出 `show=false` 的直属子分组；
   *   · 书籍列表由 BookContent 按 `scope='privacy'` 查（hide=1 OR 隐藏子树）。
   */
  private async onFolderChanged(): Promise<void> {
    const id: number = this.bookTypeNumber
    const privacyRoot: boolean = this.privacyModeOn && id <= 2
    // 2026-11-01：async 竞态保护 —— 快速进出/连点时，旧请求可能后返回并覆盖新页数据
    //   （真机偶发"进入分组即时看不到子分组"，就是旧请求把 childGroups 清空了）
    const token: number = ++this.folderToken
    if (!privacyRoot && (id <= 2 || this.onRecentChip)) {
      this.pathChips = []
      this.childGroups = []
      this.childPreviews = []
      return
    }
    try {
      const all: BookGroups[] = await BookGroupsDao.search({ type: this.currentIndex })
      if (token !== this.folderToken) {
        return
      }
      const tree: GroupTree = FilteredTree.build(all)
      this.tree = tree
      let chips: PathChip[] = []
      let groupParent: number = id
      if (privacyRoot) {
        chips = [{ id: 2, name: this.privacyTitle }]
        groupParent = 0
      } else {
        const path: BookGroups[] = tree.pathOf(id)
        chips = [{
          id: this.privacyModeOn ? 2 : 1,
          name: this.privacyModeOn ? this.privacyTitle : '分组'
        }]
        for (const g of path) {
          if (g.groupId !== undefined) {
            chips.push({ id: g.groupId, name: g.groupName })
          }
        }
      }
      // 域过滤：正常域显示 show=true；隐私域显示**隐藏子树**（含父隐藏、自身仍 show=true 的子分组）。
      const childGroupsRaw: BookGroups[] = tree.childrenOf(groupParent)
        .filter((g: BookGroups): boolean => this.privacyModeOn ? this.inHiddenTree(g) : !!g.show)
      // 2026-11-01：剔除孤儿分组（父级缺失/自环），避免子分组行里出现重复同名行
      const childGroups: BookGroups[] = childGroupsRaw.filter((g: BookGroups): boolean => !tree.isOrphan(g))
      const childIds: number[] = []
      for (const g of childGroups) {
        if (g.groupId !== undefined) {
          // 2026-11-01：连同**后代分组**一起预取 —— 四宫格要能透视到孙目录里的书
          for (const sid of tree.subtreeIds(g.groupId)) {
            if (childIds.indexOf(sid) < 0) {
              childIds.push(sid)
            }
          }
        }
      }
      const scope = this.privacyModeOn ? 'privacy' : 'normal'
      const previews: Books[] = childIds.length > 0
        ? await BooksDao.queryPreviewByGroups(childIds, 2, ShelfPrefs.getSortKey(),
          ShelfPrefs.getSortDir() === 1, scope) : []
      // 2026-11-02 第 26 轮（真机取证修）：**子分组卡片的「共N本」必须现算** ─────────────
      // 计数与列表同 WHERE（域参数一致）；旧实现读 `book_groups.bookIds` 陈旧列。
      try {
        await bookGroupUtils.fillRealBookIds(childGroups, this.currentIndex, scope)
      } catch (e) {
        console.error('fillRealBookIds(childGroups) failed: ' + JSON.stringify(e))
      }
      if (token !== this.folderToken) {
        return
      }
      this.pathChips = chips
      this.childGroups = childGroups
      this.childPreviews = previews
      // 兼容既有字段（「返回分组列表」胶囊已被路径条取代，但该键仍被其它地方读写）
      AppStorage.setOrCreate<string>('SHELF_CURRENT_GROUP_NAME',
        privacyRoot ? '' : (chips.length > 1 ? chips[chips.length - 1].name : ''))
    } catch (e) {
      this.pathChips = []
      this.childGroups = []
      this.childPreviews = []
      console.error('onFolderChanged failed: ' + JSON.stringify(e))
    }
  }

  /** 跳到某个分组（路径条 / 子分组行共用）；只改 bookTypeNumber，不动 GROUP */
  private jumpToFolder(id: number): void {
    if (id <= 0 || id === this.bookTypeNumber) {
      return
    }
    Haptics.tap()
    this.bookTypeNumber = id
  }

  /** 子分组宫格列数：与书籍宫格同源（2026-11-01） */
  @StorageProp('currentBreakpoint') currentBreakpoint: string = 'sm'
  @StorageProp(ShelfPrefs.KEY_GRID_COLUMNS_STORAGE) userGridColumns: number = 0
  /**
   * 隐私域会话态订阅（2026-11-09 复查补）：底部「退出隐私模式」面包屑的显隐
   * 读 `PrivacyStore.isOn()`，方法调用框架不追踪 ⇒ 必须订阅本键才能进/出域时
   * 立即显隐（渲染只读观察态，同 GroupType.chip 教训）。
   */
  @StorageProp('privacyModeOn') privacyModeOn: boolean = false
  /** 隐私域标题（面包屑根格显示；改名实时刷新） */
  @StorageProp('privacyTitle') @Watch('onPrivacyTitleChanged') privacyTitle: string = '隐私模式'

  /** 隐私域改名 ⇒ 面包屑根格文字同步（pathChips 是快照，不会自动跟着 @StorageProp 变） */
  onPrivacyTitleChanged(): void {
    if (this.privacyModeOn && this.pathChips.length > 0 && this.pathChips[0].id === 2) {
      const next: PathChip[] = this.pathChips.slice()
      next[0].name = this.privacyTitle
      this.pathChips = next
    }
  }
  private folderColumns(): number {
    return ShelfPrefs.effectiveColumns(this.userGridColumns, this.currentBreakpoint)
  }

  // ══ P4-U1（2026-11-02 第 23 轮）：分组网格 → 书籍列表的**头** ═════════════════
  /** 本页是否有子分组宫格（= 要不要把它当列表头）。
   *  条件与旧实现逐字一致（2026-11-01 那条 `if`），只是提成方法给两处复用：
   *  "是否单独渲染" 与 "是否作为 header 传下去" 必须是**同一个布尔**，否则开关切换时会两份都渲染/都不渲染。 */
  private hasChildGrid(): boolean {
    // 正常域：进入分组后才有子分组宫格；隐私域：根层（bookTypeNumber<=2）也要展示隐藏分组树。
    return !this.onRecentChip
      && (this.bookTypeNumber > 2 || this.privacyModeOn)
      && this.childGroups.length > 0
  }

  /**
   * 子分组宫格（2026-11-01 布局：子分组在前、书籍在后；列数与书籍宫格同源）。
   *
   * @param inListHeader true = 作为书籍 `List` 的 `ListItemGroup.header` 渲染。
   *   此时左右内边距必须归 0：`BookContent` 的 `List` 自带 `.margin({left:20,right:20})`
   *   （`BookContent.ets:754-757`），若再叠旧的 10 ⇒ 分组卡片比书籍多缩进 10vp。
   *   归 0 后分组卡片与书籍格子**左右边界严格对齐**（这是 header 方案能取到的最小偏差：
   *   header 永远住在 List 的内容盒里，物理上不可能比 List 的 margin 更靠外）。
   */
  @Builder childGroupGrid(inListHeader: boolean) {
    GridRow({ columns: this.folderColumns() }) {
      ForEach(this.childGroups, (g: BookGroups) => {
        GridCol() {
          this.childFolderCard(g)
        }
        // ── 2026-11-02 第 26 轮（U2b 修复）：key 必须带上**计数** ──────────────────
        // 真机现象（dev-verify `2026-11-05-C-signoff/20-U2-after-confirm.json`）：
        //   把「恶汉」从「1」移到「111」后，正在看的「1」里 **111 卡片仍是「共1本」**，
        //   重新进入「1」才变「共2本」。
        // 根因：数据其实刷新了（`onShelfRefresh → onFolderChanged → fillRealBookIds` 都跑过），
        //   但 ForEach 只用 `groupId` 当 key ⇒ 行没被重建；而 `BookGroups` 是普通类
        //   （字段变更不是 @State 可观测）⇒ 卡片停在旧文案。
        // 工程内已有正确样板：`BookFolder.keyOf()` 的 key 里带了 `bookIds?.length`。
        // 修法：把"可见性 + 计数"拼进 key ⇒ 数字一变就重建该行，其余行照常复用。
      }, (g: BookGroups) => groupCardKeyOf(g, 'cf'))
    }
    .width('100%')
    .padding({
      left: inListHeader ? 0 : 10,
      right: inListHeader ? 0 : 10,
      top: 8,
      bottom: 4
    })
  }

  /** 当前分组的树快照（供子卡片算格子 / 面包屑 `pathOf` 用） */
  private tree: GroupTree | null = null

  /** 是否在隐藏子树内（隐私域的分组可见性；父隐藏时自身 show 仍可能为 true） */
  private inHiddenTree(g: BookGroups): boolean {
    const gid: number = g.groupId ?? -1
    return gid > 0 && GroupStore.hiddenIds().indexOf(gid) >= 0
  }

  /** 子分组卡片的 2×2 格子：子分组在前（三层叠）、书在后（真实封面），最多 4 格 */
  private cellsOf(g: BookGroups): FolderCell[] {
    const out: FolderCell[] = []
    const gid: number = g.groupId ?? -1
    if (this.tree !== null) {
      for (const k of this.tree.childrenOf(gid)) {
        const visible = this.privacyModeOn ? this.inHiddenTree(k) : !!k.show
        if (!visible || out.length >= 4) {
          continue
        }
        // 子分组没有自定义封面时给默认封面（新建链路未写 coverUrl ⇒ 首层空白）
        const c: ResourceStr | null = resolveCoverSource(k.coverUrl ?? '')
        out.push({ isFolder: true, cover: c !== null ? c : $rawfile('cover_defaults/c1.svg') })
      }
    }
    // ⚠️ 2026-11-05（用户真机）：**只取本组直属书**，不再"逐层透视"。
    //   用户原话：「1 里面有一本直属书、一个分组 2，2 里面又有分组 3，此时 1 的宫格会显示
    //     2/3/直属书，这不对，宫格预览只显示下一级」。
    //   旧实现用 `subtreeBooksOf()`（本组 + 全部后代的书）⇒ 孙分组的书被穿进爷卡片，
    //   卡片上看到的和点进去的列表对不上。现在与副标题 `childCountLabel` 同口径：
    //   子分组看 `tree.childrenOf`（直接子级），书看 `childBooksOf`（bookGroup === 本组）。
    for (const b of this.childBooksOf(g)) {
      if (out.length >= 4) {
        break
      }
      // 2026-11-01：解析不到封面时必须回退**默认书封面** ——
      //   真机证据：11 的四宫格只显示 1 张（子分组默认封面），2 本书是空底色，
      //   因为 resolveBookCover 返回 '' 而这里没有兜底（根层 cellsOf 有兜底，子层漏了）。
      // resolveBookCover 返回 ResourceStr（可能是 $r 资源，也可能是路径字符串）
      const cov: ResourceStr = resolveBookCover(b)
      const empty: boolean = typeof cov === 'string' && (cov as string).length === 0
      const cellCover: ResourceStr = empty ? $r('app.media.icon_book_default_cover_one') : cov
      out.push({ isFolder: false, cover: cellCover })
    }
    return out
  }

  // 2026-11-05：`subtreeBooksOf()`（子树透视取书）**已删除** ——
  //   宫格预览口径改为"只看下一级"（见 `cellsOf` 里的注释），它已无调用者。
  //   若将来又要"穿透预览"，先回来看用户这条口径：
  //   「1 里面有一本直属书、一个分组 2，2 里面又有分组 3 …宫格预览只显示下一级」。

  /** 子分组卡片：统一组件 role='card'（与主栏同源） */
  @Builder
  childFolderCard(g: BookGroups) {
    Column({ space: 4 }) {
      FolderCard({
        role: 'card',
        title: g.groupName,
        cells: this.cellsOf(g),
        onTap: (): void => {
          if (g.groupId !== undefined) {
            this.jumpToFolder(g.groupId)
          }
        },
        onLongPress: (): void => {
          Haptics.tap()
          this.openChildGroupDialog(g)
        }
      })
      // 2026-11-02：被隐藏的分组在名称前显示"眼睛关闭"图标（谁隐藏谁标，子级不再额外标）
      if (!g.show) {
        Row({ space: 2 }) {
          SymbolGlyph($r('sys.symbol.eye_slash')).fontSize(12).fontColor(['rgb(174,174,174)'])
          Text('已隐藏').fontSize(11).fontColor('rgb(174,174,174)')
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
      }
      // 2026-11-01：子层卡片补计数（真机实测：根层有「共N本 · M个分组」，子层只有名字）
      Text(this.childCountLabel(g))
        .fontSize(12)
        .fontColor('rgb(174,174,174)')
        .fontWeight(500)
        .textAlign(TextAlign.Center)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
  }

  /** 子分组卡片副标题：直属书数 + **该分组的直属子分组数**（与根层 countLabel 同口径） */
  private childCountLabel(g: BookGroups): string {
    const books: number = g.bookIds?.length ?? 0
    // 2026-11-01 修正：不能用 this.childGroups（那只是"当前目录"的子级），
    //   要用整棵树取该分组自己的子级，否则孙目录不会被计入（真机：11 有子目录 111 却只显示共1本）
    const kids: number = (g.groupId !== undefined && this.tree !== null)
      ? this.tree.childrenOf(g.groupId).length : 0
    return CountLabel.groupCard(books, kids)
  }
  private childBooksOf(g: BookGroups): Books[] {
    const out: Books[] = []
    for (const b of this.childPreviews) {
      if ((b.bookGroup ?? 0) === (g.groupId ?? -1)) {
        out.push(b)
      }
    }
    return out
  }

  /** 子分组格子：只有真实书封面；没有就是空（淡底色块），不再回退默认封面/自身封面 */
  private childCellCover(g: BookGroups, i: number): string {
    const list: Books[] = this.childBooksOf(g)
    if (i < list.length) {
      const c: ResourceStr | null = resolveCoverSource(list[i].coverUrl ?? '')
      if (c !== null) {
        return c as string
      }
    }
    return ''
  }

  @Builder
  childCell(g: BookGroups, i: number) {
    Stack() {
      if (this.childCellCover(g, i).length > 0) {
        Image(this.childCellCover(g, i))
          .width('100%').height('100%').borderRadius(4).draggable(false)
      } else {
        Row()
          .width('100%').height('100%').borderRadius(4)
          .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.04)')
      }
    }
    .layoutWeight(1)
    .height('100%')
  }

  /** 旧实现（保留可回退，不再调用） */
  @Builder
  childFolderCardOld(g: BookGroups) {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width('100%').height('100%').borderRadius(10)
          .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.05)' : 'rgba(0,0,0,0.03)')
          .border({
            width: 1,
            color: NightMode.isDarkSurface() ? 'rgba(255,255,255,0.12)' : 'rgba(0,0,0,0.08)'
          })
        Column({ space: 3 }) {
          Row({ space: 3 }) {
            this.childCell(g, 0)
            this.childCell(g, 1)
          }
          .layoutWeight(1)
          .width('100%')

          Row({ space: 3 }) {
            this.childCell(g, 2)
            this.childCell(g, 3)
          }
          .layoutWeight(1)
          .width('100%')
        }
        .width('100%')
        .height('100%')
        .padding(5)
      }
      .width('100%')
      .aspectRatio(0.72)
      .clip(true)

      Text(g.groupName)
        .fontSize(15).fontWeight(700).maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .padding({ left: 6, right: 6, top: 4, bottom: 8 })
    .gesture(
      LongPressGesture({ repeat: false, duration: 500 })
        .onAction(() => {
          Haptics.tap()
          this.openChildGroupDialog(g)
        }))
    .onClick(() => {
      if (g.groupId !== undefined) {
        this.jumpToFolder(g.groupId)
      }
    })
  }

  /** 面包屑文案：`分组/父组/子组`（首段是虚拟根「分组」） */
  private pathText(): string {
    const names: string[] = []
    for (const p of this.pathChips) {
      names.push(p.name)
    }
    return names.join('/')
  }

  /** 面包屑点击：回上一级；已在根级分组时回分组列表 */
  private backOneLevel(): void {
    const n: number = this.pathChips.length
    if (n <= 2) {
      this.backToGroupList()
      return
    }
    const target: PathChip = this.pathChips[n - 2]
    Haptics.tap()
    this.bookTypeNumber = target.id
  }

  /** 路径条左侧「+」：在当前分组下新建子分组 */
  private openAddSubGroup(): void {
    this.openAddGroupDialog(this.bookTypeNumber)
  }

  aboutToDisappear(): void {
    GroupEvents.unsubscribe(this.shelfListener)
  }

  build() {
    // ★★ 2026-10-21 三修：**「返回分组列表」按钮移出 `Refresh`** ★★
    // 用户反馈：「我下划刷新，这个按钮也会跟着被下滑，能固定吗」。
    // 根因：按钮原来在 `Refresh` 的**内容区**里（Refresh{ Stack{ 列表 + 按钮 } }），
    //   而 `Refresh` 下拉时会把整个内容区往下平移 ⇒ 按钮跟着走。
    // ⇒ 结构对调：`Stack{ Refresh{ 列表 } + 按钮 }`
    //   按钮成为 Refresh 的**兄弟节点**、叠在上层 ⇒ 下拉刷新时纹丝不动。
    //   `alignContent: BottomEnd` 仍让按钮贴右下；`Refresh` 自己撑满。
    Stack({ alignContent: Alignment.BottomEnd }) {
      Refresh({ refreshing: $$this.isRefreshing, builder: this.refreshComponent }) {
      // ★★ 2026-10-19 四修：**「最近」chip 必须无视 bookTypeNumber 的分流** ★★
      //
      // 用户反馈：「依次点击全部、分组、最近，最近显示的还是**分组这一页**…
      //   最近代表的是**全部书籍**的最近阅读排序。所以无论从哪里回到最近，
      //   最近里面都是全部书籍的按照最近阅读排序的。」
      //
      // 根因：这里的分流**只看 `bookTypeNumber`**：
      //   · 点「分组」⇒ `bookTypeNumber = 分组.groupId`（=1）；
      //   · 再点「最近」⇒ 只把 `onRecentChip` 置 true，而 **`bookTypeNumber` 仍是 1**
      //     （正确，因为我们特意不让它被哨兵值污染，见 `GroupType.RECENT_CHIP_ID` 注释）；
      //   ⇒ `bookTypeNumber === 1` 命中 ⇒ 渲染 `BookFolder`（分组卡片页）⇒ 用户看到"分组这一页"。
      //
      // 修法：把「最近」态**优先于**所有 `bookTypeNumber` 分支判断 ——
      //   「最近」的定义就是"全部书 + 最近阅读排序"，与当前停在哪个分组无关。
      // ══ 主体内容（用 Stack 包住，以便叠加「返回分组列表」悬浮按钮）════════════
      // ★ 2026-10-21 二修：按钮改到**右侧**（用户：「显示效果非常好，但是应该放在右侧」）
      //   ⇒ Stack 对齐改成 `BottomEnd`，按钮只给 `right` 外边距。
        Column() {
          // ── 2026-11-01 多层级排版：子分组宫格在前（左对齐、与书籍同列数），书在后 ──
          // ★ P4-U1（2026-11-02 第 23 轮）双轨：开关打开时这块**不再**当兄弟节点排版，
          //   而是作为书籍 List 的 header 传下去（`childGroupGrid(true)`）——
          //   否则网格不自带滚动、书在自己的 List 里滚 ⇒ 分组钉死、书单独滑（U1 割裂）。
          // 2026-11-03（Ⅱ-3）：开关已删 —— 子分组宫格固定走"作为列表头"（下方 useHeaderInList），本分支为死代码

          if (this.onRecentChip) {
            BookContent({
              currentIndex: this.currentIndex,
              // 「最近」恒查全部书（bookGroup=2 = 不加分组条件）。
              // `BookContent.buildQueryParams()` 内部对 onRecentChip 也会再兜一次，
              // 这里显式传 2 是为了让**本层判断**也自洽，不依赖子组件的二次兜底。
              bookTypeNumber: 2,
              EXHIBIT: this.EXHIBIT,
              searchValue: this.searchValue
            })
          // 2026-11-01：去掉 `!== 5` 哨兵 —— 书单功能已删，但真实分组 id 可能正好是 5，
          //   旧判断会把该分组误判成"书单页"⇒ 面包屑变了、页面却还停在分组卡片页。
          } else if (this.bookTypeNumber !== 1 || this.privacyModeOn) {
            BookContent({
              currentIndex:this.currentIndex,
              // 隐私域根（bookTypeNumber<=2）统一按「全部隐私书」查（bookGroup=2）
              bookTypeNumber: this.privacyModeOn && this.bookTypeNumber <= 2
                ? 2 : this.bookTypeNumber,
              EXHIBIT: this.EXHIBIT,
              searchValue: this.searchValue,
              // 2026-11-01：本分组有子分组时（哪怕空的），不显示"暂无书籍"空态
              hasChildGroups: this.childGroups.length > 0,
              // ── P4-U1 双轨（2026-11-02）：分组网格作为列表头 ⇒ 与书籍同域滚动 ──
              // ⚠️ 父级侧**必须**是箭头函数闭包，不能写 `header: this.childGroupGrid`
              //   （`ReaderPage3.ets:1051` 与 `ReaderSettingDialog.ets:23` 都记了这条）。
              useHeaderInList: this.hasChildGrid(),
              header: (): void => {
                this.childGroupGrid(true)
              }
            })
          } else {
            Scroll() {
              Column() {
                // 2026-10-25：书单（`bookTypeNumber === 5`）分支整块删除 —— 书单功能下线，
                //   这里只剩「分组卡片页」一种。
                BookFolder({
                  EXHIBIT: this.EXHIBIT,
                  currentIndex:this.currentIndex,
                  // 2026-10-13：分组卡片改成"点了**直接切到该分组**"（用户不再要半屏 sheet）
                  // ⇒ 子组件必须能写回这两个状态，故传 @Link（链尾 @Prop 是单向副本，写不生效）。
                  GROUP: this.GROUP,
                  bookTypeNumber: this.bookTypeNumber
                })
              }
              .padding({ left: 10, right: 10, bottom: 30 })
            }
            .scrollBar(BarState.Off)
            // ★ 2026-10-25 官方 UX 自检 2.1.5.3.3「滑动过界反馈动效一致性」修复：
            //   `scroll.d.ts`「Default value: **EdgeEffect.None**」⇒ 分组卡片页的滚动容器
            //   是 `Scroll`（书架主列表才是 `List`，默认 Spring），不写就没有越界反馈。
            .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          }
        }
        .width('100%')
        .height('100%')
      }
      .width('100%')
      .height('100%')
      // ⚠️ 2026-10-21：这两个回调属于 `Refresh`（`onStateChange`/`onRefreshing` 是
      //   RefreshAttribute 的方法），**必须挂在 Refresh 的修饰链上**，
      //   不能跟着按钮一起留在外层（挂到 Stack 上会报
      //   `Property 'onStateChange' does not exist on type 'StackAttribute'`）。
      //   下面这段原来在文件末尾、紧跟 `.margin({top:0})`，本次结构对调时一并搬回这里。
      .onStateChange((refreshStatus: RefreshStatus) => {
        if (refreshStatus === 1 || refreshStatus === 2) {
          this.RefreshingTitle = '松开刷新'
        } else {
          this.RefreshingTitle = '刷新中...'
        }
      })
      .onRefreshing(() => {
        setTimeout(() => {
          this.counter++
          this.isRefreshing = false
        }, 1000)
        showMessage('刷新成功')
      })

      // ── 多级面包屑（2026-11-01 用户定稿）────────────────────────────────────
      //  · **一个按钮**、**右侧对齐**（与旧「返回分组列表」胶囊同位置、同尺寸风格）；
      //  · 左侧保留返回 symbol（`chevron_left`），用户第一眼就知道"这是返回"；
      //  · 路径用 `/` 分隔（Windows 地址栏观感），超长省略；
      //  · 点击 = 回上一级；已经在根级分组（如 `分组/开心`）时 = 回分组列表。
      //  · 左侧「+」仍是"在当前分组下新建子分组"（与面包屑分离，避免多按钮语义混淆）。
      // 2026-11-01：只在"真正的分组"里显示。全部(2)/最近 都是**大类**（与分组同级），
      //   不是分组 ⇒ 不显示「+新建子分组」和面包屑。
      if (this.bookTypeNumber > 2 && !this.onRecentChip) {
        Row({ space: 8 }) {
          if (!this.privacyModeOn) {
            Row() {
              SymbolGlyph($r('sys.symbol.plus_circle'))
                .fontSize(20)
                .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#FFFFFF'])
            }
            .padding({ left: 10, right: 12, top: 8, bottom: 8 })
            .width(38)
            .height(38)
            .justifyContent(FlexAlign.Center)
            .padding(0)
            .borderRadius(19)
            .backgroundColor(this.theme.mainColor)
            .scale({ x: this.addScale, y: this.addScale })
            .clickEffect(UiMotion.CLICK)
            .onClick(() => {
              this.openAddSubGroup()
            })
          }

          Blank()

          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(16)
              .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#FFFFFF'])
            Text(this.pathText())
              .fontSize(13)
              .fontWeight(500)
              .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .constraintSize({ maxWidth: '70%' })
          .padding({ left: 12, right: 14, top: 8, bottom: 8 })
          .height(38)
          .borderRadius(18)
          .backgroundColor(this.theme.mainColor)
          .clickEffect(UiMotion.CLICK)
          .onClick(() => {
            this.backOneLevel()
          })
          .margin({ right: 20 })
        }
        .width('100%')
        .padding({ left: 20 })
        .margin({ bottom: ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight) })
      }
      // ── 2026-11-01：分组卡片页左下角常驻「新建分组」─────────────────────────
      //  与外层 Stack 的 `BottomEnd` 对齐协作：整行铺满 + 左对齐 ⇒ 按钮贴左下；
      //  `HitTestMode.Transparent` 让空白区域的触摸仍能落到下面的列表上。
      if (this.bookTypeNumber === 1 && !this.onRecentChip && !this.privacyModeOn) {
        Row() {
          this.addGroupButton()
        }
        .width('100%')
        .justifyContent(FlexAlign.Start)
        .padding({ left: 20 })
        .margin({ bottom: ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight) })
        .hitTestBehavior(HitTestMode.Transparent)
      }
      // ── 2026-11-09：隐私域「退出隐私模式」面包屑（P3，设计 §4 退出双通道②）──────
      // 贴右下（Stack BottomEnd）；点击弹确认框 ⇒ PrivacyMode.exit() 回正常域。
      // 2026-11-10 真机验收修：只在隐私**根**显示。子分组里已有「隐私模式/2」路径面包屑
      // 占同一位置，两者叠在一起会互相盖住（实拍 `10-hidden-group.png` 只剩退出文案）。
      // 子分组退出走更多弹窗的「退出隐私模式」；返回根后本面包屑重新出现。
      if (this.privacyModeOn && this.bookTypeNumber <= 2) {
        Row() {
          Row({ space: 6 }) {
            SymbolGlyph($r('sys.symbol.eye'))
              .fontSize(16)
              .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#FFFFFF'])
            Text('退出隐私模式')
              .fontSize(13)
              .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#FFFFFF')
          }
          .padding({ left: 14, right: 14, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor(this.theme.mainColor)
          .onClick(() => {
            Haptics.tap();
            this.confirmExitPrivacy()
          })
        }
        .width('100%')
        .justifyContent(FlexAlign.End)
        .padding({ right: 20 })
        .margin({ bottom: ImmersiveMaterialUtil.dockContentEndOffset(this.bottomRectHeight) })
        .hitTestBehavior(HitTestMode.Transparent)
      }
    }
    .width('100%')
    .height('100%')
    // ── 给「分组 / 全部 / 未分组 / 本地」那一栏让位（2026-09-23）──────────────────
    // ★ 2026-10-11：groupTypeComponent 改文档流（不再浮在 Tabs 上），不再需要让位
    //   ⇒ top 固定 0（让本组件内容紧贴 groupTypeComponent 之下）。
    .margin({
      top: 0
    })
  }
  @Builder
  refreshComponent() {
    RefreshComponent({
      RefreshingTitle: this.RefreshingTitle,
    })
  }
}




