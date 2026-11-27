import { WindowUtils } from './utils/WindowUtils'
import { window } from '@kit.ArkUI'
import { AnimateCallback, CustomTransition} from './utils/CustomNavigationUtils';
import { ezCustomTransitionConstants, LongTakeTransitionType } from './Constants/ezCustomTransitionConstants';
import { ComponentAttrUtils } from './utils/ComponentAttrUtils';
import { LongTakeTransitionParam } from './utils/LongTakeTransitionParam';
import { CustomTransitionOptions, LongTakeTransitionOptions } from './utils/Options';
import { SnapShotImage } from './utils/SnapShotImage';
import { hilog } from '@kit.PerformanceAnalysisKit';
import UiMotion from '../utils/UiMotion';

const TAG: string = 'ezCustomTransition';

export class ezCustomTransition {
  private static animationCountMap: Map<string, number> = new Map();

  /**
   * 一镜到底的**设备/形态级开关**。
   *
   * ⚠️ 判定的唯一来源 = `UiMotion.longTakeAllowed()`（2026-11-28 起委托）。
   *   历史教训：本方法与 UiMotion 曾经"两套并存的判断"且不等价
   *   （平板竖屏一个放行一个拦），是用户点名的"乱七八糟的罗乱"——
   *   现在判定只写在 UiMotion 一处，本方法只保留日志与语义命名。
   *   口径演进与最终规则（SINGLE 档 + 窄竖窗保留、大屏/横屏取消）
   *   见 `UiMotion.longTakeAllowed()` 头注释。
   *
   * ── 影响面（返回 `false` 时，以下全部自动回落到系统原生方案）──────────────
   *   · `generateLongTakeParam*()` 返回 `undefined`；
   *   · **连封面快照都不截**（截图的 `getSync()` 在闸门之后才执行）；
   *   · `AppRouter` 的 `longTakeTransitionParam` 为空 ⇒ `Index.ets` 走 else；
   *   · `systemTransition` 回落到 `UiMotion.pageTransition(UiMotion.T_READER)`；
   *   · txt 与 **PDF** 共用本开关，不会出现"txt 走默认、PDF 还在一镜到底"的割裂。
   *
   * 回退：把本方法改成 `return true;` ⇒ 所有设备恢复一镜到底（代码路径全部保留）。
   */
  private static isLongTakeEnabledDevice(): boolean {
    const on: boolean = UiMotion.longTakeAllowed();
    if (!on) {
      hilog.info(0x00, TAG,
        'longtake disabled by policy (UiMotion.longTakeAllowed=false), fallback to system transition');
    }
    return on;
  }

  private static getTransitionKey(from: NavContentInfo, to: NavContentInfo, operation: NavigationOperation): string {
    return `${from.navDestinationId}_${to.navDestinationId}_${operation}`;
  }

  public static init(windowStage: window.WindowStage) {
    WindowUtils.init(windowStage);
  }

  public static onConfigurationChanged(): void {
    AppStorage.setOrCreate(ezCustomTransitionConstants.CONFIGURATION_UPDATE, Date.now());
  }

  public static generateLongTakeParam(uiContext: UIContext, cardId: string, cornerRadius: number,
    options?: LongTakeTransitionOptions): LongTakeTransitionParam | undefined {
    // 仅手机启用一镜到底；tablet / 2in1 直接不生成参数（见 `isLongTakeEnabledDevice()` 注释）
    // ⚠️ 必须放在**截图之前**：这里返回后不再执行 `getComponentSnapshot().getSync()`，
    //    平板/2in1 因此连一次封面快照都不会拍（省掉无用的整卡截图开销）。
    if (!ezCustomTransition.isLongTakeEnabledDevice()) {
      return undefined;
    }
    if (!uiContext || !cardId) {
      hilog.error(0x00, TAG, 'generateLongTakeParam error, cardId is invalid');
      return undefined;
    }

    try {
      let pixelMap = uiContext.getComponentSnapshot().getSync(cardId);
      hilog.info(0x00, TAG, `get ${cardId} snapshot sync success!`);
      SnapShotImage.pixelMap = pixelMap;
    } catch (e) {
      hilog.error(0x00, TAG, `getSync ${cardId} failed, code is ${e.code}, message is ${e.message}`);
      return undefined;
    }

    let cardRectInfo = ComponentAttrUtils.getRectInfoById(uiContext, cardId, cornerRadius);
    if (!cardRectInfo) {
      return undefined;
    }
    hilog.info(0x00, TAG, `getRectInfoById result is ${JSON.stringify(cardRectInfo)}`);
    let transitionParam: LongTakeTransitionParam = new LongTakeTransitionParam(cardRectInfo, options);
    transitionParam.componentId = cardId;
    transitionParam.transitionType = options?.type ?? LongTakeTransitionType.CardLongTake;
    return transitionParam;
  }

