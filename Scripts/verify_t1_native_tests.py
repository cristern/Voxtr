#!/usr/bin/env python3
"""Fail closed if issue #136's native suites or real Keychain identities are absent."""
import sys
import xml.etree.ElementTree as ET

# Minimum leaf counts from the unchanged @Test declarations at the reviewed base.
# Parameterized leaves may add cases; actual identities/counts are printed below.
REQUIRED = {
    "AthleteConnectionCrossImplementationFixtureTests": 4,
    "AthleteConnectionQRCodeTests": 10,
    "AthleteConnectionScanCoordinatorTests": 5,
    "AthleteDeviceAuthorizationPairingCoordinatorTests": 19,
    "AthleteDeviceAuthorizationQRPayloadTests": 16,
    "AthleteDeviceAuthorizationReauthenticationSheetPresentationTests": 6,
    "AthleteDeviceAuthorizationServiceTests": 17,
    "AthleteDeviceSigningKeyStoreTests": 14,
    "AthleteParticipantActivationServiceTests": 9,
    "AthleteShellRoutingTests": 29,
    "CurrentSessionActorTests": 4,
    "ParentSignInCoordinatorTests": 14,
    "SiwaNonceHashingTests": 4
}
KEYCHAIN = {
    "AthleteDeviceAuthorizationSessionManagerTests/keychainStoreRoundTrips()",
    "ParentAuthenticationServiceTests/keychainStoreRoundTrips()",
    "AthleteDeviceSigningKeyStoreTests/keychainStoreReturnsSameKeyAcrossCallsAndInstances()",
}

def cases(path):
    root = ET.parse(path).getroot()
    result = list(root.iter("testcase"))
    if not result or int(root.get("tests", "-1")) != len(result):
        raise ValueError("missing or inconsistent test results")
    return result

def identity(case):
    return case.get("classname", "").removeprefix("VoxtrSprint0Tests/")

def verify(main, hosted):
    actual = [identity(c) for c in hosted]
    if len(actual) != 3 or set(actual) != KEYCHAIN:
        raise ValueError("isolated Keychain identity/count mismatch")
    if any(identity(c) in KEYCHAIN for c in main):
        raise ValueError("real Keychain test ran in the unhosted invocation")
    for suite, minimum in REQUIRED.items():
        found = [c for c in main + hosted if identity(c).startswith(suite + "/")]
        if len(found) < minimum:
            raise ValueError("missing native tests in " + suite)
        if any(c.find(tag) is not None for c in found for tag in ("failure", "error", "skipped")):
            raise ValueError("failed or skipped native test in " + suite)
        print("T1 native suite: " + suite + "; executed=" + str(len(found)))
        for case in found:
            print("T1 native identity: " + identity(case))
    if any(c.find(tag) is not None for c in hosted for tag in ("failure", "error", "skipped")):
        raise ValueError("failed or skipped real Keychain test")

if __name__ == "__main__":
    try:
        if len(sys.argv) != 3:
            raise ValueError("expected main and hosted JUnit report paths")
        verify(cases(sys.argv[1]), cases(sys.argv[2]))
    except (ValueError, OSError, ET.ParseError) as exc:
        raise SystemExit("T1 native coverage gate failed: " + str(exc))
