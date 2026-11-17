import Foundation
import Testing
@testable import TidelineCore

struct YAMLTests {
    @Test func testMappingsListsAndScalars() throws {
        let node = try YAML.parse("""
            name: Thaw
            count: 3
            enabled: yes
            ratio: 1.5
            empty:
            tilde: ~
            quoted: "yes"
            """)
        #expect(node["name"]?.string == "Thaw")
        #expect(node["count"]?.int == 3)
        #expect(node["enabled"]?.bool == true)
        #expect(node["ratio"]?.double == 1.5)
        #expect(node["empty"]?.isNull == true)
        #expect(node["tilde"]?.isNull == true)
        // Quoted text is never reinterpreted.
        #expect(node["quoted"]?.bool == nil)
        #expect(node["quoted"]?.string == "yes")
    }

    @Test func testKeysKeepDocumentOrder() throws {
        let node = try YAML.parse("b: 1\na: 2\nc: 3")
        #expect(node.pairs?.map(\.key) == ["b", "a", "c"])
    }

    @Test func testCompactMappingsInLists() throws {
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
        let apps = try #require(node["apps"]?.array)
        #expect(apps.count == 2)
        #expect(apps[0]["bundle_id"]?.string == "com.stonerl.Thaw")
        let sources = try #require(apps[0]["sources"]?.array)
        #expect(sources[0]["github"]?.string == "thaw-app/Thaw")
        #expect(sources[0]["asset"]?.string == "*.zip")
        #expect(sources[1]["brew"]?.string == "thaw")
        #expect(apps[1]["name"]?.string == "Itsycal")
    }

    @Test func testListLevelWithItsKey() throws {
        let node = try YAML.parse("""
            apps:
            - one
            - two
            after: done
            """)
        #expect(node["apps"]?.array?.compactMap(\.string) == ["one", "two"])
        #expect(node["after"]?.string == "done")
    }

    @Test func testNestedListItems() throws {
        let node = try YAML.parse("- - a\n  - b\n- c")
        let items = try #require(node.array)
        #expect(items[0].array?.compactMap(\.string) == ["a", "b"])
        #expect(items[1].string == "c")
    }

    @Test func testComments() throws {
        let node = try YAML.parse("""
            # heading
            name: C# tools   # trailing comment
            url: https://example.com/#anchor
            tag: "#not-a-comment"
            note: it's fine # still a comment
            """)
        #expect(node["name"]?.string == "C# tools")
        #expect(node["url"]?.string == "https://example.com/#anchor")
        #expect(node["tag"]?.string == "#not-a-comment")
        #expect(node["note"]?.string == "it's fine")
    }

    @Test func testURLsAreNotKeys() throws {
        let node = try YAML.parse("- https://example.com/a:b\n- url: https://x.test/y")
        #expect(node.array?[0].string == "https://example.com/a:b")
        #expect(node.array?[1]["url"]?.string == "https://x.test/y")
    }

    @Test func testQuotedStrings() throws {
        let node = try YAML.parse(#"""
            double: "a \"b\" \n c \u00e9"
            single: 'it''s'
            "quoted key": value
            """#)
        #expect(node["double"]?.string == "a \"b\" \n c é")
        #expect(node["single"]?.string == "it's")
        #expect(node["quoted key"]?.string == "value")
    }

    @Test func testFlowCollections() throws {
        let node = try YAML.parse(#"""
            ids: [com.a.b, "com.c.d", ]
            source: {github: owner/repo, asset: "*.dmg", url: https://x.test/a}
            empty: []
            """#)
        #expect(node["ids"]?.array?.compactMap(\.string) == ["com.a.b", "com.c.d"])
        #expect(node["source"]?["github"]?.string == "owner/repo")
        #expect(node["source"]?["asset"]?.string == "*.dmg")
        #expect(node["source"]?["url"]?.string == "https://x.test/a")
        #expect(node["empty"]?.array?.count == 0)
    }

    @Test func testBlockScalars() throws {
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
        #expect(node["literal"]?.string == "line one\nline two\n")
        #expect(node["folded"]?.string == "one two\nthree")
        #expect(node["keep"]?.string == "x\n\n")
        #expect(node["end"]?.int == 1)
    }

    @Test func testPlainScalarContinuation() throws {
        let node = try YAML.parse("description: a long\n  wrapped line\nnext: 1")
        #expect(node["description"]?.string == "a long wrapped line")
    }

    @Test func testDocumentMarker() throws {
        let node = try YAML.parse("---\na: 1\n...\nignored: [")
        #expect(node["a"]?.int == 1)
    }

    @Test func testEmptyDocument() throws {
        #expect(try YAML.parse("# only a comment\n\n").isNull)
    }

    // MARK: - Errors name the line

    @Test func testMisIndentedKeyIsReported() {
        assertError("name: Thaw\n  bundle_id: x", line: 2, contains: "indentation")
    }

    @Test func testDuplicateKey() {
        assertError("a: 1\nb: 2\na: 3", line: 3, contains: "duplicate key 'a'")
    }

    @Test func testTabsAreRejected() {
        assertError("a:\n\tb: 1", line: 2, contains: "tabs")
    }

    @Test func testUnsupportedFeatures() {
        assertError("a: &anchor 1", line: 1, contains: "anchors")
        assertError("a: !!str 1", line: 1, contains: "tags")
        assertError("a: 1\n---\nb: 2", line: 2, contains: "multiple documents")
    }

    @Test func testUnterminatedFlow() {
        assertError("a: [1, 2\n  , 3]", line: 1, contains: "one line")
    }

    @Test func testUnterminatedQuote() {
        assertError("a: \"open", line: 1, contains: "unterminated")
    }

    @Test func testListItemInsideMapping() {
        assertError("a: 1\n- b", line: 2, contains: "list item")
    }

    private func assertError(_ text: String, line: Int, contains fragment: String,
                             sourceLocation: SourceLocation = #_sourceLocation) {
        do {
            let node = try YAML.parse(text)
            Issue.record("expected an error, parsed \(node)", sourceLocation: sourceLocation)
        } catch let error as YAMLError {
            #expect(error.line == line, "\(error)", sourceLocation: sourceLocation)
            #expect(error.message.contains(fragment), "\(error)", sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
        }
    }
}
