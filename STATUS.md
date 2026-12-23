# Test Strage M — STATUS

## 概要
- macOS (AppKit/Swift) の USB・SSD 容量偽装チェッカー。選んだボリュームの空きを 128 MiB の `.tsm` ファイルで埋め、読み返して照合する。
- バージョン: **1.1.0 (build 41)**(`Test Strage M/Info.plist` に直書き)。配備ターゲット macOS 10.13。
- リポジトリ: origin = `uniuyuni/Test-Strage-M`(**公開**)、ブランチ master。

## ビルドとテスト
- `./build_app.sh` → `dist/Test Strage M-<版>.app`(Release、アドホック署名。中間物は `build/`)。`--team` で Xcode 自動署名(チーム F6HH4RQ4QY の証明書が要る。この Mac には無い)。
- `tests/run_tests.sh` → `TestFile.swift`(パターン・書き込み・検証)の単体テスト 7 件。swiftc で一時ビルドして実行。
- Xcode 26.2 で確認済み。pixi は未使用(環境づくりはユーザー指示待ち)。

## 仕組み(1.1.0)
- `TestFile.swift`: 8 バイトごとに SplitMix64(実行ごとのシード、ファイル番号、位置)。書き込みは `O_EXCL` + `F_NOCACHE` + `F_FULLFSYNC`(対応していなければ fsync)。読み込みは `F_NOCACHE`。長さと全語を照合。
- `ViewController.swift`: 空き = `f_bavail` − 1 MiB。毎ファイルの前に fsid とマウント位置を確かめる。結果は PASS / FAIL / INTERRUPTED / NO DATA。FAIL になるのは、書き込みエラー、読み込みエラー、長さ違い、内容違い、書けた量が空きの 98% 未満のいずれか。
- 「Verify Only」用に、シードとファイルサイズを `TestStrageM-info.json` としてボリューム直下に保存する。失敗したときはファイルを残す。テスト中に終了しようとした場合は、止めて後片付けしてから終了する。
- USBDetector は削除し、代わりに NSWorkspace のマウント通知で一覧を更新する。

## 2026-12-23 点検・修正・整理
- 点検: pr-review-toolkit の code-reviewer / silent-failure-hunter。指摘はソースで確かめ、14 件として報告した。
  - 主な指摘: Xcode 26 でビルドできない、検証がメモリキャッシュを読む恐れ、読み込みエラーが失敗に数えられない、比較ループが配列の外を読む、テストパターンが弱い、既存ファイルを飛ばして「書いた」扱い、f_bfree の使用、別スレッドからの UI 読み取り、USBDetector の過剰解放、Delete が画面を固める、中断表示がない、速度の平均が誤り、途中終了で .tsm が残る、強制アンラップ。
- 秘密情報: 履歴全体を調べて無し(チーム ID のみ)。
- ユーザー指示「全部直す」で 14 件すべてを修正し、1.1.0 に上げた。ponytail-review の小さな指摘 2 件も修正(削除中は Stop を無効化、未使用の toStringByteFormat を削除)。
- ユーザー指示「公開リポジトリの .zip は消す」: origin の 22afe82 まで fast-forward し、`Test Strage M/Test Strage M.app.zip` を `git rm` した。過去のコミットには zip が残る(履歴の書き換えはしていない)。
- 確認したこと: Release ビルドが Swift の警告なしで通る。単体テスト 7/7。アプリは起動して落ちない。
- **未確認**: アプリの画面操作による書き込み・検証(画面操作の許可が下りなかった)。実際の偽装ドライブで F_NOCACHE がキャッシュを本当に避けているか。
- 整理(ユーザー承認済み): 次の 3 つを `~/.Trash/TestStrageM_cleanup_20261223/` へ移した。ゴミ箱を空にすると合わせて約 912 MB(clone-du の「消すと空く」量)が空く。`dist/` は残した。
  - `DerivedData/`(429.7 MB)
  - `build/`(192.0 MB)
  - 一時ファイルのビルド `dd/` と `tsmtest.dmg`(290.8 MB)
- ユーザー指示でコミット 2817b49 を作り、origin/master へ push した。
- 作業ツリーには、24 ファイルが権限 644→755 だけ変わった状態が残っている(中身は同じ、コミットには含めていない)。

## 次にやること
- 実機の USB メモリで Start → PASS、Verify Only の動きを確かめる。
- より確実にキャッシュを避けたいなら、書き込みと検証の間でアンマウント→再マウントする方式を検討する。
