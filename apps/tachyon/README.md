# Tachyon AI

Tachyon の Mac アプリと iPhone / iPad アプリ。どちらも `TachyonAI.xcodeproj` から作り、App Store Connect では同じアプリ (`com.quantumbox.tachyonai`) として配る。macOS 26 / iOS 26 以降が必要 (Liquid Glass を使うため)。

- `Mac/`: Mac 専用 (メニューバー、fn キーの音声入力、チャット窓)
- `iOS/`: iOS 専用の画面とマイク入力
- `Shared/`: 共通のコード (ログイン、API、チャットの状態、Markdown 表示、整形、設定の各項目)。`apps/aithinkin` も Markdown 表示の 2 ファイルを参照している
- `Assets/`: アプリのアイコン (両方)
- `Config/`: Mac 版と iOS 版のエンタイトルメント、開発ビルドの Info.plist、TestFlight の書き出し設定

フォルダはプロジェクトにそのまま同期されていて、ファイルを足せば自動でビルド対象になる。

Mac 版はメニューバーに常駐する。

## Bot

チャットの一覧にある「Bot」から自分用の Bot を作る。最初は非公開で、作った人だけが見られる。あとからテナントに公開しても会話、記憶、予定は利用者別に保つ。通常の Agent チャットと Bot では使える機能が違う。

- 「10分後に進捗を聞いて」などと頼むと、サーバーが予定を保存する。「予定と自動実行」から次回の時刻、取り消し、一時停止を確認できる。アプリの終了中も動き、お知らせは同じ会話に届く。自動実行にもモデルの利用料がかかる。
- Gmail は「予定と自動実行」にまとめた。受信連携の状態、新着での起動、定時の確認を別々に見られる。対応するサーバーでは、この Bot がメールを読めるかを一括で切り替えられる。「外部接続と Marketplace」には、選択したテナントの連携・プロバイダー・Agent 用の機能が並ぶ。導入しても Bot に権限は付かない。
- 「Bot の友達」は同じテナントの別の人の非公開 Bot に、質問を取り次ぐ。本人が許可した回答だけが届く。同じ相手から同じ質問が来たときに限って、同じ回答を自動で返すこともできる。友達登録と事前許可には対応するサーバーが必要。

通常の Mac アプリを残したまま試すには `bash scripts/build-bot-app.sh` で `build/Tachyon AI Bot.app` を作る。ログイン設定は開発版と共通で、音声入力とグローバルショートカットは起動しない。通信と状態管理のテストは `swift test`。詳しくは [Bot の設計と実行の流れ](../../docs/src/tasks/completed/v0.1.1/tachyon-ai-bot/design.md)。

### iPhone や Web から、登録した Mac に実装を頼む

1. この Mac の `~/.cargo/bin/pi` に pi-rs を用意し、Ollama で `qwen2.5:7b` を使えるようにする。対応する Bot サーバーと、同じテナント・アカウントでのサインインが必要。
2. 専用の `Tachyon AI Bot.app` で自分の非公開 Bot を開く。ノート PC のアイコンの「Mac に実装を依頼」から「この Mac を登録」を選び、作業フォルダを選択する。ほかの端末に表示する名前を確認して登録する。
3. iPhone、iPad、通常の Mac アプリまたは Web で同じ Bot を開き、「Mac に実装を依頼」を選ぶ。登録先、`greet.py` などの相対ファイル名、「名前を受け取って挨拶を返す関数を作って」などの依頼を入力し、確認して送る。チャットの本文や添付ファイルは引き継がない。
4. 専用アプリを起動しておく。Mac で変更案の準備ができたら「差分を確認…」を開く。よければ「反映…」を押してファイル名を確認する。保存はこの Mac での確認後に行う。「破棄…」を選べばファイルは変わらない。

対象は用意したフォルダ内の UTF-8 ファイル 1 件、12 KiB まで。親フォルダがあれば新規作成もできる。元のファイルが変わったら依頼し直す。サーバーに渡す登録名・相対ファイル名・依頼文には秘密情報を書かない。コード、フルパス、変更案は手元の Mac で扱う。自動テストやコミットはしない。使い終えたら受け取り待ちや確認待ちの依頼を取り消してから「登録を解除…」を選ぶ。

