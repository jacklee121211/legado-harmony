import { window } from '@kit.ArkUI';
import { deviceInfo } from '@kit.BasicServicesKit';
// 2026-11-29 重新引入 display：方向常量自适应换位（`applyOrientationSwap`）需要读
// `display.getDefaultDisplaySync()` 判"当前窗口是否展开大屏"。P2 批次 1 曾删掉本 import
// （当时确无 display 使用），本次是新增用途，不是复辟死代码。
import { display } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const TAG = 'WindowAbility'; // (非探针日志仍用本 TAG；方向相关探针已统一 MYPROBE)

export class WindowAbility {
  private static readonly INSTANCE: WindowAbility = new WindowAbility();
  private context: common.UIAbilityContext | null = null;
  private windowStage: window.WindowStage | null = null;
  private windowClass: window.Window | null = null;
  private windowType: window.WindowStatusType | null = null;

  private constructor() {
  }

  public static getInstance(): WindowAbility {
    return WindowAbility.INSTANCE;
  }

  initContext(context: common.UIAbilityContext) {
    this.context = context;
  }

  setWindowStage(windowStage: window.WindowStage): void {
    this.windowStage = windowStage;
  }

  getWindowStage(): window.WindowStage | null {
    return this.windowStage;
  }

  /**
   * 初始化避开区域参数。
   *
   * ⚠️ 2026-11-04（P2 批次 2）：本方法原来只写 4 个 AppStorage 避让键 ——
   *   `statusBarHeight` / `navigationAiBarHeight`（2026-11-03 已删）与
   *   `Paf.TopHeight` / `NavigationBarHeight`（本次删）。
   *   后两个键的旧注释断言「读取方在 `common/ezlt` 转场库，属外部契约」，**该断言已被证伪**：
   *   全仓 2714 个文件（含 `common/ezlt/**`、`web/`、所有 `.d.ts`）grep
   *   `Paf.TopHeight` / `NavigationBarHeight` / `Paf` / `TopHeight` / `NavigationBar`
   *   ⇒ 命中 9 处**全部是本文件的写点** + 注释/文档，**0 处读取**
   *   （ezlt 自己只用 `ezCustomTransition_*` 与 `UiMotion.LT_*` 键）。
   *   ⇒ 9 个写点全部删除。
   *
   * 方法体保留为空壳 + 日志：它是 **public 且被 `EntryAbility.initWindowProcess()` 调用**，
   * 整链删除要跨文件动启动路径；本批次只做"删死写"，壳子留待后续统一清理（已在交付报告里登记）。
   * 形参 `mainWindow` 已随之去掉（唯一用途就是取避让区给那两个死键）。
   * @returns void
   */
  async initAvoidArea(): Promise<void> {
    hilog.warn(0x0000, TAG, 'initAvoidArea start');
    hilog.warn(0x0000, TAG, 'initAvoidArea end');
  }

  initWindowSize(): void {
    window.getLastWindow(this.context, (err, windowClass) => {
      if (err.code) {
        hilog.error(0x0000, TAG, 'setWindowWidth getLastWindow failed, error is: ' + JSON.stringify(err));
        return;
      }
      let windowProperty = windowClass.getWindowProperties();
      AppStorage.setOrCreate<number>('windowWidth', windowProperty.windowRect.width);
      AppStorage.setOrCreate<number>('windowHeight', windowProperty.windowRect.height);
      this.windowClass = windowClass;
      this.onWindowSizeChange();
      // this.onWindowStatusChange();
      this.onWindowRectChange();
    });
  }

  private onWindowStatusChange(): void {
    if (!this.windowClass) {
      return;
    }
    this.windowClass.on('windowStatusChange', (type: window.WindowStatusType) => {
      this.windowType = type;
      hilog.warn(0x0000, TAG, 'onWindowStatusChange type: ', JSON.stringify(type));
      this.initAvoidArea();
      // 2026-11-04（P2 批次 2）：这里原来在 FLOATING 时把 `NavigationBarHeight` 写 0。
      //   该键全仓 0 读取，写入已删（证据见 initAvoidArea 注释）。
    })
  }

  private onWindowRectChange(): void {
    if (!this.windowClass) {
      return;
    }
    this.windowClass.on('windowRectChange', (option) => {
      if (this.windowType === window.WindowStatusType.SPLIT_SCREEN ||
        this.windowType === window.WindowStatusType.FULL_SCREEN) {
        // 重新获取导航栏高度
        this.setNavigationBar();
      }
    })
  }

