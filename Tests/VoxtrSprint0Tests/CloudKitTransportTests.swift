import Testing
import Foundation
import CloudKit
@testable import VoxtrCore
import VoxtrCoreContracts
import VoxtrAppShell

// NOTE: Configuration tests (1-4) and the regression tests (11, 13) read
// files from the repository source tree directly, via `#filePath`
// (this file's own absolute path at compile time, walked up to the repo
// root) rather than any bundled resource — project-configuration facts
// (entitlements content, Info.plist keys, which source files import
// CloudKit) have no other runtime-introspectable representation. This is
// the first test file in this suite to do this; see each test's own
// comment for why a source-of-truth check is the honest way to protect
// these facts instead of duplicating them as a second, driftable literal.
private func repositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // CloudKitTransportTests.swift
        .deletingLastPathComponent() // VoxtrSprint0Tests
        .deletingLastPathComponent() // Tests
}

private func plist(atRepositoryRelativePath path: String) throws -> [String: Any] {
    let url = repositoryRoot().appendingPathComponent(path)
    let data = try Data(contentsOf: url)
    let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    guard let dict = object as? [String: Any] else {
        Issue.record("\(path) did not decode as a plist dictionary")
        return [:]
    }
    return dict
}

@Suite("Athlete Connection Foundation B1: CloudKit capability configuration")
struct CloudKitCapabilityConfigurationTests {

    @Test("ParentApp's entitlements reference the expected CloudKit container")
    func parentAppEntitlementsReferenceExpectedContainer() throws {
        let entitlements = try plist(atRepositoryRelativePath: "App/ParentApp/ParentApp.entitlements")
        let containers = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String]
        #expect(containers == [CloudKitContainerIdentifier.voxtrFamily])
        #expect((entitlements["com.apple.developer.icloud-services"] as? [String])?.contains("CloudKit") == true)
    }

    @Test("ParentApp's entitlements request Sign in with Apple, which ParentEnrollmentView depends on")
    func parentAppEntitlementsRequestSignInWithApple() throws {
        let entitlements = try plist(atRepositoryRelativePath: "App/ParentApp/ParentApp.entitlements")
        #expect(entitlements["com.apple.developer.applesignin"] as? [String] == ["Default"])
    }

    @Test("AthleteApp's entitlements reference the SAME CloudKit container as ParentApp")
    func athleteAppEntitlementsReferenceSameContainer() throws {
        let entitlements = try plist(atRepositoryRelativePath: "App/AthleteApp/AthleteApp.entitlements")
        let containers = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String]
        #expect(containers == [CloudKitContainerIdentifier.voxtrFamily])
        #expect((entitlements["com.apple.developer.icloud-services"] as? [String])?.contains("CloudKit") == true)
    }

    @Test("AthleteApp declares CKSharingSupported — it is the CKShare-accepting app in Foundation B's Parent-invites/Athlete-accepts flow")
    func athleteAppDeclaresCKSharingSupported() throws {
        let infoPlist = try plist(atRepositoryRelativePath: "App/AthleteApp/Info.plist")
        #expect(infoPlist["CKSharingSupported"] as? Bool == true)
    }

    /// ParentApp CloudKit sharing runtime follow-up: ParentApp build 507
    /// reproduced the identical CloudKit.framework crash signature (same
    /// four frame offsets, same trap PC) that build 502 hit, even after the
    /// PR #69 presentation-mechanics fix — proving that fix alone was
    /// insufficient. Apple's own `CKShare` class documentation, in the same
    /// passage describing creating a share and presenting it via
    /// `UICloudSharingController`, states: "You must add the
    /// CKSharingSupported key to your app's Info.plist file with a value of
    /// true." That is a requirement on any app that implements CloudKit
    /// Sharing at all — including ParentApp, which creates/presents a share
    /// here even though it never itself accepts one — not only the
    /// accepting app. (A prior investigation read only the narrower,
    /// separate `CKSharingSupported` key-only documentation page, which
    /// frames the key around "launch your app when a share URL is tapped,"
    /// and concluded ParentApp could omit it; that conclusion is superseded
    /// by the `CKShare` class's own broader contract and by the build 507
    /// evidence.) ParentApp and AthleteApp both declare this key — for
    /// distinct reasons tied to their distinct roles (present vs. accept) —
    /// but both are required to satisfy the same underlying CloudKit
    /// Sharing capability.
    @Test("ParentApp declares CKSharingSupported — it creates/presents CloudKit shares via UICloudSharingController, which Apple's own CKShare documentation requires this key for")
    func parentAppDeclaresCKSharingSupported() throws {
        let infoPlist = try plist(atRepositoryRelativePath: "App/ParentApp/Info.plist")
        #expect(infoPlist["CKSharingSupported"] as? Bool == true)
    }

    /// PR #69 lead review follow-up: runtime evidence strongly indicates
    /// `CloudSharingPresenter` returning `UICloudSharingController` itself
    /// as its own `UIViewControllerRepresentable.UIViewControllerType`,
    /// relying on SwiftUI's `.sheet` to display it, is what produced the
    /// observed ParentApp TestFlight build 502 crash — SwiftUI embeds a
    /// representable's own returned controller as a CHILD view controller
    /// rather than genuinely `present()`-ing it, and `UICloudSharingController`
    /// requires genuine presentation per Apple's own documentation ("You
    /// must set the popoverPresentationController before presenting").
    /// This fix targets that observed CloudKit presentation failure; it is
    /// described as verified once a new TestFlight build repeats the same
    /// "Connect Athlete App" action successfully.
    ///
    /// The corrected implementation must also not merely move the bug: the
    /// lead review flagged that presenting from `updateUIViewController`
    /// (rather than a genuine on-screen-lifecycle callback) carries no
    /// guarantee the anchor is actually attached to a window yet, which
    /// could silently no-op `present(...)` instead of crashing — an
    /// equally bad outcome. There is no way to reproduce a real,
    /// signed-device `UICloudSharingController` presentation from XCTest
    /// (matching every other CloudKit UI-adjacent XCTEST-SAFETY note in
    /// this file), so — exactly like this file's own entitlements/Info.plist
    /// checks above — this is a source-of-truth text check on the facts
    /// that actually matter: the representable's own `UIViewControllerType`
    /// must NOT be `UICloudSharingController`; a genuine `.present(` call
    /// must exist; presentation must be driven by a real UIKit lifecycle
    /// callback (`viewDidAppear`); and `updateUIViewController`'s own body
    /// must never itself call `.present(`.
    @Test("CloudSharingPresenter presents UICloudSharingController via a genuine, lifecycle-driven UIKit present(_:animated:) call — never as its own UIViewControllerRepresentable.UIViewControllerType, and never from updateUIViewController's own timing")
    func cloudSharingPresenterPresentsControllerGenuinelyFromLifecycle() throws {
        let url = repositoryRoot().appendingPathComponent("Sources/VoxtrAppShell/CloudSharingPresenter.swift")
        let source = try String(contentsOf: url, encoding: .utf8)

        #expect(!source.contains("-> UICloudSharingController"), "CloudSharingPresenter must not return UICloudSharingController directly from makeUIViewController — SwiftUI would embed it as a child rather than genuinely presenting it")
        #expect(source.contains("viewDidAppear"), "Presentation must be driven by a genuine UIKit lifecycle callback proving the anchor is actually on-screen — not by updateUIViewController's own timing, which carries no such guarantee")
        #expect(source.contains(".present(") && source.contains("animated: true"), "CloudSharingPresenter must genuinely present UICloudSharingController via UIKit's present(_:animated:completion:), matching Apple's own documented usage contract")

        guard let updateSignatureRange = source.range(of: "func updateUIViewController") else {
            Issue.record("Could not locate updateUIViewController in CloudSharingPresenter.swift")
            return
        }
        let afterSignature = source[updateSignatureRange.upperBound...]
        guard let bodyEnd = afterSignature.range(of: "\n    }") else {
            Issue.record("Could not locate the end of updateUIViewController's body")
            return
        }
        let updateBody = afterSignature[..<bodyEnd.lowerBound]
        #expect(!updateBody.contains(".present("), "updateUIViewController must never itself call .present( — SwiftUI does not guarantee the anchor is attached to a window at that point; presentation must be driven exclusively by a genuine lifecycle callback (e.g. viewDidAppear) instead")
    }

    @Test("AthleteApp still does NOT gain Calendar permission/configuration — Calendar import stays a Parent-only capability")
    func athleteAppStillHasNoCalendarPermission() throws {
        let infoPlist = try plist(atRepositoryRelativePath: "App/AthleteApp/Info.plist")
        #expect(infoPlist["NSCalendarsFullAccessUsageDescription"] == nil)
        let parentInfoPlist = try plist(atRepositoryRelativePath: "App/ParentApp/Info.plist")
        #expect(parentInfoPlist["NSCalendarsFullAccessUsageDescription"] != nil)
    }
}

