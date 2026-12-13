//
//  RopeTests.swift
//  
//
//  Created by David Albert on 6/2/23.
//

import XCTest
@testable import Watt

final class RopeTests: XCTestCase {
    func testIteratorsPreserveTheirSnapshotAndSliceBounds() {
        // Both the accent and a multi-leaf joined emoji cross chunk boundaries.
        let emoji = "👨" + String(repeating: "\u{200D}👩", count: 350)
        let text = String(repeating: "a", count: 1023) + "e\u{301}" + emoji + "\n" + String(repeating: "bcé\n", count: 700)
        var rope = Rope(text)
        let slice = rope[rope.index(at: 1001)..<rope.index(rope.endIndex, offsetBy: -11)]
        let expected = String(text.dropFirst(1001).dropLast(11))
        var iterator = slice.makeIterator()
        XCTAssertEqual(iterator.next(), expected.first)
        let copy = iterator

        rope.replaceSubrange(rope.startIndex..<rope.endIndex, with: "changed")

        XCTAssertEqual(Array(IteratorSequence(iterator)), Array(expected.dropFirst()))
        XCTAssertEqual(Array(IteratorSequence(copy)), Array(expected.dropFirst()))
        XCTAssertEqual(Array(slice.utf8), Array(expected.utf8))
        XCTAssertEqual(Array(slice.unicodeScalars), Array(expected.unicodeScalars))
        XCTAssertEqual(Array(slice[slice.endIndex..<slice.endIndex]), [])
        XCTAssertEqual(String(rope), "changed")
    }

    func testIndicesRejectOtherRootsAndEdits() {
        var rope = Rope("abc")
        let index = rope.startIndex
        let other = Rope("abc")
        assertCrashes(other[index])
        rope.append("def")
        assertCrashes(rope[index])
    }

    func testBorrowedCursorReadsAcrossLeaves() {
        let emoji = "👨" + String(repeating: "\u{200D}👩", count: 350)
        let text = String(repeating: "a", count: 1023) + "e\u{301}" + emoji + String(repeating: "é", count: 1000)
        let rope = Rope(text)
        var cursor = Rope.Cursor(at: rope.startIndex, in: rope.root)
        var actual = ""
        while let character = cursor.readChar() {
            actual.append(character)
            if cursor.next(using: Rope.CharacterMetric(), edge: .leading) == nil { break }
        }
        XCTAssertEqual(actual, text)
        let position = cursor.position
        XCTAssertEqual(position, text.utf8.count)
    }

    // MARK: - Editing

    func testAppendCharacter() {
        var rope = Rope()
        rope.append("a")
        rope.append("b")
        rope.append("c")
        XCTAssertEqual(rope.count, 3)
        XCTAssertEqual("abc", String(rope))
    }

    func testInsertCharacter() {
        var rope = Rope()
        rope.insert("a", at: rope.startIndex)
        rope.insert("b", at: rope.startIndex)
        rope.insert("c", at: rope.startIndex)

        let i = rope.index(after: rope.startIndex)
        rope.insert("z", at: i)

        XCTAssertEqual(rope.count, 4)
        XCTAssertEqual("czba", String(rope))
    }

    func testInitWithString() {
        let rope = Rope("abc")
        XCTAssertEqual(rope.count, 3)
        XCTAssertEqual("abc", String(rope))
    }

    func testInitWithStringBiggerThanALeaf() {
        let string = String(repeating: "a", count: Chunk.maxSize+1)
        let rope = Rope(string)
        XCTAssertEqual(rope.count, Chunk.maxSize+1)
        XCTAssertEqual(string, String(rope))
    }

    func testAdd() {
        let s1 = String(repeating: "a", count: 2000)
        let s2 = String(repeating: "b", count: 2000)
        let rope = Rope(s1) + Rope(s2)
        XCTAssertEqual(4000, rope.count)
        XCTAssertEqual(s1 + s2, String(rope))
    }

    func testAddCopyOnWrite() {
        // Adding two can mutate the rope's underlying nodes. As of this writing,
        // it can specifically mutate the node belonging to the rope on the left
        // of the "+", though this is an implementation detail. We want to make
        // sure we don't mutate the storage of either ropes.
        let r1 = Rope("abc")
        let r2 = Rope("def")

        let r3 = r1 + r2
        XCTAssertEqual(6, r3.count)
        XCTAssertEqual("abcdef", String(r3))

        XCTAssertEqual(3, r1.count)
        XCTAssertEqual("abc", String(r1))

        XCTAssertEqual(3, r2.count)
        XCTAssertEqual("def", String(r2))
    }

    func testSlice() {
        let r = Rope(String(repeating: "a", count: 5000))
        let start = r.index(r.startIndex, offsetBy: 1000)
        let end = r.index(r.startIndex, offsetBy: 2000)

        let slice = r[start..<end]
        XCTAssertEqual(1000, slice.count)
        XCTAssertEqual(String(repeating: "a", count: 1000), String(slice))
    }

    func testSliceHuge() {
        let r = Rope(String(repeating: "a", count: 1_000_000))
        let start = r.index(r.startIndex, offsetBy: 40_000)
        let end = r.index(r.startIndex, offsetBy: 750_000)

        let slice = r[start..<end]
        XCTAssertEqual(710_000, slice.count)
        XCTAssertEqual(String(repeating: "a", count: 710_000), String(slice))
    }

    func testSliceCombiningCharactersAtChunkBoundary() {
        XCTAssertEqual(1024, Chunk.maxSize)

        var r = Rope(String(repeating: "a", count: 1000))
        r.append("\u{0301}" + String(repeating: "b", count: 999))

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // the last "a" in children[0] combine with the accent at
        // the beginning of children[1] to form a single character.
        XCTAssertEqual(1999, r.count)
        XCTAssertEqual(2000, r.unicodeScalars.count)
        XCTAssertEqual(2000, r.utf16.count)
        XCTAssertEqual(2001, r.utf8.count)

        let i = r.index(at: 999)
        let sr = r[i..<r.index(after: i)]

        XCTAssertEqual(1, sr.count)
        XCTAssertEqual(2, sr.unicodeScalars.count)
        XCTAssertEqual(2, sr.utf16.count)
        XCTAssertEqual(3, sr.utf8.count)

        XCTAssertEqual("a\u{0301}", String(sr))

        XCTAssertEqual(0, Rope(sr).root.height)
    }

    func testSliceRopeOnUTF8BoundaryProducesScalarAlignedDegenerateSubrope() {
        let r = Rope("a\u{0301}b")

        XCTAssertEqual(2, r.count)
        XCTAssertEqual(3, r.unicodeScalars.count)
        XCTAssertEqual(3, r.utf16.count)
        XCTAssertEqual(4, r.utf8.count)

        // slicing half way through the combining character rounds
        // down to the nearest unicode scalar, leaving the subrope
        // degenerate.
        let subrope = r[r.utf8.index(at: 2)...]

        XCTAssertEqual(2, subrope.count)
        XCTAssertEqual(2, subrope.unicodeScalars.count)
        XCTAssertEqual(2, subrope.utf16.count)
        XCTAssertEqual(3, subrope.utf8.count)

        XCTAssertEqual("\u{0301}b", String(subrope))
    }

    func testReplaceSubrangeFullRange() {
        var r = Rope("abc")
        r.replaceSubrange(r.startIndex..<r.endIndex, with: "def")
        XCTAssertEqual("def", String(r))
    }

    func testReplaceSubrangePrefix() {
        var r = Rope("Hello, world!")
        r.replaceSubrange(r.startIndex..<r.index(r.startIndex, offsetBy: 5), with: "Goodbye")
        XCTAssertEqual("Goodbye, world!", String(r))
    }

    func testReplaceSubrangeSuffix() {
        var r = Rope("Hello, world!")
        r.replaceSubrange(r.index(r.startIndex, offsetBy: 7)..<r.endIndex, with: "Moon?")
        XCTAssertEqual("Hello, Moon?", String(r))
    }

    func testReplaceSubrangeInternal() {
        var r = Rope("Hello, world!")
        r.replaceSubrange(r.index(r.startIndex, offsetBy: 7)..<r.index(r.endIndex, offsetBy: -1), with: "Earth")
        XCTAssertEqual("Hello, Earth!", String(r))
    }

    func testReplaceSubrangeVeryLong() {
        let original = String(repeating: "a", count: 1_000_000)
        let snapshot = Rope(original)
        var r = snapshot
        let start = r.index(r.startIndex, offsetBy: 40_000)
        let end = r.index(r.startIndex, offsetBy: 750_000)

        r.replaceSubrange(start..<end, with: String(repeating: "b", count: 710_000))
        XCTAssertEqual(1_000_000, r.count)

        // use XCTAssert rather than XCTAssertEqual because Xcode chokes on showing an error
        // message that's ~1,000,000 characters long.
        XCTAssert(String(repeating: "a", count: 40_000) + String(repeating: "b", count: 710_000) + String(repeating: "a", count: 250_000) == String(r), "not equal")
        XCTAssert(String(snapshot) == original, "replacement changed the snapshot")
    }

    func testReplaceSubrangeOnUnicodeScalarBoundary() {
        var r = Rope("a\u{0301}b") // "áb"
        let start = r.unicodeScalars.index(r.startIndex, offsetBy: 1)
        let end = r.unicodeScalars.index(r.startIndex, offsetBy: 2)
        XCTAssertEqual(start.position..<end.position, 1..<3)

        r.replaceSubrange(start..<end, with: "")
        XCTAssertEqual("ab", String(r))
    }

    func testReplaceSubrangeOnUTF8BoundaryShouldRoundDownToUnicodeScalar() {
        var r = Rope("a\u{0301}b") // "áb"
        let start = r.utf8.index(r.startIndex, offsetBy: 1)
        let end = r.utf8.index(r.startIndex, offsetBy: 2)
        XCTAssertEqual(start.position..<end.position, 1..<2)

        r.replaceSubrange(start..<end, with: "")
        XCTAssertEqual("a\u{0301}b", String(r))
    }

    func testAppendContentsOfInPlace() {
        var r = Rope("abc")
        r.append(contentsOf: "def")
        XCTAssertEqual("abcdef", String(r))
        XCTAssert(r.root.isUnique())

        #if DEBUG
        XCTAssertEqual(0, r.root.copyCount)
        #endif
    }

    func testAppendContentsOfCOW() {
        var r1 = Rope("abc")

        XCTAssert(r1.root.isUnique())

        var r2 = r1

        XCTAssertFalse(r1.root.isUnique())
        XCTAssertFalse(r2.root.isUnique())

        r1.append(contentsOf: "def")
        XCTAssertEqual("abcdef", String(r1))
        XCTAssertEqual("abc", String(r2))

        XCTAssert(r1.root.isUnique())
        XCTAssert(r2.root.isUnique())

        #if DEBUG
        XCTAssertEqual(1, r1.root.copyCount)
        #endif
    }

    func testAppendInPlace() {
        var r = Rope("abc")
        r.append("def")
        XCTAssertEqual("abcdef", String(r))
        XCTAssert(r.root.isUnique())
    }

    func testAppendCOW() {
        var r1 = Rope("abc")

        XCTAssert(r1.root.isUnique())

        var r2 = r1

        XCTAssertFalse(r1.root.isUnique())
        XCTAssertFalse(r2.root.isUnique())

        r1.append("def")
        XCTAssertEqual("abcdef", String(r1))
        XCTAssertEqual("abc", String(r2))

        XCTAssert(r1.root.isUnique())
        XCTAssert(r2.root.isUnique())
    }

    // MARK: - Summarization

    func testSummarizeASCII() {
        var r = Rope("foo\nbar\nbaz")

        XCTAssertEqual(11, r.root.count)
        XCTAssertEqual(11, r.root.summary.utf16)
        XCTAssertEqual(11, r.root.summary.scalars)
        XCTAssertEqual(11, r.root.summary.leadingChars)
        XCTAssertEqual(2, r.root.summary.newlines)

        var i = r.utf8.index(at: 5)
        r.insert(contentsOf: "e", at: i)
        XCTAssertEqual("foo\nbear\nbaz", String(r))

        XCTAssertEqual(12, r.root.count)
        XCTAssertEqual(12, r.root.summary.utf16)
        XCTAssertEqual(12, r.root.summary.scalars)
        XCTAssertEqual(12, r.root.summary.leadingChars)
        XCTAssertEqual(2, r.root.summary.newlines)

        i = r.utf8.index(at: 3)
        r.remove(at: i)
        XCTAssertEqual("foobear\nbaz", String(r))

        XCTAssertEqual(11, r.root.count)
        XCTAssertEqual(11, r.root.summary.utf16)
        XCTAssertEqual(11, r.root.summary.scalars)
        XCTAssertEqual(11, r.root.summary.leadingChars)
        XCTAssertEqual(1, r.root.summary.newlines)
    }

