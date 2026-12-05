/**
 * Edge-TTS 协议客户端（与 PC 版 ColorTxt voiceReadEdgeTts.ts / 真机验证过的 arkreader2 逐字对齐）。
 * 端点/签名/请求头/两帧/二进制帧解析 —— 协议参数全部常量化（微软调整时只改这里）。
 * 返回：mp3 ArrayBuffer + 词表（WordBoundary，100ns→ms）。
 *
 * ⚠️ **端点已于 2026-10-12 迁移**（微软把 Edge 朗读换成新 host）：
 *    合成端点 = `EDGE_URL_PRIMARY`（api.msedgeservices.com），旧的 `EDGE_URL_LEGACY` 保留作自动降级备用。
 *    改动原因 / 自动选 host 策略 / 一键回退方式 / 验证点 ⇒ 见文件内 **[EDGE-HOST-MIGRATION]** 注释块。
 *    改本文件前请先读那一段，尤其是「不要动 EDGE_TOKEN / EDGE_GEC_VERSION / computeSecMsGec」这条。
 */
import { webSocket } from '@kit.NetworkKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { langOfVoice } from './EdgeVoices';

const DOMAIN = 0x0001;
const TAG = 'EdgeTts';

// ---- 协议常量（可随微软调整更新） ----
// ⚠️ 这四个常量目前是**硬编码**：微软一改校验，就得改代码 → 打包 → 提审 → 等用户更新。
//    下方的 [TODO-EDGE-PARAMS] 记录了「改成可更新参数」的完整方案。
//    **现在不做**（2026-10-08 用户拍板：迟早要用，但不是现在）——真失效时照它做即可。
const EDGE_TOKEN = '6A5AA1D4EAFF4E9FB37E23D68491D6F4';
const EDGE_GEC_VERSION = '1-143.0.3650.75';
const EDGE_UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0';
const EDGE_ORIGIN = 'chrome-extension://jdiccldimpdaibmpdkjnbmckianbfold';
// ── 合成端点（2026-10-12 微软端迁移，见下方 [EDGE-HOST-MIGRATION]）──────────────
// 主用 = 新 host（Edge 155 的正式端点，接受旧 token 与旧 GEC 版本）；
// 备用 = 旧 host（历史上一直可用，留作一键回退 / 万一新 host 也调整）。
const EDGE_URL_PRIMARY =
  'wss://api.msedgeservices.com/tts/cognitiveservices/websocket/v1';
const EDGE_URL_LEGACY =
  'wss://speech.platform.bing.com/consumer/speech/synthesize/readaloud/edge/v1';

/**
 * ── [EDGE-HOST-MIGRATION] 端点迁移（2026-10-12 实证）────────────────────────────
 *
 * ── 现象 ────────────────────────────────────────────────────────────────────
 * 真机日志（`docs/日志.md`）：`ws upgrade response not 101` 21 次 / `synth fail 连接错误` 21 次
 * ⇒ 合成 100% 失败。本机独立复现（复刻本文件 computeSecMsGec 后做真实握手）：
 *   legacy host => 403，新 host + 旧 token/version => **101 成功 + 12528B MP3 真实出声**。
 *
 * ── 根因（上游 rany2/edge-tts#490 / PR #491 原文）──────────────────────────────
 * "Since October 2026 `speech.platform.bing.com` answers the synthesis WebSocket with
 *  403 in many countries, and since 12 October in the US too. Microsoft Edge 155
 *  synthesizes through `api.msedgeservices.com/tts/cognitiveservices/websocket/v1`.
 *  That host also accepts the legacy token given as `Ocp-Apim-Subscription-Key`,
 *  with the legacy `Sec-MS-GEC` and `Sec-MS-GEC-Version`."
 * ⇒ **只换 host + 改参数名**；`EDGE_TOKEN` / `EDGE_GEC_VERSION` / `computeSecMsGec()`
 *    **全部保持 v1 不变**（已实测在新 host 上有效）。音色列表仍在旧 host（实测 200，别改）。
 *
 * ── 自动选 host（用户 2026-10-12 拍板：自动、优先新宿主、旧的尽量保留备用）──────────
 * 不做 UI 开关。策略：**新 host 优先**；若它握手即失败（网络级哨兵错误），
 * 本进程内自动降级到旧 host 再试一次，并把结果缓存到 `hostChoice`，
 * 后续块直接走选定的那个，避免每块都白试一次。
 * 两个 host 都不行 ⇒ 正常抛错 ⇒ 上层（TtsEngine）走既有重试/静音垫片，行为不变。
 *
 * ── 回退方式（一键）──────────────────────────────────────────────────────────
 * · 想强制固定用某一个：把 `EDGE_HOST_AUTO` 改成 false，并设 `EDGE_HOST_FORCE_LEGACY`
 *   （true=只用旧 host / false=只用新 host）。
 * · 想彻底回到迁移前：EDGE_HOST_AUTO=false + EDGE_HOST_FORCE_LEGACY=true
 *   ⇒ 与 2026-10-12 之前的行为逐字一致。
 *
 * ── 验证点 ──────────────────────────────────────────────────────────────────
 * 真机听一段 → 日志应出现 `synth ok mp3=…` 且不再有 `ws upgrade response not 101`；
 * 若出现 `edge host fallback -> legacy (…)` 表示新 host 当时不可用、已自动降级。
 */