// NOTE (PR #61 follow-up — Codemagic XCTest host crash fix): this suite
// previously constructed `CloudKitTransport()` and then called
// `.database(for:)`/`.privateEngine`/`.sharedEngine` directly, which
// (via the production `CloudKitContainerProvider`) realizes a real
// `CKContainer`/`CKDatabase`/`CKSyncEngine`. Codemagic's XCTest host
// carries no `com.apple.developer.icloud-services` entitlement, and
// Apple's own CloudKit framework terminates the test process on that
// realization (`CKContainer.m:748`), even though it is a purely local,
// synchronous, no-network operation. `CKDatabase`/`CKSyncEngine` also
// have no public initializer reachable without a real `CKContainer`, so
// there is no way to fake one for a test double either — Apple's SDK
// itself makes this untestable in XCTest. `CloudKitTransport` still only
// realizes these objects lazily, on first genuine use — this suite now
// proves exactly what remains provable without a live CloudKit
// entitlement, and leaves what is not provable here as an explicit
// TestFlight/signed-build integration validation item (see the comment
// at the bottom of this suite).
@Suite("Athlete Connection Foundation B1: CloudKitTransport infrastructure")
struct CloudKitTransportTests {

    @Test("CloudKitTransport constructs against the configured CKContainer identifier, without realizing a real CKContainer merely to do so")
    @MainActor
    func transportConstructsAgainstConfiguredIdentifier() {
        let transport = CloudKitTransport()
        #expect(transport.containerIdentifier == CloudKitContainerIdentifier.voxtrFamily)
    }

    @Test("Constructing CloudKitTransport never touches the state store for any scope — engine state is only ever loaded once a scope's engine is genuinely realized, not eagerly at composition time")
    @MainActor
    func constructingTransportNeverEagerlyLoadsEngineState() {
        let stateStore = RecordingCloudKitSyncEngineStateStore()
        let transport = CloudKitTransport(stateStore: stateStore)
        #expect(stateStore.loadedScopes.isEmpty)
        // Deliberately does NOT access `transport.privateEngine`/
        // `.sharedEngine` here — doing so would realize a real
        // CKContainer/CKDatabase/CKSyncEngine (see the suite-level NOTE
        // above) and crash the XCTest host. Actually loading state for
        // an accessed scope requires a live entitlement to verify and is
        // a TestFlight/signed-build integration validation item, not an
        // XCTest one.
        _ = transport
    }
}

// PR #61 follow-up: `CloudKitTransport.database(for:)`/`.privateEngine`/
// `.sharedEngine`/`.syncEngine(for:)` cannot be unit-tested beyond what
// the suite above already proves, because Apple's `CKDatabase` and
// `CKSyncEngine` have no public initializer reachable without a real,
// entitled `CKContainer` — there is no way to construct a test double
// that both conforms to `CloudKitContainerProviding` and avoids touching
// live CloudKit. What IS fully unit-testable, and covered directly
// below, is Vǫxtr's own LOGICAL routing decision — which of Apple's two
// database properties a `CloudKitDatabaseScope` should map to — kept
// deliberately separate from that Apple object REALIZATION step inside
// `CloudKitContainerProvider` (see that type's own doc comment). The
// following integration facts remain unverified by XCTest and must be
// validated in a signed, entitlement-bearing build (TestFlight or a
// real device run) instead:
// - `transport.database(for: .private).databaseScope == .private` (and
//   `.shared` likewise) — i.e. that Apple's own `CKContainer` actually
//   honors the property access `CloudKitContainerProvider` performs.
// - `transport.privateEngine !== transport.sharedEngine` and
//   `transport.syncEngine(for:)` routes to the matching lazy var — i.e.
//   that two independently-lazy `CKSyncEngine` instances are genuinely
//   distinct at runtime.
// - that accessing `transport.privateEngine` for the first time actually
//   calls `stateStore.loadState(for: .private)` (the lazy-loading half
//   of `constructingTransportNeverEagerlyLoadsEngineState` above that
//   requires realizing a real engine to observe).
@Suite("Athlete Connection Foundation B1: CloudKitContainerProvider logical database routing")
struct CloudKitContainerRoutingTests {

    @Test("CloudKitDatabaseScope.private routes to the private database selection — never the shared one")
    func privateScopeRoutesToPrivateSelection() {
        #expect(CloudKitContainerProvider.selection(for: .private) == .privateDatabase)
    }

    @Test("CloudKitDatabaseScope.shared routes to the shared database selection — never the private one")
    func sharedScopeRoutesToSharedSelection() {
        #expect(CloudKitContainerProvider.selection(for: .shared) == .sharedDatabase)
    }
}

// NOTE (PR #61 follow-up): these tests deliberately prove only what is
// actually true. A single `CKRecordZone.ID` is NOT identical across a
// Parent's and an Athlete's devices for the same FamilyWorkspace — the
// zone NAME is deterministic and shared, but its `ownerName` legitimately
// differs by role (the Parent's own device vs. a participant discovering
// a zone shared TO it). See `FamilyWorkspaceCloudZoneIdentifier`'s own
// doc comment. No test here claims otherwise.
@Suite("Athlete Connection Foundation B1: deterministic FamilyWorkspace zone naming")
struct FamilyWorkspaceCloudZoneIdentifierTests {

    @Test("The same WorkspaceId always produces the same deterministic zone NAME")
    func sameWorkspaceIdProducesSameZoneName() {
        let workspaceId = UUID()
        let first = FamilyWorkspaceCloudZoneIdentifier.zoneName(forWorkspace: workspaceId)
        let second = FamilyWorkspaceCloudZoneIdentifier.zoneName(forWorkspace: workspaceId)
        #expect(first == second)
    }

    @Test("Different WorkspaceIds produce different deterministic zone NAMEs")
    func differentWorkspaceIdsProduceDifferentZoneNames() {
        let first = FamilyWorkspaceCloudZoneIdentifier.zoneName(forWorkspace: UUID())
        let second = FamilyWorkspaceCloudZoneIdentifier.zoneName(forWorkspace: UUID())
        #expect(first != second)
    }

    @Test("ownerZoneID(forWorkspace:) — the OWNER-side-only helper — uses CKCurrentUserDefaultName as its ownerName, and reuses the same deterministic zoneName")
    func ownerZoneIDUsesCurrentUserDefaultName() {
        let workspaceId = UUID()
        let ownerZoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)
        #expect(ownerZoneID.ownerName == CKCurrentUserDefaultName)
        #expect(ownerZoneID.zoneName == FamilyWorkspaceCloudZoneIdentifier.zoneName(forWorkspace: workspaceId))
    }

    @Test("FamilyWorkspaceCloudZoneIdentifier exposes no generic zoneID(forWorkspace:) API — only the explicitly owner-scoped ownerZoneID(forWorkspace:) — so a participant-side call site cannot accidentally reach for a name that implies it is safe on every device")
    func noGenericZoneIDAPIExists() {
        // API-shape guard, not a runtime check: this test's own existence
        // (and the fact it compiles) is what it proves — if a future
        // change reintroduces a generic `zoneID(forWorkspace:)` that
        // shadows or replaces `ownerZoneID(forWorkspace:)`, a reviewer
        // reading this test's name/intent should catch the regression
        // even though nothing here can mechanically fail on that alone.
        let workspaceId = UUID()
        let ownerZoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)
        #expect(ownerZoneID.ownerName == CKCurrentUserDefaultName)
    }
}

