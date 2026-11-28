import Foundation
#if os(macOS)
import Security
#endif

/// Whether the running app is signed for the CloudKit it is about to ask for.
///
/// `CKContainer` does not answer an app that is not: it ends the process, by a trap without the
/// iCloud services entitlement and by an exception nothing can catch for a default container
/// without an application identifier. So the question is put first, to the app's own signature
/// (ADR-090): the system is asked on macOS, and on iOS, which has no public call for it, the app
/// reads its own executable (`ZenExecutableEntitlements`).
///
/// A refusal needs evidence. Anything that cannot be read, or has a shape this does not know,
/// passes: an entitled app refused here would lose sync with no way round it, while passing wrongly
/// leaves only what happened before this check.
public enum ZenCloudKitAccess {
  private static let servicesKey = "com.apple.developer.icloud-services"
  private static let containersKey = "com.apple.developer.icloud-container-identifiers"
  private static let developmentContainersKey =
    "com.apple.developer." + "icloud-container-development-container-identifiers"
  /// As iOS spells it, and as macOS does.
  private static let identifierKeys = ["application-identifier", "com.apple.application-identifier"]

  /// Why no `CKContainer` may be created for `containerId` (nil: the default one), or nil.
  public static func refusal(containerId: String?) -> String? {
    #if os(macOS)
    guard let task = SecTaskCreateFromSelf(nil) else { return nil }
    return refusal(containerId: containerId) { key in
      var error: Unmanaged<CFError>?
      let value = SecTaskCopyValueForEntitlement(task, key as CFString, &error)
      let failed = error != nil
      error?.release()
      return (value, failed)
    }
    #else
    guard let url = Bundle.main.executableURL,
      let executable = try? Data(contentsOf: url, options: .mappedIfSafe)
    else { return nil }
    #if targetEnvironment(simulator)
    let simulator = true
    #else
    let simulator = false
    #endif
    return refusal(containerId: containerId, executable: executable, simulator: simulator)
    #endif
  }

  /// The same, asking `reading` for each entitlement's value and whether reading it failed.
  static func refusal(containerId: String?, reading: (String) -> (Any?, Bool)) -> String? {
    var entitlements: [String: Any] = [:]
    for key in [servicesKey, containersKey, developmentContainersKey] + identifierKeys {
      let (value, failed) = reading(key)
      if failed { return nil }
      entitlements[key] = value
    }
    return refusal(containerId: containerId, entitlements: entitlements)
  }

  /// The same, for what `executable` carries. Refused only when everything read out of it is
  /// refused: each architecture of a universal file, and on the simulator each of the two places
  /// entitlements can be.
  static func refusal(containerId: String?, executable: Data, simulator: Bool) -> String? {
    let signed = ZenExecutableEntitlements(executable, simulator: simulator)
    guard !signed.unread else { return nil }
    let reasons = signed.found.map { refusal(containerId: containerId, entitlements: $0) }
    guard !reasons.contains(nil) else { return nil }
    return reasons.first ?? nil
  }

  /// The same, for a set of signed entitlements.
  static func refusal(containerId: String?, entitlements: [String: Any]) -> String? {
    guard let value = entitlements[servicesKey] else {
      return "the app is not signed with the \(servicesKey) entitlement; "
        + "add the CloudKit capability"
    }
    guard let services = value as? [String] else {
      return "\(servicesKey) is not a list of services, which CloudKit does not accept"
    }
    guard services.contains("CloudKit") || services.contains("CloudKit-Anonymous") else {
      return "\(servicesKey) does not list CloudKit (it lists: \(list(services)))"
    }
    if let reason = containerRefusal(containerId, entitlements) { return reason }
    let named = identifierKeys.contains { isApplicationIdentifier(entitlements[$0]) }
    if containerId == nil && !named {
      return "the app is signed with no application identifier, which CloudKit's default "
        + "container is named from; pass a container id or sign with a development team"
    }
    return nil
  }

  private static func containerRefusal(
    _ containerId: String?, _ entitlements: [String: Any]
  ) -> String? {
    var containers: [String] = []
    for key in [containersKey, developmentContainersKey] {
      guard let value = entitlements[key] else { continue }
      guard let listed = value as? [String] else { return nil }
      containers += listed
    }
    guard let containerId else {
      return containers.isEmpty ? "no container is listed in \(containersKey)" : nil
    }
    let isListed = containers.contains { entry in
      entry == containerId || (entry.hasSuffix("*") && containerId.hasPrefix(entry.dropLast()))
    }
    return isListed
      ? nil
      : "the container \(containerId) is not in \(containersKey) (it lists: \(list(containers)))"
  }

  /// A ten-character prefix, a dot, and the rest.
  private static func isApplicationIdentifier(_ value: Any?) -> Bool {
    guard let identifier = value as? String, let dot = identifier.firstIndex(of: ".") else {
      return false
    }
    return identifier[..<dot].count == 10 && identifier.index(after: dot) < identifier.endIndex
  }

  private static func list(_ items: [String]) -> String {
    items.isEmpty ? "nothing" : items.joined(separator: ", ")
  }
}
