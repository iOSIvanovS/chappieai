// ComputerUseArgumentsTests.swift
// ChappieCoreTests
//
// Providers quote scalars ("true", "400"). A strict decode used to fail on the first quoted value
// and throw away EVERY argument while the call still "succeeded" with default options.

import Testing
import Foundation
@testable import ChappieCore

@Suite("Lenient scalars")
struct FlexScalarTests {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) -> T? {
        try? JSONDecoder().decode(type, from: Data(json.utf8))
    }

    @Test("FlexBool accepts bool, string and 0/1")
    func flexBool() {
        struct W: Decodable { let v: FlexBool }
        #expect(decode(W.self, #"{"v":true}"#)?.v.value == true)
        #expect(decode(W.self, #"{"v":"false"}"#)?.v.value == false)
        #expect(decode(W.self, #"{"v":1}"#)?.v.value == true)
        #expect(decode(W.self, #"{"v":0}"#)?.v.value == false)
        #expect(decode(W.self, #"{"v":"nope"}"#) == nil)
    }

    @Test("FlexInt accepts int, whole float and strings, but not 2.5")
    func flexInt() {
        struct W: Decodable { let v: FlexInt }
        #expect(decode(W.self, #"{"v":7}"#)?.v.value == 7)
        #expect(decode(W.self, #"{"v":"7"}"#)?.v.value == 7)
        #expect(decode(W.self, #"{"v":7.0}"#)?.v.value == 7)
        #expect(decode(W.self, #"{"v":"7.0"}"#)?.v.value == 7)
        #expect(decode(W.self, #"{"v":2.5}"#) == nil)
    }
}
