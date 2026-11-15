/**
 * 皮肤预览 · 示例书（2026-11-15 从 ReaderSkinPanel 下沉为共享 helper）。
 *
 * ── 两个入口、两种排布 ───────────────────────────────────────────────────────
 * · `openSkinPreviewBook(ctx, uiCtx, false)` = 面板「预览」面包屑（VIP 用户自己的皮肤、
 *   自己的排布——行为与 2026-11-08 正式化版逐字节一致）；
 * · `openSkinPreviewBook(ctx, uiCtx, true)`  = **VIP 弹窗「预览效果」**（拉新钩子）：
 *   固定排布 = **上下动画**（预写按书键 `ReaderMode_皮肤预览·示例书 = 2`，只影响示例书，
 *   零污染）+ **信息窗顶部**（写 AppStorage `SKIN_PREVIEW_MODE`，ReaderPage3 进场一次性
 *   消费）+ **固定预览主题包**（`SkinStore.PREVIEW_PACK_ID`，渲染层数据源切换，不写
 *   用户选择表——退出零恢复、崩溃零残留）。
 *
 * 示例书机制（2026-11-08 正式化，未变）：沙箱 txt 每次重写 + 清 `BookCurrentData_<书名>`
 * 位置记忆 ⇒ 永远从第一页开始；书只在内存经路由参数进阅读页，从不落库（不入书架）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Books } from '../../database/entities/Books';
import { ReaderEntry } from '../reader/ReaderEntry';
import { PreferencesUtil } from '@pura/harmony-utils';
import { SkinStore } from './SkinStore';
import { SKIN_PREVIEW_DIR, SKIN_PREVIEW_LEAN_FILE } from './SkinCore';
import { EpubBuilder, EpubChapter, EpubMeta } from '../format/EpubBuilder';
import { ZipWriter } from '../format/ZipWriter';

/** 预览专用书名（位置记忆 Preferences 键后缀；书不入书架，不常态化）——ReaderPage3 消费同常量 */
export const SKIN_PREVIEW_BOOK_NAME: string = '皮肤预览·示例书';

/** VIP 预览模式标志（AppStorage；ReaderPage3 进场消费：信息窗顶部 + 预览包渲染） */
export const SKIN_PREVIEW_MODE_KEY: string = 'readerPreviewMode';

/** 上下滚动档位值（与 ReaderPage3.READ_MODE_SCROLL 同值；避免为常量引 1.2 万行文件） */
const READ_MODE_SCROLL: number = 2;

/**
 * 打开皮肤预览（唯一入口；面板与 VIP 弹窗共用）。
 * @param fixedLayout true = VIP 弹窗预览：上下动画 + 信息窗顶部 + 固定预览包
 * @returns 是否成功拉起阅读页
 */
