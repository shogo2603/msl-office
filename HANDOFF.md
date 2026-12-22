# 引き継ぎメモ（新しいチャットの Claude へ）

MSL Office の社員向け勤怠アプリ。Supabase（無料）＋ GitHub Pages で動くブラウザアプリ。
別アプリ「Gateway LAB（オフィス留学の参加者アプリ）」から作り分けたもので、データもプロジェクトも別にする。

## 決まっていること（オーナーと合意済み）
- 社員は約10人。勤務は 10:00–18:00、休憩60分、出勤日は月〜金
- 締めは 1–15日 と 16日–月末。**残業は計算しない**
- 遅刻＝始業を1分でも過ぎたら（猶予は設定で変えられる）。早退＝終業より前に退勤
- 打刻の方法
  - スマホ：オフィス（The Orient Square, 14.5853, 121.0613）から300m以内＋自撮り
  - オフィスの iPad：名前 → 4けたの PIN → 自動で自撮り（キオスクモード。iPad はこれから買う）
- 時刻はサーバーの時計で記録する（スマホの時計は使わない）
- 時刻の修正は管理者だけ。理由は必須。元の時刻と修正の履歴を残す
- **ことば**
  - スタッフが使う画面（打刻・自分の記録・休みの申請・PIN・iPad）は英語
  - 管理画面（出勤状況・集計・休み申請・設定）と CSV は日本語
- **管理者は Takaki さん**。役割を変えられるのはオーナーだけ
- 登録するときに、何を記録するか（時刻・自撮り・打刻した瞬間の場所）を英語で見せて同意をもらう。フィリピンの Data Privacy Act のため

## ファイル
- `index.html`：画面すべて（スタッフ・管理・iPad）
- `gl.js`：Supabase とのつなぎ（ログイン、データ、写真、位置）。`claude.use('db')` 風の API
- `setup.sql`：Supabase の SQL Editor で1回だけ実行する。テーブル、RLS、トリガー、iPad 用の関数（kiosk_roster / kiosk_punch / set_my_pin / set_pin_for）
  - 先頭の `owner@example.com` をオーナーのメールアドレスに置きかえてから実行する。**置きかえたものはリポジトリに入れない**
  - ローカルの Postgres で、役割・iPad・PIN ロック・休み・修正のルールはすべてテスト済み
- `config.js`：Supabase の Project URL と Publishable key（公開して大丈夫な鍵）を入れる
- `demo/index.html`：Supabase なしで動く見本のデータ入りデモ（Claude のアーティファクトとしても作ってある）
- `README.md`：オーナー向けの日本語の手順

## まだやっていないこと（次にやること）
1. オーナーが Supabase で2つ目のプロジェクト（msl-office）を作る
   - Region は Asia-Pacific
   - Authentication → Sign In / Providers → **Confirm email をオフ**
2. `setup.sql`（オーナーのメールを入れたもの）を SQL Editor で Run
3. Project URL と Publishable key をもらって `config.js` に入れ、push する
4. GitHub の Settings → Pages → Branch: main / root で公開する → `https://<user>.github.io/msl-office/`
5. オーナーが最初に登録する（自動でオーナーになる）→ Takaki さんが登録 → オーナーが「設定 → メンバー」で管理者にする
6. iPad が来たら、iPad 用のアカウントを登録 → 役割を「打刻用iPad」にする。アクセスガイドをオンにする
7. 2027年のフィリピンの祝日リストが政府の正式な発表と合っているか確認する

## 守ること
- Supabase の service_role / secret キーは、絶対に送ってもらわない・使わない。使うのは publishable / anon キーだけ
- 個人情報（メールアドレス、電話番号、口座番号）を公開リポジトリに入れない
- オーナーはコードの初心者。説明はやさしい日本語で、短く

## メモ
- この作業環境からは *.supabase.co に接続できなかった。本番のテストは、オーナーがブラウザでする
- テストのときは、Postgres と小さな PostgREST/GoTrue の代わりのサーバーを自作して、Playwright で通しで確認した
