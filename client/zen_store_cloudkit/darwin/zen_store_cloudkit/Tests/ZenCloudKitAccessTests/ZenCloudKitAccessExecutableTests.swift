import XCTest

@testable import ZenCloudKitAccess

private let container = "iCloud.dev.jzen.demo"

private let granting: [String: Any] = [
  "com.apple.developer.icloud-services": ["CloudKit"],
  "com.apple.developer.icloud-container-identifiers": [container],
]
private let lacking: [String: Any] = ["application-identifier": "ABCDE12345.dev.jzen.demo"]

private func xml(_ entitlements: [String: Any]) -> Data {
  try! PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
}

private func refusal(_ executable: Data, simulator: Bool = false) -> String? {
  ZenCloudKitAccess.refusal(containerId: container, executable: executable, simulator: simulator)
}

// MARK: A Mach-O, built byte by byte

private func le(_ value: Int, _ bytes: Int = 4) -> Data {
  Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
}

private func be(_ value: Int, _ bytes: Int = 4) -> Data { Data(le(value, bytes).reversed()) }

private func name(_ text: String) -> Data {
  Data(text.utf8) + Data(count: 16 - text.utf8.count)
}

private func blob(_ magic: Int, _ payload: Data) -> Data {
  be(magic) + be(payload.count + 8) + payload
}

private func signatureXML(_ entitlements: [String: Any]) -> Data {
  blob(0xfade_7171, xml(entitlements))
}
private let signatureDER = blob(0xfade_7172, Data([0x70, 0x03, 0x02, 0x01, 0x01]))
private let codeDirectory = blob(0xfade_0c02, Data(count: 24))

private func superBlob(_ blobs: [Data]) -> Data {
  var index = Data()
  var offset = 12 + blobs.count * 8
  for (slot, item) in blobs.enumerated() {
    index += be(slot) + be(offset)
    offset += item.count
  }
  return be(0xfade_0cc0) + be(offset) + be(blobs.count) + index + blobs.reduce(Data(), +)
}

/// A 64-bit Mach-O with the given `__TEXT` sections and, unless nil, a code signature of the given
/// blobs. Nothing follows the last thing it declares.
private func machO(sections: [(String, Data)] = [], signature: [Data]? = [codeDirectory]) -> Data {
  let segmentSize = 72 + sections.count * 80
  let commandsSize = segmentSize + (signature == nil ? 0 : 16)
  var offset = 32 + commandsSize
  var headers = Data()
  var contents = Data()
  for (section, content) in sections {
    headers += name(section) + name("__TEXT") + le(0, 8) + le(content.count, 8) + le(offset)
    headers += Data(count: 28)
    contents += content
    offset += content.count
  }
  var commands = le(0x19) + le(segmentSize) + name("__TEXT") + Data(count: 32) + le(0) + le(0)
  commands += le(sections.count) + le(0) + headers
  var signed = Data()
  if let signature {
    signed = superBlob(signature)
    commands += le(0x1d) + le(16) + le(offset) + le(signed.count)
  }
  var header = le(0xfeed_facf) + le(0x0100_000c) + le(0) + le(2)
  header += le(signature == nil ? 1 : 2) + le(commands.count) + le(0) + le(0)
  return header + commands + contents + signed
}

private func fat(_ slices: [Data], wide: Bool = false) -> Data {
  var offset = 8 + slices.count * (wide ? 32 : 20)
  var table = be(wide ? 0xcafe_babf : 0xcafe_babe) + be(slices.count)
  for slice in slices {
    table += be(0x0100_000c) + be(0)
    table += wide ? be(offset, 8) + be(slice.count, 8) : be(offset) + be(slice.count)
    table += Data(count: wide ? 8 : 4)
    offset += slice.count
  }
  return table + slices.reduce(Data(), +)
}

/// What a build for a device carries: the entitlements in the code signature.
final class ZenCloudKitAccessDeviceTests: XCTestCase {
  func testAGrantingSignaturePasses() {
    XCTAssertNil(refusal(machO(signature: [codeDirectory, signatureXML(granting), signatureDER])))
  }

