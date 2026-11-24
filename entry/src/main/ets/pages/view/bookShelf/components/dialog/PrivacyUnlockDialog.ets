/**
 * 隐私模式解锁层（2026-11-09 P2；2026-11-10 重写）。
 *
 * ── 重写原因（真机反馈 + 代码核对）──────────────────────────────────────────
 * 原实现用**一个** TextInput 的 `onChange` 区分"第一遍/第二遍"：第一次输入事件就把
 * `firstInput` 置成当时的值并清空 `pinInput`，之后所有输入都进 `pinInput`
 * ⇒ 确认时 a 永远是第一个字符、b 是完整第二遍，必然「至少 4 位」/「两次不一致」。
 * 手势密码则只有文本框占位「先用数字代替，绘版见 P3」——等于没有。
 *
 * ── 现在的契约 ─────────────────────────────────────────────────────────────
 * · CHOOSER    未设口令：手势 / PIN / 暂不设置；
 * · SETUP_1/2  两次独立输入（PIN 两个阶段，手势两次绘制），一致才 setLock；
 * · VERIFY     按 `PrivacyLock.lockType()` 显示手势盘或 PIN 输入；
 * · RECOVERY   找回验证码（清口令）。
 *
 * ⚠️ 本弹窗**只做认证**，不再自己 `PrivacyStore.setMode(true)`：
 *   验证通过只回调 `onVerified()`，由宿主决定「进入隐私域」还是「仅验证后恢复分组」。
 *   这是 2026-11-10 修复「恢复隐藏分组被带进隐私域」的根因。
 * ⚠️ 关闭铁律不变：本弹窗不自己 close，`onCancel/onVerified` 交宿主关。
 */
