import Testing
import Foundation
import VoxtrParentAuthentication
@testable import VoxtrAppShell

// Athlete Connection V1 (backend device authorization, review round 3).
// Exercises `AthleteDeviceAuthorizationPairingCoordinator` against a REAL
// `AthleteDeviceAuthorizationService`, wired to fakes at the transport/
// signing-key-store/receipt-store boundary, plus a controllable fake
// clock — the same "real service + fake network" approach
// `ParentSignInCoordinatorTests.swift` already established for the
// sibling Parent-side coordinator. Per this codebase's own convention,
// this file defines its own fakes rather than sharing them across files.
@MainActor
private final class FakePollingClock: AthleteDeviceAuthorizationPollingClock, @unchecked Sendable {
    private(set) var sleepCallCount = 0
    func sleep(for seconds: Double) async throws {
        sleepCallCount += 1
    }
}

private final class FakeTransport: ParentAuthenticationTransport, @unchecked Sendable {
    enum Stub {
        case response(statusCode: Int, body: Data)
        case networkFailure
    }

    /// A QUEUE per path — `claim-challenge`/`claim-submit` can be
    /// called repeatedly across poll ticks, so a test can enqueue a
    /// whole sequence deterministically.
    private var stubsByPath: [String: [Stub]] = [:]
    private(set) var sentPaths: [String] = []
    private var sentRequests: [URLRequest] = []

    struct NoStubConfigured: Error {}

    func enqueue(path: String, statusCode: Int, json: [String: Any?]) {
        let cleaned = json.compactMapValues { $0 }
        let body = try! JSONSerialization.data(withJSONObject: cleaned)
        stubsByPath[path, default: []].append(.response(statusCode: statusCode, body: body))
    }

    func enqueueNetworkFailure(path: String) {
        stubsByPath[path, default: []].append(.networkFailure)
    }

    /// Read only after the coordinator settles. Decode the actual outbound
    /// JSON, including requests whose responses were lost.
    func requestBodies(path: String) throws -> [[String: String]] {
        try sentRequests.filter { $0.url?.lastPathComponent == path }.map {
            try JSONDecoder().decode([String: String].self, from: $0.httpBody ?? Data())
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.lastPathComponent
        sentPaths.append(path)
        sentRequests.append(request)
        guard var stubs = stubsByPath[path], !stubs.isEmpty else {
            throw NoStubConfigured()
        }
        let stub = stubs.removeFirst()
        stubsByPath[path] = stubs
        switch stub {
        case .response(let statusCode, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: nil, headerFields: nil)!
            return (body, response)
        case .networkFailure:
            throw URLError(.networkConnectionLost)
        }
    }
}

/// Review round 3: `existingKeyAvailable` lets a test simulate a
/// reinstall/missing/corrupt key (whatever this installation's
/// `loadExistingSigningKey()` would report as absent) WITHOUT affecting
/// `loadOrCreateSigningKey()` at all — exactly mirroring the real
/// store's own two-tier contract (starting a new attempt vs continuing
/// one already bound to a specific key).
private final class FakeSigningKeyStore: AthleteDeviceSigningKeyStoring, @unchecked Sendable {
    var existingKeyAvailable = true
    private(set) var loadExistingCallCount = 0
    private(set) var loadOrCreateCallCount = 0
    private(set) var signedMessages: [Data] = []

    func loadOrCreateSigningKey() throws -> AthleteDeviceSigningKey {
        loadOrCreateCallCount += 1
        return makeKey()
    }

    func loadExistingSigningKey() throws -> AthleteDeviceSigningKey {
        loadExistingCallCount += 1
        guard existingKeyAvailable else {
            throw AthleteDeviceSigningKeyStoreError.noKeyForCurrentInstallation
        }
        return makeKey()
    }

    private func makeKey() -> AthleteDeviceSigningKey {
        AthleteDeviceSigningKey(fixedPublicKey: Data([0x04] + Array(repeating: 0xAB, count: 64)), fixedSignature: Data(repeating: 0xCD, count: 64)) { [weak self] message in
            self?.signedMessages.append(message)
        }
    }
}

private final class FakeReceiptStore: AthleteDeviceAuthorizationReceiptStoring, @unchecked Sendable {
    struct SaveFailure: Error {}

    private(set) var savedReceipts: [AthleteDeviceAuthorizationReceipt] = []
    var storedReceipt: AthleteDeviceAuthorizationReceipt?
    private(set) var clearCallCount = 0
    private(set) var saveCallCount = 0
    /// The 1-based `saveReceipt` call number that should fail, if any —
    /// a deterministic alternative to flipping a flag mid-flight (which
    /// would depend on exactly when a concurrently-running attempt
    /// happens to reach its own save call, a timing guess this task
    /// explicitly rules out). `nil` (the default) never fails.
    var failOnSaveCallNumber: Int?

