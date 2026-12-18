# Cert Spotter fixtures

Real, public data for the certificate watch's tests:

- `issuances-4sesembvkosw6o3t.json`: the reply of Cert Spotter's
  `GET /v1/issuances?domain=4sesembvkosw6o3t.relay.mirroir.dev&match_wildcards=true&expand=dns_names`,
  as it came on 2026-12-18.
- `leaf-4sesembvkosw6o3t.pem`: the certificate that issuance describes, as served. The SHA-256 of
  its DER SubjectPublicKeyInfo is the reply's `pubkey_sha256`.

Both are in the public Certificate Transparency logs; neither holds a key.
