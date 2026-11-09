import { buttonList } from '../../../../../componets/dataList/buttonList'
import { BooksMutation } from '../../../../../common/books/BooksMutation'
import { Haptics } from '../../../../../common/utils/Haptics';
import { Books } from '../../../../../database/entities/Books'
import { router } from '@kit.ArkUI'
import AppRouter, { RouteName } from '../../../../../common/router/AppRouter'
import { showMessage } from '../../../../../componets/common/promptShow'
import confirmDialogExample from '../../../../../componets/common/confirmDialog'
import booksUtil from '../../../../../common/utils/booksUtils'
// 2026-10-12：「移动至」打开前预取分组，避免弹窗首帧空白
import bookGroupUtils from '../../../../../common/utils/bookGroupUtils'
import { BookGroups } from '../../../../../database/entities/BookGroups'
import { GroupStore } from '../../../../../common/group/GroupStore'
import booksDao from '../../../../../database/dao/BooksDao'
import BookSelectGroupDialog from './BookSelectGroupDialog'
// 2026-10-25：`AddToBookListDialog`（加入书单弹窗）已随书单功能删除
import ImmersiveMaterialUtil, { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil'
import { NightMode } from '../../../../../common/utils/NightMode'
// ── v3.20：长按弹窗按钮 symbol 化 + Q弹 + 单本分享（与管理页同款配方）─────────
import UiMotion, { runJellyClick } from '../../../../../common/utils/UiMotion';
import { systemShare } from '@kit.ShareKit';
import { common } from '@kit.AbilityKit';
// 2026-10-25：碰一碰/隔空传送收口到 BookShareBridge（单本选中 = 这条通道的第二个入口）
import { BookShareBridge, buildSelection, ShareSelection } from '../../../../../common/share/BookShareBridge';
import ShareGuideTip from '../../../../../common/share/ShareGuideTip';
import { ShelfColors } from '../../../../../common/utils/NightMode'
import { resolveBookCover } from '../../../../../common/utils/CoverSource'
import CoverStyleDialog from './CoverStyleDialog'
import RenameBookDialog from './RenameBookDialog'
import MarkToolButton from '../../../../../componets/common/MarkToolButton'
// 2026-11-02 第 25 轮（P3 弹窗收口 B2）：弹窗打开统一走唯一出口 DialogHost
import { DialogHost } from '../../../../../common/dialog/DialogHost'
import { ShelfRefresh } from '../../../../../common/shelf/ShelfRefresh';

/** 本弹窗在 `BookShareBridge` 里的宿主标识（碰一碰/隔空传送监听持有权） */
const OWNER_BOOK_INFO: string = 'BookInfoDialogs'

@CustomDialog
/**
 * 书籍长按
 */
export default struct BookInfoDialogs{
  controller?: CustomDialogController
  //推送提醒
  @Prop bookData:Books
  @State pushReminder:boolean = false
  /**
   * 真开真关（2026-10-01 用户方案）：子弹窗关闭后由**创建者**（BookInfos/BookInfoGrids）
   * 重查数据并**新建 controller** 全新实例打开。未传（null）时回退旧的自恢复路径。
   * ⚠️ 背景：本弹窗原来的 `@Consume('booksDataSource')` 在 close→open 复用重建时
   * 解析不到 @Provide，真机 BusinessError 140112 三连闪退（2.md 18:22/18:23，进程被杀）
   * —— @Consume 字段本身已随死代码一并删除，此类崩溃不可能再发生。
   */
  reopen: (() => void) | null = null
  /**
   * 改名完成回调（2026-10-05）：**由创建者**重查本书 + 广播 `BOOK_IS_BOOK_REFRESHING`。
   * 语义与 `reopen` 不同 —— 改名后**不恢复本弹窗**（对象已改名，本弹窗的 @Prop 快照作废；
   * 规范 §4.2「确认后父弹窗不恢复」的同类：操作改变了对象 ⇒ 整条链关闭）。
   */
  onBookRenamed: ((newName: string) => void) | null = null
  /** 「重命名」入口的 Q 弹缩放（规范 §1.2 三件套，每个按钮独立状态） */
  @State renameScale: number = 1
  /**
   * 当前是否处于隐私域（2026-11-09 P3，设计 docs/隐私模式-立项设计 §4）。
   * @StorageProp 订阅总线键（PrivacyStore.setMode 单点写）——域内弹窗重建时按钮数组
   * 随 `rebuildButtons()` 差异化：隐藏↔恢复互换、去掉「移动至」（归属操作只属正常域）。
   */
  @StorageProp('privacyModeOn') isPrivacyMode: boolean = false
  // ⚠️ 第 1 项（置顶）的 title 只是**兜底初值** —— build() 里会按 bookData.isTop 实时覆盖
  // （数组初始化器只在组件创建时执行一次，不能依赖它联动，依据见 build() 内注释）。
  // v3.20：图标 symbol 化（SDK 符号表核实）+ 新增「分享」（华为分享，单本直达对方喵阅）
  // 2026-11-09：数组改为 aboutToAppear 里 rebuildButtons() 按域生成（隐私态差异）。
  @State buttonListInfo:buttonList[] = []
  // （2026-10-01 已删除 `@Consume('booksDataSource')` 死字段：它只被从未被调用的
  //  getIndexByIsTopFalse() 引用，且在弹窗 close→open 复用重建时 @Provide 解析失败，
  //  真机 BusinessError 140112 三连闪退（2.md 18:22:50 / 18:22:59 / 18:23:41）。
  //  数据刷新已统一走 BOOK_IS_BOOK_REFRESHING 广播 + LazyForEach 键值重建。）

  private coverStyleDialog: CustomDialogController | null = null
  // ── 子进父退 / 子退父进（2026-10-01 统一联动规范，与 FolderInfoDialog 同款）──────
  // 出规则：子弹窗打开前先关掉本弹窗；入规则：子弹窗取消/遮罩关闭后把本弹窗开回来。
  // 例外（确认后父弹窗**不**恢复）：移动至（书已搬走）、删除（书已不存在）。
  private openChildDialog(controller: CustomDialogController | null): void {
    // 2026-11-02 第 25 轮（P3 B2）：父先真关 + 开子窗，合并成一次宿主调用（语义等价，
    //   但「当前谁开着」改由 DialogHost 统一记账，不再各组件自己 close 自己的 controller）
    DialogHost.openIf(controller)
  }
  private childDialogClosed(): void {
    // 子退父进：把父弹窗重新打开（走宿主，保证 closeCurrent 的账本是准的）
    DialogHost.openIf(this.controller)
  }
  /** 父弹窗恢复前重查本书（2026-10-01 修"换封面后长按弹窗头部预览还是旧封面"）：
   *  CustomDialog 的 @Prop 是**创建瞬间的快照**（SDK NOTE「Custom dialog box parameters
   *  do not support dynamic updates」），controller.open() 复用旧快照 ⇒ 必须显式重查。 */
  private async refreshSelfBook(): Promise<void> {
    if (!this.bookData.id) {
      return
    }
    const fresh: Books[] = await booksDao.getBookByIds([this.bookData.id])
    if (fresh.length > 0) {
      this.bookData = fresh[0]
    }
  }
  /** 父弹窗恢复：优先走创建者的"真开真关"重建；未传时回退旧的 refresh+open */
  private reopenSelf(): void {
    if (this.reopen) {
      this.reopen()
      return
    }
    this.refreshSelfBook()
    DialogHost.openIf(this.controller)
  }

  /**
   * 打开「重命名」子弹窗（2026-10-05）。
   * 规范要点：
   *  · §4.4 地雷表「弹窗参数动态更新无效」⇒ **打开瞬间 new 一个新 controller**（不复用字段）；
   *  · §2.2 options 配方（customStyle:false + cornerRadius:20 + systemMaterial + SPRING_FAST）；
   *  · §4.1 子进父退：先 `openChildDialog`（父退 + 子进）；
   *  · 取消/遮罩 ⇒ `childDialogClosed()` 恢复父弹窗（入规则）；
   *  · 改名成功 ⇒ **不恢复父弹窗**（对象已改名，快照作废）+ 通知创建者刷新列表（§4.2 同类）。
   *
   * ⚠️ 2026-10-12 修复：子组件 `RenameBookDialog` 内 `this.controller?.close()` 无效
   * （SDK 限定只能由创建 controller 的父组件关），所以**本方法持有 renameDialog 引用**，
   * 在 cancel/onRenamed/options.cancel 回调里**主动 close** 它，再决定是否恢复父弹窗。
   */
  private renameDialogCtrl: CustomDialogController | null = null
  private openRenameDialog(): void {
    const renameDialog = new CustomDialogController({
      builder: RenameBookDialog({
        bookData: this.bookData,
        cancel: (): void => {
          // 先关子，再恢复父
          this.renameDialogCtrl?.close()
          this.renameDialogCtrl = null
          this.childDialogClosed()
        },
        onRenamed: (newName: string): void => {
          // 先关子，再通知刷新（不恢复父弹窗：对象已改名，快照作废）
          this.renameDialogCtrl?.close()
          this.renameDialogCtrl = null
          if (this.onBookRenamed) {
            this.onBookRenamed(newName)
          }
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
        // 遮罩/返回键：先关子，再恢复父
        this.renameDialogCtrl?.close()
        this.renameDialogCtrl = null
        this.childDialogClosed()
      }
    })
    this.renameDialogCtrl = renameDialog
    this.openChildDialog(renameDialog)
  }

  cancel: () => void = () => {
  }
  @StorageLink('topRectHeight') topRectHeight: number = 0
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0

  /** 卡片背板：**调用方已通过 `CustomDialogControllerOptions.systemMaterial` 提供材质**，
   *  所以第二个参数传 `true` ⇒ 内容层**一个背景属性都不设**，把弹窗层材质透出来。
   *  详见 `MaterialColumnModifier` 的注释（让开背景只有在"确实有材质兜底"时才安全）。
   *
   *  ⚠️ 2026-09-22 改版：调用方已把 `customStyle` 从 `true` 改成 `false`。
   *  这是材质能显示的**必要条件** —— SDK
   *  `custom_dialog_controller.d.ts:130-134` 原文：
   *    「When this parameter is set to **true**: 1. The rounded corner radius is 0,
   *      and **the background color is transparent**.」
   *  ⇒ `customStyle: true` 时弹窗层根本没有背景，材质无处可画（这正是上次"全透明"的根因）；
   *    只有 `false` 时弹窗才有自己那一层来承载 `systemMaterial`。
   *  万一材质没生效，`MaterialColumnModifier` 会自动落回白实底（不会又变透明）。 */
  private surface: MaterialColumnModifier = new MaterialColumnModifier(Color.White, true)

  // ══════════════════════════════════════════════════════════════════════════
  // 碰一碰 / 隔空传送（2026-10-25 新增）
  // ══════════════════════════════════════════════════════════════════════════
  // 用户需求原文：「第一种是长按单本书籍，出现弹窗则为被选中状态」
  // ⇒ 本弹窗**打开即视为选中**：aboutToAppear 把这本书写进 bridge，
  //    aboutToDisappear 清空。这样「长按单本」与「管理页批量」在分享语义上等价，
  //    而且两条通道（knockShare / gesturesShare）读的是同一份快照。
  // ⚠️ 能力闸门与注册/注销全部在 bridge 内部（逐设备 API 门槛见其文件头）；
  //    不支持的设备上这里只是空转，不会抛、不会提示 —— 静默降级。
  aboutToAppear(): void {
    // ── 按钮数组按域重建（2026-11-09 P3；2026-11-10 修 hide=0 书的假恢复）────────
    // 正常域 5 键：置顶/移动至/隐藏/删除/分享。
    // 隐私域：书籍进入隐私域有两条路——
    //   ① 书级 hide=1 ⇒ 可以「恢复显示」（setHide(false)）；
    //   ② 分组级 show=false ⇒ hide 可能仍是 0，setHide(false) 是 no-op，
    //      只能去分组管理恢复分组。旧实现按 hideNow 选标签、却无条件执行恢复
    //      ⇒ 标签「隐藏」+ 动作「恢复」+ toast 假成功。现在 hide=0 时**不提供**
    //      恢复键（避免假动作），只留置顶/删除/分享。
    const hideNow: boolean = !!this.bookData.hide;
    // 若书所在分组在隐藏子树里，单本 setHide(false) 不会让它回到正常书架；
    // 这种情况不提供「恢复显示」假动作（正确入口是恢复分组）。
    const gid: number = this.bookData.bookGroup ?? -1;
    const groupHidden: boolean = gid > 0 && GroupStore.hiddenIds().indexOf(gid) >= 0;
    if (this.isPrivacyMode) {
      this.buttonListInfo = [
        new buttonList(1, this.bookData.isTop ? '取消置顶' : '置顶', $r('sys.symbol.pin'))
      ];
      if (hideNow && !groupHidden) {
        this.buttonListInfo.push(
          new buttonList(7, '恢复显示', $r('sys.symbol.eye')));
      }
      this.buttonListInfo.push(
        new buttonList(4, '删除', $r('sys.symbol.trash')),
        new buttonList(6, '分享', $r('sys.symbol.share'))
      );
    } else {
      this.buttonListInfo = [
        new buttonList(1, this.bookData.isTop ? '取消置顶' : '置顶', $r('sys.symbol.pin')),
        new buttonList(2, '移动至', $r('sys.symbol.folder')),
        new buttonList(7, '隐藏', $r('sys.symbol.eye_slash')),
        new buttonList(4, '删除', $r('sys.symbol.trash')),
        new buttonList(6, '分享', $r('sys.symbol.share'))
      ];
    }

    const ctx: common.UIAbilityContext =
      this.getUIContext().getHostContext() as common.UIAbilityContext
    BookShareBridge.get().acquire(OWNER_BOOK_INFO, ctx).then((): void => {
      BookShareBridge.get().setSelection(this.singleSelection())
    }).catch((e: Error): void => {
      console.error('share acquire failed: ' + e.message)
    })
  }

  aboutToDisappear(): void {
    BookShareBridge.get().release(OWNER_BOOK_INFO)
  }

  /** 本弹窗当前的选定快照（单本；书籍无可分享文件时为 null） */
  private singleSelection(): ShareSelection | null {
    const path: string = this.bookData.bookUrl ?? ''
    if (path === '') {
      return null
    }
    return buildSelection([this.bookData])
  }

  build() {
    Column(){
      // ══════════════════════════════════════════════════════════════════════
      // 碰一碰/隔空传送 引导气泡（2026-10-25 第 3 版，用户定的 C 方案）
      // ══════════════════════════════════════════════════════════════════════
      // 位置：**卡片最顶部、原有内容之上**（封面/书名行之前）。
      // 行为：`autoHide: false` ⇒ **常驻不消失**（卡片本来就只开一会儿，
      //       用户原话「已经放进来，其实过几秒不消失也没关系」）。
      // ⚠️ 为什么不在页面层用 `.overlay()`（第 2 版的失败原因，留档别再踩）：
      //   `.overlay()` 挂在 `#main`（Navigation 直接子节点）上时，overlay 节点会被
      //   拉伸成整块内容区且丢掉 `HitTestMode.None` ⇒ 吃掉全部命中测试。
      //   真机节点树取证：`Column#main` 的第二个子节点是 `Stack b=[0,400,1320,2848]
      //   hitTest=(空) children=0`，截图渲染正常但每次触摸都是
      //   `W Touch test result is empty.`（`docs/日志.md` 全程）。
      ShareGuideTip({ active: true, autoHide: false })
        .margin({ top: 10 })
      // ── 头部行（2026-10-01 重排，修"书名与右侧图标间距过大、封面/书籍详情溢出"）──
      // 旧结构：左侧 Row 固定 `width('80%')` + 书名 Text 固定 `width('75%')`，
      // 书名把右侧（封面/书籍详情/箭头）挤出边界。新结构：封面图 + 中间列
      // `layoutWeight(1)`（自适应吃剩余宽度、书名/作者超长省略）+ 右侧动作区
      // `flexShrink(0)`（绝不压缩），间距由 layoutWeight 自然分配。
      Row({ space: 12 }){
        // 2026-10-13：走 `resolveBookCover`（四层：自定义 > 自带 > 书源 > 默认）；
        // 换封面/重置后本弹窗恢复时会 `refreshSelfBook` 重查 ⇒ 预览实时同步。
        Image(resolveBookCover(this.bookData))
          .alt($r('app.media.icon_book_default_cover_one'))
          .width(45).height(65)
          .draggable(false)
          .borderRadius(4)
        Column({ space: 4 }){
          Text(this.bookData.bookName).fontSize(16).fontWeight(500).fontColor($r('app.color.color_black_88'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // ── 「重命名」入口（2026-10-05 用户方案：作者行换成重命名入口，不再显示作者）──
          // 规范 §1.2 手写三件套：SymbolGlyph + Haptics.tap() + runJellyClick（+ clickEffect）。
          // 符号名取自 SDK 资源表 `openharmony/toolchains/id_defined.json`：
          //   `{ "type": "symbol", "name": "square_and_pencil", "order": 2504 }`（同表还有 _fill）
          //   —— 不猜名字，按表取值。
          Row({ space: 4 }){
            SymbolGlyph($r('sys.symbol.square_and_pencil'))
              .fontSize(13)
              .fontColor([$r('app.color.color_black_45')])
            Text('重命名').fontSize(12).fontWeight(400).fontColor($r('app.color.color_black_45'))
          }
          .scale({ x: this.renameScale, y: this.renameScale })
          .onClick((): void => {
            Haptics.tap()
            runJellyClick((v: number): void => {
              this.renameScale = v
            })
            this.openRenameDialog()
          })
          .clickEffect(UiMotion.CLICK)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Row({
          space:8
        }){
          // v3.21：自定义封面入口（用户需求：书籍详情前加 symbol 图标按钮）
          Row({
            space:4
          }){
            SymbolGlyph($r('sys.symbol.picture'))
              .fontSize(14)
              .fontColor([$r('app.color.color_black_45')])
            Text('封面').fontSize(12).fontWeight(400).fontColor($r('app.color.color_black_45'))
          }
          .onClick(()=>{
            Haptics.tap();
            // 子弹窗出现 ⇒ 父弹窗退出（出规则，见 coverStyleDialog 联动）
            this.controller?.close()
            this.coverStyleDialog = new CustomDialogController({
              builder: CoverStyleDialog({
                bookData: this.bookData,
                onClose: (): void => {
                  // ⚠️ 2026-10-12：**先真的 close 封面弹窗**。
                  //   `CoverStyleDialog` 内部自己也会 `controller.close()`，但**子组件内
                  //   close() 不可靠**（真机两次验证，见 `ReaderSaveSchemeDialog.ets:205-208`）
                  //   ⇒ 这里由持有引用的调用方补一道，确保它真的关掉；
                  //   否则父弹窗被 `reopenSelf()` 召回、封面弹窗还留着 ⇒ 双弹窗叠加。
                  this.coverStyleDialog?.close()
                  this.coverStyleDialog = null
                  // 子弹窗退出 ⇒ 父弹窗出现（入规则）
                  this.reopenSelf()
                }
              }),
              autoCancel: true,
              alignment: DialogAlignment.Center,
              width: '92%',
              cornerRadius: 20,
              customStyle: false,
              systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
              openAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
              closeAnimation: UiMotion.motionParam(UiMotion.SPRING_FAST),
              cancel: (): void => {
                // ⚠️ 2026-10-12：遮罩/返回键路径同样**必须真的 close**，
                //   只置空引用会让子弹窗留在屏幕上而父弹窗被召回（同 bookMoveGroup 那个坑）。
                this.coverStyleDialog?.close()
                this.coverStyleDialog = null
                this.reopenSelf()
              }
            })
            // 父窗已在上面 this.controller?.close() 真关；这里只负责把子窗交给宿主打开
            DialogHost.openIf(this.coverStyleDialog)
          })
          // ── 「书籍详情」入口（2026-10-18 改为**独立子组**）──────────────────
          // 真机问题：旧实现把 `onClick`（跳详情）挂在**外层 Row** 上，而「封面」是它的
          // 子节点 —— ArkUI 的 `onClick` 会沿父链触发，点「封面」时**两个都执行**
          // （封面弹窗刚建出来就被 `AppRouter.push(BOOK_DETAIL)` 覆盖/打乱）。
          // 现在两个入口各自成组、各挂各的 onClick，外层不再有 onClick。
          Row({
            space:4
          }){
            Text('书籍详情').fontSize(12).fontWeight(400).fontColor($r('app.color.color_black_45'))
            Image($r('app.media.icon_right')).width(20).height(20).fillColor($r('app.color.color_black_45'))
          }
          .onClick(()=>{
            Haptics.tap();
            // 迁 Navigation 第 2 期：详情页已改为 NavDestination，改走路由门面
            AppRouter.push(RouteName.BOOK_DETAIL, this.bookData)
            this.controller?.close()
          })
        }
        .flexShrink(0)
      }
      .alignItems(VerticalAlign.Center)
      .margin(20)
      // v3.21：移除按钮区上下两条 Divider（用户反馈"上下各有一条灰色的线"）
      // 图标区间距与长按分组弹窗同规范（grid_row.d.ts:371 gutter.y；组与取消键间距 24）
      //
      // ══ 2026-10-22 修「底部四个按钮左对齐」══════════════════════════════════
      // ── 根因（不是样式问题，是列数写死）─────────────────────────────────────
      // 这里原来写死 `columns: 5`，而 2026-10-19 按用户要求删掉「加入书单」入口后
      // `buttonListInfo` 只剩 **4 项**（置顶 / 移动至 / 删除 / 分享，见字段注释）。
      // `GridRow` 的列是**等分容器宽度**的（SDK `component/grid_row.d.ts:114-117` 原文
      // 「The width of each column is the content area size of the **GridRow** component
      //   minus the gutter of the grid child components, and then divided by the total
      //   number of columns」）⇒ 5 等分里只填了 4 格，**最右一格留空** ⇒ 整排视觉左偏。
      // ── 修法 ────────────────────────────────────────────────────────────────
      // 列数改为**跟随实际按钮数**（`this.buttonListInfo.length`）⇒ 4 项 = 4 等分 = 铺满。
      // ⚠️ 不要再写死数字：将来加回「加入书单」时数组变 5 项，列数自动跟上，无需再改这里。
      GridRow({
        columns: this.buttonListInfo.length,
        gutter:{ x:0, y:12 }
      }){
        ForEach(this.buttonListInfo,(item:buttonList)=>{
          GridCol(){
            // v3.20：symbol + Q弹（runJellyClick 自驱 scale，与管理页 ManageToolButton 同款）
            MarkToolButton({
              icon: item.icon,
              label: item.id === 1 ? (this.bookData.isTop ? '取消置顶' : '置顶') : item.title,
              onTap: (): void => {
                this.bookInfoButton(item.id)
              }
            })
          }
        })
      }
      .padding({ left:12, right:12, top:8 })
      // v3.21：移除第二条 Divider（用户反馈）
      Column(){
        Text('取消')
          .fontColor(NightMode.isDarkSurface() ? 'rgba(248, 249, 250, 0.88)' : 'rgba(0, 0, 0, 0.88)')
          .fontSize(16).fontWeight(400).lineHeight(24).textAlign(TextAlign.Center)
      }
      .onClick(()=>{
        Haptics.tap();
        this.cancel()
        this.controller?.close()
      })
      .alignItems(HorizontalAlign.Center)
      .margin({ top:24 })
      .padding({bottom:16})

      Flex()
    }
    // 四角都圆（原来是只圆上面两个角、下面两个角贴底）。
    // 配合两个调用点 options 里的 `cornerRadius: 20` + `offset{dx:0,dy:-16}` ⇒ 悬空四圆角矩形。
    // 这里只是**兜底**：材质生效时背景由弹窗层画、圆角也由它裁；
    // 材质不可用时内容层回落成白实底，四角也必须是圆的才不会露直角。
    .borderRadius(20)
    // 背板（2026-09-21 接入沉浸光感）。本卡片宽度铺满、高约 300vp，
    // 不属于官方点名的「接近全屏的超大面积」（官方功耗文档正例 328×216、反例 100%×100%）。
    // 用修饰器而不是 `.backgroundColor(Color.White)`：官方原文「已主动设置背景色…则不呈现
    // 沉浸光感效果」，所以开启时**必须根本不调** backgroundColor，见 MaterialColumnModifier 注释。
    .attributeModifier(this.surface)
    .width('100%')
  }

  // 2026-10-25：`catalogAddShelfDialog`（加入书单弹窗）整块删除 —— 书单功能下线。
  //   原实现是 `@CustomDialog` + `customStyle:false` + `systemMaterial` 的标准居中卡片，
  //   取证与踩坑记录见 git 历史（`SheetOptions` 无 `systemMaterial` 字段那条）。
  //   ⚠️ 回退：需要恢复时从 git 历史取回本段 + `AddToBookListDialog` 组件文件。

  bookInfoButton(id:number){
    switch (id){
      case 1 :
        this.isTopBook(); break;
      case 2 :
        // 「移动至」：打开前先预取分组（2026-10-12），避免弹窗首帧空白
        this.openMoveGroupDialog().catch((e: Error): void => {
          console.error('openMoveGroupDialog failed: ' + e.message)
        }); break;
      case 3 :
        // 2026-10-25：「加入书单」入口与弹窗已随书单功能删除 ⇒ 本分支不再可达
        break;
      case 4 :
        this.openChildDialog(this.bookDelDialog); break;
      // ── 2026-11-09：隐私模式 P1/P3 id=7（设计 docs/隐私模式-立项设计 §4）──────────
      // 正常域：确认弹窗 → 隐藏（本书从正常域消失，弹窗链整条关闭——对象已不可见）。
      // 隐私域：按钮显示「恢复显示」→ 直接 setHide(false) + 刷新（对称操作，无需确认），
      //   弹窗链整条关闭（恢复后本书离开隐私域列表，@Prop 快照作废——同类口径）。
      case 7 :
        if (this.isPrivacyMode) {
          this.restoreFromPrivacy(); break;
        }
        this.openChildDialog(this.bookHideDialog); break;
      case 6 :
        this.shareSingle(); break;
    }
  }

  /**
   * 单本分享（v3.20；2026-10-25 收口到 BookShareBridge）：
   * 与 `BookManagePage.manageShare`、碰一碰、隔空传送**共用同一份**
   * `buildSelection` + `buildSharedData`，所以「三条分享方式发出去的东西」必然一致。
   */
  private async shareSingle(){
    const sel: ShareSelection | null = this.singleSelection()
    if (sel === null) {
      showMessage('该书没有可分享的文件');
      return
    }
    try {
      const shareData: systemShare.SharedData | null = BookShareBridge.buildSharedData(sel)
      if (shareData === null) {
        showMessage('该书没有可分享的文件');
        return
      }
      const controller: systemShare.ShareController = new systemShare.ShareController(shareData)
      const context: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DEFAULT
      })
    } catch (err) {
      const e = err as BusinessError
      showMessage('分享失败：' + e.message)
    }
  }

  //弹窗
 bookDelDialog: CustomDialogController | null = new CustomDialogController({
    builder: confirmDialogExample({
      title: '删除',
      content: '删除后不可恢复（含阅读进度、书签与封面缓存）。',
      confirm: ()=> { this.deleteGroup() },
      // 2026-10-12：取消路径**必须真的 close** 删除确认弹窗，否则它留在屏幕上而长按弹窗被召回
      cancel: ()=> {
        this.bookDelDialog?.close()
        this.childDialogClosed()
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    gridCount: 4,
    customStyle: false,
    cornerRadius: 25,
    // 遮罩/返回键：同上（2026-10-12 一并修）
    cancel: (): void => {
      this.bookDelDialog?.close()
      this.childDialogClosed()
    }
  })

  async deleteGroup() {
    const ok: boolean = await this.deleteBook()
    if (ok) {
      this.cancel()
    }
  }

  // ── 2026-11-09：隐私模式 P1「隐藏」确认弹窗 + 动作 ─────────────────────────
  // 与删除同构（confirmDialogExample），但语义是可逆的：隐藏后走正常域消失。
  bookHideDialog: CustomDialogController | null = new CustomDialogController({
    builder: confirmDialogExample({
      // 2026-11-10：confirmDialogExample 的默认标题是「删除」（删除弹窗复用件），
      // 隐藏弹窗必须显式传 title，否则用户看到「确定删除吗？」（真机反馈）。
      title: '隐藏',
      content: '隐藏后该书只会在隐私模式中可见，可在隐私模式长按恢复。',
      confirm: (): void => { this.hideBook() },
      cancel: (): void => {
        this.bookHideDialog?.close()
        this.childDialogClosed()
      }
    }),
    autoCancel: true,
    alignment: DialogAlignment.Center,
    gridCount: 4,
    customStyle: false,
    cornerRadius: 25,
    cancel: (): void => {
      this.bookHideDialog?.close()
      this.childDialogClosed()
    }
  })

  async hideBook() {
    const ok: boolean = await this.doHideBook()
    if (ok) {
      this.cancel()
    }
  }

  /**
   * 隐私域「恢复显示」（2026-11-10 重写）：**先 await 写库，再广播，再关链**。
   * 旧实现 `setHide(...)` 不 await + `setTimeout(200)` 赌提交，违反工程规范
   * `docs/标准-弹窗与按钮统一规范.md:235`「广播必须发生在 DB 提交之后」。
   * 失败时留在弹窗并提示，不再假报成功。
   */
  async restoreFromPrivacy() {
    if (!this.bookData.id) {
      return
    }
    try {
      await BooksMutation.setHide(this.bookData.id, false)
      ShelfRefresh.books()
      showMessage('已恢复显示')
      this.cancel()
    } catch (e) {
      console.error('restoreFromPrivacy failed: ' + JSON.stringify(e))
      showMessage('恢复失败')
    }
  }

  /** 返回是否真的写库成功；失败不关弹窗，便于重试 */
  async doHideBook(): Promise<boolean> {
    if (!this.bookData.id) {
      return false
    }
    try {
      await BooksMutation.setHide(this.bookData.id, true)
      ShelfRefresh.books()
      showMessage('已隐藏，可在隐私模式中查看')
      return true
    } catch (e) {
      console.error('doHideBook failed: ' + JSON.stringify(e))
      showMessage('隐藏失败')
      return false
    }
  }


  async deleteBook(): Promise<boolean> {
    if (!this.bookData.id) {
      return false
    }
    try {
      // 2026-11-10：await 写库后再广播（旧实现裸调 + setTimeout 200 偷跑）
      await BooksMutation.remove(this.bookData.id)
      ShelfRefresh.books()
      showMessage('删除成功')
      return true
    } catch (e) {
      console.error('deleteBook failed: ' + JSON.stringify(e))
      showMessage('删除失败')
      return false
    }
  }

  async isTopBook(){
    if (this.bookData.id){
      booksUtil.isTopBook(this.bookData.id, !this.bookData.isTop).then((val)=>{
        val?showMessage(!this.bookData.isTop?'置顶成功':'取消置顶成功'):showMessage('数据更新失败')
      })
    }
    // let index = this.booksDataSource.getIndex(this.bookData)
    // this.bookData.isTop = !this.bookData.isTop
    // if (this.bookData.isTop){
    //   this.booksDataSource.deleteData(index)
    //   this.booksDataSource.unshiftData(this.bookData)
    // } else {
    //   let newIndex = this.getIndexByIsTopFalse()
    //   if (newIndex > 1) {
    //     this.booksDataSource.moveDataUpdate(index, newIndex-1,this.bookData)
    //   }
    //   this.booksDataSource.changeData(newIndex > 1?newIndex - 1:index,this.bookData)
    // }
    setTimeout(()=>{
      ShelfRefresh.books()
      this.controller?.close()
    },200)

  }
  //（2026-10-01 已删除 getIndexByIsTopFalse()：唯一调用点早已被注释，其唯一数据依赖
  //  @Consume booksDataSource 正是 140112 闪退源头。）

  //移动分组
  /**
   * 「移动至」弹窗（2026-10-12 改为**打开时新建 controller + 预取分组**）。
   *
   * ── 为什么要改 ────────────────────────────────────────────────────────────
   * 旧实现是**字段初始化器**里 new 一个 controller 并 `open()` 它（参数在组件构造
   * 那一刻就固化了）。而 `BookSelectGroupDialog` 的分组列表是在自己的
   * `aboutToAppear()` 里**异步**查库的 ⇒ 弹窗打开瞬间列表是空的，几百 ms 后
   * 分组才"跳"出来。用户原话：
   *   「进入自定义分组1，长按菜单-移动至，此时未分组还没被刷新出来，过一会儿才刷新出来」。
   *
   * 修法（与 `openRenameDialog()` 同款，符合规范 §4.4「参数动态更新无效 ⇒
   * 打开瞬间 new 一个新 controller」）：
   *   ① **先 `await` 预取分组**（`bookGroupUtils.prefetchGroups`）；
   *   ② 再把结果经 `presetGroups` 传给弹窗 ⇒ 首帧就有完整列表；
   *   ③ 每次打开都 new controller，参数天然是当次最新。
   */
  private bookMoveGroup: CustomDialogController | null = null
  private async openMoveGroupDialog(): Promise<void> {
    // 2026-11-01：改为**页面级**打开（IndexShelf.onMoveBookRequest）。
    //   原来在"正在关闭的弹窗组件"里 new CustomDialogController，真机上二级弹窗的
    //   @State 绑定会失效：数据/点击都正常，但展开、重绘不生效（用户：单书移动至"死了"，
    //   分组/批量的移动至正常，唯一差别就是中间多一层弹窗）。
    AppStorage.setOrCreate<number>('SHELF_MOVE_BOOK_ID', this.bookData.id ?? 0)
    // 2026-11-02 第 26 轮（B⑤）：**删掉 `SHELF_MOVE_BOOK_GROUP` 这个通道**。
    //   它传的是 `this.bookData.bookGroup` —— 创建瞬间的**书快照**，移动后不刷新，
    //   真机四场景里没有一次等于书实际所在组（还会跨书串值：另一本书拿到上一本的目标组）。
    //   现在 `IndexShelf.openPageBookMoveDialog` 按 bookId **现查数据库**取当前分组，
    //   这个键既没人读，也不该再写（留着只会让人以为"它会生效"）。
    this.controller?.close()
    return
    // ① 预取（失败返回空数组，弹窗退回自己的异步兜底路径，不会卡住打开动作）
    const groups: BookGroups[] = await bookGroupUtils.prefetchGroups(this.bookData.bookType)
    const dlg = new CustomDialogController({
      builder: BookSelectGroupDialog({
        moveGroup: (): void => {
          setTimeout((): void => {
            this.bookMoveGroup?.close()
            this.bookMoveGroup = null
            this.controller?.close()
            ShelfRefresh.books()
          }, 200)
        },
        // 子退父进：移动分组弹窗被取消（取消按钮/遮罩）⇒ 本弹窗恢复
        //
        // ⚠️ 2026-10-12 修「取消按钮点了循环」：**必须先真正 close 子弹窗**。
        //   旧写法这里是 `this.bookMoveGroup = null; this.childDialogClosed()` ——
        //   **只把引用置空、根本没关**，而 `BookSelectGroupDialog` 内部自己的
        //   `this.controller?.close()` 在 `@CustomDialog` 子组件里又是空操作
        //   ⇒ 子弹窗一直留在屏幕上，父弹窗却被 `childDialogClosed()` 召回来了
        //   ⇒ 两个弹窗叠着，再操作就是用户说的"循环"。
        //   现在：关闭子弹窗（唯一持有引用的地方）→ 清引用 → 恢复父弹窗。
        onClose: (): void => {
          this.bookMoveGroup?.close()
          this.bookMoveGroup = null
          this.childDialogClosed()
        },
        // ── 新建分组成功后**真开真关**重开本弹窗（2026-10-13）────────────────
        // 旧实现：弹窗自己 `setTimeout(500) → getGroupList()` 刷新，但点「+」时它
        // 已经被 `close()` ⇒ 刷新写在已销毁的实例上；重开时 `aboutToAppear` 又用
        // `presetGroups`（创建瞬间的旧快照）覆盖列表 ⇒ 新分组**永远不出现**。
        // 现在：关掉旧实例 → 重新 `prefetchGroups()` → new controller → open，
        // `presetGroups` 天然是当次最新（与本文件 `openRenameDialog` 同款"打开瞬间重建"）。
        onGroupCreated: (): void => {
          this.bookMoveGroup?.close()
          this.bookMoveGroup = null
          this.openMoveGroupDialog().catch((e: Error): void => {
            console.error('openMoveGroupDialog after create failed: ' + e.message)
          })
        },
        oldGroupId: this.bookData.bookGroup,
        currentIndex: this.bookData.bookType,
        Ids: this.bookData.id,
        // ② 预取好的快照 ⇒ 弹窗首帧就成型
        presetGroups: groups
      }),
      height: 400,
      // 2026-11-01：与分组移动弹窗一致（分组移动显式 92%），避免二级弹窗测量过窄
      width: '92%',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25,
      // ── 沉浸光感材质（2026-09-22 用户要求）─────────────────────────────────
      // 走官方对弹窗的正规渠道 `CustomDialogControllerOptions.systemMaterial`
      // （`custom_dialog_controller.d.ts:681`，@since 26.0.0）。
      // 配套：`BookSelectGroupDialog` 的根 Column 用 `MaterialColumnModifier(Color.White, true)`
      // 让出背景（否则白底会挡住材质）。
      systemMaterial: ImmersiveMaterialUtil.sheetMaterial(),
      // 遮罩 / 返回键：与取消按钮同一条收尾路径 —— **必须真的 close 子弹窗**，
      // 否则同样会出现"子弹窗还在、父弹窗冒出来"（2026-10-12 一并修）。
      cancel: (): void => {
        this.bookMoveGroup?.close()
        this.bookMoveGroup = null
        this.childDialogClosed()
      }
    })
    this.bookMoveGroup = dlg
    this.openChildDialog(dlg)
  }

  //刷新懒加载数据
  async refreshLazyData(){
    // this.booksDataSource.reloadNewData([this.bookData])
  }

}

