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
// ABOUTME: Lifetimes, caps and rate limits of serve's OAuth authorization server: codes, tokens, grants, the owner-key brake.
// ABOUTME: Split from TimingConstants.swift to stay under the 500-line limit.

/// The OAuth authorization server's defaults. Every lifetime is in seconds.
extension TimingConstants {

    /// How long an authorization code may be exchanged (single use either way).
    public static let oauthCodeLifetimeSeconds: Int = 60

    /// How long an access token is valid. Short, so a leaked one dies on its own.
    public static let oauthAccessTokenLifetimeSeconds: Int = 3_600

    /// How long a refresh token is valid; each refresh starts a new period.
    public static let oauthRefreshTokenLifetimeSeconds: Int = 30 * 24 * 3_600

    /// The longest a grant lives from its creation, however often it is
    /// refreshed: the owner authorizes again after this.
    public static let oauthGrantFamilyLifetimeSeconds: Int = 180 * 24 * 3_600

    /// Largest body an OAuth endpoint reads, in bytes.
    public static let oauthMaxBodyBytes: Int = 64 * 1_024

    /// Longest `state` an authorization request may carry, in bytes.
    public static let oauthMaxStateBytes: Int = 1_024

    /// The length of a rate-limit window, in seconds.
    public static let oauthRateWindowSeconds: Int = 60

    /// Requests per window and address to `/oauth/authorize`.
    public static let oauthAuthorizeRequestsPerWindow: Int = 60

    /// Requests per window and address to `/oauth/token` and `/oauth/revoke`.
    public static let oauthTokenRequestsPerWindow: Int = 60

    /// Requests per window and address to the well-known metadata documents.
    public static let oauthMetadataRequestsPerWindow: Int = 120

    /// Addresses tracked at once by the rate limiter; past this, windows that
    /// have ended are dropped, then the oldest.
    public static let oauthRateLimiterMaxAddresses: Int = 4_096

    /// Seconds between two looks at a state file the other process may have
    /// changed (the CLI writes while the server runs).
    public static let oauthStateReloadIntervalSeconds: Int = 1

    /// First delay, in milliseconds, during which a wrong owner key blocks the
    /// next attempt; it doubles with each consecutive failure.
    public static let oauthOwnerKeyFailureBaseDelayMs: Int = 1_000

    /// Longest such delay, in milliseconds.
    public static let oauthOwnerKeyFailureMaxDelayMs: Int = 16_000

    /// Consecutive wrong owner keys from one address after which every
    /// attempt from it is refused for a while.
    public static let oauthOwnerKeyLockoutThreshold: Int = 5

    /// First owner-key lockout of an address, in seconds; each further lockout
    /// in a row doubles it. Short: a 128-bit key needs no long lockout to stay
    /// out of reach, and a typo should not keep the owner waiting.
    public static let oauthOwnerKeyLockoutSeconds: Int = 15

    /// Longest owner-key lockout of an address, in seconds.
    public static let oauthOwnerKeyLockoutMaxSeconds: Int = 60

    /// Addresses whose owner-key brake is remembered at once; past this, the
    /// address used least recently is forgotten.
    public static let oauthOwnerKeyMaxTrackedPeers: Int = 1_024

    /// Requests per window and address to `/oauth/register`.
    public static let oauthRegisterRequestsPerWindow: Int = 10

    /// Self-registered clients no owner has authorized yet, kept at once for
    /// one registrant address (an IPv4 address, an IPv6 /64); past it that
    /// address's oldest waiting registration is forgotten to make room.
    public static let oauthMaxPendingRegistrationsPerAddress: Int = 16

    /// Self-registered clients no owner has authorized yet, kept at once
    /// across every address, to bound memory. Another address's waiting
    /// registration is never forgotten for room: past this, a registration
    /// from an address with none waiting is refused until one expires.
    public static let oauthMaxPendingRegistrationsTotal: Int = 256

    /// How long a self-registered client nobody authorized is kept, in seconds.
    public static let oauthPendingRegistrationLifetimeSeconds: Int = 24 * 3_600

    /// How long a self-registered client lives without being used, in
    /// seconds; the owner's approval, and each code exchange or refresh,
    /// starts the period again.
    public static let oauthClientInactivityLifetimeSeconds: Int = 90 * 24 * 3_600

    /// How long a fetched client metadata document is used before it is
    /// fetched again, in seconds, unless its own max-age is shorter.
    public static let oauthMetadataDocumentLifetimeSeconds: Int = 24 * 3_600

    /// The longest a client metadata document fetch may take, name resolution,
    /// connection and body included, in seconds.
    public static let oauthMetadataFetchTimeoutSeconds: Int = 5

    /// The longest a client metadata document fetch may wait for its
    /// connection, in seconds.
    public static let oauthMetadataConnectTimeoutSeconds: Int = 3

    /// Largest client metadata document read, in bytes.
    public static let oauthMaxMetadataDocumentBytes: Int = 64 * 1_024

    /// Longest client id URL accepted for a client metadata document.
    public static let oauthMaxClientIDURLLength: Int = 2_048

    /// Most redirect URIs one client may register.
    public static let oauthMaxRedirectURIs: Int = 20

    /// Longest client name kept, in characters.
    public static let oauthMaxClientNameLength: Int = 200

    /// Owner-key attempts judged at once per address: one, so a failure's
    /// delay holds back every parallel guess from that address.
    public static let oauthOwnerKeyMaxPending: Int = 1

    /// How long before its expiry a remote target's cached access token is
    /// replaced, so a call never starts with a token about to lapse.
    public static let oauthRemoteTokenRefreshMarginSeconds: Int = 60

    /// How long each discovery or token request to a remote target may take.
    public static let oauthRemoteDiscoveryTimeoutSeconds: Int = 30
}
