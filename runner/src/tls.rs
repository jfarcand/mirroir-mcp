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
// ABOUTME: The one place a reqwest client is started — every HTTP client the runner builds begins here.
// ABOUTME: Pins TLS to the ring provider and the bundled Mozilla roots, so a static binary needs no system CA store.

use std::sync::Arc;

use reqwest::{Client, ClientBuilder};
use rustls::crypto::{CryptoProvider, ring};
use rustls::{ClientConfig, RootCertStore};

use crate::error::Result;
use crate::http_error::HttpError;

/// The ring crypto provider, the only one the runner links (`deny.toml` bans the others).
#[expect(
    deprecated,
    reason = "deny.toml allows ring only; rustls deprecates its ring provider because it has no post-quantum key exchange"
)]
fn ring_provider() -> Arc<CryptoProvider> {
    Arc::new(ring::default_provider())
}

/// Start a `reqwest` client builder whose TLS is already configured.
///
/// The rustls config is built here and handed to reqwest pre-built, so reqwest
/// never looks for a process-default crypto provider — with the
/// `rustls-no-provider` feature it panics when none is installed. Trust comes
/// from `webpki-roots`, compiled into the binary, so certificate verification
/// behaves the same on a static-musl Linux build as on a desktop.
///
/// # Errors
///
/// [`HttpError::Tls`] if the ring provider rejects rustls's default
/// protocol versions.
pub fn client_builder() -> Result<ClientBuilder> {
    let roots = RootCertStore {
        roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
    };
    let config = ClientConfig::builder_with_provider(ring_provider())
        .with_safe_default_protocol_versions()
        .map_err(|source| HttpError::Tls { source })?
        .with_root_certificates(roots)
        .with_no_client_auth();
    Ok(Client::builder().tls_backend_preconfigured(config))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_preconfigured_rustls_backend_builds_a_client() -> Result<()> {
        // reqwest accepts a pre-built config only when it is the same rustls
        // version reqwest links; any other type is an "unknown" backend and
        // `build()` fails. Building here proves the two stay in step.
        client_builder()?
            .build()
            .map_err(|source| HttpError::Client { source })?;
        Ok(())
    }
}
