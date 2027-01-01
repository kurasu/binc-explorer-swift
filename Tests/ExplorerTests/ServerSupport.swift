import BincSync
import Foundation
import Testing

private let programs = ProcessInfo.processInfo.environment["BINC_PROGRAMS"].map { URL(filePath: $0) } ?? repositories.appending(path: "binc-rs/target/debug")

/// These tests need the server of binc-rs: `cargo build -p binc-server -p fake-provider`. `BINC_PROGRAMS` is the folder, if it is another one.
let hasServer = FileManager.default.isExecutableFile(atPath: programs.appending(path: "binc-server").path)

/// A folder that is removed afterwards
final class Folder: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "binc-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
}

private func socketAddress(_ port: UInt16) -> sockaddr_in {
    var address = sockaddr_in()
    (address.sin_family, address.sin_port, address.sin_addr.s_addr) = (sa_family_t(AF_INET), port.bigEndian, inet_addr("127.0.0.1"))
    return address
}

func freePort() -> UInt16 {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var address = socketAddress(0)
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            _ = bind(descriptor, $0, size)
            _ = getsockname(descriptor, $0, &size)
        }
    }
    return UInt16(bigEndian: address.sin_port)
}

/// A program of binc-rs that listens at a port
@MainActor final class Program {
    let port: UInt16
    private let name: String
    private let arguments: [String]
    private(set) var output = Pipe()
    private var process: Process?

    init(_ name: String, port: UInt16, _ arguments: [String]) async throws {
        (self.name, self.port, self.arguments) = (name, port, arguments)
        try await start()
    }

    func start() async throws {
        let process = Process()
        process.executableURL = programs.appending(path: name)
        process.arguments = arguments
        output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
        for _ in 0..<500 {
            let descriptor = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(descriptor) }
            var address = socketAddress(port)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if result == 0 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("\(name) hasn't started")
    }

    func stop() {
        process?.terminate()
        process?.waitUntilExit()
        process = nil
    }

    deinit { process?.terminate() }

    static func server(in folder: Folder, _ arguments: [String] = []) async throws -> Program {
        let port = freePort()
        return try await Program("binc-server", port: port, [folder.url.path, "--listen", "127.0.0.1:\(port)"] + arguments)
    }

    /// With the file that tells the server about it
    static func provider(_ config: URL) async throws -> Program {
        let port = freePort()
        let provider = try await Program("fake-provider", port: port, ["127.0.0.1:\(port)"])
        var settings = ""
        while !settings.contains("groups") { settings += String(decoding: provider.output.fileHandleForReading.availableData, as: UTF8.self) }
        try Data(settings.utf8).write(to: config)
        return provider
    }

    func address(_ path: String = "") -> ServerAddress { ServerAddress(host: "localhost", port: port, path: path) }
}

struct TimedOut: Error { var what: String }

/// Wait until something is true
@MainActor func wait(_ what: String, _ condition: () throws -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(10)
    while try !condition() {
        if ContinuousClock.now > end { throw TimedOut(what: what) }
        try await Task.sleep(for: .milliseconds(5))
    }
}
