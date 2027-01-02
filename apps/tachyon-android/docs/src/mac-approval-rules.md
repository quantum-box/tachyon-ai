# Mac への回答

iOS の `PiRemoteApprovalRules` と `PiRemoteConnection.answer` に合わせる。`current` は接続、セッション、要求の内容が一致し、別の回答を送っていないことを表す。`permitted` は一度だけの許可、承認制で Mac がセッション単位の許可を提供した場合、または Mac が「常に許可」を提供した場合に成立する。AI確認で承認が必要な操作は、「常に許可」にしたコマンドを除いて1回ごとに確認する。「常に許可」は同じフォルダの一字一句同じコマンドだけを対象とし、覚えて照合するのは Mac 側。

本人確認の前にも同じ条件を確認する。この時点では本人確認が可能なら認証を開始できる。認証後に接続、内容、期限、現在のモードで許可できる範囲を再確認する。拒否に追加の本人確認は要らない。拒否には、代わりにしてほしいことを添えられる。拒否が届いた後に普通の依頼として送り、届かなければ入力欄に残す。

短い操作は会話の中のカードで全文を見て回答できる。カードでも末尾まで表示するまで許可できない。カードに全文が入らない操作（60行か4000文字を超えるもの、一部が欠けたもの）は、確認画面を開いて回答する。カードが出てから0.7秒は、前の要求へのタップが次の要求への回答にならないよう、どのボタンも効かない。

<!-- rules:answer -->
| 番号 | 結論 | どんな時 | なぜ | 出どころ |
| --- | --- | --- | --- | --- |
| A7 | 送る | 現在の要求を拒否する | 本人が選んだ回答だけを送る | 既存。PiRemoteConnection.answer |
| A8 | 送る | 全条件を満たして許可する | 本人が選んだ回答だけを送る | 既存。PiRemoteConnection.answer |
| A1 | 止める | 接続中の同一セッションで、同じ要求に回答できる状態ではない | 対象と許可条件を送信直前に確認する | 既存。PiRemoteApprovalRules.swift, PiRemoteConnection.answer |
| A2 | 止める | 操作内容の一部が欠けている | 対象と許可条件を送信直前に確認する | 既存。PiRemoteApprovalRules.swift, PiRemoteConnection.answer |
| A3 | 止める | コマンドと差分を末尾まで表示していない | 対象と許可条件を送信直前に確認する | 既存。PiRemoteApprovalRules.swift, PiRemoteConnection.answer |
| A4 | 止める | 期限が切れた | 対象と許可条件を送信直前に確認する | 既存。PiRemoteApprovalRules.swift, PiRemoteConnection.answer |
| A5 | 止める | 現在の実行モードまたは Mac の要求が、選んだ範囲の許可を認めない | AI確認ではセッション全体を許可できない。「常に許可」は Mac が提供したコマンドだけに出す | 既存。MacSession.canAllowSession, MacController.answer |
| A6 | 止める | 本人確認が無効 | 対象と許可条件を送信直前に確認する | 既存。PiRemoteApprovalRules.swift, PiRemoteConnection.answer |
<!-- /rules:answer -->

## 検査

`ApprovalTest` は `app/src/test/resources/approval.csv` の全 128 行と `Approval.allows` を照合します。表の条件順で「許可」と yes を 1、それ以外を 0 に変換し、最終列は「送る」を 1 とします。元の組み合わせは tachyon-apps の `scripts/rule-table/check.py` にこのファイルと `--cases` を指定して出力できます。

`mac-approval-rules` で `java -cp /path/to/tla2tools.jar tlc2.TLC Approval.tla` を実行します。モデルの Review が確認画面、Verify が本人確認、Invalidate が切断・要求の差し替え・期限切れ・モード変更による一括許可の失効、Send が MacController.answer に対応します。Send から permitted の再確認を除くと、AI確認に切り替えた後でも一括許可できてしまい、Safe に違反します。Recheck を FALSE にすると、本人確認後に無効になった要求に回答できてしまい、Safe に違反します。検査は端末側の判断までです。Mac 側の実行や生体認証の精度は対象外です。
