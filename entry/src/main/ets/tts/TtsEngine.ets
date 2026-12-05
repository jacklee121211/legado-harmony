/**
 * TTS 朗读引擎（对齐 PC 版管线：合成 → MP3 解码 → 标点停顿 PCM 拼接 → AudioRenderer 流播）。
 *
 * - 一条 run() 协程按"章 → 段"推进；pause/resume 只是播放器级操作，绝不重启协程；
 * - 800 字大块合成（请求数与 PC 一致），停顿在 PCM 内完成，零切换间隙；
 * - 面板"当前句"由 WordBoundary + 拼接后时间轴换算，句级更新；
 * - 只有 stop/seek 需要打断协程（sessionGen + abort）；
 * - 预取只预合成（写缓存），失败打日志不静默；AI 男女声识别每章一批。
 */
import { avSession as avSessionKit } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent, common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { bookParser } from '@kit.ReaderKit';
import { util } from '@kit.ArkTS';
import { synthesizeOnce, hasSpeakableText, WordSpan } from './EdgeTtsClient';
import { splitParagraphIntoSegments, splitSegmentsIntoChunks, SpeakSegment,
  CHUNK_MAX_UNITS } from './SentenceSplitter';
import { buildChapterNodes } from './ChapterNodes';
import { TtsPrefs } from './TtsPrefs';
import { classifyDialogueLabels, SpeakerItem, SpeakerKind, SpeakerLabel } from './TtsSpeaker';
import { applySpeakFilter, countMaskedChars, parseSpeakFilterText,
  SpeakFilterRuleLocal } from './SpeakFilter';
import { decodeMp3ToPcm, PcmDecodeResult } from './NativeDecoder';
import { synthesizeLocalWav, LOCAL_TTS_SAMPLE_RATE } from './LocalTtsClient';
// ── AI 听书（2026-10-09 新增）：用户自接入 TTS ────────────────────────────────
// 设计见 docs/ai-voice-read-plan-2026-10-09.md；实现全部自研（许可合规见其 §14）。
import { AiCancelToken, AiProviderMeta, AiSynthReq, AiSynthRes, AiTtsConfig, aiConfigFingerprint,
  aiPermanentDetail, isAiPermanentError
} from './ai/AiTtsTypes';
import { aiConfigReady, aiProviderMetaOf, aiSynthesize } from './ai/AiTtsProviders';
import { AiVoiceOption } from './ai/AiTtsTypes';
import { aiVoiceOptionsFor } from './ai/AiTtsVoices';import { AI_CANCELLED_MSG } from './ai/AiTtsHttp';
import { AI_TARGET_SAMPLE_RATE, parseWavPcm, shapePcmToTarget } from './PcmShape';
import { ListenUnlock } from '../common/utils/ListenUnlock';
import { computePausePoints, applyPauses, buildSentenceTimeline, buildLyricTimeline, lookupOrigMs,
  SentenceMark, SpliceResult, TimeMapEntry, chunkLooksTruncated, applyEdgeFade } from './PauseSplicer';
import { PcmPlayer, INTERRUPT_REBUILD_WHEN_STUCK } from './PcmPlayer';
import { loadAppIconCover } from './SessionCover';
import { PreferencesUtil } from '@pura/harmony-utils';
import MySetConstants from '../common/constants/MySetConstants';
// 2026-12-01 听书落盘：进度唯一写口（内存 + RDB 节流写 + Preferences 镜像）。
// ⚠️ 依赖方向：`ProgressStore` → `DbUtil` / `ReaderProgressIo`，**不反向依赖 TtsEngine**，
//   所以这里 import 不会造成循环。
import { ProgressStore } from '../common/reader/ProgressStore';
// 2026-12-05（书架听书配套）：无阅读页听书也要推进章级字段、刷新书架、计前台听书时长。
// 两者都不反向依赖 TtsEngine（已逐一 grep 核对），不成环。
import ReaderPorts, { ReaderBookSnapshot } from '../common/reader/ReaderPorts';
import ReadTimeRecorder from '../common/utils/ReadTimeRecorder';

const DOMAIN = 0x0001;
const TAG = 'TtsEngine';
/** 连续失败多少段后自动暂停 */
const FAIL_STREAK_PAUSE = 5;
/** 单章合成块上限，防御异常大章节。
 *  2026-12-05：300 → 2000。旧值 300 在对白多的长章里会命中（对白/旁白各算一块，
 *  实测 nodes=44 → chunks=66），超出的段落**不读且没有任何日志**，表现为
 *  「这一章后一部分直接跳到下一章」。命中上限时现在会打 warn。 */
const MAX_CHUNKS_PER_CHAPTER = 2000;
/**
 * ── 缓存完整性自检 + 按秒预取 + 真实余量垫片（2026-12-05，用户真机 A/B 实锤）────
 *
 * 根因与取证见 `EdgeTtsClient.EDGE_COMPLETE_ONLY` 注释，一句话：旧客户端把半截音频
 * 当成功入库，缓存命中时又不留日志 ⇒「这一段每次都在同一个字跳走」，换音色才好。
 * 修法分两层：源头不再入库半截（Edge 客户端）；存量坏缓存在**即将播放的那一刻**
 * 自检、发现残缺就删掉原地重合成（这里）。所以不需要「每次开播清空缓存」——
 * 那会把好缓存一起扔掉，让每次开播都重新等合成。
 *
 * 回退：下面各开关各改回 false 即回到改动前行为。
 */
/** 磁盘命中的历史缓存是否做完整性自检（`PauseSplicer.chunkLooksTruncated`） */
const CHUNK_INTEGRITY_CHECK: boolean = true;
/** 单块最多因残缺被修复几次（防死循环；正常 1 次） */
const CHUNK_REPAIR_MAX: number = 2;
/** 「既不是空块、又没有可播音频」时原地重试几次（历史上这里无日志直接跳块） */
const CHUNK_NOAUDIO_RETRY_MAX: number = 3;
/** 即时解码路径上的自检失败用这个消息通知 run() 原地重合成（不外显） */
const CHUNK_REPAIR_MSG: string = 'chunk cache truncated';
/**
 * 按秒预取：旧的「预取 4 块」在短段落的书里只攒出约 17 秒余量
 * （真机实测平均一块 4.3s、49% 不到 3s），而 Edge 单次延迟实测中位 3~6s、最长 27.57s
 * ⇒ 断供在算术上必然发生。改成「已排队的后续音频 ≥ 目标秒数」才算备够。
 * AI 引擎不适用（按字符计费，刻意只预取 `AI_PREFETCH_AHEAD` 块）。
 * 官方功耗口径「建议预加载不超过 5 个」（bpta-network-resources）：这里只是把未来
 * 60 秒内本来就要发的请求提前发出，总量不变；并发另有闸门 `MAX_SYNTH_IN_FLIGHT`。
 */
const PREFETCH_BY_SECONDS: boolean = true;
/** 预取目标：播放点之后已排队/在途的音频时长（秒） */
const PREFETCH_TARGET_SEC: number = 60;
/** 单次窗口最多向后看多少块（防御估算失真） */
const PREFETCH_MAX_CHUNKS: number = 40;
/** 估算单块音频时长用的语速（字/秒，rate=1.0 的中文）；只用于预取窗口，不参与播放 */
const EST_CHARS_PER_SEC: number = 4.5;
/** 换章预取：下一章先备好前几块（旧实现固定 2 块，日志里 3 次垫片全是换章后第 3 块） */
const NEXT_CHAPTER_HEAD_CHUNKS: number = 6;
/**
 * 预取并发闸门：同时在飞的合成请求数上限。电脑实测 Edge 端点约 15% 的连接在握手阶段
 * 就被拒（`ws error code=200`），请求越多撞上的次数越多；播放点自己的合成不受此限。
 */
const MAX_SYNTH_IN_FLIGHT: number = 3;
/**
 * 预取阶段「提前校验」的原生解码并发上限（见 `TtsEngine.verifyCachedEarly`）。
 * 真机教训（2026-12-06，`日志.md`）：自检只在播放点做时，判残缺后当场重合成要等
 * Edge 5~6 秒，坏段多的书听起来「每段都垫几秒」。改到预取窗口里做，修复就被遮住了。
 */
const EARLY_VERIFY_CONCURRENCY: number = 2;
/** `QueueChunk.verifyState`：0 = 未排 / 1 = 已排进提前校验队列 / 2 = 已查过 */
const VERIFY_NONE: number = 0;
const VERIFY_QUEUED: number = 1;
const VERIFY_DONE: number = 2;
/**
 * 缺口垫片按**真实余量**判定：sink 里还有超过 `PAD_SAFE_QUEUED_MS` 的真音频就不垫。
 * 旧实现按「写入尾部」判断 —— 熄屏后系统把 sink 缓冲放到 7000ms，写入领先播放好几秒，
 * 于是队列里还排着约 4 秒真音频时就开始垫（`2026-11-25-tts-repeat/live.log` 08:53:08）。
 * 垫片切片也从固定 2 秒改成 `PAD_GAP_SLICE_MS`，数据一到最多再垫 400ms。
 * 取不到播放位置时（返回 -1）自动退回旧的按时间判定。
 */
const PAD_BY_REAL_MARGIN: boolean = true;
const PAD_SAFE_QUEUED_MS: number = 800;
const PAD_GAP_SLICE_MS: number = 400;

/**
 * ── T1-B 长时任务安全生命周期开关 ────────────────────────────────────────
 * **当前 = `true`（2026-10-08 开启）**。
 *   开启原因（上架合规）：官方《Background Tasks Kit 接入规范》的**违规清单**逐字含
 *   「应用执行完规定场景的业务后，**未及时取消长时任务**」，而旧路径的竞态会让"撤销"被跳过
 *   ⇒ 残留一个长时任务（详见下方"旧实现的竞态"）。
 *   ⚠️ 旧值 `false` 的语义与竞态分析**全部保留在下方**；**任何异常把 `false` 改回来即完全回退**。
 *
 * （以下为原注释，逐字保留）**默认 false = 旧行为**（只用 `bgRunning` 做守卫）。后台/系统行为无法本地验证，
 * 故新路径默认关闭；真机验证通过后再改为 true。任何异常改回 false 即完全回退。
 *
 * **旧实现的竞态（代码级可证）**：
 *   `startBackground()` 的 `bgRunning = true` 写在 `startBackgroundRunning(...).then()` **里面**，
 *   即**异步完成后**才置位；而 `stopBackground()` 的守卫是 `if (!TtsEngine.bgRunning) return;`。
 *   ⇒ 在"启动链尚未落地"的窗口内调用 `stopBackground()`，会被**直接跳过**，
 *     随后 `bgRunning` 又被置为 `true` —— 应用**永久持有一个 AUDIO_PLAYBACK 长时任务**。
 *
 * **为什么必须修（官方原文）**：
 *   documentId `最佳实践/应用功耗优化/后台任务低功耗/后台软件资源合理使用/后台音频播放合理使用/bpta-reasonable-audio-playback-use`：
 *     "申请音频播放长时任务的应用退到后台后，**禁止不写入数据或写入静音数据等恶意行为**。"
 *     "**约束**：系统检测到应用后台行为时，将**挂起或清理应用**。"
 *   另 documentId `.../后台软件资源使用/standard-background-software` 同款表述。
 *
 * **新路径做法**：把整条启动链（`getWantAgent` + `startBackgroundRunning`）记进 `bgStarting`；
 *   `stopBackground()` 若发现启动仍在进行，则**等它落地后立刻取消**（无论成败），
 *   保证"停止"这一意图最终一定生效。
 *
 * 验证点（翻 true 后真机验证）：
 *  1. 播放后**立刻**停止 → 日志不应出现"长时任务残留"（可用 `devecocli log` 观察 backgroundTaskManager 相关日志），
 *     且退到后台后系统不再把应用视为持任务状态；
 *  2. 正常长时间后台朗读**不受影响**（不得出现播放中被挂起）；
 *  3. 自然读完（全书/定时章节数/睡眠定时）后长时任务确实被取消。
 */
const BG_TASK_SAFE_LIFECYCLE: boolean = true;

/**
 * ── T1-C1 长时任务「通知可见性」开关 ────────────────────────────────────────
 * **当前 = `true`（2026-10-08 开启）**。
 *   开启原因（上架合规 + 可观测性）：只有拿到 `notificationId` / `continuousTaskId`，
 *   才能在真机上判断"系统到底建没建长时任务通知"（旧重载拿不到，只能看系统的 `notification -1`）；
 *   同时为将来用 `stopBackgroundRunning(ctx, continuousTaskId)`（@since 21）**按 ID 精确撤销**铺路。
 *   ⚠️ **开启本开关的前提**：`startBackground()` 的新路径里必须保留
 *   `TtsEngine.registerBgTaskListeners();` —— 新路径是 `return startBackgroundRunning(...)`，
 *   **不会执行旧路径里的注册**，漏了就会丢 `continuousTaskSuspend`/`continuousTaskActive` 监听
 *   （`TTS_NET_RESILIENCE` 依赖它在系统唤醒后**立即探活**）。该调用已于 2026-10-08 一并补上。
 *   ⚠️ **任何异常把 `false` 改回来即完全回退**（旧重载行为逐字不变）。
 *
 * （以下为原注释，逐字保留）**默认 false = 旧行为**（`startBackgroundRunning(ctx, BackgroundMode.AUDIO_PLAYBACK, agent)`，
 * 返回 `Promise<void>`，**拿不到 notificationId**）。
 * 新路径改用返回 `ContinuousTaskNotification` 的重载，把 notificationId 打进日志。
 *
 * 官方 SDK 证据（真机 SDK，非 ohpm 缓存）：
 *   `D:\Program Files\Huawei\DevEco Studio\sdk\default\openharmony\ets\api\@ohos.resourceschedule.backgroundTaskManager.d.ts`
 *   - L771 `function startBackgroundRunning(context: Context, bgModes: string[], wantAgent: WantAgent): Promise<ContinuousTaskNotification>;`（@since 12）
 *   - L314/340 `interface ContinuousTaskNotification { ... notificationId: number; }`（@since 12）
 *     其中 notificationId 的字段说明原文为 "ID of the continuous-task notification."
 *   - L153「Continuous task ID. **The default value is -1.**」⇒ `-1` 系官方语义中的"未赋值/无效"哨兵
 *   - L764 `@throws { BusinessError } 9800006 - Notification verification failed for a continuous task.`
 *
 * 真机日志线索（`日志.md`，tag `C01711/...CONTINUOUS_TASK` 经官方 FAQ
 * `FAQ/程序框架/后台任务开发_Background_Tasks/如何查询后台任务中短时任务_长时任务_延迟任务_后台代理提醒相关的系统日志/faqs-background-tasks-9`
 * 确认即"长时任务"）：
 *   L988   23:03:10.241 `[StartBackgroundRunningExecuteCB:306] notification 42,  continuousTaskId 280`  → 锁屏 2 分 22 秒未被杀
 *   L12401 23:06:07.128 `[StartBackgroundRunningExecuteCB:306] notification -1,  continuousTaskId 281`  → 停止后仅 13 秒即再次申请
 *   L19502 23:53:05.901 `[StartBackgroundRunningExecuteCB:306] notification 43,  continuousTaskId 282`
 * 且本文件自身 `bg task err` / `wantAgent err` 在 `日志.md` 中**零命中** ⇒ 旧重载 Promise 成功返回、
 * `notification -1` 发生在系统内部，应用侧**不可见**。
 *
 * `bgModes` 取值证据（documentId `开发指南/Background_Tasks_Kit_后台任务开发服务/长时任务_ArkTS/continuous-task`，
 * 「表1 长时任务类型」：`AUDIO_PLAYBACK` 对应**配置项** `audioPlayback`）。
 *
 * 验证点（翻 true 后真机验证）：
 *  1. 日志应出现 `bg task started notificationId=<>=0 的数> taskId=<>=0 的数>`；
 *  2. 若翻 true 后拿到 `notificationId=-1`，说明系统确实没给通知（问题复现），需转向提交工单；
 *  3. 若拿到正数且后台不再被杀，则根因确认为"通知未创建"。
 * 任何异常改回 false 即完全回退（旧重载，行为逐字不变）。
 */
const BG_TASK_NOTIFICATION_AWARE: boolean = true;

/**
 * ── T1-C2 长时任务「重复申请最小间隔」保护 ──────────────────────────────────
 * **当前 = `true`（2026-10-08 开启）**。
 *   开启原因（上架合规）：官方《Background Tasks Kit 接入规范》的**违规清单**逐字含
 *   「**用户主动停止（通过删除长时任务通知、删除AVSession通知等方式）并取消长时任务后，
 *   立即再次申请长时任务。**」，而真机日志实测我们在停止后 **13.399 秒**就再次申请
 *   （`日志.md` L11011 → L12401）—— 已撞上该条。处罚口径：「严重影响：立刻在违规场景
 *   **禁止使用长时任务**」/「轻微影响：**7 个自然日内**完成整改并反馈」。
 *   ⚠️ 旧值 `false` = 旧行为（立即申请，不做任何延时）。**任何异常把 `false` 改回来即完全回退**。
 *   ⚠️ **已知代价（真机必验）**：距上次停止不足 `BG_TASK_MIN_RESTART_INTERVAL_MS` 时的重启会被
 *   **延后**，该窗口内**没有长时任务保护** ⇒ 若在窗口内立刻退后台/锁屏，可能被系统冻结。
 *   验证点见本块末尾第 2 条（"延时窗口内音频应正常播放（此时应用在前台，不依赖长时任务）"）。
 *
 * （以下为原注释，逐字保留）**默认 false = 旧行为**（立即申请，不做任何延时）。
 * 新路径：若距上次 `stopBackground()` 不足 `BG_TASK_MIN_RESTART_INTERVAL_MS`，
 * 则**延后**到间隔满足后再申请（而不是放弃申请——放弃会导致彻底没有后台保护）。
 *
 * 官方依据（documentId `开发指南/Background_Tasks_Kit_后台任务开发服务/Background_Tasks_Kit接入规范/bgtask-design-formula`，
 * 「长时任务使用基本原则」原文）：
 *   「**不得在用户主动停止（通过删除长时任务通知、删除AVSession通知等方式）并取消长时任务后，立即再次申请长时任务。**」
 *   「不得在系统检测到应用不合理使用长时任务，并取消/暂停长时任务后，立即再次申请长时任务。」
 * 真机日志对应：`日志.md` L11011 `23:05:54.527 [RequestStopBackgroundRunning:201] ... continuousTaskId: -1.`
 *   → L12401 `23:06:07.128`，间隔仅 **13.399 秒**。
 *
 * 验证点（翻 true 后真机验证）：
 *  1. 播放→停止→立刻再播放，日志应出现 `bg restart deferred <ms>`，且延时后才出现长时任务申请；
 *  2. 延时窗口内音频应正常播放（此时应用在前台，不依赖长时任务）；
 *  3. 正常"停止后隔很久再播"不受影响（间隔已满足，立即申请）。
 * 任何异常改回 false 即完全回退。
 */
const BG_TASK_RESTART_GUARD: boolean = true;
/** 最小重复申请间隔（毫秒）。取值依据：真机观测到的违规间隔为 13.399 秒，故取 15 秒留余量。 */
const BG_TASK_MIN_RESTART_INTERVAL_MS: number = 15000;

/**
 * ── 暂停释放长时任务（2026-10-08，用户拍板方案 b：折中）──────────────────────
 *
 * **行为**：用户**主动暂停**后，若一直没恢复，满 `PAUSE_BG_RELEASE_MS` 就**主动取消长时任务**
 * （播放状态仍保持 `paused`、AVSession 播控卡片**不销毁**）；用户恢复播放时若发现任务已释放，
 * 立即重新申请。`0` = **关闭（回到旧行为：暂停期间一直持有任务）**，一行即可回退。
 *
 * **官方依据**（`documentId 开发指南/Background_Tasks_Kit_后台任务开发服务/长时任务_ArkTS/continuous-task` 原文）：
 *   「应用按需求申请长时任务，当应用无需在后台运行（任务结束）时，要**及时主动取消**长时任务，
 *     否则应用退至后台会被系统挂起。**例如用户主动点击音乐暂停播放时，应用需及时取消对应的长时任务；
 *     用户再次点击音乐播放时，需重新申请长时任务。**」
 *   配合《Background Tasks Kit 接入规范》违规清单里的「未及时取消长时任务」/「恶意保活」两条。
 *
 * **为什么取 5 分钟而不是"暂停即取消"**（折中的理由）：
 *  ① 用户"暂停几秒~几分钟再继续"是最常见动作 —— 这段内不动任务，手感与旧行为**完全一致**；
 *  ② 5 分钟 ≫ `BG_TASK_MIN_RESTART_INTERVAL_MS`(15 s) ⇒ 恢复时**不会**撞 ③ 的"延后申请"，
 *     不会出现"恢复后十几秒没有保活"的窗口；
 *  ③ 只有"真的长时间不听了"才释放，既不长时间空占任务，也不影响正常使用。
 *
 * **只在用户主动暂停时武装**（`pause()`），**不**覆盖这些暂停路径（有意为之，代码里有各自注释）：
 *  · `pausedByNetwork`（断网暂停）：**此时应用仍在写垫片音频**（`TTS_SILENCE_KEEPALIVE`），
 *    释放任务反而会让垫片失去保活意义 ⇒ **绝不能释放**；
 *  · 系统打断（来电/其他应用抢占，`onInterrupted`/`onStopped` 直接 `setState('paused')`）：
 *    属系统行为，且系统会用 `SYSTEM_SUSPEND_AUDIO_PLAYBACK_NOT_RUNNING=6` 自行管控。
 *
 * **已知代价（真机必验，见 docs §8 的 V10）**：释放后应用在后台可能被系统冻结/回收，
 * 此时用户从**锁屏/耳机**点播放，恢复是否及时 ⇒ 需真机确认。
 */
const PAUSE_BG_RELEASE_MS: number = 5 * 60 * 1000;

/**
 * ── T2 网络韧性新路径（2026-09-24）：熄屏/后台听书「卡死不恢复」修复 ─────────
 * **true = 新路径已启用**（2026-09-25 经用户确认开启：真机实测旧路径"疯狂跳段后暂停"
 * 不符合需求，垫片方案为其指定替代；此前 false 默认导致 09-24 18:17 实测仍走旧路径）。
 * 旧行为（逐字保留在代码里，改回 false 即恢复）：doSynth 固定 3 次重试(250/500/750ms
 * 退避)、循环层合成失败即跳句(`i++`)、连续 5 次失败转 paused 后只等人工恢复。
 *
 * 真机日志证据（`C:\Users\Administrator\Downloads\1.md`，2026-09-24 16:02–16:29）：
 *  · 16:04:50→16:06:07 与 16:13:19→16:25:23 两处进程级冻结（XCollie 心跳分别落后
 *    50s/465s），第二处冻结时音频仍在写 PCM ⇒ 熄屏挂起把整条链路冻住；
 *  · 16:29:36 `synth fail #1: 连接错误` 后直接跳句（该块文本被无声丢弃）。
 *
 * 官方依据（原文）：
 *  · `开发指南/Background_Tasks_Kit_后台任务开发服务/长时任务_ArkTS/continuous-task`
 *    「应用申请AUDIO_PLAYBACK类型长时任务，退至后台时，如果设备没有有效音频播放，
 *    应用可能被系统冻结。」
 *    ⇒ underrun（缓冲耗尽）即触发冻结，只能靠**更深的合成预取**加厚安全垫。
 *  · `最佳实践/应用功耗优化/…/网络资源低功耗建议/bpta-network-resources`
 *    「建议预加载的片源数量不超过5个以优化功耗。」⇒ 预取深度取 4。
 *
 * 新路径内容（各子开关只在本常量为 true 时生效）：
 *  1. 预取 2 → `NET_PREFETCH_AHEAD`(4) 块；
 *  2. doSynth 重试 3 → `NET_RETRY_ATTEMPTS`(4) 次，退避 500ms 指数递增（覆盖
 *     link-down 场景 ~3.2s 的握手失败墙钟，旧 250/500ms 退避 3 次约 10s 即烧光）；
 *  3. 循环层失败**原地重试同一块**，不再跳句丢内容；
 *  4. 网络暂停后每 `NET_PAUSE_PROBE_MS`(30s) 自动探活，成功即自动续播
 *     （熄屏挂起期间定时器冻结无妨：唤醒后第一轮探活即接上）；
 *  5. 注册 `backgroundTaskManager.on('continuousTaskSuspend'/'continuousTaskActive')`
 *     （SDK @since 20，`SYSTEM_SUSPEND_AUDIO_PLAYBACK_NOT_RUNNING=6` 即本场景），
 *     挂起/激活落日志，激活时立即触发一次探活。
 *
 * 真机验证（2026-09-25 00:35，pid 59556，用户实测通过，日志 `Downloads/1.md`）：
 *  · 断网 ~00:35:35，doSynth 4 次指数退避烧完（~16s 抗抖窗口）后转网络暂停路径；
 *  · `synth fail #1` 首次失败即进静音垫片（不跳句）；恢复后从同一 chunk=4 续播；
 *  · 与 TTS_SILENCE_KEEPALIVE 协同的完整行为记录（垫片全程顶上、零挂起）见下一开关注释；
 *  · 正常网络下块间无新增停顿。
 * 尚待长时验证：断网 1 小时极限场景。
 * 任何异常改回 false 即完全回退（三个子行为全部回到旧路径）。
 */
const TTS_NET_RESILIENCE: boolean = true;
/** 新路径预取深度（含当前块的后续块数）。官方功耗口径 ≤5，取 4。 */
const NET_PREFETCH_AHEAD: number = 4;
/** 新路径 doSynth 重试次数（旧路径 3 次）。 */
const NET_RETRY_ATTEMPTS: number = 4;
/** 新路径网络暂停后的自动探活周期（毫秒）。 */
const NET_PAUSE_PROBE_MS: number = 30000;
/**
 * 距最近一次网络失败不足该窗口 ⇒ 播放点跳过 doSynth 重试、直接进垫片。
 * 依据（09:51 实测）：断网后预取失败即实锤，若等到播放点再走 doSynth 的
 * 4 次退避重试（~8s），期间"渲染器已空 + 应用退避睡眠"= 冻结窗口——熄屏下
 * 3 秒即被系统挂起（gap 31s，垫片音乐迟迟不起）。跳过后垫片在书排干的瞬间
 * （~0.3s）接上，渲染器永不为空；网络是否恢复交给垫片内探活检测。
 */
const NET_SKIP_RETRY_MS: number = 120000;

/**
 * ── A 类缺陷修复（2026-11-24 真机取证）：换章不再断流 ───────────────────────────
 *
 * **真机证据**（`_dsh_shots/2026-11-16-tts-chapter`，pid 17059，熄屏听书）
 *  · 23:04:59 换章 spine=190：上一块 23:04:59.733 → 新章首块 23:05:06.959 ⇒ **静默 7.23s**
 *  · 23:17:13 换章 spine=191：23:17:13.744 → 23:17:27.460 ⇒ **静默 13.72s**
 *    同一窗口里 5 条 WebSocket 同时于 13.993~13.996 起（4 条预取 + 1 条要播的），
 *    要播的那块**只有 4 个词 / 2.9 秒音频**，却最后回来（26.899），期间还吃了一次
 *    `ws error code=200` 重试；而 17 秒的长块 17.593 就回来了。
 *
 * **根因（三处，全部代码可证）**
 *  ① 没有跨章预取：`prefetch` 只在本章 `chunks` 内，越界直接 return ⇒ 下一章首块
 *     必须等上一章**彻底播干**之后才开始联网合成；
 *  ② 播放点排在预取之后：旧顺序是「先发 4 条预取 → 再 `ensureSynth(首块)`」
 *     ⇒ 5 条连接裸竞争，要播的那块**最后发起**；
 *  ③ Edge 引擎没有优先级泳道（`urgent` 只服务 AI）⇒ 没有任何机制保证"先保播放"。
 *
 * **修复（本组开关）**
 *  · `NEXT_CHAPTER_PREFETCH`：本章还剩 `NEXT_CHAPTER_PREFETCH_TAIL` 块时，把**下一章**
 *    整条队列建好 + 首块/次块合成&预解码 ⇒ 换章直接命中，缺口≈0；
 *  · `PLAY_POINT_FIRST`：播放点先发起合成，再发预取（改动仅"发起顺序"）；
 *  · `GAP_PAD`：万一首块仍未就绪，等超过 `GAP_PAD_START_MS` 就写垫片顶住缺口
 *    ⇒ 系统不会判"没有有效音频"（配合 PcmPlayer 的写看门狗，两次冻结的成因都堵住）。
 *
 * **一键回退**：三个常量各改回 false ⇒ 恢复到改动前行为（编译器会保留两条旧顺序分支）。
 *
 * ⚠️ AI 引擎同样启用跨章预取（用户 2026-11-24 明确要求"效果一致"）：
 *    代价是每章多 1 次首块合成调用（AI 按字符计费）。若只想给 Edge 用，
 *    把 `NEXT_CHAPTER_PREFETCH_AI` 改 false。
 */
const NEXT_CHAPTER_PREFETCH: boolean = true;
/** AI 引擎是否也做跨章预取（按字符计费 ⇒ 单独开关） */
const NEXT_CHAPTER_PREFETCH_AI: boolean = true;
/** 本章剩余多少块时开始预取下一章（2 块 ≈ 10~40 秒音频，足够覆盖解析+合成） */
const NEXT_CHAPTER_PREFETCH_TAIL: number = 2;
/** 播放点是否先于预取发起合成（治"5 条连接竞争"） */
const PLAY_POINT_FIRST: boolean = true;
/** 换章缺口是否用垫片顶住（治"系统判无有效音频 → 冻结"） */
const GAP_PAD: boolean = true;
/** 缺口超过该时长才开始垫（毫秒）。取 400：正常预取命中的缺口只有几十毫秒。 */
const GAP_PAD_START_MS: number = 400;
/** 垫片最多顶多久（毫秒）。超时让原有失败/探活逻辑接管（那里有完整文案与自愈）。 */
const GAP_PAD_MAX_MS: number = 30000;

/**
 * ── F4 网络失败重试退避（2026-09-29）：指数 0.5/1/2/4s → 0.3/0.6/1.2/2.4s ──────
 * 目的：**缩短探活一轮的墙钟**，从而缩短"网络已恢复但还没续播"的等待。
 *
 * 真机依据（`Downloads/2.md`，09-29 断网段 01:17:53 → 01:21:21）：
 *  · 20 轮 `silence keepalive: one probe round failed, keep padding`，间隔**不稳定**：
 *    多数 7.7~7.8s，但出现 6 次 13.8~14.3s（例：`01:18:09.453 → 01:18:23.756`）。
 *    原因正是 `doSynth` 内退避 7.5s（0.5+1+2+4）**叠加**实际握手墙钟（DNS NXDOMAIN 时
 *    NETSTACK 侧约 0.9~3.3s/次）⇒ 一轮最长可到 ~14s。
 *  · ⇒ 用户打开网络后，最坏情况要等**约 14 秒**才会重新出声。
 * 换成本数组后一轮退避 4.5s，同口径最长等待降到 ~6s 量级。
 *
 * 与旧路径的关系：`TTS_NET_RESILIENCE=false` 时仍走旧的 `250 * (attempt+1)`（250/500/750ms），
 * **旧行为逐字保留**，本常量只服务新路径。
 *
 * 回退：把 `NET_RETRY_BACKOFF_MS` 清空或改成长度 0 即回落旧公式（见 `doSynth` 分支）。
 */
const NET_RETRY_BACKOFF_MS: number[] = [300, 600, 1200, 2400];

/** 第 attempt 次失败后的退避时长。新路径查表（越界钳到末项），旧路径维持原公式。 */
function netRetryBackoffMs(attempt: number): number {
  if (!TTS_NET_RESILIENCE || NET_RETRY_BACKOFF_MS.length === 0) {
    return 250 * (attempt + 1);
  }
  const last: number = NET_RETRY_BACKOFF_MS.length - 1;
  return NET_RETRY_BACKOFF_MS[attempt > last ? last : attempt];
}

/**
 * ── AI 听书：预取深度与重试次数（2026-10-09）─────────────────────────────────
 * **为什么与 Edge 不同**：AI 是**按字符计费**的。Edge 的 `NET_PREFETCH_AHEAD=4` +
 * `NET_RETRY_ATTEMPTS=4` 意味着一次断网抖动可能把同一块文本重复计费 4 次、并提前
 * 预取 4 块（用户可能这几块根本不听）。⇒ AI 收敛为 **预取 2 / 重试 2**。
 * 回退：把这两个常量改成与 Edge 同值（4/4）即回到"与 Edge 一致"的行为。
 * 方案依据：docs/ai-voice-read-plan-2026-10-09.md §6.4（用户 2026-10-09 拍板采纳）。
 */
const AI_PREFETCH_AHEAD: number = 2;
const AI_RETRY_ATTEMPTS: number = 2;

/**
 * ── 预解码（把播放点的本地开销前移到预取阶段）2026-10-12 ────────────────────
 *
 * **true = 启用**（治「块间咔哒声」）；false = 完全回退到"播放点即时解码"旧行为。
 *
 * 问题（真机日志驱动，`docs/日志.md` 10:32:15~35）：
 *   预取原本**只做网络合成 + 落盘**，而「读盘 → 解码 → PcmShape 归一化 →
 *   computePausePoints → applyPauses 拼接 → 建时间轴」全部挤在**播放点**串行做。
 *   实测这段耗时 ≈ **147~152ms**：
 *     `10:32:17.965 chunk writeMs=1236`（第 1 块 1.36s 播完）
 *     `10:32:18.112 ai pcm samples=63382`（下一块 147ms 后才就绪）
 *   而系统播放缓冲**只有 20ms**（`PcmPlayer.ets:156-158`，真机 162/162 次
 *   `[GetBufferSize]Buffer size is 960`）⇒ 缓冲被抽干 ⇒ 硬件停在末采样值、
 *   下一块非零起跳 ⇒ **咔哒**。
 *
 * 为什么不是"加长淡入淡出"：淡入淡出只能让**起跳变缓**，消除不了 150ms 的
 *   **静默空档**本身。用户实测把斜坡从 2ms 加到 8ms 后"咔变小但仍在" —— 印证了
 *   这是**机制问题**（衔接时序），不是波形整形问题。
 *
 * 参考项目为何无此问题：它用 Web Audio **排播**（`src.start(startAt)`，
 *   `ColorTxt-main/src/renderer/src/services/voiceRead/voiceReadLinePlayer.ts:1826-1839`），
 *   `dashScheduledEnd` 累加 ⇒ 接缝采样级精确、空档结构上不存在。
 *   鸿蒙**没有** `AudioContext`（SDK `@ohos.multimedia.audio.d.ts` 仅推模式 `write()` /
 *   拉模式 `writeData`，且拉模式已被本工程实测否决，`PcmPlayer.ets:8-13`）
 *   ⇒ 无法照搬排播，只能靠「提前备好」逼近同样效果。
 *
 * 回退：改 false 即回到旧行为，无其它残留。
 */
const PREDECODE_AHEAD: boolean = true;
/**
 * AI 引擎的**单块上限**（单位制：CJK=2）——800 → 500（2026-10-10，真机延迟驱动）。
 * 依据：① 参考项目对非 Edge 引擎用的就是 500（`voiceReadTextChunks.ts:23-27`）；
 *      ② AI 无流式，**首块延迟 ∝ 单块字数**：用户实测"书中播放好久才出声"，
 *         日志里单块 `chars=181/103` 混合，最长单块 400 汉字（=800 单位）。
 * 回退：把本常量改成 800 即回到与 Edge 相同分块。
 */
const AI_CHUNK_MAX_UNITS: number = 500;
/**
 * 说话人识别的分批大小与上下文预算（2026-10-10 修复"一章只识别前 50 块"）。
 * · {@link SPEAKER_BATCH}：每批提交给 LLM 的对白块数（沿用原 50，批次间串行）；
 * · {@link SPEAKER_CTX_MAX_NODES}：单向最多扫多少节点（对齐参考项目 15 行的量级）；
 * · {@link SPEAKER_CTX_NODE_CHARS}：单节点限长，控制 prompt 体积与费用。
 */
const SPEAKER_BATCH: number = 50;
/**
 * 单章最多识别多少条对白（**成本护栏**，2026-10-10 加）。
 * 由来：识别改为后台后不再阻塞首声，但**调用次数**仍是 items/50 ——
 * 一章 500 条对白 = 10 次 LLM 调用。这里设上限并打日志，让成本**可见且可控**。
 * 超出部分回落默认对白音色（不会失声）。
 */
const SPEAKER_MAX_ITEMS: number = 300;
const SPEAKER_CTX_MAX_NODES: number = 8;
const SPEAKER_CTX_NODE_CHARS: number = 80;

