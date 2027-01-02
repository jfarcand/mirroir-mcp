// ABOUTME: C header of the mirroir-relay-tui static library, written to match crates/mirroir-relay-tui/src/ffi.rs.
// ABOUTME: Swift sends JSON state and reads actions by value; no Rust-allocated memory crosses, so nothing is freed.

#ifndef MIRROIR_RELAY_TUI_H
#define MIRROIR_RELAY_TUI_H

#include <stdint.h>

/// The ABI version this header describes (ffi.rs `ABI_VERSION`).
#define MIRROIR_RELAY_TUI_ABI_VERSION 2u

/// `open` flags (app.rs `OPEN_FLAG_*`).
#define MIRROIR_RELAY_TUI_OPEN_FLAG_ASCII 1u
#define MIRROIR_RELAY_TUI_OPEN_FLAG_MONO 2u

/// Status codes returned by `open`, `draw` and `close` (error.rs `CODE_*`).
#define MIRROIR_RELAY_TUI_OK 0
#define MIRROIR_RELAY_TUI_NOT_A_TERMINAL 1
#define MIRROIR_RELAY_TUI_DUMB_TERMINAL 2
#define MIRROIR_RELAY_TUI_TERMINAL_ERROR 3
#define MIRROIR_RELAY_TUI_NULL_STATE 4
#define MIRROIR_RELAY_TUI_BAD_STATE 5
#define MIRROIR_RELAY_TUI_NOT_OPEN 6
#define MIRROIR_RELAY_TUI_ALREADY_OPEN 7
#define MIRROIR_RELAY_TUI_BAD_FLAGS 8

/// Action kinds (keys.rs `KIND_*`).
#define MIRROIR_RELAY_TUI_KIND_NONE 0u
#define MIRROIR_RELAY_TUI_KIND_QUIT 1u
#define MIRROIR_RELAY_TUI_KIND_RECHECK 2u
#define MIRROIR_RELAY_TUI_KIND_OPEN_FIX 3u
#define MIRROIR_RELAY_TUI_KIND_OPEN_PAIR_PAGE 4u
#define MIRROIR_RELAY_TUI_KIND_CONFIRM_YES 5u
#define MIRROIR_RELAY_TUI_KIND_CONFIRM_NO 6u
#define MIRROIR_RELAY_TUI_KIND_ACCEPT_TERMS 7u
#define MIRROIR_RELAY_TUI_KIND_OPEN_TERMS 8u
#define MIRROIR_RELAY_TUI_KIND_REFUSE 9u
#define MIRROIR_RELAY_TUI_KIND_REMOVE 10u
#define MIRROIR_RELAY_TUI_KIND_COPY 11u
#define MIRROIR_RELAY_TUI_KIND_FAILED 12u
#define MIRROIR_RELAY_TUI_KIND_KEY 13u

/// The `index` of a key action that is no character (keys.rs `KEY_*`).
#define MIRROIR_RELAY_TUI_KEY_UP 0x110000u
#define MIRROIR_RELAY_TUI_KEY_DOWN 0x110001u
#define MIRROIR_RELAY_TUI_KEY_ENTER 0x110002u
#define MIRROIR_RELAY_TUI_KEY_ESC 0x110003u
#define MIRROIR_RELAY_TUI_KEY_BACKSPACE 0x110004u

/// The `index` of a copy action (keys.rs `CopyTarget`).
#define MIRROIR_RELAY_TUI_COPY_CODE 0u
#define MIRROIR_RELAY_TUI_COPY_MCP_URL 1u
#define MIRROIR_RELAY_TUI_COPY_LINK 2u

/// An action: `index` is a row (open_fix, refuse, remove), a copy target (copy), a status
/// code (failed) or a key (key: a Unicode scalar value or a KEY code); 0 when unused.
typedef struct {
    uint32_t kind;
    uint32_t index;
} mirroir_relay_tui_action;

/// The ABI version of the linked library.
uint32_t mirroir_relay_tui_abi_version(void);

/// Opens the terminal app. Returns OK, NOT_A_TERMINAL, DUMB_TERMINAL, TERMINAL_ERROR,
/// ALREADY_OPEN or BAD_FLAGS.
int32_t mirroir_relay_tui_open(uint32_t flags);

/// Draws a JSON snapshot. `state_json` is null or a NUL-terminated string valid for the call.
/// Returns OK, NULL_STATE, BAD_STATE, NOT_OPEN or TERMINAL_ERROR; only TERMINAL_ERROR ends
/// the session.
int32_t mirroir_relay_tui_draw(const char *state_json);

/// Waits up to `timeout_ms` for a key; KIND_NONE on timeout, KIND_FAILED (index = code) when
/// the terminal fails or no session is open.
mirroir_relay_tui_action mirroir_relay_tui_next_action(uint32_t timeout_ms);

/// Closes the terminal app and restores the terminal. Returns OK or NOT_OPEN.
int32_t mirroir_relay_tui_close(void);

/// Restores the terminal. Idempotent and takes no session lock; call it from a normal thread
/// (a signal DispatchSource), never from an async signal handler.
void mirroir_relay_tui_restore(void);

/// The static message of a status code. Never null; never freed.
const char *mirroir_relay_tui_error_message(int32_t code);

#endif
