/**
 * 隐私模式 · 密码管理弹窗（2026-11-09 P3，设计 docs/隐私模式-立项设计-2026-11-09.md §6）。
 *
 * 四项（轻确认样式，与素材操作窗/退出确认同款骨架）：
 *   1. 重置密码：旧密码验证 → 新密码两次 → PrivacyLock.setLock；
 *   2. 更换解锁方式：PIN ↔ 手势（需先验证当前口令）；
 *   3. 清除密码：二次确认 ⇒ PrivacyLock.clearLock；
 *   4. 修改隐私模式标题：TextInput ⇒ PrivacyLock.setTitle（与设置页同键）。
 *
 * 内部再分小态（MENU / RESET_OLD / RESET_NEW / SWITCH_TYPE / CLEAR_CONFIRM / RENAME）。
 * 关闭铁律：不 self-close，回调交调用方 DialogHost 关。
 * 限流：不做（拍板）；比较 constTimeEqual（PrivacyLock.verify 内部）。
 */
import { Haptics } from '../../../../../common/utils/Haptics';
import { MaterialColumnModifier } from '../../../../../common/utils/ImmersiveMaterialUtil';
import { NightMode } from '../../../../../common/utils/NightMode';
import { PrivacyLock, PrivacyLockType } from '../../../../../common/privacy/PrivacyLock';
import { PrivacyGesturePad } from './PrivacyGesturePad';

/** 内部小态 */
enum LockStage {
  MENU = 0,
  RESET_OLD = 1,
  RESET_NEW = 2,
  SWITCH_TYPE = 3,
  CLEAR_CONFIRM = 4,
  RENAME = 5
}

@CustomDialog
export struct PrivacyLockManagerDialog {
  controller?: CustomDialogController
  surface: MaterialColumnModifier | null = null
  /** 任何成功修改后回调（调用方据此关弹窗并可提示） */
  onChanged: (msg: string) => void = (_m: string): void => {}
  onCancel: () => void = (): void => {}

  @State private stage: LockStage = LockStage.MENU
  @State private oldInput: string = ''
  @State private newInput: string = ''
  @State private newInput2: string = ''
  @State private titleInput: string = ''
  @State private nextType: PrivacyLockType = 'pin'
  /** 重置/换方式的目标类型（验证旧口令后确定） */
  @State private pendingType: PrivacyLockType = 'pin'
  /** true = 换方式（toast/标题不同）；false = 重置密码 */
  @State private fromSwitch: boolean = false
  /** 手势新码第一遍 + 当前处于第几遍（0/1） */
  @State private resetFirst: string = ''
  @State private resetStage: number = 0
  @State private padResetTick: number = 0
  @State private errMsg: string = ''
  @State private busy: boolean = false
  private dark: boolean = NightMode.isDarkSurface()
  private readonly ACCENT: string = '#2F6BFF'

  aboutToAppear(): void {
    this.titleInput = PrivacyLock.title();
  }

