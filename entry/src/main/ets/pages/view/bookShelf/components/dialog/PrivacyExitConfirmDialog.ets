/**
 * 退出隐私模式确认弹窗（2026-11-09 P3，设计 docs/隐私模式-立项设计-2026-11-09.md §4）。
 * 轻确认卡：标题 + 副文案 + 取消/确认 双键；材质四件套由调用方 options 提供，
 * 内容层 MaterialColumnModifier 让出背景（与素材操作窗 SkinLibActionDialog 同款）。
 * 关闭铁律：不 self-close，回调交调用方 DialogHost 关（RenameBookDialog 先例）。
 */
import { Haptics } from '../../../../../common/utils/Haptics';
import { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil';
import { NightMode } from '../../../../../common/utils/NightMode';

@CustomDialog
export struct PrivacyExitConfirmDialog {
  controller?: CustomDialogController
  onConfirm: () => void = (): void => {}
  onCancel: () => void = (): void => {}
  /** 内容层背板（调用方注入） */
  surface: MaterialColumnModifier | null = null

  private fg(): string {
    return NightMode.isDarkSurface() ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.88)';
  }

  private sub(): string {
    return NightMode.isDarkSurface() ? 'rgba(248,249,250,0.5)' : 'rgba(0,0,0,0.5)';
  }

  build() {
    Column({ space: 12 }) {
      Text('退出隐私模式')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())
      Text('退出后，隐藏的分组与书籍将回到正常书架中隐藏。')
        .fontSize(12)
        .fontColor(this.sub())
        .width('100%')

      Row({ space: 12 }) {
        Text('取消')
          .fontSize(14)
          .fontColor(this.fg())
          .padding({ left: 24, right: 24, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor(NightMode.isDarkSurface() ? 'rgba(255,255,255,0.10)' : 'rgba(0,0,0,0.06)')
          .onClick(() => {
            Haptics.tap();
            this.onCancel();
          })
        Text('退出')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(NightMode.isDarkSurface() ? 'rgba(19,19,19,0.9)' : '#FFFFFF')
          .padding({ left: 24, right: 24, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor(NightMode.isDarkSurface() ? 'rgba(248,249,250,0.9)' : 'rgba(0,0,0,0.8)')
          .onClick(() => {
            Haptics.tap();
            this.onConfirm();
          })
      }
      .margin({ top: 6 })
    }
    .padding(20)
    .width('100%')
    .borderRadius(20)
    .attributeModifier(this.surface !== null ? this.surface : undefined)
    .alignItems(HorizontalAlign.Center)
  }
}
