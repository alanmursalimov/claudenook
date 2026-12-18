import AppKit
import CryptoKit
import Foundation
import Network
import Security
import SwiftUI
import NookCore

/// Google secrets (OAuth client secret, refresh token) as generic passwords in the login Keychain.
enum GoogleKeychain {
    static let service = "app.claudenook.google"
    static let refreshToken = "refreshToken"
    static let clientSecret = "clientSecret"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func read(_ account: String) -> String? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Without reading the secret itself, so it never asks for Keychain access.
    static func exists(_ account: String) -> Bool {
        var query = query(account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Saves `value`, or deletes the item when it's nil or empty.
    @discardableResult
    static func write(_ value: String?, account: String) -> Bool {
        let base = query(account)
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "ClaudeNook Google Calendar"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let added = SecItemAdd(add as CFDictionary, nil)
            if added != errSecSuccess { NSLog("ClaudeNook: Keychain add failed: \(added)") }
            return added == errSecSuccess
        }
        if status != errSecSuccess { NSLog("ClaudeNook: Keychain update failed: \(status)") }
        return status == errSecSuccess
    }
}

/// One-shot HTTP listener on the loopback interface that waits for Google's OAuth redirect.
final class OAuthLoopback {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "claudenook.google-oauth")

    /// `onReady` gets the port (on main). `handle` runs on the listener queue with the request path:
    /// return a response to answer and stop listening, or nil to answer 404 and keep waiting.
    func start(onReady: @escaping (UInt16) -> Void,
               onFailure: @escaping (String) -> Void,
               handle: @escaping (String) -> Data?) {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        do {
            let listener = try NWListener(using: params, on: .any)
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection, handle: handle)
            }
            listener.stateUpdateHandler = { [weak listener] state in
                switch state {
                case .ready:
                    guard let port = listener?.port?.rawValue else { return }
                    DispatchQueue.main.async { onReady(port) }
                case .failed(let error):
                    DispatchQueue.main.async { onFailure("Couldn't wait for Google's answer: \(error)") }
                default:
                    break
                }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            onFailure("Couldn't wait for Google's answer: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection, handle: @escaping (String) -> Data?) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data(), handle: handle)
    }

    private func receive(on connection: NWConnection, buffer: Data, handle: @escaping (String) -> Data?) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPRequest.parse(buffer) {
            case .complete(let request):
                if request.method == "GET", let page = handle(request.path) {
                    connection.send(content: page, completion: .contentProcessed { _ in connection.cancel() })
                    self?.listener?.cancel()
                } else {
                    connection.send(content: HTTPRequest.response(status: 404),
                                    completion: .contentProcessed { _ in connection.cancel() })
                }
            case .invalid:
                connection.send(content: HTTPRequest.response(status: 400),
                                completion: .contentProcessed { _ in connection.cancel() })
            case .incomplete:
                if isComplete || error != nil {
                    connection.cancel()
                } else {
                    self?.receive(on: connection, buffer: buffer, handle: handle)
                }
            }
        }
    }
}

/// "Sign in with Google" (installed-app OAuth, PKCE, loopback redirect) and read-only Google Calendar events.
/// Use from the main thread.
final class GoogleCalendar: ObservableObject {
    struct Failure: LocalizedError {
        let message: String
        var signedOut = false
        var unauthorized = false
        var errorDescription: String? { message }
    }

    @Published private(set) var isConnected: Bool
    @Published private(set) var isSigningIn = false
    @Published private(set) var lastError: String?
    /// After sign-in and sign-out, so the calendar reloads.
    var onConnectionChange: (() -> Void)?

    private var accessToken: String?
    private var accessExpiry = Date.distantPast
    private var cachedSecret: String?
    private var loopback: OAuthLoopback?
    private var signInTimeout: DispatchWorkItem?
    private let session = URLSession(configuration: .ephemeral)

