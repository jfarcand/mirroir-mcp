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
// ABOUTME: The TLS parameters of serve's public listener: every interface, TLS 1.2 or later, HTTP/1.1, an in-memory identity.
// ABOUTME: Also reads what a certificate covers and when it expires, so serve and doctor judge it the same way.

import Foundation
import HelperLib
import Network
import Security

/// The public listener's TLS setup, and the facts about its certificate
/// that decide whether public mode may start.
enum TLSListener {

    /// The only application protocol the listener speaks.
    static let applicationProtocol = "http/1.1"

    /// Wildcard, dual-stack parameters serving `identity`. No local endpoint
    /// is required, so every interface is bound; the Host rule of the public
    /// router is what keeps other names out.
    ///
    /// - Parameter relayed: When serve holds a relay tunnel, where the
    ///   tunnel announces its loopback connections: a framer under TLS then
    ///   takes the PROXY header off those, and refuses one from anyone else.
    static func parameters(identity: TLSIdentity, relayed: RelayedPeers? = nil) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, applicationProtocol)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.allowLocalEndpointReuse = true
        if let relayed {
            // After TLS in the list is under it in the stack: the header comes before the ClientHello.
            parameters.defaultProtocolStack.applicationProtocols.append(ProxyHeaderFramer.options(peers: relayed))
        }
        return parameters
    }

    /// Loopback parameters of the TLS-ALPN-01 responder: `identity` is the
    /// challenge certificate, and `acme-tls/1` the only protocol offered.
    static func challengeParameters(identity: TLSIdentity) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions,
                                                          ACMEChallengeResponder.applicationProtocol)
        let parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        parameters.requiredLocalEndpoint = LoopbackListener.localEndpoint(port: 0)
        parameters.acceptLocalOnly = true
        return parameters
    }

    /// The DNS names and IP addresses a certificate's subjectAltName lists.
    struct SubjectNames: Equatable {
        var dnsNames: [String] = []
        var ipAddresses: [String] = []
    }

    /// The subjectAltName entries of `certificate`.
    static func subjectNames(of certificate: SecCertificate) -> SubjectNames {
        var names = SubjectNames()
        let keys = [kSecOIDSubjectAltName] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDSubjectAltName as String] as? [String: Any],
              let items = entry[kSecPropertyKeyValue as String] as? [[String: Any]] else { return names }
        for item in items {
            guard let label = item[kSecPropertyKeyLabel as String] as? String,
                  let value = item[kSecPropertyKeyValue as String] as? String else { continue }
            switch label {
            case "DNS Name": names.dnsNames.append(value.lowercased())
            case "IP Address": names.ipAddresses.append(value)
            default: break
            }
        }
        return names
    }

    /// Whether `certificate` names `host`: an exact DNS name, a wildcard one
    /// label deep (`*.example.com` covers `a.example.com`, not `example.com`
    /// or `a.b.example.com`), or an exact IP address. Only the name is
    /// judged; whether a client trusts the chain is doctor's check.
    static func covers(_ certificate: SecCertificate, host: String) -> Bool {
        let host = host.lowercased()
        let names = subjectNames(of: certificate)
        if names.ipAddresses.contains(host) { return true }
        return names.dnsNames.contains { name in
            if name == host { return true }
            guard name.hasPrefix("*.") else { return false }
            let suffix = name.dropFirst(1)
            guard host.hasSuffix(suffix) else { return false }
            let label = host.dropLast(suffix.count)
            return !label.isEmpty && !label.contains(".")
        }
    }

    /// When `certificate` stops being valid, or nil when it cannot be read.
    static func notAfter(_ certificate: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
              let seconds = entry[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds.doubleValue)
    }

    /// When `certificate` starts being valid, or nil when it cannot be read.
    static func notBefore(_ certificate: SecCertificate) -> Date? {
        let keys = [kSecOIDX509V1ValidityNotBefore] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotBefore as String] as? [String: Any],
              let seconds = entry[kSecPropertyKeyValue as String] as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: seconds.doubleValue)
    }

    /// Why a certificate may not be served for the public URL.
    enum ServeError: LocalizedError, Equatable {
        case doesNotCover(host: String)
        case expired(Date)

        var errorDescription: String? {
            switch self {
            case .doesNotCover(let host):
                return "The certificate does not name \(host) in its subjectAltName. "
                    + "Ask the ACME client for a certificate for \(host)."
            case .expired(let date):
                return "The certificate expired on \(date). Renew it."
            }
        }
    }

    /// Load the identity in `certificatePath` and `keyPath` and check that it
    /// may be served for `host` at `now`: it names the host and has not expired.
    ///
    /// - Throws: `TLSIdentityLoader.LoadError`, `PrivateFile.LoadError` or `ServeError`.
    static func loadServable(certificatePath: String, keyPath: String, host: String,
                             now: Date = Date()) throws -> TLSIdentity {
        let identity = try TLSIdentityLoader.load(certificatePath: certificatePath, keyPath: keyPath)
        guard covers(identity.leaf, host: host) else { throw ServeError.doesNotCover(host: host) }
        if let expiry = notAfter(identity.leaf), expiry <= now { throw ServeError.expired(expiry) }
        return identity
    }

    /// Whole days left before `certificate` expires, when it expires within
    /// `TimingConstants.tlsExpiryWarningDays`; nil when there is more time or
    /// the date cannot be read.
    static func daysLeftIfExpiringSoon(_ certificate: SecCertificate, now: Date = Date()) -> Int? {
        guard let expiry = notAfter(certificate) else { return nil }
        let days = Int(expiry.timeIntervalSince(now) / secondsPerDay)
        return days < TimingConstants.tlsExpiryWarningDays ? max(days, 0) : nil
    }

    private static let secondsPerDay: TimeInterval = 24 * 3_600
}