通常のテストに加え、pi-rs とローカルモデルが動く環境では `TACHYON_BOT_PI_SMOKE=1 swift test -j 2` で架空のファイルを使った生成も確認できる。[実装依頼の設計](../../docs/src/tasks/completed/v0.1.2/personal-bot-mac/design.md)

## チャット

メニューバー >「チャットを開く」、または起動中にアプリをもう一度起動すると、チャット窓が開く。

- 新規チャットの入力例を選ぶと、編集できる例文が入力欄に入る。続けて別の例を選んでも、書き足したメモは残る。Return で送信する。
- 通常チャットと Bot では、送信するとすぐに本文と「送信中」が表示される。返答を待つ間も次の文を書ける。通常チャットでは添付ファイルも一緒に表示する。
- 「未送信」のときは元の吹き出しから「再送」できる。Bot で入力欄が空なら、送れなかった本文がそこに戻る。「送信結果を確認できません」と出たら履歴を確認する。すでに処理されていることがあるため、アプリは自動で再送しない。
- 返答は届いたところから Markdown で表示される。過去のメッセージを読んでいる間は自動で末尾に移動しない。「最新へ」で末尾に戻る。返答全体と個別のコードをコピーできる。
- 生成中は送信ボタンで停止できる。停止や通信エラーの前に届いた文章は残る。通信エラーの後は、入力欄が空で元の添付も手元にあるときに「入力欄に戻す」で依頼を編集できる。
- 左のサイドバーで名前を検索して過去の会話を再開する。別の会話に移っても、書きかけの文章と添付は起動中だけ会話ごとに残る。未送信のチャットは「下書き」から再開できる。不要になったら右クリックし、「下書きを破棄」を選んで確認する。アプリの終了、ログアウト、テナントの変更で下書きは消える。
- 会話を右クリックすると、ピン留め (この端末の一覧の上に固定)、名前の変更、削除ができる。名前の変更と削除はサーバーに反映され、ほかの端末にも効く。削除は確認後に実行され、元に戻せない。
- プロジェクト (Mac のみ): サイドバー下の「新規プロジェクト」で作る。名前、フォルダ、指示を持ち、サイドバーにはプロジェクトごとの欄ができる。欄の ＋ か入力欄の下のプロジェクトのメニューで、そのプロジェクトの会話を始める。プロジェクトは送信前にだけ選べ、会話はサーバーの session の metadata (`project_id`) でプロジェクトを覚える。プロジェクトの設定自体はこの Mac の `Application Support/TachyonAI/projects.json` に残る (プロジェクトを消しても会話は消えず「最近のチャット」に移る)。
  - 指示は、そのプロジェクトの会話で毎回 `user_custom_instructions` としてエージェントに渡す。
  - フォルダを選ぶと、そこがワークスペースになる。エージェントにフォルダの一覧 (`workspace_list`)、読み取り (`workspace_read`)、検索 (`workspace_search`)、書き込み (`workspace_write`) のツールを渡す。パスはフォルダの中に限り (`..`、絶対パス、外を指すシンボリックリンクは断る)、隠しファイルと `node_modules` や `.git` などは一覧と検索に出さない。書き込みは毎回「作成する / 上書きする」「(プロジェクト) では常に許可」「やめる」を聞く (プロジェクトの編集で「確認せずにファイルの書き込みを許可」をオンにしていなければ)。シェルのコマンドは実行しない。
  - フォルダは security-scoped bookmark で覚えるので、移動や名前の変更にもついていき、再起動後も使える。そのため App Sandbox のエンタイトルメントは `files.user-selected.read-write` と `files.bookmarks.app-scope`。
