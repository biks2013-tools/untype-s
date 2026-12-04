import Foundation

public struct ReleaseLatencyLoggingConfig: Equatable, Sendable {
    public let enabled: Bool
    public let path: String
    public let resetOnStart: Bool

    public init(enabled: Bool, path: String, resetOnStart: Bool) {
        self.enabled = enabled
        self.path = path
        self.resetOnStart = resetOnStart
    }
}
