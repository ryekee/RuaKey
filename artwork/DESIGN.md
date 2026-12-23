# RuaKey Design System — v3.1

> 这份文档取代旧版 DESIGN.md。底色与字体延续初版精神（深色终端 + Departure Mono），
> 但把所有"凭感觉"的规则收敛成可执行的 token：色彩语义双轨制、4pt 间距 scale、9 级字号、
> 13 种图表模板、现代化交互。token 源真 = `tokens.css`，与 Swift 端 `RKColor / RKFont / RKCharts / RKComponents / RKChartsRadial` 一一对应。

---

## 0. 产品定位

RuaKey 是一款原生 macOS 工具，统计键盘使用、击键量、打字节奏与设备分布。

**视觉方向：Retro Computing + Mechanical Keyboard + Instrument Panel**

不是游戏，不是赛博朋克，不是卡通，不是可爱风。

灵感来源：IBM 终端、DOS 工具、HHKB 配置软件、机械键盘发烧友工具、老工作站诊断面板、复古开发者工具。

**v3.1 的演进**：保留"终端味"（深色、等宽、克制的辉光），但叠加现代 mac App 的呼吸感 —— 12px 圆角卡片、清晰的层次、克制的动效。从"静态报表"升级为"可对话的仪表盘"。

### 核心设计原则

1. **颜色即语义** —— 每个色相在全 App 只有一个含义。看到 sapphire 就是鼠标，看到 green 就是"正在发生"。任何页面都不许给颜色赋予临时含义。
2. **数字压住标签** —— 数据用 Departure Mono 大号 + 域色；标签、轴、说明永远小号灰色。视觉重量 = 信息重要度。
3. **疏朗的终端** —— 信息密度服从清晰度。4pt 网格取疏朗档，让仪表盘可呼吸。

### 核心约束

> 把 RuaKey 当成一群"既是前 Apple 工程师、又是机械键盘发烧友"的人做出来的。
> 每一屏都把信息密度、清晰度、精确度放在装饰之上。

---

## 1. 色彩 · 双轨制

> 初版的问题：green 同时表示 峰值 / 记录 / live / 滚动 / streak / best；amber 既是品牌又是数据填充。
> v3.1 把颜色分成两条互不越界的轨道。

底色与字体延续 **Catppuccin Mocha**（强制深色，不跟随系统）。

### 背景四层 + 文本三级

```text
--bg-well      #11111B   凹陷面：仪表槽、输入框、图表深底、进度条轨道
--bg-base      #181825   窗口底
--bg-panel     #1E1E2E   卡片（hover 抬至 #232336）
--bg-elevated  #313244   选中态 / 键帽面 / tooltip 底
--bg-popover   #24243A   浮层（菜单、popover、settings 窗口）

--text-1  #CDD6F4   主文本、数值
--text-2  #A6ADC8   次文本、标签
--text-3  #7F849C   说明、轴刻度、caption
```

### A 轨 — 数据域色（颜色 = 数据身份，全 App 固定，可填充图表）

```text
--dom-keys    #FAB387  peach     击键（= 品牌强调 accent = 分类序列 cat-1）
--dom-mouse   #74C7EC  sapphire  鼠标点击（= cat-2）
--dom-scroll  #89DCEB  sky       滚动行数 —— 鼠标的亲缘色（初版误用 green，此处修正）
--dom-time    #CBA6F7  mauve     时长 / session / 活跃时间 / Rhythm 页（= cat-3）
```

**分类序列色**（app、设备等离散系列，按序取用，top 5 + Other）：

```text
--cat-1 #FAB387  --cat-2 #74C7EC  --cat-3 #CBA6F7
--cat-4 #F5C2E7  --cat-5 #B4BEFE  --cat-other #585B70（"其他"桶，永远最末）
```

同一 app 在堆叠图、排行、bump 图中颜色一致（按当期排名分配，期内锁定）。

