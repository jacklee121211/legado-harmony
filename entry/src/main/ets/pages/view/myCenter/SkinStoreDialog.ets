/**
 * 「在线主题库」弹窗（2026-11-13，在线主题库 P1）。
 *
 * ── 为什么单独一个弹窗 ──────────────────────────────────────────────────────
 * 主题-阅读器面板已经很长（元素选择/素材库/微调/边框/跃显…）；主题库是"浏览 + 下载 + 管理"，
 * 放进面板会淹没主流程。这里只做四件事：
 *   ① 列目录（`SkinCatalog`，缓存优先 + 可手动刷新）
 *   ② 下载 zip → 交给 `SkinInstaller.installZipFile()`（**单一通路**，校验/解压/注册都在那边）
 *   ③ 下载成功后**直接整套应用**（`SkinStore.applyPresetPack`，与面板"方案"同语义）
 *   ④ 已装的包支持「应用 / 删除」；另留一个「从文件导入主题包」入口（离线/调试用）
 *
 * ── 结构约定（与 SkinInfoDialog 同款，真机验证过）────────────────────────────
 *   · `@CustomDialog` 必须在 `@Component` 的 build 里实例化 ⇒ 本文件是独立 struct，
 *     由 `ReaderSkinPanel.openSkinStore()` 通过 `DialogHost.open(new CustomDialogController(...))` 打开；
 *   · 关闭 = 按钮 `controller?.close()` + `onClose()`（面板侧 `DialogHost.closeCurrent()` 记账）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Haptics } from '../../../common/utils/Haptics';
import { DialogHost } from '../../../common/dialog/DialogHost';
import confirmDialogExample from '../../../componets/common/confirmDialog';
import { SkinStore } from '../../../common/theme/SkinStore';
import { SkinCatalog, CatalogSkin } from '../../../common/theme/SkinCatalog';
import { SkinInstaller, SkinInstallResult } from '../../../common/theme/SkinInstaller';
import { SkinPack, SKIN_SOURCE_LOCAL } from '../../../common/theme/SkinCore';

const TAG: string = 'SkinStoreUI';
const DOMAIN: number = 0x0000;

@CustomDialog
export struct SkinStoreDialog {
  controller?: CustomDialogController
  onClose: () => void = (): void => {}

  @State private items: CatalogSkin[] = [];
  @State private loading: boolean = false;
  @State private busyId: string = '';
  @State private failMsg: string = '';
  /** 安装/删除后自增，用来强制列表重算（SkinStore 的注册表不是可观察状态） */
  @State private tick: number = 0;
  /** 删除确认框（瞬时二级确认，规范 §4.3 允许叠放；参数随包变化 ⇒ 打开瞬间 new 新实例） */
  private delDialog: CustomDialogController | null = null;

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

  private installedVersion(id: string): number {
    return SkinStore.installedVersion(id);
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

  private refreshNow(): void {
    Haptics.tap();
    this.loading = true;
    SkinCatalog.refreshNow().then((list: CatalogSkin[]): void => {
      this.items = list;
      this.failMsg = SkinCatalog.lastFail();
      this.loading = false;
      this.toast(this.failMsg.length > 0 ? this.failMsg : ('已同步 ' + String(list.length) + ' 个主题包'));
    }).catch((): void => {
      this.loading = false;
    });
  }

  private async downloadAndInstall(entry: CatalogSkin): Promise<void> {
    const ctx: common.UIAbilityContext = this.ctx();
    const updating: boolean = SkinStore.installedVersion(entry.id) >= 0;
    this.busyId = entry.id;
    // 文件名必须消毒（目录是远端内容，`../` 会把文件写到 cache 之外）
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
    // 装包顺手缓存缩略图（列表离线也有图）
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
    SkinStore.applyPresetPack(entry.id);
    // 与面板选元素同一口径：确保「阅读皮肤」总开关打开，否则阅读页整层不渲染
    SkinStore.ensureOn();
    this.tick++;
    this.toast((updating ? '已更新并应用：' : '已安装并应用：') + entry.name);
  }

  private applyPackById(packId: string, packName: string): void {
    Haptics.tap();
    SkinStore.applyPresetPack(packId);
    SkinStore.ensureOn();
    this.tick++;
    this.toast('已应用：' + packName);
  }

  /**
   * 删除前**瞬时确认**（2026-11-13）：删除不可逆（包目录 + zip 副本 + 缩略图一并清掉，
   * 恢复需重新下载），且正在使用中的包删除后相关元素会当场回落默认外观 ⇒ 必须写清后果。
   * 二级短确认框走 `DialogHost.openNested`（规范 §4.3：叠在当前弹窗上、不执行父退）。
   */
  private openDeleteConfirm(packId: string, packName: string): void {
    Haptics.tap();
    const inUse: boolean = SkinStore.isPackInUse(packId);
    this.delDialog = new CustomDialogController({
      builder: confirmDialogExample({
        title: '删除「' + packName + '」',
        content: inUse
          ? '该主题正在使用中，删除后相关元素会恢复默认外观；删除后需重新下载才能恢复。'
          : '将删除主题包、副本与离线缩略图，删除后需重新下载。',
        confirm: (): void => {
          DialogHost.closeNested(this.delDialog);
          this.delDialog = null;
          SkinInstaller.deleteInstalled(this.ctx(), packId);
          this.tick++;
          this.toast('已删除：' + packName);
        },
        cancel: (): void => {
          DialogHost.closeNested(this.delDialog);
          this.delDialog = null;
        }
      }),
      autoCancel: true,
      cancel: (): void => {
        // 遮罩/返回路径（confirmDialog 的取消按钮回调之外，框架 options.cancel 也要记账）
        DialogHost.closeNested(this.delDialog);
        this.delDialog = null;
      },
      alignment: DialogAlignment.Center,
      gridCount: 4,
      customStyle: false,
      cornerRadius: 25
    });
    DialogHost.openNested(this.delDialog);
  }

  /** 本机已安装但不在当前目录里的包（目录下架 / 目录拉取失败 / 本地导入 / 接续装包） */
  private offPacks(): SkinPack[] {
    const packs: SkinPack[] = SkinStore.listPacks();
    const out: SkinPack[] = [];
    for (let i = 0; i < packs.length; i++) {
      const p: SkinPack = packs[i];
      if (p.source !== SKIN_SOURCE_LOCAL) {
        continue;
      }
      let inCatalog: boolean = false;
      for (let j = 0; j < this.items.length; j++) {
        if (this.items[j].id === p.id) {
          inCatalog = true;
          break;
        }
      }
      if (!inCatalog) {
        out.push(p);
      }
    }
    return out;
  }

  /** 从文件导入（离线/调试入口）：选一个 zip → 同一条安装链路 */
  private importFromFile(): void {
    Haptics.tap();
    const ctx: common.UIAbilityContext = this.ctx();
    try {
      const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opt.maxSelectNumber = 1;
      opt.fileSuffixFilters = ['.zip'];
      const vp: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      vp.select(opt).then((uris: string[]): void => {
        if (uris === undefined || uris === null || uris.length === 0) {
          return;
        }
        this.importUri(ctx, uris[0]);
      }).catch((): void => {
        // 用户取消
      });
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'picker failed: %{public}s', String(e));
      this.toast('打开文件选择器失败');
    }
  }

  private importUri(ctx: common.UIAbilityContext, uri: string): void {
    SkinInstaller.installFromUri(ctx, uri).then((res: SkinInstallResult): void => {
      if (!res.ok) {
        this.toast(res.reason);
        return;
      }
      const pack = res.pack;
      const id: string = pack !== null ? pack.id : '';
      const nm: string = pack !== null ? pack.name : '';
      if (id.length > 0) {
        SkinStore.applyPresetPack(id);
        SkinStore.ensureOn();
      }
      this.tick++;
      this.toast('已导入并应用：' + nm);
    }).catch((): void => {
      this.toast('导入失败');
    });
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

  /** 预览图源：**本地缓存优先**（装包时落盘，断网也有图），否则用目录里的远端地址 */
  private previewSrc(entry: CatalogSkin): string {
    const local: string = SkinStore.localPreviewPath(entry.id);
    if (local.length > 0) {
      return local;
    }
    return entry.previewUrl;
  }

  @Builder
  private packCard(entry: CatalogSkin) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        // 预览：有预览图用图，没有就用主色块
        if (this.previewSrc(entry).length > 0) {
          Image(this.previewSrc(entry))
            .width(52)
            .height(52)
            .borderRadius(10)
            .objectFit(ImageFit.Cover)
            .draggable(false)
        } else {
          Text(entry.name.length > 0 ? entry.name.substring(0, 1) : '主')
            .width(52)
            .height(52)
            .borderRadius(10)
            .textAlign(TextAlign.Center)
            .fontSize(18)
            .backgroundColor(entry.previewColor.length > 0 ? entry.previewColor : 'rgba(0,0,0,0.06)')
        }
        Column({ space: 3 }) {
          Text(entry.name)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text((entry.author.length > 0 ? entry.author : '官方') + ' · v' + String(entry.version)
            + (this.fmtSize(entry.size).length > 0 ? (' · ' + this.fmtSize(entry.size)) : ''))
            .fontSize(11)
            .fontColor('rgba(0,0,0,0.5)')
          if (this.installedVersion(entry.id) >= 0) {
            Text(this.installedVersion(entry.id) < entry.version ? '有新版本可更新' : '已安装')
              .fontSize(10)
              .fontColor(this.installedVersion(entry.id) < entry.version
                ? '#007DFF' : 'rgba(0,0,0,0.4)')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.busyId === entry.id) {
          Text('下载中…')
            .fontSize(12)
            .fontColor('rgba(0,0,0,0.45)')
        } else if (this.installedVersion(entry.id) < 0) {
          Button('下载')
            .fontSize(13)
            .height(32)
            .padding({ left: 14, right: 14 })
            .onClick((): void => {
              Haptics.tap();
              this.downloadAndInstall(entry);
            })
        } else if (this.installedVersion(entry.id) < entry.version) {
          Button('更新')
            .fontSize(13)
            .height(32)
            .padding({ left: 14, right: 14 })
            .onClick((): void => {
              Haptics.tap();
              this.downloadAndInstall(entry);
            })
        } else {
          Row({ space: 6 }) {
            Button('应用')
              .fontSize(13)
              .height(32)
              .padding({ left: 14, right: 14 })
              .onClick((): void => {
                this.applyPackById(entry.id, entry.name);
              })
            Button('删除')
              .fontSize(13)
              .height(32)
              .type(ButtonType.Normal)
              .backgroundColor('rgba(0,0,0,0.06)')
              .fontColor('rgba(0,0,0,0.65)')
              .padding({ left: 12, right: 12 })
              .onClick((): void => {
                this.openDeleteConfirm(entry.id, entry.name);
              })
          }
        }
      }
      .width('100%')

      if (entry.changelog.length > 0) {
        Text(entry.changelog)
          .fontSize(11)
          .fontColor('rgba(0,0,0,0.45)')
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (entry.tags.length > 0) {
        Text(entry.tags)
          .fontSize(10)
          .fontColor('rgba(0,0,0,0.35)')
          .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor('rgba(0,0,0,0.04)')
  }

  /** 本机包卡片（不在目录里的已安装包：只有「应用/删除」，没有下载/更新概念） */
  @Builder
  private offPackCard(p: SkinPack) {
    Row({ space: 10 }) {
      Text(p.name.length > 0 ? p.name.substring(0, 1) : '主')
        .width(52)
        .height(52)
        .borderRadius(10)
        .textAlign(TextAlign.Center)
        .fontSize(18)
        .backgroundColor(p.previewColor ? p.previewColor : 'rgba(0,0,0,0.06)')
      Column({ space: 3 }) {
        Text(p.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text((p.author ? p.author : '本地') + ' · v' + String(p.version ?? 0))
          .fontSize(11)
          .fontColor('rgba(0,0,0,0.5)')
        Text('不在主题库目录中（已下架或本地导入）')
          .fontSize(10)
          .fontColor('rgba(0,0,0,0.4)')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Row({ space: 6 }) {
        Button('应用')
          .fontSize(13)
          .height(32)
          .padding({ left: 14, right: 14 })
          .onClick((): void => {
            this.applyPackById(p.id, p.name);
          })
        Button('删除')
          .fontSize(13)
          .height(32)
          .type(ButtonType.Normal)
          .backgroundColor('rgba(0,0,0,0.06)')
          .fontColor('rgba(0,0,0,0.65)')
          .padding({ left: 12, right: 12 })
          .onClick((): void => {
            this.openDeleteConfirm(p.id, p.name);
          })
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor('rgba(0,0,0,0.04)')
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('在线主题库')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
        Blank()
        Text(this.loading ? '同步中…' : '刷新')
          .fontSize(13)
          .fontColor('#007DFF')
          .onClick((): void => {
            if (!this.loading) {
              this.refreshNow();
            }
          })
      }
      .width('100%')

      if (this.failMsg.length > 0) {
        Text(this.failMsg)
          .fontSize(11)
          .fontColor('#E84026')
          .width('100%')
      }

      if (this.items.length === 0 && this.offPacks().length === 0) {
        Column({ space: 8 }) {
          Text(this.loading ? '正在拉取主题库…' : '主题库暂时没有内容')
            .fontSize(14)
            .fontColor('rgba(0,0,0,0.6)')
          Text('（需要网络；已下载的主题包仍可正常使用）')
            .fontSize(11)
            .fontColor('rgba(0,0,0,0.4)')
        }
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .alignItems(HorizontalAlign.Center)
      } else {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.items, (entry: CatalogSkin) => {
              this.packCard(entry)
            }, (entry: CatalogSkin) => entry.id + '_v' + String(entry.version)
              + '_' + String(this.tick) + '_' + String(this.installedVersion(entry.id))
              + '_' + this.busyId)
            // ── 本机安装的主题包（2026-11-13）：目录里已看不到的包也必须有「应用/删除」，
            //    否则下架/目录失败/本地导入的包成为 UI 不可管理的残留 ──────────────
            if (this.offPacks().length > 0) {
              Text('本机安装的主题包')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor('rgba(0,0,0,0.65)')
                .width('100%')
                .margin({ top: 6 })
              ForEach(this.offPacks(), (p: SkinPack) => {
                this.offPackCard(p)
              }, (p: SkinPack) => p.id + '_off_' + String(this.tick)
                + '_' + String(this.installedVersion(p.id)))
            }
          }
          .width('100%')
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .width('100%')
        .constraintSize({ maxHeight: 420 })
      }

      Row({ space: 10 }) {
        Text('从文件导入主题包…')
          .fontSize(12)
          .fontColor('#007DFF')
          .onClick((): void => {
            this.importFromFile();
          })
        Blank()
        Button('关闭')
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
