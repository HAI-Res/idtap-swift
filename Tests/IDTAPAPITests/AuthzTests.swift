import XCTest
@testable import IDTAPAPI

/// Mirrors idtap-platform/shared/authz.ts. Same cases as its own test file, because a
/// native UI that disagrees with the server either hides work the user owns or offers an
/// edit the server will 403.
final class AuthzTests: XCTestCase {
    struct Doc: Permissioned {
        var userID: String?
        var explicitPermissions: ExplicitPermissions?
        var permissions: PermissionsField = .none
    }

    let owner = "507f1f77bcf86cd799439011"
    let other = "507f1f77bcf86cd799439012"

    func testOwnerCanEditAndView() {
        let d = Doc(userID: owner)
        XCTAssertTrue(Authz.isOwner(d, actorID: owner))
        XCTAssertTrue(Authz.canEdit(d, actorID: owner))
        XCTAssertTrue(Authz.canView(d, actorID: owner))
        XCTAssertFalse(Authz.canEdit(d, actorID: other))
        XCTAssertFalse(Authz.canView(d, actorID: other))
    }

    func testLoggedOutIsNeverOwner() {
        XCTAssertFalse(Authz.isOwner(Doc(userID: owner), actorID: nil))
        XCTAssertFalse(Authz.isOwner(Doc(userID: nil), actorID: nil))
    }

    func testExplicitEditListGrantsEditAndView() {
        let d = Doc(userID: owner, explicitPermissions: ExplicitPermissions(edit: [other]))
        XCTAssertTrue(Authz.canEdit(d, actorID: other))
        XCTAssertTrue(Authz.canView(d, actorID: other))
    }

    func testExplicitViewListGrantsViewOnly() {
        let d = Doc(userID: owner, explicitPermissions: ExplicitPermissions(view: [other]))
        XCTAssertFalse(Authz.canEdit(d, actorID: other))
        XCTAssertTrue(Authz.canView(d, actorID: other))
    }

    func testPublicViewFlag() {
        let d = Doc(userID: owner, explicitPermissions: ExplicitPermissions(publicView: true))
        XCTAssertTrue(Authz.canView(d, actorID: nil))
        XCTAssertFalse(Authz.canEdit(d, actorID: nil))
    }

    func testLegacyPublic() {
        let d = Doc(userID: owner, permissions: .legacy("Public"))
        XCTAssertTrue(Authz.canView(d, actorID: other))
        XCTAssertTrue(Authz.canView(d, actorID: nil))
        XCTAssertFalse(Authz.canEdit(d, actorID: other))
    }

    func testLegacyPubliclyEditableGrantsEditToAnyoneIncludingLoggedOut() {
        let d = Doc(userID: owner, permissions: .legacy("Publicly Editable"))
        XCTAssertTrue(Authz.canEdit(d, actorID: nil))
        XCTAssertTrue(Authz.canView(d, actorID: nil))
    }

    func testLegacyPrivate() {
        let d = Doc(userID: owner, permissions: .legacy("Private"))
        XCTAssertFalse(Authz.canView(d, actorID: other))
        XCTAssertFalse(Authz.canEdit(d, actorID: other))
    }

    func testCollectionStyleLists() {
        let v = Doc(userID: owner, permissions: .lists(view: [other], edit: []))
        XCTAssertTrue(Authz.canView(v, actorID: other))
        XCTAssertFalse(Authz.canEdit(v, actorID: other))
        let e = Doc(userID: owner, permissions: .lists(view: [], edit: [other]))
        XCTAssertTrue(Authz.canEdit(e, actorID: other))
        XCTAssertTrue(Authz.canView(e, actorID: other))
        // lists never leak to the logged-out visitor
        XCTAssertFalse(Authz.canView(v, actorID: nil))
    }

    func testPermissionsFieldDecodesBothShapes() throws {
        struct Wrap: Decodable { var permissions: PermissionsField }
        let legacy = try JSONDecoder().decode(Wrap.self, from: Data(#"{"permissions":"Public"}"#.utf8))
        XCTAssertEqual(legacy.permissions, .legacy("Public"))
        let lists = try JSONDecoder().decode(Wrap.self, from: Data(#"{"permissions":{"view":["a"],"edit":["b"]}}"#.utf8))
        XCTAssertEqual(lists.permissions, .lists(view: ["a"], edit: ["b"]))
        let missing = try JSONDecoder().decode(Wrap.self, from: Data(#"{"permissions":null}"#.utf8))
        XCTAssertEqual(missing.permissions, .none)
    }

    func testExplicitPermissionsToleratesMissingFields() throws {
        let ep = try JSONDecoder().decode(ExplicitPermissions.self, from: Data(#"{"publicView":true}"#.utf8))
        XCTAssertEqual(ep.edit, [])
        XCTAssertEqual(ep.view, [])
        XCTAssertTrue(ep.publicView)
    }
}
