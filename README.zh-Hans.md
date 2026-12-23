<img src="site/assets/logo-128.png" width="88" alt="RuaKey">

# RuaKey

[English](README.md) · 简体中文 · [繁體中文](README.zh-Hant.md) · [日本語](README.ja.md)

**macOS 本地键鼠统计**

[**下载 Apple 芯片版**](https://github.com/ryekee/RuaKey/releases/latest) · macOS 15+ · [Intel 最后支持版本 1.5.0](https://github.com/ryekee/RuaKey/releases/tag/v1.5.0)

RuaKey 可以查看打字速度变化、常用按键和快捷键，按应用和物理键盘对比使用情况。菜单栏显示实时数据，还可以开启浮窗和打字搭子。

## 隐私

输入统计只保存在这台 Mac 上。按键类别按 5 秒汇总，单键、组合键和鼠标点击网格按天汇总。RuaKey 不保存输入文本、按键序列或鼠标原始坐标。App 只为检查和下载更新连接 GitHub，可以关闭自动检查。

## 安装

打开已签名并公证的 DMG，将 RuaKey 拖到「应用程序」。首次启动按提示允许「输入监控」，然后退出并重新打开一次。

## 构建与测试

在 Apple 芯片 Mac 上安装 Xcode 和 XcodeGen。Debug 预览使用独立标识和内存数据库，已安装的正式版可以继续运行。

```sh
./script/build_and_run.sh --test
./script/build_and_run.sh
```

RuaKey 自有代码采用 [MIT 许可](LICENSE)。品牌、美术和第三方素材的权利说明见 [NOTICE](NOTICE.md)。

[ruakey.ryek.ee](https://ruakey.ryek.ee/) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)
