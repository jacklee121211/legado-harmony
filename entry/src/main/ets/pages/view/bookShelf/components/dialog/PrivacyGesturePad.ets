/**
 * 隐私模式 · 手势九宫格（2026-11-10，隐私模式整改）。
 *
 * ── 为什么单独一个组件 ──────────────────────────────────────────────────────
 * 原实现只有文本框 + 占位「先用数字代替，绘版见 P3」——手势密码实际不存在。
 * 这里用 Canvas 画 3×3 点阵，`onTouch` 取**组件坐标**（SDK `TouchObject.x/y`，
 * 单位 vp，`common.d.ts:9452-9477`）命中圆点；Canvas 默认绘制单位也是 vp
 * （SDK `canvas.d.ts:269`「Default unit: vp」）⇒ 不需要 px 换算。
 *
 * 契约：
 *   · 按下开始、滑动经过 ≥4 个不重复点、抬起 ⇒ `onComplete('0123')`；
 *   · 不足 4 点抬起 ⇒ `onShort()`，由宿主决定提示与清空；
 *   · 失败后宿主把 `resetTick` +1 ⇒ `@Watch` 清空重画（不重建 Canvas）。
 */
import { NightMode } from '../../../../../common/utils/NightMode';

@Component
export struct PrivacyGesturePad {
  /** 画布边长（vp）；外框由宿主给宽度，内部保持正方形 */
  @Prop padSize: number = 260;
  /** 选中点/连线颜色（宿主传主题色，Canvas 只认字符串色值） */
  @Prop accentColor: string = '#2F6BFF';
  /** 结果回调：点序列字符串（如 '0123'） */
  onComplete: (code: string) => void = (_code: string): void => {};
  /** 不足 4 点抬起 */
  onShort: () => void = (): void => {};
  /** 失败后由宿主 +1，触发清空 */
  @Prop @Watch('onResetTick') resetTick: number = 0;
  /** 校验/落盘期间禁用 */
  @Prop disabled: boolean = false;

  private ctx: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private w: number = 0;
  private h: number = 0;
  private selected: number[] = [];
  private dragging: boolean = false;
  private curX: number = 0;
  private curY: number = 0;

  private dotMargin(): number {
    return this.w * 0.18;
  }

  private dotGap(): number {
    return this.w * 0.32;
  }

  private dotX(index: number): number {
    return this.dotMargin() + (index % 3) * this.dotGap();
  }

  private dotY(index: number): number {
    return this.dotMargin() + Math.floor(index / 3) * this.dotGap();
  }

  private dotRadius(): number {
    return Math.max(5, this.w * 0.026);
  }

  private hitRadius(): number {
    return Math.max(18, this.w * 0.095);
  }

  private nearestDot(x: number, y: number): number {
    let best: number = -1;
    let bestDist: number = this.hitRadius();
    for (let i = 0; i < 9; i++) {
      const dx: number = x - this.dotX(i);
      const dy: number = y - this.dotY(i);
      const d: number = Math.sqrt(dx * dx + dy * dy);
      if (d <= bestDist) {
        bestDist = d;
        best = i;
      }
    }
    return best;
  }

  private onResetTick(): void {
    this.selected = [];
    this.dragging = false;
    this.draw();
  }

  private addPoint(index: number): void {
    if (index < 0 || this.selected.indexOf(index) >= 0) {
      return;
    }
    this.selected.push(index);
  }

  private handleTouch(event: TouchEvent): void {
    if (this.disabled) {
      return;
    }
    if (event.type === TouchType.Down) {
      this.selected = [];
      this.dragging = true;
      const t = event.touches[0];
      if (t !== undefined) {
        this.curX = Number(t.x);
        this.curY = Number(t.y);
        this.addPoint(this.nearestDot(this.curX, this.curY));
      }
      this.draw();
      return;
    }
    if (event.type === TouchType.Move && this.dragging) {
      const t = event.touches[0];
      if (t !== undefined) {
        this.curX = Number(t.x);
        this.curY = Number(t.y);
        this.addPoint(this.nearestDot(this.curX, this.curY));
      }
      this.draw();
      return;
    }
    if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      this.dragging = false;
      const code: string = this.selected.join('');
      this.draw();
      if (this.selected.length >= 4) {
        this.onComplete(code);
      } else {
        this.onShort();
      }
    }
  }

  private draw(): void {
    if (this.w <= 0 || this.h <= 0) {
      return;
    }
    const ctx: CanvasRenderingContext2D = this.ctx;
    ctx.clearRect(0, 0, this.w, this.h);
    const dark: boolean = NightMode.isDarkSurface();
    const idleStroke: string = dark ? 'rgba(248,249,250,0.42)' : 'rgba(0,0,0,0.32)';
    const idleFill: string = dark ? 'rgba(248,249,250,0.10)' : 'rgba(0,0,0,0.04)';
    const r: number = this.dotRadius();

    // 1) 连线（画在圆点下面）
    if (this.selected.length > 0) {
      ctx.beginPath();
      ctx.lineWidth = Math.max(2, this.w * 0.012);
      ctx.lineCap = 'round';
      ctx.strokeStyle = this.accentColor;
      for (let i = 0; i < this.selected.length; i++) {
        const idx: number = this.selected[i];
        if (i === 0) {
          ctx.moveTo(this.dotX(idx), this.dotY(idx));
        } else {
          ctx.lineTo(this.dotX(idx), this.dotY(idx));
        }
      }
      if (this.dragging) {
        ctx.lineTo(this.curX, this.curY);
      }
      ctx.stroke();
    }

    // 2) 九个点
    for (let i = 0; i < 9; i++) {
      const active: boolean = this.selected.indexOf(i) >= 0;
      ctx.beginPath();
      ctx.arc(this.dotX(i), this.dotY(i), r, 0, Math.PI * 2);
      ctx.fillStyle = active ? this.accentColor : idleFill;
      ctx.fill();
      ctx.beginPath();
      ctx.arc(this.dotX(i), this.dotY(i), r, 0, Math.PI * 2);
      ctx.lineWidth = Math.max(1.5, this.w * 0.007);
      ctx.strokeStyle = active ? this.accentColor : idleStroke;
      ctx.stroke();
    }
  }

  build() {
    Canvas(this.ctx)
      .width(this.padSize)
      .height(this.padSize)
      .onReady(() => {
        this.w = this.ctx.width;
        this.h = this.ctx.height;
        this.draw();
      })
      .onAreaChange((_old: Area, n: Area) => {
        this.w = Number(n.width);
        this.h = Number(n.height);
        this.draw();
      })
      .onTouch((event: TouchEvent) => {
        this.handleTouch(event);
      })
  }
}
