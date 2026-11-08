/**
 * 自定义素材裁剪器（2026-11-08 用户拍板）。
 *
 * ── 交互（用户原话归纳）──────────────────────────────────────────────────
 * 「我们不要自动剪裁，我们出现一个剪裁器，固定一个我们需要的比例，让用户自己处理图片，
 *   他想放大缩小旋转，都不管，只要他选定我们要求的那一块，那么好，这一块正好我们拿来用。」
 * ⇒ 图片在下面随便挪/双指缩放，**比例框固定居中不动**，确认时框住的那块就是最终素材。
 *    旋转不做（框是固定方向的比例框，旋转会破坏比例语义）。
 *
 * ── 几何与换算（本文件的核心，改前先读懂）────────────────────────────────
 *   · 底图适配：bf = min(edW/iw, edH/ih)（vp/px），baseW=iw·bf，baseH=ih·bf；
 *   · 用户变换：缩放 s（≥ sMin = max(fw/baseW, fh/baseH)，保证图盖满框），平移 (tx, ty)；
 *   · 显示矩形：dispW=baseW·s，dispX = edW/2 − dispW/2 + tx（y 同理）；
 *   · 换算回源图：k = bf·s（vp/px），源矩形 = (框 − 显示矩形原点) / k；
 *   · 平移夹取：dispX ≤ Fx 且 dispX+dispW ≥ Fx+fw（框永远在图内），y 同理。
 * ── 落盘 ─────────────────────────────────────────────────────────────────
 *   PixelMap.crop(Region)（SDK `@ohos.multimedia.image.d.ts:907`，@since 9，就地裁剪）
 *   → ImagePacker.packing(PixelMap, PNG)（`d.ts:1109`，@since 8）→ fs 写入目标路径。
 * ⚠️ 2026-11-08 第二轮：来源改为**图片字节**（ArrayBuffer）——真机实测相册 uri 的
 *   fs.openSync 成功后 copyFileSync(fd→沙箱) 仍报 ENOENT（copyFile 消费相册 fd 非官方通路）；
 *   官方《使用Picker选择媒体库资源》第 5-6 步用 readSync(fd) 读字节，
 *   createImageSource(ArrayBuffer) 工程先例 `CoverThumb.ets:243` ⇒ 临时文件环节整体删除。
 */
import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Haptics } from '../../../common/utils/Haptics';

/** 排查期探针（2026-11-08）：[SkinCrop] 与面板侧 [SkinImport] 配对，问题闭环后统一删除 */
const CROP_TAG: string = 'testTag';

@CustomDialog
export struct CropEditorDialog {
  controller?: CustomDialogController
  /** 待裁剪的图片字节（面板 readSync 相册 fd 的全量数据） */
  srcBuf: ArrayBuffer = new ArrayBuffer(0)
  /** 裁剪结果落盘路径（不带 file:// 前缀；确认成功时才写出） */
  destPath: string = ''
  /** 目标比例（宽 ÷ 高，来自 skinElemCropRatio） */
  ratio: number = 1
  /** 确认回调（参数 = file:// 目标路径） */
  onDone: (path: string) => void = (_p: string): void => {}
  /** 取消回调 */
  onEditCancel: () => void = (): void => {}

  @State private pixelMap: image.PixelMap | null = null
  @State private imgW: number = 0
  @State private imgH: number = 0
  @State private edW: number = 0
  @State private edH: number = 0
  @State private s: number = 1
  @State private tx: number = 0
  @State private ty: number = 0
  /**
   * 比例模式（2026-11-08 用户拍板）：false = **固定比例**（默认，框按 ratio 锁定居中，
   * 图片平移/双指缩放）；true = **自由比例**（框可整体拖动 + 右下角手柄拉伸，任意比例，
   * 确认时框住哪块裁哪块）。
   */
  @State private freeMode: boolean = false
  /** 自由比例框状态（vp；切入自由模式时用当前固定框初始化，体验顺滑） */
  @State private freeX: number = 0
  @State private freeY: number = 0
  @State private freeW: number = 0
  @State private freeH: number = 0
  private loadFailed: boolean = false
  private finished: boolean = false
  private panStartX: number = 0
  private panStartY: number = 0
  private pinchStartS: number = 1
  private frameMoveStartX: number = 0
  private frameMoveStartY: number = 0
  private handleStartW: number = 0
  private handleStartH: number = 0

