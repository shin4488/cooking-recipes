# 技術選定

## 採用技術

| 用途 | 選定 | 理由 |
| --- | --- | --- |
| 対象 | 日本語、iPhone、iOS 18以降。日本のApp Storeで配信 | 日本のiPhone利用者向けに開発・検証の対象を絞るため |
| 言語・画面 | Swift・SwiftUI | iPhone専用のため、共有機能や将来のiCloudバックアップもSwiftで統一し、構成をシンプルにできる。iOS標準の操作・表示にも対応しやすい |
| 広告 | AdMob＋UMP | 広告表示と必要な同意管理にGoogle公式SDKを利用できるため |
| 利用状況の解析 | Google Analytics for Firebase | iOSに対応し、利用者数・画面表示・登録や検索の利用状況を把握して改善に役立てられるため |
| 端末保存 | SwiftData。App Group の保存先を本体と共有拡張で共有する | iOS標準で追加のライブラリが要らず、保存形式の版と移行を定義できるため |
| 共有登録 | 共有拡張（Share Extension） | 共有シートの中で保存を終えられ、本体を起動しなくてよいため |
| タイトル取得 | URLSession。Cookie・キャッシュを使わない設定で、HTMLの `og:title`・`title` だけを読む | 接続先・転送・読み込む量を制御でき、追加のライブラリが要らないため |

広告のメディエーション（AdMob以外の広告ネットワークの併用）と専用の保存サーバーは使わず、レシピのURL・タイトル・タグは端末内で管理する。

## 非機能要件

| 項目 | 要件 |
| --- | --- |
| 操作性 | ライト・ダーク表示、文字サイズ変更に対応。並べ替えを含む操作をVoiceOverで利用可能にする。リンク・タグ・編集の操作領域を分け、広告で覆わない |
| オフライン | 登録・編集・検索・削除を継続。タイトルの自動取得・広告・解析の通信失敗で保存を止めない |
| データ保持 | 本体・共有拡張の同時保存、再起動、強制終了、アプリ更新に対応。保存失敗時は既存データを残す |
| 性能目標 | iPhone SE（第3世代）で端末保存の95%が1秒以内、5,000件検索の95%が300ms以内、一覧2秒以内 |
| セキュリティ | 保存データに[iOSのデータ保護](https://developer.apple.com/documentation/foundation/fileprotectiontype)を適用し、共有先を本体・共有拡張に限定する。外部入力は形式・長さを検証し、タイトル・タグはコードやHTMLとして実行しない |
| 通信の安全性 | タイトル取得は許可されたHTTPS宛先のみ。接続・リダイレクトごとに公開IPを確認。認証Cookie・JavaScript実行・アクセス制限の回避はしない |
| タイトル取得の制限 | 20秒・展開後1 MiB・リダイレクト3回まで。巡回なし。サイト側の厳しい条件を優先。通信の回数と、拒否されたときの停止は、[記録の仕様ファイル](../formal-spec/RecipeLifecycle.tla)で決める |
| プライバシー | クリップボードは貼り付け操作時だけ読む。IDFA・他社のアプリやサイトをまたぐ追跡・フィンガープリンティングを使わない。広告はATTの許可を求めず、パーソナライズしない広告だけを求める。解析データの広告利用は無効にする。追跡なしを検証できなければ該当SDKの送信を止める |

## 運営費の見積もり

**Appleの年間登録料を含め、年12,980円（月換算約1,080円）を想定する。** 手持ちのMac・iPhoneを使い、自分で開発・保守し、Web公開は無料枠に収める前提。広告収益は差し引かない。

| 項目 | 運営者の費用 | 前提・根拠 |
| --- | --- | --- |
| Apple Developer Program | 1アカウントにつき年12,980円 | App Storeでの配信・更新に必要。同じアカウントの複数アプリで共通のため、加入済みならこのアプリのための追加登録料は不要。[年間登録の案内](https://developer.apple.com/jp/help/account/membership/program-enrollment) |
| データ保存・タイトル取得 | 0円 | 端末内保存と端末からの直接取得。有料API・運営者のデータサーバーは使わない |
| 広告配信・同意管理 | 0円 | AdMob＋UMPを利用。[AdMobは利用無料](https://support.google.com/admob/answer/7356092?hl=ja) |
| 利用状況の解析 | 0円 | Google Analytics for Firebaseの標準機能を利用。[公式料金表](https://firebase.google.com/pricing?hl=ja) |
| 案内用Webサイト | 無料枠内で0円 | [Firebase Hosting](https://firebase.google.com/pricing?hl=ja)の無料プラン・無料サブドメインを想定。文字中心の利用条件・プライバシー説明・問い合わせ先と、AdMobでのアプリ所有権確認用ファイル[app-ads.txt](https://support.google.com/admob/answer/9820295?hl=ja)を公開。無料プランでは転送量の上限に達しても自動課金されず、[サイトの公開が停止する](https://firebase.google.com/docs/hosting/usage-quotas-pricing?hl=ja) |