  private fg(): string {
    return this.dark ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.88)';
  }

  private sub(): string {
    return this.dark ? 'rgba(248,249,250,0.5)' : 'rgba(0,0,0,0.5)';
  }

  private currentType(): PrivacyLockType {
    return PrivacyLock.lockType() === 'gesture' ? 'gesture' : 'pin'
  }

  private stageTitle(): string {
    switch (this.stage) {
      case LockStage.RESET_OLD: return '重置密码 · 验证当前密码';
      case LockStage.RESET_NEW: return this.fromSwitch
        ? `更换解锁方式 · 设置${this.pendingType === 'gesture' ? '新手势' : '新 PIN'}`
        : '重置密码 · 设置新密码';
      case LockStage.SWITCH_TYPE: return `更换解锁方式（当前：${PrivacyLock.lockType() === 'gesture' ? '手势' : 'PIN'}）`;
      case LockStage.CLEAR_CONFIRM: return '清除密码';
      case LockStage.RENAME: return '修改隐私模式名称';
      default: return '密码管理';
    }
  }

  /** MENU → 各小态 */
  private go(s: LockStage): void {
    Haptics.tap();
    this.errMsg = '';
    this.oldInput = '';
    this.newInput = '';
    this.newInput2 = '';
    this.resetFirst = '';
    this.resetStage = 0;
    this.padResetTick++;
    this.stage = s;
    // 未设置口令（首次进域时选了「暂不设置」）⇒ 没有"当前密码"可验，直接设置新码。
    if (!PrivacyLock.isEnabled() && (s === LockStage.RESET_OLD || s === LockStage.SWITCH_TYPE)) {
      this.pendingType = s === LockStage.SWITCH_TYPE ? this.nextType : 'pin';
      this.fromSwitch = s === LockStage.SWITCH_TYPE;
      this.stage = LockStage.RESET_NEW;
    }
  }

  /** 校验通过后进入「设置新码」；重置=沿用原类型，换方式=目标类型 */
  private enterNewCodeStage(): void {
    this.pendingType = this.stage === LockStage.SWITCH_TYPE ? this.nextType : this.currentType();
    this.fromSwitch = this.stage === LockStage.SWITCH_TYPE;
    this.newInput = '';
    this.newInput2 = '';
    this.resetFirst = '';
    this.resetStage = 0;
    this.errMsg = '';
    this.padResetTick++;
    this.stage = LockStage.RESET_NEW;
  }

  /** 当前口令校验（PIN 文本 / 手势盘共用） */
  private async verifyCurrent(code: string): Promise<void> {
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
      console.error('PrivacyLockManager verify failed: ' + JSON.stringify(e));
    }
    this.busy = false;
    if (!ok) {
      this.errMsg = '当前密码不正确';
      this.oldInput = '';
      this.padResetTick++;
      return;
    }
    this.enterNewCodeStage();
  }

  /** 写新码（PIN / 手势共用） */
  private async commitNewCode(code: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await PrivacyLock.setLock(this.pendingType, code);
      this.busy = false;
      this.onChanged(this.fromSwitch ? '解锁方式已更换' : '密码已重置');
    } catch (e) {
      this.busy = false;
      this.errMsg = '保存失败，请重试';
      this.padResetTick++;
      console.error('PrivacyLockManager setLock failed: ' + JSON.stringify(e));
    }
  }

  /** PIN 新码：两次一致且 4~8 位数字 */
  private commitPinNew(): void {
    const a: string = this.newInput.trim();
    const b: string = this.newInput2.trim();
    if (a.length < 4 || a.length > 8 || /^[0-9]+$/.test(a) === false) {
      this.errMsg = 'PIN 需为 4~8 位数字';
      return;
    }
    if (a !== b) {
      this.errMsg = '两次输入不一致';
      this.newInput = '';
      this.newInput2 = '';
      return;
    }
    this.commitNewCode(a);
  }

  /** 手势新码：第一遍/第二遍 */
  private finishGestureNew(code: string): void {
    if (code.length < 4) {
      this.errMsg = '至少连接 4 个点';
      this.padResetTick++;
      return;
    }
    if (this.resetStage === 0) {
      this.resetFirst = code;
      this.resetStage = 1;
      this.errMsg = '';
      this.padResetTick++;
      return;
    }
    if (code !== this.resetFirst) {
      this.errMsg = '两次手势不一致，请重新绘制';
      this.resetFirst = '';
      this.resetStage = 0;
      this.padResetTick++;
      return;
    }
    this.commitNewCode(code);
  }

  /** 清除确认 */
  private commitClear(): void {
    PrivacyLock.clearLock();
    this.onChanged('密码已清除，隐私模式不再需要验证');
  }

  /** 改标题 */
  private commitRename(): void {
    const t: string = this.titleInput.trim();
    if (t === '') {
      this.errMsg = '名称不能为空';
      return;
    }
    PrivacyLock.setTitle(t);
    this.onChanged('名称已修改');
  }

  build() {
    Column({ space: 12 }) {
      Text(this.stageTitle())
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())

      // ── MENU ──
      if (this.stage === LockStage.MENU) {
        Column({ space: 10 }) {
          Row() {
            Text('重置密码').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
            .padding(14).borderRadius(10)
            .backgroundColor(this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)')
            .onClick(() => { this.go(LockStage.RESET_OLD) })
          Row() {
            Text(`更换解锁方式（当前 ${PrivacyLock.lockType() === 'gesture' ? '手势' : 'PIN'}）`)
              .fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
            .padding(14).borderRadius(10)
            .backgroundColor(this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)')
            .onClick(() => { this.go(LockStage.SWITCH_TYPE) })
          Row() {
            Text('清除密码').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
            .padding(14).borderRadius(10)
            .backgroundColor(this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)')
            .onClick(() => { this.go(LockStage.CLEAR_CONFIRM) })
          Row() {
            Text('修改隐私模式名称').fontSize(14).fontColor(this.fg()).layoutWeight(1)
          }
            .padding(14).borderRadius(10)
            .backgroundColor(this.dark ? 'rgba(255,255,255,0.06)' : 'rgba(0,0,0,0.05)')
            .onClick(() => { this.go(LockStage.RENAME) })
        }
        .width('100%')
      }

      // ── RESET_OLD / SWITCH_TYPE（共用：当前密码 + 提交）──
      if (this.stage === LockStage.RESET_OLD || this.stage === LockStage.SWITCH_TYPE) {
        if (this.stage === LockStage.SWITCH_TYPE) {
          Row({ space: 10 }) {
            Text('PIN 密码').fontSize(13)
              .fontColor(this.nextType === 'pin' ? (this.dark ? '#F8F9FA' : '#000000') : this.sub())
              .padding({ left: 16, right: 16, top: 7, bottom: 7 })
              .borderRadius(14)
              .backgroundColor(this.nextType === 'pin'
                ? (this.dark ? 'rgba(248,249,250,0.9)' : 'rgba(0,0,0,0.75)')
                : (this.dark ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.06)'))
              .onClick(() => {
                Haptics.tap();
                this.nextType = 'pin';
              })
            Text('手势密码').fontSize(13)
              .fontColor(this.nextType === 'gesture' ? (this.dark ? '#F8F9FA' : '#000000') : this.sub())
              .padding({ left: 16, right: 16, top: 7, bottom: 7 })
              .borderRadius(14)
              .backgroundColor(this.nextType === 'gesture'
                ? (this.dark ? 'rgba(248,249,250,0.9)' : 'rgba(0,0,0,0.75)')
                : (this.dark ? 'rgba(255,255,255,0.08)' : 'rgba(0,0,0,0.06)'))
              .onClick(() => {
                Haptics.tap();
                this.nextType = 'gesture';
              })
          }
        }
        if (this.currentType() === 'gesture') {
          Text('请绘制当前手势').fontSize(12).fontColor(this.sub())
          PrivacyGesturePad({
            padSize: 240,
            accentColor: this.ACCENT,
            resetTick: this.padResetTick,
            disabled: this.busy,
            onComplete: (code: string): void => {
              this.verifyCurrent(code);
            },
            onShort: (): void => {
              this.errMsg = '至少连接 4 个点';
              this.padResetTick++;
            }
          })
        } else {
          TextInput({ placeholder: '请输入当前 PIN', text: this.oldInput })
            .type(InputType.Number)
            .maxLength(8)
            .width('100%')
            .fontSize(15)
            .onChange((v: string) => {
              this.oldInput = v;
              this.errMsg = '';
            })
          Button(this.stage === LockStage.RESET_OLD ? '下一步' : '确认更换')
            .fontSize(14).width('100%').height(42)
            .enabled(!this.busy)
            .onClick(() => {
              this.verifyCurrent(this.oldInput);
            })
        }
        if (this.errMsg !== '') {
          Text(this.errMsg).fontSize(12).fontColor('rgba(220,60,60,0.9)').width('100%')
        }
      }

      // ── RESET_NEW ──
      if (this.stage === LockStage.RESET_NEW) {
        if (this.pendingType === 'gesture') {
          Text(this.resetStage === 0 ? '请绘制新手势' : '请再次绘制新手势')
            .fontSize(12).fontColor(this.sub())
          PrivacyGesturePad({
            padSize: 240,
            accentColor: this.ACCENT,
            resetTick: this.padResetTick,
            disabled: this.busy,
            onComplete: (code: string): void => {
              this.finishGestureNew(code);
            },
            onShort: (): void => {
              this.errMsg = '至少连接 4 个点';
              this.padResetTick++;
            }
          })
        } else {
          TextInput({ placeholder: '请输入新 PIN', text: this.newInput })
            .type(InputType.Number).maxLength(8).width('100%').fontSize(15)
            .onChange((v: string) => { this.newInput = v; this.errMsg = ''; })
          TextInput({ placeholder: '请再次输入新 PIN', text: this.newInput2 })
            .type(InputType.Number).maxLength(8).width('100%').fontSize(15)
            .onChange((v: string) => { this.newInput2 = v; this.errMsg = ''; })
          Button(this.fromSwitch ? '确认更换' : '确认重置')
            .fontSize(14).width('100%').height(42)
            .enabled(!this.busy)
            .onClick(() => { this.commitPinNew(); })
        }
        if (this.errMsg !== '') {
          Text(this.errMsg).fontSize(12).fontColor('rgba(220,60,60,0.9)').width('100%')
        }
      }

      // ── CLEAR_CONFIRM ──
      if (this.stage === LockStage.CLEAR_CONFIRM) {
        Text('清除后，进入隐私模式将不再需要验证。确定清除吗？')
          .fontSize(13).fontColor(this.sub()).width('100%')
        Button('确认清除')
          .fontSize(14).width('100%').height(42)
          .onClick(() => { this.commitClear(); })
      }

      // ── RENAME ──
      if (this.stage === LockStage.RENAME) {
        TextInput({ placeholder: '请输入新的名称', text: this.titleInput })
          .maxLength(12).width('100%').fontSize(15)
          .onChange((v: string) => { this.titleInput = v; this.errMsg = ''; })
        if (this.errMsg !== '') {
          Text(this.errMsg).fontSize(12).fontColor('rgba(220,60,60,0.9)').width('100%')
        }
        Button('确认修改')
          .fontSize(14).width('100%').height(42)
          .onClick(() => { this.commitRename(); })
      }

      // 返回 / 取消
      Text(this.stage === LockStage.MENU ? '取消' : '返回')
        .fontSize(13)
        .fontColor(this.sub())
        .padding({ top: 4, bottom: 4 })
        .onClick(() => {
          Haptics.tap();
          if (this.stage === LockStage.MENU) {
            this.onCancel();
          } else {
            this.stage = LockStage.MENU;
            this.errMsg = '';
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
