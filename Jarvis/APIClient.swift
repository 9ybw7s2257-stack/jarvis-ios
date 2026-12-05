import Foundation
import os

enum APIError: LocalizedError {
    case badURL
    case http(Int, String)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "服务器地址不对"
        case .http(let code, let body): return "HTTP \(code)：\(body.prefix(120))"
        case .decoding(let msg): return "解析失败：\(msg)"
        }
    }
}

/// 极简 API 客户端：URLSession + Codable。
///
/// 2026-12-04 加双地址：家里局域网地址出门就不可达，
/// 每次请求先试「上次成功的地址」，失败再试备用的内网穿透地址，
/// 成功后记住，避免出门后整个 App 卡在"正在补传"。
struct APIClient {
    let server: String
    let backup: String
    let token: String
    /// 单请求超时（秒）。回顾页要快速失败，不能用 15 秒干等
    let timeout: TimeInterval

    /// 上次请求成功的地址（进程内缓存）
    static var lastGood: String?
    private static let log = Logger(subsystem: "com.jarvis.api", category: "http")

    init(server: String, token: String, backup: String = "", timeout: TimeInterval = 15) {
        self.server = server.trimmedTrailingSlash
        self.backup = backup.trimmedTrailingSlash
        self.token = token
        self.timeout = timeout
    }

    private func candidates() -> [String] {
        var arr: [String] = []
        if let g = Self.lastGood, !g.isEmpty { arr.append(g) }
        if !server.isEmpty, !arr.contains(server) { arr.append(server) }
        if !backup.isEmpty, !arr.contains(backup) { arr.append(backup) }
        return arr
    }

    private func mkurl(_ base: String, _ path: String) throws -> URL {
        guard let u = URL(string: base + path) else { throw APIError.badURL }
        return u
    }

    /// 真正的发请求：网络层错误才换地址重试；HTTP 4xx/5xx 不换（换也没用）
    private func send(_ path: String, method: String = "GET", body: Data? = nil) async throws -> (Data, URLResponse) {
        var lastError: Error = APIError.badURL
        for base in candidates() {
            var req = URLRequest(url: try mkurl(base, path))
            req.httpMethod = method
            req.timeoutInterval = self.timeout
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                req.httpBody = body
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    Self.log.error("HTTP \(http.statusCode) \(method, privacy: .public) \(path, privacy: .public) body=\(String(data: data.prefix(200), encoding: .utf8) ?? "", privacy: .public)")
                    throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
                }
                Self.lastGood = base
                Self.log.notice("OK \(method, privacy: .public) \(path, privacy: .public) via \(base, privacy: .public)")
                return (data, resp)
            } catch let e as APIError {
                throw e
            } catch {
                if let e = error as? URLError {
                    Self.log.error("FAIL \(method, privacy: .public) \(path, privacy: .public) \(base, privacy: .public) code=\(e.code.rawValue)")
                } else {
                    Self.log.error("FAIL \(method, privacy: .public) \(path, privacy: .public) \(String(describing: error), privacy: .public)")
                }
                lastError = error
                continue
            }
        }
        throw lastError
    }

    /// 上传音频文件（端侧 ASR 失败时兜底，让服务器转写）
    func postMultipart(_ path: String, fileURL: URL, fields: [String: String]) async throws -> Data {
        let boundary = "----jarvis\(Int(Date().timeIntervalSince1970))"
        var body = Data()
        for (k, v) in fields {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(k)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(v)\r\n".data(using: .utf8)!)
        }
        let fileData = try Data(contentsOf: fileURL)
        let ext = fileURL.pathExtension.isEmpty ? "aac" : fileURL.pathExtension
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"seg.\(ext)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/\(ext)\r\n\r\n".data(using: .utf8)!)
        body.append(fileData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)

        var lastError: Error = APIError.badURL
        for base in candidates() {
            var req = URLRequest(url: try mkurl(base, path))
            req.httpMethod = "POST"
            req.timeoutInterval = max(self.timeout, 60)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
                }
                Self.lastGood = base
                return data
            } catch let e as APIError {
                throw e
            } catch {
                lastError = error
                continue
            }
        }
        throw lastError
    }

    func get<T: Decodable>(_ path: String, as type: T.Type) async throws -> T {
        do {
            let (data, _) = try await send(path)
            Self.writeCache(path, data)          // 成功就落盘，服务器挂了还能看历史
            do { return try JSONDecoder().decode(T.self, from: data) }
            catch { throw APIError.decoding(String(describing: error)) }
        } catch {
            if let data = Self.readCache(path),
               let v = try? JSONDecoder().decode(T.self, from: data) {
                Self.log.notice("cache hit \(path, privacy: .public)")
                return v
            }
            throw error
        }
    }

    // MARK: - 本地缓存（服务器不可用时仍能看历史）

    private static func cacheDir() -> URL? {
        guard let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("api_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func cacheFile(_ path: String) -> URL? {
        guard let dir = cacheDir() else { return nil }
        let name = path.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression)
        return dir.appendingPathComponent(name + ".json")
    }

    private static func writeCache(_ path: String, _ data: Data) {
        guard let f = cacheFile(path) else { return }
        try? data.write(to: f, options: .atomic)
    }

    private static func readCache(_ path: String) -> Data? {
        guard let f = cacheFile(path) else { return nil }
        return try? Data(contentsOf: f)
    }

    func post<T: Decodable>(_ path: String, json: [String: Any], as type: T.Type) async throws -> T {
        let body = try JSONSerialization.data(withJSONObject: json)
        let (data, _) = try await send(path, method: "POST", body: body)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw APIError.decoding(String(describing: error)) }
    }
}

extension String {
    var trimmedTrailingSlash: String {
        hasSuffix("/") ? String(dropLast()) : self
    }
}
