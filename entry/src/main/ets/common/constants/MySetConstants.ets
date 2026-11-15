/*
 * Copyright (c) 2022 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

/**
 * Common constants for all features.
 *
 * ── 已删键归档（2026-10-08 全清，**别再加回来**）─────────────────────────────
 * 这些键在文件里只剩"定义"、全仓**零消费点**，对应的设置项早已删除或从未实现；
 * 它们的共同特征是：`@StorageLink` 内存态、没有 `putSync` ⇒ 用户关掉、重启即复原，
 * 属于**误导用户的假开关**。
 *  · 假开关（开关 + UI 都还在，但什么都没连）：`SET_REFRESH`(setRefresh 自动刷新)、
 *    `SET_JUMP`(setJump 自动跳转最近阅读 —— 真实跳转只服务桌面快捷方式，
 *    见 `Index.consumeQuickAction`)、`SET_REPLACE`(setReplace 替换净化 —— 净化功能已删)、
 *    `SET_TIP`(setTip 返回时提示放入书架 —— 无任何实现)、
 *    `SET_HEAD`(setHead 耳机按键 —— 全仓无耳机按键处理)、
 *    `SET_SEARCH`(setSearch 正文长按搜索 —— 阅读页只有目录搜索)。
 *    逐条证据见 `MySetPage.ets` 的 bookSetList 上方注释。
 *  · 纯残渣（UI 早已删除，只剩常量定义）：`SET_IMG_ANTI`(setImgAnti)、
 *    `SET_BOOK_SAVE`(setBookSave)、`SET_PRE_DOWNLOAD`(setPreDownload)、
 *    `SET_IMG_CACHE`(setImgCache)、`SET_WEB_PORT`(setWebPort)、
 *    `SET_CLEAR_WEB`(setClearWeb)、`SET_USER_AGENT`(setUserAgent)、
 *    `SET_LANGUAGE`(setLanguage)。
 *  · `SET_AWAKEN`(setAwaken)：更早删除（只有 UI 翻转、无功能；"关闭它之后被杀后台"
 *    实为时间巧合，日志证据：第一段锁屏 2 分 22 秒未杀、长时任务 `notification 42`
 *    正常；第二段被杀、`notification -1` 异常）。
 */
export default class MySetConstants {
  /**
   * 震动反馈开关（2026-09-25 新增，全局震动方案）。
   * ⚠️ 与旧 SET_* 不同：这个键**真正落盘**（Preferences `HapticsEnabled`，
   * 见 `common/utils/Haptics.ets`）。
   * 默认值 = **开**（权威单点：`Haptics.isEnabled()` 的 `getSync(KEY_ENABLED, true)`；
   * `MySetPage` 的 `@StorageLink(SET_HAPTICS) setHaptics = true` 与之对齐）。2026-10-19 用户口径确认。
   */
  static readonly SET_HAPTICS: string = 'setHaptics';

  /**
   * 听书引擎切换（2026-09-25 双引擎架构）。⚠️ 仅暗门解锁后可见/可点
   * （ListenUnlock.isUnlocked()）；切换真正落盘到 TtsPrefs.ttsEngine。
   */
  static readonly SET_EDGE_TTS: string = 'setEdgeTts';
  /**
   * 后门「VIP 开关（调试）」（2026-11-16 用户要求）：紧挨着「使用 Edge TTS 引擎」下面，
   * 已开通 VIP 的账号也能一键切成非 VIP，方便验锁定态 UI。
   * 真身是 `VipManager` 的独立压制位（键 `VipDebugForceOff`）：不写购买缓存位，
   * 所以 IAP「只升不降」刷新与测试账号登录都冲不掉它；本常量只做**行标识**，不落盘。
   */
  static readonly SET_VIP_DEBUG: string = 'setVipDebug';
  /** 标定模式（开发者）开关（2026-09-26）：解锁后在我的-设置出现，读写 TtsHlCalibV3 的 dev 字段 */
  static readonly SET_CALIB_DEV: string = 'setCalibDev';
  /**
   * 阅读器「正文显示区」调试浮层（2026-11-05 新增，用户要求）。
   *
   * 打开后在阅读页覆盖一层 **80% 透明的红色矩形**，标出**绝对显示区域**：
   *   上边 = 首行上限（`scrollTopInsetVp()`，引擎上留白 88vp）
   *   下边 = 尾行下限（屏高 − `scrollBottomInsetVp()`，引擎下留白 62vp）
   *   左右 = `textAreaLeftVp()` … `textAreaLeftVp() + textAreaWidthVp()`
   * 四种翻页方式（仿真/横滑 = ReaderKit，上下/无动画 = 自绘）共用同一组 inset ⇒ 同一块矩形。
   *
   * ⚠️ 仅暗门解锁后出现在「听书引擎（进阶）」组（与 Edge TTS 同一组），默认**关**；
   *    落盘键 `setReaderTextAreaDebug`（Preferences），阅读页进场读一次。
   */
  static readonly SET_READER_TEXT_AREA_DEBUG: string = 'setReaderTextAreaDebug';