  public static generateLongTakeParamByRegion(uiContext: UIContext, longTakeCardId: string, snapshotComponentId: string,
    cornerRadius: number, options?: LongTakeTransitionOptions): LongTakeTransitionParam | undefined {
    // 同 `generateLongTakeParam`：非手机设备在**任何参数校验/截图之前**就退出，
    // 保证"结构隔离"对所有入口一致（见 `isLongTakeEnabledDevice()` 注释）。
    if (!ezCustomTransition.isLongTakeEnabledDevice()) {
      return undefined;
    }
    if (!uiContext || !longTakeCardId) {
      hilog.error(0x00, TAG, 'generateLongTakeParam error, input param is invalid');
      return undefined;
    }

    if (!snapshotComponentId) {
      hilog.error(0x00, TAG, 'generateLongTakeParam error, snapshotComponentId is undefined');
      return ezCustomTransition.generateLongTakeParam(uiContext, longTakeCardId, cornerRadius, options);
    }

    let snapshotRectInfo = ComponentAttrUtils.getRectInfoById(uiContext, snapshotComponentId, 0);
    hilog.info(0x00, TAG, `snapshotRectInfo is ${JSON.stringify(snapshotRectInfo)}`);
    if (!snapshotRectInfo) {
      return ezCustomTransition.generateLongTakeParam(uiContext, longTakeCardId, cornerRadius, options);
    }
    let cardRectInfo = ComponentAttrUtils.getRectInfoById(uiContext, longTakeCardId, cornerRadius);
    hilog.info(0x00, TAG, `cardRectInfo is ${JSON.stringify(cardRectInfo)}`);
    if (!cardRectInfo) {
      return undefined;
    }

    try {
      let snapTop = Math.max(cardRectInfo.top - snapshotRectInfo.top, 0);
      let snapLeft = Math.max(cardRectInfo.left - snapshotRectInfo.left, 0);
      let snapRight = Math.min(cardRectInfo.left - snapshotRectInfo.left + cardRectInfo.width, snapshotRectInfo.width);
      let snapBottom = Math.min(cardRectInfo.top - snapshotRectInfo.top + cardRectInfo.height, snapshotRectInfo.height);
      let pixelMap = uiContext.getComponentSnapshot().getSync(snapshotComponentId, { region: {
        top: snapTop,
        left: snapLeft,
        right: snapRight,
        bottom: snapBottom,
      } });
      cardRectInfo.left = snapLeft + snapshotRectInfo.left;
      cardRectInfo.top = snapTop + snapshotRectInfo.top ;
      cardRectInfo.width = snapRight - snapLeft;
      cardRectInfo.height = snapBottom - snapTop;
      hilog.info(0x00, TAG, `get ${snapshotComponentId} snapshot sync success!`);
      SnapShotImage.pixelMap = pixelMap;
    } catch (e) {
      hilog.error(0x00, TAG, `getSync ${snapshotComponentId} failed, code is ${e.code}, message is ${e.message}`);
      return undefined;
    }

    let transitionParam: LongTakeTransitionParam = new LongTakeTransitionParam(cardRectInfo, options);
    transitionParam.componentId = longTakeCardId;
    transitionParam.snapShotComponentId = snapshotComponentId;
    transitionParam.transitionType = options?.type ?? LongTakeTransitionType.CardLongTake;
    return transitionParam;
  }

  public static customNavContentTransition(from: NavContentInfo, to: NavContentInfo,
    operation: NavigationOperation, options?: CustomTransitionOptions): NavigationAnimatedTransition | undefined {
    if (!from || !to) {
      return undefined;
    }
    from.navDestinationId = from.navDestinationId ?? '-1';
    to.navDestinationId = to.navDestinationId ?? '-1';

    // 针对点击按钮A走自定义转场点击按钮B走默认转场的场景，需要对是否注册了animation进行判断，来决定是否走自定义转场
    let fromParam: AnimateCallback = CustomTransition.getInstance().getAnimateParam(from.navDestinationId);
    let toParam: AnimateCallback = CustomTransition.getInstance().getAnimateParam(to.navDestinationId);

    CustomTransition.getInstance().operation = operation;
    if (CustomTransition.getInstance().interactive) {
      let customAnimation: NavigationAnimatedTransition = {
        onTransitionEnd: (isSuccess: boolean) => {
          options?.onTransitionEnd?.();
          CustomTransition.getInstance().proxy = undefined;
        },
        transition: (transitionProxy: NavigationTransitionProxy) => {
          options?.onTransitionStart?.();
          CustomTransition.getInstance().proxy = transitionProxy;
          let targetIndex: string | undefined = operation == NavigationOperation.PUSH ?
            (to.navDestinationId) : (from.navDestinationId);
          if (targetIndex) {
            CustomTransition.getInstance().fireInteractiveAnimation(targetIndex, operation);
          }
        },
        isInteractive: CustomTransition.getInstance().interactive
      }
      return customAnimation;
    }

    if (operation === NavigationOperation.PUSH && !toParam.animation) {
      return undefined;
    } else if (operation === NavigationOperation.POP && !fromParam.animation) {
      return undefined;
    }
    let transitionKey: string = ezCustomTransition.getTransitionKey(from, to, operation);
    let animationCount: number = (ezCustomTransition.animationCountMap.get(transitionKey) ?? 0) + 1;
    ezCustomTransition.animationCountMap.set(transitionKey, animationCount);
    let currCount: number = animationCount;
    let customAnimation: NavigationAnimatedTransition = {
      onTransitionEnd: (isSuccess: boolean) => {
        if (currCount === ezCustomTransition.animationCountMap.get(transitionKey)) {
          ezCustomTransition.animationCountMap.delete(transitionKey);
          options?.onTransitionEnd?.();
          hilog.info(0x00, TAG, `current custom transition result is ${isSuccess}`);
        }
      },
      timeout: 1000,
      transition: (transitionProxy: NavigationTransitionProxy) => {
        options?.onTransitionStart?.();
        hilog.info(0x00, TAG, 'trigger custom transition callback');
        if (fromParam.animation) {
          fromParam.animation(operation == NavigationOperation.PUSH, true, transitionProxy);
        }
        if (toParam.animation) {
          toParam.animation(operation == NavigationOperation.PUSH, false, transitionProxy);
        }
      }
    };
    return customAnimation;
  }
}