  func testALackingSignatureIsRefused() {
    let executable = machO(signature: [codeDirectory, signatureXML(lacking), signatureDER])
    XCTAssertEqual(refusal(executable)?.contains("com.apple.developer.icloud-services"), true)
    XCTAssertNotNil(refusal(machO(signature: [signatureXML([:])])))
  }

  func testNothingToReadIsNotRefused() {
    // A device runs nothing unsigned and nothing without entitlements, so finding none means this
    // check does not understand the file, not that the app lacks them.
    XCTAssertNil(refusal(machO(signature: nil)))
    XCTAssertNil(refusal(machO(signature: [codeDirectory])))
    // Entitlements only in the binary (DER) form.
    XCTAssertNil(refusal(machO(signature: [codeDirectory, signatureDER])))
    // The simulator's section means nothing on a device, where that part of the file is encrypted.
    XCTAssertNil(refusal(machO(sections: [("__entitlements", xml(lacking))])))
  }

  func testAnUnreadableEntitlementBlobIsNotRefused() {
    for payload in [
      Data(), Data("not a property list <".utf8), xml(["a": "b"]).dropLast(20),
      // These parse, as old-style property lists, into a dictionary with nothing in it.
      Data(" \n".utf8), Data("{}".utf8),
    ] {
      XCTAssertNil(refusal(machO(signature: [blob(0xfade_7171, Data(payload))])))
    }
    let list = try! PropertyListSerialization.data(
      fromPropertyList: ["a"], format: .xml, options: 0)
    XCTAssertNil(refusal(machO(signature: [blob(0xfade_7171, list)])))
  }

  func testEverySliceHasToBeLackingToRefuse() {
    let good = machO(signature: [signatureXML(granting)])
    let bad = machO(signature: [signatureXML(lacking)])
    for wide in [false, true] {
      XCTAssertNotNil(refusal(fat([bad, bad], wide: wide)))
      XCTAssertNil(refusal(fat([bad, good], wide: wide)))
      XCTAssertNil(refusal(fat([good, bad], wide: wide)))
      XCTAssertNil(refusal(fat([bad, Data("junk".utf8)], wide: wide)))
    }
  }

  func testWhatIsNotAMachOIsNotRefused() {
    for data in [
      Data(), Data([1, 2, 3]), Data("#!/bin/sh\n".utf8), Data(count: 4096),
      be(0xcafe_babe) + be(0x34) + Data(count: 2000),  // a Java class file
      be(0xcafe_babe) + be(0),
      le(0xfeed_face) + Data(count: 64),  // 32-bit
    ] {
      XCTAssertNil(refusal(data))
      XCTAssertNil(refusal(data, simulator: true))
    }
  }

  func testATruncatedExecutableIsNeverRefused() {
    let slice = machO(
      sections: [("__entitlements", xml(lacking))], signature: [signatureXML(lacking)])
    for executable in [slice, fat([slice, slice])] {
      XCTAssertNotNil(refusal(executable))
      XCTAssertNotNil(refusal(executable, simulator: true))
      for length in 0..<executable.count {
        let cut = executable.prefix(length)
        XCTAssertNil(refusal(Data(cut)), "\(length)")
        XCTAssertNil(refusal(Data(cut), simulator: true), "\(length)")
      }
    }
  }

  func testAnyDamagedByteIsSurvived() {
    // A check that crashes is no better than the crash it is there to prevent.
    let slice = machO(
      sections: [("__entitlements", xml(granting))], signature: [signatureXML(granting)])
    let executable = fat([slice], wide: true)
    for index in 0..<executable.count {
      for byte: UInt8 in [0x00, 0x7f, 0x80, 0xff] {
        var damaged = executable
        damaged[index] = byte
        _ = refusal(damaged)
        _ = refusal(damaged, simulator: true)
      }
    }
  }

  func testADataSliceIsReadFromItsOwnStart() {
    let executable = machO(signature: [signatureXML(lacking)])
    XCTAssertNotNil(refusal((Data(count: 7) + executable).dropFirst(7)))
  }
}

