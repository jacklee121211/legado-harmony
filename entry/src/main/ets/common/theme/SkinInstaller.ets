/**
 * 主题库 · 安装器（2026-11-13，在线主题库 P1 + 接续传包共用）。
 *
 * ── 职责（单一通路：下载、接续传包、本地导入**都走这里**）────────────────────
 *   ① 校验 zip 体积（≤ `SKIN_PACK_MAX_BYTES` = **50MB**，2026-11-13 用户拍板）
 *   ② 校验 sha256（下载/接续都会带；本地导入可选）
 *   ③ 解压到临时目录 `skins/.incoming_<ts>/`（`zlib.decompressFile`，API 9+）
 *   ④ 读 `manifest.json` 并**严格校验**（协议版本 / id 形态 / 元素 key 合法 / 素材路径安全）
 *   ⑤ 校验声明的素材文件都存在、文件数与解压体积不超限（防 zip 炸弹）
 *   ⑥ 原子替换到 `skins/<id>/`（旧目录先改成 `.bak_<ts>`，成功才删）
 *   ⑦ 注册进 `SkinStore`（source = local）并把 zip 副本留在 `skins_zips/<id>_v<ver>.zip`
 *
 * ── 为什么 zip 副本要留 ────────────────────────────────────────────────────
 *   接续"直接传包"要复用同一份字节，不能每次重新压缩；也用于"重装/修复"。
 *
 * ── 官方约束（必须遵守）─────────────────────────────────────────────────────
 *   · `zlib.decompressFile(inFile, outFile, options?): Promise<void>` —— `@ohos.zlib.d.ts:1033`，
 *     `@since 9`，syscap `SystemCapability.BundleManager.Zlib`；
 *     原文 NOTE：**outFile 目录必须已存在**，否则失败；zip 内中文名必须 UTF-8。
 *     ⇒ 这里先 `mkdirSync(tmp, true)`；打包侧约束见 `docs/主题皮肤系统…` §4.6。
 *   · `hash.hash(path, 'sha256'): Promise<string>` —— `@ohos.file.hash.d.ts:45`，`@since 9`。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, hash } from '@kit.CoreFileKit';
import { zlib } from '@kit.BasicServicesKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { SkinPack, SkinSlot, SKIN_FORMAT_VERSION, SKIN_PACK_MAX_BYTES,
  SKIN_PACK_MAX_FILES, SKIN_PACK_MAX_UNZIPPED_BYTES, SkinAssetType,
  SkinElementKey, SkinSlice } from './SkinCore';
import { SkinStore } from './SkinStore';
// 接续传包失败的回落通道：按 packId 查主题库目录（只读缓存，不额外联网）
import { SkinCatalog, CatalogSkin } from './SkinCatalog';

const TAG: string = 'SkinInst';
const DOMAIN: number = 0x0000;

/** 安装结果（`reason` 非空即可直接 toast 给用户） */
export interface SkinInstallResult {
  ok: boolean;
  reason: string;
  pack: SkinPack | null;
}

/** 合法的元素 key 集合（manifest 里出现表外 key ⇒ 整包拒绝，防"沉默失效"） */
function knownKeys(): string[] {
  return [
    SkinElementKey.BAND_TOP, SkinElementKey.BAND_BOTTOM, SkinElementKey.TEXT_FRAME,
    SkinElementKey.TEXT_FILL, SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BG_BOTTOM,
    SkinElementKey.INFOBAR_LEAN, SkinElementKey.INFOBAR_BORDER
  ];
}

