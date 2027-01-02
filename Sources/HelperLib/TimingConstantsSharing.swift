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

    /// The sign-ins kept for the browser let in to a share; an older one is dropped.
    public static let sharingGrantsPerGuest: Int = 8

    /// Connections closer together than this are one visit.
    public static let sharingVisitGapSeconds: Int = 120
}
