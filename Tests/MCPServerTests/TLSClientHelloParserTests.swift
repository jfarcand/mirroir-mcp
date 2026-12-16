/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Tests for reading ALPN and SNI from a ClientHello: real captures from openssl and curl, every truncation
// ABOUTME: of them, records split in two, and malformed, oversized and non-TLS input, none of which may trap.

import XCTest
@testable import mirroir_mcp

final class TLSClientHelloParserTests: XCTestCase {

    private typealias Fixtures = TLSClientHelloFixtures

    private func hello(_ bytes: [UInt8]) throws -> TLSClientHelloParser.ClientHello {
        guard case .clientHello(let hello) = TLSClientHelloParser.parse(bytes) else {
            throw ParseFailure("not parsed as a ClientHello")
        }
        return hello
    }

    func testOpenSSLOfferingAcmeTLSIsReadWithItsServerName() throws {
        let parsed = try hello(Fixtures.opensslACME)
        XCTAssertEqual(parsed.applicationProtocols, ["acme-tls/1"])
        XCTAssertEqual(parsed.serverName, Fixtures.serverName)
    }

    func testALargeClientHelloWithAPostQuantumKeyShareIsRead() throws {
        XCTAssertGreaterThan(Fixtures.openssl4ACME.count, 1_500)
        let parsed = try hello(Fixtures.openssl4ACME)
        XCTAssertEqual(parsed.applicationProtocols, ["acme-tls/1"])
        XCTAssertEqual(parsed.serverName, Fixtures.serverName)
    }

    func testCurlOffersHTTPProtocols() throws {
        let parsed = try hello(Fixtures.curlHTTP2)
        XCTAssertEqual(parsed.applicationProtocols, ["h2", "http/1.1"])
        XCTAssertEqual(parsed.serverName, Fixtures.serverName)
    }

    func testAClientHelloWithoutALPNHasNoProtocols() throws {
        let parsed = try hello(Fixtures.opensslNoALPN)
        XCTAssertEqual(parsed.applicationProtocols, [])
        XCTAssertEqual(parsed.serverName, Fixtures.serverName)
    }

    func testEveryTruncationAsksForMoreAndNeverTraps() {
        for fixture in [Fixtures.opensslACME, Fixtures.openssl4ACME, Fixtures.curlHTTP2] {
            for length in 0..<fixture.count {
                XCTAssertEqual(TLSClientHelloParser.parse(Array(fixture.prefix(length))), .needMore, "length \(length)")
            }
        }
    }

    func testAClientHelloSplitOverTwoRecordsIsReassembled() throws {
        let original = Fixtures.opensslACME
        let handshake = Array(original.dropFirst(TLSClientHelloParser.recordHeaderLength))
        let cut = 100
        func record(_ body: ArraySlice<UInt8>) -> [UInt8] {
            [0x16, 0x03, 0x01, UInt8(body.count >> 8), UInt8(body.count & 0xFF)] + body
        }
        let split = record(handshake[..<cut]) + record(handshake[cut...])
        XCTAssertEqual(TLSClientHelloParser.parse(Array(split.prefix(cut + 20))), .needMore)
        XCTAssertEqual(try hello(split).applicationProtocols, ["acme-tls/1"])
    }

    func testOtherProtocolsAreNotClientHellos() {
        XCTAssertEqual(TLSClientHelloParser.parse(Array("GET / HTTP/1.1\r\nHost: x\r\n\r\n".utf8)), .notClientHello)
        // PROXY protocol v2 signature: never a TLS record.
        XCTAssertEqual(TLSClientHelloParser.parse([0x0D, 0x0A, 0x0D, 0x0A, 0x00, 0x0D, 0x0A]), .notClientHello)
        // A handshake record whose message is a ServerHello.
        var serverHello = Fixtures.opensslACME
        serverHello[5] = 0x02
        XCTAssertEqual(TLSClientHelloParser.parse(serverHello), .notClientHello)
        // An empty record.
        XCTAssertEqual(TLSClientHelloParser.parse([0x16, 0x03, 0x01, 0x00, 0x00, 0x01]), .notClientHello)
    }

    func testMalformedLengthsInsideTheHelloAreRefused() {
        // The ALPN list claims more bytes than its extension holds: flip each byte of the
        // extensions block in turn; every result is an answer, never a trap.
        let fixture = Fixtures.opensslACME
        for index in 43..<fixture.count {
            var damaged = fixture
            damaged[index] ^= 0xFF
            _ = TLSClientHelloParser.parse(damaged)
        }
        // A hello whose handshake length runs past the cap is refused, not buffered forever.
        let huge: [UInt8] = [0x16, 0x03, 0x01, 0x40, 0x00, 0x01, 0x01, 0x00, 0x00]
        XCTAssertEqual(TLSClientHelloParser.parse(huge), .notClientHello)
    }

    func testBytesPastTheCapEndTheWait() {
        // Records of one byte each never complete a hello whose length is plausible but never reached.
        var bytes: [UInt8] = []
        let body: [UInt8] = [0x01, 0x00, 0x3F, 0xF0] + [UInt8](repeating: 0, count: 20_000)
        for byte in body { bytes += [0x16, 0x03, 0x01, 0x00, 0x01, byte] }
        XCTAssertEqual(TLSClientHelloParser.parse(bytes), .notClientHello)
    }
}

/// A test failure raised as an error, so a helper can stop the test that called it.
private struct ParseFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