import { Haptics } from '../../../../../common/utils/Haptics';
import { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil';
import { NightMode } from '../../../../../common/utils/NightMode';
import { PrivacyLock, PrivacyLockType } from '../../../../../common/privacy/PrivacyLock';
import { PrivacyGesturePad } from './PrivacyGesturePad';

/** 弹窗内部状态 */
enum UnlockStage {
  CHOOSER = 0,
  SETUP_FIRST = 1,
  SETUP_SECOND = 2,
  VERIFY = 3,
  RECOVERY = 4
}

@CustomDialog
export struct PrivacyUnlockDialog {
  controller?: CustomDialogController
  /** 认证通过（设置完成 / 验证通过 / 找回通过）；进不进入隐私域由宿主决定 */
  onVerified: () => void = (): void => {};
  /** 用户放弃（取消/返回键/遮罩） */
  onCancel: () => void = (): void => {};
  /** 内容层材质修饰器（调用方注入，材质四件套配套） */
  surface: MaterialColumnModifier | null = null

  @State private stage: UnlockStage = UnlockStage.CHOOSER
  @State private setupType: PrivacyLockType = 'pin'
  @State private firstInput: string = ''
  @State private pinInput: string = ''
  @State private errMsg: string = ''
  @State private busy: boolean = false
  @State private recoveryInput: string = ''
  @State private showRecovery: boolean = false
  @State private padResetTick: number = 0
  private dark: boolean = NightMode.isDarkSurface()
  private readonly ACCENT: string = '#2F6BFF'

  aboutToAppear(): void {
    if (PrivacyLock.isEnabled()) {
      const t: PrivacyLockType | '' = PrivacyLock.lockType();
      this.setupType = t === 'gesture' ? 'gesture' : 'pin';
      this.stage = UnlockStage.VERIFY;
    } else {
      this.stage = UnlockStage.CHOOSER;
    }
  }

  private fg(): string {
    return this.dark ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.88)';
  }

  private sub(): string {
    return this.dark ? 'rgba(248,249,250,0.5)' : 'rgba(0,0,0,0.5)';
  }

  private cardBg(): string {
    return this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)';
  }

  private clearInputs(): void {
    this.firstInput = '';
    this.pinInput = '';
    this.errMsg = '';
    this.padResetTick++;
  }

  /** 选择器：选方式进第一次设置 */
  private choose(t: PrivacyLockType): void {
    Haptics.tap();
    this.setupType = t;
    this.clearInputs();
    this.stage = UnlockStage.SETUP_FIRST;
  }

  /** 选择器：暂不设置 = 不设口令直接通过 */
  private skipSetup(): void {
    Haptics.tap();
    this.onVerified();
  }

  /** 设置第一步完成；PIN 走按钮，手势走 onComplete */
  private finishFirst(code: string): void {
    if (this.busy) {
      return;
    }
    const v: string = code.trim();
    if (!this.codeValid(v)) {
      this.errMsg = this.setupType === 'pin' ? 'PIN 需为 4~8 位数字' : '至少连接 4 个点';
      this.padResetTick++;
      return;
    }
    this.firstInput = v;
    this.pinInput = '';
    this.errMsg = '';
    this.stage = UnlockStage.SETUP_SECOND;
    this.padResetTick++;
  }

  /** 设置第二步完成 ⇒ 一致才落盘 */
  private async finishSecond(code: string): Promise<void> {
    if (this.busy) {
      return;
    }
    const b: string = code.trim();
    if (b !== this.firstInput) {
      this.errMsg = '两次输入不一致，请重新设置';
      this.stage = UnlockStage.SETUP_FIRST;
      this.clearInputs();
      return;
    }
    this.busy = true;
    try {
      await PrivacyLock.setLock(this.setupType, b);
      this.busy = false;
      Haptics.tap();
      this.onVerified();
    } catch (e) {
      this.busy = false;
      this.errMsg = '设置失败，请重试';
      this.padResetTick++;
      console.error('PrivacyUnlockDialog setLock failed: ' + JSON.stringify(e));
    }
  }

  /** 验证（PIN / 手势共用） */
  private async finishVerify(code: string): Promise<void> {
    if (this.busy) {
      return;
    }
    const v: string = code.trim();
    if (v.length === 0) {
      return;
    }
    this.busy = true;
    let ok: boolean = false;
    try {
      ok = await PrivacyLock.verify(v);
    } catch (e) {
      console.error('PrivacyUnlockDialog verify failed: ' + JSON.stringify(e));
    }
    this.busy = false;
    if (ok) {
      Haptics.tap();
      this.onVerified();
      return;
    }
    this.errMsg = '密码不正确';
    this.pinInput = '';
    this.padResetTick++;
  }

  /** 找回：匹配 ⇒ 清口令并通过 */
  private async finishRecovery(): Promise<void> {
    if (this.busy) {
      return;
    }
    const input: string = this.recoveryInput.trim();
    if (input.length === 0) {
      return;
    }
    this.busy = true;
    let ok: boolean = false;
    try {
      ok = await PrivacyLock.verifyRecovery(input);
    } catch (e) {
      console.error('PrivacyUnlockDialog recovery failed: ' + JSON.stringify(e));
    }
    this.busy = false;
    if (ok) {
      Haptics.tap();
      this.onVerified();
      return;
    }
    this.errMsg = '验证码不正确';
    this.recoveryInput = '';
  }

  private codeValid(code: string): boolean {
    if (this.setupType === 'pin') {
      return code.length >= 4 && code.length <= 8 && /^[0-9]+$/.test(code);
    }
    return code.length >= 4 && code.length <= 9 && /^[0-8]+$/.test(code);
  }

  private stageTitle(): string {
    if (this.stage === UnlockStage.CHOOSER) {
      return '选择解锁方式';
    }
    if (this.stage === UnlockStage.VERIFY) {
      return PrivacyLock.title();
    }
    if (this.stage === UnlockStage.RECOVERY) {
      return '找回验证';
    }
    const second: boolean = this.stage === UnlockStage.SETUP_SECOND;
    if (this.setupType === 'gesture') {
      return second ? '请再次绘制手势' : '请绘制解锁手势';
    }
    return second ? '请再次输入 PIN' : '设置 PIN 密码';
  }

  private stageHint(): string {
    if (this.stage === UnlockStage.CHOOSER) {
      return '设置后，隐藏的分组与书籍只在隐私模式中可见';
    }
    if (this.stage === UnlockStage.VERIFY) {
      return this.setupType === 'gesture' ? '连接至少 4 个点' : '输入 4~8 位数字密码';
    }
    if (this.stage === UnlockStage.RECOVERY) {
      return '输入约定验证码后可清除口令并继续';
    }
    if (this.setupType === 'gesture') {
      return '至少连接 4 个点，可连接 4~9 个点';
    }
    return 'PIN 为 4~8 位数字';
  }

  @Builder
  private pinInputBox(placeholder: string, action: () => void) {
    TextInput({ placeholder: placeholder, text: this.pinInput })
      .type(InputType.Number)
      .maxLength(8)
      .width('100%')
      .height(46)
      .fontSize(16)
      .fontColor(this.fg())
      .placeholderColor(this.sub())
      .backgroundColor(this.cardBg())
      .borderRadius(10)
      .onChange((v: string) => {
        this.pinInput = v;
        // 2026-11-10：只在**有输入内容**（用户敲键）时才清错误文案。
        // 验证失败时 finishVerify 会把 pinInput 清空重置输入框 —— 若程序设值同样触发
        // onChange，刚设置的「密码不正确」会在同一帧被抹掉（真机表现：弹窗闪一下、看不到提示）。
        if (v.length > 0) {
          this.errMsg = '';
        }
      })
      .enterKeyType(EnterKeyType.Done)
      .onSubmit((): void => {
        action();
      })
  }

  @Builder
  private gesturePad() {
    Row() {
      PrivacyGesturePad({
        padSize: 260,
        accentColor: this.ACCENT,
        resetTick: this.padResetTick,
        disabled: this.busy,
        onComplete: (code: string): void => {
          if (this.stage === UnlockStage.SETUP_FIRST) {
            this.finishFirst(code);
          } else if (this.stage === UnlockStage.SETUP_SECOND) {
            this.finishSecond(code);
          } else if (this.stage === UnlockStage.VERIFY) {
            this.finishVerify(code);
          }
        },
        onShort: (): void => {
          this.errMsg = '至少连接 4 个点';
          this.padResetTick++;
        }
      })
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
  }

  @Builder
  private actionButton(text: string, action: () => void) {
    Button(text)
      .fontSize(15)
      .fontColor(Color.White)
      .width('100%')
      .height(44)
      .borderRadius(22)
      .backgroundColor(this.ACCENT)
      .enabled(!this.busy)
      .onClick(() => {
        if (this.busy) {
          return;
        }
        Haptics.tap();
        action();
      })
  }

  build() {
    Column({ space: 12 }) {
      Text(this.stageTitle())
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())
      Text(this.stageHint())
        .fontSize(12)
        .fontColor(this.sub())
        .textAlign(TextAlign.Center)

      if (this.stage === UnlockStage.CHOOSER) {
        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Text('1').fontSize(14).fontColor(this.fg()).width(20)
            Text('手势密码').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
          .width('100%')
          .padding(14)
          .borderRadius(10)
          .backgroundColor(this.cardBg())
          .onClick(() => {
            this.choose('gesture');
          })

          Row({ space: 10 }) {
            Text('2').fontSize(14).fontColor(this.fg()).width(20)
            Text('PIN 密码（4~8 位数字）').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
          .width('100%')
          .padding(14)
          .borderRadius(10)
          .backgroundColor(this.cardBg())
          .onClick(() => {
            this.choose('pin');
          })
        }
        .width('100%')

        Text('暂不设置（直接进入，之后可在密码管理中设置）')
          .fontSize(12)
          .fontColor(this.sub())
          .padding({ top: 4, bottom: 4 })
          .onClick(() => {
            this.skipSetup();
          })
      }

      if (this.stage === UnlockStage.SETUP_FIRST || this.stage === UnlockStage.SETUP_SECOND) {
        if (this.setupType === 'gesture') {
          this.gesturePad()
        } else {
          this.pinInputBox(this.stage === UnlockStage.SETUP_FIRST ? '请输入 PIN' : '请再次输入 PIN',
            (): void => {
              if (this.stage === UnlockStage.SETUP_FIRST) {
                this.finishFirst(this.pinInput);
              } else {
                this.finishSecond(this.pinInput);
              }
            })
          // ⚠️ 两个分支分开写：@Builder 的**参数是值传递**，把
          // `stage === FIRST ? '下一步' : '确认设置'` 作为参数传给同一个 actionButton 时，
          // 真机第二遍仍显示「下一步」（2026-11-10 验收实拍）。分支切换会重建 Builder 节点。
          if (this.stage === UnlockStage.SETUP_FIRST) {
            this.actionButton('下一步', (): void => {
              this.finishFirst(this.pinInput);
            })
          } else {
            this.actionButton('确认设置', (): void => {
              this.finishSecond(this.pinInput);
            })
          }
        }
      }

      if (this.stage === UnlockStage.VERIFY) {
        if (this.setupType === 'gesture') {
          this.gesturePad()
        } else {
          this.pinInputBox('请输入密码', (): void => {
            this.finishVerify(this.pinInput);
          })
          this.actionButton('解锁', (): void => {
            this.finishVerify(this.pinInput);
          })
        }
        if (!this.showRecovery) {
          Text('忘记密码？')
            .fontSize(12)
            .fontColor(this.sub())
            .padding({ top: 2, bottom: 2 })
            .onClick(() => {
              Haptics.tap();
              this.showRecovery = true;
              this.stage = UnlockStage.RECOVERY;
              this.errMsg = '';
            })
        }
      }

      if (this.stage === UnlockStage.RECOVERY) {
        TextInput({ placeholder: '请输入验证码', text: this.recoveryInput })
          .width('100%')
          .height(44)
          .fontSize(14)
          .fontColor(this.fg())
          .placeholderColor(this.sub())
          .backgroundColor(this.cardBg())
          .borderRadius(10)
          .onChange((v: string) => {
            this.recoveryInput = v;
            // 2026-11-10：同 pinInputBox —— 程序清空（finishRecovery 失败重置）不触发清错误文案
            if (v.length > 0) {
              this.errMsg = '';
            }
          })
        this.actionButton('验证并重置', (): void => {
          this.finishRecovery();
        })
        Text('返回验证')
          .fontSize(12)
          .fontColor(this.sub())
          .onClick(() => {
            Haptics.tap();
            this.stage = UnlockStage.VERIFY;
            this.errMsg = '';
          })
      }

      if (this.errMsg !== '') {
        Text(this.errMsg)
          .fontSize(12)
          .fontColor('rgba(220,60,60,0.95)')
          .width('100%')
          .textAlign(TextAlign.Center)
      }

      Text(this.stage === UnlockStage.SETUP_FIRST || this.stage === UnlockStage.SETUP_SECOND
        ? '返回' : '取消')
        .fontSize(13)
        .fontColor(this.sub())
        .padding({ top: 2, bottom: 2 })
        .onClick(() => {
          Haptics.tap();
          if (this.stage === UnlockStage.SETUP_FIRST) {
            this.stage = UnlockStage.CHOOSER;
            this.clearInputs();
          } else if (this.stage === UnlockStage.SETUP_SECOND) {
            this.stage = UnlockStage.SETUP_FIRST;
            this.pinInput = '';
            this.firstInput = '';
            this.errMsg = '';
            this.padResetTick++;
          } else if (this.stage === UnlockStage.RECOVERY) {
            this.stage = UnlockStage.VERIFY;
            this.showRecovery = false;
            this.errMsg = '';
          } else {
            this.onCancel();
          }
        })
    }
    .padding(22)
    .width('100%')
    .borderRadius(20)
    .attributeModifier(this.surface !== null ? this.surface : undefined)
    .alignItems(HorizontalAlign.Center)
  }
}
