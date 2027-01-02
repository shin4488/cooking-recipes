import Foundation
import RecipeCore
import SwiftData

/// 通信制御のための記録（拒否したサイトへの取得の停止）の読み書き。
/// 読み書きできないときの取得の手順をテストで確かめられるよう、TitleFetchRepository から分ける
@MainActor
protocol TitleFetchHistory {
    func pauseEnd(siteID: String) throws -> Date?
    /// 停止の期限は、すでに記録した期限より長いときだけ延ばす
    func pause(siteID: String, until: Date) throws
    /// 期限を過ぎた停止を消す
    func purge(now: Date) throws
}

/// 端末内の保存先に置く通信制御の記録
struct StoredTitleFetchHistory: TitleFetchHistory {
    let container: ModelContainer

    func pauseEnd(siteID: String) throws -> Date? {
        try container.makeContext().fetch(FetchDescriptor<TitleFetchPause>(predicate: #Predicate { $0.siteID == siteID })).first?.until
    }

    func pause(siteID: String, until: Date) throws {
        let context = container.makeContext()
        if let pause = try context.fetch(FetchDescriptor<TitleFetchPause>(predicate: #Predicate { $0.siteID == siteID })).first {
            pause.until = max(pause.until, until)
        } else {
            context.insert(TitleFetchPause(siteID: siteID, until: until))
        }
        try context.save()
    }

    /// 使わない試行日時（TitleFetchAttempt）が保存先に残っていれば、URLを残さないよう一緒に消す
    func purge(now: Date) throws {
        let context = container.makeContext()
        let attempts = try context.fetch(FetchDescriptor<TitleFetchAttempt>())
        let pauses = try context.fetch(FetchDescriptor<TitleFetchPause>()).filter {
            !TitleFetchThrottle.isPaused(until: $0.until, now: now)
        }
        guard !attempts.isEmpty || !pauses.isEmpty else { return }
        for item in attempts { context.delete(item) }
        for item in pauses { context.delete(item) }
        try context.save()
    }
}
