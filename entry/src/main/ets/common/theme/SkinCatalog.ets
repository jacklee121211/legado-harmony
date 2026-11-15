/**
 * 主题库 · 远端目录（GitCode 仓库，2026-11-13；对标字体库 `ReaderFontCatalog`）。
 *
 * ── 仓库结构（P1 定稿，**扁平 packs/ 目录**）────────────────────────────────
 *   https://gitcode.com/<owner>/<repo>/packs/
 *     ├─ index.json                 # 目录：展示元数据 + 版本（人工/脚本维护）
 *     ├─ <id>_v<ver>.zip            # 包体（manifest.json + 素材，zip 根目录）
 *     ├─ <id>_preview.png           # 列表缩略图（可选）
 *     └─ …
 *   为什么扁平：目录 API `contents/packs` **一次调用**就能拿到所有文件名 + `download_url`，
 *   不用每包一次请求（字库也是这个模式，`ReaderFontCatalog.ets:11-19`）。
 *
 * ── 取数口径（字库实测过的坑，直接沿用）─────────────────────────────────────
 *   · 目录 API：`https://api.gitcode.com/api/v5/repos/<owner>/<repo>/contents/packs`
 *   · **只信 API 返回的 `download_url`**（`raw.<host>/<owner>/<repo>/blobs/<sha>/<name>`）；
 *     分支式直链（`/raw/main/...`）实测 403（`ReaderFontCatalog.ets:16-17`）；
 *   · 内容版本 = `index.json` 里的 `version`；字节指纹 = `sha256`（git blob sha 是 SHA-1，
 *     不能当 sha256 用 —— 所以**下载校验只认 index 里的 sha256**，缺了就不校验并记日志）。
 *   · 缓存：`PreferencesUtil`（键 `SkinCatalog`）+ 5 分钟 TTL；刷新失败一律静默降级到缓存。
 *
 * ⚠️ 本文件与 `SkinStore/SkinInstaller` 的边界：
 *   · 这里**只负责"拿到目录 + 下载字节到文件"**；
 *   · 校验/解压/注册**一律走 `SkinInstaller.installZipFile()`**（单一通路，接续传包同一条）。
 */
import { http } from '@kit.NetworkKit';
import { PreferencesUtil } from '@pura/harmony-utils';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { bundleManager } from '@kit.AbilityKit';
import { SKIN_PACK_MAX_BYTES, SKIN_FORMAT_VERSION, skinSafeFileName } from './SkinCore';
import { fileIo as fs } from '@kit.CoreFileKit';

const TAG: string = 'SkinCatalog';
const DOMAIN: number = 0x0000;

/** 一条可下载的主题包（目录项） */
export interface CatalogSkin {
  id: string;
  name: string;
  author: string;
  /** 内容版本（更新检测：与本地已装包比） */
  version: number;
  formatVersion: number;
  /** 最低 App versionCode（0 = 不限） */
  minAppVersion: number;
  /** 期望字节数（0 = 未知，仅展示） */
  size: number;
  /** zip 的 sha256（'' = 目录没给，跳过校验并记日志） */
  sha256: string;
  /** zip 直链（目录 API 的 download_url） */
  url: string;
  /** 预览图直链（'' = 没有） */
  previewUrl: string;
  previewColor: string;
  tags: string;
  changelog: string;
  /** 包文件名（`<id>_v<ver>.zip`） */
  file: string;
  /**
   * 包内元素 key 数组（index.json 的 `elems` 字段，2026-11-15 新增；打包工具自动生成）。
   * 空 = 旧条目没带（只出现在「主题包」页签，不参与子分类检索）。
   */
  elems: string[];
}

/** 目录 API 单项（只取用到的字段） */
interface ContentsItem {
  type: string;
  name: string;
  path: string;
  download_url: string;
  sha: string;
  size?: number;
}

/** index.json 结构 */
interface IndexFile {
  schema: number;
  packs: IndexPack[];
}

interface IndexPack {
  id: string;
  name: string;
  author?: string;
  version?: number;
  formatVersion?: number;
  minAppVersion?: number;
  sha256?: string;
  size?: number;
  file?: string;
  preview?: string;
  previewColor?: string;
  /** 包内元素 key 数组（2026-11-15 新增，可选；旧条目没有 ⇒ 子分类不收录） */
  elems?: string[];
  tags?: string;
  changelog?: string;
}