  aboutToAppear(): void {
    hilog.info(0x0000, CROP_TAG,
      '[SkinCrop] aboutToAppear: buf=%{public}d bytes dest=%{public}s ratio=%{public}s',
      this.srcBuf.byteLength, this.destPath, String(this.ratio));
    this.loadSource();
  }

  /** 解码图片字节：createImageSource(ArrayBuffer)（CoverThumb.ets:243 先例）→ getImageInfo → createPixelMap */
  private async loadSource(): Promise<void> {
    try {
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] createImageSource(buf) begin');
      const src: image.ImageSource = image.createImageSource(this.srcBuf);
      const info: image.ImageInfo = await src.getImageInfo();
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] imageInfo %{public}dx%{public}d',
        info.size.width, info.size.height);
      const pm: image.PixelMap = await src.createPixelMap();
      this.imgW = info.size.width > 0 ? info.size.width : 1;
      this.imgH = info.size.height > 0 ? info.size.height : 1;
      this.pixelMap = pm;
      this.s = this.sMin();
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] pixelMap ready, sMin=%{public}s', String(this.s));
    } catch (e) {
      this.loadFailed = true;
      hilog.error(0x0000, CROP_TAG, '[SkinCrop] loadSource failed: %{public}s', String(e));
      this.getUIContext().getPromptAction().showToast({ message: '图片读取失败，请换一张' });
    }
  }

  /** 底图适配系数（vp/px）：Contain 进编辑区 */
  private bf(): number {
    if (this.imgW <= 0 || this.imgH <= 0 || this.edW <= 0 || this.edH <= 0) {
      return 1;
    }
    return Math.min(this.edW / this.imgW, this.edH / this.imgH);
  }

  /** 底图原始显示宽（vp，s=1） */
  private baseW(): number {
    return this.imgW * this.bf();
  }

  private baseH(): number {
    return this.imgH * this.bf();
  }

  /** 固定比例框宽（vp）：编辑区内缩 28vp，按 ratio 取最大 */
  private fixedFrameW(): number {
    if (this.edW <= 0 || this.edH <= 0 || this.ratio <= 0) {
      return 0;
    }
    const maxW: number = this.edW - 28;
    const maxH: number = this.edH - 28;
    let w: number = maxW;
    if (w / this.ratio > maxH) {
      w = maxH * this.ratio;
    }
    return Math.max(10, w);
  }

  private fixedFrameH(): number {
    return this.fixedFrameW() / (this.ratio > 0 ? this.ratio : 1);
  }

  private fixedFrameX(): number {
    return (this.edW - this.fixedFrameW()) / 2;
  }

  private fixedFrameY(): number {
    return (this.edH - this.fixedFrameH()) / 2;
  }

  /** 当前生效框（模式感知：固定 = 按 ratio 居中；自由 = 用户拖拽状态） */
  private curFrameW(): number {
    return this.freeMode ? this.freeW : this.fixedFrameW();
  }

  private curFrameH(): number {
    return this.freeMode ? this.freeH : this.fixedFrameH();
  }

  private curFrameX(): number {
    return this.freeMode ? this.freeX : this.fixedFrameX();
  }

  private curFrameY(): number {
    return this.freeMode ? this.freeY : this.fixedFrameY();
  }

  /** 切到自由模式：以当前固定框为初值（位置/大小无缝延续） */
  private enterFreeMode(): void {
    this.freeW = this.fixedFrameW();
    this.freeH = this.fixedFrameH();
    this.freeX = this.fixedFrameX();
    this.freeY = this.fixedFrameY();
    this.freeMode = true;
  }

  /** 自由框边界收敛（≥40vp、不越编辑区、不越自身锚点） */
  private clampFreeRect(): void {
    this.freeW = Math.max(40, Math.min(this.freeW, this.edW));
    this.freeH = Math.max(40, Math.min(this.freeH, this.edH));
    this.freeX = Math.max(0, Math.min(this.freeX, this.edW - this.freeW));
    this.freeY = Math.max(0, Math.min(this.freeY, this.edH - this.freeH));
    this.freeW = Math.min(this.freeW, this.edW - this.freeX);
    this.freeH = Math.min(this.freeH, this.edH - this.freeY);
  }

  /** 最小缩放：保证底图盖满裁剪框 */
  private sMin(): number {
    const bw: number = this.baseW();
    const bh: number = this.baseH();
    if (bw <= 0 || bh <= 0) {
      return 1;
    }
    return Math.max(this.curFrameW() / bw, this.curFrameH() / bh);
  }

  /** 显示矩形（vp） */
  private dispW(): number {
    return this.baseW() * this.s;
  }

  private dispH(): number {
    return this.baseH() * this.s;
  }

  private dispX(): number {
    return this.edW / 2 - this.dispW() / 2 + this.tx;
  }

  private dispY(): number {
    return this.edH / 2 - this.dispH() / 2 + this.ty;
  }

  /** 平移夹取：框必须始终落在图内 */
  private clampPan(): void {
    const txMin: number = this.curFrameX() + this.curFrameW() - this.edW / 2 - this.dispW() / 2;
    const txMax: number = this.curFrameX() - this.edW / 2 + this.dispW() / 2;
    this.tx = Math.max(txMin, Math.min(txMax, this.tx));
    const tyMin: number = this.curFrameY() + this.curFrameH() - this.edH / 2 - this.dispH() / 2;
    const tyMax: number = this.curFrameY() - this.edH / 2 + this.dispH() / 2;
    this.ty = Math.max(tyMin, Math.min(tyMax, this.ty));
  }

  /** 确认：显示坐标 → 源图像素矩形 → crop → packing PNG → 落盘 */
  private async confirmCrop(): Promise<void> {
    if (this.pixelMap === null || this.finished) {
      return;
    }
    const k: number = this.bf() * this.s;
    if (k <= 0) {
      return;
    }
    let sx: number = Math.round((this.curFrameX() - this.dispX()) / k);
    let sy: number = Math.round((this.curFrameY() - this.dispY()) / k);
    let sw: number = Math.round(this.curFrameW() / k);
    let sh: number = Math.round(this.curFrameH() / k);
    sx = Math.max(0, Math.min(sx, this.imgW - 1));
    sy = Math.max(0, Math.min(sy, this.imgH - 1));
    sw = Math.max(1, Math.min(sw, this.imgW - sx));
    sh = Math.max(1, Math.min(sh, this.imgH - sy));
    this.finished = true;
    try {
      hilog.info(0x0000, CROP_TAG,
        '[SkinCrop] crop region x=%{public}d y=%{public}d w=%{public}d h=%{public}d', sx, sy, sw, sh);
      // ⚠️ 非破坏裁剪（2026-11-08 修）：PixelMap.crop 是**就地裁剪**，直接裁显示图会让
      //    第二次确认越界（真机报错码 62980109）。每次确认从 srcBuf **重新解码**一份再裁，
      //    原显示图与 srcBuf 都不动 ⇒ 可无限重试。
      const re: image.ImageSource = image.createImageSource(this.srcBuf);
      const workPm: image.PixelMap = await re.createPixelMap();
      await workPm.crop({
        x: sx, y: sy, size: { width: sw, height: sh }
      });
      const packer: image.ImagePacker = image.createImagePacker();
      const buf: ArrayBuffer = await packer.packing(workPm,
        { format: 'image/png', quality: 100 });
      workPm.release();
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] packed %{public}d bytes', buf.byteLength);
      this.writeDest(buf);
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] saved to %{public}s', this.destPath);
      this.controller?.close();
      this.onDone('file://' + this.destPath);
    } catch (e) {
      this.finished = false;
      hilog.error(0x0000, CROP_TAG, '[SkinCrop] confirmCrop failed: %{public}s', String(e));
      this.getUIContext().getPromptAction().showToast({ message: '裁剪失败，请重试' });
    }
  }

  /**
   * 落盘（2026-11-08 自愈版）：真机日志第三轮实锤——裁剪/打包全部成功后
   * `fs.openSync(dest, CREATE…)` 报 ENOENT（父目录 `.../custom/lib` 未建立，
   * 面板侧 mkdir 未生效）。⇒ openSync 失败时 **mkdirSync(父目录, true) 后重试一次**。
   */
  private writeDest(buf: ArrayBuffer): void {
    const write = (): void => {
      const fd: number = fs.openSync(this.destPath,
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC).fd;
      try {
        fs.writeSync(fd, buf);
      } finally {
        fs.closeSync(fd);
      }
    };
    try {
      write();
    } catch (e) {
      const parent: string = this.destPath.substring(0, this.destPath.lastIndexOf('/'));
      hilog.warn(0x0000, CROP_TAG,
        '[SkinCrop] write failed, ensure parent then retry (%{public}s): %{public}s', parent, String(e));
      fs.mkdirSync(parent, true);
      write();
    }
  }

  /** 删除临时原图的旧逻辑已随「字节直传」方案整体移除（无临时文件） */

  build() {
    Column({ space: 12 }) {
      Text('框选素材 · 拖动或双指缩放，框内就是你拿到的部分')
        .fontSize(12)
        .fontColor('rgba(248,249,250,0.72)')

      Stack() {
        // 编辑底（固定深色：照片编辑器惯例，与主题无关）
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('#141414')

        if (this.pixelMap !== null && this.edW > 0 && this.edH > 0) {
          Image(this.pixelMap)
            .width(this.dispW())
            .height(this.dispH())
            .objectFit(ImageFit.Fill)
            .position({ x: this.dispX(), y: this.dispY() })
        } else {
          Column() {
            if (this.loadFailed) {
              Text('读取失败').fontSize(13).fontColor('rgba(248,249,250,0.6)')
            } else {
              LoadingProgress().width(36).height(36).color('rgba(248,249,250,0.7)')
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }

        // 四块半透明遮罩，中间挖出比例框
        if (this.edW > 0 && this.edH > 0) {
          Column()
            .width('100%')
            .height(this.curFrameY())
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: 0, y: 0 })
          Column()
            .width('100%')
            .height(Math.max(0, this.edH - this.curFrameY() - this.curFrameH()))
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: 0, y: this.curFrameY() + this.curFrameH() })
          Column()
            .width(this.curFrameX())
            .height(this.curFrameH())
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: 0, y: this.curFrameY() })
          Column()
            .width(Math.max(0, this.edW - this.curFrameX() - this.curFrameW()))
            .height(this.curFrameH())
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: this.curFrameX() + this.curFrameW(), y: this.curFrameY() })
          // 比例框：固定模式 = 按 ratio 锁定居中、不接手势（图片随便挪）；
          // 自由模式（2026-11-08 用户拍板）= 框体可整体拖动 + 右下角手柄拉伸，任意比例
          if (!this.freeMode) {
            Column()
              .width(this.curFrameW())
              .height(this.curFrameH())
              .border({ width: 1.5, color: 'rgba(255,255,255,0.95)' })
              .hitTestBehavior(HitTestMode.None)
              .position({ x: this.curFrameX(), y: this.curFrameY() })
          } else {
            Column()
              .width(this.curFrameW())
              .height(this.curFrameH())
              .border({ width: 1.5, color: 'rgba(255,255,255,0.95)' })
              .backgroundColor(Color.Transparent)
              .position({ x: this.curFrameX(), y: this.curFrameY() })
              .gesture(PanGesture({ fingers: 1 })
                .onActionStart((_e: GestureEvent) => {
                  this.frameMoveStartX = this.freeX;
                  this.frameMoveStartY = this.freeY;
                })
                .onActionUpdate((e: GestureEvent) => {
                  this.freeX = this.frameMoveStartX + e.offsetX;
                  this.freeY = this.frameMoveStartY + e.offsetY;
                  this.clampFreeRect();
                }))
            // 右下角拉伸手柄（圆点，拖拽改框大小）
            Stack() {
              Column()
                .width(12)
                .height(12)
                .borderRadius(6)
                .backgroundColor('rgba(255,255,255,0.95)')
            }
            .width(28)
            .height(28)
            .position({
              x: this.curFrameX() + this.curFrameW() - 14,
              y: this.curFrameY() + this.curFrameH() - 14
            })
            .gesture(PanGesture({ fingers: 1 })
              .onActionStart((_e: GestureEvent) => {
                this.handleStartW = this.freeW;
                this.handleStartH = this.freeH;
              })
              .onActionUpdate((e: GestureEvent) => {
                this.freeW = this.handleStartW + e.offsetX;
                this.freeH = this.handleStartH + e.offsetY;
                this.clampFreeRect();
              }))
          }
        }
      }
      .width('100%')
      .height(420)
      .clip(true)
      .onAreaChange((_o: Area, n: Area) => {
        this.edW = Number(n.width);
        this.edH = Number(n.height);
        if (this.pixelMap !== null) {
          this.s = Math.max(this.s, this.sMin());
          this.clampPan();
        }
      })
      .gesture(GestureGroup(GestureMode.Parallel,
        PanGesture({ fingers: 1 })
          .onActionStart((_e: GestureEvent) => {
            this.panStartX = this.tx;
            this.panStartY = this.ty;
          })
          .onActionUpdate((e: GestureEvent) => {
            if (this.pixelMap === null) {
              return;
            }
            this.tx = this.panStartX + e.offsetX;
            this.ty = this.panStartY + e.offsetY;
            this.clampPan();
          }),
        PinchGesture({ fingers: 2 })
          .onActionStart((_e: GestureEvent) => {
            this.pinchStartS = this.s;
          })
          .onActionUpdate((e: GestureEvent) => {
            if (this.pixelMap === null) {
              return;
            }
            this.s = Math.max(this.sMin(), Math.min(8, this.pinchStartS * e.scale));
            this.clampPan();
          })
      ))

      // 比例模式开关（2026-11-08 用户拍板）：默认固定比例；自由比例 = 框可拖动/手柄拉伸
      Row({ space: 10 }) {
        Text('比例模式')
          .fontSize(12)
          .fontColor('rgba(248,249,250,0.6)')
        Text('固定比例')
          .fontSize(13)
          .fontColor(this.freeMode ? 'rgba(248,249,250,0.72)' : '#141414')
          .padding({ left: 14, right: 14, top: 5, bottom: 5 })
          .borderRadius(14)
          .backgroundColor(this.freeMode ? 'rgba(255,255,255,0.10)' : 'rgba(248,249,250,0.92)')
          .onClick(() => {
            Haptics.tap();
            this.freeMode = false;
          })
        Text('自由比例')
          .fontSize(13)
          .fontColor(this.freeMode ? '#141414' : 'rgba(248,249,250,0.72)')
          .padding({ left: 14, right: 14, top: 5, bottom: 5 })
          .borderRadius(14)
          .backgroundColor(this.freeMode ? 'rgba(248,249,250,0.92)' : 'rgba(255,255,255,0.10)')
          .onClick(() => {
            Haptics.tap();
            if (!this.freeMode) {
              this.enterFreeMode();
            }
          })
        Text(this.freeMode ? '拖动框体 · 拉右下角圆点' : '框按素材比例锁定')
          .fontSize(10)
          .fontColor('rgba(248,249,250,0.5)')
      }

      Row({ space: 12 }) {
        Text('取消')
          .fontSize(14)
          .fontColor('rgba(248,249,250,0.72)')
          .padding({ left: 22, right: 22, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor('rgba(255,255,255,0.10)')
          .onClick(() => {
            Haptics.tap();
            this.controller?.close();
            this.onEditCancel();
          })
        Text('使用框内区域')
          .fontSize(14)
          .fontColor('#141414')
          .fontWeight(FontWeight.Medium)
          .padding({ left: 22, right: 22, top: 9, bottom: 9 })
          .borderRadius(18)
          .backgroundColor('rgba(248,249,250,0.92)')
          .onClick(() => {
            Haptics.tap();
            this.confirmCrop();
          })
      }
    }
    .padding(16)
    .width('100%')
    // 深色内衬（2026-11-08 修：系统材质在浅色模式下是亮底，浅色提示文字看不见）
    .backgroundColor('#141414')
    .alignItems(HorizontalAlign.Center)
  }
}
