import Foundation
import Testing
@testable import TokamakCore

@Suite("CLIRunner")
struct CLIRunnerTests {
    @Test func returnsOutput() async throws {
        let r = try await CLIRunner.run(URL(fileURLWithPath: "/bin/echo"), ["hi"], timeout: 5)
        #expect(r.status == 0)
        #expect(String(decoding: r.stdout, as: UTF8.self) == "hi\n")
    }

    @Test func timesOut() async {
        let start = Date()
        await #expect(throws: (any Error).self) {
            _ = try await CLIRunner.run(URL(fileURLWithPath: "/bin/sleep"), ["10"], timeout: 0.5)
        }
        #expect(Date().timeIntervalSince(start) < 3)
    }

    @Test func passesEnvironmentAndDirectory() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let r = try await CLIRunner.run(
            URL(fileURLWithPath: "/bin/sh"), ["-c", "echo $TOKAMAK_X; pwd -P"], timeout: 5,
            environment: ["TOKAMAK_X": "y"], currentDirectory: dir)
        let lines = String(decoding: r.stdout, as: UTF8.self).split(separator: "\n")
        #expect(lines.first == "y")
        #expect(lines.last?.hasSuffix("/" + dir.lastPathComponent) == true)
    }

    @Test func locateFirstMatch() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b")
        #expect(CLIRunner.locate([a, b], fileExists: { $0 == b }) == b)
        #expect(CLIRunner.locate([a], fileExists: { _ in false }) == nil)
    }
}
