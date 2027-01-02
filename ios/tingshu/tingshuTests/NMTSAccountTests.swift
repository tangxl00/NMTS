import XCTest
@testable import tingshu

private final class AccountMemoryVault: NmtsAccountCredentialVault {
    var value: NmtsAccountCredential?
    func read() throws -> NmtsAccountCredential? { value }
    func write(_ value: NmtsAccountCredential?) throws { self.value = value }
}

private final class AccountFixtureTransport: NmtsAccountTransport {
    var requests: [URLRequest] = []
    var responder: (URLRequest) throws -> (Int, [String: String], String)
    init(_ responder: @escaping (URLRequest) throws -> (Int, [String: String], String)) { self.responder = responder }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let (status, headers, json) = try responder(request)
        return (Data(json.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
    }
}

@MainActor
final class NMTSAccountTests: XCTestCase {
    private let base = URL(string: "https://accounts.example.test/nmts")!
    private let id = String(repeating: "a", count: 32)
    private var token: String { id + "." + String(repeating: "b", count: 43) }
    private var userJSON: String { #"{"id":""# + id + #"","name":"听书用户","role":"user","until":null,"disabled":false}"# }
    private var authenticated: String { #"{"user":"# + userJSON + #","mode":"invite"}"# }
    private var sessionJSON: String { #"{"user":"# + userJSON + #","mode":"invite","setup":false}"# }
    private var cookie: String { "__Secure-nmts_sid=" + token + "; Path=/nmts/accounts/; HttpOnly; Secure; SameSite=Strict; Max-Age=2592000" }

    func testRememberedLoginUsesIndependentCookieAndExpectedAccount() async throws {
        let vault = AccountMemoryVault()
        let transport = AccountFixtureTransport { [self] request in
            if request.url?.lastPathComponent == "login" { return (200, ["Set-Cookie": cookie], authenticated) }
            return (200, [:], sessionJSON)
        }
        let client = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
        _ = try await client.call("login", body: ["name": "听书用户", "password": "sample-password", "remember": true], remember: true)
        XCTAssertEqual(vault.value?.token, token)
        XCTAssertLessThanOrEqual(vault.value!.expires, Date().timeIntervalSince1970 + 2_592_000)
        let restored = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
        let session = try await restored.call("session")
        XCTAssertEqual(session.user?.id, id)
        let request = try XCTUnwrap(transport.requests.last)
        XCTAssertEqual(request.url?.path, "/nmts/accounts/session")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-NMTS"), "1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-NMTS-Account"), id)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "__Secure-nmts_sid=" + token)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Reader-Account"))
    }

    func testOrdinaryLoginStaysInMemoryAndLogoutClearsIt() async throws {
        let vault = AccountMemoryVault()
        let transport = AccountFixtureTransport { [self] request in
            switch request.url?.lastPathComponent {
            case "login": return (200, ["Set-Cookie": cookie], authenticated)
            case "logout": return (200, ["Set-Cookie": "__Secure-nmts_sid=; Max-Age=0"], "{}")
            default: return (200, [:], #"{"user":null,"mode":"invite","setup":false}"#)
            }
        }
        let client = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
        _ = try await client.call("login", body: [:], remember: false)
        XCTAssertNil(vault.value)
        _ = try await client.call("logout", body: [:])
        XCTAssertEqual(transport.requests.last?.value(forHTTPHeaderField: "Cookie"), "__Secure-nmts_sid=" + token)
        _ = try await client.call("session")
        XCTAssertNil(transport.requests.last?.value(forHTTPHeaderField: "Cookie"))
    }

    func testExpiredSessionClearsSavedCredential() async throws {
        let vault = AccountMemoryVault()
        vault.value = NmtsAccountCredential(endpoint: base.absoluteString, token: token, userID: id, expires: Date().timeIntervalSince1970 + 60)
        let transport = AccountFixtureTransport { _ in (401, [:], #"{"error":"登录已失效，请重新登录"}"#) }
        let client = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
        do { _ = try await client.call("devices", body: ["id": id]); XCTFail("Must reject expired session") }
        catch let error as NmtsAccountError { XCTAssertEqual(error.status, 401) }
        XCTAssertNil(vault.value)
    }

    func testRejectsMismatchedServiceAndCookie() async throws {
        let vault = AccountMemoryVault()
        vault.value = NmtsAccountCredential(endpoint: "https://other.example.test/nmts", token: token, userID: id, expires: Date().timeIntervalSince1970 + 60)
        let transport = AccountFixtureTransport { [self] _ in (200, [:], sessionJSON) }
        let client = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
        do { _ = try await client.call("session"); XCTFail("An unrelated service must not restore this account") }
        catch let error as NmtsAccountError { XCTAssertEqual(error.status, 409) }
        XCTAssertNil(transport.requests.last?.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(vault.value)
    }

    func testRejectsForeignCookieAndUnboundedRememberLifetime() async throws {
        for header in ["__Secure-reader_sid=" + token + "; Max-Age=2592000",
                       "__Secure-nmts_sid=" + token,
                       "__Secure-nmts_sid=" + token + "; Max-Age=999999999"] {
            let vault = AccountMemoryVault()
            let transport = AccountFixtureTransport { [self] _ in (200, ["Set-Cookie": header], authenticated) }
            let client = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
            do { _ = try await client.call("login", body: [:], remember: true); XCTFail("Must reject an invalid account cookie") }
            catch is NmtsAccountError {}
            XCTAssertNil(vault.value)
        }
    }

    func testRegistrationValidatesConfirmationBeforeNetwork() async {
        let transport = AccountFixtureTransport { _ in XCTFail("No request expected"); return (500, [:], "{}") }
        let store = NmtsAccountStore(client: NmtsAccountClient(baseURL: base, transport: transport, vault: AccountMemoryVault()))
        let result = await store.authenticate(create: true, name: "测试用户", password: "sample-password", confirmation: "different-password", code: "INVITE", setupKey: "", remember: true)
        XCTAssertFalse(result)
        XCTAssertTrue(store.message.contains("两次输入"))
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testInvalidEndpointNeverReceivesCredentials() async {
        let transport = AccountFixtureTransport { _ in XCTFail("No request expected"); return (500, [:], "{}") }
        let client = NmtsAccountClient(baseURL: URL(string: "http://example.test/nmts"), transport: transport, vault: AccountMemoryVault())
        do { _ = try await client.call("login", body: ["password": "sample-password"]); XCTFail("Plain HTTP must be rejected") }
        catch {}
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testMalformedSessionDoesNotEraseExistingCredential() async throws {
        let vault = AccountMemoryVault()
        vault.value = NmtsAccountCredential(endpoint: base.absoluteString, token: token, userID: id, expires: Date().timeIntervalSince1970 + 60)
        let transport = AccountFixtureTransport { _ in (200, [:], "{}") }
        let client = NmtsAccountClient(baseURL: base, transport: transport, vault: vault)
        do { _ = try await client.call("session"); XCTFail("Malformed response must not be accepted") }
        catch {}
        XCTAssertEqual(vault.value?.token, token)
    }
}
