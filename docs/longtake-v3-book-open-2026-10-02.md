# 一镜到底 v3：一本打开的书（2026-10-02）

> 本文记录**当前实际生效**的实现与验证方法。生效代码只有两个文件：
> `entry/src/main/ets/common/ezlt/sessions/LongTakeSession.ets`（效果层）
> + `entry/src/main/ets/common/ezlt/CustomTransition/CardLongTakeDelegate.ets`（布局层）。
> 旧的《官方库迁移技术路线》与《longtake-handoff-2026-09-30》只作线索，**结论以本文 + 真机日志为准**。

## 1 目标效果（用户口径，不改写）

> 「点击一本书，书放大向左侧靠拢；封面从右向左打开——左侧两个上下点小幅度、右侧两个上下点
> 大幅度向左翻页；但得有内容页，内容页高度和左侧两个点一边高，是书籍的右侧；随着放大，
> 内容页变成全屏，内容页就是阅读器页。」
> 出处 `docs/shelf-to-reader-longtake-spec.md:490-505`。补充（2026-10-02 用户）：
> **封面翻折要"左低右高"**；**内容页必须是真阅读器连续长大（不淡入、不换图）**。

## 2 结构：一个等比包络 + 两个同盒图层

```
NavDestination(透明) ← 书架（NavBar）全程可见，不做变暗/快照兜底
└─ Stack(根, expandSafeArea)
   └─ 包络 Stack(窗口宽高, scale(s, 锚点左上) + translate)   ← s0→1，只此一处缩放
      ├─ 书脸 Stack(窗口宽 × bookClipHeight, clip(true), 圆角)
      │   ├─ 内容页底色/材质（阅读器主题色，防首帧露书架）
      │   └─ 真阅读器（固定整窗尺寸 ⇒ 全程不重排；**opacity 恒 1**）
      └─ 封面 Image(同盒: 窗口宽 × bookClipHeight, 绕左缘 rotate y)
```

- **同盒**：封面与书脸同宽、同高、同左缘 ⇒ 封面合上时逐位盖住内容页（首帧 = 书架封面），
  掀开后内容页**从右边**渐进露出；内容页高度 = 书脊高度（用户口径）。
- **等比**：只有一个 `scale(s)`。旧版用 `scaleX/scaleY` 两个独立缩放，会把封面层的 3D
  投影 shear 掉，且把真阅读器横向拉伸。
- **真阅读器全程可见**：不再有 `postPageOpacity`（旧版进场 0→1 淡入、返回/手势一碰就置 0）。

## 3 三个已取证的参数（别再凭经验调）

| 参数 | 值 | 证据 |
|---|---|---|
| 翻折角 `LT_FLIP_ANGLE` | **-92** | 真机两次定案记录（`UiMotion.ets:344-349`、`:490-497`）；坐标系依据：官方术语「如果为三维坐标系，则由屏幕向外为z正轴」（`开发指南/ArkUI_方舟UI框架/ArkUI术语/arkui-glossary`）⇒ 负角让封面自由边朝观察者掀来、投影比书脊高 = **左低右高**。用户 2026-10-02 反馈旧版（+90）"没有左低右高" |
| `LT_COVER_PERSPECTIVE` | **0（系统自算）** | SDK：`RotateOptions.perspective` = 相机到 z=0 平面的距离、**单位 px**（`component/common.d.ts:4857-4879`）。旧 fork 写死 `1200` < 封面宽 1320px ⇒ 自由边穿过相机平面、投影奇异。真机两组截图已定案 `0` 最凶、`-3000` 太温（`UiMotion.ets:490-497`） |
| 时长 | 进场 620ms / 返回 720ms，翻折 480ms（进场 delay 80；返回末段 `720-480`）起） | `UiMotion.ets:329-341`（用户"加点时长""回落有点快"两轮反馈） |

## 4 真机验证点（按顺序看）