/**
 * ── T2 子开关：网络失败时「静音垫片保活」（假水池 / silence padding）──────────
 * **true = 已启用**（2026-09-25 经用户确认；此前 false 默认导致 09-24 18:17 实测仍走
 * 旧路径"疯狂跳段后暂停"）。仅 TTS_NET_RESILIENCE=true 时生效。
 * 改回 false = 回到"paused + 30s 探活"次选路径（无垫片）。
 *
 * 原理：合成断供时不暂停渲染器，而是持续写入本地生成的全零 PCM（与 Edge 输出同采样率
 * 24000Hz）。系统"一致性校验"看到的是**数据流持续、渲染器 RUNNING** ⇒ 长时任务维持，
 * 进程不被冻结；网络恢复后块边界无缝切回真实音频。
 *
 * 官方依据（原文）：
 *  · `开发指南/…/长时任务_ArkTS/continuous-task`：「若音频在后台播放时被打断（例如：
 *    焦点打断），系统会自行检测并冻结或者取消长时任务。」——口径是**焦点/数据流**，
 *    全部公开文档未见"内容级静音检测"取消长时任务的条款。
 *  · `最佳实践/…/音乐播放场景低功耗规则/bpta-music-playback-scenarios`：「音乐类应用
 *    **静音时**关闭音效处理算法」「为了避免**静音播放**时冗余音效处理算法导致的快速
 *    耗电……」——官方将静音播放视为**合法、被预期的播放场景**（若静音=无效播放，
 *    不会存在此优化建议）。
 *  · 【真机验证：36s 通过，但 ~60s 校验识破（2026-09-25 两轮实测，pid 59556）】
 *    第一轮 00:35（垫 36s）：全程零挂起、恢复 3.3s ⇒ 通过。当时结论"已验证"**下早了**。
 *    第二轮 01:12（断网全程 2m19s，缓存播完 77s 后垫片接力）：垫片本身健康扛到 01:13:33，
 *    但进程在 ~01:13:35（**静音开始后 ~58-60s**）被系统冻结（2.md XCollie 心跳滞后 164s，
 *    日志停滞即冻结），亮屏进 app 才恢复（01:16:19）→ 恢复机制正常（4s 出声）。
 *    我们注册的监听抓到现行：`continuous task suspended id=40 reason=-1`（-1 非 SDK
 *    枚举值，系统内部码）；音频服务自身有静音监测日志（`ProcessVolumeData slient`）。
 *    ⇒ **结论：系统以 ~60s 周期校验「有效音频播放」，静音输出不被认账**——渲染器
 *    RUNNING + 数据流持续只能骗过校验间隙，骗不过校验本身。00:35 通过纯属时长
 *    （36s）短于校验周期。官方文档（continuous-task）只写"音频不在播放会被挂起"，
 *    未公开静音判定细节 ⇒ 纯静音垫片仅对 <~60s 的断网抖动有效。
 *    另：01:16:32 播控中心下发暂停命令（command 1）→ 暂停 + 后台 ~60s 后再次挂起
 *    （01:17:32）并静音流（01:17:38 SetMute）——与官方"暂停时应取消长时任务，否则
 *    系统会自行检测并冻结"一致，属预期行为。
 *
 * 设计约束：探活（ensureSynth 一轮 ~20s）必须与垫静音**并行**——串行探活的空窗会把
 * 熄屏缓冲（官方上限 10000ms）抽干，冻结照样发生。
 *
 * 功耗：静音为纯本地内存写入（无 TLS/无解码），低于 Edge TTS 路径；熄屏下数据写满
 * 缓冲后 CPU 照常休眠（官方低功耗口径）。可选优化：静音期间
 * `setAudioEffectMode(EFFECT_NONE)` 关闭音效算法（本轮未实现，保持改动最小）。
 *
 * 回退：改回 false 即回到"paused+探活"路径，无其他残留。
 */
const TTS_SILENCE_KEEPALIVE: boolean = true;

/**
 * ── 失败归因（2026-10-12 新增）：区分「网络不通」与「在线引擎不可用」────────────
 *
 * 由来（真机 + 上游实证）：2026-10 微软迁移 Edge 朗读合成端点，旧
 * `speech.platform.bing.com` 开始全量返回 403/握手失败。当时 toast 一律打
 * 「网络不佳，静音等待恢复…」——**归因完全错误**：网络是通的（音色列表接口同时刻
 * 仍返回 200），是**在线引擎本身不可用**，用户被误导去反复检查 WiFi。
 * 日志证据：`docs/日志.md` 21×`ws upgrade response not 101` 紧接
 * `silence keepalive start (net down)`。
 *
 * ⇒ 本函数把 Edge 客户端的失败消息归类，让 toast 说实话。
 *   判据（与 `EdgeTtsClient.ets` 实际抛出的 errMsg 取值一一对应）：
 *   · 「连接被关闭(...)」「服务返回：…」= 服务端明确拒绝 → **引擎不可用**
 *   · 「服务返回」里出现 4xx 字样 → 同上
 *   · 600xxx/403/404/429 之类字样 → 同上
 *   · 其余（连接超时/DNS/握手失败/发送失败）→ 按**网络问题**处理（维持旧文案）
 *
 * ⚠️ 这是**纯文案层**分类，不改变任何控制流（重试次数、垫片、探活全部不动）
 *    ⇒ 天然可一键回退：删掉本函数、把 toast 文案改回常量字符串即可。
 */
function isEngineUnavailable(err: string): boolean {
  if (err.indexOf('连接被关闭') >= 0) {
    return true;
  }
  if (err.indexOf('服务返回') >= 0) {
    return true;
  }
  // 服务端 4xx（403/404/429…）字样：改网络也没用
  if (/\b(4\d\d)\b/.test(err)) {
    return true;
  }
  return false;
}

/** 在线引擎不可用时的提示语（与"网络不佳"区分开，避免误导用户去修网络） */
const TOAST_ENGINE_DOWN: string = '在线语音暂不可用，静音等待恢复…';
/** 网络侧问题时的提示语（维持 2026-09 起的原文案） */
const TOAST_NET_DOWN: string = '网络不佳，静音等待恢复…';
/**
 * 静音垫片单块时长（秒）。短块 ⇒ 网络恢复后切换延迟 ≤ 该时长——**仅亮屏成立**
 * （亮屏渲染器缓冲 ~250ms）。熄屏下渲染器排队静音可达官方缓冲上限 10000ms，
 * 恢复后真实音频要排在队列静音之后 ⇒ 恢复延迟可达 ~10s（01:12 实测推断，
 * 【待真机确认】）。候选优化（未实现）：恢复成功瞬间 stop/flush 渲染器丢弃排队
 * 静音，把熄屏恢复延迟也压回秒级。
 */
const SILENCE_CHUNK_SEC: number = 2;

/**
 * ── T2 子开关：垫片改用「低音量可听噪声」而非纯静音（B1 实验，2026-09-25）────
 * **true = 已启用**（用户拍板 5% 幅度）。false = 纯静音——已被实测否决为"仅 ~60s 内有效"。
 *
 * 证据链（1.md/2.md，pid 59556）：
 *  · 音频服务对输出流逐缓冲做静音分类：`[ProcessVolumeData][RendererInClient] slient`
 *    ⇔ `not slien[t]`——垫纯静音被归为 slient；
 *  · 系统以 ~60s 周期校验 AUDIO_PLAYBACK「有效音频播放」，静音 ⇒ 挂起长时任务
 *    （`continuous task suspended id=40`，XCollie 心跳滞后 164s，亮屏才恢复）；
 *  · 非全零 PCM 翻转该分类 ⇒【真机已验证】(2026-09-25 01:59–02:04，pid 20834)：
 *    垫片启动后 79ms，音频服务日志实锤翻转——`slient 38frames change to not slient`
 *    (02:01:08.909)；此后 **206 秒垫片（26 轮探活）流持续 not slient、零分类回翻**
 *    （下一次翻转在垫片结束的过渡间隙，`not slient 10300frames change to slient`）。
 *    全程 `continuous task suspended` 0 次、XCollie 零滞后、无 ≥15s 空洞——对照纯静音
 *    轮 ~58s 即被挂起，本命题成立。恢复时序不变：OnOpen → synth ok 0.9s → 垫片收尾，
 *    同 chunk 续播。1 小时极限场景由该机制外推应成立（校验读的是流的持续可听态），
 *    如需盖章可拉长测。若嫌 5% 底噪偏响：分类口径实为"逐帧非全零"，幅度可降（2-3%
 *    理论上同样翻转），改 PAD_NOISE_LEVEL 即可。
 *
 * 合规面：强制阶梯（官方）只有挂起/冻结/静音流，无"封禁"；接入规范要求任务类型
 * 与实际行为一致——AUDIO_PLAYBACK + 在播音频（垫片内容）成立。功耗与纯静音完全
 * 相同（同写入同唤醒、零射频）。
 *
 * 听感：白噪过单极低通 ⇒ 柔和粉噪（近似远处风雨声），5% 幅度安静环境可闻不扰人。
 * 回退：改回 false = 纯静音垫片（60s 内抖动仍有效，无其他残留）。
 */
const TTS_PAD_AUDIBLE: boolean = true;
/** 垫片噪声幅度（满刻度比例）。5% ≈ -26dBFS；用户拍板取 5% 而非 2%（阈值未知，取稳）。 */
const PAD_NOISE_LEVEL: number = 0.05;

/**
 * ── T2 子开关：垫片自定义音频（rawfile/pad.mp3，2026-09-25）────────────────
 * **文件即开关**：rawfile/pad.mp3 存在 ⇒ 用它当垫片（用户已确认所选片段无静音段）；
 * 删除/缺失/解码失败 ⇒ 自动回退 TTS_PAD_AUDIBLE 粉噪 ⇒ 纯静音。三级自动降级。
 *
 * 自动处理链（对用户透明，任意来源 mp3 皆可）：
 *  立体声折叠 → 重采样 24k 单声道（与 TTS 输出一致，避免垫片⇄语音切换重建渲染器）
 *  → 软上限 60s 截断 → 峰值归一 PAD_CLIP_PEAK(15% FS) → 接缝 8ms 淡入淡出
 *  → 近零段扫描（仅告警，不混噪声底）。
 *
 * 【按用户要求：自定义片段不垫噪声底】此前垫 1.5% 底是为防安静段被音频服务按帧
 * 计数翻回 slient（2.md `not slient 10300frames change to slient` 实证）；用户选定
 * 的片段保证无静音 ⇒ 撤底垫。加载时扫描最长近零段并落日志：>200ms 告警（可能
 * 触发 slient 回翻 → ~60s 挂起），选材有坑日志立刻可见。
 * 8ms 接缝淡出经真机验证安全（206s/百次接缝零回翻，粉噪路径同款处理）。
 *
 * 选材建议：24k 单声道可省重采样；60s 内；首尾与内部避免大段安静（扫描会告警）。
 */
const PAD_CLIP_RAWFILE: string = 'pad.mp3';
/** 垫片片段峰值归一（满刻度比例）：任意来源 mp3 拉到同一响度。 */
const PAD_CLIP_PEAK: number = 0.15;
/** 近零段告警阈值（毫秒）：片段内连续低于 0.1% FS 的区间超过该值 ⇒ 日志告警。 */
const PAD_CLIP_SILENT_WARN_MS: number = 200;
/** 静音采样率：与 Edge 输出 `audio-24khz-48kbitrate-mono-mp3` 一致（渲染器匹配）。 */
const SILENCE_SAMPLE_RATE: number = 24000;

/**
 * ── F5 垫片素材时长上限（2026-09-29）：60s → 120s ────────────────────────────
 * 原上限 60s 会把素材**静默截断**。真机日志实证（`Downloads/2.md` 09-29 01:17:48）：
 *   `pad clip too long 60081.625000ms -> truncate 60s`
 * 用户素材实际 60081.6ms，**只差 81.6ms 就被砍掉尾部**。放宽到 120s 后该截断不再发生。
 *
 * 代价（内存）：24kHz × 单声道 × S16LE × 120s ≈ **5.76MB** Int16Array。
 * 一次性构建、全程缓存复用（`padSlices`），断网第二次起零成本。
 * 回退：改回 60 即恢复原行为。
 */
const PAD_CLIP_MAX_SEC: number = 120;

/**
 * ── F1 垫片 PCM 构建「主线程让出」间隔（2026-09-29，真机日志驱动）────────────
 * 数值 = 每次 `await sleep(0)` 之间处理的**样本数**。按 24k 输出样本计，
 * 16384 样本 ≈ 683ms 音频，单次同步片约 0.5~3ms，让出一次 ⇒ 主线程保持可响应。
 *
 * 为什么必须做 —— 真机物证（`Downloads/2.md`，09-29，pid 23297）：
 *  · `01:17:53.276 XCollie MainThread TraceCollector ... Duration Time: 11881 ms`
 *    `01:17:53.276 BlockMonitor event name: DecodeMp3, Duration Time: 11881 ms`
 *    ⇒ 垫片 PCM 处理把**主线程堵死 11.88 秒**；
 *  · `01:17:45.526 AppDfr ... THREAD_BLOCK_3S` + `NotifyAppFault:THREAD_BLOCK_3S`
 *    ⇒ 触发系统冻结告警（这正是"日常掉后台"的物证）；
 *  · `01:17:53.277 [DfxWriteInterval] write interval too long cost 13556`
 *    ⇒ 同期渲染器 13.5 秒没收到任何数据，音频彻底断流；
 *  · 断流区间内 `IncSoundData` **零命中**（该计数仅在"有声音数据"时打印）。
 *
 * 阻塞源：`pad.mp3` 的解码虽是异步 NAPI（`ttsdec.cpp:381 napi_queue_async_work`），
 * 但**解码之后的全部重活都是同步 ArkTS 大循环**——立体声折叠、线性重采样、
 * 峰值扫描、逐样本归一+淡入淡出、近零段扫描、切片。
 * 60s / 44.1kHz / 立体声素材 ⇒ 源样本 264.9 万，重采样后 144 万，多趟循环合计**数百万次迭代**，
 * 中间没有任何 `await` ⇒ 主线程完全不可响应。
 *
 * 本常量把上述每一趟循环都切成 ≤16384 样本的片，片间 `await TtsEngine.sleep(0)` 让出事件循环。
 * **计算结果逐位不变**（同样的输入→同样的输出），只改变调度，故无音频行为风险。
 * 让出总开销 ≈ (144万×4 + 265万)/16384 ≈ 515 次 × ~4ms ≈ 2s 墙钟（仅首次断网一次，之后走缓存）。
 *
 * ── 2026-09-29 第二次真机取证：16384 → 65536（熄屏后台定时器节流）──────────────
 * 新日志（`Downloads/2.md` 16:11:54–16:11:59，pid 36723，**锁屏 + 后台**）实测对比：
 *  · 亮屏前台（pid 4088，01:43:15）：`decodeMs=382 yieldMs=1208 wallMs=1607`，零冻结告警；
 *  · 熄屏后台（pid 36723，16:11:59）：`decodeMs=735 **yieldMs=4314** wallMs=5079`
 *    + `XCollie BlockMonitor event name: **uvLoopTask, Duration Time: 4146 ms**`
 *    + `AppDfr NotifyAppFault:THREAD_BLOCK_3S` + 额外的 `MAIN_THREAD_JANK_…txt`。
 * ⇒ 让出总耗时从 1.2s 涨到 4.3s：**515 次让出里至少有一次被系统压了 4.1 秒**
 *   （让出本身不阻塞，但熄屏后台下 `setTimeout(0)` 会被节流/延后，等效于一次 4.1s 停顿）。
 *   这不是 JS 大循环（已被切片到毫秒级），而是系统调度延迟。
 *
 * 对策：**减少让出次数**。65536 样本 ≈ 2.73 秒音频，单次最重的片（立体声折叠，
 * 65536 次读交错数组）约 2~3ms，仍远低于 XCollie 的 3s 阈值；
 * 让出次数 515 → ≈150 次，削减约 3.5 倍，被节流放大的机会同步减少。
 * 让出间隔 = 同步片耗时的上千倍，主线程可响应性不受影响。
 * 音频侧本就不受影响（垫片已由 F2 预热，实测断网前 19 秒即构建完毕）。
 *
 * 回退：设成 `Number.MAX_SAFE_INTEGER` 即等价于"永不切分"（回到旧的单趟大循环行为）；
 *       设回 16384 即回到本轮之前的取值。
 */
const PAD_BUILD_YIELD_SAMPLES: number = 65536;

/**
 * ── F1 辅助：垫片构建期间的让出点 ────────────────────────────────────────────
 * `setTimeout(0)` 归还事件循环（与 `TtsEngine.sleep` 同款实现，只是不引入类依赖）。
 * 每片处理 65536 个输出样本 ≈ 2.73 秒音频，最重的一趟同步耗时约 2~3ms，
 * 让出后主线程可正常处理输入/渲染/定时器。
 * ⚠️ 熄屏后台下 `setTimeout(0)` 本身可能被系统压到秒级（见上面 65536 的取证），
 *    故让出次数越少越好 —— 这是本常量取值偏大的唯一原因。
 */
async function padYield(): Promise<void> {
  await new Promise<void>((resolve: () => void): void => {
    setTimeout(resolve, 0);
  });
}

/**
 * ── T1-A4 AVSession 完整接入开关 ──────────────────────────────────────────
 * **默认 false = 旧行为**（只设 metadata + 注册 play/pause/stop）。
 * 系统播控行为无法本地验证，故新路径默认关闭；真机验证通过后再改为 true。
 * 任何异常改回 false 即完全回退。
 *
 * 官方依据（原文）：
 *  · 最佳实践 `最佳实践/音频和视频/音频播放系列开发实践/基于AudioRenderer播放PCM音频/bpta-playing-pcm-audio-based-audiorenderer`
 *    §接入播控中心：
 *      步骤 3：`this.aVSession.setLaunchAbility(agent);`
 *        （`wantAgentInfo` 用 `operationType: wantAgent.OperationType.START_ABILITIES`）
 *      步骤 4：注册 `on('play'|'pause'|'playNext'|'playPrevious'|'seek'|'setLoopMode'|'toggleFavorite')`
 *  · SDK `@ohos.multimedia.avsession.d.ts`：
 *      `:434 setLaunchAbility(ability: WantAgent): Promise<void>`
 *      `:897 on(type: 'playNext', callback: () => void): void`
 *      `:927 on(type: 'playPrevious', callback: () => void): void`
 *      `:1236 on(type: 'seek', callback: (time: number) => void): void`
 *      `:3443 AVPlaybackState.position?: PlaybackPosition`
 *      `:3542 interface PlaybackPosition { elapsedTime: number; updateTime: number; }`（单位 ms）
 *  · 官方 FAQ `faqs-avsession-15` 场景三：「应用未正确注册播控中心通知回调，
 *    或者未及时将应用状态上报播控中心，导致后台播放状态异常。」

 * **本轮只做两件语义无歧义的事**（其余见下方"不做"说明）：
 *  ① `setLaunchAbility` —— 从播控中心点按可拉起应用；
 *  ② `playNext` / `playPrevious` —— 映射到**下一章 / 上一章**（复用 `seekToChapter`，
 *     与面板 `ReaderPage3.ttsSeekChapter` **完全同逻辑**）。
 *
 * **本轮刻意不做（已在审计 §1 T1-A4 记录理由）**：
 *  - `duration`：TTS 是流式合成，**章的音频总时长事先不可知**；填一个估算值会让进度条撒谎。
 *  - `position` + `on('seek')`：官方 FAQ `faqs-avsession-2` 明确"进度显示和控制"需要
 *    **时长 + seek 回调**配套；缺 duration 时单报 position 无意义。
 *  - `setLoopMode` / `toggleFavorite`：与本应用语义不符。
 *
 * 验证点（翻 true 后真机验证）：
 *  1. 播控中心出现"上一首/下一首"按钮，点按能切章且**章节标题跟着变**；
 *  2. 退出应用后，从播控中心点按能**拉起应用**；
 *  3. 原有 播放/暂停/停止 三个按钮行为不变。
 */
const AVSESSION_FULL_CONTROL: boolean = false;

/**
 * ── 歌词前置留白（ms）：给每一句歌词预留 2s 提前量 ─────────────────────────
 *
 * 需求（用户口径 2026-10-08）：锁屏播放组件 / 下拉播控中心播放组件（横向滚动）与
 * 下拉左滑后的完整歌词页（竖向滚动）三处的歌词"太跟随语音"，每句开头没有留白，
 * 用户来不及看到句首几个字 ⇒ 每句前面加约 2s 留白，然后正常滚动。
 *
 * 机制（这三处是**同一份**歌词，改这一处三处同时生效）：
 *  三处都是系统组件，只消费 `AVMetadata.lyric`（标准 LRC），应用侧没有自绘歌词页
 *  （全工程搜索 `lyric` / `歌词` 仅命中本文件；`onSegment` 的唯一消费方是
 *   ReaderPage3 的朗读浮条，非歌词）。系统把 LRC 时间标签与**播放位置**对齐来决定
 *  当前高亮行，因此把标签整体提前 = 该行提前显示。
 *
 * 官方依据（原文）：
 *  · SDK `@ohos.multimedia.avsession.d.ts:3097-3102`
 *      `/** The lyric of the media, it should be in standard lyric format *\/` `lyric?: string;`
 *  · SDK 同文件 `:3050` `duration?: number;`
 *      「The duration of this media, **used to automatically calculate playback position**,
 *        described by milliseconds.」⇒ 两次位置上报之间，系统自己按秒推进播放位置
 *      （否则只靠换行推送，歌词行之间不会移动）。
 *  · SDK 同文件 `:3544-3558` `PlaybackPosition`
 *      `elapsedTime`「Elapsed time(position) of this media **set by the app**」
 *      `updateTime`「Record the system time when elapsedTime is set」⇒ 位置是
 *      「app 上报值 + 系统墙钟增量」，不会在两次上报之间跳变；因此**平移标签**就能
 *      整体平移高亮时刻。
 *  · 官方 FAQ（documentId `FAQ/音频和视频/音视频播控_AVSession/如何在播控中心显示歌词/
 *    faqs-avsession-5`）：「歌词格式必须为标准的lyric格式，其他格式不支持。」
 *
 * 为什么**不改** `pushSessionPosition` 的上报值：position 同时是进度条/投播的
 * 真实播放位置，把它整体加 2s 会让进度撒谎（官方 `:3050` 的语义是"位置"）。
 * 只要标签平移，系统墙钟（真实位置）穿过标签阈值的时刻就整体提前 2s。
 *
 * 取值：正值 = 提前（留白）；`0` = 只回退"提前量"这一项。
 *
 * ⚠️ **取值规则（血泪教训，2026-10-08 三轮真机）**：这是**统一平移**，行内进度会一起
 * 提前，所以留白**不能超过该行时长的 10~15%**。2s 用在 4~6s 的长句上还凑合（用户实测
 * "竖向非常完美、横向完全跟不上"），用在切短后 2~3s 的小句上会直接串行。
 * ⇒ 配合 `LRC_CLAUSE_SPLIT = true`（小句粒度）取 **400ms**：只够覆盖"换行动画 + 眼睛
 * 反应"，行内位移约 15%，肉眼几乎不可辨。
 * 若觉得竖向留白不够而加大它，横向会等比变差 —— 这是本组件物理上的取舍，不是参数没调好。
 *
 * ⚠️ 2026-10-08 真机结论（三轮，用于后续排障，别重复试）：
 *  ① 留白 0 + 只推 LRC：横向滚动与语音严格同步，但**长句句首看不到**（滚动窗口跟着语音跑）。
 *  ② 留白 2s + 只推 LRC：竖向列表"非常完美"，横向"完全跟不上"（行内进度一起前移 2s）。
 *  ③ 加推 `singleLyricText`（横向专属）：横向**确实吃这个字段**，但它是**整句硬替换、
 *     没有滚动过渡** ⇒ 用户实测"换句直接闪跳 + 进度不对齐"。⇒ 已默认关闭，
 *     横向必须走 LRC 通道才有平滑滚动。
 *
 * 已知边界：块是**按段**切的（`SentenceSplitter.CHUNK_MAX_UNITS=800`），某块的 LRC
 * 在该块起播时才追加推送（`playChunk` 内），所以**每段第一句**只能拿到 ≈0 的提前量。
 */
const LRC_LEAD_MS: number = 400;

/**
 * ── 歌词行按"小句"切分（句末标点 + 逗号类标点都断行）─────────────────────
 *
 * **默认 true**：这是"看不到句首几个字"的**根治手段**（原因与依据见
 * `PauseSplicer.buildLyricTimeline` 注释）。行短到能整行显示 ⇒ 横向组件不再需要
 * 跟着语音滚动 ⇒ 句首自然看得见，而且是"出现后停住、到下一小句再整体换掉"的
 * 观感（正是用户要的"出现时停留一下，然后再滚动"），且**不存在叠加**
 * （每行时间仍来自该小句真实朗读起点，绝对时间轴）。
 *
 * 回退：改 false ⇒ LRC 行回到句粒度（旧行为），只影响歌词，不影响朗读/浮条。
 */
const LRC_CLAUSE_SPLIT: boolean = true;

/**
 * LRC 标签最小间隔（ms）＝ `formatLrcTime` 的百分秒分辨率。
 * 官方原文（documentId `API参考/AVSession_Kit_音视频播控服务/ArkTS_API/
 * ohos_multimedia_avsession_媒体会话管理_/Interfaces_其他/arkts-apis-avsession-i`，
 * `AVMetadata` 表 `lyric` 行）：
 *   「说明：系统支持简单版的LRC格式（Simple LRC format）的歌词文本内容。当传入的歌词
 *     内容不规范（例如：**出现重复的时间戳**等），将导致**解析失败**，并在系统中显示异常。」
 * `LRC_LEAD_MS` 的 `max(0, …)` 夹取会让本章最前面一两句都变成 `[00:00.00]`（重复时间戳）
 * ⇒ 这里强制严格递增。
 */
const LRC_TAG_MIN_GAP_MS: number = 10;

/**
 * ── 横向（单行）歌词开关：给"副标题区域"那一行单独走无时间戳通道 ─────────────
 *
 * 为什么需要它（真机反馈 2026-10-08）：把 LRC 标签整体提前 2s 后，**竖向列表页非常完美**，
 * 但**横向组件完全对不上**。原因是两者的维度不同：
 *  · 竖向列表只消费"当前是哪一行"这一个维度 ⇒ 提前量 = 留白，正好；
 *  · 横向那一行还要算"这一行内的文本位置"（官方：播控中心"会自动按照进度，在副标题位置
 *    刷新显示"）⇒ 提前量把**行内位置**也一起推前了 2s。
 * 同一份 LRC 无法只提前其一 —— 所以横向改用 SDK 的另一个字段：
 *
 * `AVMetadata.singleLyricText`（`@since 17`）官方原文：
 *   「单条媒体歌词内容。应用需将歌词内容拼接为一个字符串传入（**不包含时间戳**）。」
 * 它没有时间轴 ⇒ 系统拿到的只是"现在要显示的这一句"，**不存在行内进度**，也就**不可能叠加**
 * （每次推送都是一次绝对赋值，不参与任何时间轴运算）。出现后它就停在那里（长句由系统自己
 * 决定是否滚动），到下一句再整体换掉 —— 正是"内容出现时停留一下，然后再换行"的效果。
 *
 * 官方还明确 `setAVMetadata` 是**按字段增量更新**的（同上文档 `AVMetadata` 表 `assetId` 行）：
 *   「若该属性维持不变，且不设置其他媒体元数据信息，那么将不会更新对应的媒体元数据信息。」
 * ⇒ 本函数只推 `{ assetId, singleLyricText }`，**不重推整章 LRC**，不会碰现在很好的竖向列表。
 *
 * 回退：`SINGLE_LINE_LYRIC = false` ⇒ 完全不调用 `setAVMetadata`，横向回到"只吃 LRC"的旧行为
 * （逐字不变，除了 `LRC_LEAD_MS` 的提前量）。
 *
 * ⚠️ **2026-10-08 真机实测：这条路已否决，默认 false。**
 * 横向组件确实吃 `singleLyricText`（推了之后立刻变了行为 ⇒ 字段被消费，本项**已证**），
 * 但它的表现是**整句硬替换、没有横向滚动过渡**，用户实测原话：
 *   「换句，直接闪跳，然后进度不对齐，总之不对……不符合人性化」
 * ⇒ 横向组件只有走 LRC（有 tag + 位置 → 有滚动过渡）才是平滑的。
 * 代码保留（不删）以便后续再验证或换用法，但**默认关闭**。
 */
const SINGLE_LINE_LYRIC: boolean = false;

/**
 * 横向单行歌词的**独立**提前量（ms）：该句在朗读开始前多少毫秒就把文字交给系统。
 * 用户口径是"内容出现的时候停留一秒，然后滚动" ⇒ 1000。
 * 与 `LRC_LEAD_MS` 互不影响：这个只影响"哪一句文字被摆上去"，不参与任何时间轴计算。
 */
const SINGLE_LINE_LEAD_MS: number = 1000;

/**
 * ── 播控中心 / 锁屏 / 实况窗封面 = **应用图标**（2026-10-08 用户口径）───────────
 * 「我需要不是书的封面，我需要就是 app 图标，正好正方形，天生完美」
 *
 * 应用图标天生 1:1 ⇒ 直接满足官方对封面的比例要求（`基础播控` §媒体封面：「音乐类媒体
 * 内容应提供比例为1:1的方形封面图片，建议分辨率为800px*800px……最小分辨率是300px*300px」）。
 * 实况窗与播控中心同源（官方 FAQ `faqs-liveview-5`：「自动接入实况窗的系统服务包括……
 * AVSession Kit（音视频播控服务）」）⇒ 设一次 `mediaImage`，三处一起有封面。
 * 合成与依据详见 `tts/SessionCover.ets` 头注释。
 *
 * **一键回退**：`false` ⇒ 完全不调用 `setAVMetadata` 带封面，回到系统默认占位图
 * （行为与本次改动前逐字一致）。设 `mediaImage` 属"系统行为不可本地验证"的改动，故留此开关。
 */
const SESSION_COVER_APP_ICON: boolean = true;

export type TtsState = 'stopped' | 'playing' | 'paused';

export interface TtsCallbacks {
  onState: (state: TtsState) => void;
  /** 朗读章节推进（spine 下标 + 章节名），UI 据此跟随跳章 */
  onChapter: (spineIndex: number, title: string) => void;
  /** 章内进度：第 segIndex/total 块 + 当前句文本（拼接后时间轴换算） */
  onSegment: (segIndex: number, total: number, text: string) => void;
  /** 句内字符进度：已读到该句第 charInSentence 个字（共 sentenceLen），供浮条实时前滚 */
  onProgress: (charInSentence: number, sentenceLen: number) => void;
  onToast: (msg: string) => void;
}

interface QueueChunk {
  text: string;
  isDialogue: boolean;
  endsSentence: boolean;
  /** ReaderKit 块节点下标（0 基，即 domPos 的 X-1）——唯一的段落坐标系 */
  nodeIndex: number;
  /** 节点内字符偏移（即 domPos 的 Y） */
  charStart: number;
  voiceId: string;   // 本块使用的音色（AI 识别后按男/女改写）
  words: WordSpan[]; // 合成返回的词级时间戳（停顿拼接/句级显示用）
  cachePath: string; // '' 表示无可读内容，直接跳过
  /**
   * ── 下列三项**仅 AI 产物**会填（2026-10-09）────────────────────────────
   * 空 fmt = 老路径（本地 .wav / Edge .mp3），行为与改动前逐字一致。
   * 有 fmt = 走 PcmShape 归一化（立体声折叠 + 重采样到 24k），
   * 见 docs/ai-voice-read-plan-2026-10-09.md §5.4/§5.5。
   */
  fmt: string;       // '' | 'mp3' | 'wav' | 'pcm'
  rate: number;      // 0 = 未知（AI 按 24000 兜底）
  ch: number;        // 0/1 = 单声道
  /**
   * ── 下列两项由**说话人识别**写入（2026-10-10）──────────────────────────
   * · emotion：LLM 标注的语气（自然语言，空串=不标注）→ 拼进该服务商的风格参数；
   * · voiceDirect：**角色名自动分配**直接指定的 AI 音色 id（空串=按角色槽位映射）。
   *   ⚠️ 两者都必须进 AI 的缓存键（否则换语气/换角色音色会命中旧音频）。
   */
  emotion: string;
  voiceDirect: string;
  /**
   * ── 预解码产物（2026-10-12，治「块间咔哒声」）──────────────────────────
   *
   * 由来：预取（{@link TtsEngine.prefetch}）原本**只做网络合成 + 落盘**，
   *   而「读盘 → 解码 → PcmShape 归一化 → computePausePoints → applyPauses 拼接」
   *   全部挤在**播放点**串行完成。真机日志实测这段耗时 ≈ **147~152ms**
   *   （`docs/日志.md` 10:32:17.965 块播完 → 10:32:18.112 下一块才 `ai pcm` 就绪），
   *   而系统给我们的播放缓冲**只有 20ms**（见 `PcmPlayer.ets:156-158`）
   *   ⇒ 缓冲必然被抽干 ⇒ 硬件停在最后一个采样值、下一块非零起跳 ⇒ **咔哒**。
   *
   * 修法：把这段本地处理**提前到预取阶段**，播放点直接取用（命中即 0 等待）。
   * 参考项目之所以无此问题，是因为它用 Web Audio 的**排播**（`src.start(startAt)`，
   *   `voiceReadLinePlayer.ts:1826-1839`）让接缝采样级精确；鸿蒙无 `AudioContext`
   *   （SDK `@ohos.multimedia.audio.d.ts` 只有推模式 `write()` / 拉模式 `writeData`，
   *   且拉模式已被本工程实测否决，见 `PcmPlayer.ets:8-13`）
   *   ⇒ 只能靠「提前备好」达到同一效果。
   *
   * 三者必须**同生同灭**（同一次预解码产出），否则会出现"PCM 是新的、时间轴是旧的"
   * 这类错位；因此用一个对象整体挂载，`null` = 未预解码（播放点自行计算）。
   */
  prepared: PreparedChunk | null;
  /**
   * ── 缓存完整性与重试状态（2026-12-05，见 `CHUNK_INTEGRITY_CHECK`）──────────
   * · `fresh`：本进程内刚合成出来的结果（Edge 客户端只认完整 turn.end）⇒ 可信，不自检；
   *   磁盘命中的历史缓存为 false ⇒ 预解码时过 `chunkLooksTruncated`。
   * · `cacheV`：sidecar 里的完整性标记版本。新客户端写盘一律带 `v=1` ⇒ 之后哪怕从磁盘
   *   命中也不再自检（否则「文本本身对不齐词表」的块每次重听都会被白白重合成一遍）。
   * · `needsResynth`：自检判残缺，缓存文件已删、`cachePath` 已清 ⇒ run() 不推进 i，
   *   下一轮原地重合成（只放行一次）。
   * · `repairs`：本块累计修复次数（防死循环）。
   * · `empty`：合成返回空音频（本块没有可读内容）⇒ 允许跳过。
   * · `noAudioRetries`：既不是空块、又没有可播音频时的原地重试次数。
   * · `verifyState`：预取阶段的提前校验进度（见 `verifyCachedEarly`）。
   */
  fresh: boolean;
  cacheV: number;
  verifyState: number;
  needsResynth: boolean;
  repairs: number;
  empty: boolean;
  noAudioRetries: number;
}

/**
 * 预解码产物：播放点所需的全部本地计算原料。
 * ⚠️ 与 `QueueChunk.text` **强绑定** —— 文本变了（如说话人识别改写音色后重新合成）
 *    必须整体丢弃重建，不能只更新其中一项。
 */
interface PreparedChunk {
  /** 已拼接完成的最终 PCM（S16LE 单声道） */
  pcm: Int16Array;
  sampleRate: number;
  /** 原始时间轴 → 拼接后时间轴的映射（句内字符进度用，`TtsEngine.ets:3167`） */
  timeMap: TimeMapEntry[];
  /** 句级时间轴（进度条/浮条用） */
  timeline: SentenceMark[];
  /** 歌词行时间轴（LRC 用，粒度可能更小） */
  lyricMarks: SentenceMark[];
  /** 预解码所依据的缓存文件路径（换音色/换配置后路径变 ⇒ 自动失效） */
  fromPath: string;
}

/**
 * 跨章预取产物（2026-11-24，见文件头 `NEXT_CHAPTER_PREFETCH` 注释）。
 * 只保留**一份**：换章时 `spine` 必须与即将进入的章一致才采用，否则照旧现场解析。
 */
interface NextChapterPlan {
  spine: number;
  nodes: string[];
  chunks: QueueChunk[];
  /**
   * 建队列时影响**队列内容**的配置指纹（朗读过滤开关/规则 + 单多角色）。
   * 换章时若与当前值不同 ⇒ 丢弃产物、照旧现场重建（否则会用到旧过滤规则切出的块）。
   */
  queueRev: string;
}

/**
 * 播放点合成句柄（承载"先发起、后 await"的重排）。
 * ⚠️ 用对象字段而不是外层 `let Promise|null`：ArkTS 里闭包给外层可空变量赋值后，
 *    外层读取会被窄化成 `never`（AGENTS.md 实测坑），对象字段不受此影响。
 */
interface SynthPointState {
  p: Promise<void> | null;
  err: Error | null;
  done: boolean;
}

/** 预取并发闸门的排队项（见 `MAX_SYNTH_IN_FLIGHT`）：有合成任务完成时按先来后到放行 */
interface SynthWaiter {
  chunk: QueueChunk;
  path: string;
  gen: number;
}

/** 当前朗读位置（ReaderKit 坐标系：spine / 块节点 / 节点内字符） */
export interface TtsSegmentPos {
  spineIndex: number;
  nodeIndex: number;
  charStart: number;
}

export class TtsEngine {
  private static context: common.UIAbilityContext | null = null;
  private static handler: bookParser.BookParserHandler | null = null;
  private static spineCount: number = 0;
  private static prefs: TtsPrefs | null = null;
  private static cb: TtsCallbacks | null = null;

  private static state: TtsState = 'stopped';
  private static sessionGen: number = 0;
  private static chapterIndex: number = 0;
  private static failStreak: number = 0;
  /** 仅 TTS_NET_RESILIENCE 新路径：本次 paused 是否由网络失败造成（true ⇒ 循环自动探活续播） */
  private static pausedByNetwork: boolean = false;
  /** 仅 TTS_NET_RESILIENCE 新路径：下次网络探活时间戳（continuousTaskActive 唤醒时置 0 立即探测） */
  private static netProbeDueAt: number = 0;
  /** 仅 TTS_NET_RESILIENCE 新路径：长时任务挂起/激活监听是否已注册（全局事件，只注册一次） */
  private static bgListenersRegistered: boolean = false;
  /** 当前是否停在"段播放中"（决定 resume 是否直接续播音频） */
  private static playingMidFile: boolean = false;
  /** 仅 TTS_SILENCE_KEEPALIVE：垫片切片队列（buildPadPcm 结果按 SILENCE_CHUNK_SEC 切片） */
  private static padSlices: Int16Array[] | null = null;
  /** 垫片当前切片下标（循环播放游标） */
  private static padSliceIdx: number = 0;
  /**
   * ── F2：垫片构建的**单飞**句柄 ───────────────────────────────────────────
   * 旧实现：`playSilenceChunk()` 里 `if (padSlices === null) padSlices = await build()`
   * ⇒ 没有任何去重。垫片循环每轮 `await playSilenceChunk()`，而构建期间主线程被占满，
   * 一旦让出（F1 之后）就可能出现**多个并发构建**，各自解码同一份 1.4MB mp3、各占 5.76MB。
   * 现在：构建只允许一份在飞，所有调用方 await 同一个 Promise；构建成功即缓存到 `padSlices`。
   *
   * 真机依据（`Downloads/2.md` 09-29）：第一轮垫片窗口（01:17:39.872 → 01:17:53.888）
   * **一条 `power: chunk pcmMs=2000`（垫片切片）都没有** —— 因为 `buildPadSlices()`
   * 把主线程占满 11.88 秒，`playSilenceChunk()` 根本没轮到执行，垫音完全没发出去。
   * 详见 PAD_BUILD_YIELD_SAMPLES 注释。
   */
  private static padBuildPromise: Promise<Int16Array[]> | null = null;
  /**
   * ── F2：垫片**预热**开关（2026-09-29）────────────────────────────────────
   * **true = 新路径**：一旦检测到网络失败（预取 catch / 兜底探活失败），
   * 就在后台开始构建垫片 PCM，**不等**播放循环真正走到垫片分支。
   *
   * 为什么要预热：`Downloads/2.md` 实证——首次预取失败（01:17:17.641）到真正进入垫片
   * （01:17:39.872）之间有 **22 秒**。这段时间书还在播（渲染器有数据），
   * 完全够把垫片建好（F1 让出后构建墙钟约 2s）。预热后进入垫片时 `padSlices` 已就绪，
   * 首片可以在 0ms 内发出，**不再出现"断网后十几秒空洞"**。
   *
   * 回退：改回 false 即回到"进垫片时才构建"（与改动前一致，只是构建本身已被 F1 切成不阻塞）。
   */
  private static readonly PAD_PREWARM: boolean = true;
  /** 最近一次网络失败时间戳（预取失败刷新/预取成功清零）。播放点据此跳过已知必败的 doSynth 重试。 */
  private static lastNetFailAt: number = 0;
  /** 正在播放的块下标（供 prevSegment 回退） */
  private static playingSegIndex: number = 0;
  /** 当前朗读的章节/块节点/节点内字符位置（回跳阅读器用，ReaderKit 坐标系） */
  private static playingSpine: number = -1;
  private static playingNode: number = -1;
  private static playingChar: number = 0;
  /** ≥0 表示段循环应跳转到该下标（prevSegment/seekToSegment 用） */
  private static segTarget: number = -1;