- 入力欄のモデル名を押すと、モデルと思考量を選べる。「表示するモデルを選ぶ」からモデルの設定を開ける (既定は GPT-6 系のみ)。思考量が効くのは OpenAI の gpt-5 / gpt-6 系だけで、他のモデルでは API 側が無視する。
- ⌘+ / ⌘- で文字の大きさを変え、⌘0 で元に戻す (80%〜200%)。
- 入力欄のクリップから、またはドラッグ&ドロップでファイルを添付できる。対応しているのは画像 (JPEG・PNG・GIF・WebP、それ以外は JPEG に変換) とテキスト形式のファイル。PDF などは API が未対応。合計は約3MB まで。
- 使用量 (トークン数、API が返す場合は料金) は設定の「使用量」で確認できる。今の会話の分と、このアプリでの累計が出る。
- エージェントは Web 検索とページの取得を使える。それ以外のツールは使わない。
- ツールバー右端のボタン (⇧⌘B) で、右にブラウザを出す (⌘B は左の会話一覧の開閉)。幅はドラッグで変えられ、次に開くときもその幅になる (Mac のみ)。返答の中のリンクはここの新しいタブで開く (⌘クリックなら既定のブラウザ)。＋ (⌘T) で空のタブを開き、URL か検索語を入れる。⌘L でアドレス欄に移り、⌘W で今のタブを閉じる (タブがなければ窓を閉じる。窓を閉じるのは ⇧⌘W)。タブは会話ごとに残り、会話を切り替えると入れ替わり、再起動後も戻る (空のタブは残さない)。ブラウザを出すと、窓は会話一覧とチャットとブラウザが並ぶ幅まで広がる (画面に収まる範囲で)。
- 右のペインには Web ページのほかに、返答の全文 (返答の下の「右で開く」、Markdown で表示) と、この起動中に送った添付ファイル (メッセージの添付をクリック、画像はそのまま、テキストは等幅) も開ける。これらのタブは会話に残さない。
- エージェントには、ページを右のペインで開くツール (`open_in_browser`、API の `client_tools` で渡す fire-and-forget のツール) も渡している。「〜を開いて」と頼むと、エージェントがページを右に開く。
- エージェントは、右のペインで選んでいるタブのページの文字 (タイトル、URL、本文。6万字まで) も読める (`read_browser_page`、結果を `/v1/llms/sessions/{id}/agent/tool-result` に返すツール)。渡す前に「渡す」「(サイト) は常に許可」「渡さない」を聞く。常に許可はホスト単位 (`mail.google.com` を許可しても `docs.google.com` は聞く) で、ペインの「…」>「ページの読み取りの常に許可を解除」でまとめて解除できる。
- アーティファクト (Mac のみ。テナントの feature flag `aip.artifacts` がオンのとき): 「〜する画面を作って」と頼むと、エージェントが1枚で完結する HTML を書き、右のペインのタブで動く。計算、画面案、図、フォームの見本に使う。
  - エージェントには `artifact_create`、`artifact_update` (変える所だけを送る)、`artifact_read` を渡す。開くときに出たエラーはエージェントに返り、エージェントが直す。
  - 直すたびに版が増え、「版」のメニューで前の版を見られる。「この版に戻す」は、その内容を新しい版として出す。版は消えない。保存場所は持たず、会話の履歴にあるツールの呼び出しから組み立て直すので、再起動後も別の Mac でも同じ版になる。
  - 画面は信用しない前提で動かす (`ArtifactSandbox`)。通信、別のページへの移動、ペインのログイン状態、アプリの機能のどれにも届かず、画面が保存したものは閉じると消える。通信は CSP、コンテンツルール、移動の拒否、ロックダウンモードで止め、それより手前で起きる接続 (リンクを押したときの先回りの接続など) は、どこにもつながらない proxy で止める。proxy が効かないこの Mac 自身へのリンクだけは、中身の無い接続が開く。`ArtifactSandboxTests` が手口を1つずつ試し、CI はネットワークに出る名前の問い合わせと接続も見張る。手口を思いついたらここに足す。
  - 「Library に置く…」で、見ている版を Library のリポジトリに新しいレコードとして置く。HTML 型の項目があるリポジトリに置ける。公開のリポジトリを選ぶと、誰でも見られることを先に知らせる。
