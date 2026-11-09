/**
 * 隐私模式 · 锁门面（2026-11-09，隐私模式 P2，设计 docs/隐私模式-立项设计-2026-11-09.md §3）。
 *
 * ── 状态归属（与 OfflineMode/VipManager 同款总线范式）────────────────────────
 * · 偏好真源：Preferences（`privacy_lock_enabled` / `privacy_lock_type` /
 *   `privacy_lock_hash` / `privacy_lock_salt` / `privacy_title`）——唯一写点 = 本类；
 * · 广播：AppStorage 同名键（`privacyLockEnabled` / `privacyTitle`）——
 *   消费方（解锁层/书架 chip/设置页）一律 @StorageProp/@StorageLink 订阅；
 * · 启动灌值：`PrivacyLock.init()`（EntryAbility，OfflineMode.init() 同点）。
 *
 * ── 口令存储口径 ─────────────────────────────────────────────────────────────
 * SHA256(salt + code) 落盘（createMd 先例 EdgeTtsClient.ets:195-204）+ 明文 salt
 * （工程口径：敏感值明文本地、不加密不上传，TtsPrefs.ets:66 先例）；比较用
 * `constTimeEqual` 定长比较（WebCredential.ets:81-90 先例）。
 * **限流：不做**（2026-11-09 用户拍板——本地隐私工具，误触场景靠找回机制兜底）。
 *
 * ── 找回后门（不公开，本地文档为本唯一记录）────────────────────────────────
 * `verifyRecovery(input)`：常量拆段 + 中性命名；通过 = 清除口令（回到未设置态）。
 */
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { PreferencesUtil } from '@pura/harmony-utils';

/** Preferences 键（唯一写点 = 本类） */
const KEY_ENABLED: string = 'privacy_lock_enabled';
const KEY_TYPE: string = 'privacy_lock_type';
const KEY_HASH: string = 'privacy_lock_hash';
const KEY_SALT: string = 'privacy_lock_salt';
const KEY_TITLE: string = 'privacy_title';

/** AppStorage 广播键 */
export const STORAGE_KEY_ENABLED: string = 'privacyLockEnabled';
export const STORAGE_KEY_TITLE: string = 'privacyTitle';

/** 解锁方式 */
export type PrivacyLockType = 'gesture' | 'pin';

/** 默认标题（设置页/密码管理可改） */
const DEFAULT_TITLE: string = '隐私模式';

/** 找回验证码：拆段存储 + 中性常量名（不公开；比较时拼接） */
const RC_PART_A: string = 'yinsimoshi';
const RC_PART_B: string = 'mimazhaohui';

/** 定长时间安全比较（WebCredential.ets:81-90 同款思路，零依赖简化版） */
function constTimeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) {
    return false;
  }
  let diff: number = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

/** 字符串 → UTF-8 字节（util.TextEncoder，工程先例 SkinStore.utf8 的逆操作） */
function strToU8(s: string): Uint8Array {
  const encoder = util.TextEncoder.create('utf-8');
  return encoder.encodeInto(s);
}

/** 字节 → 小写 hex */
function bytesHex(data: Uint8Array): string {
  let out: string = '';
  for (const b of data) {
    out += (b < 16 ? '0' : '') + b.toString(16);
  }
  return out;
}

export class PrivacyLock {
  /** 启动灌值（EntryAbility，OfflineMode.init() 同点；早于首屏渲染） */
  static init(): void {
    AppStorage.setOrCreate(STORAGE_KEY_ENABLED, PrivacyLock.isEnabled());
    AppStorage.setOrCreate(STORAGE_KEY_TITLE, PrivacyLock.title());
  }

  /** 是否已设置口令（解锁层据此决定显示选择器还是验证页） */
  static isEnabled(): boolean {
    return PreferencesUtil.getSync(KEY_ENABLED, false) === true;
  }

  /** 当前解锁方式（未设置时返回 ''） */
  static lockType(): PrivacyLockType | '' {
    const v: string = PreferencesUtil.getSync(KEY_TYPE, '') as string;
    return v === 'gesture' || v === 'pin' ? v : '';
  }

  /** 隐私模式标题（设置页与密码管理双写同一键） */
  static title(): string {
    const v: string = PreferencesUtil.getSync(KEY_TITLE, DEFAULT_TITLE) as string;
    return v !== '' ? v : DEFAULT_TITLE;
  }

  /** 写标题（双写广播；唯一写点） */
  static setTitle(t: string): void {
    const clean: string = t.trim();
    const v: string = clean !== '' ? clean : DEFAULT_TITLE;
    PreferencesUtil.putSync(KEY_TITLE, v);
    AppStorage.setOrCreate(STORAGE_KEY_TITLE, v);
  }

  /** SHA256(salt + code) */
  static async hashCode(salt: string, code: string): Promise<string> {
    const md = cryptoFramework.createMd('SHA256');
    await md.update({ data: strToU8(salt + code) });
    const blob = await md.digest();
    return bytesHex(blob.data);
  }

/** 生成 salt（随机 16 hex 字符：UUID 去连字符前 8 位 + 时间戳 hex） */
static newSalt(): string {
  const uuidPart: string = util.generateRandomUUID(false).replace(/-/g, '').slice(0, 8);
  const timeHex: string = Date.now().toString(16);
  return (uuidPart + timeHex).slice(0, 16);
}

  /**
   * 设置口令（两次输入一致由 UI 保证后才调用；一次性写齐四键并广播）。
   * 写成功后 `isEnabled() === true`。
   */
  static async setLock(lockType: PrivacyLockType, code: string): Promise<void> {
    const salt: string = PrivacyLock.newSalt();
    const hash: string = await PrivacyLock.hashCode(salt, code);
    PreferencesUtil.putSync(KEY_TYPE, lockType);
    PreferencesUtil.putSync(KEY_SALT, salt);
    PreferencesUtil.putSync(KEY_HASH, hash);
    PreferencesUtil.putSync(KEY_ENABLED, true);
    AppStorage.setOrCreate(STORAGE_KEY_ENABLED, true);
  }

  /** 验证（定长比较；不计数不限流——2026-11-09 用户拍板） */
  static async verify(code: string): Promise<boolean> {
    if (!PrivacyLock.isEnabled()) {
      return true; // 未设置 = 直接通过
    }
    const salt: string = PreferencesUtil.getSync(KEY_SALT, '') as string;
    const hash: string = PreferencesUtil.getSync(KEY_HASH, '') as string;
    const input: string = await PrivacyLock.hashCode(salt, code);
    return constTimeEqual(input, hash);
  }

  /** 清除口令（密码管理「清除密码」/ 找回成功；回未设置态） */
  static clearLock(): void {
    PreferencesUtil.putSync(KEY_ENABLED, false);
    PreferencesUtil.putSync(KEY_TYPE, '');
    PreferencesUtil.putSync(KEY_HASH, '');
    PreferencesUtil.putSync(KEY_SALT, '');
    AppStorage.setOrCreate(STORAGE_KEY_ENABLED, false);
  }

  /** 找回验证（后门，不公开）：匹配 ⇒ 清除口令并返回 true */
  static async verifyRecovery(input: string): Promise<boolean> {
    const ok: boolean = constTimeEqual(input.trim(), RC_PART_A + RC_PART_B);
    if (ok) {
      PrivacyLock.clearLock();
    }
    return ok;
  }
}
