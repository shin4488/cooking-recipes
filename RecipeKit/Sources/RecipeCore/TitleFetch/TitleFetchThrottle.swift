import Foundation

/// 取得を拒否したサイトへの取得を止める期間
public enum TitleFetchThrottle {
    public static let minimumPause: TimeInterval = 24 * 60 * 60

    /// 拒否したサイトへの取得を止めているか。止める期限の日時になったら再開する
    public static func isPaused(until: Date?, now: Date) -> Bool {
        guard let until else { return false }
        return now < until
    }

    /// 拒否の応答を受けたサイトへの取得を再開できる日時。サイトが指定した待ち時間が長ければそちらに従う
    public static func pauseEnd(refusedAt: Date, retryAfter: TimeInterval?) -> Date {
        refusedAt.addingTimeInterval(max(minimumPause, retryAfter ?? 0))
    }
}
