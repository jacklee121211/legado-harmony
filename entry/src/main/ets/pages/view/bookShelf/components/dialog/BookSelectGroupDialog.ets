/**
 * @author 2008
 * @datetime 2024/7/25 13:44
 * @className: BookSelectGroupDialog
 * 移动分组弹窗
 */
import CommonConstants from '../../../../../common/constants/CommonConstants'
import { BooksMutation } from '../../../../../common/books/BooksMutation'
import { Haptics } from '../../../../../common/utils/Haptics';
import PaddingConstants from '../../../../../common/constants/PaddingConstants'
// 2026-11-02 第 24 轮：隐藏/恢复显示改走唯一写入口（那条路才会发 GroupEvents）
import { GroupMutation } from '../../../../../common/group/GroupMutation'
import addBookTypeDialog, { AddGroupChannel } from '../../../../../componets/common/addBookTypeDialog'
import { showMessage } from '../../../../../componets/common/promptShow'
import TitleContentDialog from '../../../../../componets/common/TitleContentDialog'
// 三选项确认框（2026-10-22 新增）：分组管理模式下点分组 → 删除 / 解散 / 取消
import ThreeActionDialog from '../../../../../componets/common/ThreeActionDialog'
import { DialogHost } from '../../../../../common/dialog/DialogHost'
import FourActionDialog from '../../../../../componets/common/FourActionDialog'
import BookGroupsDao from '../../../../../database/dao/BookGroupsDao'
// 2026-10-22 分组管理「删除」需要取组内书籍 id + 逐本删除（见 doDeleteGroup）
import BooksDao from '../../../../../database/dao/BooksDao'
import { BookGroups } from '../../../../../database/entities/BookGroups'
import ImmersiveMaterialUtil, { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil'
import { NightMode, ShelfColors } from '../../../../../common/utils/NightMode'
import { PrivacyLock } from '../../../../../common/privacy/PrivacyLock'
import { PrivacyUnlockDialog } from './PrivacyUnlockDialog'
import UiMotion from '../../../../../common/utils/UiMotion'
import { GroupTree } from '../../../../../common/group/GroupTree'
import { FilteredTree } from '../../../../../common/group/FilteredTree'
import { ShelfRefresh } from '../../../../../common/shelf/ShelfRefresh';

/** 树形列表的一行（2026-11-01 多级分组） */
interface GroupRow {
  group: BookGroups
  depth: number
  hasChildren: boolean
  expanded: boolean
}

@Component
@CustomDialog
export default struct BookSelectGroupDialog{
  oldGroupId?:number
  controller?: CustomDialogController
  currentIndex:number = 0
  Ids:number|number[] = 0
  isMoveStatus:number = 0
  /**
   * **分组管理模式**（2026-10-22 新增，用户需求第 1 条）。
   *
   * ── 用户原话 ──────────────────────────────────────────────────────────────
   * 「用户在分组状态下，也就是三段开关的分组开关下，点击更多，在书籍导入/批量管理之下
   *   应该增加一个分组管理，点击之后进入移动至分组的弹窗，虽然我们复用移动至分组的弹窗，
   *   但是和移动至分组不一样，我们的弹窗是分组管理，里面有默认的未分组，还有新建分组，
   *   这个和移动至分组很像，但是我们因为没有选定书籍，所以我们点击除了未分组以外的
   *   其他分组，都是弹窗询问是否删除或者解散该分组，该弹窗有三个选项，删除，解散，取消，
   *   删除顾名思义是包含书籍全删除，解散则是解散分组书籍保留，和现有逻辑应该相同。」
   *
   * ── 与「移动至分组」的差异（三处，其余全部复用）───────────────────────────
   *   ① 标题：「移动分组」→「分组管理」；
   *   ② 「未分组」格：移动模式下点它 = 把书移到未分组；本模式下**点击无反馈**
   *      （未分组不是 `book_groups` 里的真实行，没有可删除/解散的实体）；
   *   ③ 其余分组格：移动模式下点它 = 移到该组；本模式下点它 = 弹三选一
   *      （删除 / 解散 / 取消）。
   * 新建分组（「+」格）、列表预取、新建后的真开真关重开 —— **完全共用**。
   */
  isManageMode: boolean = false
  /**
   * **移动「分组本身」模式**（2026-11-01 多级分组新增）。
   *
   * 与「移动书籍」的差异：点目标 = 把这个分组挂到目标分组下（改 `parentId`），
   * 而不是把组内书搬过去。目标为 0（根目录）时挂回顶层。
   * 传 `disabledIds`（自身 + 子孙）让那些行不可选，避免把父组拖进自己的子树。
   */
  isMoveGroupNode: boolean = false
  disabledIds: number[] = []
  moveGroupNode: (targetId: number, targetName: string) => void = () => {
  }
  moveGroup:Function = ()=>{

  }
  /**
   * 本弹窗被取消（取消按钮/遮罩）时通知父级 —— 子退父进（2026-10-01 统一联动规范）。
   * 注意：moveGroup（确认移动完成）**不**走这里 —— 移动完成后父弹窗保持关闭。
   */
  onClose: () => void = () => {

  }
  /**
   * **新建分组成功后**通知调用方（2026-10-13 新增，修「新建分组后移动分组弹窗里看不到新组」）。
   *
   * ── 为什么必须交给调用方重开 ─────────────────────────────────────────────
   * 点「+」时本弹窗已经 `this.controller?.close()`（见 `title()` builder 的 v3.21 出规则），
   * 而旧实现是在 `onAccept()` 里 `setTimeout(500) → this.getGroupList()` 自刷新 ——
   * 那 500ms 之后组件实例**已经被销毁**，`this.groupList = ...` 写在一个死实例上，
   * 界面当然不会变。更糟的是重开时 `aboutToAppear` 又会用
   * `presetGroups`（**创建瞬间的旧快照**，里面没有新组）把列表覆盖回去。
   *
   * ⇒ 现在：由**持有 controller 的调用方** `close → 重新预取分组 → new controller → open`，
   *    与工程已确立的"真开真关"完全一致（`BookInfoDialogs.openMoveGroupDialog` 等）。
   * 未传（null）时保持旧行为（自刷新 + 自己 open），不影响其它宿主。
   */
  onGroupCreated: (() => void) | null = null
  /** 书架书列表重查信号（2026-10-12）：自动解散分组时同时广播，让书的 bookGroup 变化落到界面 */
  /**
   * **父级预取好的分组列表**（2026-10-12 新增，修用户反馈的"未分组过一会儿才刷新出来"）。
   *
   * ── 症状与根因 ────────────────────────────────────────────────────────────
   * 用户原话：「用户把111放在自定义分组1之后，进入自定义分组1，长按菜单-移动至，
   *   此时未分组还没被刷新出来，过一会儿才刷新出来」。
   * 根因是本弹窗的内容靠 `aboutToAppear()` 里的**异步** `getGroupList()` 填充：
   * ```
   * aboutToAppear(): void {
   *   this.getGroupList()          // 异步，不 await
   * }
   * getGroupList(){
   *   BookGroupsDao.search({...}).then((val)=>{ this.groupList = val })   // 几百 ms 后才到
   * }
   * ```
   * ⇒ 弹窗**打开的瞬间 `groupList` 是空的**，网格里只剩「未分组」和「+」两个格子，
   *   其余分组要等查询回来才"跳"出来 —— 这就是用户看到的"脱节"。
   *
   * ── 修法 ──────────────────────────────────────────────────────────────────
   * 调用方（`BookInfoDialogs.openMoveGroupDialog()` / `BookManagePage.openMoveGroup()`）
   * 在 `controller.open()` **之前** `await` 把分组查好，经本字段传入
   * ⇒ 弹窗首帧就拿到完整列表，不再有异步空窗期。
   * `aboutToAppear` 保留 `getGroupList()` 只作为**兜底**（未传时仍能工作）。
   *
   * ⚠️ 传的是**创建瞬间的数组引用**；弹窗内只读不写（本弹窗不改分组数据）。
   *    这与规范 §4.4「参数动态更新无效 ⇒ 打开瞬间 new 一个新 controller」一致 ——
   *    调用方本来就是"每次打开都新建"，所以快照天然是当次最新。
   */
  presetGroups: BookGroups[] | null = null
  /**
   * 卡片背板：**调用方已通过 `CustomDialogControllerOptions.systemMaterial` 提供材质**
   * ⇒ 第二个参数传 `true`，内容层让出背景把材质透出来（2026-09-22）。
   * 详见 `MaterialColumnModifier` 的注释与根 `Column` 处的说明。
   */
  private surface: MaterialColumnModifier = new MaterialColumnModifier(NightMode.isDarkSurface() ? ShelfColors.card() : Color.White, true)
  aboutToAppear(): void {
    // ★ 2026-10-12：优先用**父级预取好的列表**（首帧就有内容，不再"过一会儿才刷出来"）。
    // ★ 2026-11-02 第 26 轮（A④ **G5 根上加固**）：用 presets 铺完首帧后**再后台重查一次**。
    //   为什么必须补这一步：`presetGroups` 是**创建瞬间的快照**，一旦这个弹窗被"重开/重建"
    //   （同一个 controller 再 open、页面重建后重新 new），`aboutToAppear` 会再跑一遍，
    //   但读到的仍是**那份旧快照** ⇒ 界面上永远缺上次之后新建的分组。
    //   真机实证（`_dsh_shots/2026-11-04-g5-probe/g5-jsapp.log`）：
    //     23:49:06.740 创建成功 → 23:49:06.745 又一条 `[PROBE-DLG] presetLen=20`
    //     （同一条日志里书籍数已 20→21）⇒ 重建 + 旧快照 = G5。
    //   那一版已把"重建"这条路堵掉（改走连续创建通道），但**快照模式本身还在**：
    //   只要将来有任何新路径触发重建，同一个 bug 就会换个入口复发 ⇒ 这里一次性根治：
    //   先出首帧（不闪），随后异步重查覆盖 → 旧快照最多活一帧。
    if (this.presetGroups !== null) {
      this.groupList = this.presetGroups
      this.rebuildRows()
      // 2026-11-02 第 26 轮（B⑦）：「移动分组本身」模式**默认全部展开**（见 expandAllForGroupMove 注释）
      this.expandAllForGroupMove()
      // 后台重查（不 await、不改首帧体验）；失败只打日志，列表保持 presets 内容
      this.getGroupList()
    } else {
      this.getGroupList()
    }
  }

  @State groupList:BookGroups[] = []
  // ── 2026-11-01 多级分组：树形展示（官方 FAQ「如何实现简单列表折叠和展开」方案二）──
  /** 已展开的父分组 id */
  @State expandedIds: number[] = []
  /** 当前可见行（已按展开状态拍平，带缩进 depth） */
  @State rows: GroupRow[] = []

  /**
   * 树缓存（2026-11-03 A4）：**不是** `@State` —— 它只服务渲染期的同步计算，
   * 不需要触发重绘；`treeFp` 是它的失效指纹（见 `treeNow()`）。
   */
  private treeCache: GroupTree | null = null
  private treeFp: string = ''

  getGroupList(){
    BookGroupsDao.search({
      type:this.currentIndex
    }).then((val)=>{
      this.groupList = val
      this.rebuildRows()
      // 2026-11-02 第 26 轮（B⑦）：重查完成后同样保持"移动分组本身"的全展开
      this.expandAllForGroupMove()
    })
  }

  /**
   * 2026-11-02 第 26 轮（B⑦）：**「移动分组本身」模式默认把整棵树全部展开**。
   *
   * ── 为什么（真机证据 + 产品理由）────────────────────────────────────────────
   * 真机（`2026-11-13-chevron-v3`，探针 v3）证明：在这个模式里点行尾箭头，
   * `toggleExpand` 确实执行了（`[GRP-EXPAND] rowsLen=4->7`）、`build` 也重建了
   * （`[GRP-BUILD] rows=7`），但 **`[GRP-ROW]` 一条都没打** ⇒ 子行没被交给 builder
   * （而同一条 ForEach 在"书籍移动至"模式下同样操作会正常出子行）。
   * 该渲染怪象定位成本很高（已悬置，见 docs `§19.2`），但它导致一个**实际功能不可达**：
   * 「把一个子分组移进同级的另一个分组」必须先把父级展开才能看到目标。
   *
   * ⇒ 从产品角度更合理的做法：**这个模式本来就该显示完整层级**（用户是在选"层级目标"，
   *   不是在看某一层），所以默认把所有「有子分组的分组」全部展开，
   *   用户不需要点箭头也能看到全部候选。这样既绕开了该渲染怪象，也改善可发现性。
   *
   * ⚠️ 只对本模式生效；「移动书籍」「分组管理」保持原行为（默认收起，按需展开）。
   */
  private expandAllForGroupMove(): void {
    if (!this.isMoveGroupNode) {
      return
    }
    const tree: GroupTree = this.treeNow(this.groupList)
    const ids: number[] = []
    for (const g of this.groupList) {
      const gid: number = g.groupId ?? -1
      if (gid > 0 && ids.indexOf(gid) < 0 && tree.childrenOf(gid).length > 0) {
        ids.push(gid)
      }
    }
    this.expandedIds = ids
    this.rebuildRows()
  }

  /**
   * 统一取树（2026-11-03 A4）：**本文件内只保留一个 `GroupTree.build` 调用点**。
   *
   * 改造前本文件有 4 处各自 `GroupTree.build(this.groupList)`
   * （`expandAllForGroupMove` / `pathLabel` / `toggleExpand` / `rebuildRows`），
   * 而 `pathLabel` 是**每行渲染都调**的 ⇒ 一次列表渲染会重复建树 N 次。
   *
   * 缓存判据用"指纹"而不是数组引用：`GroupStore` 的分组对象可能在**引用不变**的情况下被就地改
   * （例如移动分组时改 `parentId`），只比对引用会拿到过期树。指纹 = 影响树形与路径的字段
   * （`groupId` / `parentId` / `groupName`）——21 个分组的字符串拼接成本远低于重建整棵树。
   */
  private treeNow(list: BookGroups[]): GroupTree {
    let fp: string = ''
    for (const g of list) {
      fp += (g.groupId ?? 0) + ':' + (g.parentId ?? 0) + ':' + (g.groupName ?? '') + ';'
    }
    if (this.treeCache === null || fp !== this.treeFp) {
      this.treeCache = FilteredTree.build(list)
      this.treeFp = fp
    }
    return this.treeCache
  }

  /** 分组的来源路径（`分组/父/子`），与面包屑同源；用于行内第二行灰字 */
  private pathLabel(id: number): string {
    if (id <= 1) {
      return ''
    }
    const tree: GroupTree = this.treeNow(this.groupList)
    const path: BookGroups[] = tree.pathOf(id)
    const names: string[] = ['根目录']
    for (const g of path) {
      names.push(g.groupName)
    }
    return names.join('/')
  }

  private isExpanded(id: number): boolean {
    return this.expandedIds.indexOf(id) >= 0
  }

  private toggleExpand(id: number): void {
    Haptics.tap()
    const i: number = this.expandedIds.indexOf(id)
    if (i >= 0) {
      this.expandedIds.splice(i, 1)
    } else {
      // 2026-11-01 修「点展开后整条消失」：嵌套分组只有在**所有祖先都展开**时才可达；
      // 只把自身加入 expandedIds，重建时从根走不到它 ⇒ 该行从弹窗里消失。
      // 展开时把祖先链一并展开（`pathOf` 已含自身）。
      const tree: GroupTree = this.treeNow(this.groupList)
      for (const a of tree.pathOf(id)) {
        if (a.groupId !== undefined && this.expandedIds.indexOf(a.groupId) < 0) {
          this.expandedIds.push(a.groupId)
        }
      }
    }
    this.expandedIds = this.expandedIds.slice()
    this.rebuildRows()
  }

  /** 把分组树按"已展开"拍平成可见行（递归 + 缩进） */
  private rebuildRows(): void {
    const tree: GroupTree = this.treeNow(this.groupList)
    const out: GroupRow[] = []
    // 2026-11-01：孤儿行过滤 —— 父分组不在本次列表里（被隐藏/已删）时，
    //   GroupTree 会把它当根级返回，导致"移动至"里凭空多出一个同名根分组（真机 212 现象）。
    const known: number[] = []
    for (const g of this.groupList) {
      if (g.groupId !== undefined) {
        known.push(g.groupId)
      }
    }
    const walk = (parentId: number, depth: number): void => {
      for (const g of tree.childrenOf(parentId)) {
        if (g.isSystem) {
          continue
        }
        if (!this.isManageMode && !g.show) {
          continue
        }
        // 父级缺失 ⇒ 跳过（避免以"根级"身份重复出现）
        const pid: number = g.parentId ?? 0
        if (pid !== 0 && known.indexOf(pid) < 0) {
          continue
        }
        const kids: BookGroups[] = tree.childrenOf(g.groupId ?? -1)
          .filter((c: BookGroups): boolean => !c.isSystem && (this.isManageMode || c.show))
        const id: number = g.groupId ?? -1
        const expanded: boolean = this.isExpanded(id)
        out.push({ group: g, depth: depth, hasChildren: kids.length > 0, expanded: expanded })
        if (expanded && kids.length > 0) {
          walk(id, depth + 1)
        }
      }
    }
    walk(0, 0)
    this.rows = out
  }

  // ── 2026-11-01 树形行（官方 FAQ 方案二：列表 + 展开/折叠）──────────────────

  /** 「根目录」固定行（仅"移动分组本身"时出现）：把分组挂回顶层 */
  @Builder
  rootRow() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.folder'))
        .fontSize(18)
        .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#000000'])
      Text('根目录（分组列表）').fontSize(14).maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Blank()
    }
    .width('100%')
    .height(46)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(ShelfColors.chip())
    .onClick(() => {
      if (this.isManageMode) {
        return
      }
      Haptics.tap()
      this.moveGroupNode(0, '根目录')
    })
    .margin({ bottom: PaddingConstants.PADDING_16 })
  }

  /** 「未分组」固定行（移动书籍时出现） */
  @Builder
  ungroupedRow() {
    Row({ space: 8 }) {
      SymbolGlyph($r('sys.symbol.folder'))
        .fontSize(18)
        .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#000000'])
      Text('未分组').fontSize(14).maxLines(1)
      Blank()
    }
    .width('100%')
    .height(46)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(ShelfColors.chip())
    .onClick(() => {
      // 分组管理模式：「未分组」不是实体，点击完全无反馈（2026-10-22 用户拍板）
      if (this.isManageMode) {
        return
      }
      Haptics.tap()
      this.moveGroupId = 3
      this.moveTitle = '未分组'
      DialogHost.openIf(this.clickBookTypeDialog)
    })
    .margin({ bottom: PaddingConstants.PADDING_16 })
  }

  /** 「+ 新建分组」固定行（与旧「+」格同语义） */
  @Builder
  addRow() {
    Row({ space: 8 }) {
      Image($r('app.media.add')).width(22)
      Text('新建分组').fontSize(14)
      Blank()
    }
    .width('100%')
    .height(46)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(ShelfColors.chip())
    .onClick(() => {
      Haptics.tap()
      // ── 2026-11-02 第 26 轮（G5 修复）：**两种模式统一走「连续创建 + 当场重查」** ─────
      // 旧行为分两条路：
      //   · 管理模式 ⇒ `openManageAddTypeDialog()`（父窗不关 + 建完 `getGroupListAsync()` 重查）
      //   · 移动模式 ⇒ `this.addBookType`（子进父退；确定后 `onAccept()` 再重开父弹窗）
      // 移动模式那条是 G5 的病根：重开的父窗带的是**打开时的 `presetGroups` 旧快照**，
      // 里面没有刚建的分组 ⇒ 列表永远不显示新组（滚到底也没有），关掉重开才出现。
      // 真机探针证据（PID 4603，`2026-11-04-g5-probe/g5-jsapp.log`）：
      //   23:49:06.740 `TagInfo 创建成功`
      //   23:49:06.745 `[PROBE-DLG] presetNull=false presetLen=20 …`  ← 建组后 3ms **又创建了一次父弹窗**，快照仍是 20 条
      //   且全程没有 `[GRP-CREATE]` ⇒ 走的不是 `createGroupKeepOpen`
      // ⇒ 对齐管理模式（注释 2026-11-01 就想对齐，当时只把 `close+open` 换成 `openIf`，没换 controller）。
      this.openManageAddTypeDialog()
    })
  }

  /** 树形一行：缩进 + 展开箭头 + 名称 */
  @Builder
  groupRow(row: GroupRow) {
    Row({ space: 6 }) {
      Row().width(row.depth * 14)
      // 2026-11-01：左侧只留缩进；展开箭头移到**行尾**（独立热区），不再抢行点击
      Row().width(16)
      Row({ space: 6 }) {
        SymbolGlyph($r('sys.symbol.folder'))
          .fontSize(18)
          .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : '#000000'])
        Column({ space: 2 }) {
          Text(row.group.groupName).fontSize(14).fontWeight(600).maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // 来源路径（用户要求：每个分组名下面显示「分组/父/子」）
          Text(this.pathLabel(row.group.groupId ?? -1))
            .fontSize(11)
            .fontColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.55)' : 'rgba(0,0,0,0.45)')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (this.disabledIds.indexOf(row.group.groupId ?? -1) >= 0) {
          Text('不可选').fontSize(11).fontColor('rgb(174,174,174)')
        }
        // 2026-11-01：标出"当前所在分组"，点它是展开而不是选中
        if (this.oldGroupId === (row.group.groupId ?? -1)) {
          Text('当前').fontSize(11).fontColor('rgb(174,174,174)')
        }
        // ⚠️ 2026-11-05（用户真机 BUG①）：「被隐藏的分组在分组管理的树状中没有 eye 图标」
        //   —— 分组管理（`isManageMode`）会把隐藏分组也列出来（L308 的过滤条件刻意放行），
        //   但这一行原来只画 文件夹/名称/路径/箭头，**看不出哪一行是隐藏的**。
        //   口径与 `groupTypePanel` 一致（SDK 符号表核实过，不猜）：
        //     `sys.symbol.eye` = 睁眼 = 未隐藏；`sys.symbol.eye_slash` = 闭眼 = 已隐藏。
        //   只在分组管理里画（移动至/移动分组用不到这层信息，画了反而挤）。
        if (this.isManageMode) {
          SymbolGlyph(row.group.show ? $r('sys.symbol.eye') : $r('sys.symbol.eye_slash'))
            .fontSize(16)
            .fontColor([row.group.show
              ? (NightMode.isDarkSurface() ? 'rgba(248,249,250,0.72)' : 'rgba(0,0,0,0.55)')
              : 'rgb(174,174,174)'])
        }
      }
      .layoutWeight(1)
      .height('100%')
      // 行尾展开/收起：独立 36vp 热区，物理上与行内容不重叠
      Row() {
        if (row.hasChildren) {
          SymbolGlyph(this.isExpanded(row.group.groupId ?? -1) ? $r('sys.symbol.chevron_down') : $r('sys.symbol.chevron_right'))
            .fontSize(16)
            .fontColor([NightMode.isDarkSurface() ? 'rgba(248,249,250,0.72)' : 'rgba(0,0,0,0.60)'])
        }
      }
      .width(36)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        if (row.hasChildren) {
          this.toggleExpand(row.group.groupId ?? -1)
        }
      })
    }
    .width('100%')
    .height(56)
    .padding({ left: 12, right: 12 })
    .borderRadius(10)
    .backgroundColor(ShelfColors.chip())
    .margin({ bottom: PaddingConstants.PADDING_16 })
    // ── 2026-11-03（P5/A3）：点击热区由「行内 Row(layoutWeight 1)」抬到**整行** ────────
    // 真机现象：同一行 (372,1479) 无反应、(700,1479) 出确认 —— 因为左侧
    //   `Row().width(depth*14)`（缩进）与 `Row().width(16)`（图标占位）**在可点 Row 之外**，
    //   深层分组的缩进可达 42vp+，正好把点落在死区。
    // 现在整行都可点；行尾 36vp 箭头是**子节点**且自带 onClick，按 ArkUI 命中规则优先消费，
    // 所以"点箭头=展开/收起、点其它任何位置=选择"两条热区并存，互不吞并。
    .onClick(() => {
      this.onRowTap(row)
    })
  }

  /**
   * 2026-11-03（P5/A3）：整行点击的统一实现（原来是行内 Row 的一个内联闭包）。
   * 逻辑逐字保留自原闭包，只把触发面从"行内容"扩到"整行"。
   */
  private onRowTap(row: GroupRow): void {
    const id: number = row.group.groupId ?? -1
    if (id <= 0) {
      return
    }
    // 2026-11-01：点到"书/分组当前所在分组"时不再静默返回 ——
    //   它是分组 ⇒ 点行 = 展开/收起；没有子分组才提示"已经在这里"。
    if (this.oldGroupId === id) {
      if (row.hasChildren) {
        this.toggleExpand(id)
      } else {
        showMessage(this.isMoveGroupNode ? '目标就是当前分组' : '书已经在这个分组里')
      }
      return
    }
    if (this.disabledIds.indexOf(id) >= 0) {
      showMessage('不能移动到自身或其子目录')
      return
    }
    if (this.isMoveGroupNode) {
      Haptics.tap()
      // 2026-11-01：补确认弹窗（用户：没确认容易误触）。
      //   每次点击新建实例 —— 弹窗参数不支持动态更新（SDK 明确写死），
      //   复用会把标题永远停在第一次的分组名。
      this.nodeMoveConfirm = new CustomDialogController({
        builder: TitleContentDialog({
          title: `移动分组至${row.group.groupName}`,
          confirm: (): void => {
            this.moveGroupNode(id, row.group.groupName)
          }
        }),
        autoCancel: true,
        alignment: DialogAlignment.Center,
        gridCount: 4,
        customStyle: false,
        cornerRadius: 25
      })
      DialogHost.openIf(this.nodeMoveConfirm)
      return
    }
    if (this.isManageMode) {
      this.openManageDialog(row.group)
      return
    }
    Haptics.tap()
    this.moveGroupId = id
    this.moveTitle = row.group.groupName
    DialogHost.openIf(this.clickBookTypeDialog)
  }

  build() {
    Column() {
      Column(){
        // 2026-11-03（P5/A4）：标题**三态**（原来只有两态 ⇒ 把「移动书籍」也写成了「移动分组」）
        //   ① 移动分组节点：`isMoveGroupNode`（长按分组 → 移动分组）
        //   ② 分组管理：`isManageMode`（批量管理 → 分组管理，点行开二级菜单）
        //   ③ 移动书籍：默认态（书籍/批量 → 移动至分组）
        //   真机证据：`442-move-dialog.json` 里书籍移动弹窗标题是「移动分组」，与入口文案不符。
        Text(this.isMoveGroupNode ? '移动分组' : (this.isManageMode ? '分组管理' : '移动至分组'))
          .fontSize(16)
          .fontWeight(700)
          .lineHeight(24)

      }.padding({right:20,left:20,top:12,bottom:12})

      Divider().strokeWidth(0.5)
      // 2026-11-01：滚动容器由 `Scroll + Column + ForEach` 改为 **List + ListItem**
      //   （官方 FAQ faqs-arkui-769 方案二的结构）。原因：弹窗内 Scroll 依赖父级确定高度，
      //   行数动态增长时新行会被裁掉（真机表现为"点展开看不到子目录"，数据侧探针已证明
      //   presetLen=10 数据正常）。List 自带滚动与行复用，对动态行数更稳。
      List({ space: 2 }) {
        // 2026-11-02 第 26 轮：原来的零尺寸标记探针不可靠（List 不建 height(0) 的项），已挪到 build() 入口
        // 固定项：移动书籍 → 「未分组」；移动分组本身 → 「根目录」
        if (this.isMoveGroupNode) {
          ListItem() {
            this.rootRow()
          }
        } else if (this.oldGroupId !== 3) {
          ListItem() {
            this.ungroupedRow()
          }
        }
        ForEach(this.rows, (row: GroupRow) => {
          ListItem() {
            this.groupRow(row)
          }
          // key 只用 id（不要把展开态拼进 key，否则展开瞬间旧行删除+新行新增）
        }, (row: GroupRow) => 'r' + (row.group.groupId ?? 0))
        ListItem() {
          this.addRow()
        }
      }
      .width('100%')
      .layoutWeight(1)
      .padding(PaddingConstants.PADDING_20)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      Divider().strokeWidth(0.5)
      // ══════════════════════════════════════════════════════════════════════
      // 「取消」按钮（2026-10-12 修：点它没反应 / 弹窗不消失 / 父弹窗被召回）
      // ══════════════════════════════════════════════════════════════════════
      // ── 真机症状（用户原话）──────────────────────────────────────────────────
      //   「点击移动分组弹窗的取消，子弹窗没取消，父弹窗回来了，循环。
      //     点击其他区域可以关闭弹窗，手势可以关闭弹窗，**就是点击取消按钮不行**」。
      //
      // ── 日志证据（`docs/日志.md`，点"取消"那一次）────────────────────────────
      // ```
      // 4256: ITK Id:316698, TTHNI:fId: 0{ T: Dialog, D: 2 };
      // 4257: ITK Id:316698, TTHRTI: T ClickRecognizer info: { T: Dialog };   ← 命中链里**只有 Dialog**
      // 4263: Click try accept Dialog
      // 4265: The current state of the dialog is DISAPPEARING.
      // 4272: on dialog/1611 close event enter
      // ```
      // 对照**点到 Column** 的那一次（同文件 4349-4350）：
      // ```
      // 4350: TTHRTI: T ClickRecognizer info: { T: Column }; { T: Dialog };
      // ```
      // ⇒ 点"取消"时落点**根本没进任何子节点**，而是打在弹窗根容器的空白处
      //   ⇒ 被 `autoCancel: true` 当成"点遮罩"⇒ 关弹窗 ⇒ 走 options 的 `cancel`
      //   ⇒ `childDialogClosed()` 把**父弹窗**恢复 ⇒ 父弹窗回来、子弹窗却没了
      //   ⇒ 用户看到"取消没生效、父弹窗冒出来"，反复操作就是"循环"。
      //
      // ── 为什么会落空 ─────────────────────────────────────────────────────────
      // 旧写法是 `Column(){ Text('取消') }` —— **高度完全由 Text 撑开**（约 24vp 文字
      // + padding top 16），且是一个**窄的自适应宽度**（没有 `.width('100%')`）。
      // 用户在按钮**文字附近但不在文字上**的位置点，就落到根 Column 的空白里。
      //
      // ── 修法（两条，缺一不可）──────────────────────────────────────────────────
      // ① **命中区做实**：`.width('100%')` + `.height(56)` + 垂直居中 ⇒ 整条都是按钮，
      //    不再有"看着像按钮、点着是空白"的死区；
      // ② **弹窗不由自己 close**：`this.controller?.close()` 在 `@CustomDialog`
      //    子组件里**无效**（这条已在 `RenameBookDialog` 上真机确认并修过）。
      //    原来"先 onClose() 恢复父弹窗、再 close() 自己"⇒ 父弹窗回来了、子弹窗还在
      //    ⇒ **正是用户说的循环**。现在只回调，关闭由调用方（持有 controller 的那一侧）做。
      Column() {
        Text('取消').fontSize(16).fontWeight(400)
          .lineHeight(24)
          .textAlign(TextAlign.Center)
          .width('100%')
      }
      .width('100%')
      .height(56)
      .justifyContent(FlexAlign.Center)
      .onClick((): void => {
        Haptics.tap()
        // 只通知调用方「用户点了取消」；**关自己 + 恢复父弹窗**都由调用方执行
        // （它才持有两个 controller，`BookSelectGroupDialog.onClose` 的注释同此口径）
        this.onClose()
      })
    }
    .width(CommonConstants.FULL_WIDTH)
    .height(CommonConstants.FULL_HEIGHT)
    // ── 让出背景，由 dialog 层承载沉浸光感材质（2026-09-22）────────────────
    // 用户要求：「加入书单的材质应该和**移动分组**的材质对齐，这几个 sheet
    // 都应该和移动分组的材质对齐」。
    // 注意：移动分组此前**并没有**材质（只有 `customStyle:false` + `cornerRadius:25`），
    // 所以这里先把它做成"有材质"的基准，其它弹窗再向它对齐。
    // `hasOptionsMaterial = true` ⇒ 材质可用时本层**不设 backgroundColor**，
    // 让调用方 options 里的 `systemMaterial` 透出来；材质不可用时回落白实底。
    // 原理与依据见 `MaterialColumnModifier` 的注释。
    .attributeModifier(this.surface)
  }
  @State moveGroupId:number = 0
  @State moveTitle:string = ''
  /** 「未分组」按钮（2026-10-12 新增）；点后把书/分组移到 bookGroup=3（未分组状态） */
  @Builder ungroupedTitle() {
    Column() {
      Text('未分组').fontSize(14).maxLines(1)
    }
    .onClick(()=>{
      // ── 2026-10-22：分组管理模式下「未分组」**点击完全无反馈**（用户拍板）────────
      // 理由：「未分组」不是 `book_groups` 里的一行（`bookGroup = 3` 是 books 表的特殊值，
      //   见 `bookGroupUtils.dissolveIfEmpty` 注释③），没有可删除/解散的实体；
      //   而本模式下也没有"选定的书籍"可以移动 ⇒ 它只作为**默认项占位**显示。
      // ⚠️ 连 `Haptics.tap()` 都不做：震了却什么都不发生，用户会当成"点了没反应"的 bug。
      //   回退：删掉下面这个 return 即恢复"移到未分组"的旧语义。
      if (this.isManageMode) {
        return
      }
      Haptics.tap();
      this.moveGroupId = 3
      this.moveTitle = '未分组'
      DialogHost.openIf(this.clickBookTypeDialog)
    })
    .margin({
      bottom:PaddingConstants.PADDING_16
    })
    .width(85).height(36)
    .backgroundColor(ShelfColors.chip())
    .padding({
      left:16,
      right:16,
      top:8,
      bottom:8
    })
  }
  @Builder title(item?:BookGroups) {
    Column() {
      if (item){
        Text(item.groupName).fontSize(14).textOverflow({
          overflow:TextOverflow.Ellipsis
        }).ellipsisMode(EllipsisMode.END).maxLines(1)
      } else {
        Image($r('app.media.add')).width(24)
      }
    }
    .onClick(()=>{
      Haptics.tap();
      if(!item){
        // ── 2026-10-22：分组管理模式的「+」走**连续创建**通道（不关父弹窗）──────
        // 用户要求：「每次创建后底部的父弹窗需要实时更新，不然用户不清楚是否真正创建成功」
        // ⇒ 父弹窗必须**留在屏幕上**，所以不能走下面的"子开父退"（那会把父弹窗关掉，
        //   实例一销毁就再也刷不了列表）。这里改成规范 §4.3 的"二级短确认框"叠加方式。
        // ── 2026-11-02 第 26 轮（G5）：**移动至模式也走同一条路** ────────────────────
        // 原来移动模式走的是「`this.controller?.close()` + `openIf(this.addBookType)`」，
        // 即"子进父退、确定后 onAccept 重开父窗"，而重开的实例带的是**创建时的旧 presetGroups**
        // （真机日志 `2026-11-04-g5-probe/g5-jsapp.log`：建组后 5ms 又出现一条
        //   `[PROBE-DLG] presetLen=20`，而同期书籍数已 20→21）⇒ 新建的分组永远不出现在列表里。
        // 和管理模式这条路一样处理即可（父窗不关 + 建完当场重查 + rebuildRows）。
        this.openManageAddTypeDialog()
        return
      }
      if (item.groupId) {
        // ── 2026-10-22：分组管理模式 ⇒ 弹「删除 / 解散 / 取消」三选一 ──────────
        if (this.isManageMode) {
          // 每次点击都新建 controller（builder 参数不支持动态更新，见 openManageDialog 注释）
          this.openManageDialog(item)
          return
        }
        this.moveGroupId = item.groupId
        this.moveTitle = item.groupName
        DialogHost.openIf(this.clickBookTypeDialog)
      }
    })
    .margin({
      bottom:PaddingConstants.PADDING_16
    })
    .width(85).height(36)
    .backgroundColor(ShelfColors.chip())
    .padding({
      left:16,
      right:16,
      top:8,
      bottom:8
    })
  }
  // ══════════════════════════════════════════════════════════════════════════
  // 分组管理模式：连续创建（2026-10-22 新增，用户需求第 3 条）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 连续创建用的新建分组弹窗（**每次点「+」都新建**）。
   *
   * ── 用户原话 ──────────────────────────────────────────────────────────────
   * 「新建分组弹窗不用点完确定取消，而是可以连续创建，比如输入 1，点击确定，1 已经被
   *   创建了，但是这个弹窗没动，只是输入框重制了，可以继续输入，并且内部的内容从
   *   请输入分组名称变成了创建成功，可继续输入创建。这个逻辑就避免有的用户想要一次性
   *   多创建，反复打开弹窗问题。**但是每次创建后底部的父弹窗需要实时更新**，不然用户
   *   会不清楚是否真正创建成功。」
   *
   * ── 与「移动至分组」那条路径的三处差异 ──────────────────────────────────────
   *   ① **父弹窗不关**：`addBookTypeDialog` 的 `keepOpen = true` ⇒ 确定后不 close 自己；
   *      这里也**不**调用 `this.controller?.close()`（那是"子开父退"，会销毁父实例，
   *      列表就再也刷不出来了）；
   *   ② **每次创建后当场重查父弹窗的列表**：`await this.getGroupListAsync()` 直接写回
   *      `this.groupList`（父实例还活着，写入**是有效的** —— 这与 `onGroupCreated` 那条
   *      "实例已销毁、写了没用"的坑刚好相反，见该字段注释）；
   *   ③ **关闭权仍归调用方**：用户点「取消」才真正关闭，走 `cancel()` → `onCancel()`。
   *
   * ── 为什么"父弹窗还活着"这件事必须由本方法保证 ────────────────────────────
   * `@CustomDialog` 的 `@State` 在弹窗 close 之后**实例就没了**，此后任何 `this.groupList = …`
   * 都写在一个死实例上（2026-10-13 踩过：新建分组后列表永远看不到新组）。
   * ⇒ 连续创建的前提就是"父弹窗一直在"，本方法靠"不关父弹窗"满足它。
   */
  private manageAddTypeDialog: CustomDialogController | null = null

  private openManageAddTypeDialog(): void {
    this.bookType = ''
    // 每次打开都从"未创建成功"起步（避免上次的成功提示串到新一次）
    AppStorage.setOrCreate<boolean>(AddGroupChannel.KEY_OK, false)
    this.manageAddTypeDialog = new CustomDialogController({
      builder: addBookTypeDialog({
        // 连续创建模式（见 addBookTypeDialog 类注释）
        keepOpen: true,
        // 创建成功后的输入框提示（用户原话给的文案）
        doneHint: '创建成功，可继续输入创建',
        // ⚠️ 不再传 `bookType`：它是子弹窗的 `@StorageLink`（AppStorage 通道），
        //    传参会触发 lint「mandatory to specify」/ 且方法内 new 时 @Link 会崩溃
        //    （真机证据见 addBookTypeDialog 文件头）。
        // 用户点「取消」= 结束连续创建 ⇒ 关闭子弹窗（关闭权在本侧，持有 controller）
        cancel: (): void => {
          this.manageAddTypeDialog?.close()
          this.manageAddTypeDialog = null
          this.bookType = ''
        },
        // 每次点「确定」都会回调这里 —— 建组 + **当场刷新父弹窗列表**
        confirm: (): void => {
          this.createGroupKeepOpen().catch((e: Error): void => {
            console.error('createGroupKeepOpen failed: ' + e.message)
          })
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 20,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      // 遮罩/返回键：等同于"结束连续创建"
      cancel: (): void => {
        this.manageAddTypeDialog?.close()
        this.manageAddTypeDialog = null
        this.bookType = ''
      }
    })
    DialogHost.openNested(this.manageAddTypeDialog)
  }

  /**
   * 建一个分组，然后**立刻刷新父弹窗的列表**（不关任何弹窗）。
   *
   * 校验与提示口径与 `onAccept()` 完全一致（空名 / 重名），只是不涉及任何 close/open：
   *   · 空名 ⇒ toast「分组名称不能为空」，不建组、不显示成功提示；
   *   · 重名 ⇒ toast「已存X分组」，不建组、不显示成功提示；
   *   · 成功 ⇒ toast「已添加X分组」+ 重查列表 + 广播 + 置 `manageCreateOk = true`。
   */
  private async createGroupKeepOpen(): Promise<void> {
    const newName: string = this.bookType.trim()
    if (newName.length === 0) {
      AppStorage.setOrCreate<boolean>(AddGroupChannel.KEY_OK, false)
      showMessage('分组名称不能为空')
      return
    }
    // 2026-11-03（分级唯一）：判重从"当前列表里有没有同名"改成**同级判定**（查库），
    //   与「改名」「移动」两条路径同一口径；本弹窗新建的分组一律挂根级（parentId=0）。
    const dup: boolean = await BookGroupsDao.hasSiblingNamed(0, newName)
    if (dup) {
      AppStorage.setOrCreate<boolean>(AddGroupChannel.KEY_OK, false)
      showMessage(`已存${newName}分组`)
      return
    }
    const bookGroups: BookGroups = new BookGroups()
    bookGroups.groupName = newName
    bookGroups.groupType = this.currentIndex
    // ⚠️ 必须 await：紧接着就要重查列表，不等待提交会漏掉刚建的这一组
    await GroupMutation.createGroup(bookGroups)
    showMessage(`已添加${newName}分组`)
    // ① 当场重查父弹窗列表（父实例仍存活 ⇒ 这次写入**是有效的**）
    await this.getGroupListAsync()
    // ── 2026-11-02 第 26 轮（G5 诊断探针，真机取证用；纯日志、无行为变化）────────────
    // 用来区分三种可能（本轮 G5 修了一版仍复现，必须靠这行定位）：
    //   · hit=false                 ⇒ **重查读到的仍是旧数据**（写库提交与查询有竞态）
    //   · hit=true 但界面没有        ⇒ **列表/实例问题**（rows 写到死实例，或 UI 没绑 rows）
    //   · 日志里出现**第二条** `[PROBE-DLG]`（`:142`，只在 aboutToAppear 打）
    //                                ⇒ 父弹窗**被重建过一次**，本次写入落在废弃实例上
    const hit: BookGroups | undefined =
      this.groupList.find((g: BookGroups): boolean => g.groupName === newName)
    console.log(`[GRP-CREATE] name=${newName} listLen=${this.groupList.length}`
      + ` hit=${hit !== undefined} rowsLen=${this.rows.length}`
      + ` presetLen=${this.presetGroups === null ? -1 : this.presetGroups.length}`)
    // ② 广播：书架分组行 / 分组卡片重查（规范第 5 节）
    ShelfRefresh.groups()
    // ③ 告诉子弹窗"这次真的成功了" ⇒ placeholder 切到「创建成功，可继续输入创建」
    AppStorage.setOrCreate<boolean>(AddGroupChannel.KEY_OK, true)
  }

  /**
   * `getGroupList()` 的 **await 版**（2026-10-22 新增，供连续创建用）。
   *
   * 原 `getGroupList()` 是 fire-and-forget（`.then` 里赋值），调用方拿不到"已经刷新完"
   * 的时点；连续创建要求"创建完 ⇒ 列表立刻是最新的"，所以必须能 await。
   *
   * ⚠️ 2026-11-02 第 26 轮**真机实测修复（G5）**：本方法原来只写 `this.groupList`，
   *   **忘了 `rebuildRows()`** —— 而本弹窗真正渲染的是 `@State rows`（`build()` 里
   *   `ForEach(this.rows, …)`，见 `:464`），`groupList` 只是 `rebuildRows()` 的输入。
   *   ⇒ 「移动至 → 新建分组」后：父弹窗活着、分组也真建了（书架能看到），
   *     但**弹窗里的树列表不出现新分组**（连滚到底也没有），持续两个构建都复现。
   *   同步版 `getGroupList()`（`:160-167`）里本来就有这一行，是这条异步版漏了
   *   （异步版 2026-10-22 写、树形/`rows` 渲染 2026-11-01 才加 ⇒ 加渲染时没回头补这里）。
   */
  private async getGroupListAsync(): Promise<void> {
    try {
      const list: BookGroups[] = await BookGroupsDao.search({ type: this.currentIndex })
      this.groupList = list
      // 列表必须从 groupList 重建可见行，否则新分组只进了 groupList、进不了 UI
      this.rebuildRows()
    } catch (e) {
      console.error('getGroupListAsync failed: ' + JSON.stringify(e))
    }
  }

  //添加分组弹窗
  /**
   * 新建分组的输入内容 —— **`@StorageLink`（AppStorage 通道），不是普通 `@State`**。
   *
   * ⚠️ 2026-10-22 真机崩溃后的连带修改：
   *   子弹窗 `addBookTypeDialog` 的 `bookType` 已从 `@Link` 改为 `@StorageLink`
   *   （原因见该文件头 `AddGroupChannel`：方法内 new controller 时 `@Link` 无父组件可绑 ⇒
   *   真机 `SyntaxError: undefined 'bookType' … must be defined` ⇒ 杀进程）。
   *   `@Link` 那套是"父 @State ↔ 子 @Link"的双向绑定，改成 AppStorage 后，
   *   **父级这一侧也必须挂同一个 key**，否则两边读写的是两份不同的数据
   *   （父读到空串 ⇒ 永远提示「分组名称不能为空」）。
   */
  @StorageLink(AddGroupChannel.KEY_TEXT) bookType: string = ''
  addBookType: CustomDialogController | null = new CustomDialogController({
    builder: addBookTypeDialog({
      cancel: ()=> { this.onCancel() },
      confirm: ()=> { this.onAccept() }
      // ⚠️ 不再传 `bookType`：它已是子弹窗的 `@StorageLink`（同一个 AppStorage key）
    }),
    cancel: this.onCancel,
    autoCancel: true,
    alignment: DialogAlignment.Center,
    gridCount: 4,
    customStyle: false,
    cornerRadius: 20,
    // 2026-09-25 用户反馈：新建分组弹窗材质与全局统一（原来漏了 systemMaterial ⇒ 白实底）
    systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
    // ── 子开父退 / 子关父回（统一联动规范，2026-10-01 修）───────────────────────
    // 出/入规则全部由**人肉回调**驱动：点 + 时父弹窗已 close（见 title() builder）、
    // 取消走 onCancel、确定走 onAccept —— 三条路径各自 `DialogHost.openIf(this.controller)` 收尾。
    // ⚠️ 不要再加 options 级 `onDidAppear` 重开父弹窗：那是在子弹窗**出现时**就把父弹窗
    // 顶回顶层（真机复测："点击新建后父窗口关闭又弹出，出现在了顶层，多了这一个"）。
    // （当初想要的 options.onDisappear 在 CustomDialogControllerOptions 里不存在，
    // 误写成 onDidAppear —— 见 SDK custom_dialog_controller.d.ts 的 options 字段表。）
    openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
    closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
  })
  //取消
  onCancel(){
    this.bookType = ''
    DialogHost.openIf(this.controller)
  }
  //确定
  async onAccept(): Promise<void> {
    // ⚠️ 子弹窗（addBookTypeDialog）确认时**先自己 close 再回调**本方法 ⇒ 本方法无论走
    // 哪个分支，末尾都必须把父弹窗（移动分组）open 回来，否则提前 return 的分支
    // （空名/重名）会让屏幕上两层弹窗全消失。
    if (this.bookType.length === 0) {
      showMessage('分组名称不能为空')
      DialogHost.openIf(this.controller)
      return
    }
    let isInsert = true
    //对比bookType看是否BooTypeList数组中存在
    // 先留名字再清输入（2026-10-01 修：原来先 `this.bookType=''` 再拼提示语，
    // toast 永远是"已添加分组"，丢了组名）
    const newName: string = this.bookType
    // 2026-11-03（分级唯一）：改走 DAO 的**同级判定**（本处新建同样挂根级），
    //   不再用「当前列表里有没有同名」这种口径不同的判据。
    if (await BookGroupsDao.hasSiblingNamed(0, newName)) {
      showMessage(`已存${newName}分组`)
      isInsert = false
    }
    this.bookType= ''
    if(isInsert){
      let bookGroups = new BookGroups()
      bookGroups.groupName = newName
      bookGroups.groupType = this.currentIndex
      // ⚠️ 必须 await（2026-10-13）：重开弹窗时调用方会**立刻**重查分组列表，
      //    不等待提交就会漏掉刚建的这一组（前端表现仍是"看不到新分组"）
      await GroupMutation.createGroup(bookGroups)
      showMessage(`已添加${newName}分组`)
      ShelfRefresh.groups()
      if (this.onGroupCreated !== null) {
        // 真开真关：本弹窗已被关闭 ⇒ 交给调用方重开（它会重新预取分组）。
        // 绝不能再在这里 `getGroupList()`：实例已销毁，写了也不会显示（见字段注释）。
        this.onGroupCreated()
        return
      }
      // 2026-11-03（Ⅱ-4）：兜底自刷新去掉 500ms 延时 —— 上面 createGroup 已 await 提交，立即重查
      await this.getGroupListAsync()
    }
    // 入规则：建组完成（或重名放弃）⇒ 父弹窗（移动分组）恢复
    DialogHost.openIf(this.controller)
  }

  //是否确认移动分组
  /** 移动分组本身的确认弹窗（每次点击新建，避免标题不更新） */
  nodeMoveConfirm: CustomDialogController | null = null

  clickBookTypeDialog: CustomDialogController | null = new CustomDialogController({
    builder: TitleContentDialog({
      confirm: async ()=> {
        await this.clickBookAccept()
        // 2026-11-03（Ⅱ-4）：移书已 await 提交 ⇒ 立即回调（原 500ms 延时）
        this.moveGroup()
      },
      // 2026-11-10：这里移动的是**书籍**（或"分组内的书"），不是分组本身；
      // 旧标题「移动分组至X」名不副实（分组本身移动走 nodeMoveConfirm）。
      title:`移动至「${this.moveTitle}」`
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    gridCount: 4,
    customStyle: false,
    cornerRadius: 25,
  })

 async clickBookAccept() {
    switch (this.isMoveStatus){
      //0标识书籍
      case 0:
        await BooksMutation.moveTo(this.Ids, this.moveGroupId);
        // 2026-10-12：书移走后，检查原分组是否还有书，若无则自动解散
        await this.cleanupOldGroup()
        break
      //1标识分组
      case 1:
        // 2026-11-02 第 26 轮（B③）：原来这行**没有 await** ⇒ 提示先弹、失败被吞、且不发事件。
        //   改走唯一写入口（内部 await 到底 + 发一次事件）。
        await GroupMutation.moveBooksOfGroups(this.Ids, this.moveGroupId)
        break
    }
    showMessage(`已移动到${this.moveTitle}`)
  }

  // ══════════════════════════════════════════════════════════════════════════
  // 分组管理模式：删除 / 解散（2026-10-22 新增，用户需求第 1 条）
  // ══════════════════════════════════════════════════════════════════════════
  /**
   * 三选一确认弹窗（**每次点击都新建**）。
   *
   * ⚠️ 为什么不能用字段初始化器 new 一个复用：
   *   SDK `custom_dialog_controller.d.ts:756` NOTE 原文「Custom dialog box parameters
   *   **do not support dynamic updates**」⇒ 复用实例的话，标题里的分组名永远是
   *   **第一次点的那一个**。这与工程既有做法一致（`BookInfoDialogs.openRenameDialog()`、
   *   `GroupType.openGroupPanel()` 都是"打开瞬间新建"）。
   */
  private manageDialog: CustomDialogController | null = null
  /** 2026-11-02：隐藏分组专用四按钮动作窗（恢复显示/解散/删除/取消） */
  private manageDialogHidden: CustomDialogController | null = null
  /**
   * 2026-11-02 第 26 轮（**E1 修复**）：删除分组的**二次确认**窗。
   *
   * 缺陷原状（真机取证 `2026-11-04-dialogs-all/E1-T8-menu.json`）：分组管理 → 长按分组 →
   * 「删除」**点下去就直接删**，而它删的是「分组 + 组内全部书籍」且**不可恢复**；
   * 书架那条删除路径有二次确认，两条路径口径不一致 ⇒ 误触即丢数据（本项目已因此误删过 6 本书）。
   * 现在在动作窗之上再叠一层两键确认（`TitleContentDialog`，取消/确认），
   * 文案把"组内书籍会一起删除"写清。层级：分组管理 → 动作窗 → 删除确认（均为 `openNested` 叠放）。
   */
  private deleteConfirmDialog: CustomDialogController | null = null

  /**
   * 打开「删除 / 解散 / 取消」三选一。
   *
   * 语义（用户原话）：「删除顾名思义是包含书籍全删除，解散则是解散分组书籍保留，
   *   和现有逻辑应该相同」。
   *   · **删除** = 组内书籍**一起删掉** + 删掉分组行 ⇒ 走 `booksUtils.delBooksById`（书籍）
   *     + `bookGroupUtils.delGroupById`（分组行）。`delBooksById` 内部已处理书签/进度/
   *     封面文件等派生数据的清理（见该方法注释），比裸删行安全得多。
   *   · **解散** = 分组行删掉、组内书籍**保留**并落到「未分组」（`bookGroup = 3`）
   *     ⇒ 与工程既有「解散分组」**完全同一条实现**：`bookGroupUtils.delGroupById`
   *     内部就是「删分组行 + `BooksDao.moveBooksToGroup(Ids, 3)`」（2026-11-03 改名，原名 queryBookByGroup）
   *     （`bookGroupUtils.ets:35-42`，即 `FolderInfoDialog.disbandGroup()` 用的同一个方法）。
   *
   * ── 为什么必须等写库提交完再广播 ────────────────────────────────────────────
   * 规范第 5 节第 2 条「广播必须发生在 DB 提交之后」。
   * 本次一并把底层两处**裸调**修成 `await`（不 await 就会"删了分组还在 / 书没进未分组"）：
   *   · `bookGroupUtils.delGroupById` —— 原来两行 DAO 调用全裸调；
   *   · `BooksDao.moveBooksToGroup`（原名 `queryBookByGroup`，2026-11-03 改名）—— 原来 `forEach` 里裸调 `this.update(item)`。
   * ⇒ 现在 `await bookGroupUtils.delGroupById(...)` 返回时，写库**确实已提交**。
   */
  /**
   * 2026-11-02：**父链上是否有隐藏分组**。
   * 父隐藏 ⇒ 子级视觉上也隐藏（只标父级），且子级**不能单独恢复显示**，
   * 必须先在「分组管理」里恢复上级；这里给出判定供文案提示。
   */
  private isParentChainHidden(item: BookGroups): boolean {
    let pid: number = item.parentId ?? 0
    let guard: number = 0
    while (pid > 0 && guard < 16) {
      guard++
      let parent: BookGroups | undefined = undefined
      for (const g of this.groupList) {
        if ((g.groupId ?? -1) === pid) {
          parent = g
          break
        }
      }
      if (parent === undefined) {
        return false
      }
      if (!parent.show) {
        return true
      }
      pid = parent.parentId ?? 0
    }
    return false
  }

  private openManageDialog(item: BookGroups): void {    if (item.groupId === undefined) {
      return
    }
    const gid: number = item.groupId
    const gname: string = item.groupName ?? ''
    // 2026-11-02 三改：**父链隐藏**时子级本身没有"恢复显示"的语义（真机验证：
    //   C1 自身 show=1，只是被父级 K 遮住 ⇒ 走到三按钮分支，且没有任何提示）。
    //   ⇒ 这里单独判定父链，给三按钮窗加一行"先恢复上级"的说明。
    const parentHidden: boolean = this.isParentChainHidden(item)
    // 2026-11-02 二改（用户要求）：隐藏分组的动作窗升级为**四按钮**——
    //   恢复显示 / 解散 / 删除 / 取消（ThreeActionDialog 只有三槽，故改用 FourActionDialog）。
    const hidden: boolean = !item.show
    if (hidden) {
      this.manageDialogHidden = new CustomDialogController({
        builder: FourActionDialog({
          title: `「${gname}」要怎么处理？`,
          rawTitle: true,
          hintPrimary: '恢复显示：重新出现在书架中',
          hintSecondary: '解散：只解散分组，书籍归还上级分组',
          hintTertiary: '删除：分组和组内书籍一起删除（不可恢复）',
          option1Text: '恢复显示',
          option2Text: '解散',
          option3Text: '删除',
          cancelText: '取消',
          onOption1: (): void => {
            // 2026-11-10：验证与进域分离——本路径只做「验证后恢复分组」，
            // 不再由解锁弹窗内部 PrivacyStore.setMode(true)（旧实现会把用户顺手带进隐私域，
            // 且 BookContent 收不到 books 刷新 ⇒ 隐私壳 + 正常书列表的混合态）。
            if (PrivacyLock.isEnabled()) {
              const surface = new MaterialColumnModifier(
                NightMode.isDarkSurface() ? '#2C2C2E' : Color.White, true);
              const verifyCtl = new CustomDialogController({
                builder: PrivacyUnlockDialog({
                  surface: surface,
                  onVerified: (): void => {
                    verifyCtl.close()
                    this.doRestoreShow(gid, gname)
                  },
                  onCancel: (): void => {
                    verifyCtl.close()
                  }
                }),
                autoCancel: false,
                alignment: DialogAlignment.Center,
                width: '80%',
                cornerRadius: 20,
                customStyle: false,
                systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
                cancel: (): void => {
                  verifyCtl.close()
                }
              })
              DialogHost.openNested(verifyCtl)
              return
            }
            this.doRestoreShow(gid, gname)
          },
          onOption2: (): void => {
            this.doDissolveGroup(gid, gname).catch((e: Error): void => {
              console.error('dissolveGroup in manage mode failed: ' + e.message)
            })
          },
          // 2026-11-02 第 26 轮（E1）：删除不可恢复（连书一起删）⇒ 必须二次确认
          onOption3: (): void => {
            this.askDeleteGroup(gid, gname)
          },
          onCancel: (): void => {
            this.manageDialogHidden = null
          }
        }),
        autoCancel: true,
        alignment: DialogAlignment.Center,
        gridCount: 4,
        customStyle: false,
        cornerRadius: 25
      })
      DialogHost.openNested(this.manageDialogHidden)
      return
    }
    this.manageDialog = new CustomDialogController({
      builder: ThreeActionDialog({
        title: `「${gname}」要怎么处理？`,
        rawTitle: true,
        // 2026-11-10：父链隐藏提示改为**追加**，不再顶掉「删除：分组和组内书籍一起删除」
        // （旧实现用三元替换，最危险动作的说明在最需要时消失）。
        hintPrimary: (parentHidden ? '上级分组已隐藏：要恢复显示请先在「分组管理」恢复上级分组\n' : '')
          + '删除：分组和组内书籍一起删除',
        hintSecondary: '解散：只解散分组，书籍归还上级分组',
        primaryText: '删除',
        secondaryText: '解散',
        cancelText: '取消',
        // 2026-11-02 第 26 轮（E1）：删除不可恢复（连书一起删）⇒ 必须二次确认
        onPrimary: (): void => {
          this.askDeleteGroup(gid, gname)
        },
        onSecondary: (): void => {
          this.doDissolveGroup(gid, gname).catch((e: Error): void => {
            console.error('dissolveGroup in manage mode failed: ' + e.message)
          })
        },
        onCancel: (): void => {
          // 取消 = 什么都不做（本弹窗是叠在分组管理之上的二级短确认框，规范 §4.3）
          this.manageDialog = null
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      // 遮罩/返回键：同一条收尾路径（只清引用，分组管理弹窗本身不动）
      cancel: (): void => {
        this.manageDialog = null
      }
    })
    DialogHost.openNested(this.manageDialog)
  }

  /**
   * 2026-11-02 第 26 轮（**E1 修复**）：删除分组前先弹一次二次确认。
   *
   * 为什么必须加：`doDeleteGroup` 是「**分组 + 组内全部书籍**一起删、不可恢复」，
   * 而动作窗里「删除」和「解散」「取消」并排 —— 真机上误触一次就丢数据。
   * 书架路径本来就有二次确认，这里对齐（口径统一）。
   *
   * 层级与收尾：动作窗（三/四按钮，`openNested`）点「删除」时**它自己已经 close**，
   * 这里再叠一层确认窗（同样 `openNested`）；确认/取消后把动作窗从宿主账本里摘掉
   * （`closeNested` 幂等：已关的再关一次无害），避免 nested 栈里留死引用。
   */
  private askDeleteGroup(groupId: number, groupName: string): void {
    // 记下是哪个动作窗发起的（两者必有其一）
    let sheet: CustomDialogController | null = null
    if (this.manageDialogHidden !== null) {
      sheet = this.manageDialogHidden
    } else if (this.manageDialog !== null) {
      sheet = this.manageDialog
    }
    this.deleteConfirmDialog = new CustomDialogController({
      builder: TitleContentDialog({
        title: `删除「${groupName}」`,
        content: '分组和组内书籍会一起删除，不可恢复',
        confirm: (): void => {
          this.deleteConfirmDialog = null
          this.manageDialog = null
          this.manageDialogHidden = null
          if (sheet !== null) {
            DialogHost.closeNested(sheet)
          }
          this.doDeleteGroup(groupId, groupName).catch((e: Error): void => {
            console.error('deleteGroup in manage mode failed: ' + e.message)
          })
        },
        cancel: (): void => {
          // 取消 = 什么都不做，回到分组管理（动作窗已自关）
          this.deleteConfirmDialog = null
          this.manageDialog = null
          this.manageDialogHidden = null
          if (sheet !== null) {
            DialogHost.closeNested(sheet)
          }
        }
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
      // 遮罩/返回键 = 取消
      cancel: (): void => {
        this.deleteConfirmDialog = null
        this.manageDialog = null
        this.manageDialogHidden = null
        if (sheet !== null) {
          DialogHost.closeNested(sheet)
        }
      }
    })
    DialogHost.openNested(this.deleteConfirmDialog)
  }

  /** 删除：组内书籍全删 + 分组行删除（await 到底后再广播） */
  private async doDeleteGroup(groupId: number, groupName: string): Promise<void> {
    try {
      // ① 先取组内书籍 id（用精准 `bookGroup IN (…)`，不叠加 bookType —— 口径见
      //    `bookGroupUtils.dissolveIfEmpty` 注释①，`searchPage` 会因 bookType 漏书）
      const bookIds: number[] = await BooksDao.queryBooksByGroupId([groupId])
      // ② 逐本删（`delBooksById` 内部清理书签/进度/封面，必须 await 完再继续）
      if (bookIds.length > 0) {
        await BooksMutation.remove(bookIds)
      }
      // ③ 再删分组行（此时组内已无书，内部"书置 3"是幂等的空操作）
      // 2026-11-02 第 26 轮（B③）：改走**唯一写入口** GroupMutation（它内部 emitEvent=false +
      //   收尾只 emit 一次，满足 S8「一次操作一次事件」；原来直连 bookGroupUtils 也发一次，但
      //   "写入口"绕过了 GroupStore 刷新/隐藏集合刷新的一致性收尾）
      await GroupMutation.remove(groupId)
      showMessage(bookIds.length > 0
        ? `已删除「${groupName}」及 ${bookIds.length} 本书`
        : `已删除「${groupName}」`)
    } catch (e) {
      console.error('doDeleteGroup failed: ' + JSON.stringify(e))
      showMessage('删除失败')
    } finally {
      this.afterGroupChanged()
    }
  }

  /** 解散：只删分组行，组内书籍保留并落到「未分组」（`bookGroup = 3`） */
  private async doDissolveGroup(groupId: number, groupName: string): Promise<void> {
    try {
      // 2026-11-01：与 FolderInfoDialog 的「一起解散 / 子组保留」对齐 ——
      //   子树里**存在后代分组** ⇒ 先问模式；没有任何子分组 ⇒ 直接按保留子目录（等价于只删本行）
      const all: BookGroups[] = await BookGroupsDao.search()
      const tree: GroupTree = FilteredTree.build(all)
      const hasDescendant: boolean = tree.subtreeIds(groupId).length > 1
      if (hasDescendant) {
        const mode: string = await this.askDissolveMode(groupName)
        if (mode === 'cancel') {
          return
        }
        await GroupMutation.dissolve(groupId, mode)
        showMessage(mode === 'collapse'
          ? `已解散「${groupName}」，全部书籍已归还上级分组`
          : `已解散「${groupName}」，子分组已上提一级`)
        return
      }
      await GroupMutation.dissolve(groupId, 'keepChildren')
      showMessage(`已解散「${groupName}」，书籍已归还上级分组`)
    } catch (e) {
      console.error('doDissolveGroup failed: ' + JSON.stringify(e))
      showMessage('解散失败')
    } finally {
      this.afterGroupChanged()
    }
  }

  /**
   * 恢复显示（隐藏分组）：反写 show=true，双广播后重查本列表。
   *
   * ⚠️ 2026-11-02 第 24 轮补漏：原来直接 `bookGroupUtils.updateGroupShow(groupId)` ——
   *   那条路**不发 `GroupEvents`**（真机实证：同一次测试里"隐藏"打出
   *   `[GRP-EMIT] v=5 groups=[31]`，而"恢复显示"0 条），于是书架/全部/最近收不到通知。
   *   ⇒ 改走唯一写入口 `GroupMutation.setVisible`（刷真源 + 刷隐藏集合 + 发一次事件）。
   */
  private async doRestoreShow(groupId: number, groupName: string): Promise<void> {
    try {
      await GroupMutation.setVisible(groupId, true)
      showMessage(`已恢复「${groupName}」`)
      this.afterGroupChanged()
    } catch (e) {
      console.error('doRestoreShow failed: ' + JSON.stringify(e))
      showMessage('恢复失败')
    }
  }

  /** 三级选择：一起解散 / 子组保留 / 取消（返回 'collapse' | 'keepChildren' | 'cancel'） */
  private askDissolveMode(groupName: string): Promise<string> {
    return new Promise<string>((resolve: (v: string) => void): void => {
      const ctrl: CustomDialogController = new CustomDialogController({
        builder: ThreeActionDialog({
          title: `解散「${groupName}」`,
          primaryText: '一起解散',
          secondaryText: '子组保留',
          cancelText: '取消',
          hintPrimary: '子分组内的书全部上提到上级分组',
          hintSecondary: '子分组上提一级，书籍不受影响',
          onPrimary: (): void => {
            DialogHost.closeNested(ctrl)
            resolve('collapse')
          },
          onSecondary: (): void => {
            DialogHost.closeNested(ctrl)
            resolve('keepChildren')
          },
          onCancel: (): void => {
            DialogHost.closeNested(ctrl)
            resolve('cancel')
          }
        }),
        autoCancel: false,
        alignment: DialogAlignment.Center,
        gridCount: 4,
        customStyle: false,
        cornerRadius: 25
      })
      DialogHost.openNested(ctrl)
    })
  }

  /**
   * 分组变更后的收尾：重查本弹窗的分组列表 + 广播两个刷新信号。
   *
   * 三个信号各自的作用（与工程既有约定一致，见规范第 5 节）：
   *   · `BOOK_IS_BOOK_GROUPS_REFRESHING` ⇒ 书架分组行 / 分组卡片重查；
   *   · `isBookRefreshing`（`BOOK_IS_BOOK_REFRESHING`）⇒ 书架书列表重查
   *     （删除路径下书籍确实变了；解散路径下书籍的 `bookGroup` 也变了）；
   *   · 本弹窗自己的 `groupList` 也要重查 —— 它已经被销毁过（`onGroupCreated` 的
   *     同款问题），所以**不能在这里写**，必须交给持有 controller 的调用方重开。
   *
   * ⇒ 用 `onGroupCreated` 这条**既有**的"真开真关"通道通知调用方重开（它本来就做
   *   「close → 重新预取分组 → new controller → open」这件事，语义完全吻合）。
   */
  private afterGroupChanged(): void {
    ShelfRefresh.groups()
    ShelfRefresh.books()
    if (this.onGroupCreated !== null) {
      this.onGroupCreated()
      return
    }
    // 兜底（未传 onGroupCreated 的宿主）：关掉自己，让宿主自行处理
    this.onClose()
  }

  /**
   * 书被移走后，检查原分组是否还有书；若无则自动解散（2026-10-12）。
   *
   * ⚠️ 两条实现要点，都是上一版**没用起来**的原因：
   *  ① **判据必须用 `queryBooksByGroupId`（精准 `bookGroup IN (…)`）**，
   *     不能用 `searchPage({bookGroup, type})` —— 后者会叠加 `bookType` 过滤，
   *     原分组里的书若 bookType 与本页 `currentIndex` 不同就会被漏掉/误判；
   *  ② **解散后必须广播** `BOOK_IS_BOOK_GROUPS_REFRESHING`，否则管理页的分组列表
   *     （`BookManagePage.getGroupList()` 只在 `@Watch` 上重跑）不会重查，
   *     用户看到的就是"分组还在"。
   *
   * 逻辑收敛在 `bookGroupUtils.dissolveIfEmpty()`，把"空分组自动解散"做成**通用能力**，
   * 而不是散落在各个弹窗里（管理页删书 / 移动分组等路径将来也要复用）。
   */
  private async cleanupOldGroup(): Promise<void> {
    // ── 2026-11-01：**取消「空分组自动解散」**（用户拍板：控制权交给用户）──────────
    // 多级分组下，父目录经常"只有子分组、没有直属书"，自动解散会把用户建好的
    // 分组悄悄删掉；同时用户明确要求"空分组也能创建"。
    // 回退：恢复下面被注释的两行（调 `bookGroupUtils.dissolveIfEmpty([oldGid])`）即可。
    // const dissolved: boolean = await bookGroupUtils.dissolveIfEmpty([oldGid])
    // if (dissolved) { … }
    // 现在只做广播：书已经移到别处，分组卡片与书列表都要重查
    ShelfRefresh.groups()
    ShelfRefresh.books()
  }

}