- ブラウザの「…」とメニューバーの「ファイル」から Tachyon のサービス (Tachyon `https://app.n1.tachy.one`、Field `https://fieldv2.txcloud.app`、Library `https://library.n1.tachy.one`) を開ける。エージェントもこの一覧を知っていて、「field を開いて」なら URL を聞かずに開く。一覧は config.json の `sites` (`[{"name", "url", "aliases"}]`) で差し替えられる。アプリのログインとは別なので、最初の1回はペインの中でログインする。
- ブラウザの「…」>「Chrome からログイン状態を読み込む…」で、選んだ Google Chrome のプロフィールの Cookie をすべてコピーする。値を復号する鍵 (キーチェーンの「Chrome Safe Storage」) を読むときに macOS が許可を求める。パスワードは読まない。App Sandbox の中でも Chrome のフォルダ (`~/Library/Application Support/Google/Chrome`) を読めるよう、エンタイトルメントに読み取りの例外を入れている。
- ブラウザの中のパスキー (1Password や iCloud キーチェーンのパスキー、`navigator.credentials`) は、Apple が許可するエンタイトルメント `com.apple.developer.web-browser.public-key-credential` を持つビルド (Xcode / TestFlight 版) でだけ使える。持っていると、最初にウェブページを開いたときに macOS が「パスキーへのアクセス」を1回だけ尋ね (後からは「システム設定 > プライバシーとセキュリティ」で変えられる)、ログイン画面のパスキーボタンで macOS のパスキーのシートが出る。`scripts/build-app.sh` の版はエンタイトルメントなしで署名するので使えない。Tachyon / Field のパスキーの relying party は Cognito の `auth-pool.n1.tachy.one` で、`apple-app-site-association` を置けないため、Associated Domains では代わりにならない。Apple はこのエンタイトルメントの条件として Info.plist に http / https のスキームを載せることを求めるので、Mac 版はそれを載せていて、他のアプリから渡された http / https のリンクもペインの新しいタブで開く。
- パスキーが使えない版での代わり: Chrome でパスキーを使ってログインしてから、ブラウザの「…」>「Chrome からログイン状態を読み込む…」でログイン状態を持ってくる。

## 音声入力

fn (🌐) キーを押している間だけ録音し、離すと文字起こし結果をカーソル位置に貼り付ける。設定で「話しながら入力する (アルファ版)」をオンにすると、話しているそばから入力する。

録音が始まったときと fn を離したときに短い音を鳴らす (設定でオフにできる)。fn を別のキーと組み合わせて録音を取り消したときは、終了の音は鳴らさない。

用語辞書には、頼まれなくても語を登録する (設定の「用語を自動で登録する」、既定でオン)。

- チャットで自分が打った文章と背景情報から、大文字を含む英字の語 (`Tachyon Field`、`GitHub`、`iOS`) を拾う。コードブロック、URL、パス、camelCase の識別子は拾わない。直前の音声入力に出てきた語は、モデルの綴りなので拾わない。
- 音声入力で貼り付けたあと、その入力欄を Accessibility で最長90秒見て、書き直された語を拾う (Mac のみ)。拾うのは、カタカナか英字で書かれた語が別の表記に直されたときだけで (語の途中の文字の足し引きや、大文字小文字だけの直しも含む)、漢字やひらがなの直しは同音異義語の選び直しや文の手直しなので拾わない。入力欄の文字はメモリ上で比べるだけで、残すのは書き直された語だけ。
- 拾った語は、まず文字起こしのモデルに出てくる語として伝える。同じ書き直しが2回あって初めて、貼り付け前の置き換えにも使う (1回だけでは言い換えかもしれないため)。この置き換えは語として独立しているところだけに効く (`Aws` → `AWS` を覚えても `draws` は変えない)。手で登録した置き換えは、これまでどおり語の途中にも効く。
- 設定で削除した語は、二度と登録しない。モデルに渡せる語は100個までで、手で登録した語、背景情報の語、自動で登録した語 (新しい順) の順に入れる。

音声入力した文字は、履歴としてこのデバイスにだけ残す (設定の「履歴」、メニューバー >「音声入力の履歴…」)。貼り付けに失敗したときも、そこからコピーできる。保存先は `Application Support/TachyonAI/dictation-history.json` (所有者のみ読み書き可) で、音声は保存しない。保持する期間は「保存しない」「24時間」「1週間」「30日間」「無期限」(既定) から選ぶ。iOS 版でも設定の「音声入力の履歴」で同じものが見られる。

貼り付けには、アクセシビリティとは別に「キー操作を送る権限」が要る。権限がないときは貼り付けずに、文字をクリップボードと履歴に残して、その旨を表示する。

次の音声入力がすぐ始められるよう、サーバーへの接続は事前に張っておく (文字起こしの課金は送った音声の長さに対してで、待機中は対象外)。

貼り付け前の整形は、設定 (⌘,) かメニューバーで3通りから選ぶ。

- 高速 (既定): 「えーと」「あのー」などをアプリ内で即座に取り除く。
- 高精度: LLM が言い直しや句読点も直す。貼り付けが遅くなり、1回ごとに課金される。失敗時は高速の整形で貼り付ける。
- オフ: そのまま貼り付ける。