1. **日志**：`hilog | Select-String EZLT`（`UiMotion.LT_BOOK_LOG` 控制，排查完置 false）。
   - `probe geom … s0=… t0=(…) clipH=…->…`：几何是否合理；
   - `probe enter-start` / `probe enter-end` / `probe pop-start` / `probe pop-end` 的 **t 差值**
     = 实际时长（应为 620 / 720 上下几十毫秒）；**来回点一次都没有 `enter-start`** ⇒ 说明该次
     push 没有走自定义转场（官方契约：目标页未注册动画则返回 undefined ⇒ 系统默认转场），
     这是**已知的注册时序风险**，需要单独修（不是在效果层调参）。
2. **首帧**：点击瞬间应与书架封面逐位重合，不跳、不闪阅读页。
3. **翻折形态**：过程中应看到**梯形**、且**左低右高**（自由边比书脊高）、投影可以"扑出"书脸盒子
   压在书架上（这是自算透视的正常表现）。
4. **内容页**：封面底下露出的应始终是**真阅读器**（同一份、不换图、不淡入），随之长大到整屏。
5. **返回**：阅读器从最大开始与封面一起缩回；**不得**出现"全屏阅读器瞬间变半屏/文字瞬间消失"。
6. **手势返回**：右滑跟手；手指一碰正文**不应**立刻消失；松手 <0.85 落位、>0.85 弹回。
7. **极速连打**：点进→立刻返回→再点进，不卡死、不黑屏。

若第 3 条方向反了（明显往屏幕里翻、左高右低）⇒ 只改 `UiMotion.LT_FLIP_ANGLE` 的**符号**
（一个字符），其余不动。若落位后左侧残留一条封面竖条/镜像背面 ⇒ 恢复封面末段淡出
（`LT_FADE_DELAY` / `LT_FADE_DUR` 已有令牌，旧版做法）。

## 5 回退

| 回退粒度 | 做法 |
|---|---|
| 整体关闭一镜到底 | `UiMotion.LONGTAKE_ENABLED = false`（点击侧旁路，回到系统 EXPLODE 转场） |
| 只关「起手/收手」 | `UiMotion.LT_LIFT_SCALE = 1`、`LT_LIFT_Y = 0`（影子与放大回中性），其余不动 |
| 关掉封面白底 | `UiMotion.LT_COVER_BACK_COLOR` 换成 `Color.Transparent`（回到旧的"半透明封面"） |
| 回到旧 fork 效果层 | `git checkout` 本文件的旧版（当前 fork 目录**尚未提交**，见下） |
| 关掉取证日志 | `UiMotion.LT_BOOK_LOG = false` |

⚠️ **`entry/src/main/ets/common/ezlt/` 整个目录尚未纳入 git**（`git status` 显示 `??`）⇒
现在没有可回退的检查点，建议尽快提交一次。

## 5.1 2026-10-02 晚 · 第二轮（用户真机反馈 4 条）