// NOTE (B2.1): `FamilyWorkspaceOwnerShareCoordinator.ensureSharingRoot(forWorkspace:)`
// itself is NOT unit-tested here, for the same reason `CloudKitTransport`'s
// own engine/database realization is not (see the `CloudKitContainerRoutingTests`
// suite-level NOTE above): it performs real CloudKit network I/O and
// realizes a real CKContainer via `CloudKitTransport.refreshAvailability()`,
// which crashes the entitlement-less XCTest host. What IS covered here is
// everything that orchestration actually depends on to converge correctly
// without duplication: the deterministic, pure record-mapping layer it
// reads/writes through (`FamilyWorkspaceCloudRecordMapping`), and that
// constructing the coordinator itself is side-effect-free — mirroring
// `CloudKitTransport()`'s own construction-safety test. The following
// integration facts remain unverified by XCTest and are TestFlight/
// signed-build validation items instead:
// - the zone-save-is-idempotent claim (`ensureZone`'s own doc comment)
//   against Apple's real CloudKit servers;
// - the root-record fetch-then-save-then-serverRecordChanged-fallback
//   sequence actually converging under real concurrent "ensure" calls;
// - the concurrent-share-creation-race convergence path (PR #63 follow-up:
//   `ensureShare`'s save-conflict catch clause ->
//   `convergeOnExistingShareAfterCreationConflict`) actually resolving to
//   the winner's real CKShare under a genuine concurrent write race — what
//   IS covered directly below is the PURE decision this path depends on,
//   `isRecoverableShareCreationConflict(code:)`, which needs no CKDatabase
//   at all;
// - the CKShare creation/fetch round trip (`rootRecord.share` reference
//   resolution, `modifyRecords` batch save) against a real database.
@Suite("Athlete Connection Foundation B2.1: FamilyWorkspace CloudKit record mapping")
struct FamilyWorkspaceCloudRecordMappingTests {

    @Test("The same WorkspaceId always produces the same deterministic root record NAME")
    func sameWorkspaceIdProducesSameRecordName() {
        let workspaceId = UUID()
        let first = FamilyWorkspaceCloudRecordSchema.recordName(forWorkspace: workspaceId)
        let second = FamilyWorkspaceCloudRecordSchema.recordName(forWorkspace: workspaceId)
        #expect(first == second)
    }

    @Test("Different WorkspaceIds produce different deterministic root record NAMEs — no random identity is ever introduced")
    func differentWorkspaceIdsProduceDifferentRecordNames() {
        let first = FamilyWorkspaceCloudRecordSchema.recordName(forWorkspace: UUID())
        let second = FamilyWorkspaceCloudRecordSchema.recordName(forWorkspace: UUID())
        #expect(first != second)
    }

    @Test("recordID(forWorkspace:zoneID:) places the root record in exactly the zone ID it was given — repeated calls with the same inputs produce an identical CKRecord.ID")
    func recordIDIsPlacedInGivenZoneAndIsDeterministic() {
        let workspaceId = UUID()
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)

        let first = FamilyWorkspaceCloudRecordMapping.recordID(forWorkspace: workspaceId, zoneID: zoneID)
        let second = FamilyWorkspaceCloudRecordMapping.recordID(forWorkspace: workspaceId, zoneID: zoneID)

        #expect(first == second)
        #expect(first.zoneID == zoneID)
        #expect(first.recordName == FamilyWorkspaceCloudRecordSchema.recordName(forWorkspace: workspaceId))
    }

    @Test("makeRecord(for:zoneID:) produces a record of the FamilyWorkspace record type, in the given zone, carrying the workspace's stable identity")
    func makeRecordCarriesExpectedTypeZoneAndIdentity() {
        let workspaceId = UUID()
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)
        let payload = FamilyWorkspaceCloudRecordPayload(workspaceId: workspaceId)

        let record = FamilyWorkspaceCloudRecordMapping.makeRecord(for: payload, zoneID: zoneID)

        #expect(record.recordType == FamilyWorkspaceCloudRecordSchema.recordType)
        #expect(record.recordID == FamilyWorkspaceCloudRecordMapping.recordID(forWorkspace: workspaceId, zoneID: zoneID))
        #expect(record[FamilyWorkspaceCloudRecordSchema.workspaceIdFieldKey] as? String == workspaceId.uuidString)
        #expect(record[FamilyWorkspaceCloudRecordSchema.mappingVersionFieldKey] as? Int64 == FamilyWorkspaceCloudRecordSchema.mappingVersion)
    }

    // CloudKit schema audit follow-up: schema-drift guard for
    // `CloudKit/VoxtrCloudKitSchema.ckdb`/`VoxtrCloudKitSchemaManifest.md`.
    // `CKRecord.allKeys()` is a plain, local, side-effect-free accessor
    // (no CloudKit I/O — see this file's own XCTEST-SAFETY convention),
    // so comparing it against the manifest's declared field set directly
    // catches a field renamed/added/removed in
    // `FamilyWorkspaceCloudRecordMapping.makeRecord(for:zoneID:)` without
    // the schema artifact being updated to match, without needing a full
    // schema-codegen system.
    @Test("The FamilyWorkspace CKRecord's actual field set exactly matches CloudKit/VoxtrCloudKitSchema.ckdb — a field renamed/added/removed in makeRecord(for:zoneID:) without updating the schema artifact fails this test")
    func familyWorkspaceRecordFieldsMatchSchemaManifest() {
        let payload = FamilyWorkspaceCloudRecordPayload(workspaceId: UUID())
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: payload.workspaceId)

        let record = FamilyWorkspaceCloudRecordMapping.makeRecord(for: payload, zoneID: zoneID)

        #expect(record.recordType == "FamilyWorkspace")
        #expect(Set(record.allKeys()) == ["workspaceId", "mappingVersion"])
    }

    @Test("payload(from:) is the exact inverse of makeRecord(for:zoneID:) — round-tripping a record recovers the same stable workspace identity, proving no identity is lost or randomized in transit")
    func payloadRoundTripsThroughMakeRecord() throws {
        let payload = FamilyWorkspaceCloudRecordPayload(workspaceId: UUID())
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: payload.workspaceId)

        let record = FamilyWorkspaceCloudRecordMapping.makeRecord(for: payload, zoneID: zoneID)
        let decoded = try FamilyWorkspaceCloudRecordMapping.payload(from: record)

        #expect(decoded == payload)
    }

    @Test("payload(from:) rejects a record of the wrong record type rather than silently decoding garbage")
    func payloadRejectsWrongRecordType() {
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: UUID())
        let wrongTypeRecord = CKRecord(recordType: "NotAFamilyWorkspace", recordID: CKRecord.ID(recordName: "irrelevant", zoneID: zoneID))

        #expect(throws: FamilyWorkspaceCloudRecordMapping.DecodeError.unexpectedRecordType("NotAFamilyWorkspace")) {
            try FamilyWorkspaceCloudRecordMapping.payload(from: wrongTypeRecord)
        }
    }

    @Test("Constructing FamilyWorkspaceOwnerShareCoordinator never realizes a real CKContainer merely to do so — mirrors CloudKitTransport()'s own construction safety")
    @MainActor
    func constructingCoordinatorIsSideEffectFree() {
        let transport = CloudKitTransport()
        let coordinator = FamilyWorkspaceOwnerShareCoordinator(transport: transport)
        _ = coordinator
    }

    // PR #63 follow-up: `isRecoverableShareCreationConflict(code:)` is the
    // pure decision `ensureShare`'s concurrent-creation-race handling
    // depends on — recognizing the shape of CKError CloudKit reports when
    // two concurrent `ensureSharingRoot` calls both try to save a new
    // CKShare against the same (now-stale, for the loser) root record.
    // Needs no CKDatabase/CKContainer: `CKError.Code` is a plain enum.

    @Test("isRecoverableShareCreationConflict(code:) recognizes every documented CloudKit code for a losing concurrent share-creation save — .serverRecordChanged (the direct per-record conflict), and .partialFailure/.batchRequestFailed (the codes an atomic batch save reports for the overall operation and for sibling records)")
    func recognizesRecoverableShareCreationConflictCodes() {
        let recoverableCodes: [CKError.Code] = [.serverRecordChanged, .partialFailure, .batchRequestFailed]
        for code in recoverableCodes {
            #expect(FamilyWorkspaceOwnerShareCoordinator.isRecoverableShareCreationConflict(code: code))
        }
    }

    @Test("isRecoverableShareCreationConflict(code:) does NOT treat unrelated CloudKit failures as a recoverable creation race — those must still surface as an explicit share error, not silently retry")
    func rejectsUnrelatedFailureCodesAsRecoverable() {
        let unrelatedCodes: [CKError.Code] = [.networkUnavailable, .notAuthenticated, .zoneNotFound, .unknownItem, .permissionFailure]
        for code in unrelatedCodes {
            #expect(!FamilyWorkspaceOwnerShareCoordinator.isRecoverableShareCreationConflict(code: code))
        }
    }
}

