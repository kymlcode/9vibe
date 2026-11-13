import XCTest
@testable import VibeProtocol

final class CodecTests: XCTestCase {
    private func vectors() throws -> CodecVectors { try Vectors.load("9vibe", "codec") }

    func testV1TextRoundTripsAndMatchesNode() throws {
        for f in try vectors().frames {
            let env = try Codec.decodeText(f.v1Text)
            XCTAssertEqual(try Codec.encodeText(env), f.v1Text, f.name)
        }
    }

    func testV2FramesMatchNodeByteForByte() throws {
        for f in try vectors().frames {
            let env = try Codec.decodeText(f.v1Text)
            let frame = try Codec.encodeFrame(env)
            XCTAssertEqual(Hex.encode(frame), f.v2FrameHex, f.name)
            // And Node's frame decodes back to the same message.
            let back = try Codec.decodeFrame(try XCTUnwrap(Hex.decode(f.v2FrameHex)))
            XCTAssertEqual(back.envelope, env, f.name)
            XCTAssertNil(back.frag)
        }
    }

    func testBinaryArgumentsSurviveBothForms() throws {
        let payload = Data([0, 1, 2, 255, 128])
        let env = WireEnvelope(event: "terminal:data", args: [.obj(("id", .int(1)), ("data", .data(payload))), .string("x")], ackId: 7)
        XCTAssertEqual(try Codec.decodeText(try Codec.encodeText(env)), env)
        XCTAssertEqual(try Codec.decodeFrame(try Codec.encodeFrame(env)).envelope, env)
    }

    func testFragmentsMatchNodeAndReassemble() throws {
        let fr = try vectors().fragments
        let bytes = try XCTUnwrap(Hex.decode(fr.envelope.argBytesHex))
        let env = WireEnvelope(event: fr.envelope.event, args: [.data(bytes)])
        let frames = try XCTUnwrap(Codec.encodeFragments(env, maxBytes: fr.maxBytes, fragId: .string(fr.fragId)))
        XCTAssertEqual(frames.map(Hex.encode), fr.framesHex)
        XCTAssertGreaterThan(frames.count, 1)

        var re = Reassembler()
        var done: DecodedFrame?
        for (i, wire) in frames.enumerated() {
            let part = try re.push(try Codec.decodeFrame(wire))
            if i < frames.count - 1 { XCTAssertNil(part) } else { done = part }
        }
        XCTAssertEqual(done?.envelope, env)
    }

    func testReassemblyToleratesOrderAndDuplicates() throws {
        let env = WireEnvelope(event: "blob", args: [.data(Data((0..<255).map { UInt8($0) }))])
        let frames = try XCTUnwrap(Codec.encodeFragments(env, maxBytes: 192 + 40, fragId: .int(9)))
        XCTAssertGreaterThan(frames.count, 3)
        var re = Reassembler()
        var done: DecodedFrame?
        for wire in frames.reversed() + [frames[0]] { // reversed, then a duplicate of part 0
            if let r = try re.push(try Codec.decodeFrame(wire)) { done = r; break }
        }
        XCTAssertEqual(done?.envelope, env)
    }

    func testOldestPartialMessageIsDroppedBeyondFourInFlight() throws {
        func twoPart(_ id: Int) throws -> [Data] {
            // 200 bytes against a 242-byte limit: the frame (~264 B) must be sliced into several parts.
            let env = WireEnvelope(event: "m\(id)", args: [.data(Data(repeating: UInt8(id), count: 200))])
            return try XCTUnwrap(Codec.encodeFragments(env, maxBytes: 192 + 50, fragId: .int(Int64(id))))
        }
        let msgs = try (0..<5).map(twoPart)
        guard msgs.allSatisfy({ $0.count >= 2 }) else {
            return XCTFail("fixture must fragment, or this test proves nothing")
        }
        var re = Reassembler()
        for m in msgs { XCTAssertNil(try re.push(try Codec.decodeFrame(m[0]))) } // 5th evicts the 1st
        XCTAssertNil(try re.push(try Codec.decodeFrame(msgs[0][1])), "message 0 lost its first slice")
        // Finish message 4 (more than two slices possible): feed the rest.
        var finished: DecodedFrame?
        for wire in msgs[4].dropFirst() { finished = try re.push(try Codec.decodeFrame(wire)) ?? finished }
        XCTAssertEqual(finished?.event, "m4")
    }

    func testSliceLimits() throws {
        XCTAssertEqual(Codec.sliceFrame(Data(count: 100), maxBytes: 100)?.count, 1)
        XCTAssertNil(Codec.sliceFrame(Data(count: 1000), maxBytes: 192), "no room left after the fragment header")
        XCTAssertNil(Codec.sliceFrame(Data(count: 5000), maxBytes: 193), "more than 4096 slices")
    }

