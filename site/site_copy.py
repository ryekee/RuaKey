"""New marketing copy: English source, with independently written localizations."""
# Tuples follow English, Simplified Chinese, Traditional Chinese, Japanese.
COPY = [
('Skip to content','跳转到内容','跳轉到內容','本文へスキップ'),
('Footer navigation','底部导航','底部導覽','フッターナビゲーション'),
('Main navigation','主导航','主導覽','メインナビゲーション'),
('Product preview','产品演示','產品示範','製品プレビュー'),
('Changelog','更新日志','更新日誌','更新履歴'),
('FAQs','常见问题','常見問題','よくある質問'),
('Pause or resume demo','暂停或恢复演示','暫停或恢復示範','プレビューを一時停止・再開'),
('Demo date range','演示日期范围','示範日期範圍','プレビューの表示期間'),
('7 days','7 天','7 天','7 日間'),
('data-today="Today"','data-today="今日"','data-today="今日"','data-today="今日"'),
('Paused','已暂停','已暫停','一時停止中'),
('A private dashboard for your keyboard habits. Keystrokes, rhythm, and the boards you love. All on your Mac.','击键、节奏，还有你喜欢的每一把键盘。一块了解输入习惯的私人仪表盘，数据都留在你的 Mac 上。','擊鍵、節奏，還有你喜歡的每一把鍵盤。一塊了解輸入習慣的私人儀表板，資料都留在你的 Mac 上。','打鍵数も、リズムも、お気に入りのキーボードも。タイピングの習慣が見える、自分だけのダッシュボード。すべては Mac の中に。'),
('<span>Free</span>','<span>免费</span>','<span>免費</span>','<span>無料</span>'),
('<span>Apple silicon</span>','<span>Apple 芯片</span>','<span>Apple 晶片</span>','<span>Apple シリコン</span>'),
('Your keyboard.<br>A little more understood.','你的键盘。<br>你的输入习惯。','你的鍵盤。<br>你的輸入習慣。','いつものキーボードを、<br>もう少し深く知る。'),
('Every key has a story.','常用的键，一眼可见。','常用的鍵，一眼可見。','よく使うキーが、ひと目で。'),
('See your most-used keys and busiest hours. Find the patterns in your everyday typing, across five keyboard layouts.','哪些键用得最多，什么时段最忙？用热力图看看自己的日常输入，支持五种键盘配列。','哪些鍵用得最多，什麼時段最忙？用熱力圖看看自己的日常輸入，支援五種鍵盤配列。','よく使うキーと、よく打つ時間帯。日々のタイピングの傾向を、5種類のキーボード配列で確認できます。'),
('A glance, not a distraction.','瞄一眼，就够了。','瞄一眼，就夠了。','ひと目でわかる、小さな HUD。'),
('Your speed, your running total, and a cat that keeps pace. A small floating HUD, with just the parts you want to see.','实时速度、累计击键，还有一只跟上手速的猫。小小的悬浮面板，只留下你想看的部分。','即時速度、累計擊鍵，還有一隻跟上手速的貓。小小的浮動面板，只留下你想看的部分。','速度、累計打鍵数、そしてタイピングに合わせて動く猫。見たいものだけを選べる、小さなフローティングパネルです。'),
('A few good questions','你可能想知道','你可能想知道','よくある質問'),
('The latest additions, improvements, and fixes.','新功能、改进与修复，都记在这里。','新功能、改進與修復，都記在這裡。','新機能、改善、修正のお知らせ。'),
('All releases on GitHub','在 GitHub 查看全部版本','在 GitHub 查看全部版本','GitHub ですべてのリリースを見る'),
('Every keyboard.<br>Its own stats.','每把键盘，<br>分别统计。','每把鍵盤，<br>分別統計。','キーボード別に、<br>記録。'),
('Apps, rhythm<br>&amp; mouse.','应用、节奏<br>与鼠标。','應用、節奏<br>與滑鼠。','アプリ、リズム、<br>マウス。'),
('A native app.<br>In your menu bar.','原生 App，<br>常驻菜单栏。','原生 App，<br>常駐選單列。','Mac ネイティブ。<br>メニューバー常駐。'),
('All on your Mac.<br>No tracking.','数据留在本机，<br>没有追踪。','資料留在本機，<br>沒有追蹤。','データは Mac 内。<br>アクセス解析なし。'),
('Counts only.<br>No words recorded.','只统计次数，<br>不记录内容。','只統計次數，<br>不記錄內容。','回数だけを集計。<br>言葉は記録なし。'),
('Only app updates<br>go online.','仅应用更新<br>会联网。','僅應用程式更新<br>會連線。','ネット接続は<br>アプリの更新だけ。'),
]

LABELS = {
 'en': {'new':'New','fixed':'Fixed','improved':'Improved','latest':'Latest release','release':'View release on GitHub'},
 'zh-Hans': {'new':'新增','fixed':'修复','improved':'改进','latest':'最新版本','release':'在 GitHub 查看此版本'},
 'zh-Hant': {'new':'新增','fixed':'修復','improved':'改進','latest':'最新版本','release':'在 GitHub 查看此版本'},
 'ja': {'new':'新機能','fixed':'修正','improved':'改善','latest':'最新バージョン','release':'GitHub でリリースを見る'},
}
TITLES = {
 '1.2.0': ['Your history, wherever you go.','换了时区，历史记录不变。','換了時區，歷史記錄不變。','時差があっても、履歴はそのまま。'],
 '1.1.1': ['A brief look back.','用 Brief 回顾上一段输入。','用 Brief 回顧上一段輸入。','Brief で、直前の入力を振り返る。'],
 '1.1.0': ['One keyboard, one identity.','同一把键盘，同一份统计。','同一把鍵盤，同一份統計。','同じキーボードの記録を、ひとつに。'],
}
LANGS = ['en', 'zh-Hans', 'zh-Hant', 'ja']

# Privacy wording includes update downloads and daily per-key aggregation.
COPY.extend([
    ('Yes. Your statistics stay on your Mac and are never uploaded. The only network connection is for checking and downloading app updates. Automatic checks can be turned off in Settings.', '是的。统计数据留在你的 Mac 上，从不上传。唯一的联网用途是检查和下载应用更新，自动检查可以在设置里关闭。', '是的。統計資料留在你的 Mac 上，從不上傳。唯一的連線用途是檢查和下載應用程式更新，自動檢查可以在設定裡關閉。', 'はい。統計は Mac に保存され、アップロードされません。ネット接続はアプリの更新確認とダウンロードに限られます。自動確認は設定でオフにできます。'),
])