| # | 用户反馈 | 处理 | 依据 |
|---|---|---|---|
| 1 | 「起飞的太突兀，没有那种点的那本书真的飞起来展开的感觉」 | 新增**起手相位**（`LT_LIFT_*`，200ms）：书先被"拿起来"——向上抬 18vp、放大 9%、影子从 10/4 张到 34/22（离地感）、封面 120ms 起开始掀；返回末段 200ms **收手**（放回书架，落位即平放） | 用户口述；影子/位移是"离地"的通用视觉语言 |
| 2 | 「封面一开始是半透明，遮不住底下的内容层」「放大到一半才不透明」 | ① 封面平面内垫**不透明白底**（`LT_COVER_BACK_COLOR`，与封面画自身白底同色），随封面一起旋转；② **真正的根因见下条**（系统 EXPLODE 的整页淡入） | 像素量测：飞行封面压在阅读器白页上的取样（214,142,143）比书架原生封面（245,145,145）暗且去饱和 ⇒ 快照位图带 alpha；而"放到一半才不透明"只能用**整页淡入**解释 |
| 3 | 「返回：屏幕闪一下就到书架了，慢放能看到有个缩放，但太快看不清」 | **根因：NavDestination 自带的 `systemTransition(EXPLODE)` 与 Navigation 的 `customNavContentTransition` 同时在跑**。EXPLODE 比我们的 720ms 短得多且结束更早 ⇒ push 时整页被淡入（= 上条"半透明"）、pop 时整页被缩放淡出（= 这一条"闪 + 缩放 + 太快"）。**修复**：一镜到底分支改用 `NavigationSystemTransitionType.NONE`（SDK 原文 "No system transition animation"，`nav_destination.d.ts:122-131`，@since 14）；非一镜到底入口仍走 `T_READER`(EXPLODE)，零回归 | 真机日志：框架 `ReaderPage3 transition finish` 出现在 push 后 **385ms**、pop 后 **586ms**，早于我们自己的 `enter-end`(628ms) / `pop-end`(726ms)；两条 `transition start … isCustomAnimation: 1` 期间系统转场线仍在打印 |
| 4 | 「打开和返回都应从点击的书籍位置」 | 位置/尺寸本来就逐位重合（日志 `t0=(24.59,197.33)`、`clipH0=521.48`、`s0=0.1534` ⇒ 首帧 = 60×80vp，与书架封面一致）；本轮**修掉圆角单位 bug**：`cornerRadius` 官方语义是 **vp**（官方 `radius = cornerRadius / initScale` 直接进 `.borderRadius()`），旧代码多乘了一次 `px2vp` ⇒ 首帧圆角只有 1.185vp（应为 4vp）。另外 EXPLODE 被关掉后，首帧不再被系统缩放/淡入偏移，起点也才真正逐位 | 官方 `LongTakeSession.initParams` + 日志 `r0=1.185` |

### 5.2 若返回仍"看不到动画"，按此顺序排查（每条都有判据）

1. 日志里有没有 `probe pop-start` / `pop-end`？没有 ⇒ 该次 POP 没走自定义转场（注册时序）。
2. 有的情况下看两个时间戳差值：≈720ms ⇒ 我们的编排确实在跑。
3. `ReaderPage3 transition finish` 是否与 `pop-end` **对齐**？对齐 = 系统转场已让位（NONE 生效）；
   若仍早于 `pop-end` ⇒ 还有别的转场在叠加。
4. 若编排在跑、系统转场也关了但屏幕没动 ⇒ 嫌疑是**阅读器独立 surface 在 POP 期间不跟随祖先变换**
   （push 已由用户截图证明是跟随的：`screenshots/lt-v3/f37.png` 里阅读器页确实被缩小了）。
   届时的对策是把"内容页"在返回期间换成**静态图**（页面底色/材质，`LT_PAGE_BG_KEY/IMG_KEY`
   已经在发布），即"飞行层只飞图片"的老方案，代价是返回期间的正文不是活的。


### 5.4 2026-10-03 · 第三轮（v4：几何算法扶正 + 返回与进场完全镜像）

用户反馈两条：「关闭回落没有打开时好，你对比一下参数」+「书架越往下的书，回落时对不齐、遮不住原位那本书」。

**（1）"越往下越明显"是可以算出来的 —— 旧版几何有二次项**

v3 的飞行盒高度 = `clipH(u)·s(u)`（缩放 × 书脸高）⇒ 是 u 的**二次函数**，底边为

```
bottom(u) = (ty0 + cardH) + (490.95 − ty0)·u + 272.9·u²      （vp；系数由本机 391.11×843.85 窗口推出）
```

⇒ `ty0 > 490.95vp` 时底边**先上漂再回落**。对应用户书架实测槽位：

| 书 | ty0(vp) | 最大露出（原位封面下缘） |
|---|---|---|
| 第1本 | 197 | 0（恒遮住） |
| 第2本 | 417 | 0 |
| 第3本 | 526 | ≈1vp（3px，几乎看不出） |
| 第4本 | 636 | **≈19vp（65px，明显）** |

⇒ 与用户"上面几本很好、越往下越明显"逐本吻合。

**修法（v4）**：盒子的四条边**各自单调插值**，不再用"缩放×书脸高"合成：

