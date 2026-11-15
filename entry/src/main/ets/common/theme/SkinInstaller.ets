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
  SkinElementKey, SkinSlice, skinSafeFileName, SKIN_SOURCE_LOCAL } from './SkinCore';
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

/**
 * 合法的元素 key 集合 = **当前渲染层真正会画的元素**（2026-11-13 收紧）。
 *
 * ⚠️ 刻意移出两个 key（以前"接受但永远不渲染"= 规范在骗人）：
 *   · `reader.text.fill`      —— 渲染层从不解析（ReaderKit 档背景由主题色承担）；
 *   · `reader.infobar.border` —— 边框来自设置表 `elemBorder`，包内该 key 不生效。
 * 写进 manifest 会**整包拒绝**，让作者在打包/安装阶段就发现，而不是装上后一片空白。
 */
function knownKeys(): string[] {
  return [
    SkinElementKey.BAND_TOP, SkinElementKey.BAND_BOTTOM, SkinElementKey.TEXT_FRAME,
    SkinElementKey.INFOBAR_BG_TOP, SkinElementKey.INFOBAR_BG_BOTTOM, SkinElementKey.INFOBAR_LEAN
  ];
}

/**
 * manifest 里**不允许出现**的字段（分发元数据一律以 index.json 为准）。
 * 2026-11-13 收紧：这些字段以前允许写、但运行时根本不读（列表/过滤/校验都用 index.json），
 * 属于"写了以为生效"的坑 ⇒ 直接拒绝，错误信息点明去哪儿写。
 */
const FORBIDDEN_MANIFEST_FIELDS: string[] = [
  'preview', 'previewColor', 'sha256', 'size', 'minAppVersion'
];

/** 单包最多几个元素槽位（6 个可渲染元素 × 亮/暗 = 12；留余量到 32） */
const MAX_ELEMENT_SLOTS: number = 32;