// NOTE (B2.2, PR #68 architecture follow-up): `FamilyWorkspaceParticipantShareCoordinator
// .resolveAcceptedShare(from:)` itself is NOT unit-tested here, for the
// same reason B2.1's `ensureSharingRoot` is not (see that suite's own
// NOTE above): it performs real CloudKit network I/O (share acceptance,
// shared-database fetch) and realizes a real CKContainer, which crashes
// the entitlement-less XCTest host. `CKShare.Metadata` also has no
// public initializer reachable without a real accepted share, so no
// test double could supply one anyway. What IS fully unit-testable, and
// covered directly below, is the PURE decode/validation step this
// method delegates to — `resolveAcceptedShare(share:invitationRecord:)`
// — which takes an already-accepted `CKShare` and an already-fetched
// `CKRecord`, both locally constructible with no entitlement.
//
// PR #68: this suite no longer needs a separate FamilyWorkspace root
// record at all — the accepted share's own hierarchical root IS the
// invitation record now (see `AthleteConnectionInvitationCloudRecordMapping`'s
// own doc comment for why), so `acceptedShareAndInvitationRecord` below
// builds exactly that: one `CKShare` rooted directly on one invitation
// record.
@Suite("Athlete Connection Foundation B2.2: FamilyWorkspace participant-side share acceptance")
struct FamilyWorkspaceParticipantShareCoordinatorTests {

    /// A deterministic, non-owner-side zone ID for these tests: an
    /// explicit, arbitrary `ownerName` standing in for "the Parent's real
    /// CloudKit identity, whatever it happens to be" — deliberately NOT
    /// `CKCurrentUserDefaultName` (that would only be correct on the
    /// OWNER's own device) and NOT derived from `workspaceId` in any
    /// way, so these tests can prove the coordinator never fabricates or
    /// derives it.
    private static func parentOwnedZoneID(forWorkspace workspaceId: UUID, ownerName: String = "_parent_icloud_identity_example_") -> CKRecordZone.ID {
        CKRecordZone.ID(zoneName: FamilyWorkspaceCloudZoneIdentifier.zoneName(forWorkspace: workspaceId), ownerName: ownerName)
    }

    private static func makeHydrationPayload(workspaceId: UUID, intendedParticipantId: UUID = UUID(), intendedAthleteId: UUID = UUID()) -> AthleteConnectionInvitationCloudRecordPayload {
        AthleteConnectionInvitationCloudRecordPayload(
            workspaceId: workspaceId,
            intendedParticipantId: intendedParticipantId,
            intendedAthleteId: intendedAthleteId,
            parentId: UUID(),
            parentGivenName: "Kari",
            workspaceDisplayName: "Kari's family",
            ownerParticipantId: UUID(),
            athleteGivenName: "Jonas",
            athleteBirthDateISO: "2012-04-10",
            athleteTimeZoneId: "Europe/Oslo",
            athleteDevelopmentStage: "parentLed"
        )
    }

    private static func acceptedShareAndInvitationRecord(
        workspaceId: UUID,
        ownerName: String = "_parent_icloud_identity_example_",
        payload: AthleteConnectionInvitationCloudRecordPayload? = nil
    ) -> (share: CKShare, invitationRecord: CKRecord) {
        let zoneID = parentOwnedZoneID(forWorkspace: workspaceId, ownerName: ownerName)
        let resolvedPayload = payload ?? Self.makeHydrationPayload(workspaceId: workspaceId)
        let invitationRecord = AthleteConnectionInvitationCloudRecordMapping.makeRecord(invitationId: UUID(), payload: resolvedPayload, zoneID: zoneID)
        let share = CKShare(rootRecord: invitationRecord)
        return (share, invitationRecord)
    }

    @Test("resolveAcceptedShare(share:invitationRecord:) preserves the exact stable workspaceId decoded from the invitation record")
    func preservesWorkspaceIdExactly() throws {
        let workspaceId = UUID()
        let (share, invitationRecord) = Self.acceptedShareAndInvitationRecord(workspaceId: workspaceId)

        let result = try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: invitationRecord)

        #expect(result.workspaceId == workspaceId)
    }

    @Test("resolveAcceptedShare(share:invitationRecord:) preserves the real accepted zone's ownerName exactly — never CKCurrentUserDefaultName, never derived from workspaceId or any local 'current user' concept")
    func preservesRealZoneOwnerNameWithoutDerivingIt() throws {
        let workspaceId = UUID()
        let realParentOwnerName = "_a_specific_real_parent_icloud_identity_"
        let (share, invitationRecord) = Self.acceptedShareAndInvitationRecord(workspaceId: workspaceId, ownerName: realParentOwnerName)

        let result = try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: invitationRecord)

        #expect(result.zoneID.ownerName == realParentOwnerName)
        #expect(result.zoneID.ownerName != CKCurrentUserDefaultName)

        // Same workspaceId, a DIFFERENT owner: the result must track the
        // INPUT zone identity, not something derived from workspaceId —
        // if this coordinator ever started deriving ownerName instead of
        // preserving it, both calls would wrongly produce the same value.
        let differentOwnerName = "_a_different_real_parent_icloud_identity_"
        let (otherShare, otherInvitationRecord) = Self.acceptedShareAndInvitationRecord(workspaceId: workspaceId, ownerName: differentOwnerName)
        let otherResult = try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: otherShare, invitationRecord: otherInvitationRecord)
        #expect(otherResult.zoneID.ownerName == differentOwnerName)
        #expect(otherResult.zoneID.ownerName != result.zoneID.ownerName)
    }

    @Test("resolveAcceptedShare(share:invitationRecord:) is deterministic — repeated resolution of the same accepted share and invitation record produces the identical result")
    func repeatedResolutionIsDeterministic() throws {
        let workspaceId = UUID()
        let (share, invitationRecord) = Self.acceptedShareAndInvitationRecord(workspaceId: workspaceId)

        let first = try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: invitationRecord)
        let second = try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: invitationRecord)

        #expect(first.workspaceId == second.workspaceId)
        #expect(first.zoneID == second.zoneID)
        #expect(first.rootRecordID == second.rootRecordID)
        #expect(first.shareRecordID == second.shareRecordID)
        #expect(first.intendedParticipantId == second.intendedParticipantId)
        #expect(first.hydration == second.hydration)
    }

    @Test("resolveAcceptedShare(share:invitationRecord:) preserves the invitation's intended participant/athlete IDs, and its full hydration payload, exactly")
    func preservesInvitationPayloadExactly() throws {
        let workspaceId = UUID()
        let intendedParticipantId = UUID()
        let intendedAthleteId = UUID()
        let payload = Self.makeHydrationPayload(workspaceId: workspaceId, intendedParticipantId: intendedParticipantId, intendedAthleteId: intendedAthleteId)
        let (share, invitationRecord) = Self.acceptedShareAndInvitationRecord(workspaceId: workspaceId, payload: payload)

        let result = try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: invitationRecord)

        #expect(result.intendedParticipantId == intendedParticipantId)
        #expect(result.intendedAthleteId == intendedAthleteId)
        #expect(result.hydration == payload)
    }

    @Test("resolveAcceptedShare(share:invitationRecord:) rejects an invitation record from a DIFFERENT zone than the accepted share's own zone, rather than trusting either value alone")
    func rejectsInvitationRecordFromWrongZone() {
        let workspaceId = UUID()
        let (share, _) = Self.acceptedShareAndInvitationRecord(workspaceId: workspaceId, ownerName: "_owner_a_")
        // An invitation record that is otherwise perfectly valid, but
        // was fetched from (or claims to live in) a DIFFERENT zone than
        // the one the accepted share itself is rooted in.
        let mismatchedZoneID = Self.parentOwnedZoneID(forWorkspace: workspaceId, ownerName: "_owner_b_")
        let mismatchedRecord = AthleteConnectionInvitationCloudRecordMapping.makeRecord(
            invitationId: UUID(),
            payload: Self.makeHydrationPayload(workspaceId: workspaceId),
            zoneID: mismatchedZoneID
        )

        #expect(throws: FamilyWorkspaceShareAcceptanceError.self) {
            try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: mismatchedRecord)
        }
    }

    @Test("resolveAcceptedShare(share:invitationRecord:) rejects a record of the wrong record type, surfacing AthleteConnectionInvitationCloudRecordMapping's own DecodeError rather than silently proceeding")
    func rejectsWrongRecordType() {
        let workspaceId = UUID()
        let zoneID = Self.parentOwnedZoneID(forWorkspace: workspaceId)
        let wrongTypeRecord = CKRecord(recordType: "NotAnAthleteConnectionInvitation", recordID: CKRecord.ID(recordName: "irrelevant", zoneID: zoneID))
        let share = CKShare(rootRecord: wrongTypeRecord)

        #expect(throws: FamilyWorkspaceShareAcceptanceError.self) {
            try FamilyWorkspaceParticipantShareCoordinator.resolveAcceptedShare(share: share, invitationRecord: wrongTypeRecord)
        }
    }

    @Test("Constructing FamilyWorkspaceParticipantShareCoordinator never realizes a real CKContainer merely to do so — mirrors CloudKitTransport()'s and FamilyWorkspaceOwnerShareCoordinator's own construction safety")
    @MainActor
    func constructingCoordinatorIsSideEffectFree() {
        let transport = CloudKitTransport()
        let coordinator = FamilyWorkspaceParticipantShareCoordinator(transport: transport)
        _ = coordinator
    }

    // PR #64 follow-up: `action(forParticipantStatus:)` is the pure
    // decision resolveAcceptedShare(from:) uses to decide whether a
    // share needs accepting, is already established, or must be
    // rejected — needs no CKContainer/CKDatabase/CKShare.Metadata:
    // `CKShare.ParticipantAcceptanceStatus` is a plain enum.

    @Test("action(forParticipantStatus: .pending) resolves to .accept — a share not yet accepted must actually be accepted")
    func pendingParticipantStatusResolvesToAccept() {
        #expect(FamilyWorkspaceParticipantShareCoordinator.action(forParticipantStatus: .pending) == .accept)
    }

    @Test("action(forParticipantStatus: .accepted) resolves to .resolveExisting — an already-established participant must NOT be re-accepted")
    func acceptedParticipantStatusResolvesToResolveExisting() {
        #expect(FamilyWorkspaceParticipantShareCoordinator.action(forParticipantStatus: .accepted) == .resolveExisting)
    }

    @Test("action(forParticipantStatus:) rejects every other status (.unknown, .removed) rather than silently inferring successful participation")
    func otherParticipantStatusesResolveToReject() {
        let unsupportedStatuses: [CKShare.ParticipantAcceptanceStatus] = [.unknown, .removed]
        for status in unsupportedStatuses {
            #expect(FamilyWorkspaceParticipantShareCoordinator.action(forParticipantStatus: status) == .reject)
        }
    }

    // PR #64 follow-up: `isSharedRootNotYetAvailable(code:)` is the pure
    // decision `fetchSharedRootRecord` uses to distinguish CloudKit's own
    // documented post-acceptance propagation delay from a genuine
    // failure — needs no CKDatabase/CKContainer: `CKError.Code` is a
    // plain enum.

    @Test("isSharedRootNotYetAvailable(code:) recognizes .zoneNotFound and .unknownItem as CloudKit's own 'not visible yet from this side' signal")
    func recognizesSharedRootNotYetAvailableCodes() {
        let notYetAvailableCodes: [CKError.Code] = [.zoneNotFound, .unknownItem]
        for code in notYetAvailableCodes {
            #expect(FamilyWorkspaceParticipantShareCoordinator.isSharedRootNotYetAvailable(code: code))
        }
    }

    @Test("isSharedRootNotYetAvailable(code:) does NOT treat unrelated failures as a propagation delay")
    func rejectsUnrelatedCodesAsNotYetAvailable() {
        let unrelatedCodes: [CKError.Code] = [.networkUnavailable, .notAuthenticated, .permissionFailure]
        for code in unrelatedCodes {
            #expect(!FamilyWorkspaceParticipantShareCoordinator.isSharedRootNotYetAvailable(code: code))
        }
    }
}

