import Foundation
import RecipeCore
import SwiftData
import Testing
@testable import RecipeData

@MainActor
@Suite("タイトルの自動取得の記録")
struct TitleFetchRepositoryTests {
    private let container: ModelContainer
    private let repository: RecipeRepository
    private let titleFetch: TitleFetchRepository
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    init() throws {
        container = try RecipeContainer.inMemory()
        repository = RecipeRepository(container: container)
        titleFetch = TitleFetchRepository(container: container)
    }

    private func states() throws -> [UUID: TitleFetchState] {
        try Dictionary(uniqueKeysWithValues: repository.recipes().map { ($0.id, $0.titleFetchState) })
    }

    @Test("取得を待つ記録だけを、一覧の順に返す")
    func awaitingFetch() throws {
        let older = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        try repository.add(url: "https://www.sirogohan.com/recipe/karaage/", title: .manual("唐揚げ"), tags: [], now: now)
        try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        let newer = try repository.add(url: "https://www.kewpie.co.jp/recipes/recipe/QP00000001/", title: .none, tags: [], now: now.addingTimeInterval(1))
        #expect(try titleFetch.recipesAwaitingFetch().map(\.id) == [newer.id, older.id])

        _ = titleFetch.begin(newer, now: now)
        #expect(try titleFetch.recipesAwaitingFetch().map(\.id) == [older.id])
    }

    @Test("取得してよければ取得中にし、取得したタイトルを反映する")
    func beginAndFinish() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        #expect(fetching.titleFetchState == .fetching)
        #expect(site.id == "sirogohan")
        #expect(try states()[recipe.id] == .fetching)