const EDGE_HOST_AUTO: boolean = true;
/** 仅当 EDGE_HOST_AUTO=false 时有意义：true=只用旧 host，false=只用新 host */
const EDGE_HOST_FORCE_LEGACY: boolean = false;

/** 本进程内的 host 选择（null = 尚未确定；确定后不再每块重试探测） */
let hostChoice: number = 0; // 0=未定 1=新host 2=旧host
const CONNECT_TIMEOUT_MS = 15000;
/** 旧的固定 30 秒总超时 —— 仅 `EDGE_COMPLETE_ONLY=false` 的回退路径沿用 */
const TURN_TIMEOUT_MS_LEGACY: number = 30000;
/**
 * ── 完整性铁律（2026-12-05，用户真机 A/B 实锤）──────────────────────────────
 * **true = 只有收到 `turn.end` 的结果才算成功。** 超时 / 连接被关 / 链路报错时
 * 已收到的半截音频一律**丢弃**（抛错，由 `TtsEngine.doSynth` 重试），绝不交给上层。
 * `false` = 旧行为（逐字保留）：`finish()` 只要 `mp3Len > 0` 就按成功返回。
 *
 * 为什么必须改：用户实测某一段「每次都在同一个字跳到下一段」，点「从此处听书」
 * 仍在同一处跳；**换个音色就不跳、换回原音色又跳**。缓存键含音色
 * （`TtsEngine.cachePathFor`），换音色 = 强制重合成 ⇒ 那一段在磁盘缓存里的音频
 * 本身就是残缺的。残缺来源就是这里旧的「有多少算多少」；而 `TtsEngine.ensureSynth`
 * 命中磁盘缓存时直接复用、不打日志 ⇒ 一次偶发的超时/断连被**永久固化**，
 * 缓存越大积得越多（「经年累月的缓存」）。
 *
 * 排除过程（同轮取证，说明为什么只改这里）：
 *  · 真实 Edge 词表 × 本工程拼接算法，27 种文本 0 词错位 / 0 语音被吃；
 *  · 三份真机日志 364 次原生解码全部完整（PCM÷喂入 ≈ 8.0）；
 *  · 352 块逐块核对写入次数全部写满。
 * ⇒ **完整合成出来的音频一定会被完整读完**，残缺只可能在入库这一刻产生。
 *
 * 超时为什么随文本长度走（旧的一刀切 30 秒）：Edge 是**服务端先合成、再下发**，
 * 等待时长与字数近似线性 —— 电脑实测 50 字 2.9s / 400 字 11.5s；手机熄屏实测单次
 * 最长 27.57s（`_dsh_shots/2026-11-24-tts-verify/round2_live.log` 00:12:55，只有 5KB
 * 音频）；且一个 128KB 块的 229 次收包全落在同一个 0.5s 窗口内
 * （`2026-11-25-tts-repeat/live.log` 08:53:11）。固定 30 秒既会把「合法的慢」误判成
 * 失败，又正好可能把长块切在中段。
 *
 * 回退：`EDGE_COMPLETE_ONLY = false` ⇒ 成功判定、超时取值、日志口径全部回到旧行为。
 */
const EDGE_COMPLETE_ONLY: boolean = true;
/** 新路径：单次合成总时长上限 = 基础 + 每字 × 字数，再封顶 */
const TURN_BASE_MS: number = 45000;
const TURN_PER_CHAR_MS: number = 100;
const TURN_CAP_MAX_MS: number = 120000;
/**
 * 连接被关 / 链路报错后的宽限期：已有音频时先不 `off('message')`，等这一小会儿，
 * 让线路上已到的尾帧与 `turn.end` 先落地，再决定成功还是丢弃。
 */
const CLOSE_GRACE_MS: number = 400;

