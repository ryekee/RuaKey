<img src="site/assets/logo-128.png" width="88" alt="RuaKey">

# RuaKey

[English](README.md) · [简体中文](README.zh-Hans.md) · 繁體中文 · [日本語](README.ja.md)

**macOS 本機鍵盤與滑鼠統計**

[**下載 Apple 晶片版**](https://github.com/ryekee/RuaKey/releases/latest) · macOS 15+ · [Intel 最後支援版本 1.5.0](https://github.com/ryekee/RuaKey/releases/tag/v1.5.0)

RuaKey 可以查看打字速度變化、常用按鍵和快速鍵，依應用程式和實體鍵盤比較使用情況。選單列顯示即時資料，也能開啟浮動視窗和打字夥伴。

## 隱私

輸入統計只儲存在這台 Mac 上。按鍵類別每 5 秒彙總，單鍵、組合鍵及滑鼠點擊網格按日彙總。RuaKey 不儲存輸入文字、按鍵順序或滑鼠原始座標。App 只在檢查和下載更新時連線至 GitHub，可關閉自動檢查。

## 安裝

打開已簽署並公證的 DMG，將 RuaKey 拖曳到「應用程式」。首次啟動時依提示允許「輸入監控」，然後結束並重新開啟一次。

## 建置與測試

在 Apple 晶片的 Mac 上安裝 Xcode 和 XcodeGen。Debug 預覽使用獨立識別碼和記憶體資料庫，不會關閉已安裝的正式版。

```sh
./script/build_and_run.sh --test
./script/build_and_run.sh
```

RuaKey 自有程式碼採用 [MIT 授權](LICENSE)。品牌、美術及第三方素材的權利說明請見 [NOTICE](NOTICE.md)。

[ruakey.ryek.ee](https://ruakey.ryek.ee/) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)