### B 轨 — 状态 / 判断 / 成就（颜色 = 系统状态或好坏，只做小型标记，**绝不填充图表**）

```text
--st-live    #A6E3A1  green   正在发生：listening 灯、LIVE 读数、在线设备、Granted 徽标
--st-paused  #F9E2AF  yellow  暂停 / 需要注意
--st-error   #F38BA8  red     denied / 错误
--st-idle    #7F849C  gray    空闲 / 无数据

--jd-better  #94E2D5  teal    优于基线（仅 ▲ trend 徽标与 delta 文字）
--jd-worse   #EBA0AC  maroon  劣于基线（仅 ▼ trend 徽标与 delta 文字）

--ach-gold   #F9E2AF  yellow  记录 / 达标 / 里程碑（奖杯、记录刻度线、达标徽标、庆祝动效）
```

### 色相所有权（一色相一主人）

| 色相 | 唯一主人 | 允许形态 |
|---|---|---|
| peach | `dom-keys` = accent = cat-1 | 填充 / 大号数字 / UI 选中态 |
| sapphire | `dom-mouse` = cat-2 | 填充 / 数字 |
| sky | `dom-scroll` | 填充 / 数字 |
| mauve | `dom-time` = cat-3 | 填充 / 数字 |
| pink / lavender | cat-4 / cat-5 | 仅序列填充 |
| green | `st-live` 独占 | 仅状态灯 · LIVE 徽标 · 脉冲点 |
| teal | `jd-better` 独占 | 仅 ▲ delta 文字 |
| maroon | `jd-worse` 独占 | 仅 ▼ delta 文字 |
| red | `st-error` 独占 | 状态灯 · 错误文字 |
| yellow ⚠ | `st-paused` ＋ `ach-gold`（全表唯一共享） | 形态互斥：paused 只做窗口状态灯；gold 只做图表注记（★ / 记录刻度线） |
| blue · flamingo · rosewater | 未启用 | 保留给未来新数据域 / 新状态，不得临时取用 |

**两条速记规则：**

1. `B 轨色（green / teal / maroon / yellow / red）永远不出现在柱子、面积、环形的填充里。` 它们出现时一定很小、一定在"说话"（这是状态，这是记录），而不是在"画数据"。
2. `一个色相只有一个语义。` 判断色还遵循"颜色跟随好坏而非增减"：删除率、错误率这类越低越好的指标，下降时显示 `▼ 4%` 用 teal —— 箭头说方向，颜色说好坏。

### 热度 ramp：一条规则替代初版的四条

初版有 heat / keyHeat / amberHeat / gauge 四条 ramp，且把"极高使用"染成 green（与 live 撞义）。v3.1 只剩一条：

> **热度 = 该数据域色相的明度梯度** —— `ramp(domain, t)`：暗底 → 域色 → 近白热。

键盘热力走 peach ramp、鼠标点击热力走 sapphire ramp、session 走 mauve ramp。看色相即知数据域，看明度即知强度。多色温标（蓝→绿→黄→红）废除。空格 / 无数据 = `bg-elevated` 灰格。

---

## 2. 字号层级（9 级）

三族字体各司其职：

- **Departure Mono**（`--font-display`）：只做展示数字与 section 标题。像素字 **< 20px 禁用**。
- **SF Mono**（`--font-mono`）：一切行内数据、坐标轴、表格数值。
- **SF Pro**（`--font-sans`）：正文、设置项、说明。

| Token | 字号 | 字体 | 用途 |
|---|---|---|---|
| `--t-d1` | 44px | Departure | hero 数字（仪表盘首屏唯一） |
| `--t-d2` | 28px | Departure | 卡片主数值（域色 + 微辉光） |
| `--t-d3` | 20px | Departure | section 标题（全大写 +0.05em） |
| `--t-m1` | 14px | SF Mono · 600 | 行内主数据、表格数值 |
| `--t-m2` | 12px | SF Mono | 次级数据、图例、tooltip 主行 |
| `--t-m3` | 10px | SF Mono | 轴刻度、坐标（最小字号，仅图表内） |
| `--t-b1` | 14px | SF Pro | 正文、设置项 |
| `--t-b2` | 13px | SF Pro | 说明、caption（text-3） |
| `--t-l1` | 11px | SF Pro · 600 大写 | 卡片头标签、控件文字（+0.08em） |