```
x(u)=lerp(tx0, 0, u)      y(u)=lerp(ty0, 0, u)
w(u)=lerp(cardW, winW, u) h(u)=lerp(cardH, winH, u)
```
四条边均单调 ⇒ 飞行中的书**恒包含**被点击那本书的矩形、且恒在窗内 ⇒ 任意位置都遮得住（数学保证，不依赖参数）。
盒内内容按 `bookScale = w/winW` **等比**缩放（阅读器不拉伸）；缩放后内容高 `winH·s` 与盒高 `h` 是两条直线、在 u=1 相交
⇒ `winH·s ≥ h` 恒成立 ⇒ 盒内永远被内容页填满，不会漏出书架。

**（2）返回手感差的参数根因：两条曲线不是一对**

| 量 | 进场 | 返回（旧） | 返回（现在） |
|---|---|---|---|
| 主曲线 | `EaseInOut` = CubicBezier(0.42,0,0.58,1)「低速开始和结束」 | `FastOutSlowIn` = CubicBezier(0.4,0,0.2,1)「标准曲线」= **起步就是快的** | **EaseInOut**（与进场同） |
| 总时长 | 620ms | 720ms | 720ms |
| 翻折窗口 | `[LT_FLIP_DELAY, LT_ENTER_DUR]` = [120,620] | `[240,720]` | **镜像** `[100,600]` |
| 起手/收手 | `[0, LT_LIFT_DUR]` = [0,200] | `[520,720]` | 镜像 `[520,720]` ✓ |

⇒ 现在 **返回 = 进场的时间镜像**（同曲线、同窗口结构），"倒放"不再只是口号。
证据：官方文档 documentId `API参考/ArkUI_方舟UI框架/ArkTS组件/公共定义/枚举说明/ts-appendix-enums`
（`EaseInOut` 4 = CubicBezier(0.42,0,0.58,1)；`FastOutSlowIn` 5 = CubicBezier(0.4,0,0.2,1)）。

⚠️ v4 新增的观察点：盒子的 `width/height` 是**布局属性**（旧版只动仿射属性 + clip）。
若真机上出现掉帧，改回"纯仿射"的等价变体（保留 v3 结构、只给 clipH 换成补偿曲线）——先看真机再决定。

### 5.5 v4.1 修正：**封面绝不能放进 clip 层**（v4 引入的回归）

v4 重构时把 `.clip(true)` 挂在了整个书盒上，而封面（绕左缘旋转的平面）就在盒内
⇒ **强透视下"扑出盒外"的斜边被裁掉**，剩下的盒内部分看起来就是矩形
（用户 2026-10-03："翻页变成矩形了，没有梯形透视了"）。

正确结构（= 本文 §2 的"两个同盒图层"）：

```
书盒 Stack（width=bookW, height=bookH, translate, 起手 scale）   ← ⛔ 不 clip
 ├─ 裁切盒 Stack（width=bookW, height=bookH, borderRadius, clip(true)）   ← 只裁内容
 │   └─ 内容层 Stack（width=winW, height=winH, scale=bookScale）  ← 固定整窗尺寸，不重排
 └─ 封面 Stack（width=bookW, height=bookH, borderRadius, rotate, shadow）  ← 兄弟，不裁
```

这条教训早在 `longtake-handoff-2026-09-30.md:93` 写过（「封面层是 clip 层的**兄弟**……
放进 clip 层会被切掉 3D 感」），v4 重构时被踩，记录在案以免再犯。
⚠️ 另注：`width/height` **后写的会覆盖先写的** ⇒ 裁切盒与"整窗内容层"必须是**两层**
（写在一层上会让阅读器按书脸尺寸重排，内容会抖）。

### 5.6 2026-10-04 修正：**"起手"效果会残留到阅读态**（阅读器顶栏溢出）

用户反馈：「阅读器里面顶部的四圆角组件比例都变了，甚至右侧都溢出了」。

**根因（本 fork 引入，阅读器自身代码零改动）**：起手的放大/抬升直接挂在"书的整层"上，
而 `lift` 只在**返回**末段才归零 ⇒ **进场结束后 `lift` 一直是 1**，阅读态被整体
`×1.09` 并上移 `18vp`。对得上现象：