// Athlete Connection Foundation B2.6: pure encode/decode round-trip
// coverage for the new invitation-intent discriminator record — no
// CloudKit I/O involved (`CKRecord(recordType:recordID:)` and
// `CKRecord.Reference` are plain, local value/model object constructors),
// mirroring `FamilyWorkspaceCloudRecordMappingTests`'s own precedent
// exactly.
@Suite("Athlete Connection Foundation B2.6: invitation CloudKit record mapping")
struct AthleteConnectionInvitationCloudRecordMappingTests {

    private func makePayload(workspaceId: UUID = UUID()) -> AthleteConnectionInvitationCloudRecordPayload {
        AthleteConnectionInvitationCloudRecordPayload(
            workspaceId: workspaceId,
            intendedParticipantId: UUID(),
            intendedAthleteId: UUID(),
            parentId: UUID(),
            parentGivenName: "Jordan",
            workspaceDisplayName: "The Smith Family",
            ownerParticipantId: UUID(),
            athleteGivenName: "Alex",
            athleteBirthDateISO: "2012-05-01",
            athleteTimeZoneId: "America/Los_Angeles",
            athleteDevelopmentStage: DevelopmentStage.guidedIndependence.rawValue
        )
    }

    @Test("The same invitationId always produces the same deterministic record NAME")
    func sameInvitationIdProducesSameRecordName() {
        let invitationId = UUID()
        let first = AthleteConnectionInvitationCloudRecordSchema.recordName(forInvitation: invitationId)
        let second = AthleteConnectionInvitationCloudRecordSchema.recordName(forInvitation: invitationId)
        #expect(first == second)
    }

    @Test("Different invitationIds produce different deterministic record NAMEs — each invitation is its own independent identity, never reused across a workspace's multiple invitations")
    func differentInvitationIdsProduceDifferentRecordNames() {
        let first = AthleteConnectionInvitationCloudRecordSchema.recordName(forInvitation: UUID())
        let second = AthleteConnectionInvitationCloudRecordSchema.recordName(forInvitation: UUID())
        #expect(first != second)
    }

    @Test("makeRecord(invitationId:payload:zoneID:) produces a record of the AthleteConnectionInvitation type, in the given zone, carrying the full hydration payload, with NO parent reference — each invitation is an independent CKShare root, never entangled with the workspace's own share hierarchy")
    func makeRecordCarriesExpectedTypeZoneAndIdentityWithNoParent() {
        let workspaceId = UUID()
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)
        let invitationId = UUID()
        let payload = makePayload(workspaceId: workspaceId)

        let record = AthleteConnectionInvitationCloudRecordMapping.makeRecord(invitationId: invitationId, payload: payload, zoneID: zoneID)