/** 缓存结构（带仓库身份：换仓库/镜像后旧缓存自动作废，避免拿到旧 URL） */
interface CatalogCache {
  updatedAt: number;
  /** `owner/repo`（2026-11-13 新增；老缓存没有该字段 ⇒ 直接作废重拉） */
  repo: string;
  items: CatalogSkin[];
}

export class SkinCatalog {
  /**
   * 仓库归属：**喵阅在线主题库**（GitCode）。改仓库先改这两行。
   * 仓库结构见 `openskins` 仓库 README（packs/index.json + <id>_v<ver>.zip）。
   */
  static readonly OWNER: string = 'jacklee1202';
  static readonly REPO: string = 'openskins';
  private static readonly DIR: string = 'packs';
  private static readonly KEY: string = 'SkinCatalog';
  /**
   * ⚠️ 调试用：非空时用它替代 GitCode API 基址（本地 mock 服务器）。
   * **提交进版本库时必须为空串** —— 生产只能走下面的 GitCode 地址。
   */
  private static readonly DEV_BASE: string = '';
  /** 自动刷新间隔（与字库一致：5 分钟） */
  private static readonly TTL_MS: number = 5 * 60 * 1000;

  private static memo: CatalogSkin[] | null = null;
  private static lastFailedReason: string = '';
  private static inflight: Promise<CatalogSkin[]> | null = null;

  /** 按 id 找目录项（**缓存优先**，不触发联网；找不到 = null） */
  static findById(packId: string): CatalogSkin | null {
    const list: CatalogSkin[] = SkinCatalog.load();
    for (let i = 0; i < list.length; i++) {
      if (list[i].id === packId) {
        return list[i];
      }
    }
    return null;
  }

  /** 目录 API 地址（contents/packs） */
  static contentsUrl(): string {
    if (SkinCatalog.DEV_BASE.length > 0) {
      return SkinCatalog.DEV_BASE + '/contents/packs';
    }
    return 'https://api.gitcode.com/api/v5/repos/' + SkinCatalog.OWNER + '/'
      + SkinCatalog.REPO + '/contents/' + SkinCatalog.DIR;
  }

  /** 上一次刷新失败的具体原因（'' = 没失败；UI 直接展示） */
  static lastFail(): string {
    return SkinCatalog.lastFailedReason;
  }

  /** 当前仓库身份（`owner/repo`），缓存里存一份用于作废旧仓库的缓存 */
  private static repoId(): string {
    return SkinCatalog.OWNER + '/' + SkinCatalog.REPO;
  }

