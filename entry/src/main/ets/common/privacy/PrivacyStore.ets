/**
 * 隐私模式 · 域状态真源（2026-11-09，隐私模式 P1/P2）。
 *
 * 职责（对齐项目总线范式，与 OfflineMode/SkinStore 同款分层）：
 * · `privacyModeOn`（AppStorage，内存态）：当前是否处于隐私域 —— 不落盘，
 *   退出/重启回到正常域；BooksDao.buildWhereClause 每次查询**现读本值**
 *   切换过滤分支（与 GroupStore.hiddenIds() 的"DAO 每次现读"同一模式）；
 * · 隐藏分组的隐私集合直接读 GroupStore（show=false 子树）——不另立存储（设计 §1）。
 *
 * ⚠️ 写入口唯一：`setMode()`。页面禁止直接 AppStorage.setOrCreate 本键。
 * ⚠️ 密码/标题等偏好不在本文件（PrivacyLock 门面，P2）。
 */
/** AppStorage 键：当前是否处于隐私域（内存态） */
export const STORAGE_KEY_PRIVACY_ON: string = 'privacyModeOn';

export class PrivacyStore {
  /** 当前是否处于隐私域（DAO/页面读取入口；未初始化 = false 正常域） */
  static isOn(): boolean {
    const v: boolean | undefined = AppStorage.get<boolean>(STORAGE_KEY_PRIVACY_ON);
    return v === true;
  }

  /** 切换域（唯一写入口）；写入即广播，书架域切换由 @StorageProp 订阅驱动 */
  static setMode(on: boolean): void {
    AppStorage.setOrCreate<boolean>(STORAGE_KEY_PRIVACY_ON, on);
  }
}
