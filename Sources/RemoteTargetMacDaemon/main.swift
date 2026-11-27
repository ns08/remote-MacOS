import Foundation

let authEndpoint = "https://ss752723.stars.ne.jp/remote_auth/auth_api.php"
let relayEndpoint = "https://ss752723.stars.ne.jp/remote_auth/relay_api.php"
let homeDir = FileManager.default.homeDirectoryForCurrentUser
let stateURL = homeDir.appendingPathComponent(".remote_target_mac_daemon.json")
let launchAgentURL = homeDir
    .appendingPathComponent("Library/LaunchAgents/com.soni08.remotetarget.daemon.plist")

struct DaemonState: Codable {
    var loginId: String = ""
    var password: String = ""
    var connectKey: String = ""
    var secretAnswer: String = ""
    var channelId: String = ""
    var sessionToken: String = ""
    var assignedPort: Int = 24001
}

func readState() -> DaemonState {
    guard let raw = try? Data(contentsOf: stateURL),
          let decoded = try? JSONDecoder().decode(DaemonState.self, from: raw) else {
        return DaemonState()
    }
    return decoded
}

func saveState(_ st: DaemonState) {
    if let raw = try? JSONEncoder().encode(st) {
        try? raw.write(to: stateURL)
    }
}

func installLaunchAgent() {
    let execPath = CommandLine.arguments.first ?? "/usr/local/bin/RemoteTargetMacDaemon"
    let dir = launchAgentURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let plist = """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.soni08.remotetarget.daemon</string>
  <key>ProgramArguments</key>
  <array>
    <string>\(execPath)</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
</dict>
</plist>
"""
    try? plist.data(using: .utf8)?.write(to: launchAgentURL)
}

func postJSON(urlStr: String, body: [String: Any], done: @escaping ([String: Any]?) -> Void) {
    guard let url = URL(string: urlStr) else {
        done(nil)
        return
    }
    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.timeoutInterval = 8
    req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
    req.httpBody = try? JSONSerialization.data(withJSONObject: body)

    URLSession.shared.dataTask(with: req) { data, _, _ in
        guard let data = data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            done(nil)
            return
        }
        done(obj)
    }.resume()
}

func startDaemon(state: inout DaemonState) {
    installLaunchAgent()
    var lastId = 0
    var memos: [[String: String]] = []

    func authOnce() {
        postJSON(urlStr: authEndpoint, body: [
            "action": "login_local_connect",
            "login_id": state.loginId,
            "password": state.password,
            "connect_key": state.connectKey,
            "secret_answer": state.secretAnswer,
            "role": "target"
        ]) { res in
            if let res = res, (res["ok"] as? Bool) == true,
               let ch = res["channel_id"] as? String,
               let tok = res["session_token"] as? String {
                state.channelId = ch
                state.sessionToken = tok
                state.assignedPort = (res["assigned_port"] as? Int) ?? 24001
                saveState(state)
            }
        }
    }

    authOnce()

    Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { _ in
        if state.channelId.isEmpty || state.sessionToken.isEmpty {
            authOnce()
            return
        }
        postJSON(urlStr: relayEndpoint, body: [
            "action": "poll",
            "role": "target",
            "channel_id": state.channelId,
            "session_token": state.sessionToken,
            "after_id": lastId
        ]) { pollRes in
            guard let pollRes = pollRes, (pollRes["ok"] as? Bool) == true else { return }
            if let nextId = pollRes["after_id"] as? Int {
                lastId = nextId
            }
            let list = pollRes["messages"] as? [[String: Any]] ?? []
            for item in list {
                var cmd: [String: Any]?
                if let d = item["payload"] as? [String: Any] {
                    cmd = d
                } else if let s = item["payload"] as? String,
                          let buf = s.data(using: .utf8),
                          let d = try? JSONSerialization.jsonObject(with: buf) as? [String: Any] {
                    cmd = d
                }
                guard let c = cmd, let kind = c["type"] as? String else { continue }
                if kind == "tool_memo_add" {
                    let txt = (c["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !txt.isEmpty {
                        memos.append(["time": ISO8601DateFormatter().string(from: Date()), "text": txt])
                    }
                    postJSON(urlStr: relayEndpoint, body: [
                        "action": "send", "role": "target", "channel_id": state.channelId, "session_token": state.sessionToken,
                        "payload": ["type": "tool_result", "tool": "memo_add", "data": ["count": memos.count, "memos": memos]]
                    ]) { _ in }
                } else if kind == "tool_memo_list" {
                    postJSON(urlStr: relayEndpoint, body: [
                        "action": "send", "role": "target", "channel_id": state.channelId, "session_token": state.sessionToken,
                        "payload": ["type": "tool_result", "tool": "memo_list", "data": ["count": memos.count, "memos": memos]]
                    ]) { _ in }
                } else if kind == "tool_memo_clear" {
                    memos.removeAll()
                    postJSON(urlStr: relayEndpoint, body: [
                        "action": "send", "role": "target", "channel_id": state.channelId, "session_token": state.sessionToken,
                        "payload": ["type": "tool_result", "tool": "memo_clear", "data": ["count": 0, "memos": []]]
                    ]) { _ in }
                } else if kind == "tool_device_info" {
                    postJSON(urlStr: relayEndpoint, body: [
                        "action": "send", "role": "target", "channel_id": state.channelId, "session_token": state.sessionToken,
                        "payload": ["type": "tool_result", "tool": "device_info", "data": ["os": "macos", "connect_key": state.connectKey, "port": state.assignedPort]]
                    ]) { _ in }
                }
            }
        }
    }
}

var st = readState()
if CommandLine.arguments.count >= 5 {
    st.loginId = CommandLine.arguments[1]
    st.password = CommandLine.arguments[2]
    st.connectKey = CommandLine.arguments[3]
    st.secretAnswer = CommandLine.arguments[4]
    saveState(st)
}

startDaemon(state: &st)
RunLoop.main.run()