    func testSummarizeASCIISplit() {
        let s = "foo\n"
        // 1028 is the smallest multiple of 4 greater than Chunk.maxSize
        assert(1028 % s.utf8.count == 0)

        var r = Rope(String(repeating: s, count: 257))
        XCTAssertEqual(1028, r.root.count)
        XCTAssertEqual(1028, r.root.summary.utf16)
        XCTAssertEqual(1028, r.root.summary.scalars)
        XCTAssertEqual(1028, r.root.summary.leadingChars)
        XCTAssertEqual(257, r.root.summary.newlines)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        // This is somewhat brittle. We're assuming that when the split happens
        // the first child ends up with 516 bytes and the second child ends up
        // with 512. We'll see how long this holds.
        //
        // The split happens after the last newline in the first child.

        XCTAssertEqual(516, r.root.children[0].count)
        XCTAssertEqual(516, r.root.children[0].summary.utf16)
        XCTAssertEqual(516, r.root.children[0].summary.scalars)
        XCTAssertEqual(516, r.root.children[0].summary.leadingChars)
        XCTAssertEqual(129, r.root.children[0].summary.newlines)

        XCTAssertEqual(512, r.root.children[1].count)
        XCTAssertEqual(512, r.root.children[1].summary.utf16)
        XCTAssertEqual(512, r.root.children[1].summary.scalars)
        XCTAssertEqual(512, r.root.children[1].summary.leadingChars)
        XCTAssertEqual(128, r.root.children[1].summary.newlines)

        let i = r.utf8.index(at: 511)
        r.insert(contentsOf: "e", at: i)
        // counts of the root node are incremented by 1
        XCTAssertEqual(1029, r.root.count)
        XCTAssertEqual(1029, r.root.summary.utf16)
        XCTAssertEqual(1029, r.root.summary.leadingChars)
        XCTAssertEqual(257, r.root.summary.newlines)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        // children[0] now has one more byte than it used to
        XCTAssertEqual(517, r.root.children[0].count)
        XCTAssertEqual(517, r.root.children[0].summary.utf16)
        XCTAssertEqual(517, r.root.children[0].summary.scalars)
        XCTAssertEqual(517, r.root.children[0].summary.leadingChars)
        XCTAssertEqual(129, r.root.children[0].summary.newlines)

        // children[1] remains the same
        XCTAssertEqual(512, r.root.children[1].count)
        XCTAssertEqual(512, r.root.children[1].summary.utf16)
        XCTAssertEqual(512, r.root.children[1].summary.scalars)
        XCTAssertEqual(512, r.root.children[1].summary.leadingChars)
        XCTAssertEqual(128, r.root.children[1].summary.newlines)
    }

    func testSplitAfterNewlineAtStartOfSplitWindow() {
        // A split after a newline at offset minSize-1 is the earliest split that keeps
        // minSize bytes or more in the first chunk.
        let a = String(repeating: "a", count: Chunk.minSize - 1)
        let b = String(repeating: "b", count: Chunk.maxSize + 1 - Chunk.minSize)
        let r = Rope(a + "\n" + b)

        XCTAssertEqual(2, r.root.children.count)
        XCTAssertEqual(a + "\n", r.root.children[0].leaf.string)
        XCTAssertEqual(b, r.root.children[1].leaf.string)
    }

    func testSplitInsideMultiByteScalar() {
        // Put a 4-byte scalar at each position around the split window of a maxSize+1
        // byte string. Splits round down to a scalar boundary, and each chunk must still
        // have at least minSize bytes.
        let n = Chunk.maxSize + 1
        for i in (Chunk.minSize - 3)...(n - Chunk.minSize) {
            let s = String(repeating: "a", count: i) + "👋" + String(repeating: "b", count: n - i - 4)
            let r = Rope(s)

            XCTAssertEqual(2, r.root.children.count)
            XCTAssertGreaterThanOrEqual(r.root.children[0].count, Chunk.minSize, "scalar at \(i)")
            XCTAssertGreaterThanOrEqual(r.root.children[1].count, Chunk.minSize, "scalar at \(i)")
            XCTAssertEqual(s, String(r))
        }
    }

    func testSummarizeASCIIHuge() {
        var r = Rope(String(repeating: "foo\n", count: 200_000))
        XCTAssertEqual(800_000, r.root.count)
        XCTAssertEqual(800_000, r.root.summary.utf16)
        XCTAssertEqual(800_000, r.root.summary.scalars)
        XCTAssertEqual(800_000, r.root.summary.leadingChars)
        XCTAssertEqual(200_000, r.root.summary.newlines)

        let i = r.utf8.index(at: 400_000)
        r.insert(contentsOf: "e", at: i)
        XCTAssertEqual(String(repeating: "foo\n", count: 100_000) + "e" + String(repeating: "foo\n", count: 100_000), String(r))

        XCTAssertEqual(800_001, r.root.count)
        XCTAssertEqual(800_001, r.root.summary.utf16)
        XCTAssertEqual(800_001, r.root.summary.scalars)
        XCTAssertEqual(800_001, r.root.summary.leadingChars)
        XCTAssertEqual(200_000, r.root.summary.newlines)

        let j = r.utf8.index(at: 200_000)
        r.insert(contentsOf: "\n", at: j)
        XCTAssertEqual(800_002, r.root.count)
        XCTAssertEqual(800_002, r.root.summary.utf16)
        XCTAssertEqual(800_002, r.root.summary.scalars)
        XCTAssertEqual(800_002, r.root.summary.leadingChars)
        XCTAssertEqual(200_001, r.root.summary.newlines)
    }

    func testSummarizeCombiningCharacters() {
        var r = Rope("foo\u{0301}\nbar\nbaz") // "foó"
        XCTAssertEqual(11, r.count)
        XCTAssertEqual(12, r.unicodeScalars.count)
        XCTAssertEqual(12, r.utf16.count)
        XCTAssertEqual(13, r.utf8.count)
        XCTAssertEqual(3, r.lines.count)

        // this offset is in Characters, not UTF-8 code units or code points.
        // The "a" should be inserted after the "ó".

        let i = r.index(at: 3)
        r.insert(contentsOf: "a", at: i)
        XCTAssertEqual("foo\u{0301}a\nbar\nbaz", String(r)) // "foóa"

        XCTAssertEqual(12, r.count)
        XCTAssertEqual(13, r.unicodeScalars.count)
        XCTAssertEqual(13, r.utf16.count)
        XCTAssertEqual(14, r.utf8.count)
        XCTAssertEqual(3, r.lines.count)
    }

    func testRoundDownCombiningCharacters() {
        let r = Rope("foo\u{0301}") // "foó"
        XCTAssertEqual(3, r.count)
        XCTAssertEqual(4, r.unicodeScalars.count)
        XCTAssertEqual(4, r.utf16.count)
        XCTAssertEqual(5, r.utf8.count)

        var r0 = r
        var i = r0.utf8.index(at: 0)
        i = r0.utf8.index(at: 0)
        r0.insert(contentsOf: "a", at: i)
        XCTAssertEqual("afoo\u{0301}", String(r0)) // "afoó"
        XCTAssertEqual(4, r0.count)
        XCTAssertEqual(5, r0.unicodeScalars.count)
        XCTAssertEqual(5, r0.utf16.count)
        XCTAssertEqual(6, r0.utf8.count)

        var r1 = r
        i = r1.utf8.index(at: 1)
        r1.insert(contentsOf: "a", at: i)
        XCTAssertEqual("faoo\u{0301}", String(r1)) // "faóo"
        XCTAssertEqual(4, r1.count)
        XCTAssertEqual(5, r1.unicodeScalars.count)
        XCTAssertEqual(5, r1.utf16.count)
        XCTAssertEqual(6, r1.utf8.count)

        var r2 = r
        i = r2.utf8.index(at: 2)
        r2.insert(contentsOf: "a", at: i)
        XCTAssertEqual("foao\u{0301}", String(r2)) // "foaó"
        XCTAssertEqual(4, r2.count)
        XCTAssertEqual(5, r2.unicodeScalars.count)
        XCTAssertEqual(5, r2.utf16.count)
        XCTAssertEqual(6, r2.utf8.count)

        var r3 = r
        i = r3.utf8.index(at: 3)
        r3.insert(contentsOf: "a", at: i)
        XCTAssertEqual("foao\u{0301}", String(r2)) // "foaó"
        XCTAssertEqual(4, r3.count)
        XCTAssertEqual(5, r3.unicodeScalars.count)
        XCTAssertEqual(5, r3.utf16.count)
        XCTAssertEqual(6, r3.utf8.count)

        var r4 = r
        i = r4.utf8.index(at: 4)
        r4.insert(contentsOf: "a", at: i)
        XCTAssertEqual("foao\u{0301}", String(r2)) // "foaó"
        XCTAssertEqual(4, r4.count)
        XCTAssertEqual(5, r4.unicodeScalars.count)
        XCTAssertEqual(5, r4.utf16.count)
        XCTAssertEqual(6, r4.utf8.count)

        var r5 = r
        i = r5.utf8.index(at: 5)
        r5.insert(contentsOf: "a", at: i)
        XCTAssertEqual("foo\u{0301}a", String(r5)) // "foóa"
        XCTAssertEqual(4, r5.count)
        XCTAssertEqual(5, r5.unicodeScalars.count)
        XCTAssertEqual(5, r5.utf16.count)
        XCTAssertEqual(6, r5.utf8.count)
    }

    func testSummarizeCombiningCharactersAtChunkBoundary() {
        XCTAssertEqual(1024, Chunk.maxSize)

        var r = Rope(String(repeating: "a", count: 1000))

        XCTAssertEqual(1000, r.count)
        XCTAssertEqual(1000, r.unicodeScalars.count)
        XCTAssertEqual(1000, r.utf16.count)
        XCTAssertEqual(1000, r.utf8.count)

        XCTAssertEqual(0, r.root.height)

        XCTAssertEqual(0, r.root.leaf.prefixCount)

        // 'combining accute accent' + "b"*999
        r.append("\u{0301}" + String(repeating: "b", count: 999))

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // the last "a" in children[0] combine with the accent at
        // the beginning of children[1] to form a single character.
        XCTAssertEqual(1999, r.count)
        XCTAssertEqual(2000, r.unicodeScalars.count)
        XCTAssertEqual(2000, r.utf16.count)
        XCTAssertEqual(2001, r.utf8.count)

        XCTAssertEqual("a\u{0301}", r[999])
    }

    // Appending a Rope directly uses an optimized code path.
    func testSummarizeCombiningCharactersAppendRopeAtChunkBoundary() {
        XCTAssertEqual(1024, Chunk.maxSize)

        var r = Rope(String(repeating: "a", count: 1000))

        XCTAssertEqual(1000, r.count)
        XCTAssertEqual(1000, r.unicodeScalars.count)
        XCTAssertEqual(1000, r.utf16.count)
        XCTAssertEqual(1000, r.utf8.count)

        XCTAssertEqual(0, r.root.height)

        XCTAssertEqual(0, r.root.leaf.prefixCount)

        // 'combining accute accent' + "b"*999
        r.append(Rope("\u{0301}" + String(repeating: "b", count: 999)))

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // the last "a" in children[0] combine with the accent at
        // the beginning of children[1] to form a single character.
        XCTAssertEqual(1999, r.count)
        XCTAssertEqual(2000, r.unicodeScalars.count)
        XCTAssertEqual(2000, r.utf16.count)
        XCTAssertEqual(2001, r.utf8.count)

        XCTAssertEqual("a\u{0301}", r[999])
    }

    func testSummarizeCombiningCharactersReplaceSubrangeAtChunkBoundary() {
        XCTAssertEqual(1024, Chunk.maxSize)

        var r = Rope(String(repeating: "a", count: 1000))

        XCTAssertEqual(1000, r.count)
        XCTAssertEqual(1000, r.unicodeScalars.count)
        XCTAssertEqual(1000, r.utf16.count)
        XCTAssertEqual(1000, r.utf8.count)

        XCTAssertEqual(0, r.root.height)

        XCTAssertEqual(0, r.root.leaf.prefixCount)

        // 'combining accute accent' + "b"*999
        r.replaceSubrange(r.endIndex..<r.endIndex, with: Rope("\u{0301}" + String(repeating: "b", count: 999)))

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // the last "a" in children[0] combine with the accent at
        // the beginning of children[1] to form a single character.
        XCTAssertEqual(1999, r.count)
        XCTAssertEqual(2000, r.unicodeScalars.count)
        XCTAssertEqual(2000, r.utf16.count)
        XCTAssertEqual(2001, r.utf8.count)

        XCTAssertEqual("a\u{0301}", r[999])
    }


    func testSummarizeCombiningCharactersSplit() {
        let s = "e\u{0301}\n"
        // 1028 is the smallest multiple of 4 greater than Chunk.maxSize
        assert(1028 % s.utf8.count == 0)

        var r = Rope(String(repeating: s, count: 257))
        XCTAssertEqual(1028, r.root.count)          // utf8len("e") == utf8len("\n") == 1; utf8len("´") == 2, so 257 * 4
        XCTAssertEqual(771, r.root.summary.utf16)   // All codepoints are in the BMP, so no surrogate pairs. 3 codepoints/line.
        XCTAssertEqual(771, r.root.summary.scalars) // 3 scalars/line
        XCTAssertEqual(514, r.root.summary.leadingChars)   // 2 chars/line
        XCTAssertEqual(257, r.root.summary.newlines)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        // Again, this is brittle. The split may not happen at 516/512 bytes.
        // This split happens after the last newline in the first child.

        XCTAssertEqual(516, r.root.children[0].count)
        XCTAssertEqual(387, r.root.children[0].summary.utf16)   // "é\n"*129 => 3*129
        XCTAssertEqual(387, r.root.children[0].summary.scalars) // Same as above because all codepoints are in the BMP
        XCTAssertEqual(258, r.root.children[0].summary.leadingChars)   // "é\n"*129 => 2*129
        XCTAssertEqual(129, r.root.children[0].summary.newlines)

        XCTAssertEqual(512, r.root.children[1].count)
        XCTAssertEqual(384, r.root.children[1].summary.utf16)   // "é\n"*128 => 3*128
        XCTAssertEqual(384, r.root.children[1].summary.scalars) // Same as above because all codepoints are in the BMP
        XCTAssertEqual(256, r.root.children[1].summary.leadingChars)   // "é\n"*128 => 2*128
        XCTAssertEqual(128, r.root.children[1].summary.newlines)

        let i = r.utf8.index(at: 511)
        r.insert(contentsOf: "a\u{0301}", at: i)

        XCTAssertEqual(1031, r.root.count)           // added 3 bytes
        XCTAssertEqual(773, r.root.summary.utf16)    // 2 UTF-16 code units, with no surrogates
        XCTAssertEqual(773, r.root.summary.scalars)  // 2 scalars
        XCTAssertEqual(515, r.root.summary.leadingChars)    // 1 char
        XCTAssertEqual(257, r.root.summary.newlines) // no newlines

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(519, r.root.children[0].count)            // added 3 bytes
        XCTAssertEqual(389, r.root.children[0].summary.utf16)    // 2 UTF-16 code units, with no surrogates
        XCTAssertEqual(389, r.root.children[0].summary.scalars)  // 2 scalars
        XCTAssertEqual(259, r.root.children[0].summary.leadingChars)    // 1 char
        XCTAssertEqual(129, r.root.children[0].summary.newlines) // no newlines

        // children[1] remains the same
        XCTAssertEqual(512, r.root.children[1].count)
        XCTAssertEqual(384, r.root.children[1].summary.utf16)
        XCTAssertEqual(384, r.root.children[1].summary.scalars)
        XCTAssertEqual(256, r.root.children[1].summary.leadingChars)
        XCTAssertEqual(128, r.root.children[1].summary.newlines)
    }

