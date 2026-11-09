/**
 * 隐私模式解锁层（2026-11-09，隐私模式 P2，设计 docs/隐私模式-立项设计 §3）。
 *
 * 三态一体的全屏遮罩弹窗（FirstRunModeDialog 形态：autoCancel:false 强制交互）：
 *   · CHOOSER  — 未设口令时的方式选择器（手势 / PIN / 暂不设置）；
 *   · SETUP    — 两次输入设置口令（一致才生效，PrivacyLock.setLock）；
 *   · VERIFY   — 已设口令的验证页（通过 ⇒ PrivacyStore.setMode(true) 进隐私域）；
 *   · 找回入口在 VERIFY 态底部（「忘记密码」），输入约定验证码 ⇒ 清口令并直接进入。
 *
 * ⚠️ 关闭铁律（RenameBookDialog :27-34 先例）：本弹窗**不自己 close**——只回调，
 *    关闭权在调用方（IndexShelf，持有 controller 一侧）。
 * ⚠️ 明暗适配：材质四件套由调用方 options 提供；内容层 MaterialColumnModifier 让出背景。
 * 限流：不做（2026-11-09 用户拍板）；比较走 constTimeEqual（PrivacyLock.verify）。
 */
import { Haptics } from '../../../../../common/utils/Haptics';
import { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil';
import { NightMode } from '../../../../../common/utils/NightMode';
import { PrivacyLock, PrivacyLockType } from '../../../../../common/privacy/PrivacyLock';
import { PrivacyStore } from '../../../../../common/privacy/PrivacyStore';

/** 弹窗内部状态 */
enum UnlockStage {
  CHOOSER = 0,
  SETUP = 1,
  VERIFY = 2
}

@CustomDialog
export struct PrivacyUnlockDialog {
  controller?: CustomDialogController
  /** 设置/验证完成并已进入隐私域（调用方无须再做事）；取消 = 未进域 */
  onClose: () => void = (): void => {}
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
  private dark: boolean = NightMode.isDarkSurface()

  aboutToAppear(): void {
    // 已设口令 ⇒ 直接进验证态；未设 ⇒ 选择器
    this.stage = PrivacyLock.isEnabled() ? UnlockStage.VERIFY : UnlockStage.CHOOSER;
  }

  private fg(): string {
    return this.dark ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.88)';
  }

  private sub(): string {
    return this.dark ? 'rgba(248,249,250,0.5)' : 'rgba(0,0,0,0.5)';
  }

  /** 选择器：选方式进 SETUP */
  private choose(t: PrivacyLockType): void {
    Haptics.tap();
    this.setupType = t;
    this.firstInput = '';
    this.pinInput = '';
    this.errMsg = '';
    this.stage = UnlockStage.SETUP;
  }

  /** 选择器：暂不设置 = 不设口令直接进隐私域 */
  private skipSetup(): void {
    Haptics.tap();
    PrivacyStore.setMode(true);
    this.requestClose();
  }

  /** SETUP：两次一致 ⇒ setLock ⇒ 进域；否则行内报错重来 */
  private async confirmSetup(): Promise<void> {
    if (this.busy) {
      return;
    }
    const a: string = this.firstInput.trim();
    const b: string = this.pinInput.trim();
    if (a.length < 4) {
      this.errMsg = this.setupType === 'pin' ? '至少 4 位数字' : '至少连接 4 个点';
      return;
    }
    if (a !== b) {
      this.errMsg = '两次输入不一致，请重新输入';
      this.firstInput = '';
      this.pinInput = '';
      return;
    }
    this.busy = true;
    await PrivacyLock.setLock(this.setupType, a);
    this.busy = false;
    Haptics.tap();
    PrivacyStore.setMode(true);
    this.requestClose();
  }

  /** VERIFY：验证通过 ⇒ 进域；失败行内报错 */
  private async confirmVerify(): Promise<void> {
    if (this.busy || this.pinInput.length === 0) {
      return;
    }
    this.busy = true;
    const ok: boolean = await PrivacyLock.verify(this.pinInput);
    this.busy = false;
    if (ok) {
      Haptics.tap();
      PrivacyStore.setMode(true);
      this.requestClose();
    } else {
      this.errMsg = '密码不正确';
      this.pinInput = '';
    }
  }

  /** 找回：匹配 ⇒ 清口令直接进域；不匹配行内报错 */
  private async confirmRecovery(): Promise<void> {
    if (this.recoveryInput.trim().length === 0) {
      return;
    }
    const ok: boolean = await PrivacyLock.verifyRecovery(this.recoveryInput);
    if (ok) {
      Haptics.tap();
      PrivacyStore.setMode(true);
      this.requestClose();
    } else {
      this.errMsg = '验证码不正确';
    }
  }

  /** 请求关闭（铁律：不 self-close，回调交调用方） */
  private requestClose(): void {
    this.onClose();
  }

  build() {
    Column({ space: 14 }) {
      // ── 标题随态 ──
      Text(this.stage === UnlockStage.VERIFY ? PrivacyLock.title()
        : (this.stage === UnlockStage.SETUP
          ? (this.setupType === 'pin' ? '设置 PIN 密码' : '设置手势密码')
          : '选择解锁方式'))
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())

      if (this.stage === UnlockStage.CHOOSER) {
        Text('设置后，隐藏的分组与书籍只在隐私模式中可见')
          .fontSize(12)
          .fontColor(this.sub())
        // 两个方式卡
        Column({ space: 10 }) {
          Row({ space: 10 }) {
            Text('1').fontSize(14).fontColor(this.fg()).width(20)
            Text('手势密码').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
          .padding(14)
          .borderRadius(10)
          .backgroundColor(this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)')
          .onClick(() => { this.choose('gesture') })

          Row({ space: 10 }) {
            Text('2').fontSize(14).fontColor(this.fg()).width(20)
            Text('PIN 密码（4~8 位数字）').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
          .padding(14)
          .borderRadius(10)
          .backgroundColor(this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)')
          .onClick(() => { this.choose('pin') })
        }
        .width('100%')

        Text('暂不设置（直接进入，之后可在密码管理中设置）')
          .fontSize(12)
          .fontColor(this.sub())
          .padding({ top: 6, bottom: 6 })
          .onClick(() => { this.skipSetup() })
      }

      if (this.stage === UnlockStage.SETUP || this.stage === UnlockStage.VERIFY) {
        if (this.setupType === 'pin' || this.stage === UnlockStage.VERIFY) {
          TextInput({
            placeholder: this.stage === UnlockStage.SETUP
              ? (this.firstInput === '' ? '请输入密码' : '请再次输入密码')
              : '请输入密码',
            text: this.pinInput
          })
            .type(InputType.Password)
            .maxLength(8)
            .width('100%')
            .fontSize(15)
            .onChange((v: string) => {
              // SETUP 态：第一遍输完自动转入第二遍
              if (this.stage === UnlockStage.SETUP && this.firstInput === '') {
                this.firstInput = v;
                this.pinInput = '';
              } else {
                this.pinInput = v;
              }
              this.errMsg = '';
            })
            .enterKeyType(EnterKeyType.Done)
            .onSubmit((): void => {
              if (this.stage === UnlockStage.SETUP) {
                this.confirmSetup();
              } else {
                this.confirmVerify();
              }
            })
        } else {
          // 手势 SETUP：简化为 PIN 式输入（手势绘版在 P3，先保证功能闭环）
          TextInput({ placeholder: '设置手势密码（先用数字代替，绘版见 P3）', text: this.pinInput })
            .type(InputType.Password)
            .maxLength(8)
            .width('100%')
            .fontSize(15)
            .onChange((v: string) => {
              if (this.firstInput === '') {
                this.firstInput = v;
                this.pinInput = '';
              } else {
                this.pinInput = v;
              }
              this.errMsg = '';
            })
        }

        if (this.errMsg !== '') {
          Text(this.errMsg)
            .fontSize(12)
            .fontColor('rgba(220,60,60,0.9)')
            .width('100%')
        }

        Button(this.stage === UnlockStage.SETUP ? '确认设置' : '解锁')
          .fontSize(14)
          .width('100%')
          .height(42)
          .onClick(() => {
            if (this.stage === UnlockStage.SETUP) {
              this.confirmSetup();
            } else {
              this.confirmVerify();
            }
          })

        // VERIFY 态：找回入口（后门，不公开文案）
        if (this.stage === UnlockStage.VERIFY && !this.showRecovery) {
          Text('忘记密码？')
            .fontSize(12)
            .fontColor(this.sub())
            .onClick(() => {
              Haptics.tap();
              this.showRecovery = true;
              this.errMsg = '';
            })
        }
        if (this.showRecovery) {
          TextInput({ placeholder: '请输入验证码', text: this.recoveryInput })
            .width('100%')
            .fontSize(13)
            .onChange((v: string) => {
              this.recoveryInput = v;
            })
          Button('验证并重置')
            .fontSize(13)
            .width('100%')
            .height(38)
            .onClick(() => {
              this.confirmRecovery();
            })
        }
      }

      // 取消：SETUP 返回选择器；VERIFY/CHOOSER = 放弃进入
      Text(this.stage === UnlockStage.SETUP ? '返回' : '取消')
        .fontSize(13)
        .fontColor(this.sub())
        .padding({ top: 4, bottom: 4 })
        .onClick(() => {
          Haptics.tap();
          if (this.stage === UnlockStage.SETUP) {
            this.stage = UnlockStage.CHOOSER;
            this.errMsg = '';
          } else {
            this.requestClose();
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
