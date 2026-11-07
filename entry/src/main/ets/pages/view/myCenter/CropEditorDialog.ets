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
  private loadFailed: boolean = false
  private finished: boolean = false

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

  /** 裁剪框宽（vp）：编辑区内缩 28vp，按比例取最大 */
  private frameW(): number {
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

  private frameH(): number {
    return this.frameW() / (this.ratio > 0 ? this.ratio : 1);
  }

  private frameX(): number {
    return (this.edW - this.frameW()) / 2;
  }

  private frameY(): number {
    return (this.edH - this.frameH()) / 2;
  }

  /** 最小缩放：保证底图盖满裁剪框 */
  private sMin(): number {
    const bw: number = this.baseW();
    const bh: number = this.baseH();
    if (bw <= 0 || bh <= 0) {
      return 1;
    }
    return Math.max(this.frameW() / bw, this.frameH() / bh);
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
    const txMin: number = this.frameX() + this.frameW() - this.edW / 2 - this.dispW() / 2;
    const txMax: number = this.frameX() - this.edW / 2 + this.dispW() / 2;
    this.tx = Math.max(txMin, Math.min(txMax, this.tx));
    const tyMin: number = this.frameY() + this.frameH() - this.edH / 2 - this.dispH() / 2;
    const tyMax: number = this.frameY() - this.edH / 2 + this.dispH() / 2;
    this.ty = Math.max(tyMin, Math.min(tyMax, this.ty));
  }

  private panStartX: number = 0
  private panStartY: number = 0
  private pinchStartS: number = 1

  /** 确认：显示坐标 → 源图像素矩形 → crop → packing PNG → 落盘 */
  private async confirmCrop(): Promise<void> {
    if (this.pixelMap === null || this.finished) {
      return;
    }
    const k: number = this.bf() * this.s;
    if (k <= 0) {
      return;
    }
    let sx: number = Math.round((this.frameX() - this.dispX()) / k);
    let sy: number = Math.round((this.frameY() - this.dispY()) / k);
    let sw: number = Math.round(this.frameW() / k);
    let sh: number = Math.round(this.frameH() / k);
    sx = Math.max(0, Math.min(sx, this.imgW - 1));
    sy = Math.max(0, Math.min(sy, this.imgH - 1));
    sw = Math.max(1, Math.min(sw, this.imgW - sx));
    sh = Math.max(1, Math.min(sh, this.imgH - sy));
    this.finished = true;
    try {
      hilog.info(0x0000, CROP_TAG,
        '[SkinCrop] crop region x=%{public}d y=%{public}d w=%{public}d h=%{public}d', sx, sy, sw, sh);
      await this.pixelMap.crop({
        x: sx, y: sy, size: { width: sw, height: sh }
      });
      const packer: image.ImagePacker = image.createImagePacker();
      const buf: ArrayBuffer = await packer.packing(this.pixelMap,
        { format: 'image/png', quality: 100 });
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] packed %{public}d bytes', buf.byteLength);
      const fd: number = fs.openSync(this.destPath,
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC).fd;
      try {
        fs.writeSync(fd, buf);
      } finally {
        fs.closeSync(fd);
      }
      hilog.info(0x0000, CROP_TAG, '[SkinCrop] saved to %{public}s', this.destPath);
      this.controller?.close();
      this.onDone('file://' + this.destPath);
    } catch (e) {
      this.finished = false;
      hilog.error(0x0000, CROP_TAG, '[SkinCrop] confirmCrop failed: %{public}s', String(e));
      this.getUIContext().getPromptAction().showToast({ message: '裁剪失败，请重试' });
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
            .height(this.frameY())
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: 0, y: 0 })
          Column()
            .width('100%')
            .height(Math.max(0, this.edH - this.frameY() - this.frameH()))
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: 0, y: this.frameY() + this.frameH() })
          Column()
            .width(this.frameX())
            .height(this.frameH())
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: 0, y: this.frameY() })
          Column()
            .width(Math.max(0, this.edW - this.frameX() - this.frameW()))
            .height(this.frameH())
            .backgroundColor('rgba(0,0,0,0.55)')
            .position({ x: this.frameX() + this.frameW(), y: this.frameY() })
          // 比例框描边（固定不动）
          Column()
            .width(this.frameW())
            .height(this.frameH())
            .border({ width: 1.5, color: 'rgba(255,255,255,0.95)' })
            .hitTestBehavior(HitTestMode.None)
            .position({ x: this.frameX(), y: this.frameY() })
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
    .alignItems(HorizontalAlign.Center)
  }
}
