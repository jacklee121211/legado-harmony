/**
 * 本地批量导入的进度弹窗（2026-12-05，用户口径：进度条的意义是「挡住用户操作 + 随时能取消」）。
 *
 * ── 为什么需要它 ─────────────────────────────────────────────────────────────
 * 导入循环本来就是逐本串行的，但界面上没有任何反馈：上百本要跑一两分钟，看起来像没反应，
 * 用户很容易再点一次「导入」（两批并行）或去点别的。弹窗是模态的 ⇒ 导入期间挡住操作。
 *
 * ── 进度数据怎么进弹窗 ───────────────────────────────────────────────────────
 * 走 AppStorage（`IndexShelf.pickLocalBooks` 的导入循环写，这里用 `@StorageLink` 读），
 * **不走构造参数** —— 弹窗构造参数不支持动态更新（项目规范铁律 9），而进度是持续变化的。
 * ⚠️ `@StorageLink` 要求编译期字面量，所以键名在这里写死；写端用同样的字面量，改键名两处一起改。
 *
 * ── 关闭铁律 ───────────────────────────────────────────────────────────────
 * 不 self-close：点「取消导入」只通知调用方，由调用方在回滚完成后关（PrivacyExitConfirmDialog 先例）。
 * 材质四件套由调用方 options 提供，内容层 `MaterialColumnModifier` 让出背景。
 */
import { Haptics } from '../../../../../common/utils/Haptics';
import { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil';
import { NightMode } from '../../../../../common/utils/NightMode';

@CustomDialog
export struct ImportProgressDialog {
  controller?: CustomDialogController
  /** 点「取消导入」/ 返回键：调用方据此停止后续导入并清掉本次已导入的 */
  onCancel: () => void = (): void => {}
  /** 内容层背板（调用方注入） */
  surface: MaterialColumnModifier | null = null

  /** 已处理（成功 + 失败）/ 总数 / 当前这本的文件名 / 是否正在回滚 */
  @StorageLink('importDone') done: number = 0
  @StorageLink('importTotal') total: number = 0
  @StorageLink('importName') name: string = ''
  @StorageLink('importCancelling') cancelling: boolean = false

  private fg(): string {
    return NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.88)';
  }

  private sub(): string {
    return NightMode.isDarkSurface() ? 'rgba(248,249,250,0.5)' : 'rgba(0,0,0,0.5)';
  }

  build() {
    Column({ space: 12 }) {
      Text(this.cancelling ? '正在取消…' : '正在导入书籍')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())
      Progress({ value: this.done, total: Math.max(1, this.total), type: ProgressType.Linear })
        .width('100%')
        .color(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.9)' : 'rgba(0,0,0,0.8)')
      Text(`${this.done} / ${this.total}`)
        .fontSize(12)
        .fontColor(this.sub())
      if (this.name.length > 0) {
        Text(this.cancelling ? '清除本次导入的书籍…' : this.name)
          .fontSize(12)
          .fontColor(this.sub())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      Text(this.cancelling ? '请稍候' : '取消导入')
        .fontSize(14)
        .fontColor(this.cancelling ? this.sub() : this.fg())
        .padding({ left: 24, right: 24, top: 9, bottom: 9 })
        .borderRadius(18)
        .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.06)')
        .margin({ top: 6 })
        .onClick(() => {
          if (this.cancelling) {
            return;   // 回滚中：重复点无效
          }
          Haptics.tap();
          this.onCancel();
        })
    }
    .padding(20)
    .width('100%')
    .borderRadius(20)
    .attributeModifier(this.surface !== null ? this.surface : undefined)
    .alignItems(HorizontalAlign.Center)
  }
}