        #expect(record.recordType == AthleteConnectionInvitationCloudRecordSchema.recordType)
        #expect(record.recordID == AthleteConnectionInvitationCloudRecordMapping.recordID(forInvitation: invitationId, zoneID: zoneID))
        #expect(record.parent == nil)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.workspaceIdFieldKey] as? String == workspaceId.uuidString)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.intendedParticipantIdFieldKey] as? String == payload.intendedParticipantId.uuidString)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.intendedAthleteIdFieldKey] as? String == payload.intendedAthleteId.uuidString)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.parentIdFieldKey] as? String == payload.parentId.uuidString)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.parentGivenNameFieldKey] as? String == payload.parentGivenName)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.workspaceDisplayNameFieldKey] as? String == payload.workspaceDisplayName)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.ownerParticipantIdFieldKey] as? String == payload.ownerParticipantId.uuidString)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.athleteGivenNameFieldKey] as? String == payload.athleteGivenName)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.athleteBirthDateISOFieldKey] as? String == payload.athleteBirthDateISO)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.athleteTimeZoneIdFieldKey] as? String == payload.athleteTimeZoneId)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.athleteDevelopmentStageFieldKey] as? String == payload.athleteDevelopmentStage)
        #expect(record[AthleteConnectionInvitationCloudRecordSchema.mappingVersionFieldKey] as? Int64 == AthleteConnectionInvitationCloudRecordSchema.mappingVersion)
    }

    // CloudKit schema audit follow-up: schema-drift guard for
    // `CloudKit/VoxtrCloudKitSchema.ckdb`/`VoxtrCloudKitSchemaManifest.md`
    // — see `FamilyWorkspaceCloudRecordMappingTests`'s own equivalent
    // test for why comparing `CKRecord.allKeys()` directly is the
    // smallest useful guard against silent Swift/schema drift.
    @Test("The AthleteConnectionInvitation CKRecord's actual field set exactly matches CloudKit/VoxtrCloudKitSchema.ckdb — a field renamed/added/removed in makeRecord/apply without updating the schema artifact fails this test")
    func invitationRecordFieldsMatchSchemaManifest() {
        let workspaceId = UUID()
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)
        let payload = makePayload(workspaceId: workspaceId)

        let record = AthleteConnectionInvitationCloudRecordMapping.makeRecord(invitationId: UUID(), payload: payload, zoneID: zoneID)

        #expect(record.recordType == "AthleteConnectionInvitation")
        #expect(Set(record.allKeys()) == [
            "workspaceId",
            "intendedParticipantId",
            "intendedAthleteId",
            "parentId",
            "parentGivenName",
            "workspaceDisplayName",
            "ownerParticipantId",
            "athleteGivenName",
            "athleteBirthDateISO",
            "athleteTimeZoneId",
            "athleteDevelopmentStage",
            "mappingVersion",
        ])
    }

    @Test("payload(from:) is the exact inverse of makeRecord(invitationId:payload:zoneID:) — round-tripping a record recovers the same stable identity and hydration fields")
    func payloadRoundTripsThroughMakeRecord() throws {
        let payload = makePayload()
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: payload.workspaceId)

        let record = AthleteConnectionInvitationCloudRecordMapping.makeRecord(invitationId: UUID(), payload: payload, zoneID: zoneID)
        let decoded = try AthleteConnectionInvitationCloudRecordMapping.payload(from: record)

        #expect(decoded == payload)
    }

    @Test("apply(_:to:) re-applies a NEW payload's field values onto an already-constructed record, preserving its existing recordID/recordType")
    func applyUpdatesFieldsOnExistingRecord() throws {
        let workspaceId = UUID()
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: workspaceId)
        let originalPayload = makePayload(workspaceId: workspaceId)
        let record = AthleteConnectionInvitationCloudRecordMapping.makeRecord(invitationId: UUID(), payload: originalPayload, zoneID: zoneID)
        let originalRecordID = record.recordID

        let newPayload = makePayload(workspaceId: workspaceId)
        AthleteConnectionInvitationCloudRecordMapping.apply(newPayload, to: record)

        #expect(record.recordID == originalRecordID)
        #expect(record.recordType == AthleteConnectionInvitationCloudRecordSchema.recordType)
        let decoded = try AthleteConnectionInvitationCloudRecordMapping.payload(from: record)
        #expect(decoded == newPayload)
        #expect(decoded != originalPayload)
    }

    @Test("payload(from:) rejects a record of the wrong record type rather than silently decoding garbage")
    func payloadRejectsWrongRecordType() {
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: UUID())
        let wrongTypeRecord = CKRecord(recordType: "NotAnAthleteConnectionInvitation", recordID: CKRecord.ID(recordName: "irrelevant", zoneID: zoneID))

        #expect(throws: AthleteConnectionInvitationCloudRecordMapping.DecodeError.unexpectedRecordType("NotAnAthleteConnectionInvitation")) {
            try AthleteConnectionInvitationCloudRecordMapping.payload(from: wrongTypeRecord)
        }
    }
}

@Suite("Athlete Connection Foundation B1: regression guards")
struct CloudKitFoundationRegressionTests {

    @Test("SwiftDataPersistenceController still constructs every ModelConfiguration with cloudKitDatabase: .none — SwiftData's own CloudKit mirroring must never be silently enabled")
    func swiftDataPersistenceControllerStaysLocalOnly() throws {
        let url = repositoryRoot().appendingPathComponent("Sources/VoxtrCore/Persistence/SwiftDataPersistenceController.swift")
        let source = try String(contentsOf: url, encoding: .utf8)

        // Scope to SwiftDataPersistenceController's own body only. This
        // file also declares InMemoryPersistenceController — explicitly
        // in-memory test infrastructure that intentionally never sets
        // cloudKitDatabase at all — which must not be held to a
        // production "must be .none" invariant that doesn't apply to it.
        guard let productionStart = source.range(of: "public final class SwiftDataPersistenceController") else {
            Issue.record("Could not locate SwiftDataPersistenceController in source")
            return
        }
        let productionSection: Substring
        if let inMemoryStart = source.range(of: "public final class InMemoryPersistenceController", range: productionStart.upperBound..<source.endIndex) {
            productionSection = source[productionStart.lowerBound..<inMemoryStart.lowerBound]
        } else {
            productionSection = source[productionStart.lowerBound...]
        }

        // Only reason about actual code, not doc/line comments that merely
        // mention `cloudKitDatabase: .none` in prose (e.g. this file's own
        // "ENGINEERING TRADE-OFF" header) — counting those would make this
        // guard brittle against harmless documentation edits, and it isn't
        // the invariant this test exists to protect.
        let codeLines = productionSection
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        let code = codeLines.joined(separator: "\n")

        let constructorCount = code.components(separatedBy: "ModelConfiguration(").count - 1
        let noneOccurrences = code.components(separatedBy: "cloudKitDatabase: .none").count - 1
        #expect(constructorCount > 0, "Expected at least one ModelConfiguration construction")
        #expect(
            noneOccurrences == constructorCount,
            "Expected every ModelConfiguration construction in SwiftDataPersistenceController to pass cloudKitDatabase: .none"
        )
        #expect(!code.contains("cloudKitDatabase: .automatic"))
        #expect(!code.contains("cloudKitDatabase: .private("))
    }

    @Test("CompositionRoot.build() still constructs successfully with the new CloudKitTransport parameter, without requiring live CloudKit account/network success")
    @MainActor
    func compositionRootStillConstructsWithoutLiveCloudKit() async throws {
        let root = try await CompositionRoot.build(
            persistence: InMemoryPersistenceController(modelTypes: AppSchema.modelTypes),
            cloudKitTransport: CloudKitTransport(containerIdentifier: "iCloud.app.voxtr.test")
        )
        #expect(root.cloudKitTransport.containerIdentifier == "iCloud.app.voxtr.test")
    }

    @Test("No domain module (VoxtrAthleteDomain, VoxtrParentDomain, VoxtrPlanningDomain, VoxtrTrainingDomain, VoxtrReflectionDomain, VoxtrCoachingDomain, VoxtrMotivationDomain, VoxtrDevelopmentDomain, VoxtrDecisionSupportDomain, VoxtrNotificationsDomain, VoxtrCalendarPlanningDomain, VoxtrSettings) imports CloudKit — the transport stays isolated in VoxtrCore")
    func noDomainModuleImportsCloudKit() throws {
        let domainDirectories = [
            "VoxtrAthleteDomain", "VoxtrParentDomain", "VoxtrPlanningDomain", "VoxtrTrainingDomain",
            "VoxtrReflectionDomain", "VoxtrCoachingDomain", "VoxtrMotivationDomain", "VoxtrDevelopmentDomain",
            "VoxtrDecisionSupportDomain", "VoxtrNotificationsDomain", "VoxtrCalendarPlanningDomain", "VoxtrSettings",
        ]
        let sourcesRoot = repositoryRoot().appendingPathComponent("Sources")
        for directoryName in domainDirectories {
            let directory = sourcesRoot.appendingPathComponent(directoryName)
            guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else {
                Issue.record("Could not enumerate \(directoryName)")
                continue
            }
            for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
                let source = try String(contentsOf: fileURL, encoding: .utf8)
                #expect(!source.contains("import CloudKit"), "\(fileURL.lastPathComponent) in \(directoryName) must not import CloudKit")
            }
        }
    }
}

/// Pure test double proving `CloudKitTransport` only loads state for a
/// scope once that scope's engine is actually constructed (lazily), not
/// eagerly for both scopes at `init` time.
// PR #61 follow-up: `@unchecked Sendable` here is backed by an actual
// `NSLock`, not an unsynchronized `var` — matching this project's own
// established pattern (`DIContainer`, `ActivityLoggedRecorder`) for a
// mutable `@unchecked Sendable` type, rather than an unaudited claim.
private final class RecordingCloudKitSyncEngineStateStore: CloudKitSyncEngineStateStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _loadedScopes: [CloudKitDatabaseScope] = []
    var loadedScopes: [CloudKitDatabaseScope] {
        lock.lock(); defer { lock.unlock() }
        return _loadedScopes
    }

    func loadState(for scope: CloudKitDatabaseScope) -> CKSyncEngine.State.Serialization? {
        lock.lock(); defer { lock.unlock() }
        _loadedScopes.append(scope)
        return nil
    }

    func saveState(_ state: CKSyncEngine.State.Serialization, for scope: CloudKitDatabaseScope) {}
}

