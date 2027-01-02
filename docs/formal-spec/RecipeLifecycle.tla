-------------------------- MODULE RecipeLifecycle --------------------------
(***************************************************************************)
(* 「レシピぽけっと」の記録の仕様。登録・重複判定・編集・削除・ごみ箱・復元・完全削除・タイトルの自動取得を扱う。 *)
(***************************************************************************)
\*
\* 用語
\*   記録     保存したレシピ1件。URL・タイトル・タグ・並び順・登録日時などを持つ。
\*   一覧     通常のレシピの保存先。検索の対象になる。
\*   ごみ箱   削除した記録の保存先。記録一式に削除日時を付けて保持する。検索の対象にならない。
\*   本体     アプリの画面。一覧・編集・ごみ箱の操作とタイトルの取得は本体で行う。
\*   共有画面 Safari などの共有から開く登録画面。本体を開かずに、登録と、同じURLの記録をごみ箱から戻す操作ができる。
\*   対応サイト タイトルを自動取得してよいサイト。ほかのサイトには取得の通信をしない。
\*
\* 式で表さない仕様
\*   - 同じURLかどうかは、前後の空白、スキームとホストの大文字・小文字、既定ポートの違いを除いて比べる。パス・クエリ・フラグメントの違いは別のURLとする。短縮URLと元のURL、動画の再生位置だけが違うURLも、別のURLになる。この仕様の URL は、そろえた後の値を表す。
\*   - 同じURLの表記だけを変える編集は、URLの変更として扱わない。
\*   - URLを変えても、タグと並び順は変わらない。
\*   - 登録・編集・削除・復元は、それぞれ1回の保存で行う。失敗したら操作の前の状態を保つ。
\*   - 同じURLの記録が一覧にあれば、保存せずにその記録を案内する。ごみ箱にあれば、復元か取消を選ぶ。タイトルやタグが同じでも、URLが違えば別の記録として保存できる。
\*   - 完全削除と全件消去は、件数を示して確認してから行う。全件消去は、ごみ箱のすべての記録に DeleteForever を行うことと同じ。
\*   - 取得したタイトルの整え方、タグ、検索、並べ替えは、この仕様の対象外。
\*   - サイトへの取得を止めているかどうかの記録を読めないときは通信せず、取得を待つ状態のまま残す。この仕様では、BeginFetch が起きないことで表す。
\*
\* 決めた理由
\*   - 30日を過ぎた記録は、消す処理が動く前でも、ないものとして扱う。「30日間ごみ箱に残り、その後に完全に削除する」という利用者への説明に合わせ、同じURLを新しい内容で登録できるようにするため。
\*   - 本人が空欄にしたタイトルは、URLを変えても空欄のまま残す。本人が決めた内容を自動で変えないため。
\*   - 同じURLへの通信に、時間の間隔は設けない。自動で再試行せず、通信は登録・URLの変更ごとに1回だけのため。間隔を設けると、URLを間違えて変えてすぐ元へ戻したときに、取得済みだったタイトルを取得し直せない。
\*   - サイトへの取得を止めている間の記録は「取得失敗」にせず、再開後に取得する。一度も通信していない記録が、タイトルのないまま残るのを防ぐため。
\*
\* 未決の項目
\*   なし
\*
\* 検査
\*   実行方法  java -cp ~/.local/share/tlaplus/tla2tools.jar tlc2.TLC -config RecipeLifecycle.cfg RecipeLifecycle.tla
\*   範囲      記録2件、対応サイトのURL2つ、ほかのURL1つ。操作の回数と順番には上限を設けない。INVARIANTS の条件は、記録3件、対応サイトのURL1つ、ほかのURL1つでも確かめた。
\*   結果      2027-01-02、TLC 1.7.4。設定ファイルに挙げた条件をすべて満たした（30,880状態）。仕様を13通りに壊すと、どれも対応する条件の違反として見つかった。

CONSTANTS
    Records,         \* 同時に存在できる記録
    SupportedUrls,   \* 対応サイトのURL。すべて同じサイトとする
    OtherUrls,       \* 対応サイト以外のURL
    None             \* 値がないこと

VARIABLES
    recs,      \* 記録ごとの内容
    app,       \* 本体の状態。"open" = 前面、"away" = 裏、"closed" = 終了
    inflight,  \* 通信中の取得。1件ずつ行う
    paused     \* 拒否の応答を受け、対応サイトへの取得を止めているか

vars == <<recs, app, inflight, paused>>

Urls == SupportedUrls \cup OtherUrls

