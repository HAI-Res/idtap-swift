// Port of idtap-platform/shared/authz.ts. The server is the lock; this is the same
// convenience check the web UI does, so the native UI can grey out what the server
// would refuse. Both document shapes in the DB are handled:
//   current: explicitPermissions { edit: [uid], view: [uid], publicView: Bool }
//   legacy:  permissions: "Public" | "Publicly Editable" | "Private" | ...
//            (and, on collections, an object of userID lists)

import Foundation

public struct ExplicitPermissions: Codable, Sendable, Equatable {
    public var edit: [String]
    public var view: [String]
    public var publicView: Bool
    public init(edit: [String] = [], view: [String] = [], publicView: Bool = false) {
        self.edit = edit; self.view = view; self.publicView = publicView
    }
    // Old documents omit fields; missing list == empty, missing flag == false.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        edit = ((try? c.decodeIfPresent([String].self, forKey: .edit)) ?? nil) ?? []
        view = ((try? c.decodeIfPresent([String].self, forKey: .view)) ?? nil) ?? []
        publicView = ((try? c.decodeIfPresent(Bool.self, forKey: .publicView)) ?? nil) ?? false
    }
}

/// `permissions` has two historical shapes in the same field.
public enum PermissionsField: Codable, Sendable, Equatable {
    case legacy(String)                                   // 'Public' | 'Publicly Editable' | ...
    case lists(view: [String], edit: [String])            // collection-style sharing
    case none

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .none; return }
        if let s = try? c.decode(String.self) { self = .legacy(s); return }
        struct Lists: Decodable { var view: [String]?; var edit: [String]? }
        if let l = try? c.decode(Lists.self) { self = .lists(view: l.view ?? [], edit: l.edit ?? []); return }
        self = .none
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .legacy(let s): try c.encode(s)
        case .lists(let v, let e): try c.encode(["view": v, "edit": e])
        case .none: try c.encodeNil()
        }
    }
}

/// Any document that carries ownership + sharing metadata.
public protocol Permissioned {
    var userID: String? { get }
    var explicitPermissions: ExplicitPermissions? { get }
    var permissions: PermissionsField { get }
}

public enum Authz {
    public static func isOwner(_ doc: Permissioned, actorID: String?) -> Bool {
        guard let actorID, let owner = doc.userID else { return false }
        return owner == actorID
    }

    public static func canEdit(_ doc: Permissioned, actorID: String?) -> Bool {
        if isOwner(doc, actorID: actorID) { return true }
        if let actorID, doc.explicitPermissions?.edit.contains(actorID) == true { return true }
        switch doc.permissions {
        case .legacy(let p):
            if p == "Publicly Editable" { return true }   // legacy: anyone, even logged out
        case .lists(_, let edit):
            if let actorID, edit.contains(actorID) { return true }
        case .none:
            break
        }
        return false
    }

    public static func canView(_ doc: Permissioned, actorID: String?) -> Bool {
        if canEdit(doc, actorID: actorID) { return true }
        if let ep = doc.explicitPermissions {
            if ep.publicView { return true }
            if let actorID, ep.view.contains(actorID) { return true }
        }
        switch doc.permissions {
        case .legacy(let p):
            if p == "Public" || p == "Publicly Editable" { return true }
        case .lists(let view, _):
            if let actorID, view.contains(actorID) { return true }
        case .none:
            break
        }
        return false
    }
}
