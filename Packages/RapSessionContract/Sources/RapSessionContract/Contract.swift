import Foundation

/// Rap's session contract: what a host lists at sign-in, and how its values become bytes.
///
/// One conversation is one session. A device follows it by its events (`WireEvent`, one per
/// entry of the link's event log), learns how it stands when it attaches (`WireDescriptor`),
/// and asks for things with calls (`WireRequest`, answered by `WireReply`).
public enum SessionContract {
    public static let id = "rap-session/1"

    /// The link refuses a frame over 64 KiB, and a frame holds an event's bytes as base64
    /// inside its own JSON. An event's bytes must stay under this for it to be deliverable;
    /// the host shortens what would not (`WireEvent.fitted`).
    public static let maxPayloadBytes = 40 * 1024

    public struct Malformed: Error, CustomStringConvertible, Sendable {
        public var description: String
        public init(description: String) { self.description = description }
    }

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw Malformed(description: "malformed \(T.self): \(error)") }
    }

    /// The link's id for a conversation ("ses_" and the UUID's 32 hex digits), and back.
    public static func sessionID(for conversation: UUID) -> String {
        "ses_" + conversation.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    }

    public static func conversationID(from sessionID: String) -> UUID? {
        guard sessionID.hasPrefix("ses_") else { return nil }
        let hex = Array(sessionID.dropFirst(4))
        guard hex.count == 32, hex.allSatisfy(\.isHexDigit) else { return nil }
        let parts = [hex[0..<8], hex[8..<12], hex[12..<16], hex[16..<20], hex[20..<32]].map { String($0) }
        return UUID(uuidString: parts.joined(separator: "-"))
    }
}