/**
 * ── [TODO-EDGE-PARAMS] 协议常量「可更新化」改造（**暂不实施**，2026-10-08 记录）──────
 *
 * ── 一、为什么要做：失效是**必然**，不是可能 ──────────────────────────────────
 * · 上面四个常量全部**写死在本文件**。其中 `EDGE_GEC_VERSION`('1-143.0.3650.75') 与
 *   `EDGE_UA` 里的 'Edg/143.0.0.0' 绑的是**某一个 Edge 版本号**；微软推进版本、
 *   或调整 Sec-MS-GEC 风控时，这几个值会**一起失效 ⇒ 全量用户 403**。
 *   而本工程**没有服务端**可下发新值 ⇒ 唯一的修法是改代码走完整发版。
 * · 外部前例（同类实现，均已确认）：
 *   - rany2/edge-tts#458（2026-01-20 建）："Today I started gettinh the below:
 *     WSServerHandshakeError: 403, message='Invalid response status'"
 *     ⇒ 特征是**某一天起全量失效**，不是渐变。
 *     https://github.com/rany2/edge-tts/issues/458
 *   - hrygo/hotplex#294（2026-05-07）："does not implement the Sec-MS-GEC token
 *     authentication **now required** by Microsoft's Edge TTS WebSocket endpoint …
 *     Microsoft **tightened access controls**" ⇒ 微软已经收紧过一次，把一整批
 *     实现同时打挂；修法就是"实现 Sec-MS-GEC + 伪造 Edge 头"——正是本文件在做的事。
 *     https://github.com/hrygo/hotplex/issues/294
 * · 第二类触发（个体性，非全量）：`computeSecMsGec()` 用 `Date.now()` 派生 token
 *   （本文件 :127-140，按 300s 取整）⇒ **用户设备时钟不对会持续 403**。
 *   【待验证】服务端容忍窗口多宽尚未实测。验证法：真机把系统时间改到 1 个月前，
 *   再合成一句；若立刻 403 即坐实（坐实后可用一次 HTTPS 响应的 `Date` 头校正时钟）。
 *
 * ── 二、怎么做（三步，按序）──────────────────────────────────────────────────
 * ① 参数外置：新增 `entry/src/main/resources/rawfile/edge_params.json`
 *      { "token": "...", "gecVersion": "...", "userAgent": "...", "origin": "..." }
 *    本文件把四个常量改为「默认值 + 运行时覆盖」：`let EDGE_PARAMS = DEFAULTS`，
 *    由 `applyEdgeParams(json)` 覆盖；**缺字段 / 解析失败一律保留默认值**
 *    ⇒ 天然可一键回退（删掉 rawfile 或让覆盖失效即回到今天的硬编码行为）。
 * ② 手动更新入口：设置页「听书 → 在线引擎」区块加一个**「检查引擎参数更新」**按钮，
 *    点击才去拉你自控域名上的同名 json，成功后连时间戳一起写 Preferences，重启生效。
 *    ⚠️ 手动触发是**产品选择**（少一个自动联网点、失败面更小、用户可预期），
 *    **不是合规限制** —— 2026-11-25 用户当面裁定：本应用**不再是**「单机应用」，
 *    该口径作废，此后不得再以它自居或约束任何设计。
 * ③ 失败兜底：拉取失败 / 校验不过 ⇒ 继续用 rawfile 默认值，
 *    **绝不因为"更新失败"而不出声**（听书链路不允许被参数更新阻断）。
 *
 * ── 三、为什么当时不做（2026-10-08 的判断）───────────────────────────────────
 * · 当时没坏；改造本身会引入新故障面（新联网点、新持久化键、新回退分支）；
 * · 真发生时照上面三步做即可，成本可控（半天量级）；
 * · 在此之前先做**更便宜、立刻降低伤害**的两件事（都在 TtsEngine.ets）：
 *   ① `activeEngineId()` 加「Edge 连续失败 N 次 ⇒ 回落 'local'」——
 *      现在它只看「是否解锁 + 用户选了什么」，**不看连通性**，
 *      所以微软一收紧，用户听到的是垫片环境音循环，而不是换个音色继续读；
 *   ② `TtsEngine.ets:1613` 的 toast「网络不佳，静音等待恢复…」在 403 场景是**错误归因**
 *      （网络其实是通的），应区分「网络不通」与「在线引擎不可用」。
 *
 * ── 三之补充：四天后就真的坏了（2026-10-12 实况回填）─────────────────────────
 * **本节的所有预测都兑现了**，且只用了 4 天 —— 2026-10-12 起旧 host 全量 403，
 * 真机表现与上面 ① 描述的一模一样（无限静音垫片 + 误导性的"网络不佳"文案）。
 * 实际处置（与当时设想**不完全相同**，后来人请注意差异）：
 *   · ✅ 做的是**换 host**（见本文件开头 [EDGE-HOST-MIGRATION]）——当时完全没预料到
 *        微软会**换端点**而不是只改风控参数；四步方案（参数外置到 rawfile）**至今未做**。
 *   · ✅ 上面 ② 已做：`TtsEngine.ets` 的新增 `isEngineUnavailable()` 已把
 *        「网络不通」与「在线引擎不可用」分开成两条 toast。
 *   · ❌ 上面 ① **明确不做**（2026-10-12 用户拍板）：本应用的引擎设计原则是
 *        **每个 TTS 引擎是独立分支、彼此不回落**；edge/ai 出问题一律**走静音垫片**，
 *        不回落本地 TTS。故 `activeEngineId()` 保持"纯配置判定、不看连通性"的原样。
 *        ⚠️ 后来人若想加回落，先推翻这条产品决策，别当成 bug 修。
 *
 * ⚠️ 另有一项**已知未解风险**（2026-10-12 记录，尚未发生）：新 host 对高频建连更敏感，
 *    上游社区报告过 429；本工程实测 27 次建连 **0 限流**，故暂不处理。
 *    若日后长书出现 429，思路是"把 429 纳入可重试 + 加长退避"，**不是**改连接复用
 *    （协议决定 `ConnectionId` 绑定单 turn，复用不可行，社区与官方实现均每 turn 一条连接）。
 *
 * ── 四、红线：本文件必须留在公开仓库（GPL-3.0，与"删不删"无关）─────────────────
 * HAP 里编入了本文件，按 GPL-3.0 §6 就必须向拿到 HAP 的人提供对应源码
 * （LICENSE:245-267，措辞是 "for **all the software in the product** that is
 * covered by this License"）⇒ 任何"挪进私有仓、只公开主仓"的做法**直接违规**，
 * 不是风险。要降低微软侧敞口只有两条路：继续公开，或从发行包彻底删除。
 */