  private setNavigationBar(): void {
    if (!this.windowClass) {
      return;
    }
    const nav: window.AvoidArea = this.windowClass.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    hilog.warn(0x0000, TAG, 'setNavigationBar avoidArea: ', JSON.stringify(nav));
    // 2026-11-04（P2 批次 2）：原来这里把 `nav.bottomRect.height` 写进 `NavigationBarHeight`。
    //   该键全仓 0 读取（含 `common/ezlt/**`），写入已删 —— 保留这行日志供避让区排查。
  }

  async setWindowLayoutFullScreen(isFullScreen: boolean): Promise<void> {
    if (deviceInfo.deviceType === '2in1') {
      return;
    }
    window.getLastWindow(this.context).then(async (wnd: window.Window) => {
      await wnd.setWindowLayoutFullScreen(isFullScreen);
    });
  }

  /**
   * 窗口尺寸变化监听（2026-10-23 重做：去重 + 防抖 + 安全区重算 + 监听器单例）。
   *
   * ── 旧实现的两个问题（用户反馈「竖屏偶尔整页被挤压，横屏再竖屏才好」）──────
   *   ① **监听器重复注册**：`onWindowSizeChange()` 每调一次就 `on('windowSizeChange')`
   *      一次。阅读页每次进入都会注册（`ReaderPage3.registerListener()`），
   *      退出不注销 ⇒ 监听器越积越多，一次旋转触发 N 次回调。
   *   ② **安全区不重算**：旋转后状态栏/手势条高度会变，但 `initAvoidArea()`
   *      只在启动时调过一次 ⇒ `statusBarHeight` / `Paf.TopHeight` /
   *      `NavigationBarHeight` 仍是旋转前的值 ⇒ 页面按错的避让值排版 = 「被挤压」。
   *      转一圈横屏再回来能恢复，是因为那一圈里又走了一次重新测量。
   *      ⚠️ 2026-11-04（P2 批次 2）：上面的 `statusBarHeight` / `navigationAiBarHeight` /
   *      `Paf.TopHeight` / `NavigationBarHeight` **四个键全部零读取，写入已删** ⇒
   *      "安全区不重算"这条历史问题在数据面上已无消费方（真正被读的
   *      `topRectHeight` / `bottomRectHeight` 由 `EntryAbility` 的 `avoidAreaChange` 维护）。
   *      `initAvoidArea()` 调用点保留，行为为空。
   *
   * ── 现在的做法 ────────────────────────────────────────────────────────────
   *   · 监听器**只注册一次**（`sizeListenerBound` 闸门），回调集中存在 `sizeCallbacks`；
   *   · 同尺寸重复上报**直接丢弃**（旋转过程会连报多次相同尺寸）；
   *   · 用 **150ms 防抖**合并，只在尺寸稳定后重算一次（日志实证：一次旋转会连发
   *     6+ 次 config 推送，重排整本书 ⇒ 卡顿 + 闪）；
   *   · 稳定后先 `initAvoidArea()` 刷新安全区，再递增 `windowSizeTick`
   *     （供书架等非阅读页 `@StorageLink` 它触发重建），最后才回调业务。
   */
  onWindowSizeChange(callback?: () => void): void {
    if (callback) {
      this.sizeCallbacks.push(callback);
    }
    if (!this.windowClass || this.sizeListenerBound) {
      return;
    }
    this.sizeListenerBound = true;
    try {
      this.windowClass.on('windowSizeChange', (size) => {
        hilog.warn(0x0000, TAG,
          'onWindowSizeChange windowSizeChange size is: ' + JSON.stringify(size));
        // 去重：同一尺寸重复上报（旋转过程常见）直接忽略
        if (size.width === this.lastSizeWidth && size.height === this.lastSizeHeight) {
          return;
        }
        this.lastSizeWidth = size.width;
        this.lastSizeHeight = size.height;
        AppStorage.setOrCreate<number>('windowWidth', size.width);
        AppStorage.setOrCreate<number>('windowHeight', size.height);
        // 防抖合并：一次旋转会连续触发多次，只在稳定后重算一次
        if (this.sizeChangeTimer !== -1) {
          clearTimeout(this.sizeChangeTimer);
        }
        this.sizeChangeTimer = setTimeout(() => {
          this.sizeChangeTimer = -1;
          // ★ 关键：安全区随方向变化 ⇒ 必须重算（旧实现漏了这一步）
          //   2026-11-04（P2 批次 2）：四个 AppStorage 避让键全部零读取、写入已删 ⇒
          //   这里现在只是空调用（`initAvoidArea()` 只打日志）；真正被读的
          //   `topRectHeight` / `bottomRectHeight` 由 `EntryAbility` 的 `avoidAreaChange` 维护。
          this.initAvoidArea();
          // 通知全 App「尺寸已稳定」（非阅读页可 @StorageLink 它触发重建）
          const tick = (AppStorage.get<number>('windowSizeTick') ?? 0) as number;
          AppStorage.setOrCreate<number>('windowSizeTick', tick + 1);
          for (const cb of this.sizeCallbacks) {
            try {
              cb();
            } catch (e) {
              hilog.error(0x0000, TAG,
                'onWindowSizeChange callback failed: ' + JSON.stringify(e));
            }
          }
        }, 150);
      });
    } catch (exception) {
      hilog.error(0x0000, TAG,
        'onWindowSizeChange failed, error is ' + JSON.stringify(exception));
    }
  }

