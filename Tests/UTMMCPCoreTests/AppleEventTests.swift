import CoreServices
import Foundation
import Testing

@testable import UTMMCPCore

@Suite("Apple events")
struct AppleEventTests {

    private let machine = Specifier.application.identified(UTMTerms.machine, .text("ID-1"))

    @Test("A four-character code reads back as the text it was made from")
    func codes() {
        #expect(Code("UTMv").description == "UTMv")
        #expect(Code("ID  ").raw == 0x4944_2020)
    }

    @Test("A specifier is encoded as an object specifier and decoded to the same specifier")
    func specifierRoundTrip() {
        let name = machine.identified(UTMTerms.snapshot, .text("SN-1")).property(UTMTerms.snapshotName.code)
        let descriptor = Descriptors.descriptor(for: name)
        #expect(descriptor.descriptorType == DescType(typeObjectSpecifier))
        #expect(Descriptors.value(of: descriptor) == .specifier(name))
    }

    @Test("Every element, one by number and one by integer id survive the round trip")
    func forms() {
        let all = Specifier.application.every(UTMTerms.machine).property(UTMTerms.machineName.code)
        let indexed = Specifier.element(UTMTerms.snapshot, .index(2), machine)
        let process = machine.identified(UTMTerms.guestProcess, .integer(4242))
        for specifier in [all, indexed, process] {
            #expect(Descriptors.value(of: Descriptors.descriptor(for: specifier)) == .specifier(specifier))
        }
    }

    @Test("A virtual machine is addressed by its id form, whose data is the id as text")
    func idForm() throws {
        let descriptor = Descriptors.descriptor(for: machine)
        #expect(descriptor.forKeyword(AEKeyword(keyAEKeyForm))?.enumCodeValue == Code("ID  ").raw)
        #expect(descriptor.forKeyword(AEKeyword(keyAEKeyData))?.stringValue == "ID-1")
        #expect(descriptor.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue == UTMTerms.machine.raw)
    }

    @Test("A specifier of a form this server never builds is kept as data, with its type, and never read as a missing value")
    func unknownForm() throws {
        let odd = NSAppleEventDescriptor.record()
        odd.setDescriptor(NSAppleEventDescriptor(typeCode: UTMTerms.machine.raw), forKeyword: AEKeyword(keyAEDesiredClass))
        odd.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
        odd.setDescriptor(NSAppleEventDescriptor(enumCode: Code("rele").raw), forKeyword: AEKeyword(keyAEKeyForm))
        odd.setDescriptor(NSAppleEventDescriptor(int32: 1), forKeyword: AEKeyword(keyAEKeyData))
        let specifier = try #require(odd.coerce(toDescriptorType: DescType(typeObjectSpecifier)))
        guard case .data(let code, _) = Descriptors.value(of: specifier) else {
            Issue.record("an unknown form was read as something else")
            return
        }
        #expect(code == Code(raw: UInt32(typeObjectSpecifier)))
    }

    @Test("Values round-trip through descriptors, a boolean stays a boolean and an enumeration stays an enumeration", arguments: [
        EventValue.boolean(true), .boolean(false), .integer(42), .integer(-7), .integer(5_000_000_000), .real(1.5),
        .text("Äh ü «ñ»"), .type("UTMv"), .enumerated("ReQu"), .list([.integer(1), .text("x")]),
        .record([RecordField("ExTd", .boolean(true))]), .data("TIFF", Data([0x49, 0x49, 0x2A, 0x00])),
    ])
    func values(_ value: EventValue) {
        #expect(Descriptors.value(of: Descriptors.descriptor(for: value)) == value)
    }

    @Test("A boolean is a boolean descriptor, and the true and false types read as booleans")
    func booleanDescriptor() {
        #expect(Descriptors.descriptor(for: .boolean(true)).descriptorType == DescType(typeBoolean))
        for (type, expected) in [(typeTrue, true), (typeFalse, false)] {
            let descriptor = NSAppleEventDescriptor(descriptorType: DescType(type), data: nil)
            #expect(descriptor.map(Descriptors.value(of:)) == .boolean(expected))
        }
    }