整表只有 9 级。新增字号必须先删一级。

### 工具字（9 级 scale 之外，仅原生 App 打包，无 CSS token）

上表三族覆盖所有常规排版。另有一个专用字体只在原生 App 里注册（`RKFont.registerBundledFonts()`），**不进 tokens.css、不参与 9 级 scale**：

| 字体 | PostScript 名 | 唯一用途 |
|---|---|---|
| **Saira Extra Condensed** SemiBold | `SairaExtraCondensed-SemiBold` | 菜单栏窄读数（KPM / 今日总数 / 最后一键）—— 横向极窄空间要塞下更多字符，走 `RKFont.condensed(_:)` / `nsCondensed(_:)` |

窄读数需要窄体时才用 Saira，其余一律回到上表三族；键盘连接图标由 RKIcons 图集提供。

---

## 3. 间距 · 圆角

**4pt 网格，取疏朗档。** 任意间距必须从下面 9 级取，禁止臆造数值。

```text
--sp-1  4px   图标↔文字、徽标内
--sp-2  8px   标签↔数值
--sp-3  12px  同组列表行
--sp-4  16px  卡片 gap · 卡片头↔主体 · 标题↔内容
--sp-5  20px
--sp-6  24px  卡片内边距 · 窗口边距
--sp-7  32px  卡片内大分组
--sp-8  48px  section 之间
--sp-9  64px  页面级留白
```

### 五条铁律

| 场景 | Token |
|---|---|
| 卡片内边距 | `sp-6 · 24` |
| 卡片之间 gap（横竖一致） | `sp-4 · 16` |
| Section 之间 | `sp-8 · 48`（标题→内容 `sp-4`） |
| 卡片头 → 主体 / 主体 → 图表 | `sp-4 · 16` |
| 标签 → 数值 / 数值 → 说明 | `sp-2 · 8` |

### 圆角

```text
--r-1  6px    chip · 键帽面 · 小控件
--r-2  8px    按钮 · 输入框 · 分段控件
--r-3  12px   卡片
--r-4  16px   浮层 · modal · settings 窗口
--r-pill 999  胶囊
```

---

## 4. 卡片与层次

默认卡片 = **Soft Elevated**：

```text
背景 bg-panel · 1px line 描边 · 圆角 r-3(12px)
顶部 1px 内高光（inset-hi）· 微投影（sh-card）
hover：上浮 1px + 投影加深 + 描边转 line-strong（120ms）
```

三档可选：**Flat Terminal**（4px 直角，高密度列表区）/ **Soft Elevated**（全局默认）/ **Layered Glow**（域色渐变描边 + 内辉光，仅 hero / 里程碑卡，每屏 ≤ 1）。

控件统一 hover 态：120ms，颜色趋向 accent。分段控件、ghost 按钮、状态灯、chip、徽标共享同一套 token。

---

## 5. 图表模板库（13 种）

> 初版页页都是柱图 + 进度条。v3.1 按"数据形态 → 图表"选型，覆盖全部数据形态。
> 所有图表自带：十字线 hover、统一 tooltip、480ms 生长动效、域色规则。

