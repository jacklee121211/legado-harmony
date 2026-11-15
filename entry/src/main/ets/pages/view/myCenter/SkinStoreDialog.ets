/**
 * 「在线主题库」弹窗（2026-11-13 P1；2026-11-15 分类改版）。
 *
 * ── 为什么单独一个弹窗 ──────────────────────────────────────────────────────
 * 主题-阅读器面板已经很长（元素选择/素材库/微调/边框/跃显…）；主题库是"浏览 + 下载 + 管理"，
 * 放进面板会淹没主流程。
 *
 * ── 2026-11-15 分类改版（用户拍板）─────────────────────────────────────────
 *   · 页签 = **主题包**（整套视角）+ 正文区域 / 信息窗 / 跃显 / 留白（元素维度，
 *     SKIN_CATALOG_TABS 与面板元素组一一对应；留白顶/底分卡独立应用——素材有方向性）；
 *   · 「主题包」页签卡片显示 `elems`（包内元素，精准告知"这个包配了哪几块"）；
 *   · 整套应用（applyPresetPack）= **部分包语义**：包里没配的元素保留用户现状；
 *   · 子分类点击 = 下载整包 + **只应用该组**（applyPackGroup，"精准换装"）；
 *   · 目录里看不到的已安装包在「主题包」页签尾部（「本机安装的主题包」区段）仍可应用/删除；
 *   · 夜间模式配色全面修正（2026-11-15 用户报"中间的文字颜色很暗"——旧版全部
 *     rgba(0,0,0,x) 硬编码，压在深色底上看不清）。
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
import { NightMode } from '../../../common/utils/NightMode';
import { DialogHost } from '../../../common/dialog/DialogHost';
import confirmDialogExample from '../../../componets/common/confirmDialog';
import { SkinStore } from '../../../common/theme/SkinStore';
import { SkinCatalog, CatalogSkin } from '../../../common/theme/SkinCatalog';
import { SkinInstaller, SkinInstallResult } from '../../../common/theme/SkinInstaller';
import { SkinPack, SKIN_SOURCE_LOCAL, SkinCatalogTab, SkinCatalogGroup, SKIN_CATALOG_TABS,
  catalogElemsCover, skinElemShortName, skinPreviewBandVp } from '../../../common/theme/SkinCore';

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
  /** 当前页签：0 = 主题包；1..N = SKIN_CATALOG_TABS 索引 */
  @State private activeTab: number = 0;
  /** 删除确认框（瞬时二级确认，规范 §4.3 允许叠放；参数随包变化 ⇒ 打开瞬间 new 新实例） */
  private delDialog: CustomDialogController | null = null;

  // ── 夜间配色（2026-11-15）：全部走 NightMode 分支，禁止 rgba(0,0,0,x) 硬编码 ──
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

  /**
   * 下载 + 安装 + 应用（**单一通路**：整套/单组共用同一条下载安装链，只差应用范围）。
   * @param groupKeys null = 整套应用（applyPresetPack，部分包语义：没配的元素保留现状）；
   *                  非 null = 只应用该组（applyPackGroup，"精准换装"，不碰组外元素）。
   */
  private async fetchAndInstall(entry: CatalogSkin, groupKeys: string[] | null): Promise<void> {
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
    if (groupKeys === null) {
      SkinStore.applyPresetPack(entry.id);
    } else {
      SkinStore.applyPackGroup(entry.id, groupKeys);
    }
    // 与面板选元素同一口径：确保「阅读皮肤」总开关打开，否则阅读页整层不渲染
    SkinStore.ensureOn();
    this.tick++;
    const scope: string = groupKeys === null ? '' : '（仅所选元素）';
    this.toast((updating ? '已更新并应用：' : '已安装并应用：') + entry.name + scope);
  }

  private applyPackById(packId: string, packName: string): void {
    Haptics.tap();
    SkinStore.applyPresetPack(packId);
    SkinStore.ensureOn();
    this.tick++;
    this.toast('已应用：' + packName);
  }

  /** 子分类/元素弹窗的单组应用（整套之外的"精准换装"入口） */
  private applyGroupById(packId: string, packName: string, groupTitle: string, keys: string[]): void {
    Haptics.tap();
    SkinStore.applyPackGroup(packId, keys);
    SkinStore.ensureOn();
    this.tick++;
    this.toast('已应用' + groupTitle + '：' + packName);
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

  /**
   * 预览带（2026-11-15 用户要求"分栏里显示预览效果、比例不同要合理、不要溢出"）：
   * **Contain 完整显示**（不裁切不变形），框高按元素真实形状收口（skinPreviewBandVp），
   * 底色 previewColor 让透明纹样可见 —— 信息窗呈细横带、留白宽带、正文区域竖框居中、
   * 跃显方块。无预览图不渲染（回落头行图标）。
   */
  @Builder
  private previewBand(entry: CatalogSkin, bandVp: number) {
    if (this.previewSrc(entry).length > 0) {
      Image(this.previewSrc(entry))
        .width('100%')
        .height(bandVp)
        .objectFit(ImageFit.Contain)
        .backgroundColor(entry.previewColor.length > 0 ? entry.previewColor : this.softBg())
        .borderRadius(8)
        .draggable(false)
    }
  }

  /** 一个目录条目的按钮区（整套页签 / 子分类卡共用）：下载中 | 下载 | 更新 | 应用 */
  @Builder
  private entryButtons(entry: CatalogSkin, groupKeys: string[] | null, groupTitle: string) {
    if (this.busyId === entry.id) {
      Text('下载中…')
        .fontSize(12)
        .fontColor(this.txtSub())
    } else if (this.installedVersion(entry.id) < 0) {
      Button(groupKeys === null ? '下载' : '获取')
        .fontSize(13)
        .height(32)
        .padding({ left: 14, right: 14 })
        .onClick((): void => {
          Haptics.tap();
          this.fetchAndInstall(entry, groupKeys);
        })
    } else if (this.installedVersion(entry.id) < entry.version) {
      Button('更新')
        .fontSize(13)
        .height(32)
        .padding({ left: 14, right: 14 })
        .onClick((): void => {
          Haptics.tap();
          this.fetchAndInstall(entry, groupKeys);
        })
    } else if (groupKeys === null) {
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
          .backgroundColor(this.softBg())
          .fontColor(this.txtSub())
          .padding({ left: 12, right: 12 })
          .onClick((): void => {
            this.openDeleteConfirm(entry.id, entry.name);
          })
      }
    } else {
      Button('应用')
        .fontSize(13)
        .height(32)
        .padding({ left: 14, right: 14 })
        .onClick((): void => {
          this.applyGroupById(entry.id, entry.name, groupTitle, groupKeys);
        })
    }
  }

  /** 一个目录条目的头行（预览/色块 + 名称 + 作者·版本·大小） */
  @Builder
  private entryHead(entry: CatalogSkin, subtitle: string) {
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
        .backgroundColor(entry.previewColor.length > 0 ? entry.previewColor : this.softBg())
    }
    Column({ space: 3 }) {
      Text(entry.name)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.txtMain())
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Text((entry.author.length > 0 ? entry.author : '官方') + ' · v' + String(entry.version)
        + (this.fmtSize(entry.size).length > 0 ? (' · ' + this.fmtSize(entry.size)) : ''))
        .fontSize(11)
        .fontColor(this.txtSub())
      if (subtitle.length > 0) {
        Text(subtitle)
          .fontSize(10)
          .fontColor(this.installedVersion(entry.id) >= 0 ? this.txtFaint() : '#007DFF')
      }
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  /** 「主题包」页签卡片（整套视角：应用/删除 + 包含元素 chips） */
  @Builder
  private packCard(entry: CatalogSkin) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        this.entryHead(entry, this.installedVersion(entry.id) >= 0
          ? (this.installedVersion(entry.id) < entry.version ? '有新版本可更新' : '已安装') : '')
        this.entryButtons(entry, null, '')
      }
      .width('100%')

      // 整包预览带（2026-11-15）：中性高度 Contain 完整显示，不裁切不溢出
      this.previewBand(entry, skinPreviewBandVp(''))

      // 包含元素 chips（2026-11-15 精准告知：这个包配了哪几块；旧条目无 elems 不显示）
      if (entry.elems.length > 0) {
        Flex({ wrap: FlexWrap.Wrap }) {
          ForEach(entry.elems, (k: string) => {
            Text(skinElemShortName(k))
              .fontSize(10)
              .fontColor(this.txtSub())
              .backgroundColor(this.softBg())
              .borderRadius(8)
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .margin({ right: 6, bottom: 6 })
          }, (k: string) => k)
        }
        .width('100%')
      }

      if (entry.changelog.length > 0) {
        Text(entry.changelog)
          .fontSize(11)
          .fontColor(this.txtSub())
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
      if (entry.tags.length > 0) {
        Text(entry.tags)
          .fontSize(10)
          .fontColor(this.txtFaint())
          .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(this.cardBg())
  }

  /** 子分类卡片（元素维度：点击 = 下载整包 + 只应用该组） */
  @Builder
  private groupPackCard(entry: CatalogSkin, groupTitle: string, groupKeys: string[]) {
    Column({ space: 8 }) {
      Row({ space: 10 }) {
        this.entryHead(entry, groupTitle)
        this.entryButtons(entry, groupKeys, groupTitle)
      }
      .width('100%')
      // 元素形状预览带（2026-11-15）：按该分栏元素的真实比例收口，Contain 完整显示
      this.previewBand(entry, skinPreviewBandVp(groupTitle))
      if (entry.changelog.length > 0) {
        Text(entry.changelog)
          .fontSize(11)
          .fontColor(this.txtSub())
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(this.cardBg())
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
        .backgroundColor(p.previewColor ? p.previewColor : this.softBg())
      Column({ space: 3 }) {
        Text(p.name)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.txtMain())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text((p.author ? p.author : '本地') + ' · v' + String(p.version ?? 0))
          .fontSize(11)
          .fontColor(this.txtSub())
        Text('不在主题库目录中（已下架或本地导入）')
          .fontSize(10)
          .fontColor(this.txtFaint())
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
          .backgroundColor(this.softBg())
          .fontColor(this.txtSub())
          .padding({ left: 12, right: 12 })
          .onClick((): void => {
            this.openDeleteConfirm(p.id, p.name);
          })
      }
    }
    .width('100%')
    .padding(12)
    .borderRadius(12)
    .backgroundColor(this.cardBg())
  }

  /** 页签行（主题包 + 元素分类） */
  @Builder
  private tabBar() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(['主题包'].concat(SKIN_CATALOG_TABS.map((t: SkinCatalogTab): string => t.title)),
          (title: string, idx: number) => {
            Text(title)
              .fontSize(13)
              .fontColor(this.activeTab === idx ? '#FFFFFF' : this.txtSub())
              .backgroundColor(this.activeTab === idx ? '#007DFF' : this.softBg())
              .borderRadius(14)
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .onClick((): void => {
                if (this.activeTab !== idx) {
                  Haptics.tap();
                  this.activeTab = idx;
                }
              })
          }, (title: string) => title + '_' + String(this.activeTab))
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
  }

  /** 子分类页签的内容：逐组列出覆盖该组的目录条目 */
  @Builder
  private tabGroupsContent(tab: SkinCatalogTab) {
    ForEach(tab.groups, (group: SkinCatalogGroup) => {
      if (tab.groups.length > 1) {
        Text(group.title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.txtMain())
          .width('100%')
          .margin({ top: 6 })
      }
      ForEach(this.items, (entry: CatalogSkin) => {
        if (catalogElemsCover(entry.elems, group.keys)) {
          this.groupPackCard(entry, group.title, group.keys)
        }
      }, (entry: CatalogSkin) => entry.id + '_g' + group.title + '_v' + String(entry.version)
        + '_' + String(this.tick) + '_' + String(this.installedVersion(entry.id))
        + '_' + this.busyId)
    }, (group: SkinCatalogGroup) => group.title)
    if (this.items.length === 0) {
      Text(this.loading ? '正在拉取主题库…' : '目录暂不可用，请刷新')
        .fontSize(13)
        .fontColor(this.txtSub())
        .width('100%')
        .textAlign(TextAlign.Center)
        .margin({ top: 20 })
    }
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 8 }) {
        Text('在线主题库')
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.txtMain())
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
          .fontColor('#FF8A73')
          .width('100%')
      }

      this.tabBar()

      if (this.items.length === 0 && this.activeTab === 0 && this.offPacks().length === 0) {
        Column({ space: 8 }) {
          Text(this.loading ? '正在拉取主题库…' : '主题库暂时没有内容')
            .fontSize(14)
            .fontColor(this.txtSub())
          Text('（需要网络；已下载的主题包仍可正常使用）')
            .fontSize(11)
            .fontColor(this.txtFaint())
        }
        .width('100%')
        .padding({ top: 24, bottom: 24 })
        .alignItems(HorizontalAlign.Center)
      } else {
        Scroll() {
          Column({ space: 8 }) {
            if (this.activeTab === 0) {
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
                  .fontColor(this.txtMain())
                  .width('100%')
                  .margin({ top: 6 })
                ForEach(this.offPacks(), (p: SkinPack) => {
                  this.offPackCard(p)
                }, (p: SkinPack) => p.id + '_off_' + String(this.tick)
                  + '_' + String(this.installedVersion(p.id)))
              }
            } else {
              this.tabGroupsContent(SKIN_CATALOG_TABS[this.activeTab - 1])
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
