import Foundation
import RecipeCore
import SwiftData
import Testing
@testable import RecipeData

@MainActor
@Suite("端末内の記録")
struct RecipeRepositoryTests {
    private let container: ModelContainer
    private let repository: RecipeRepository
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    init() throws {
        container = try RecipeContainer.inMemory()
        repository = RecipeRepository(container: container)
    }

    /// 登録時の重複の確認を通さずに記録を入れる。共有拡張が同時に保存した場合などを作る
    private func insert(_ recipe: Recipe) throws {
        let context = ModelContext(container)
        context.insert(RecipeRecord(recipe))
        try context.save()
    }

    private func makeRecipe(url: String, sortKey: Double = 0, createdAt: Date) -> Recipe {
        Recipe(id: UUID(), url: url, title: nil, titleSource: .none, titleFetchState: .unsupported, tags: [], sortKey: sortKey, createdAt: createdAt, updatedAt: createdAt)
    }

    @Test("新しく登録した記録は一覧の先頭に入る")
    func addPutsNewestFirst() throws {
        try repository.add(url: "https://example.com/1", title: .manual("1件目"), tags: [], now: now)
        try repository.add(url: "https://example.com/2", title: .manual("2件目"), tags: [], now: now.addingTimeInterval(1))
        #expect(try repository.recipes().map(\.title) == ["2件目", "1件目"])
    }

    @Test("並び順の値が同じ記録は、新しく登録した順に並べる")
    func sameSortKeyNewestFirst() throws {
        let older = makeRecipe(url: "https://example.com/older", createdAt: now)
        let newer = makeRecipe(url: "https://example.com/newer", createdAt: now.addingTimeInterval(1))
        try insert(older)
        try insert(newer)
        #expect(try repository.recipes().map(\.id) == [newer.id, older.id])
    }

    @Test("一覧・ごみ箱・復元の間で、記録の項目をすべて保つ")
    func keepsAllFields() throws {
        let added = try repository.add(url: "https://example.com/a", title: .shared("肉じゃが"), tags: ["主菜", "牛肉"], now: now)
        let listed = try #require(try repository.recipes().first)
        #expect(listed.url == "https://example.com/a")
        #expect(listed.title == "肉じゃが")
        #expect(listed.titleSource == .shared)
        #expect(listed.titleFetchState == .unsupported)
        #expect(listed.tags == ["主菜", "牛肉"])
        #expect(listed.createdAt == now)
        #expect(listed.updatedAt == now)
        #expect(listed == added)

        try repository.moveToTrash(id: added.id, now: now.addingTimeInterval(5))
        let trashed = try #require(try repository.trashedRecipes(now: now).first)
        #expect(trashed.recipe == added)
        #expect(trashed.deletedAt == now.addingTimeInterval(5))

        #expect(try repository.restore(id: added.id, now: now) == added)
        #expect(try repository.recipes() == [added])
    }

    @Test("編集で変えた項目を保存し、IDと登録日時と並び順は変えない")
    func updateKeepsIdentity() throws {
        let original = try repository.add(url: "https://example.com/a", title: .manual("A"), tags: ["主菜"], now: now)
        let edited = now.addingTimeInterval(60)
        try repository.update(id: original.id, url: "https://example.com/b", title: .manual("B"), tags: ["副菜", "時短"], now: edited)
        let saved = try #require(try repository.recipes().first)
        #expect(saved.id == original.id)
        #expect(saved.url == "https://example.com/b")
        #expect(saved.title == "B")
        #expect(saved.titleSource == .manual)
        #expect(saved.tags == ["副菜", "時短"])
        #expect(saved.sortKey == original.sortKey)
        #expect(saved.createdAt == now)
        #expect(saved.updatedAt == edited)
    }

