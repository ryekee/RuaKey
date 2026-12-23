# Site translations for build.py.
#
# Convention mirrors the app's String Catalogs (CLAUDE.md §3.8): the KEY is the
# exact English source string as it appears in index.template.html; the value is
# the translation. build.py replaces longest-first and asserts every key exists,
# so a template edit that orphans a key fails the build instead of shipping
# half-translated pages.
#
# Deliberately untranslated (terminal feel, same as the app): kpm, OFF/ON-style
# gauge lettering, LIVE/IDLE badges, layout names (Mac/75%/TKL/Alice/HHKB),
# QWERTY, app names, device names, KPM, macOS, DMG, GitHub, Bluetooth/USB.
#
# Tagline is fixed wording (owner-approved, do not touch):
#   en      Knows how you type, never what you type.
#   zh-Hans 见你所键，不窥你所言
#   zh-Hant 見你所鍵，不窺你所言
#   ja      打鍵は見れど、言葉は覗かず

_EM = '<em style="font-style:normal;color:var(--tPrimary)">'
_EM_KEY = '<em style="font-style:normal;color:var(--domKeys)">'

ZH_HANS = {
    # ── structural ──────────────────────────────────────────
    '<html lang="en">': '<html lang="zh-Hans">',
    '<meta property="og:locale" content="en_US">': '<meta property="og:locale" content="zh_CN">',
    '<link rel="canonical" href="https://ruakey.ryek.ee/">': '<link rel="canonical" href="https://ruakey.ryek.ee/zh-hans/">',
    '<meta property="og:url" content="https://ruakey.ryek.ee/">': '<meta property="og:url" content="https://ruakey.ryek.ee/zh-hans/">',
    '<summary aria-label="Language">{{ICON_LANGUAGE}}<span>EN</span><svg class="chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg></summary>': '<summary aria-label="语言">{{ICON_LANGUAGE}}<span>简体</span><svg class="chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg></summary>',
    '<a href="/" lang="en" hreflang="en" class="on" aria-current="true">English</a>': '<a href="/" lang="en" hreflang="en">English</a>',
    '<a href="/zh-hans/" lang="zh-Hans" hreflang="zh-Hans">简体中文</a>': '<a href="/zh-hans/" lang="zh-Hans" hreflang="zh-Hans" class="on" aria-current="true">简体中文</a>',
    # CJK font stacks: keep Departure/SF Mono for Latin, fall back to system CJK.
    "--mono:'SF Mono',ui-monospace,'Menlo','Cascadia Mono',monospace;":
        "--mono:'SF Mono',ui-monospace,'Menlo','Cascadia Mono','PingFang SC','Microsoft YaHei',monospace;",
    "--body:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,'Helvetica Neue',sans-serif;":
        "--body:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,'Helvetica Neue','PingFang SC','Microsoft YaHei',sans-serif;",

    # ── head / meta ─────────────────────────────────────────
    'RuaKey - your private keystroke tracker': 'RuaKey - 你的私人击键统计',
    'RuaKey is a macOS app that counts how much you type and shows it back to you: keys per minute, heat-mapped keys, which apps and which keyboards. It all runs on your Mac and never sees the words.':
        'RuaKey 是一款 macOS 应用，统计你打了多少字，并交还给你：每分钟击键数、按键热力图、最常用的应用与键盘。一切都在你的 Mac 上运行，从不看见你输入的内容。',
    'A macOS dashboard for how much you type, when, and on which keyboard. It runs on your Mac and never sees the words.':
        '一块 macOS 仪表盘：你打了多少、什么时候打、用哪把键盘。它在你的 Mac 上运行，从不看见你输入的内容。',

    # ── nav / footer links ──────────────────────────────────
    'Download': '下载',  # nav button text node (longer Download… keys are replaced first)

    # ── hero ────────────────────────────────────────────────
    'Knows <em>how</em> you type,<br> never what you type.':
        '见你<em>所键</em>，<br>不窥你所言',
    'Download for macOS': '下载 macOS 版',

    # ── app-window mockup (labels reuse the app catalog translations) ──
    'Dashboard': '仪表盘',
    '>Records</span>': '>记录</span>',
    '>Heatmap</span>': '>热力图</span>',
    '>Mouse</span>': '>鼠标</span>',
    '>Apps</span>': '>应用</span>',
    '>Keyboards</span>': '>键盘</span>',
    '>Fingerprint</span>': '>指纹</span>',
    '>Rhythm</span>': '>节奏</span>',
    'Listening': '监听中',
    'today · lifetime': '今日 · 累计',
    'lifetime · records': '累计 · 记录',
    'today · per-key': '今日 · 逐键',
    'today · clicks · scroll': '今日 · 点击 · 滚动',
    'today · per-app': '今日 · 按应用',
    'today · keyboards': '今日 · 键盘',
    'today · typing identity': '今日 · 打字身份',
    'today · when you type': '今日 · 打字时段',
    '>Today<': '>今日<',
    '>Overview<': '>总览<',
    '7-day avg 11,204': '7 日均值 11,204',
    'Live KPM': '实时 KPM',
    'Peak KPM': '峰值 KPM',
    'Delete Rate': '删除率',
    '>Activity<': '>活动<',
    '>Personal bests<': '>个人最佳<',
    'Peak day': '峰值日',
    '>Jun 12<': '>6 月 12 日<',
    'Active streak': '连续活跃',
    ' days</span>': ' 天</span>',
    '>current<': '>当前<',
    'Best delete rate': '最佳删除率',
    '>May 30<': '>5 月 30 日<',
    'Top keyboard': '最常键盘',
    '>1.24M keys<': '>击键 1.24M<',
    'Lifetime': '累计',
    '>keys, all time<': '>击键 · 全部时间<',
    '<span>less</span><div class="ramp"></div><span>more</span>':
        '<span>少</span><div class="ramp"></div><span>多</span>',
    'Clicks &amp; scroll': '点击与滚动',
    'Clicks today': '今日点击',
    '>Scroll<': '>滚动<',
    '<div class="k">Left / Right</div>': '<div class="k">左 / 右</div>',
    'Activity by app': '按应用的活动',
    '>STACKED · TODAY<': '>堆叠 · 今日<',
    '<b>5 apps</b>': '<b>5 个应用</b>',
    'Your keyboards': '你的键盘',
    'Built-in · Apple Internal': '内置 · Apple Internal',
    'peak 132': '峰值 132',
    'peak 148': '峰值 148',
    'peak 96': '峰值 96',
    'Typing identity': '打字身份',
    '>SPEED<': '>速度<',
    '>ACCURACY<': '>精准<',
    '>RHYTHM<': '>节奏<',
    '>REACH<': '>跨距<',
    '>MODS<': '>修饰<',
    '>BALANCE<': '>均衡<',
    'Avg speed <b>': '平均速度 <b>',
    'Delete rate <b>': '删除率 <b>',
    'Left / right <b>': '左 / 右 <b>',
    'Modifier load <b>': '修饰键占比 <b>',
    'Top combo <b>': '最常组合键 <b>',
    'When you type': '打字时段',

    # ── privacy（口径对齐 InfoPlist.xcstrings 的隐私承诺译文）──

    # ── features ────────────────────────────────────────────

    # ── showcase ────────────────────────────────────────────
    '>Per-key · Mac layout<': '>逐键 · Mac 布局<',
    '>Typing by hour<': '>分时打字量<',
    'peak 14:00': '峰值 14:00',
    'pixel cat that runs faster the faster you type': '打字越快跑得越快的像素猫',

    # ── FAQ ─────────────────────────────────────────────────
    'Does RuaKey record what I type?': 'RuaKey 会记录我打了什么吗？',
    "No. It stores " + _EM + "categories</em> of keys (letter, digit, backspace, space, modifier, and so on), bucketed by time and by device. It doesn't keep the actual characters, and it doesn't keep the order you pressed them in. The bar we hold ourselves to: you shouldn't be able to rebuild a word from anything in the database.":
        '不会。它存的是按键的' + _EM + '类别</em>（字母、数字、退格、空格、修饰键等），按时间和设备分桶。既不保留具体字符，也不保留你按键的先后顺序。我们给自己的标准是：不该有人能从数据库里的任何内容重建出一个词。',
    'Is it really all local?': '真的全都在本地吗？',
    'Why does it need Input Monitoring permission?': '为什么需要「输入监听」权限？',
    "Reading keyboard metadata straight from the hardware (through <code>IOHIDManager</code>) is the only way to tell physical keyboards apart by vendor and product ID, and macOS puts that behind the Input Monitoring permission. RuaKey won't quietly fall back to a weaker API that can't see the difference between your boards.":
        '直接从硬件读取键盘元数据（通过 <code>IOHIDManager</code>）是唯一能按厂商与产品 ID 区分物理键盘的办法，而 macOS 把这条路放在「输入监听」权限之后。RuaKey 不会悄悄退回到分不清键盘的弱一级 API。',
    'Why do I have to restart the app after granting permission?': '为什么授权后要重启 app？',
    "That's a macOS rule, not our choice. Permission for this kind of monitoring only kicks in on the next launch. So grant it, quit RuaKey, and open it again.":
        '这是 macOS 的规则，不是我们的选择。这类监听的权限只在下次启动时生效。所以授权后退出 RuaKey，再打开一次。',
    'Is it free?': '免费吗？',
    "Yes, free. Grab the DMG from GitHub Releases and that's it. No account, no license key.":
        '免费。从 GitHub Releases 下载 DMG 就行，没有账号，也没有许可证密钥。',
    'What are the system requirements?': '系统要求是什么？',
    'The latest version requires macOS 15 (Sequoia) or later on a Mac with Apple silicon.':
        '最新版需要搭载 Apple 芯片的 Mac，系统版本为 macOS 15（Sequoia）或更新版本。',
    'How does it tell my keyboards apart?': '它怎么区分我的键盘？',
    'By the hardware IDs each keyboard reports (vendor, product, serial). Your built-in MacBook keyboard, an external mechanical, a split board: each gets its own identity and its own stats. One catch, some KVMs and keyboard-sharing adapters merge boards at the hardware level, and no software can pull them back apart.':
        '靠每把键盘上报的硬件 ID（厂商、产品、序列号）。MacBook 内置键盘、外接机械键盘、分体键盘，各有各的身份、各记各的账。有一个例外：某些 KVM 和键鼠共享器会在硬件层把多把键盘合并成一台，任何软件都无法再拆开。',
    'Can I delete my data?': '我能删除自己的数据吗？',
    'Anytime. Settings has an <code>Erase All</code> action that wipes the local database clean.':
        '随时可以。设置里有<code>抹掉全部数据</code>，一键清空本地数据库。',

    # ── download ────────────────────────────────────────────
    "Get RuaKey. It's free.": '获取 RuaKey，免费。',
    'Find out how much you type, when, and on which keyboard. It all stays on your Mac.':
        '看看你打了多少、什么时候打、用的哪把键盘。这一切都只留在你的 Mac 上。',
    'Download the DMG': '下载 DMG',

    # ── footer ──────────────────────────────────────────────
}