  /** 读缓存（同步；冷启动先出列表，再后台刷新）。仓库变更/老缓存无 repo 字段 ⇒ 丢弃 */
  static load(): CatalogSkin[] {
    if (SkinCatalog.memo !== null) {
      return SkinCatalog.memo;
    }
    let items: CatalogSkin[] = [];
    try {
      const raw: string = PreferencesUtil.getSync(SkinCatalog.KEY, '') as string;
      if (raw.length > 0) {
        const cache: CatalogCache = JSON.parse(raw) as CatalogCache;
        if (cache !== null && cache !== undefined && cache.repo === SkinCatalog.repoId()
          && cache.items !== undefined && cache.items !== null) {
          items = cache.items;
        } else {
          hilog.info(DOMAIN, TAG, 'cache dropped: repo changed or legacy cache');
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'load cache failed: %{public}s', String(e));
    }
    // 2026-11-15：旧缓存条目没有 elems 字段 ⇒ 兜底空数组（子分类按"不覆盖"处理，
    // 且防住消费侧 undefined.indexOf 的崩溃隐患）
    for (let i = 0; i < items.length; i++) {
      const it: CatalogSkin = items[i];
      if (it !== null && it !== undefined && (it.elems === undefined || it.elems === null
        || !Array.isArray(it.elems))) {
        it.elems = [];
      }
    }
    SkinCatalog.memo = items;
    return items;
  }

  /** 距上次成功刷新超过 TTL 才联网（打开面板时调用） */
  static refreshIfStale(): Promise<CatalogSkin[]> {
    if (SkinCatalog.inflight !== null) {
      return SkinCatalog.inflight;
    }
    let updatedAt: number = 0;
    try {
      const raw: string = PreferencesUtil.getSync(SkinCatalog.KEY, '') as string;
      if (raw.length > 0) {
        const cache: CatalogCache = JSON.parse(raw) as CatalogCache;
        if (cache !== null && cache !== undefined && cache.repo === SkinCatalog.repoId()) {
          updatedAt = cache.updatedAt ?? 0;
        }
      }
    } catch (e) {
      updatedAt = 0;
    }
    if (Date.now() - updatedAt < SkinCatalog.TTL_MS) {
      const cached: CatalogSkin[] = SkinCatalog.load();
      const p: Promise<CatalogSkin[]> = new Promise<CatalogSkin[]>((resolve) => {
        resolve(cached);
      });
      return p;
    }
    return SkinCatalog.refreshNow();
  }

  /** 强制刷新（面板上的"刷新"按钮） */
  static refreshNow(): Promise<CatalogSkin[]> {
    if (SkinCatalog.inflight !== null) {
      return SkinCatalog.inflight;
    }
    const task: Promise<CatalogSkin[]> = SkinCatalog.doRefresh();
    SkinCatalog.inflight = task;
    task.then((): void => {
      SkinCatalog.inflight = null;
    }).catch((): void => {
      SkinCatalog.inflight = null;
    });
    return task;
  }

  private static async doRefresh(): Promise<CatalogSkin[]> {
    SkinCatalog.lastFailedReason = '';
    let listText: string = '';
    try {
      listText = await SkinCatalog.getText(SkinCatalog.contentsUrl());
    } catch (e) {
      SkinCatalog.lastFailedReason = SkinCatalog.reasonOf(e, '主题库目录');
      hilog.warn(DOMAIN, TAG, 'contents api failed: %{public}s', SkinCatalog.lastFailedReason);
      return SkinCatalog.load();
    }
    let items: ContentsItem[] = [];
    try {
      items = JSON.parse(listText) as ContentsItem[];
    } catch (e) {
      SkinCatalog.lastFailedReason = '主题库目录格式异常';
      return SkinCatalog.load();
    }
    if (items === null || items === undefined || items.length === 0) {
      SkinCatalog.lastFailedReason = '主题库目录为空';
      return SkinCatalog.load();
    }
    const urlOf = new Map<string, string>();
    let indexUrl: string = '';
    for (let i = 0; i < items.length; i++) {
      const it: ContentsItem = items[i];
      if (it === null || it === undefined || it.type !== 'file') {
        continue;
      }
      urlOf.set(it.name, it.download_url);
      if (it.name === 'index.json') {
        indexUrl = it.download_url;
      }
    }
    if (indexUrl.length === 0) {
      SkinCatalog.lastFailedReason = '主题库缺少 packs/index.json';
      return SkinCatalog.load();
    }
    let indexText: string = '';
    try {
      indexText = await SkinCatalog.getText(indexUrl);
    } catch (e) {
      SkinCatalog.lastFailedReason = SkinCatalog.reasonOf(e, '主题库清单');
      hilog.warn(DOMAIN, TAG, 'index fetch failed: %{public}s', SkinCatalog.lastFailedReason);
      return SkinCatalog.load();
    }
    let idx: IndexFile | null = null;
    try {
      idx = JSON.parse(indexText) as IndexFile;
    } catch (e) {
      SkinCatalog.lastFailedReason = '主题库清单格式异常';
      return SkinCatalog.load();
    }
    if (idx === null || idx === undefined || idx.packs === undefined || idx.packs === null) {
      SkinCatalog.lastFailedReason = '主题库清单为空';
      return SkinCatalog.load();
    }
    // 协议版本必须匹配（2026-11-13：以前只声明不校验，协议换了会"看起来能用但解析错"）
    if (idx.schema !== 1) {
      SkinCatalog.lastFailedReason = '主题库协议版本不兼容（schema=' + String(idx.schema) + '，需要 1）';
      hilog.warn(DOMAIN, TAG, 'catalog schema mismatch: %{public}s', String(idx.schema));
      return SkinCatalog.load();
    }
    const appCode: number = SkinCatalog.appVersionCode();
    const out: CatalogSkin[] = [];
    for (let i = 0; i < idx.packs.length; i++) {
      const p: IndexPack = idx.packs[i];
      if (p === null || p === undefined) {
        continue;
      }
      const id: string = typeof p.id === 'string' ? p.id : '';
      if (!SkinCatalog.validId(id)) {
        hilog.warn(DOMAIN, TAG, 'skip entry: bad id %{public}s', id);
        continue;
      }
      const fv: number = p.formatVersion ?? SKIN_FORMAT_VERSION;
      if (fv !== SKIN_FORMAT_VERSION) {
        continue; // 协议不兼容：整条隐藏（不让用户下到装不上的包）
      }
      const minVer: number = p.minAppVersion ?? 0;
      if (minVer > 0 && appCode > 0 && minVer > appCode) {
        continue; // 需要更高版本客户端
      }
      const ver: number = p.version ?? 0;
      // 文件名一律过安全校验（目录是远端内容，`../` 能造成路径穿越）
      const rawFile: string = (p.file !== undefined && p.file !== '') ? p.file
        : (id + '_v' + String(ver) + '.zip');
      const file: string = skinSafeFileName(rawFile);
      if (file.length === 0) {
        hilog.warn(DOMAIN, TAG, 'skip %{public}s: unsafe file name %{public}s', id, rawFile);
        continue;
      }
      const url: string = urlOf.get(file) ?? '';
      if (url.length === 0) {
        hilog.warn(DOMAIN, TAG, 'skip %{public}s: zip not found in repo (%{public}s)', id, file);
        continue;
      }
      const previewName: string = (p.preview !== undefined && p.preview !== '')
        ? skinSafeFileName(p.preview) : '';
      const colorRaw: string = typeof p.previewColor === 'string' ? p.previewColor : '';
      // 元素 key 数组（2026-11-15 子分类检索用）：宽松收集 string，非法条目丢弃
      const elems: string[] = [];
      if (p.elems !== undefined && p.elems !== null && Array.isArray(p.elems)) {
        for (let j = 0; j < p.elems.length; j++) {
          if (typeof p.elems[j] === 'string' && p.elems[j].length > 0) {
            elems.push(p.elems[j]);
          }
        }
      }
      const entry: CatalogSkin = {
        id: id,
        name: typeof p.name === 'string' ? p.name : id,
        author: typeof p.author === 'string' ? p.author : '',
        version: ver,
        formatVersion: fv,
        minAppVersion: minVer,
        size: p.size ?? 0,
        sha256: typeof p.sha256 === 'string' ? p.sha256 : '',
        url: url,
        previewUrl: previewName.length > 0 ? (urlOf.get(previewName) ?? '') : '',
        previewColor: /^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$/.test(colorRaw) ? colorRaw : '#F2F2F2',
        tags: typeof p.tags === 'string' ? p.tags : '',
        changelog: typeof p.changelog === 'string' ? p.changelog : '',
        file: file,
        elems: elems
      };
      // 同一 id 重复出现 ⇒ 只保留版本最高的那条（避免列表里出现两个同名卡片）
      let replaced: boolean = false;
      for (let j = 0; j < out.length; j++) {
        if (out[j].id === id) {
          if (entry.version > out[j].version) {
            out[j] = entry;
          }
          replaced = true;
          break;
        }
      }
      if (!replaced) {
        out.push(entry);
      }
    }
    SkinCatalog.memo = out;
    try {
      const cache: CatalogCache = {
        updatedAt: Date.now(), repo: SkinCatalog.repoId(), items: out
      };
      PreferencesUtil.putSync(SkinCatalog.KEY, JSON.stringify(cache));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'save cache failed: %{public}s', String(e));
    }
    hilog.info(DOMAIN, TAG, 'catalog ok: %{public}d packs', out.length);
    return out;
  }

