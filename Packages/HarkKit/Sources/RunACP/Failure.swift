import Foundation

/// What to tell the user when a run doesn't end well.
enum Failure {
    static let unreadable = "看不懂 agent 的回應，它可能不支援 ACP 第 \(Initialize.version) 版。"

    static let flooded = "Agent 送來一大段沒有換行的資料，已經停止。"

    static func version(_ theirs: Int) -> String {
        "這個 agent 使用 ACP 第 \(theirs) 版，Hark 只支援第 \(Initialize.version) 版。"
    }

    /// Nil when the agent simply got to the end.
    static func stop(_ reason: String) -> String? {
        switch reason {
        case "end_turn", "cancelled": nil
        case "max_tokens": "已達到 token 上限，回覆還沒寫完。"
        case "max_turn_requests": "已達到這一輪的步驟上限，工作還沒做完。"
        case "refusal": "Agent 拒絕繼續這項工作。"
        default: "Agent 提前停止，原因是「\(reason)」。"
        }
    }

    static func error(_ error: RPCError) -> String {
        if error.code == -32000 {
            let login = "請先在終端機登入這個 agent，再試一次。"
            // Some agents use this code for other things too; their words tell.
            return error.message.isEmpty || error.message == "Authentication required" ? login : "\(login)\n\(error.message)"
        }
        return error.message.isEmpty ? "Agent 回報錯誤，代碼 \(error.code)。" : error.message
    }

    static let cannotReopen = "這個 agent 不支援回到之前的對話。再送出一次會開始新對話。"

    static func reopening(_ error: RPCError) -> String {
        "無法回到這個對話，再送出一次會開始新對話。\n\(self.error(error))"
    }

    static func steering(_ error: RPCError?) -> String {
        (["Agent 沒有收下這句話。"] + (error.map { [self.error($0)] } ?? [])).joined(separator: "\n")
    }

    static func death(_ status: Int32, _ errors: String) -> String {
        // The last lines usually say what went wrong. The bar shows eight.
        let lines = errors.replacing(#/\x1B\[[0-9;?]*[ -\/]*[@-~]/#, with: "")
            .split(whereSeparator: \.isNewline)
            .filter { $0.contains { !$0.isWhitespace } }
            .suffix(6)
            .map { $0.replacing(#/^\S*/hark/[0-9A-F-]{36}\.command: /#, with: "") }
        return (["Agent 還沒完成就結束了，結束代碼 \(status)。"] + lines).joined(separator: "\n")
    }
}
