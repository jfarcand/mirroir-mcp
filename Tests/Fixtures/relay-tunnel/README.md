# Relay tunnel golden fixtures

Byte-exact test vectors of the relay tunnel protocol, version 1, copied unchanged from the
relay's specification at commit `d859954` (`docs/spec/fixtures/`).

`RelayTunnelFixtureTests` loads every case in `frames/valid`, `frames/invalid`, `signature`
and `proxy-v2`, and fails when a file here belongs to no case it runs. A fixture is never
edited to fit the codec: a codec that disagrees with a fixture is wrong.

The key in `signature/` is the public P-256 test key of RFC 6979, appendix A.2.5. It is for
tests only.
