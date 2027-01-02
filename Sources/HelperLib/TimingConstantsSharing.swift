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
// ABOUTME: Lifetimes, limits and history lengths of sharing the iPhone with named guests who can only watch.
// ABOUTME: Fixed values: a share never lasts for ever, and no setting can make it.

/// The numbers of sharing. Every duration is in seconds.
extension TimingConstants {

    /// How long a share lasts when the owner does not say.
    public static let sharingDefaultLifetimeSeconds: Int = 8 * 3_600

    /// The furthest ahead a share may end, when it is made and when it gets more time.
    public static let sharingMaxLifetimeSeconds: Int = 30 * 24 * 3_600

    /// How long a link can be used, unless its share ends sooner.
    public static let sharingLinkLifetimeSeconds: Int = 24 * 3_600

    /// Wrong codes after which a guest's request and its link are cancelled.
    public static let sharingMaxWrongCodes: Int = 5

    /// How long a guest's request waits for the owner.
    public static let sharingRequestLifetimeSeconds: Int = 300

    /// Longest guest name, in characters.
    public static let sharingMaxNameCharacters: Int = 40

    /// The links a share remembers, newest last. An older one is answered as an unknown link is.
    public static let sharingLinksPerShare: Int = 16

    /// The most shares that can be live at once.
    public static let sharingMaxShares: Int = 50

    /// Connections closer together than this are one visit.
    public static let sharingVisitGapSeconds: Int = 120

    /// The most lines of activity kept for one share.
    public static let sharingEventsPerShare: Int = 500

    /// How often the time of an open visit is saved: what a crash can lose.
    public static let sharingLogSaveSeconds: Int = 60

    /// How often a serve without guests forgets what is too old about past ones.
    public static let sharingForgetSeconds: Int = 3_600

    /// How long an End waits for the guest's connection to be gone before it says it still is closing.
    public static let sharingCutWaitSeconds: Double = 1

    /// How long a browser signed in as the owner stays so without being used.
    public static let sharingSignInUnusedSeconds: Int = 30 * 24 * 3_600

    /// How long a browser signed in as the owner stays so at most.
    public static let sharingSignInMaxSeconds: Int = 180 * 24 * 3_600

    /// How often the use of a signed-in browser is written down.
    public static let sharingSignInUseSavedSeconds: Int = 3_600

    /// Pages of the list each signed-in browser has open, whose rows are remembered.
    public static let sharingViewsPerBrowser: Int = 8

    /// The most browsers signed in as the owner; the one unused for longest makes room.
    public static let sharingMaxSignedInBrowsers: Int = 20

    /// Connections share.sock serves at once: the app, a terminal, and a few commands.
    public static let sharingMaxSocketConnections: Int = 16

    /// Longest line read from share.sock, in bytes: room for every share and those that ended.
    public static let sharingMaxReplyBytes: Int = 1_024 * 1_024

    /// The most ended shares a list shows, the last ended first.
    public static let sharingMaxEndedShown: Int = 200

    /// How long a browser that was let in is still told "Sharing has ended".
    public static let sharingEndedKnownSeconds: Int = 14 * 24 * 3_600

    /// Pages of a link, a code or the picture one address may load in a window of `oauthRateWindowSeconds`.
    public static let sharingPagesPerWindow: Int = 120

    /// Times the page with the picture may ask its state in a window, for each share.
    public static let sharingStatesPerWindow: Int = 60

    /// Times the picture may be opened in a window, for each share.
    public static let sharingSocketsPerWindow: Int = 30

    /// Viewer places no guest can take, so the owner can always look.
    public static let sharingPlacesKeptForOwner: Int = 1

    /// Costly requests a share may make at once: a few when a page opens, and a few more if it is reloaded.
    public static let sharingCostlyRequestBurst: Int = 12

    /// Seconds after which a share may make one more costly request.
    public static let sharingCostlyRequestSeconds: Int = 5

    /// How often a guest's open page is sent a few bytes: a relay cuts a
    /// connection on which nothing moved for 600 seconds, as with a still screen.
    public static let sharingKeepAliveSeconds: Int = 200

    /// How long a command waits for serve's answer to one request.
    public static let sharingAnswerSeconds: Int = 5

    /// How long the terminal app keeps a link, shown only once, on screen whatever was typed ahead.
    public static let sharingLinkHoldSeconds: Double = 1
}
