import Foundation

struct SdefProperty {
    let name: String
    let code: String
    let readOnly: Bool
    let hidden: Bool
    let types: [String]
    let isList: Bool
}

struct SdefParameter {
    let name: String
    let code: String
}

struct SdefCommand {
    let name: String
    let code: String
    let parameters: [SdefParameter]
    let hasDirectParameter: Bool
    let suite: String
    let groups: [String]
}

struct SdefEnumerator {
    let name: String
    let code: String
    let hidden: Bool
}

struct SdefClass {
    var name: String
    var code: String?
    var inherits: String?
    var hidden = false
    var suites: [String] = []
    var groups: [String] = []
    var synonyms: [String] = []
    var properties: [SdefProperty] = []
    var elements: [String] = []
}

struct SdefModel {
    var classes: [String: SdefClass] = [:]
    var commands: [SdefCommand] = []
    var suiteGroups: [String: [String]] = [:]
    var recordTypes: [String: SdefClass] = [:]
    var enumerations: [String: (code: String, cases: [SdefEnumerator])] = [:]

    static let location = "/Applications/UTM.app/Contents/Resources/UTM.sdef"

    static func locate() -> URL? {
        FileManager.default.fileExists(atPath: location) ? URL(fileURLWithPath: location) : nil
    }

    static func load(_ url: URL) throws -> SdefModel {
        var model = SdefModel()
        for element in try parse(url).children?.compactMap({ $0 as? XMLElement }) ?? [] {
            switch element.name {
            case "suite":
                model.add(element)
            case "xi:include":
                guard let reference = element.attribute(forName: "href")?.stringValue, let target = URL(string: reference)
                else { continue }
                for included in try parse(target).elements(forName: "suite") { model.add(included) }
            default:
                continue
            }
        }
        return model
    }

    private static func parse(_ url: URL) throws -> XMLElement {
        let document = try XMLDocument(contentsOf: url, options: [.nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement() else { throw CocoaError(.fileReadCorruptFile) }
        return root
    }

    private static func groups(of element: XMLElement) -> [String] {
        element.elements(forName: "access-group").compactMap { $0.attribute(forName: "identifier")?.stringValue }
    }

    private mutating func add(_ suite: XMLElement) {
        let suiteName = suite.attribute(forName: "name")?.stringValue ?? ""
        suiteGroups[suiteName] = Self.groups(of: suite)
        for element in suite.children?.compactMap({ $0 as? XMLElement }) ?? [] {
            switch element.name {
            case "class", "class-extension":
                addClass(element, suite: suiteName)
            case "record-type":
                let name = element.attribute(forName: "name")?.stringValue ?? ""
                var record = SdefClass(name: name)
                record.code = element.attribute(forName: "code")?.stringValue
                record.properties = element.elements(forName: "property").map { property in
                    SdefProperty(
                        name: property.attribute(forName: "name")?.stringValue ?? "",
                        code: property.attribute(forName: "code")?.stringValue ?? "",
                        readOnly: property.attribute(forName: "access")?.stringValue == "r",
                        hidden: property.attribute(forName: "hidden")?.stringValue == "yes",
                        types: [property.attribute(forName: "type")?.stringValue ?? ""], isList: false)
                }
                recordTypes[name] = record
            case "command":
                commands.append(
                    SdefCommand(
                        name: element.attribute(forName: "name")?.stringValue ?? "",
                        code: element.attribute(forName: "code")?.stringValue ?? "",
                        parameters: element.elements(forName: "parameter").map {
                            SdefParameter(
                                name: $0.attribute(forName: "name")?.stringValue ?? "",
                                code: $0.attribute(forName: "code")?.stringValue ?? "")
                        },
                        hasDirectParameter: !element.elements(forName: "direct-parameter").isEmpty,
                        suite: suiteName, groups: Self.groups(of: element)))
            case "enumeration":
                let name = element.attribute(forName: "name")?.stringValue ?? ""
                let cases = element.elements(forName: "enumerator").map { enumerator in
                    SdefEnumerator(
                        name: enumerator.attribute(forName: "name")?.stringValue ?? "",
                        code: enumerator.attribute(forName: "code")?.stringValue ?? "",
                        hidden: enumerator.attribute(forName: "hidden")?.stringValue == "yes")
                }
                enumerations[name] = (element.attribute(forName: "code")?.stringValue ?? "", cases)
            default:
                continue
            }
        }
    }

    private mutating func addClass(_ element: XMLElement, suite: String) {
        let extending = element.name == "class-extension"
        let name = element.attribute(forName: extending ? "extends" : "name")?.stringValue ?? ""
        var entry = classes[name] ?? SdefClass(name: name)
        entry.suites.append(suite)
        entry.groups += Self.groups(of: element)
        if !extending {
            entry.code = element.attribute(forName: "code")?.stringValue
            entry.inherits = element.attribute(forName: "inherits")?.stringValue
            entry.hidden = element.attribute(forName: "hidden")?.stringValue == "yes"
            entry.synonyms += element.elements(forName: "synonym").compactMap { $0.attribute(forName: "name")?.stringValue }
        }
        for property in element.elements(forName: "property") + element.elements(forName: "contents") {
            let typeChildren = property.elements(forName: "type")
            var types = typeChildren.compactMap { $0.attribute(forName: "type")?.stringValue }
            var isList = typeChildren.contains { $0.attribute(forName: "list")?.stringValue == "yes" }
            if let single = property.attribute(forName: "type")?.stringValue { types = [single] }
            if property.attribute(forName: "list")?.stringValue == "yes" { isList = true }
            entry.properties.append(
                SdefProperty(
                    name: property.attribute(forName: "name")?.stringValue ?? "",
                    code: property.attribute(forName: "code")?.stringValue ?? "",
                    readOnly: property.attribute(forName: "access")?.stringValue == "r",
                    hidden: property.attribute(forName: "hidden")?.stringValue == "yes",
                    types: types, isList: isList))
        }
        for contained in element.elements(forName: "element") {
            if let type = contained.attribute(forName: "type")?.stringValue { entry.elements.append(type) }
        }
        classes[name] = entry
    }

    func chain(of className: String) -> [SdefClass] {
        var result: [SdefClass] = []
        var current: String? = className
        while let name = current, let entry = classes[name] {
            result.append(entry)
            current = entry.inherits
        }
        return result
    }

    func property(_ name: String, of className: String) -> SdefProperty? {
        chain(of: className).lazy.compactMap { $0.properties.first { $0.name == name } }.first
    }

    func holdsElement(_ element: String, in className: String) -> Bool {
        chain(of: className).contains { $0.elements.contains(element) }
    }

    func hasClass(named name: String) -> Bool {
        classes[name] != nil || classes.values.contains { $0.synonyms.contains(name) }
    }

    func command(code: String) -> [SdefCommand] { commands.filter { $0.code == code } }

    var everyClassCode: Set<String> { Set(classes.values.compactMap(\.code)) }

    var everyPropertyCode: Set<String> {
        Set(classes.values.flatMap(\.properties).map(\.code))
    }

    var everyEnumeratorCode: Set<String> {
        Set(enumerations.values.flatMap(\.cases).map(\.code))
    }
}