  /**
   * 阅读器主题皮肤层总开关（2026-11-06 新增，主题皮肤系统 P1）。
   *
   * 打开后阅读页按「元素注册表」渲染皮肤层（留白带/阅读区框/信息条底板/跃显），
   * 规范：`docs/主题皮肤系统-设计规范与交接-2026-11-06.md` §3/§4/§5；
   * 皮肤内容由 `SkinStore` 解析（逐元素缺省回落默认外观，无皮肤包 = 全默认）。
   *
   * ⚠️ 2026-11-08 正式化：**唯一入口 = 主题-阅读器面板**（暗门组重复开关已删）。
   *    开关为自动管理：选择任何元素/方案/素材 ⇒ 面板 ensureOn 置 true；
   *    「默认外观」⇒ 清空选择并置 false。落盘键 `setReaderSkinOn`（Preferences），
   *    阅读页进场读一次；用户不可见手动开关。
   */
  static readonly SET_READER_SKIN_ON: string = 'setReaderSkinOn';

  /**
   * 阅读皮肤 · 留白带「等比平铺」渲染开关（2026-11-06 新增，A/B 试验开关）。
   *
   * 背景：留白带素材是 1200×360 的横向纹样，渲染时被 `ImageFit.Fill` **整图拉进**
   * 一个只有 42~84vp 高的区域 ⇒ 纵向被压扁 1.7~5.5 倍（屏越宽压得越狠），纹样会变形。
   * 打开本开关后改为**按原始宽高比横向平铺**（Row 内多张瓦片 + 裁切），比例不再失真，
   * 代价是一屏能看到的纹样单元变少。
   *
   * ⚠️ 2026-11-08 正式化：唯一入口 = 主题-阅读器面板（暗门组重复开关已删）。
   *    关 = 整图拉伸；开 = 平铺。落盘键 `setReaderSkinTile`（Preferences），
   *    阅读页进场读一次；只作用于「留白带」（框/信息窗仍是九宫格，不受影响）；
   *    自定义导入的图片走整图（Cover 裁剪），忽略本开关。
   */
  static readonly SET_READER_SKIN_TILE: string = 'setReaderSkinTile';

  /**
   * 阅读皮肤 · 信息条「跃显」贴纸的位置（2026-11-07 新增，用户拍板）。
   *
   * 跃显 = 不包裹信息窗的趴伏贴纸（如趴着的小恐龙），素材底缘/顶缘锚定在
   * 信息条底板外缘（规范 `docs/主题皮肤系统-设计规范与交接-2026-11-06.md` §2.3/§3.1）。
   * 0 = 信息窗**上方**（默认，素材趴在信息窗上） / 1 = 信息窗**下方**。
   * 与 `SET_INFO_WIN_POS`（信息窗本体位置）**解耦**，任意组合。
   * 落盘键 `setReaderSkinLeanPos`（Preferences），阅读页进场读一次；
   * 主题面板「信息窗区域 → 跃显」行内切换。信息窗主开关关闭时跃显同样不渲染。
   */
  static readonly SET_READER_SKIN_LEAN_POS: string = 'setReaderSkinLeanPos';
  // 2026-11-16 用户拍板取消「实时位置预览」⇒ 键 `SET_SKIN_LIVE_PREVIEW`（'setSkinLivePreview'）
  // 连同整条功能一起删除：开关是它唯一入口，留着键只会变成无人消费的死配置。
  /** 书架书名是否显示文件拓展名（2026-09-27，默认关=隐藏 .txt 等后缀；Preferences 落盘） */
  static readonly SET_EXT_NAME: string = 'setExtName';

