import Foundation

public protocol UsageSource: Sendable {
    var agent: AgentKind { get }
    var rootDirectory: URL { get }
    func isInstalled() -> Bool
    func load(since startDate: Date, now: Date) async -> AgentUsage
}

public extension UsageSource {
    func isInstalled() -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: rootDirectory.path(percentEncoded: false), isDirectory: &isDir) && isDir.boolValue
    }
}
