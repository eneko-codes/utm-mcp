import Testing

@testable import UTMMCPCore

@Suite("Configuration")
struct ConfigurationTests {

    @Test("names come comma-separated or one per argument, without duplicates")
    func names() throws {
        let configuration = try Configuration.parse(["--vms", "Debian Lab, Kali", "--vms", "Kali", "--run-as", "lab"])
        #expect(configuration == Configuration(machines: ["Debian Lab", "Kali"], runAs: "lab"))
    }

    @Test("an option left unset in Claude Desktop counts as not given")
    func unsetOption() throws {
        let configuration = try Configuration.parse(["--vms", "Debian Lab", "--run-as", "${user_config.run_as}"])
        #expect(configuration.runAs == Configuration.defaultRunAs)
        #expect(throws: ConfigurationError.noMachines) { try Configuration.parse(["--vms", "${user_config.vms}"]) }
    }

    @Test("bad settings are refused with the reason")
    func refused() {
        #expect(throws: ConfigurationError.noMachines) { try Configuration.parse([]) }
        #expect(throws: ConfigurationError.missingValue("--vms")) { try Configuration.parse(["--vms"]) }
        #expect(throws: ConfigurationError.unknownOption("--all")) { try Configuration.parse(["--all", "x"]) }
        #expect(throws: ConfigurationError.badAccount("-root")) { try Configuration.parse(["--vms", "A", "--run-as", "-root"]) }
        #expect(throws: ConfigurationError.badAccount("Agent")) { try Configuration.parse(["--vms", "A", "--run-as", "Agent"]) }
        let eleven = (1...11).map { "VM \($0)" }.joined(separator: ",")
        #expect(throws: ConfigurationError.tooManyMachines(11)) { try Configuration.parse(["--vms", eleven]) }
    }

    @Test("account names follow the portable form")
    func accounts() {
        #expect(Configuration.isAccountName("agent"))
        #expect(Configuration.isAccountName("_lab-1"))
        #expect(!Configuration.isAccountName(""))
        #expect(!Configuration.isAccountName("1agent"))
        #expect(!Configuration.isAccountName("a b"))
        #expect(!Configuration.isAccountName(String(repeating: "a", count: 33)))
    }
}