```
顶栏胶囊 = ReaderPage3.ets:4763 `.width('90%')`（居中悬浮）
  正常：[19.56, 371.55] vp（= 屏幕 391.11 的 90%，两侧各留 19.56vp）
  被 ×1.09 后：[21.3, 405.0] vp  ⇒ 右边超出屏幕 391.11 约 13.9vp = 47px  ← 用户看到的"右侧溢出"
  （锚点在左上角 ⇒ 只会向右/向下膨胀；同时整体上移 18vp ⇒ 顶部比例也不对）
```

**修法（双保险，让阅读态在数学上不可能被影响）**
1. 进场末段把 `lift` 收回到 0（`[LT_ENTER_DUR - LT_LIFT_DUR, LT_ENTER_DUR]`）；
2. 新增 **"离地权重"** `liftEffect() = lift × (1 - bookScale) / (1 - s0)`：
   书铺满整窗（`bookScale = 1`，即阅读态）⇒ 权重 0；书缩到卡片大小 ⇒ 权重 1。
   缩放/抬升/影子三处一律改用 `liftEffect()` ⇒ **不再依赖"记得把 lift 收回"**。

> ⚠️ **2026-10-05 更正**：上面第 1 条（进场末段收回 `lift`）**已删除**。
> 有了离地权重，"阅读态干净"已经自动成立；而那段收回等于在书还在长大的中后段
> 又把它往回缩 9%/回沉 18vp，与主飞行**反相叠加** ⇒ 用户反馈的"中间不够丝滑"。
> 现在只有**返回**保留末段收回（它是落点精确的必要条件：pop 末段 `bookScale → s0`
> 会让权重 → 1，必须靠 lift→0 把它归零）。

### 5.8 2026-10-05：进场"中间不够丝滑"的两处低风险修正

1. **删掉进场的"起手收回"**（见上）；起手效果改为随书长大**单调衰减**（一条连续曲线）。
2. **书盒不再参与尺寸动画**：`CardLongTakeDelegate` 的书盒层由 `width(bookW).height(bookH)`
   改成 `width('100%').height('100%')` + 平移 —— 两个子节点（内容裁切盒 / 封面）本来就
   显式摆在 (0,0)，几何**零变化**；但每帧需要重排版的节点从 3 个降到 2 个。
   依据：官方《ArkUI术语》仿射属性条目「变更仿射属性不会触发测量布局，性能开销低于布局属性变更」。
   （⚠️ 内容裁切盒与封面的尺寸**必须**继续用布局属性：裁切盒的尺寸决定"书脸"可见范围；
   封面盒的尺寸决定 3D 透视——换成非等比缩放会把梯形透视 shear 掉，这是旧 fork 的老坑。）

**待验证（未实施，需要真机判断是"掉帧"还是"节奏"）**：
- `LT_ENTER_CURVE` A/B：`EaseInOut` → `Sharp`（0.33,0,0.67,1，中段速度更平）；
- `LT_FLIP_DELAY` 120 → 80~100ms（让"抬起"与"翻开"叠得更紧，减少两拍感）；
- 起手幅度收敛（`LT_LIFT_Y` 18→12、`LT_LIFT_SCALE` 1.09→1.06、影子 34/22→28/17）；
- **封面影子逐帧变化**（radius 10→34、offsetY 4→22）会让每帧重录渲染节点 ——
  若实测是掉帧，优先把它改成恒定或"恒定影子 + 透明度交叉"。
  设备帧率实测工具待确认（2026-10-05 设备曾从 hdc 掉线）。

**排查该问题的方法（下次直接照做）**：
`git diff --stat HEAD -- entry/src/main/ets/pages/view/Reader` → **零改动** ⇒
问题一定在包住阅读器的那层（fork 的 delegate），不要在阅读器内部找。

**真机验证（设备已连）**：`hdc shell uitest dumpLayout -p /data/local/tmp/lt.json` 后
`hdc file recv` 拉回来，在阅读器里量顶栏胶囊：修好后应是
`width = 1188px`、`x ∈ [66, 1254]`（屏幕 1320 宽）；若仍是 `x 到 1367` 就是没生效。