/// What a simulator build carries: the entitlements in a `__TEXT` section the linker wrote.
final class ZenCloudKitAccessSimulatorTests: XCTestCase {
  func testTheSectionDecides() {
    XCTAssertNil(refusal(machO(sections: [("__entitlements", xml(granting))]), simulator: true))
    XCTAssertNotNil(refusal(machO(sections: [("__entitlements", xml(lacking))]), simulator: true))
    XCTAssertNotNil(
      refusal(machO(sections: [("__entitlements", xml(lacking))], signature: nil), simulator: true))
  }

  func testNoEntitlementsAtAllAreRefused() {
    XCTAssertNotNil(refusal(machO(sections: [("__text", Data([0, 1]))]), simulator: true))
    XCTAssertNotNil(refusal(machO(signature: nil), simulator: true))
  }

  func testEitherPlaceCanGrant() {
    let section = machO(
      sections: [("__entitlements", xml(lacking))], signature: [signatureXML(granting)])
    XCTAssertNil(refusal(section, simulator: true))
    let signature = machO(
      sections: [("__entitlements", xml(granting))], signature: [signatureXML(lacking)])
    XCTAssertNil(refusal(signature, simulator: true))
  }

  func testASegmentTooShortToNameIsNotRefused() {
    // A header and one segment command that ends before its name: whether it is `__TEXT`, and so
    // whether the entitlements are in it, cannot be told.
    var executable = le(0xfeed_facf) + le(0x0100_000c) + le(0) + le(2)
    executable += le(1) + le(16) + le(0) + le(0)
    executable += le(0x19) + le(16) + Data(count: 8)
    XCTAssertNil(refusal(executable, simulator: true))
  }

  func testOnlyTheBinaryFormIsNotRefused() {
    XCTAssertNil(refusal(machO(sections: [("__ents_der", Data([0x70, 0]))]), simulator: true))
    XCTAssertNil(refusal(machO(signature: [signatureDER]), simulator: true))
    let junk = machO(sections: [("__entitlements", Data("junk <".utf8))])
    XCTAssertNil(refusal(junk, simulator: true))
  }
}

#if os(macOS)
/// The same, against what Apple's own tools write.
final class ZenCloudKitAccessToolTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("zen-access-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: directory)
  }

  private func run(_ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
  }

  private func plist(_ entitlements: [String: Any]) throws -> String {
    let file = directory.appendingPathComponent("\(UUID().uuidString).plist")
    try xml(entitlements).write(to: file)
    return file.path
  }

  /// A universal executable of the system's, signed again with [entitlements].
  private func signed(_ entitlements: [String: Any]?) throws -> Data {
    let copy = directory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: copy)
    let granted = try entitlements.map { ["--entitlements", try plist($0)] } ?? []
    try run(["codesign", "--force", "--sign", "-"] + granted + [copy.path])
    return try Data(contentsOf: copy)
  }

  func testWhatCodesignWritesIsRead() throws {
    XCTAssertNil(refusal(try signed(granting)))
    XCTAssertEqual(
      refusal(try signed(lacking))?.contains("com.apple.developer.icloud-services"), true)
    var other = granting
    other["com.apple.developer.icloud-container-identifiers"] = ["iCloud.dev.jzen.other"]
    XCTAssertEqual(refusal(try signed(other))?.contains("iCloud.dev.jzen.other"), true)
    // Signed with none: a device would not run it, so it is left alone there.
    XCTAssertNil(refusal(try signed(nil)))
    XCTAssertNotNil(refusal(try signed(nil), simulator: true))
  }

  func testWhatTheLinkerWritesIsRead() throws {
    let source = directory.appendingPathComponent("main.c")
    try Data("int main(void) { return 0; }\n".utf8).write(to: source)
    for (entitlements, allowed) in [(granting, true), (lacking, false)] {
      let output = directory.appendingPathComponent(UUID().uuidString)
      try run([
        "clang", "-arch", "arm64", "-arch", "x86_64",
        "-Wl,-sectcreate,__TEXT,__entitlements,\(try plist(entitlements))",
        source.path, "-o", output.path,
      ])
      let reason = refusal(try Data(contentsOf: output), simulator: true)
      XCTAssertEqual(reason == nil, allowed, reason ?? "passed")
    }
  }
}
#endif