\* タイトルの入力方法。"text" = 手入力、"blank" = 本人が空欄にした、"shared" = 共有元、"fetched" = 自動取得、"unset" = 未設定
TitleSources == {"text", "blank", "shared", "fetched", "unset"}

\* 取得の状態。"waiting" = 未取得、"fetching" = 取得中、"fetched" = 取得済み、"unsupported" = 非対応、"failed" = 取得失敗
FetchStates == {"waiting", "fetching", "fetched", "unsupported", "failed"}

RecordType == [
    place   : {"none", "list", "trash"},   \* "none" = 記録がない
    url     : Urls \cup {None},
    src     : TitleSources,
    from    : Urls \cup {None},            \* 共有元・自動取得のタイトルが、どのURLのものか
    fetch   : FetchStates,
    expired : BOOLEAN,                     \* 削除日時から30日を過ぎたか
    asked   : BOOLEAN                      \* 今のURLになってから、タイトルの取得を試したか
]

NoRecord == [place |-> "none", url |-> None, src |-> "unset", from |-> None,
             fetch |-> "unsupported", expired |-> FALSE, asked |-> FALSE]

NoFetch == [rec |-> None, url |-> None]

TypeOK ==
    /\ recs \in [Records -> RecordType]
    /\ app \in {"open", "away", "closed"}
    /\ inflight \in [rec : Records \cup {None}, url : SupportedUrls \cup {None}]
    /\ paused \in BOOLEAN

Exists(r) == recs[r].place # "none"

\* 本体がタイトルを取得する記録。手入力・共有元のタイトルがある記録、本人が空欄にした記録、ごみ箱の記録は対象にしない
Awaiting(r) == recs[r].place = "list" /\ recs[r].src = "unset" /\ recs[r].fetch = "waiting"

\* URL u の登録・編集を止める記録。一覧とごみ箱の両方を調べる。30日を過ぎた記録は、ないものとして扱う
Blocks(r, u) ==
    /\ Exists(r)
    /\ recs[r].url = u
    /\ ~(recs[r].place = "trash" /\ recs[r].expired)

\* 同じURLの保存と同時に消す、30日を過ぎた記録
Replaced(u) == {q \in Records : Exists(q) /\ recs[q].url = u /\ ~Blocks(q, u)}

InitialFetch(u) == IF u \in SupportedUrls THEN "waiting" ELSE "unsupported"

\* 完全に削除した記録には、届いた取得結果を反映しない
Forget(removed) == IF inflight.rec \in removed THEN [inflight EXCEPT !.rec = None] ELSE inflight

-----------------------------------------------------------------------------
\* 本人の操作

\* 登録。本体と共有画面の両方でできる。"blank" は、共有元から受け取ったタイトルを本人が消した場合
Register(r, u, src) ==
    /\ ~Exists(r)
    /\ \A q \in Records : ~Blocks(q, u)
    /\ recs' = [q \in Records |->
            IF q = r THEN [NoRecord EXCEPT !.place = "list", !.url = u, !.src = src,
                                           !.from = IF src = "shared" THEN u ELSE None,
                                           !.fetch = InitialFetch(u)]
            ELSE IF q \in Replaced(u) THEN NoRecord
            ELSE recs[q]]
    /\ inflight' = Forget(Replaced(u))
    /\ UNCHANGED <<app, paused>>

\* URLを変えたときは、旧URLの共有元・自動取得のタイトルを消し、本人のタイトルと空欄の指定は残す
EditedSource(r, changed, input) ==
    CASE input # "unchanged" -> input
      [] input = "unchanged" /\ changed /\ recs[r].src \in {"shared", "fetched"} -> "unset"
      [] OTHER -> recs[r].src

\* 編集。タイトルは、変えない・入力する・空欄にするのどれか。表示中のタイトルがないときは、空欄にする操作はない
Edit(r, u, input) ==
    LET changed == u # recs[r].url
        src     == EditedSource(r, changed, input)
    IN  /\ app = "open"
        /\ recs[r].place = "list"
        /\ input = "blank" => recs[r].src \in {"text", "shared", "fetched"}
        /\ \A q \in Records \ {r} : ~Blocks(q, u)
        /\ recs' = [q \in Records |->
                IF q = r THEN [recs[r] EXCEPT
                    !.url   = u,
                    !.src   = src,
                    !.from  = IF src \in {"shared", "fetched"} THEN @ ELSE None,
                    !.fetch = IF changed \/ src # recs[r].src THEN InitialFetch(u) ELSE @,
                    !.asked = IF changed THEN FALSE ELSE @]
                ELSE IF q \in Replaced(u) THEN NoRecord
                ELSE recs[q]]
        /\ inflight' = Forget(Replaced(u))
        /\ UNCHANGED <<app, paused>>