### 5.7 2026-10-04 深夜：快速开关偶发「纯黑阅读器」——定位 + 三处修复

用户：「打开→关闭→快速再打开，第二次打开会进入一个纯黑阅读器（顶部/底部栏都在，正文全黑），
返回又回到书架」。日志：`C:\Users\Administrator\Downloads\2.md`（20 次打开 / 23121 行）。

**定位（可复算）：** 把 20 次 `EZLT probe enter-start` 与阅读引擎的页面创建
`CreatePage ewp_dfx CreatePage`（EWP = ReaderKit 的渲染进程）按时间对齐，
**有 4 次打开从头到尾没有对应的 EWP 页面创建**（无 `CreatePage` / 无 `render end`）：

| 打开时刻 | 该次打开的 EWP 页面 | 判定 |
|---|---|---|
| 01:49:17.278 | **缺** | 黑（直到下次打开才恢复） |
| 01:49:18.941 | **缺** | 黑 |
| 01:49:31.699 | **缺** | 黑 |
| 01:49:34.356 | **缺**（下一次 36.361 已属于第三次打开） | 黑 ← 用户这次 |

⇒ 结论：XComponent 的 RS surface 建了、`InteractiveNapi::OnSurfaceCreated` 也调了，
但**引擎侧从没为这个页面开渲染实例** ⇒ 正文区没人画 ⇒ 黑。
四次命中的共同点：**新阅读页是在"上一次返回动画还没跑完"时创建的**
（例：33.901 `pop-start` → 34.356 `enter-start`，落在 720ms 返回动画的第 455ms）。

**同一段日志还暴露了我们自己的两个确定性缺陷：**

| 框架日志 | 次数 | 我们的根因 |
|---|---|---|
| `not support to finish custom animation more than once` | **35** | 被顶掉的旧动画在 `onFinish` 里**照样**调 `finishTransition()` |
| `custom transition is invalid, do default animation` | **5** | `delegate.onDisAppear` 用 `session.getNavDestinationId()` 注销 —— 但 session 被所有阅读页共用，此时它已指向**新页面** ⇒ **把新页面的转场注册删掉了**，返回因此退化成系统默认转场 |

**三处修复：**

1. `LongTakeSession.registeredIds` + `unregisterOldestRegistered()`：注销按**注册顺序 FIFO 出队**，
   不再拿"当前 id"乱删（销毁顺序在实践中等于创建顺序）；
2. `finishTransition()` 收进 `animationCount` 判据内：**只有当前那条动画有权结束转场**；
3. 点击侧「转场闸」：`UiMotion.LT_FLAG_TRANSITIONING`（session 在进/出动画起止与手势起止维护）
   + `LT_CLICK_GUARD_MS=280`，`BookInfos` / `BookInfoGrids` 的 `openReaderWhenIdle()`——
   **转场进行中点书 ⇒ 等转场收尾后再 push**，让新阅读页不在旧页面的转场窗口内创建。
   （上一代自研实现的 `ltArmReleasedAt` 冷却闸是同一思路，那次也是真机证伪链逼出来的。）

**如何验证修好了**（重跑同样的快速开关，抓两条）：
```powershell
hdc shell hilog | Select-String "CreatePage ewp_dfx|not support to finish custom|custom transition is invalid|probe enter-start"
```
① 每次 `probe enter-start` 后面都应紧跟一条 `CreatePage`（不再缺号）；
② `not support to finish custom animation more than once` 与 `custom transition is invalid` 都应**归零**。

### 5.9 2026-10-05：起飞首帧圆角 = 书架封面当前形状（方案 A，用户选定）

**冲突背景**：2026-10-04 另一位 agent 把书架封面圆角改成"书脊式不对称"
（`CoverSource.coverCorners(w)`：内置封面 SVG 画布 90 宽、左上/左下 4、右上/右下 8，按显示宽度等比）。
一镜到底原来用**统一圆角**（`generateLongTakeParam` 的 `cornerRadius` 一个数）⇒ 首帧圆角对不上。

