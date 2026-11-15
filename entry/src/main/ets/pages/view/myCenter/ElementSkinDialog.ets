/**
 * 「元素皮肤」在线弹窗（2026-11-15 改版新增）。
 *
 * ── 是什么 ──────────────────────────────────────────────────────────────────
 * 面板每个元素组（正文区域 / 信息窗·传统 / 跃显 / 顶部留白 / 底部留白）第一行
 * 「无」旁边的「在线主题库」chip 打开的**元素维度**弹窗（与总弹窗 SkinStoreDialog 不同：
 * 总弹窗是包维度浏览 + 分类；本弹窗只围绕**一个元素组**选皮肤）。
 *
 * ── 结构（用户 2026-11-15 拍板）────────────────────────────────────────────
 *   上：**已下载缓存** —— 本机所有 local 包里含本组任一 key 的，**按包安装顺序无限保存**
 *       （不像素材库的 5 张上限）；当前使用中的高亮；点按 = 应用该组（applyPackGroup）。
 *   下：**点击获取** —— 在线目录里含本组任一 key 的包；与本机已装按 id 排重：
 *       已下载 ⇒ 角标「已下载」，点击提示已存在并直接应用；未下载 ⇒ 点击下载安装后应用。
 *
 * ── 应用语义 ────────────────────────────────────────────────────────────────
 * 只应用本组（`SkinStore.applyPackGroup`），不碰其它元素 —— 与总弹窗子分类同一条通路。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Haptics } from '../../../common/utils/Haptics';
import { NightMode } from '../../../common/utils/NightMode';
import { SkinStore, SkinElemSel } from '../../../common/theme/SkinStore';
import { SkinCatalog, CatalogSkin } from '../../../common/theme/SkinCatalog';
import { SkinInstaller, SkinInstallResult } from '../../../common/theme/SkinInstaller';
import { SkinPack, SKIN_SOURCE_LOCAL, skinPreviewBandVp } from '../../../common/theme/SkinCore';

const TAG: string = 'ElemSkinUI';
const DOMAIN: number = 0x0000;

@CustomDialog
export struct ElementSkinDialog {
  controller?: CustomDialogController
  onClose: () => void = (): void => {}
  /** 组名（标题与 toast 用，如「正文区域」「顶部留白」） */
  @Prop groupTitle: string = ''
  /** 组内元素 key（应用范围；与 SKIN_CATALOG_TABS 的组同源） */
  @Prop groupKeys: string[] = []

  @State private items: CatalogSkin[] = [];
  @State private loading: boolean = false;
  @State private busyId: string = '';
  @State private failMsg: string = '';
  /** 应用/删除后自增，强制卡片重算（注册表不是可观察状态） */
  @State private tick: number = 0;

  // ── 夜间配色（与 SkinStoreDialog 同一套口径） ──────────────────────────────
  private dark(): boolean {
    return NightMode.isDarkSurface();
  }
  private txtMain(): string {
    return this.dark() ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.82)';
  }
  private txtSub(): string {
    return this.dark() ? 'rgba(248,249,250,0.6)' : 'rgba(0,0,0,0.52)';
  }
  private txtFaint(): string {
    return this.dark() ? 'rgba(248,249,250,0.4)' : 'rgba(0,0,0,0.4)';
  }
  private cardBg(): string {
    return this.dark() ? 'rgba(255,255,255,0.07)' : 'rgba(0,0,0,0.04)';
  }
  private softBg(): string {
    return this.dark() ? 'rgba(255,255,255,0.1)' : 'rgba(0,0,0,0.06)';
  }

  aboutToAppear(): void {
    this.items = SkinCatalog.load();
    this.reload();
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(msg: string): void {
    this.getUIContext().getPromptAction().showToast({ message: msg });
  }

  private reload(): void {
    this.loading = true;
    SkinCatalog.refreshIfStale().then((list: CatalogSkin[]): void => {
      this.items = list;
      this.failMsg = SkinCatalog.lastFail();
      this.loading = false;
    }).catch((): void => {
      this.loading = false;
    });
  }

  private installedVersion(id: string): number {
    return SkinStore.installedVersion(id);
  }

  /** 包是否含本组任一 key（已下载缓存的收录判据） */
  private packCoversGroup(p: SkinPack): boolean {
    for (let i = 0; i < this.groupKeys.length; i++) {
      if (SkinStore.packHasSlot(p.id, this.groupKeys[i])) {
        return true;
      }
    }
    return false;
  }

  /** 本组当前使用的包 id（'' = 没有在使用包素材） */
  private activePackIdOfGroup(): string {
    for (let i = 0; i < this.groupKeys.length; i++) {
      const sel: SkinElemSel | null = SkinStore.elemSel(this.groupKeys[i]);
      if (sel !== null && sel.sourcePack !== undefined && sel.sourcePack !== '') {
        return sel.sourcePack;
      }
    }
    return '';
  }

  /** 已下载缓存：本机 local 包 ∩ 含本组 key，按注册顺序（≈下载顺序）无限列出 */
  private cachedPacks(): SkinPack[] {
    const packs: SkinPack[] = SkinStore.listPacks();
    const out: SkinPack[] = [];
    for (let i = 0; i < packs.length; i++) {
      if (packs[i].source !== SKIN_SOURCE_LOCAL) {
        continue;
      }
      if (this.packCoversGroup(packs[i])) {
        out.push(packs[i]);
      }
    }
    return out;
  }

  /** 目录里含本组 key 的条目（「点击获取」列表） */
  private onlineEntries(): CatalogSkin[] {
    const out: CatalogSkin[] = [];
    for (let i = 0; i < this.items.length; i++) {
      const e: CatalogSkin = this.items[i];
      for (let j = 0; j < this.groupKeys.length; j++) {
        if (e.elems.indexOf(this.groupKeys[j]) >= 0) {
          out.push(e);
          break;
        }
      }
    }
    return out;
  }

  /** 应用一个已下载包的本组元素（已缓存列表与"已存在"兜底共用） */
  private applyCached(p: SkinPack): void {
    SkinStore.applyPackGroup(p.id, this.groupKeys);
    SkinStore.ensureOn();
    this.tick++;
    this.toast('已应用：' + p.name);
  }

  /**
   * 在线获取（仅本组）：下载安装后应用本组；已存在的包**不重复下载**——
   * 提示后直接应用（点了获取 = 想用它）。
   */
  private async fetchOnline(entry: CatalogSkin): Promise<void> {
    if (this.installedVersion(entry.id) >= 0) {
      Haptics.tap();
      const p: SkinPack | null = SkinStore.activePackById(entry.id);
      if (p !== null && this.packCoversGroup(p)) {
        this.toast('「' + entry.name + '」已下载');
        this.applyCached(p);
      } else {
        this.toast('「' + entry.name + '」已下载（不含本元素皮肤）');
      }
      return;
    }
    const ctx: common.UIAbilityContext = this.ctx();
    this.busyId = entry.id;
    const safeFile: string = SkinInstaller.safeZipFileName(entry.file);
    if (safeFile.length === 0) {
      this.busyId = '';
      this.toast('主题库文件名不合法');
      return;
    }
    const dir: string = ctx.cacheDir + '/skin_dl';
    let tmp: string = '';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      tmp = dir + '/' + safeFile;
    } catch (e) {
      this.busyId = '';
      this.toast('准备下载目录失败');
      return;
    }
    const ok: boolean = await SkinCatalog.downloadToFile(entry.url, tmp);
    if (!ok) {
      this.busyId = '';
      this.toast(SkinCatalog.lastFail());
      return;
    }
    if (entry.previewUrl.length > 0) {
      SkinInstaller.cachePreview(ctx, entry.id, entry.previewUrl);
    }
    const res: SkinInstallResult = await SkinInstaller.installZipFile(ctx, tmp, entry.sha256,
      entry.id, entry.version);
    try {
      fs.unlinkSync(tmp);
    } catch (e) {
      // 清理失败不影响安装结果
    }
    this.busyId = '';
    if (!res.ok) {
      hilog.warn(DOMAIN, TAG, 'install rejected: %{public}s', res.reason);
      this.toast(res.reason);
      return;
    }
    SkinStore.applyPackGroup(entry.id, this.groupKeys);
    SkinStore.ensureOn();
    this.tick++;
    this.toast('已获取并应用：' + entry.name);
  }

  private fmtSize(bytes: number): string {
    if (bytes <= 0) {
      return '';
    }
    if (bytes >= 1024 * 1024) {
      return (bytes / 1024 / 1024).toFixed(1) + 'MB';
    }
    return Math.round(bytes / 1024) + 'KB';
  }

  @Builder
  private cachedCard(p: SkinPack) {
    Row({ space: 10 }) {
      Text(p.name.length > 0 ? p.name.substring(0, 1) : '主')
        .width(44)
        .height(44)
        .borderRadius(10)
        .textAlign(TextAlign.Center)
        .fontSize(16)
        .backgroundColor(p.previewColor ? p.previewColor : this.softBg())
      Column({ space: 3 }) {
        Text(p.name)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.txtMain())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text((p.author ? p.author : '本地') + ' · v' + String(p.version ?? 0))
          .fontSize(11)
          .fontColor(this.txtSub())
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.activePackIdOfGroup() === p.id) {
        Text('使用中')
          .fontSize(11)
          .fontColor('#007DFF')
          .border({ width: 1, color: '#007DFF', radius: 10 })
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      } else {
        Button('应用')
          .fontSize(12)
          .height(30)
          .padding({ left: 12, right: 12 })
          .onClick((): void => {
            Haptics.tap();
            this.applyCached(p);
          })
      }
    }
    .width('100%')
    .padding(10)
    .borderRadius(12)
    .backgroundColor(this.cardBg())
  }

  @Builder
  private onlineCard(entry: CatalogSkin) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        if (SkinStore.localPreviewPath(entry.id).length > 0) {
          Image(SkinStore.localPreviewPath(entry.id))
            .width(44)
            .height(44)
            .borderRadius(10)
            .objectFit(ImageFit.Cover)
            .draggable(false)
        } else {
          Text(entry.name.length > 0 ? entry.name.substring(0, 1) : '主')
            .width(44)
            .height(44)
            .borderRadius(10)
            .textAlign(TextAlign.Center)
            .fontSize(16)
            .backgroundColor(entry.previewColor.length > 0 ? entry.previewColor : this.softBg())
        }
        Column({ space: 3 }) {
          Row({ space: 6 }) {
            Text(entry.name)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.txtMain())
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
            if (this.installedVersion(entry.id) >= 0) {
              // 排重角标（按 id 判定）：同一包不再重复下载
              Text('已下载')
                .fontSize(9)
                .fontColor('#007DFF')
                .border({ width: 1, color: '#007DFF', radius: 8 })
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            }
          }
          Text((entry.author.length > 0 ? entry.author : '官方') + ' · v' + String(entry.version)
            + (this.fmtSize(entry.size).length > 0 ? (' · ' + this.fmtSize(entry.size)) : ''))
            .fontSize(11)
            .fontColor(this.txtSub())
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (this.busyId === entry.id) {
          Text('下载中…')
            .fontSize(12)
            .fontColor(this.txtSub())
        } else if (this.installedVersion(entry.id) >= 0
          && this.installedVersion(entry.id) >= entry.version) {
          Text('已下载')
            .fontSize(12)
            .fontColor(this.txtFaint())
            .onClick((): void => {
              // 已存在：提示（点击获取位对已下载条目的兜底入口）
              Haptics.tap();
              const p: SkinPack | null = SkinStore.activePackById(entry.id);
              if (p !== null && this.packCoversGroup(p)) {
                this.toast('「' + entry.name + '」已下载');
                this.applyCached(p);
              } else {
                this.toast('「' + entry.name + '」已下载（不含本元素皮肤）');
              }
            })
        } else {
          Button(this.installedVersion(entry.id) >= 0 ? '更新' : '获取')
            .fontSize(12)
            .height(30)
            .padding({ left: 12, right: 12 })
            .onClick((): void => {
              Haptics.tap();
              this.fetchOnline(entry);
            })
        }
      }
      .width('100%')
      // 元素形状预览带（2026-11-15）：按本弹窗元素的真实比例收口，Contain 完整显示
      if (entry.previewUrl.length > 0 || SkinStore.localPreviewPath(entry.id).length > 0) {
        Image(SkinStore.localPreviewPath(entry.id).length > 0
          ? SkinStore.localPreviewPath(entry.id) : entry.previewUrl)
          .width('100%')
          .height(skinPreviewBandVp(this.groupTitle))
          .objectFit(ImageFit.Contain)
          .backgroundColor(entry.previewColor.length > 0 ? entry.previewColor : this.softBg())
          .borderRadius(8)
          .draggable(false)
      }
    }
    .width('100%')
    .padding(10)
    .borderRadius(12)
    .backgroundColor(this.cardBg())
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text(this.groupTitle + ' · 在线皮肤')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.txtMain())
        Blank()
        Text(this.loading ? '同步中…' : '刷新')
          .fontSize(13)
          .fontColor('#007DFF')
          .onClick((): void => {
            if (!this.loading) {
              Haptics.tap();
              this.loading = true;
              SkinCatalog.refreshNow().then((list: CatalogSkin[]): void => {
                this.items = list;
                this.failMsg = SkinCatalog.lastFail();
                this.loading = false;
              }).catch((): void => {
                this.loading = false;
              });
            }
          })
      }
      .width('100%')

      if (this.failMsg.length > 0) {
        Text(this.failMsg)
          .fontSize(11)
          .fontColor('#FF8A73')
          .width('100%')
      }

      Scroll() {
        Column({ space: 8 }) {
          // ── 上：已下载缓存（按顺序无限保存；当前使用中高亮） ──────────────────
          Text('已下载（' + String(this.cachedPacks().length) + '）')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.txtMain())
            .width('100%')
          if (this.cachedPacks().length === 0) {
            Text('还没有可用的在线皮肤——从下方「点击获取」下载')
              .fontSize(12)
              .fontColor(this.txtFaint())
              .width('100%')
              .padding({ top: 6, bottom: 6 })
          } else {
            ForEach(this.cachedPacks(), (p: SkinPack) => {
              this.cachedCard(p)
            }, (p: SkinPack) => p.id + '_c_' + String(this.tick)
              + '_' + String(this.installedVersion(p.id)))
          }

          // ── 下：点击获取（仅本元素的在线皮肤；已下载角标排重） ──────────────────
          Text('在线获取（仅' + this.groupTitle + '）')
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.txtMain())
            .width('100%')
            .margin({ top: 8 })
          if (this.onlineEntries().length === 0) {
            Text(this.items.length > 0 ? '主题库暂时没有适合本元素的皮肤' : '目录暂不可用，请刷新')
              .fontSize(12)
              .fontColor(this.txtFaint())
              .width('100%')
              .padding({ top: 6, bottom: 6 })
          } else {
            ForEach(this.onlineEntries(), (entry: CatalogSkin) => {
              this.onlineCard(entry)
            }, (entry: CatalogSkin) => entry.id + '_o_v' + String(entry.version)
              + '_' + String(this.tick) + '_' + String(this.installedVersion(entry.id))
              + '_' + this.busyId)
          }
        }
        .width('100%')
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .width('100%')
      .constraintSize({ maxHeight: 460 })

      Row() {
        Blank()
        Button('完成')
          .fontSize(14)
          .height(38)
          .padding({ left: 22, right: 22 })
          .onClick((): void => {
            Haptics.tap();
            this.controller?.close();
            this.onClose();
          })
      }
      .width('100%')
    }
    .padding(20)
    .width('100%')
  }
}