    @Test("A missing value is encoded as the missing-value type, decoded back, and kept in place inside a list")
    func missing() {
        #expect(Descriptors.value(of: Descriptors.descriptor(for: .missing)) == .missing)
        let list = EventValue.list([.text("a"), .missing, .date(Date(timeIntervalSince1970: 1_800_000_000)), .missing])
        #expect(Descriptors.value(of: Descriptors.descriptor(for: list)) == list)
    }

    @Test("A date carries the moment it was made from")
    func dateDescriptor() {
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let descriptor = Descriptors.descriptor(for: .date(moment))
        #expect(descriptor.descriptorType == DescType(typeLongDateTime))
        #expect(Descriptors.value(of: descriptor) == .date(moment))
    }

    @Test("A complete event holds its class, id, target, direct object and parameters, and no subject attribute")
    func event() {
        let event = UTMTerms.Commands.execute.event(
            direct: .specifier(machine),
            [
                ("at", .text("/usr/sbin/runuser")), ("with arguments", .list([.text("-u"), .text("agent")])),
                ("output capturing", .boolean(true)),
            ])
        let descriptor = Descriptors.event(for: event, target: NSAppleEventDescriptor(bundleIdentifier: "com.example.absent"))
        #expect(descriptor.eventClass == Code("UTMg").raw)
        #expect(descriptor.eventID == Code("ExEc").raw)
        #expect(descriptor.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.descriptorType == DescType(typeObjectSpecifier))
        #expect(descriptor.paramDescriptor(forKeyword: Code("ExPt").raw)?.stringValue == "/usr/sbin/runuser")
        #expect(descriptor.paramDescriptor(forKeyword: Code("ExAg").raw)?.numberOfItems == 2)
        #expect(descriptor.paramDescriptor(forKeyword: Code("ExOc").raw)?.booleanValue == true)
        #expect(descriptor.attributeDescriptor(forKeyword: Code("subj").raw) == nil)
    }

    @Test("Text arrives in every form: Unicode, UTF-8, plain, and UTF-16 with a byte order mark")
    func textTypes() throws {
        let words = "Äh ü «ñ»"
        let utf16 = Data(words.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        for (type, data, expected) in [("utxt", utf16, words), ("utf8", Data(words.utf8), words), ("TEXT", Data("plain".utf8), "plain")] {
            let descriptor = try #require(NSAppleEventDescriptor(descriptorType: Code(type).raw, data: data))
            #expect(Descriptors.value(of: descriptor) == .text(expected), "\(type)")
        }
        var bytes: [UInt8] = [0xFF, 0xFE]
        for unit in words.utf16 { bytes += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
        let marked = try #require(NSAppleEventDescriptor(descriptorType: Code("ut16").raw, data: Data(bytes)))
        #expect(Descriptors.value(of: marked) == .text(words))
    }

    @Test("A 64-bit integer keeps all its bits")
    func wideIntegers() {
        var signed: Int64 = 480_000_000_000
        let descriptor = NSAppleEventDescriptor(descriptorType: DescType(typeSInt64), bytes: &signed, length: 8)
        #expect(descriptor.map(Descriptors.value(of:)) == .integer(480_000_000_000))
    }

    @Test("A real that is a whole number reads as an integer where one is wanted, and a fraction does not")
    func realsAsIntegers() {
        #expect(EventValue.real(4242).integerValue == 4242)
        #expect(EventValue.real(4242.5).integerValue == nil)
    }

    @Test("A type nobody decodes keeps its code and its length, so that the caller can refuse it by name")
    func unknownType() throws {
        let descriptor = try #require(NSAppleEventDescriptor(descriptorType: Code("abcd").raw, data: Data(count: 7)))
        let value = Descriptors.value(of: descriptor)
        #expect(value == .data("abcd", Data(count: 7)))
        #expect(value.typeName == "7 bytes of type 'abcd'")
    }
}