**实现（A）**：
- 点击侧（`BookInfos` 列表 60 / `BookInfoGrids` 宫格 100）在 `onClick` 里
  `AppStorage.setOrCreate(UiMotion.LT_COVER_CORNERS_KEY, coverCorners(宽度))` —— **与给
  `Image.borderRadius(...)` 的是同一个调用同一个值**，永不漂移；
- session 侧 `applyShelfCorners()` 读回来（`Length → number` 收窄，组件级 `BorderRadiuses`
  的四角类型是 `Length`，见 SDK `component/units.d.ts:1011`），存成 `cornerTL/TR/BR/BL`；
- 新增**一个**进度量 `radiusProgress`（1 = 书架封面原样，0 = 直角），进/出/手势三处只驱动它；
  Delegate 用 `coverCornersNow() = 四角 × radiusProgress` 同时喂给**内容裁切盒**和**封面盒**
  ⇒ 四角形状全程与书架封面一致，只是整体收/放；
- 返回在 `preBackAnimation()` 里**再取一次**（宫格/列表切换、封面宽度变化都能对上）。

**验证**：`devecocli build --modules entry` → BUILD SUCCESSFUL；编译产物核对
`BookInfos.ts:354 / :458`、`BookInfoGrids.ts:372 / :482`（写与用同值）、
`LongTakeSession.ts:203-221`（读+收窄）、`CardLongTakeDelegate.ts:225 / :315`（两处都用）。

### 5.10 2026-11-07：「点击后滞涩」根因不在动画层（已修，§5.8 待验证项就此了结）

**一句话**：点书后书僵约半秒才起飞，元凶是 `ReaderPage3.startPlay` 链上的
`BookNormalizer.ensure()`——对正常 txt **每次打开**都同步读整本书 + 解码 + 全文切章来判定
"不用转译"，判定完却不落盘 ⇒ 结论无记忆、每次重付；主线程被静默占住约 420~500ms
（真机日志 2026-11-07 00:31，4/4 轮：框架 `transition start` → `EZLT probe enter-start`
空窗，且与 normalize 完成时刻仅差 9~17ms）⇒ 转场回调被排队推迟。动画本身经真机验收
无问题——§5.8 那句"需要真机判断是**掉帧**还是**节奏**"，答案是"**都不是**"：
进场时长实测 620/619/603ms ≈ 配置值（宏观不缺帧），冻结去掉后用户读感「非常丝滑」。
⇒ **B 阶段（曲线/起手/翻折延迟打磨）取消，`LT_*` 令牌一律未动**；
`LT_BOOK_LOG` 探针已置回 false（再抓日志改回 true 即可）。

**修复（两笔，均可独立 revert，均在 `BookNormalizer.ets`）**：
- `350837a`（A1 记账）：「无需转译」结论按源文件指纹（id_size_mtime_算法版本，
  与转译版缓存同一把钥匙）记进**进程内 Map + 侧挂标记文件** `<指纹>.nonormal`
  ⇒ 第二次打开起跳过全文读取，冷启动首开也命中；
- `9fe4d2f`（A3 采样）：首开判定改**从头按 512KB 块顺序采样**，累计文本凑够
  `MIN_CHAPTERS` 个章名行即提前收工（判据与全量扫描同一条，结论只会提前不会错）；
  约 2MB 内定不了论 ⇒ 回落全量路径（行为与改动前逐位一致）。

**已知边界**：章名极稀疏 / 零章名的书，首开仍可能有一次停顿（采样不定论 → 全量路径），
之后转译缓存 / 记账命中，不再复现。

## 6 官方契约层（原样保留，勿动）

`ezCustomTransition.ets` / `CustomNavigationUtils.ets` / `WindowUtils.ets` / `Options.ets` /
`ComponentAttrUtils.ets` / `Constants/` 与官方 v1.3.0 **逐字节相同**
（官方原版已存 `docs/ref/ezcustomtransition-v1.3.0-official/`，可 diff）。官方库本身
**没有任何 3D 旋转**，只有"卡片等比放大 + 交叉淡化 250ms"；它给我们的是
Navigation 路由协议 / 手势返回 / `enabled` 打断闸 / `timeout` 保底 —— 这些才是 fork 的理由。
