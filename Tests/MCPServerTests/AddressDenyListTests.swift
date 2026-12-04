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
// ABOUTME: Tests the address deny list: every non-global IPv4 and IPv6 block, IPv4-mapped IPv6,
// ABOUTME: and text that is no address.

import XCTest
@testable import mirroir_mcp

final class AddressDenyListTests: XCTestCase {

    func testNonGlobalIPv4BlocksAreDenied() {
        for address in ["0.1.2.3", "10.0.0.1", "100.64.0.1", "100.127.255.255", "127.0.0.1", "169.254.169.254",
                        "172.16.0.1", "172.31.255.255", "192.0.0.8", "192.0.2.1", "192.88.99.1", "192.168.1.1",
                        "198.18.0.1", "198.19.255.255", "198.51.100.7", "203.0.113.7", "224.0.0.1",
                        "239.255.255.255", "240.0.0.1", "255.255.255.255"] {
            XCTAssertEqual(AddressDenyList.isGlobal(address), false, address)
        }
    }

    func testGlobalIPv4AddressesPass() {
        for address in ["8.8.8.8", "1.1.1.1", "100.63.255.255", "100.128.0.0", "172.15.255.255", "172.32.0.0",
                        "160.79.104.10", "198.20.0.1", "223.255.255.255"] {
            XCTAssertEqual(AddressDenyList.isGlobal(address), true, address)
        }
    }

    func testNonGlobalIPv6BlocksAreDenied() {
        for address in ["::", "::1", "64:ff9b:1::1", "100::1", "2001::1", "2001:db8::1", "2002::1", "3fff::1",
                        "fc00::1", "fd12:3456::1", "fe80::1", "fe80::1%en0", "ff02::1"] {
            XCTAssertEqual(AddressDenyList.isGlobal(address), false, address)
        }
    }

    func testGlobalIPv6AddressesPass() {
        for address in ["2606:4700:4700::1111", "2a00:1450:4001::1", "2001:4860::8888"] {
            XCTAssertEqual(AddressDenyList.isGlobal(address), true, address)
        }
    }

    func testAnIPv4MappedAddressIsJudgedByItsIPv4() {
        XCTAssertEqual(AddressDenyList.isGlobal("::ffff:127.0.0.1"), false)
        XCTAssertEqual(AddressDenyList.isGlobal("::ffff:8.8.8.8"), true)
    }

    func testANAT64AddressIsJudgedByItsIPv4() {
        for address in ["64:ff9b::a00:1", "64:ff9b::a9fe:a9fe", "64:ff9b::127.0.0.1", "64:ff9b::c0a8:101"] {
            XCTAssertEqual(AddressDenyList.isGlobal(address), false, address)
        }
        XCTAssertEqual(AddressDenyList.isGlobal("64:ff9b::808:808"), true, "NAT64 to 8.8.8.8 is public")
        XCTAssertEqual(AddressDenyList.isGlobal("64:ff9b:1::808:808"), false, "the local-use NAT64 prefix stays denied")
    }

    func testAnIPv4CompatibleAddressIsJudgedByItsIPv4() {
        XCTAssertEqual(AddressDenyList.isGlobal("::7f00:1"), false)
        XCTAssertEqual(AddressDenyList.isGlobal("::a9fe:a9fe"), false)
    }

    func testTextThatIsNoAddressIsNotJudged() {
        XCTAssertNil(AddressDenyList.isGlobal("phone.example.com"))
        XCTAssertNil(AddressDenyList.isGlobal(""))
    }
}