  private static player: PcmPlayer | null = null;

  private static synthInFlight: Map<string, Promise<number>> = new Map();

  /**
   * 在飞的**预解码**任务（键 = 缓存文件路径），2026-10-12 新增。
   * 为什么需要：`prepareChunk` 有 4 个调用点，同一块可能被同时发起 ⇒ 重复解码。
   * 键用缓存路径（已含配置指纹）⇒ 换音色/换模型自动换键，不会误等旧任务。
   * 生命周期：任务 settle 即删（见 `prepareChunk` 的 finally）。
   */
  private static prepInFlight: Map<string, Promise<void>> = new Map();
  /**
   * 预取并发闸门的排队（2026-12-05）：在飞合成达到 `MAX_SYNTH_IN_FLIGHT` 时，
   * 多出来的预取按先后顺序排队，有任务完成再放行；`synthWaiterPaths` 只做去重
   * （run() 每推进一块都会重扫窗口，同一块不能被重复排队）。
   */
  private static synthWaiters: SynthWaiter[] = [];
  private static synthWaiterPaths: Set<string> = new Set();
  /** 预取阶段提前校验的排队与在飞数（见 `verifyCachedEarly`） */
  private static verifyQueue: QueueChunk[] = [];
  private static verifyInFlight: number = 0;
  /** 短垫片游标（在垫片切片序列里的采样偏移，循环推进，保证连续垫时音乐是连续的） */
  private static padPos: number = 0;
  /** 跨章预取产物（唯一一份；`null` = 没有可用产物，见 `prepareNextChapter`） */
  private static nextChapterPlan: NextChapterPlan | null = null;
  /** 跨章预取是否在飞（同一章只发起一次；`nextPlanSpine` 记录在飞的是哪一章） */
  private static nextPlanInFlight: boolean = false;
  private static nextPlanSpine: number = -1;
  /**
   * 在飞的 AI 合成取消令牌（键 = 缓存文件路径），2026-10-09 新增。
   * 为什么需要：AI 合成走 HTTP，失败会被上层当成"网络故障"进静音垫片；
   * 而"用户停止朗读/切书"造成的失败**绝不能**进垫片（否则停止后还在垫音）。
   * ⇒ stopInternal/abortPlay 把它们全部置 cancelled，provider 收到后抛
   *    `AI_CANCELLED_MSG`，run() 的 catch 识别该消息直接 continue（由 alive(gen) 退出）。
   */
  private static aiCancels: Map<string, AiCancelToken> = new Map();

  /**
   * ── AI「永久性失败」熔断（2026-10-10，真机日志驱动）─────────────────────────
   * 真机物证（`日志.md` L2782-2783）：接口填错（404）时，错误被当成"断网"进了静音垫片，
   * 之后 `silence keepalive: one probe round failed, keep padding` **无限垫音**，
   * 用户既听不到内容也看不到报错。
   * 现在：一旦出现永久性错误（接口不存在/鉴权失败/参数被拒/配置非法）就置此标记，
   * 块循环开头立即**停播 + toast 原文**，不再重试、不再垫片。
   * 清空时机：`stopInternal`（本次会话结束）与 `updateConfig`（用户改了配置，给重试机会）。
   */
  private static aiFatalMsg: string = '';

  /** 取消所有在飞 AI 合成（停止/切书/换章时调用；幂等） */
  private static cancelAllAiSynth(): void {
    if (TtsEngine.aiCancels.size === 0) {
      return;
    }
    TtsEngine.aiCancels.forEach((token: AiCancelToken): void => {
      token.cancelled = true;
    });
    TtsEngine.aiCancels.clear();
    hilog.info(DOMAIN, TAG, 'ai synth cancel-all');
  }

  // ── AI 试听（2026-10-09，P0）──────────────────────────────────────────────
  // 与朗读会话完全隔离：独立的 PcmPlayer + 独立取消令牌，
  // 不启动长时任务/AVSession（试听不是"后台播放"场景）。
  private static previewPlayer: PcmPlayer | null = null;
  private static previewCancel: AiCancelToken | null = null;

  /**
   * 试听一段文本（走当前 AI 配置；**不要求**开关已打开，方便用户先测再开）。
   * `voiceId` 由调用方按槽位解析好后传入。
   * `onPlayStart` 为**必填**回调（试听 UI 用它切换"合成中→播放中"）——
   * ⚠️ 按本工程铁律：ArkTS 下"可选函数形参"会把后续实参误判成 string（AGENTS.md §7），
   *    故这里不接受可选回调，调用方传空实现。
   * @throws 合成/解码失败时抛出（UI 显示原文）
   */
  static async previewAiSpeech(text: string, voiceId: string,
    onPlayStart: () => void): Promise<void> {
    const prefs = TtsEngine.prefs;
    if (prefs === null) {
      throw new Error('引擎未初始化，请先在阅读页打开听书面板');
    }
    TtsEngine.stopAiPreview();
    const token: AiCancelToken = { cancelled: false };
    TtsEngine.previewCancel = token;
    const req: AiSynthReq = {
      // 试听同样走朗读过滤（对齐参考项目：试听与正式朗读共用同一套规则）
      text: TtsEngine.speakFiltered(text, prefs),
      voiceId: voiceId,
      rate: prefs.rate,
      pitch: prefs.pitch,
      cfg: TtsEngine.aiConfigFrom(prefs)
    };
    const r: AiSynthRes = await aiSynthesize(req, token, true);
    if (token.cancelled) {
      return;
    }
    const decoded: PcmDecodeResult = await TtsEngine.decodeAiBytes(r.data, r.format,
      r.sampleRate, r.channels);
    if (token.cancelled || decoded.pcm.byteLength === 0) {
      return;
    }
    if (TtsEngine.previewPlayer === null) {
      TtsEngine.previewPlayer = new PcmPlayer();
    }
    const pcm = new Int16Array(decoded.pcm);
    onPlayStart();
    await TtsEngine.previewPlayer.play(pcm, decoded.sampleRate, (_ms: number): void => {
    });
  }

  /** 停止试听（幂等） */
  static stopAiPreview(): void {
    if (TtsEngine.previewCancel !== null) {
      TtsEngine.previewCancel.cancelled = true;
      TtsEngine.previewCancel = null;
    }
    if (TtsEngine.previewPlayer !== null) {
      TtsEngine.previewPlayer.stop();
    }
  }

  /** 当前服务商是否可用（配置就绪）——供 UI 判断能否试听 */
  static aiConfigUsable(): boolean {
    const prefs = TtsEngine.prefs;
    if (prefs === null) {
      return false;
    }
    return aiConfigReady(TtsEngine.aiConfigFrom(prefs));
  }
  /** 当前章的合成块队列（seekToSegment 立即更新锚点用） */
  private static currentChunks: QueueChunk[] | null = null;
  /** 当前章的 ReaderKit 块节点文本（下标 = domPos 的 X-1；文本框全文匹配定位用） */
  private static currentNodes: string[] | null = null;
  /** 观测到的最大块节点号（pageShow 自检用，0 表示尚未观测） */
  private static observedMaxNode: number = 0;
  /**
   * **旁路**章节节点缓存（2026-09-21 新增，供"书签取页首前 10 字"用）。
   *
   * 为什么不复用上面的 `currentNodes`：那是朗读高亮几何的**唯一**数据源，
   * 且按设计「未开始朗读时返回 null」（见 `currentNodeTexts()` 注释）。
   * 存书签的主体场景恰恰是**纯默读**（不开听书）⇒ `currentNodes` 恒为 null。
   * 若让书签路径去写 `currentNodes`，就会在朗读中污染高亮 ⇒ 必须分开存。
   */
  private static previewNodes: string[] | null = null;
  /** 上面那份旁路缓存对应的 spine 号（-1 = 空） */
  private static previewSpine: number = -1;
  /** 阅读器当前位置提供者（pageShow 坐标），开始/恢复播放时锚定当前页 */
  private static readerPosProvider: (() => TtsSegmentPos | null) | null = null;
  /** 暂停时刻的阅读器位置快照（判断暂停期间是否翻过页） */
  private static pausePagePos: TtsSegmentPos | null = null;
  /**
   * 本次暂停是否由**系统音频打断**造成（T1-A2）。
   * 只在 `PcmPlayer.INTERRUPT_FULL_HANDLING` 开启时被 `onResumeHint` 读取；
   * 关闭时该标记无人消费 ⇒ 行为与改动前完全一致。
   * 用于区分"系统打断后的自动续播"与"用户主动暂停不得自动恢复"。
   */
  private static interruptedBySystem: boolean = false;
  private static bgRunning: boolean = false;
  /**
   * T1-B：正在进行中的长时任务**启动链**（`getWantAgent` + `startBackgroundRunning`）。
   * 仅 `BG_TASK_SAFE_LIFECYCLE` 开启时被记录/读取；关闭时为 `null`、无人消费。
   * 用途：`stopBackground()` 若发现启动尚未落地，需等它完成后再取消，
   * 否则"启动后立刻停止"会永久泄漏一个 `AUDIO_PLAYBACK` 长时任务。
   */
  private static bgStarting: Promise<void> | null = null;
  /**
   * T1-C2：上次成功下发 `stopBackgroundRunning` 的时刻（`Date.now()` 毫秒）。
   * 仅 `BG_TASK_RESTART_GUARD` 开启时被写入/读取；关闭时恒为 0、无人消费。
   * 用途：避免落进官方明令禁止的「停止长时任务后立即再次申请」。
   */
  private static bgLastStopAt: number = 0;
  /**
   * T1-C2：被"最小间隔"推迟的长时任务申请定时器句柄（`-1` 表示无）。
   * 仅 `BG_TASK_RESTART_GUARD` 开启时被写入/读取。
   */
  private static bgRestartTimer: number = -1;
  /**
   * 暂停释放长时任务的定时器句柄（`-1` = 未武装）。仅 `PAUSE_BG_RELEASE_MS > 0` 时被写入。
   * 武装点：`pause()`（**仅用户主动暂停**）；解除点：`resume()` / `stopInternal()`。
   */
  private static pauseBgTimer: number = -1;
  /** 本次暂停是否**已经**因超时释放过长时任务（`true` ⇒ 恢复时需要重新申请）。 */
  private static pauseBgReleased: boolean = false;
  private static avSession: avSessionKit.AVSession | null = null;
  /**
   * 本书封面（`AVMetadata.mediaImage`；`null` = 还没解出来或不可用）。
   * 播控中心 / 锁屏 / 实况窗（灵动岛）**共用这一份**（实况窗由 AVSession 自动接入，
   * 见 `SessionCover.ets` 头注释的官方原文）。解码完成前保持 null ⇒ 系统默认占位图。
   *
   * ⚠️ 换书时**直接覆盖**、不主动 `release()` 旧 PixelMap：`mediaImage` 交给系统后，
   * 释放时机无法本地验证（系统侧可能仍持有），交给 GC 回收最安全；单张上限 800×800×4B≈2.5MB。
   */
  private static sessionCover: image.PixelMap | string | null = null;
  private static bookTitle: string = '';
  /** 当前章标题（`notifyChapter` 维护；AVSession 歌词/歌手栏共用） */
  private static curChapterTitle: string = '';
  /** 当前章 spine 下标（AVSession assetId 按章区分 ⇒ 换章时歌词页整体重载） */
  private static curSpineIndex: number = -1;
  /**
   * 本章增量 LRC 行（`[mm:ss.xx]句子`）。
   * 播控中心歌词页**只认** `AVMetadata.lyric` 的标准 LRC —— 官方 FAQ 原文
   * （documentId `FAQ/音频和视频/音视频播控_AVSession/如何在播控中心显示歌词/faqs-avsession-5`）：
   * 「歌词格式必须为标准的lyric格式，其他格式不支持。」此前推的 `singleLyricText`
   * 不被该页面消费（真机实测仍显示"无歌词，请欣赏"）。
   */
  private static chapterLrcLines: string[] = [];
  /** 已追加进 LRC 的块数（首播守卫：重播/回退不重复追加） */
  private static lrcAppendedChunks: number = 0;
  /**
   * 上一行 LRC 标签的毫秒值（`-1` = 本章还没有标签）。
   * 只为保证标签**严格递增**（官方：重复时间戳会导致解析失败、显示异常），见 `LRC_TAG_MIN_GAP_MS`。
   */
  private static chapterLrcLastTagMs: number = -1;
  /** 本章时间轴基准：已首播块的实际拼接时长累计（ms）＝下一块首句的 LRC 绝对时间 */
  private static chapterElapsedBase: number = 0;
  /** 本章已首播块数（章时长估算用） */
  private static chapterPlayedCount: number = 0;
  /** 本章块总数（playChunk 的 total；章时长估算用） */
  private static chapterTotalChunks: number = 0;
  /**
   * 章时长估算（ms，单调不减）：平均块时长 × 块总数。
   * AVMetadata.duration 的 SDK 注释原文："used to automatically calculate playback
   * position" —— 系统的 position/进度路径依赖它；TTS 无整章音频文件可探测，
   * 只能随播放逐步逼近（真机日志：不带 duration 的 position 推送在服务侧
   * `syncExecutor timeout`，歌词页因此拿不到播放位置、不滚动）。
   */
  private static chapterDurationEst: number = 0;

  // 睡眠定时（会话级，不持久化）
  private static sleepStopChapter: number = -1; // 播到该 spine 下标（不含）即停
  // ⚠️ 绝对截止时刻（墙钟，2026-10-07 用户拍板"独立倒计时"）：定时设定即定格 deadline，
  // 与播放/暂停无关——暂停也走表，到点即停。旧实现存的是"累计播放档位"（暂停表停）。
  private static sleepStopMs: number = -1;
  private static playedMs: number = 0;          // 仅播放期累计（暂停不计；LRC/统计用）
  /** 章节定时的锚点章（setSleepTimer 时的 chapterIndex）；run() 开播时发现与起点不符 ⇒ 重锚 */
  private static sleepAnchorChapter: number = -1;
  /**
   * D1（2026-10-07 修正）：为 `sleepStopMs` 单独挂的**一次性到期定时器**（`-1` = 未挂）。
   *
   * ── 为什么必须有它 ────────────────────────────────────────────────────────────
   * 到点检查原先**只**存在于 `run()` 主循环里（章界 + 块界两处）。而暂停分支
   * （`if (isPaused()) { await sleep(150); continue; }`）在它**前面** ⇒ **暂停期间永远走不到
   * 到点检查**；语义写着"暂停也走表"，实现却不可达（用户暂停后到点不会停）。
   *
   * 现在做成**三重保障**：
   *   ① 主循环到期检查**提到暂停分支之前**（暂停时每 150ms 轮询一次，本就在跑）；
   *   ② 本条：为 deadline 挂**一个** `setTimeout`，应用醒着时**到期即停**，不必等主循环推进
   *      （长合成窗口 / 网络退避里主循环会卡住数秒）；
   *   ③ 章界检查照旧（章节型定时）。
   *
   * ── 成本 ─────────────────────────────────────────────────────────────────────
   * 整个定时周期只多**一次**定时器唤醒——而"到点停止"本来就必须在这一点上醒一次，
   * 所以不构成额外功耗（见 `docs/power-assessment-2026-09-21.md` 官方低功耗口径）。
   * ⚠️ 熄屏挂起时（官方低功耗渲染器会休眠主处理器）本回调被系统延后到**下一次唤醒**，
   *    故 `fireSleepTimer()` 会打 `lateMs` 供真机核对实际延迟。
   */
  private static sleepDeadlineTimer: number = -1;

  /**
   * 定时到点后的**自清理**：残留的过期 deadline 会让下一次开播立即再停（墙钟语义特有）。
   * @param reason 非空才打日志（`stopInternal` 里用空串静默清理，避免刷日志）
   */
  private static clearSleepTimer(reason: string): void {
    // 只在"确实有定时"时打日志（否则每次手动停止都会留一条无意义的清理日志）
    const had: boolean = TtsEngine.sleepStopChapter >= 0 || TtsEngine.sleepStopMs >= 0
      || TtsEngine.sleepChaptersReq > 0 || TtsEngine.sleepMinutesReq > 0;
    TtsEngine.clearSleepDeadline();
    TtsEngine.sleepStopChapter = -1;
    TtsEngine.sleepStopMs = -1;
    TtsEngine.sleepChaptersReq = 0;
    TtsEngine.sleepMinutesReq = 0;
    TtsEngine.sleepAnchorChapter = -1;
    TtsEngine.playedMs = 0;
    if (had && reason.length > 0) {
      hilog.info(DOMAIN, TAG, 'sleep timer cleared: %{public}s', reason);
    }
  }

  /** 清掉"到点即停"的一次性定时器（幂等） */
  private static clearSleepDeadline(): void {
    if (TtsEngine.sleepDeadlineTimer !== -1) {
      clearTimeout(TtsEngine.sleepDeadlineTimer);
      TtsEngine.sleepDeadlineTimer = -1;
    }
  }

  /**
   * 挂/重挂"到点即停"的一次性定时器（见 `sleepDeadlineTimer` 注释）。
   * 每次 `setSleepTimer` 都会先清后挂 ⇒ 改档位不会留下旧定时器。
   */
  private static armSleepDeadline(): void {
    TtsEngine.clearSleepDeadline();
    if (TtsEngine.sleepStopMs < 0) {
      return;
    }
    const waitMs: number = Math.max(0, TtsEngine.sleepStopMs - Date.now());
    TtsEngine.sleepDeadlineTimer = setTimeout((): void => {
      TtsEngine.sleepDeadlineTimer = -1;
      // 双保险：回调被系统延后到"已改档位/已取消"之后时，这里不能误停
      if (TtsEngine.sleepStopMs >= 0 && Date.now() >= TtsEngine.sleepStopMs) {
        TtsEngine.fireSleepTimer();
      }
    }, waitMs);
  }

  /**
   * 睡眠定时到点：**唯一收口**（主循环检查 / 一次性定时器 / 章界检查都走这里），
   * 顺序 = 清定时 → 停播 → 收长时任务 → 销毁播控会话。
   * `lateMs` 用于真机核对"熄屏挂起下实际晚了多久"（官方口径：低功耗渲染器熄屏缓冲 ≤10000ms）。
   */
  private static fireSleepTimer(): void {
    const lateMs: number = TtsEngine.sleepStopMs >= 0
      ? Math.max(0, Date.now() - TtsEngine.sleepStopMs) : 0;
    const playing: boolean = TtsEngine.isPlaying();
    // ① 先消费掉定时器（一次性语义：不管当时在播/在暂停/早就没播，到点即清）
    TtsEngine.clearSleepTimer('deadline reached');
    hilog.info(DOMAIN, TAG, 'sleep timer fired: lateMs=%{public}d playing=%{public}s',
      lateMs, String(playing));
    // ② ★ 2026-10-07 用户口径：**暂停中到点只清定时，暂停链路原样不动**。
    //    依据（"与暂停时的既有行为保持一致"）：`pause()` 自身也只做
    //    `setState('paused') + player.pause()`，从不动长时任务 / 播控会话
    //    （`stopBackground()` 的调用点只有 `stop()` / 章界 / 读完全书 / 本方法）。
    //    好处：用户回来点播放仍是原来的**无缝续播**（`resume()` 在 `paused` 下走原路径），
    //    与"我定了多久就是多久，大不了下次再定"一致。
    //    ⚠️ 只有**正在播**时才做停止动作（停播 + 收长时任务 + 销毁播控会话）。
    if (!playing) {
      return;
    }
    TtsEngine.stopInternal('睡眠定时结束，已自动停止');
    TtsEngine.stopBackground();
    TtsEngine.deactivateSession();
  }

  static init(context: common.UIAbilityContext): void {
    TtsEngine.context = context;
  }

  static getState(): TtsState {
    return TtsEngine.state;
  }

  static currentChapter(): number {
    return TtsEngine.chapterIndex;
  }

  /** 全书总章数（`spineCount` 的只读出口，2026-11-29 新增）。
   *  UI 侧「上一章/下一章」钳位用：越界目标会让 `run()` 走"全书朗读完毕"收尾链
   *  （`stopInternal` → `onState('stopped')` → `ListenSession.end()`），
   *  四轮真机实锤（xt.log 10:18:17）：dock 点下一章 → 会话被整条终结 → minibar 收回。
   *  取不到（0）时返回 -1：调用方钳位前必须判断负值，负值 = 不钳位（保持旧行为）。 */
  static chapterCount(): number {
    return TtsEngine.spineCount > 0 ? TtsEngine.spineCount : -1;
  }

  /** 当前朗读位置（章节 + 块节点 + 节点内字符），供 UI 构造阅读器 domPos 回跳 */
  static currentSegment(): TtsSegmentPos | null {
    if (TtsEngine.state === 'stopped' || TtsEngine.playingSpine < 0 || TtsEngine.playingNode < 0) {
      return null;
    }
    const pos: TtsSegmentPos = {
      spineIndex: TtsEngine.playingSpine,
      nodeIndex: TtsEngine.playingNode,
      charStart: TtsEngine.playingChar
    };
    return pos;
  }

  /** 当前章的块节点文本（高亮几何计算用）。未开始朗读时返回 null。 */
  static currentNodeTexts(): string[] | null {
    return TtsEngine.currentNodes;
  }