設定の「用語辞書」に登録した語の「表記」(例: Tachyon) は、出てくる語として文字起こしのモデルに伝える。製品名や人名はこれで最初から正しく書かれる。それでも「聞こえ方」(例: タキオン) のとおりに書かれたときは、どのモードでも貼り付け前に「表記」へ置き換える。「背景情報」は文字起こしのモデルと、高精度モードの LLM の両方に、聞き間違いを文脈から直す手がかりとして渡す。

文字起こしは Tachyon model gateway が発行する client secret で OpenAI Realtime API (transcription session) に接続する。client secret を頼むときにモデル (`gpt-live-transcribe`)、用語辞書 (`transcription_keywords`)、背景情報と数字を算用数字で書く指定 (`transcription_prompt`) を渡す。gateway の既定の `gpt-realtime-whisper` は語彙もプロンプトも受け取れず、固有名詞を音だけで推測するため使わない。

このモデルをまだ発行できない gateway は既定のセッションを返す。そのときは接続後に `session.update` で同じ設定に切り替え、それも断られたら既定のまま続ける。どれで動いたかは `~/Library/Logs/TachyonAI/dictation.log` の `model=` と `tuning=` (`gateway` / `full` / `model` / `none`) でわかる。

音声は OpenAI に直接送るので、送った秒数は音声入力が終わるたびに gateway へ報告する (`/v1/ai/realtime/transcription-usage`)。gateway はこの秒数で課金する。

## iOS 版

- Tachyon のエージェントとチャットする。返答はストリーミングで、Markdown として表示される。
- 画面左上から履歴を開き、会話名を検索する。会話を右にスワイプするとピン留め、左にスワイプすると名前の変更と削除ができる。長押しでも操作できる。未送信の下書きは左にスワイプして破棄できる。
- Mac と同じく、入力例、会話ごとの下書き、生成停止、「最新へ」、返答とコードのコピーを使える。外付けキーボードでは ⌘Return で送信する。
- 入力欄のモデル名（狭い画面ではスライダーのアイコン）をタップして、モデルと思考量を選ぶ。表示するモデルの設定もここから開ける。
- 写真やファイルを添付する (画像とテキスト形式。合計 約3MB まで)。
- 設定の「使用量」で、今の会話とアプリ累計のトークン数と料金を見る。
- 入力欄のマイクボタンで音声入力する。もう一度押すと終了して文字が入力欄に入る。× で取り消せる。音声入力中に会話を離れても取り消される。
- 設定で、文字起こしの整形、用語辞書、背景情報、表示するモデルを変える。

Mac 版にある「fn キーを押している間の音声入力 (他のアプリへの貼り付け)」は、iOS にはない。iOS ではアプリが他のアプリに文字を入力できないため。

### iPhone から Mac の pi を操作する

自分の Mac で動いている pi に、iPhone から指示を出す。テナントで使えるようになっているか、登録済みの Mac があるときだけ、履歴の先頭に「Mac」が出る。

1. Mac のターミナルで `pi-remote pair` を実行する。
2. 「Mac」>「Mac を追加」で QR コードを読み取る。カメラを使えないときは、同じリンクを貼り付ける。外から開かれたリンクでは登録を始めない。
3. 両方の画面の 6 桁の数字が同じことを確かめ、Mac で許可する。

- 会話を開くと、上に Mac の名前とフォルダが出る。作業中に送ったメッセージは、進行中の作業に伝わる。
- 続けて動いたツールは「8件のコマンドを実行」のような 1 行にまとまる。押すと 1 件ずつの行が開き、もう一度押すとコマンドの全文と出力が出る。失敗と拒否の件数は閉じたままでも見える。
- 右上のボタンで空のチャットが開く。入力欄のまわりでフォルダ、モード、モデルを選び、最初のメッセージを送ると会話が始まる。Mac の `pi-remote` が対応していない項目を押すと、更新の案内が出る。
- 選ばなければ、新しい会話は「AI確認」とそのフォルダの既定のモデルで始まる。Mac の AI が操作を審査し、判断できない場合は本人に確認する。「AI確認」に未対応の Mac では既存の会話を開ける。新しい会話を始めるには Mac の `pi-remote` を更新して再接続する。
- 入力欄で「承認制」「AI確認」「全自動」を会話ごとに選ぶ。「承認制」ではコマンドやファイル変更の前に自分で確認する。「全自動」は AI の審査も本人の確認も省略する。「AI確認」「全自動」への切り替え時には毎回本人確認する。
- コマンドやファイルの変更の確認は、内容を最後まで見ると許可できる。許可には Face ID かパスコードが必要で、5 分間は聞き直さない。拒否には要らない。
- 「Mac」の画面で「通知」をオンにすると、この iPhone から頼んだ作業の確認待ちと完了が届く。その会話を開いている間は届かない。通知に出るのは Mac の名前と決まった文だけ。押すとその会話が開く。サーバーに通知の鍵がないときは、スイッチを出さない。
- 会話、コマンド、変更内容は端末に保存しない。保存するのは Mac との接続に使う鍵と Mac の名前だけで、アカウントとテナントごとに、この端末のキーチェーンに置く。

