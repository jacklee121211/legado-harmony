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
  @State private errMsg: string = ''
  @State private busy: boolean = false
  private dark: boolean = NightMode.isDarkSurface()

  aboutToAppear(): void {
    this.titleInput = PrivacyLock.title();
  }

  private fg(): string {
    return this.dark ? 'rgba(248,249,250,0.88)' : 'rgba(0,0,0,0.88)';
  }

  private sub(): string {
    return this.dark ? 'rgba(248,249,250,0.5)' : 'rgba(0,0,0,0.5)';
  }

  private menuLabel(t: string, sub: string, onTap: () => void): void {
    // 由 build 内联三份调用（ArkTS @Builder 参数限制，直接展开）
    onTap();
  }

  private stageTitle(): string {
    switch (this.stage) {
      case LockStage.RESET_OLD: return '重置密码 · 验证当前密码';
      case LockStage.RESET_NEW: return '重置密码 · 输入新密码';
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
    this.stage = s;
  }

  /** 重置：验证旧密码 ⇒ 进新密码步 */
  private async verifyOldThenNew(): Promise<void> {
    if (this.busy) {
      return;
    }
    const ok: boolean = await PrivacyLock.verify(this.oldInput.trim());
    if (!ok) {
      this.errMsg = '当前密码不正确';
      return;
    }
    this.errMsg = '';
    this.newInput = '';
    this.newInput2 = '';
    this.stage = LockStage.RESET_NEW;
  }

  /** 重置：两次新密码一致 ⇒ 落盘 */
  private async commitReset(): Promise<void> {
    if (this.busy) {
      return;
    }
    const a: string = this.newInput.trim();
    const b: string = this.newInput2.trim();
    if (a.length < 4) {
      this.errMsg = '至少 4 位';
      return;
    }
    if (a !== b) {
      this.errMsg = '两次输入不一致';
      this.newInput = '';
      this.newInput2 = '';
      return;
    }
    this.busy = true;
    await PrivacyLock.setLock(PrivacyLock.lockType() === 'gesture' ? 'gesture' : 'pin', a);
    this.busy = false;
    this.onChanged('密码已重置');
  }

  /** 换方式：验证当前口令 ⇒ 以同口令换类型落盘 */
  private async commitSwitch(): Promise<void> {
    if (this.busy) {
      return;
    }
    const ok: boolean = await PrivacyLock.verify(this.oldInput.trim());
    if (!ok) {
      this.errMsg = '当前密码不正确';
      return;
    }
    this.busy = true;
    await PrivacyLock.setLock(this.nextType, this.oldInput.trim());
    this.busy = false;
    this.onChanged('解锁方式已更换');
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

  /** 输入框（统一样式） */
  private inputStyle(): void {}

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
        TextInput({ placeholder: '请输入当前密码', text: this.oldInput })
          .type(InputType.Password)
          .maxLength(8)
          .width('100%')
          .fontSize(15)
          .onChange((v: string) => {
            this.oldInput = v;
            this.errMsg = '';
          })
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
        if (this.errMsg !== '') {
          Text(this.errMsg).fontSize(12).fontColor('rgba(220,60,60,0.9)').width('100%')
        }
        Button(this.stage === LockStage.RESET_OLD ? '下一步' : '确认更换')
          .fontSize(14).width('100%').height(42)
          .onClick(() => {
            if (this.stage === LockStage.RESET_OLD) {
              this.verifyOldThenNew();
            } else {
              this.commitSwitch();
            }
          })
      }

      // ── RESET_NEW ──
      if (this.stage === LockStage.RESET_NEW) {
        TextInput({ placeholder: '请输入新密码', text: this.newInput })
          .type(InputType.Password).maxLength(8).width('100%').fontSize(15)
          .onChange((v: string) => { this.newInput = v; this.errMsg = ''; })
        TextInput({ placeholder: '请再次输入新密码', text: this.newInput2 })
          .type(InputType.Password).maxLength(8).width('100%').fontSize(15)
          .onChange((v: string) => { this.newInput2 = v; this.errMsg = ''; })
        if (this.errMsg !== '') {
          Text(this.errMsg).fontSize(12).fontColor('rgba(220,60,60,0.9)').width('100%')
        }
        Button('确认重置')
          .fontSize(14).width('100%').height(42)
          .onClick(() => { this.commitReset(); })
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