export interface WordSpan {
  text: string;
  startMs: number;
  endMs: number;
}

export interface SynthResult {
  mp3: ArrayBuffer;
  words: WordSpan[];
}

/** 是否含 TTS 可朗读的实义字符（字母、数字、CJK 等），纯标点/符号直接跳过，避免 Edge 长时间重试 */
export function hasSpeakableText(s: string): boolean {
  const t = s.replace(/\s/g, '');
  if (t.length === 0) {
    return false;
  }
  return /[\u3400-\u9fff\u3040-\u30ffA-Za-z0-9]/.test(t);
}

function strToU8(s: string): Uint8Array {
  const enc = new util.TextEncoder();
  return enc.encodeInto(s);
}

function bytesHexUpper(bytes: Uint8Array): string {
  const HEX = '0123456789ABCDEF';
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += HEX.charAt((bytes[i] >> 4) & 0xF) + HEX.charAt(bytes[i] & 0xF);
  }
  return out;
}

function randomHex(len: number, upper: boolean): string {
  const HEX = '0123456789abcdef';
  let out = '';
  for (let i = 0; i < len; i++) {
    out += HEX.charAt(Math.floor(Math.random() * 16));
  }
  return upper ? out.toUpperCase() : out;
}

/** Sec-MS-GEC：SHA256(ticks100ns + TOKEN)，ticks = Windows纪元秒(5分钟槽)×1e7（整秒×1e7=追加7个0） */
async function computeSecMsGec(): Promise<string> {
  const unixSec = Math.floor(Date.now() / 1000);
  let ticks = unixSec + 11644473600;
  ticks = ticks - (ticks % 300);
  const payload = ticks.toString() + '0000000' + EDGE_TOKEN;
  try {
    const md = cryptoFramework.createMd('SHA256');
    await md.update({ data: strToU8(payload) });
    const blob = await md.digest();
    return bytesHexUpper(blob.data);
  } catch (e) {
    throw new Error(`Sec-MS-GEC 计算失败：${e instanceof Error ? e.message : String(e)}`);
  }
}

function escapeXml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&apos;');
}

/** 按参考实现拼帧：逐行 "Key: value\r\n"，末尾空行再跟 body */
function genMessage(headers: string[], content: string): string {
  let header = '';
  for (let i = 0; i < headers.length; i++) {
    header += headers[i] + '\r\n';
  }
  return `${header}\r\n${content}`;
}

/**
 * 从协议头块中取出 Path 值（小写）。
 * 必须按 "Key: value" 逐行解析：Edge 实际下发的是 `Path:audio`（冒号后无空格），
 * 用字面量 'path: audio' 去 indexOf 会永远匹配失败，导致音频帧/turn.end 全部被丢弃。
 */
function headerPath(head: string): string {
  const lines = head.split('\r\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const idx = line.indexOf(':');
    if (idx <= 0) {
      continue;
    }
    if (line.substring(0, idx).trim().toLowerCase() === 'path') {
      return line.substring(idx + 1).trim().toLowerCase();
    }
  }
  return '';
}

/** Edge 不接受的控制字符（与 PC 版一致，避免合成失败） */
function cleanForEdge(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const code = s.charCodeAt(i);
    if (code <= 8 || (code >= 11 && code <= 12) || (code >= 14 && code <= 31)) {
      out += ' ';
    } else {
      out += s.charAt(i);
    }
  }
  return out;
}

