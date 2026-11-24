import { ThemeStorageKey } from "../../common/constants/Theme"
import { ThemeItem } from "../../common/model/Theme"
import { Haptics } from "../../common/utils/Haptics"

@CustomDialog
export default struct confirmDialogExample {

  controller?: CustomDialogController
  // 若尝试在CustomDialog中传入多个其他的Controller，以实现在CustomDialog中打开另一个或另一些CustomDialog，那么此处需要将指向自己的controller放在所有controller的后面
  cancel: () => void = () => {
  }
  confirm: () => void = () => {
  }
  /**
   * 确认动作名（显示为「确定{title}吗？」）。
   *
   * ⚠️ 2026-11-10：默认值从「删除」改为中性「执行操作」——这个组件同时服务
   * 删除/隐藏等不同语义，默认「删除」会让复用方忘传时显示假文案（真机已发生：
   * 长按书籍→隐藏 显示「确定删除吗？」）。调用方**必须**显式传动作名。
   */
  @Prop title:string = '执行操作'
  /**
   * 可选的补充说明（2026-11-10）：删除分组/书这类不可逆动作必须写清后果。
   * 空串不渲染，旧调用点行为不变。
   */
  @Prop content:string = ''
  // 主题颜色
  @StorageProp(ThemeStorageKey.THEME) theme: ThemeItem = {} as ThemeItem

  build() {
    Column() {
      Text(`确定${this.title}吗？` ).fontWeight(600).maxLines(1).minFontSize(12).maxFontSize(20).margin({ top: 20, bottom: 10 })
      if (this.content.length > 0) {
        Text(this.content)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .textAlign(TextAlign.Center)
          .width('80%')
          .margin({ bottom: 10 })
      }
      Row({space:24}) {
        Text('取消')
          .onClick(() => {
            Haptics.tap();
            // 2026-11-10：**去掉 controller 依赖**。真机实证（批量管理→删除确认）：
            // `this.controller` 在部分宿主（NavDestination 内经 DialogHost.open）下不可用，
            // 旧写法 `if (controller != undefined) { close; cancel() }` 在此整体失效
            // ⇒ 按钮"看得见点不动"（蒙层/autoCancel 活着，内容全死）。
            // 九修先例：关闭动作必须由**宿主侧**驱动（BookManagePage openMoveGroup
            // 补 onClose 的同款坑第三次落地）。controller 可用时顺手关，不可用则
            // 由宿主的 cancel/confirm 回调负责关闭。
            this.controller?.close()
            this.cancel()
          })
          .borderRadius(15)
          .padding({left:30,right:30,top:10,bottom:10})
          .fontColor(this.theme.mainColor)
          .backgroundColor(this.theme.secondColor)
        Text('确认')
          .onClick(() => {
            Haptics.tap();
            this.controller?.close()
            this.confirm()
          })
          .borderRadius(15)
          .padding({left:30,right:30,top:10,bottom:10})
          .fontColor(Color.White)
          .backgroundColor(this.theme.mainColor)
      }.padding({top:20,bottom:20})
    }
  }
}