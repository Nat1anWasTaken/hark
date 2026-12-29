import Foundation
import Testing
@testable import RunACP

private func strings(_ lines: [Data]) -> [String] { lines.map { String(decoding: $0, as: UTF8.self) } }

@Test func linesMayArriveSplitOrMerged() {
    let bytes = Data("{\"a\":\"繁👩‍👧\"}\r\n\nlast\nrest".utf8)
    var whole = LineBuffer(), single = LineBuffer()
    let expected = ["{\"a\":\"繁👩‍👧\"}\r", "", "last"]
    #expect(strings(whole.add(bytes)) == expected)
    #expect(strings(bytes.flatMap { single.add(Data([$0])) }) == expected)
    #expect(strings(whole.add(Data("\n".utf8))) == ["rest"])
}

/// Eight times the bytes may take about eight times as long, not sixty-four.
@Test func hugeLinesAreNotQuadratic() {
    func time(_ megabytes: Int) -> Duration {
        ContinuousClock().measure {
            var buffer = LineBuffer()
            let piece = Data(repeating: 0x61, count: 512)
            for _ in 0..<(megabytes * 2048) { #expect(buffer.add(piece).isEmpty) }
            #expect(buffer.add(Data([0x0A])).first?.count == megabytes << 20)
        }
    }
    _ = time(1)
    #expect(time(8) < time(1) * 24)
}

@Test(arguments: ["7", "0", "-3", "\"7\"", "\"\"", "null", "9223372036854775807", "18446744073709551615", "1.5"])
func idsComeBackAsTheyWere(id: String) throws {
    var peer = RPCPeer<Int>()
    let messages = peer.receive(Data("{\"id\":\(id),\"method\":\"m\"}\n".utf8))
    guard case .request(let read, "m", _)? = messages.first else { Issue.record("\(messages)"); return }
    let answer = String(decoding: peer.answer(read, RPCError.methodNotFound), as: UTF8.self)
    #expect(answer.contains("\"id\":\(id)"))
    #expect(answer.hasSuffix("}\n") && !answer.dropLast().contains("\n"))
}

@Test func answersFindTheirCalls() throws {
    var peer = RPCPeer<String>()
    _ = peer.request("first", "a", ["x": 1])
    _ = peer.request("second", "b", ["x": 1])
    let got = peer.receive(Data("""
    {"id":2,"error":{"code":-32603,"message":"Internal error","data":{"details":"no disk"}}}
    {"id":"1","result":3}
    {"id":9,"result":3}
    {"id":1,"result":3,"error":null}
    {"id":1,"result":4}

    """.utf8))
    #expect(got.count == 2)
    guard case .answer("second", .failure(let error)) = got[0], case .answer("first", .success(let body)) = got[1] else {
        Issue.record("\(got)")
        return
    }
    #expect(error == RPCError(code: -32603, message: "Internal error：no disk"))
    #expect(try body.decode(Int.self) == 3)
}

@Test func whatIsNotAMessageIsSkipped() {
    var peer = RPCPeer<Int>()
    let noise = "Loading…\n\n[]\nnull\n{}\n{\"method\":3}\n{\"id\":[1],\"method\":\"m\"}\n{\"method\":\"m\"\n"
    #expect(peer.receive(Data(noise.utf8) + [0xFF, 0xFE, 0x0A]).isEmpty)
    #expect(peer.receive(Data("{\"method\":\"m\"}\n".utf8)).count == 1)
}
