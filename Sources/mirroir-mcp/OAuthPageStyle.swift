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
// ABOUTME: The look of the authorization pages: the mirroir.dev tokens as a sign-in card with notices,
// ABOUTME: inline in each page and allowed by its CSP hash, and the mirroir robot as inline SVG markup.

/// The stylesheet and the logo of the authorization pages, so a person going from
/// mirroir.dev to "Approve on your Mac" sees one product.
///
/// Source: `website/src/styles/global.css`. The colour and font custom properties are its
/// `:root` block, copied as they are.
///
/// | Token | Value | Use |
/// |---|---|---|
/// | `--font-body`, `--font-mono` | system stacks | `:root` (the site loads no web font) |
/// | `--color-bg` | `#2e1f0f` | the card; the `html` gradient `#1a1008` > `#2e1f0f` > `#3d2a16` |
/// | `--color-text` | `#f5f0eb` | body text and headings |
/// | `--color-muted` | `#c8b8a0` | secondary text and the footer |
/// | `--color-border` | `#4a3828` | the card, panels, fields |
/// | `--color-code-bg` | `#241a0d` | code, panels, fields |
/// | `--color-accent` | `#4da3ff` | links, the focus ring, an information notice |
/// | `--color-brand` | `#4ade80` | the primary button, a success notice; hover `#6ee7a0`, text `#1a1008` |
/// | `--color-error` | `#ff8a7a` | an error notice (not in global.css; 6.9:1 on the card) |
/// | `--color-warning` | `#fbbf24` | a warning notice (not in global.css; 9.5:1 on the card) |
///
/// Layout: the logo and wordmark above a centred card 440 px wide, the footer below; an
/// 8 px spacing scale; every control at least 44 px tall. The site has one dark theme and
/// no `prefers-color-scheme` rule, so neither does this stylesheet. It names no URL: the
/// pages' CSP (`default-src 'none'`) loads nothing.
enum OAuthPageStyle {

    /// The pages' whole stylesheet. Its SHA-256 is the CSP's one `style-src`.
    static let stylesheet = """
        :root{--font-body:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,Oxygen,Ubuntu,Cantarell,\
        "Fira Sans","Droid Sans","Helvetica Neue",sans-serif;\
        --font-mono:"SF Mono",SFMono-Regular,ui-monospace,"DejaVu Sans Mono",Menlo,Consolas,monospace;\
        --color-bg:#2e1f0f;--color-text:#f5f0eb;--color-muted:#c8b8a0;--color-border:#4a3828;\
        --color-code-bg:#241a0d;--color-accent:#4da3ff;--color-brand:#4ade80;--color-brand-hover:#6ee7a0;\
        --color-on-brand:#1a1008;--color-error:#ff8a7a;--color-warning:#fbbf24;\
        --space-1:8px;--space-2:16px;--space-3:24px;--space-4:32px;--space-6:48px;--control:44px}\
        *,*::before,*::after{box-sizing:border-box}\
        html{color-scheme:dark;min-height:100%;font-family:var(--font-body);color:var(--color-text);\
        background:#3d2a16 linear-gradient(180deg,#1a1008 0%,#2e1f0f 40%,#3d2a16 100%) no-repeat;\
        line-height:1.5;-webkit-font-smoothing:antialiased}\
        body{margin:0}\
        .shell{display:flex;flex-direction:column;gap:var(--space-3);width:100%;\
        max-width:calc(440px + 2 * var(--space-2));min-height:100vh;margin:0 auto;\
        padding:var(--space-6) var(--space-2) var(--space-4)}\
        .brand{display:flex;align-items:center;justify-content:center;gap:var(--space-1)}\
        .logo{display:block;flex:none}\
        .wordmark{font-size:1.375rem;font-weight:700;letter-spacing:-0.02em}\
        .card{padding:var(--space-4);background:var(--color-bg);border:1px solid var(--color-border);\
        border-radius:12px;box-shadow:0 8px 24px rgba(0,0,0,.35);overflow-wrap:anywhere}\
        .card>:last-child{margin-bottom:0}\
        .site-footer{margin-top:auto;text-align:center;font-size:.8125rem;color:var(--color-muted)}\
        .site-footer a{display:inline-flex;align-items:center;min-height:var(--control);padding:0 4px;\
        color:var(--color-muted);text-decoration:none}\
        .site-footer a:hover{color:var(--color-text);text-decoration:underline}\
        h1{margin:0 0 var(--space-2);font-size:1.5rem;font-weight:600;letter-spacing:-0.01em;line-height:1.25}\
        p{margin:0 0 var(--space-2)}\
        a{color:var(--color-accent);text-underline-offset:.15em}\
        :focus-visible{outline:2px solid var(--color-accent);outline-offset:2px}\
        code{font-family:var(--font-mono);font-size:.875em;background:var(--color-code-bg);\
        padding:2px 6px;border-radius:4px;overflow-wrap:anywhere}\
        .hint{color:var(--color-muted);font-size:.875rem}\
        .about{color:var(--color-muted)}\
        .mark{margin-bottom:var(--space-3);padding:12px;border:1px solid var(--color-border);border-radius:8px;\
        background:var(--color-code-bg);text-align:center}\
        .mark code{padding:0;background:none;font-size:1.75rem;font-weight:600;letter-spacing:.06em}\
        dl{display:grid;grid-template-columns:max-content minmax(0,1fr);gap:var(--space-1) var(--space-2);\
        margin:0 0 var(--space-3);padding:var(--space-2);border:1px solid var(--color-border);border-radius:8px;\
        background:var(--color-code-bg);font-size:.9375rem}\
        dt{color:var(--color-muted)}dd{margin:0;min-width:0;overflow-wrap:anywhere}\
        .notice{padding:12px var(--space-2);border:1px solid var(--color-border);\
        border-left:4px solid var(--color-accent);border-radius:8px;background:var(--color-code-bg);\
        color:var(--color-text);font-size:.9375rem}\
        .notice.info{background:#1f2228}\
        .notice.success{border-left-color:var(--color-brand);background:#1c2617}\
        .notice.warning{border-left-color:var(--color-warning);background:#2f2410}\
        .notice.error{border-left-color:var(--color-error);background:#33190f}\
        form{margin:0 0 var(--space-2)}\
        label{display:block;margin-bottom:var(--space-1);font-size:.875rem;font-weight:500;color:var(--color-muted)}\
        input{display:block;width:100%;min-height:var(--control);margin-bottom:var(--space-2);padding:10px 12px;\
        border:1px solid var(--color-border);border-radius:6px;background:var(--color-code-bg);\
        color:var(--color-text);font-family:var(--font-mono);font-size:1rem;transition:border-color .15s}\
        input.digits{font-size:1.375rem;letter-spacing:.12em;text-align:center}\
        input:focus{border-color:var(--color-accent)}\
        button{display:block;width:100%;min-height:var(--control);padding:10px var(--space-3);\
        border:1px solid transparent;border-radius:6px;background:var(--color-brand);color:var(--color-on-brand);\
        font-family:var(--font-body);font-size:1rem;font-weight:600;cursor:pointer;transition:background .15s}\
        button:hover{background:var(--color-brand-hover)}\
        @media (max-width:480px){.shell{padding:var(--space-4) var(--space-2) var(--space-3)}\
        .card{padding:var(--space-3) var(--space-2)}\
        dl{grid-template-columns:minmax(0,1fr);gap:0}dd{margin-bottom:var(--space-1)}}
        """