| 数据形态 | 首选 | 备选 |
|---|---|---|
| 随时间的量（天 / 小时） | 柱状（圆顶柱 + 均值虚线 + 记录金标） | sparkline |
| 随时间的速率（KPM） | 面积线（描入动效 + 十字线） | 脊线图（多天对比） |
| 构成随时间变化 | 堆叠面积（图例 ↔ 图双向联动） | — |
| 两个域对比 | 双线对比（域色区分序列） | — |
| 排行（top N） | 横向条形（替代清一色进度条） | bump（排名随时间） |
| 占比（≤ 6 类） | 环形（中心读数 + hover 段放大） | 横向条形 |
| 实时读数 vs 上限 | 径向仪表（金刻度 = 记录位） | — |
| 周期节奏（周 × 时 / 24h） | punch card / 径向时钟 | — |
| 多维画像 | 雷达（you 域色面 vs 灰虚线基线） | — |
| 时段区间（session） | 甘特时间轴 | — |
| 长周期密度 | 年历热力（域色 mono ramp） | — |

热力 / 散点等只用域色 mono ramp 上色，绝不引入 B 轨色。

---

## 6. 交互模式

让 App 从"静态报表"变成"可对话的仪表盘"：

- **联动 hover** —— 十字线 + 数据点 + 统一 tooltip（数值 + 坐标 + 多系列对比读数），内建于所有图表。
- **点击下钻** —— 点柱子 → 进入那天 / 那小时明细，面包屑返回，层级切换 240ms 交叉淡入 + 重新生长。
- **拖选区间** —— 在条带上拖动框选时间区间，读数实时累加；全页共用，替代零散的日期切换。
- **数字滚动 + 里程碑** —— 数值变化永远滚动过去（480ms ease-out），不跳变；跨整数里程碑时卡片金边脉冲一次 + 金标徽章，700ms 内结束。
- **页面切换** —— 旧页 120ms 淡出（不位移）→ 新页 240ms 淡入 + 8px 上移，图表随后生长。
- **浮层窗口（Settings）** —— 遮罩 + 12px 圆角窗口 + 弹簧入场；点遮罩 / Esc 关闭。系统级确认弹窗（抹除 / 导出）改为就地展开的内联确认条，更连贯。

### 动效 token

```text
--dur-1  120ms   hover · 按压 · 联动高亮（linear / ease-out）
--dur-2  240ms   页面 / 层级切换 · 展开（ease-out 0.22,1,0.36,1）
--dur-3  480ms   图表生长 · 数字滚动
--ease-spring  按控件配置，见 RKMotion.swift；不作为全局默认
```

原生 App 的已审阅动效以 `RKMotion.swift` 为准：Dashboard 持续速度曲线更新 600ms、数字与柱高 300ms、音包滚动边缘 120ms、破纪录徽章以 240ms 为基准，允许可见回弹。分段控件 220ms 轻弹；HUD 保留原有展开和收起。自绘浮层 180ms、菜单栏展开 260ms、Mouse 指标跨列 260ms 均平滑收束。选中、读数和命中立即生效；减少动态时取消新增位移或缩放。

任何无限循环动画只允许出现在状态灯。入场动效一律"基态即可见、从隐藏 animate 进入"，保证 print / 降级 / reduced-motion 下内容直接呈现。

---

## 7. 品牌人格

品牌标记使用 [像素 R](icon/pixel-r.svg)。默认应用图标沿用黑色键帽与单色印刷。侧栏、菜单栏弹窗和 About 使用独立的桃色 R（#FAB387）。系统菜单栏使用单色模板，暂停和不可用时分别叠加双竖线和斜线。像素造型仅用于品牌位。

RuaKey 是：技术的、精确的、痴迷的、安静的、极客的。

RuaKey 不是：可爱的、卖萌的、玩闹的、奇幻未来的、游戏化的。

用户应当感到：

> 这是一群真正热爱键盘的人，做出来的一款严肃的键盘分析工具。

**隐私边界（贯穿所有页面）**：RuaKey knows how you type, never what you type —— 只统计"敲了多少、敲得多快、在哪个 app"，绝不记录键序、窗口标题、URL 或任何输入内容。鼠标只显示量化后的网格热区，永不显示原始坐标。

### 一律避免

毛玻璃、拟物、大面积渐变、过度阴影、圆润玩具卡、emoji 风图形、彩虹 RGB、游戏仪表盘、无关状态变化的装饰性弹跳。