画面だけを確かめるときは、Debug ビルドを `--pi-remote-demo session` を付けて起動する。メモリ内の偽の Mac につながり、ログインは要らない。

## Mac 版を手元で動かす

TestFlight で入れるのがいちばん早い。手元でビルドするときは、Swift Package (`Package.swift`) で開発用のアプリを作る。こちらはサンドボックスなし、バンドル ID `one.tachy.ai` で、TestFlight 版とは別のアプリとして並んで入る。

1. `./scripts/build-app.sh` でビルドする
2. `open "build/Tachyon AI.app"` で起動する
3. 開いたログイン窓で Tachyon にログインする (あとからはメニューバー >「ログイン…」)
4. マイクとアクセシビリティを許可し、アプリを再起動する
5. システム設定 > キーボード >「🌐キーを押したとき」を「何もしない」にする

## 開発

`TachyonAI.xcodeproj` を Xcode で開くと、スキーム `TachyonAI` (iOS) と `TachyonAIMac` (Mac) がある。コマンドラインでは次のとおり。

```bash
xcodebuild -project TachyonAI.xcodeproj -scheme TachyonAI \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath build build
xcodebuild -project TachyonAI.xcodeproj -scheme TachyonAIMac \
  -destination 'generic/platform=macOS' -derivedDataPath build build
```

チャットのテストはこのディレクトリで `swift test` を実行する。ログインや API 接続は不要。

実機や署名つきで動かすときは、Xcode の Signing & Capabilities で開発チームを選ぶ。Xcode で作る Mac 版は App Sandbox が有効 (TestFlight 版と同じ)。

文字起こしの設定を比べるときは、同じ音声ファイルを音声入力と同じ経路に流す。

```
afconvert -f WAVE -d LEI16@24000 -c 1 speech.m4a speech.wav
.build/debug/TachyonAI --transcribe speech.wav --keywords "Tachyon Field,Claude Code"
.build/debug/TachyonAI --transcribe speech.wav --gateway
```

`--gateway` は gateway の既定のセッションのまま、`--model` `--keywords` `--prompt` は個別に差し替える。`--verbose` でサーバーからのイベントも出す。用語辞書はアプリとは別の場所から読まれるので、語は `--keywords` で渡す。

`./scripts/dev.sh` を端末で動かしておくと、`./scripts/build-app.sh` で新しいビルドができるたびにアプリが自動で再起動し、開いていた会話も復元される。

## アップデートを確認する

- Mac はアプリメニューまたはメニューバーの「アップデートを確認…」を選ぶ。設定の「アップデート」からも開ける。
- iPhone / iPad は「設定」>「アップデートを確認」を開く。ログイン前はどの端末でもログインボタンの下から確認できる。

画面を開いたときと再確認を選んだときに、バージョンとビルド番号を確認する。更新のインストールは TestFlight または App Store で行う。更新確認のリクエストに Tachyon の認証情報やチャットの内容は含めない。

- TestFlight 版は、GitHub Actions の公開 API でこの端末向けのアップロードに成功したビルド番号と比較する。Apple の処理やテスターグループへの配信状況によっては、表示されたビルドにすぐ更新できないことがある。
- App Store 版は、利用地域の Apple の公開情報とバージョンを比較する。端末向けの情報を取得できない場合は、App Store で直接確認できる。
- 開発版はビルド番号の管理が異なるため、TestFlight に送信されたビルド番号を参考として表示する。

## TestFlight への自動配信

`main` に `apps/tachyon` の変更が入ると、GitHub Actions (`.github/workflows/testflight.yml`) が iOS 版と Mac 版をビルドして TestFlight にアップロードする。`v*` タグと手動実行でも動く。ビルド番号には実行回数を使う。

