import Foundation
import XCTest
@testable import MoonlightCore

/// Scripted pairing engine: replays steps and records the bodies fed back,
/// so the exchange loop can be tested without the C core or a host.
private final class ScriptedEngine: PairingStepEngine {
    var steps: [PairingStep]
    private(set) var fedBodies: [Data?] = []

    init(steps: [PairingStep]) {
        self.steps = steps
    }

    func nextStep(prevBody: Data?) -> PairingStep {
        fedBodies.append(prevBody)
        return steps.isEmpty ? .finished(status: PairingStatus.failed) : steps.removeFirst()
    }
}

final class MoonlightPairingTests: XCTestCase {

    // MARK: - Status mapping (kk five outcomes)

    func testPairingStatusMappingCoversKKOutcomes() {
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.ok), .paired)
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.incorrectPin), .pinRejected)
        // paired=0 from the host (declined or busy) also burns the PIN.
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.serverError), .pinRejected)
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.cryptoError), .authFailed)
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.invalidResponse), .authFailed)
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.serverIdMismatch), .authFailed)
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.failed), .authFailed)
        XCTAssertEqual(PairingStatus.outcome(forStatus: PairingStatus.missingResponse), .unreachable)
        XCTAssertNil(PairingStatus.outcome(forStatus: PairingStatus.alreadyInProgress))
        XCTAssertEqual(PairingStatus.failure(forStatus: PairingStatus.alreadyInProgress),
                       .pairingInProgress)
        XCTAssertNil(PairingStatus.failure(forStatus: PairingStatus.ok))
        XCTAssertEqual(PairingStatus.failure(forStatus: PairingStatus.incorrectPin),
                       .pairingRejected)
        XCTAssertEqual(StreamingFailure.pairingInProgress.localizationKey,
                       "ios.ui.streamingFailedPairingInProgress")
    }

    // MARK: - Exchange loop

    func testExchangeSuccessCapturesPinnedServerCertificate() async {
        let certPem = "-----BEGIN CERTIFICATE-----\nAA==\n-----END CERTIFICATE-----\n"
        let engine = ScriptedEngine(steps: [
            .send(PairingHTTPRequest(path: "/pair", query: "phrase=getservercert",
                                     useHttps: false, timeoutMs: 0)),
            .send(PairingHTTPRequest(path: "/pair", query: "clientchallenge=ab",
                                     useHttps: false, timeoutMs: 5000)),
            .send(PairingHTTPRequest(path: "/pair", query: "phrase=pairchallenge",
                                     useHttps: true, unverifiedCertPem: certPem,
                                     timeoutMs: 5000)),
            .finished(status: PairingStatus.ok),
        ])
        var sentPaths: [String] = []
        let result = await PairingExchange.run(engine: engine, send: { request in
            sentPaths.append(request.path + "?" + (request.query ?? ""))
            return Data("<root/>".utf8)
        })
        XCTAssertEqual(result, .paired(serverCertPem: certPem))
        XCTAssertEqual(sentPaths.count, 3)
        // First step gets no previous body, then each response feeds back.
        XCTAssertEqual(engine.fedBodies.count, 4)
        XCTAssertNil(engine.fedBodies[0])
        XCTAssertEqual(engine.fedBodies[1], Data("<root/>".utf8))
    }

    func testExchangeTransportErrorFeedsNilSoCoreCanUnpair() async {
        let engine = ScriptedEngine(steps: [
            .send(PairingHTTPRequest(path: "/pair", query: "phrase=getservercert",
                                     useHttps: false, timeoutMs: 0)),
            .send(PairingHTTPRequest(path: "/unpair", useHttps: false, timeoutMs: 5000)),
            .finished(status: PairingStatus.missingResponse),
        ])
        var attempts = 0
        let result = await PairingExchange.run(engine: engine, send: { _ in
            attempts += 1
            if attempts == 1 { throw URLError(.cannotConnectToHost) }
            return Data("<root/>".utf8)
        })
        XCTAssertEqual(result, .outcome(.unreachable))
        // The failed request feeds nil back, which is what makes the C core
        // emit the /unpair cleanup step.
        XCTAssertNil(engine.fedBodies[1])
    }

    func testExchangeIncorrectPinAndAlreadyInProgress() async {
        let rejected = ScriptedEngine(steps: [.finished(status: PairingStatus.incorrectPin)])
        let rejectedResult = await PairingExchange.run(engine: rejected, send: { _ in Data() })
        XCTAssertEqual(rejectedResult, .outcome(.pinRejected))

        let busy = ScriptedEngine(steps: [.finished(status: PairingStatus.alreadyInProgress)])
        let busyResult = await PairingExchange.run(engine: busy, send: { _ in Data() })
        XCTAssertEqual(busyResult, .failed(.pairingInProgress))
    }

    func testExchangeCancellationStopsWithoutTerminalOutcome() async {
        let engine = ScriptedEngine(steps: [
            .send(PairingHTTPRequest(path: "/pair", query: "phrase=getservercert",
                                     useHttps: false, timeoutMs: 0)),
            .finished(status: PairingStatus.ok),
        ])
        let result = await PairingExchange.run(
            engine: engine,
            send: { _ in throw CancellationError() },
            isCancelled: { true })
        XCTAssertEqual(result, .cancelled)
    }

    func testExchangeEmptyBodyCountsAsMissingResponse() async {
        // The host answered with an empty body: refused, not unreachable.
        let engine = ScriptedEngine(steps: [
            .send(PairingHTTPRequest(path: "/serverinfo", useHttps: false, timeoutMs: 5000)),
            .finished(status: PairingStatus.missingResponse),
        ])
        let result = await PairingExchange.run(engine: engine, send: { _ in Data() })
        XCTAssertEqual(result, .outcome(.authFailed))
        XCTAssertNil(engine.fedBodies[1])
    }

    func testExchangeHTTPRefusalIsNotUnreachable() async {
        // Sunshine answered with an HTTP error: the Mac responded and
        // refused, so this must not surface as "Mac did not answer".
        let engine = ScriptedEngine(steps: [
            .send(PairingHTTPRequest(path: "/pair", query: "phrase=getservercert",
                                     useHttps: false, timeoutMs: 0)),
            .send(PairingHTTPRequest(path: "/unpair", useHttps: false, timeoutMs: 5000)),
            .finished(status: PairingStatus.missingResponse),
        ])
        var attempts = 0
        let result = await PairingExchange.run(engine: engine, send: { _ in
            attempts += 1
            if attempts == 1 { throw PairingTransportError.httpStatus(401) }
            return Data("<root/>".utf8)
        })
        XCTAssertEqual(result, .outcome(.authFailed))
    }

    func testExchangeServerErrorAfterPinAcceptedIsAuthFailed() async {
        // getservercert already returned paired=1 (the engine moved on to
        // clientchallenge), so a later paired=0 is a credential failure,
        // not a rejected PIN.
        let engine = ScriptedEngine(steps: [
            .send(PairingHTTPRequest(path: "/pair", query: "phrase=getservercert",
                                     useHttps: false, timeoutMs: 0)),
            .send(PairingHTTPRequest(path: "/pair", query: "clientchallenge=ab",
                                     useHttps: false, timeoutMs: 5000)),
            .finished(status: PairingStatus.serverError),
        ])
        let result = await PairingExchange.run(engine: engine,
                                               send: { _ in Data("<root/>".utf8) })
        XCTAssertEqual(result, .outcome(.authFailed))
    }

    // MARK: - Request construction

    func testPairingRequestURLKeepsQueryVerbatimAndWaitsForPin() {
        // The C core percent-encodes the query itself (device name, hex
        // blobs); the executor must not encode it a second time.
        let wait = PairingHTTPRequest(path: "/pair",
                                      query: "uniqueid=abc&devicename=NX2Apple-iPhone&phrase=getservercert&salt=00ff",
                                      useHttps: false, timeoutMs: 0)
        let waitRequest = wait.urlRequest(hostAddress: "192.168.1.10",
                                          httpsPort: 47984, httpPort: 47989)
        XCTAssertEqual(waitRequest?.url?.absoluteString,
                       "http://192.168.1.10:47989/pair?uniqueid=abc&devicename=NX2Apple-iPhone&phrase=getservercert&salt=00ff")
        // PIN wait outlives the core's 120-second PIN regeneration.
        XCTAssertEqual(wait.timeoutSeconds, 180)
        XCTAssertGreaterThan(wait.timeoutSeconds, PairingPINSession().timeoutSeconds)

        let challenge = PairingHTTPRequest(path: "/pair", query: "phrase=pairchallenge",
                                           useHttps: true, timeoutMs: 5000)
        let challengeRequest = challenge.urlRequest(hostAddress: "mac.local",
                                                    httpsPort: 47984, httpPort: 47989)
        XCTAssertEqual(challengeRequest?.url?.absoluteString,
                       "https://mac.local:47984/pair?phrase=pairchallenge")
        XCTAssertEqual(challenge.timeoutSeconds, 5)
    }

    // MARK: - PEM and identity helpers

    func testPEMDecoding() {
        let pem = "-----BEGIN CERTIFICATE-----\naGVsbG8=\n-----END CERTIFICATE-----\n"
        XCTAssertEqual(PairingPEM.derData(fromPem: pem), Data("hello".utf8))
        XCTAssertNil(PairingPEM.derData(fromPem: "not a pem"))
        XCTAssertNil(PairingPEM.derData(fromPem: "-----BEGIN X-----\n!!!\n-----END X-----"))
    }

    /// Regression (device, dev fc624b0): server-info succeeded, then
    /// pairing stopped at "client identity unavailable for mTLS".
    /// LiGenerateClientKeyPair emits PKCS#8, SecKeyCreateWithData wants
    /// PKCS#1; the unwrap must return the OCTET STRING payload.
    func testRSAKeyPEMUnwrapsPKCS8ToPKCS1() {
        // Synthetic PrivateKeyInfo: version 0, rsaEncryption + NULL,
        // OCTET STRING wrapping the dummy PKCS#1 bytes below.
        let pkcs8 = "-----BEGIN PRIVATE KEY-----\n"
            + "MB0CAQAwDQYJKoZIhvcNAQEBBQAECTAGAgEAAgISNA==\n"
            + "-----END PRIVATE KEY-----\n"
        let pkcs1 = Data([0x30, 0x06, 0x02, 0x01, 0x00, 0x02, 0x02, 0x12, 0x34])
        XCTAssertEqual(PairingPEM.rsaPrivateKeyData(fromPem: pkcs8), pkcs1)

        // Traditional PKCS#1 PEM passes through unchanged.
        let traditional = "-----BEGIN RSA PRIVATE KEY-----\n"
            + "MAYCAQACAhI0\n-----END RSA PRIVATE KEY-----\n"
        XCTAssertEqual(PairingPEM.rsaPrivateKeyData(fromPem: traditional), pkcs1)

        // Non-RSA (EC) PKCS#8 and garbage are refused, not fed to SecKey.
        let ec = "-----BEGIN PRIVATE KEY-----\n"
            + "MCACAQAwDQYIKoZIzj0CAQYFK4EEACIECTAGAgEAAgISNA==\n"
            + "-----END PRIVATE KEY-----\n"
        XCTAssertNil(PairingPEM.rsaPrivateKeyData(fromPem: ec))
        XCTAssertNil(PairingPEM.rsaPrivateKeyData(fromPem: "not a pem"))
    }

    func testGeneratedUniqueIdIsAlphanumericForPairingConfig() {
        // LiAllocatePairingContext rejects a uniqueId with anything but
        // alphanumerics (the old UUID-with-hyphens default would fail).
        let uniqueId = PairingClientIdentity.generateUniqueId()
        XCTAssertEqual(uniqueId.count, 16)
        XCTAssertTrue(uniqueId.allSatisfy { $0.isLetter || $0.isNumber })
    }

    func testInMemoryCredentialStoreRoundTrips() {
        let store = InMemoryPairingCredentialStore()
        XCTAssertNil(store.loadIdentity())
        let identity = PairingClientIdentity(clientCertPem: "cert", clientKeyPem: "key",
                                             uniqueId: "0123456789abcdef")
        XCTAssertTrue(store.saveIdentity(identity))
        XCTAssertEqual(store.loadIdentity(), identity)

        let record = PairedHostRecord(address: "192.168.1.10", serverId: "abc",
                                      serverCertPem: "server-cert", httpsPort: 47984)
        XCTAssertTrue(store.saveRecord(record))
        XCTAssertEqual(store.loadRecord(address: "192.168.1.10"), record)
        XCTAssertNil(store.loadRecord(address: "mac.local"))
        store.deleteRecord(address: "192.168.1.10")
        XCTAssertNil(store.loadRecord(address: "192.168.1.10"))
    }

    func testTransportUniqueIdComesFromStoredIdentity() {
        let identity = PairingClientIdentity(clientCertPem: "cert", clientKeyPem: "key",
                                             uniqueId: "0123456789abcdef")
        let store = InMemoryPairingCredentialStore(identity: identity)
        XCTAssertEqual(LimelightTransport(store: store).uniqueId, "0123456789abcdef")
        XCTAssertEqual(LimelightTransport(uniqueId: "uid1", store: store).uniqueId, "uid1")
    }
}
