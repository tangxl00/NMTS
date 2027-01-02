import Foundation
import Darwin

// Diagnostic only: emulate the 1.0.3 request transport without changing the app.
// Compile and run only on GitHub hosted macOS runners. Never request IPA/APK bytes.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@main
private struct UpdateMetadataProbe {
    private static let github = "https://api.github.com/repos/tangxl00/NMTS/releases/latest"
    private static let mirror = "https://gh-proxy.com/https://api.github.com/repos/tangxl00/NMTS/releases/latest"
    private static let expectedTag = "v1.0.4"
    private static let expectedIPA = "NMTS-unsigned-1.0.4-5.ipa"

    private static func emit(_ fields: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return }
        print(text)
    }

    private static func summary(_ text: String) {
        guard let path = ProcessInfo.processInfo.environment["GITHUB_STEP_SUMMARY"],
              let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((text + "\n").utf8))
        } catch {
            emit(["summary_error": "Unable to append the Actions summary"])
        }
    }

    private static func probe(name: String, rawURL: String, ordinary: Bool,
                              session: URLSession) async -> Bool {
        guard let url = URL(string: rawURL), url.scheme == "https" else {
            emit(["source": name, "error": "Missing HTTPS metadata endpoint"])
            return false
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NMTS/1.0.3", forHTTPHeaderField: "User-Agent")
        let started = Date()
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                emit(["source": name, "error": "Non-HTTP response"])
                return false
            }
            var fields: [String: Any] = [
                "source": name, "ordinary_candidate_in_1_0_3": ordinary,
                "status": http.statusCode, "final_url": http.url?.absoluteString ?? "",
                "elapsed_seconds": Date().timeIntervalSince(started), "bytes": data.count
            ]
            for header in ["Content-Type", "X-Cache", "X-Cache-Age", "X-RateLimit-Remaining", "Date"] {
                fields[header.lowercased()] = http.value(forHTTPHeaderField: header) ?? ""
            }
            guard data.count <= 2 * 1024 * 1024,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                fields["json_object"] = false
                fields["usable_expected_release"] = false
                emit(fields)
                summary("- \(name): HTTP \(http.statusCode); no usable JSON release object.")
                return false
            }
            fields["json_object"] = true
            fields["tag_name"] = json["tag_name"] as? String ?? ""
            fields["draft"] = json["draft"] as? Bool ?? true
            fields["prerelease"] = json["prerelease"] as? Bool ?? true
            let assets = json["assets"] as? [[String: Any]] ?? []
            fields["assets"] = assets.map { asset in
                ["name": asset["name"] as? String ?? "",
                 "size": asset["size"] as? Int ?? 0,
                 "state": asset["state"] as? String ?? "",
                 "digest": asset["digest"] as? String ?? ""] as [String: Any]
            }
            let hasIPA = assets.contains {
                ($0["name"] as? String) == expectedIPA &&
                ($0["state"] as? String) == "uploaded" && ($0["size"] as? Int ?? 0) > 0
            }
            let usable = (200...299).contains(http.statusCode) &&
                (json["tag_name"] as? String) == expectedTag &&
                (json["draft"] as? Bool) == false &&
                (json["prerelease"] as? Bool) == false && hasIPA
            fields["expected_ipa_present"] = hasIPA
            fields["usable_expected_release"] = usable
            emit(fields)
            summary("- \(name): HTTP \(http.statusCode); expected 1.0.4 IPA metadata usable: \(usable). Ordinary 1.0.3 candidate: \(ordinary).")
            return usable
        } catch {
            let ns = error as NSError
            let detail = String(ns.localizedDescription.components(separatedBy: .controlCharacters).joined(separator: " " ).prefix(240))
            emit(["source": name, "ordinary_candidate_in_1_0_3": ordinary,
                  "error_domain": ns.domain, "error_code": ns.code, "error_description": detail,
                  "elapsed_seconds": Date().timeIntervalSince(started)])
            summary("- \(name): request failed; error domain \(ns.domain), code \(ns.code).")
            return false
        }
    }

    static func main() async {
        let env = ProcessInfo.processInfo.environment
        guard env["GITHUB_REPOSITORY"] == "tangxl00/NMTS",
              env["RUNNER_ENVIRONMENT"] == "github-hosted" else {
            emit(["error": "Run only on GitHub hosted NMTS runners"])
            exit(2)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        let directSession = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        let direct = await probe(name: "github-direct", rawURL: github, ordinary: true, session: directSession)
        let proxied = await probe(name: "gh-proxy-mirror", rawURL: mirror, ordinary: true, session: .shared)
        if let base = env["NMTS_CLOUD_BASE_URL"], let url = URL(string: base),
           url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
           url.query == nil, url.fragment == nil {
            _ = await probe(name: "cloud-reference-only", rawURL: url.appendingPathComponent("latest").absoluteString,
                            ordinary: false, session: directSession)
        } else {
            emit(["source": "cloud-reference-only", "error": "No valid public cloud base configured"])
        }
        directSession.invalidateAndCancel()
        summary("These are macOS runner observations, not a diagnosis of the device network. The old app does not use the cloud reference for ordinary update discovery.")
        guard direct || proxied else {
            emit(["result": "Neither ordinary update source returned the expected published IPA metadata"])
            exit(1)
        }
        emit(["result": "At least one old ordinary update source returned the expected published IPA metadata"])
    }
}