function buildSsml(text: string, voice: string, lang: string, rate: number,
  pitch: number): string {
  const ratePct = Math.round((rate - 1) * 100);
  const rateStr = (ratePct >= 0 ? '+' : '') + ratePct + '%';
  const pitchHz = Math.round((pitch - 1) * 50);
  const pitchStr = (pitchHz >= 0 ? '+' : '') + pitchHz + 'Hz';
  return `<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="${lang}">` +
    `<voice name="${voice}"><prosody rate="${rateStr}" pitch="${pitchStr}">` +
    `${escapeXml(cleanForEdge(text))}</prosody></voice></speak>`;
}

function buildHeaders(): Record<string, string> {
  const h: Record<string, string> = {
    'User-Agent': EDGE_UA,
    'Accept-Encoding': 'gzip, deflate, br, zstd',
    'Accept-Language': 'en-US,en;q=0.9',
    'Pragma': 'no-cache',
    'Cache-Control': 'no-cache',
    'Origin': EDGE_ORIGIN,
    'Cookie': `muid=${randomHex(32, true)};`
  };
  return h;
}

/**
 * 合成一段文本。返回 mp3 与词表。
 * 失败时抛 Error（调用方做重试/跳句）。
 */
/**
 * P1 功耗自检：本进程内累计建立的 WebSocket 连接数。
 * 现状是**每块音频新建一条连接**（`synthesizeOnce` 里 `webSocket.createWebSocket()`，
 * 结束 `ws.close()`），因此该计数 ≈ 音频块数。射频侧每约 7 秒被唤醒一次做 TCP+TLS 握手，
 * 是网络侧的主要能量开销来源。仅用于观察，不参与任何逻辑。
 */
let wsConnSeq: number = 0;

/**
 * 合成一段文本（对外入口）：按 [EDGE-HOST-MIGRATION] 自动选 host，并在握手级失败时
 * 自动降级到另一个 host 重试一次。失败时抛 Error（调用方做重试/静音垫片）。
 *
 * ⚠️ 「降级重试」只针对**整块全败**的情况，且**每个 host 每块至多试一次**：
 *    · 已确定 host（hostChoice≠0）：照旧只走选定的那个，**不做**额外重试
 *      （避免每块都白跑一次对手 host，拖慢听书起播）。
 *    · 未确定（hostChoice=0，本进程首批）：新 host 失败 ⇒ 立刻试旧 host；
 *      谁成功就把 hostChoice 定下来，后续所有块不再探测。
 * ⇒ 正常情况（新 host 可用）退化为**零额外开销**；异常时最多多花一次握手时间。
 */
export async function synthesizeOnce(text: string, voice: string, rate: number,
  pitch: number): Promise<SynthResult> {
  if (!hasSpeakableText(text)) {
    const empty: SynthResult = { mp3: new ArrayBuffer(0), words: [] };
    return empty;
  }
  const forced: boolean = !EDGE_HOST_AUTO;          // 手动固定 host：永不降级
  const decided: boolean = hostChoice !== 0;        // 本进程已定过 host
  try {
    const r = await synthViaHost(text, voice, rate, pitch);
    if (!forced && !decided) {
      hostChoice = hostChoice === 2 ? 2 : 1;        // 记下成功者
      hilog.info(DOMAIN, TAG, 'edge host decided -> %{public}s',
        hostChoice === 1 ? 'primary(msedgeservices)' : 'legacy(bing)');
    }
    return r;
  } catch (e) {
    const first = e instanceof Error ? e : new Error(String(e));
    // 只有「本进程还没定 host」且「允许自动」时才降级到另一个 host 重试一次
    if (forced || decided) {
      throw first;
    }
    const altIsPrimary: boolean = hostChoice === 2;  // 刚失败的是 legacy ⇒ 换 primary
    hostChoice = altIsPrimary ? 1 : 2;               // 临时指向对手 host 再试
    hilog.warn(DOMAIN, TAG, 'edge host fallback -> %{public}s (first err: %{public}s)',
      altIsPrimary ? 'primary(msedgeservices)' : 'legacy(bing)', first.message);
    try {
      const r2 = await synthViaHost(text, voice, rate, pitch);
      hilog.info(DOMAIN, TAG, 'edge host fallback OK -> %{public}s',
        hostChoice === 1 ? 'primary(msedgeservices)' : 'legacy(bing)');
      return r2;
    } catch (e2) {
      const second = e2 instanceof Error ? e2 : new Error(String(e2));
      // 两个 host 都不行 ⇒ 复位为"未定"，下次进来重新探测（避免一次网络抖动把进程钉死）
      hostChoice = 0;
      hilog.error(DOMAIN, TAG, 'edge both hosts failed: primary/legacy err=%{public}s | %{public}s',
        first.message, second.message);
      throw second;
    }
  }
}