  /**
   * **移除**一个尺寸变化回调（2026-10-24 新增，配对 `onWindowSizeChange`）。
   *
   * ── 为什么必须补这个方法（真机日志实证）──────────────────────────────────
   *   旧实现只有 `push`，**从不移除** ⇒ 每进一次阅读页就多一个回调，且退出后仍在跑。
   *   真机日志（`docs/日志.md`）铁证：
   *     `15:32:10.078 setOrientationDirect ok, orientation=5`   ← 已退出阅读页、恢复自动旋转
   *     `15:32:11.682 onWindowSizeChange size {2800,1840}`      ← 书架页旋转
   *     `15:32:12.907 syncReaderViewSize: 2800x1840`            ← **阅读页的陈旧回调仍在执行**
   *   后果：
   *     · 对着**已销毁**的组件实例改 `readerSetting`、调 `setPageConfig`（controller 已 release）；
   *     · 一次旋转触发 N 个陈旧回调（N = 本次进程内已进过阅读页的次数），互相覆盖排版参数
   *       ⇒ 画面挤压 / 留白 / 行距异常，且**越用越明显**（正好对上"有时候好有时候坏"）。
   *
   * @param callback 注册时传入的**同一个函数引用**（因此调用方必须先把它存成字段）
   */
  offWindowSizeChange(callback: () => void): void {
    const idx: number = this.sizeCallbacks.indexOf(callback);
    if (idx >= 0) {
      this.sizeCallbacks.splice(idx, 1);
      hilog.warn(0x0000, TAG,
        'offWindowSizeChange: removed, remain=' + this.sizeCallbacks.length);
    }
  }

  /**
   * ── 方向常量自适应换位（2026-11-29 三折叠真机实测取证）────────────────────────
   *
   * 现象（xt.log 10:18:42/45/46 三次点击完全同模式，MYPROBE + WMSRotation 双侧原文）：
   *   · 发 `UNSPECIFIED(0)` → 系统跟随桌面 → **横屏成功**（`notifyRotation: 0, (3184,2232)`）；
   *   · 紧接着发 `LANDSCAPE(2)` → 系统却转成**竖屏**（`notifyRotation: 270, (2232,3184)`）；
   *   · 发 `PORTRAIT(1)`（启动策略）→ 屏幕停在横屏 rotation 0，无竖屏效果。
   * ⇒ 这批三折叠的 WMS 把方向常量映射**与 SDK 相反**（SDK `@ohos.window.d.ets`：
   *   PORTRAIT=1 / LANDSCAPE=2；真机实测 1→横屏结果、2→竖屏结果；面板原生竖屏 +
   *   G 态桌面横屏 + `DefaultDeviceRotationOffset: 270`，DMS dump 原文）。
   *   用户看到的"横竖屏按钮有动画但被打断"= 我们自己的 LANDSCAPE 常量把
   *   UNSPECIFIED 刚转成功的横屏又掰了回去 —— 不是系统不让转，是自己转回去的。
   *
   * 机制：`rotateReaderTo` 轮询确认后发现"终态与意图相反"⇒ `markOrientationSwapped()`
   *   置位 → 本后此后所有方向请求在**展开大屏**上自动把 PORTRAIT/LANDSCAPE 换位。
   * 普通设备（PuraX Max 等）首轮即成功、永不置位 ⇒ 行为与旧版完全一致（零回归面）。
   * 换位只在"当前窗口是展开大屏（短边 ≥600vp）"时生效：手机/外屏窄窗保持原生语义。
   */
  private static orientationSwapForWide: boolean = false;

