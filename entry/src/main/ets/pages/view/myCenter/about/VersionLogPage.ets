import { SetHead } from '../../../../componets/myset/SetHead'
import UiMotion from '../../../../common/utils/UiMotion'
import { ShelfColors } from '../../../../common/utils/NightMode'
import { ThemeStorageKey } from '../../../../common/constants/Theme'
import { ThemeItem } from '../../../../common/model/Theme'
// ── 更新日志数据（2026-11-30 起由**版本管理器**生成）──────────────────────────
// ⚠️ 内容不再手写，**也不来自 git 提交备注**：
//    真源是 `tools/version-manager/data/version.json`，
//    生成器是 `tools/version-manager/gen.mjs`（写产物），
//    入口是双击 `tools/version-manager/打开版本管理器.cmd`（改完点「保存并提交」）。
//    `.githooks/pre-commit` 只做看门人：产物与真源不一致就拒绝提交。
//    `AppScope/app.json5` 的 versionName/versionCode 由同一次生成同步（见 VersionLogData.ets 头注释）。
//    默认只展示**当前版本**一条（`currentOnly`），历史 36 个版本都在真源里，改一个开关即可放出。
//    ⚠️ 旧注释曾写「只保留最近 20 个版本」/「由 commit-msg 钩子同步」——**都与实现不符，已更正**。
import { VERSION_LOGS, VersionEntry } from './VersionLogData'

@Component
export default struct VersionLogPage {
  @StorageLink('bottomRectHeight') bottomRectHeight: number = 0
  @StorageLink('topRectHeight') topRectHeight: number = 0
  /** 全局主题（2026-10-12：本页底色改为跟随主题渐变） */
  @StorageProp(ThemeStorageKey.THEME) theme: ThemeItem = {} as ThemeItem

  build() {
    NavDestination() {
      Column() {
        Blank(this.topRectHeight)
        SetHead({ titleName: '更新日志' })
        Scroll() {
          Column({ space: 16 }) {
            ForEach(VERSION_LOGS, (entry: VersionEntry) => {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  // ⚠️ 2026-11-05 修「日期溢出」：原来两个 Text 都没有宽度约束，
                  //   版本号标题一长就整行占满（还会换行），把日期挤到卡片外面
                  //   （真机 dump：版本 [121,328][1153,454] 换行 2 行，日期 [1180,368][1320,415]
                  //    右缘直接顶到屏幕 1320，而卡片内容右界只有 1199）。
                  //   ⇒ 版本号 `layoutWeight(1)` 吃剩余宽（可自由换行），日期 `flexShrink(0)`
                  //     先按自身内容量出宽度、不参与压缩；行内竖向顶对齐，标题换行时日期停在首行。
                  Text(entry.version)
                    .fontSize(16).fontWeight(600)
                    .fontColor($r('app.color.text_primary'))
                    .layoutWeight(1)
                  if (entry.date !== '') {
                    Text(entry.date).fontSize(12).opacity(0.45).flexShrink(0)
                  }
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)

                ForEach(entry.items, (item: string, idx: number) => {
                  Row({ space: 8 }) {
                    Text(`${idx + 1}.`)
                      .fontSize(14).opacity(0.45)
                    Text(item)
                      .fontSize(14)
                      .fontColor($r('app.color.text_primary'))
                      .layoutWeight(1)
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
                })
              }
              .width('100%')
              .padding(16)
              .backgroundColor($r('app.color.card_bg'))
              .borderRadius(10)
              .shadow({ radius: 12, color: 'rgba(0, 0, 0, 0.06)', offsetX: 0, offsetY: 4 })
            })
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: this.bottomRectHeight + 20 })
        }
        .layoutWeight(1)
        // 子内容 < 视口时 Scroll 默认居中（align 默认 Alignment.Center）⇒ 显式 Top 才顶部起排；依据 documentId `FAQ/UI框架/组件使用/如何解决Scroll组件设置高度限制后_无法顶部对齐的问题/faqs-arkui-725`（官方结论：「设置 .align(Alignment.Top) 属性实现Scroll子组件顶部排布」）与 SDK `ets/component/common.d.ts:20280`（align 生效组件列表含 [Scroll]）/`:20310`（align(value: Alignment)）
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
      .width('100%')
      .height('100%')
      // 2026-10-12 适配全局主题渐变（与书架/我的同款配色对与 stop）
      .linearGradient({
        direction: GradientDirection.Bottom,
        colors: ShelfColors.pageGradient(this.theme.mainColor, this.theme.secondColor)
      })
    }
    .hideTitleBar(true)
    .systemTransition(UiMotion.pageTransition(UiMotion.T_SETTING))
  }
}
