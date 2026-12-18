import Foundation
import Testing

@testable import UTMMCPCore

@Suite("The dictionary of the installed UTM", .enabled(if: SdefModel.locate() != nil, "UTM is not installed here"))
struct SdefTests {

    private static let model: SdefModel? = {
        guard let url = SdefModel.locate() else { return nil }
        return try? SdefModel.load(url)
    }()

    private func dictionary() throws -> SdefModel {
        try #require(Self.model, "the scripting dictionary of UTM could not be read")
    }

    @Test("Every class this server names has the four-character code the dictionary gives it")
    func classCodes() throws {
        let sdef = try dictionary()
        for (name, code) in UTMTerms.classes {
            #expect(sdef.classes[name]?.code == code.description, "class \(name)")
        }
    }

    @Test("Every command is in the dictionary with its event class, event id and each parameter's code")
    func commands() throws {
        let sdef = try dictionary()
        for command in UTMTerms.Commands.all {
            let code = command.eventClass.description + command.eventID.description
            if command.name == "get" {
                #expect(sdef.commands.allSatisfy { $0.name != "get" } && code == "coregetd")
                continue
            }
            let found = try #require(
                sdef.commands.first { $0.name == command.name && $0.code == code }, "no command \(command.name) \(code)")
            for (name, parameterCode) in command.parameters {
                #expect(
                    found.parameters.contains { $0.name == name && $0.code == parameterCode.description },
                    "command \(command.name) parameter \(name)")
            }
            #expect(found.hasDirectParameter, "command \(command.name) takes a direct object")
        }
    }

    @Test("Every element this server reaches through a container is an element of that container")
    func elements() throws {
        let sdef = try dictionary()
        for (owner, element) in UTMTerms.elementTerms {
            #expect(sdef.holdsElement(element, in: owner), "\(owner) has no element \(element)")
        }
    }

    private func kind(_ term: PropertyTerm, matches found: SdefProperty) -> Bool {
        guard !found.isList else { return false }
        switch term.kind {
        case .text: return found.types == ["text"]
        case .integer: return found.types == ["integer"]
        case .real: return found.types == ["real"]
        case .boolean: return found.types == ["boolean"]
        case .date: return found.types == ["date"]
        case .enumeration(let name): return found.types == [name]
        }
    }

    @Test("Every property the controller reads is on its class with the code and the type of the dictionary")
    func propertyTerms() throws {
        let sdef = try dictionary()
        for term in UTMTerms.propertyTerms {
            guard let found = sdef.property(term.name, of: term.owner) else {
                Issue.record("\(term.owner) has no property \(term.name)")
                continue
            }
            #expect(found.code == term.code.description, "\(term.owner).\(term.name): code")
            #expect(kind(term, matches: found), "\(term.owner).\(term.name): type \(found.types) list \(found.isList)")
            #expect(!found.hidden, "\(term.owner).\(term.name) is hidden")
        }
        #expect(UTMTerms.propertyTerms.count == 11)
    }

    @Test("The words for the backends and the statuses are every enumerator of the dictionary, with its code")
    func enumerations() throws {
        let sdef = try dictionary()
        let backend = try #require(sdef.enumerations["backend"])
        let status = try #require(sdef.enumerations["status"])
        #expect(Dictionary(uniqueKeysWithValues: backend.cases.map { ($0.code, $0.name) })
            == Dictionary(uniqueKeysWithValues: UTMTerms.backendNames.map { ($0.key.description, $0.value) }))
        #expect(Dictionary(uniqueKeysWithValues: status.cases.map { ($0.code, $0.name) })
            == Dictionary(uniqueKeysWithValues: UTMTerms.statusNames.map { ($0.key.description, $0.value) }))
        let method = try #require(sdef.enumerations["stop method"])
        #expect(method.cases.contains { $0.name == "request" && $0.code == UTMTerms.StopMethod.request.description })
    }

    @Test("The fields of a result are the properties of the execute result record")
    func resultFields() throws {
        let sdef = try dictionary()
        let record = try #require(sdef.classes["execute result"] ?? sdef.recordTypes["execute result"])
        let codes = Set(record.properties.map(\.code))
        for code in [
            UTMTerms.ResultFields.exited, UTMTerms.ResultFields.exitCode, UTMTerms.ResultFields.signalCode,
            UTMTerms.ResultFields.outputData, UTMTerms.ResultFields.errorData,
        ] {
            #expect(codes.contains(code.description), "\(code)")
        }
        #expect(EventUTMController.userFieldNames.count == 5)
        for (name, code) in EventUTMController.userFieldNames {
            #expect(record.properties.contains { $0.name == name && $0.code == code.description }, Comment(rawValue: name))
        }
    }

    @Test("Every class and command this server uses sits in a suite of the access group that the entitlement names, and none asks for the wildcard")
    func accessGroups() throws {
        let sdef = try dictionary()
        for (name, _) in UTMTerms.classes where name != "application" {
            let entry = try #require(sdef.classes[name], "class \(name)")
            #expect(!entry.suites.isEmpty, "class \(name)")
            for suite in entry.suites {
                #expect(sdef.suiteGroups[suite]?.contains(UTMTerms.accessGroup) == true, "class \(name) in suite \(suite)")
            }
            #expect(!entry.groups.contains("*"), "class \(name)")
        }
        let application = try #require(sdef.classes["application"])
        #expect(application.suites.contains { sdef.suiteGroups[$0]?.contains(UTMTerms.accessGroup) == true })
        for command in UTMTerms.Commands.all where command.name != "get" {
            let found = try #require(sdef.commands.first { $0.name == command.name })
            #expect(sdef.suiteGroups[found.suite]?.contains(UTMTerms.accessGroup) == true, "command \(command.name)")
            #expect(!found.groups.contains("*"), "command \(command.name) needs the wildcard group")
        }
    }

    @Test("What this server leaves out needs the wildcard group or none of the group that it holds: delete and duplicate")
    func leftOutNeedsMore() throws {
        let sdef = try dictionary()
        for name in ["delete", "duplicate"] {
            let found = try #require(sdef.commands.first { $0.name == name })
            #expect(found.groups.contains("*"), "\(name)")
        }
    }

    @Test("Every non-hidden property of the classes this server reads is exposed, or named here as left out")
    func nothingIsLeftOut() throws {
        let sdef = try dictionary()
        let exposed = Set(UTMTerms.propertyTerms.map { "\($0.owner).\($0.name)" })
        let leftOut: Set<String> = [
            "virtual machine.file", "virtual machine.configuration", "virtual machine.registry",
            "snapshot.modification date", "snapshot.based on",
        ]
        for name in ["virtual machine", "snapshot", "guest process"] {
            for property in sdef.classes[name]?.properties ?? [] where !property.hidden {
                let key = "\(name).\(property.name)"
                #expect(exposed.contains(key) || leftOut.contains(key), "\(key) is neither exposed nor left out")
            }
        }
    }
}