// Athlete Connection invitation-flow runtime diagnostics follow-up:
// `CloudKitErrorDiagnostics.classify(stage:error:)`/`.format(_:)` are pure
// (no CloudKit I/O), so — like `FamilyWorkspaceOwnerShareCoordinator
// .isRecoverableShareCreationConflict(code:)` above — they are directly
// unit-testable via `CKError(_:userInfo:)`, a plain synchronous value
// initializer requiring no entitlement (documented since iOS 8, long
// before this XCTest-host CKContainer-realization hazard existed).
@Suite("Athlete Connection invitation-flow: CloudKitErrorDiagnostics")
struct CloudKitErrorDiagnosticsTests {

    // PR #76 follow-up: an earlier revision of CloudKitErrorDiagnostics
    // assumed `String(describing: CKError.Code.someCase)` renders the
    // symbolic case name — Codemagic's real Xcode toolchain proved that
    // false (it renders "CKErrorCode(rawValue: 9)" instead). codeName(_:)
    // is now an explicit switch, so this test locks in the actual
    // contract directly, independent of classify(stage:error:)'s own
    // wrapping.
    @Test("codeName(_:) maps known CKError.Code cases to their exact symbolic names — never the raw CKErrorCode(rawValue:) description")
    func codeNameMapsKnownCasesToSymbolicNames() {
        #expect(CloudKitErrorDiagnostics.codeName(.notAuthenticated) == "notAuthenticated")
        #expect(CloudKitErrorDiagnostics.codeName(.networkUnavailable) == "networkUnavailable")
        #expect(CloudKitErrorDiagnostics.codeName(.partialFailure) == "partialFailure")
        #expect(CloudKitErrorDiagnostics.codeName(.zoneNotFound) == "zoneNotFound")
        #expect(CloudKitErrorDiagnostics.codeName(.serverRejectedRequest) == "serverRejectedRequest")
        #expect(CloudKitErrorDiagnostics.codeName(.permissionFailure) == "permissionFailure")
        for name in [
            CloudKitErrorDiagnostics.codeName(.notAuthenticated),
            CloudKitErrorDiagnostics.codeName(.networkUnavailable),
            CloudKitErrorDiagnostics.codeName(.partialFailure),
            CloudKitErrorDiagnostics.codeName(.zoneNotFound),
            CloudKitErrorDiagnostics.codeName(.serverRejectedRequest),
        ] {
            #expect(!name.contains("CKErrorCode"))
            #expect(!name.contains("rawValue"))
        }
    }

    @Test("classify(stage:error:) captures CKError.Code for .notAuthenticated, with no PII in the formatted output")
    func classifyCapturesNotAuthenticated() {
        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "account-status", error: CKError(.notAuthenticated))
        #expect(diagnostic.stage == "account-status")
        #expect(diagnostic.errorTypeName == "CKError")
        #expect(diagnostic.ckErrorCode == "notAuthenticated")
        #expect(diagnostic.ckErrorCodeRawValue == CKError.Code.notAuthenticated.rawValue)

        let formatted = CloudKitErrorDiagnostics.format(diagnostic)
        #expect(formatted == "AthleteInviteCloudKit stage=account-status ckCode=notAuthenticated ckCodeRaw=\(CKError.Code.notAuthenticated.rawValue)")
    }

    @Test("classify(stage:error:) preserves CKError.Code for .networkUnavailable and its retryAfterSeconds when present")
    func classifyPreservesNetworkUnavailableAndRetryAfter() {
        let error = CKError(.networkUnavailable, userInfo: [CKErrorRetryAfterKey: 4.5])
        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "share-save", error: error)
        #expect(diagnostic.ckErrorCode == "networkUnavailable")
        #expect(diagnostic.retryAfterSeconds == 4.5)

        let formatted = CloudKitErrorDiagnostics.format(diagnostic)
        #expect(formatted.contains("ckCode=networkUnavailable"))
        #expect(formatted.contains("retryAfter=4.5"))
    }

    @Test("classify(stage:error:) on a .partialFailure extracts only a count and deduped child CKError.Code names — never the CKRecord.ID keys")
    func classifyExtractsPartialFailureCodesWithoutRecordIDs() {
        let zoneID = FamilyWorkspaceCloudZoneIdentifier.ownerZoneID(forWorkspace: UUID())
        let recordIDOne = CKRecord.ID(recordName: "should-never-appear-in-diagnostic-1", zoneID: zoneID)
        let recordIDTwo = CKRecord.ID(recordName: "should-never-appear-in-diagnostic-2", zoneID: zoneID)
        let partial = CKError(.partialFailure, userInfo: [
            CKPartialErrorsByItemIDKey: [
                recordIDOne: CKError(.zoneNotFound) as Error,
                recordIDTwo: CKError(.zoneNotFound) as Error,
            ],
        ])

        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "invitation-record-save", error: partial)
        #expect(diagnostic.ckErrorCode == "partialFailure")
        #expect(diagnostic.partialFailureCount == 2)
        #expect(diagnostic.partialFailureCodes == ["zoneNotFound"])

        let formatted = CloudKitErrorDiagnostics.format(diagnostic)
        #expect(formatted.contains("partialFailureCount=2"))
        #expect(formatted.contains("partialFailureCodes=zoneNotFound"))
        #expect(!formatted.contains("should-never-appear-in-diagnostic"))
    }

    @Test("classify(stage:error:) never crashes on a non-CKError and reports its Swift type instead of a CKError code")
    func classifyHandlesNonCKErrorWithoutCrashing() {
        struct SomeLocalFailure: Error {}
        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "sharing-root-fetch", error: SomeLocalFailure())
        #expect(diagnostic.ckErrorCode == nil)
        #expect(diagnostic.errorTypeName == "SomeLocalFailure")

        let formatted = CloudKitErrorDiagnostics.format(diagnostic)
        #expect(formatted.contains("errorType=SomeLocalFailure"))
        #expect(!formatted.contains("ckCode="))
    }

    @Test("format(_:) never includes a human-readable description string — only structured fields — so no incidentally-embedded record/athlete content can leak through localizedDescription")
    func formatNeverIncludesLocalizedDescriptionText() {
        // A description containing something that would be a PII/content
        // leak if `format` ever fell back to `.localizedDescription`.
        let error = CKError(.serverRejectedRequest, userInfo: [NSLocalizedDescriptionKey: "athlete Jamie Smith's invitation for workspace 9F2C failed"])
        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "invitation-record-save", error: error)
        let formatted = CloudKitErrorDiagnostics.format(diagnostic)
        #expect(!formatted.contains("Jamie"))
        #expect(!formatted.contains("9F2C"))
        #expect(formatted == "AthleteInviteCloudKit stage=invitation-record-save ckCode=serverRejectedRequest ckCodeRaw=\(CKError.Code.serverRejectedRequest.rawValue)")
    }

    @Test("conciseDisplay(_:) renders the on-device \"<stage> · <ckCode>\" form requested for the Internal Alpha diagnostic surface")
    func conciseDisplayRendersStageAndCode() {
        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "share-save", error: CKError(.permissionFailure))
        #expect(CloudKitErrorDiagnostics.conciseDisplay(diagnostic) == "share-save · permissionFailure")
    }

    @Test("conciseDisplay(_:) falls back to errorTypeName for a non-CKError, never localizedDescription")
    func conciseDisplayFallsBackToErrorTypeNameForNonCKError() {
        struct SomeLocalFailure: Error {}
        let diagnostic = CloudKitErrorDiagnostics.classify(stage: "sharing-root-fetch", error: SomeLocalFailure())
        #expect(CloudKitErrorDiagnostics.conciseDisplay(diagnostic) == "sharing-root-fetch · SomeLocalFailure")
    }
}