        let fetched = titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now.addingTimeInterval(5))
        #expect(fetched?.title == "肉じゃが")
        #expect(fetched?.titleSource == .fetched)
        #expect(try repository.recipes().first == fetched)
    }

    @Test("取得を始められるのは、手入力・共有のタイトルがなく、取得を待つ記録だけ")
    func beginOnlyAwaiting() throws {
        let manual = try repository.add(url: "https://www.sirogohan.com/recipe/karaage/", title: .manual("唐揚げ"), tags: [], now: now)
        let shared = try repository.add(url: "https://www.sirogohan.com/recipe/tonjiru/", title: .shared("豚汁"), tags: [], now: now)
        let unsupported = try repository.add(url: "https://example.com/a", title: .none, tags: [], now: now)
        #expect(titleFetch.begin(manual, now: now) == .notStarted)
        #expect(titleFetch.begin(shared, now: now) == .notStarted)
        #expect(titleFetch.begin(unsupported, now: now) == .notStarted)
        #expect(try states() == [manual.id: .notFetched, shared.id: .notFetched, unsupported.id: .unsupported])
    }

    @Test("拒否したサイトへの取得を止めている間は、通信せずに取得を待つ。止める期限の日時になったら取得する")
    func waitWhilePaused() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        try titleFetch.history.pause(siteID: "sirogohan", until: now.addingTimeInterval(60))
        #expect(titleFetch.begin(recipe, now: now.addingTimeInterval(59)) == .notStarted)
        #expect(try titleFetch.recipesAwaitingFetch().map(\.id) == [recipe.id])

        guard case .fetch = titleFetch.begin(recipe, now: now.addingTimeInterval(60)) else {
            Issue.record("止める期限の日時になっても取得しなかった")
            return
        }
    }

    @Test("URLを変えてすぐ元に戻した記録は、時間をあけずに取得し直す")
    func refetchAfterUndoingURL() throws {
        let url = "https://www.sirogohan.com/recipe/nikujyaga/"
        let recipe = try repository.add(url: url, title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now)
        try repository.update(id: recipe.id, url: "https://www.sirogohan.com/recipe/karaage/", title: .unchanged, tags: [], now: now.addingTimeInterval(1))
        let undone = try repository.update(id: recipe.id, url: url, title: .unchanged, tags: [], now: now.addingTimeInterval(2))
        #expect(undone.title == nil)

        guard case .fetch(let again, _) = titleFetch.begin(undone, now: now.addingTimeInterval(3)) else {
            Issue.record("元に戻したURLを取得し直さなかった")
            return
        }
        titleFetch.finish(again, site: site, outcome: .fetched("肉じゃが"), now: now.addingTimeInterval(4))
        #expect(try repository.recipes().first?.title == "肉じゃが")
    }

    @Test("完全に削除してすぐに登録し直した記録は、時間をあけずに取得する")
    func refetchAfterReadding() throws {
        let url = "https://www.sirogohan.com/recipe/nikujyaga/"
        let first = try repository.add(url: url, title: .none, tags: [], now: now)
        _ = titleFetch.begin(first, now: now)
        try repository.moveToTrash(id: first.id, now: now)
        try repository.deletePermanently(id: first.id)

        let again = try repository.add(url: url, title: .none, tags: [], now: now.addingTimeInterval(1))
        guard case .fetch = titleFetch.begin(again, now: now.addingTimeInterval(1)) else {
            Issue.record("登録し直した記録を取得しなかった")
            return
        }
    }

    @Test("取得できなかった記録は、時間がたっても自動で取得し直さない", arguments: [TitleFetchOutcome.failed, .notFound, .refused(statusCode: 429, retryAfter: nil)])
    func noAutomaticRetry(outcome: TitleFetchOutcome) throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        titleFetch.finish(fetching, site: site, outcome: outcome, now: now)
        #expect(try titleFetch.recipesAwaitingFetch().isEmpty)
        #expect(titleFetch.begin(recipe, now: now.addingTimeInterval(2 * day)) == .notStarted)
        #expect(try states()[recipe.id] == .failed)
    }

    @Test("拒否の応答なら、24時間かサイトが指定した待ち時間の長いほうまで、そのサイトへの取得を止める")
    func pauseOnRefusal() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        titleFetch.finish(fetching, site: site, outcome: .refused(statusCode: 429, retryAfter: 60), now: now)
        #expect(try titleFetch.history.pauseEnd(siteID: "sirogohan") == now.addingTimeInterval(day))
        #expect(try states()[recipe.id] == .failed)

        let other = try repository.add(url: "https://www.kewpie.co.jp/recipes/recipe/QP00000001/", title: .none, tags: [], now: now)
        guard case .fetch(let otherFetching, let otherSite) = titleFetch.begin(other, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        titleFetch.finish(otherFetching, site: otherSite, outcome: .refused(statusCode: 403, retryAfter: 2 * day), now: now)
        #expect(try titleFetch.history.pauseEnd(siteID: "kewpie") == now.addingTimeInterval(2 * day))
    }

    @Test("取得中に本人がタイトルを変えた記録には、取得結果を反映しない")
    func finishIgnoresManualTitle() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/karaage/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        try repository.update(id: recipe.id, url: recipe.url, title: .manual("自分の唐揚げ"), tags: [], now: now)
        #expect(titleFetch.finish(fetching, site: site, outcome: .fetched("唐揚げ"), now: now) == nil)
        #expect(try repository.recipes().first?.title == "自分の唐揚げ")
    }

    @Test("取得中にURLが変わった記録には、旧URLの取得結果を反映しない")
    func finishIgnoresChangedURL() throws {
        let oldURL = "https://www.sirogohan.com/recipe/nikujyaga/"
        let recipe = try repository.add(url: oldURL, title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        try repository.update(id: recipe.id, url: "https://www.sirogohan.com/recipe/karaage/", title: .unchanged, tags: [], now: now)
        #expect(titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now) == nil)
        let saved = try #require(try repository.recipes().first)
        #expect(saved.title == nil)
        #expect(saved.titleFetchState == .notFetched)
    }

    @Test("取得中のまま終了した記録は、次の起動で取得失敗にし、いつ起動しても通信し直さない", arguments: [0, 2 * 24 * 60 * 60] as [TimeInterval])
    func resetInterrupted(elapsed: TimeInterval) throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        _ = titleFetch.begin(recipe, now: now)
        try titleFetch.purgeHistory(now: now.addingTimeInterval(elapsed))
        try titleFetch.resetInterrupted()
        #expect(try repository.recipes().first?.titleFetchState == .failed)
        #expect(try titleFetch.recipesAwaitingFetch().isEmpty)
    }

    @Test("取得中にごみ箱へ移した記録にも取得結果を反映し、戻した記録にタイトルが入っている")
    func finishAppliesToTrashed() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: ["主菜"], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        try repository.moveToTrash(id: recipe.id, now: now.addingTimeInterval(1))
        titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now.addingTimeInterval(5))
        let trashed = try #require(try repository.trashedRecipes(now: now).first)
        #expect(trashed.recipe.title == "肉じゃが")
        #expect(trashed.deletedAt == now.addingTimeInterval(1))

        try titleFetch.resetInterrupted()
        let restored = try repository.restore(id: recipe.id, now: now)
        #expect(restored.title == "肉じゃが")
        #expect(restored.titleSource == .fetched)
        #expect(restored.titleFetchState == .fetched)
        #expect(restored.tags == ["主菜"])
        #expect(try titleFetch.recipesAwaitingFetch().isEmpty)
    }

    @Test("ごみ箱にある間に取得が失敗で終わった記録は、戻すと取得失敗になり、取得中のまま残らない")
    func finishFailureAppliesToTrashed() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        try repository.moveToTrash(id: recipe.id, now: now)
        titleFetch.finish(fetching, site: site, outcome: .notFound, now: now)
        let restored = try repository.restore(id: recipe.id, now: now)
        #expect(restored.title == nil)
        #expect(restored.titleFetchState == .failed)
    }

    @Test("取得中のまま終了した記録は、ごみ箱にあっても次の起動で取得失敗にし、戻しても通信し直さない")
    func resetInterruptedInTrash() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        _ = titleFetch.begin(recipe, now: now)
        try repository.moveToTrash(id: recipe.id, now: now)
        try titleFetch.resetInterrupted()
        #expect(try repository.restore(id: recipe.id, now: now).titleFetchState == .failed)
        #expect(try titleFetch.recipesAwaitingFetch().isEmpty)
    }

    @Test("取得中にごみ箱へ移して戻した記録には、あとから届いた取得結果を反映する")
    func finishAfterRestore() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        try repository.moveToTrash(id: recipe.id, now: now)
        try repository.restore(id: recipe.id, now: now)
        #expect(titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now)?.title == "肉じゃが")
        #expect(try repository.recipes().first?.titleFetchState == .fetched)
    }

    @Test("取得を待つままごみ箱へ移した記録は、ごみ箱にある間は取得せず、戻すと取得の対象になる")
    func awaitingAfterRestore() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        try repository.moveToTrash(id: recipe.id, now: now)
        #expect(try titleFetch.recipesAwaitingFetch().isEmpty)
        #expect(titleFetch.begin(recipe, now: now) == .notStarted)

        try repository.restore(id: recipe.id, now: now)
        #expect(try titleFetch.recipesAwaitingFetch().map(\.id) == [recipe.id])
    }

    @Test("取得中に完全に削除した記録の取得結果は、どこにも反映しない")
    func finishIgnoresDeletedPermanently() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        try repository.moveToTrash(id: recipe.id, now: now)
        try repository.deletePermanently(id: recipe.id)
        #expect(titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now) == nil)
        #expect(try repository.recipes().isEmpty)
        #expect(try repository.trashedRecipes(now: now).isEmpty)
    }

    @Test("停止期限を読めないときは通信せず、取得を待つ状態のまま残す。読めるようになれば取得する")
    func noFetchWhenHistoryUnreadable() throws {
        let (titleFetch, history, repository) = try failingTitleFetch()
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        history.failsReading = true
        #expect(titleFetch.begin(recipe, now: now) == .notStarted)
        #expect(try titleFetch.recipesAwaitingFetch().map(\.id) == [recipe.id])

        history.failsReading = false
        guard case .fetch = titleFetch.begin(recipe, now: now) else {
            Issue.record("読めるようになっても取得を始めなかった")
            return
        }
    }

    @Test("拒否したサイトの停止は、あとから短い期限を記録しても長いほうを保つ")
    func pauseKeepsLaterEnd() throws {
        try titleFetch.history.pause(siteID: "sirogohan", until: now.addingTimeInterval(100))
        try titleFetch.history.pause(siteID: "sirogohan", until: now.addingTimeInterval(50))
        #expect(try titleFetch.history.pauseEnd(siteID: "sirogohan") == now.addingTimeInterval(100))
        try titleFetch.history.pause(siteID: "sirogohan", until: now.addingTimeInterval(200))
        #expect(try titleFetch.history.pauseEnd(siteID: "sirogohan") == now.addingTimeInterval(200))
        #expect(try titleFetch.history.pauseEnd(siteID: "kewpie") == nil)
    }

    @Test("取得したURLの表記だけを変えて保存しても、タイトルを残し、取得し直さない")
    func notationEditKeepsFetchedTitle() throws {
        let recipe = try repository.add(url: "https://www.sirogohan.com/recipe/nikujyaga/", title: .none, tags: [], now: now)
        guard case .fetch(let fetching, let site) = titleFetch.begin(recipe, now: now) else {
            Issue.record("取得を始めなかった")
            return
        }
        titleFetch.finish(fetching, site: site, outcome: .fetched("肉じゃが"), now: now)

        let variant = "https://WWW.SIROGOHAN.COM:443/recipe/nikujyaga/"
        let updated = try repository.update(id: recipe.id, url: variant, title: .unchanged, tags: [], now: now.addingTimeInterval(300))
        #expect(updated.url == variant)
        #expect(updated.title == "肉じゃが")
        #expect(try titleFetch.recipesAwaitingFetch().isEmpty)
    }

    @Test("拒否したサイトの停止は期限まで保持し、保存先に残っているURLごとの試行日時は消す")
    func purgeHistory() throws {
        let context = ModelContext(container)
        context.insert(TitleFetchAttempt(url: "https://www.sirogohan.com/recipe/nikujyaga/", attemptedAt: now))
        try context.save()
        try titleFetch.history.pause(siteID: "sirogohan", until: now.addingTimeInterval(day))

        try titleFetch.purgeHistory(now: now.addingTimeInterval(day - 1))
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<TitleFetchAttempt>()) == 0)
        #expect(try titleFetch.history.pauseEnd(siteID: "sirogohan") == now.addingTimeInterval(day))

        try titleFetch.purgeHistory(now: now.addingTimeInterval(day))
        #expect(try titleFetch.history.pauseEnd(siteID: "sirogohan") == nil)
    }

    /// 通信制御の記録の読み込みを失敗させられる TitleFetchRepository と、その差し替え、同じ保存先の RecipeRepository
    private func failingTitleFetch() throws -> (TitleFetchRepository, FailingHistory, RecipeRepository) {
        let container = try RecipeContainer.inMemory()
        let history = FailingHistory(base: StoredTitleFetchHistory(container: container))
        return (TitleFetchRepository(container: container, history: history), history, RecipeRepository(container: container))
    }
}

/// 通信制御の記録の読み込みを失敗させる差し替え
@MainActor
private final class FailingHistory: TitleFetchHistory {
    struct Failure: Error {}

    let base: StoredTitleFetchHistory
    var failsReading = false

    init(base: StoredTitleFetchHistory) {
        self.base = base
    }

    func pauseEnd(siteID: String) throws -> Date? {
        if failsReading { throw Failure() }
        return try base.pauseEnd(siteID: siteID)
    }

    func pause(siteID: String, until: Date) throws {
        try base.pause(siteID: siteID, until: until)
    }

    func purge(now: Date) throws {
        try base.purge(now: now)
    }
}