Delete(r) ==
    /\ app = "open"
    /\ recs[r].place = "list"
    /\ recs' = [recs EXCEPT ![r].place = "trash", ![r].expired = FALSE]
    /\ UNCHANGED <<app, inflight, paused>>

\* 復元。ごみ箱の画面、削除直後の「元に戻す」、登録・編集で同じURLの記録がごみ箱にあったときの案内からできる。元の並び順の位置に戻る。30日を過ぎた記録は戻せない
Restore(r) ==
    /\ recs[r].place = "trash"
    /\ ~recs[r].expired
    /\ recs' = [recs EXCEPT ![r].place = "list"]
    /\ UNCHANGED <<app, inflight, paused>>

DeleteForever(r) ==
    /\ app = "open"
    /\ recs[r].place = "trash"
    /\ recs' = [recs EXCEPT ![r] = NoRecord]
    /\ inflight' = Forget({r})
    /\ UNCHANGED <<app, paused>>

LeaveApp == app = "open" /\ app' = "away" /\ UNCHANGED <<recs, inflight, paused>>

\* 起動と、前面に戻る操作。期限切れの記録を消す。起動したときは、取得中のまま終了した記録を「取得失敗」にし、取り直さない
OpenApp ==
    /\ app # "open"
    /\ app' = "open"
    /\ recs' = [r \in Records |->
            IF recs[r].place = "trash" /\ recs[r].expired THEN NoRecord
            ELSE IF app = "closed" /\ recs[r].fetch = "fetching" THEN [recs[r] EXCEPT !.fetch = "failed"]
            ELSE recs[r]]
    /\ inflight' = Forget({r \in Records : recs[r].place = "trash" /\ recs[r].expired})
    /\ UNCHANGED paused

-----------------------------------------------------------------------------
\* 本人の操作によらない動き

\* 終了。通信中の取得は失われる
CloseApp == app # "closed" /\ app' = "closed" /\ inflight' = NoFetch /\ UNCHANGED <<recs, paused>>

\* 取得の開始。自動の再試行はしない。サイトへの取得を止めている間は、再開するまで待つ
BeginFetch(r) ==
    /\ app # "closed"
    /\ inflight = NoFetch
    /\ Awaiting(r)
    /\ ~paused
    /\ recs' = [recs EXCEPT ![r].fetch = "fetching", ![r].asked = TRUE]
    /\ inflight' = [rec |-> r, url |-> recs[r].url]
    /\ UNCHANGED <<app, paused>>

\* 取得の終了。"title" = 取得できた、"failed" = 取得できなかった、"refused" = サイトが拒否した（401・403・429など）
\* 取得中にURLかタイトルを本人が変えた記録には反映しない。取得中にごみ箱へ移した記録には、ごみ箱の中で反映する
EndFetch(outcome) ==
    /\ app # "closed"
    /\ inflight # NoFetch
    /\ LET r == inflight.rec
           applies == /\ r \in Records
                      /\ recs[r].url = inflight.url
                      /\ recs[r].src = "unset"
                      /\ recs[r].fetch = "fetching"
       IN  recs' = IF ~applies THEN recs
                   ELSE IF outcome = "title"
                   THEN [recs EXCEPT ![r].src = "fetched", ![r].from = inflight.url, ![r].fetch = "fetched"]
                   ELSE [recs EXCEPT ![r].fetch = "failed"]
    /\ inflight' = NoFetch
    /\ paused' = (paused \/ outcome = "refused")
    /\ UNCHANGED app

\* 対応サイトへの取得を止める期間が終わる。24時間か、サイトが指定した待ち時間の長いほう
PauseEnds == paused /\ paused' = FALSE /\ UNCHANGED <<recs, app, inflight>>

\* 削除日時から30日が過ぎる
Expire(r) ==
    /\ recs[r].place = "trash"
    /\ ~recs[r].expired
    /\ recs' = [recs EXCEPT ![r].expired = TRUE]
    /\ UNCHANGED <<app, inflight, paused>>

-----------------------------------------------------------------------------
Init ==
    /\ recs = [r \in Records |-> NoRecord]
    /\ app = "closed"
    /\ inflight = NoFetch
    /\ paused = FALSE

UserStep ==
    \/ \E r \in Records, u \in Urls :
        \/ \E src \in {"unset", "text", "shared", "blank"} : Register(r, u, src)
        \/ \E input \in {"unchanged", "text", "blank"} : Edit(r, u, input)
    \/ \E r \in Records : Delete(r) \/ Restore(r) \/ DeleteForever(r)

