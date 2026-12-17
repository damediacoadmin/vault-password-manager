import Foundation

// vault-mcp: a tiny MCP server (stdio, JSON-RPC 2.0) that lets an AI assistant use ONE login by
// website through the Vault Mac app. It holds no secrets itself. Every request is approved in
// Vault with a click and Touch ID. There is deliberately no tool to list, search or export the vault.
//
// fill_login (recommended): Vault fills the login into the open Chrome tab. The answer says only
// whether it worked, never the password or a one-time code.
// get_login: returns the password as text. Works only if the owner turned on "Let AI read
// passwords as text" in Vault, and then asks for Touch ID every time.

setvbuf(stdout, nil, _IOLBF, 0)
var clientName = "AI assistant"
let sessionID = UUID().uuidString

func send(_ obj: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
    print(s)
}

func reply(_ id: Any, _ result: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
func fail(_ id: Any, _ code: Int, _ msg: String) { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": msg]]) }

let siteArgs: [String: Any] = [
    "type": "object",
    "properties": [
        "site": ["type": "string", "description": "The website, for example github.com"],
        "reason": ["type": "string", "description": "One short sentence the user will see explaining why you need it"]
    ],
    "required": ["site", "reason"]
]

let tools: [[String: Any]] = [
    [
        "name": "fill_login",
        "description": "Ask the user's Vault password manager to fill the saved username and password into the sign-in page open in Chrome for one website. Open the site's sign-in page in Chrome first. You never see the password: the answer only says whether it was filled. The user must approve each request on their Mac with Touch ID, so it can take up to two minutes. Prefer this over get_login.",
        "inputSchema": siteArgs,
        "annotations": ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
    ],
    [
        "name": "get_login",
        "description": "Ask the user's Vault password manager for the username and password saved for one website, as text. Off unless the user turned on reading passwords as text in Vault; use fill_login instead whenever you can. Each request needs Touch ID. Never repeat the password back in chat.",
        "inputSchema": siteArgs,
        "annotations": ["readOnlyHint": true, "openWorldHint": false]
    ]
]

func askVault(site: String, reason: String, mode: String) -> [String: Any] {
    var dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Vault")
    #if DEBUG
    if ProcessInfo.processInfo.environment["VAULT_TEST_MODE"] == "1" { dir = dir.appendingPathComponent("Test") }   // throwaway test vault
    #endif
    let path = dir.appendingPathComponent("ai.sock").path
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return ["ok": false, "error": "Could not open a connection."] }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() where i < p.count - 1 { p[i] = b } }
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard ok == 0 else { return ["ok": false, "error": "Vault is not running on this Mac. Ask the user to open Vault."] }
    let req: [String: String] = ["site": site, "reason": reason, "client": clientName, "session": sessionID, "mode": mode]
    guard var d = try? JSONSerialization.data(withJSONObject: req) else { return ["ok": false, "error": "Bad request."] }
    d.append(0x0A)
    _ = d.withUnsafeBytes { write(fd, $0.baseAddress, d.count) }
    var buf = [UInt8](repeating: 0, count: 4096)
    var out = Data()
    while !out.contains(0x0A) {
        let n = read(fd, &buf, buf.count)
        if n <= 0 { break }
        out.append(contentsOf: buf[0..<n])
    }
    guard let line = out.split(separator: 0x0A).first,
          let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else {
        return ["ok": false, "error": "No answer from Vault."]
    }
    return obj
}

while let line = readLine(strippingNewline: true) {
    guard let data = line.data(using: .utf8),
          let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
    let method = msg["method"] as? String ?? ""
    guard let id = msg["id"] else { continue }   // notifications need no answer
    switch method {
    case "initialize":
        if let p = msg["params"] as? [String: Any], let info = p["clientInfo"] as? [String: Any], let n = info["name"] as? String {
            clientName = n.lowercased().contains("code") ? "Claude Code" : n.lowercased().contains("claude") ? "Claude app" : n
        }
        let requested = (msg["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18"
        reply(id, ["protocolVersion": requested,
                   "capabilities": ["tools": ["listChanged": false]],
                   "serverInfo": ["name": "vault", "version": "1.1"],
                   "instructions": "To sign in for the user, open the sign-in page in Chrome and call fill_login. Vault fills it without showing you the password. Each call waits for the user's Touch ID approval on their Mac."])
    case "ping":
        reply(id, [:])
    case "tools/list":
        reply(id, ["tools": tools])
    case "tools/call":
        let p = msg["params"] as? [String: Any] ?? [:]
        let name = p["name"] as? String ?? ""
        guard name == "fill_login" || name == "get_login" else { fail(id, -32602, "Unknown tool"); continue }
        let args = p["arguments"] as? [String: Any] ?? [:]
        let site = (args["site"] as? String) ?? ""
        let reason = (args["reason"] as? String) ?? ""
        let r = askVault(site: site, reason: reason, mode: name == "get_login" ? "read" : "fill")
        if (r["ok"] as? Bool) == true, name == "fill_login" {
            // Only the outcome. The broker sends nothing secret for fills; this never forwards a field it did not expect.
            reply(id, ["content": [["type": "text", "text": "Filled the saved login for \(r["site"] ?? site) into the open Chrome tab. Submit the form to sign in."]], "isError": false])
        } else if (r["ok"] as? Bool) == true {
            var text = "Site: \(r["site"] ?? site)\nUsername: \(r["username"] ?? "")\nPassword: \(r["password"] ?? "")"
            if let code = r["one_time_code"] { text += "\nOne-time code (valid about 30 seconds): \(code)" }
            reply(id, ["content": [["type": "text", "text": text]], "isError": false])
        } else {
            reply(id, ["content": [["type": "text", "text": (r["error"] as? String) ?? "Vault did not share this login."]], "isError": true])
        }
    default:
        fail(id, -32601, "Method not found")
    }
}