export function openSkinPreviewBook(ctx: common.UIAbilityContext, uiCtx: UIContext,
  fixedLayout: boolean): boolean {
  try {
    // ⚠️ 整段包 try/catch（2026-11-08 崩溃修复）：任何 fs 异常逃出回调 = JS_ERROR 杀进程
    const dir: string = ctx.filesDir + '/' + SKIN_PREVIEW_DIR;
    try {
      // 为什么不用 accessSync 判存在：SDK `@ohos.file.fs.d.ts:131` accessSync 不抛异常、
      // 返回 boolean ⇒ 「try accessSync + catch mkdir」守卫永远不进 catch（2026-11-08 踩过）。
      // 一律直接 mkdirSync(recursion) 并吞 EEXIST。
      fs.mkdirSync(dir, true);
    } catch (e) {
      // 已存在（EEXIST）视为成功
    }
    // 固定排布④（2026-11-16）：预览跃显素材出包到沙箱 —— 让预览走与用户自定义导入
    // 完全同一条「内容归一」渲染通路（SkinMedia.skinContentPixelMap 只吃 file://）。
    // 面板预览（fixedLayout=false）不需要：它用用户自己的素材。
    if (fixedLayout) {
      copyPreviewLean(ctx, dir);
    }
    // ── 示例书载体：EPUB（2026-11-16 换轨，治"预览页文字有问号"）────────────────
    // 真机取证链：
    //   ① 写盘回读 `same=true`（contentLen=1561 / size=4625 / backLen=1561 逐字符相等）
    //      ⇒ 文件本身没问题；
    //   ② 但解析后的段落里出现 **U+FFFD**（探针原文：`para=1 len=2 codes=fffd,fffd`、
    //      `para=2 len=7 codes=6728,5c4b,7684,7a97,5b50,91cc,fffd`），且**两种翻页档都一样**
    //      （仿真档同样是"第一章 山谷的清"被截断 + ◆）⇒ 坏在 ReaderKit 原生 txt 解析器，
    //      不在渲染层；
    //   ③ 同一台机上真实 EPUB 书籍的段落是干净的。
    // ⇒ 示例书改成**运行时生成 EPUB**（工程自带 `EpubBuilder`，docx/wps 导入就是这条路），
    //   绕开那条 txt 解析路径；正文进 `<p>`、章名进 `<h1>`，`ChapterNodes.splitHtmlNodes`
    //   与 `EngineLines` 的标题识别都按 HTML 语义走（不再靠猜"首行像不像章名"）。
    const epubPath: string = dir + '/sample.epub';
    const chapters: EpubChapter[] = [];
    const sample: SampleChapter[] = buildSampleChapters();
    for (let i = 0; i < sample.length; i++) {
      let body: string = '<h1>' + EpubBuilder.esc(sample[i].title) + '</h1>';
      for (let p = 0; p < sample[i].paras.length; p++) {
        body += '<p>' + EpubBuilder.esc(sample[i].paras[p]) + '</p>';
      }
      chapters.push({ title: sample[i].title, bodyHtml: body });
    }
    const zw: ZipWriter = EpubBuilder.open(epubPath);
    const meta: EpubMeta = {
      title: SKIN_PREVIEW_BOOK_NAME, author: '示例文本', language: 'zh'
    };
    EpubBuilder.finish(zw, meta, chapters, [], '');
    // 清位置记忆（ReaderPage3 进场按 `BookCurrentData_<书名>` 恢复进度）⇒ 每次从第一页开始
    PreferencesUtil.deleteSync('BookCurrentData_' + SKIN_PREVIEW_BOOK_NAME);
    if (fixedLayout) {
      // 固定排布①：上下动画 —— `ReaderMode_` 是**按书键**（ReaderPage3.loadReadMode），
      // 预写只影响这本示例书，不碰用户任何真实设置（先例：接续 continueFlipMode 覆盖）。
      PreferencesUtil.putSync('ReaderMode_' + SKIN_PREVIEW_BOOK_NAME, READ_MODE_SCROLL);
      // 固定排布②③：信息窗顶部 + 预览包渲染 —— ReaderPage3 进场读标志消费（书名匹配才生效）
      AppStorage.setOrCreate(SKIN_PREVIEW_MODE_KEY, true);
    } else {
      // 面板预览：**主动清标志**（防 VIP 预览崩溃后的残留标志把面板预览误染成固定排布）
      AppStorage.setOrCreate(SKIN_PREVIEW_MODE_KEY, false);
    }
    const book = new Books();
    book.bookUrl = epubPath;
    book.bookName = SKIN_PREVIEW_BOOK_NAME;
    book.author = '示例文本';
    book.bookGroup = 3;
    return ReaderEntry.open(uiCtx, book);
  } catch (e) {
    console.error('SkinPreviewBook: open failed: ' + String(e));
    return false;
  }
}