  /** id 形态：小写字母/数字开头，只允许小写字母/数字/点/下划线/中划线，≤64 */
  private static validId(id: string): boolean {
    if (id.length === 0 || id.length > 64) {
      return false;
    }
    return new RegExp('^[a-z0-9][a-z0-9._-]*$').test(id);
  }

  /**
   * 下载 zip 到指定路径（覆盖写）。
   * @returns true = 成功；false = 失败（原因见 `lastFail()`）
   */
  static async downloadToFile(url: string, dest: string): Promise<boolean> {
    let req: http.HttpRequest | null = null;
    try {
      req = http.createHttp();
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 120000
      });
      if (resp.responseCode !== http.ResponseCode.OK) {
        SkinCatalog.lastFailedReason = '下载失败（HTTP ' + String(resp.responseCode) + '）';
        return false;
      }
      const data: ArrayBuffer = resp.result as ArrayBuffer;
      if (data === undefined || data === null || data.byteLength <= 0) {
        SkinCatalog.lastFailedReason = '下载内容为空';
        return false;
      }
      if (data.byteLength > SKIN_PACK_MAX_BYTES) {
        SkinCatalog.lastFailedReason = '主题包超过 50MB 上限';
        return false;
      }
      const f = fs.openSync(dest, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(f.fd, data);
      } finally {
        fs.closeSync(f);
      }
      hilog.info(DOMAIN, TAG, 'downloaded: %{public}d bytes -> %{public}s', data.byteLength, dest);
      return true;
    } catch (e) {
      SkinCatalog.lastFailedReason = SkinCatalog.reasonOf(e, '主题包');
      hilog.error(DOMAIN, TAG, 'download failed: %{public}s', SkinCatalog.lastFailedReason);
      return false;
    } finally {
      if (req !== null) {
        req.destroy();
      }
    }
  }

  // ── 内部：HTTP 取文本 ─────────────────────────────────────────────────────
  /** GET 文本（目录 API / index.json 共用）；失败抛 `HTTP <code>`，文案由 reasonOf 细化 */
  private static async getText(url: string): Promise<string> {
    let req: http.HttpRequest | null = null;
    try {
      req = http.createHttp();
      const resp: http.HttpResponse = await req.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000,
        header: { 'Accept': 'application/json' } as Record<string, string>
      });
      if (resp.responseCode !== http.ResponseCode.OK) {
        throw new Error('HTTP ' + String(resp.responseCode));
      }
      return resp.result as string;
    } finally {
      if (req !== null) {
        req.destroy();
      }
    }
  }

  /**
   * 把异常翻译成用户能看懂的原因（字库踩过"全塌缩成网络问题"的坑）。
   * 2026-11-15：加 `step` 前缀 + HTTP 状态码特判 —— 之前用户看到"网络异常：HTTP 404"
   * 分不清是目录、清单还是包体哪一步挂了。
   */
  private static reasonOf(e: Object | BusinessError, step: string): string {
    const err: BusinessError = e as BusinessError;
    const msg: string = err?.message ?? String(e);
    const low: string = msg.toLowerCase();
    if (low.indexOf('http') >= 0) {
      const m: RegExpMatchArray | null = msg.match(/HTTP\s*(\d+)/i);
      const code: string = m !== null && m !== undefined ? m[1] : '';
      if (code === '404') {
        return step + '不可用（404）：仓库可能已改名/下架，或当前网络受限，请稍后刷新重试';
      }
      if (code === '403') {
        return step + '被拒绝（403）：请求过于频繁或被限流，请稍后刷新重试';
      }
      return step + '请求失败（' + (code.length > 0 ? 'HTTP ' + code : msg) + '）';
    }
    if (low.indexOf('timeout') >= 0 || low.indexOf('timed out') >= 0) {
      return step + '网络超时，请稍后重试';
    }
    if (low.indexOf('resolve') >= 0 || low.indexOf('dns') >= 0) {
      return step + '域名解析失败，请检查网络';
    }
    if (low.indexOf('connect') >= 0) {
      return step + '连接服务器失败，请检查网络';
    }
    return step + (msg.length > 0 ? ('网络异常：' + msg) : '网络异常');
  }

  /** 本机 App versionCode（读不到 = 0，此时不做 minAppVersion 过滤） */
  private static appVersionCode(): number {
    try {
      const info: bundleManager.BundleInfo =
        bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionCode;
    } catch (e) {
      return 0;
    }
  }
}

export default SkinCatalog;
