# 喵阅

一款专注本地阅读的 HarmonyOS 阅读器。

> **纯本地工具**：不内置、不提供、不检索任何网络书源或在线内容。
> 所有阅读内容均来自你自行导入的本地文件，导入什么是你的权利，也由你负责。

## 功能

- **本地导入阅读**：支持 `txt / epub / mobi / azw / azw3`，与 ReaderKit 官方支持列表一致；支持自定义字符集
- **优质排版**：基于华为 [ReaderKit（阅读服务）](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/reader-kit-introduction)排版引擎，翻页覆盖 / 仿真 / 滑动 / 滚动等多种模式
- **听书**：本地 TTS 与在线 TTS 引擎（仅合成语音，不涉及内容分发），支持朗读定时
  - 默认使用**系统本地 TTS**（Core Speech Kit，离线可用）；在线引擎**默认不启用**
- **个性化**：沉浸光感材质、自定义背景与纹理混合、主题编辑器（自定义主题创建/管理）
- **书架管理**：分组、置顶、批量管理、书单导入（本地 JSON）、书架本地搜索
- **阅读辅助**：书签、阅读进度、阅读统计（读过 / 读完）、简繁转换等排版选项
- **效率**：桌面快捷方式（快速听书 / 快速阅读）、精细的震动反馈

## 构建

1. 安装 [DevEco Studio](https://developer.huawei.com/consumer/cn/deveco-studio/)（HarmonyOS SDK）
2. 克隆本仓库后用 DevEco Studio 打开
3. `Build > Build Hap(s)/APP(s)` 或命令行：

```bash
hvigorw assembleHap --mode module -p product=default -p buildMode=release
```

## 声明

- 本应用为本地文件阅读工具，与任何内容提供方无关联；应用内不包含任何书籍内容
- 在线 TTS 仅为语音合成能力，不抓取、不分发任何文本内容

## 关于在线语音合成（Edge TTS）

本项目的听书功能支持一个**可选的在线合成引擎（Edge TTS）**。这是由第三方（微软）提供、
且**并非面向第三方应用开放的官方接口**，使用前请阅读以下声明。

### 1. 发行版不以 Edge TTS 牟利

- 发行版**不会**因为使用 Edge TTS 而收取任何费用，**不将其作为任何付费／增值功能的卖点**；
- 该引擎与本项目的付费模块（永久会员）**没有绑定关系**，开通会员不会因此解锁、也不因此加价；
- 该引擎**不属于**本项目的增值内容或服务承诺，随时可能被移除或失效。

### 2. 默认不开放

- 默认使用系统本地 TTS 引擎，**不联网、离线可用**；
- Edge TTS **默认关闭**，且在代码里有**解锁校验兜底**：即使手工把配置改成 `edge`，
  未满足启用条件时也会**一律回落到本地引擎**；
- 因此"发行版默认状态下"不会向第三方语音服务发起任何请求。

### 3. 私自启用的风险与责任

- 若你通过修改配置、重新编译等方式**自行启用**该引擎，请**仅用于个人学习与研究**，
  **不得用于任何商业用途**，并自行确认符合所在地区法律法规及第三方的服务条款；
- 该接口随时可能变更、限流或失效，本项目**不对其可用性、稳定性、合成质量作任何保证**；
- **因私自启用本引擎（或继续使用已失效/不合规的接口）所产生的一切后果与法律责任，
  由使用者自行承担，本项目作者与贡献者不承担任何责任**，也不提供相关技术支持。

> 补充说明（非法律意见）：我们已在源码中保留该实现，是为了记录与学习 HarmonyOS 上
> WebSocket 流式音频与逐字对齐的实现方式；如相关权利方提出异议，我们会移除这部分代码。

## 开源协议与致谢

- 本项目自 **2025-12-23** 起（首提交 `06ce28a`）基于 [gedoor/legado](https://github.com/gedoor/legado)（**GPL-3.0**）的 HarmonyOS 社区移植版本 [yongfengnice/legado-harmony](https://github.com/yongfengnice/legado-harmony) 修改而来，感谢两位上游作者的工作
- 相对移植版本的主要修改：**移除书源 / 订阅 / RSS 等全部联网内容获取体系**，仅保留本地阅读能力，并重构了 UI
- 本项目依 **GPL-3.0** 协议继续开源，完整许可证见 [LICENSE](LICENSE)；本项目自有部分版权所有 © 2025-2026 喵阅贡献者，同样按 GPL-3.0 授权
- **AI 阅读 / 多引擎 TTS 听书**的架构与思路，借鉴了 [ssnangua/ColorTxt](https://github.com/ssnangua/ColorTxt)（**MPL-2.0**）的成熟设计：引擎分派、provider 注册表、LLM 说话人识别、配置方案等模式。
  此外，`entry/src/main/ets/tts/PauseSplicer.ets` 中**标点停顿的段落收集与词级对齐逻辑**，改写自 ColorTxt 的 `src/shared/voiceReadPunctuationPauses.ts`（上游提交 `47430f28`，2026-09-08）。
  该部分按 **MPL-2.0** 授权，并依 MPL-2.0 §3.3 **同时以 GPL-3.0** 提供（ColorTxt 未附加 Exhibit B，故不属于 "Incompatible With Secondary Licenses"；GPL-3.0 属其 §1.12 定义的 Secondary License）。
  `PauseSplicer.ets` 文件头已附 MPL-2.0 Exhibit A 通知；听书子系统其余实现均为自研。感谢 ColorTxt 作者的探索与验证。

> **完全开源，无附加限制**：**代码整体**（含会员/付费相关实现）均在 GPL-3.0 授权范围内。
> 任何人都可以自由使用、修改、再分发，**也可以用于商业用途**，无需另行取得授权。
> 我们本身也是从上游开源链条上拉取并魔改而来的，欢迎继续 fork、魔改、再发布。
> 唯一请求：**再发布修改版时请使用你自己的名称与图标**，避免与官方发行版混淆（这属商标层面，不是许可证条件）。

- 第三方依赖与素材（图片 / 音频 / 字体）的授权来源，见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