/**
 * 预览跃显素材出包（2026-11-16）：rawfile 的 `skins/<预览包id>/lean.png` 同步复制到沙箱。
 *
 * 为什么必须复制：跃显唯一的正确渲染口径是「裁透明边 + 内容最长边归一 48vp」
 * （`SkinMedia.skinContentPixelMap`，只接受 file:// 路径）；rawfile 相对路径会落到
 * `ReaderPage3.skinImgFit` 的方形 Cover 旧口径 ⇒ 横向的趴伏贴纸被裁成方块。
 *
 * 失败静默（不阻断预览）：副本缺失时 `SkinStore.previewSlotFor` 回落 rawfile 路径，
 * 预览仍出图，只是退回旧口径 —— 宁可降级也不能因为一张贴纸让预览打不开。
 * 每次进入都覆盖写 ⇒ 素材换版后自动跟上，不会吃到旧副本。
 */
function copyPreviewLean(ctx: common.UIAbilityContext, dir: string): void {
  const dst: string = dir + '/' + SKIN_PREVIEW_LEAN_FILE;
  try {
    // 同步读 rawfile：`getRawFileContentSync(path): Uint8Array`（SDK
    // `@ohos.resourceManager.d.ts`，@since 10，syscap Global.ResourceManager）
    const bytes: Uint8Array = ctx.resourceManager.getRawFileContentSync(
      'skins/' + SkinStore.PREVIEW_PACK_ID + '/' + SKIN_PREVIEW_LEAN_FILE);
    const buf: ArrayBuffer = new ArrayBuffer(bytes.byteLength);
    new Uint8Array(buf).set(bytes);
    const fd: number = fs.openSync(dst,
      fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC).fd;
    try {
      fs.writeSync(fd, buf);
    } finally {
      fs.closeSync(fd);
    }
  } catch (e) {
    console.warn('SkinPreviewBook: lean copy skipped: ' + String(e));
  }
}

/** 示例书的内部形态：章名 + 段数组（EPUB 生成与文本生成共用同一份原文） */
interface SampleChapter {
  title: string;
  paras: string[];
}

/**
 * 示例书原文（原创中性散文，无任何版权角色/文本）：三章 × 八段，约三千字 ⇒ 数页可翻。
 * 每次进入按时间轮转章序 ⇒ 内容随进入刷新。（2026-11-08 版原文，未改动；
 * 2026-11-16 只改了**载体**——从 txt 换成运行时生成的 EPUB，见 `openSkinPreviewBook` 注释）
 */