SystemStep ==
    \/ OpenApp \/ LeaveApp \/ CloseApp
    \/ \E r \in Records : BeginFetch(r) \/ Expire(r)
    \/ \E outcome \in {"title", "failed", "refused"} : EndFetch(outcome)
    \/ PauseEnds

Next == UserStep \/ SystemStep

\* 前提：本人はいつか本体を開き、いつか閉じるか裏に回す。通信はいつか終わる。時間は進む。取得できる状態の記録は、いつか取得を始める
Fairness ==
    /\ WF_vars(OpenApp)
    /\ WF_vars(LeaveApp)
    /\ WF_vars(\E outcome \in {"title", "failed", "refused"} : EndFetch(outcome))
    /\ \A r \in Records : SF_vars(BeginFetch(r))
    /\ WF_vars(PauseEnds)

Spec == Init /\ [][Next]_vars /\ Fairness

-----------------------------------------------------------------------------
\* 満たすべき条件

\* 1つのURLの記録は、一覧とごみ箱を合わせて1件だけ。このため、復元が同じURLの記録に妨げられることはない
OneRecordPerUrl ==
    \A r, q \in Records : r # q /\ Exists(r) /\ Exists(q) => recs[r].url # recs[q].url

\* 共有元・自動取得のタイトルは、今のURLのもの。旧URLのタイトルは残らない
TitleMatchesUrl ==
    \A r \in Records : Exists(r) /\ recs[r].src \in {"shared", "fetched"} => recs[r].from = recs[r].url

\* 本人が入力したタイトルと空欄の指定は、自動の処理では変わらない
UserTitleKept ==
    [][SystemStep => \A r \in Records :
        recs[r].src \in {"text", "blank"} /\ recs'[r].place # "none" => recs'[r].src = recs[r].src]_vars

\* 一覧の記録は、本人の操作なしに一覧から消えない
ListedRecordKept ==
    [][SystemStep => \A r \in Records : recs[r].place = "list" => recs'[r].place = "list"]_vars

\* ごみ箱の記録は、本人が完全に削除しないかぎり、30日を過ぎるまで消えない
TrashKeptFor30Days ==
    [][\A r \in Records :
        recs[r].place = "trash" /\ ~recs[r].expired /\ recs'[r].place = "none" => DeleteForever(r)]_vars

\* 30日を過ぎた記録は、いつか完全に消える
ExpiredRecordLeavesTrash ==
    \A r \in Records : (recs[r].place = "trash" /\ recs[r].expired) ~> ~(recs[r].place = "trash" /\ recs[r].expired)

\* 30日を過ぎた記録は、一覧に戻らない
ExpiredRecordStaysDeleted ==
    [][\A r \in Records : recs[r].place = "trash" /\ recs[r].expired => recs'[r].place # "list"]_vars

\* 本人が空欄にしたタイトルは、本人が入力するまで空欄のまま
BlankKept ==
    [][\A r \in Records : recs[r].src = "blank" /\ recs'[r].place # "none" => recs'[r].src \in {"blank", "text"}]_vars

\* 通信は対応サイトだけに行い、サイトへの取得を止めている間は行わない。1回の登録・URLの変更につき1回まで
FetchIsLimited ==
    [][inflight = NoFetch /\ inflight' # NoFetch =>
        inflight'.url \in SupportedUrls /\ ~paused /\ ~recs[inflight'.rec].asked]_vars

\* 今のURLで一度も通信していない記録は、「取得失敗」にならない
FailedOnlyAfterTrying ==
    \A r \in Records : Exists(r) /\ recs[r].fetch = "failed" => recs[r].asked

\* ごみ箱の記録のために、新しく通信しない
TrashIsNotFetched ==
    [][\A r \in Records : recs[r].place = "trash" /\ recs[r].fetch # "fetching" => recs'[r].fetch # "fetching"]_vars

\* 「取得中」のまま残らない
FetchingEnds == \A r \in Records : (recs[r].fetch = "fetching") ~> (recs[r].fetch # "fetching")

\* 同じURLのまま取得を待つ記録は、いつか取得の結果が決まるか、対象から外れる。本人がURLを変えるたびに、新しいURLで待ち直す
WaitingEnds ==
    \A r \in Records, u \in SupportedUrls :
        (Awaiting(r) /\ recs[r].url = u) ~> ~(Awaiting(r) /\ recs[r].url = u)

=============================================================================