  /**
   * 取指定 spine 的「ReaderKit 块节点」文本数组 —— **旁路**：不启动播放、不写朗读状态。
   *
   * 用途：存书签时取"当前页首行前 10 个字符"。旧实现只从 `currentNodeTexts()` 取，
   * 而那个值在**不开听书**时恒为 null（真机表现为书签第二行只能退回章节名）。
   *
   * 与朗读走**完全相同**的建块函数 `buildChapterNodes()`（`:730`），所以节点下标与
   * `ReaderPage3.pageRange.startNode` 同一坐标系 —— 后者本身就是从 ReaderKit 的
   * `startDomPos` 按同一套"块节点"规则换算出来的。
   *
   * ⚠️ handler 必须由调用方传入：`TtsEngine.handler` 只在 `TtsEngine.start()`（`:462`）
   * 里被赋值，纯阅读路径下它是 null，不能靠它。
   */
  static async previewNodeTexts(handler: bookParser.BookParserHandler | null,
    spineIndex: number): Promise<string[] | null> {
    if (handler === null || spineIndex < 0) {
      return null;
    }
    if (TtsEngine.previewSpine === spineIndex && TtsEngine.previewNodes !== null) {
      return TtsEngine.previewNodes; // 同章命中缓存，不重复解析
    }
    try {
      const content = await handler.getSpineItemContent(spineIndex);
      const nodes = buildChapterNodes(content).nodes;
      TtsEngine.previewNodes = nodes;
      TtsEngine.previewSpine = spineIndex;
      hilog.info(DOMAIN, TAG, 'previewNodes: spine=%{public}d nodes=%{public}d',
        spineIndex, nodes.length);
      return nodes;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'previewNodeTexts %{public}d failed: %{public}s',
        spineIndex, e instanceof Error ? e.message : String(e));
      return null;
    }
  }

  /**
   * 一致性自检：ReaderPage3 在 pageShow 里回报该章观测到的最大块节点号（domPos 的 X），
   * 与本引擎的节点数比对。数值不符即说明节点模型与 ReaderKit 不一致，
   * 此时定位会退化到翻页搜索兜底——用它来在真机上第一时间定位问题。
   */
  static reportObservedMaxNode(x: number): void {
    if (x > TtsEngine.observedMaxNode) {
      TtsEngine.observedMaxNode = x;
    }
  }

  static parityHint(): string {
    const nodes = TtsEngine.currentNodes;
    if (nodes === null) {
      return 'nodes=?';
    }
    // observedMaxNode 已是换算后的 0 基块下标；合法范围 0..nodes.length-1
    const maxNode = TtsEngine.observedMaxNode;
    const flag = maxNode >= nodes.length ? ' MISMATCH' : '';
    return `nodes=${nodes.length} maxNode=${maxNode}${flag}`;
  }

  /**
   * ══════════════════════════════════════════════════════════════════════════
   * **是否有阅读页宿主**（2026-12-01 听书落盘新增）
   * ══════════════════════════════════════════════════════════════════════════
   * 语义：当前 TTS 回调链是否**直连着一个活着的 `ReaderPage3`**。
   *   · `ListenSession.wrap(inner)`  —— 阅读页注册回调 ⇒ 有宿主，置 true
   *   · `ListenSession.headless()`  —— 阅读页 `aboutToDisappear` 后接管 ⇒ 置 false
   *   · 初始值 false —— 从书架直接开播（`ListenLauncher`）没有阅读页
   *
   * ── 为什么标志放在引擎、而不是 ListenSession ────────────────────────────────
   * 依赖方向是 `ListenSession → TtsEngine`（`ListenSession.ets:34` 已 import 引擎）。
   * 反向 import 会成环；语义上"谁在托管我的回调"本来就该归引擎。
   */
  private static pageHostAttached: boolean = false;

  static setPageHostAttached(v: boolean): void {
    TtsEngine.pageHostAttached = v;
    // ★ 2026-12-05（书架听书配套）：宿主变了 ⇒ 听书计时跟着交接
    //   （阅读页接管 / 退出阅读页后由听书会话接管），见 `syncListenClock()`。
    TtsEngine.syncListenClock();
  }

  static isPageHostAttached(): boolean {
    return TtsEngine.pageHostAttached;
  }

  /**
   * **书在别处被改名** ⇒ 同步引擎手里的书名（2026-12-05，P2-3）。
   *
   * ── 为什么必须 ────────────────────────────────────────────────────────────
   * `bookTitle` 是**听书进度落盘的键**（`persistListenProgress()`）。书架听书途中
   * 用户给这本书改名 ⇒ 引擎若仍拿旧名，之后每次落盘都是
   * `UPDATE books … WHERE bookName = '旧名'`（命中 0 行、**不报错**）⇒ 这一 session
   * 听过的位置全部静默丢失，还会把刚被改名清掉的旧名内存槽重新填上。
   *
   * ⚠️ 只改 `bookTitle`，**不碰 AVSession 元数据**：`updateSessionMeta()` 会重置歌词页，
   *    章中途调用会让系统歌词页丢掉已推的增量；锁屏 / 播控里的书名会在下一次换章时
   *    自然刷新（`sessionTitle()` 现读 `bookTitle`）。
   *
   * 调用方：`ListenSession.updateTitle()`（它已按 `Books.id` 判过"正在听的就是这本书"）。
   */
  static renameBook(newTitle: string): void {
    const t: string = (newTitle ?? '').trim();
    if (t.length === 0 || t === TtsEngine.bookTitle) {
      return;
    }
    hilog.info(0x0000, 'listenSession', 'tts bookTitle renamed: %{public}s -> %{public}s',
      TtsEngine.bookTitle, t);
    TtsEngine.bookTitle = t;
  }

  /**
   * **听书进度落盘**（仅在没有阅读页宿主时生效）。
   *
   * ── 解决的用户问题 ────────────────────────────────────────────────────────
   * 「书架点圆形按钮听书 → 暂停 → 不打开 App、自然杀后台 → 再进书」
   *   重构前后都回到**开播之前**的位置 —— 因为整条听书链路**没有任何人**写进度
   *   （`tts/` 目录曾有 0 处阅读进度落盘，只有下载缓存/偏好/音色目录）。
   *
   * ── 为什么不总是落盘 ──────────────────────────────────────────────────────
   * 阅读页在场时，进度的语义是"**用户看到的那一页**"，而听书时用户可能手动滚走
   * （`ReaderPage3` 的 `followSuspended`）。此时页面写的是用户位置；引擎若再写音频
   * 位置就会覆盖它 ⇒ 用户下次进书被拽回音频处（回归）。
   * ⇒ 判据 = `TtsEngine.pageHostAttached`。
   *
   * ── 为什么写 `ProgressStore` 而不是直接写库 ────────────────────────────────
   * 进度只有一个写口（`ProgressStore`）：它负责内存缓存 + RDB 节流写 +
   * Preferences 镜像（Q1=A）。这里直连写库会变成"第二个写者"，正是本次重构要消灭的。
   *
   * ── 书名用哪个 ────────────────────────────────────────────────────────────
   * 用 `TtsEngine.bookTitle`（`start()` 传入的**原始书名**）—— 它来自
   * `ListenLauncher.ets:101` 的 `book.bookName`，与阅读侧 `bookData.bookName` 同键。
   * ⚠️ 不能用 `ListenSession.KEY_TITLE`（那是"显示名"，受「显示文件拓展名」开关影响，
   *   会去掉后缀）⇒ 存到另一个键上，下次进书读不到（表现为"听书进度不生效"）。
   *
   * 回退：删掉 `markPlaying()` 里的 `persistListenProgress()` 调用，以及
   *   `setState()` 里那两行 —— 立刻回到"听书不落盘"的旧行为，无其它副作用。
   *
   * ★ 2026-12-05（书架听书配套）：精确位置落盘的同时推进**章级字段**，见 `stampListenChapter()`。
   *
   * @param forceChapter true = 离开播放态的最后一笔：章级字段不节流，且落库后广播书架刷新
   */
  private static persistListenProgress(forceChapter: boolean = false): void {
    if (TtsEngine.pageHostAttached) {
      return;   // 阅读页在 ⇒ 由页面负责（理由见上）
    }
    if (TtsEngine.playingSpine < 0 || TtsEngine.playingNode < 0) {
      return;   // 还没定位到有效段
    }
    const name: string = TtsEngine.bookTitle ?? '';
    if (name.length === 0) {
      return;   // 会话身份缺失（异常路径），落盘会写到空名键上
    }
    ProgressStore.save(name, TtsEngine.playingSpine, TtsEngine.playingNode,
      Math.max(0, TtsEngine.playingChar));
    TtsEngine.stampListenChapter(forceChapter);
  }

  /**
   * ════════════════════════════════════════════════════════════════════════════
   * **书架听书配套**（2026-12-05，用户拍板）
   * ════════════════════════════════════════════════════════════════════════════
   * 没有阅读页时，除了精确位置，还要让三样东西跟着走：
   *   ① **章级字段** ——「读到第 X 章」、最近阅读排序、读过统计的进度百分比；
   *   ② **书架刷新** —— 只在暂停 / 停止时刷（播放途中不刷：不在用户手指下重排）；
   *   ③ **阅读时长** —— 前台听书计时，与阅读页内听书同口径；后台 / 熄屏不计。
   *
   * ── 为什么此前没有 ────────────────────────────────────────────────────────
   * `tts/` 目录此前 0 处章级落库、0 处时长记账：在书架听一晚上，精确位置是对的，
   * 但书架上的章名、排序、统计、时长全都不动 —— 「minibar 没跟着更新」的一部分。
   *
   * ── 口径 ──────────────────────────────────────────────────────────────────
   * 全部走既有窄口：章级 = `ReaderPorts`（→ `BooksDao.stampReadProgress` / `markFinished`），
   * 时长 = `ReadTimeRecorder.attachForListen()`。阅读页在场时一律不动（页面负责）。
   * 回退：`stampListenChapter()` 与 `syncListenClock()` 的方法体各自开头直接 `return`。
   * ════════════════════════════════════════════════════════════════════════════
   */

  /** 章级落库节流（与阅读页 `ReaderSession.persistReadProgress` 的 5 秒同值） */
  private static readonly LISTEN_CHAPTER_GAP_MS: number = 5000;

  /** 上一次章级落库的时刻 */
  private static listenChapterStampAt: number = 0;

  /**
   * `spine → 目录号` 与目录名（按解析器身份失效）。
   * 每个 spine 认**第一个**指向它的目录项 —— 与阅读页 `ensureSpineMaps()` 同口径。
   */
  private static listenCatalogMap: Map<number, number> | null = null;
  private static listenCatalogNames: string[] = [];
  private static listenCatalogHandler: bookParser.BookParserHandler | null = null;

  /**
   * 正在听的那本书的 `Books.id`（`ListenSession.KEY_ID` 的字面量）。
   * ⚠️ 这里只能写字面量：`ListenSession` 已 import 本引擎，反向 import 会成环。
   */
  private static listenBookId(): number {
    try {
      const v: number | undefined = AppStorage.get<number>('listenBookId');
      return v === undefined ? -1 : v;
    } catch (e) {
      return -1;
    }
  }

  /** 懒建 `spine → 目录号` 映射；建不出（解析器异常）⇒ 章级字段按 spine 兜底 */
  private static ensureListenCatalogMap(): void {
    const h: bookParser.BookParserHandler | null = TtsEngine.handler;
    if (h === null) {
      return;
    }
    if (TtsEngine.listenCatalogMap !== null && TtsEngine.listenCatalogHandler === h) {
      return;
    }
    const map: Map<number, number> = new Map<number, number>();
    const names: string[] = [];
    try {
      const spines: bookParser.SpineItem[] = h.getSpineList();
      const catalog: bookParser.CatalogItem[] = h.getCatalogList();
      const hrefToSpine: Map<string, number> = new Map<string, number>();
      for (let s = 0; s < spines.length; s++) {
        const href: string = spines[s].href ?? '';
        if (href.length > 0 && !hrefToSpine.has(href)) {
          hrefToSpine.set(href, s);
        }
      }
      for (let i = 0; i < catalog.length; i++) {
        names.push(catalog[i].catalogName ?? '');
        const file: string = catalog[i].resourceFile ?? '';
        const s: number | undefined = file.length > 0 ? hrefToSpine.get(file) : undefined;
        if (s !== undefined && !map.has(s)) {
          map.set(s, i);
        }
      }
    } catch (e) {
      console.error('TtsEngine.ensureListenCatalogMap, Error, ' + JSON.stringify(e))
    }
    TtsEngine.listenCatalogMap = map;
    TtsEngine.listenCatalogNames = names;
    TtsEngine.listenCatalogHandler = h;
  }

  /**
   * 章级字段落库（仅无阅读页时被 `persistListenProgress()` 调用）。
   *
   * @param force true = 离开播放态的最后一笔：不节流，且 **await 落库后广播书架刷新**
   *              （`ReaderPorts.settleOnExit`：先写后广播，书架重查读不到旧行）；
   *              false = 播放途中：5 秒节流，只写库不广播。
   */
  private static stampListenChapter(force: boolean): void {
    const bookId: number = TtsEngine.listenBookId();
    if (bookId <= 0 || TtsEngine.playingSpine < 0) {
      return;   // 没有会话身份 / 还没定位到有效段
    }
    const now: number = Date.now();
    if (!force && now - TtsEngine.listenChapterStampAt < TtsEngine.LISTEN_CHAPTER_GAP_MS) {
      return;
    }
    TtsEngine.listenChapterStampAt = now;
    try {
      TtsEngine.ensureListenCatalogMap();
      const idx: number = TtsEngine.listenCatalogMap?.get(TtsEngine.playingSpine) ?? TtsEngine.playingSpine;
      const total: number = TtsEngine.listenCatalogNames.length;
      // 章名取目录真值；取不到给空串（`stampReadProgress` 对空串**不改**该列，不会清掉已有章名）
      const title: string = idx >= 0 && idx < TtsEngine.listenCatalogNames.length
        ? TtsEngine.listenCatalogNames[idx] : '';
      const snap: ReaderBookSnapshot = {
        bookId: bookId,
        bookName: TtsEngine.bookTitle ?? '',
        bookGroup: 3,          // `stampReadProgress` 不写分组列，占位
        durChapterIndex: idx,
        durChapterTitle: title,
        totalChapterNum: total,
        finishedTime: 0,       // 只由 markFinished 写，占位
        pdfPage: -1            // 听书不涉及 PDF 页码：-1 = 不覆盖
      };
      if (force) {
        ReaderPorts.settleOnExit(snap, idx, title, total)
          .catch((e: Error): void => {
            hilog.warn(0x0000, 'listenSession', 'listen chapter settle failed %{public}s', e.message);
          });
      } else {
        ReaderPorts.saveProgress(snap, idx, title, total)
          .catch((e: Error): void => {
            hilog.warn(0x0000, 'listenSession', 'listen chapter save failed %{public}s', e.message);
          });
      }
      // 读到末章就算读完 —— 与阅读页 `ReaderSession.checkFinished` 同口径（SQL 保证只写一次）
      if (total > 0 && idx >= total - 1) {
        ReaderPorts.markFinished(snap)
          .catch((e: Error): void => {
            hilog.warn(0x0000, 'listenSession', 'listen markFinished failed %{public}s', e.message);
          });
      }
      hilog.info(0x0000, 'listenSession',
        'listen chapter stamp: catalog=%{public}d/%{public}d force=%{public}s book=%{public}s',
        idx, total, String(force), TtsEngine.bookTitle ?? '');
    } catch (e) {
      console.error('TtsEngine.stampListenChapter, Error, ' + JSON.stringify(e))
    }
  }

  /**
   * 听书计时跟随播放态：**无阅读页宿主 + playing** 才计，其余一律放开。
   * 调用点：`setState()`（任何播放态变化）与 `setPageHostAttached()`（宿主交接）。
   * 前台 / 后台不由这里管 —— `EntryAbility.onForeground/onBackground` 直接调
   * `ReadTimeRecorder.onForegroundChange()`。
   */
  private static syncListenClock(): void {
    try {
      if (TtsEngine.pageHostAttached || TtsEngine.state !== 'playing') {
        ReadTimeRecorder.get().detachForListen();
        return;
      }
      ReadTimeRecorder.get().attachForListen(TtsEngine.listenBookId());
    } catch (e) {
      console.error('TtsEngine.syncListenClock, Error, ' + JSON.stringify(e))
    }
  }

  static setCallbacks(cb: TtsCallbacks): void {
    TtsEngine.cb = cb;
  }

  /**
   * ══════════════════════════════════════════════════════════════════════════
   * **更新"正在播放的位置"（唯一入口）** —— 2026-12-01 听书落盘新增
   * ══════════════════════════════════════════════════════════════════════════
   * 为什么要收成一个方法：
   *   原来 `playingSpine / playingNode / playingChar` 这三个字段在**3 处**各自赋值
   *   （`:1955` 直接播放、`:2223` 段推进、`:3808` 歌词时间轴）。三处都要"顺手落盘"
   *   的话就会变成三份重复逻辑；收成一处之后，落盘只需要挂在这里一次。
   *
   * ⚠️ 三个字段必须**同时**更新：只写其中一个是"半新半旧"的不一致状态，
   *   落盘出去会是错坐标（例如 spine 已换章、node 还是上一章的）。
   *
   * @param spine 正文号（ReaderKit `resourceIndex`）
   * @param node  块节点号（0 基，与阅读侧同一坐标系）
   * @param char  节点内字符偏移
   */
  private static markPlaying(spine: number, node: number, char: number): void {
    TtsEngine.playingSpine = spine;
    TtsEngine.playingNode = node;
    TtsEngine.playingChar = char;
    TtsEngine.persistListenProgress();
  }

  /** 注册阅读器当前位置提供者（阅读页 pageShow 坐标），用于"从当前页播放/继续" */
  static setReaderPositionProvider(provider: () => TtsSegmentPos | null): void {
    TtsEngine.readerPosProvider = provider;
  }

  /**
   * 清空阅读器位置提供者（2026-10-09 新增）。
   *
   * 为什么必须清：`readerPosProvider` 是**闭包捕获了 ReaderPage3 实例**的箭头函数
   * （见 `ReaderPage3.registerTtsCallbacks`）。阅读页销毁后引擎仍在播（书架继续听书），
   * 一旦某条路径再调用它，就会读到已销毁页面的 `pageRange` ⇒ 至少是无效坐标，
   * 更差的情况是抛错打断朗读。页面 `aboutToDisappear` 里必须调本方法。
   */
  static clearReaderPositionProvider(): void {
    TtsEngine.readerPosProvider = null;
  }

  /** 在块队列中找到第一个 (节点, 字符) ≥ (node, char) 的块下标 */
  private static chunkIndexForPosition(chunks: QueueChunk[], node: number,
    char: number): number {
    for (let k = 0; k < chunks.length; k++) {
      const c = chunks[k];
      if (c.nodeIndex > node || (c.nodeIndex === node && c.charStart >= char)) {
        return k;
      }
    }
    return chunks.length - 1;
  }

  /** 面板参数改动后同步：尚未合成的块立即生效（音量/停顿在下一次拼接时生效） */
  static updateConfig(prefs: TtsPrefs): void {
    TtsEngine.prefs = prefs;
    // 配置一变就清掉「AI 永久错误」熔断（用户很可能就是去改配置了，得给他重试机会）
    TtsEngine.aiFatalMsg = '';
  }

  private static isPlaying(): boolean {
    return TtsEngine.state === 'playing';
  }

  private static isPaused(): boolean {
    return TtsEngine.state === 'paused';
  }

  private static alive(gen: number): boolean {
    return gen === TtsEngine.sessionGen && TtsEngine.state === 'playing';
  }

  private static fileExists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (e) {
      return false;
    }
  }

  // ---------- TTS 磁盘缓存整理（审查发现：此前只写不删，会无限增长）----------
  /** 缓存总上限 */
  private static readonly CACHE_MAX_BYTES: number = 200 * 1024 * 1024;
  /** 两次整理的最小间隔（避免频繁扫描） */
  private static readonly CACHE_PRUNE_INTERVAL_MS: number = 60000;
  /** 最近这段时间内的文件不删（可能正在播放/排队） */
  private static readonly CACHE_PROTECT_MS: number = 5 * 60 * 1000;
  private static cacheCheckedAt: number = 0;

  /** 请求整理缓存：时间节流 + 异步执行，绝不阻塞朗读 */
  static scheduleCachePrune(): void {
    const now = Date.now();
    if (now - TtsEngine.cacheCheckedAt < TtsEngine.CACHE_PRUNE_INTERVAL_MS) {
      return;
    }
    TtsEngine.cacheCheckedAt = now;
    setTimeout((): void => {
      TtsEngine.pruneTtsCache();
    }, 0);
  }

  /**
   * 超过上限时按 mtime 从旧到新删除（音频与其 .json sidecar 一起删）。
   * ⚠️ 2026-10-09：原实现**只扫 `.mp3`** ⇒ AI 产出的 `.wav`/`.pcm` 永远不被清理。
   *    现在把三种扩展名都纳入（`.wav` 也是本地引擎的产物，一并统计正是期望行为）。
   */
  private static pruneTtsCache(): void {
    const ctx = TtsEngine.context;
    if (ctx === null) {
      return;
    }
    const dir = ctx.cacheDir + '/tts';
    try {
      const names = fs.listFileSync(dir);
      const paths: string[] = [];
      const sizes: number[] = [];
      const times: number[] = [];
      let total = 0;
      const now = Date.now();
      for (let i = 0; i < names.length; i++) {
        const nm: string = names[i];
        if (!nm.endsWith('.mp3') && !nm.endsWith('.wav') && !nm.endsWith('.pcm')) {
          continue;
        }
        const p = dir + '/' + names[i];
        try {
          const st = fs.statSync(p);
          const mt = st.mtime * 1000;
          if (now - mt < TtsEngine.CACHE_PROTECT_MS) {
            continue; // 最近用过的先不删
          }
          paths.push(p);
          sizes.push(st.size);
          times.push(mt);
          total += st.size;
        } catch (e) {
          // 单个文件异常：跳过
        }
      }
      if (total <= TtsEngine.CACHE_MAX_BYTES) {
        return;
      }
      // 插入排序（文件数量级不大）：按 mtime 升序 = 最旧的先删
      for (let i = 1; i < times.length; i++) {
        const t = times[i];
        const p = paths[i];
        const s = sizes[i];
        let j = i - 1;
        while (j >= 0 && times[j] > t) {
          times[j + 1] = times[j];
          paths[j + 1] = paths[j];
          sizes[j + 1] = sizes[j];
          j--;
        }
        times[j + 1] = t;
        paths[j + 1] = p;
        sizes[j + 1] = s;
      }
      let removed = 0;
      for (let i = 0; i < paths.length && total > TtsEngine.CACHE_MAX_BYTES; i++) {
        try {
          fs.unlinkSync(paths[i]);
          const side = paths[i] + '.json';
          if (TtsEngine.fileExists(side)) {
            fs.unlinkSync(side);
          }
          total -= sizes[i];
          removed++;
        } catch (e) {
          // 单个文件删不掉：继续
        }
      }
      hilog.info(DOMAIN, TAG, 'cache prune removed=%{public}d leftMB=%{public}d',
        removed, Math.round(total / 1048576));
    } catch (e) {
      // 目录不存在等：忽略
    }
  }

  /**
   * 开始朗读。startNode/startChar ≥ 0 时从起始章的该位置开始（阅读器当前页，
   * ReaderKit 坐标系），后续章节仍从章首；默认 -1 = 从章首开始。
   */
  static async start(context: common.UIAbilityContext, handler: bookParser.BookParserHandler,
    spineIndex: number, prefs: TtsPrefs, bookTitle: string,
    startNode: number = -1, startChar: number = 0): Promise<void> {
    TtsEngine.context = context;
    TtsEngine.handler = handler;
    TtsEngine.prefs = prefs;
    TtsEngine.bookTitle = bookTitle;
    // 换书/重开：上一本留下的跨章预取产物一律作废（避免"spine 号碰巧相同"误用别人的队列）
    TtsEngine.clearNextChapterPlan();
    // 播控中心/锁屏/实况窗的封面 = 应用图标（用户口径 2026-10-08，见 SESSION_COVER_APP_ICON）。
    // 不 await：解码/合成失败或慢都不能拖住开播。
    if (SESSION_COVER_APP_ICON) {
      TtsEngine.applyAppIconCover(context);
    }
    try {
      TtsEngine.spineCount = handler.getSpineList().length;
    } catch (e) {
      TtsEngine.cb?.onToast('书籍解析失败，无法朗读');
      return;
    }
    try {
      const dir = context.cacheDir + '/tts';
      if (!TtsEngine.fileExists(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // 目录已存在
    }
    TtsEngine.scheduleCachePrune(); // 会话开始顺带整理一次缓存
    if (TtsEngine.state !== 'stopped') {
      // ⚠️⚠️ 这是"重新开播前先停旧的"**内部**动作，**绝不能**当成用户停播往外播报。
      //   调用方（阅读页 `ttsStart()` / 书架 `ListenLauncher.startBook()`）的顺序是
      //   **先 `ListenSession.begin()`，再调本方法**；若这里照常发 `onState('stopped')`，
      //   `ListenSession.end()` 会立刻把 ACTIVE / URL / ID 全部清空，
      //   而 `begin()` 不会再跑第二次 ⇒ 之后虽然进入 `playing`，会话身份也回不来了
      //   ⇒ `ReaderPage3.listeningThisBook()` **恒为 false**
      //   ⇒ **正在听的那本书也进不了沉浸听读**（用户 2026-10-09 反馈的现象）。
      //   真机日志佐证：`tts state restored on enter` 一次都没打出来过。
      TtsEngine.suppressStopCb = true;
      TtsEngine.stopInternal('');
      TtsEngine.suppressStopCb = false;
    }
    try {
      await TtsEngine.beginPlaybackEnv();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'beginPlaybackEnv err %{public}s', e instanceof Error ? e.message : String(e));
      TtsEngine.cb?.onToast('播放器初始化失败');
      return;
    }
    TtsEngine.setState('playing');
    const gen = ++TtsEngine.sessionGen;
    await TtsEngine.run(gen, spineIndex, startNode, startChar);
  }

  /**
   * 只负责"打开自己的解析器"，失败一律返回 null（不抛）。
   * 抽成独立方法是为了让 `startStandalone` 里的判空是**显式**的 ——
   * ArkTS 里 `let x: T | null` 在 try 里赋值、catch 里 return 的写法，
   * 后续读取会被窄化异常（工程已踩过 `never` 的坑，见 AGENTS.md）。
   */
  private static async openOwnHandler(path: string): Promise<bookParser.BookParserHandler | null> {
    try {
      return await bookParser.getDefaultHandler(path);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'openOwnHandler err %{public}s',
        e instanceof Error ? e.message : String(e));
      return null;
    }
  }

  // ---------- 解析器自愈（2026-10-09，用户第三轮真机）------------------------
  /**
   * 本会话所用的书籍文件路径（自愈时用它重开解析器）。
   * 由 `startStandalone()` / `ListenLauncher.startBook()` 通过 `setOwnPath()` 写入。
   */
  private static ownPath: string = '';
  /** 上次自愈时刻（冷却用，防止失败时打成死循环） */
  private static lastHealAt: number = 0;
  private static readonly HEAL_COOLDOWN_MS: number = 3000;

  /** 记录本会话的书籍路径（供 `tryHealHandler()` 重开解析器） */
  static setOwnPath(path: string): void {
    TtsEngine.ownPath = path;
  }

  /**
   * 解析器自愈：`getSpineItemContent` 失败时按 `ownPath` 重开一份再读一次。
   *
   * 为什么需要（两边都不能牺牲的冲突）：
   *   · 阅读页销毁时**必须** `releaseBook()` —— 不释放，下一本书就 `registerBookParser`
   *     不上、此后不再产生 `pageShow`，真机表现是**进入任何书都黑屏**；
   *   · 但 `releaseBook()` 会连带作废 TtsEngine 手里的 `BookParserHandler`，
   *     此后每章都报 `1017010002`（bookParser 的 Invalid request）⇒ 听书断流。
   * ⇒ 唯一出路是"释放照常 + 引擎自己重开"。只重试一次，且 3s 冷却，失败即放弃本章。
   *
   * @returns 读到的正文；重开也失败则 null
   */
  private static async tryHealHandler(spineIndex: number): Promise<string | null> {
    if (TtsEngine.ownPath.length === 0) {
      return null;
    }
    const now: number = Date.now();
    if (now - TtsEngine.lastHealAt < TtsEngine.HEAL_COOLDOWN_MS) {
      return null;
    }
    TtsEngine.lastHealAt = now;
    const h: bookParser.BookParserHandler | null = await TtsEngine.openOwnHandler(TtsEngine.ownPath);
    if (h === null) {
      return null;
    }
    TtsEngine.handler = h;
    try {
      TtsEngine.spineCount = h.getSpineList().length;
    } catch (e) {
      // spineCount 取不到就保留旧值，不影响下面这次读取
    }
    hilog.info(DOMAIN, TAG, 'handler healed, retry spine=%{public}d spineCount=%{public}d',
      spineIndex, TtsEngine.spineCount);
    try {
      return await h.getSpineItemContent(spineIndex);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'heal retry still failed spine=%{public}d: %{public}s',
        spineIndex, e instanceof Error ? e.message : String(e));
      return null;
    }
  }

  /**
   * 【2026-10-09 新增】从**书籍文件路径**自行打开解析器后开播 —— 与阅读页彻底解耦。
   *
   * ── 为什么需要（真机风险点）─────────────────────────────────────────────
   * 旧路径 `start(context, this.BookHandler, …)` 借用的是阅读页那个
   * `BookParserHandler`，而阅读页销毁时会调
   * `readerComponentController.releaseBook()`。SDK 原文
   * （`@hms.core.readerservice.readerComponent.d.ets:272-280`）：
   *   「release current book.」  @syscap SystemCapability.Reader.ReaderService.ReaderCore
   * 而 `BookParserHandler` 属**另一个 syscap**
   * （`@hms.core.readerservice.bookParser.d.ts:28-136`，
   *  `SystemCapability.Reader.ReaderService.BookParser`）且**没有任何 release/close 成员**。
   *
   * ⇒ 能确证：`releaseBook()` 释放的是"阅读组件当前的书"。
   * ⇒ **不能**确证：它会不会连带作废 `registerBookParser()` 注册进去的那个 handler 实例。
   *   这条**无法本地验证**，只能真机试。所以这里采用"各开各的"：
   *   TtsEngine 自己 `getDefaultHandler(path)` 一份，阅读页 `releaseBook()` 照常调，
   *   两者互不影响 —— 从根上绕开这个不确定性。
   *
   * ── 一键回退 ─────────────────────────────────────────────────────────────
   * 调用方改回 `TtsEngine.start(context, this.BookHandler, …)` 即可（旧签名原样保留）。
   * 回退后要真机验证：阅读页里开播正常、返回书架后朗读停止（旧行为）。
   *
   * ⚠️ 必须传**显式**的 startNode/startChar（本方法故意不给默认值）——
   *   ArkTS 里"可选的函数形参"会把后续实参误判类型（AGENTS.md 实测坑）。
   */
  static async startStandalone(context: common.UIAbilityContext, bookPath: string,
    spineIndex: number, prefs: TtsPrefs, bookTitle: string,
    startNode: number, startChar: number): Promise<void> {
    // 先落 context，这样解析失败时 cb 里的 onToast 还能用
    TtsEngine.context = context;
    // 记录路径：解析器被 releaseBook 作废后，`tryHealHandler()` 靠它重开
    TtsEngine.setOwnPath(bookPath);
    const own: bookParser.BookParserHandler | null = await TtsEngine.openOwnHandler(bookPath);
    if (own === null) {
      TtsEngine.cb?.onToast('书籍解析失败，无法朗读');
      return;
    }
    await TtsEngine.start(context, own, spineIndex, prefs, bookTitle, startNode, startChar);
  }

  /** 当前朗读的书名（书架听书 dock 用；`start()` 里已赋值） */
  static getBookTitle(): string {
    return TtsEngine.bookTitle;
  }

  /** 当前朗读的章节名（书架听书 dock 用；`notifyChapter()` 里维护） */
  static getChapterTitle(): string {
    return TtsEngine.curChapterTitle;
  }

  /** 暂停：只动播放器与状态标志，协程原地挂起（恢复后从原位继续，不重读）。
   *  阅读器位置快照统一在 setState('paused') 里采集，网络失败等自动暂停路径同样有效。 */
  static pause(): void {
    if (!TtsEngine.isPlaying()) {
      return;
    }
    // 用户/引擎主动暂停 ⇒ 清除系统打断标记（避免陈旧标记导致后续误自动续播）
    TtsEngine.interruptedBySystem = false;
    TtsEngine.setState('paused');
    if (TtsEngine.playingMidFile && TtsEngine.player !== null) {
      TtsEngine.player.pause();
    }
    // ★ 2026-10-08：用户主动暂停 ⇒ 武装"暂停满 N 分钟释放长时任务"（见 `PAUSE_BG_RELEASE_MS` 注释）。
    //   位置在最后：只有**确实进入暂停**（上面的 isPlaying 守卫已过）才武装。
    TtsEngine.armPauseBgRelease();
  }

  /**
   * 恢复播报：
   * - 暂停期间阅读器仍在同一位置 → 原进度无缝续播（音频缓存继续用，不停顿）；
   * - 暂停期间阅读器换了页/换了章 → 以"当前所在页"为准重新锚定并合成播放，
   *   绝不续播旧位置的缓存（对齐"不同页面就在该页所在位置重新播放"的语义）。
   */
  static resume(): void {
    // ★ 2026-10-08：**暂停释放的"回补"**（见 `PAUSE_BG_RELEASE_MS` 注释）。
    //   ⚠️ 必须放在**最前面**：下面 `if (!TtsEngine.isPaused())` 分支里有 early return
    //   （`:1190` 那类），放到后面会被跳过 ⇒ 表现为"恢复播放了、后台却不保活"。
    //   释放发生在 ≥ PAUSE_BG_RELEASE_MS(5 min) 之前 ⇒ 远超 ③ 的 15 s 间隔，不会被延后申请。
    TtsEngine.clearPauseBgRelease();
    if (TtsEngine.pauseBgReleased) {
      TtsEngine.pauseBgReleased = false;
      hilog.info(DOMAIN, TAG, 'pause bg re-request: task was released during pause -> startBackground');
      TtsEngine.startBackground();
    }
    let forceRebuild: boolean = false;
    if (!TtsEngine.isPaused()) {
      // ---------- T1-D2 兜底：状态显示"在播"，但音频管线其实已死 ----------
      // 真机场景：打断后引擎状态被置成 playing，用户再点播放时 `resume()` 会在此
      // 直接 return（"点了没反应"）。改为：检测到写失败就按"从本页"的语义重建管线。
      if (INTERRUPT_REBUILD_WHEN_STUCK && TtsEngine.isPlaying()
        && TtsEngine.player !== null && TtsEngine.player.streamDead()) {
        hilog.info(DOMAIN, TAG, 'resume: stream dead while state=playing -> force rebuild');
        forceRebuild = true;
        // 先归一到 paused，让 `pausePagePos` 记下当前位置，并真正停掉旧渲染器
        TtsEngine.setState('paused');
        TtsEngine.player.stop();
      } else {
        return;
      }
    }
    // 无论自动还是手动恢复，系统打断标记都失效
    TtsEngine.interruptedBySystem = false;
    // 手动恢复 ⇒ 取消网络自动探活（避免与用户操作竞态后重复置状态）
    TtsEngine.pausedByNetwork = false;
    const now = TtsEngine.readerPosProvider !== null ? TtsEngine.readerPosProvider() : null;
    const snap = TtsEngine.pausePagePos;
    let flipped = forceRebuild || (now !== null && (snap === null
      || now.spineIndex !== snap.spineIndex
      || now.nodeIndex !== snap.nodeIndex
      || now.charStart !== snap.charStart));
    // ---------- T1-D4：不能原地续播时必须重建，禁止"什么都不做" ----------
    // 真机故障（2026-09-21 01:13，进程 19666）：抖音/汽水音乐走 `INTERRUPT_HINT_STOP`
    //   （**永久**失焦，官方口径"后续不会再收到任何焦点事件"）⇒ 写失败把播放循环打散
    //   ⇒ `playingMidFile=false`。此时用户按播放，旧代码落进下方
    //   `if (TtsEngine.playingMidFile && …)` 的空分支，**静默什么都不做**
    //   （日志表现为 `SetAVPlaybackState:2` 已切换、却无 `Renderer::Start`）。
    // 判据：只有渲染器确实停在 `STATE_PAUSED` 才允许原地 `start()`；
    //   微信场景（hint=2）实测 `state=5` 可原地续播，故不受影响。
    const canResumeInPlace: boolean = TtsEngine.playingMidFile
      && TtsEngine.player !== null && TtsEngine.player.canResumeInPlace();
    if (!canResumeInPlace) {
      flipped = true;
      hilog.info(DOMAIN, TAG,
        'resume: cannot resume in place (playingMidFile=%{public}s) -> force re-anchor',
        TtsEngine.playingMidFile ? 'true' : 'false');
    }
    TtsEngine.setState('playing');
    if (flipped && now !== null) {
      hilog.info(DOMAIN, TAG,
        'resume: reader moved to spine=%{public}d node=%{public}d char=%{public}d → re-anchor',
        now.spineIndex, now.nodeIndex, now.charStart);
      if (now.spineIndex !== TtsEngine.chapterIndex || TtsEngine.currentChunks === null) {
        TtsEngine.seekToChapter(now.spineIndex, now.nodeIndex, now.charStart);
      } else {
        TtsEngine.seekToSegment(
          TtsEngine.chunkIndexForPosition(TtsEngine.currentChunks, now.nodeIndex, now.charStart));
      }
      return;
    }
    if (TtsEngine.playingMidFile && TtsEngine.player !== null) {
      TtsEngine.player.resume();
    }
  }

  static stop(reason: string): void {
    // ★ 定时是**一次性**的会话级设置 ⇒ 用户主动停（退出听书 / 播控中心停止）即作废。
    //   放这里而**不**放 `stopInternal`：后者还被"重新开播前先停旧的"（`start()` 里
    //   `if (state !== 'stopped') stopInternal('')`）复用，若在那里清掉，
    //   用户听到一半点「从本页开始」会把剩下 20 分钟的定时**静默丢掉**。
    TtsEngine.clearSleepTimer('stopped by user');
    TtsEngine.stopInternal(reason);
    TtsEngine.stopBackground();
    TtsEngine.deactivateSession();
  }

  /**
   * 朗读中跳章（UI 目录/上一章/下一章），可带章内起始位置（ReaderKit 坐标）
   */
  static seekToChapter(spineIndex: number, startNode: number = -1, startChar: number = 0): void {
    if (TtsEngine.state === 'stopped' || TtsEngine.handler === null) {
      return;
    }
    const gen = ++TtsEngine.sessionGen;
    TtsEngine.resetSynthWaiters(); // 旧会话排队中的预取不再占位（2026-12-05）
    TtsEngine.abortPlay();
    TtsEngine.setState('playing');
    TtsEngine.run(gen, spineIndex, startNode, startChar).catch((e: Error): void => {
      hilog.error(DOMAIN, TAG, 'seek run err %{public}s', e.message);
    });
  }

  /**
   * ── 朗读中**切换 TTS 引擎**（2026-10-12 用户要求）─────────────────────────
   *
   * 用户原话：
   *   「我们在听书模式下，ai 听书按钮是灰色的无法点击，本质上我们是限制用户在 tts 之间
   *     切换的误触，现在我觉得需要你开放，但是增加个确定弹窗，比如用户用华为 tts 听书，
   *     然后突然想用 ai 听说，点击这个开启，弹窗，是否切换之 ai 听书模式，用户选择是，
   *     则关闭华为 tts，ai 听书接管，直接进入 ai 听书模式，做好持续化管理。反之亦是相同」
   *
   * **调用前提**：UI 已弹确认框、用户已点「是」；且 `prefs` 里的引擎选择**已经改好**
   *   （本方法只负责"让正在跑的播放跟着改"，不负责改配置）。
   *
   * ── 为什么能无缝（关键设计）─────────────────────────────────────────────
   * 缓存键 `cachePathFor` 的**首位就是 engineId**（`TtsEngine.ets:2427`）
   *   ⇒ 换引擎后 `cachePathFor` 必然给出新路径，**绝不会命中上一引擎的音频**，
   *     天然不会"华为的声音和 AI 的声音串在一起"。
   * 故本方法只需把**运行中的播放**从当前位置重启一次：
   *   ① 记下当前进度（章 + 块 + 节点 + 字符）；
   *   ② 走既有的 `seekToChapter` 机制（同"跳章"路径，已被真机反复验证）；
   *   ③ 从头重建队列（`run()` 内部 `buildQueue`）⇒ 新引擎的新缓存键。
   *
   * ── 为什么复用 `seekToChapter` 而不是自己写 ───────────────────────────
   * 它已经处理好了：`sessionGen` 递增（作废旧回调）、`abortPlay`（停当前块）、
   *   `setState('playing')`、`run()` 重入。自己再写一套必然漏掉某步。
   *
   * ── 持续化管理（用户明确要求）──────────────────────────────────────────
   * 切换**不结束会话语义**：不调 `stop()`（那会 `clearSleepTimer` + 停后台任务 +
   *   `deactivateSession`，等于"退出听书再重进"）。因此：
   *   · 睡眠定时**保留**（用户设的 20 分钟不该因为换引擎而丢）；
   *   · 后台长时任务**保留**；
   *   · 播控中心会话**保留**（歌名/封面/进度条不闪断）。
   *   ⇒ 对用户而言就是"声音换了个嗓子，书还在念"。
   *
   * ⚠️ 若处于 `stopped`（还没开播），本方法**什么都不做** ——
   *    那种场景下 UI 只需改配置，下次开播自然是新引擎（无需重启播放）。
   */
  static switchEnginePreservingPosition(): void {
    if (TtsEngine.state === 'stopped' || TtsEngine.handler === null) {
      // 未开播：无需迁移，配置改动会在下次 start() 时生效
      return;
    }
    // 记下当前位置：章 + 块内节点/字符（与 `seekToSegment` 用的是同一套锚点）
    const spine: number = TtsEngine.chapterIndex;
    const chunks = TtsEngine.currentChunks;
    const seg: number = TtsEngine.playingSegIndex;
    let node: number = TtsEngine.playingNode;
    let char: number = TtsEngine.playingChar;
    if (chunks !== null && seg >= 0 && seg < chunks.length) {
      // 以**块**为准（比 playingNode/Char 更可靠：块本身就带 nodeIndex/charStart）
      node = chunks[seg].nodeIndex;
      char = chunks[seg].charStart;
    }
    hilog.info(DOMAIN, TAG,
      'engine switch: spine=%{public}d seg=%{public}d node=%{public}d char=%{public}d',
      spine, seg, node, char);
    // 复用跳章路径重启（内部会 ++sessionGen / abortPlay / setState / run）
    TtsEngine.seekToChapter(spine, node, char);
  }

  /**
   * 播控中心「下一首 / 上一首」→ **下一章 / 上一章**（T1-A4）。
   * 与面板 `ReaderPage3.ttsSeekChapter` **完全同逻辑**（`stopped` 守卫 + `Math.max(0, …)` 下界），
   * 复用 `seekToChapter`，不另写一套跳章路径。
   */
  static skipChapter(delta: number): void {
    if (TtsEngine.state === 'stopped') {
      return;
    }
    // ★ 上限钳位（2026-11-29 四轮真机实锤）：与 UI 侧（dock / 面板）同一语义 ——
    //   下一章越界会让 run() 走"全书朗读完毕"收尾链，会话被整条终结。
    const cur: number = TtsEngine.currentChapter();
    let target: number = Math.max(0, cur + delta);
    const total: number = TtsEngine.chapterCount();
    if (total > 0 && target > total - 1) {
      target = total - 1;
      if (delta > 0 && target === cur) {
        return;
      }
    }
    TtsEngine.seekToChapter(target);
  }

  /**
   * 下一段：提前结束当前块（run 循环自然 i++ 推进）。
   *
   * ── F6（2026-09-29）修「垫片期间点下一段没反应」────────────────────────────
   * 旧实现只调 `abortPlay()`（= `player.stop()`，仅把 PcmPlayer 的 `abortFlag` 置位）。
   * 但垫片分支的循环每轮都调 `playSilenceChunk()`，而 `play()` 开头会
   * `this.abortFlag = false`（`PcmPlayer.ets:383`）⇒ 该标志被复位，
   * 垫片照常续播下一片、`i` 不动 ⇒ **用户的"下一段"被静默吞掉**。
   * 改为复用既有跳段通道 `seekToSegment(i+1)`：
   *  · 立即更新面板锚点（与滑杆同一语义）；
   *  · 置 `segTarget` ⇒ 垫片循环的 `segTarget >= 0` 守卫会让出到外层块循环消费，
   *    同时 `seekToSegment` 内部的 `abortPlay()` 负责打断当前垫片切片。
   * 回退：改回 `TtsEngine.abortPlay();` 一行即可（无其它残留）。
   */
  static nextSegment(): void {
    if (TtsEngine.state === 'stopped') {
      return;
    }
    TtsEngine.seekToSegment(TtsEngine.playingSegIndex + 1);
  }

  /** 上一块：段循环回到上一块重播（缓存+解码，即时响应） */
  static prevSegment(): void {
    if (TtsEngine.state === 'stopped') {
      return;
    }
    TtsEngine.seekToSegment(TtsEngine.playingSegIndex - 1);
  }

  /** 跳到本章第 index 块（面板进度滑杆用）。锚点坐标与文本框立即更新，
   *  不等合成——快速拖动时反馈实时，音频由引擎在后台追赶。 */
  static seekToSegment(index: number): void {
    if (TtsEngine.state === 'stopped') {
      return;
    }
    const chunks = TtsEngine.currentChunks;
    const target = Math.max(0, index);
    if (chunks !== null && target < chunks.length) {
      const c = chunks[target];
      TtsEngine.playingSegIndex = target;
      TtsEngine.markPlaying(TtsEngine.chapterIndex, c.nodeIndex, c.charStart);
      TtsEngine.cb?.onSegment(target, chunks.length, c.text);
    }
    TtsEngine.segTarget = target;
    TtsEngine.abortPlay();
  }

  /**
   * 睡眠定时：从当前章起再读 chapters 章（0=不限）、累计播放 minutes 分钟（0=不限）。
   * 两个都传 0 表示清除定时。
   */
  static setSleepTimer(chapters: number, minutes: number): void {
    TtsEngine.sleepStopChapter = chapters > 0 ? TtsEngine.chapterIndex + chapters : -1;
    // 锚点章随锚记录：定时在**未播放**时设置的话 chapterIndex 是上一场次残留，
    // run() 开播发现起点与锚点不符会按本次起点重锚（见 run() 开头）
    TtsEngine.sleepAnchorChapter = chapters > 0 ? TtsEngine.chapterIndex : -1;
    // 墙钟语义：定格**绝对截止时刻**（2026-10-07 用户要求"设置好就独立倒计时"，
    // 暂停/看书都走表）。旧实现存"累计播放档位"（暂停表停，且与展示层"绝对时刻"
    // 的假设矛盾——顶栏弹窗一直显示"剩 0 分钟"的根因）。
    TtsEngine.sleepStopMs = minutes > 0 ? Date.now() + minutes * 60 * 1000 : -1;
    TtsEngine.playedMs = 0;
    // D3：记住原始档位，供面板回显（见 sleepChaptersReq 注释）
    TtsEngine.sleepChaptersReq = chapters;
    TtsEngine.sleepMinutesReq = minutes;
    // D1/D2：为墙钟 deadline 挂"到点即停"的一次性定时器（见 sleepDeadlineTimer 注释）。
    // `minutes <= 0` 时本方法内部会先清掉旧的定时器 ⇒ 改成"只按章"或"取消"都不会留下旧 deadline。
    TtsEngine.armSleepDeadline();
    if (chapters > 0 || minutes > 0) {
      hilog.info(DOMAIN, TAG, 'sleep timer set: chapters=%{public}d minutes=%{public}d',
        chapters, minutes);
    }
  }

  /**
   * D3 修复：用户**当初选的档位**（0=不限）。
   * `sleepStopChapter` 是绝对章号（当前章+chapters），会随播放推进而变化，
   * 无法反推用户选的是"3章"还是"5章"；故额外记住原始档位，供面板回显高亮。
   */
  private static sleepChaptersReq: number = 0;
  private static sleepMinutesReq: number = 0;

  static getSleepChaptersReq(): number {
    return TtsEngine.sleepChaptersReq;
  }

  static getSleepMinutesReq(): number {
    return TtsEngine.sleepMinutesReq;
  }

  /**
   * ── D3 修复：睡眠定时状态回读 ─────────────────────────────────────────────
   * 面板原先只用本地 `@State sleepMin/sleepChap`（初值 0）显示档位，**从不反向读引擎**。
   * sheet 关闭后组件重建、`@State` 归零 ⇒ 再打开显示「关」，而引擎里的定时其实还在跑。
   * 下面三个 getter 供面板在 `aboutToAppear` 与定时刷新时回读，从而：
   *   1. 重新打开面板能显示**真实档位**；
   *   2. 能显示**剩余时长 / 剩余章数**（用户明确要求"睡眠定时要好用"）。
   */
  static getSleepStopChapter(): number {
    return TtsEngine.sleepStopChapter;
  }

  static getSleepStopMs(): number {
    return TtsEngine.sleepStopMs;
  }

  static getPlayedMs(): number {
    return TtsEngine.playedMs;
  }

  // 睡眠定时检查内联在 run 循环中（章界 + 块界两处）

  // ---------- 主循环 ----------
  private static async run(gen: number, spineIndex: number,
    startNode: number = -1, startChar: number = 0): Promise<void> {
    // 审查修复（2026-10-10）：开播时先停掉 AI 试听。
    // 试听用的是**独立的 PcmPlayer**，若用户点完试听立刻开始朗读，
    // 会出现"两个渲染器同时出声"的叠音。这里在会话入口统一收口。
    TtsEngine.stopAiPreview();
    if (TtsEngine.handler === null || TtsEngine.prefs === null) {
      return;
    }
    TtsEngine.chapterIndex = spineIndex;
    // 章节定时锚点校正：定时若在**未播放**时设置，锚点章是上一场次的残留；
    // 本次开播起点与锚点不符 ⇒ 按"再读 N 章"以**本次开播章**重新锚定。
    if (TtsEngine.sleepStopChapter >= 0 && TtsEngine.sleepChaptersReq > 0
      && TtsEngine.sleepAnchorChapter !== spineIndex) {
      TtsEngine.sleepStopChapter = spineIndex + TtsEngine.sleepChaptersReq;
      TtsEngine.sleepAnchorChapter = spineIndex;
      hilog.info(DOMAIN, TAG, 'sleep chapter re-anchor: stop=%{public}d',
        TtsEngine.sleepStopChapter);
    }
    // 墙钟定时若在上一次会话已过期但未清理 ⇒ 本次开播立刻就停。防御性清理：
    // 到点触发路径会自清理（见 clearSleepTimer），这里兜底处理"到点时根本没在播放"的情况。
    if (TtsEngine.sleepStopMs >= 0 && Date.now() >= TtsEngine.sleepStopMs) {
      TtsEngine.clearSleepTimer('deadline passed before start');
    }
    while (TtsEngine.alive(gen)) {
      // 睡眠定时：到章节数边界即停
      if (TtsEngine.sleepStopChapter >= 0 && spineIndex >= TtsEngine.sleepStopChapter) {
        TtsEngine.clearSleepTimer('chapter limit reached');
        TtsEngine.stopInternal('已读完定时设定的章节数');
        TtsEngine.stopBackground();
        TtsEngine.deactivateSession();
        return;
      }
      if (spineIndex < 0 || spineIndex >= TtsEngine.spineCount) {
        TtsEngine.stopInternal('全书朗读完毕');
        TtsEngine.stopBackground();
        TtsEngine.deactivateSession();
        return;
      }
      // 1. 取章节文本（与阅读器同一数据源）
      let content = '';
      // ★ 2026-11-24（换章断流修复）：优先用**跨章预取**产物 —— 章末就已解析+建好队列，
      //   换章时不再现场 getSpineItemContent + buildQueue（真机实测这段与首块合成叠加
      //   造成 7~14 秒静默，见文件头 `NEXT_CHAPTER_PREFETCH`）。
      let nodes: string[];
      let chunks: QueueChunk[];
      const plan: NextChapterPlan | null = TtsEngine.nextChapterPlan;
      if (plan !== null && plan.spine === spineIndex
        && plan.queueRev === TtsEngine.queueFilterRev()) {
        TtsEngine.nextChapterPlan = null;
        nodes = plan.nodes;
        chunks = plan.chunks;
        hilog.info(DOMAIN, TAG,
          'chapter(hit prefetch): spine=%{public}d nodes=%{public}d chunks=%{public}d',
          spineIndex, nodes.length, chunks.length);
      } else {
        if (plan !== null && plan.spine === spineIndex) {
          // 预取期间用户改了「朗读过滤/单多角色」⇒ 产物作废，走现场重建（行为与改动前一致）
          hilog.info(DOMAIN, TAG, 'chapter prefetch dropped (queue rev changed) spine=%{public}d',
            spineIndex);
          TtsEngine.nextChapterPlan = null;
        }
        try {
          content = await TtsEngine.handler.getSpineItemContent(spineIndex);
        } catch (e) {
          hilog.error(DOMAIN, TAG, 'getSpineItemContent %{public}d failed: %{public}s',
            spineIndex, e instanceof Error ? e.message : String(e));
          // ★★ 2026-10-09 自愈（用户第三轮真机）：解析器被 `releaseBook()` 作废后**重开再试一次** ★★
          //   机理：阅读页销毁时会 `readerComponentController.releaseBook()`（无条件，为了
          //   让下一本书还能注册；不释放会黑屏）。而这一次释放会连带作废 TtsEngine 手里的
          //   `BookParserHandler` ⇒ 之后每一章都报 1017010002（bookParser 的 Invalid request）。
          //   两边都不能牺牲，所以在这里自愈：按记录下来的 bookPath 重开一份，再读一次。
          //   只重试一次，且两次之间设冷却，避免失败时变成死循环。
          const healed: string | null = await TtsEngine.tryHealHandler(spineIndex);
          if (healed !== null) {
            content = healed;
          } else {
            TtsEngine.cb?.onToast('本章内容读取失败，已跳过');
            spineIndex++;
            TtsEngine.chapterIndex = spineIndex;
            continue;
          }
        }
        // 1. 建"ReaderKit 块节点模型"（与阅读器 DOM 块节点 1:1，唯一坐标系）
        nodes = buildChapterNodes(content).nodes;
        chunks = TtsEngine.buildQueue(nodes);
      }
      TtsEngine.currentChunks = chunks;
      TtsEngine.currentNodes = nodes;
      TtsEngine.observedMaxNode = 0;
      hilog.info(DOMAIN, TAG, 'chapter: spine=%{public}d nodes=%{public}d chunks=%{public}d',
        spineIndex, nodes.length, chunks.length);
      if (!TtsEngine.alive(gen)) {
        return;
      }
      // AI 说话人识别（多角色 + 已配置时）：对白块按男/女分音色
      if (TtsEngine.prefs.scheme === 'multi'
        && TtsEngine.prefs.aiSpeakerRecognitionEnabled
        && TtsEngine.prefs.aiBaseUrl.length > 0 && TtsEngine.prefs.aiApiKey.length > 0) {
        // ⚠️⚠️ 2026-10-10 回归修复（真机日志驱动，**禁止再改回 await**）⚠️⚠️
        //
        // 原来这里是 `await TtsEngine.applySpeakerRecognition(chunks, nodes)`，
        // 而它位于**首块合成之前**。真机日志（`日志.md`）时间线：
        //   17:41:31.281 chapter: chunks=30        ← 队列 141ms 建好
        //   17:41:37.164 speaker recognition items=5   ← **+5.88s 全卡在这**
        //   17:41:37.333 splice:                   ← 首个音频（距点击 6.19s）
        // 第二次同样：48.933 → 58.939（**+10.0s**）→ 59.360。
        // 一因两果：
        //   ① 首声被整整推迟（用户："点击播放，好半天才播放，以前很快"）；
        //   ② 沉浸听书的闸门是 `ttsState !== 'stopped'`（`ReaderPage3.ets:7517`），
        //      而 ttsState 只在**真正出声后**才变 ⇒ 用户看到"先不沉浸、出声后才沉浸"。
        // 现在改成**后台执行**：识别结果到达时改写"尚未合成"的块；
        // 已经播出去/已缓存的块不受影响（下一章起全部生效）。
        TtsEngine.runSpeakerRecognitionBg(gen, chunks, nodes);
      }
      TtsEngine.failStreak = 0;
      TtsEngine.notifyChapter(spineIndex);
      TtsEngine.scheduleCachePrune(); // 换章是自然的缓存整理边界
      if (chunks.length === 0) {
        spineIndex++;
        TtsEngine.chapterIndex = spineIndex;
        startNode = -1; // 起始位置仅对第一章生效
        continue;
      }
      // 2. 块循环（起始位置仅第一章生效：从阅读器当前页的块节点开始）
      let i = 0;
      if (startNode >= 0) {
        i = TtsEngine.chunkIndexForPosition(chunks, startNode, startChar);
        startNode = -1;
      }
      while (TtsEngine.alive(gen) && i < chunks.length) {
        // ---------- D5 修复 ----------
        // 段跳转（面板进度条 / 上一段·下一段）必须在【暂停检查之前】消费。
        // 旧顺序是「先判暂停再判 segTarget」⇒ 暂停期间拖动进度条时，`seekToSegment`
        // 已立即更新了文本框与段落号，但 `segTarget` 一直悬着，音频要等恢复播放才跳
        // ——用户看到「文字跳了、声音没动」，像坏了。
        if (TtsEngine.segTarget >= 0) {
          const target = TtsEngine.segTarget;
          TtsEngine.segTarget = -1;
          if (target < chunks.length) {
            i = Math.max(0, target);
          }
          continue;
        }
        // ---------- AI 永久性失败熔断（2026-10-10，真机日志驱动）----------
        // 必须在暂停/重试/垫片之前：接口不存在或鉴权失败时，继续跑只会无限垫音
        // （真机物证 `日志.md` L2782-2783）。这里停播 + 把服务端/配置原文 toast 出去。
        if (TtsEngine.aiFatalMsg.length > 0) {
          const detail: string = TtsEngine.aiFatalMsg;
          TtsEngine.aiFatalMsg = '';
          hilog.error(DOMAIN, TAG, 'ai fatal -> stop playback: %{public}s', detail);
          TtsEngine.cb?.onToast('AI 语音失败：' + detail);
          TtsEngine.stopInternal('AI 语音不可用，已停止朗读');
          TtsEngine.stopBackground();
          TtsEngine.deactivateSession();
          return;
        }
        // ---------- 睡眠定时：**墙钟到点即停** ----------
        // ⚠️ D1 修正（2026-10-07）：本条**必须排在暂停分支之前**。
        //    旧顺序是「先判暂停（sleep(150) + continue）再判到点」⇒ 暂停期间永远走不到这里，
        //    语义写着"暂停也走表"、实现却不可达（用户暂停后到点不会停，恢复播放才停）。
        //    放到前面后：暂停时每 150ms 轮询一次，本来就在跑，等于天然补上了这条路径。
        if (TtsEngine.sleepStopMs >= 0 && Date.now() >= TtsEngine.sleepStopMs) {
          TtsEngine.fireSleepTimer();
          return;
        }
        if (TtsEngine.isPaused()) {
          // ---------- T2 新路径：网络暂停自动探活 ----------
          // 熄屏挂起期间定时器冻结（官方低功耗口径），唤醒后本轮 sleep(150) 结束即会
          // 走到这里，用"上次失败的同一块"做探活合成；成功 ⇒ 自动续播，无需用户亮屏。
          if (TTS_NET_RESILIENCE && TtsEngine.pausedByNetwork) {
            if (Date.now() >= TtsEngine.netProbeDueAt) {
              TtsEngine.netProbeDueAt = Date.now() + NET_PAUSE_PROBE_MS;
              try {
                await TtsEngine.ensureSynth(chunks[i], true);
                if (!TtsEngine.alive(gen)) {
                  return;
                }
                TtsEngine.failStreak = 0;
                TtsEngine.pausedByNetwork = false;
                TtsEngine.setState('playing');
                hilog.info(DOMAIN, TAG, 'net probe ok -> auto resume at chunk %{public}d', i);
                TtsEngine.cb?.onToast('网络已恢复，继续朗读');
                continue;
              } catch (e) {
                hilog.warn(DOMAIN, TAG, 'net probe fail: %{public}s',
                  e instanceof Error ? e.message : String(e));
              }
            }
          }
          await TtsEngine.sleep(150);
          continue;
        }
        TtsEngine.playingSegIndex = i;
        TtsEngine.markPlaying(spineIndex, chunks[i].nodeIndex, chunks[i].charStart);
        TtsEngine.cb?.onSegment(i, chunks.length, chunks[i].text);
        // 预取后续块的合成（网络 + 落盘）
        // T2 新路径：预取 2 → NET_PREFETCH_AHEAD(4) 块，加厚熄屏挂起期间的安全垫
        //（官方口径：连续 5 次失败才转 paused；underrun 即可能被系统冻结，见 TTS_NET_RESILIENCE 注释）
        const prefetchAhead: number = TtsEngine.activeEngineId() === 'ai'
          ? AI_PREFETCH_AHEAD
          : (TTS_NET_RESILIENCE ? NET_PREFETCH_AHEAD : 2);
        // ── 播放点是否"已知必败"（断网在预取阶段已实锤）────────────────────────
        // 【缓存守卫，10:11 实测教训】当前块已缓存可播时绝不能短路——否则探活命中缓存
        // 报"已恢复"→ 出垫片 → 又被本守卫拦回 → 无限震荡（286 次/9.5min），
        // 可播块被饿死成纯音乐。守卫只对"未缓存 + 断网新鲜"的块生效。
        // ⚠️ 2026-10-10：短路**只对 Edge/本地成立**（AI 走用户自己的服务，重试一次更划算）。
        const cached: boolean = TtsEngine.isChunkPlayable(chunks[i]);
        const skipPointSynth: boolean = TTS_NET_RESILIENCE && TTS_SILENCE_KEEPALIVE && !cached
          && Date.now() - TtsEngine.lastNetFailAt < NET_SKIP_RETRY_MS
          && TtsEngine.activeEngineId() !== 'ai';
        // ── 播放点优先（2026-11-24）：**先发起要播的那块的合成**，再发 4 条预取 ──────
        // 旧顺序是"先 4 条预取、再合成播放点"⇒ 换章时 5 条 WebSocket 同时起、要播的那块
        // **最后发起、也最后回来**（真机实测：4 个词的短块等了 13 秒，17 秒长块 2 秒就回来）。
        // 这里**只改发起顺序**，不改任何重试/垫片/超时语义（PLAY_POINT_FIRST 一键回退）。
        const synthState: SynthPointState = { p: null, err: null, done: false };
        if (PLAY_POINT_FIRST && !skipPointSynth) {
          TtsEngine.startPointSynth(chunks[i], synthState);
        }
        if (PREFETCH_BY_SECONDS && TtsEngine.activeEngineId() !== 'ai') {
          // 按秒预取（2026-12-05）：备够 PREFETCH_TARGET_SEC 的后续音频，本章不够就接到下一章。
          // 旧的「固定 N 块」在短段落的书里只攒出约 17 秒，见 PREFETCH_BY_SECONDS 注释。
          TtsEngine.prefetchWindow(chunks, i, spineIndex);
        } else {
          for (let k = 1; k <= prefetchAhead; k++) {
            TtsEngine.prefetch(chunks, i + k);
          }
          // ── 跨章预取（2026-11-24）：本章快播完时把**下一章**备好 ───────────────────
          // 触发点是"剩余块数 ≤ TAIL"（2 块 ≈ 10~40 秒音频）⇒ 解析/建队列/首块合成的
          // 全部耗时都被这段音频遮住，换章时直接命中 `nextChapterPlan`，缺口≈0。
          if (i + NEXT_CHAPTER_PREFETCH_TAIL >= chunks.length) {
            TtsEngine.prepareNextChapter(gen, spineIndex + 1);
          }
        }
        // ── 预解码（2026-10-12，治「块间咔哒声」）────────────────────────────
        // 上面 `prefetch` 只保证"网络产物已落盘"，播放点仍需 ~150ms 做
        // 「读盘+解码+拼接+建时间轴」⇒ 缓冲(20ms)被抽干 ⇒ 咔哒。
        // 这里把**下一块**的本地处理也提前做完，播放点直接命中（`prep-hit`）。
        // ⚠️ 顺序要求：必须在 `TtsEngine.playChunk(chunks[i])` **之前**发起，
        //    且**不 await**（否则反而阻塞当前块起播）；下一块通常要 1s+ 后才播，
        //    这点时间足够解码完成，届时 `takePrepared` 自然命中。
        //    若未及完成 ⇒ `takePrepared` 返回 null，播放点自行计算（正确性不变）。
        if (PREDECODE_AHEAD && i + 1 < chunks.length) {
          const nxt = chunks[i + 1];
          void TtsEngine.prepareChunk(nxt);
        }
        // `PLAY_POINT_FIRST=false` 的回退分支：回到"先预取、后合成播放点"的旧顺序
        if (!PLAY_POINT_FIRST && !skipPointSynth) {
          TtsEngine.startPointSynth(chunks[i], synthState);
        }
        // ── 缺口垫片（2026-11-24）：等这一块就绪期间，缺口超过阈值就垫音 ────────────
        // 目的：不让渲染器长时间"零数据"——系统判"没有有效音频"会挂起长时任务并冻结
        // 进程（SDK `SYSTEM_SUSPEND_AUDIO_PLAYBACK_MUTE/NOT_RUNNING`，真机已实证）。
        // 只真等的时候才垫；命中预取（几十毫秒）时零开销。
        if (!skipPointSynth) {
          await TtsEngine.padGapWhileSynth(gen, chunks[i], synthState);
          if (!TtsEngine.alive(gen)) {
            return;
          }
          // 垫片期间用户点了跳段（上一段/下一段/进度条）⇒ 立刻让位给循环顶部消费，
          // 否则会把这一整块播完才响应（垫片已经"补位"过，不该再拖一拍）。
          if (TtsEngine.segTarget >= 0) {
            continue;
          }
        }
        try {
          // T2：断网在预取阶段已实锤（lastNetFailAt 新鲜）⇒ 播放点跳过 doSynth 的
          // 4 次退避重试——那 ~8s 是"渲染器已空 + 应用退避睡眠"的冻结窗口（09:51 实测
          // 熄屏下 3s 即被挂起 31s，垫片音乐迟迟不起）。直接进垫片：书排干瞬间（~0.3s）
          // 渲染器续上音乐；网络是否恢复由垫片内探活检测（首轮探活成功即无缝续播）。
          // 判据已在上面算好（`skipPointSynth` / `cached`，与旧实现逐字等价）。
          if (skipPointSynth) {
            throw new Error('net down (prefetch)');
          }
          // 播放点合成已在上面"优先"发起（`PLAY_POINT_FIRST`），这里只等它的结果。
          // 失败仍走下面既有的完整分流（取消 / 永久错误 / 垫片 / 重试 / toast），语义不变。
          if (synthState.p !== null) {
            await synthState.p;
          }
          if (synthState.err !== null) {
            const se: Error = synthState.err as Error;
            throw se;
          }
          if (!TtsEngine.alive(gen)) {
            return;
          }
          TtsEngine.failStreak = 0;
        } catch (e) {
          const emsg: string = e instanceof Error ? e.message : String(e);
          if (emsg === AI_CANCELLED_MSG) {
            // ── AI 合成被"停止/切书"取消（2026-10-09）─────────────────────────
            // ⚠️ 绝不能当成网络故障：否则用户点了停止，静音垫片反而开始垫音。
            // continue 后由循环条件 `alive(gen)` 决定退出（stopInternal 已 bump gen）。
            hilog.info(DOMAIN, TAG, 'ai synth cancelled (stop/switch) chunk=%{public}d', i);
            continue;
          }
          if (isAiPermanentError(emsg)) {
            // ── 永久性错误（2026-10-10）：立即停，不进垫片、不累计 failStreak ────
            const detail: string = aiPermanentDetail(emsg);
            hilog.error(DOMAIN, TAG, 'ai permanent -> stop: %{public}s', detail);
            TtsEngine.cb?.onToast('AI 语音失败：' + detail);
            TtsEngine.stopInternal('AI 语音不可用，已停止朗读');
            TtsEngine.stopBackground();
            TtsEngine.deactivateSession();
            return;
          }
          TtsEngine.failStreak++;
          hilog.error(DOMAIN, TAG, 'synth fail #%{public}d: %{public}s', TtsEngine.failStreak, emsg);
          // ---------- T2 静音垫片保活：首次失败立即进入（不等 failStreak 累积到暂停阈值）----------
          // 不 setState('paused')：渲染器保持 RUNNING + 持续数据流（静音 PCM），
          // 系统"一致性校验"看到的是正常播放 ⇒ 不触发"无有效音频播放"冻结。
          // 真机复盘（2026-09-24 18:17，pid 48422）：垫片未启用时走的仍是
          // "跳句×5 → 暂停"旧路径（用户实测"疯狂跳段后暂停"）⇒ 垫片必须首次失败即接管，
          // failStreak 1..4 的旧窗口本身就是跳句/断供窗口。
          if (TTS_NET_RESILIENCE && TTS_SILENCE_KEEPALIVE) {
              hilog.warn(DOMAIN, TAG, 'silence keepalive start (net down) chunk=%{public}d', i);
              // 2026-10-12 归因修正：403/握手被拒类失败**不是**网络问题（见 isEngineUnavailable
              // 的注释与真机证据），必须换文案，否则把用户引向"检查网络"这个错误方向。
              TtsEngine.cb?.onToast(isEngineUnavailable(emsg) ? TOAST_ENGINE_DOWN : TOAST_NET_DOWN);
              // ── F2（2026-09-29）：先保底垫音，再谈探活 ─────────────────────────
              // 旧顺序是「先启动探活 → 再 await playSilenceChunk()」，本意是并行；
              // 但 playSilenceChunk 内部第一步要构建垫片 PCM，而旧构建是**同步大循环**，
              // 主线程被占满 11.88 秒 ⇒ 探活的 Promise 回调根本没机会跑，
              // **整个第一轮垫片窗口一片垫音都没发出去**。
              // 真机实证（`Downloads/2.md`）：01:17:39.872 进垫片 → 01:17:53.888 才退出，
              // 这 14.01 秒内 `power: chunk pcmMs=2000`（垫片切片）**零命中**，
              // 同时 `[DfxWriteInterval] write interval too long cost 13556`
              // + 该区间 `IncSoundData` 零命中 ⇒ 音频彻底断流 13.5 秒。
              // 现顺序：先拿（可能已预热好的）垫片切片并发出首片，再并行探活。
              // 预热命中时首片在毫秒级发出；未命中时构建已被 F1 切成不阻塞，也不会再出现空洞。
              const slices0 = await TtsEngine.ensurePadSlices();
              if (slices0.length > 0) {
                await TtsEngine.playSilenceChunk();
                if (!TtsEngine.alive(gen)) {
                  return;
                }
              } else {
                hilog.warn(DOMAIN, TAG, 'silence keepalive: no pad slices yet, probe first');
              }
              let recovered = false;
              // F6：`segTarget >= 0`（用户点了下一段/上一段/进度条）时立即让出，
              // 由外层块循环消费跳转意图；否则 `play()` 会复位 abortFlag 把垫片续播下去，
              // 用户的跳段操作被静默吞掉。
              while (TtsEngine.alive(gen) && !TtsEngine.isPaused() && !recovered
                && TtsEngine.segTarget < 0) {
                // 探活与垫静音并行：串行探活空窗会抽干熄屏缓冲（≤10000ms）再次触发冻结
                const probeOnce = async (): Promise<boolean> => {
                  try {
                    await TtsEngine.ensureSynth(chunks[i], true);
                    return true;
                  } catch (e) {
                    return false;
                  }
                };
                const probe: Promise<boolean> = probeOnce();
                let settled = false;
                probe.then((): void => {
                  settled = true;
                }, (): void => {
                  settled = true;
                });
                while (!settled && TtsEngine.alive(gen) && !TtsEngine.isPaused()
                  && TtsEngine.segTarget < 0) {
                  await TtsEngine.playSilenceChunk();
                }
                recovered = await probe;
                if (!recovered && TtsEngine.segTarget < 0) {
                  hilog.info(DOMAIN, TAG, 'silence keepalive: one probe round failed, keep padding');
                }
              }
              // F6：跳段意图优先于"网络恢复"提示（避免误报"网络已恢复"）
              if (TtsEngine.segTarget >= 0) {
                hilog.info(DOMAIN, TAG, 'silence keepalive end (segment jump) chunk=%{public}d', i);
                continue;
              }
              if (!TtsEngine.alive(gen)) {
                return;
              }
              if (recovered) {
                TtsEngine.failStreak = 0;
                hilog.info(DOMAIN, TAG, 'silence keepalive end (net recovered) chunk=%{public}d', i);
                TtsEngine.cb?.onToast('网络已恢复，继续朗读');
                continue;
              }
              // 用户手动暂停 → 交给循环顶部暂停分支（pausedByNetwork=false，不自动探活）
              continue;
          }
          if (TtsEngine.failStreak >= FAIL_STREAK_PAUSE) {
            // T2 新路径（垫片关闭时的次选）：标记网络暂停（循环自动探活续播）；
            // 旧路径维持"等人工恢复"
            TtsEngine.pausedByNetwork = TTS_NET_RESILIENCE;
            if (TTS_NET_RESILIENCE) {
              TtsEngine.netProbeDueAt = Date.now() + NET_PAUSE_PROBE_MS;
            }
            TtsEngine.setState('paused');
            // 2026-10-12 同样做归因修正（本分支是"垫片关闭"时的次选路径）
            TtsEngine.cb?.onToast(isEngineUnavailable(emsg)
              ? '在线语音暂不可用，已暂停朗读' : '网络异常，已暂停朗读');
            continue;
          }
          if (TTS_NET_RESILIENCE) {
            // T2 新路径：原地重试同一块（doSynth 内已含指数退避），不跳句丢内容
            continue;
          }
          TtsEngine.cb?.onToast('一句合成失败，已跳过');
          i++;
          continue;
        }
        const chunk = chunks[i];
        if (chunk.cachePath.length === 0 || !TtsEngine.fileExists(chunk.cachePath)) {
          if (chunk.needsResynth) {
            // 缓存自检判残缺（2026-12-05）：文件已删，这里**不推进 i**，
            // 下一轮 ensureSynth 会按缓存未命中原地重合成。只放行一次，防死循环。
            chunk.needsResynth = false;
            continue;
          }
          if (chunk.empty) {
            // 合成返回空音频（本块没有可读内容）：允许跳过，但留痕
            hilog.info(DOMAIN, TAG, 'skip empty chunk idx=%{public}d', i);
            i++;
            continue;
          }
          if (chunk.noAudioRetries < CHUNK_NOAUDIO_RETRY_MAX) {
            // 既不是空块、又没有可播音频（旧实现在这里**无日志直接 i++** —— 丢内容不留痕，
            // 例如排队的预取最终失败时 ensureSynth 会「正常返回但没设 cachePath」）：
            // 改为原地重试，下一轮 ensureSynth 若真失败会走上面既有的重试 / 垫片分流。
            chunk.noAudioRetries++;
            hilog.warn(DOMAIN, TAG,
              'chunk without audio idx=%{public}d (attempt %{public}d) -> re-synth: %{public}s',
              i, chunk.noAudioRetries, chunk.text.substring(0, 24));
            continue;
          }
          hilog.error(DOMAIN, TAG, 'chunk without audio after %{public}d attempts -> skip idx=%{public}d text=%{public}s',
            CHUNK_NOAUDIO_RETRY_MAX, i, chunk.text.substring(0, 24));
          TtsEngine.cb?.onToast('一段没有合成出音频，已跳过');
          i++;
          continue;
        }
        // ── 预解码当前块（2026-10-12）────────────────────────────────────────
        // 走到这里说明"网络产物已就绪"。此时**同步等**预解码完成是**值得**的：
        //  · 命中（预取阶段已做完）⇒ 0 开销，直接进 playChunk；
        //  · 未命中（首块、跳转、刚合成完）⇒ 这 ~150ms 本来也要在 playChunk 里花，
        //    提前到这里做**不增加总耗时**，而且能让 playChunk 走同一条快路径
        //    （避免"这次没预解码、下次又预解码"的两套时序）。
        // ⚠️ 必须 await：它是纯计算（无网络），await 只是让下面 playChunk 命中产物。
        // 磁盘命中的历史缓存会在这里顺带过完整性自检；判残缺时文件已删、cachePath 已清，
        // 交给循环顶部「没有可播音频」的分支原地重合成（不推进 i）。
        await TtsEngine.prepareChunk(chunk);
        if (chunk.cachePath.length === 0) {
          continue;
        }
        // 3. 解码 + 停顿拼接 + PCM 播放（completed 或被打断时 resolve）
        try {
          await TtsEngine.playChunk(chunk, i, chunks.length);
        } catch (e) {
          const perr: string = e instanceof Error ? e.message : String(e);
          if (perr === CHUNK_REPAIR_MSG) {
            // 即时解码路径上的残缺自检（预解码没来得及做）：同上，原地重合成
            continue;
          }
          hilog.error(DOMAIN, TAG, 'playChunk err: %{public}s', perr);
          TtsEngine.cb?.onToast('一段播放失败，已跳过');
          i++;
          continue;
        }
        if (!TtsEngine.alive(gen)) {
          return;
        }
        i++;
      }
      if (!TtsEngine.alive(gen)) {
        return;
      }
      spineIndex++;
      TtsEngine.chapterIndex = spineIndex;
    }
  }

  /**
   * 块节点数组 → 合成块队列。
   * nodeIndex 直接用 ReaderKit 块节点下标（空节点占号但无块），
   * charStart 是"原始节点文本"内的字符偏移——即 domPos 的 Y，
   * 因此这里**不能 trim**（trim 会让 Y 整体前移，定位就会偏）。
   */
  /**
   * 套用朗读过滤（掩码）后返回**送合成**的文本（2026-10-10）。
   * 关掉开关 = 原样返回 ⇒ 行为与改动前逐字一致（一键回退）。
   */
  private static speakFiltered(text: string, prefs: TtsPrefs): string {
    if (!prefs.speakFilterEnabled) {
      return text;
    }
    const rules: SpeakFilterRuleLocal[] = parseSpeakFilterText(prefs.speakFilterText);
    if (rules.length === 0) {
      return text;
    }
    return applySpeakFilter(text, rules);
  }

  private static buildQueue(nodes: string[]): QueueChunk[] {
    const prefs = TtsEngine.prefs!;
    const chunks: QueueChunk[] = [];
    // AI 引擎分块调小（800→500 单位）：AI 无流式 ⇒ 首块延迟 ∝ 单块字数（见常量注释）
    const maxUnits: number = TtsEngine.activeEngineId() === 'ai'
      ? AI_CHUNK_MAX_UNITS : CHUNK_MAX_UNITS;
    let carry = false;
    // ── 朗读过滤（2026-10-10）────────────────────────────────────────────────
    // **唯一插点**：在这里把节点文本掩码（等长空格），下游的分段/分块/缓存键/
    // 合成/高亮偏移**全部自动继承**，不需要改任何其它地方。
    // 依据参考项目 `voiceReadFilterApply.ts`：命中片段换等长空格，字符数不变 ⇒
    // 高亮偏移与行号不受影响；掩码后不可读的节点由下面的 hasSpeakableText 自动跳过。
    const rules: SpeakFilterRuleLocal[] = prefs.speakFilterEnabled
      ? parseSpeakFilterText(prefs.speakFilterText) : [];
    let maskedChars: number = 0;
    for (let p = 0; p < nodes.length && chunks.length < MAX_CHUNKS_PER_CHAPTER; p++) {
      const raw0 = nodes[p];
      const raw: string = rules.length > 0 ? applySpeakFilter(raw0, rules) : raw0;
      if (raw !== raw0) {
        maskedChars += countMaskedChars(raw0, raw);
      }
      if (raw.length === 0 || !hasSpeakableText(raw)) {
        continue;
      }
      const segs: SpeakSegment[] = splitParagraphIntoSegments(p, raw, carry, prefs.quoteStyles);
      carry = segs.length > 0 && segs[segs.length - 1].isDialogue && !segs[segs.length - 1].endsSentence;
      for (let s = 0; s < segs.length; s++) {
        const parts = splitSegmentsIntoChunks(segs[s], maxUnits);
        for (let k = 0; k < parts.length; k++) {
          const seg = parts[k];
          const chunk: QueueChunk = {
            text: seg.text,
            isDialogue: seg.isDialogue,
            endsSentence: seg.endsSentence,
            nodeIndex: seg.nodeIndex,
            charStart: seg.charStart,
            voiceId: seg.isDialogue ? prefs.dialogueVoiceId : prefs.narrationVoiceId,
            words: [],
            cachePath: '',
            fmt: '',
            rate: 0,
            ch: 1,
            emotion: '',
            voiceDirect: '',
            prepared: null,
            fresh: false,
            cacheV: 0,
            verifyState: 0,
            needsResynth: false,
            repairs: 0,
            empty: false,
            noAudioRetries: 0
          };          chunks.push(chunk);
        }
      }
    }
    if (chunks.length >= MAX_CHUNKS_PER_CHAPTER) {
      // 2026-12-05：上限从 300 提到 2000 后正常章节到不了这里；真到了必须留痕
      hilog.warn(DOMAIN, TAG, 'chapter too large: chunks capped at %{public}d (nodes=%{public}d)',
        chunks.length, nodes.length);
    }
    // 取证日志：过滤生效时把"掩码掉多少字"打出来（真机核对用）
    if (maskedChars > 0) {
      hilog.info(DOMAIN, TAG, 'speak filter: masked=%{public}d chars rules=%{public}d chunks=%{public}d',
        maskedChars, rules.length, chunks.length);
    }
    return chunks;
  }

  /**
   * 文本框内容 → 真实位置：在块节点数组里就地搜索（合成块永远不跨节点），
   * 优先从当前朗读位置向后找（规避重复句），返回 ReaderKit 坐标。
   */
  static locateText(text: string, fromNode: number, fromChar: number): TtsSegmentPos | null {
    const nodes = TtsEngine.currentNodes;
    if (nodes === null || nodes.length === 0) {
      return null;
    }
    const needle = text.trim();
    if (needle.length === 0) {
      return null;
    }
    const start = Math.max(0, Math.min(fromNode, nodes.length - 1));
    for (let n = start; n < nodes.length; n++) {
      const from = n === start ? Math.max(0, fromChar) : 0;
      const at = nodes[n].indexOf(needle, from);
      if (at >= 0) {
        const hit: TtsSegmentPos = {
          spineIndex: TtsEngine.chapterIndex, nodeIndex: n, charStart: at
        };
        return hit;
      }
    }
    for (let n = 0; n < nodes.length; n++) {
      const at = nodes[n].indexOf(needle);
      if (at >= 0) {
        const hit2: TtsSegmentPos = {
          spineIndex: TtsEngine.chapterIndex, nodeIndex: n, charStart: at
        };
        return hit2;
      }
    }
    return null;
  }

  /**
   * 当前生效的引擎（三引擎架构）。
   * 优先级 **Edge > AI > local**（用户 2026-10-09 口径：「只要开启 edge，直接使用 edge 不允许切换，
   * 需要切换则手动去设置中先关闭」）：
   *  · edge：暗门解锁 **且** prefs 选 edge —— 双重校验，未解锁一律不生效；
   *  · ai：顶栏开关打开 **且** 配置就绪（baseUrl/key 齐）——不受暗门约束；
   *  · local：兜底（默认）。
   * 缓存键/扩展名随引擎隔离，切换引擎互不串缓存。
   */
  private static activeEngineId(): string {
    const prefs = TtsEngine.prefs;
    if (prefs !== null && ListenUnlock.isUnlocked() && prefs.ttsEngine === 'edge') {
      return 'edge';
    }
    if (prefs !== null && prefs.aiTtsEnabled && aiConfigReady(TtsEngine.aiConfigFrom(prefs))) {
      return 'ai';
    }
    return 'local';
  }

  /** TtsPrefs → AI 合成配置（每次现取，保证改配置立刻生效；不做持久化副本） */
  private static aiConfigFrom(prefs: TtsPrefs): AiTtsConfig {
    const cfg: AiTtsConfig = {
      providerId: prefs.aiProviderId,
      baseUrl: prefs.aiTtsBaseUrl,
      apiKey: prefs.aiTtsApiKey,
      model: prefs.aiTtsModel,
      format: prefs.aiFormat,
      instructions: prefs.aiInstructions,
      extraBody: prefs.aiExtraBody,
      extraHeaders: prefs.aiExtraHeaders
    };
    return cfg;
  }

  /**
   * AI 引擎的角色 → 音色槽位翻译（与 `localPersonFor` 同款思路，证据 `:1979-1993`）。
   * `chunk.voiceId` 存的是**角色标签**（prefs 里的 Edge 音色字段值，见 `buildQueue`），
   * 这里把它翻成 AI 的五个槽位之一。
   * ⚠️ 因此 AI 的缓存键必须并入翻译后的音色（见 `cachePathFor` 与 `aiConfigFingerprint`），
   *    否则用户改 AI 音色后 roleTag 不变 ⇒ 命中旧音频。
   */
  private static aiVoiceFor(voiceId: string, prefs: TtsPrefs, direct: string): string {
    // 角色名自动分配（2026-10-10）：直接指定的音色优先于槽位映射
    const d: string = direct.trim();
    if (d.length > 0) {
      return d;
    }
    if (prefs.scheme === 'single') {
      return prefs.aiSingleVoiceId;
    }
    if (voiceId === prefs.dialogueMaleVoiceId) {
      return prefs.aiDialogueMaleVoiceId;
    }
    if (voiceId === prefs.dialogueFemaleVoiceId) {
      return prefs.aiDialogueFemaleVoiceId;
    }
    if (voiceId === prefs.dialogueVoiceId) {
      return prefs.aiDialogueVoiceId;
    }
    return prefs.aiNarrationVoiceId;
  }

  /**
   * 本地引擎音色映射：把 Edge 体系的角色 voiceId 翻译成本地引擎的 person。
   * 角色 → 本地音色的对应：旁白→localNarrationPerson；对白/男生→localDialogueMalePerson；
   * 女生→localDialogueFemalePerson；单音色方案→localSinglePerson；未命中→旁白音色。
   * （voiceId 本身只作角色标签用，本地模式不联网取 Edge 音色。）
   */
  private static localPersonFor(voiceId: string, prefs: TtsPrefs): number {
    if (prefs.scheme === 'single') {
      return prefs.localSinglePerson;
    }
    if (voiceId === prefs.dialogueMaleVoiceId) {
      return prefs.localDialogueMalePerson;
    }
    if (voiceId === prefs.dialogueFemaleVoiceId) {
      return prefs.localDialogueFemalePerson;
    }
    if (voiceId === prefs.dialogueVoiceId) {
      return prefs.localDialogueMalePerson;
    }
    return prefs.localNarrationPerson;
  }

  /** AI 输出格式 → 缓存文件扩展名（仅决定落盘后缀；真正分派看 sidecar 的 fmt） */
  private static aiExtFor(format: string): string {
    const f: string = format.trim().toLowerCase();
    if (f === 'wav') {
      return 'wav';
    }
    if (f === 'pcm') {
      return 'pcm';
    }
    return 'mp3';
  }

  private static cachePathFor(chunk: QueueChunk): string {
    const prefs = TtsEngine.prefs!;
    const engineId: string = TtsEngine.activeEngineId();
    const isLocal: boolean = engineId === 'local';
    const isAi: boolean = engineId === 'ai';
    const rate: number = isLocal ? prefs.localRate : prefs.rate;
    const person: number = isLocal ? TtsEngine.localPersonFor(chunk.voiceId, prefs) : 0;
    let key = engineId + '|' + person + '|' + chunk.voiceId + '|' + rate.toFixed(2) + '|' + prefs.pitch.toFixed(2) + '|' + chunk.text;
    let ext: string = isLocal ? '.wav' : '.mp3';
    if (isAi) {
      // ⚠️ AI 必须并入配置指纹（见 aiConfigFingerprint 的注释）：
      //    chunk.voiceId 只是**角色标签**，用户改「AI 旁白音色」时它不变 ⇒
      //    不加指纹就会命中上一次音色的旧音频（"改了没用"）。
      const cfg: AiTtsConfig = TtsEngine.aiConfigFrom(prefs);
      const resolved: string = TtsEngine.aiVoiceFor(chunk.voiceId, prefs, chunk.voiceDirect);
      // ⚠️ 情绪与"角色直配音色"都必须进键：否则改语气/换角色音色会命中旧音频
      key = key + '|' + aiConfigFingerprint(cfg, resolved)
        + '|emo:' + chunk.emotion + '|dir:' + chunk.voiceDirect;
      ext = '.' + TtsEngine.aiExtFor(cfg.format);
    }
    let hash = 0x811c9dc5;
    for (let i = 0; i < key.length; i++) {
      hash ^= key.charCodeAt(i);
      hash = (hash * 0x01000193) >>> 0;
    }
    return TtsEngine.context !== null ? TtsEngine.context.cacheDir + '/tts/' + hash.toString(16) + ext : '';
  }

  /**
   * AI 说话人识别（对齐 PC 版机制）：对对白块批量标注 male/female/unknown，
   * 分别套用 男生音色/女生音色/对白音色。失败静默回落（保持统一对白音色）。
   */
  /**
   * 节点文本清洗（上下文用：折叠空白、限长，控制 prompt 体积）
   * @param maxLen 0 = 不限长
   */
  private static cleanNodeText(raw: string, maxLen: number): string {
    const t: string = raw.replace(/\s+/g, ' ').trim();
    if (maxLen > 0 && t.length > maxLen) {
      return t.substring(0, maxLen) + '…';
    }
    return t;
  }

  /** 某节点是否为"纯对白"（切段后有效内容全是对白、无旁白引导语） */
  private static isPureDialogueNode(text: string, prefs: TtsPrefs): boolean {
    const segs: SpeakSegment[] = splitParagraphIntoSegments(0, text, false, prefs.quoteStyles);
    let has: boolean = false;
    for (let i = 0; i < segs.length; i++) {
      if (segs[i].text.trim().length === 0) {
        continue;
      }
      if (!segs[i].isDialogue) {
        return false;
      }
      has = true;
    }
    return has;
  }

  /**
   * 收集说话人判断用的**上下文**（2026-10-10 修复：原来只取相邻 1 个节点，太浅）。
   *
   * 语义对齐参考项目 `voiceReadSpeakerContext.ts:47-118`：
   * 向两侧**穿过纯对白节点**，收到首个非纯对白节点后**再多收一个**即停；
   * 单向最多 {@link SPEAKER_CTX_MAX_NODES} 个节点、每节点限 {@link SPEAKER_CTX_NODE_CHARS} 字。
   * 为什么重要：连续对白（无"某某道"引导语）时，浅上下文会让 LLM 只能瞎猜性别。
   */
  private static collectSpeakerContext(nodes: string[], nodeIndex: number,
    prefs: TtsPrefs): string[] {
    const before: string[] = [];
    let state: number = 0; // 0=seek 1=extra 2=done
    for (let d = 1; state !== 2 && before.length < SPEAKER_CTX_MAX_NODES; d++) {
      const idx: number = nodeIndex - d;
      if (idx < 0) {
        break;
      }
      const t: string = TtsEngine.cleanNodeText(nodes[idx], SPEAKER_CTX_NODE_CHARS);
      if (t.length === 0) {
        continue;
      }
      before.unshift(t); // 由远到近
      if (state === 0) {
        if (!TtsEngine.isPureDialogueNode(t, prefs)) {
          state = 1;
        }
      } else {
        state = 2;
      }
    }
    const after: string[] = [];
    state = 0;
    for (let d = 1; state !== 2 && after.length < SPEAKER_CTX_MAX_NODES; d++) {
      const idx: number = nodeIndex + d;
      if (idx >= nodes.length) {
        break;
      }
      const t: string = TtsEngine.cleanNodeText(nodes[idx], SPEAKER_CTX_NODE_CHARS);
      if (t.length === 0) {
        continue;
      }
      after.push(t); // 由近到远
      if (state === 0) {
        if (!TtsEngine.isPureDialogueNode(t, prefs)) {
          state = 1;
        }
      } else {
        state = 2;
      }
    }
    const out: string[] = [];
    out.push(before.join(' / '));
    out.push(after.join(' / '));
    return out;
  }

  /**
   * 合成用配置（2026-10-10）：把 LLM 标注的语气拼进 `instructions`。
   * 仅当该服务商 `supportsEmotion` 才拼 —— MiniMax 只吃固定枚举，拼了也会被静默忽略。
   * （开关 `aiEmotionEnabled` 已在说话人识别阶段生效：关掉时 chunk.emotion 就是空串）
   */
  private static aiConfigForSynth(prefs: TtsPrefs, chunk: QueueChunk): AiTtsConfig {
    const cfg: AiTtsConfig = TtsEngine.aiConfigFrom(prefs);
    const emo: string = chunk.emotion.trim();
    if (emo.length === 0) {
      return cfg;
    }
    const meta: AiProviderMeta | null = aiProviderMetaOf(cfg.providerId);
    if (meta === null || !meta.supportsEmotion) {
      return cfg;
    }
    const base: string = prefs.aiInstructions.trim();
    cfg.instructions = base.length > 0 ? base + '。本条语气：' + emo : '本条语气：' + emo;
    return cfg;
  }

  /**
   * 角色名 → 音色（**稳定哈希**：同一角色全书同一声音）。
   *
   * 这是用户拍板的"低成本折中"：不需要角色卡、不需要 AI 书籍分析。
   * 池 = 该服务商建议音色中与性别匹配的项，并**排除旁白音色**（避免旁白与角色同声）。
   * @returns `''` = 池为空 ⇒ 调用方回落男/女槽位（保命线，绝不因为缺池而失声）
   */
  private static pickVoiceForName(name: string, kind: SpeakerKind, prefs: TtsPrefs): string {
    const pool: AiVoiceOption[] = aiVoiceOptionsFor(prefs.aiProviderId);
    const cand: string[] = [];
    for (let i = 0; i < pool.length; i++) {
      const id: string = pool[i].id;
      if (id === prefs.aiNarrationVoiceId) {
        continue;
      }
      const g: string = pool[i].gender;
      if (kind === 'male' && g !== 'male') {
        continue;
      }
      if (kind === 'female' && g !== 'female') {
        continue;
      }
      cand.push(id);
    }
    if (cand.length === 0) {
      return '';
    }
    // FNV-1a（与缓存哈希同族）：同名 ⇒ 同音色，跨章稳定
    let h: number = 0x811c9dc5;
    for (let i = 0; i < name.length; i++) {
      h ^= name.charCodeAt(i);
      h = (h * 0x01000193) >>> 0;
    }
    return cand[h % cand.length];
  }

  /**
   * **后台**执行说话人识别（不阻塞首声）—— 见 `run()` 里的回归修复注释。
   *
   * 语义变化（必须知道）：
   *   · 首块及其预取可能在识别结果到达前就完成合成 ⇒ 那几块用默认对白音色；
   *   · 识别结果对**尚未合成**的块生效（`doSynth`/`cachePathFor` 在合成时才读 `chunk.voiceId`）；
   *   · 会话已切换/停止时不写日志（`alive(gen)` 守卫），但不影响内存中的改写（无害）。
   */
  private static runSpeakerRecognitionBg(gen: number, chunks: QueueChunk[],
    nodes: string[]): void {
    const t0: number = Date.now();
    TtsEngine.applySpeakerRecognition(chunks, nodes).then((): void => {
      if (!TtsEngine.alive(gen)) {
        return;
      }
      hilog.info(DOMAIN, TAG, 'speaker recognition bg done ms=%{public}d', Date.now() - t0);
    }, (e: Object): void => {
      hilog.warn(DOMAIN, TAG, 'speaker recognition bg fail ms=%{public}d err=%{public}s',
        Date.now() - t0, String(e));
    });
  }

  private static async applySpeakerRecognition(chunks: QueueChunk[], nodes: string[]): Promise<void> {
    const t0: number = Date.now();
    const prefs = TtsEngine.prefs!;
    const items: SpeakerItem[] = [];
    const itemChunks: QueueChunk[] = [];
    // 审查修复（2026-10-10）：原来 `items.length < 50` 一刀切 ⇒ **长章节后半段男女声失效**。
    // 现在收集**全部**对白块（上下文按 collectSpeakerContext 扩到最多 15 个节点），
    // 再按批（每批 ≤ SPEAKER_BATCH）顺序调用，单批失败只影响该批。
    for (let i = 0; i < chunks.length && items.length < SPEAKER_MAX_ITEMS; i++) {
      const c = chunks[i];
      if (!c.isDialogue) {
        continue;
      }
      const ctx: string[] = TtsEngine.collectSpeakerContext(nodes, c.nodeIndex, prefs);
      const item: SpeakerItem = { text: c.text, before: ctx[0], after: ctx[1] };
      items.push(item);
      itemChunks.push(c);
    }
    if (items.length === 0) {
      return;
    }
    // ── 能力判定（2026-10-10）────────────────────────────────────────────────
    // 情绪：仅 AI 引擎 + 开关开 + 该服务商真支持（否则就是"假控件"，见 §F5）
    const engineId: string = TtsEngine.activeEngineId();
    const cfgNow: AiTtsConfig = TtsEngine.aiConfigFrom(prefs);
    const metaNow: AiProviderMeta | null = aiProviderMetaOf(cfgNow.providerId);
    const wantEmotion: boolean = engineId === 'ai' && prefs.aiEmotionEnabled
      && metaNow !== null && metaNow.supportsEmotion;
    // 角色名→音色：只在 AI 引擎下生效（Edge/local 的槽位体系不同，属刻意取舍）
    const wantNameMap: boolean = engineId === 'ai';

    // ① 先**全部**分类（分批串行），拿到 labels 后再统一统计说话人
    const labels: SpeakerLabel[] = [];
    let failCount: number = 0;
    for (let off = 0; off < items.length; off += SPEAKER_BATCH) {
      const end: number = Math.min(off + SPEAKER_BATCH, items.length);
      const slice: SpeakerItem[] = items.slice(off, end);
      try {
        const ls: SpeakerLabel[] = await classifyDialogueLabels(
          prefs.aiBaseUrl, prefs.aiApiKey, prefs.aiModel, slice, wantEmotion);
        for (let k = 0; k < slice.length; k++) {
          if (k < ls.length) {
            labels.push(ls[k]);
          } else {
            const empty: SpeakerLabel = { kind: 'unknown', speaker: '', emotion: '' };
            labels.push(empty);
          }
        }
      } catch (e) {
        failCount++;
        hilog.warn(DOMAIN, TAG, 'speaker batch %{public}d failed: %{public}s',
          off / SPEAKER_BATCH, e instanceof Error ? e.message : String(e));
        for (let k = 0; k < slice.length; k++) {
          const empty: SpeakerLabel = { kind: 'unknown', speaker: '', emotion: '' };
          labels.push(empty);
        }
      }
    }

    // ② 统计说话人出现次数（**同章 ≥2 次才启用名字映射** ⇒ 过滤 LLM 起名噪声）
    const counts: Map<string, number> = new Map();
    for (let i = 0; i < labels.length; i++) {
      const nm: string = labels[i].speaker;
      if (nm.length === 0) {
        continue;
      }
      const cur = counts.get(nm);
      counts.set(nm, cur === undefined ? 1 : cur + 1);
    }

    // ③ 赋值：情绪（原样带给合成）+ 角色直配音色（优先）+ 男/女槽位（兜底）
    let namedCount: number = 0;
    for (let i = 0; i < itemChunks.length; i++) {
      if (i >= labels.length) {
        break;
      }
      const c = itemChunks[i];
      const lb: SpeakerLabel = labels[i];
      c.emotion = wantEmotion ? lb.emotion : '';
      const nm: string = lb.speaker;
      const cnt = counts.get(nm);
      if (wantNameMap && nm.length > 0 && cnt !== undefined && cnt >= 2) {
        const v: string = TtsEngine.pickVoiceForName(nm, lb.kind, prefs);
        if (v.length > 0) {
          c.voiceDirect = v;
          namedCount++;
          continue;
        }
      }
      if (lb.kind === 'male') {
        c.voiceId = prefs.dialogueMaleVoiceId;
      } else if (lb.kind === 'female') {
        c.voiceId = prefs.dialogueFemaleVoiceId;
      }
    }
    hilog.info(DOMAIN, TAG,
      'speaker recognition: items=%{public}d failedBatches=%{public}d named=%{public}d emotion=%{public}s ms=%{public}d',
      items.length, failCount, namedCount, String(wantEmotion), Date.now() - t0);
  }

  /** 合成（3 次重试 + 缓存）；同块并发只跑一次（按 cachePath 去重）
   * @throws 合成 3 次均失败时抛出
   */
  private static async ensureSynth(chunk: QueueChunk, urgent: boolean): Promise<void> {
    // ── ★ 2026-10-10 新增不变量：`chunk.cachePath` 必须与**当前**映射一致 ──────────
    // 映射 = (engineId, 音色, 语速/音调, AI 配置, 情绪, 角色直配音色)，全部进 `cachePathFor`。
    //
    // 为什么必须（**说话人识别改后台后暴露的真实缺陷**）：
    //   识别返回之前就已被预取的块（Edge `NET_PREFETCH_AHEAD=4`）是按**默认对白音色**合成的；
    //   识别结果一到，`voiceId/voiceDirect/emotion` 被改写，但 `chunk.cachePath` 还指向旧映射
    //   ⇒ 旧逻辑会直接"缓存命中"并**用错音色播出去**（表现为：每章开头几块男女声没生效）。
    //   现在先算路径、不一致就把 `cachePath` 作废 ⇒ 尚未播放的块会用**正确音色**重新合成；
    //   已经播出去的块不会再走这里，因此不受影响。
    // 代价：Edge 每章最多多合成 4 次（免费）；AI 每章最多多 4 次计费调用（可接受，且只在前几块）。
    const path: string = TtsEngine.cachePathFor(chunk);
    if (path.length === 0) {
      return;
    }
    if (chunk.cachePath !== path) {
      // 磁盘文件保留（对旧映射仍是有效缓存），只是本块不再引用它。
      // 内存里的旧词表一并作废：它是按旧映射（旧音色/语速）合成的，留着会让
      // loadWordsSidecar 提前返回，自检也会拿错词表去比。
      chunk.cachePath = '';
      chunk.words = [];
      chunk.fresh = false;
      chunk.cacheV = 0;
      chunk.verifyState = VERIFY_NONE; // 换了映射：新路径上的缓存要重新走一遍提前校验
    }
    if (chunk.cachePath.length > 0 && chunk.words.length > 0
      && TtsEngine.fileExists(chunk.cachePath)) {
      return;
    }
    // 缓存命中要求 mp3 + 词表 sidecar 双文件（词表是停顿拼接/句级显示的原料）
    if (TtsEngine.fileExists(path) && TtsEngine.fileExists(path + '.json')) {
      chunk.cachePath = path;
      // 磁盘命中 = 可能是历史缓存（含旧客户端入库的半截音频）⇒ 标「未验证」，
      // 预解码时过 chunkLooksTruncated 自检（见 CHUNK_INTEGRITY_CHECK）；
      // sidecar 若带完整性标记 v=1，loadWordsSidecar 会把 cacheV 置 1，自检自动跳过
      chunk.fresh = false;
      chunk.cacheV = 0;
      return;
    }
    const running = TtsEngine.synthInFlight.get(path);
    if (running !== undefined) {
      const r = await running;
      if (r === 1) {
        chunk.cachePath = path;
        chunk.fresh = true; // 同一进程内刚合成出来的结果（新客户端只认完整 turn.end）
      }
      return;
    }
    const task = TtsEngine.doSynth(chunk, path, urgent);
    TtsEngine.synthInFlight.set(path, task);
    try {
      const r = await task;
      if (r === 1) {
        chunk.cachePath = path;
        chunk.fresh = true;
      }
    } finally {
      TtsEngine.synthInFlight.delete(path);
      TtsEngine.pumpSynthWaiters();
    }
  }

  /** @returns 1=已写缓存文件；0=无可读内容（空块）；合成失败抛异常
   *  @param urgent true = 播放点需要（AI 引擎下插队到预取之前，见 aiSynthSerial 注释）
   */
  private static async doSynth(chunk: QueueChunk, path: string, urgent: boolean): Promise<number> {
    const prefs = TtsEngine.prefs!;
    const voice = chunk.voiceId;
    const engineId: string = TtsEngine.activeEngineId();
    let lastErr: Error = new Error('未知错误');
    // T2 新路径：重试 3 → NET_RETRY_ATTEMPTS(4) 次，退避 500ms 指数递增。
    // 依据：真机日志 link-down 场景每次握手失败墙钟 ~3.2s，旧退避(250/500/750ms)
    // 3 次机会约 10s 即烧光，指数退避把单次 doSynth 的抗抖窗口拉到 ~20s。
    // ⚠️ AI 单独取 AI_RETRY_ATTEMPTS(2)：按字符计费，重试=重复计费（方案 §6.4）。
    const attempts: number = engineId === 'ai'
      ? AI_RETRY_ATTEMPTS
      : (TTS_NET_RESILIENCE ? NET_RETRY_ATTEMPTS : 3);
    for (let attempt = 0; attempt < attempts; attempt++) {
      try {
        let audioData: ArrayBuffer;
        if (engineId === 'local') {
          // 本地引擎（Core Speech Kit）：端侧合成、无网可用；输出 WAV(16k/单声道/S16LE)。
          // 无词级时间戳 ⇒ words 空（停顿拼接/句级时间轴自动降级），停顿改由
          // LocalTtsClient 以官方文本标记 [pN] 注入（句末/句中独立可调）。
          const person: number = TtsEngine.localPersonFor(voice, prefs);
          audioData = await synthesizeLocalWav(chunk.text, prefs.localRate, person,
            prefs.pauseSentenceMs, prefs.pauseCommaMs);
          chunk.words = [];
        } else if (engineId === 'ai') {
          // ── AI 听书（2026-10-09 新增）─────────────────────────────────────
          // rate/pitch 传 1.0 基准口径（厂商映射在 provider 内做）；
          // 无词级时间戳 ⇒ words=[]（与本地引擎同级降级，方案 §5.6）；
          // fmt/rate/ch 落 sidecar，playChunk 据此走 PcmShape 归一化（§5.4/§5.5）。
          const req: AiSynthReq = {
            text: chunk.text,
            voiceId: TtsEngine.aiVoiceFor(voice, prefs, chunk.voiceDirect),
            rate: prefs.rate,
            pitch: prefs.pitch,
            cfg: TtsEngine.aiConfigForSynth(prefs, chunk)
          };
          const token: AiCancelToken = { cancelled: false };
          TtsEngine.aiCancels.set(path, token);
          // 取证日志（2026-10-10）：把「角色标签 → 实际音色」打出来。
          // 由来：用户反馈"AI 男女声似乎没用"，而日志证明 `classify ok items=44` 分类是成功的
          // ⇒ 真正原因是**四个槽位都回落成同一个音色**（默认值还是 OpenAI 的 onyx/nova，
          //    本机服务认不出）。有了这行，下次一眼就能看出角色是否真的换了音色。
          hilog.info(DOMAIN, TAG, 'ai synth req role=%{public}s voice=%{public}s chars=%{public}d',
            voice, req.voiceId, chunk.text.length);
          try {
            const r: AiSynthRes = await aiSynthesize(req, token, urgent);
            audioData = r.data;
            chunk.words = [];
            chunk.fmt = r.format;
            chunk.rate = r.sampleRate;
            chunk.ch = r.channels;
          } finally {
            TtsEngine.aiCancels.delete(path);
          }
        } else {
          const r = await synthesizeOnce(chunk.text, voice, prefs.rate, prefs.pitch);
          audioData = r.mp3;
          chunk.words = r.words;
        }
        if (audioData.byteLength === 0) {
          // 空块（无可读内容）视为成功，cachePath 留空即跳过
          chunk.empty = true;
          return 0;
        }
        const f = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
        fs.writeSync(f.fd, audioData);
        fs.closeSync(f.fd);
        // 词表 + fmt/rate/ch 随音频落盘（跨会话恢复停顿拼接/句级显示/音频规格所需）
        TtsEngine.writeWordsSidecar(path, chunk.words, chunk.fmt, chunk.rate, chunk.ch);
        // 本进程内新鲜合成（Edge 侧只认完整 turn.end）⇒ 可信，预解码时不再做缓存自检
        chunk.fresh = true;
        chunk.cacheV = 1;
        chunk.empty = false;
        return 1;
      } catch (e) {
        lastErr = e instanceof Error ? e : new Error(String(e));
        // 永久性错误（接口不存在/鉴权失败/参数被拒）：重试毫无意义，立刻抛出
        // （既省时间，也避免按字符计费的服务被重复扣费）
        if (isAiPermanentError(lastErr.message)) {
          hilog.error(DOMAIN, TAG, 'ai permanent fail (no retry): %{public}s',
            aiPermanentDetail(lastErr.message));
          throw lastErr;
        }
        // F4：新路径查 NET_RETRY_BACKOFF_MS 表（300/600/1200/2400ms）；
        // 旧路径仍是 250/500/750ms（netRetryBackoffMs 内部分流，旧行为逐字保留）
        await TtsEngine.sleep(netRetryBackoffMs(attempt));
      }
    }
    throw lastErr;
  }

  /**
   * sidecar：`<hash>.<ext>.json`。内容 = 词表 + （**仅 AI 产物**）音频规格。
   *
   * 向后兼容契约（很重要，决定了老缓存能不能继续用）：
   *  · 非 AI 路径传 fmt='' ⇒ JSON 里**不写** fmt/rate/ch 三个字段
   *    ⇒ 老文件读出来与改动前完全一致，playChunk 走老分支，Edge/本地零回归；
   *  · AI 路径写 fmt/rate/ch ⇒ playChunk 走 PcmShape 归一化（方案 §5.4/§5.5）。
   */
  private static writeWordsSidecar(path: string, words: WordSpan[], fmt: string,
    rate: number, ch: number): void {
    try {
      const arr: string[] = [];
      for (let i = 0; i < words.length; i++) {
        const w = words[i];
        const esc = w.text.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
        arr.push(`{"text":"${esc}","startMs":${w.startMs},"endMs":${w.endMs}}`);
      }
      let json = '{"words":[' + arr.join(',') + ']';
      const f2: string = fmt.trim().toLowerCase();
      if (f2.length > 0) {
        json += ',"fmt":"' + f2 + '","rate":' + Math.max(0, Math.floor(rate))
          + ',"ch":' + (ch < 1 ? 1 : Math.floor(ch));
      }
      // 完整性标记（2026-12-05）：新客户端写盘一律带 v=1，之后从磁盘命中也不再做残缺自检
      json += ',"v":1}';
      const f = fs.openSync(path + '.json', fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      fs.writeSync(f.fd, json);
      fs.closeSync(f.fd);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'write sidecar err %{public}s', e instanceof Error ? e.message : String(e));
    }
  }

  /** 缓存命中时从 sidecar 恢复词表 */
  private static loadWordsSidecar(chunk: QueueChunk): void {
    if (chunk.words.length > 0 || chunk.cachePath.length === 0) {
      return;
    }
    try {
      const path = chunk.cachePath + '.json';
      if (!TtsEngine.fileExists(path)) {
        return;
      }
      const stat = fs.statSync(path);
      const buf = new ArrayBuffer(stat.size);
      const f = fs.openSync(path, fs.OpenMode.READ_ONLY);
      fs.readSync(f.fd, buf);
      fs.closeSync(f.fd);
      const text = util.TextDecoder.create('utf-8').decodeToString(new Uint8Array(buf));
      const root = JSON.parse(text) as Record<string, Object>;
      // ── 完整性标记（2026-12-05）：v=1 = 新客户端写入，预解码时跳过残缺自检 ──────────
      const vRaw = root['v'];
      if (typeof vRaw === 'number') {
        chunk.cacheV = vRaw;
      }
      // ── AI 音频规格（老文件没有这三项 ⇒ fmt 保持 '' ⇒ playChunk 走老分支）──────
      // 必须在下面的 `Array.isArray(rawArr)` 提前 return **之前**读取，
      // 因为 AI 产物的 sidecar 里 words 是空数组，但没有 fmt 就没有归一化。
      const fmtRaw = root['fmt'];
      if (typeof fmtRaw === 'string') {
        const fs2 = (fmtRaw as string).trim().toLowerCase();
        if (fs2 === 'mp3' || fs2 === 'wav' || fs2 === 'pcm') {
          chunk.fmt = fs2;
        }
      }
      const rateRaw = root['rate'];
      if (typeof rateRaw === 'number') {
        chunk.rate = Math.max(0, Math.floor(rateRaw as number));
      }
      const chRaw = root['ch'];
      if (typeof chRaw === 'number') {
        const c2 = Math.floor(chRaw as number);
        chunk.ch = c2 < 1 ? 1 : c2;
      }
      const rawArr = root['words'];
      if (!Array.isArray(rawArr)) {
        return;
      }
      const arrSrc = rawArr as Array<Object>;
      const words: WordSpan[] = [];
      for (let i = 0; i < arrSrc.length; i++) {
        const o = arrSrc[i] as Record<string, Object>;
        const t = o['text'];
        const s = o['startMs'];
        const e2 = o['endMs'];
        if (typeof t === 'string' && typeof s === 'number' && typeof e2 === 'number') {
          const w: WordSpan = { text: t as string, startMs: s as number, endMs: e2 as number };
          words.push(w);
        }
      }
      chunk.words = words;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'load sidecar err %{public}s', e instanceof Error ? e.message : String(e));
    }
  }

  private static prefetch(chunks: QueueChunk[], index: number): void {
    if (index >= chunks.length) {
      return;
    }
    const c = chunks[index];
    // 已有缓存（含"上一次预取刚合成完"的情形）：仍要确保**预解码**跟上
    if (c.cachePath.length > 0) {
      void TtsEngine.prepareChunk(c);
      return;
    }
    if (!hasSpeakableText(c.text)) {
      return;
    }
    const path = TtsEngine.cachePathFor(c);
    if (path.length === 0 || TtsEngine.synthInFlight.has(path)) {
      return;
    }
    if (TtsEngine.fileExists(path) && TtsEngine.fileExists(path + '.json')) {
      // 磁盘命中（2026-12-06 改）：在预取阶段就校验 + 预解码，不再等播放点。见 verifyCachedEarly
      TtsEngine.verifyCachedEarly(c, path);
      return;
    }
    // 并发闸门（2026-12-05，见 MAX_SYNTH_IN_FLIGHT）：在飞的已满 ⇒ 排队，有任务完成再放行。
    // 播放点自己的合成（ensureSynth 的 owner 路径）不经过这里，永远可以直接发起。
    if (MAX_SYNTH_IN_FLIGHT > 0 && TtsEngine.activeEngineId() !== 'ai'
      && TtsEngine.synthInFlight.size >= MAX_SYNTH_IN_FLIGHT) {
      if (!TtsEngine.synthWaiterPaths.has(path)) {
        const w: SynthWaiter = { chunk: c, path: path, gen: TtsEngine.sessionGen };
        TtsEngine.synthWaiterPaths.add(path);
        TtsEngine.synthWaiters.push(w);
      }
      return;
    }
    TtsEngine.startPrefetch(c, path);
  }

  /**
   * 预取阶段的**提前校验**（2026-12-06，用户真机日志驱动）。
   *
   * 来由：2026-12-05 那版把历史缓存的残缺自检放在「轮到它播放的那一刻」，判残缺后只能当场
   * 重新合成 —— 等 Edge 的 5~6 秒全变成了垫片（`日志.md` 00:27:10.873 判残缺 →
   * 00:27:11.288 垫片开始 → 00:27:16.670 才合成回来，`waited=6025 ms`）。坏段多的书
   * 听起来就是「每段结束都垫几秒」。
   *
   * 现在：磁盘命中的块在预取窗口里（提前约 `PREFETCH_TARGET_SEC`）就预解码，顺带过
   * `chunkLooksTruncated` 自检；判残缺 ⇒ 立刻在后台重合成。修复被前面正在播的音频遮住，
   * 播放点拿到的已经是修好的块。顺便这些块也不再在播放点做解码拼接（旧实现约 150ms）。
   *
   * 原生解码并发有上限（`EARLY_VERIFY_CONCURRENCY`）：窗口里可能一下子有二三十块磁盘缓存，
   * 同时起几十个解码器不合适，所以排队串着做；没轮到的下一轮循环还会再排。
   * 只有「刚点开始 / 跳段」落在坏块上的那一块躲不开（它已经在播放点），垫片只此一次。
   */
  private static verifyCachedEarly(c: QueueChunk, path: string): void {
    if (!PREDECODE_AHEAD) {
      return; // 预解码关闭时不做提前校验；播放点的即时解码路径仍会自检
    }
    if (c.verifyState !== VERIFY_NONE || c.fresh || c.repairs > 0) {
      return; // 已排上 / 已查过 / 本进程刚合成的
    }
    c.verifyState = VERIFY_QUEUED;
    c.cachePath = path; // 让 prepareChunk 能读盘；播放点的 ensureSynth 会得到同一个路径
    TtsEngine.verifyQueue.push(c);
    TtsEngine.pumpVerifyQueue();
  }

  /** 放行提前校验队列（在飞数未满时逐个启动；完成一块再启下一块） */
  private static pumpVerifyQueue(): void {
    while (EARLY_VERIFY_CONCURRENCY > 0 && TtsEngine.verifyInFlight < EARLY_VERIFY_CONCURRENCY
      && TtsEngine.verifyQueue.length > 0) {
      const c: QueueChunk | undefined = TtsEngine.verifyQueue.shift();
      if (c === undefined) {
        return;
      }
      const path: string = c.cachePath;
      TtsEngine.verifyInFlight++;
      const done = (): void => {
        TtsEngine.verifyInFlight--;
        c.verifyState = VERIFY_DONE;
        if (c.cachePath.length === 0 && c.needsResynth && path.length > 0
          && !TtsEngine.synthInFlight.has(path)) {
          // 历史坏缓存：现在就在后台重合成。修复优先于普通预取，所以不经过并发闸门。
          TtsEngine.startPrefetch(c, path);
        }
        TtsEngine.pumpVerifyQueue();
      };
      void TtsEngine.prepareChunk(c).then((): void => {
        done();
      }, (): void => {
        done(); // 预解码异常：交给播放点自行处理
      });
    }
  }

  /** 真正发起一次预取合成（`prefetch()` 通过并发闸门后调用） */
  private static startPrefetch(c: QueueChunk, path: string): void {
    const task = TtsEngine.doSynth(c, path, false).then((r: number): number => {
      if (r === 1) {
        c.cachePath = path;
        c.needsResynth = false; // 后台修复成功：播放点不必再走「原地重合成」分支
        TtsEngine.lastNetFailAt = 0; // 合成成功 ⇒ 网络在通，清除断网标记
        // 合成产物已落盘 ⇒ 立刻做预解码（这是本次"治咔哒"的关键一环：
        // 把本地处理也搬到预取阶段，播放点才能 0 等待）
        void TtsEngine.prepareChunk(c);
      }
      return r;
    }).catch((e: Error): number => {
      if (isAiPermanentError(e.message)) {
        // 永久性错误：**不**当成断网（否则会把 lastNetFailAt 刷新 ⇒ 播放点跳过重试
        // 直接进静音垫片 ⇒ 无限垫音，真机日志 L2782-2783 实证）。改为熔断。
        TtsEngine.aiFatalMsg = aiPermanentDetail(e.message);
        hilog.error(DOMAIN, TAG, 'prefetch ai permanent -> fatal: %{public}s', TtsEngine.aiFatalMsg);
        return -1;
      }
      TtsEngine.lastNetFailAt = Date.now(); // 断网实锤（此时书还在播 ⇒ 应用不可冻结）
      hilog.warn(DOMAIN, TAG, 'prefetch fail: %{public}s', e.message);
      // F2：断网第一时间预热垫片。真机窗口（`Downloads/2.md`）：首次预取失败 01:17:17.641
      // → 真正进入垫片 01:17:39.872，中间有 22 秒书还在播 ⇒ 足够把垫片建好（F1 后约 2s）。
      TtsEngine.prewarmPad();
      return -1;
    });
    TtsEngine.synthInFlight.set(path, task);
    task.finally((): void => {
      TtsEngine.synthInFlight.delete(path);
      TtsEngine.pumpSynthWaiters();
    });
  }

  /**
   * 放行排队的预取：有合成任务完成时调用，直到在飞数重新达到闸门或队列排空。
   * 跳过三类：会话已换（停止 / 跳章后的旧请求）、已经被别人合成出来的、播放点正在合成的。
   */
  private static pumpSynthWaiters(): void {
    while (TtsEngine.synthWaiters.length > 0 && TtsEngine.synthInFlight.size < MAX_SYNTH_IN_FLIGHT) {
      const w: SynthWaiter | undefined = TtsEngine.synthWaiters.shift();
      if (w === undefined) {
        return;
      }
      TtsEngine.synthWaiterPaths.delete(w.path);
      if (w.gen !== TtsEngine.sessionGen) {
        continue;
      }
      const c: QueueChunk = w.chunk;
      if (c.cachePath.length > 0 || TtsEngine.synthInFlight.has(w.path)
        || (TtsEngine.fileExists(w.path) && TtsEngine.fileExists(w.path + '.json'))) {
        // 已被别人合成出来 / 播放点正在合成 / 磁盘已有完整缓存：等播放点按磁盘命中加载即可
        continue;
      }
      TtsEngine.startPrefetch(c, w.path);
    }
  }

  /** 会话切换（停止 / 跳章）时清空排队：旧会话的预取不再占位，同一路径也能被新会话重新排队 */
  private static resetSynthWaiters(): void {
    TtsEngine.synthWaiters = [];
    TtsEngine.synthWaiterPaths = new Set();
    // 提前校验队列一并清空：还排着没查的块退回「未排」，新会话的预取窗口会重新排它们
    for (let i = 0; i < TtsEngine.verifyQueue.length; i++) {
      TtsEngine.verifyQueue[i].verifyState = VERIFY_NONE;
    }
    TtsEngine.verifyQueue = [];
  }

  /** 单块音频时长估算（秒）：已预解码用真实值，否则按语速估 —— 只用于预取窗口 */
  private static estimateSec(c: QueueChunk): number {
    const p: PreparedChunk | null = c.prepared;
    if (p !== null && p.sampleRate > 0) {
      return p.pcm.length / p.sampleRate;
    }
    const rate: number = TtsEngine.prefs !== null && TtsEngine.prefs.rate > 0 ? TtsEngine.prefs.rate : 1;
    return c.text.length / (EST_CHARS_PER_SEC * rate);
  }

  /**
   * 按秒预取窗口（2026-12-05，见 `PREFETCH_BY_SECONDS`）：从第 i 块的下一块往后，
   * 一直预取到「排队的后续音频 ≥ PREFETCH_TARGET_SEC」为止；本章余量不够就把
   * 下一章接进同一个窗口（先用 `prepareNextChapter` 建好队列，再预取它的前几块）。
   * 所以换章不再有「只备 2 块」的薄弱点 —— 那正是日志里 3 次垫片全部出现的位置。
   */
  private static prefetchWindow(chunks: QueueChunk[], i: number, spine: number): void {
    let aheadSec: number = 0;
    let k: number = i + 1;
    while (k < chunks.length && aheadSec < PREFETCH_TARGET_SEC && k - i <= PREFETCH_MAX_CHUNKS) {
      aheadSec += TtsEngine.estimateSec(chunks[k]);
      TtsEngine.prefetch(chunks, k);
      k++;
    }
    if (aheadSec >= PREFETCH_TARGET_SEC) {
      return;
    }
    const plan: NextChapterPlan | null = TtsEngine.nextChapterPlan;
    if (plan !== null && plan.spine === spine + 1) {
      let q: number = 0;
      while (q < plan.chunks.length && aheadSec < PREFETCH_TARGET_SEC && q < PREFETCH_MAX_CHUNKS) {
        aheadSec += TtsEngine.estimateSec(plan.chunks[q]);
        TtsEngine.prefetch(plan.chunks, q);
        q++;
      }
    } else {
      TtsEngine.prepareNextChapter(TtsEngine.sessionGen, spine + 1);
    }
  }

  // ---------- 换章不再断流：跨章预取 / 播放点优先 / 缺口垫片（2026-11-24）----------

  /** 丢弃跨章预取产物（会话结束 / 换书时调用；在飞的任务靠 `alive(gen)` 自行作废） */
  private static clearNextChapterPlan(): void {
    TtsEngine.nextChapterPlan = null;
    TtsEngine.nextPlanInFlight = false;
    TtsEngine.nextPlanSpine = -1;
  }

  /** 这一块是否**已经可以播**（缓存文件 + 词表 sidecar 都在，与播放点的 `cached` 判据同源） */
  private static isChunkPlayable(chunk: QueueChunk): boolean {
    return chunk.cachePath.length > 0 && chunk.words.length > 0
      && TtsEngine.fileExists(chunk.cachePath);
  }

  /**
   * 影响 `buildQueue` 输出的配置指纹（跨章预取产物的"新鲜度"校验用）。
   * 只含**建队列阶段**真正读到的字段：`buildQueue` 里的朗读过滤（开关+规则）、
   * 以及 `classifyDialogueLabels` 依据的单/多角色方案。音色/语速等不在这里 ——
   * 那些在**合成时**才读，换了配置 `cachePathFor` 自然给出新键，产物会自动重建。
   */
  private static queueFilterRev(): string {
    const p: TtsPrefs | null = TtsEngine.prefs;
    if (p === null) {
      return '';
    }
    return (p.speakFilterEnabled ? '1' : '0') + '|' + p.speakFilterText + '|' + p.scheme;
  }

  /**
   * 发起"播放点合成"（不 await）。产物状态写进 `st`，供随后的缺口垫片与错误分流共用。
   * 为什么抽出来：`PLAY_POINT_FIRST` 需要把这一步**提到预取之前**，
   * 而错误仍要在原位置（try 块）按既有逻辑分流（短路/垫片/重试/toast）。
   */
  private static startPointSynth(chunk: QueueChunk, st: SynthPointState): void {
    // 写法说明：`ensureSynth` 是 async ⇒ lint 要求显式 `.catch`（`then` 的第二参数它不认）。
    // 这里把异常**转存**到 `st.err` 并让 Promise 正常 resolve ⇒ 后面的 `await st.p` 不会抛，
    // 错误统一由调用方在原 try 块里按既有分支分流（与改动前语义一致）。
    const base: Promise<void> = TtsEngine.ensureSynth(chunk, true).catch((e: Error): void => {
      st.err = e;
    });
    const p: Promise<void> = base.then((): void => {
      st.done = true;
    });
    st.p = p;
  }

  /**
   * 应用是否在后台/锁屏（`EntryAbility.onForeground/onBackground` 维护的 AppStorage 键，
   * 与阅读页 `appForeground` 同源）。**缺省按"前台"处理** —— 宁可少垫一次，
   * 也绝不在用户盯着屏幕时往真音频前面塞垫音。
   */
  private static appInBackground(): boolean {
    try {
      const fg: boolean | undefined = AppStorage.get<boolean>('appForeground');
      return fg === false;
    } catch (e) {
      return false;
    }
  }

  /**
   * 缺口垫片：播放点这一块还没就绪、且缺口已超过 `GAP_PAD_START_MS` ⇒ 用垫片顶住。
   *
   * 为什么要它（真机证据见文件头 `NEXT_CHAPTER_PREFETCH`）：换章缺口 7~14 秒，
   * 系统对 AUDIO_PLAYBACK 的判据是"有没有在放有效音频" —— 缺口一大就被挂起长时任务
   * （`SYSTEM_SUSPEND_AUDIO_PLAYBACK_MUTE/NOT_RUNNING`）并冻结进程，只能等回前台。
   * 垫片（`playSilenceChunk`，既有机制，非全零粉噪/环境音）能把这个判据顶住。
   *
   * ⚠️ **只在后台/锁屏时垫**：前台没有冻结风险，而垫音会盖在真音频前面（听感变差）。
   * 触发条件严格：只在真的"要等"且已在后台时垫；合成正常时零开销。
   */
  private static async padGapWhileSynth(gen: number, chunk: QueueChunk,
    st: SynthPointState): Promise<void> {
    if (!GAP_PAD || !TTS_SILENCE_KEEPALIVE) {
      return;
    }
    if (!TtsEngine.appInBackground()) {
      return;
    }
    if (st.p === null || TtsEngine.isChunkPlayable(chunk)) {
      return;
    }
    // 垫片首次构建约 2s ⇒ 先预热，让构建与等待并行（否则等于"等构建"）
    TtsEngine.prewarmPad();
    // 2026-12-05 起 t0 可变：队列里还有真音频时不消耗 GAP_PAD_MAX_MS 的预算
    let t0: number = Date.now();
    let padded: boolean = false;
    let lastQueued: number = -1;
    while (!st.done && TtsEngine.alive(gen) && !TtsEngine.isPaused()
      && TtsEngine.segTarget < 0) {
      const waited: number = Date.now() - t0;
      if (waited >= GAP_PAD_MAX_MS) {
        break; // 交给原有失败/探活逻辑（那里有完整文案与自愈）
      }
      if (waited < GAP_PAD_START_MS) {
        await TtsEngine.sleep(40);
        continue;
      }
      // ── 真实余量（2026-12-05）：sink 里还有足够的真音频 ⇒ 根本不是缺口，不垫 ──────
      // 旧实现只看「播放点在等」：熄屏后 sink 缓冲 7000ms，写入领先播放好几秒，
      // 真机实测决定垫片时队列里还排着约 4 秒真音频（`2026-11-25-tts-repeat` 08:53:08），
      // 结果白白插了 4 秒垫音。取不到播放位置（-1）时退回旧的按时间判定。
      const queued: number = TtsEngine.player !== null ? TtsEngine.player.queuedMs() : -1;
      if (PAD_BY_REAL_MARGIN && queued >= 0 && queued > PAD_SAFE_QUEUED_MS) {
        lastQueued = queued;
        t0 = Date.now() - GAP_PAD_START_MS; // 等队列消化期间不消耗垫片预算
        await TtsEngine.sleep(60);
        continue;
      }
      // ⚠️ 关键细节：**先确保垫片就绪，再决定要不要垫**。
      //    首次构建要 ~2 秒，这段时间真音频常常已经回来了；若无脑 `playSilenceChunk()`，
      //    会把一片 2 秒的垫音排在真音频前面（开播/换章时听起来像"先放噪音再说话"）。
      await TtsEngine.ensurePadSlices();
      if (st.done || !TtsEngine.alive(gen) || TtsEngine.isPaused()) {
        break;
      }
      if (!padded) {
        padded = true;
        hilog.warn(DOMAIN, TAG,
          'gap pad start: chunk not ready after %{public}d ms (spine=%{public}d, queued=%{public}d ms)',
          waited, TtsEngine.chapterIndex, queued >= 0 ? queued : lastQueued);
      }
      // 护栏：垫片路径属"救火"，任何异常都不许打断朗读协程（垫不上就交给原有失败逻辑）
      try {
        if (PAD_BY_REAL_MARGIN) {
          // 短切片：数据一到最多再垫 400ms（旧的固定 2 秒一片，到了也停不下来）
          await TtsEngine.playPadSlice(PAD_GAP_SLICE_MS);
        } else {
          await TtsEngine.playSilenceChunk();
        }
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'gap pad play err: %{public}s',
          e instanceof Error ? e.message : String(e));
        break;
      }
    }
    if (padded) {
      hilog.info(DOMAIN, TAG, 'gap pad end: ready=%{public}s waited=%{public}d ms',
        st.done ? 'true' : 'false', Date.now() - t0);
    }
  }

  /**
   * 跨章预取入口（幂等，同一章只发起一次）：在本章还剩 `NEXT_CHAPTER_PREFETCH_TAIL` 块时调用。
   * 只做"提前把下一章备好"这一件事：解析正文 → 建队列 → 缓存整份产物 → 预合成/预解码首块。
   * 失败一律只落日志（绝不影响当前这一章的正常播放）。
   */
  private static prepareNextChapter(gen: number, spine: number): void {
    if (!NEXT_CHAPTER_PREFETCH) {
      return;
    }
    const h: bookParser.BookParserHandler | null = TtsEngine.handler;
    if (h === null || TtsEngine.prefs === null) {
      return;
    }
    if (spine < 0 || spine >= TtsEngine.spineCount) {
      return;
    }
    if (TtsEngine.activeEngineId() === 'ai' && !NEXT_CHAPTER_PREFETCH_AI) {
      return;
    }
    const plan: NextChapterPlan | null = TtsEngine.nextChapterPlan;
    if (plan !== null && plan.spine === spine) {
      return; // 已备好
    }
    if (TtsEngine.nextPlanInFlight && TtsEngine.nextPlanSpine === spine) {
      return; // 同一章正在备
    }
    TtsEngine.nextPlanInFlight = true;
    TtsEngine.nextPlanSpine = spine;
    TtsEngine.doPrepareNextChapter(gen, spine, h).catch((e: Error): void => {
      hilog.warn(DOMAIN, TAG, 'next chapter prefetch err spine=%{public}d: %{public}s',
        spine, e.message);
    });
  }

  /** `prepareNextChapter` 的实际工作体（失败只落日志，不抛给 run 协程） */
  private static async doPrepareNextChapter(gen: number, spine: number,
    h: bookParser.BookParserHandler): Promise<void> {
    try {
      const content: string = await h.getSpineItemContent(spine);
      // 会话已变（停止/切章/换书）⇒ 产物作废，别浪费合成
      if (!TtsEngine.alive(gen) || TtsEngine.handler !== h) {
        return;
      }
      const nodes: string[] = buildChapterNodes(content).nodes;
      const chunks: QueueChunk[] = TtsEngine.buildQueue(nodes);
      if (!TtsEngine.alive(gen)) {
        return;
      }
      const made: NextChapterPlan = {
        spine: spine, nodes: nodes, chunks: chunks, queueRev: TtsEngine.queueFilterRev()
      };
      TtsEngine.nextChapterPlan = made;
      hilog.info(DOMAIN, TAG,
        'next chapter prefetched: spine=%{public}d nodes=%{public}d chunks=%{public}d',
        spine, nodes.length, chunks.length);
      // 首块是换章时"立刻要播"的那一块；按秒预取时多备几块，抵消章首短段落多的抖动
      //（旧实现固定 2 块：真机日志里 3 次垫片全部出现在换章后的第 3 块）
      const head: number = Math.min(chunks.length,
        PREFETCH_BY_SECONDS && TtsEngine.activeEngineId() !== 'ai' ? NEXT_CHAPTER_HEAD_CHUNKS : 2);
      for (let q = 0; q < head; q++) {
        TtsEngine.prefetch(chunks, q);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'next chapter prefetch fail spine=%{public}d: %{public}s',
        spine, e instanceof Error ? e.message : String(e));
    } finally {
      if (TtsEngine.nextPlanSpine === spine) {
        TtsEngine.nextPlanInFlight = false;
      }
    }
  }

  /**
   * 取用预解码产物（校验后返回；失效则返回 null 并顺手清空）。
   *
   * 失效条件（任一成立即作废）：
   *  · 产物为空 / PCM 为空；
   *  · `fromPath` 与当前 `chunk.cachePath` 不一致 —— 覆盖"换音色/换模型/换语速"
   *    导致缓存键变化的情形（这些都进 `aiConfigFingerprint`）。
   *
   * ⚠️ 取用后**不清空** `chunk.prepared`：该块可能被重播/回退再次播放
   *    （`playChunk` 可对同一块多次调用），保留可省一次重解码。
   *    真正需要作废时由 {@link TtsEngine.prepareChunk} 覆盖写入。
   */
  private static takePrepared(chunk: QueueChunk): PreparedChunk | null {
    if (!PREDECODE_AHEAD) {
      return null;
    }
    const p: PreparedChunk | null = chunk.prepared;
    if (p === null) {
      return null;
    }
    if (p.pcm.length === 0 || p.fromPath !== chunk.cachePath) {
      chunk.prepared = null;
      return null;
    }
    return p;
  }

  /**
   * 预解码一块（**在预取阶段调用**，把播放点的本地开销前移）。
   *
   * 做的事与 {@link TtsEngine.playChunk} 的"即时计算"分支**逐字相同**：
   *   读缓存 → 按 fmt 解码归一化 → computePausePoints → applyPauses → 两条时间轴。
   *
   * 与 `playChunk` 的差异（刻意为之）：
   *  · **只算不播**，产出挂到 `chunk.prepared`；
   *  · 任何异常都**吞掉并返回**（预解码是纯优化，失败不该影响主流程 ——
   *    播放点发现自己没产物时会自行算一遍，行为正确只是慢）；
   *  · **不写 chunk.words**（sidecar 由播放点的 `loadWordsSidecar` 负责，
   *    避免两处都写导致状态分裂）。
   *
   * 幂等：已存在有效产物则直接返回，不重复解码。
   */
  private static async prepareChunk(chunk: QueueChunk): Promise<void> {
    if (!PREDECODE_AHEAD) {
      return;
    }
    if (chunk.cachePath.length === 0) {
      return;
    }
    const exist: PreparedChunk | null = chunk.prepared;
    if (exist !== null && exist.fromPath === chunk.cachePath && exist.pcm.length > 0) {
      return;
    }
    // ── 并发去重 ──────────────────────────────────────────────────────────
    // `prepareChunk` 有 4 个调用点，同一块可能被**同时**发起多次
    // （预取 `.then` / 播放循环的 `void prepareChunk(nxt)` / 播放点的 `await`）。
    // 不去重会重复解码同一块（大块可达 13s 音频，纯浪费 CPU 与内存）。
    // 键用 `cachePath`：它已含"服务商/模型/音色/语速/情绪/角色"指纹
    // （见 `cachePathFor`）⇒ 配置一变键就变，不会误命中旧任务。
    const inflightKey: string = chunk.cachePath;
    const running: Promise<void> | undefined = TtsEngine.prepInFlight.get(inflightKey);
    if (running !== undefined) {
      // 已有同键任务在跑 ⇒ 等它，而不是再解一遍
      await running;
      return;
    }
    const task: Promise<void> = TtsEngine.doPrepareChunk(chunk);
    TtsEngine.prepInFlight.set(inflightKey, task);
    try {
      await task;
    } finally {
      TtsEngine.prepInFlight.delete(inflightKey);
    }
  }

  /**
   * 磁盘命中的历史缓存是否完整（2026-12-05，见 `CHUNK_INTEGRITY_CHECK`）。
   * 只查「不是本进程刚合成的」块：新合成由 `EdgeTtsClient.EDGE_COMPLETE_ONLY` 保证完整。
   * 残缺 ⇒ 删掉 mp3 + sidecar、作废本块的 `cachePath`，并置 `needsResynth` 让播放点原地重合成。
   *
   * @returns true = 这块音频可以继续用；false = 已判残缺并清场
   */
  private static chunkIntegrityOk(chunk: QueueChunk, decoded: PcmDecodeResult): boolean {
    if (!CHUNK_INTEGRITY_CHECK || chunk.fresh || chunk.cacheV >= 1
      || chunk.repairs >= CHUNK_REPAIR_MAX
      || chunk.words.length === 0 || decoded.sampleRate <= 0) {
      return true;
    }
    const channels: number = decoded.channels > 0 ? decoded.channels : 1;
    const rawPcmMs: number = decoded.pcm.byteLength / 2 / channels / decoded.sampleRate * 1000;
    if (!chunkLooksTruncated(chunk.text, chunk.words, rawPcmMs)) {
      return true;
    }
    hilog.warn(DOMAIN, TAG,
      'chunk-truncated(cache): raw=%{public}dms words=%{public}d text[0..24]=%{public}s -> drop cache, re-synth',
      Math.round(rawPcmMs), chunk.words.length, chunk.text.substring(0, 24));
    TtsEngine.dropCachedChunk(chunk);
    return false;
  }

  /** 删除一块残缺缓存并作废本块对它的引用（见 {@link TtsEngine.chunkIntegrityOk}） */
  private static dropCachedChunk(chunk: QueueChunk): void {
    chunk.repairs++;
    if (chunk.cachePath.length > 0) {
      try {
        fs.unlinkSync(chunk.cachePath);
      } catch (e) {
        // 文件已不存在：无妨
      }
      const side: string = chunk.cachePath + '.json';
      if (TtsEngine.fileExists(side)) {
        try {
          fs.unlinkSync(side);
        } catch (e) {
          // 同上
        }
      }
    }
    chunk.cachePath = '';
    chunk.prepared = null;
    chunk.words = [];
    chunk.fresh = false;
    chunk.cacheV = 0;
    chunk.needsResynth = true;
  }

  /** `prepareChunk` 的实际工作体（外层负责幂等、去重与异常兜底） */
  private static async doPrepareChunk(chunk: QueueChunk): Promise<void> {
    const prefs = TtsEngine.prefs;
    if (prefs === null) {
      return;
    }
    try {
      if (!TtsEngine.fileExists(chunk.cachePath)) {
        return;
      }
      // sidecar 里存着词表与 AI 音频规格，停顿拼接与时间轴都依赖它
      TtsEngine.loadWordsSidecar(chunk);
      const stat = fs.statSync(chunk.cachePath);
      const raw = new ArrayBuffer(stat.size);
      const f = fs.openSync(chunk.cachePath, fs.OpenMode.READ_ONLY);
      fs.readSync(f.fd, raw);
      fs.closeSync(f.fd);
      let decoded: PcmDecodeResult;
      if (chunk.fmt.length > 0) {
        decoded = await TtsEngine.decodeAiAudio(raw, chunk);
      } else if (chunk.cachePath.endsWith('.wav')) {
        decoded = { pcm: raw.slice(44), sampleRate: LOCAL_TTS_SAMPLE_RATE, channels: 1 };
      } else {
        decoded = await decodeMp3ToPcm(raw);
      }
      if (decoded.pcm.byteLength === 0) {
        return;
      }
      const pcm = new Int16Array(decoded.pcm);
      if (!TtsEngine.chunkIntegrityOk(chunk, decoded)) {
        return; // 磁盘命中的历史缓存被判残缺：文件已删，播放点会原地重合成
      }
      const points = computePausePoints(chunk.text, chunk.words);
      const spliced = applyPauses(pcm, decoded.sampleRate, points,
        prefs.pauseSentenceMs, prefs.pauseCommaMs, prefs.rate, prefs.volume);
        // ⚠️ 必须传**拼接后**总时长：无词级时间戳时（本地/AI）时间线靠它按字符占比
      //    估算每句起点。传 0 = 旧行为（全句零时刻 ⇒ 高亮/歌词总钉在末句）。
      //    依据与根因链见 `PauseSplicer.buildSentenceTimeline` 上方那段注释。
      const chunkMs: number = spliced.sampleRate > 0
        ? spliced.pcm.length / spliced.sampleRate * 1000 : 0;
      const timeline = buildSentenceTimeline(chunk.text, chunk.words, spliced.timeMap, chunkMs);
      const lyricMarks = LRC_CLAUSE_SPLIT
        ? buildLyricTimeline(chunk.text, chunk.words, spliced.timeMap, chunkMs)
        : timeline;
      const out: PreparedChunk = {
        pcm: spliced.pcm,
        sampleRate: spliced.sampleRate,
        timeMap: spliced.timeMap,
        timeline: timeline,
        lyricMarks: lyricMarks,
        fromPath: chunk.cachePath
      };
      chunk.prepared = out;
      hilog.info(DOMAIN, TAG, 'prep-done: samples=%{public}d ms=%{public}d',
        out.pcm.length, Math.round(out.pcm.length / out.sampleRate * 1000));
    } catch (e) {
      // 预解码失败 = 放弃优化，播放点会自行计算（正确性不受影响）
      hilog.warn(DOMAIN, TAG, 'prep-fail (fallback to inline): %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  // ---------- 解码 + 拼接 + 播放 ----------
  /**
   * 创建播放器与后台环境
   * @throws 播放器创建失败时抛出
   */
  private static async beginPlaybackEnv(): Promise<void> {
    if (TtsEngine.player === null) {
      const p = new PcmPlayer();
      p.onInterrupted = (): void => {
        // 系统打断（来电等）：引擎整体暂停，用户手动继续
        if (TtsEngine.isPlaying()) {
          TtsEngine.setState('paused');
          // 标记"这次暂停是系统造成的"（必须在 setState 之后）
          TtsEngine.interruptedBySystem = true;
          TtsEngine.cb?.onToast('播放被打断（来电或其他应用）');
        }
      };
      // 以下两个回调**只在** PcmPlayer 的 INTERRUPT_FULL_HANDLING 开启时才会被触发
      p.onStopped = (): void => {
        // 系统已强制停流（永久失焦）：按官方口径"切换至音频暂停状态"以保持状态一致
        if (TtsEngine.isPlaying()) {
          TtsEngine.setState('paused');
          TtsEngine.cb?.onToast('播放已停止（音频被其他应用占用）');
        }
      };
      p.onResumeHint = (): void => {
        // 仅当"本次暂停由系统打断造成"时才自动续播；用户主动暂停不自动恢复
        if (TtsEngine.isPaused() && TtsEngine.interruptedBySystem) {
          TtsEngine.resume();
        }
      };
      TtsEngine.player = p;
    }
    TtsEngine.startBackground();
    await TtsEngine.ensureSession();
  }

  /**
   * AI 产物解码 + 规格归一化（2026-10-09）。
   *
   * 为什么不能复用原来的两分支：
   *  · 原 `.wav` 分支**写死 44 字节头 + 16kHz**（老代码只服务本地引擎的产物）；
   *  · `decodeMp3ToPcm` 只认 MP3（`tts_decoder.cpp:230`），且**不回传折叠/重采样**；
   *  · `PcmPlayer` 渲染器固定单声道（`PcmPlayer.ets:317-328`）⇒ 立体声会 2 倍速。
   * ⇒ AI 产物一律经 `PcmShape` 折成"单声道 @24000"（与 Edge 同率，避免渲染器重建）。
   */
  /** 播放缓存块时的 AI 解码入口（参数取自 sidecar 恢复出来的 chunk 字段） */
  private static async decodeAiAudio(bytes: ArrayBuffer, chunk: QueueChunk): Promise<PcmDecodeResult> {
    return TtsEngine.decodeAiBytes(bytes, chunk.fmt, chunk.rate, chunk.ch);
  }

  /**
   * AI 音频字节 → 单声道 @24000 PCM（试听与朗读共用同一实现，避免两套行为分叉）。
   *
   * 为什么不能复用原来的两分支：
   *  · 原 `.wav` 分支**写死 44 字节头 + 16kHz**（老代码只服务本地引擎的产物）；
   *  · `decodeMp3ToPcm` 只认 MP3（`tts_decoder.cpp:230`），且**不回传折叠/重采样**；
   *  · `PcmPlayer` 渲染器固定单声道（`PcmPlayer.ets:317-328`）⇒ 立体声会 2 倍速。
   * ⇒ AI 产物一律经 `PcmShape` 折成"单声道 @24000"（与 Edge 同率，避免渲染器重建）。
   */
  private static async decodeAiBytes(bytes: ArrayBuffer, fmt: string, rate0: number,
    ch0: number): Promise<PcmDecodeResult> {
    let pcm: Int16Array;
    let rate: number = rate0 > 0 ? rate0 : AI_TARGET_SAMPLE_RATE;
    let ch: number = ch0 < 1 ? 1 : ch0;
    if (fmt === 'mp3') {
      const d = await decodeMp3ToPcm(bytes);
      pcm = new Int16Array(d.pcm);
      rate = d.sampleRate > 0 ? d.sampleRate : rate;
      ch = d.channels > 0 ? d.channels : ch;
    } else if (fmt === 'wav') {
      const w = parseWavPcm(bytes);
      if (w === null) {
        // 解析失败兜底：当裸 PCM 处理（宁可出声，也不要静音）
        hilog.warn(DOMAIN, TAG, 'ai wav parse failed -> treat as raw pcm %{public}dB', bytes.byteLength);
        pcm = TtsEngine.rawPcm16(bytes);
      } else {
        pcm = new Int16Array(w.pcm);
        rate = w.sampleRate > 0 ? w.sampleRate : rate;
        ch = w.channels > 0 ? w.channels : ch;
      }
    } else {
      pcm = TtsEngine.rawPcm16(bytes);
    }
    const shaped: Int16Array = await shapePcmToTarget(pcm, rate, ch, AI_TARGET_SAMPLE_RATE);
    hilog.info(DOMAIN, TAG,
      'ai pcm: fmt=%{public}s in=%{public}dHz/%{public}dch samples=%{public}d out=%{public}dHz',
      fmt, rate, ch, shaped.length, AI_TARGET_SAMPLE_RATE);
    const out: PcmDecodeResult = {
      // ⚠️ `Int16Array.buffer` 在 ArkTS 里是 ArrayBufferLike ⇒ 必须显式断言，
      //    否则对象字面量过不了 `arkts-no-untyped-obj-literals`（实测报在 `{` 上）。
      pcm: shaped.buffer as ArrayBuffer,
      sampleRate: AI_TARGET_SAMPLE_RATE,
      channels: 1
    };
    return out;
  }

  /** 裸 S16LE 字节 → Int16Array（奇数长度截断，避免 Int16Array 构造抛异常） */
  private static rawPcm16(bytes: ArrayBuffer): Int16Array {
    const n: number = bytes.byteLength >> 1;
    const out = new Int16Array(n);
    if (n > 0) {
      new Uint8Array(out.buffer).set(new Uint8Array(bytes, 0, n * 2));
    }
    return out;
  }

  /**
   * 解码缓存音频 → 计算停顿点 → 拼接 PCM → 流式播放（句级进度回传）。
   * @throws 解码/装载失败
   */
  private static async playChunk(chunk: QueueChunk, index: number, total: number): Promise<void> {
    const prefs = TtsEngine.prefs!;
    const player = TtsEngine.player;
    if (player === null) {
      return;
    }
    // 缓存命中的块：从 sidecar 恢复词表（停顿拼接与句级显示的原料）+ AI 音频规格
    TtsEngine.loadWordsSidecar(chunk);
    // ── 2026-10-12：预解码产物优先（治「块间咔哒声」）─────────────────────────
    // 预取阶段已把「读盘 → 解码 → 归一化 → 拼接 → 时间轴」全部做完 ⇒ 播放点 0 等待。
    // 未命中（首次播放点、或产物因换音色失效）⇒ 走下面的即时计算，行为与改动前逐字一致。
    const prep: PreparedChunk | null = TtsEngine.takePrepared(chunk);
    let spliced: SpliceResult;
    let timeline: SentenceMark[];
    let lyricMarks: SentenceMark[];
    if (prep !== null) {
      hilog.info(DOMAIN, TAG, 'prep-hit: idx=%{public}d samples=%{public}d',
        index, prep.pcm.length);
      spliced = { pcm: prep.pcm, sampleRate: prep.sampleRate, timeMap: prep.timeMap };
      timeline = prep.timeline;
      lyricMarks = prep.lyricMarks;
    } else {
      // 读缓存音频（三引擎：local=.wav 直读；edge=.mp3 解码；ai=按 sidecar 的 fmt 分派）
      const stat = fs.statSync(chunk.cachePath);
      const raw = new ArrayBuffer(stat.size);
      const f = fs.openSync(chunk.cachePath, fs.OpenMode.READ_ONLY);
      fs.readSync(f.fd, raw);
      fs.closeSync(f.fd);
      let decoded: PcmDecodeResult;
      if (chunk.fmt.length > 0) {
        // AI 产物：按 sidecar 记录的格式解码并归一化（方案 §5.4/§5.5）
        decoded = await TtsEngine.decodeAiAudio(raw, chunk);
      } else if (chunk.cachePath.endsWith('.wav')) {
        // 老路径（本地引擎）：44 字节标准 WAV 头 + 固定 16k/单声道 —— 行为逐字不变
        decoded = {
          pcm: raw.slice(44),
          sampleRate: LOCAL_TTS_SAMPLE_RATE,
          channels: 1
        };
      } else {
        decoded = await decodeMp3ToPcm(raw);
      }
      if (decoded.pcm.byteLength === 0) {
        return;
      }
      const pcm = new Int16Array(decoded.pcm);
      if (!TtsEngine.chunkIntegrityOk(chunk, decoded)) {
        // 即时解码路径上的残缺自检：抛内部消息，run() 收到后原地重合成（不弹「已跳过」）
        throw new Error(CHUNK_REPAIR_MSG);
      }
      // 停顿点 + 拼接（语速缩放 + 音量）
      const points = computePausePoints(chunk.text, chunk.words);
      spliced = applyPauses(pcm, decoded.sampleRate, points,
        prefs.pauseSentenceMs, prefs.pauseCommaMs, prefs.rate, prefs.volume);
      // 诊断：定位"停顿不生效"——若 words>0 而 points=0，必为词表与文本未对齐
      hilog.info(DOMAIN, TAG,
        'splice: words=%{public}d pts=%{public}d src=%{public}d out=%{public}d sent=%{public}d comm=%{public}d rate=%{public}s',
        chunk.words.length, points.length, pcm.length, spliced.pcm.length,
        prefs.pauseSentenceMs, prefs.pauseCommaMs, prefs.rate.toFixed(2));
      if (points.length === 0 && chunk.words.length > 0) {
        hilog.info(DOMAIN, TAG, 'splice-miss text[0..24]=%{public}s w0=%{public}s w1=%{public}s w2=%{public}s',
          chunk.text.substring(0, 24),
          chunk.words[0]?.text ?? '', chunk.words[1]?.text ?? '', chunk.words[2]?.text ?? '');
      }
      // ⚠️ 必须传**拼接后**总时长：无词级时间戳时（本地/AI）时间线靠它按字符占比
      //    估算每句起点。传 0 = 旧行为（全句零时刻 ⇒ 高亮/歌词总钉在末句）。
      //    依据与根因链见 `PauseSplicer.buildSentenceTimeline` 上方那段注释。
      const playChunkMs: number = spliced.sampleRate > 0
        ? spliced.pcm.length / spliced.sampleRate * 1000 : 0;
      timeline = buildSentenceTimeline(chunk.text, chunk.words, spliced.timeMap, playChunkMs);
      // 歌词行时间线：默认**小句**粒度（见 LRC_CLAUSE_SPLIT），只服务 LRC 行；
      // `timeline`（句级）仍然只服务播放进度/浮条，两者语义不许混用。
      lyricMarks = LRC_CLAUSE_SPLIT
        ? buildLyricTimeline(chunk.text, chunk.words, spliced.timeMap, playChunkMs)
        : timeline;
    }
    // ── 增量 LRC（播控中心歌词页，2026-09-24）────────────────────────────────
    // 时间轴在块解码时才产生 ⇒ 按块增量追加：首播块把整块逐行写成 `[mm:ss.xx]文本`
    // 行（时间 = 本章时间轴绝对值），随 setAVMetadata 推给系统。
    // 重播/回退的块不重复追加（lrcAppendedChunks 首播守卫）。
    const chunkStartMs = TtsEngine.chapterElapsedBase;
    TtsEngine.chapterTotalChunks = total;
    const isFirstPlay = index >= TtsEngine.lrcAppendedChunks;
    if (isFirstPlay) {
      // 歌词前置留白（见 LRC_LEAD_MS 的取值规则）：标签整体提前 ⇒ 该行在朗读开始前
      // 就显示出来。统一平移不改变标签的单调性与行间距。
      let firstTag: string = '';
      let lastTag: string = '';
      let pushed: number = 0;
      for (let m = 0; m < lyricMarks.length; m++) {
        if (lyricMarks[m].text.length === 0) {
          continue;
        }
        const tag = TtsEngine.formatLrcTime(TtsEngine.lrcTagMs(chunkStartMs + lyricMarks[m].startAdjMs));
        if (pushed === 0) {
          firstTag = tag;
        }
        lastTag = tag;
        pushed++;
        TtsEngine.chapterLrcLines.push(tag + lyricMarks[m].text);
      }
      TtsEngine.lrcAppendedChunks = index + 1;
      // 取证用（每块一行，与既有 `splice:` 同级噪声）：可直接核对提前量与切行粒度
      hilog.info(DOMAIN, TAG,
        'lrc: lead=%{public}d clause=%{public}s sents=%{public}d lines=%{public}d first=%{public}s last=%{public}s',
        LRC_LEAD_MS, LRC_CLAUSE_SPLIT ? 'true' : 'false', timeline.length, pushed, firstTag, lastTag);
      TtsEngine.pushSessionLyric();
    }
    // 播放：句级文本 + 句内字符进度回传
    TtsEngine.playingMidFile = true;
    let lastMark = -1;
    let lastCharInSentence = -1;
    // 横向单行歌词的已推句下标（-1 = 本块还没推过）；只影响 singleLyricText
    let lastSingleLine = -1;
    await player.play(spliced.pcm, spliced.sampleRate, (ms: number): void => {
      for (let m = timeline.length - 1; m >= 0; m--) {
        if (ms >= timeline[m].startAdjMs) {
          if (m !== lastMark) {
            lastMark = m;
            lastCharInSentence = -1;
            // 句级位置：块内偏移 + 本句在块内的字符起点 → ReaderKit 的 (节点, 字符)
            TtsEngine.markPlaying(TtsEngine.chapterIndex, chunk.nodeIndex,
              chunk.charStart + timeline[m].charStart);
            TtsEngine.cb?.onSegment(index, total, timeline[m].text);
            // 歌词滚动锚点：播控中心按 position 与 LRC 时间标签对齐 ⇒ **换行时**推送
            // （2026-09-24 由秒级节流改为换行推送：秒级推送在服务侧大面积
            //   `syncExecutor timeout`，降频后既保滚动跟手又避开超时）
            TtsEngine.pushSessionPosition(chunkStartMs + timeline[m].startAdjMs);
          }
          // 句内字符进度（用 Edge 词级时间戳反算，浮条据此实时前滚）
          const len = timeline[m].text.length;
          if (len > 0) {
            const origMs = lookupOrigMs(spliced.timeMap, ms);
            const offInChunk = TtsEngine.charOffsetAtMs(chunk, origMs);
            let rel = offInChunk - timeline[m].charStart;
            if (rel < 0) {
              rel = 0;
            }
            if (rel > len) {
              rel = len;
            }
            if (rel !== lastCharInSentence) {
              lastCharInSentence = rel;
              TtsEngine.cb?.onProgress(rel, len);
            }
          }
          break;
        }
      }
      // 横向单行歌词（副标题区域）：**独立提前量**，与上面的 LRC 标签互不影响。
      // 只推 singleLyricText（无时间戳）⇒ 系统没有行内进度可算，不会随时间轴叠加。
      if (SINGLE_LINE_LYRIC) {
        for (let q = timeline.length - 1; q >= 0; q--) {
          if (ms + SINGLE_LINE_LEAD_MS >= timeline[q].startAdjMs) {
            if (q !== lastSingleLine) {
              lastSingleLine = q;
              TtsEngine.pushSessionSingleLine(timeline[q].text);
            }
            break;
          }
        }
      }
    });
    TtsEngine.playingMidFile = false;
    // 睡眠定时的播放时长累计（停顿已在 PCM 内）。
    // ⚠️ pcm 是 Int16Array（16k 单声道，见 :1780 与 LocalTtsClient 注释）：时长 ms =
    // 样本数 / 采样率 × 1000。旧写法多乘 2（把样本当字节）⇒ 播放时长**翻倍累计**，
    // 30 分钟档约 15 分钟即停、倒计时 2 倍速跑（2026-10-07 定时有效性排查定位）。
    TtsEngine.playedMs += spliced.pcm.length / spliced.sampleRate * 1000;
    // 本章时间轴：仅**首播**块累计（重播/回退不重复计），下一块首句的 LRC 绝对时间由此而来
    if (isFirstPlay) {
      const durMs = spliced.pcm.length / spliced.sampleRate * 1000;
      TtsEngine.chapterElapsedBase += durMs;
      TtsEngine.chapterPlayedCount += 1;
      // 章时长估算（单调不减）：平均块时长 × 块总数，随播放逐步逼近真实值
      if (TtsEngine.chapterTotalChunks > 0 && TtsEngine.chapterPlayedCount > 0) {
        const est = TtsEngine.chapterElapsedBase / TtsEngine.chapterPlayedCount * TtsEngine.chapterTotalChunks;
        TtsEngine.chapterDurationEst = Math.max(TtsEngine.chapterDurationEst, est);
      }
    }
  }

  /**
   * 仅 TTS_SILENCE_KEEPALIVE：播放一块垫片切片（真实播完才返回，节奏由排水逻辑保证）。
   * 【切片是恢复延迟的关键】垫片循环每播完一块才检查一次探活结果 ⇒ 块越长，
   * 网络恢复后的交接延迟越长（实测 60s 整段：探活成功后音乐继续响满剩余 ~28s，
   * 用户被迫手动干预；粉噪 2s 块则 ≤2s 交接）。故按 SILENCE_CHUNK_SEC(2s) 切片
   * 逐片播放：音乐连续循环不变，恢复信号检查频率与粉噪版同级。
   * 内容优先级（buildPadPcm）：pad.mp3 片段 → TTS_PAD_AUDIBLE 粉噪 → 纯静音。
   * 非全零 ⇒ `ProcessVolumeData` 静音分类保持 not slient ⇒ ~60s 校验认账（真机已验证）。
   * playingMidFile 置位 ⇒ 用户按暂停时 player.pause() 生效，垫片排水循环节流等待。
   */
  private static async playSilenceChunk(): Promise<void> {
    const player = TtsEngine.player;
    if (player === null) {
      return;
    }
    // F2：走单飞构建（并发调用共用同一份 Promise），构建完成即落 `padSlices` 缓存
    const slices = await TtsEngine.ensurePadSlices();
    if (slices.length === 0) {
      return; // 理论不可达（buildPadSlices 至少兜底一片）
    }
    const slice = slices[TtsEngine.padSliceIdx];
    TtsEngine.padSliceIdx = (TtsEngine.padSliceIdx + 1) % slices.length;
    TtsEngine.playingMidFile = true;
    try {
      await player.play(slice, SILENCE_SAMPLE_RATE, (_ms: number): void => {
      });
    } catch (e) {
      // 渲染器异常不外抛（否则会打断整个 run 协程）：垫不上就由外层下一轮再试
      hilog.warn(DOMAIN, TAG, 'silence play err: %{public}s',
        e instanceof Error ? e.message : String(e));
    } finally {
      TtsEngine.playingMidFile = false;
    }
  }

  /**
   * 缺口垫片的短切片播放（2026-12-05，见 `PAD_GAP_SLICE_MS`）：从垫片素材里顺序取
   * `sliceMs` 的音频播出，`padPos` 循环推进 ⇒ 连续垫时音乐仍是连续的。
   * 与 `playSilenceChunk`（断网保活用的固定 2 秒片）分开：那个场景本来就要垫很久。
   * 每片首尾加极短淡入淡出（同 `applyEdgeFade`）：数据到达、垫音停下时不「哒」一声。
   */
  private static async playPadSlice(sliceMs: number): Promise<void> {
    const player = TtsEngine.player;
    if (player === null) {
      return;
    }
    const slices = await TtsEngine.ensurePadSlices();
    if (slices.length === 0) {
      return;
    }
    const sliceN: number = slices[0].length;
    if (sliceN <= 0) {
      return;
    }
    let remain: number = Math.round(SILENCE_SAMPLE_RATE * sliceMs / 1000);
    TtsEngine.playingMidFile = true;
    try {
      while (remain > 0 && TtsEngine.player !== null) {
        const idx: number = Math.floor(TtsEngine.padPos / sliceN) % slices.length;
        const off: number = TtsEngine.padPos % sliceN;
        const full: Int16Array = slices[idx];
        const n: number = Math.min(remain, full.length - off);
        if (n <= 0) {
          // 最后一片比 sliceN 短、游标落在了它的尾巴之外：回到开头
          TtsEngine.padPos = 0;
          continue;
        }
        const part: Int16Array = full.slice(off, off + n);
        applyEdgeFade(part, SILENCE_SAMPLE_RATE);
        await player.play(part, SILENCE_SAMPLE_RATE, (_ms: number): void => {
        });
        TtsEngine.padPos = (TtsEngine.padPos + n) % (sliceN * slices.length);
        remain -= n;
      }
    } catch (e) {
      // 渲染器异常不外抛（否则会打断整个 run 协程）：垫不上就交给原有失败逻辑
      hilog.warn(DOMAIN, TAG, 'pad slice play err: %{public}s',
        e instanceof Error ? e.message : String(e));
    } finally {
      TtsEngine.playingMidFile = false;
    }
  }

  /**
   * ── F2：垫片切片「单飞 + 预热」入口 ─────────────────────────────────────────
   *  · 已缓存 ⇒ 直接返回（零成本）；
   *  · 有构建在飞 ⇒ 复用同一 Promise（不重复解码 1.4MB mp3、不重复占 5.76MB）；
   *  · 否则启动构建。`PAD_PREWARM` 开启时由预取失败路径提前调用（见 `prewarmPad`）。
   *
   * 失败降级：构建抛异常时清空句柄并返回空数组 ⇒ 调用方本轮跳过，下一轮重试，
   * 绝不会打断 run 协程（垫片路径的硬约束）。
   */
  private static async ensurePadSlices(): Promise<Int16Array[]> {
    const cached = TtsEngine.padSlices;
    if (cached !== null) {
      return cached;
    }
    const pending = TtsEngine.padBuildPromise !== null
      ? TtsEngine.padBuildPromise
      : TtsEngine.buildPadSlices();
    TtsEngine.padBuildPromise = pending;
    let built: Int16Array[];
    try {
      built = await pending;
    } catch (e) {
      TtsEngine.padBuildPromise = null; // 允许下一轮重试
      hilog.warn(DOMAIN, TAG, 'pad build failed: %{public}s',
        e instanceof Error ? e.message : String(e));
      return [];
    }
    // 成功：落地缓存并释放句柄（此后所有调用走上面的 cache 快路径）
    TtsEngine.padSlices = built;
    TtsEngine.padSliceIdx = 0;
    TtsEngine.padBuildPromise = null;
    return built;
  }

  /**
   * ── F2：垫片预热（fire-and-forget，不阻塞调用方、不改变任何播放状态）──────────
   * 网络失败的第一时间调用（预取 catch / 兜底探活失败），把垫片 PCM 提前建好。
   * 真机依据见 `PAD_PREWARM` 注释：首次预取失败到进入垫片之间有 22 秒可用窗口。
   */
  private static prewarmPad(): void {
    if (!TTS_SILENCE_KEEPALIVE || !TtsEngine.PAD_PREWARM) {
      return;
    }
    if (TtsEngine.padSlices !== null || TtsEngine.padBuildPromise !== null) {
      return; // 已有缓存或在飞：不重复
    }
    hilog.info(DOMAIN, TAG, 'pad prewarm: start');
    TtsEngine.padBuildPromise = TtsEngine.buildPadSlices();
    // 预热是旁路：成功留给 ensurePadSlices 消费；失败只落日志（下一轮再试）
    TtsEngine.padBuildPromise.catch((e: Error): void => {
      TtsEngine.padBuildPromise = null;
      hilog.warn(DOMAIN, TAG, 'pad prewarm failed: %{public}s', e.message);
    });
  }

  /**
   * 构建垫片 PCM 并按 SILENCE_CHUNK_SEC(2s) 切片（一次性，缓存进 padSlices）。
   * 切片理由见 playSilenceChunk 注释：恢复信号检查频率 = 切片时长。
   * 优先级：rawfile/pad.mp3（用户自定义环境音）→ TTS_PAD_AUDIBLE 粉噪 → 纯静音。
   * 片段缺失/解码失败自动回退，不抛异常（垫片路径绝不能打断 run 协程）。
   */
  private static async buildPadSlices(): Promise<Int16Array[]> {
    const t0: number = Date.now();
    const pcm = await TtsEngine.buildPadPcm();
    const sliceN: number = SILENCE_SAMPLE_RATE * SILENCE_CHUNK_SEC;
    const slices: Int16Array[] = [];
    for (let off = 0; off < pcm.length; off += sliceN) {
      const end: number = Math.min(off + sliceN, pcm.length);
      if (end > off) {
        slices.push(pcm.slice(off, end)); // slice() 产生独立 buffer，PcmPlayer 按 buffer 起点写
      }
    }
    if (slices.length === 0) {
      slices.push(new Int16Array(sliceN)); // 兜底：全零 2s（理论不可达）
    }
    hilog.info(DOMAIN, TAG,
      'pad build done: slices=%{public}d sliceSec=%{public}d totalMs=%{public}d wallMs=%{public}d',
      slices.length, SILENCE_CHUNK_SEC, Math.round(pcm.length * 1000 / SILENCE_SAMPLE_RATE),
      Date.now() - t0);
    return slices;
  }

  /**
   * 构建垫片 PCM（被 buildPadSlices 消费）。
   * 优先级：rawfile/pad.mp3（用户自定义环境音）→ TTS_PAD_AUDIBLE 粉噪 → 纯静音。
   * 片段缺失/解码失败自动回退，不抛异常（垫片路径绝不能打断 run 协程）。
   */
  private static async buildPadPcm(): Promise<Int16Array> {
    const clip = await TtsEngine.loadPadClipPcm();
    if (clip !== null) {
      return clip;
    }
    const n: number = SILENCE_SAMPLE_RATE * SILENCE_CHUNK_SEC;
    const pcm = new Int16Array(n);
    if (TTS_PAD_AUDIBLE) {
      // 白噪过单极低通 ⇒ 低频占优的柔和粉噪（听感近似远处风雨声，非刺耳嘶声）。
      const amp: number = Math.round(32767 * PAD_NOISE_LEVEL);
      let lp: number = 0;
      for (let i = 0; i < n; i++) {
        lp = lp + 0.08 * (Math.random() * 2 - 1 - lp);
        const v: number = Math.round(lp * amp);
        pcm[i] = v < -32768 ? -32768 : (v > 32767 ? 32767 : v);
      }
      hilog.info(DOMAIN, TAG, 'pad pcm: audible noise level=%{public}s amp=%{public}d',
        PAD_NOISE_LEVEL.toFixed(2), amp);
    }
    // TTS_PAD_AUDIBLE=false 时 new Int16Array(n) 按规范零填充，即纯静音
    return pcm;
  }

  /**
   * 加载 rawfile/pad.mp3 → 24k 单声道 Int16 PCM；任何失败返回 null（回退粉噪）。
   * 处理链：立体声折叠 → 线性重采样 24k → 软上限 PAD_CLIP_MAX_SEC 截断 → 峰值归一 →
   * 循环接缝 8ms 淡入淡出 → 近零段扫描（不垫噪声底——用户保证片段无静音；
   * 扫描只为把选材坑暴露在日志里，>200ms 告警）。
   *
   * ── F1（2026-09-29）：每一趟循环都按 PAD_BUILD_YIELD_SAMPLES 切片并让出主线程 ──
   * 真机物证：旧实现（单趟同步大循环）把主线程堵死 11.88 秒，触发 `THREAD_BLOCK_3S`
   * 冻结告警，同时渲染器 13.5 秒收不到数据（详见 PAD_BUILD_YIELD_SAMPLES 注释）。
   * 本实现**只改调度不改数值**：同样的输入产生逐位相同的输出。
   */
  private static async loadPadClipPcm(): Promise<Int16Array | null> {
    if (TtsEngine.context === null) {
      return null;
    }
    let mp3: ArrayBuffer;
    try {
      const u8 = await TtsEngine.context.resourceManager.getRawFileContent(PAD_CLIP_RAWFILE);
      mp3 = u8.buffer.slice(u8.byteOffset, u8.byteOffset + u8.byteLength);
    } catch (e) {
      return null; // 文件不存在 ⇒ 常态路径，静默回退
    }
    try {
      const t0: number = Date.now();
      const decoded = await decodeMp3ToPcm(mp3);
      const yieldStart: number = Date.now();
      let src = new Int16Array(decoded.pcm);
      // 立体声（交错）折叠单声道
      if (decoded.channels >= 2) {
        const monoLen: number = Math.floor(src.length / 2);
        const mono = new Int16Array(monoLen);
        for (let off = 0; off < monoLen; off += PAD_BUILD_YIELD_SAMPLES) {
          const end: number = Math.min(off + PAD_BUILD_YIELD_SAMPLES, monoLen);
          for (let i = off; i < end; i++) {
            mono[i] = Math.round((src[i * 2] + src[i * 2 + 1]) / 2);
          }
          await padYield(); // F1：让出主线程
        }
        src = mono;
      }
      // 线性重采样到 24k（与 TTS 输出一致，避免垫片⇄语音切换时渲染器重建）
      let s: Int16Array = src;
      if (decoded.sampleRate !== SILENCE_SAMPLE_RATE && decoded.sampleRate > 0) {
        const outN: number = Math.round(src.length * SILENCE_SAMPLE_RATE / decoded.sampleRate);
        const rs = new Int16Array(outN);
        const step: number = decoded.sampleRate / SILENCE_SAMPLE_RATE;
        const lastIdx: number = src.length - 1;
        for (let off = 0; off < outN; off += PAD_BUILD_YIELD_SAMPLES) {
          const end: number = Math.min(off + PAD_BUILD_YIELD_SAMPLES, outN);
          for (let i = off; i < end; i++) {
            const pos: number = i * step;
            const i0: number = Math.floor(pos);
            const frac: number = pos - i0;
            const a: number = i0 <= lastIdx ? src[i0] : src[lastIdx];
            const b: number = i0 + 1 <= lastIdx ? src[i0 + 1] : a;
            rs[i] = Math.round(a + (b - a) * frac);
          }
          await padYield(); // F1：让出主线程
        }
        s = rs;
      }
      // F5：软上限 120s（原 60s 会把 60081.6ms 的素材静默砍掉尾部 81.6ms，真机日志实证）
      const maxN: number = SILENCE_SAMPLE_RATE * PAD_CLIP_MAX_SEC;
      if (s.length > maxN) {
        hilog.warn(DOMAIN, TAG, 'pad clip too long %{public}dms -> truncate %{public}ds',
          s.length * 1000 / SILENCE_SAMPLE_RATE, PAD_CLIP_MAX_SEC);
        s = s.slice(0, maxN);
      }
      if (s.length === 0) {
        return null;
      }
      // 峰值归一（任意来源 mp3 拉到同一响度）
      let peak: number = 0;
      const total: number = s.length;
      for (let off = 0; off < total; off += PAD_BUILD_YIELD_SAMPLES) {
        const end: number = Math.min(off + PAD_BUILD_YIELD_SAMPLES, total);
        for (let i = off; i < end; i++) {
          const a: number = s[i] < 0 ? -s[i] : s[i];
          if (a > peak) {
            peak = a;
          }
        }
        await padYield(); // F1：让出主线程
      }
      if (peak === 0) {
        return null; // 全零文件
      }
      const gain: number = 32767 * PAD_CLIP_PEAK / peak;
      const out = new Int16Array(total);
      const fadeN: number = Math.round(SILENCE_SAMPLE_RATE * 0.008);
      for (let off = 0; off < total; off += PAD_BUILD_YIELD_SAMPLES) {
        const end: number = Math.min(off + PAD_BUILD_YIELD_SAMPLES, total);
        for (let i = off; i < end; i++) {
          let v: number = Math.round(s[i] * gain);
          v = v < -32768 ? -32768 : (v > 32767 ? 32767 : v);
          // 循环接缝 8ms 淡入淡出（去咔哒；真机验证 206s/百次接缝零 slient 回翻）
          if (i < fadeN) {
            v = Math.round(v * i / fadeN);
          } else if (i >= total - fadeN) {
            v = Math.round(v * (total - 1 - i) / fadeN);
          }
          out[i] = v;
        }
        await padYield(); // F1：让出主线程
      }
      // 近零段扫描：最长连续 |v| ≤ 0.1% FS 的区间（不干预，仅日志哨兵）
      const nearZero: number = Math.round(32767 * 0.001);
      let run: number = 0;
      let maxRun: number = 0;
      for (let off = 0; off < total; off += PAD_BUILD_YIELD_SAMPLES) {
        const end: number = Math.min(off + PAD_BUILD_YIELD_SAMPLES, total);
        for (let i = off; i < end; i++) {
          const a: number = out[i] < 0 ? -out[i] : out[i];
          if (a <= nearZero) {
            run++;
            if (run > maxRun) {
              maxRun = run;
            }
          } else {
            run = 0;
          }
        }
        await padYield(); // F1：让出主线程（run/maxRun 为跨片连续状态，不受切分影响）
      }
      const maxRunMs: number = Math.round(maxRun * 1000 / SILENCE_SAMPLE_RATE);
      if (maxRunMs > PAD_CLIP_SILENT_WARN_MS) {
        hilog.warn(DOMAIN, TAG, 'pad clip near-zero run %{public}dms > %{public}dms — 可能让音频服务判 slient（→挂起风险），建议换无静音片段',
          maxRunMs, PAD_CLIP_SILENT_WARN_MS);
      }
      hilog.info(DOMAIN, TAG,
        'pad pcm: clip %{public}s inRate=%{public}d ch=%{public}d durMs=%{public}d peak→%{public}s nearZeroRun=%{public}dms decodeMs=%{public}d yieldMs=%{public}d',
        PAD_CLIP_RAWFILE, decoded.sampleRate, decoded.channels,
        Math.round(total * 1000 / SILENCE_SAMPLE_RATE),
        PAD_CLIP_PEAK.toFixed(2), maxRunMs,
        yieldStart - t0, Date.now() - yieldStart);
      return out;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'pad clip decode err -> noise fallback: %{public}s',
        e instanceof Error ? e.message : String(e));
      return null;
    }
  }

  private static abortPlay(): void {
    // AI 在飞合成作废（2026-10-09）：避免"停止后 HTTP 还在跑、返回的音频仍被写成缓存"
    TtsEngine.cancelAllAiSynth();
    // PcmPlayer 内部 abortFlag 使写循环退出并清空队列；下一次 play() 自动复位
    if (TtsEngine.player !== null) {
      TtsEngine.player.stop();
    }
  }

  /**
   * 内部"停旧会话"时抑制 `onState('stopped')` 往外播报。
   * 见 `start()` 里那段的注释 —— 不抑制会把 `ListenSession` 的会话身份清掉。
   */
  private static suppressStopCb: boolean = false;

  private static stopInternal(reason: string): void {
    TtsEngine.sessionGen++;
    TtsEngine.state = 'stopped';
    // 会话结束：排队中的预取一并作废（2026-12-05；在飞的任务靠重试上限与超时自行结束）
    TtsEngine.resetSynthWaiters();
    // 会话结束：跨章预取产物作废（在飞的靠 `alive(gen)` 自行退出）
    TtsEngine.clearNextChapterPlan();
    // AI 在飞合成作废（2026-10-09，见 aiCancels 注释）
    TtsEngine.cancelAllAiSynth();
    // AI 熔断标记随会话结束清空（2026-10-10）：下次开播重新给一次机会
    TtsEngine.aiFatalMsg = '';
    // ★ 2026-10-08：停止 ⇒ "暂停释放"整条状态作废（定时器 + 已释放标记）。
    //   放这里而不是 `stop()`：`start()` 里"重新开播前先停旧的"也走 `stopInternal`，
    //   那条路径同样应该把暂停态清干净。
    TtsEngine.clearPauseBgRelease();
    TtsEngine.pauseBgReleased = false;
    TtsEngine.interruptedBySystem = false;
    TtsEngine.pausedByNetwork = false;
    TtsEngine.playingMidFile = false;
    TtsEngine.abortPlay();
    if (TtsEngine.player !== null) {
      TtsEngine.player.stop();
    }
    // ⚠️ 抑制标记只在"重新开播前先停旧的"那条内部路径上为 true，
    //   普通停播（用户点 X / 播完 / 睡眠定时）照常播报，dock 该收回还是会收。
    if (!TtsEngine.suppressStopCb) {
      TtsEngine.cb?.onState('stopped');
    }
    if (reason.length > 0) {
      TtsEngine.cb?.onToast(reason);
    }
  }

  /**
   * 原始时刻 → 该块文本内的字符偏移（句内字符进度用）。
   * 依据 Edge 的词级时间戳：落在某个词里就按时间比例插值。
   */
  private static charOffsetAtMs(chunk: QueueChunk, origMs: number): number {
    let cursor = 0;
    for (let i = 0; i < chunk.words.length; i++) {
      const w = chunk.words[i];
      if (w.text.length === 0) {
        continue;
      }
      const at = chunk.text.indexOf(w.text, cursor);
      if (at < 0) {
        continue;
      }
      cursor = at + w.text.length;
      if (origMs < w.startMs) {
        return at;
      }
      if (origMs <= w.endMs) {
        const frac = w.endMs > w.startMs ? (origMs - w.startMs) / (w.endMs - w.startMs) : 1;
        return at + Math.round(frac * w.text.length);
      }
    }
    return chunk.text.length;
  }

  private static notifyChapter(spineIndex: number): void {
    // 换章 ⇒ 增量 LRC 状态整体重置（assetId 按章区分，歌词页整体重载）
    TtsEngine.curSpineIndex = spineIndex;
    TtsEngine.chapterLrcLines = [];
    TtsEngine.lrcAppendedChunks = 0;
    TtsEngine.chapterLrcLastTagMs = -1;
    TtsEngine.chapterElapsedBase = 0;
    TtsEngine.chapterPlayedCount = 0;
    TtsEngine.chapterTotalChunks = 0;
    TtsEngine.chapterDurationEst = 0;
    let title = '';
    if (TtsEngine.handler !== null) {
      try {
        const catalog = TtsEngine.handler.getCatalogList();
        // 目录与书脊多对一，取资源文件匹配的目录名（找不到就留空）
        const spines = TtsEngine.handler.getSpineList();
        const href = spineIndex < spines.length ? spines[spineIndex].href : '';
        for (let i = 0; i < catalog.length; i++) {
          if (href.length > 0 && catalog[i].resourceFile === href) {
            title = catalog[i].catalogName;
            break;
          }
        }
      } catch (e) {
        // 忽略
      }
    }
    TtsEngine.cb?.onChapter(spineIndex, title);
    TtsEngine.updateSessionMeta(title);
  }

  private static setState(s: TtsState): void {
    // ★ 2026-12-01 听书落盘：**离开播放态**时补最后一笔。
    //   为什么必须补：`markPlaying()` 只在"段推进"时落盘，而用户可能
    //   「播到某句中途 → 暂停 → 杀后台」—— 那一句的起点虽然已是最近一次落盘值，
    //   但如果暂停发生在**刚开播还没推进过任何段**（例如刚起播 1 秒就暂停），
    //   `markPlaying` 可能还没跑过；这里用当前字段补一次，保证"听过的位置"不丢。
    //   放在赋值 `state` 之前：`persistListenProgress()` 不依赖 state，但语义上
    //   "停止前的位置"应该还是停止那一刻的位置。
    if (s === 'paused' || s === 'stopped') {
      TtsEngine.persistListenProgress(true);
    }
    TtsEngine.state = s;
    // 任何进入暂停的路径都采集阅读器位置快照（resume 判断是否换页重锚的依据）
    if (s === 'paused' && TtsEngine.readerPosProvider !== null) {
      TtsEngine.pausePagePos = TtsEngine.readerPosProvider();
    }
    TtsEngine.cb?.onState(s);
    TtsEngine.updateSessionState();
    // ★ 2026-12-05（书架听书配套）：听书计时跟随播放态（无阅读页 + playing 才计）
    TtsEngine.syncListenClock();
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  // ---------- 长时任务（后台朗读） ----------
  /**
   * 仅 TTS_NET_RESILIENCE：注册长时任务挂起/激活监听（全局事件，只注册一次）。
   * 官方口径（continuous-task 文档原文）：AUDIO_PLAYBACK 长时任务退后台且无有效音频
   * 播放时，应用可能被系统冻结；`SYSTEM_SUSPEND_AUDIO_PLAYBACK_NOT_RUNNING=6` 即本场景
   * （SDK `@ohos.resourceschedule.backgroundTaskManager.d.ts:1731-1738`，@since 20）。
   * 激活事件（回前台重新激活）时把探活时间戳清零，缩短网络暂停后的自动恢复时延。
   */
  private static registerBgTaskListeners(): void {
    if (!TTS_NET_RESILIENCE || TtsEngine.bgListenersRegistered) {
      return;
    }
    TtsEngine.bgListenersRegistered = true;
    try {
      backgroundTaskManager.on('continuousTaskSuspend',
        (info: backgroundTaskManager.ContinuousTaskSuspendInfo): void => {
          // ⚠️ 2026-11-24 真机实测：平台侧日志明确写着 `suspendReason: 16` / `6`，
          //    而 JS 这边 `info.suspendReason` 拿到的是 **-1**（未映射值）。
          //    ⇒ 只信这一行会误判成"系统内部码"（本次排查就被它带偏过一次）。
          //    这里把整个对象打出来，配合平台侧 `CONTINUOUS_TASK` 日志一起看。
          hilog.warn(DOMAIN, TAG, 'continuous task suspended id=%{public}d reason=%{public}d state=%{public}s',
            info.continuousTaskId, info.suspendReason, info.suspendState ? 'true' : 'false');
          try {
            hilog.warn(DOMAIN, TAG, 'continuous task suspend raw=%{public}s', JSON.stringify(info));
          } catch (e) {
            // 序列化失败不影响主流程
          }
        });
      backgroundTaskManager.on('continuousTaskActive',
        (info: backgroundTaskManager.ContinuousTaskActiveInfo): void => {
          hilog.info(DOMAIN, TAG, 'continuous task active id=%{public}d', info.id);
          if (TtsEngine.pausedByNetwork) {
            TtsEngine.netProbeDueAt = 0; // 唤醒后立即探活
          }
        });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'bg listeners err %{public}s',
        e instanceof Error ? e.message : String(e));
    }
  }

  // ---------- 暂停释放长时任务（2026-10-08，方案 b；见 `PAUSE_BG_RELEASE_MS` 头注释）----------

  /**
   * 武装"暂停满 N 分钟就释放长时任务"的定时器（幂等：先清后装）。
   * 只在 `pause()`（**用户主动暂停**）里调用；`PAUSE_BG_RELEASE_MS <= 0` ⇒ 直接返回（等于关闭）。
   */
  private static armPauseBgRelease(): void {
    TtsEngine.clearPauseBgRelease();
    if (PAUSE_BG_RELEASE_MS <= 0) {
      return;
    }
    TtsEngine.pauseBgTimer = setTimeout((): void => {
      TtsEngine.pauseBgTimer = -1;
      // 双保险：到点时必须**仍在暂停**，且**不是**"断网暂停"——
      // 断网暂停期间应用还在写垫片音频（`TTS_SILENCE_KEEPALIVE`），释放任务会让垫片失去保活意义。
      if (!TtsEngine.isPaused() || TtsEngine.pausedByNetwork) {
        return;
      }
      TtsEngine.pauseBgReleased = true;
      hilog.info(DOMAIN, TAG, 'pause bg release: paused >= %{public}d ms -> stopBackground',
        PAUSE_BG_RELEASE_MS);
      // 走统一的撤销入口：① 保证"撤销一定生效"、③ 记录 `bgLastStopAt`（供下次申请算间隔）
      TtsEngine.stopBackground();
    }, PAUSE_BG_RELEASE_MS);
  }

  /** 解除武装（幂等）。由 `resume()` / `stopInternal()` 调用。 */
  private static clearPauseBgRelease(): void {
    if (TtsEngine.pauseBgTimer !== -1) {
      clearTimeout(TtsEngine.pauseBgTimer);
      TtsEngine.pauseBgTimer = -1;
    }
  }

  private static startBackground(): void {
    if (TtsEngine.bgRunning || TtsEngine.context === null) {
      return;
    }
    if (BG_TASK_SAFE_LIFECYCLE && TtsEngine.bgStarting !== null) {
      return; // 启动链仍在进行，避免并发重复启动
    }
    if (BG_TASK_RESTART_GUARD && TtsEngine.bgLastStopAt > 0) {
      // ---------- 新路径（T1-C2）：避开官方禁止的"停止后立即再次申请" ----------
      const waited: number = Date.now() - TtsEngine.bgLastStopAt;
      const remain: number = BG_TASK_MIN_RESTART_INTERVAL_MS - waited;
      if (remain > 0) {
        hilog.info(DOMAIN, TAG, 'bg restart deferred %{public}d ms (last stop %{public}d ms ago)',
          remain, waited);
        if (TtsEngine.bgRestartTimer !== -1) {
          clearTimeout(TtsEngine.bgRestartTimer);
        }
        TtsEngine.bgRestartTimer = setTimeout((): void => {
          TtsEngine.bgRestartTimer = -1;
          TtsEngine.startBackground();
        }, remain);
        return;
      }
    }
    try {
      const wantInfo: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: TtsEngine.context.abilityInfo.bundleName,
          abilityName: 'EntryAbility'
        }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      // T1-B：让 `chain` 覆盖到 `startBackgroundRunning` 落地为止（旧写法只到 getWantAgent 返回）。
      // 对旧路径无任何可观测影响 —— `chain` 在旧路径下无人消费，且内层已有自己的 catch。
      const chain: Promise<void> = wantAgent.getWantAgent(wantInfo).then((agent: object): Promise<void> | void => {
        if (TtsEngine.context === null) {
          return;
        }
        if (BG_TASK_NOTIFICATION_AWARE) {
          // ---------- 新路径（T1-C1）：用返回 ContinuousTaskNotification 的重载 ----------
          // `bgModes` 取值 `'audioPlayback'` 来自官方「表1 长时任务类型」的**配置项**列。
          return backgroundTaskManager.startBackgroundRunning(
            TtsEngine.context, ['audioPlayback'], agent)
            .then((info: backgroundTaskManager.ContinuousTaskNotification): void => {
              const taskId: number = info.continuousTaskId === undefined ? -1 : info.continuousTaskId;
              hilog.info(DOMAIN, TAG, 'bg task started notificationId=%{public}d taskId=%{public}d',
                info.notificationId, taskId);
              TtsEngine.bgRunning = true;
              // ★ 2026-10-08 补齐（开启 `BG_TASK_NOTIFICATION_AWARE` 的**前置条件**）：
              //   旧路径在自己下面 `registerBgTaskListeners()`，而本分支是
              //   `return startBackgroundRunning(...)` —— **不会执行到旧路径那一行**。
              //   漏掉它就会丢 `continuousTaskSuspend` / `continuousTaskActive` 监听，
              //   而 `TTS_NET_RESILIENCE` 正依赖后者在**系统唤醒后立即探活**（`:2600-2602`）。
              //   本函数幂等（`bgListenersRegistered` 守卫），与旧路径重复调用无害。
              TtsEngine.registerBgTaskListeners();
            }).catch((e: BusinessError): void => {
              hilog.warn(DOMAIN, TAG, 'bg task err %{public}s', JSON.stringify(e));
            });
        }
        // ---------- 旧路径（默认，行为逐字保留）----------
        return backgroundTaskManager.startBackgroundRunning(
          TtsEngine.context, backgroundTaskManager.BackgroundMode.AUDIO_PLAYBACK, agent)
          .then((): void => {
            TtsEngine.bgRunning = true;
            TtsEngine.registerBgTaskListeners();
          }).catch((e: BusinessError): void => {
            hilog.warn(DOMAIN, TAG, 'bg task err %{public}s', JSON.stringify(e));
          });
      }).catch((e: BusinessError): void => {
        hilog.warn(DOMAIN, TAG, 'wantAgent err %{public}s', JSON.stringify(e));
      });
      if (BG_TASK_SAFE_LIFECYCLE) {
        TtsEngine.bgStarting = chain;
        chain.then((): void => {
          TtsEngine.bgStarting = null;
        }, (): void => {
          TtsEngine.bgStarting = null;
        });
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'bg task err %{public}s', JSON.stringify(e));
    }
  }

  private static stopBackground(): void {
    if (TtsEngine.context === null) {
      return;
    }
    if (BG_TASK_RESTART_GUARD && TtsEngine.bgRestartTimer !== -1) {
      // T1-C2：有"延后申请"尚未落地 → 用户已要求停止，取消它
      const pendingTimer: number = TtsEngine.bgRestartTimer;
      TtsEngine.bgRestartTimer = -1;
      clearTimeout(pendingTimer);
    }
    if (BG_TASK_SAFE_LIFECYCLE) {
      // ---------- 新路径（T1-B）：以"最终一定停"为准 ----------
      const ctx = TtsEngine.context;
      const doStop = (): void => {
        if (BG_TASK_RESTART_GUARD) {
          TtsEngine.bgLastStopAt = Date.now();
        }
        backgroundTaskManager.stopBackgroundRunning(ctx).then((): void => {
          TtsEngine.bgRunning = false;
        }).catch((): void => {
          TtsEngine.bgRunning = false;
        });
      };
      const pending = TtsEngine.bgStarting;
      if (pending !== null) {
        // 启动链还没落地：等它结束（无论成败）立刻取消，避免"泄漏一个长时任务"
        pending.then(doStop, doStop);
        return;
      }
      if (TtsEngine.bgRunning) {
        doStop();
      }
      return;
    }
    // ---------- 旧路径（默认，行为逐字保留）----------
    if (!TtsEngine.bgRunning) {
      return;
    }
    if (BG_TASK_RESTART_GUARD) {
      TtsEngine.bgLastStopAt = Date.now();
    }
    backgroundTaskManager.stopBackgroundRunning(TtsEngine.context).then((): void => {
      TtsEngine.bgRunning = false;
    }).catch((): void => {
      TtsEngine.bgRunning = false;
    });
  }

  // ---------- AVSession（锁屏/通知栏控制） ----------
  /**
   * 当前 metadata 的 assetId（**唯一构造点**，勿在别处手拼）。
   * 官方 API 表 `AVMetadata.assetId` 行原文：「该属性发生变化则**其他元数据属性都将被刷新**」
   * ⇒ 增量补推（例如封面到位后补 `mediaImage`）必须带**同一个** assetId，否则会被当成新曲目
   * 把歌词等一起刷新掉。
   */
  private static sessionAssetId(): string {
    return 'miaoyue_tts_' + TtsEngine.bookTitle + '_' + TtsEngine.curSpineIndex;
  }

  /**
   * 解码/合成应用图标封面并在会话可用时补一次 metadata（fire-and-forget，失败静默）。
   * 为什么是应用图标、为什么不用 `getDrawableDescriptor`（分层图标语义未声明）——
   * 全部依据见 `SessionCover.ets` 头注释。
   */
  private static applyAppIconCover(ctx: common.UIAbilityContext): void {
    loadAppIconCover(ctx).then((cover: image.PixelMap | null): void => {
      if (cover === null) {
        hilog.info(DOMAIN, TAG, 'cover: unavailable, keep system default');
        return;
      }
      TtsEngine.sessionCover = cover;
      // 会话还没建 ⇒ ensureSession() 的首次 metadata 会带上；已建 ⇒ 增量补推一次
      // （本次调用点 metadata 里可能已有歌词，故走完整的 pushSessionLyric，避免丢字段）
      if (TtsEngine.avSession !== null) {
        TtsEngine.pushSessionLyric();
      }
    }).catch((e: BusinessError): void => {
      hilog.warn(DOMAIN, TAG, 'cover: err %{public}s', e.message);
    });
  }

  private static async ensureSession(): Promise<void> {
    if (TtsEngine.avSession !== null || TtsEngine.context === null) {
      return;
    }
    try {
      const session = await avSessionKit.createAVSession(TtsEngine.context, 'miaoyue_tts', 'audio');
      // 首次 metadata：assetId 用**书级**（此刻还没有章号）；封面若已解好就一起带上
      // 第二个参数是 `artist`（锁屏 / 播控里书名下面那一行），之后换章时会被章名替换。
      // 2026-12-05（用户拍板）：由「开源阅读 · 朗读」改为「喵阅·朗读」——
      //   本产品是喵阅，「开源阅读」是上游历史，不该出现在对外的系统界面上。
      await session.setAVMetadata(TtsEngine.sessionMeta('miaoyue_tts_' + TtsEngine.bookTitle,
        '喵阅·朗读', '', false));
      session.on('play', () => {
        TtsEngine.resume();
      });
      session.on('pause', () => {
        TtsEngine.pause();
      });
      session.on('stop', () => {
        TtsEngine.stop('');
      });
      if (AVSESSION_FULL_CONTROL) {
        // ① 播控中心点按可拉起应用（官方最佳实践 §接入播控中心 步骤 3）
        const wantInfo: wantAgent.WantAgentInfo = {
          wants: [{
            bundleName: TtsEngine.context.abilityInfo.bundleName,
            abilityName: TtsEngine.context.abilityInfo.name
          }],
          operationType: wantAgent.OperationType.START_ABILITIES,
          requestCode: 0,
          wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
        };
        wantAgent.getWantAgent(wantInfo).then((agent: object): void => {
          session.setLaunchAbility(agent).catch((e: BusinessError): void => {
            hilog.warn(DOMAIN, TAG, 'setLaunchAbility err %{public}s', JSON.stringify(e));
          });
        }).catch((e: BusinessError): void => {
          hilog.warn(DOMAIN, TAG, 'setLaunchAbility wantAgent err %{public}s', JSON.stringify(e));
        });
        // ② 下一章 / 上一章（复用 seekToChapter，与面板 ttsSeekChapter 同逻辑）
        session.on('playNext', () => {
          TtsEngine.skipChapter(1);
        });
        session.on('playPrevious', () => {
          TtsEngine.skipChapter(-1);
        });
      }
      await session.activate();
      TtsEngine.avSession = session;
      TtsEngine.updateSessionState();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'avsession err %{public}s', JSON.stringify(e));
    }
  }

  private static async updateSessionState(): Promise<void> {
    try {
      await TtsEngine.avSession?.setAVPlaybackState({
        state: TtsEngine.state === 'playing'
          ? avSessionKit.PlaybackState.PLAYBACK_STATE_PLAY
          : avSessionKit.PlaybackState.PLAYBACK_STATE_PAUSE,
        speed: 1.0
      });
    } catch (e) {
      // 忽略
    }
  }

  private static async updateSessionMeta(chapter: string): Promise<void> {
    try {
      if (TtsEngine.avSession === null) {
        return;
      }
      TtsEngine.curChapterTitle = chapter;
      // assetId 按章区分 ⇒ 换章时系统视为新曲目，歌词页整体重载（LRC 已在
      // notifyChapter 重置，随后由 playChunk 按块增量追加）
      await TtsEngine.avSession.setAVMetadata(TtsEngine.sessionMeta(TtsEngine.sessionAssetId(),
        chapter.length > 0 ? chapter : '朗读中', '', false));
    } catch (e) {
      // 忽略
    }
  }

  /**
   * 把本章增量 LRC 推给系统歌词页（2026-09-24 修复「无歌词，请欣赏」）。
   *
   * 依据（官方 FAQ，devecocli docs，documentId
   * `FAQ/音频和视频/音视频播控_AVSession/如何在播控中心显示歌词/faqs-avsession-5`）原文：
   *   「创建AVSession后，设置AVMetadata的歌词内容。**歌词格式必须为标准的lyric格式，
   *     其他格式不支持**。」
   * ⇒ 播控中心歌词页只消费 `AVMetadata.lyric`（标准 LRC）；此前推送的
   *   `singleLyricText` 不被该页面消费（真机实测歌词页仍显示"无歌词，请欣赏"）。
   * 桌面歌词组件文档同口径：「填入LRC格式的歌词数据，包含时间标签及对应的歌词文本。
   * 不符合LRC格式的歌词数据，系统可能存在解析异常导致无法展示歌词内容。」
   * （documentId `开发指南/AVSession_Kit_音视频播控服务/本地媒体会话/应用接入歌词组件/
   *   avsession-desktop-lyrics`）
   *
   * fire-and-forget：歌词是增强能力，失败静默（不能影响朗读主链路）。
   */
  private static pushSessionLyric(): void {
    if (TtsEngine.avSession === null) {
      return;
    }
    // duration：已有时长估算则带上（position/进度计算依赖它，SDK 原文见
    // chapterDurationEst 注释）；首个块尚未播完时无估算依据，不带该字段
    // （duration:0 会让进度除零，比缺省更糟）。
    if (TtsEngine.chapterDurationEst > 0) {
      TtsEngine.avSession.setAVMetadata(TtsEngine.sessionMeta(TtsEngine.sessionAssetId(),
        TtsEngine.curChapterTitle.length > 0 ? TtsEngine.curChapterTitle : '朗读中',
        TtsEngine.chapterLrcLines.join('\n'), true)).catch((): void => {
        // 忽略
      });
    } else {
      TtsEngine.avSession.setAVMetadata(TtsEngine.sessionMeta(TtsEngine.sessionAssetId(),
        TtsEngine.curChapterTitle.length > 0 ? TtsEngine.curChapterTitle : '朗读中',
        TtsEngine.chapterLrcLines.join('\n'), false)).catch((): void => {
        // 忽略
      });
    }
  }

  /**
   * 组装一份 `AVMetadata`（**唯一构造点**：字段拼装只在这里，避免各处漏字段）。
   *
   * @param assetId      见 `sessionAssetId()`（增量补推必须用同一个，否则整份 metadata 被刷新）
   * @param artist       歌手栏文案
   * @param lyric        LRC 全文；空串 = **不带**该字段（保持系统里已有的歌词）
   * @param withDuration 是否带上章时长估算（`chapterDurationEst` 为 0 时一律不带：
   *                     `duration:0` 会让进度除零，比缺省更糟）
   *
   * 封面（`mediaImage`）**每次推送都会带上**（一旦解好）：官方 API 表对 string 形态注明
   * 「仅支持网络路径」，且 `基础播控` §媒体封面 明确「**mediaImage设置PixelMap性能更优**」
   * ⇒ 每次带上 PixelMap 是官方推荐做法，代价可忽略。
   */
  private static sessionMeta(assetId: string, artist: string, lyric: string,
    withDuration: boolean): avSessionKit.AVMetadata {
    const meta: avSessionKit.AVMetadata = {
      assetId: assetId,
      title: TtsEngine.sessionTitle(),
      artist: artist
    };
    if (lyric.length > 0) {
      meta.lyric = lyric;
    }
    if (withDuration && TtsEngine.chapterDurationEst > 0) {
      meta.duration = Math.floor(TtsEngine.chapterDurationEst);
    }
    if (TtsEngine.sessionCover !== null) {
      meta.mediaImage = TtsEngine.sessionCover;
    }
    return meta;
  }

  /**
   * 听书会话在**系统界面**（锁屏 / 灵动岛·实况窗 / 下拉播控中心卡片）上显示的书名。
   *
   * 需求（用户口径 2026-10-08）：这三处与书架**同一套**显示规则 —— 设置里
   * 「显示文件拓展名」（`MySetPage.ets:157`，Preferences 键 `MySetConstants.SET_EXT_NAME`，
   * 默认 `false`）关着时，不要把 `.txt` 这类后缀带出来。
   *
   * ⚠️ 去后缀规则必须与书架**逐字一致**（`BookInfos.ets:34-37` 的
   * `bookName.replace(/\.[a-zA-Z0-9]{1,5}$/, '')`），否则会出现"书架没有、锁屏却有"的
   * 不一致；两处若将来要合并成一个公共 helper，需要同时改书架文件（跨辖区，先报备）。
   *
   * ⚠️ 只用于 `AVMetadata.title`。**不要**拿它改 `assetId`：assetId 是标识符，
   * 不该随显示设置变化（官方 API 表 `assetId` 行：「该属性发生变化则其他元数据属性都将被刷新」）。
   *
   * 读设置失败时按"不显示后缀"处理（与默认值一致），且绝不影响朗读主链路。
   */
  private static sessionTitle(): string {
    const raw: string = TtsEngine.bookTitle;
    if (raw.length === 0) {
      return '朗读';
    }
    let showExt: boolean = false;
    try {
      showExt = PreferencesUtil.getSync(MySetConstants.SET_EXT_NAME, false) as boolean;
    } catch (e) {
      showExt = false;
    }
    if (showExt) {
      return raw;
    }
    const name: string = raw.replace(/\.[a-zA-Z0-9]{1,5}$/, '');
    return name.length > 0 ? name : raw;
  }

  /**
   * 歌词滚动锚点：播控中心按 `position` 与 LRC 时间标签对齐来滚动/高亮，
   * TTS 不是系统可探测的音频文件 ⇒ 必须由应用秒级回传章内播放位置。
   */
  private static pushSessionPosition(elapsedMs: number): void {
    if (TtsEngine.avSession === null) {
      return;
    }
    TtsEngine.avSession.setAVPlaybackState({
      state: TtsEngine.state === 'playing'
        ? avSessionKit.PlaybackState.PLAYBACK_STATE_PLAY
        : avSessionKit.PlaybackState.PLAYBACK_STATE_PAUSE,
      speed: 1.0,
      position: { elapsedTime: Math.max(0, Math.floor(elapsedMs)), updateTime: Date.now() }
    }).catch((): void => {
      // 忽略
    });
  }

  /** ms → 标准 LRC 时间标签 `[mm:ss.xx]`（百分秒） */
  private static formatLrcTime(ms: number): string {
    const totalSec = Math.floor(ms / 1000);
    const m = Math.floor(totalSec / 60);
    const s = totalSec % 60;
    const cs = Math.floor((ms % 1000) / 10);
    return `[${m.toString().padStart(2, '0')}:${s.toString().padStart(2, '0')}.${cs.toString().padStart(2, '0')}]`;
  }

  /**
   * LRC 标签时刻 = 真实朗读起点 − `LRC_LEAD_MS`（前置留白）。
   * 负值不是合法 LRC 时间、`formatLrcTime` 也会算错（负 totalSec 的 padStart 结果无意义）
   * ⇒ 夹到 0；夹取可能让最前面一两句撞成同一时刻，而官方明文"重复时间戳 ⇒ 解析失败、
   *   显示异常"（见 `LRC_TAG_MIN_GAP_MS`）⇒ 再强制比上一行至少大一个百分秒分辨率。
   */
  private static lrcTagMs(speechStartMs: number): number {
    let t: number = speechStartMs - LRC_LEAD_MS;
    if (t < 0) {
      t = 0;
    }
    if (TtsEngine.chapterLrcLastTagMs >= 0 && t <= TtsEngine.chapterLrcLastTagMs) {
      t = TtsEngine.chapterLrcLastTagMs + LRC_TAG_MIN_GAP_MS;
    }
    TtsEngine.chapterLrcLastTagMs = t;
    return t;
  }

  /**
   * 横向（单行）歌词：只推 `singleLyricText`（无时间戳），不重推整章 LRC。
   * 依据与开关说明见 `SINGLE_LINE_LYRIC`。
   */
  private static pushSessionSingleLine(text: string): void {
    if (TtsEngine.avSession === null || text.length === 0) {
      return;
    }
    hilog.info(DOMAIN, TAG, 'lrc-line: %{public}s', text);
    TtsEngine.avSession.setAVMetadata({
      assetId: TtsEngine.sessionAssetId(),
      singleLyricText: text
    }).catch((): void => {
      // 忽略
    });
  }

  private static deactivateSession(): void {
    const s = TtsEngine.avSession;
    TtsEngine.avSession = null;
    if (s === null) {
      return;
    }
    s.deactivate().then(async (): Promise<void> => {
      try {
        await s.destroy();
      } catch (e) {
        // 忽略
      }
    }).catch((): void => {
      // 忽略
    });
  }
}