function buildSampleChapters(): SampleChapter[] {
  const ch1: string[] = [
    '清晨的光沿着山谷的脊线一点一点往下漫，先是照亮了最高处的那棵松，然后是半坡的灌木，最后才落到溪水边那片被夜露打湿的草地上。',
    '溪水不急，绕过几块圆润的青石，在低洼处积成一汪浅潭。潭底的沙被水流梳理出一道道细密的纹路，阳光穿过水面投下来，像另一层会晃动的网。',
    '鸟鸣从林子的深处传出来，一声接一声，彼此并不相扰。偶尔有风经过，树冠轻轻点头，把积攒了一夜的露水抖落下来，砸在厚厚的落叶上，几乎没有声音。',
    '一只灰色的野兔从灌木底下钻出来，在溪边停下，前爪立起，耳朵转动着听了很久，才低头饮水。水面漾开一圈一圈细小的波纹，慢慢推向岸边。',
    '远处的山脊上还挂着些许残雾，被阳光一点一点收走。雾散开的地方，露出更远的山，颜色一层比一层淡，最远的那一层几乎与天色融为一体。',
    '草地边缘立着一座旧木屋，屋檐下挂着一串风干的草药，随着风轻轻摆动。门前的石阶被岁月磨得温润，缝隙里钻出几株细小的草。',
    '这就是山谷里最寻常的一个清晨。没有故事发生，也没有故事结束，只有光、水、风和草木，各自按着各自的节奏，把一天慢慢铺展开来。',
    '太阳升高了一些，雾彻底散了。山谷亮堂起来，连影子都变得短促而清晰。新的一天从这里开始，安静得像一页刚翻开的书。'
  ];
  const ch2: string[] = [
    '夜是从山谷的底部升起来的。太阳落下去不久，阴影便顺着山坡往上爬，先是吞掉了溪水，再吞掉半坡的灌木，最后只剩下最高的那道山脊，还亮着最后一抹橙色。',
    '木屋的窗子里亮起一盏灯。灯光不亮，昏黄的一小团，把窗纸照得像一枚温暖的月亮。在无边的夜色里，这一点光显得格外固执。',
    '灯下坐着一个人，手里摊开一本旧书。书页已经发脆，边角卷了起来，扉页上有一行褪色的钢笔字。他读得很慢，读到喜欢的句子，就用指甲在页边轻轻掐一道痕。',
    '灯芯偶尔爆出一朵小小的灯花，把书页上的字照亮一瞬。夜风从门缝里挤进来，灯光伏低了一下，又慢慢站直。影子在墙上晃了晃，像另一个也在读书的人。',
    '山谷的夜并不安静。溪水一直在说，风一直在走，远处偶尔传来一两声夜鸟的啼叫，短促而清脆，像谁在黑暗里轻轻叩门。',
    '读累了，他合上书，把灯芯捻小了一些。屋子暗下来，反而觉得夜更亮了——从窗缝里望出去，星星一颗一颗地钉在天上，密得像另一座山谷。',
    '他想起白天那只溪边饮水的野兔，想起被露水压弯的草叶。这些东西此刻都藏进同一片夜里，与他共享着同一场黑暗，同一些星星。',
    '灯油将尽的时候，他吹熄了灯。黑暗漫上来，却并不吓人。他在黑暗里躺下，听着溪水，慢慢睡着了。明天，山谷还会照旧醒来。'
  ];
  const ch3: string[] = [
    '书是最便宜的远行。一页纸翻开，就能离开自己的屋子，走到几百年前的渡口，或者几千里外的雪山，而不必向任何人辞行。',
    '有人用一生走一条河，把两岸的灯火写进书里；有人足不出户，却在纸上修起一座又一座城。山河被笔尖驯服，装订成册，排在架上，安静得像一队待命的士兵。',
    '读到好句子的时候，人会不自觉地停下来，把那一句在心里再走一遍。好的句子像好走的山路，一步一步都不费膝盖，却能把人送到很高的地方去。',
    '纸上的山河也会褪色。有些书读了很多遍，字还是那些字，山河却换了一副面貌——不是书变了，是读的人走过了自己的路，再回头时，眼睛里多了别的东西。',
    '所以旧书值得重读。同一本书记下的山河，年轻时读是风景，中年读是往来，再往后读，读到的多半是自己。',
    '灯下的夜，山谷的晨，溪边的野兔与天上的星——都被收进这一册薄薄的纸里。读书的人与写书的人隔着漫长的岁月互不相识，却在同一行文字上碰了杯。',
    '合上书，窗外仍是那座山谷。纸上走过的千万里，最后都要回到自己的屋檐下。可是有什么东西不一样了——像溪水绕过青石，再回来时，已经带着上游的花香。',
    '这便是阅读的全部秘密：它许诺的从来不是远方，而是另一种注视自己生活的方式。山河在纸上，也在窗外，而读者在中间，把两边轻轻缝合。'
  ];
  // 按进入时刻轮转章序（0/1/2）⇒ 内容随进入刷新
  const rot: number = Math.floor(Date.now() / 60000) % 3;
  const blocks: string[][] = [ch1, ch2, ch3];
  const out: SampleChapter[] = [];
  for (let i = 0; i < 3; i++) {
    out.push({
      title: '第' + ['一', '二', '三'][i] + '章 '
        + ['山谷的清晨', '长夜与灯', '纸上的山河'][(rot + i) % 3],
      paras: blocks[(rot + i) % 3]
    });
  }
  return out;
}
