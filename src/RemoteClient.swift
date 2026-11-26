import Foundation
import Security

// MARK: - Profile

enum RemoteProtocolKind: String, Codable, CaseIterable {
    case webdav = "WebDAV"
    case sftp = "SFTP"

    var defaultPort: Int {
        switch self {
        case .webdav: return 0
        case .sftp: return 22
        }
    }

    var hint: String {
        switch self {
        case .webdav:
            return "服务器地址可写 https://nas.example.com 或 http://192.168.1.10:5005"
        case .sftp:
            return "主机填 nas.local 或 192.168.1.10；可留空密码改用私钥"
        }
    }
}

struct RemoteProfile: Codable, Equatable {
    var id: String
    var name: String
    var kind: RemoteProtocolKind
    var host: String
    var port: Int
    var username: String
    var rootPath: String
    var privateKeyPath: String

    init(id: String = UUID().uuidString, name: String, kind: RemoteProtocolKind,
         host: String, port: Int, username: String, rootPath: String = "/",
         privateKeyPath: String = "") {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.rootPath = rootPath
        self.privateKeyPath = privateKeyPath
    }
}

final class RemoteProfileStore {
    static let shared = RemoteProfileStore()
    private let key = "filegent.remote.profiles.v1"
    private let service = "com.wilkins.filegent.remote"

    func load() -> [RemoteProfile] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let profiles = try? JSONDecoder().decode([RemoteProfile].self, from: data) else {
            return []
        }
        return profiles
    }

    func save(_ profiles: [RemoteProfile]) {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    func upsert(_ profile: RemoteProfile, password: String?) {
        var profiles = load()
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        save(profiles)
        if let password { Keychain.set(password, service: service, account: profile.id) }
    }

    func remove(_ profile: RemoteProfile) {
        save(load().filter { $0.id != profile.id })
        Keychain.delete(service: service, account: profile.id)
    }

    func password(for profile: RemoteProfile) -> String {
        Keychain.get(service: service, account: profile.id) ?? ""
    }

    func setPassword(_ password: String, for profile: RemoteProfile) {
        Keychain.set(password, service: service, account: profile.id)
    }
}

enum Keychain {
    static func set(_ value: String, service: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func get(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

// MARK: - Models

struct RemoteEntry: Hashable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modified: Date?

    var sizeDescription: String {
        if isDirectory { return "—" }
        return ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }

    var modifiedDescription: String {
        guard let modified else { return "—" }
        return FileItem.dateFormatter.string(from: modified)
    }
}

enum RemotePath {
    static func normalize(_ path: String) -> String {
        var value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.hasPrefix("/") { value = "/" + value }
        let parts = value.split(separator: "/", omittingEmptySubsequences: true)
        return "/" + parts.joined(separator: "/")
    }

    static func join(_ base: String, _ name: String) -> String {
        if name.hasPrefix("/") { return normalize(name) }
        return normalize(base + "/" + name)
    }

    static func parent(_ path: String) -> String {
        let normalized = normalize(path)
        if normalized == "/" { return "/" }
        let parent = (normalized as NSString).deletingLastPathComponent
        return parent.isEmpty ? "/" : parent
    }

    static func lastComponent(_ path: String) -> String {
        (normalize(path) as NSString).lastPathComponent
    }
}

enum RemoteError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case command(String)
    case auth
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "服务器地址无效"
        case .http(let code, let message): return "HTTP \(code)：\(message)"
        case .command(let message): return message
        case .auth: return "登录失败，请检查用户名、密码或私钥"
        case .cancelled: return "已取消"
        }
    }
}

// MARK: - Operation

final class RemoteOperation {
    enum State { case running, paused, cancelled }

    let process: Process
    let totalBytes: Int64
    let partURL: URL?
    let isSFTP: Bool
    private(set) var state: State = .running
    var onProgress: ((Int64, Int64) -> Void)?
    var onFinish: ((Result<Void, Error>) -> Void)?
    private var timer: DispatchSourceTimer?
    private var cleanup: [URL] = []
    private var pauseChild: pid_t?