最初に一度だけ、次の設定が必要。

1. App Store Connect で、バンドル ID `com.quantumbox.tachyonai` のアプリを作り、プラットフォームに iOS と macOS の両方を追加する (Apple Developer で同じバンドル ID の登録も必要)。
2. App Store Connect の「ユーザとアクセス > 統合 > App Store Connect API」で、App Manager 以上の権限の API キーを作り、`.p8` をダウンロードする。
3. このリポジトリに次を設定する。

| 種類 | 名前 | 値 |
|---|---|---|
| Variable | `APPLE_TEAM_ID` | Apple Developer のチーム ID |
| Secret | `APP_STORE_CONNECT_KEY_ID` | API キーの Key ID |
| Secret | `APP_STORE_CONNECT_ISSUER_ID` | Issuer ID |
| Secret | `APP_STORE_CONNECT_PRIVATE_KEY` | `.p8` ファイルの中身 |

```bash
gh variable set APPLE_TEAM_ID --body "<チーム ID>"
gh secret set APP_STORE_CONNECT_KEY_ID --body "<Key ID>"
gh secret set APP_STORE_CONNECT_ISSUER_ID --body "<Issuer ID>"
gh secret set APP_STORE_CONNECT_PRIVATE_KEY < AuthKey_XXXXXXXXXX.p8
```

ブラウザのパスキー用のエンタイトルメント (`com.apple.developer.web-browser.public-key-credential`) は Apple の許可が要る。Account Holder が https://developer.apple.com/contact/request/macos-browsers-passkeys/ から申請し、許可されたら「Certificates, Identifiers & Profiles > Identifiers > `com.quantumbox.tachyonai` > Additional Capabilities」で有効にする。許可される前に `Config/TachyonAI-Mac.entitlements` にこれを入れると、プロビジョニングプロファイルに含まれないため Mac 版の署名が失敗する。

署名用の証明書は保存しない。アーカイブは署名なし (Mac 版はエンタイトルメントを残すため ad-hoc 署名) で作り、書き出しのときに Xcode がクラウド上で管理する配布用証明書で署名する (API キーで認証)。

iOS と macOS はスパークル付きの Tachyon アイコンを使用する。共有の `icon-1024.png` を更新したら、`./scripts/make-icons.sh` で Mac 用の各サイズを再生成する。

バージョン (`MARKETING_VERSION`) はプロジェクトの設定で上げる。同じバージョンのまま何度アップロードしてもよいが、App Store に出したバージョンより上である必要がある。

## 設定 (任意)

`~/Library/Application Support/TachyonAI/config.json`。TestFlight 版 (サンドボックス) では `~/Library/Containers/com.quantumbox.tachyonai/Data/Library/Application Support/TachyonAI/config.json`。

| キー | 既定値 | 用途 |
|---|---|---|
| `apiURL` | `https://api.n1.tachy.one` | Tachyon API |
| `realtimeURL` | `wss://api.openai.com/v1/realtime` | Realtime WebSocket |
| `language` | `ja` | `ja` または `en` |
| `transcriptionModel` | `gpt-live-transcribe` | 文字起こしのモデル。空文字列にすると gateway の既定 (`gpt-realtime-whisper`) を使い、用語辞書と背景情報は渡らない |
| `chatModel` | `anthropic/claude-sonnet-5` | チャットの既定モデル (入力欄で選ぶまで使われる) |
| `cleanupModel` | `anthropic/claude-haiku-4.5` | 整形のモデル |
| `cognitoDomain` | `https://auth-pool.n1.tachy.one` | ログイン先 |
| `cognitoClientId` | `tachyon` CLI と同じ公開クライアント | OAuth クライアント ID |
| `operatorId` | ログイン時の先頭テナント | テナント ID (`tn_...`) |
| `apiKey` | なし | 指定するとログインの代わりに使う (`operatorId` 必須) |

## 注意

- `./scripts/create-dev-cert.sh` を一度実行すると、自己署名証明書 `Tachyon AI Dev` で署名され、再ビルドしても権限が維持される。証明書がないと ad-hoc 署名になり、ビルドのたびに権限の再許可が必要になる。
- ログイン情報は `~/Library/Application Support/TachyonAI/credentials.json` (所有者のみ読み書き可) に保存する。アクセストークンは期限前に自動更新する。
