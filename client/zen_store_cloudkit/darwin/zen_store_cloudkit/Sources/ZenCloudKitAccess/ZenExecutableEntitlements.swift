import Foundation

/// The entitlements an executable file carries, read from the Mach-O itself.
///
/// Two places hold them, as XML property lists. A build for a device has them in the code
/// signature, which stays readable in a file the App Store has encrypted. A build for the simulator
/// has them in the `__TEXT,__entitlements` section the linker writes, and usually none in its
/// signature. Both are published formats (`<mach-o/loader.h>`, `<mach-o/fat.h>`; the signature's
/// blobs are in the kernel's `cs_blobs.h`), and reading one's own executable uses no private call.
///
/// Every offset in the file is checked against its length: whatever does not add up sets `unread`.
struct ZenExecutableEntitlements {
  /// One set for every place that held one, in every architecture.
  private(set) var found: [[String: Any]] = []
  /// Something was not understood, so `found` may not be all there is.
  private(set) var unread = false

  private static let fatMagic = 0xcafe_babe
  private static let fatMagic64 = 0xcafe_babf
  private static let machMagic64 = 0xfeed_facf
  private static let segmentCommand = 0x19
  private static let signatureCommand = 0x1d
  private static let signatureMagic = 0xfade_0cc0
  private static let xmlEntitlementsMagic = 0xfade_7171
  private static let derEntitlementsMagic = 0xfade_7172

  /// `simulator` says which build this is: only there is the section read, and only there may a
  /// file hold no entitlements at all. A device runs no app without them, so finding none in a
  /// device build means they are somewhere this does not look.
  init(_ executable: Data, simulator: Bool) {
    guard let magic = executable.bigEndian(0) else {
      unread = true
      return
    }
    guard magic == Self.fatMagic || magic == Self.fatMagic64 else {
      read(executable, simulator: simulator)
      return
    }
    // The same magic starts a Java class file, whose next word is far larger.
    guard let count = executable.bigEndian(4), (1...32).contains(count) else {
      unread = true
      return
    }
    let wide = magic == Self.fatMagic64
    let entry = wide ? 32 : 20
    let word = wide ? 8 : 4
    for index in 0..<count {
      let start = 8 + index * entry
      guard let offset = executable.bigEndian(start + 8, word),
        let size = executable.bigEndian(start + 8 + word, word),
        let slice = executable.part(offset, size)
      else {
        unread = true
        return
      }
      read(slice, simulator: simulator)
    }
  }

  /// One architecture's Mach-O.
  private mutating func read(_ slice: Data, simulator: Bool) {
    guard slice.littleEndian(0) == Self.machMagic64, let commands = slice.littleEndian(16) else {
      unread = true
      return
    }
    let before = found.count
    var offset = 32
    for _ in 0..<commands {
      guard let command = slice.littleEndian(offset),
        let size = slice.littleEndian(offset + 4), size >= 8,
        let body = slice.part(offset, size)
      else {
        unread = true
        return
      }
      if command == Self.segmentCommand && simulator {
        readSections(body, in: slice)
      } else if command == Self.signatureCommand {
        guard let start = body.littleEndian(8), let length = body.littleEndian(12),
          let signature = slice.part(start, length)
        else {
          unread = true
          return
        }
        readSignature(signature)
      }
      offset += size
    }
    if found.count == before {
      if simulator {
        found.append([:])
      } else {
        unread = true
      }
    }
  }

  private mutating func readSections(_ segment: Data, in slice: Data) {
    guard let name = segment.name(8) else {
      unread = true
      return
    }
    guard name == "__TEXT" else { return }
    guard let count = segment.littleEndian(64) else {
      unread = true
      return
    }
    var xml: Data?
    var binary = false
    for index in 0..<count {
      let start = 72 + index * 80
      guard let section = segment.part(start, 80),
        let size = section.littleEndian(40, 8),
        let offset = section.littleEndian(48)
      else {
        unread = true
        return
      }
      switch section.name(0) {
      case "__entitlements":
        guard let content = slice.part(offset, size) else {
          unread = true
          return
        }
        xml = content
      case "__ents_der":
        binary = true
      default:
        break
      }
    }
    take(xml, orElse: binary)
  }

  private mutating func readSignature(_ signature: Data) {
    guard signature.bigEndian(0) == Self.signatureMagic, let count = signature.bigEndian(8) else {
      unread = true
      return
    }
    var xml: Data?
    var binary = false
    for index in 0..<count {
      guard let offset = signature.bigEndian(12 + index * 8 + 4),
        let magic = signature.bigEndian(offset),
        let length = signature.bigEndian(offset + 4), length >= 8,
        let blob = signature.part(offset, length)
      else {
        unread = true
        return
      }
      if magic == Self.xmlEntitlementsMagic {
        xml = blob.part(8, length - 8)
      } else if magic == Self.derEntitlementsMagic {
        binary = true
      }
    }
    take(xml, orElse: binary)
  }

  /// The XML form is read. The binary (DER) form alone is not, and says there is something here.
  private mutating func take(_ xml: Data?, orElse binary: Bool) {
    guard let xml else {
      if binary { unread = true }
      return
    }
    var format = PropertyListSerialization.PropertyListFormat.xml
    let parsed = try? PropertyListSerialization.propertyList(
      from: xml, options: [], format: &format)
    // The format matters: nothing at all parses as an empty old-style dictionary.
    guard format == .xml, let entitlements = parsed as? [String: Any] else {
      unread = true
      return
    }
    found.append(entitlements)
  }
}

private extension Data {
  /// `count` bytes from `offset` past this data's start, or nil unless it holds them all.
  func part(_ offset: Int, _ count: Int) -> Data? {
    guard offset >= 0, count >= 0, offset <= self.count, count <= self.count - offset else {
      return nil
    }
    let start = startIndex + offset
    return self[start..<(start + count)]
  }

  func bigEndian(_ offset: Int, _ bytes: Int = 4) -> Int? {
    part(offset, bytes)?.reduce(0) { $0 << 8 | Int($1) }
  }

  func littleEndian(_ offset: Int, _ bytes: Int = 4) -> Int? {
    part(offset, bytes)?.reversed().reduce(0) { $0 << 8 | Int($1) }
  }

  /// A Mach-O name: sixteen bytes, ended early by a zero.
  func name(_ offset: Int) -> String? {
    part(offset, 16).map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }
}