    func loadReceipt() -> AthleteDeviceAuthorizationReceipt? { storedReceipt }

    func saveReceipt(_ receipt: AthleteDeviceAuthorizationReceipt) throws {
        saveCallCount += 1
        if saveCallCount == failOnSaveCallNumber {
            throw SaveFailure()
        }
        savedReceipts.append(receipt)
        storedReceipt = receipt
    }

    func clearReceipt() {
        clearCallCount += 1
        storedReceipt = nil
    }
}

@Suite("AthleteDeviceAuthorizationPairingCoordinator (Athlete Connection V1, backend device authorization, review round 3)")
@MainActor
struct AthleteDeviceAuthorizationPairingCoordinatorTests {

    private static let baseURL = URL(string: "https://device-auth.invalid/functions/v1")!
    private static let invitationId = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private static let requestId = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private static let qrText = AthleteDeviceAuthorizationQRPayload.encode(invitationId: invitationId).absoluteString

    private func makeCoordinator(
        transport: FakeTransport = FakeTransport(),
        signingKeyStore: FakeSigningKeyStore = FakeSigningKeyStore(),
        receiptStore: FakeReceiptStore = FakeReceiptStore()
    ) -> (AthleteDeviceAuthorizationPairingCoordinator, FakeTransport, FakePollingClock, FakeReceiptStore, FakeSigningKeyStore) {
        let service = AthleteDeviceAuthorizationService(
            configuration: ParentAuthenticationConfiguration(baseURL: Self.baseURL),
            gatewayConfiguration: AthleteDeviceAuthorizationGatewayConfiguration(anonKey: "test-anon-key"),
            transport: transport,
            signingKeyStore: signingKeyStore
        )
        let clock = FakePollingClock()
        let coordinator = AthleteDeviceAuthorizationPairingCoordinator(service: service, clock: clock, receiptStore: receiptStore)
        return (coordinator, transport, clock, receiptStore, signingKeyStore)
    }

