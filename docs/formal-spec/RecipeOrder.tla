---------------------------- MODULE RecipeOrder ----------------------------
(***************************************************************************)
(* 「レシピぽけっと」の一覧の並び順の仕様。登録・並べ替え・削除・復元・完全削除で、順番がどう変わるかを扱う。記録・一覧・ごみ箱の意味は RecipeLifecycle.tla と同じ。 *)
(***************************************************************************)
\*
\* 用語
\*   並び順   一覧に表示する順番。先頭を「上」という。ごみ箱の記録も、戻すときのために位置を持ち続ける。
\*   検索結果 一覧のうち、検索条件に合って画面に表示されている記録。一覧と同じ並び順で表示する。検索していないときは一覧のすべて。
\*   隠れた記録 一覧にあるが、検索条件に合わず表示されていない記録。
\*
\* 式で表さない仕様
\*   - 並び順は、アプリの再起動・更新の後も保つ。
\*   - 編集と、検索条件の変更では、並び順は変わらない。
\*   - 並べ替えは1回の保存で行う。失敗したら操作の前の順番を保つ。
\*   - 並び順を保存する値の決め方、検索に合う条件、並べ替えの画面の操作は、この仕様の対象外。
\*
\* 決めた理由
\*   - 検索結果の中で動かした記録は、すぐ上に見えている記録の直後に入れる。隠れた記録との上下が、保存されている値によって変わらないようにし、検索を解除した後の位置を予想できるようにするため。一番上へ動かしたときは、上に見えている記録がないため、すぐ下に見えている記録の直前に入れる。
\*   - 動かした記録のほかは、隠れた記録とごみ箱の記録も含めて、互いの上下を変えない。本人が動かしていない記録の順番を保ち、ごみ箱から戻した記録を元の位置に戻すため。
\*   - 新しく登録した記録は、後からごみ箱から戻した記録よりも上にする。「新しく登録した記録は先頭に入る」を、ごみ箱に何件あっても守るため。
\*
\* 未決の項目
\*   なし
\*
\* 検査
\*   実行方法  java -cp ~/.local/share/tlaplus/tla2tools.jar tlc2.TLC -config RecipeOrder.cfg RecipeOrder.tla
\*   範囲      記録5件。操作の回数と順番には上限を設けない。
\*   結果      2027-01-03、TLC 1.7.4。設定ファイルに挙げた条件をすべて満たした（6,331状態）。仕様を8通りに壊すと、どれも対応する条件の違反として見つかった。

EXTENDS Naturals, Sequences, FiniteSets

CONSTANT Records   \* 同時に存在できる記録

VARIABLES
    order,   \* 一覧とごみ箱のすべての記録を、並び順に並べた列
    trash    \* ごみ箱にある記録

vars == <<order, trash>>

Range(seq) == {seq[i] : i \in 1..Len(seq)}
Pos(seq, r) == CHOOSE i \in 1..Len(seq) : seq[i] = r
Above(seq, p, q) == Pos(seq, p) < Pos(seq, q)
Keep(seq, set) == SelectSeq(seq, LAMBDA r : r \in set)
Without(seq, r) == SelectSeq(seq, LAMBDA q : q # r)
\* r を、seq の i 番目に入れる
InsertAt(seq, i, r) == SubSeq(seq, 1, i - 1) \o <<r>> \o SubSeq(seq, i, Len(seq))

Exists == Range(order)
Listed == Exists \ trash

TypeOK ==
    /\ order \in UNION {[1..n -> Records] : n \in 0..Cardinality(Records)}
    /\ \A i, j \in 1..Len(order) : i # j => order[i] # order[j]
    /\ trash \subseteq Exists

-----------------------------------------------------------------------------
\* 登録。ごみ箱の記録も含めて、いちばん上に入れる
Register(r) ==
    /\ r \notin Exists
    /\ order' = <<r>> \o order
    /\ UNCHANGED trash

\* 検索結果 shown の中で、r を上から i 番目へ動かした後の、画面の並び
Requested(shown, r, i) == InsertAt(Without(Keep(order, shown), r), i, r)

\* 並べ替え。元の場所に戻したときは、隠れた記録との上下も含めて何も変えない
Move(shown, r, i) ==
    /\ shown \subseteq Listed
    /\ r \in shown
    /\ i \in 1..Cardinality(shown)
    /\ LET requested == Requested(shown, r, i)
           rest      == Without(order, r)
       IN  /\ requested # Keep(order, shown)
           /\ order' = IF i > 1 THEN InsertAt(rest, Pos(rest, requested[i - 1]) + 1, r)
                       ELSE InsertAt(rest, Pos(rest, requested[2]), r)
    /\ UNCHANGED trash

\* 削除と復元では、位置は変わらない
Delete(r) == r \in Listed /\ trash' = trash \cup {r} /\ UNCHANGED order
Restore(r) == r \in trash /\ trash' = trash \ {r} /\ UNCHANGED order

\* 完全に削除する。30日を過ぎて消えるときも同じ
DeleteForever(r) == r \in trash /\ trash' = trash \ {r} /\ order' = Without(order, r)

-----------------------------------------------------------------------------
Init == order = <<>> /\ trash = {}

MoveAny == \E shown \in SUBSET Listed : \E r \in shown, i \in 1..Cardinality(shown) : Move(shown, r, i)

Next ==
    \/ MoveAny
    \/ \E r \in Records : Register(r) \/ Delete(r) \/ Restore(r) \/ DeleteForever(r)

Spec == Init /\ [][Next]_vars

-----------------------------------------------------------------------------
\* 満たすべき条件

ListedOrder == Keep(order, Listed)

\* 画面は、動かしたとおりの並びになる
ScreenFollowsMove ==
    [][\A shown \in SUBSET Listed : \A r \in shown, i \in 1..Cardinality(shown) :
        Move(shown, r, i) => Keep(order', shown) = Requested(shown, r, i)]_vars

\* 動かした記録は、すぐ上に見えている記録の直後に入る。一番上へ動かしたときは、すぐ下に見えている記録の直前に入る。間に隠れた記録は入らない
NextToVisible ==
    [][\A shown \in SUBSET Listed : \A r \in shown, i \in 1..Cardinality(shown) :
        Move(shown, r, i) =>
            LET screen == Requested(shown, r, i)
                at     == Pos(ListedOrder', r)
            IN  IF i > 1 THEN at > 1 /\ ListedOrder'[at - 1] = screen[i - 1]
                ELSE at < Len(ListedOrder') /\ ListedOrder'[at + 1] = screen[2]]_vars

\* 本人が動かした1件のほかは、どの操作でも互いの上下が変わらない。隠れた記録と、ごみ箱の記録も含む
OthersKeepOrder ==
    [][\E moved \in Records : \A p, q \in (Exists \cap Exists') \ {moved} :
        Above(order, p, q) => Above(order', p, q)]_vars

\* 並べ替えのほかの操作では、どの2件の上下も変わらない
OnlyMoveReorders ==
    [][(\E p, q \in Exists \cap Exists' : Above(order, p, q) /\ Above(order', q, p)) => MoveAny]_vars

\* 新しく登録した記録は、一覧にある記録と、後からごみ箱から戻す記録のどれよりも上に入る
NewRecordOnTop ==
    [][\A r \in Exists' \ Exists : \A q \in Exists : Above(order', r, q)]_vars

=============================================================================
