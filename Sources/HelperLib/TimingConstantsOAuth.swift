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
// ABOUTME: Lifetimes, caps and rate limits of serve's OAuth authorization server: codes, tokens, grants, approvals on the Mac.
// ABOUTME: The oauth* settings read these through EnvConfig.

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

    /// Requests per window and address to `/oauth/register`.
    public static let oauthRegisterRequestsPerWindow: Int = 10

    /// Self-registered clients no owner has authorized yet, kept at once for
    /// one registrant address (an IPv4 address, an IPv6 /48); past it that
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

    /// Letters in the code `auth approve` shows on the Mac and the owner types on
    /// the request's page: two groups of four, as a relay's user code. With
    /// twenty letters that is 20^8, about 2.6e10 codes.
    public static let oauthApprovalCodeLength: Int = 8

    /// How long a request waits for the owner's code, in seconds.
    public static let oauthApprovalLifetimeSeconds: Int = 300

    /// Requests waiting for the owner's code at once.
    public static let oauthApprovalMaxPending: Int = 16

    /// Requests waiting at once from one party (an IPv4 address, an IPv6
    /// /48). When every place is taken, a party's newest second place may be
    /// given to another party; a party's only place never is, so keeping the
    /// owner out takes as many parties as there are places.
    public static let oauthApprovalMaxPendingPerAddress: Int = 2

    /// Wrong codes a request's page may send before the request is refused.
    /// One guess of a request's code succeeds with probability 1 in 20^8, so
    /// these tries together with probability 5 / 20^8, about 2e-10.
    public static let oauthApprovalMaxWrongCodes: Int = 5

    /// Wrong codes the pages of one party (an IPv4 address, an IPv6 /48) may
    /// send in `oauthApprovalWrongCodeWindowSeconds`: the one that reaches it
    /// refuses every request of that party, which opens none until the window
    /// passes. Other parties' requests are not touched, so wrong codes never
    /// end or block the owner's request.
    ///
    /// Guessing is bounded by it, by `oauthApprovalMaxWrongCodes` per request
    /// and by the places. A code is one of 20^8 (about 2.6e10), so one party
    /// succeeds with probability at most 10 / 20^8, about 3.9e-10, per ten
    /// minutes, and P parties P times that: a thousand /48s or IPv4 addresses
    /// guessing for a whole day (144 windows) reach about 5.6e-5. There is
    /// deliberately no bound across all parties together: one would let a
    /// few parties stop every new request, the owner's included.
    public static let oauthApprovalMaxWrongCodesPerAddress: Int = 10

    /// How long a party's wrong codes are remembered, in seconds.
    public static let oauthApprovalWrongCodeWindowSeconds: Int = 600

    /// Answers kept for their pages at once; past it the oldest is forgotten
    /// and its page is told what a request that never existed is told.
    public static let oauthApprovalMaxAnswered: Int = 256

    /// How long one `auth approve` waits for a request, in seconds.
    public static let oauthApprovalWaitSeconds: Int = 600

    /// How long an approved request waits for its page to collect the answer,
    /// in seconds. No grant exists before that, so `auth list` cannot show
    /// it and `auth revoke` cannot withdraw it: the time is kept short.
    public static let oauthApprovalCollectApprovedSeconds: Int = 60

    /// How long a request that was dropped still answers its page as refused, in seconds.
    public static let oauthApprovalCollectDroppedSeconds: Int = 300

    /// Requests per window and address to the page of a stored request: its
    /// loads and the codes it sends.
    public static let oauthApprovalRequestsPerWindow: Int = 60

    /// What a request that found every place taken is told to wait, in seconds.
    public static let oauthApprovalFullRetrySeconds: Int = 60

    /// Random bytes in the handle that names one waiting request in its page's address.
    public static let oauthApprovalHandleBytes: Int = 32

    /// Random bytes in the cookie that names the browser a waiting request was opened in.
    public static let oauthApprovalBrowserBytes: Int = 32

    /// Longest line serve reads from the approval socket, in bytes.
    public static let oauthApprovalMaxLineBytes: Int = 4_096

    /// Longest line `auth approve` reads from the approval socket, in bytes:
    /// room for every waiting request's description.
    public static let oauthApprovalMaxReplyBytes: Int = 64 * 1_024

    /// Characters kept of each value a client supplied, in a request's description.
    public static let oauthApprovalMaxFieldCharacters: Int = 128

    /// Connections the approval socket serves at once.
    public static let oauthApprovalMaxConnections: Int = 8

    /// How long a new connection to the approval socket may take to send its
    /// first line, and how long a write to it may block, in seconds.
    public static let oauthApprovalSocketTimeoutSeconds: Int = 5

    /// How long before its expiry a remote target's cached access token is
    /// replaced, so a call never starts with a token about to lapse.
    public static let oauthRemoteTokenRefreshMarginSeconds: Int = 60

    /// How long each discovery or token request to a remote target may take.
    public static let oauthRemoteDiscoveryTimeoutSeconds: Int = 30
}
