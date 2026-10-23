import XCTest
@testable import TidelineCore

final class YAMLTests: XCTestCase {
    func testMappingsListsAndScalars() throws {
        let node = try YAML.parse("""
            name: Thaw
            count: 3
            enabled: yes
            ratio: 1.5
            empty:
            tilde: ~
            quoted: "yes"
            """)
        XCTAssertEqual(node["name"]?.string, "Thaw")
        XCTAssertEqual(node["count"]?.int, 3)
        XCTAssertEqual(node["enabled"]?.bool, true)
        XCTAssertEqual(node["ratio"]?.double, 1.5)
        XCTAssertTrue(node["empty"]?.isNull == true)
        XCTAssertTrue(node["tilde"]?.isNull == true)
        // Quoted text is never reinterpreted.
        XCTAssertNil(node["quoted"]?.bool)
        XCTAssertEqual(node["quoted"]?.string, "yes")
    }

    func testKeysKeepDocumentOrder() throws {
        let node = try YAML.parse("b: 1\na: 2\nc: 3")
        XCTAssertEqual(node.pairs?.map(\.key), ["b", "a", "c"])
    }

    func testCompactMappingsInLists() throws {
        let node = try YAML.parse("""
            apps:
              - name: Thaw
                bundle_id: com.stonerl.Thaw
                sources:
                  - github: thaw-app/Thaw
                    asset: "*.zip"
                  - brew: thaw
              - name: Itsycal
            """)
        let apps = try XCTUnwrap(node["apps"]?.array)
        XCTAssertEqual(apps.count, 2)
        XCTAssertEqual(apps[0]["bundle_id"]?.string, "com.stonerl.Thaw")
        let sources = try XCTUnwrap(apps[0]["sources"]?.array)
        XCTAssertEqual(sources[0]["github"]?.string, "thaw-app/Thaw")
        XCTAssertEqual(sources[0]["asset"]?.string, "*.zip")
        XCTAssertEqual(sources[1]["brew"]?.string, "thaw")
        XCTAssertEqual(apps[1]["name"]?.string, "Itsycal")
    }

    func testListLevelWithItsKey() throws {
        let node = try YAML.parse("""
            apps:
            - one
            - two
            after: done
            """)
        XCTAssertEqual(node["apps"]?.array?.compactMap(\.string), ["one", "two"])
        XCTAssertEqual(node["after"]?.string, "done")
    }

    func testNestedListItems() throws {
        let node = try YAML.parse("- - a\n  - b\n- c")
        let items = try XCTUnwrap(node.array)
        XCTAssertEqual(items[0].array?.compactMap(\.string), ["a", "b"])
        XCTAssertEqual(items[1].string, "c")
    }

    func testComments() throws {
        let node = try YAML.parse("""
            # heading
            name: C# tools   # trailing comment
            url: https://example.com/#anchor
            tag: "#not-a-comment"
            note: it's fine # still a comment
            """)
        XCTAssertEqual(node["name"]?.string, "C# tools")
        XCTAssertEqual(node["url"]?.string, "https://example.com/#anchor")
        XCTAssertEqual(node["tag"]?.string, "#not-a-comment")
        XCTAssertEqual(node["note"]?.string, "it's fine")
    }

    func testURLsAreNotKeys() throws {
        let node = try YAML.parse("- https://example.com/a:b\n- url: https://x.test/y")
        XCTAssertEqual(node.array?[0].string, "https://example.com/a:b")
        XCTAssertEqual(node.array?[1]["url"]?.string, "https://x.test/y")
    }

    func testQuotedStrings() throws {
        let node = try YAML.parse(#"""
            double: "a \"b\" \n c \u00e9"
            single: 'it''s'
            "quoted key": value
            """#)
        XCTAssertEqual(node["double"]?.string, "a \"b\" \n c é")
        XCTAssertEqual(node["single"]?.string, "it's")
        XCTAssertEqual(node["quoted key"]?.string, "value")
    }

    func testFlowCollections() throws {
        let node = try YAML.parse(#"""
            ids: [com.a.b, "com.c.d", ]
            source: {github: owner/repo, asset: "*.dmg", url: https://x.test/a}
            empty: []
            """#)
        XCTAssertEqual(node["ids"]?.array?.compactMap(\.string), ["com.a.b", "com.c.d"])
        XCTAssertEqual(node["source"]?["github"]?.string, "owner/repo")
        XCTAssertEqual(node["source"]?["asset"]?.string, "*.dmg")
        XCTAssertEqual(node["source"]?["url"]?.string, "https://x.test/a")
        XCTAssertEqual(node["empty"]?.array?.count, 0)
    }

    func testBlockScalars() throws {
        let node = try YAML.parse("""
            literal: |
              line one
              line two

            folded: >-
              one
              two

              three
            keep: |+
              x

            end: 1
            """)
        XCTAssertEqual(node["literal"]?.string, "line one\nline two\n")
        XCTAssertEqual(node["folded"]?.string, "one two\nthree")
        XCTAssertEqual(node["keep"]?.string, "x\n\n")
        XCTAssertEqual(node["end"]?.int, 1)
    }

    func testPlainScalarContinuation() throws {
        let node = try YAML.parse("description: a long\n  wrapped line\nnext: 1")
        XCTAssertEqual(node["description"]?.string, "a long wrapped line")
    }

    func testDocumentMarker() throws {
        let node = try YAML.parse("---\na: 1\n...\nignored: [")
        XCTAssertEqual(node["a"]?.int, 1)
    }

    func testEmptyDocument() throws {
        XCTAssertTrue(try YAML.parse("# only a comment\n\n").isNull)
    }

    // MARK: - Errors name the line

    func testMisIndentedKeyIsReported() {
        assertError("name: Thaw\n  bundle_id: x", line: 2, contains: "indentation")
    }

    func testDuplicateKey() {
        assertError("a: 1\nb: 2\na: 3", line: 3, contains: "duplicate key 'a'")
    }

    func testTabsAreRejected() {
        assertError("a:\n\tb: 1", line: 2, contains: "tabs")
    }

    func testUnsupportedFeatures() {
        assertError("a: &anchor 1", line: 1, contains: "anchors")
        assertError("a: !!str 1", line: 1, contains: "tags")
        assertError("a: 1\n---\nb: 2", line: 2, contains: "multiple documents")
    }

    func testUnterminatedFlow() {
        assertError("a: [1, 2\n  , 3]", line: 1, contains: "one line")
    }

    func testUnterminatedQuote() {
        assertError("a: \"open", line: 1, contains: "unterminated")
    }

    func testListItemInsideMapping() {
        assertError("a: 1\n- b", line: 2, contains: "list item")
    }

    private func assertError(_ text: String, line: Int, contains fragment: String,
                             file: StaticString = #filePath, lineNumber: UInt = #line) {
        do {
            let node = try YAML.parse(text)
            XCTFail("expected an error, parsed \(node)", file: file, line: lineNumber)
        } catch let error as YAMLError {
            XCTAssertEqual(error.line, line, "\(error)", file: file, line: lineNumber)
            XCTAssertTrue(error.message.contains(fragment), "\(error)", file: file, line: lineNumber)
        } catch {
            XCTFail("unexpected \(error)", file: file, line: lineNumber)
        }
    }
}
