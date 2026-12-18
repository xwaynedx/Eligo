import XCTest
@testable import Eligo

final class ReleaseVersionTests: XCTestCase {
    func testNumericComparisonOrdersZeroTenAfterZeroNine() throws {
        let zeroTen = try XCTUnwrap(ReleaseVersion(tag: "0.10.0"))
        let zeroNine = try XCTUnwrap(ReleaseVersion(tag: "0.9.0"))

        XCTAssertGreaterThan(zeroTen, zeroNine)
        XCTAssertLessThan(zeroNine, zeroTen)
    }

    func testEqualVersionsCompareEqual() throws {
        XCTAssertEqual(try XCTUnwrap(ReleaseVersion(tag: "0.3.0")), try XCTUnwrap(ReleaseVersion(tag: "0.3.0")))
    }

    func testLocalVersionCanBeNewer() throws {
        let local = try XCTUnwrap(ReleaseVersion(tag: "0.4.0"))
        let remote = try XCTUnwrap(ReleaseVersion(tag: "0.3.0"))

        XCTAssertGreaterThan(local, remote)
    }

    func testVPrefixIsAcceptedAndDoesNotChangeValue() throws {
        XCTAssertEqual(try XCTUnwrap(ReleaseVersion(tag: "v0.3.1")), try XCTUnwrap(ReleaseVersion(tag: "0.3.1")))
        XCTAssertGreaterThan(try XCTUnwrap(ReleaseVersion(tag: "v0.10.0")), try XCTUnwrap(ReleaseVersion(tag: "0.9.0")))
    }

    func testTwoPartAndThreePartVersionsCompareNumerically() throws {
        XCTAssertEqual(try XCTUnwrap(ReleaseVersion(tag: "0.3")), try XCTUnwrap(ReleaseVersion(tag: "0.3.0")))
        XCTAssertLessThan(try XCTUnwrap(ReleaseVersion(tag: "v0.3")), try XCTUnwrap(ReleaseVersion(tag: "0.3.1")))
        XCTAssertGreaterThan(try XCTUnwrap(ReleaseVersion(tag: "1.2")), try XCTUnwrap(ReleaseVersion(tag: "0.99.99")))
    }

    func testInvalidInputsDoNotParse() {
        for input in [
            "",
            "v",
            "0",
            "0.3.0.1",
            "0..3",
            "0.3-beta",
            "0.3 beta",
            "x.y.z",
            "v0.x",
            "-0.3",
            " 0.3",
            "0.3 ",
            "V0.3"
        ] {
            XCTAssertNil(ReleaseVersion(tag: input), "input should not parse: \(input)")
        }
    }

    func testDisplayTextDropsOnlyTheVPrefix() {
        XCTAssertEqual(ReleaseVersion.displayText(forTag: "v0.3"), "0.3")
        XCTAssertEqual(ReleaseVersion.displayText(forTag: "0.3.0"), "0.3.0")
    }
}