  /**
   * 按键翻页（2026-10-07 新增；Preferences 同名键持久化，见 utils/ReaderKeyTurn.ets）。
   * 音量键翻页订阅会拦截系统音量调节（官方 `inputConsumer.on('keyPressed')` 原文），
   * 故仅在阅读页存活时生效，退书即恢复系统音量。
   * ⚠️ 2026-10-19 两处口径变更：
   *   ① **默认开**（用户：「音量键翻页…都是默认开启的」）—— 权威默认值在
   *      `ReaderKeyTurn.isVolOn()`（`getSync(KEY_KEY_VOL_TURN, true)`）与
   *      `MySetPage.aboutToAppear` / `@StorageLink` 初值，三处必须一致；
   *   ② **独立的「按键翻页」组已删除** —— 音量键翻页并入设置页「功能」组第一行
   *      （原「其他」组，改名为「功能」并提到正页最顶端）。键名不变。
   */
  static readonly SET_KEY_VOL: string = 'setKeyVolTurn';

  /**
   * 阅读器「左右点按互换」（2026-11-09 新增，用户需求）。
   *
   * 默认**关** = 与改造前完全一致：点左 1/3 = 上一页、点右 1/3 = 下一页。
   * 打开后对调：点左 = 下一页、点右 = 上一页；中 1/3 仍是唤出 dock。
   *
   * 覆盖范围（三档）：
   *   · 无动画（自绘，`READ_MODE_NONE`）：触摸分区在 `ReaderPageNoAnim` 内，直接按本开关对调回调；
   *   · 仿真 / 横滑（ReaderKit）：**官方没有任何点击方向配置**（`readerCore.ReaderSetting` 全文 13
   *     个字段、`ReaderComponentController` 全部方法里都没有），只能在 ArkTS 侧用父级
   *     `priorityGesture(TapGesture)` 接管点击后调用 `flipPage(isNext)`，见 `ReaderPage3`
   *     的 `onReaderKitTapZone()` / `tapSwapTakeover()`；
   *   · 上下滚动档：点击本来就不翻页（只拉菜单），本开关对它无意义。
   *
   * 滑动方向**不跟着换**：横滑/仿真/无动画的左右滑动仍是物理语义（左滑=下一页），
   * 本开关只改"点击分区"。
   *
   * ⚠️ 落盘 = Preferences（全局，同信息窗/状态栏口径）；唯一写点 = 设置页
   *    「功能」组的 case 分支；阅读页 `aboutToAppear` 进场读一次（默认 false）。
   */
  static readonly SET_READER_TAP_SWAP: string = 'setReaderTapSwap';

  /**
   * 智控键（侧边指纹键）上/下滑翻页；仅支持该按键的机型生效（KEYCODE_FINGERPRINT_SLIDE_*，@since 26）。
   * ⚠️ 2026-10-19：设置页的「智控键翻页」**整行已按用户要求删除**，本常量随之**无 UI 引用**；
   *    保留只为兼容 `utils/ReaderKeyTurn.ets`（底层按用户选择未删，常量名与 Preferences 键保持一致）。
   */
  static readonly SET_KEY_FP: string = 'setKeyFpTurn';

  /**
   * 阅读器信息窗（2026-10-07 新增；Preferences 同名键持久化）。
   * 开启后：全屏阅读（菜单栏隐藏）时显示 左侧系统时间 + 右侧 防窥眼睛/定时实时信息/书签
   * （玻璃层，不参与仿真翻页卷纸、不可点击——用户明确拍板），字色随正文。
   *
   * ⚠️ **默认值 = 开启**（2026-10-13 用户要求「阅读器信息窗默认打开，新用户默认关闭」）。
   *    权威默认值由 `MySetPage.ets` 的 `PreferencesUtil.getSync(SET_INFO_WIN, true)` 单点给出；
   *    阅读页 `ReaderPage3.aboutToAppear` 回读时必须用**同一个默认值**，
   *    否则「设置页显示开、阅读页却不显示」。
 *    存量用户不受影响：`getSync(key, defValue)` 只在本地**从未存过**该键时返回默认值
 *    （harmony-utils `PreferencesUtil.ets:105-108` 直接转发 `preferences.getSync`）。
 *
 * ⚠️ **跨页刷新走全工程统一总线范式**（2026-11-07 起，与 `OfflineMode`/`NightMode` 同款）：
 *    Preferences = 持久真源（唯一写点 = 设置页开关 case）；AppStorage **同名键** = 广播通道
 *    —— `EntryAbility.onWindowStageCreate` 启动时灌值一次，设置页 `@StorageLink(SET_INFO_WIN)`
 *    双写改值即广播；消费方（主题面板 `ReaderSkinPanel` 等）一律 `@StorageProp` 订阅，
 *    **禁止**再私自 `getSync` 读出第二份口径。
 */
  static readonly SET_INFO_WIN: string = 'setReaderInfoWin';