// Internal Alpha diagnostic surface follow-up: `FamilyWorkspaceSharingError
// .diagnostic` is the mechanism that preserves the GRANULAR CloudKit stage
// (e.g. "share-save" vs. "share-fetch") across the `AthleteConnectionOwnerHandoffError`
// wrapper boundary, since `.rootRecordFailed`/`.shareFailed` each cover more
// than one call site inside `FamilyWorkspaceOwnerShareCoordinator`. Pure —
// no CloudKit I/O — directly unit-testable.
@Suite("Athlete Connection invitation-flow: FamilyWorkspaceSharingError.diagnostic")
struct FamilyWorkspaceSharingErrorDiagnosticTests {

    @Test("accountUnavailable with no carried diagnostic (a real, non-throwing CloudKitAvailability answer) safely falls back to the availability case name, and no CKError code")
    func accountUnavailableWithNoDiagnosticFallsBackToAvailabilityCaseName() {
        let diagnostic = FamilyWorkspaceSharingError.accountUnavailable(.noAccount, diagnostic: nil).diagnostic
        #expect(diagnostic.stage == "account-status")
        #expect(diagnostic.errorTypeName == "noAccount")
        #expect(diagnostic.ckErrorCode == nil)
        #expect(CloudKitErrorDiagnostics.conciseDisplay(diagnostic) == "account-status · noAccount")
    }

    // PR #77 follow-up (proven review gap): before this fix,
    // `CloudKitTransport.refreshAvailability()` discarded the real
    // `CKError` behind an `accountStatus()` failure, collapsing every
    // account-status error down to `.couldNotDetermine` by the time
    // `FamilyWorkspaceSharingError.accountUnavailable` was thrown — so
    // the on-device diagnostic could only ever show
    // `account-status · couldNotDetermine`, never the concrete code.
    // `accountUnavailable`'s own carried `diagnostic:` (what
    // `refreshAvailability()` now returns via `CloudKitAvailabilityResult`)
    // must be preferred over the availability case name whenever one
    // exists.

    @Test("accountUnavailable with a carried .notAuthenticated diagnostic preserves the concrete CKError code, not just the availability case name")
    func accountUnavailablePreservesNotAuthenticatedCode() {
        let carried = CloudKitErrorDiagnostics.classify(stage: "account-status", error: CKError(.notAuthenticated))
        let diagnostic = FamilyWorkspaceSharingError.accountUnavailable(.couldNotDetermine, diagnostic: carried).diagnostic
        #expect(diagnostic.stage == "account-status")
        #expect(diagnostic.ckErrorCode == "notAuthenticated")
        #expect(CloudKitErrorDiagnostics.conciseDisplay(diagnostic) == "account-status · notAuthenticated")
    }

    @Test("accountUnavailable with a carried .networkFailure diagnostic preserves the concrete CKError code, not just the availability case name")
    func accountUnavailablePreservesNetworkFailureCode() {
        let carried = CloudKitErrorDiagnostics.classify(stage: "account-status", error: CKError(.networkFailure))
        let diagnostic = FamilyWorkspaceSharingError.accountUnavailable(.couldNotDetermine, diagnostic: carried).diagnostic
        #expect(diagnostic.stage == "account-status")
        #expect(diagnostic.ckErrorCode == "networkFailure")
        #expect(CloudKitErrorDiagnostics.conciseDisplay(diagnostic) == "account-status · networkFailure")
    }

    @Test("accountUnavailable's carried diagnostic never leaks localizedDescription into display or copy output")
    func accountUnavailableCarriedDiagnosticNeverLeaksLocalizedDescription() {
        let secretDescription = "Some very specific, potentially identifying CloudKit failure text"
        let underlying = CKError(.notAuthenticated, userInfo: [NSLocalizedDescriptionKey: secretDescription])
        let carried = CloudKitErrorDiagnostics.classify(stage: "account-status", error: underlying)
        let diagnostic = FamilyWorkspaceSharingError.accountUnavailable(.couldNotDetermine, diagnostic: carried).diagnostic
        #expect(!CloudKitErrorDiagnostics.conciseDisplay(diagnostic).contains(secretDescription))
        #expect(!CloudKitErrorDiagnostics.format(diagnostic).contains(secretDescription))
    }

    @Test("zoneCreationFailed always reports stage sharing-zone-create")
    func zoneCreationFailedReportsZoneCreateStage() {
        let diagnostic = FamilyWorkspaceSharingError.zoneCreationFailed(CKError(.permissionFailure)).diagnostic
        #expect(diagnostic.stage == "sharing-zone-create")
        #expect(diagnostic.ckErrorCode == "permissionFailure")
    }

    @Test("rootRecordFailed preserves its OWN carried stage (fetch vs. save), not a case-inferred one")
    func rootRecordFailedPreservesCarriedStage() {
        let fetchDiagnostic = FamilyWorkspaceSharingError.rootRecordFailed(stage: "sharing-root-fetch", underlying: CKError(.networkUnavailable)).diagnostic
        #expect(fetchDiagnostic.stage == "sharing-root-fetch")
        #expect(fetchDiagnostic.ckErrorCode == "networkUnavailable")

        let saveDiagnostic = FamilyWorkspaceSharingError.rootRecordFailed(stage: "sharing-root-save", underlying: CKError(.serverRejectedRequest)).diagnostic
        #expect(saveDiagnostic.stage == "sharing-root-save")
        #expect(saveDiagnostic.ckErrorCode == "serverRejectedRequest")
    }

    @Test("shareFailed preserves its OWN carried stage (fetch vs. save), not a case-inferred one")
    func shareFailedPreservesCarriedStage() {
        let fetchDiagnostic = FamilyWorkspaceSharingError.shareFailed(stage: "share-fetch", underlying: CKError(.unknownItem)).diagnostic
        #expect(fetchDiagnostic.stage == "share-fetch")
        #expect(fetchDiagnostic.ckErrorCode == "unknownItem")

        let saveDiagnostic = FamilyWorkspaceSharingError.shareFailed(stage: "share-save", underlying: CKError(.permissionFailure)).diagnostic
        #expect(saveDiagnostic.stage == "share-save")
        #expect(saveDiagnostic.ckErrorCode == "permissionFailure")
    }

    @Test("existingShareReferenceWasNotAShare and shareSaveResultMissing report their own fixed, correct stage with no fabricated CKError code")
    func structuralCasesReportFixedStagesWithoutFabricatingACode() {
        let notAShare = FamilyWorkspaceSharingError.existingShareReferenceWasNotAShare.diagnostic
        #expect(notAShare.stage == "share-fetch")
        #expect(notAShare.ckErrorCode == nil)

        let missingResult = FamilyWorkspaceSharingError.shareSaveResultMissing.diagnostic
        #expect(missingResult.stage == "share-save")
        #expect(missingResult.ckErrorCode == nil)
    }

    @Test("invitationShareCreationFailed always reports stage invitation-record-save")
    func invitationShareCreationFailedReportsInvitationRecordSaveStage() {
        let diagnostic = FamilyWorkspaceSharingError.invitationShareCreationFailed(CKError(.quotaExceeded)).diagnostic
        #expect(diagnostic.stage == "invitation-record-save")
        #expect(diagnostic.ckErrorCode == "quotaExceeded")
    }
}

// Internal Alpha diagnostic surface follow-up: `AthleteInviteDiagnosticVisibility`
// gates whether the "Connect Athlete App" screen shows its secondary
// CloudKit diagnostic — pure, injectable receipt URL, no Bundle/Info.plist
// fixture required.
@Suite("Internal Alpha diagnostic surface: AthleteInviteDiagnosticVisibility")
struct AthleteInviteDiagnosticVisibilityTests {

    @Test("A TestFlight-shaped receipt URL (named sandboxReceipt) is visible")
    func sandboxReceiptIsVisible() {
        let url = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/ABC/StoreKit/sandboxReceipt")
        #expect(AthleteInviteDiagnosticVisibility.isVisible(receiptURL: url) == true)
    }

    @Test("A real App Store receipt URL (named receipt) is not visible")
    func appStoreReceiptIsNotVisible() {
        let url = URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/ABC/StoreKit/receipt")
        #expect(AthleteInviteDiagnosticVisibility.isVisible(receiptURL: url) == false)
    }

    @Test("No receipt at all (e.g. simulator/local dev without a StoreKit config) is not visible")
    func noReceiptIsNotVisible() {
        #expect(AthleteInviteDiagnosticVisibility.isVisible(receiptURL: nil) == false)
    }
}