export class SkinInstaller {
  /**
   * 从本地 zip 安装（下载完成后 / 接续包落地后 / 用户选文件后都调这里）。
   * @param expectSha 期望的 sha256（空串 = 不校验；下载/接续必带）
   * @param expectId  期望的包 id（空串 = 不校验；接续必带，防串包）
   */
  static async installZipFile(ctx: common.UIAbilityContext, zipPath: string,
    expectSha: string, expectId: string): Promise<SkinInstallResult> {
    const fail = (why: string): SkinInstallResult => {
      hilog.warn(DOMAIN, TAG, 'install failed: %{public}s (zip=%{public}s)', why, zipPath);
      const r: SkinInstallResult = { ok: false, reason: why, pack: null };
      return r;
    };
    // ① 体积
    let size: number = 0;
    try {
      if (!fs.accessSync(zipPath)) {
        return fail('安装包不存在');
      }
      size = fs.statSync(zipPath).size;
    } catch (e) {
      return fail('读安装包失败');
    }
    if (size <= 0) {
      return fail('安装包为空');
    }
    if (size > SKIN_PACK_MAX_BYTES) {
      return fail('主题包超过 50MB 上限');
    }
    // ② sha256
    if (expectSha.length > 0) {
      let got: string = '';
      try {
        got = (await hash.hash(zipPath, 'sha256')).toLowerCase();
      } catch (e) {
        return fail('校验失败（读取安装包出错）');
      }
      if (got !== expectSha.toLowerCase()) {
        return fail('安装包校验不通过（可能下载不完整）');
      }
    }
    // ③ 解压
    let root: string = SkinStore.localRoot();
    if (root.length === 0) {
      // 正常不会走到：SkinStore.init 先于任何安装调用；兜底用 ctx 的 filesDir
      root = ctx.filesDir + '/skins';
    }
    if (root.length === 0) {
      return fail('内部错误：存储未初始化');
    }
    const tmp: string = root + '/.incoming_' + String(Date.now());
    try {
      if (!fs.accessSync(root)) {
        fs.mkdirSync(root, true);
      }
      if (fs.accessSync(tmp)) {
        fs.rmdirSync(tmp);
      }
      fs.mkdirSync(tmp, true); // 官方 NOTE：outFile 目录必须已存在
      await zlib.decompressFile(zipPath, tmp);
    } catch (e) {
      SkinInstaller.safeRmdir(tmp);
      const err: BusinessError = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'decompress failed: %{public}s', err?.message ?? String(e));
      return fail('解压失败（不是有效的主题包 zip）');
    }
    // ④⑤ 解析 + 校验
    const parsed: string = SkinInstaller.validate(tmp, expectId);
    if (parsed.startsWith('ERR|')) {
      SkinInstaller.safeRmdir(tmp);
      return fail(parsed.substring(4));
    }
    const pack: SkinPack = JSON.parse(parsed) as SkinPack;
    // ⑥ 原子替换
    const dest: string = root + '/' + pack.id;
    const bak: string = dest + '.bak_' + String(Date.now());
    try {
      if (fs.accessSync(dest)) {
        fs.renameSync(dest, bak);
      }
      fs.renameSync(tmp, dest);
      SkinInstaller.safeRmdir(bak);
    } catch (e) {
      // 回滚：目标目录恢复成旧版本，临时目录清掉
      try {
        if (!fs.accessSync(dest) && fs.accessSync(bak)) {
          fs.renameSync(bak, dest);
        }
      } catch (e2) {
        hilog.error(DOMAIN, TAG, 'rollback failed: %{public}s', String(e2));
      }
      SkinInstaller.safeRmdir(tmp);
      hilog.error(DOMAIN, TAG, 'install rename failed: %{public}s', String(e));
      return fail('安装失败（写入主题包目录出错）');
    }
    // ⑦ 注册 + 留 zip 副本
    SkinStore.registerLocal(pack);
    try {
      const zips: string = SkinStore.localZipRoot();
      if (!fs.accessSync(zips)) {
        fs.mkdirSync(zips, true);
      }
      const copy: string = SkinStore.localZipPath(pack.id, pack.version ?? 0);
      if (!fs.accessSync(copy) || fs.statSync(copy).size !== size) {
        fs.copyFileSync(zipPath, copy);
      }
    } catch (e) {
      // 副本失败不影响本次安装（接续传包时会退化成"缺 zip"）
      hilog.warn(DOMAIN, TAG, 'keep zip copy failed: %{public}s', String(e));
    }
    hilog.info(DOMAIN, TAG, 'installed: id=%{public}s v=%{public}d size=%{public}d elems=%{public}d',
      pack.id, pack.version ?? 0, size, pack.elements.length);
    const ok: SkinInstallResult = { ok: true, reason: '', pack: pack };
    return ok;
  }

  /**
   * 接续传包失败时的**回落通道**（2026-11-13，需求 ⑥"失败自动回落下载再降级"）：
   * 按 `packId` 去主题库目录缓存里找同款，版本不低于源端才下；下载后走同一个安装器。
   * 目录里没有 / 版本更旧 / 下载失败 ⇒ 返回失败，调用方继续走缺口 D 的降级（元素写回"无"）。
   */
  static async installFromCatalog(ctx: common.UIAbilityContext, packId: string,
    minVersion: number): Promise<SkinInstallResult> {
    const fail = (why: string): SkinInstallResult => {
      hilog.warn(DOMAIN, TAG, 'installFromCatalog failed: %{public}s (id=%{public}s)', why, packId);
      const r: SkinInstallResult = { ok: false, reason: why, pack: null };
      return r;
    };
    const entry: CatalogSkin | null = SkinCatalog.findById(packId);
    if (entry === null) {
      return fail('主题库里没有这个包');
    }
    if (entry.version < minVersion) {
      return fail('主题库版本比源端更旧');
    }
    let dir: string = ctx.cacheDir + '/skin_dl';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      return fail('准备下载目录失败');
    }
    const tmp: string = dir + '/' + entry.file;
    hilog.info(DOMAIN, TAG, 'installFromCatalog: download id=%{public}s v=%{public}d',
      entry.id, entry.version);
    const ok: boolean = await SkinCatalog.downloadToFile(entry.url, tmp);
    if (!ok) {
      return fail(SkinCatalog.lastFail());
    }
    const res: SkinInstallResult = await SkinInstaller.installZipFile(ctx, tmp, entry.sha256, packId);
    try {
      fs.unlinkSync(tmp);
    } catch (e) {
      // 清理失败不影响安装结果
    }
    return res;
  }

  /** 从文件选择器的 uri 安装（隐藏的"从文件导入主题包"入口） */  static async installFromUri(ctx: common.UIAbilityContext, uri: string): Promise<SkinInstallResult> {
    const fail = (why: string): SkinInstallResult => {
      const r: SkinInstallResult = { ok: false, reason: why, pack: null };
      return r;
    };
    let zipPath: string = '';
    try {
      const dstDir: string = ctx.cacheDir + '/skin_inbox';
      if (!fs.accessSync(dstDir)) {
        fs.mkdirSync(dstDir, true);
      }
      zipPath = dstDir + '/import_' + String(Date.now()) + '.zip';
      const src = fs.openSync(uri, fs.OpenMode.READ_ONLY);
      try {
        fs.copyFileSync(src.fd, zipPath);
      } finally {
        fs.closeSync(src);
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'copy uri failed: %{public}s', String(e));
      return fail('读取所选文件失败');
    }
    const r: SkinInstallResult = await SkinInstaller.installZipFile(ctx, zipPath, '', '');
    try {
      fs.unlinkSync(zipPath);
    } catch (e) {
      // 忽略
    }
    return r;
  }

  /** 卸载：删目录 + 删 zip 副本 + 反注册（顺序：先反注册，避免渲染层还指着被删的文件） */
  static deleteInstalled(ctx: common.UIAbilityContext, packId: string): void {
    SkinStore.unregister(packId);
    let dir: string = SkinStore.localDir(packId);
    if (dir.length === 0) {
      dir = ctx.filesDir + '/skins/' + packId;
    }
    SkinInstaller.safeRmdir(dir);
    let zips: string = SkinStore.localZipRoot();
    if (zips.length === 0) {
      zips = ctx.filesDir + '/skins_zips';
    }
    if (zips.length > 0 && fs.accessSync(zips)) {
      try {
        const names: string[] = fs.listFileSync(zips);
        for (let i = 0; i < names.length; i++) {
          if (names[i].startsWith(packId + '_v')) {
            fs.unlinkSync(zips + '/' + names[i]);
          }
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'delete zip copies failed: %{public}s', String(e));
      }
    }
    hilog.info(DOMAIN, TAG, 'deleted: %{public}s', packId);
  }

  /**
   * 校验解压后的包目录。
   * @returns 成功 = `manifest.json` 原文（调用方再 parse 一次，避免把校验和解析写两份）；
   *          失败 = `ERR|<可展示原因>`。
   */
  private static validate(dir: string, expectId: string): string {
    const mf: string = dir + '/manifest.json';
    if (!fs.accessSync(mf)) {
      return 'ERR|主题包缺少 manifest.json';
    }
    let text: string = '';
    try {
      text = fs.readTextSync(mf);
    } catch (e) {
      return 'ERR|manifest.json 读取失败';
    }
    let pack: SkinPack | null = null;
    try {
      pack = JSON.parse(text) as SkinPack;
    } catch (e) {
      return 'ERR|manifest.json 不是合法 JSON';
    }
    if (pack === null || pack === undefined) {
      return 'ERR|manifest.json 内容为空';
    }
    if (pack.formatVersion !== SKIN_FORMAT_VERSION) {
      return 'ERR|主题包版本不兼容（需要 formatVersion=' + String(SKIN_FORMAT_VERSION) + '）';
    }
    const id: string = typeof pack.id === 'string' ? pack.id : '';
    if (!SkinInstaller.validId(id)) {
      return 'ERR|主题包 id 不合法（只允许小写字母/数字/._-，且不超过 64 字）';
    }
    if (expectId.length > 0 && id !== expectId) {
      return 'ERR|主题包 id 与预期不符';
    }
    if (typeof pack.name !== 'string' || pack.name.length === 0) {
      return 'ERR|主题包缺少名称';
    }
    if (pack.elements === undefined || pack.elements === null || !Array.isArray(pack.elements)) {
      return 'ERR|manifest.elements 必须是数组';
    }
    if (pack.dark !== undefined && pack.dark !== null && !Array.isArray(pack.dark)) {
      return 'ERR|manifest.dark 必须是数组';
    }
    const keys: string[] = knownKeys();
    const all: SkinSlot[] = pack.elements.slice();
    if (pack.dark !== undefined && pack.dark !== null) {
      for (let i = 0; i < pack.dark.length; i++) {
        all.push(pack.dark[i]);
      }
    }
    let assets: number = 0;
    let totalBytes: number = 0;
    for (let i = 0; i < all.length; i++) {
      const s: SkinSlot = all[i];
      if (s === null || s === undefined) {
        continue;
      }
      const key: string = typeof s.key === 'string' ? s.key : '';
      if (keys.indexOf(key) < 0) {
        return 'ERR|manifest 含未知元素：' + key;
      }
      const t: string = typeof s.type === 'string' ? s.type : '';
      if (t !== SkinAssetType.CODE && t !== SkinAssetType.IMAGE && t !== SkinAssetType.SVG) {
        // symbol-ttf 通道（图标主题）P1 不开放：整包拒绝而不是静默丢元素
        return 'ERR|暂不支持该素材通道：' + t;
      }
      if (s.slice !== undefined && s.slice !== null) {
        const sl: SkinSlice = s.slice;
        if (!SkinInstaller.numOk(sl.top) || !SkinInstaller.numOk(sl.right)
          || !SkinInstaller.numOk(sl.bottom) || !SkinInstaller.numOk(sl.left)) {
          return 'ERR|九宫格参数非法：' + key;
        }
      }
      const asset: string = (t === SkinAssetType.CODE) ? ''
        : (typeof s.asset === 'string' ? s.asset : '');
      if (t !== SkinAssetType.CODE) {
        if (!SkinInstaller.safeAsset(asset)) {
          return 'ERR|素材路径不合法：' + asset;
        }
        const p: string = dir + '/' + asset;
        if (!fs.accessSync(p)) {
          return 'ERR|缺少素材文件：' + asset;
        }
        assets++;
        try {
          totalBytes += fs.statSync(p).size;
        } catch (e) {
          return 'ERR|读取素材失败：' + asset;
        }
      }
    }
    if (assets > SKIN_PACK_MAX_FILES) {
      return 'ERR|素材文件过多（>' + String(SKIN_PACK_MAX_FILES) + '）';
    }
    if (totalBytes > SKIN_PACK_MAX_UNZIPPED_BYTES) {
      return 'ERR|解压后体积超限';
    }
    if (pack.preview !== undefined && pack.preview !== null && pack.preview !== '') {
      if (!SkinInstaller.safeAsset(pack.preview)) {
        return 'ERR|预览图路径不合法';
      }
    }
    return text;
  }

  /** id 形态：小写字母/数字开头，只允许小写字母/数字/点/下划线/中划线，≤64 */
  private static validId(id: string): boolean {
    if (id.length === 0 || id.length > 64) {
      return false;
    }
    return new RegExp('^[a-z0-9][a-z0-9._-]*$').test(id);
  }

  /**
   * 素材相对路径安全校验：禁止绝对路径 / 反斜杠 / `..` / 控制字符；
   * 只允许 `[A-Za-z0-9._-]` 与 `/`（结构 = 目录/文件名，可多级）。
   */
  private static safeAsset(asset: string): boolean {
    if (asset.length === 0 || asset.length > 200) {
      return false;
    }
    if (asset.startsWith('/') || asset.indexOf('\\') >= 0 || asset.indexOf('..') >= 0) {
      return false;
    }
    return new RegExp('^[A-Za-z0-9._/-]+$').test(asset);
  }

  private static numOk(v: number): boolean {
    return typeof v === 'number' && Number.isFinite(v) && v >= 0 && v <= 2000;
  }

  private static safeRmdir(p: string): void {
    try {
      if (p.length > 0 && fs.accessSync(p)) {
        fs.rmdirSync(p);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'rmdir failed: %{public}s %{public}s', p, String(e));
    }
  }
}

export default SkinInstaller;