    func testSummarizeCombiningCharactersHuge() {
        var r = Rope(String(repeating: "e\u{0301}\n", count: 200_000))
        XCTAssertEqual(800_000, r.root.count)            // 4 bytes/line
        XCTAssertEqual(600_000, r.root.summary.utf16)    // 3 UTF-16 code units/line
        XCTAssertEqual(600_000, r.root.summary.scalars)  // 3 scalars/line
        XCTAssertEqual(400_000, r.root.summary.leadingChars)    // 2 chars/line
        XCTAssertEqual(200_000, r.root.summary.newlines)

        let i = r.utf8.index(at: 400_000)
        r.insert(contentsOf: "a\u{0301}", at: i)
        XCTAssertEqual(String(repeating: "e\u{0301}\n", count: 100_000) + "a\u{0301}" + String(repeating: "e\u{0301}\n", count: 100_000), String(r))

        XCTAssertEqual(800_003, r.root.count)            // added 3 bytes
        XCTAssertEqual(600_002, r.root.summary.utf16)    // 2 UTF-16 code units, with no surrogates
        XCTAssertEqual(600_002, r.root.summary.scalars)  // 2 scalars
        XCTAssertEqual(400_001, r.root.summary.leadingChars)    // 1 char
        XCTAssertEqual(200_000, r.root.summary.newlines) // no newlines

        let j = r.utf8.index(at: 200_000)
        r.insert(contentsOf: "\n", at: j)
        XCTAssertEqual(800_004, r.root.count)            // added 1 byte
        XCTAssertEqual(600_003, r.root.summary.utf16)    // 1 UTF-16 code unit, with no surrogates
        XCTAssertEqual(600_003, r.root.summary.scalars)  // 1 scalar
        XCTAssertEqual(400_002, r.root.summary.leadingChars)    // 1 char
        XCTAssertEqual(200_001, r.root.summary.newlines) // 1 newline
    }

    func testSummarizeOutsideBMP() {
        var r = Rope("🙂🙂")

        XCTAssertEqual(8, r.root.count)
        XCTAssertEqual(4, r.root.summary.utf16)
        XCTAssertEqual(2, r.root.summary.scalars)
        XCTAssertEqual(2, r.root.summary.leadingChars)
        XCTAssertEqual(0, r.root.summary.newlines)

        var i = r.utf8.index(at: 4)
        r.insert(contentsOf: "🙁", at: i)
        XCTAssertEqual("🙂🙁🙂", String(r))

        XCTAssertEqual(12, r.root.count)
        XCTAssertEqual(6, r.root.summary.utf16)
        XCTAssertEqual(3, r.root.summary.scalars)
        XCTAssertEqual(3, r.root.summary.leadingChars)
        XCTAssertEqual(0, r.root.summary.newlines)

        // Inserting a character in the middle of a code point rounds down
        i = r.utf8.index(at: 6)
        r.insert(contentsOf: "👍", at: i)
        XCTAssertEqual("🙂👍🙁🙂", String(r))

        XCTAssertEqual(16, r.root.count)
        XCTAssertEqual(8, r.root.summary.utf16)
        XCTAssertEqual(4, r.root.summary.scalars)
        XCTAssertEqual(4, r.root.summary.leadingChars)
        XCTAssertEqual(0, r.root.summary.newlines)
    }

    func testSummarizeOutsideBMPSplit() {
        let s = "🙋" // U+1F64B HAPPY PERSON RAISING ONE HAND
        // 1028 is the smallest multiple of 4 greater than Chunk.maxSize
        assert(1028 % s.utf8.count == 0)

        var r = Rope(String(repeating: s, count: 257))
        XCTAssertEqual(1028, r.root.count)
        XCTAssertEqual(514, r.root.summary.utf16)
        XCTAssertEqual(257, r.root.summary.scalars)
        XCTAssertEqual(257, r.root.summary.leadingChars)
        XCTAssertEqual(0, r.root.summary.newlines)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        // This time, the split happens at 516/512 because there are
        // no newlines.

        XCTAssertEqual(516, r.root.children[0].count)
        XCTAssertEqual(258, r.root.children[0].summary.utf16)
        XCTAssertEqual(129, r.root.children[0].summary.scalars)
        XCTAssertEqual(129, r.root.children[0].summary.leadingChars)
        XCTAssertEqual(0, r.root.children[0].summary.newlines)

        XCTAssertEqual(512, r.root.children[1].count)
        XCTAssertEqual(256, r.root.children[1].summary.utf16)
        XCTAssertEqual(128, r.root.children[1].summary.scalars)
        XCTAssertEqual(128, r.root.children[1].summary.leadingChars)
        XCTAssertEqual(0, r.root.children[1].summary.newlines)

        let i = r.utf8.index(at: 516)
        r.insert(contentsOf: "🏻", at: i) // U+1F3FB EMOJI MODIFIER FITZPATRICK TYPE-1

        XCTAssertEqual(1032, r.root.count)          // added 4 bytes
        XCTAssertEqual(516, r.root.summary.utf16)   // 2 UTF-16 code units (one surrogate pair)
        XCTAssertEqual(258, r.root.summary.scalars) // 1 scalar
        XCTAssertEqual(257, r.root.summary.leadingChars)   // 0 chars (combined with previous)
        XCTAssertEqual(0, r.root.summary.newlines)  // 0 newlines

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(520, r.root.children[0].count)           // added 4 bytes
        XCTAssertEqual(260, r.root.children[0].summary.utf16)   // 2 UTF-16 code units (one surrogate pair)
        XCTAssertEqual(130, r.root.children[0].summary.scalars) // 1 scalar
        XCTAssertEqual(129, r.root.children[0].summary.leadingChars)   // 0 chars (combined with previous)
        XCTAssertEqual(0, r.root.children[0].summary.newlines)  // 0 newlines

        // children[1] remains the same
        XCTAssertEqual(512, r.root.children[1].count)
        XCTAssertEqual(256, r.root.children[1].summary.utf16)
        XCTAssertEqual(128, r.root.children[1].summary.scalars)
        XCTAssertEqual(128, r.root.children[1].summary.leadingChars)
        XCTAssertEqual(0, r.root.children[1].summary.newlines)
    }

    func testSummarizeOutsideBMPHuge() {
        var r = Rope(String(repeating: "🙋", count: 200_000))
        XCTAssertEqual(800_000, r.root.count)
        XCTAssertEqual(400_000, r.root.summary.utf16)
        XCTAssertEqual(200_000, r.root.summary.scalars)
        XCTAssertEqual(200_000, r.root.summary.leadingChars)
        XCTAssertEqual(0, r.root.summary.newlines)

        let i = r.utf8.index(at: 400_000)
        r.insert(contentsOf: "🏻", at: i) // U+1F3FB EMOJI MODIFIER FITZPATRICK TYPE-1
        XCTAssertEqual(String(repeating: "🙋", count: 99_999) + "🙋🏻" + String(repeating: "🙋", count: 100_000), String(r))

        XCTAssertEqual(800_004, r.root.count)           // added 4 bytes
        XCTAssertEqual(400_002, r.root.summary.utf16)   // 2 UTF-16 code units (one surrogate pair)
        XCTAssertEqual(200_001, r.root.summary.scalars) // 1 scalar
        XCTAssertEqual(200_000, r.root.summary.leadingChars)   // 0 chars (combined with previous)
        XCTAssertEqual(0, r.root.summary.newlines)      // 0 newlines
    }

    func testSummaryizeRegionalIndicators() {
        var r = Rope("🇺🇸🇺🇸🇺🇸🇺🇸🇺🇸") // 5 * [U+1F1FA REGIONAL INDICATOR SYMBOL LETTER U, U+1F1F8 REGIONAL INDICATOR SYMBOL LETTER S]
        XCTAssertEqual(5, r.count)
        XCTAssertEqual(10, r.unicodeScalars.count)
        XCTAssertEqual(20, r.utf16.count)
        XCTAssertEqual(40, r.utf8.count)
        XCTAssertEqual(1, r.lines.count)

        var i = r.utf8.index(at: 8)
        r.insert(contentsOf: "🇨🇦", at: i) // [U+1F1E8 REGIONAL INDICATOR SYMBOL LETTER C, U+1F1E6 REGIONAL INDICATOR SYMBOL LETTER A]
        XCTAssertEqual("🇺🇸🇨🇦🇺🇸🇺🇸🇺🇸🇺🇸", String(r))

        XCTAssertEqual(6, r.count)
        XCTAssertEqual(12, r.unicodeScalars.count)
        XCTAssertEqual(24, r.utf16.count)
        XCTAssertEqual(48, r.utf8.count)
        XCTAssertEqual(1, r.lines.count)

        i = r.utf8.index(at: 0)
        r.insert(contentsOf: "🇻", at: i) // U+1F1FB REGIONAL INDICATOR SYMBOL LETTER V
        XCTAssertEqual("🇻🇺🇸🇨🇦🇺🇸🇺🇸🇺🇸🇺🇸", String(r))

        XCTAssertEqual(7, r.count)
        XCTAssertEqual(13, r.unicodeScalars.count)
        XCTAssertEqual(26, r.utf16.count)
        XCTAssertEqual(52, r.utf8.count)
        XCTAssertEqual(1, r.lines.count)
    }

    func testConcatinateUpdatesGraphemeBreakState() {
        let r1 = Rope(String(repeating: "a", count: 1000))
        let r2 = Rope("\u{0301}" + String(repeating: "b", count: 999))

        XCTAssertEqual(0, r1.root.height)
        XCTAssertEqual(1000, r1.root.count)
        XCTAssertEqual(0, r1.root.leaf.prefixCount)

        XCTAssertEqual(0, r2.root.height)
        XCTAssertEqual(1001, r2.root.count) // "´" takes up two bytes
        XCTAssertEqual(0, r2.root.leaf.prefixCount)

        let r = r1 + r2

        XCTAssertEqual("a\u{0301}", r[999]) // U+0301 COMBINING ACUTE ACCENT
        
        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // Make sure r1 and r2 haven't changed
        XCTAssertEqual(0, r1.root.height)
        XCTAssertEqual(1000, r1.root.count)
        XCTAssertEqual(0, r1.root.leaf.prefixCount)

        XCTAssertEqual(0, r2.root.height)
        XCTAssertEqual(1001, r2.root.count) // "´" takes up two bytes
        XCTAssertEqual(0, r2.root.leaf.prefixCount)
    }

    // If you push a smaller tree followed by a bigger tree, builder concats them together
    // until we're pushing the smaller tree onto the stack. Make sure fixup happens here too.
    func testSmallFollowedByLargeRopeFixup() {
        let r1 = Rope(String(repeating: "a", count: 1000))
        let r2 = Rope("\u{0301}" + String(repeating: "b", count: 1999))

        XCTAssertEqual(0, r1.root.height)
        XCTAssertEqual(1000, r1.root.count)
        XCTAssertEqual(0, r1.root.leaf.prefixCount)

        XCTAssertEqual(1, r2.root.height)
        XCTAssertEqual(2, r2.root.children.count)
        XCTAssertEqual(0, r2.root.children[0].leaf.prefixCount)
        XCTAssertEqual(0, r2.root.children[1].leaf.prefixCount)

        XCTAssertEqual(2001, r2.utf8.count) // "´" takes up two bytes

        var b = BTreeBuilder<Rope>()
        b.push(r1.root)
        b.push(r2.root)
        let r = b.build()

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(3, r.root.children.count)
        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)
        XCTAssertEqual(0, r.root.children[2].leaf.prefixCount)

