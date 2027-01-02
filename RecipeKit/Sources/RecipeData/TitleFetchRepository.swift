import Foundation
import RecipeCore
import SwiftData

/// `TitleFetchRepository.recipesAwaitingFetch()` で得た記録の取得を始めようとした結果
public enum TitleFetchStart: Equatable, Sendable {
    /// 「取得中」にした。通信して、結果を `TitleFetchRepository.finish` で反映する
    case fetch(Recipe, SupportedSite)
    /// 通信しない。取得の対象でないか、拒否したサイトへの取得を止めている間か、「取得中」にできなかった（記録が見つからない・書き込めないなど）か、通信制御の記録を読めなかった。
    /// 取得を待つ記録は、そのまま残す
    case notStarted
}

/// 対応サイトからのタイトルの自動取得に使う記録の読み書き。取得を待つ記録の状態と、通信制御のためのサイトごとの停止（TitleFetchHistory）を扱う。
/// 通信は呼び出し側が行う。通信制御の記録を読めないときは、通信してよいか分からないため通信しない
@MainActor
public final class TitleFetchRepository {
    private let container: ModelContainer
    /// 通信制御の記録。テストでは、読み書きの失敗を起こす差し替えを渡す
    let history: any TitleFetchHistory

    public convenience init(container: ModelContainer) {
        self.init(container: container, history: StoredTitleFetchHistory(container: container))
    }

    init(container: ModelContainer, history: any TitleFetchHistory) {
        self.container = container
        self.history = history
    }

    /// 本体がタイトルを自動取得する記録。一覧の並び順で返す
    public func recipesAwaitingFetch() throws -> [Recipe] {
        let notFetched = TitleFetchState.notFetched.rawValue
        let descriptor = FetchDescriptor<RecipeRecord>(predicate: #Predicate { $0.titleFetchStateValue == notFetched }, sortBy: RecipeRecord.listOrder)
        return try container.makeContext().fetch(descriptor).map(\.recipe).filter(\.needsTitleFetch)
    }

    /// 取得を始める。拒否したサイトへの取得を止めている間と、停止期限を読めないときは、通信せずに取得を待つ状態のまま残し、次に始めるときに判断し直す
    public func begin(_ recipe: Recipe, now: Date = .now) -> TitleFetchStart {
        guard let site = SupportedSite.fetchableSite(for: recipe.url) else { return .notStarted }
        do {
            guard !TitleFetchThrottle.isPaused(until: try history.pauseEnd(siteID: site.id), now: now),
                  let fetching = try markFetching(id: recipe.id)
            else { return .notStarted }
            return .fetch(fetching, site)
        } catch {
            return .notStarted
        }
    }

    /// 取得の結果を反映する。拒否の応答なら、そのサイトへの取得を止める。取得中にURLや本人のタイトルが変わっていれば反映しない。
    /// 取得中にごみ箱へ移した記録には、ごみ箱の中で反映する。通信は済んでいて、戻したあとに取り直さないため
    @discardableResult
    public func finish(_ fetching: Recipe, site: SupportedSite, outcome: TitleFetchOutcome, now: Date = .now) -> Recipe? {
        if case .refused(_, let retryAfter) = outcome {
            try? history.pause(siteID: site.id, until: TitleFetchThrottle.pauseEnd(refusedAt: now, retryAfter: retryAfter))
        }
        return try? apply(outcome, to: fetching, now: now)
    }

    /// 取得中のまま終了した記録を「取得失敗」にする。通信したかが分からないため、いつ起動しても取り直さない。
    /// 取得中にごみ箱へ移した記録も対象にし、戻した記録が「取得中」のまま残らないようにする
    public func resetInterrupted() throws {
        let context = container.makeContext()
        let fetching = TitleFetchState.fetching.rawValue
        let listed = try context.fetch(FetchDescriptor<RecipeRecord>(predicate: #Predicate { $0.titleFetchStateValue == fetching }))
        let trashed = try context.fetch(FetchDescriptor<TrashedRecipeRecord>(predicate: #Predicate { $0.titleFetchStateValue == fetching }))
        let records: [any RecipeFields] = listed + trashed
        guard !records.isEmpty else { return }
        records.forEach { $0.titleFetchStateValue = TitleFetchState.failed.rawValue }
        try context.save()
    }

    /// 期限を過ぎた停止を消す
    public func purgeHistory(now: Date = .now) throws {
        try history.purge(now: now)
    }

    // MARK: - 記録の取得の状態

    /// 取得の対象なら「取得中」にして返す
    private func markFetching(id: UUID) throws -> Recipe? {
        let context = container.makeContext()
        guard let record = try context.recipeRecord(id), record.recipe.needsTitleFetch else { return nil }
        record.titleFetchStateValue = TitleFetchState.fetching.rawValue
        try context.save()
        return record.recipe
    }

    private func apply(_ outcome: TitleFetchOutcome, to fetching: Recipe, now: Date) throws -> Recipe? {
        let context = container.makeContext()
        guard let record: any RecipeFields = try context.recipeRecord(fetching.id) ?? context.trashedRecipeRecord(fetching.id),
              let recipe = RecipeEditing.applying(outcome, to: record.recipe, fetchedURL: fetching.url, now: now)
        else { return nil }
        record.apply(recipe)
        try context.save()
        return recipe
    }
}