/** 按当前 hostChoice 拼 URL 并走一次完整合成（内部实现，不做降级） */
async function synthViaHost(text: string, voice: string, rate: number,
  pitch: number): Promise<SynthResult> {
  let gec = '';
  try {
    gec = await computeSecMsGec();
  } catch (e) {
    throw e instanceof Error ? e : new Error(String(e));
  }
  const connId = randomHex(32, false);
  // ⚠️ 两个 host 的**密钥参数名不同**（上游 PR #491 原文，已实测）：
  //   新 host 用 `Ocp-Apim-Subscription-Key`，旧 host 用 `TrustedClientToken`，**值相同**。
  //   Sec-MS-GEC / Sec-MS-GEC-Version 两者一致，均走 v1（本文件不做 v2 算法）。
  const usePrimary: boolean = EDGE_HOST_AUTO
    ? hostChoice !== 2
    : !EDGE_HOST_FORCE_LEGACY;
  const host: string = usePrimary ? EDGE_URL_PRIMARY : EDGE_URL_LEGACY;
  const keyParam: string = usePrimary
    ? `Ocp-Apim-Subscription-Key=${EDGE_TOKEN}`
    : `TrustedClientToken=${EDGE_TOKEN}`;
  const url = `${host}?ConnectionId=${connId}&${keyParam}` +
    `&Sec-MS-GEC=${gec}&Sec-MS-GEC-Version=${EDGE_GEC_VERSION}`;
  wsConnSeq++;
  hilog.info(DOMAIN, TAG, 'power: ws connect #%{public}d (new socket per chunk)', wsConnSeq);
  const ws = webSocket.createWebSocket();
  let mp3Parts: Uint8Array[] = [];
  let mp3Len = 0;
  const words: WordSpan[] = [];
  let turnEnded = false;
  let errMsg = '';
  let lastResponse = '';
  /**
   * 本次 `finish()` 是否由**超时**触发（2026-12-02 新增，纯诊断）。
   *
   * ── 为什么必须区分 ────────────────────────────────────────────────────────
   * 旧实现在"30s 超时但已收到部分音频"时走的是**成功分支**，日志打
   * `synth ok mp3=…`，与真正收到 `turn.end` 的成功**完全无法区分**
   * （见下方 `finish()` 里 `mp3Len > 0` 分支）。
   * 后果：这种被**截断**的音频（块尾语音被解码器丢掉残帧）在日志里看起来一切正常，
   *   排查"听书偶尔少一段/卡一下"时会被彻底误导 —— 这是本次排查
   *   「几秒垫片/静音」时唯一可信的锚点，必须先把它变成可区分的。
   *
   * ⚠️ 2026-12-02 那一版只改日志不改行为；**2026-12-05 起行为也改了**：
   *    `EDGE_COMPLETE_ONLY=true` 时未收到 `turn.end` 的半截音频一律丢弃重试，
   *    不再走成功分支（根因与取证见 `EDGE_COMPLETE_ONLY` 注释）。
   */
  let timedOut = false;
  /** 只有收到 `Path:turn.end` 才置位 —— `EDGE_COMPLETE_ONLY` 下它是「成功」的唯一凭据 */
  let turnCompleted = false;
  /** 延迟收尾定时器（连接被关 / 报错后的宽限期），-1 = 无 */
  let closeGraceTimer: number = -1;

  return new Promise<SynthResult>((resolve: (r: SynthResult) => void,
    reject: (e: Error) => void) => {
    const finish = (): void => {
      if (turnEnded) {
        return;
      }
      turnEnded = true;
      if (closeGraceTimer !== -1) {
        clearTimeout(closeGraceTimer);
        closeGraceTimer = -1;
      }
      try {
        ws.off('message');
        ws.off('open');
        ws.off('close');
        ws.off('error');
      } catch (e) {
        // 忽略
      }
      try {
        // close() 返回 Promise：try/catch 抓不到它的 reject，必须直接挂 catch（审查发现）
        ws.close().catch((): void => {
          // 忽略关闭异常
        });
      } catch (e) {
        // 忽略
      }
      // 成功的唯一凭据 = 收到 turn.end。回退路径（EDGE_COMPLETE_ONLY=false）沿用旧的「有音频就算」
      const ok: boolean = mp3Len > 0 && (turnCompleted || !EDGE_COMPLETE_ONLY);
      if (ok) {
        const mp3 = new ArrayBuffer(mp3Len);
        const view = new Uint8Array(mp3);
        let off = 0;
        for (let i = 0; i < mp3Parts.length; i++) {
          view.set(mp3Parts[i], off);
          off += mp3Parts[i].length;
        }
        const result: SynthResult = { mp3: mp3, words: words };
        if (!turnCompleted) {
          // 只有回退路径（EDGE_COMPLETE_ONLY=false）会走到这里：保留 2026-12-02 的诊断口径 ——
          // 超时截断打 `synth partial(timeout)`，连接被关 / 报错但已有音频的仍打 `synth ok`
          if (timedOut) {
            hilog.warn(DOMAIN, TAG,
              'synth partial(timeout) mp3=%{public}dB words=%{public}d — 块尾可能被截断',
              mp3Len, words.length);
          } else {
            hilog.info(DOMAIN, TAG, 'synth ok mp3=%{public}dB words=%{public}d',
              mp3Len, words.length);
          }
        } else {
          hilog.info(DOMAIN, TAG, 'synth ok mp3=%{public}dB words=%{public}d',
            mp3Len, words.length);
        }
        resolve(result);
      } else {
        let reason: string = errMsg.length > 0
          ? errMsg
          : (lastResponse.length > 0 ? `服务返回：${lastResponse.substring(0, 200)}` : '无音频返回');
        if (!turnCompleted && mp3Len > 0) {
          // 半截音频丢弃 —— 这曾经是「同一处必跳」唯一的无声入口，必须留痕
          reason = `${reason}（未收到 turn.end）`;
          hilog.warn(DOMAIN, TAG,
            'synth discard: %{public}s — 已收 %{public}dB / %{public}d 词，未收到 turn.end，不采用',
            reason, mp3Len, words.length);
        } else {
          hilog.error(DOMAIN, TAG, 'synth fail %{public}s', reason);
        }
        reject(new Error(reason));
      }
    };
    /** 延迟收尾：连接被关 / 链路报错后留一小段宽限，让已在线路上的尾帧与 turn.end 先落地 */
    const finishSoon = (): void => {
      if (turnEnded || closeGraceTimer !== -1) {
        return;
      }
      closeGraceTimer = setTimeout((): void => {
        closeGraceTimer = -1;
        finish();
      }, CLOSE_GRACE_MS);
    };
    const timeoutId = setTimeout(() => {
      // 先打标记再 finish：finish() 里据此把日志打成 `synth partial(timeout)`
      timedOut = true;
      errMsg = '合成超时';
      finish();
    }, EDGE_COMPLETE_ONLY
      ? Math.min(TURN_CAP_MAX_MS, TURN_BASE_MS + TURN_PER_CHAR_MS * text.length)
      : TURN_TIMEOUT_MS_LEGACY);

    // 与 PC 版逐字对齐的帧构造：头顺序 Content-Type / Path / X-RequestId / X-Timestamp，
    // X-RequestId 直接用 ConnectionId，X-Timestamp 用 Date.toString() 不加 Z 后缀。
    const date = new Date().toString();
    // ArkTS 禁止无类型嵌套对象字面量，故直接按 PC 版的 JSON 结构拼串
    const configBody = '{"context":{"synthesis":{"audio":' +
      '{"metadataoptions":{"sentenceBoundaryEnabled":false,"wordBoundaryEnabled":true},' +
      '"outputFormat":"audio-24khz-48kbitrate-mono-mp3"}}}}';
    const configMsg = genMessage([
      'Content-Type: application/json; charset=utf-8',
      'Path: speech.config',
      `X-Timestamp: ${date}`
    ], configBody);
    const ssmlMsg = genMessage([
      'Content-Type: application/ssml+xml',
      'Path: ssml',
      `X-RequestId: ${connId}`,
      `X-Timestamp: ${date}`
    ], buildSsml(text, voice, langOfVoice(voice), rate, pitch));

    // 只在 open 时发送（与 PC 版一致）。真机实测：open 前发送的帧会被内核静默丢弃。
    let framesSent = false;
    const sendOnce = (): void => {
      if (turnEnded || framesSent) {
        return;
      }
      framesSent = true;
      ws.send(configMsg, (e1: Error | undefined) => {
        if (e1) {
          errMsg = `发送配置失败：${e1.message}`;
          clearTimeout(timeoutId);
          finish();
          return;
        }
        ws.send(ssmlMsg, (e2: Error | undefined) => {
          if (e2) {
            errMsg = `发送 ssml 失败：${e2.message}`;
            clearTimeout(timeoutId);
            finish();
          }
        });
      });
    };

    ws.on('open', () => {
      sendOnce();
    });

    ws.on('message', (_err: Error | undefined, value: string | ArrayBuffer) => {
      if (turnEnded) {
        return;
      }
      if (typeof value === 'string') {
        // 文本帧：按 Path 分发
        const sep = value.indexOf('\r\n\r\n');
        if (sep < 0) {
          return;
        }
        const path = headerPath(value.substring(0, sep));
        const body = value.substring(sep + 4);
        if (path === 'turn.end') {
          clearTimeout(timeoutId);
          turnCompleted = true;
          finish();
        } else if (path === 'response') {
          const t = body.trim();
          if (t.length > 0) {
            lastResponse = t;
          }
        } else if (path === 'audio.metadata') {
          try {
            const meta = JSON.parse(body) as Metadata;
            const items = meta.Metadata;
            for (let i = 0; i < items.length; i++) {
              if (items[i].Type === 'WordBoundary') {
                const d = items[i].Data;
                const startMs = d.Offset / 10000;
                const w: WordSpan = {
                  text: d.text.Text,
                  startMs: startMs,
                  endMs: startMs + d.Duration / 10000
                };
                words.push(w);
              }
            }
          } catch (e) {
            // 词表解析失败可容忍
          }
        }
      } else if (value instanceof ArrayBuffer) {
        // 二进制帧：2字节大端头长 + 头 + mp3
        if (value.byteLength < 2) {
          return;
        }
        const view = new DataView(value);
        const headLen = view.getUint16(0);
        if (value.byteLength < 2 + headLen) {
          return;
        }
        const headBytes = new Uint8Array(value, 2, headLen);
        if (headerPath(bytesToAscii(headBytes)) !== 'audio') {
          return;
        }
        const body = new Uint8Array(value, 2 + headLen, value.byteLength - 2 - headLen);
        if (body.length > 0) {
          mp3Parts.push(body);
          mp3Len += body.length;
        }
      }
    });

    ws.on('close', (_err: Error | undefined, value: Object) => {
      // 服务端主动断开（如 1002 协议错误）会带 reason，必须记下来定位根因
      let info = '';
      try {
        const v = value as webSocket.CloseResult;
        if (v !== undefined && v !== null) {
          info = `code=${v.code} reason=${v.reason}`;
        }
      } catch (e) {
        // 忽略
      }
      hilog.info(DOMAIN, TAG, 'ws closed %{public}s', info);
      if (!turnEnded) {
        if (info.length > 0) {
          errMsg = `连接被关闭(${info})`;
        }
        clearTimeout(timeoutId);
        if (EDGE_COMPLETE_ONLY && mp3Len > 0) {
          finishSoon(); // 已有音频：留宽限期等尾帧 / turn.end，再决定成功还是丢弃
        } else {
          finish();
        }
      }
    });
    ws.on('error', (err: Error | undefined) => {
      // 【T6-1 取证·纯增量，不改 errMsg 语义】
      // 官方 FAQ `faqs-network-132` 的原机日志里，error 回调对象形如 {"code":200,"data":"0"}；
      // 而错误码表 `errorcode-net-websocket` 中 `200` 一条覆盖 4 种原因
      // （连接建立失败 / 链路异常断开 / header 处理异常 / 系统内部异常）。
      // 这里把 code 一并落日志，便于与 hilog 里 NETSTACK 的
      // `lws callback reason is N` / `Lws client connection error ...` 对齐定位。
      const be = err as BusinessError;
      const code = be !== undefined && be.code !== undefined ? be.code : -1;
      hilog.error(DOMAIN, TAG, 'ws error code=%{public}d msg=%{public}s', code,
        err !== undefined && err.message !== undefined ? err.message : '');
      errMsg = err !== undefined && err.message !== undefined ? err.message : '连接错误';
      if (!turnEnded) {
        clearTimeout(timeoutId);
        if (EDGE_COMPLETE_ONLY && mp3Len > 0) {
          finishSoon(); // 同 close：已有音频时留宽限期
        } else {
          finish();
        }
      }
    });

    const connectTimeout = setTimeout(() => {
      errMsg = '连接超时';
      if (!turnEnded) {
        finish();
      }
    }, CONNECT_TIMEOUT_MS);

    const options: webSocket.WebSocketRequestOptions = { header: buildHeaders() };
    ws.connect(url, options, (err: Error | undefined) => {
      clearTimeout(connectTimeout);
      if (turnEnded) {
        return;
      }
      if (err) {
        errMsg = err.message !== undefined ? err.message : '握手失败';
        clearTimeout(timeoutId);
        finish();
        return;
      }
      // 连接请求已创建（不代表链路可用）；真正的发送在 on('open') 里
    });
  });
}

function bytesToAscii(bytes: Uint8Array): string {
  let out = '';
  for (let i = 0; i < bytes.length; i++) {
    out += String.fromCharCode(bytes[i]);
  }
  return out;
}

interface Metadata {
  Metadata: MetadataItem[];
}

interface MetadataItem {
  Type: string;
  Data: MetadataData;
}

interface MetadataData {
  Offset: number;
  Duration: number;
  text: MetadataText;
}

interface MetadataText {
  Text: string;
  Length: number;
}
