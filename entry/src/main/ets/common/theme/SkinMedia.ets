/**
 * 主题皮肤系统 · 素材「内容边界」检测（2026-11-12 新增，单一通路）。
 *
 * 用户拍板口径（2026-11-10 缩略图 + 2026-11-12 跃显渲染）：凡"按实际内容显示/渲染"的地方
 * 都走这里——异步解码（长边限 capPx）→ readPixelsToBuffer 扫 alpha 通道求非透明内容
 * bbox → `PixelMap.crop` **就地**裁掉透明边（SDK `@ohos.multimedia.image.d.ts:5669`
 * `crop(region): Promise<void>` @since 9，裁的是 pm 自己、不返回新图）。
 *
 * 消费方：
 * · `ReaderSkinPanel` 素材库缩略图（capPx = 256，统一方格 Contain 显示）；
 * · `ReaderPage3` 信息窗·跃显渲染（capPx = 256，内容最长边归一到 SKIN_LEAN_ICON_SIDE_VP，
 *   透明边不占尺寸 ⇒ 内容贴住信息窗，配合 `readerSkinElemScale` 大小滑条叠乘）。
 *
 * ⚠️ BGRA_8888 / RGBA_8888 两种字节序的 alpha 都在第 4 字节（index 3）⇒ 扫描通用。
 * ⚠️ 仅内存裁剪，**文件不动**；纯不透明图（JPG）bbox = 整图自然回落。
 * 缓存：模块级 Map（src → 裁好的 PixelMap），面板卡片反复重建、阅读页重进都免重复解码；
 * 缓存上限由调用方规模天然约束（素材库 ≤30 张、跃显选中 1 张）。
 */
import { image } from '@kit.ImageKit';

const SKIN_CONTENT_CACHE: Map<string, image.PixelMap> = new Map();

/**
 * 取素材的「实际内容」PixelMap（透明边已裁掉；缓存命中直接返回）。
 * @param src 素材路径（file:// 沙箱路径；解码失败抛给调用方兜底）
 * @param capPx 解码长边上限（px），控制内存与扫描耗时
 */
export async function skinContentPixelMap(src: string, capPx: number): Promise<image.PixelMap> {
  const cached: image.PixelMap | undefined = SKIN_CONTENT_CACHE.get(src);
  if (cached !== undefined && cached !== null) {
    return cached;
  }
  const isrc: image.ImageSource = image.createImageSource(src);
  const info: image.ImageInfo = await isrc.getImageInfo();
  const scale: number = Math.min(1, capPx / Math.max(info.size.width, info.size.height));
  const want: image.Size = {
    width: Math.max(1, Math.round(info.size.width * scale)),
    height: Math.max(1, Math.round(info.size.height * scale))
  };
  const opt: image.DecodingOptions = { desiredSize: want };
  const pm: image.PixelMap = await isrc.createPixelMap(opt);
  const pi: image.ImageInfo = await pm.getImageInfo();
  const w: number = pi.size.width;
  const h: number = pi.size.height;
  const buf: ArrayBuffer = new ArrayBuffer(w * h * 4);
  await pm.readPixelsToBuffer(buf);
  const bytes: Uint8Array = new Uint8Array(buf);
  // 扫 alpha 求内容 bbox（阈值 8：滤掉抗锯齿半透明噪点）
  let minX: number = w;
  let minY: number = h;
  let maxX: number = -1;
  let maxY: number = -1;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (bytes[(y * w + x) * 4 + 3] > 8) {
        if (x < minX) {
          minX = x;
        }
        if (x > maxX) {
          maxX = x;
        }
        if (y < minY) {
          minY = y;
        }
        if (y > maxY) {
          maxY = y;
        }
      }
    }
  }
  if (maxX < 0) {
    SKIN_CONTENT_CACHE.set(src, pm);
    return pm;
  }
  const bw: number = maxX - minX + 1;
  const bh: number = maxY - minY + 1;
  if (bw >= w * 0.98 && bh >= h * 0.98) {
    // 内容几乎铺满 = 无透明边可裁（JPG 常态），直接用原图
    SKIN_CONTENT_CACHE.set(src, pm);
    return pm;
  }
  const region: image.Region = { x: minX, y: minY, size: { width: bw, height: bh } };
  await pm.crop(region);
  SKIN_CONTENT_CACHE.set(src, pm);
  return pm;
}
