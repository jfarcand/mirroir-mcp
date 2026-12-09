# Pairing vectors for a connector

**Test-only data.** The key is the public test key of RFC 6979 appendix A.2.5. Never pair
or enrol it on a relay.

These two files are what a connector produces, parses and can observe on the wire when it
pairs a Mac with the device authorization grant of RFC 8628: the pairing sections 9.1 to
9.4 and 9.8 of the accounts specification. A connector must give the stated result for
every member and every case. Where a case and the connector disagree, the connector is
wrong.

| File | Holds |
|---|---|
| `pairing.json` | One pairing, field by field |
| `refused-requests.json` | 14 answers with `429` or `503`, and the wait a connector gives each |

## `pairing.json`

One flat object. A member ending in `_hex` is bytes in lowercase hexadecimal; every other
member is the text that goes on the wire or on the screen.

| Member | What a connector does with it |
|---|---|
| `description`, `test_only_warning` | Prose |
| `public_key_x963_hex` | The device public key: 65 bytes, uncompressed, first byte `04` |
| `device_public_key_param` | That key in base64url without padding: the `device_public_key` parameter it sends |
| `jwk_thumbprint_sha256_hex` | The RFC 7638 thumbprint of that key, which it computes |
| `fingerprint` | The first 8 bytes of the thumbprint in four groups: what it shows beside the user code |
| `device_name` | The `device_name` parameter it sends |
| `device_authorization_request_body` | The body of its device authorization request, byte for byte when the parameters are written in this order |
| `device_code` | The `device_code` it is answered, keeps in memory and sends back |
| `user_code_display` | The `user_code` it is answered and shows as it is |
| `token_request_body` | The body of its token request, byte for byte when the parameters are written in this order |
| `enrolment_token` | The `enrolment_token` a `200` of the token request delivers |
| `rate_limited_response_body` | The body of a `429` |
| `temporarily_unavailable_response_body` | The body of a `503` |

## `refused-requests.json`

A case is one answer of a device endpoint: `name`, `description`, `status` (a number),
`retry_after` (the text of the header, or null when the answer has none), `body` (the text
of the body, which in three cases is not the body the specification gives that status),
the connector's `interval_secs` when the answer arrives (a number), and `wait_secs`, the
least time before its next request (a number). In every case the connector goes on: none
ends a pairing.

A connector must give `wait_secs` from `status`, `retry_after` and `interval_secs` alone;
a test passes `body` to show that it changes nothing. `retry_after` is read as the
`delay-seconds` of RFC 9110 section 10.2.3, one or more ASCII digits and nothing else: six
cases hold a value that is not in that form or is above 600. The member `wait` of the file
says the rule in one sentence.

The 13 cases whose `interval_secs` is 5 hold as they are for the device authorization
request, which has no interval of its own and uses 5. The case whose `interval_secs` is 10
is a poll only: no pairing exists before the device authorization request is answered, so
no `slow_down` has changed an interval.