  /** 当前窗口是否"展开大屏"（短边 ≥600vp，与 `FoldForm.WIDE_WINDOW_VP` 同一门槛） */
  private static currentWindowIsWide(): boolean {
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      if (d.width <= 0 || d.height <= 0) {
        return false;
      }
      const den: number = d.scaledDensity > 0 ? d.scaledDensity : 1;
      const wvp: number = d.width / den;
      const hvp: number = d.height / den;
      const shortSide: number = wvp > hvp ? hvp : wvp;
      return shortSide >= 600;
    } catch (e) {
      return false;
    }
  }

  /** 旋转验证发现"终态与意图相反"时置位（`ReaderPage3.waitForOrientationFlip` 调用） */
  static markOrientationSwapped(): void {
    if (!WindowAbility.orientationSwapForWide) {
      WindowAbility.orientationSwapForWide = true;
      hilog.warn(0x0000, 'MYPROBE', 'orientation mapping marked SWAPPED (wide window)');
    }
  }

  static isOrientationSwapped(): boolean {
    return WindowAbility.orientationSwapForWide;
  }

  /**
   * 解除本应用的方向锁，交还系统策略（2026-11-29 新增）。
   *
   * 用途：折回标准形态（foldFormMode → SINGLE）时全局调用 —— 展开态阅读器可能
   * 留着横屏锁（跟着软件状态走，见 `ReaderPage3.aboutToDisappear` 注释），折叠后
   * 这把锁在 F 态上是**普通映射**（2=横屏，与 G 态展开态的反向映射相反，
   * 四/五轮真机日志交叉实证）⇒ 残留的 2 会让标准形态停在横条窗。
   * `UNSPECIFIED` = 跟随系统（不经过任何常量映射）⇒ F 态系统折叠策略把窗口
   * 收回竖屏，对所有设备族都安全。展开（SINGLE→1/2）不干预。
   */
  releaseOrientationToSystem(): void {
    this.setOrientationDirect(window.Orientation.UNSPECIFIED);
  }

  // ── 全局方向切换（2026-11-29 用户问题B：展开形态书架页需要横竖屏开关）──────────
  // 与 `ReaderPage3.rotateReaderTo` 同一验证语义（UNSPECIFIED 解锁 → 锁目标 →
  // 轮询真实窗口 → 终态复核 600ms → 错向换位重试一次），但**不带阅读页的排版
  // 重建回调** —— 书架/设置页布局自动跟随断点与 windowSizeTick，无需回调。
  // 两条通路职责不同（阅读页=窗口+ReaderKit surface 重建；本方法=纯窗口翻转），
  // 刻意不合并：阅读页那套与 rotatePollTimer/排版同步深度耦合，抽公共基类
  // 的回归风险大于重复成本（见 docs §12.25）。
  /** 全局切换进行中（一次只允许一路，防连点打架） */
  private static orientBusy: boolean = false;
  private static orientPollTimer: number = -1;
  private static orientPollAttempt: number = 0;
  private static orientSettleTimer: number = -1;
  private static orientOnSettled: ((matched: boolean) => void) | null = null;

  /**
   * 全局横竖屏切换（书架等非阅读页用）。
   * @param targetLandscape 目标方向；@param onSettled 可选收尾回调（matched=终态与意图一致）
   */
  static ensureOrientation(targetLandscape: boolean, onSettled?: (matched: boolean) => void): void {
    if (WindowAbility.orientBusy) {
      hilog.warn(0x0000, 'MYPROBE', 'ensureOrientation ignored (busy)');
      return;
    }
    WindowAbility.orientBusy = true;
    WindowAbility.orientOnSettled = onSettled !== undefined ? onSettled : null;
    WindowAbility.orientPollAttempt = 0;
    WindowAbility.orientAttempt(targetLandscape, false);
  }

  private static orientAttempt(targetLandscape: boolean, isRetry: boolean): void {
    hilog.warn(0x0000, 'MYPROBE',
      'ensureOrientation target=%{public}s retry=%{public}s', String(targetLandscape), String(isRetry));
    const lockStep: Promise<void> = WindowAbility.getInstance().setOrientationDirect(
      targetLandscape ? window.Orientation.LANDSCAPE : window.Orientation.PORTRAIT);
    const chain: Promise<void> = WindowAbility.getInstance()
      .setOrientationDirect(window.Orientation.UNSPECIFIED)
      .then((): Promise<void> => lockStep);
    chain.then((): void => {
      WindowAbility.orientPoll(targetLandscape, isRetry);
    }).catch((e: Error): void => {
      hilog.warn(0x0000, 'MYPROBE', 'ensureOrientation failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      WindowAbility.orientFinish(false);
    });
  }

  private static orientNowLandscape(): boolean {
    const w: number = (AppStorage.get<number>('windowWidth') ?? 0) as number;
    const h: number = (AppStorage.get<number>('windowHeight') ?? 0) as number;
    return (w > 0 && h > 0) ? (w > h) : false;
  }

  private static orientPoll(targetLandscape: boolean, isRetry: boolean): void {
    const now: boolean = WindowAbility.orientNowLandscape();
    if (now === targetLandscape || WindowAbility.orientPollAttempt >= 12) {
      const mismatched: boolean = now !== targetLandscape;
      if (mismatched) {
        hilog.warn(0x0000, 'MYPROBE',
          'ensureOrientation flip MISMATCH: target=%{public}s now=%{public}s retry=%{public}s',
          String(targetLandscape), String(now), String(isRetry));
      }
      if (!isRetry) {
        if (WindowAbility.orientSettleTimer !== -1) {
          clearTimeout(WindowAbility.orientSettleTimer);
        }
        WindowAbility.orientSettleTimer = setTimeout((): void => {
          WindowAbility.orientSettleTimer = -1;
          const stable: boolean = WindowAbility.orientNowLandscape();
          if (stable !== targetLandscape) {
            hilog.warn(0x0000, 'MYPROBE',
              'ensureOrientation settle MISMATCH -> swap + retry (target=%{public}s stable=%{public}s)',
              String(targetLandscape), String(stable));
            WindowAbility.markOrientationSwapped();
            WindowAbility.orientPollAttempt = 0;
            WindowAbility.orientAttempt(targetLandscape, true);
            return;
          }
          WindowAbility.orientFinish(true);
        }, 600);
      } else {
        WindowAbility.orientFinish(!mismatched);
      }
      return;
    }
    WindowAbility.orientPollAttempt++;
    WindowAbility.orientPollTimer = setTimeout((): void => {
      WindowAbility.orientPollTimer = -1;
      WindowAbility.orientPoll(targetLandscape, isRetry);
    }, 100);
  }

  private static orientFinish(matched: boolean): void {
    WindowAbility.orientBusy = false;
    WindowAbility.orientPollAttempt = 0;
    const cb: ((matched: boolean) => void) | null = WindowAbility.orientOnSettled;
    WindowAbility.orientOnSettled = null;
    if (cb !== null) {
      cb(matched);
    }
  }

  /**
   * 直接设置窗口方向（2026-10-23 新增：阅读页内锁定方向 / 手动横竖屏切换用）。
   *
   * 与上面 `setOrientation(windowStage, …)` 的区别：阅读页（NavDestination）里拿不到
   * `windowStage`，所以这里内部走 `getLastWindow()` 自己取。
   *
   * 用途：平板 / 2in1 进入阅读页时**锁住当前方向**（禁止自动旋转），
   * 再由顶栏的横竖屏按钮手动切换 —— 因为 ReaderKit 的原生 surface 在自动旋转后
   * **不会重新分配**（真机实证：旋转后内容仍按竖屏 1840px 宽渲染，塞进 2800px 窗口
   * ⇒ 左侧占 65.7%、右侧空白、行距异常）。锁定 + 手动切换才能让重建时机可控。
   *
   * ── 2026-10-24 改为**返回 Promise**────────────────────────────────────────
   * 旧实现 `void`，调用方发完就靠 `setTimeout(420ms)` 猜"应该转完了吧"。
   * 一旦系统侧因为窗口模式/受限旋转等原因**没有真的转**，调用方毫无感知，
   * 于是出现"按钮状态已翻转、画面没动"，再点一下又翻回去 —— 用户看到的就是
   * 「横竖屏切换异常」。现在把 `setPreferredOrientation` 的完成信号交回调用方，
   * 由调用方**再按真实窗口尺寸确认翻转已发生**后才同步尺寸（见
   * `ReaderPage3.toggleReaderOrientation()` / `waitForOrientationFlip()`）。
   *
   * @returns `setPreferredOrientation` resolve/reject 后 resolve 的 Promise（**不抛出**，
   *          失败已在内部记日志；调用方需自行校验窗口尺寸是否真的变了）
   */
  setOrientationDirect(orientation: window.Orientation): Promise<void> {
    let req: window.Orientation = orientation;
    if (req === window.Orientation.PORTRAIT || req === window.Orientation.LANDSCAPE) {
      const wide: boolean = WindowAbility.currentWindowIsWide();
      if (wide && WindowAbility.orientationSwapForWide) {
        req = req === window.Orientation.PORTRAIT
          ? window.Orientation.LANDSCAPE
          : window.Orientation.PORTRAIT;
      }
      // ★ 探针：换位判定全量记录（req=最终发给系统的值；意图在调用方探针里）
      hilog.warn(0x0000, 'MYPROBE',
        'setOrientationDirect req=%{public}d swapped=%{public}s wide=%{public}s',
        req as number, String(req !== orientation), String(wide));
    }
    return window.getLastWindow(this.context).then((win: window.Window): Promise<void> => {
      return win.setPreferredOrientation(req).then((): void => {
        hilog.warn(0x0000, 'MYPROBE', 'setOrientationDirect ok, orientation=' + req);
      }).catch((err: Error): void => {
        hilog.error(0x0000, 'MYPROBE', 'setOrientationDirect failed: ' + JSON.stringify(err));
      });
    }).catch((err: Error): void => {
      hilog.error(0x0000, 'MYPROBE', 'setOrientationDirect getLastWindow failed: ' + JSON.stringify(err));
    });
  }

  setOrientation(windowStage: window.WindowStage, orientation: window.Orientation): void {
    windowStage.getMainWindow().then((win) => {
      win.setPreferredOrientation(orientation).then((data) => {
        hilog.warn(0x0000, TAG, 'setOrientation succeeded, error is: ' + JSON.stringify(data));
      }).catch((err: Error) => {
        hilog.error(0x0000, TAG, 'setOrientation setPreferredOrientation failed. error is: ' + JSON.stringify(err));
      });
    }).catch((err: Error) => {
      hilog.error(0x0000, TAG, 'setOrientation getMainWindow failed, error is ' + JSON.stringify(err));
    });
  }

  // ── 阅读页沉浸期：冻结/恢复**上下**避让值（2026-09-22）────────────────────────
  //
  // ── 现象 ──────────────────────────────────────────────────────────────────
  // 用户报告（先后两次）：
  //   ① 「进入和退出，主页明显有个上下跳的感觉很割裂」→ 已修（顶部）
  //   ② 「之前出现状态栏消失，进入退出有状态栏会跳，现在好了，
  //       但是**底下的书架和我的图标还是会跳**」→ 本次修（底部）
  //
  // ── 根因 ──────────────────────────────────────────────────────────────────
  // 阅读页要全屏，所以会隐藏系统栏（`ReaderPage3` 里 `toggleWindowSystemBar([])`）。
  // 系统栏一隐藏，`EntryAbility` 注册的 `avoidAreaChange` 监听就会把：
  //   · `TYPE_SYSTEM` 的 `topRect.height`（实测 **38.81vp**）写成 `topRectHeight = 0`
  //   · `TYPE_NAVIGATION_INDICATOR` 的 `bottomRect.height`（实测 **27.85vp**）
  //     写成 `bottomRectHeight = 0`
  // 退出恢复系统栏时又写回原值。
  //
  // 而主页**上下两处**都用它们做避让：
  //   · 顶部：`ComponetModifier.ColumnModifier:12`、`IndexShelf:165`、`Header:104`…
  //   · 底部：`Index.ets:280` 的 `.barFloatingStyle(tabsFloatingStyle(bottomRectHeight + 8))`
  //           （悬浮页签条离底距离）与 `:281` 的 `.padding({bottom: …})`
  // ⇒ 两个值一起跳，所以"状态栏那块"和"底部书架/我的图标"会分别跳。
  //   上次只冻结了顶部，底部就还在跳。
  //
  // ── 为什么"冻结"就能解决 ──────────────────────────────────────────────────
  // 阅读页是盖在主页之上的 `NavDestination`，**沉浸期内主页根本不可见** ——
  // 它怎么重排用户都看不见。所以只要让这两个值在这段时间**保持不变**，
  // 跳动的源头就消失了，而且不牺牲任何东西。
  //
  // ── 为什么"存旧值再还回去"，而不是"退出时重算" ─────────────────────────────
  // `EntryAbility.toVp()` 走的是 `px2vp`（该文件 `AVOID_AREA_USE_UICONTEXT = false`）。
  // 若在这里另写一套 px→vp 换算，**必然引入细微偏差**（而且换算方式会随那个开关变）。
  // 存下进入前的值原样还回去，**零误差、零耦合**。
  // 另外：只恢复系统栏、指望异步的 `avoidAreaChange` 来纠正，会有窗口期
  // ⇒ 用户会看到"先跳一下再归位"。
  private topRectFrozen: boolean = false;
  private savedTopRectHeight: number = 0;
  private savedBottomRectHeight: number = 0;
  /** 尺寸变化回调集合（2026-10-23：监听器单例化，避免每进一次阅读页就多注册一个） */
  private sizeCallbacks: Array<() => void> = [];
  /** 'windowSizeChange' 是否已注册（只允许注册一次） */
  private sizeListenerBound: boolean = false;
  /** 上一次生效的窗口尺寸（去重用，单位 px） */
  private lastSizeWidth: number = 0;
  private lastSizeHeight: number = 0;
  /** 尺寸变化防抖计时器 id（-1 = 空闲） */
  private sizeChangeTimer: number = -1;

  /** 进入沉浸（阅读页打开）：冻结上下避让值，让隐藏系统栏不再引起主页重排 */
  freezeTopRect(): void {
    if (this.topRectFrozen) {
      return;
    }
    this.savedTopRectHeight = (AppStorage.get<number>('topRectHeight') ?? 0) as number;
    this.savedBottomRectHeight = (AppStorage.get<number>('bottomRectHeight') ?? 0) as number;
    this.topRectFrozen = true;
    hilog.warn(0x0000, TAG, 'freezeTopRect: saved top=' + this.savedTopRectHeight
      + ' bottom=' + this.savedBottomRectHeight);
  }

  /** 退出沉浸（阅读页关闭）：把冻结前的上下避让值原样还回去 */
  restoreTopRect(): void {
    if (!this.topRectFrozen) {
      return;
    }
    this.topRectFrozen = false;
    AppStorage.setOrCreate<number>('topRectHeight', this.savedTopRectHeight);
    AppStorage.setOrCreate<number>('bottomRectHeight', this.savedBottomRectHeight);
    hilog.warn(0x0000, TAG, 'restoreTopRect: top=' + this.savedTopRectHeight
      + ' bottom=' + this.savedBottomRectHeight);
  }

  /**
   * 供 `avoidAreaChange` 监听询问：当前是否处于沉浸期。
   * 为 `true` 时监听应**跳过**对 `topRectHeight` / `bottomRectHeight` 的更新
   * （否则会打破冻结）。
   */
  isTopRectFrozen(): boolean {
    return this.topRectFrozen;
  }

  /**
   * 将系统栏设置为可见。
   *
   * @param { Array<'status' | 'navigation'> } names - 系统栏的设置
   * @param context - 当前应用程序上下文
   */
  toggleWindowSystemBar(names: Array<'status' | 'navigation'>, windowContext: Context | undefined): void {
    window.getLastWindow(windowContext, (err, data) => {
      try {
        if (err.code) {
          return;
        }
        let windowClass = data;
        if (names.length === 0) {
          // 2026-11-04（P2 批次 2）：原来这里写 `Grid.tabPro.enableAvoidAreaListener = false/true`
          //   两个写点（见下方 names.length > 0 分支）。该键是 `Grid.tabPro` 组件库时代的遗留，
          //   全仓 0 读取（含 `common/ezlt/**`、`web/`、所有 `.d.ts`）⇒ 两个写点已删。
          hilog.warn(0x0000, TAG, 'toggleWindowSystemBar: system bars hidden');
        }
        windowClass.setWindowSystemBarEnable(names).then(() => {
          hilog.warn(0x0000, TAG, 'toggleWindowSystemBar setWindowSystemBarEnable succeeded');
        }, (error: Error) => {
          if (error) {
            hilog.error(0x0000, TAG,
              'toggleWindowSystemBar setWindowSystemBarEnable failed, error is:' + JSON.stringify(error));
          }
        })
        if (names.length > 0) {
          hilog.warn(0x0000, TAG, 'toggleWindowSystemBar: system bars shown');
        }
        hilog.warn(0x0000, TAG, 'toggleWindowSystemBar Succeeded in setting the system bar to be invisible.');
      } catch (exception) {
        hilog.error(0x0000, TAG,
          'toggleWindowSystemBar Failed to set the system bar to be invisible. Cause:' + JSON.stringify(exception));
      }
    });
  }

  /**
   * 状态栏图标颜色随夜间体系联动（2026-09-23 亮暗色重构新增）。
   *
   * 此前全工程只有 `EntryAbility.initWindowProcess` 在冷启动设过一次
   * `statusBarContentColor`，之后从不更新 —— 夜间切换后状态栏图标颜色与页面脱节。
   * 现在由 `NightMode.sync()` 在「有效深浅」变化时调用。
   *
   * @param dark true = 深色界面（图标用白）；false = 浅色界面（图标用黑）
   */
  setStatusBarContentColor(dark: boolean): void {
    if (!this.windowClass) {
      return;
    }
    this.windowClass.setWindowSystemBarProperties({
      statusBarContentColor: dark ? '#FFFFFF' : '#000000'
    }).then(() => {
      hilog.warn(0x0000, TAG, 'setStatusBarContentColor(%{public}s) succeeded', String(dark));
    }, (error: Error) => {
      hilog.error(0x0000, TAG, 'setStatusBarContentColor failed: ' + JSON.stringify(error));
    });
  }

  /**
   * 阅读页「显示系统状态栏」= **真穿透**（2026-10-19 新增，用户需求）。
   *
   * 做法：状态栏底色设为**全透明** `#00000000`，只改图标/文字颜色。
   * 为什么这样就能"背景融合"：窗口在 `EntryAbility.ets:278` 就设置了
   * `setWindowLayoutFullScreen(true)`（布局延伸到系统栏区域），阅读页根容器本身铺满
   * 整屏并自带阅读背景/材质 ⇒ 状态栏区域露出的就是**阅读页自己的背景**。
   *
   * 依据（SDK 原文，`@ohos.window.d.ts`）：
   *   · `:442-450` `statusBarColor?: string` ——「The value is a hexadecimal RGB **or ARGB**
   *     color code … The default value is **'#66000000'**」⇒ 支持带 alpha 的 ARGB，
   *     默认值本身就带 alpha，说明透明度会生效。
   *   · `:469` `statusBarContentColor?: string` ——「Color of the text on the status bar.
   *     After this property is set, the setting of **isStatusBarLightIcon** is invalid.」
   *     ⇒ 只传 content color 即可，不必再传 lightIcon。
   *
   * @param dark true = 深色阅读背景（状态栏图标用白）；false = 浅色（图标用黑）
   */
  setStatusBarTransparent(dark: boolean): void {
    if (!this.windowClass) {
      return;
    }
    try {
      this.windowClass.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: dark ? '#FFFFFF' : '#000000'
      }).then(() => {
        hilog.warn(0x0000, TAG, 'setStatusBarTransparent(%{public}s) succeeded', String(dark));
      }, (error: Error) => {
        hilog.error(0x0000, TAG, 'setStatusBarTransparent failed: ' + JSON.stringify(error));
      });
    } catch (exception) {
      hilog.error(0x0000, TAG, 'setStatusBarTransparent threw: ' + JSON.stringify(exception));
    }
  }

  /**
   * 退出阅读页时把状态栏底色**还原成全透明**（2026-10-20 用户拍板 A 方案）。
   *
   * ── 改版背景（2026-10-20 真机反馈）─────────────────────────────────────────
   * 用户原话：「进入阅读器后返回书架，整个软件顶部，系统状态栏都有个灰色遮罩」。
   * 日志与代码对得上（真机 `docs/日志.md` 16:42:28）：
   * ```
   * 16:42:27.309  setStatusBarTransparent(false) succeeded      ← 进阅读器设透明
   * 16:42:28.234  restoreStatusBarBackground succeeded          ← 退出还原
   * ```
   * 而旧实现在这里写的是 `statusBarColor: '#66000000'` ——
   * alpha `0x66` = **40% 不透明的纯黑**，铺满整个状态栏底色；书架是浅色底，
   * 所以看上去就是"顶部一条灰遮罩"。
   * ⇒ 这里改成 `'#00000000'`（全透明），让页面自己的背景透上来，顶部绝对干净。
   *
   * ⚠️ 为什么不是"啥都不设"：本 App 启动时 `EntryAbility` 就是
   * `setWindowLayoutFullScreen(true)`（窗口铺满、内容延伸到状态栏区域），
   * 状态栏必须有底色来源，不设就会退回系统默认的半透明黑（即刚修掉的灰遮罩）。
   */
  restoreStatusBarBackground(): void {
    if (!this.windowClass) {
      return;
    }
    try {
      this.windowClass.setWindowSystemBarProperties({
        statusBarColor: '#00000000'
      }).then(() => {
        hilog.warn(0x0000, TAG, 'restoreStatusBarBackground(transparent) succeeded');
      }, (error: Error) => {
        hilog.error(0x0000, TAG, 'restoreStatusBarBackground failed: ' + JSON.stringify(error));
      });
    } catch (exception) {
      hilog.error(0x0000, TAG, 'restoreStatusBarBackground threw: ' + JSON.stringify(exception));
    }
  }
}