export class SkinInstaller {
  /**
   * 从本地 zip 安装（下载完成后 / 接续包落地后 / 用户选文件后都调这里）。
   * @param expectSha 期望的 sha256（空串 = 只记录不比对；下载/接续必带）
   * @param expectId  期望的包 id（空串 = 不校验；接续/下载必带，防串包）
   * @param expectVersion 目录里的内容版本（>0 = 必须与 manifest.version 一致；导入传 0）
   */
  static async installZipFile(ctx: common.UIAbilityContext, zipPath: string,
    expectSha: string, expectId: string, expectVersion: number): Promise<SkinInstallResult> {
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
    // ② sha256：**总是算**（算出来的值用于 stamp，接续传包时对端才有 sha 可比）；
    //    调用方给了 expectSha 就再比对一次。
    let gotSha: string = '';
    try {
      gotSha = (await hash.hash(zipPath, 'sha256')).toLowerCase();
    } catch (e) {
      return fail('校验失败（读取安装包出错）');
    }
    if (expectSha.length > 0 && gotSha !== expectSha.toLowerCase()) {
      return fail('安装包校验不通过（可能下载不完整）');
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
    // ④⑤ 解析 + 严格校验（含 version 一致性、禁用字段、重复 key）
    const parsed: string = SkinInstaller.validate(tmp, expectId, expectVersion);
    if (parsed.startsWith('ERR|')) {
      SkinInstaller.safeRmdir(tmp);
      return fail(parsed.substring(4));
    }
    const pack: SkinPack = JSON.parse(parsed) as SkinPack;
    // 内置包占用该 id 时 `registerLocal` 会拒绝注册（内置优先，SkinStore）⇒ 文件已替换却
    // 永远不生效、"下载成功但每次白装"的无提示死角。提前在这里拒绝（仍在临时目录，无残留）。
    const builtin: SkinPack | null = SkinStore.activePackById(pack.id);
    if (builtin !== null && builtin.source !== SKIN_SOURCE_LOCAL) {
      SkinInstaller.safeRmdir(tmp);
      hilog.warn(DOMAIN, TAG, 'install rejected: builtin id conflict %{public}s', pack.id);
      return fail('该主题 id 与内置主题冲突（' + pack.id + '），请联系作者更换包 id');
    }
    // ⑥ 清理清单外文件 + 体积/文件数复核（2026-11-13：以前不清理，"≤150MB/≤60 文件"
    //    只按声明素材统计，夹带的额外文件能绕过上限并长期留在沙箱）
    const keepErr: string = SkinInstaller.purgeUndeclared(tmp, pack);
    if (keepErr.length > 0) {
      SkinInstaller.safeRmdir(tmp);
      return fail(keepErr);
    }
    // ⑦ stamp 安装信息（`_installed.json`）：sha256 让**接续传包的目标端**有 sha 可比，
    //    以前 sha 只存在 index.json，目标端拿到的是空串 ⇒ 强校验形同虚设。
    try {
      const stamp: string = JSON.stringify({
        version: pack.version ?? 0,
        sha256: gotSha,
        size: size,
        installedAt: Date.now()
      });
      const sf = fs.openSync(tmp + '/_installed.json',
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(sf.fd, stamp);
      } finally {
        fs.closeSync(sf);
      }
    } catch (e) {
      SkinInstaller.safeRmdir(tmp);
      return fail('写入安装信息失败');
    }
    // ⑧ 原子替换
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
    // ⑨ 注册 + 留 zip 副本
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
    hilog.info(DOMAIN, TAG,
      'installed: id=%{public}s v=%{public}d size=%{public}d elems=%{public}d sha=%{public}s',
      pack.id, pack.version ?? 0, size, pack.elements.length, gotSha.substring(0, 12));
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
    // 2026-11-13：目录里的文件名**必须消毒**后才能拼本地路径（防 `../` 穿越）
    const safeFile: string = SkinInstaller.safeZipFileName(entry.file);
    if (safeFile.length === 0) {
      return fail('主题库文件名不合法');
    }
    let dir: string = ctx.cacheDir + '/skin_dl';
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      return fail('准备下载目录失败');
    }
    const tmp: string = dir + '/' + safeFile;
    hilog.info(DOMAIN, TAG, 'installFromCatalog: download id=%{public}s v=%{public}d',
      entry.id, entry.version);
    const ok: boolean = await SkinCatalog.downloadToFile(entry.url, tmp);
    if (!ok) {
      return fail(SkinCatalog.lastFail());
    }
    // 下载成功顺手把缩略图缓存到本地（列表离线也能出图）
    if (entry.previewUrl.length > 0) {
      SkinInstaller.cachePreview(ctx, entry.id, entry.previewUrl);
    }
    const res: SkinInstallResult = await SkinInstaller.installZipFile(ctx, tmp, entry.sha256,
      packId, entry.version);
    try {
      fs.unlinkSync(tmp);
    } catch (e) {
      // 清理失败不影响安装结果
    }
    return res;
  }