  /**
   * 阅读器信息窗的**元素子开关**（2026-10-19 新增，用户需求：
   * 「显示阅读器信息窗」变成主开关，打开后下面每行空两格列出全部元素，各自可开关）。
   *
   * 全部为**全局** Preferences 键。**默认值（2026-10-19 用户定稿）**：
   *   · 时间显示 `SET_INFO_WIN_TIME`：**三档**（0=关 / 1=`时:分` / 2=`时:分:秒`），默认 **1**（`时:分`）；
   *   · 电量 `SET_INFO_WIN_BATTERY`：**三档**（0=关 / 1=仅图标 / 2=图标+百分比），默认 **1**（仅图标）；
   *   · 书签 `SET_INFO_WIN_BOOKMARK`、防窥 `SET_INFO_WIN_ANTIPEEP`、
   *     定时 `SET_INFO_WIN_TIMER`：布尔，默认 **开**。
   * ⚠️ 默认值的**权威单点**在本文件的注释 + 两处读取点（`MySetPage.aboutToAppear` 与
   *    `ReaderPage3.aboutToAppear`）的 `getSync` 默认实参 —— 三处必须一致。
   * ⚠️ 子开关只在主开关「显示阅读器信息窗」打开时出现在设置页；
   *    主开关关掉**不清**子开关的值（用户下次打开还是原样）。
   */
  static readonly SET_INFO_WIN_TIME: string = 'setReaderInfoWinTime';
  static readonly SET_INFO_WIN_BATTERY: string = 'setReaderInfoWinBattery';
  static readonly SET_INFO_WIN_BOOKMARK: string = 'setReaderInfoWinBookmark';
  static readonly SET_INFO_WIN_ANTIPEEP: string = 'setReaderInfoWinAntiPeep';
  static readonly SET_INFO_WIN_TIMER: string = 'setReaderInfoWinTimer';
  /**
   * 信息窗「全书页码」子开关（2026-10-31，纯估算方案 A）：显示 `当前页 / 全书页数`。
   * ⚠️ 只做字数→页数估算（`fileSize/wordCount ÷ 每页字数`），**不扫全书、不做逐字排版**。
   */
  static readonly SET_INFO_WIN_PAGENO: string = 'setReaderInfoWinPageNo';

  /**
   * 信息窗位置（2026-10-31 用户拍板）：0 = 顶部（默认） / 1 = 底部。
   *
   * 与 `SET_INFO_WIN` **同级**（不是 "- " 子项）：设置页新增一行「信息窗位置」，
   * 放在主开关下面、`- 时间显示` 上面，左对齐与「阅读器信息窗」一致。
   * 阅读页进场读一次，按此摆放信息窗，并把正文显示区域整体上移/下移
   * （自绘两档改 top/bottom inset，ReaderKit 用组件 translate；页高/分页不变）。
   */
  static readonly SET_INFO_WIN_POS: string = 'setReaderInfoWinPos';
  /**
   * 阅读区上下偏移（vp，−50–50，默认 −4，用户实测完美值）——2026-10-31 用户拍板。
   *
   * 正 = 整块正文上移，负 = 下移；四档统一（ReaderKit translate，自绘 top−K/bottom+K）。
   * 信息窗间距固定 15，不再由这个滑条控制。设置页里是「滑条 + 防误触锁」。
   */
  static readonly SET_INFO_WIN_GAP: string = 'setReaderInfoWinGap';
  /** 间距滑条的防误触锁（默认锁住；开锁后才能拖动滑条） */
  static readonly SET_INFO_WIN_GAP_LOCK: string = 'setReaderInfoWinGapLock';

  /**
   * 书架顶栏「三段开关 + 三图标胶囊」是否融合成一条（2026-10-21 新增）。
   *
   * 用户原话：「两种都做，然后在设置页定时显示开关下面，增加一个
   *   三段开关+三按钮胶囊融合开关，进行切换显示效果。」
   * · 开 = 两者拼成一整条连续玻璃胶囊；
   * · 关（**默认**）= 分开两段、中间留空隙。
   * 落盘由 `ShelfPrefs.setHeaderMerged()` 负责（与书架其它偏好同一个 Preferences 文件）。
   */
  static readonly SET_HEADER_MERGED: string = 'setShelfHeaderMerged';

