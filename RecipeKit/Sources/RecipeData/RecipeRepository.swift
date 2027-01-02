import Foundation
import RecipeCore
import SwiftData

public enum RecipeDuplicate: Equatable, Sendable {
    case active(Recipe)
    case trashed(TrashedRecipe)
}

public enum RecipeRepositoryError: Error, Equatable {
    case duplicate(RecipeDuplicate)
    case notFound
}

/// 一覧とごみ箱の記録の読み書き。本体と共有拡張の両方が使う。タイトルの自動取得に使う記録は TitleFetchRepository が扱う
@MainActor
public final class RecipeRepository {
    private let container: ModelContainer

    public init(container: ModelContainer) {
        self.container = container
    }

    // MARK: - 読み込み

    /// 並び順（小さい順）、同じ値なら新しい順
    public func recipes() throws -> [Recipe] {
        try container.makeContext().fetch(FetchDescriptor(sortBy: RecipeRecord.listOrder)).map(\.recipe)
    }

    /// 削除が新しい順。削除日時から30日を過ぎた記録は、まだ消していなくても含めない
    public func trashedRecipes(now: Date = .now) throws -> [TrashedRecipe] {
        try container.makeContext().fetch(FetchDescriptor(sortBy: TrashedRecipeRecord.trashOrder))
            .filter { !$0.isExpired(now: now) }
            .map(\.trashedRecipe)
    }

    /// 一覧の記録に付いているタグ。ごみ箱の記録だけに付いているタグは含めない
    public func savedTags() throws -> [String] {
        var descriptor = FetchDescriptor<RecipeRecord>()
        descriptor.propertiesToFetch = [\.tags]
        return TagRules.savedTags(in: try container.makeContext().fetch(descriptor).map(\.tags))
    }

    /// 同じURL（前後の空白・スキームとホストの大小文字・既定ポートの違いを除く）の記録。ごみ箱の、削除日時から30日を過ぎた記録は除く
    public func duplicate(of url: String, excluding id: UUID? = nil, now: Date = .now) throws -> RecipeDuplicate? {
        try duplicate(of: url, excluding: id, in: container.makeContext(), now: now)
    }

    // MARK: - 登録・編集

    @discardableResult
    public func add(url: String, title: TitleInput, tags: [String], now: Date = .now) throws -> Recipe {
        let context = container.makeContext()
        if let duplicate = try duplicate(of: url, excluding: nil, in: context, now: now) {
            throw RecipeRepositoryError.duplicate(duplicate)
        }
        try deleteExpiredTrash(of: url, in: context, now: now)
        let minimum = try minimumSortKey(in: context)
        let recipe = RecipeEditing.newRecipe(url: url, title: title, tags: tags, sortKey: SortOrder.keyForNewItem(currentMinimum: minimum), now: now)
        context.insert(RecipeRecord(recipe))
        try context.save()
        return recipe
    }

    @discardableResult
    public func update(id: UUID, url: String, title: TitleInput, tags: [String], now: Date = .now) throws -> Recipe {
        let context = container.makeContext()
        guard let record = try context.recipeRecord(id) else { throw RecipeRepositoryError.notFound }
        if let duplicate = try duplicate(of: url, excluding: id, in: context, now: now) {
            throw RecipeRepositoryError.duplicate(duplicate)
        }
        try deleteExpiredTrash(of: url, in: context, now: now)
        let recipe = RecipeEditing.updated(record.recipe, url: url, title: title, tags: tags, now: now)
        record.apply(recipe)
        try context.save()
        return recipe
    }

    /// 画面で上に見えている記録の直後に移す。上に見えている記録がなければ、下に見えている記録の直前に移す。
    /// 検索で隠れている記録とごみ箱の記録は、動かさない記録どうしの上下を保つ。間が詰まっていれば、ごみ箱も含めて並び順を振り直す
    public func move(id: UUID, above: UUID?, below: UUID?) throws {
        let context = container.makeContext()
        guard let record = try context.recipeRecord(id) else { throw RecipeRepositoryError.notFound }
        var ordered = try allRecords(in: context).filter { $0.id != id }
        let index = above.flatMap { above in ordered.firstIndex { $0.id == above }.map { $0 + 1 } }
            ?? below.flatMap { below in ordered.firstIndex { $0.id == below } }
            ?? ordered.endIndex
        let aboveKey = index > 0 ? ordered[index - 1].sortKey : nil
        let belowKey = index < ordered.count ? ordered[index].sortKey : nil
        if let key = SortOrder.keyBetween(above: aboveKey, below: belowKey) {
            record.sortKey = key
        } else {
            ordered.insert(record, at: index)
            for (offset, item) in ordered.enumerated() {
                item.sortKey = Double(offset)
            }
        }
        try context.save()
    }

    /// 一覧とごみ箱の記録を、並び順に並べたもの
    private func allRecords(in context: ModelContext) throws -> [any RecipeFields] {
        let listed: [any RecipeFields] = try context.fetch(FetchDescriptor<RecipeRecord>())
        let trashed: [any RecipeFields] = try context.fetch(FetchDescriptor<TrashedRecipeRecord>())
        return (listed + trashed).sorted { ($0.sortKey, $1.createdAt) < ($1.sortKey, $0.createdAt) }
    }

