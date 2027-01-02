import ActivityKit
import AppIntents
import Foundation

public struct BrixActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        public var payload: String

        public init(payload: String) {
            self.payload = payload
        }
    }

    public var kind: String
    public var id: String

    public init(kind: String, id: String) {
        self.kind = kind
        self.id = id
    }
}

public struct BrixActionIntent: LiveActivityIntent {
    public static var title: LocalizedStringResource = "Perform Action"
    public static var isDiscoverable: Bool = false

    @Parameter(title: "Name")
    public var name: String

    @Parameter(title: "Argument")
    public var argument: String

    public init() {}

    public init(name: String, argument: String = "") {
        self.name = name
        self.argument = argument
    }

    public func perform() async throws -> some IntentResult {
        brixRequestAction(name: name, argument: argument)
        return .result()
    }
}

public struct BrixOpenActionIntent: AppIntent {
    public static var title: LocalizedStringResource = "Open App"
    public static var isDiscoverable: Bool = false
    public static var openAppWhenRun: Bool = true

    @Parameter(title: "Name")
    public var name: String

    @Parameter(title: "Argument")
    public var argument: String

    public init() {}

    public init(name: String, argument: String = "") {
        self.name = name
        self.argument = argument
    }

    public func perform() async throws -> some IntentResult {
        brixRequestAction(name: name, argument: argument)
        return .result()
    }
}

#if BRIX_APP
@_silgen_name("brixGuiAppRequestAction")
private func brixGuiAppRequestAction(_ name: UnsafePointer<CChar>, _ argument: UnsafePointer<CChar>)

private func brixRequestAction(name: String, argument: String) {
    brixGuiAppRequestAction(name, argument)
}
#else
private func brixRequestAction(name: String, argument: String) {}
#endif