  /**
   * 「布局」组 → 首页三段按钮排序（2026-10-21 新增）。
   *
   * 用户原话：「这个新设置没法融入到信息里面去，那就隔开，叫做布局，
   *   我们开一个布局的新区域。」
   * 该行只是**载体**（`hideControl: true`，不画箭头/Toggle）；
   * 真正的交互是自绘的 `ChipOrderSetting` 组件，落盘走 `ShelfPrefs.setChipOrder()`。
   */
  static readonly SET_CHIP_ORDER: string = 'setShelfChipOrder';

  /**
   * 「电量显示」三档模式的**取值归一化**（2026-10-19 二次改造）。
   *
   * 历史：这个键最初是布尔（true = 显示图标+百分比 / false = 不显示），
   * 用户后来要求改成和时间一样的**三档循环**：`0 = 关闭`、`1 = 仅图标`、`2 = 图标+百分比`。
   * 老机器里存的可能是 `boolean` ⇒ 读出来必须先归一化，否则 `true` 被当数字用会出错：
   *   `true` → 2（= 原来的"图标+百分比"），`false` → 0（= 原来的"不显示"）。
   * @param raw Preferences 里读到的原始值（number 或 boolean 或其它）
   * @returns 0 / 1 / 2（**无法识别时回落 1 = 仅图标**，与用户 2026-10-19 定稿的默认值一致）
   */
  static infoBatteryMode(raw: Object): number {
    if (typeof raw === 'boolean') {
      return raw === true ? 2 : 0;
    }
    if (typeof raw === 'number') {
      const n: number = Math.round(raw);
      return n < 0 ? 0 : (n > 2 ? 2 : n);
    }
    return 1;
  }

  /**
   * 阅读页「显示系统状态栏」（2026-10-19 新增，用户需求；**全局**设置，Preferences 同名键）。
   *
   * 开启后：阅读页不再隐藏状态栏，而是**真穿透** ——
   *   ① `WindowAbility.toggleWindowSystemBar(['status'])`（names = 要**显示**的栏）；
   *   ② `setWindowSystemBarProperties({ statusBarColor: '#00000000', statusBarContentColor })`
   *      把状态栏底色设成全透明，窗口本身早就是 `setWindowLayoutFullScreen(true)`
   *      （`EntryAbility.ets:278`）⇒ 状态栏区域露出的是**我们自己的阅读背景**。
   *      依据：`@ohos.window.d.ts:442-450` 原文「Background color of the status bar. The value is
   *      a hexadecimal RGB **or ARGB** color code … The default value is **'#66000000'**」
   *      （默认值本身带 alpha ⇒ ARGB 的透明度生效）。
   * 关闭后：维持旧行为 `toggleWindowSystemBar([])` 全隐藏。
   * ⚠️ 开启时信息窗**左侧（时间 + 电量）不再显示**（用户拍板：与状态栏重复），右侧书签/定时/防窥保留。
   * 默认值 **关**（`false`），保持老用户的全屏观感；存量用户无需迁移。
   */
  static readonly SET_READER_STATUS_BAR: string = 'setReaderStatusBar';

  /**
   * 防窥第 2 层「阅读防窥」开关（2026-10-08 拆层，默认开；VIP 特权）。
   * ⚠️ 与其它 SET_* 不同：**真正落盘**到 Preferences（键见 `utils/AntiPeep.ets` 的
   * KEY_ANTI_PEEP_DLP = 'antiPeepDlpOn'），AppStorage 同名键存的是**有效值**。
   */
  static readonly SET_ANTI_PEEP_DLP: string = 'setAntiPeepDlp';

  /**
   * 防窥第 1 层「防截屏/录屏」开关（2026-10-08 拆层，默认关；VIP 特权）。
   * 落盘键见 `utils/AntiPeep.ets` 的 KEY_ANTI_PEEP_CAPTURE = 'antiPeepCaptureOn'。
   */
  static readonly SET_ANTI_PEEP_CAPTURE: string = 'setAntiPeepCapture';

  /**
   * 离线模式开关（2026-10-13 新增，默认关 = 全量模式）。
   * 开启后隐藏依赖网络的入口（Web服务/测试账号/防窥/AI听书/字体材质方案/自定义主题）。
   * ⚠️ 真正落盘到 Preferences（键见 `utils/OfflineMode.ets` 的 KEY_OFFLINE_MODE = 'offlineMode'），
   * AppStorage 同名键 `offlineModeOn` 存当前值供各页 `@StorageLink` 订阅。
   */
  static readonly SET_OFFLINE_MODE: string = 'setOfflineMode';
}
