public import ArgumentParser
import ModsABI
import ModTool

extension ModsFrontend: ExpressibleByArgument {}

@main
struct ModCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mod",
        abstract: "Author, verify, and install local mods.",
        subcommands: [Init.self, Build.self, Verify.self, Install.self, Doctor.self],
    )

    struct Directory: ParsableArguments {
        @Argument(help: "The mod directory.")
        var path: String

        init() {}
    }

    struct Init: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "init",
            abstract: "Create a mod skeleton.",
        )

        @Option(name: .shortAndLong, help: "The mod frontend: js or wasm.")
        var frontend: ModsFrontend = .javaScript

        @Argument(help: "The directory to create; its name must be a valid mod id.")
        var directory: String

        init() {}

        func run() throws(ModToolError) {
            try ModTool.initialize(directory: directory, frontend: frontend)
        }
    }

    struct Build: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "build",
            abstract: "Validate a mod and build its entry.",
        )

        @OptionGroup var input: Directory

        init() {}

        func run() throws(ModToolError) {
            try ModTool.build(directory: input.path)
        }
    }

    struct Verify: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "verify",
            abstract: "Run the host's pre-load checks against a mod.",
        )

        @OptionGroup var input: Directory

        init() {}

        func run() throws(ModToolError) {
            try ModTool.verify(directory: input.path)
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "install",
            abstract: "Verify a mod, then install it into a mods root.",
        )

        @OptionGroup var input: Directory

        @Option(name: .shortAndLong, help: "The mods root; the default is the user's Application Support root.")
        var root: String?

        @Flag(name: .shortAndLong, help: "Replace an existing mod of the same id.")
        var force = false

        init() {}

        func run() throws(ModToolError) {
            try ModTool.install(directory: input.path, root: root, force: force)
        }
    }

    struct Doctor: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "doctor",
            abstract: "Report the host ABI and toolchain.",
        )

        func run() {
            ModTool.doctor()
        }
    }
}
