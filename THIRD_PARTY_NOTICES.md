# 第三方组件与素材声明（THIRD_PARTY_NOTICES）

本文件列出「喵阅」使用的第三方**软件库**与**素材**（图片 / 音频 / 字体）及其授权来源。
所有条目均以仓库内实际文件或依赖包的元数据为依据；来源不明的项目会明确标注 **待补**。

> 本文件放在仓库根目录（不是 `docs/`）：`.gitignore` 里排除了 `/docs/`，放那里不会被提交。

- 项目本体许可：**GPL-3.0**，见 [LICENSE](LICENSE)
- 应用内同名页面：我的 → 关于我们 → 开源许可
- 隐私相关的**数据出境**说明（在线语音合成 / AI 说话人识别 / WiFi 传书）见
  `entry/src/main/resources/rawfile/default_agreement.txt` 第 4 节

---

## 1. 代码依赖

授权字段取自各依赖 `oh_modules/**/oh-package.json5` 的 `license` 原文（下表括注即原文）。

| 组件 | 版本 | 用途 | 许可证 | 与 GPL-3.0 兼容 |
|---|---|---|---|---|
| [gedoor/legado](https://github.com/gedoor/legado) | — | **上游项目**（本项目由其衍生） | GPL-3.0 | — （同许可） |
| [yongfengnice/legado-harmony](https://github.com/yongfengnice/legado-harmony) | — | **直接上游**（HarmonyOS 移植基座） | GPL-3.0 | — （同许可） |
| [ssnangua/ColorTxt](https://github.com/ssnangua/ColorTxt) | — | **部分代码衍生**（`entry/src/main/ets/tts/PauseSplicer.ets` 中标点停顿的段落收集/词级对齐逻辑改写自其 `src/shared/voiceReadPunctuationPauses.ts`；其余听书实现为自研） | **MPL-2.0**（**未附加 Exhibit B**） | ✅ 兼容 —— 见下方说明 |
| [@hmanimations/ezcustomtransition](https://ohpm.openharmony.cn/#/cn/detail/@hmanimations%2Fezcustomtransition) | 1.3.0 | 一镜到底转场（`entry/src/main/ets/common/ezlt/`，**受控 fork**，契约层保留原样、仅改编排段） | **Apache-2.0**（ohpm 官方 `license` 字段原文） | ✅ |
| [@pura/harmony-utils](https://gitee.com/tongyuyan/harmony-utils) | 1.3.2 | HarmonyOS 工具集（PreferencesUtil 等） | **Apache-2.0**（`"license":"Apache-2.0"`） | ✅ |
| [@ohos/hypium](https://gitee.com/openharmony/testfwk_arkxtest) | 1.0.17 | 单元测试框架（**仅测试期**，不进发行包） | Apache-2.0（`"license":"Apache-2.0"`） | ✅ |
| @ohos/hamock | 1.0.0 | 测试 mock（**仅测试期**，不进发行包） | Apache-2.0（LICENSE 文件原文） | ✅ |

> 2026-11-09：`@ohos/axios` 与 `dayjs` 两行已移除——全工程零 import（夜间合规核查实锤），
> 依赖也从根 `oh-package.json5` 移除，应用内许可页（LicensePage）同步。

### 1.1 ColorTxt（MPL-2.0）的合规说明 —— 2026-10-25 更正

> ⚠️ **本段替换此前「无代码复制 / MPL-2.0 带 Exhibit B / Exhibit B 关闭 GPL 通道」的错误表述。**
> 旧表述与事实不符（实测 ColorTxt 全仓 665 个源文件**无一份**附加 Exhibit B 声明），已更正。

**事实认定（逐条可核）：**

1. **确有代码衍生**：`PauseSplicer.ets` 中 `collectPauseRuns` / `alignWords` /
   `computePausePoints` / `scaledPauseMs` 及若干标点字符类常量，与 ColorTxt
   `src/shared/voiceReadPunctuationPauses.ts` 存在实质性行级重合。
   上游该文件由提交 `47430f28`（2026-09-08，`feat：Edge TTS 朗读时支持按标点插入停顿 #90`）引入，
   早于本文件创建时间（2026-09-18）。
2. **未附加 Exhibit B**：MPL-2.0 §1.5 规定，「Incompatible With Secondary Licenses」
   需由初始贡献者**主动附加 Exhibit B 通知**。实测 ColorTxt 仓库内
   `Incompatible With Secondary Licenses` 仅在 `LICENSE` 模板正文出现，**无任何源文件或 README 声明**
   ⇒ 不属于 Incompatible With Secondary Licenses。
3. **GPL-3.0 属 Secondary License**：MPL-2.0 §1.12 原文定义 Secondary License 为
   「GNU General Public License, Version 2.0, … **or any later versions of those licenses**」
   ⇒ GPL-3.0 在列。
4. **§3.3 允许双重授权**：MPL-2.0 §3.3 原文允许在「Larger Work 由 Covered Software 与
   Secondary License 作品组合、且 Covered Software 不是 Incompatible With Secondary Licenses」时，
   **额外**以该 Secondary License 分发该 Covered Software。

**因此本项目做法：**

- 上述源自 ColorTxt 的部分，**同时**以 **MPL-2.0** 与 **GPL-3.0** 双重授权，接收方可择一适用；
- 该部分源码**已随本仓库完整公开**（满足 MPL-2.0 §3.1 / §3.2 的 Source Code Form 义务）；
- `PauseSplicer.ets` 文件头已附 **MPL-2.0 Exhibit A 通知**（§3.1 要求），并注明上游项目地址、
  上游文件地址、引入日期与修改日期（§3.4 要求不得移除许可证通知）；
- 2026-10-25 已重写 `collectPauseRuns`（改为单条全局正则一次性切簇，不再使用上游的
  逐字符游标状态机），进一步降低重合度；
- 本文件其余实现（`applyEdgeFade`、`applyPauses`、`applyVolume`、`copySegment`、
  `lookupAdjMs`、`lookupOrigMs`、`countSpeakable`、`buildTimeline`、`buildSentenceTimeline`、
  `buildLyricTimeline`、`sentenceEndAt`、`pushSentenceMark`）为本项目独立实现。

**MPL-2.0 的义务边界（file-level copyleft，不传染其他文件）：**

| 义务 | 依据 | 本项目的落实 |
|---|---|---|
| 衍生文件须以 MPL-2.0 授权 | §3.1 | ✅ 文件头已声明 |
| 须提供 Source Code Form | §3.1 / §3.2(a) | ✅ 仓库公开 |
| 须告知接收方如何取得许可证副本 | §3.1 | ✅ 文件头含 mozilla.org 链接 |
| 不得移除/篡改许可证通知 | §3.4 | ✅ 已保留 |
| **不要求**其他文件开源 | §3.3（Larger Work 可按自选条款） | ✅ 仅此一个文件受影响 |

**MPL-2.0 不禁止商业化**：§3.5 明文允许「offer, and to charge a fee for」附加服务。


**Apache-2.0 的义务**：再分发时须保留许可证与 NOTICE 文本。上表已给出名称/版本/来源/许可，
若上游提供独立 `NOTICE` 文件，应随发行物一并提供。

**HarmonyOS 系统 Kit**（ReaderKit、Core Speech Kit、Core Vision、AVSession、
Share Kit、IAP Kit、NetworkKit 等）：随 HarmonyOS 系统提供，不属于本仓库分发的第三方库，
使用时受华为开发者协议约束，无需在此列许可证。

---

## 2. 图片素材

| 素材 | 位置 | 数量/体积 | 来源 | 授权 |
|---|---|---|---|---|
| 阅读器材质背景 | `entry/src/main/resources/rawfile/texture_001.jpg` … `texture_040.jpg` | 40 张，约 36 MB | **豆包 AI 生成**（项目方声明） | 自生成，无第三方权利 |
| 主题配置预览图 | `entry/src/main/resources/rawfile/bgi/my_theme_config_bg1..7.png` | 7 张 | 项目自制 | 同 GPL-3.0 |
| 默认封面 | `entry/src/main/resources/rawfile/cover_defaults/c1..c9.svg` | 9 张 | 项目自制 | 同 GPL-3.0 |
| 应用内图标 / UI 图形 | `entry/src/main/resources/base/media/*` | — | 项目自制，部分为 HarmonyOS 系统 Symbol | 同 GPL-3.0 |

> **AI 生成内容的说明**：豆包等生成式模型产出的图片，第三方通常不主张权利，因此**不存在侵犯他人著作权的问题**；
> 但相应地，这类纯 AI 生成图在多数法域**也较难获得著作权保护**（中国司法实践对"独创性智力投入"有要求）。
> 对本项目而言这只影响"别人抄你的图你能不能维权"，不影响合规性。
> 若曾对生成图做过人工再创作（裁剪/合成/手绘叠加），建议在此登记具体张数，便于主张权利。

**保留原始生成记录**：建议把生成时的提示词/时间/账号截图留在本地（不必进仓库），
万一将来需要证明素材来源，这是最直接的证据。

---

## 3. 音频素材

| 素材 | 位置 | 体积 | 来源 | 授权 |
|---|---|---|---|---|
| TTS 垫片环境音 | `entry/src/main/resources/rawfile/pad.mp3` | 约 1.34 MB | 项目方声明：**网上下载的开放式长音频（约 1 小时）中截取的一段** | ✅ 项目方确认具备使用权（原始出处已不可考） |

**关于"出处已不可考"的处理**（2026-10-06 经项目方确认）：

- 项目方确认该音频**具备使用权**（来源为开放式授权音频），因此本项目按可使用处理并随发行包分发；
- 但因**原始链接与许可类型已无法回溯**，本文件无法登记出处的具体条目。风险与建议：
  - 该音频在其他法域若被主张权利，本项目缺少"已获授权"的书面证据；
  - 建议**保留当时下载的凭证**（浏览器下载记录、文件名、下载日期截图等），归档在本地，不必进仓库；
  - 若日后能重新定位来源，请补上三项：① 原始链接 ② 许可类型（CC0 / CC-BY / 公有领域）③ 是否剪辑修改；
  - 最稳妥的长期方案：换用可确证为 **CC0 / 公有领域**的音频，或自行录制/合成垫片音。
- 该音频仅在**听书垫片**（朗读句间环境音）处使用；缺失或解码失败会自动降级为粉噪/静音（见 `TtsEngine.ets` 的三级降级注释），因此**替换成本很低**。

---

## 4. 字体

**本项目当前不内置任何第三方字体文件。**

已核查：`entry/src/main/resources/rawfile/` 下无 `.ttf/.otf/.ttc/.woff/.woff2`。

| 曾经的素材 | 处理 |
|---|---|
| `DingTalkJinBuTi.ttf`（钉钉进步体，2.0 MB，版权归钉钉(中国)信息技术有限公司） | **已于 2026-10-06 删除**。原因：字体内部声明为 `All rights reserved.`，且全仓无任何代码引用 |

阅读器使用的字体来自：
- **系统字体**（如 `/system/fonts/HarmonyOS_Sans_SC.ttf`，即"鸿蒙黑体"）—— 随系统提供；
- **用户自行导入**的字体文件 —— 由用户自行确保其授权。

---

## 5. 品牌标识（已处理）

**本项目自身的分享入口只使用系统分享**（`systemShare.ShareController` + 华为分享面板），
不包含微信 / QQ / 朋友圈 / QQ空间 等第三方品牌图标。

| 曾用的素材 | 处理 |
|---|---|
| `wechat.svg`、`QQ_blue.svg`、`QQ_space.svg`、`circle_friends.svg` | **2026-10-06 随自定义分享弹窗一并下线**。原弹窗（`entry/src/main/ets/pages/view/dialog/shareWorksBook.ets`）其实是"生成书单图片 + 未接入任何官方 SDK 的第三方品牌按钮"，已整体删除；这些图标现在全仓**零引用** |
| `legado.svg`、`legado_icon.svg` | 原先仅被上面的弹窗用于分享图生成，现同样**零引用** |

保留的自定义分享入口（书单长按 → 分享、书单编辑页 → 分享）现在与项目内既有先例
（`BookManagePage.manageShare()` 的分组分支）一致：**提示"书单暂不支持分享，请选择书籍"**
—— 因为**书单没有可分享的文件**，而系统分享必须提供 utd + uri 的文件。
真正可分享的是**书籍文件**：`BookInfoDialogs.shareSingle()`（单本）与
`BookManagePage.manageShare()`（多选）均走系统分享面板。

> 上述"零引用"的图标文件仍留在 `resources/base/media/` 中（会增大包体但不影响合规），
> 可按需清理。

---

## 6. 许可证全文入口

**GPL-3.0 §5(d)** 要求交互式界面显示 **Appropriate Legal Notices**；§0 对其定义为包含
「(1) 版权声明 (2) 无担保声明、可依本许可再分发、**如何查看本许可证副本**」。
其中「如何查看副本」由以下入口满足（应用内：我的 → 关于我们 → 开源许可 → 「许可证全文」卡）：

| 许可证 | 覆盖范围 | 全文地址 |
|---|---|---|
| **GPL-3.0** | 本项目整体（含基于 Legado 的上游代码与全部自研代码） | https://www.gnu.org/licenses/gpl-3.0.html |
| **MPL-2.0** | `PauseSplicer.ets` 中源自 ColorTxt 的部分（并依 §3.3 同时以 GPL-3.0 提供） | https://www.mozilla.org/MPL/2.0/ |
| **Apache-2.0** | `@pura/harmony-utils`、`@hmanimations/ezcustomtransition`、测试框架，及部分文件保留的华为版权头 | https://www.apache.org/licenses/LICENSE-2.0 |

> 第三方作者头登记（2026-11-09 补）：`common/utils/DbUtil.ets`、`database/types/ColumnInfo.ets`
> 文件头保留第三方作者标注（`@author LinXun`，源自上游移植版 legado-harmony），
> 按 GPL-3.0 §5(b) 原样保留、随本项目整体授权。
>
> 仓库根 `LICENSE` 为 GPL-3.0 全文，随源码分发；上述链接用于**已安装应用内**的查看入口。

---

## 7. 更新方式

新增三方依赖或素材时，请**同时**更新三处，避免不一致：

1. 本文件（`THIRD_PARTY_NOTICES.md`）—— 授权来源与义务；
2. 应用内页面 `entry/src/main/ets/pages/view/myCenter/about/LicensePage.ets` 的 `LICENSES` 数组（依赖清单）；
3. 同文件的 `LICENSE_TEXTS` 数组（若引入了新许可证类型，需补其全文地址 —— GPL-3.0 §0 要求）。