    init(process: Process, totalBytes: Int64, partURL: URL?, isSFTP: Bool) {
        self.process = process
        self.totalBytes = totalBytes
        self.partURL = partURL
        self.isSFTP = isSFTP
    }

    func addCleanup(_ urls: [URL]) { cleanup.append(contentsOf: urls) }

    func start() {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + 0.2, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self, self.state == .running, let partURL = self.partURL else { return }
            let size = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            DispatchQueue.main.async { self.onProgress?(size, self.totalBytes) }
        }
        timer.resume()
        self.timer = timer

        let pipe = (process.standardOutput as? Pipe)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let output = pipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
            guard let self else { return }
            self.process.waitUntilExit()
            let status = self.process.terminationStatus
            let text = String(data: output, encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                self.finish(status: status, output: text)
            }
        }
    }

    private func finish(status: Int32, output: String) {
        timer?.cancel(); timer = nil
        for url in cleanup { try? FileManager.default.removeItem(at: url) }
        cleanup.removeAll()
        if state == .cancelled {
            onFinish?(.failure(RemoteError.cancelled))
            return
        }
        if status == 0 {
            onFinish?(.success(()))
        } else {
            let message = output.trimmingCharacters(in: .whitespacesAndNewlines)
            onFinish?(.failure(RemoteError.command(message.isEmpty ? "命令失败（exit \(status)）" : message)))
        }
    }

    func pause() {
        guard state == .running else { return }
        state = .paused
        if isSFTP {
            pauseChild = childPID()
            if let pid = pauseChild { kill(pid, SIGSTOP) }
            kill(process.processIdentifier, SIGSTOP)
        } else {
            kill(process.processIdentifier, SIGSTOP)
        }
    }

    func resume() {
        guard state == .paused else { return }
        state = .running
        if isSFTP {
            if let pid = pauseChild ?? childPID() { kill(pid, SIGCONT) }
            kill(process.processIdentifier, SIGCONT)
        } else {
            kill(process.processIdentifier, SIGCONT)
        }
    }

    func cancel() {
        guard state != .cancelled else { return }
        state = .cancelled
        if isSFTP {
            if let pid = childPID() { kill(pid, SIGKILL) }
            process.terminate()
        } else {
            process.terminate()
        }
    }

    private func childPID() -> pid_t? {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        ps.arguments = ["-P", String(process.processIdentifier)]
        let pipe = Pipe()
        ps.standardOutput = pipe
        try? ps.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        ps.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - Client

final class RemoteClient {
    let profile: RemoteProfile
    let password: String
    private let session: URLSession

    init(profile: RemoteProfile, password: String) {
        self.profile = profile
        self.password = password
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 300
        self.session = URLSession(configuration: config)
    }

    func list(path: String, completion: @escaping (Result<[RemoteEntry], Error>) -> Void) {
        switch profile.kind {
        case .webdav: listWebDAV(path: path, completion: completion)
        case .sftp: listSFTP(path: path, completion: completion)
        }
    }

    func makeDirectory(path: String, completion: @escaping (Result<Void, Error>) -> Void) {
        switch profile.kind {
        case .webdav:
            request("MKCOL", url: webURL(path), completion: completion)
        case .sftp:
            runSFTP(["mkdir \(quote(path))"], completion: completion)
        }
    }

    func rename(path: String, to newName: String, completion: @escaping (Result<Void, Error>) -> Void) {
        let target = RemotePath.join(RemotePath.parent(path), newName)
        switch profile.kind {
        case .webdav:
            guard let from = webURL(path), let to = webURL(target) else {
                completion(.failure(RemoteError.invalidURL)); return
            }
            request("MOVE", url: from, headers: ["Destination": to.absoluteString, "Overwrite": "T"],
                    completion: completion)
        case .sftp:
            runSFTP(["rename \(quote(path)) \(quote(target))"], completion: completion)
        }
    }

    func remove(path: String, isDirectory: Bool, completion: @escaping (Result<Void, Error>) -> Void) {
        switch profile.kind {
        case .webdav:
            request("DELETE", url: webURL(path), completion: completion)
        case .sftp:
            if isDirectory {
                removeSFTPTree(path, completion: completion)
            } else {
                runSFTP(["rm \(quote(path))"], completion: completion)
            }
        }
    }

    private func removeSFTPTree(_ path: String, completion: @escaping (Result<Void, Error>) -> Void) {
        list(path: path) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let children):
                self.removeSFTPChildren(children, index: 0) { childResult in
                    switch childResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        self.runSFTP(["rmdir \(self.quote(path))"], completion: completion)
                    }
                }
            }
        }
    }

    private func removeSFTPChildren(_ children: [RemoteEntry], index: Int,
                                    completion: @escaping (Result<Void, Error>) -> Void) {
        guard index < children.count else { completion(.success(())); return }
        let child = children[index]
        let next: (Result<Void, Error>) -> Void = { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.removeSFTPChildren(children, index: index + 1, completion: completion)
            }
        }
        if child.isDirectory {
            remove(path: child.path, isDirectory: true, completion: next)
        } else {
            runSFTP(["rm \(quote(child.path))"], completion: next)
        }
    }

    func download(entry: RemoteEntry, to localURL: URL, speedLimit: Int64,
                  completion: @escaping (Result<Void, Error>) -> Void) -> RemoteOperation? {
        let part = localURL.deletingLastPathComponent()
            .appendingPathComponent(".\(localURL.lastPathComponent).filegent-part")
        try? FileManager.default.createDirectory(at: localURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let existing = (try? FileManager.default.attributesOfItem(atPath: part.path)[.size] as? NSNumber)?.int64Value ?? 0

        switch profile.kind {
        case .webdav:
            guard let url = webURL(entry.path) else {
                completion(.failure(RemoteError.invalidURL)); return nil
            }
            let config = curlConfig()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            var args = ["-sS", "--fail", "--location", "--create-dirs", "-K", config.path, "-o", part.path]
            if existing > 0 { args.append(contentsOf: ["-C", "-"]) }
            if speedLimit > 0 { args.append(contentsOf: ["--limit-rate", String(speedLimit)]) }
            args.append(url.absoluteString)
            process.arguments = args
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do { try process.run() } catch {
                completion(.failure(error)); return nil
            }
            let op = RemoteOperation(process: process, totalBytes: entry.size, partURL: part, isSFTP: false)
            op.addCleanup([config])
            op.onFinish = { result in
                if case .success = result {
                    try? FileManager.default.removeItem(at: localURL)
                    try? FileManager.default.moveItem(at: part, to: localURL)
                }
                completion(result)
            }
            op.start()
            return op

        case .sftp:
            let resume = existing > 0
            let command = resume
                ? "reget \(quote(entry.path)) \(quote(part.path))"
                : "get -p \(quote(entry.path)) \(quote(part.path))"
            guard let launch = try? makeSFTPLaunch([command], speedLimit: speedLimit) else {
                completion(.failure(RemoteError.command("无法启动 sftp"))); return nil
            }
            let op = RemoteOperation(process: launch.process, totalBytes: entry.size,
                                     partURL: part, isSFTP: true)
            op.addCleanup(launch.cleanup)
            op.onFinish = { result in
                if case .success = result {
                    try? FileManager.default.removeItem(at: localURL)
                    try? FileManager.default.moveItem(at: part, to: localURL)
                }
                completion(result)
            }
            op.start()
            return op
        }
    }

    func upload(localURL: URL, toDirectory directory: String, speedLimit: Int64,
                completion: @escaping (Result<Void, Error>) -> Void) -> RemoteOperation? {
        let remote = RemotePath.join(directory, localURL.lastPathComponent)
        switch profile.kind {
        case .webdav:
            guard let url = webURL(remote) else {
                completion(.failure(RemoteError.invalidURL)); return nil
            }
            let config = curlConfig()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            let part = remote + ".filegent-part"
            guard let partURL = webURL(part) else {
                completion(.failure(RemoteError.invalidURL)); return nil
            }
            var args = ["-sS", "--fail", "--location", "-K", config.path,
                        "-T", localURL.path, partURL.absoluteString]
            if speedLimit > 0 { args.append(contentsOf: ["--limit-rate", String(speedLimit)]) }
            process.arguments = args
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do { try process.run() } catch {
                completion(.failure(error)); return nil
            }
            let op = RemoteOperation(process: process, totalBytes: 0, partURL: nil, isSFTP: false)
            op.addCleanup([config])
            op.onFinish = { result in
                if case .success = result {
                    self.request("MOVE", url: partURL,
                                 headers: ["Destination": url.absoluteString, "Overwrite": "T"],
                                 completion: completion)
                } else {
                    completion(result)
                }
            }
            op.start()
            return op

        case .sftp:
            let remotePart = remote + ".filegent-part"
            guard let launch = try? makeSFTPLaunch([
                "put -p \(quote(localURL.path)) \(quote(remotePart))",
                "rename \(quote(remotePart)) \(quote(remote))"
            ], speedLimit: speedLimit) else {
                completion(.failure(RemoteError.command("无法启动 sftp"))); return nil
            }
            let op = RemoteOperation(process: launch.process, totalBytes: 0, partURL: nil, isSFTP: true)
            op.addCleanup(launch.cleanup)
            op.onFinish = completion
            op.start()
            return op
        }
    }

    // MARK: WebDAV

    private func webURL(_ path: String) -> URL? {
        var raw = profile.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if !raw.contains("://") { raw = "https://" + raw }
        guard var components = URLComponents(string: raw) else { return nil }
        if profile.port > 0 { components.port = profile.port }
        let basePath = components.percentEncodedPath.removingPercentEncoding ?? components.path
        let full = RemotePath.join(RemotePath.join(basePath, profile.rootPath), path)
        components.percentEncodedPath = full.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? full
        components.query = nil
        components.fragment = nil
        return components.url
    }

    private func listWebDAV(path: String, completion: @escaping (Result<[RemoteEntry], Error>) -> Void) {
        guard let url = webURL(path) else {
            completion(.failure(RemoteError.invalidURL)); return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.httpBody = Self.propfindBody

        session.dataTask(with: request) { data, response, error in
            if let error { DispatchQueue.main.async { completion(.failure(error)) }; return }
            guard let http = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.failure(RemoteError.invalidURL)) }; return
            }
            guard (200...299).contains(http.statusCode), let data else {
                DispatchQueue.main.async {
                    completion(.failure(RemoteError.http(http.statusCode, "无法读取目录")))
                }
                return
            }
            let parser = WebDAVMultiStatusParser()
            let xml = XMLParser(data: data)
            xml.delegate = parser
            xml.parse()
            let current = RemotePath.normalize(path)
            var entries: [RemoteEntry] = []
            for record in parser.records {
                guard let href = record.href,
                      let decoded = URL(string: href)?.path.removingPercentEncoding else { continue }
                let itemPath = RemotePath.normalize(decoded)
                if itemPath == current { continue }
                guard RemotePath.parent(itemPath) == current else { continue }
                let name = RemotePath.lastComponent(itemPath)
                if name.isEmpty || name == "." || name == ".." { continue }
                let modified = record.modified.flatMap(Self.parseHTTPDate)
                entries.append(RemoteEntry(name: name, path: itemPath,
                                           isDirectory: record.isCollection,
                                           size: record.length ?? 0, modified: modified))
            }
            entries.sort {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            DispatchQueue.main.async { completion(.success(entries)) }
        }.resume()
    }

    private var authHeader: String {
        let raw = "\(profile.username):\(password)"
        return "Basic " + Data(raw.utf8).base64EncodedString()
    }

    private func request(_ method: String, url: URL?, headers: [String: String] = [:],
                         completion: @escaping (Result<Void, Error>) -> Void) {
        guard let url else { completion(.failure(RemoteError.invalidURL)); return }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        session.dataTask(with: request) { _, response, error in
            if let error { DispatchQueue.main.async { completion(.failure(error)) }; return }
            guard let http = response as? HTTPURLResponse else {
                DispatchQueue.main.async { completion(.failure(RemoteError.invalidURL)) }; return
            }
            DispatchQueue.main.async {
                if (200...299).contains(http.statusCode) { completion(.success(())) }
                else { completion(.failure(RemoteError.http(http.statusCode, method))) }
            }
        }.resume()
    }

    private func curlConfig() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("fg-curl-\(UUID().uuidString).conf")
        let escapedUser = profile.username.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let escapedPass = password.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let content = "user = \"\(escapedUser):\(escapedPass)\"\n"
        try? content.write(to: url, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    private static let propfindBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop>
        <d:displayname/><d:getcontentlength/><d:getlastmodified/><d:resourcetype/>
        </d:prop></d:propfind>
        """.utf8)

    private static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter.date(from: value)
    }

    // MARK: SFTP

    private func listSFTP(path: String, completion: @escaping (Result<[RemoteEntry], Error>) -> Void) {
        guard let launch = try? makeSFTPLaunch(["ls -l \(quote(path))"], speedLimit: 0) else {
            completion(.failure(RemoteError.command("无法启动 sftp")))
            return
        }
        let pipe = launch.process.standardOutput as! Pipe
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            launch.process.waitUntilExit()
            for url in launch.cleanup { try? FileManager.default.removeItem(at: url) }
            let output = String(data: data, encoding: .utf8) ?? ""
            let status = launch.process.terminationStatus
            DispatchQueue.main.async {
                if status != 0 && output.lowercased().contains("permission denied") {
                    completion(.failure(RemoteError.auth)); return
                }
                if status != 0 {
                    completion(.failure(RemoteError.command(output.trimmingCharacters(in: .whitespacesAndNewlines)))); return
                }
                completion(.success(SFTPListingParser.parse(output, directory: path)))
            }
        }
    }

    private func runSFTP(_ commands: [String], completion: @escaping (Result<Void, Error>) -> Void) {
        guard let launch = try? makeSFTPLaunch(commands, speedLimit: 0) else {
            completion(.failure(RemoteError.command("无法启动 sftp")))
            return
        }
        let pipe = launch.process.standardOutput as! Pipe
        DispatchQueue.global(qos: .userInitiated).async {
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            launch.process.waitUntilExit()
            for url in launch.cleanup { try? FileManager.default.removeItem(at: url) }
            let output = String(data: data, encoding: .utf8) ?? ""
            let status = launch.process.terminationStatus
            DispatchQueue.main.async {
                if status == 0 { completion(.success(())); return }
                if output.lowercased().contains("permission denied") {
                    completion(.failure(RemoteError.auth))
                } else {
                    completion(.failure(RemoteError.command(output.trimmingCharacters(in: .whitespacesAndNewlines))))
                }
            }
        }
    }

    private struct SFTPLaunch {
        let process: Process
        let cleanup: [URL]
    }

    private func makeSFTPLaunch(_ commands: [String], speedLimit: Int64) throws -> SFTPLaunch {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FileGent/Remote", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let script = dir.appendingPathComponent("sftp-\(UUID().uuidString).expect")

        var sftpArgs: [String] = ["sftp", "-q", "-oBatchMode=no", "-oStrictHostKeyChecking=accept-new",
                                  "-oConnectTimeout=20", "-P", String(profile.port > 0 ? profile.port : 22)]
        if speedLimit > 0 {
            let kbit = max(1, Int(speedLimit * 8 / 1000))
            sftpArgs.append(contentsOf: ["-l", String(kbit)])
        }
        if !profile.privateKeyPath.isEmpty {
            sftpArgs.append(contentsOf: ["-i", profile.privateKeyPath])
        }
        sftpArgs.append("\(profile.username)@\(profile.host)")

        func expectQuote(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        func tclEscape(_ value: String) -> String {
            var result = value.replacingOccurrences(of: "\\", with: "\\\\")
            result = result.replacingOccurrences(of: "\"", with: "\\\"")
            result = result.replacingOccurrences(of: "$", with: "\\$")
            result = result.replacingOccurrences(of: "[", with: "\\[")
            result = result.replacingOccurrences(of: "]", with: "\\]")
            return result
        }
        let args = sftpArgs.map(expectQuote).joined(separator: " ")
        let commandLines = commands.map {
            "send -- \"\(tclEscape($0))\\r\"\n        expect {\n            -re \"sftp>\" {}\n            eof {}\n            timeout { exit 1 }\n        }"
        }.joined(separator: "\n        ")
        let body = """
        #!/usr/bin/expect -f
        set timeout 45
        spawn \(args)
        expect {
            -re "(?i)are you sure you want to continue connecting" { send -- "yes\\r"; exp_continue }
            -re "(?i)yes/no" { send -- "yes\\r"; exp_continue }
            -re "(?i)password" { send -- "$env(FG_SFTP_PASSWORD)\\r"; exp_continue }
            -re "(?i)passphrase" { send -- "$env(FG_SFTP_PASSWORD)\\r"; exp_continue }
            -re "sftp>" {}
            eof { exit 1 }
        }
        \(commandLines)
        send -- "bye\\r"
        expect eof
        catch wait result
        exit [lindex $result 3]
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try? body.write(to: URL(fileURLWithPath: "/tmp/fg-last.expect"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/expect")
        process.arguments = [script.path]
        var env = ProcessInfo.processInfo.environment
        env["FG_SFTP_PASSWORD"] = password
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        return SFTPLaunch(process: process, cleanup: [script])
    }

    private func quote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

// MARK: - Parsers

final class WebDAVMultiStatusParser: NSObject, XMLParserDelegate {
    struct Record {
        var href: String?
        var length: Int64?
        var modified: String?
        var isCollection = false
    }

    private(set) var records: [Record] = []
    private var current = Record()
    private var text = ""
    private var element = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        element = Self.local(elementName)
        text = ""
        if element == "response" { current = Record() }
        if element == "collection" { current.isCollection = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    private static func local(_ name: String) -> String {
        name.split(separator: ":").last.map(String.init)?.lowercased() ?? name.lowercased()
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch Self.local(elementName) {
        case "href": current.href = value
        case "getcontentlength": current.length = Int64(value)
        case "getlastmodified": current.modified = value
        case "response":
            if current.href != nil { records.append(current) }
        default: break
        }
    }
}

enum SFTPListingParser {
    static func parse(_ output: String, directory: String) -> [RemoteEntry] {
        let regex = try! NSRegularExpression(
            pattern: #"^([dl-])\S*\s+\d+\s+\S+\s+\S+\s+(\d+)\s+((?:[A-Z][a-z]{2}\s+\d{1,2}|\d{1,2}\s+[A-Z][a-z]{2})\s+(?:\d{2}:\d{2}|\d{4}))\s+(.*)$"#)
        var entries: [RemoteEntry] = []
        for line in output.components(separatedBy: .newlines) {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            guard let match = regex.firstMatch(in: line, range: range), match.numberOfRanges == 5 else { continue }
            func group(_ index: Int) -> String? {
                guard let range = Range(match.range(at: index), in: line) else { return nil }
                return String(line[range])
            }
            guard let type = group(1), let sizeText = group(2), let dateText = group(3),
                  let name = group(4) else { continue }
            if name == "." || name == ".." || name.hasSuffix(":") { continue }
            entries.append(RemoteEntry(name: name,
                                       path: RemotePath.join(directory, name),
                                       isDirectory: type == "d",
                                       size: Int64(sizeText) ?? 0,
                                       modified: parseDate(dateText)))
        }
        return entries.sorted {
            if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private static func parseDate(_ value: String) -> Date? {
        var parts = value.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count == 3 else { return nil }
        if parts[0].allSatisfy({ $0.isNumber }) { parts.swapAt(0, 1) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        if parts[2].contains(":") {
            let calendar = Calendar.current
            var year = calendar.component(.year, from: Date())
            formatter.dateFormat = "MMM d yyyy HH:mm"
            guard var date = formatter.date(from: "\(parts[0]) \(parts[1]) \(year) \(parts[2])") else { return nil }
            if date.timeIntervalSinceNow > 86_400 {
                year -= 1
                date = formatter.date(from: "\(parts[0]) \(parts[1]) \(year) \(parts[2])") ?? date
            }
            return date
        } else {
            formatter.dateFormat = "MMM d yyyy"
            return formatter.date(from: "\(parts[0]) \(parts[1]) \(parts[2])")
        }
    }
}