ZH_HANT = {
    # ── structural ──────────────────────────────────────────
    '<html lang="en">': '<html lang="zh-Hant">',
    '<meta property="og:locale" content="en_US">': '<meta property="og:locale" content="zh_TW">',
    '<link rel="canonical" href="https://ruakey.ryek.ee/">': '<link rel="canonical" href="https://ruakey.ryek.ee/zh-hant/">',
    '<meta property="og:url" content="https://ruakey.ryek.ee/">': '<meta property="og:url" content="https://ruakey.ryek.ee/zh-hant/">',
    '<summary aria-label="Language">{{ICON_LANGUAGE}}<span>EN</span><svg class="chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg></summary>': '<summary aria-label="語言">{{ICON_LANGUAGE}}<span>繁體</span><svg class="chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg></summary>',
    '<a href="/" lang="en" hreflang="en" class="on" aria-current="true">English</a>': '<a href="/" lang="en" hreflang="en">English</a>',
    '<a href="/zh-hant/" lang="zh-Hant" hreflang="zh-Hant">繁體中文</a>': '<a href="/zh-hant/" lang="zh-Hant" hreflang="zh-Hant" class="on" aria-current="true">繁體中文</a>',
    "--mono:'SF Mono',ui-monospace,'Menlo','Cascadia Mono',monospace;":
        "--mono:'SF Mono',ui-monospace,'Menlo','Cascadia Mono','PingFang TC','Microsoft JhengHei',monospace;",
    "--body:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,'Helvetica Neue',sans-serif;":
        "--body:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,'Helvetica Neue','PingFang TC','Microsoft JhengHei',sans-serif;",

    # ── head / meta ─────────────────────────────────────────
    'RuaKey - your private keystroke tracker': 'RuaKey - 你的私人擊鍵統計',
    'RuaKey is a macOS app that counts how much you type and shows it back to you: keys per minute, heat-mapped keys, which apps and which keyboards. It all runs on your Mac and never sees the words.':
        'RuaKey 是一款 macOS 應用，統計你打了多少字，並交還給你：每分鐘擊鍵數、按鍵熱力圖、最常用的應用與鍵盤。一切都在你的 Mac 上運行，從不看見你輸入的內容。',
    'A macOS dashboard for how much you type, when, and on which keyboard. It runs on your Mac and never sees the words.':
        '一塊 macOS 儀表板：你打了多少、什麼時候打、用哪把鍵盤。它在你的 Mac 上運行，從不看見你輸入的內容。',

    # ── nav / footer links ──────────────────────────────────
    'Download': '下載',

    # ── hero ────────────────────────────────────────────────
    'Knows <em>how</em> you type,<br> never what you type.':
        '見你<em>所鍵</em>，<br>不窺你所言',
    'Download for macOS': '下載 macOS 版',

    # ── app-window mockup ───────────────────────────────────
    'Dashboard': '儀表板',
    '>Records</span>': '>紀錄</span>',
    '>Heatmap</span>': '>熱力圖</span>',
    '>Mouse</span>': '>滑鼠</span>',
    '>Apps</span>': '>應用</span>',
    '>Keyboards</span>': '>鍵盤</span>',
    '>Fingerprint</span>': '>指紋</span>',
    '>Rhythm</span>': '>節奏</span>',
    'Listening': '監聽中',
    'today · lifetime': '今日 · 累計',
    'lifetime · records': '累計 · 紀錄',
    'today · per-key': '今日 · 逐鍵',
    'today · clicks · scroll': '今日 · 點擊 · 滾動',
    'today · per-app': '今日 · 按應用',
    'today · keyboards': '今日 · 鍵盤',
    'today · typing identity': '今日 · 打字身份',
    'today · when you type': '今日 · 打字時段',
    '>Today<': '>今日<',
    '>Overview<': '>總覽<',
    '7-day avg 11,204': '7 日均值 11,204',
    'Live KPM': '即時 KPM',
    'Peak KPM': '峰值 KPM',
    'Delete Rate': '刪除率',
    '>Activity<': '>活動<',
    '>Personal bests<': '>個人最佳<',
    'Peak day': '峰值日',
    '>Jun 12<': '>6 月 12 日<',
    'Active streak': '連續活躍',
    ' days</span>': ' 天</span>',
    '>current<': '>目前<',
    'Best delete rate': '最佳刪除率',
    '>May 30<': '>5 月 30 日<',
    'Top keyboard': '最常鍵盤',
    '>1.24M keys<': '>擊鍵 1.24M<',
    'Lifetime': '累計',
    '>keys, all time<': '>擊鍵 · 全部時間<',
    '<span>less</span><div class="ramp"></div><span>more</span>':
        '<span>少</span><div class="ramp"></div><span>多</span>',
    'Clicks &amp; scroll': '點擊與滾動',
    'Clicks today': '今日點擊',
    '>Scroll<': '>滾動<',
    '<div class="k">Left / Right</div>': '<div class="k">左 / 右</div>',
    'Activity by app': '按應用的活動',
    '>STACKED · TODAY<': '>堆疊 · 今日<',
    '<b>5 apps</b>': '<b>5 個應用</b>',
    'Your keyboards': '你的鍵盤',
    'Built-in · Apple Internal': '內建 · Apple Internal',
    'peak 132': '峰值 132',
    'peak 148': '峰值 148',
    'peak 96': '峰值 96',
    'Typing identity': '打字身份',
    '>SPEED<': '>速度<',
    '>ACCURACY<': '>精準<',
    '>RHYTHM<': '>節奏<',
    '>REACH<': '>跨距<',
    '>MODS<': '>修飾<',
    '>BALANCE<': '>均衡<',
    'Avg speed <b>': '平均速度 <b>',
    'Delete rate <b>': '刪除率 <b>',
    'Left / right <b>': '左 / 右 <b>',
    'Modifier load <b>': '修飾鍵佔比 <b>',
    'Top combo <b>': '最常組合鍵 <b>',
    'When you type': '打字時段',

    # ── privacy ─────────────────────────────────────────────

    # ── features ────────────────────────────────────────────

    # ── showcase ────────────────────────────────────────────
    '>Per-key · Mac layout<': '>逐鍵 · Mac 佈局<',
    '>Typing by hour<': '>分時打字量<',
    'peak 14:00': '峰值 14:00',
    'pixel cat that runs faster the faster you type': '打字越快跑得越快的像素貓',

    # ── FAQ ─────────────────────────────────────────────────
    'Does RuaKey record what I type?': 'RuaKey 會記錄我打了什麼嗎？',
    "No. It stores " + _EM + "categories</em> of keys (letter, digit, backspace, space, modifier, and so on), bucketed by time and by device. It doesn't keep the actual characters, and it doesn't keep the order you pressed them in. The bar we hold ourselves to: you shouldn't be able to rebuild a word from anything in the database.":
        '不會。它存的是按鍵的' + _EM + '類別</em>（字母、數字、退格、空格、修飾鍵等），按時間和裝置分桶。既不保留具體字元，也不保留你按鍵的先後順序。我們給自己的標準是：不該有人能從資料庫裡的任何內容重建出一個詞。',
    'Is it really all local?': '真的全都在本機嗎？',
    'Why does it need Input Monitoring permission?': '為什麼需要「輸入監控」權限？',
    "Reading keyboard metadata straight from the hardware (through <code>IOHIDManager</code>) is the only way to tell physical keyboards apart by vendor and product ID, and macOS puts that behind the Input Monitoring permission. RuaKey won't quietly fall back to a weaker API that can't see the difference between your boards.":
        '直接從硬體讀取鍵盤中繼資料（透過 <code>IOHIDManager</code>）是唯一能按廠商與產品 ID 區分實體鍵盤的辦法，而 macOS 把這條路放在「輸入監控」權限之後。RuaKey 不會悄悄退回到分不清鍵盤的弱一級 API。',
    'Why do I have to restart the app after granting permission?': '為什麼授權後要重啟 app？',
    "That's a macOS rule, not our choice. Permission for this kind of monitoring only kicks in on the next launch. So grant it, quit RuaKey, and open it again.":
        '這是 macOS 的規則，不是我們的選擇。這類監控的權限只在下次啟動時生效。所以授權後結束 RuaKey，再打開一次。',
    'Is it free?': '免費嗎？',
    "Yes, free. Grab the DMG from GitHub Releases and that's it. No account, no license key.":
        '免費。從 GitHub Releases 下載 DMG 就行，沒有帳號，也沒有授權金鑰。',
    'What are the system requirements?': '系統需求是什麼？',
    'The latest version requires macOS 15 (Sequoia) or later on a Mac with Apple silicon.':
        '最新版需要搭載 Apple 晶片的 Mac，系統版本為 macOS 15（Sequoia）或更新版本。',
    'How does it tell my keyboards apart?': '它怎麼區分我的鍵盤？',
    'By the hardware IDs each keyboard reports (vendor, product, serial). Your built-in MacBook keyboard, an external mechanical, a split board: each gets its own identity and its own stats. One catch, some KVMs and keyboard-sharing adapters merge boards at the hardware level, and no software can pull them back apart.':
        '靠每把鍵盤回報的硬體 ID（廠商、產品、序號）。MacBook 內建鍵盤、外接機械鍵盤、分離式鍵盤，各有各的身份、各記各的帳。有一個例外：某些 KVM 和鍵鼠共享器會在硬體層把多把鍵盤合併成一台，任何軟體都無法再拆開。',
    'Can I delete my data?': '我能刪除自己的資料嗎？',
    'Anytime. Settings has an <code>Erase All</code> action that wipes the local database clean.':
        '隨時可以。設定裡有<code>清除全部資料</code>，一鍵清空本機資料庫。',

    # ── download ────────────────────────────────────────────
    "Get RuaKey. It's free.": '取得 RuaKey，免費。',
    'Find out how much you type, when, and on which keyboard. It all stays on your Mac.':
        '看看你打了多少、什麼時候打、用的哪把鍵盤。這一切都只留在你的 Mac 上。',
    'Download the DMG': '下載 DMG',

    # ── footer ──────────────────────────────────────────────
}

