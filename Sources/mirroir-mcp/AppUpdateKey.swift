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
// ABOUTME: The public half of the key that signs the menu bar app's updates; scripts/update-key.swift made it.
// ABOUTME: An installed app trusts only this key, so replacing it leaves every installed app without one-click updates.

import Foundation

enum AppUpdateKey {
    /// Ed25519, base64. The release workflow holds the other half as UPDATE_SIGNING_KEY.
    static let publicKey = "jpFjUuKqBxiT0dTPpgvU5+2FjDCh/eX5iOCmoVGlx6A="
}