    /// The mirroir robot of mirroir.dev (`website/public/logo-robot.svg`), as inline SVG
    /// markup: the CSP loads no image, and inline markup fetches nothing. Its gradients are
    /// named for the logo, and it carries presentation attributes only, which `style-src`
    /// does not govern.
    static let logo = """
        <svg class="logo" viewBox="0 0 128 128" width="40" height="40" fill="none" aria-hidden="true" \
        focusable="false"><defs>\
        <linearGradient id="mirroir-logo-body" x1="0" y1="0" x2="0" y2="1">\
        <stop offset="0%" stop-color="#6bb87a"/><stop offset="100%" stop-color="#3d7a4a"/></linearGradient>\
        <linearGradient id="mirroir-logo-eyes" x1="0" y1="0" x2="0" y2="1">\
        <stop offset="0%" stop-color="#6ee7a0"/><stop offset="100%" stop-color="#34d670"/></linearGradient>\
        <linearGradient id="mirroir-logo-frame" x1="0" y1="0" x2="0" y2="1">\
        <stop offset="0%" stop-color="#3d2a16"/><stop offset="100%" stop-color="#2e1f0f"/></linearGradient></defs>\
        <rect x="6" y="6" width="116" height="116" rx="28" fill="url(#mirroir-logo-frame)"/>\
        <rect x="10" y="10" width="108" height="108" rx="24" fill="#2e1f0f"/>\
        <line x1="44" y1="28" x2="84" y2="28" stroke="url(#mirroir-logo-body)" stroke-width="4.5" \
        stroke-linecap="round"/>\
        <line x1="64" y1="28" x2="64" y2="38" stroke="url(#mirroir-logo-body)" stroke-width="4.5" \
        stroke-linecap="round"/>\
        <circle cx="64" cy="25" r="5" fill="url(#mirroir-logo-body)"/>\
        <rect x="30" y="42" width="68" height="50" rx="16" stroke="url(#mirroir-logo-body)" stroke-width="5" \
        fill="none"/>\
        <line x1="30" y1="64" x2="20" y2="64" stroke="url(#mirroir-logo-body)" stroke-width="4.5" \
        stroke-linecap="round"/>\
        <line x1="98" y1="64" x2="108" y2="64" stroke="url(#mirroir-logo-body)" stroke-width="4.5" \
        stroke-linecap="round"/>\
        <circle cx="50" cy="60" r="8" fill="url(#mirroir-logo-eyes)"/>\
        <circle cx="78" cy="60" r="8" fill="url(#mirroir-logo-eyes)"/>\
        <path d="M46 76 Q64 86 82 76" stroke="url(#mirroir-logo-body)" stroke-width="4" stroke-linecap="round" \
        fill="none"/></svg>
        """
}
