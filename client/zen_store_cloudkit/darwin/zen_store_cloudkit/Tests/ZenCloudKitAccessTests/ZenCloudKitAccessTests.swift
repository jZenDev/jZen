import XCTest

@testable import ZenCloudKitAccess

private let container = "iCloud.dev.jzen.demo"

private func entitlements(
  services: Any? = ["CloudKit"],
  containers: Any? = [container],
  extra: [String: Any] = [:]
) -> [String: Any] {
  var all: [String: Any] = ["application-identifier": "ABCDE12345.dev.jzen.demo"]
  all["com.apple.developer.icloud-services"] = services
  all["com.apple.developer.icloud-container-identifiers"] = containers
  return all.merging(extra) { _, new in new }
}

private func refusal(_ entitlements: [String: Any], _ containerId: String? = container) -> String? {
  ZenCloudKitAccess.refusal(containerId: containerId, entitlements: entitlements)
}

/// What a dictionary of signed entitlements allows. Each refusal is a case where CloudKit ends the
/// process or can never reach the container; everything else must pass.
final class ZenCloudKitAccessRuleTests: XCTestCase {
  func testAnEntitledContainerPasses() {
    XCTAssertNil(refusal(entitlements()))
  }

  func testTheDefaultContainerPasses() {
    XCTAssertNil(refusal(entitlements(), nil))
  }

  func testADistributionSignaturePasses() {
    // The shape of a store-signed app: more services, more containers, the production
    // environment, the macOS spelling of the application identifier.
    let signed = entitlements(
      services: ["CloudKit", "CloudDocuments"],
      containers: ["ABCDE12345.dev.jzen.legacy", container],
      extra: [
        "com.apple.developer.icloud-container-environment": "Production",
        "com.apple.application-identifier": "ABCDE12345.dev.jzen.demo",
      ])
    XCTAssertNil(refusal(signed))
    XCTAssertNil(refusal(signed, "ABCDE12345.dev.jzen.legacy"))
    XCTAssertNil(refusal(signed, nil))
  }

  func testAnonymousCloudKitCountsAsTheService() {
    XCTAssertNil(refusal(entitlements(services: ["CloudKit-Anonymous"])))
  }

  func testNoICloudEntitlementIsRefused() {
    let none: [String: Any] = ["application-identifier": "ABCDE12345.dev.jzen.demo"]
    XCTAssertEqual(
      refusal(none),
      "the app is not signed with the com.apple.developer.icloud-services entitlement; "
        + "add the CloudKit capability")
    XCTAssertNotNil(refusal([:], nil))
  }

  func testAMissingCloudKitServiceIsRefused() {
    XCTAssertEqual(
      refusal(entitlements(services: nil))?.contains("com.apple.developer.icloud-services"), true)
    XCTAssertEqual(
      refusal(entitlements(services: ["CloudDocuments"])),
      "com.apple.developer.icloud-services does not list CloudKit (it lists: CloudDocuments)")
    XCTAssertNotNil(refusal(entitlements(services: [String]())))
  }

  func testServicesThatAreNotAListAreRefused() {
    // CloudKit raises "malformed entitlements" on a string, "*" included.
    XCTAssertNotNil(refusal(entitlements(services: "*")))
    XCTAssertNotNil(refusal(entitlements(services: "CloudKit")))
  }

  func testAContainerThatIsNotListedIsRefused() {
    XCTAssertEqual(
      refusal(entitlements(), "iCloud.dev.jzen.other"),
      "the container iCloud.dev.jzen.other is not in "
        + "com.apple.developer.icloud-container-identifiers (it lists: iCloud.dev.jzen.demo)")
    XCTAssertNotNil(refusal(entitlements(), ""))
  }

  func testNoContainerAtAllIsRefused() {
    for containers: Any? in [nil, [String]()] {
      XCTAssertNotNil(refusal(entitlements(containers: containers)))
      XCTAssertNotNil(refusal(entitlements(containers: containers), nil))
    }
  }

  func testTheDevelopmentContainerListCountsToo() {
    let development = "com.apple.developer.icloud-container-development-container-identifiers"
    let signed = entitlements(containers: nil, extra: [development: [container]])
    XCTAssertNil(refusal(signed))
  }

  func testAWildcardContainerPasses() {
    XCTAssertNil(refusal(entitlements(containers: ["*"])))
    XCTAssertNil(refusal(entitlements(containers: ["iCloud.dev.jzen.*"])))
    XCTAssertNotNil(refusal(entitlements(containers: ["iCloud.dev.other.*"])))
  }

  func testContainersInAnUnknownShapeAreNotRefused() {
    // Not a shape this check knows, so not evidence that anything is missing.
    XCTAssertNil(refusal(entitlements(containers: "*")))
    XCTAssertNil(refusal(entitlements(containers: ["id": container])))
  }

  func testTheDefaultContainerNeedsAnApplicationIdentifier() {
    // CKContainer.default() raises without an identifier that carries the 10-character prefix.
    for identifier: Any? in [nil, "dev.jzen.demo", "ABCDE12345.", 7] {
      var signed = entitlements()
      signed["application-identifier"] = identifier
      XCTAssertNotNil(refusal(signed, nil), "\(String(describing: identifier))")
      // A named container does not need it.
      XCTAssertNil(refusal(signed))
    }
    var mac = entitlements()
    mac["application-identifier"] = nil
    mac["com.apple.application-identifier"] = "ABCDE12345.dev.jzen.demo"
    XCTAssertNil(refusal(mac, nil))
  }
}

#if os(macOS)
/// The running process, which on macOS the system is asked about.
final class ZenCloudKitAccessTaskTests: XCTestCase {
  func testTheTestProcessIsRefused() {
    // The XCTest runner has no iCloud entitlement.
    XCTAssertNotNil(ZenCloudKitAccess.refusal(containerId: container))
    XCTAssertNotNil(ZenCloudKitAccess.refusal(containerId: nil))
  }

  func testWhatTheTaskGrantsIsJudged() {
    let granted = entitlements()
    XCTAssertNil(ZenCloudKitAccess.refusal(containerId: container) { (granted[$0], false) })
    XCTAssertNotNil(ZenCloudKitAccess.refusal(containerId: "iCloud.x") { (granted[$0], false) })
  }

  func testAFailedReadRefusesNothing() {
    XCTAssertNil(ZenCloudKitAccess.refusal(containerId: container) { _ in (nil, true) })
    // One key that cannot be read is enough: the picture is incomplete.
    let granted = entitlements()
    XCTAssertNil(
      ZenCloudKitAccess.refusal(containerId: "iCloud.x") {
        $0 == "com.apple.developer.icloud-services" ? (nil, true) : (granted[$0], false)
      })
  }
}
#endif