    /// 一覧とごみ箱の記録の、並び順の値の最小値。ごみ箱も含めるのは、新しい記録を、後から戻す記録よりも上に入れるため
    private func minimumSortKey(in context: ModelContext) throws -> Double? {
        var listed = FetchDescriptor<RecipeRecord>(sortBy: [SortDescriptor(\.sortKey)])
        listed.fetchLimit = 1
        var trashed = FetchDescriptor<TrashedRecipeRecord>(sortBy: [SortDescriptor(\.sortKey)])
        trashed.fetchLimit = 1
        return try [context.fetch(listed).first?.sortKey, context.fetch(trashed).first?.sortKey].compactMap(\.self).min()
    }

    // MARK: - ごみ箱

    /// 記録一式をごみ箱へ移す。移動は1回の保存で行い、失敗したら移動前の状態のまま
    public func moveToTrash(id: UUID, now: Date = .now) throws {
        let context = container.makeContext()
        guard let record = try context.recipeRecord(id) else { throw RecipeRepositoryError.notFound }
        context.insert(TrashedRecipeRecord(TrashedRecipe(recipe: record.recipe, deletedAt: now)))
        context.delete(record)
        try context.save()
    }

    /// 元の並び順の位置に戻す。同じURLの記録が一覧にあれば戻さない。削除日時から30日を過ぎた記録は、ないものとして扱う
    @discardableResult
    public func restore(id: UUID, now: Date = .now) throws -> Recipe {
        let context = container.makeContext()
        guard let trashed = try context.trashedRecipeRecord(id), !trashed.isExpired(now: now) else { throw RecipeRepositoryError.notFound }
        let recipe = trashed.recipe
        if let duplicate = try activeDuplicate(of: recipe.url, excluding: nil, in: context) {
            throw RecipeRepositoryError.duplicate(.active(duplicate))
        }
        context.insert(RecipeRecord(recipe))
        context.delete(trashed)
        try context.save()
        return recipe
    }

    public func deletePermanently(id: UUID) throws {
        let context = container.makeContext()
        guard let trashed = try context.trashedRecipeRecord(id) else { throw RecipeRepositoryError.notFound }
        context.delete(trashed)
        try context.save()
    }

    /// ごみ箱の記録をすべて完全に削除する。返す件数には、画面に出していない、削除日時から30日を過ぎた記録も含む
    @discardableResult
    public func emptyTrash() throws -> Int {
        let context = container.makeContext()
        let records = try context.fetch(FetchDescriptor<TrashedRecipeRecord>())
        for item in records { context.delete(item) }
        try context.save()
        return records.count
    }

    /// 削除日時から30日を過ぎた記録を完全に削除する
    @discardableResult
    public func purgeExpiredTrash(now: Date = .now) throws -> Int {
        let context = container.makeContext()
        let records = try context.fetch(FetchDescriptor<TrashedRecipeRecord>()).filter { $0.isExpired(now: now) }
        for item in records { context.delete(item) }
        try context.save()
        return records.count
    }

    #if DEBUG
    /// 件数の多い状態を確かめるための見本。重複判定をせずに1回の保存でまとめて入れる
    public func insertSamples(count: Int, make: (Int) -> (url: String, title: String?, tags: [String])) throws {
        let context = container.makeContext()
        let now = Date.now
        for index in 0..<count {
            let sample = make(index)
            let recipe = RecipeEditing.newRecipe(
                url: sample.url,
                title: sample.title.map(TitleInput.manual) ?? .none,
                tags: sample.tags,
                sortKey: Double(index),
                now: now.addingTimeInterval(-Double(index))
            )
            context.insert(RecipeRecord(recipe))
        }
        try context.save()
    }
    #endif

    // MARK: - 内部

    private func duplicate(of url: String, excluding id: UUID?, in context: ModelContext, now: Date) throws -> RecipeDuplicate? {
        if let active = try activeDuplicate(of: url, excluding: id, in: context) {
            return .active(active)
        }
        let key = RecipeURL.duplicateKey(for: url)
        let trashed = try context.fetch(FetchDescriptor(sortBy: TrashedRecipeRecord.trashOrder))
        return trashed
            .first { $0.id != id && !$0.isExpired(now: now) && RecipeURL.duplicateKey(for: $0.url) == key }
            .map { .trashed($0.trashedRecipe) }
    }

    /// 同じURLの、削除日時から30日を過ぎた記録を消す。1つのURLの記録を、一覧とごみ箱を合わせて1件に保つため
    private func deleteExpiredTrash(of url: String, in context: ModelContext, now: Date) throws {
        let key = RecipeURL.duplicateKey(for: url)
        for item in try context.fetch(FetchDescriptor<TrashedRecipeRecord>()) where item.isExpired(now: now) && RecipeURL.duplicateKey(for: item.url) == key {
            context.delete(item)
        }
    }

    private func activeDuplicate(of url: String, excluding id: UUID?, in context: ModelContext) throws -> Recipe? {
        let key = RecipeURL.duplicateKey(for: url)
        var descriptor = FetchDescriptor<RecipeRecord>()
        descriptor.propertiesToFetch = [\.id, \.url]
        return try context.fetch(descriptor)
            .first { $0.id != id && RecipeURL.duplicateKey(for: $0.url) == key }
            .map(\.recipe)
    }
}
