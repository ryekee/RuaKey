<img src="site/assets/logo-128.png" width="88" alt="RuaKey">

# RuaKey

[English](README.md) · [简体中文](README.zh-Hans.md) · [繁體中文](README.zh-Hant.md) · 日本語

**Mac でキーボードとマウスの使用状況を記録**

[**Apple シリコン版をダウンロード**](https://github.com/ryekee/RuaKey/releases/latest) · macOS 15+ · [Intel 対応の最終版 1.5.0](https://github.com/ryekee/RuaKey/releases/tag/v1.5.0)

RuaKey では、入力速度の推移、よく使うキーやショートカットを確認できます。アプリやキーボードごとの比較、メニューバーのリアルタイム表示、フローティング表示やタイピングのお供も利用できます。

## プライバシー

入力統計はこの Mac にだけ保存されます。キーの種類ごとの回数は 5 秒単位、個別のキー、ショートカット、マウスのクリック領域は日単位で集計します。入力した文章、キーの順序、マウスの生の座標は記録しません。通信は GitHub でのアップデートの確認とダウンロードに限られ、自動確認はオフにできます。

## インストール

署名・公証済みの DMG を開き、RuaKey を「アプリケーション」にドラッグします。初回起動時に「入力監視」を許可し、RuaKey を一度終了して開き直してください。

## ビルドとテスト

Apple シリコン搭載の Mac に Xcode と XcodeGen をインストールしてください。Debug プレビューは専用の識別子とメモリ内データベースを使い、インストール済みのアプリも引き続き動作します。

```sh
./script/build_and_run.sh --test
./script/build_and_run.sh
```

RuaKey 独自のコードは [MIT ライセンス](LICENSE) で提供します。ブランド、アートワーク、第三者の素材については [NOTICE](NOTICE.md) をご覧ください。

[ruakey.ryek.ee](https://ruakey.ryek.ee/) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md)