    /// Shared between the sign-in callbacks (filled in once the listener has a port).
    private final class RedirectBox { var uri = "" }
    /// Results of the per-calendar requests (all touched on main).
    private final class Collected {
        var events: [CalendarModel.Event] = []
        var failure: String?
    }

    init() {
        isConnected = GoogleKeychain.exists(GoogleKeychain.refreshToken)
    }

    var clientID: String {
        (UserDefaults.standard.string(forKey: SettingsKey.googleClientID) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func storedClientSecret() -> String {
        if let cachedSecret { return cachedSecret }
        let secret = GoogleKeychain.read(GoogleKeychain.clientSecret) ?? ""
        cachedSecret = secret
        return secret
    }

    func setClientSecret(_ value: String) {
        let secret = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret != storedClientSecret() else { return }
        GoogleKeychain.write(secret, account: GoogleKeychain.clientSecret)
        cachedSecret = secret
    }

    // MARK: Sign-in

    func signIn() {
        cancelSignIn()
        let clientID = self.clientID
        let secret = storedClientSecret()
        guard !clientID.isEmpty else { lastError = "Enter your OAuth client ID first."; return }
        guard !secret.isEmpty else { lastError = "Enter your OAuth client secret first."; return }
        lastError = nil
        isSigningIn = true

        let verifier = GoogleCalendarAPI.randomString(length: 64)
        let state = GoogleCalendarAPI.randomString(length: 32)
        let challenge = GoogleCalendarAPI.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        let loopback = OAuthLoopback()
        self.loopback = loopback
        let redirect = RedirectBox()

        loopback.start(
            onReady: { [weak self] port in
                guard let self, self.loopback === loopback, redirect.uri.isEmpty else { return }
                redirect.uri = GoogleCalendarAPI.redirectURI(port: port)
                NSWorkspace.shared.open(GoogleCalendarAPI.authURL(clientID: clientID, redirectURI: redirect.uri,
                                                                  codeChallenge: challenge, state: state))
            },
            onFailure: { [weak self] message in
                guard let self, self.loopback === loopback else { return }
                self.endSignIn(error: message)
            },
            handle: { [weak self] path in
                switch GoogleCalendarAPI.parseCallback(path: path, expectedState: state) {
                case .ignore:
                    return nil
                case .code(let code):
                    DispatchQueue.main.async {
                        guard let self, self.loopback === loopback else { return }
                        self.exchange(code: code, verifier: verifier, redirectURI: redirect.uri,
                                      clientID: clientID, secret: secret)
                    }
                    return GoogleCalendarAPI.callbackPage(
                        success: true, message: "You can close this tab. Your Google Calendar shows up in the notch Box.")
                case .failure(let message):
                    DispatchQueue.main.async {
                        guard let self, self.loopback === loopback else { return }
                        self.endSignIn(error: message)
                    }
                    return GoogleCalendarAPI.callbackPage(success: false, message: message + " You can close this tab.")
                }
            })

        let timeout = DispatchWorkItem { [weak self] in
            self?.endSignIn(error: "Sign-in timed out. Try again.")
        }
        signInTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 180, execute: timeout)
    }

    func cancelSignIn() {
        loopback?.stop()
        loopback = nil
        signInTimeout?.cancel()
        signInTimeout = nil
        isSigningIn = false
    }

    private func endSignIn(error: String?) {
        cancelSignIn()
        lastError = error
    }

    private func exchange(code: String, verifier: String, redirectURI: String, clientID: String, secret: String) {
        loopback?.stop()
        loopback = nil
        signInTimeout?.cancel()
        signInTimeout = nil
        let body = GoogleCalendarAPI.authorizationCodeBody(code: code, clientID: clientID, clientSecret: secret,
                                                           redirectURI: redirectURI, codeVerifier: verifier)
        postToken(body) { [weak self] result in
            guard let self else { return }
            self.isSigningIn = false
            switch result {
            case .success(let token):
                guard let refresh = token.refreshToken else {
                    self.lastError = "Google sent no refresh token. Remove ClaudeNook at myaccount.google.com/permissions and sign in again."
                    return
                }
                guard GoogleKeychain.write(refresh, account: GoogleKeychain.refreshToken) else {
                    self.lastError = "Couldn't save the sign-in to your Keychain."
                    return
                }
                self.store(token)
                self.lastError = nil
                self.isConnected = true
                self.onConnectionChange?()
            case .failure(let error):
                self.lastError = error.message
            }
        }
    }

    func signOut() {
        cancelSignIn()
        if let refresh = GoogleKeychain.read(GoogleKeychain.refreshToken),
           let url = URL(string: "https://oauth2.googleapis.com/revoke") {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(GoogleCalendarAPI.formEncode([("token", refresh)]).utf8)
            session.dataTask(with: request).resume()
        }
        disconnect(error: nil)
    }

    private func disconnect(error: String?) {
        GoogleKeychain.write(nil, account: GoogleKeychain.refreshToken)
        accessToken = nil
        accessExpiry = .distantPast
        lastError = error
        if isConnected {
            isConnected = false
            onConnectionChange?()
        }
    }

    // MARK: Tokens

    private func store(_ token: GoogleCalendarAPI.TokenResponse) {
        accessToken = token.accessToken
        accessExpiry = Date().addingTimeInterval(TimeInterval(max(60, token.expiresIn ?? 3600) - 60))
    }

    private func postToken(_ body: Data, completion: @escaping (Result<GoogleCalendarAPI.TokenResponse, Failure>) -> Void) {
        var request = URLRequest(url: GoogleCalendarAPI.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        session.dataTask(with: request) { data, _, error in
            let result: Result<GoogleCalendarAPI.TokenResponse, Failure>
            if let error {
                result = .failure(Failure(message: "Couldn't reach Google: \(error.localizedDescription)"))
            } else if let token = data.flatMap(GoogleCalendarAPI.decodeToken) {
                if let message = token.errorMessage {
                    result = .failure(Failure(message: "Google: \(message)", signedOut: token.error == "invalid_grant"))
                } else {
                    result = .success(token)
                }
            } else {
                result = .failure(Failure(message: "Google sent an answer ClaudeNook doesn't understand."))
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    private func withAccessToken(_ completion: @escaping (Result<String, Failure>) -> Void) {
        if let accessToken, Date() < accessExpiry {
            completion(.success(accessToken))
            return
        }
        guard let refresh = GoogleKeychain.read(GoogleKeychain.refreshToken) else {
            completion(.failure(Failure(message: "Not signed in to Google.", signedOut: true)))
            return
        }
        let body = GoogleCalendarAPI.refreshBody(refreshToken: refresh, clientID: clientID, clientSecret: storedClientSecret())
        postToken(body) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let token):
                self.store(token)
                if let newRefresh = token.refreshToken { GoogleKeychain.write(newRefresh, account: GoogleKeychain.refreshToken) }
                completion(.success(token.accessToken ?? ""))
            case .failure(let failure):
                if failure.signedOut {
                    self.disconnect(error: "Google sign-in expired. Sign in again (Google ends test-mode sign-ins after 7 days).")
                }
                completion(.failure(failure))
            }
        }
    }

    private func get(_ url: URL, token: String, completion: @escaping (Result<Data, Failure>) -> Void) {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        session.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let result: Result<Data, Failure>
            if let error {
                result = .failure(Failure(message: "Couldn't reach Google: \(error.localizedDescription)"))
            } else if status == 200, let data {
                result = .success(data)
            } else {
                let message = data.flatMap(GoogleCalendarAPI.apiErrorMessage) ?? "HTTP \(status)"
                result = .failure(Failure(message: "Google Calendar: \(message)", unauthorized: status == 401))
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    // MARK: Events

    /// Events from every calendar that's ticked in Google Calendar, in `interval`. nil on failure (see `lastError`).
    func fetchEvents(in interval: DateInterval, retry: Bool = true, completion: @escaping ([CalendarModel.Event]?) -> Void) {
        guard isConnected else { completion(nil); return }
        withAccessToken { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let failure):
                if !failure.signedOut { self.lastError = failure.message }
                completion(nil)
            case .success(let token):
                self.get(GoogleCalendarAPI.calendarListURL, token: token) { result in
                    switch result {
                    case .failure(let failure) where failure.unauthorized && retry:
                        self.accessToken = nil
                        self.fetchEvents(in: interval, retry: false, completion: completion)
                    case .failure(let failure):
                        self.lastError = failure.message
                        completion(nil)
                    case .success(let data):
                        let calendars = (GoogleCalendarAPI.decodeCalendarList(data) ?? []).filter(\.isVisible)
                        self.fetchEvents(of: calendars, in: interval, token: token, completion: completion)
                    }
                }
            }
        }
    }

    private func fetchEvents(of calendars: [GoogleCalendarAPI.CalendarEntry], in interval: DateInterval, token: String,
                             completion: @escaping ([CalendarModel.Event]?) -> Void) {
        let collected = Collected()
        let group = DispatchGroup()
        for entry in calendars {
            group.enter()
            let url = GoogleCalendarAPI.eventsURL(calendarID: entry.id, timeMin: interval.start, timeMax: interval.end)
            let color = Self.color(entry.backgroundColor)
            get(url, token: token) { result in
                switch result {
                case .success(let data):
                    for item in GoogleCalendarAPI.decodeEvents(data) ?? [] {
                        collected.events.append(CalendarModel.Event(
                            id: "google|\(entry.id)|\(item.id)", title: item.title, start: item.start, end: item.end,
                            allDay: item.allDay, color: color, source: .google,
                            link: item.htmlLink.flatMap { URL(string: $0) }))
                    }
                case .failure(let error):
                    collected.failure = error.message
                }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.lastError = collected.failure
            completion(collected.events.sorted { ($0.start, $0.title) < ($1.start, $1.title) })
        }
    }

    private static func color(_ hex: String?) -> Color {
        guard let hex, let rgb = GoogleCalendarAPI.rgb(hex: hex) else { return ClaudeTheme.orangeSoft }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

/// The Google part of Settings → Calendar & Reminders.
struct GoogleCalendarSettingsSection: View {
    @ObservedObject var google: GoogleCalendar
    @AppStorage(SettingsKey.googleClientID) private var clientID = ""
    @State private var clientSecret = ""
    @State private var loaded = false

    var body: some View {
        Section {
            TextField("Client ID", text: $clientID, prompt: Text("…apps.googleusercontent.com"))
                .disabled(google.isConnected)
            SecureField("Client secret", text: $clientSecret, prompt: Text("GOCSPX-…"))
                .disabled(google.isConnected)
                .onChange(of: clientSecret) { _, value in
                    if loaded { google.setClientSecret(value) }
                }
            LabeledContent("Account") {
                HStack {
                    if google.isConnected {
                        Text("Connected").foregroundStyle(.green)
                        Button("Sign out") { google.signOut() }
                    } else if google.isSigningIn {
                        ProgressView().controlSize(.small)
                        Text("Waiting for your browser…").foregroundStyle(.secondary)
                        Button("Cancel") { google.cancelSignIn() }
                    } else {
                        Button("Sign in with Google") {
                            google.setClientSecret(clientSecret)
                            google.signIn()
                        }
                        .disabled(clientID.trimmingCharacters(in: .whitespaces).isEmpty
                                  || clientSecret.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            if let error = google.lastError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        } header: {
            Text("Google Calendar")
        } footer: {
            Text("Uses your own OAuth client with read-only access. In [console.cloud.google.com](https://console.cloud.google.com/apis/credentials): enable the Google Calendar API, set up the consent screen (add yourself as a test user), then create an OAuth client ID of type Desktop app and paste its ID and secret here. The secret and sign-in stay in your Keychain.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            guard !loaded else { return }
            clientSecret = google.storedClientSecret()
            loaded = true
        }
    }
}