    func testMalformedFramesThrowInsteadOfCrashing() {
        XCTAssertThrowsError(try Codec.decodeFrame(Data([1, 2]))) { XCTAssertEqual($0 as? CodecError, .frameTooShort) }
        XCTAssertThrowsError(try Codec.decodeFrame(Data([100, 0, 0, 0, 0x7B]))) { XCTAssertEqual($0 as? CodecError, .headerTruncated) }
        let header = Array(#"{"event":"e","args":[{"__B":0}],"ackId":null,"lens":[50]}"#.utf8)
        var frame = Data([UInt8(header.count), 0, 0, 0]); frame.append(contentsOf: header)
        XCTAssertThrowsError(try Codec.decodeFrame(frame)) { XCTAssertEqual($0 as? CodecError, .partTruncated) }
        XCTAssertThrowsError(try Codec.decodeText("not json"))
        XCTAssertThrowsError(try Codec.decodeText(#"{"args":[]}"#), "event is required")
        XCTAssertThrowsError(try Codec.decodeText(#"{"event":"e","args":5}"#))
    }

    func testOutOfRangeBinaryMarkerBecomesNull() throws {
        let header = Array(#"{"event":"e","args":[{"__B":3}],"ackId":null,"lens":[]}"#.utf8)
        var frame = Data([UInt8(header.count), 0, 0, 0]); frame.append(contentsOf: header)
        XCTAssertEqual(try Codec.decodeFrame(frame).args, [.null])
    }

    func testHostileFragmentSlicesAreIgnored() throws {
        var re = Reassembler()
        for (part, parts) in [(5, 3), (-1, 3), (0, 0), (0, 5000)] {
            let f = DecodedFrame(event: "x", args: [.data(Data([1]))], ackId: nil, frag: .int(1), part: part, parts: parts)
            XCTAssertNil(try re.push(f), "part \(part) of \(parts)")
        }
        let notBytes = DecodedFrame(event: "x", args: [.string("no")], ackId: nil, frag: .int(2), part: 0, parts: 2)
        XCTAssertNil(try re.push(notBytes))
    }

    func testJSONStringEscapingMatchesJavaScript() throws {
        // JSON.stringify("a\"b\\c\n\t\u{1}é✓/") in Node:
        let s = "a\"b\\c\n\t\u{1}é✓/"
        let expected = #""a\"b\\c\n\t\u0001é✓/""#
        XCTAssertEqual(try JSONWriter.string(.string(s)), expected)
        XCTAssertEqual(try JSONParser.parse(Data(expected.utf8)), .string(s))
    }

    func testJSONParserKeepsOrderAndNumberKinds() throws {
        let v = try JSONParser.parse(Data(#"{"b":1,"a":2.5,"c":[true,null,-0,1e2],"b":9}"#.utf8))
        guard case .object(let m) = v else { return XCTFail() }
        XCTAssertEqual(m.map(\.key), ["b", "a", "c"], "insertion order; duplicate keeps first position")
        XCTAssertEqual(v["b"], .int(9), "duplicate key: last value wins")
        XCTAssertEqual(v["a"], .double(2.5))
        XCTAssertEqual(v["c"], .array([.bool(true), .null, .int(0), .double(100)]))
    }

    func testJSONSurrogatePairsAndLoneSurrogates() throws {
        XCTAssertEqual(try JSONParser.parse(Data(#""😀""#.utf8)), .string("😀"))
        XCTAssertEqual(try JSONParser.parse(Data(#""\ud83dx""#.utf8)), .string("\u{FFFD}x"))
    }

    func testJSONRejectsBadInputAndDeepNesting() {
        for bad in ["", "{", "[1,]", #"{"a":}"#, "01", "1.", "tru", #""\x""#, "\"\u{1}\"", "[] x"] {
            XCTAssertThrowsError(try JSONParser.parse(Data(bad.utf8)), bad)
        }
        let deep = String(repeating: "[", count: 500) + String(repeating: "]", count: 500)
        XCTAssertThrowsError(try JSONParser.parse(Data(deep.utf8)))
    }

    func testWholeNumbersPrintWithoutFraction() throws {
        XCTAssertEqual(try JSONWriter.string(.double(3)), "3")
        XCTAssertEqual(try JSONWriter.string(.double(-0.0)), "0")
        XCTAssertEqual(try JSONWriter.string(.double(.infinity)), "null")
        XCTAssertEqual(try JSONWriter.string(.double(0.5)), "0.5")
    }

    func testBase64MatchesNodeLeniency() {
        XCTAssertEqual(B64.decode("AQID/w"), Data([1, 2, 3, 255]), "missing padding")
        XCTAssertEqual(B64.decode("AQID_w=="), Data([1, 2, 3, 255]), "url-safe alphabet")
        XCTAssertEqual(B64.decode("A Q I D / w = ="), Data([1, 2, 3, 255]), "whitespace")
        XCTAssertEqual(B64.decode("!!!"), Data())
    }
}