  /**
   * 缩略图本地缓存（2026-11-13，C5）：装包/更新时把预览图落到 `filesDir/skins_preview/<id>.png`，
   * 列表优先用本地文件，断网也有图。失败静默 —— 预览图不该影响安装。
   */
  static cachePreview(ctx: common.UIAbilityContext, packId: string, url: string): void {
    try {
      const dir: string = ctx.filesDir + '/skins_preview';
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const dst: string = dir + '/' + packId + '.png';
      const ext: string = url.toLowerCase();
      if (fs.accessSync(dst) && ext.length > 0) {
        return; // 已有缓存（缩略图不参与版本判断，够用即可）
      }
      SkinCatalog.downloadToFile(url, dst).then((ok: boolean): void => {
        if (!ok) {
          hilog.warn(DOMAIN, TAG, 'cachePreview failed for %{public}s', packId);
        }
      }).catch((): void => {
        // 静默
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'cachePreview threw: %{public}s', String(e));
    }
  }

  /** 从文件选择器的 uri 安装（隐藏的"从文件导入主题包"入口；无目录版本可比） */
  static async installFromUri(ctx: common.UIAbilityContext, uri: string): Promise<SkinInstallResult> {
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
    const r: SkinInstallResult = await SkinInstaller.installZipFile(ctx, zipPath, '', '', 0);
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
          // 精确匹配 `<packId>_v<数字>.zip`（2026-11-13）：前缀 startsWith 会把
          // 更长 id 的副本误删（id 允许 `_`，如删 foo 会命中 foo_v2_v1.zip = foo_v2 的副本）
          if (SkinInstaller.isVersionedZipOf(packId, names[i])) {
            fs.unlinkSync(zips + '/' + names[i]);
          }
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'delete zip copies failed: %{public}s', String(e));
      }
    }
    // 缩略图缓存（filesDir/skins_preview/<id>.png）一并清掉
    try {
      const pv: string = ctx.filesDir + '/skins_preview/' + packId + '.png';
      if (fs.accessSync(pv)) {
        fs.unlinkSync(pv);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'delete preview failed: %{public}s', String(e));
    }
    hilog.info(DOMAIN, TAG, 'deleted: %{public}s', packId);
  }

  /**
   * 校验解压后的包目录（2026-11-13 收紧，逐条对应"规范不能再含糊"）。
   * @returns 成功 = `manifest.json` 原文（调用方再 parse 一次，避免把校验和解析写两份）；
   *          失败 = `ERR|<可展示原因>`。
   */
  private static validate(dir: string, expectId: string, expectVersion: number): string {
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
    let raw: Record<string, Object> | null = null;
    try {
      raw = JSON.parse(text) as Record<string, Object>;
    } catch (e) {
      return 'ERR|manifest.json 不是合法 JSON';
    }
    if (raw === null || raw === undefined) {
      return 'ERR|manifest.json 内容为空';
    }    // manifest 只描述"包内容"；分发元数据（版本过滤/体积/校验/缩略图）一律以 index.json 为准，
    // 写进 manifest 曾经是"写了以为生效"，现在直接拒绝并告诉作者该写哪。
    // ⚠️ 用第二份 Record 视图检查字段存在性（ArkTS 不允许直接把 Record 断言成结构体）
    let fieldView: Record<string, Object> | null = null;
    try {
      fieldView = JSON.parse(text) as Record<string, Object>;
    } catch (e) {
      fieldView = null;
    }
    if (fieldView === null || fieldView === undefined) {
      return 'ERR|manifest.json 内容为空';
    }
    for (let i = 0; i < FORBIDDEN_MANIFEST_FIELDS.length; i++) {
      const f: string = FORBIDDEN_MANIFEST_FIELDS[i];
      if (fieldView[f] !== undefined && fieldView[f] !== null) {
        return 'ERR|manifest 不要写 ' + f + '（分发元数据请写在 index.json）';
      }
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
    const v: number = typeof pack.version === 'number' ? pack.version : 0;
    if (!Number.isInteger(v) || v < 1) {
      return 'ERR|manifest.version 必须是 ≥1 的整数（内容版本，更新检测依赖它）';
    }
    if (expectVersion > 0 && v !== expectVersion) {
      return 'ERR|manifest.version(' + String(v) + ') 与目录版本(' + String(expectVersion) + ') 不一致';
    }
    const nm: string = typeof pack.name === 'string' ? pack.name : '';
    if (nm.length === 0) {
      return 'ERR|主题包缺少名称';
    }
    if (nm.length > 40) {
      return 'ERR|主题包名称过长（≤40 字）';
    }
    if (pack.elements === undefined || pack.elements === null || !Array.isArray(pack.elements)
      || pack.elements.length === 0) {
      return 'ERR|manifest.elements 必须是非空数组';
    }
    if (pack.elements.length > MAX_ELEMENT_SLOTS) {
      return 'ERR|elements 槽位过多（>' + String(MAX_ELEMENT_SLOTS) + '）';
    }
    if (pack.dark !== undefined && pack.dark !== null) {
      if (!Array.isArray(pack.dark)) {
        return 'ERR|manifest.dark 必须是数组';
      }
      if (pack.dark.length > MAX_ELEMENT_SLOTS) {
        return 'ERR|dark 槽位过多（>' + String(MAX_ELEMENT_SLOTS) + '）';
      }
    }
    const keys: string[] = knownKeys();
    // 同一张表里 key 不允许重复（重复时 findSlot 只取第一个，后面的静默失效）
    const dupCheck: SkinSlot[][] = [pack.elements,
      (pack.dark !== undefined && pack.dark !== null) ? pack.dark : []];
    for (let t = 0; t < dupCheck.length; t++) {
      const seen: string[] = [];
      const arr: SkinSlot[] = dupCheck[t];
      for (let i = 0; i < arr.length; i++) {
        const k: string = (arr[i] !== null && arr[i] !== undefined && typeof arr[i].key === 'string')
          ? arr[i].key : '';
        if (k.length === 0) {
          return 'ERR|manifest 中有缺 key 的槽位';
        }
        if (seen.indexOf(k) >= 0) {
          return 'ERR|manifest 中元素 key 重复：' + k;
        }
        seen.push(k);
      }
    }
    const all: SkinSlot[] = pack.elements.slice();
    if (pack.dark !== undefined && pack.dark !== null) {
      for (let i = 0; i < pack.dark.length; i++) {
        all.push(pack.dark[i]);
      }
    }
    let assets: number = 0;
    for (let i = 0; i < all.length; i++) {
      const s: SkinSlot = all[i];
      if (s === null || s === undefined) {
        continue;
      }
      const key: string = typeof s.key === 'string' ? s.key : '';
      if (keys.indexOf(key) < 0) {
        // 明确拒绝两类"接受但永不渲染"的 key（fill/border），以及未开放的图标 key
        if (key === SkinElementKey.TEXT_FILL || key === SkinElementKey.INFOBAR_BORDER) {
          return 'ERR|该元素不支持由主题包配置：' + key;
        }
        return 'ERR|manifest 含未知元素：' + key;
      }
      const t: string = typeof s.type === 'string' ? s.type : '';
      if (t !== SkinAssetType.CODE && t !== SkinAssetType.IMAGE && t !== SkinAssetType.SVG) {
        // symbol-ttf 通道（图标主题）P1 不开放：整包拒绝而不是静默丢元素
        return 'ERR|暂不支持该素材通道：' + t;
      }
      if (key === SkinElementKey.INFOBAR_LEAN && t !== SkinAssetType.IMAGE) {
        // 跃显贴纸按"内容裁边归一"渲染，只支持位图（纯色/SVG 没有内容边界可裁）
        return 'ERR|跃显图标只支持位图（reader.infobar.lean）';
      }
      if (s.slice !== undefined && s.slice !== null) {
        const sl: SkinSlice = s.slice;
        if (!SkinInstaller.numOk(sl.top) || !SkinInstaller.numOk(sl.right)
          || !SkinInstaller.numOk(sl.bottom) || !SkinInstaller.numOk(sl.left)) {
          return 'ERR|九宫格参数非法：' + key;
        }
      }
      if (t === SkinAssetType.CODE) {
        const c: string = typeof s.color === 'string' ? s.color : '';
        if (!SkinInstaller.validColor(c)) {
          return 'ERR|纯色通道色值不合法：' + key;
        }
        if (s.colorEnd !== undefined && s.colorEnd !== null
          && !SkinInstaller.validColor(typeof s.colorEnd === 'string' ? s.colorEnd : '')) {
          return 'ERR|渐变色值不合法：' + key;
        }
        continue;
      }
      const asset: string = typeof s.asset === 'string' ? s.asset : '';
      if (!SkinInstaller.safeAsset(asset)) {
        return 'ERR|素材路径不合法：' + asset;
      }
      if (!fs.accessSync(dir + '/' + asset)) {
        return 'ERR|缺少素材文件：' + asset;
      }
      assets++;
    }
    if (assets > SKIN_PACK_MAX_FILES) {
      return 'ERR|素材文件过多（>' + String(SKIN_PACK_MAX_FILES) + '）';
    }
    return text;
  }

  /**
   * 解压后**只保留清单内文件**（manifest.json + 声明素材），其余一律删除；
   * 然后按**实际目录占用**复核 150MB / 60 文件上限（防 zip 炸弹/夹带）。
   * @returns '' = 通过；否则 `ERR|<原因>`
   */
  private static purgeUndeclared(dir: string, pack: SkinPack): string {
    const keep: string[] = ['manifest.json'];
    const all: SkinSlot[] = pack.elements.slice();
    if (pack.dark !== undefined && pack.dark !== null) {
      for (let i = 0; i < pack.dark.length; i++) {
        all.push(pack.dark[i]);
      }
    }
    for (let i = 0; i < all.length; i++) {
      const s: SkinSlot = all[i];
      if (s !== null && s !== undefined && typeof s.type === 'string'
        && s.type !== SkinAssetType.CODE && typeof s.asset === 'string' && s.asset.length > 0) {
        keep.push(s.asset);
      }
    }
    let files: number = 0;
    let bytes: number = 0;
    const walk = (rel: string): string => {
      const abs: string = rel.length === 0 ? dir : (dir + '/' + rel);
      let names: string[] = [];
      try {
        names = fs.listFileSync(abs);
      } catch (e) {
        return 'ERR|读取主题包目录失败';
      }
      for (let i = 0; i < names.length; i++) {
        const childRel: string = rel.length === 0 ? names[i] : (rel + '/' + names[i]);
        const childAbs: string = dir + '/' + childRel;
        let st: fs.Stat | null = null;
        try {
          st = fs.statSync(childAbs);
        } catch (e) {
          return 'ERR|读取主题包文件失败';
        }
        if (st.isDirectory()) {
          const r: string = walk(childRel);
          if (r.length > 0) {
            return r;
          }
          continue;
        }
        if (keep.indexOf(childRel) < 0) {
          try {
            fs.unlinkSync(childAbs);
          } catch (e) {
            return 'ERR|清理主题包多余文件失败';
          }
          continue;
        }
        files++;
        bytes += st.size;
      }
      return '';
    };
    const err: string = walk('');
    if (err.length > 0) {
      return err;
    }
    if (files > SKIN_PACK_MAX_FILES) {
      return 'ERR|素材文件过多（>' + String(SKIN_PACK_MAX_FILES) + '）';
    }
    if (bytes > SKIN_PACK_MAX_UNZIPPED_BYTES) {
      return 'ERR|解压后体积超限';
    }
    hilog.info(DOMAIN, TAG, 'purge: files=%{public}d bytes=%{public}d', files, bytes);
    return '';
  }

  /**
   * 目录里的 zip/缩略图文件名安全校验（2026-11-13）：**下载落地前**必须过这一关，
   * 否则 index.json 里写 `../../x.zip` 就能把文件写到沙箱其它目录（路径穿越）。
   * 实现单一通路在 `SkinCore.skinSafeFileName`（目录侧同样调用它）。
   * @returns 安全则原样返回；不安全返回 ''
   */
  static safeZipFileName(name: string): string {
    return skinSafeFileName(name);
  }

  /** 文件名是否为 `packId_v<纯数字>.zip` 的精确形态（删副本用；不误伤更长 id 的包） */
  private static isVersionedZipOf(packId: string, fileName: string): boolean {
    const prefix: string = packId + '_v';
    if (!fileName.startsWith(prefix) || !fileName.endsWith('.zip')) {
      return false;
    }
    const ver: string = fileName.substring(prefix.length, fileName.length - 4);
    if (ver.length === 0) {
      return false;
    }
    for (let i = 0; i < ver.length; i++) {
      const c: number = ver.charCodeAt(i);
      if (c < 48 || c > 57) {
        return false;
      }
    }
    return true;
  }

  /** id 形态：小写字母/数字开头，只允许小写字母/数字/点/下划线/中划线，≤64 */
  private static validId(id: string): boolean {
    if (id.length === 0 || id.length > 64) {
      return false;
    }
    return new RegExp('^[a-z0-9][a-z0-9._-]*$').test(id);
  }

  /**
   * 素材相对路径安全校验（2026-11-15 放宽为**黑名单制**，支持中文素材名）：
   * 禁止绝对路径（`/` 开头）/ 反斜杠 / `..` / 控制字符 / DEL；
   * 其余可见字符（含中文等 Unicode）与 `/` 目录分隔均允许。
   * zip 文件名与预览图名仍走 `skinSafeFileName`（ASCII）——它们由 App 端拼接，不经此处。
   */
  private static safeAsset(asset: string): boolean {
    if (asset.length === 0 || asset.length > 200) {
      return false;
    }
    if (asset.startsWith('/') || asset.indexOf('\\') >= 0 || asset.indexOf('..') >= 0) {
      return false;
    }
    for (let i = 0; i < asset.length; i++) {
      const c: number = asset.charCodeAt(i);
      if (c < 0x20 || c === 0x7F) {
        return false; // 控制字符 / DEL
      }
    }
    return true;
  }

  /** 颜色形态：#RRGGBB 或 #AARRGGBB（渲染层直接吃这两个形态，别的会被当透明） */
  private static validColor(c: string): boolean {
    if (c.length !== 7 && c.length !== 9) {
      return false;
    }
    return new RegExp('^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$').test(c);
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