    @Test("保存された値が読めない種類なら、タイトルの入力方法は未設定、取得の状態は未取得として読む")
    func unknownStoredValues() throws {
        let context = ModelContext(container)
        context.insert(RecipeRecord(id: UUID(), url: "https://example.com/a", title: nil, titleSourceValue: "future", titleFetchStateValue: "future", tags: [], sortKey: 0, createdAt: now, updatedAt: now))
        context.insert(TrashedRecipeRecord(id: UUID(), url: "https://example.com/b", title: nil, titleSourceValue: "future", titleFetchStateValue: "future", tags: [], sortKey: 0, createdAt: now, updatedAt: now, deletedAt: now))
        try context.save()
        let listed = try #require(try repository.recipes().first)
        #expect(listed.titleSource == .none)
        #expect(listed.titleFetchState == .notFetched)
        let trashed = try #require(try repository.trashedRecipes(now: now).first)
        #expect(trashed.recipe.titleSource == .none)
        #expect(trashed.recipe.titleFetchState == .notFetched)
    }

    @Test("同じURLの記録があれば保存せず、既存の記録を返す")
    func duplicateActive() throws {
        let existing = try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        #expect(throws: RecipeRepositoryError.duplicate(.active(existing))) {
            try repository.add(url: " HTTPS://EXAMPLE.COM:443/a ", title: .manual("別名"), tags: ["主菜"], now: now)
        }
        #expect(try repository.recipes().count == 1)
    }

    @Test("タイトルやタグが同じでもURLが違えば保存できる")
    func sameTitleDifferentURL() throws {
        try repository.add(url: "https://example.com/a", title: .manual("肉じゃが"), tags: ["主菜"], now: now)
        try repository.add(url: "https://example.com/b", title: .manual("肉じゃが"), tags: ["主菜"], now: now)
        #expect(try repository.recipes().count == 2)
    }

    @Test("ごみ箱に同じURLがあれば、ごみ箱の記録を案内する")
    func duplicateTrashed() throws {
        let recipe = try repository.add(url: "https://example.com/a", title: .manual("肉じゃが"), tags: [], now: now)
        try repository.moveToTrash(id: recipe.id, now: now)
        #expect(throws: RecipeRepositoryError.duplicate(.trashed(TrashedRecipe(recipe: recipe, deletedAt: now)))) {
            try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        }
    }

    @Test("同じURLが一覧とごみ箱の両方にあれば一覧の記録を、ごみ箱に複数あれば最後に削除した記録を案内する")
    func duplicatePreference() throws {
        let url = "https://example.com/a"
        let first = try repository.add(url: url, title: .manual("1回目"), tags: [], now: now)
        try repository.moveToTrash(id: first.id, now: now.addingTimeInterval(1))
        // 登録時はごみ箱との重複も止めるため、共有拡張が同時に保存した場合を直接作る
        let second = makeRecipe(url: url, createdAt: now)
        try insert(second)
        try repository.moveToTrash(id: second.id, now: now.addingTimeInterval(2))
        #expect(try repository.duplicate(of: url, now: now) == .trashed(TrashedRecipe(recipe: second, deletedAt: now.addingTimeInterval(2))))

        let third = makeRecipe(url: url, createdAt: now)
        try insert(third)
        #expect(try repository.duplicate(of: url, now: now) == .active(third))
    }

    @Test("URLを編集して別の記録と同じになる場合は保存しない。自分自身との一致は重複にしない")
    func duplicateOnEdit() throws {
        let first = try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        let second = try repository.add(url: "https://example.com/b", title: .none, tags: [], now: now)
        #expect(throws: RecipeRepositoryError.duplicate(.active(first))) {
            try repository.update(id: second.id, url: "https://example.com/a", title: .unchanged, tags: [], now: now)
        }
        let updated = try repository.update(id: first.id, url: "https://EXAMPLE.com/a", title: .unchanged, tags: ["副菜"], now: now)
        #expect(updated.tags == ["副菜"])
    }

    @Test("削除した記録はごみ箱へ移り、一覧・検索の対象から外れる。復元すると元の位置に戻る")
    func trashAndRestore() throws {
        let a = try repository.add(url: "https://example.com/a", title: .manual("A"), tags: [], now: now)
        let b = try repository.add(url: "https://example.com/b", title: .manual("B"), tags: [], now: now.addingTimeInterval(1))
        let c = try repository.add(url: "https://example.com/c", title: .manual("C"), tags: [], now: now.addingTimeInterval(2))
        try repository.moveToTrash(id: b.id, now: now.addingTimeInterval(10))
        #expect(try repository.recipes().map(\.id) == [c.id, a.id])
        #expect(try repository.trashedRecipes(now: now).map(\.id) == [b.id])
        #expect(try repository.trashedRecipes(now: now).first?.deletedAt == now.addingTimeInterval(10))

        try repository.restore(id: b.id, now: now)
        #expect(try repository.recipes().map(\.id) == [c.id, b.id, a.id])
        #expect(try repository.trashedRecipes(now: now).isEmpty)
    }

    @Test("ごみ箱は削除が新しい順に並べる")
    func trashOrder() throws {
        let recipes = try (1...3).map { index in
            try repository.add(url: "https://example.com/\(index)", title: .none, tags: [], now: now)
        }
        try repository.moveToTrash(id: recipes[1].id, now: now.addingTimeInterval(1))
        try repository.moveToTrash(id: recipes[0].id, now: now.addingTimeInterval(3))
        try repository.moveToTrash(id: recipes[2].id, now: now.addingTimeInterval(2))
        #expect(try repository.trashedRecipes(now: now).map(\.id) == [recipes[0].id, recipes[2].id, recipes[1].id])
    }

    @Test("一覧に同じURLの記録があれば、ごみ箱から戻さない")
    func restoreBlockedByDuplicate() throws {
        let original = try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        try repository.moveToTrash(id: original.id, now: now)
        // 登録時はごみ箱との重複も止めるため、共有拡張が同時に保存した場合を直接作る
        let concurrent = Recipe(id: UUID(), url: "https://example.com/a", title: nil, titleSource: .none, titleFetchState: .unsupported, tags: [], sortKey: 0, createdAt: now, updatedAt: now)
        let context = ModelContext(container)
        context.insert(RecipeRecord(concurrent))
        try context.save()
        #expect(throws: RecipeRepositoryError.duplicate(.active(concurrent))) {
            try repository.restore(id: original.id, now: now)
        }
        #expect(try repository.trashedRecipes(now: now).count == 1)
    }

    @Test("ごみ箱は削除日時から30日を過ぎた記録だけを完全に削除する")
    func purge() throws {
        let old = try repository.add(url: "https://example.com/old", title: .none, tags: [], now: now)
        let recent = try repository.add(url: "https://example.com/recent", title: .none, tags: [], now: now)
        try repository.moveToTrash(id: old.id, now: now)
        try repository.moveToTrash(id: recent.id, now: now.addingTimeInterval(24 * 60 * 60))
        let removed = try repository.purgeExpiredTrash(now: now.addingTimeInterval(30 * 24 * 60 * 60))
        #expect(removed == 1)
        #expect(try repository.trashedRecipes(now: now).map(\.id) == [recent.id])
    }

    @Test("削除日時から30日を過ぎた記録は、消す処理の前でも、ごみ箱に表示せず、戻せない")
    func expiredIsGone() throws {
        let recipe = try repository.add(url: "https://example.com/a", title: .manual("肉じゃが"), tags: [], now: now)
        try repository.moveToTrash(id: recipe.id, now: now)
        #expect(try repository.trashedRecipes(now: now.addingTimeInterval(30 * day - 1)).map(\.id) == [recipe.id])

        let expired = now.addingTimeInterval(30 * day)
        #expect(try repository.trashedRecipes(now: expired).isEmpty)
        #expect(throws: RecipeRepositoryError.notFound) {
            try repository.restore(id: recipe.id, now: expired)
        }
        #expect(try repository.recipes().isEmpty)
    }

    @Test("削除日時から30日になる直前までは戻せる")
    func restoreJustBeforeExpiry() throws {
        let recipe = try repository.add(url: "https://example.com/a", title: .manual("肉じゃが"), tags: [], now: now)
        try repository.moveToTrash(id: recipe.id, now: now)
        #expect(try repository.restore(id: recipe.id, now: now.addingTimeInterval(30 * day - 1)) == recipe)
    }

    @Test("ごみ箱に同じURLがあっても、削除日時から30日を過ぎていれば新しく登録でき、古い記録は残らない")
    func addReplacesExpired() throws {
        let url = "https://example.com/a"
        let old = try repository.add(url: url, title: .manual("古いタイトル"), tags: ["主菜"], now: now)
        try repository.moveToTrash(id: old.id, now: now)
        #expect(throws: RecipeRepositoryError.duplicate(.trashed(TrashedRecipe(recipe: old, deletedAt: now)))) {
            try repository.add(url: url, title: .manual("新しいタイトル"), tags: [], now: now.addingTimeInterval(30 * day - 1))
        }

        let added = try repository.add(url: "https://EXAMPLE.com:443/a", title: .manual("新しいタイトル"), tags: ["副菜"], now: now.addingTimeInterval(30 * day))
        #expect(added.id != old.id)
        #expect(try repository.recipes() == [added])
        // 期限の前の日時で読んでも見つからず、保存先から消えている
        #expect(try repository.trashedRecipes(now: now).isEmpty)
    }

    @Test("URLの編集でも、削除日時から30日を過ぎた同じURLの記録は妨げにならず、残らない。ほかのURLの記録は消さない")
    func updateReplacesExpired() throws {
        let old = try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        let other = try repository.add(url: "https://example.com/other", title: .none, tags: [], now: now)
        let recipe = try repository.add(url: "https://example.com/b", title: .manual("肉じゃが"), tags: [], now: now)
        try repository.moveToTrash(id: old.id, now: now)
        try repository.moveToTrash(id: other.id, now: now)

        let updated = try repository.update(id: recipe.id, url: "https://example.com/a", title: .unchanged, tags: [], now: now.addingTimeInterval(30 * day))
        #expect(updated.url == "https://example.com/a")
        #expect(try repository.recipes() == [updated])
        #expect(try repository.trashedRecipes(now: now).map(\.id) == [other.id])
    }

    @Test("全件消去は、削除日時から30日を過ぎて画面に出ない記録も消す")
    func emptyTrashWithExpired() throws {
        let old = try repository.add(url: "https://example.com/old", title: .none, tags: [], now: now)
        let recent = try repository.add(url: "https://example.com/recent", title: .none, tags: [], now: now)
        try repository.moveToTrash(id: old.id, now: now)
        try repository.moveToTrash(id: recent.id, now: now.addingTimeInterval(day))
        #expect(try repository.trashedRecipes(now: now.addingTimeInterval(30 * day)).map(\.id) == [recent.id])
        try repository.emptyTrash()
        #expect(try repository.trashedRecipes(now: now).isEmpty)
    }

    @Test("完全削除・全件消去は件数を返す")
    func emptyTrash() throws {
        for index in 1...3 {
            let recipe = try repository.add(url: "https://example.com/\(index)", title: .none, tags: [], now: now)
            try repository.moveToTrash(id: recipe.id, now: now)
        }
        let first = try #require(try repository.trashedRecipes(now: now).first)
        try repository.deletePermanently(id: first.id)
        #expect(try repository.emptyTrash() == 2)
        #expect(try repository.trashedRecipes(now: now).isEmpty)
    }

    @Test("並べ替えた順序を保存する。間が詰まっても全体を振り直して順序を保つ")
    func reorder() throws {
        let a = try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        let b = try repository.add(url: "https://example.com/b", title: .none, tags: [], now: now.addingTimeInterval(1))
        let c = try repository.add(url: "https://example.com/c", title: .none, tags: [], now: now.addingTimeInterval(2))
        // 表示順は c, b, a。a を c と b の間へ移す
        try repository.move(id: a.id, above: c.id, below: b.id)
        #expect(try repository.recipes().map(\.id) == [c.id, a.id, b.id])

        for _ in 0..<80 {
            try repository.move(id: b.id, above: c.id, below: a.id)
            try repository.move(id: a.id, above: c.id, below: b.id)
        }
        #expect(try repository.recipes().map(\.id) == [c.id, a.id, b.id])
    }

    /// 一覧の表示順が names のとおりになるように登録する
    private func addInOrder(_ names: [String]) throws -> [String: UUID] {
        var ids: [String: UUID] = [:]
        for (offset, name) in names.reversed().enumerated() {
            let recipe = try repository.add(
                url: "https://example.com/\(name)", title: .manual(name), tags: [], now: now.addingTimeInterval(Double(offset))
            )
            ids[name] = recipe.id
        }
        return ids
    }

    private func listedNames() throws -> [String?] {
        try repository.recipes().map(\.title)
    }

    @Test("検索結果の中で並べ替えると、すぐ上に見えている記録の直後に入る", arguments: 1...3)
    func reorderAmongHidden(hiddenCount: Int) throws {
        let hidden = (1...hiddenCount).map { "隠れ\($0)" }
        let ids = try addInOrder(["上"] + hidden + ["下", "動かす"])
        try repository.move(id: #require(ids["動かす"]), above: ids["上"], below: ids["下"])
        #expect(try listedNames() == ["上", "動かす"] + hidden + ["下"])
    }

    @Test("検索結果の一番上へ動かすと、すぐ下に見えている記録の直前に入る")
    func reorderToTopAmongHidden() throws {
        let ids = try addInOrder(["隠れ1", "隠れ2", "下", "動かす"])
        try repository.move(id: #require(ids["動かす"]), above: nil, below: ids["下"])
        #expect(try listedNames() == ["隠れ1", "隠れ2", "動かす", "下"])
    }

    @Test("検索結果の一番下へ動かすと、すぐ上に見えている記録の直後に入る")
    func reorderToBottomAmongHidden() throws {
        let ids = try addInOrder(["動かす", "上", "隠れ1", "隠れ2"])
        try repository.move(id: #require(ids["動かす"]), above: ids["上"], below: nil)
        #expect(try listedNames() == ["上", "動かす", "隠れ1", "隠れ2"])
    }

    @Test("並べ替えで全体を振り直しても、ごみ箱の記録は元の位置に戻る")
    func restoreAfterRenumbering() throws {
        let ids = try addInOrder(["A", "B", "C", "D"])
        let (b, c, d) = try (#require(ids["B"]), #require(ids["C"]), #require(ids["D"]))
        try repository.moveToTrash(id: c, now: now)
        for _ in 0..<80 {
            try repository.move(id: d, above: ids["A"], below: b)
            try repository.move(id: b, above: ids["A"], below: d)
        }
        try repository.restore(id: c, now: now)
        // B と C の上下は、並べ替える前と変わらない。D は、ごみ箱の C よりも上へ動かした
        #expect(try listedNames() == ["A", "B", "D", "C"])
    }

    @Test("新しく登録した記録は、後からごみ箱から戻した記録よりも上に入る", arguments: 1...3)
    func newRecordStaysAboveRestored(trashedCount: Int) throws {
        let names = ["A", "B", "C", "D"]
        let ids = try addInOrder(names)
        let trashed = try names.prefix(trashedCount).map { try #require(ids[$0]) }
        for id in trashed { try repository.moveToTrash(id: id, now: now) }
        try repository.add(url: "https://example.com/new", title: .manual("新規"), tags: [], now: now.addingTimeInterval(100))
        for id in trashed { try repository.restore(id: id, now: now) }
        #expect(try listedNames() == ["新規"] + names)
    }

    @Test("タグの候補には一覧の記録のタグだけを含める")
    func savedTags() throws {
        try repository.add(url: "https://example.com/a", title: .none, tags: ["主菜", "鶏肉"], now: now)
        let trashed = try repository.add(url: "https://example.com/b", title: .none, tags: ["ごみ箱だけ"], now: now)
        try repository.moveToTrash(id: trashed.id, now: now)
        #expect(Set(try repository.savedTags()) == ["主菜", "鶏肉"])
    }

    @Test("保存済みのタグは、同じ文字列を1つにし、表記ゆれはまとめない")
    func savedTagsKeepNotations() throws {
        try repository.add(url: "https://example.com/a", title: .none, tags: ["主菜", "ＣＵＲＲＹ"], now: now)
        try repository.add(url: "https://example.com/b", title: .none, tags: ["主菜", "curry"], now: now)
        let tags = try repository.savedTags()
        #expect(tags.count == 3)
        #expect(Set(tags) == ["主菜", "ＣＵＲＲＹ", "curry"])
    }
}