    /// `beginPairing`/`resumePendingAttemptIfAny`/`continuePendingAttempt`
    /// are synchronous — they own their own `Task` internally — so tests
    /// drive the coordinator to a settled terminal state by polling
    /// `coordinator.state` with a short real sleep between checks,
    /// bounded by a generous timeout. This is NOT a timing guess about
    /// WHEN the attempt settles (the fake clock never really sleeps, so
    /// every poll tick inside the coordinator itself runs essentially
    /// instantly) — it only waits for Swift's own task scheduler to run
    /// the already-ready continuation, which real `Task.sleep` calls are
    /// the standard way to yield for in these async tests.
    @discardableResult
    private func waitForSettled(
        _ coordinator: AthleteDeviceAuthorizationPairingCoordinator,
        timeoutMS: Int = 2000,
        ignoringInitialState: AthleteDeviceAuthorizationPairingCoordinator.State? = nil
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMS))
        while ContinuousClock.now < deadline {
            let state = coordinator.state
            // Continue schedules an owned Task; the OLD interrupted state
            // is not evidence that it has run. Wait for a new settled state.
            if let ignoringInitialState, state == ignoringInitialState {
                try? await Task.sleep(nanoseconds: 5_000_000)
                continue
            }
            switch state {
            case .idle, .resuming, .reconfirmingPreviousGrant, .submitting, .awaitingApproval, .claiming:
                try? await Task.sleep(nanoseconds: 5_000_000)
            case .authorized, .failed, .interrupted:
                return true
            }
        }
        Issue.record("Timed out waiting for a new settled state; got \(coordinator.state)")
        return false
    }

    @Test("An invalid/unsupported scanned code is rejected with .failed, and no network request is ever sent")
    func invalidCodeNeverReachesTheNetwork() async {
        let (coordinator, transport, _, _, _) = makeCoordinator()

        for candidate in ["not a supported code", "//invite?v=1", "https://invite?v=1", "voxtr-connect://["] {
            coordinator.beginPairing(scannedText: candidate)
            await waitForSettled(coordinator)

            guard case .failed = coordinator.state else {
                Issue.record("expected .failed, got \(coordinator.state)")
                return
            }
            #expect(transport.sentPaths.isEmpty, "candidate: \(candidate)")
        }
    }

    @Test("A valid scan that is approved on the first poll tick completes end-to-end: submitted -> awaitingApproval -> issued -> claiming -> authorized, and the receipt records the grant")
    func happyPathReachesAuthorized() async {
        let (coordinator, transport, _, receiptStore, _) = makeCoordinator()
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: [
            "outcome": "submitted",
            "connection_request_id": Self.requestId.uuidString,
            "display_code": "A1B2C3",
        ])
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "33333333-3333-3333-3333-333333333333",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: [
            "outcome": "granted",
            "grant_id": "44444444-4444-4444-4444-444444444444",
            "recovery_deadline": "2026-10-02T00:00:00Z",
        ])

        coordinator.beginPairing(scannedText: Self.qrText)
        await waitForSettled(coordinator)

        #expect(coordinator.state == .authorized(grantId: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))
        #expect(transport.sentPaths == ["connection-request-submit", "claim-challenge", "claim-submit"])
        #expect(receiptStore.storedReceipt?.grantId == UUID(uuidString: "44444444-4444-4444-4444-444444444444")!)
        #expect(receiptStore.storedReceipt?.invitationId == Self.invitationId)
        #expect(receiptStore.storedReceipt?.connectionRequestId == Self.requestId)
    }

    @Test("invitation_not_available on submission fails immediately without ever polling claim-challenge")
    func invitationNotAvailableFailsWithoutPolling() async {
        let (coordinator, transport, _, _, _) = makeCoordinator()
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: ["outcome": "invitation_not_available"])

        coordinator.beginPairing(scannedText: Self.qrText)
        await waitForSettled(coordinator)

        guard case .failed = coordinator.state else {
            Issue.record("expected .failed, got \(coordinator.state)")
            return
        }
        #expect(transport.sentPaths == ["connection-request-submit"])
    }

    @Test("too_many_requests tells the Athlete to ask for a NEW invitation, never to wait — the per-invitation cap does not reset by waiting")
    func tooManyRequestsMessageOffersNewInvitation() async {
        let (coordinator, transport, _, _, _) = makeCoordinator()
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: ["outcome": "too_many_requests"])

        coordinator.beginPairing(scannedText: Self.qrText)
        await waitForSettled(coordinator)

        guard case .failed(let message) = coordinator.state else {
            Issue.record("expected .failed, got \(coordinator.state)")
            return
        }
        #expect(!message.lowercased().contains("wait"))
        #expect(message.lowercased().contains("new"))
    }

    @Test("An ambiguous network failure during claim-submit retries with a FRESH challenge for the SAME request — it never resubmits connection-request-submit")
    func ambiguousClaimFailureRetriesWithFreshChallenge() async throws {
        let (coordinator, transport, _, receiptStore, signingKeyStore) = makeCoordinator()
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: [
            "outcome": "submitted",
            "connection_request_id": Self.requestId.uuidString,
            "display_code": "A1B2C3",
        ])
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "33333333-3333-3333-3333-333333333333",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        // Explicitly queue a lost transport response BEFORE the successful
        // retry. An empty queue followed by a success stub would let the
        // FIRST claim succeed and never exercise the ambiguous failure.
        transport.enqueueNetworkFailure(path: "claim-submit")
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "55555555-5555-5555-5555-555555555555",
            "nonce": "AQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRobHB0eHyA",
            "expires_at": "2026-10-01T00:02:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: [
            "outcome": "granted",
            "grant_id": "44444444-4444-4444-4444-444444444444",
            "recovery_deadline": "2026-10-02T00:00:00Z",
        ])

        coordinator.beginPairing(scannedText: Self.qrText)
        guard await waitForSettled(coordinator) else {
            coordinator.cancel()
            return
        }

        #expect(coordinator.state == .authorized(grantId: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))
        // Both actual claim submissions count, including the lost response.
        #expect(transport.sentPaths == ["connection-request-submit", "claim-challenge", "claim-submit", "claim-challenge", "claim-submit"])
        let submissionBodies = try transport.requestBodies(path: "connection-request-submit")
        #expect(submissionBodies == [[
            "invitation_id": Self.invitationId.uuidString,
            "device_public_key": AthleteDeviceAuthorizationService.base64UrlEncode(Data([0x04] + Array(repeating: 0xAB, count: 64))),
        ]])
        let challengeBodies = try transport.requestBodies(path: "claim-challenge")
        #expect(challengeBodies == [
            ["connection_request_id": Self.requestId.uuidString],
            ["connection_request_id": Self.requestId.uuidString],
        ])
        let claimBodies = try transport.requestBodies(path: "claim-submit")
        let challengeIds = [
            UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
            UUID(uuidString: "55555555-5555-5555-5555-555555555555")!,
        ]
        let expectedClaimBodies = challengeIds.map { challengeId in
            [
                "invitation_id": Self.invitationId.uuidString,
                "connection_request_id": Self.requestId.uuidString,
                "challenge_id": challengeId.uuidString,
                "signature": AthleteDeviceAuthorizationService.base64UrlEncode(Data(repeating: 0xCD, count: 64)),
            ]
        }
        #expect(claimBodies == expectedClaimBodies)
        // The only key creation/retrieval for a new attempt is submission;
        // both signatures must use the existing installation key.
        #expect(signingKeyStore.loadOrCreateCallCount == 1)
        #expect(signingKeyStore.loadExistingCallCount == 2)
        let expectedMessages = [
            AthleteDeviceAuthorizationService.canonicalMessageBytes(
                challengeId: challengeIds[0], requestId: Self.requestId, invitationId: Self.invitationId,
                nonce: Data((0..<32).map { UInt8($0) })
            ),
            AthleteDeviceAuthorizationService.canonicalMessageBytes(
                challengeId: challengeIds[1], requestId: Self.requestId, invitationId: Self.invitationId,
                nonce: Data((1...32).map { UInt8($0) })
            ),
        ]
        #expect(signingKeyStore.signedMessages == expectedMessages)
        #expect(receiptStore.storedReceipt?.connectionRequestId == Self.requestId)
        #expect(receiptStore.storedReceipt?.invitationId == Self.invitationId)
    }

    // MARK: - Review round 3: receipts are never proof of current authorization

    @Test("resumePendingAttemptIfAny() with a receipt already recording a grant reconfirms it with the backend (fresh challenge + signed claim, reported back as already_granted) BEFORE ever reporting .authorized — it never shortcuts straight there from the stored grantId alone")
    func resumeWithGrantedReceiptReconfirmsWithBackendFirst() async {
        let receiptStore = FakeReceiptStore()
        let grantId = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId,
            displayCode: "A1B2C3",
            grantId: grantId,
            recoveryDeadline: Date().addingTimeInterval(3600)
        )
        let (coordinator, transport, _, _, signingKeyStore) = makeCoordinator(receiptStore: receiptStore)
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "55555555-5555-5555-5555-555555555555",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: [
            "outcome": "already_granted",
            "grant_id": grantId.uuidString,
            "recovery_deadline": "2026-10-02T00:00:00Z",
        ])

        coordinator.resumePendingAttemptIfAny()
        await waitForSettled(coordinator)

        #expect(coordinator.state == .authorized(grantId: grantId))
        // The reconfirmation genuinely went over the network — this is
        // the entire point of the fix: a stored grantId alone is never
        // enough.
        #expect(transport.sentPaths == ["claim-challenge", "claim-submit"])
        // Continuing an attempt already bound to a key uses
        // loadExistingSigningKey() exclusively — never loadOrCreate,
        // which could silently mint a replacement key. Two calls: the
        // resume path's own pre-check plus the real signing call inside
        // submitClaim.
        #expect(signingKeyStore.loadExistingCallCount == 2)
        #expect(signingKeyStore.loadOrCreateCallCount == 0)
    }

    @Test("resumePendingAttemptIfAny() never uses a locally-stored recoveryDeadline as authorization proof — even an already-passed local deadline still goes through real backend reconfirmation rather than failing, or succeeding, locally")
    func resumeNeverTreatsLocalRecoveryDeadlineAsAuthority() async {
        let receiptStore = FakeReceiptStore()
        let grantId = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId,
            grantId: grantId,
            // Already in the past, locally — must not, by itself, cause
            // either a local success or a local failure.
            recoveryDeadline: Date(timeIntervalSince1970: 0)
        )
        let (coordinator, transport, _, _, _) = makeCoordinator(receiptStore: receiptStore)
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "55555555-5555-5555-5555-555555555555",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: ["outcome": "recovery_window_expired"])

        coordinator.resumePendingAttemptIfAny()
        await waitForSettled(coordinator)

        // The BACKEND's own rejection, not the local clock, is what
        // ultimately fails this — but it still had to be asked.
        #expect(transport.sentPaths == ["claim-challenge", "claim-submit"])
        guard case .failed = coordinator.state else {
            Issue.record("expected .failed (from the backend's own recovery_window_expired), got \(coordinator.state)")
            return
        }
    }

    @Test("A reinstalled/orphaned receipt — this installation's key no longer exists — is cleared and never authorizes or generates a replacement key, without any network call")
    func reinstalledKeyNeverAuthorizesOrphanedReceipt() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId,
            grantId: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!
        )
        let signingKeyStore = FakeSigningKeyStore()
        signingKeyStore.existingKeyAvailable = false
        let (coordinator, transport, _, _, _) = makeCoordinator(signingKeyStore: signingKeyStore, receiptStore: receiptStore)

        coordinator.resumePendingAttemptIfAny()
        await waitForSettled(coordinator)

        guard case .failed = coordinator.state else {
            Issue.record("expected .failed, got \(coordinator.state)")
            return
        }
        #expect(transport.sentPaths.isEmpty, "a missing/orphaned key must never even attempt a network reconfirmation")
        #expect(receiptStore.clearCallCount == 1)
        #expect(signingKeyStore.loadOrCreateCallCount == 0, "must never generate a replacement key for an old request")
    }

    @Test("A missing key for a receipt with NO grant yet is handled identically — cleared, never authorized, never generates a replacement key")
    func reinstalledKeyNeverResumesPendingReceiptEither() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId
        )
        let signingKeyStore = FakeSigningKeyStore()
        signingKeyStore.existingKeyAvailable = false
        let (coordinator, transport, _, _, _) = makeCoordinator(signingKeyStore: signingKeyStore, receiptStore: receiptStore)

        coordinator.resumePendingAttemptIfAny()
        await waitForSettled(coordinator)

        guard case .failed = coordinator.state else {
            Issue.record("expected .failed, got \(coordinator.state)")
            return
        }
        #expect(transport.sentPaths.isEmpty)
        #expect(receiptStore.clearCallCount == 1)
        #expect(signingKeyStore.loadOrCreateCallCount == 0)
    }

    // MARK: - Review round 3: explicit saveReceipt handling

    @Test("A receipt save failure right after a successful submission stops the attempt BEFORE any claim is ever sent — never silently proceeding with a false promise of durable recovery")
    func pendingReceiptSaveFailureBlocksTheClaim() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.failOnSaveCallNumber = 1
        let (coordinator, transport, _, _, _) = makeCoordinator(receiptStore: receiptStore)
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: [
            "outcome": "submitted",
            "connection_request_id": Self.requestId.uuidString,
            "display_code": "A1B2C3",
        ])
        // If the bug were still present, a claim-challenge/claim-submit
        // call would follow — deliberately no stubs configured for
        // either, so the test fails loudly (NoStubConfigured) if this
        // regresses.

        coordinator.beginPairing(scannedText: Self.qrText)
        await waitForSettled(coordinator)

        guard case .failed = coordinator.state else {
            Issue.record("expected .failed, got \(coordinator.state)")
            return
        }
        #expect(transport.sentPaths == ["connection-request-submit"], "claim-challenge/claim-submit must never be reached when the pending receipt couldn't be saved")
    }

    @Test("A receipt save failure AFTER the backend already confirmed the grant still reports .authorized truthfully, but sets an explicit warning that the local record couldn't be saved")
    func postGrantReceiptSaveFailureStillReportsAuthorizedWithWarning() async {
        let receiptStore = FakeReceiptStore()
        // Deterministic, not a timing guess: the FIRST saveReceipt call
        // (right after submission) must succeed — only the SECOND one
        // (after the grant) is made to fail.
        receiptStore.failOnSaveCallNumber = 2
        let (coordinator, transport, _, _, _) = makeCoordinator(receiptStore: receiptStore)
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: [
            "outcome": "submitted",
            "connection_request_id": Self.requestId.uuidString,
            "display_code": "A1B2C3",
        ])
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "33333333-3333-3333-3333-333333333333",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: [
            "outcome": "granted",
            "grant_id": "44444444-4444-4444-4444-444444444444",
            "recovery_deadline": "2026-10-02T00:00:00Z",
        ])

        coordinator.beginPairing(scannedText: Self.qrText)
        await waitForSettled(coordinator)

        #expect(coordinator.state == .authorized(grantId: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!), "the backend DID confirm this — it must be reported truthfully regardless of the local save outcome")
        #expect(coordinator.unpersistedAuthorizationWarning != nil, "the narrower local-persistence failure must be communicated, not silently discarded")
    }

    // MARK: - Review round 3: resumable interruption ("Continue connection")

    @Test("A transient network failure requesting a challenge is a resumable interruption, not a terminal failure — the stored display code is preserved, and continuePendingAttempt() resumes with a FRESH challenge for the SAME request/key, never resubmitting connection-request-submit")
    func transientFailureOffersContinueWithSameRequestAndFreshChallenge() async throws {
        let (coordinator, transport, _, receiptStore, signingKeyStore) = makeCoordinator()
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: [
            "outcome": "submitted",
            "connection_request_id": Self.requestId.uuidString,
            "display_code": "A1B2C3",
        ])
        // The initial challenge request explicitly loses its response.
        transport.enqueueNetworkFailure(path: "claim-challenge")

        coordinator.beginPairing(scannedText: Self.qrText)
        guard await waitForSettled(coordinator) else {
            coordinator.cancel()
            return
        }

        guard case .interrupted(let displayCode) = coordinator.state else {
            Issue.record("expected .interrupted, got \(coordinator.state)")
            return
        }
        #expect(displayCode == "A1B2C3")
        #expect(receiptStore.storedReceipt != nil, "the receipt must still be intact after a transient interruption")
        #expect(receiptStore.storedReceipt?.connectionRequestId == Self.requestId)
        #expect(receiptStore.storedReceipt?.invitationId == Self.invitationId)
        #expect(receiptStore.storedReceipt?.displayCode == "A1B2C3")
        #expect(transport.sentPaths == ["connection-request-submit", "claim-challenge"])

        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "55555555-5555-5555-5555-555555555555",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: [
            "outcome": "granted",
            "grant_id": "44444444-4444-4444-4444-444444444444",
            "recovery_deadline": "2026-10-02T00:00:00Z",
        ])

        let interruptedState = coordinator.state
        coordinator.continuePendingAttempt()
        guard await waitForSettled(coordinator, ignoringInitialState: interruptedState) else {
            coordinator.cancel()
            return
        }

        #expect(coordinator.state == .authorized(grantId: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))
        #expect(transport.sentPaths == ["connection-request-submit", "claim-challenge", "claim-challenge", "claim-submit"], "continuing must request another challenge, never resubmit the connection request")
        let submissionBodies = try transport.requestBodies(path: "connection-request-submit")
        #expect(submissionBodies == [[
            "invitation_id": Self.invitationId.uuidString,
            "device_public_key": AthleteDeviceAuthorizationService.base64UrlEncode(Data([0x04] + Array(repeating: 0xAB, count: 64))),
        ]])
        let challengeBodies = try transport.requestBodies(path: "claim-challenge")
        #expect(challengeBodies == [
            ["connection_request_id": Self.requestId.uuidString],
            ["connection_request_id": Self.requestId.uuidString],
        ])
        let challengeId = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!
        let claimBodies = try transport.requestBodies(path: "claim-submit")
        #expect(claimBodies == [[
            "invitation_id": Self.invitationId.uuidString,
            "connection_request_id": Self.requestId.uuidString,
            "challenge_id": challengeId.uuidString,
            "signature": AthleteDeviceAuthorizationService.base64UrlEncode(Data(repeating: 0xCD, count: 64)),
        ]])
        let expectedMessage = AthleteDeviceAuthorizationService.canonicalMessageBytes(
            challengeId: challengeId, requestId: Self.requestId, invitationId: Self.invitationId,
            nonce: Data((0..<32).map { UInt8($0) })
        )
        #expect(signingKeyStore.signedMessages == [expectedMessage])
        #expect(receiptStore.storedReceipt?.connectionRequestId == Self.requestId)
        #expect(receiptStore.storedReceipt?.invitationId == Self.invitationId)
        #expect(receiptStore.storedReceipt?.displayCode == "A1B2C3")
        #expect(signingKeyStore.loadOrCreateCallCount == 1, "only the ORIGINAL submission may have generated/loaded a key to start with")
        // Two calls: `continuePendingAttempt()`'s own pre-check
        // (`currentInstallationHasExistingSigningKey()`) plus the real
        // signing call inside `submitClaim` — never `loadOrCreate`.
        #expect(signingKeyStore.loadExistingCallCount == 2, "continuing uses the SAME already-established key, never a newly minted one")
    }

    @Test("Poll budget exhaustion is a resumable interruption, not a terminal failure, and preserves the stored display code")
    func pollBudgetExhaustionIsResumable() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId,
            displayCode: "Q1W2E3"
        )
        let (coordinator, transport, _, _, _) = makeCoordinator(receiptStore: receiptStore)
        // Every claim-challenge call reports .requestNotAvailable —
        // the loop must exhaust its own budget rather than hang.
        for _ in 0..<AthleteDeviceAuthorizationPairingCoordinator.maxPollAttempts {
            transport.enqueue(path: "claim-challenge", statusCode: 200, json: ["outcome": "request_not_available"])
        }

        coordinator.resumePendingAttemptIfAny()
        await waitForSettled(coordinator, timeoutMS: 5000)

        guard case .interrupted(let displayCode) = coordinator.state else {
            Issue.record("expected .interrupted, got \(coordinator.state)")
            return
        }
        #expect(displayCode == "Q1W2E3")
        #expect(transport.sentPaths.filter { $0 == "claim-challenge" }.count == AthleteDeviceAuthorizationPairingCoordinator.maxPollAttempts)
    }

    @Test("A permanent local failure (no usable signing key for claim-submit) stops the attempt immediately — it is never retried automatically up to the full poll budget")
    func permanentLocalFailureStopsWithoutAutomaticRetryLoop() async {
        let signingKeyStore = FakeSigningKeyStore()
        let (coordinator, transport, _, _, _) = makeCoordinator(signingKeyStore: signingKeyStore)
        transport.enqueue(path: "connection-request-submit", statusCode: 200, json: [
            "outcome": "submitted",
            "connection_request_id": Self.requestId.uuidString,
            "display_code": "A1B2C3",
        ])
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "33333333-3333-3333-3333-333333333333",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        // The key becomes unavailable only once claim-submit actually
        // needs it — submitConnectionRequest's own loadOrCreate is
        // unaffected, matching a real mid-attempt Keychain/Secure
        // Enclave failure.
        signingKeyStore.existingKeyAvailable = false

        coordinator.beginPairing(scannedText: Self.qrText)
        await waitForSettled(coordinator)

        guard case .interrupted = coordinator.state else {
            Issue.record("expected .interrupted, got \(coordinator.state)")
            return
        }
        #expect(transport.sentPaths.filter { $0 == "claim-challenge" }.count == 1, "a permanent local failure must stop immediately, never burn through the poll budget retrying something a network retry can never fix")
    }

    // MARK: - Resuming/continuing (existing behavior, re-verified against the new design)

    @Test("resumePendingAttemptIfAny() with a receipt that has NOT yet recorded a grant resumes polling claim-challenge for the SAME invitation/request — never re-submitting a connection request")
    func resumeWithoutGrantResumesPolling() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId
        )
        let (coordinator, transport, _, _, _) = makeCoordinator(receiptStore: receiptStore)
        transport.enqueue(path: "claim-challenge", statusCode: 200, json: [
            "outcome": "issued",
            "challenge_id": "33333333-3333-3333-3333-333333333333",
            "nonce": "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8",
            "expires_at": "2026-10-01T00:01:00Z",
        ])
        transport.enqueue(path: "claim-submit", statusCode: 200, json: [
            "outcome": "granted",
            "grant_id": "44444444-4444-4444-4444-444444444444",
            "recovery_deadline": "2026-10-02T00:00:00Z",
        ])

        coordinator.resumePendingAttemptIfAny()
        await waitForSettled(coordinator)

        #expect(coordinator.state == .authorized(grantId: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!))
        #expect(transport.sentPaths == ["claim-challenge", "claim-submit"])
    }

    // MARK: - Review round 4's own UI finish: show the comparison code under pending resume

    @Test("resumePendingAttemptIfAny() with a receipt that has NOT yet recorded a grant shows its stored display code the MOMENT resume begins — before any claim-challenge round trip even completes, never only after a timeout — and never calls connection-request-submit")
    func resumeWithoutGrantShowsStoredDisplayCodeImmediately() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId,
            displayCode: "Q1W2E3"
        )
        let gate = SuspensionGate()
        let transport = GatedClaimChallengeTransport(gate: gate)
        let service = AthleteDeviceAuthorizationService(
            configuration: ParentAuthenticationConfiguration(baseURL: Self.baseURL),
            gatewayConfiguration: AthleteDeviceAuthorizationGatewayConfiguration(anonKey: "test-anon-key"),
            transport: transport,
            signingKeyStore: FakeSigningKeyStore()
        )
        let coordinator = AthleteDeviceAuthorizationPairingCoordinator(service: service, clock: FakePollingClock(), receiptStore: receiptStore)

        coordinator.resumePendingAttemptIfAny()
        // Deterministic via real suspension signaling, never a timing
        // guess: wait until the coordinator's own FIRST claim-challenge
        // call has genuinely started. `state` was already set to
        // `.resuming` before that call was even made, and no response —
        // not even `request_not_available` — has arrived yet, which is
        // exactly the point: the code must be visible immediately on
        // resume, never only once the backend answers or the poll
        // budget runs out.
        await gate.waitUntilEntered()

        guard case .resuming(let displayCode) = coordinator.state else {
            Issue.record("expected .resuming, got \(coordinator.state)")
            return
        }
        #expect(displayCode == "Q1W2E3", "the receipt's own comparison code must be shown immediately on resume, not only after a timeout")
        #expect(transport.sentPaths == ["claim-challenge"], "resuming must never call connection-request-submit")

        await gate.release()
        await waitForSettled(coordinator, timeoutMS: 5000)

        guard case .interrupted(let finalDisplayCode) = coordinator.state else {
            Issue.record("expected .interrupted once the poll budget is exhausted, got \(coordinator.state)")
            return
        }
        #expect(finalDisplayCode == "Q1W2E3", "the SAME display code must still be preserved after the attempt interrupts")
        #expect(transport.sentPaths.allSatisfy { $0 == "claim-challenge" }, "resuming must never call connection-request-submit, at any point")
    }

    @Test("A receipt with NO stored display code resumes honestly without fabricating one")
    func resumeWithoutDisplayCodeNeverInventsOne() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(
            invitationId: Self.invitationId,
            connectionRequestId: Self.requestId
        )
        let gate = SuspensionGate()
        let transport = GatedClaimChallengeTransport(gate: gate)
        let service = AthleteDeviceAuthorizationService(
            configuration: ParentAuthenticationConfiguration(baseURL: Self.baseURL),
            gatewayConfiguration: AthleteDeviceAuthorizationGatewayConfiguration(anonKey: "test-anon-key"),
            transport: transport,
            signingKeyStore: FakeSigningKeyStore()
        )
        let coordinator = AthleteDeviceAuthorizationPairingCoordinator(service: service, clock: FakePollingClock(), receiptStore: receiptStore)

        coordinator.resumePendingAttemptIfAny()
        await gate.waitUntilEntered()

        guard case .resuming(let displayCode) = coordinator.state else {
            Issue.record("expected .resuming, got \(coordinator.state)")
            return
        }
        #expect(displayCode == nil, "an older receipt saved before displayCode existed must never have one invented for it")

        await gate.release()
    }

    @Test("reset() discards any stored receipt — the explicit 'Scan again' action starts a genuinely new attempt, never silently leaving a stale pending/interrupted receipt behind")
    func resetDiscardsStoredReceipt() async {
        let receiptStore = FakeReceiptStore()
        receiptStore.storedReceipt = AthleteDeviceAuthorizationReceipt(invitationId: Self.invitationId, connectionRequestId: Self.requestId)
        let (coordinator, _, _, _, _) = makeCoordinator(receiptStore: receiptStore)

        coordinator.reset()

        #expect(receiptStore.clearCallCount == 1)
        #expect(coordinator.state == .idle)
    }

    @Test("A second overlapping beginPairing(_:) call while one is still suspended on its own network await cancels the first and starts the second — old work can never overwrite a newer scan's state")
    func newerScanCancelsOlderInFlightAttempt() async {
        let gate = SuspensionGate()
        let transport = GatedSubmitTransport(gate: gate)
        let service = AthleteDeviceAuthorizationService(
            configuration: ParentAuthenticationConfiguration(baseURL: Self.baseURL),
            gatewayConfiguration: AthleteDeviceAuthorizationGatewayConfiguration(anonKey: "test-anon-key"),
            transport: transport,
            signingKeyStore: FakeSigningKeyStore()
        )
        let coordinator = AthleteDeviceAuthorizationPairingCoordinator(service: service, clock: FakePollingClock())

        coordinator.beginPairing(scannedText: Self.qrText)
        // Deterministic via real suspension signaling (never a timing
        // guess): wait until the FIRST call's own `connection-request-submit`
        // network await has genuinely started before issuing the second.
        await gate.waitUntilEntered()

        // A second, newer scan — this must win: it bumps the
        // coordinator's generation, so when the first call's gated
        // network response is eventually released, its own stale result
        // (gate.release() below delivers an .invitationNotAvailable
        // outcome) must be discarded rather than overwriting whatever
        // the second attempt produces.
        let expectedState = AthleteDeviceAuthorizationPairingCoordinator.State.failed("That code isn't a Vǫxtr device authorization code. Try scanning again.")
        coordinator.beginPairing(scannedText: "not a supported code")
        await waitForSettled(coordinator)
        #expect(coordinator.state == expectedState)

        // Release the now-stale first attempt's gated network call and
        // re-check repeatedly across a short real window — not a guess
        // about WHEN the stale continuation resumes (both it and this
        // test body are MainActor-serialized, so their exact relative
        // order on a single tick is unspecified), but a bounded,
        // repeated check that its late, discarded result never
        // overwrites the newer attempt's already-settled state at any
        // point after release.
        await gate.release()
        for _ in 0..<10 {
            #expect(coordinator.state == expectedState)
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private actor SuspensionGate {
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var hasEntered = false
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var released = false

    func markEntered() {
        hasEntered = true
        enteredContinuation?.resume()
        enteredContinuation = nil
    }

    func waitUntilEntered() async {
        if hasEntered { return }
        await withCheckedContinuation { enteredContinuation = $0 }
    }

    func waitForRelease() async {
        if released { return }
        await withCheckedContinuation { releaseContinuation = $0 }
    }

    func release() {
        released = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }
}

/// Suspends indefinitely on its one `connection-request-submit` call
/// until the test releases it — mirrors `ParentAuthenticationServiceTests
/// .SuspendableFakeTransport`'s own continuation-based pattern. Resolves
/// to a harmless, real business outcome on release (never a crash),
/// since the point of this fake is to prove the COORDINATOR discards a
/// late result, not to prove the transport itself fails.
private final class GatedSubmitTransport: ParentAuthenticationTransport, @unchecked Sendable {
    private let gate: SuspensionGate

    init(gate: SuspensionGate) {
        self.gate = gate
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        await gate.markEntered()
        await gate.waitForRelease()
        let body = try! JSONSerialization.data(withJSONObject: ["outcome": "invitation_not_available"] as [String: Any])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

/// Suspends indefinitely on its FIRST call until the test releases it,
/// then answers every call (including that first one) with
/// `request_not_available` — lets a test observe `.resuming`'s own
/// published state deterministically BEFORE any claim-challenge round
/// trip completes, rather than racing a fixed real-time wait against a
/// poll loop whose own fake clock never actually sleeps. Tracks every
/// path called so a test can assert `connection-request-submit` is
/// never among them.
private final class GatedClaimChallengeTransport: ParentAuthenticationTransport, @unchecked Sendable {
    private let gate: SuspensionGate
    private(set) var sentPaths: [String] = []

    init(gate: SuspensionGate) {
        self.gate = gate
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        sentPaths.append(request.url!.lastPathComponent)
        await gate.markEntered()
        await gate.waitForRelease()
        let body = try! JSONSerialization.data(withJSONObject: ["outcome": "request_not_available"] as [String: Any])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}