JA = {
    # ── structural ──────────────────────────────────────────
    '<html lang="en">': '<html lang="ja">',
    '<meta property="og:locale" content="en_US">': '<meta property="og:locale" content="ja_JP">',
    '<link rel="canonical" href="https://ruakey.ryek.ee/">': '<link rel="canonical" href="https://ruakey.ryek.ee/ja/">',
    '<meta property="og:url" content="https://ruakey.ryek.ee/">': '<meta property="og:url" content="https://ruakey.ryek.ee/ja/">',
    '<summary aria-label="Language">{{ICON_LANGUAGE}}<span>EN</span><svg class="chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg></summary>': '<summary aria-label="言語">{{ICON_LANGUAGE}}<span>日本語</span><svg class="chevron" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true"><path d="m7 10 5 5 5-5"/></svg></summary>',
    '<a href="/" lang="en" hreflang="en" class="on" aria-current="true">English</a>': '<a href="/" lang="en" hreflang="en">English</a>',
    '<a href="/ja/" lang="ja" hreflang="ja">日本語</a>': '<a href="/ja/" lang="ja" hreflang="ja" class="on" aria-current="true">日本語</a>',
    "--mono:'SF Mono',ui-monospace,'Menlo','Cascadia Mono',monospace;":
        "--mono:'SF Mono',ui-monospace,'Menlo','Cascadia Mono','Hiragino Sans','Hiragino Kaku Gothic ProN','Yu Gothic','Meiryo',monospace;",
    "--body:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,'Helvetica Neue',sans-serif;":
        "--body:-apple-system,BlinkMacSystemFont,'Segoe UI',system-ui,'Helvetica Neue','Hiragino Sans','Hiragino Kaku Gothic ProN','Yu Gothic','Meiryo',sans-serif;",

    # ── head / meta ─────────────────────────────────────────
    'RuaKey - your private keystroke tracker': 'RuaKey - あなただけの打鍵トラッカー',
    'RuaKey is a macOS app that counts how much you type and shows it back to you: keys per minute, heat-mapped keys, which apps and which keyboards. It all runs on your Mac and never sees the words.':
        'RuaKey はタイピング量を数えて手元に返す macOS アプリです。1 分あたりの打鍵数、キーのヒートマップ、よく使うアプリとキーボード。すべてこの Mac の上だけで動き、入力内容を見ることはありません。',
    'A macOS dashboard for how much you type, when, and on which keyboard. It runs on your Mac and never sees the words.':
        'どれだけ打つか、いつ打つか、どのキーボードで打つか。この Mac の上だけで動く macOS ダッシュボード。入力内容は見ません。',

    # ── nav / footer links ──────────────────────────────────
    'Download': 'ダウンロード',

    # ── hero ────────────────────────────────────────────────
    'Knows <em>how</em> you type,<br> never what you type.':
        '<em>打鍵</em>は見れど、<br>言葉は覗かず',
    'Download for macOS': 'macOS 版をダウンロード',

    # ── app-window mockup ───────────────────────────────────
    'Dashboard': 'ダッシュボード',
    '>Records</span>': '>記録</span>',
    '>Heatmap</span>': '>ヒートマップ</span>',
    '>Mouse</span>': '>マウス</span>',
    '>Apps</span>': '>アプリ</span>',
    '>Keyboards</span>': '>キーボード</span>',
    '>Fingerprint</span>': '>指紋</span>',
    '>Rhythm</span>': '>リズム</span>',
    'Listening': 'モニタリング中',
    'today · lifetime': '今日 · 累計',
    'lifetime · records': '累計 · 記録',
    'today · per-key': '今日 · キー別',
    'today · clicks · scroll': '今日 · クリック · スクロール',
    'today · per-app': '今日 · アプリ別',
    'today · keyboards': '今日 · キーボード',
    'today · typing identity': '今日 · 打鍵の個性',
    'today · when you type': '今日 · 時間帯',
    '>Today<': '>今日<',
    '>Overview<': '>概要<',
    '7-day avg 11,204': '7日平均 11,204',
    'Live KPM': 'ライブ KPM',
    'Peak KPM': 'ピーク KPM',
    'Delete Rate': '削除率',
    '>Activity<': '>アクティビティ<',
    '>Personal bests<': '>自己ベスト<',
    'Peak day': 'ピーク日',
    '>Jun 12<': '>6月12日<',
    'Active streak': '連続日数',
    ' days</span>': ' 日</span>',
    '>current<': '>現在<',
    'Best delete rate': 'ベスト削除率',
    '>May 30<': '>5月30日<',
    'Top keyboard': 'トップキーボード',
    '>1.24M keys<': '>1.24M 打鍵<',
    'Lifetime': '累計',
    '>keys, all time<': '>打鍵 · 全期間<',
    '<span>less</span><div class="ramp"></div><span>more</span>':
        '<span>少</span><div class="ramp"></div><span>多</span>',
    'Clicks &amp; scroll': 'クリックとスクロール',
    'Clicks today': '今日のクリック',
    '>Scroll<': '>スクロール<',
    '<div class="k">Left / Right</div>': '<div class="k">左 / 右</div>',
    'Activity by app': 'アプリ別アクティビティ',
    '>STACKED · TODAY<': '>積み上げ · 今日<',
    '<b>5 apps</b>': '<b>5 アプリ</b>',
    'Your keyboards': 'あなたのキーボード',
    'Built-in · Apple Internal': '内蔵 · Apple Internal',
    'peak 132': 'ピーク 132',
    'peak 148': 'ピーク 148',
    'peak 96': 'ピーク 96',
    'Typing identity': '打鍵の個性',
    '>SPEED<': '>スピード<',
    '>ACCURACY<': '>正確性<',
    '>RHYTHM<': '>リズム<',
    '>REACH<': '>リーチ<',
    '>MODS<': '>修飾<',
    '>BALANCE<': '>バランス<',
    'Avg speed <b>': '平均速度 <b>',
    'Delete rate <b>': '削除率 <b>',
    'Left / right <b>': '左 / 右 <b>',
    'Modifier load <b>': '修飾キー負荷 <b>',
    'Top combo <b>': 'トップコンボ <b>',
    'When you type': 'タイピングの時間帯',

    # ── privacy（InfoPlist.xcstrings の訳語と揃える）─────────

    # ── features ────────────────────────────────────────────

    # ── showcase ────────────────────────────────────────────
    '>Per-key · Mac layout<': '>キー別 · Mac 配列<',
    '>Typing by hour<': '>時間帯別の打鍵量<',
    'peak 14:00': 'ピーク 14:00',
    'pixel cat that runs faster the faster you type': '打つほど速く走るピクセルのネコ',

    # ── FAQ ─────────────────────────────────────────────────
    'Does RuaKey record what I type?': 'RuaKey は入力内容を記録しますか？',
    "No. It stores " + _EM + "categories</em> of keys (letter, digit, backspace, space, modifier, and so on), bucketed by time and by device. It doesn't keep the actual characters, and it doesn't keep the order you pressed them in. The bar we hold ourselves to: you shouldn't be able to rebuild a word from anything in the database.":
        '記録しません。保存するのはキーの' + _EM + 'カテゴリ</em>（文字・数字・バックスペース・スペース・修飾キーなど）を時間帯とデバイスで集計したものだけ。実際の文字も、押した順序も残しません。私たちが自らに課している基準は、データベースの中身から単語をひとつも復元できないこと、です。',
    'Is it really all local?': '本当にすべてローカルですか？',
    'Why does it need Input Monitoring permission?': 'なぜ「入力モニタリング」の許可が必要ですか？',
    "Reading keyboard metadata straight from the hardware (through <code>IOHIDManager</code>) is the only way to tell physical keyboards apart by vendor and product ID, and macOS puts that behind the Input Monitoring permission. RuaKey won't quietly fall back to a weaker API that can't see the difference between your boards.":
        'ハードウェアから直接キーボードのメタデータを読む（<code>IOHIDManager</code> 経由）ことだけが、ベンダー ID と製品 ID で物理キーボードを見分ける唯一の方法で、macOS はそれを「入力モニタリング」の許可の内側に置いています。RuaKey は、キーボードの違いが見えない弱い API へ黙って切り替えたりはしません。',
    'Why do I have to restart the app after granting permission?': '許可した後にアプリの再起動が必要なのはなぜですか？',
    "That's a macOS rule, not our choice. Permission for this kind of monitoring only kicks in on the next launch. So grant it, quit RuaKey, and open it again.":
        'これは macOS 側のルールで、こちらの都合ではありません。この種のモニタリング許可は次回の起動から有効になります。許可したら RuaKey を終了して、もう一度開いてください。',
    'Is it free?': '無料ですか？',
    "Yes, free. Grab the DMG from GitHub Releases and that's it. No account, no license key.":
        'はい、無料です。GitHub Releases から DMG を取ってくるだけ。アカウントもライセンスキーもありません。',
    'What are the system requirements?': 'システム要件は？',
    'The latest version requires macOS 15 (Sequoia) or later on a Mac with Apple silicon.':
        '最新版には、Apple シリコン搭載の Mac と macOS 15（Sequoia）以降が必要です。',
    'How does it tell my keyboards apart?': 'どうやってキーボードを見分けるのですか？',
    'By the hardware IDs each keyboard reports (vendor, product, serial). Your built-in MacBook keyboard, an external mechanical, a split board: each gets its own identity and its own stats. One catch, some KVMs and keyboard-sharing adapters merge boards at the hardware level, and no software can pull them back apart.':
        '各キーボードが報告するハードウェア ID（ベンダー・製品・シリアル）で見分けます。MacBook 内蔵キーボードも、外付けメカニカルも、分割キーボードも、それぞれ固有の ID と統計を持ちます。ひとつだけ注意：一部の KVM やキーボード共有アダプタはハードウェアの段階でキーボードを 1 台にまとめてしまい、これはどんなソフトウェアでも元に戻せません。',
    'Can I delete my data?': 'データは削除できますか？',
    'Anytime. Settings has an <code>Erase All</code> action that wipes the local database clean.':
        'いつでもできます。設定の<code>全データを消去</code>で、ローカルのデータベースをまっさらにできます。',

    # ── download ────────────────────────────────────────────
    "Get RuaKey. It's free.": 'RuaKey を、無料で。',
    'Find out how much you type, when, and on which keyboard. It all stays on your Mac.':
        'どれだけ打つか、いつ打つか、どのキーボードで打つか。すべてはあなたの Mac の中だけに残ります。',
    'Download the DMG': 'DMG をダウンロード',

    # ── footer ──────────────────────────────────────────────
}

# subdir → replacement table ("" = English source page at site root)
LOCALES = {
    "": {},
    "zh-hans": ZH_HANS,
    "zh-hant": ZH_HANT,
    "ja": JA,
}