        XCTAssertEqual(3001, r.utf8.count) // "´" takes up two bytes
    }

    // MARK: - Index tests

    func testIndexBeforeAfterASCII() {
        let r = Rope("Hello, world!")

        XCTAssertEqual(0, r.startIndex.position)
        XCTAssertEqual(13, r.endIndex.position)

        let i = r.index(after: r.startIndex)

        XCTAssertEqual(1, i.position)
        XCTAssertEqual(0, r.index(before: i).position)

        let j = r.index(before: r.endIndex)

        XCTAssertEqual(12, j.position)
        XCTAssertEqual(13, r.index(after: j).position)
    }

    func testIndexOffsetByASCII() {
        let r = Rope("Hello, world!")

        let i = r.index(r.startIndex, offsetBy: 3)
        XCTAssertEqual(3, i.position)

        let j = r.index(i, offsetBy: -2)
        XCTAssertEqual(1, j.position)
    }

    func testIndexOffsetByLimitedByASCII() {
        let r = Rope("Hello, world!")

        let i = r.index(r.startIndex, offsetBy: 3, limitedBy: r.endIndex)
        XCTAssertEqual(3, i?.position)

        let j = r.index(r.startIndex, offsetBy: 30, limitedBy: r.endIndex)
        XCTAssertNil(j)
    }

    func testIndexAfterJoinedEmoji() {
        // [Man, ZWJ, Laptop, Man, ZWJ, Laptop]
        // UTF-16 count: 2*(2+1+2)
        // UTF-8 count: 2*(4+3+4)
        let r = Rope("👨‍💻🧑‍💻")

        XCTAssertEqual(2, r.count)
        XCTAssertEqual(6, r.unicodeScalars.count)
        XCTAssertEqual(10, r.utf16.count)
        XCTAssertEqual(22, r.utf8.count)

        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 0)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 1)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 2)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 3)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 4)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 5)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 6)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 7)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 8)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 9)).position)
        XCTAssertEqual(11, r.index(after: r.utf8.index(at: 10)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 11)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 12)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 13)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 14)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 15)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 16)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 17)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 18)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 19)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 20)).position)
        XCTAssertEqual(22, r.index(after: r.utf8.index(at: 21)).position)

        XCTAssertEqual(4, r.unicodeScalars.index(after: r.utf8.index(at: 0)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(after: r.utf8.index(at: 1)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(after: r.utf8.index(at: 2)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(after: r.utf8.index(at: 3)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(after: r.utf8.index(at: 4)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(after: r.utf8.index(at: 5)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(after: r.utf8.index(at: 6)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(after: r.utf8.index(at: 7)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(after: r.utf8.index(at: 8)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(after: r.utf8.index(at: 9)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(after: r.utf8.index(at: 10)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(after: r.utf8.index(at: 11)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(after: r.utf8.index(at: 12)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(after: r.utf8.index(at: 13)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(after: r.utf8.index(at: 14)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(after: r.utf8.index(at: 15)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(after: r.utf8.index(at: 16)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(after: r.utf8.index(at: 17)).position)
        XCTAssertEqual(22, r.unicodeScalars.index(after: r.utf8.index(at: 18)).position)
        XCTAssertEqual(22, r.unicodeScalars.index(after: r.utf8.index(at: 19)).position)
        XCTAssertEqual(22, r.unicodeScalars.index(after: r.utf8.index(at: 20)).position)
        XCTAssertEqual(22, r.unicodeScalars.index(after: r.utf8.index(at: 21)).position)

        XCTAssertEqual(1, r.utf8.index(after: r.utf8.index(at: 0)).position)
        XCTAssertEqual(2, r.utf8.index(after: r.utf8.index(at: 1)).position)
        XCTAssertEqual(3, r.utf8.index(after: r.utf8.index(at: 2)).position)
        XCTAssertEqual(4, r.utf8.index(after: r.utf8.index(at: 3)).position)
        XCTAssertEqual(5, r.utf8.index(after: r.utf8.index(at: 4)).position)
        XCTAssertEqual(6, r.utf8.index(after: r.utf8.index(at: 5)).position)
        XCTAssertEqual(7, r.utf8.index(after: r.utf8.index(at: 6)).position)
        XCTAssertEqual(8, r.utf8.index(after: r.utf8.index(at: 7)).position)
        XCTAssertEqual(9, r.utf8.index(after: r.utf8.index(at: 8)).position)
        XCTAssertEqual(10, r.utf8.index(after: r.utf8.index(at: 9)).position)
        XCTAssertEqual(11, r.utf8.index(after: r.utf8.index(at: 10)).position)
        XCTAssertEqual(12, r.utf8.index(after: r.utf8.index(at: 11)).position)
        XCTAssertEqual(13, r.utf8.index(after: r.utf8.index(at: 12)).position)
        XCTAssertEqual(14, r.utf8.index(after: r.utf8.index(at: 13)).position)
        XCTAssertEqual(15, r.utf8.index(after: r.utf8.index(at: 14)).position)
        XCTAssertEqual(16, r.utf8.index(after: r.utf8.index(at: 15)).position)
        XCTAssertEqual(17, r.utf8.index(after: r.utf8.index(at: 16)).position)
        XCTAssertEqual(18, r.utf8.index(after: r.utf8.index(at: 17)).position)
        XCTAssertEqual(19, r.utf8.index(after: r.utf8.index(at: 18)).position)
        XCTAssertEqual(20, r.utf8.index(after: r.utf8.index(at: 19)).position)
        XCTAssertEqual(21, r.utf8.index(after: r.utf8.index(at: 20)).position)
        XCTAssertEqual(22, r.utf8.index(after: r.utf8.index(at: 21)).position)
    }

    func testIndexBeforeJoinedEmoji() {
        // [Man, ZWJ, Laptop, Man, ZWJ, Laptop]
        // UTF-16 count: 2*(2+1+2)
        // UTF-8 count: 2*(4+3+4)
        let r = Rope("👨‍💻🧑‍💻")

        XCTAssertEqual(2, r.count)
        XCTAssertEqual(6, r.unicodeScalars.count)
        XCTAssertEqual(10, r.utf16.count)
        XCTAssertEqual(22, r.utf8.count)

        assertCrashes(r.index(before: r.utf8.index(at: 0)))
        assertCrashes(r.index(before: r.utf8.index(at: 10)))
        XCTAssertEqual(0, r.index(before: r.utf8.index(at: 11)).position)
        XCTAssertEqual(0, r.index(before: r.utf8.index(at: 21)).position)
        XCTAssertEqual(11, r.index(before: r.utf8.index(at: 22)).position)

        assertCrashes(r.unicodeScalars.index(before: r.utf8.index(at: 0)))
        assertCrashes(r.unicodeScalars.index(before: r.utf8.index(at: 3)))
        XCTAssertEqual(0, r.unicodeScalars.index(before: r.utf8.index(at: 4)).position)
        XCTAssertEqual(0, r.unicodeScalars.index(before: r.utf8.index(at: 6)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(before: r.utf8.index(at: 7)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(before: r.utf8.index(at: 10)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(before: r.utf8.index(at: 11)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(before: r.utf8.index(at: 14)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(before: r.utf8.index(at: 15)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(before: r.utf8.index(at: 17)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(before: r.utf8.index(at: 18)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(before: r.utf8.index(at: 21)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(before: r.utf8.index(at: 22)).position)

        assertCrashes(r.utf8.index(before: r.utf8.index(at: 0)))
        XCTAssertEqual(0, r.utf8.index(before: r.utf8.index(at: 1)).position)
        XCTAssertEqual(8, r.utf8.index(before: r.utf8.index(at: 9)).position)
        XCTAssertEqual(9, r.utf8.index(before: r.utf8.index(at: 10)).position)
        XCTAssertEqual(10, r.utf8.index(before: r.utf8.index(at: 11)).position)
        XCTAssertEqual(11, r.utf8.index(before: r.utf8.index(at: 12)).position)
        XCTAssertEqual(21, r.utf8.index(before: r.utf8.index(at: 22)).position)
    }

    func testIndexOffsetByNegativeJoinedEmoji() {
        // [Man, ZWJ, Laptop, Man, ZWJ, Laptop]
        // UTF-16 count: 2*(2+1+2)
        // UTF-8 count: 2*(4+3+4)
        let r = Rope("👨‍💻🧑‍💻")

        XCTAssertEqual(2, r.count)
        XCTAssertEqual(6, r.unicodeScalars.count)
        XCTAssertEqual(10, r.utf16.count)
        XCTAssertEqual(22, r.utf8.count)

        assertCrashes(r.index(r.utf8.index(at: 0), offsetBy: -1))
        assertCrashes(r.index(r.utf8.index(at: 10), offsetBy: -1))
        XCTAssertEqual(0, r.index(r.utf8.index(at: 11), offsetBy: -1).position)

        assertCrashes(r.index(r.utf8.index(at: 11), offsetBy: -2))
        assertCrashes(r.index(r.utf8.index(at: 21), offsetBy: -2))
        XCTAssertEqual(0, r.index(r.utf8.index(at: 22), offsetBy: -2).position)

        XCTAssertEqual(0, r.index(r.utf8.index(at: 11), offsetBy: -1).position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 21), offsetBy: -1).position)
        XCTAssertEqual(11, r.index(r.utf8.index(at: 22), offsetBy: -1).position)
        
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 0), offsetBy: -1))
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 3), offsetBy: -1))
        XCTAssertEqual(0, r.unicodeScalars.index(r.utf8.index(at: 4), offsetBy: -1).position)

        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 4), offsetBy: -2))
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 6), offsetBy: -2))
        XCTAssertEqual(0, r.unicodeScalars.index(r.utf8.index(at: 7), offsetBy: -2).position)

        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 7), offsetBy: -3))
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 10), offsetBy: -3))
        XCTAssertEqual(0, r.unicodeScalars.index(r.utf8.index(at: 11), offsetBy: -3).position)

        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 11), offsetBy: -4))
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 14), offsetBy: -4))
        XCTAssertEqual(0, r.unicodeScalars.index(r.utf8.index(at: 15), offsetBy: -4).position)

        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 15), offsetBy: -5))
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 17), offsetBy: -5))
        XCTAssertEqual(0, r.unicodeScalars.index(r.utf8.index(at: 18), offsetBy: -5).position)

        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 18), offsetBy: -6))
        assertCrashes(r.unicodeScalars.index(r.utf8.index(at: 21), offsetBy: -6))
        XCTAssertEqual(0, r.unicodeScalars.index(r.utf8.index(at: 22), offsetBy: -6).position)
    }

    func testIndexOffsetByLimitedByAccent() {
        let s = "é"
        let r = Rope(s)

        XCTAssertEqual(0, r.index(r.utf8.index(at: 0), offsetBy: 0, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 1), offsetBy: 0, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertEqual(2, r.index(r.utf8.index(at: 2), offsetBy: 0, limitedBy: r.utf8.index(at: 0))?.position)

        XCTAssertNil(r.index(r.utf8.index(at: 0), offsetBy: 1, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertEqual(2, r.index(r.utf8.index(at: 1), offsetBy: 1, limitedBy: r.utf8.index(at: 0))?.position)
        assertCrashes(r.index(r.utf8.index(at: 2), offsetBy: 1, limitedBy: r.utf8.index(at: 0))?.position)

        XCTAssertNil(r.index(r.utf8.index(at: 0), offsetBy: 1, limitedBy: r.utf8.index(at: 1))?.position)
        XCTAssertNil(r.index(r.utf8.index(at: 1), offsetBy: 1, limitedBy: r.utf8.index(at: 1))?.position)
        assertCrashes(r.index(r.utf8.index(at: 2), offsetBy: 1, limitedBy: r.utf8.index(at: 1))?.position)

        XCTAssertNil(r.index(r.utf8.index(at: 2), offsetBy: -1, limitedBy: r.utf8.index(at: 2))?.position)
        assertCrashes(r.index(r.utf8.index(at: 1), offsetBy: -1, limitedBy: r.utf8.index(at: 2))?.position)
        assertCrashes(r.index(r.utf8.index(at: 0), offsetBy: -1, limitedBy: r.utf8.index(at: 2))?.position)

        XCTAssertNil(r.index(r.utf8.index(at: 2), offsetBy: -1, limitedBy: r.utf8.index(at: 1))?.position)
        XCTAssertNil(r.index(r.utf8.index(at: 1), offsetBy: -1, limitedBy: r.utf8.index(at: 1))?.position)
        assertCrashes(r.index(r.utf8.index(at: 0), offsetBy: -1, limitedBy: r.utf8.index(at: 1))?.position)

        XCTAssertEqual(0, r.index(r.utf8.index(at: 2), offsetBy: -1, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertNil(r.index(r.utf8.index(at: 1), offsetBy: -1, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertNil(r.index(r.utf8.index(at: 0), offsetBy: -1, limitedBy: r.utf8.index(at: 0))?.position)
    }

    func testIndexOffsetByLimitedByEmoji() {
        let s = "😁😬"
        let r = Rope(s)

        // when distance == 0
        // a) limit doesn't apply
        // b) rounded down to nearest boundary
        XCTAssertEqual(0, r.index(r.utf8.index(at: 0), offsetBy: 0, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 1), offsetBy: 0, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 3), offsetBy: 0, limitedBy: r.utf8.index(at: 0))?.position)

        XCTAssertEqual(0, r.index(r.utf8.index(at: 0), offsetBy: 0, limitedBy: r.utf8.index(at: 2))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 1), offsetBy: 0, limitedBy: r.utf8.index(at: 2))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 3), offsetBy: 0, limitedBy: r.utf8.index(at: 2))?.position)

        XCTAssertEqual(0, r.index(r.utf8.index(at: 0), offsetBy: 0, limitedBy: r.utf8.index(at: 4))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 1), offsetBy: 0, limitedBy: r.utf8.index(at: 4))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 3), offsetBy: 0, limitedBy: r.utf8.index(at: 4))?.position)

        // when distance < 0
        // a) round down before going backwards
        // b) limit applies if limit <= i

        // limit <= i, so it applies
        // round down to 0 and then go left beyond limit -> nil
        XCTAssertNil(r.index(r.utf8.index(at: 0), offsetBy: -1, limitedBy: r.utf8.index(at: 0)))
        XCTAssertNil(r.index(r.utf8.index(at: 1), offsetBy: -1, limitedBy: r.utf8.index(at: 0)))
        XCTAssertNil(r.index(r.utf8.index(at: 3), offsetBy: -1, limitedBy: r.utf8.index(at: 0)))

        // limit > i, so limit doesn't apply
        assertCrashes(r.index(r.utf8.index(at: 1), offsetBy: -1, limitedBy: r.utf8.index(at: 2)))
        // limit == i, it applies
        XCTAssertNil(r.index(r.utf8.index(at: 2), offsetBy: -1, limitedBy: r.utf8.index(at: 2)))
        // limit < i, it applies
        XCTAssertNil(r.index(r.utf8.index(at: 3), offsetBy: -1, limitedBy: r.utf8.index(at: 2)))

        // limit < i, it applies
        // round down to 4, move left to 0, within the limit
        XCTAssertEqual(0, r.index(r.utf8.index(at: 4), offsetBy: -1, limitedBy: r.utf8.index(at: 0))?.position)
        XCTAssertEqual(0, r.index(r.utf8.index(at: 5), offsetBy: -1, limitedBy: r.utf8.index(at: 0))?.position)

        // limit < i, it applies
        // round down to 4, move left, but 0 is less than 1[utf8], so nil
        XCTAssertNil(r.index(r.utf8.index(at: 4), offsetBy: -1, limitedBy: r.utf8.index(at: 1)))
        XCTAssertNil(r.index(r.utf8.index(at: 5), offsetBy: -1, limitedBy: r.utf8.index(at: 1)))

        // when distance > 0
        // a) limit applies if limit >= i

        // limit > i, it applies
        // go right to 8[utf8], 8[utf8] == limit, therefore not-nil
        XCTAssertEqual(8, r.index(r.utf8.index(at: 4), offsetBy: 1, limitedBy: r.utf8.index(at: 8))?.position)
        XCTAssertEqual(8, r.index(r.utf8.index(at: 5), offsetBy: 1, limitedBy: r.utf8.index(at: 8))?.position)
        XCTAssertEqual(8, r.index(r.utf8.index(at: 7), offsetBy: 1, limitedBy: r.utf8.index(at: 8))?.position)

        // limit >= i, it applies
        // go right past endIndex, but we're limited to endIndex -> nil
        XCTAssertNil(r.index(r.utf8.index(at: 8), offsetBy: 1, limitedBy: r.utf8.index(at: 8)))


        // limit < i, it doesn't apply
        // next character after 5[utf8] == endIndex
        XCTAssertEqual(8, r.index(r.utf8.index(at: 5), offsetBy: 1, limitedBy: r.utf8.index(at: 4))?.position)

        // limit == i, it applies, 8[utf8] > limit (5[utf8]) -> nil
        XCTAssertNil(r.index(r.utf8.index(at: 5), offsetBy: 1, limitedBy: r.utf8.index(at: 5)))
        // limit > i, it applies, 8[utf8] > limit (6[utf8]) -> nil
        XCTAssertNil(r.index(r.utf8.index(at: 5), offsetBy: 1, limitedBy: r.utf8.index(at: 6)))

        // limit > i, it applies, 8[utf8] == limit, therefore not-nil
        XCTAssertEqual(8, r.index(r.utf8.index(at: 5), offsetBy: 1, limitedBy: r.utf8.index(at: 8))?.position)
    }

    func testIndexRoundingDownJoinedEmoji() {
        // [Man, ZWJ, Laptop, Man, ZWJ, Laptop]
        // UTF-16 count: 2*(2+1+2)
        // UTF-8 count: 2*(4+3+4)
        let r = Rope("👨‍💻🧑‍💻")

        XCTAssertEqual(2, r.count)
        XCTAssertEqual(6, r.unicodeScalars.count)
        XCTAssertEqual(10, r.utf16.count)
        XCTAssertEqual(22, r.utf8.count)

        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 0)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 1)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 2)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 3)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 4)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 5)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 6)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 7)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 8)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 9)).position)
        XCTAssertEqual(0, r.index(roundingDown: r.utf8.index(at: 10)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 11)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 12)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 13)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 14)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 15)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 16)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 17)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 18)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 19)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 20)).position)
        XCTAssertEqual(11, r.index(roundingDown: r.utf8.index(at: 21)).position)
        XCTAssertEqual(22, r.index(roundingDown: r.utf8.index(at: 22)).position)

        XCTAssertEqual(0, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 0)).position)
        XCTAssertEqual(0, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 1)).position)
        XCTAssertEqual(0, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 2)).position)
        XCTAssertEqual(0, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 3)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 4)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 5)).position)
        XCTAssertEqual(4, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 6)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 7)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 8)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 9)).position)
        XCTAssertEqual(7, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 10)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 11)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 12)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 13)).position)
        XCTAssertEqual(11, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 14)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 15)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 16)).position)
        XCTAssertEqual(15, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 17)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 18)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 19)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 20)).position)
        XCTAssertEqual(18, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 21)).position)
        XCTAssertEqual(22, r.unicodeScalars.index(roundingDown: r.utf8.index(at: 22)).position)

        XCTAssertEqual(0, r.utf8.index(roundingDown: r.utf8.index(at: 0)).position)
        XCTAssertEqual(1, r.utf8.index(roundingDown: r.utf8.index(at: 1)).position)
        XCTAssertEqual(2, r.utf8.index(roundingDown: r.utf8.index(at: 2)).position)
        XCTAssertEqual(3, r.utf8.index(roundingDown: r.utf8.index(at: 3)).position)
        XCTAssertEqual(4, r.utf8.index(roundingDown: r.utf8.index(at: 4)).position)
        XCTAssertEqual(5, r.utf8.index(roundingDown: r.utf8.index(at: 5)).position)
        XCTAssertEqual(6, r.utf8.index(roundingDown: r.utf8.index(at: 6)).position)
        XCTAssertEqual(7, r.utf8.index(roundingDown: r.utf8.index(at: 7)).position)
        XCTAssertEqual(8, r.utf8.index(roundingDown: r.utf8.index(at: 8)).position)
        XCTAssertEqual(9, r.utf8.index(roundingDown: r.utf8.index(at: 9)).position)
        XCTAssertEqual(10, r.utf8.index(roundingDown: r.utf8.index(at: 10)).position)
        XCTAssertEqual(11, r.utf8.index(roundingDown: r.utf8.index(at: 11)).position)
        XCTAssertEqual(12, r.utf8.index(roundingDown: r.utf8.index(at: 12)).position)
        XCTAssertEqual(13, r.utf8.index(roundingDown: r.utf8.index(at: 13)).position)
        XCTAssertEqual(14, r.utf8.index(roundingDown: r.utf8.index(at: 14)).position)
        XCTAssertEqual(15, r.utf8.index(roundingDown: r.utf8.index(at: 15)).position)
        XCTAssertEqual(16, r.utf8.index(roundingDown: r.utf8.index(at: 16)).position)
        XCTAssertEqual(17, r.utf8.index(roundingDown: r.utf8.index(at: 17)).position)
        XCTAssertEqual(18, r.utf8.index(roundingDown: r.utf8.index(at: 18)).position)
        XCTAssertEqual(19, r.utf8.index(roundingDown: r.utf8.index(at: 19)).position)
        XCTAssertEqual(20, r.utf8.index(roundingDown: r.utf8.index(at: 20)).position)
        XCTAssertEqual(21, r.utf8.index(roundingDown: r.utf8.index(at: 21)).position)
        XCTAssertEqual(22, r.utf8.index(roundingDown: r.utf8.index(at: 22)).position)
    }

    func testNextCharacterAtBoundaryWithoutCombining() {
        let s = String(repeating: "a", count: 1023) + String(repeating: "b", count: 1023)
        let r = Rope(s)

        let i = r.utf8.index(at: 1022)
        XCTAssertEqual(1023, r.index(after: i).position)
    }

    func testNextCharacterAtBoundaryWithCombining() {
        let s = String(repeating: "a", count: 1023) + "\u{0301}" + String(repeating: "b", count: 1021) // U+0301 COMBINING ACUTE ACCENT
        let r = Rope(s)

        XCTAssertEqual(r.root.children.count, 2)

        let i = r.utf8.index(at: 1022)
        XCTAssertEqual(1025, r.index(after: i).position)
    }

    func testPrevCharacterAtBoundaryWithoutCombining() {
        let s = String(repeating: "a", count: 1023) + String(repeating: "b", count: 1023)
        let r = Rope(s)

        var i = r.utf8.index(at: 1024)

        i = r.index(before: i)
        XCTAssertEqual(1023, i.position)

        i = r.index(before: i)
        XCTAssertEqual(1022, i.position)
    }

    func testPrevCharacterAtBoundaryWithCombining() {
        let s = String(repeating: "a", count: 1023) + "\u{0301}" + String(repeating: "b", count: 1022) // U+0301 COMBINING ACUTE ACCENT
        let r = Rope(s)

        let i = r.utf8.index(at: 1025)
        XCTAssertEqual(1022, r.index(before: i).position)
    }

    func testIndexOffsetByUTF16Surrogates() {
        var r = Rope("🙂")
        XCTAssertEqual(1, r.unicodeScalars.count)
        XCTAssertEqual(2, r.utf16.count)

        var i = r.utf16.index(r.startIndex, offsetBy: 1)
        XCTAssertEqual(r.startIndex, i)

        i = r.utf16.index(r.startIndex, offsetBy: 2)
        XCTAssertEqual(r.unicodeScalars.index(at: 1), i)

        r = Rope("🇺🇸")
        XCTAssertEqual(2, r.unicodeScalars.count)
        XCTAssertEqual(4, r.utf16.count)

        i = r.utf16.index(r.startIndex, offsetBy: 1)
        XCTAssertEqual(r.startIndex, i)

        i = r.utf16.index(r.startIndex, offsetBy: 2)
        XCTAssertEqual(r.unicodeScalars.index(at: 1), i)

        i = r.utf16.index(r.startIndex, offsetBy: 3)
        XCTAssertEqual(r.unicodeScalars.index(at: 1), i)

        i = r.utf16.index(r.startIndex, offsetBy: 4)
        XCTAssertEqual(r.unicodeScalars.index(at: 2), i)
    }

    // MARK: - Lines

    func testShortLines() {
        var r = Rope("foo\nbar\nbaz")

        XCTAssertEqual(3, r.lines.count)
        XCTAssertEqual("foo\n", r.lines[0])
        XCTAssertEqual("bar\n", r.lines[1])
        XCTAssertEqual("baz", r.lines[2])

        XCTAssertEqual(["foo\n", "bar\n", "baz"], Array(r.lines))

        r = Rope("foo\nbar\nbaz\n")

        XCTAssertEqual(4, r.lines.count)
        XCTAssertEqual("foo\n", r.lines[0])
        XCTAssertEqual("bar\n", r.lines[1])
        XCTAssertEqual("baz\n", r.lines[2])
        XCTAssertEqual("", r.lines[3])

        XCTAssertEqual(["foo\n", "bar\n", "baz\n", ""], Array(r.lines))
    }

    func testLongLines() {
        let a = String(repeating: "a", count: 2000) + "\n"
        let b = String(repeating: "b", count: 2000) + "\n"
        let c = String(repeating: "c", count: 2000)

        let r = Rope(a + b + c)

        XCTAssert(r.root.height > 0)

        XCTAssertEqual(0, r.lines.index(at: 0).position)
        XCTAssertEqual(2001, r.lines.index(at: 1).position)
        XCTAssertEqual(4002, r.lines.index(at: 2).position)
        XCTAssertEqual(6002, r.lines.index(at: 3).position)

        XCTAssertEqual(3, r.lines.count)
        XCTAssertEqual(a, String(r.lines[0]))
        XCTAssertEqual(b, String(r.lines[1]))
        XCTAssertEqual(c, String(r.lines[2]))

        XCTAssertEqual([a, b, c], Array(r.lines.map { String($0) }))
    }

    func testLinesCount() {
        var r = Rope("")
        XCTAssertEqual(r.lines.count, 1)

        r = Rope("foo")
        XCTAssertEqual(r.lines.count, 1)

        r = Rope("foo\n")
        XCTAssertEqual(r.lines.count, 2)

        r = Rope("foo\nbar")
        XCTAssertEqual(r.lines.count, 2)

        r = Rope("foo\nbar\n")
        XCTAssertEqual(r.lines.count, 3)
    }

    func testLinesIndexAt() {
        var r = Rope("")
        var i = r.lines.index(at: 0)
        XCTAssertEqual(r.index(at: 0), i)

        assertCrashes(r.lines.index(at: 1))

        r = Rope("foo")
        i = r.lines.index(at: 0)
        XCTAssertEqual(r.index(at: 0), i)

        i = r.lines.index(at: 1)
        XCTAssertEqual(r.index(at: 3), i)

        r = Rope("foo\n")
        i = r.lines.index(at: 0)
        XCTAssertEqual(r.index(at: 0), i)

        i = r.lines.index(at: 1)
        XCTAssertEqual(r.index(at: 4), i)
    }

    func testLinesIndexAfter() {
        var r = Rope("")
        assertCrashes(r.lines.index(after: r.index(at: 0)))

        r = Rope("foo")
        var i = r.lines.index(after: r.index(at: 0))
        XCTAssertEqual(r.index(at: 3), i)

        i = r.lines.index(after: r.index(at: 2))
        XCTAssertEqual(r.index(at: 3), i)

        assertCrashes(r.lines.index(after: r.index(at: 3)))

        r = Rope("foo\n")
        i = r.lines.index(after: r.index(at: 0))
        XCTAssertEqual(r.index(at: 4), i)

        i = r.lines.index(after: r.index(at: 3))
        XCTAssertEqual(r.index(at: 4), i)

        assertCrashes(r.lines.index(after: r.index(at: 4)))
    }

    func testLinesIndexBefore() {
        var r = Rope("")
        assertCrashes(r.lines.index(before: r.index(at: 0)))

        r = Rope("foo")

        var i = r.lines.index(before: r.index(at: 3))
        XCTAssertEqual(r.index(at: 0), i)
        assertCrashes(r.lines.index(before: r.index(at: 2)))

        r = Rope("foo\n")
        i = r.lines.index(before: r.index(at: 4))
        XCTAssertEqual(r.index(at: 0), i)

        assertCrashes(r.lines.index(before: r.index(at: 3)))
    }

    func testLinesIndexOffsetBy() {
        var r = Rope("")
        var i = r.lines.index(r.index(at: 0), offsetBy: 0)
        XCTAssertEqual(r.index(at: 0), i)

        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: 1))
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -1))

        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: 2))
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -2))

        r = Rope("foo")
        i = r.lines.index(r.index(at: 0), offsetBy: 0)
        XCTAssertEqual(r.index(at: 0), i)

        i = r.lines.index(r.index(at: 2), offsetBy: 0)
        XCTAssertEqual(r.index(at: 0), i)

        i = r.lines.index(r.index(at: 3), offsetBy: 0)
        XCTAssertEqual(r.index(at: 3), i)


        i = r.lines.index(r.index(at: 0), offsetBy: 1)
        XCTAssertEqual(r.index(at: 3), i)

        i = r.lines.index(r.index(at: 2), offsetBy: 1)
        XCTAssertEqual(r.index(at: 3), i)

        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: 1))

        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: 2))
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: 2))
        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: 2))

        i = r.lines.index(r.index(at: 3), offsetBy: -1)
        XCTAssertEqual(r.index(at: 0), i)

        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: -1))
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -2))

        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: -2))

        r = Rope("foo\n")
        i = r.lines.index(r.index(at: 0), offsetBy: 0)
        XCTAssertEqual(r.index(at: 0), i)

        i = r.lines.index(r.index(at: 3), offsetBy: 0)
        XCTAssertEqual(r.index(at: 0), i)

        i = r.lines.index(r.index(at: 4), offsetBy: 0)
        XCTAssertEqual(r.index(at: 4), i)


        i = r.lines.index(r.index(at: 0), offsetBy: 1)
        XCTAssertEqual(r.index(at: 4), i)

        i = r.lines.index(r.index(at: 3), offsetBy: 1)
        XCTAssertEqual(r.index(at: 4), i)

        assertCrashes(r.lines.index(r.index(at: 4), offsetBy: 1))

        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: 2))
        assertCrashes(r.lines.index(r.index(at: 4), offsetBy: 2))

        i = r.lines.index(r.index(at: 4), offsetBy: -1)
        XCTAssertEqual(r.index(at: 0), i)

        assertCrashes(r.lines.index(before: r.index(at: 3)))
    }

    func testLinesIndexOffsetByLimitedBy() {
        var r = Rope("")
        XCTAssertEqual(0, r.lines.index(r.index(at: 0), offsetBy: 0, limitedBy: r.index(at: 0))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 0)))
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 0)))
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 0)))
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: -2, limitedBy: r.index(at: 0)))


        r = Rope("fo")
        XCTAssertEqual(0, r.lines.index(r.index(at: 0), offsetBy: 0, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(0, r.lines.index(r.index(at: 1), offsetBy: 0, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(2, r.lines.index(r.index(at: 2), offsetBy: 0, limitedBy: r.index(at: 0))?.position)


        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(2, r.lines.index(r.index(at: 1), offsetBy: 1, limitedBy: r.index(at: 0))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: 1, limitedBy: r.index(at: 0))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 1))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: 1, limitedBy: r.index(at: 1))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: 1, limitedBy: r.index(at: 1))?.position)

        XCTAssertEqual(2, r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 2))?.position)
        XCTAssertEqual(2, r.lines.index(r.index(at: 1), offsetBy: 1, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: 1, limitedBy: r.index(at: 2))?.position)


        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -1, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 1), offsetBy: -1, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 2))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -1, limitedBy: r.index(at: 1))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: -1, limitedBy: r.index(at: 1))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 1))?.position)

        XCTAssertEqual(0, r.lines.index(r.index(at: 2), offsetBy: -1, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: -1, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 0))?.position)


        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 0))?.position)
        assertCrashes(r.lines.index(r.index(at: 1), offsetBy: 2, limitedBy: r.index(at: 0))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: 2, limitedBy: r.index(at: 0))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 1))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: 2, limitedBy: r.index(at: 1))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: 2, limitedBy: r.index(at: 1))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: 2, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: 2, limitedBy: r.index(at: 2))?.position)


        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -2, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 1), offsetBy: -2, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -2, limitedBy: r.index(at: 2))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -2, limitedBy: r.index(at: 1))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: -2, limitedBy: r.index(at: 1))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -2, limitedBy: r.index(at: 1))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -2, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 1), offsetBy: -2, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: -2, limitedBy: r.index(at: 0))?.position)



        r = Rope("fo\n")
        XCTAssertEqual(0, r.lines.index(r.index(at: 0), offsetBy: 0, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(0, r.lines.index(r.index(at: 2), offsetBy: 0, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(3, r.lines.index(r.index(at: 3), offsetBy: 0, limitedBy: r.index(at: 0))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(3, r.lines.index(r.index(at: 2), offsetBy: 1, limitedBy: r.index(at: 0))?.position)
        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: 1, limitedBy: r.index(at: 0))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: 1, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: 1, limitedBy: r.index(at: 2))?.position)

        XCTAssertEqual(3, r.lines.index(r.index(at: 0), offsetBy: 1, limitedBy: r.index(at: 3))?.position)
        XCTAssertEqual(3, r.lines.index(r.index(at: 2), offsetBy: 1, limitedBy: r.index(at: 3))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: 1, limitedBy: r.index(at: 3))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: -1, limitedBy: r.index(at: 3))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: -1, limitedBy: r.index(at: 3))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 3))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: -1, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -1, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 2))?.position)

        XCTAssertEqual(0, r.lines.index(r.index(at: 3), offsetBy: -1, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -1, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: -1, limitedBy: r.index(at: 0))?.position)


        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 0))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: 2, limitedBy: r.index(at: 0))?.position)
        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: 2, limitedBy: r.index(at: 0))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: 2, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 3), offsetBy: 2, limitedBy: r.index(at: 2))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: 2, limitedBy: r.index(at: 3))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: 2, limitedBy: r.index(at: 3))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: 2, limitedBy: r.index(at: 3))?.position)


        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: -2, limitedBy: r.index(at: 3))?.position)
        assertCrashes(r.lines.index(r.index(at: 2), offsetBy: -2, limitedBy: r.index(at: 3))?.position)
        assertCrashes(r.lines.index(r.index(at: 0), offsetBy: -2, limitedBy: r.index(at: 3))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: -2, limitedBy: r.index(at: 2))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -2, limitedBy: r.index(at: 2))?.position)
        assertCrashes(r.lines.index(r.index(at: 1), offsetBy: -2, limitedBy: r.index(at: 2))?.position)

        XCTAssertNil(r.lines.index(r.index(at: 3), offsetBy: -2, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 2), offsetBy: -2, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 0), offsetBy: -2, limitedBy: r.index(at: 0))?.position)


        r = Rope("foo\nbar\nbaz")
        XCTAssertEqual(8, r.lines.index(r.index(at: 4), offsetBy: 1, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(11, r.lines.index(r.index(at: 4), offsetBy: 2, limitedBy: r.index(at: 0))?.position)
        XCTAssertEqual(0, r.lines.index(r.index(at: 4), offsetBy: -1, limitedBy: r.index(at: 0))?.position)
        XCTAssertNil(r.lines.index(r.index(at: 4), offsetBy: -2, limitedBy: r.index(at: 0))?.position)
    }

    func testLinesDistance() {
        var r = Rope("fo")
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 0), to: r.index(at: 0)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 0), to: r.index(at: 1)))
        XCTAssertEqual(1, r.lines.distance(from: r.index(at: 0), to: r.index(at: 2)))

        XCTAssertEqual(1, r.lines.distance(from: r.index(at: 1), to: r.index(at: 2)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 2), to: r.index(at: 2)))

        XCTAssertEqual(-1, r.lines.distance(from: r.index(at: 2), to: r.index(at: 1)))
        XCTAssertEqual(-1, r.lines.distance(from: r.index(at: 2), to: r.index(at: 0)))
        XCTAssertEqual(-1, r.lines.distance(from: r.index(at: 2), to: r.index(at: 1)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 1), to: r.index(at: 0)))


        r = Rope("fo\n")
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 0), to: r.index(at: 0)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 0), to: r.index(at: 1)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 0), to: r.index(at: 2)))
        XCTAssertEqual(1, r.lines.distance(from: r.index(at: 0), to: r.index(at: 3)))

        XCTAssertEqual(1, r.lines.distance(from: r.index(at: 1), to: r.index(at: 3)))
        XCTAssertEqual(1, r.lines.distance(from: r.index(at: 2), to: r.index(at: 3)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 3), to: r.index(at: 3)))

        XCTAssertEqual(-1, r.lines.distance(from: r.index(at: 3), to: r.index(at: 2)))
        XCTAssertEqual(-1, r.lines.distance(from: r.index(at: 3), to: r.index(at: 1)))
        XCTAssertEqual(-1, r.lines.distance(from: r.index(at: 3), to: r.index(at: 0)))

        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 2), to: r.index(at: 1)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 2), to: r.index(at: 0)))
        XCTAssertEqual(0, r.lines.distance(from: r.index(at: 1), to: r.index(at: 0)))
    }

    func testLinesRoundingDown() {
        var r = Rope("")
        XCTAssertEqual(0, r.lines.index(roundingDown: r.index(at: 0)).position)

        r = Rope("foo")
        XCTAssertEqual(0, r.lines.index(roundingDown: r.index(at: 0)).position)
        XCTAssertEqual(0, r.lines.index(roundingDown: r.index(at: 1)).position)
        XCTAssertEqual(3, r.lines.index(roundingDown: r.index(at: 3)).position)

        r = Rope("foo\n")
        XCTAssertEqual(0, r.lines.index(roundingDown: r.index(at: 0)).position)
        XCTAssertEqual(0, r.lines.index(roundingDown: r.index(at: 3)).position)
        XCTAssertEqual(4, r.lines.index(roundingDown: r.index(at: 4)).position)
    }

    func testLineSlicing() {
        let r = Rope("foo\nbar")
        XCTAssertEqual(r.lines.count, 2)

        var slice = r.lines[r.index(at: 1)..<r.index(at: 6)]
        XCTAssertEqual(slice.count, 2)
        XCTAssertEqual(slice[0], "foo\n")
        XCTAssertEqual(slice[1], "")

        slice = r.lines[r.index(at:3)..<r.index(at: 6)]
        XCTAssertEqual(slice.count, 2)
        XCTAssertEqual(slice[0], "foo\n")
        XCTAssertEqual(slice[1], "")

        slice = r.lines[r.index(at: 4)..<r.index(at: 6)]
        XCTAssertEqual(slice.count, 1)
        XCTAssertEqual(slice[0], "")

        slice = r.lines[r.index(at: 6)..<r.index(at: 6)]
        XCTAssertEqual(slice.count, 1)
        XCTAssertEqual(slice[0], "")

        slice = r.lines[r.index(at: 7)..<r.index(at: 7)]
        XCTAssertEqual(slice.count, 1)
        XCTAssertEqual(slice[0], "")

        slice = r.lines[r.index(at: 0)..<r.index(at: 7)]
        XCTAssertEqual(slice.count, 2)
        XCTAssertEqual(slice[0], "foo\n")
        XCTAssertEqual(slice[1], "bar")

        slice = r.lines[r.index(at: 4)..<r.index(at: 7)]
        XCTAssertEqual(slice.count, 1)
        XCTAssertEqual(slice[0], "bar")
    }

    // MARK: - Subropes

    func testSubropeLinesIndexBefore() {
        let r = Rope("foo\nbar\n")

        // "oo\nba"
        var subrope = r[r.index(at: 1)..<r.index(at: 6)]

        assertCrashes(subrope.lines.index(before: subrope.index(at: 0)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 1)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 2)))

        var i = subrope.lines.index(before: subrope.index(at: 3))
        XCTAssertEqual(subrope.index(at: 0), i)

        i = subrope.lines.index(before: subrope.index(at: 4))
        XCTAssertEqual(subrope.index(at: 0), i)

        i = subrope.lines.index(before: subrope.index(at: 5))
        XCTAssertEqual(subrope.index(at: 3), i)

        // "oo\n"
        subrope = r[r.index(at: 1)..<r.index(at: 4)]

        assertCrashes(subrope.lines.index(before: subrope.index(at: 0)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 1)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 2)))

        i = subrope.lines.index(before: subrope.index(at: 3))
        XCTAssertEqual(subrope.index(at: 0), i)
    }

    func testSubropeLinesIndexBeforeSliceOnNewlineBoundary() {
        let r = Rope("f\noo\nbar\n")

        // "oo\nba"
        var subrope = r[r.index(at: 2)..<r.index(at: 7)]

        assertCrashes(subrope.lines.index(before: subrope.index(at: 0)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 1)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 2)))

        var i = subrope.lines.index(before: subrope.index(at: 3))
        XCTAssertEqual(subrope.index(at: 0), i)

        i = subrope.lines.index(before: subrope.index(at: 4))
        XCTAssertEqual(subrope.index(at: 0), i)

        i = subrope.lines.index(before: subrope.index(at: 5))
        XCTAssertEqual(subrope.index(at: 3), i)

        // "oo\n"
        subrope = r[r.index(at: 2)..<r.index(at: 5)]

        assertCrashes(subrope.lines.index(before: subrope.index(at: 0)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 1)))
        assertCrashes(subrope.lines.index(before: subrope.index(at: 2)))

        i = subrope.lines.index(before: subrope.index(at: 3))
        XCTAssertEqual(subrope.index(at: 0), i)
    }

    func testSubropeLinesIndexAfter() {
        let r = Rope("foo\nbar\n")

        // "oo\nba"
        var subrope = r[r.index(at: 1)..<r.index(at: 6)]

        var i = subrope.lines.index(after: subrope.index(at: 0))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 1))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 2))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 3))
        XCTAssertEqual(subrope.index(at: 5), i)

        i = subrope.lines.index(after: subrope.index(at: 4))
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(after: subrope.index(at: 5)))

        // "oo\n"
        subrope = r[r.index(at: 1)..<r.index(at: 4)]

        i = subrope.lines.index(after: subrope.index(at: 0))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 1))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 2))
        XCTAssertEqual(subrope.index(at: 3), i)

        assertCrashes(subrope.lines.index(after: subrope.index(at: 3)))
    }

    func testSubropeLinesIndexAfterSliceOnNewlineBoundary() {
        let r = Rope("f\noo\nbar\n")

        // "oo\nba"
        var subrope = r[r.index(at: 2)..<r.index(at: 7)]

        var i = subrope.lines.index(after: subrope.index(at: 0))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 1))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 2))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 3))
        XCTAssertEqual(subrope.index(at: 5), i)

        i = subrope.lines.index(after: subrope.index(at: 4))
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(after: subrope.index(at: 5)))

        // "oo\n"
        subrope = r[r.index(at: 2)..<r.index(at: 5)]

        i = subrope.lines.index(after: subrope.index(at: 0))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 1))
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(after: subrope.index(at: 2))
        XCTAssertEqual(subrope.index(at: 3), i)

        assertCrashes(subrope.lines.index(after: subrope.index(at: 3)))
    }

    func testSubropeLinesIndexOffsetBy() {
        let r = Rope("foo\nbar")

        // "oo\nba"
        let subrope = r[r.index(at: 1)..<r.index(at: 6)]

        var i = subrope.lines.index(subrope.index(at: 0), offsetBy: 0)
        XCTAssertEqual(subrope.index(at: 0), i)

        i = subrope.lines.index(subrope.index(at: 0), offsetBy: 1)
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(subrope.index(at: 0), offsetBy: 2)
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 0), offsetBy: 3))


        i = subrope.lines.index(subrope.index(at: 2), offsetBy: 0)
        XCTAssertEqual(subrope.index(at: 0), i)

        i = subrope.lines.index(subrope.index(at: 2), offsetBy: 1)
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(subrope.index(at: 2), offsetBy: 2)
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 2), offsetBy: 3))


        i = subrope.lines.index(subrope.index(at: 3), offsetBy: 0)
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(subrope.index(at: 3), offsetBy: 1)
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 3), offsetBy: 2))


        i = subrope.lines.index(subrope.index(at: 4), offsetBy: 0)
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(subrope.index(at: 4), offsetBy: 1)
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 4), offsetBy: 2))
        

        i = subrope.lines.index(subrope.index(at: 5), offsetBy: 0)
        XCTAssertEqual(subrope.index(at: 5), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 5), offsetBy: 1))


        i = subrope.lines.index(subrope.index(at: 5), offsetBy: -1)
        XCTAssertEqual(subrope.index(at: 3), i)

        i = subrope.lines.index(subrope.index(at: 5), offsetBy: -2)
        XCTAssertEqual(subrope.index(at: 0), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 5), offsetBy: -3))


        i = subrope.lines.index(subrope.index(at: 4), offsetBy: -1)
        XCTAssertEqual(subrope.index(at: 0), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 4), offsetBy: -2))

        i = subrope.lines.index(subrope.index(at: 3), offsetBy: -1)
        XCTAssertEqual(subrope.index(at: 0), i)

        assertCrashes(subrope.lines.index(subrope.index(at: 3), offsetBy: -2))

        assertCrashes(subrope.lines.index(subrope.index(at: 2), offsetBy: -1))
    }

    func testSubropeLineSlicing() {
        let r = Rope("foo\nbar")

        var subrope = r[r.index(at: 1)..<r.index(at: 6)]
        XCTAssertEqual(subrope.count, 5)
        XCTAssertEqual(subrope.lines.count, 2)
        XCTAssertEqual(subrope.lines[0], "oo\n")
        XCTAssertEqual(subrope.lines[1], "ba")

        subrope = r[r.index(at:3)..<r.index(at: 6)]
        XCTAssertEqual(subrope.count, 3)
        XCTAssertEqual(subrope.lines.count, 2)
        XCTAssertEqual(subrope.lines[0], "\n")
        XCTAssertEqual(subrope.lines[1], "ba")

        subrope = r[r.index(at: 4)..<r.index(at: 6)]
        XCTAssertEqual(subrope.count, 2)
        XCTAssertEqual(subrope.lines.count, 1)
        XCTAssertEqual(subrope.lines[0], "ba")

        subrope = r[r.index(at: 6)..<r.index(at: 6)]
        XCTAssertEqual(subrope.count, 0)
        XCTAssertEqual(subrope.lines.count, 1)
        XCTAssertEqual(subrope.lines[0], "")

        subrope = r[r.index(at: 7)..<r.index(at: 7)]
        XCTAssertEqual(subrope.count, 0)
        XCTAssertEqual(subrope.lines.count, 1)
        XCTAssertEqual(subrope.lines[0], "")

        subrope = r[r.index(at: 7)..<r.lines.endIndex]
        XCTAssertEqual(subrope.count, 0)
        XCTAssertEqual(subrope.lines.count, 1)
        XCTAssertEqual(subrope.lines[0], "")
    }

    func testSliceSubropeOnUTF8BoundaryProducesScalarAlignedDegenerateSubrope() {
        let r = Rope("aa\u{0301}b")
        let subrope = r[r.index(at: 1)...]

        // slicing half way through the combining character rounds
        // down to the nearest unicode scalar, leaving the subrope
        // degenerate.
        let subrope2 = subrope[subrope.utf8.index(at: 2)...]

        XCTAssertEqual(2, subrope2.count)
        XCTAssertEqual(2, subrope2.unicodeScalars.count)
        XCTAssertEqual(2, subrope2.utf16.count)
        XCTAssertEqual(3, subrope2.utf8.count)

        XCTAssertEqual("\u{0301}b", String(subrope2))
    }

    func testInitializeStringFromSubrope() {
        let r = Rope(String(repeating: "abc", count: 1000))
        XCTAssertEqual(r.count, 3000)
        XCTAssertEqual(3, r.root.leafCount)
        XCTAssertEqual(1024, r.root.children[0].count)
        XCTAssertEqual(1024, r.root.children[1].count)
        XCTAssertEqual(952, r.root.children[2].count)
        
        // Slice within a single chunk
        var subrope = r[r.index(at: 50)..<r.index(at: 100)]
        var s = String(subrope)
        
        XCTAssertEqual(50, s.count)
        XCTAssertEqual("c" + String(repeating: "abc", count: 16) + "a", s)

        // Slice the latter part of chunk 0 and the first part of chunk 1
        subrope = r[r.index(at: 500)..<r.index(at: 2000)]
        s = String(subrope)

        XCTAssertEqual(1500, s.count)
        XCTAssertEqual("c" + String(repeating: "abc", count: 499) + "ab", s)

        // Slice the entirety of chunks 1 and 2
        subrope = r[r.index(at: 1024)..<r.index(at: 3000)]
        s = String(subrope)

        XCTAssertEqual(1976, s.count)
        XCTAssertEqual("bc" + String(repeating: "abc", count: 658), s)

        // Slice the whole Rope
        subrope = r[r.index(at: 0)..<r.index(at: 3000)]
        s = String(subrope)

        XCTAssertEqual(3000, s.count)
        XCTAssertEqual(String(repeating: "abc", count: 1000), s)
    }

    // MARK: - Deltas

    func testDeltaSummarizeCombiningCharactersAtChunkBoundary() {
        XCTAssertEqual(1024, Chunk.maxSize)

        var r = Rope(String(repeating: "a", count: 1000))

        XCTAssertEqual(1000, r.count)
        XCTAssertEqual(1000, r.unicodeScalars.count)
        XCTAssertEqual(1000, r.utf16.count)
        XCTAssertEqual(1000, r.utf8.count)

        XCTAssertEqual(0, r.root.height)

        XCTAssertEqual(0, r.root.leaf.prefixCount)

        // 'combining accute accent' + "b"*999
        let r2 = Rope("\u{0301}" + String(repeating: "b", count: 999))

        var b = BTreeDeltaBuilder<Rope>(r.root.count)
        b.replaceSubrange(r.root.count..<r.root.count, with: r2)
        let delta = b.build()

        r = r.applying(delta: delta)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // the last "a" in children[0] combine with the accent at
        // the beginning of children[1] to form a single character.
        XCTAssertEqual(1999, r.count)
        XCTAssertEqual(2000, r.unicodeScalars.count)
        XCTAssertEqual(2000, r.utf16.count)
        XCTAssertEqual(2001, r.utf8.count)

        XCTAssertEqual("a\u{0301}", r[999])
    }

    func testDeltaSliceCombiningCharactersAtChunkBoundary() {
        XCTAssertEqual(1024, Chunk.maxSize)

        var r = Rope(String(repeating: "a", count: 1000))
        r.append("\u{0301}" + String(repeating: "b", count: 999))

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)

        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1001, r.root.children[1].count) // "´" takes up two bytes

        XCTAssertEqual(0, r.root.children[0].leaf.prefixCount)
        XCTAssertEqual(2, r.root.children[1].leaf.prefixCount)

        // the last "a" in children[0] combine with the accent at
        // the beginning of children[1] to form a single character.
        XCTAssertEqual(1999, r.count)
        XCTAssertEqual(2000, r.unicodeScalars.count)
        XCTAssertEqual(2000, r.utf16.count)
        XCTAssertEqual(2001, r.utf8.count)

        var b = BTreeDeltaBuilder<Rope>(r.root.count)
        b.replaceSubrange(0..<999, with: "")
        b.replaceSubrange(1002..<r.root.count, with: "")
        let delta = b.build()

        let r2 = r.applying(delta: delta)

        XCTAssertEqual(0, r2.root.height)

        XCTAssertEqual(1, r2.count)
        XCTAssertEqual(2, r2.unicodeScalars.count)
        XCTAssertEqual(2, r2.utf16.count)
        XCTAssertEqual(3, r2.utf8.count)

        XCTAssertEqual("a\u{0301}", String(r2))
    }

    func testDeltaReplaceSubrangeOnUnicodeScalarBoundary() {
        var r = Rope("a\u{0301}b") // "áb"

        var b = BTreeDeltaBuilder<Rope>(r.root.count)
        b.replaceSubrange(1..<3, with: "")
        let delta = b.build()

        r = r.applying(delta: delta)
        XCTAssertEqual("ab", String(r))
    }

    // MARK: - CharacterMetric

    func testCharacterMetricConversions() {
        let r = Rope(repeating: "e", count: 1000) + Rope(repeating: "\u{0301}", count: 500) + Rope(repeating: "\u{0301}", count: 500)
        XCTAssertEqual(r.count, 1000)
        XCTAssertEqual(r.utf8.count, 3000)

        XCTAssertEqual(r.root.height, 1)
        XCTAssertEqual(r.root.children.count, 3)

        let middle = r.root.children[1].leaf

        XCTAssertEqual(1000, middle.count)

        XCTAssertEqual(0, Rope.CharacterMetric().convertToMeasuredUnits(1000, in: middle, edge: .leading))
        XCTAssertEqual(0, Rope.CharacterMetric().convertToBaseUnits(0, in: middle, edge: .leading))

        XCTAssertEqual(0, Rope.CharacterMetric().convertToMeasuredUnits(1000, in: middle, edge: .trailing))
        XCTAssertEqual(1000, Rope.CharacterMetric().convertToBaseUnits(0, in: middle, edge: .trailing))

        let last = r.root.children[2].leaf

        XCTAssertEqual(1000, last.count)

        XCTAssertEqual(0, Rope.CharacterMetric().convertToMeasuredUnits(1000, in: last, edge: .leading))
        XCTAssertEqual(0, Rope.CharacterMetric().convertToBaseUnits(0, in: last, edge: .leading))

        XCTAssertEqual(1, Rope.CharacterMetric().convertToMeasuredUnits(1000, in: last, edge: .trailing))
        XCTAssertEqual(1000, Rope.CharacterMetric().convertToBaseUnits(0, in: last, edge: .trailing))
        XCTAssertEqual(1000, Rope.CharacterMetric().convertToBaseUnits(1, in: last, edge: .trailing))
    }

    func testConversionWithCharacterMetric() {
        let r = Rope(repeating: "e", count: 1000) + Rope(repeating: "\u{0301}", count: 500) + Rope(repeating: "\u{0301}", count: 500)

        XCTAssertEqual(0, r.root.convert(1, from: .characters, edge: .leading, to: .utf8, edge: .trailing))
        XCTAssertEqual(1, r.root.convert(2, from: .characters, edge: .leading, to: .utf8, edge: .trailing))
        XCTAssertEqual(999, r.root.convert(1000, from: .characters, edge: .leading, to: .utf8, edge: .trailing))

        XCTAssertEqual(0, r.root.convert(0, from: .characters, edge: .trailing, to: .utf8, edge: .trailing))
        XCTAssertEqual(1, r.root.convert(1, from: .characters, edge: .trailing, to: .utf8, edge: .trailing))
        XCTAssertEqual(3000, r.root.convert(1000, from: .characters, edge: .trailing, to: .utf8, edge: .trailing))

        XCTAssertEqual(1000, r.root.convert(1998, from: .utf8, edge: .trailing, to: .characters, edge: .leading))
        XCTAssertEqual(1000, r.root.convert(1999, from: .utf8, edge: .trailing, to: .characters, edge: .leading))
        XCTAssertEqual(1000, r.root.convert(2000, from: .utf8, edge: .trailing, to: .characters, edge: .leading))
        XCTAssertEqual(1000, r.root.convert(2999, from: .utf8, edge: .trailing, to: .characters, edge: .leading))
        XCTAssertEqual(1000, r.root.convert(3000, from: .utf8, edge: .trailing, to: .characters, edge: .leading))

        XCTAssertEqual(999, r.root.convert(1998, from: .utf8, edge: .trailing, to: .characters, edge: .trailing))
        XCTAssertEqual(999, r.root.convert(1999, from: .utf8, edge: .trailing, to: .characters, edge: .trailing))
        XCTAssertEqual(999, r.root.convert(2000, from: .utf8, edge: .trailing, to: .characters, edge: .trailing))
        XCTAssertEqual(999, r.root.convert(2999, from: .utf8, edge: .trailing, to: .characters, edge: .trailing))
        XCTAssertEqual(1000, r.root.convert(3000, from: .utf8, edge: .trailing, to: .characters, edge: .trailing))
    }

    // MARK: - Regression tests

    func testConcatenatingOntoAChunkWhoseBoundariesAllMoveKeepsAllText() {
        // right starts with 1,600 bytes of flags, more than one chunk. A regional
        // indicator before right moves every flag boundary in right's first chunk, so
        // the seam's fixup must continue into the next chunk.
        let flags = String(repeating: "🇺🇸", count: 200)
        let tail = String(repeating: "b", count: 3_000)
        let left = Rope("🇺")
        let right = Rope(flags + tail)
        XCTAssertGreaterThan(right.root.height, 0)

        let r = left + right
        let expected = "🇺" + flags + tail
        XCTAssertEqual(String(r), expected)
        XCTAssertEqual(r.utf8.count, expected.utf8.count)
        XCTAssertEqual(r.count, expected.count)
    }

    func testChunkSplitInPushMaybeSplittingKeepsLastCharSplitsCorrect() {
        // left's lastCharSplits is stale, as it is for the last chunk of a slice.
        var left = Chunk(string: String(repeating: "a", count: 600), prefixCount: 0, lastCharSplits: true, breaker: Rope.GraphemeBreaker())
        let right = Chunk(string: String(repeating: "b", count: 600), prefixCount: 0, lastCharSplits: true, breaker: Rope.GraphemeBreaker())

        let next = left.pushMaybeSplitting(other: right)!

        // The new seam is between two ASCII characters.
        XCTAssertFalse(left.lastCharSplits)
        // next ends where right ends.
        XCTAssertTrue(next.lastCharSplits)
    }

    func testChunkSplitInPushMaybeSplittingKeepsPrefixCountCorrect() {
        // All of left and the start of right continue a grapheme that starts with
        // an "e" in the chunk before left, so after the split, left has no break.
        var br = Rope.GraphemeBreaker()
        br.consume("e"[...])
        var left = Chunk(String(repeating: "\u{0301}", count: 200)[...], findPrefixCountUsing: &br)
        XCTAssertEqual(400, left.prefixCount)
        let right = Chunk(string: String(repeating: "\u{0301}", count: 300) + String(repeating: "x", count: 400), prefixCount: 600, lastCharSplits: false, breaker: Rope.GraphemeBreaker())

        let next = left.pushMaybeSplitting(other: right)!

        XCTAssertEqual(888, left.string.utf8.count)
        XCTAssertEqual(888, left.prefixCount)
        XCTAssertEqual(112, next.prefixCount)
    }

    func testSlicingChunkThroughItsEndKeepsLastCharSplits() {
        let c = Chunk(string: String(repeating: "a", count: 600), prefixCount: 0, lastCharSplits: true, breaker: Rope.GraphemeBreaker())

        XCTAssertTrue(c[0..<600].lastCharSplits)
        XCTAssertTrue(c[10..<600].lastCharSplits)
        XCTAssertFalse(c[0..<590].lastCharSplits)
        XCTAssertFalse(c[10..<590].lastCharSplits)
    }

    func testConvertMultiChunkRopeToStringAsSequence() {
        let s = String(repeating: "a", count: 1023) + String(repeating: "b", count: 1023)
        let r = Rope(s)

        let seq: any Sequence<Character> = r
        // This shouldn't crash
        XCTAssertEqual(s, String(seq))
    }

    func testReadCharacterAtLeafBoundary() {
        let s = String(repeating: "a", count: 1024) + String(repeating: "b", count: 1024)
        let r = Rope(s)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)
        XCTAssertEqual(1024, r.root.children[0].count)
        XCTAssertEqual(1024, r.root.children[1].count)
        // This shouldn't crash
        XCTAssertEqual("a", r[1023])
    }

    func testReadCharacterAtEnd() {
        let s = String(repeating: "a", count: 1024) + String(repeating: "b", count: 1024)
        let r = Rope(s)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)
        XCTAssertEqual(1024, r.root.children[0].count)
        XCTAssertEqual(1024, r.root.children[1].count)
        // This shouldn't crash
        XCTAssertEqual("b", r[2047])
    }

    func testReadLastLineInChunkWhereChunkEndsInNewlineAndIsNotTheLastChunk() {
        var b = BTreeBuilder<Rope>()
        var breaker = Rope.GraphemeBreaker()

        let firstString = String(repeating: "a", count: 511) + "\n" + String(repeating: "b", count: 510) + "\n"
        let c1 = Chunk(firstString[...], findPrefixCountUsing: &breaker)
        b.push(leaf: c1)

        breaker.consume(firstString[firstString.utf8Index(at: c1.prefixCount)...])
        b.push(leaf: Chunk(String(repeating: "c", count: 1023)[...], findPrefixCountUsing: &breaker))
        let r = b.build()

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)
        XCTAssertEqual(1023, r.root.children[0].count)
        XCTAssertEqual(1023, r.root.children[1].count)

        // This shouldn't crash
        XCTAssertEqual(String(repeating: "b", count: 510) + "\n", r.lines[1])
    }

    func testPreviousNewlineWhenPreviousChunkEndsInNewline() {
        var r = Rope(String(repeating: "a", count: 999) + "\n")
        r += String(repeating: "b", count: 1000)

        XCTAssertEqual(1, r.root.height)
        XCTAssertEqual(2, r.root.children.count)
        XCTAssertEqual(1000, r.root.children[0].count)
        XCTAssertEqual(1000, r.root.children[1].count)

        XCTAssertEqual("\n", r.root.children[0].leaf.string.last)

        let i = r.root.index(at: 1500, in: r.root.startIndex..<r.root.endIndex, using: .characters, edge: .leading)
        let j = r.root.index(roundingDown: i, in: r.root.startIndex..<r.root.endIndex, using: .newlines, edge: .trailing)

        XCTAssertEqual(1000, j.position)
    }

    func testMoveToPreviousLineInAFourChunkStretchOfNoNewlines() {
        var r = Rope()
        r += String(repeating: "a", count: 1020)
        r += String(repeating: "b", count: 1021)
        r += String(repeating: "c", count: 1022)

        let i = r.endIndex
        // This shouldn't crash
        let j = r.lines.index(roundingDown: i)

        XCTAssertEqual(1020+1021+1022, j.position)
    }

    func testReplaceSubrangeOnChunkBoudariesAppendingToChunkWorks() {
        var r = Rope()
        r += String(repeating: "a", count: 1000)
        r += String(repeating: "b", count: 1000)
        r += String(repeating: "c", count: 1000)

        XCTAssertEqual(r.utf8.count, 3000)
        XCTAssertEqual(r.root.height, 1)
        XCTAssertEqual(r.root.children.count, 3)

        XCTAssertEqual(r.root.children[0].leaf.string, String(repeating: "a", count: 1000))
        XCTAssertEqual(r.root.children[1].leaf.string, String(repeating: "b", count: 1000))
        XCTAssertEqual(r.root.children[2].leaf.string, String(repeating: "c", count: 1000))

        r.replaceSubrange(r.index(at: 1000)..<r.index(at: 2000), with: "d")

        XCTAssertEqual(r.utf8.count, 2001)
        XCTAssertEqual(r.root.height, 1)
        XCTAssertEqual(r.root.children.count, 2)
        XCTAssertEqual(r.root.children[0].leaf.string, String(repeating: "a", count: 1000) + "d")
        XCTAssertEqual(r.root.children[1].leaf.string, String(repeating: "c", count: 1000))
    }

    func testBTreeBuilderFixesUpMultipleNonLeafNodes() {
        let r1 = Rope(String(repeating: "a", count: 8000))

        XCTAssertEqual(r1.count, 8000)
        XCTAssertEqual(r1.unicodeScalars.count, 8000)
        XCTAssertEqual(r1.utf16.count, 8000)
        XCTAssertEqual(r1.utf8.count, 8000)

        XCTAssertEqual(r1.root.height, 1)
        XCTAssertEqual(r1.root.children.count, 8)
        XCTAssert(!r1.root.isUndersized)

        // 'combining acute accent' + "b"*7999
        let r2 = Rope("\u{0301}" + String(repeating: "b", count: 7999))

        XCTAssertEqual(r2.count, 8000)
        XCTAssertEqual(r2.unicodeScalars.count, 8000)
        XCTAssertEqual(r2.utf16.count, 8000)
        XCTAssertEqual(r2.utf8.count, 8001) // 'combining accute accent' takes up 2 bytes

        XCTAssertEqual(r2.root.height, 1)
        XCTAssertEqual(r2.root.children.count, 8)
        XCTAssert(!r2.root.isUndersized)

        var b = BTreeBuilder<Rope>()
        b.push(r1.root)
        b.push(r2.root)
        let r = b.build()

        XCTAssertEqual(r.count, 15999)
        XCTAssertEqual(r.unicodeScalars.count, 16000)
        XCTAssertEqual(r.utf16.count, 16000)
        XCTAssertEqual(r.utf8.count, 16001)

        XCTAssertEqual(r.root.height, 2)
        XCTAssertEqual(r.root.children.count, 2)
        XCTAssertEqual(r.root.children[0].count, 8000)
        XCTAssertEqual(r.root.children[1].count, 8001)
    }

    func testBTreeBuilderFixesUpUndersizedNonLeafNodes() {
        let r1 = Rope(String(repeating: "a", count: 3000))

        XCTAssertEqual(r1.count, 3000)
        XCTAssertEqual(r1.unicodeScalars.count, 3000)
        XCTAssertEqual(r1.utf16.count, 3000)
        XCTAssertEqual(r1.utf8.count, 3000)

        XCTAssertEqual(r1.root.height, 1)
        XCTAssertEqual(r1.root.children.count, 3)
        XCTAssert(r1.root.isUndersized)

        // 'combining acute accent' + "b"*2999
        let r2 = Rope("\u{0301}" + String(repeating: "b", count: 2999))

        XCTAssertEqual(r2.count, 3000)
        XCTAssertEqual(r2.unicodeScalars.count, 3000)
        XCTAssertEqual(r2.utf16.count, 3000)
        XCTAssertEqual(r2.utf8.count, 3001) // 'combining accute accent' takes up 2 bytes

        XCTAssertEqual(r2.root.height, 1)
        XCTAssertEqual(r2.root.children.count, 3)
        XCTAssert(r2.root.isUndersized)

        var b = BTreeBuilder<Rope>()
        b.push(r1.root)
        b.push(r2.root)
        let r = b.build()

        XCTAssertEqual(r.count, 5999)
        XCTAssertEqual(r.unicodeScalars.count, 6000)
        XCTAssertEqual(r.utf16.count, 6000)
        XCTAssertEqual(r.utf8.count, 6001)

        XCTAssertEqual(r.root.height, 1)
        XCTAssertEqual(r.root.children.count, 6)
    }

    func testBTreeBuilderFixesUpWhileSlicingGraphemeCluster() {
        let r1 = Rope("a\u{0301}")

        XCTAssertEqual(r1.count, 1)
        XCTAssertEqual(r1.unicodeScalars.count, 2)
        XCTAssertEqual(r1.utf16.count, 2)
        XCTAssertEqual(r1.utf8.count, 3)

        XCTAssertEqual(r1.first, "a\u{0301}")

        var b = BTreeBuilder<Rope>()
        b.push(r1.root, slicedBy: 1..<3)
        let r = b.build()

        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.unicodeScalars.count, 1)
        XCTAssertEqual(r.utf16.count, 1)
        XCTAssertEqual(r.utf8.count, 2)

        XCTAssertEqual(r.first, "\u{0301}")
    }

    func testBTreeBuilderFixesUpWhileSlicingGraphemeClusterOnChunkBoundary() {
        var r1 = Rope()
        r1 += String(repeating: "a", count: 1000)
        r1 += "\u{0301}" + String(repeating: "b", count: 999)

        XCTAssertEqual(r1.count, 1999)
        XCTAssertEqual(r1.unicodeScalars.count, 2000)
        XCTAssertEqual(r1.utf16.count, 2000)
        XCTAssertEqual(r1.utf8.count, 2001)

        XCTAssertEqual(r1[r1.index(at: 999)], "a\u{0301}")

        XCTAssertEqual(r1.root.height, 1)
        XCTAssertEqual(r1.root.children.count, 2)
        XCTAssertEqual(r1.root.children[0].count, 1000)
        XCTAssertEqual(r1.root.children[1].count, 1001)

        var b = BTreeBuilder<Rope>()
        b.push(r1.root, slicedBy: 1000..<2001)
        let r = b.build()

        XCTAssertEqual(r.count, 1000)
        XCTAssertEqual(r.unicodeScalars.count, 1000)
        XCTAssertEqual(r.utf16.count, 1000)
        XCTAssertEqual(r.utf8.count, 1001)

        XCTAssertEqual(r.first, "\u{0301}")

        XCTAssertEqual(r.root.height, 0)
        XCTAssertEqual(r.root.count, 1001)
    }

    // All nodes in a tree, with their mutationCount. Editing a node in place changes
    // its mutationCount, and copying it gives it different storage.
    func nodeStates(_ root: BTreeNode<RopeSummary>) -> [(ObjectIdentifier, Int)] {
        var states: [(ObjectIdentifier, Int)] = []
        func walk(_ n: BTreeNode<RopeSummary>) {
            states.append((ObjectIdentifier(n.contentsRef), n.mutationCount))
            if !n.isLeaf {
                n.children.forEach(walk)
            }
        }
        walk(root)
        return states
    }

    func testEditingNeverWritesToASnapshotsNodes() {
        var r = Rope(String(repeating: "a", count: 100_000))
        let snapshot = r
        let before = nodeStates(snapshot.root)

        let boundary = r.root.children[0].count
        r.removeSubrange(r.index(at: boundary - 1)..<r.index(at: boundary + 1))
        r.insert("x", at: r.index(at: boundary - 1))
        r.append("y\n")

        let after = nodeStates(snapshot.root)
        XCTAssertEqual(before.count, after.count)
        XCTAssert(zip(before, after).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 })
    }

    #if DEBUG
    func totalCopyCount(_ n: BTreeNode<RopeSummary>) -> Int {
        n.isLeaf ? n.copyCount : n.copyCount + n.children.reduce(0) { $0 + totalCopyCount($1) }
    }

    // When no other rope shares a rope, an edit reuses its nodes in place and copies
    // only the few nodes near the edit.
    func testTypingIntoAnUnsharedRopeCopiesFewNodes() {
        let text = String(repeating: "a", count: 400_000)
        for offset in -1...1 {
            var r = Rope(text)
            XCTAssertGreaterThan(r.root.height, 1)
            let limit = 2 * (r.root.height + 1)
            let i = r.index(at: r.root.children[0].count + offset)

            r.insert("x", at: i)
            XCTAssertLessThanOrEqual(totalCopyCount(r.root), limit, "Offset from boundary: \(offset)")
        }
    }
    #endif
}
