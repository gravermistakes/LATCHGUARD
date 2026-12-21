// Embedded Trealla Prolog engine interface for the minimal Rust R3 control.
//
// Narrow engine-independent interface:
//   initialize(trusted_engine_configuration)  Engine::initialize
//   authorize(validated_policy, validated_request)  Engine::authorize
//   reset_or_discard_request_state()          no-op: no facts are asserted
//   shutdown()                                Drop calls pl_destroy
//
// Untrusted strings are never placed in Prolog source. The service generates
// lowercase hex atoms for validated allow entries and the request command and
// calls the fixed trusted predicate authorize/2. The generated query contains
// only hex digits and punctuation.

use std::ffi::CString;
use std::os::raw::{c_char, c_int, c_uint, c_void};
use std::ptr;

pub const MAX_PROGRAM_BYTES: usize = 65536;
pub const MAX_QUERY_BYTES: usize = 32 * 1024;
pub const MAX_ENTRY_LEN: usize = 128;

#[repr(C)]
pub struct PlEngine {
    _private: [u8; 0],
}

#[repr(C)]
pub struct PlSubQuery {
    _private: [u8; 0],
}

extern "C" {
    fn pl_create() -> *mut PlEngine;
    fn pl_destroy(pl: *mut PlEngine);
    fn pl_consult_text(
        pl: *mut PlEngine,
        source: *const u8,
        source_len: usize,
        source_name: *const c_char,
    ) -> bool;
    fn pl_query(
        pl: *mut PlEngine,
        expr: *const c_char,
        q: *mut *mut PlSubQuery,
        yield_time_in_ms: c_uint,
    ) -> bool;
    fn pl_redo(q: *mut PlSubQuery) -> bool;
    fn pl_done(q: *mut PlSubQuery) -> bool;
    fn get_error(pl: *mut PlEngine) -> bool;
    fn get_status(pl: *mut PlEngine) -> bool;
    fn set_quiet(pl: *mut PlEngine);
    fn set_dump_vars(pl: *mut PlEngine, onoff: c_int);
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Verdict {
    Permit,
    Deny,
    Unavailable,
}

pub struct Engine {
    pl: *mut PlEngine,
    ready: bool,
}

impl Engine {
    pub fn unavailable() -> Self {
        Engine {
            pl: ptr::null_mut(),
            ready: false,
        }
    }

    // initialize(trusted_engine_configuration): create the engine and consult
    // the fixed trusted program. Any failure leaves the engine not ready, so
    // every authorization request later returns unavailable.
    pub fn initialize(program: &[u8]) -> Self {
        if program.is_empty() || program.len() > MAX_PROGRAM_BYTES {
            return Engine::unavailable();
        }
        unsafe {
            let pl = pl_create();
            if pl.is_null() {
                return Engine::unavailable();
            }
            set_quiet(pl);
            set_dump_vars(pl, 0);
            let name = b"latchguard_r3_policy.pl\0";
            let loaded = pl_consult_text(
                pl,
                program.as_ptr(),
                program.len(),
                name.as_ptr() as *const c_char,
            );
            if !loaded || get_error(pl) {
                pl_destroy(pl);
                return Engine::unavailable();
            }
            Engine { pl, ready: true }
        }
    }

    // The trusted predicate is deterministic and policy entries are passed per
    // query (never asserted), so no request state persists between calls.
    pub fn reset_or_discard_request_state(&mut self) {}

    // authorize(validated_policy, validated_request): ask the embedded engine
    // whether the request command exactly equals one validated allow entry.
    pub fn authorize(&mut self, allow: &[String], command: &str) -> Verdict {
        if !self.ready || self.pl.is_null() {
            return Verdict::Unavailable;
        }
        // No allow entry can exceed 128 bytes, so a longer request cannot match.
        if command.len() > MAX_ENTRY_LEN {
            return Verdict::Deny;
        }

        let mut query = String::from("authorize([");
        for (index, entry) in allow.iter().enumerate() {
            if index > 0 {
                query.push(',');
            }
            push_hex_atom(&mut query, entry);
        }
        query.push_str("],");
        push_hex_atom(&mut query, command);
        query.push(')');
        if query.len() > MAX_QUERY_BYTES {
            return Verdict::Unavailable;
        }

        let expr = match CString::new(query) {
            Ok(value) => value,
            Err(_) => return Verdict::Unavailable,
        };

        unsafe {
            let mut q: *mut PlSubQuery = ptr::null_mut();
            let started = pl_query(self.pl, expr.as_ptr(), &mut q, 0);
            if !started || get_error(self.pl) {
                if !q.is_null() {
                    pl_done(q);
                }
                return Verdict::Unavailable;
            }
            if q.is_null() {
                return Verdict::Unavailable;
            }
            if !get_status(self.pl) {
                pl_done(q);
                if get_error(self.pl) {
                    return Verdict::Unavailable;
                }
                return Verdict::Deny;
            }
            // The trusted predicate uses a cut; a second solution is unexpected
            // and fails closed. pl_redo destroys the query when it returns false.
            let more = pl_redo(q);
            if more {
                pl_done(q);
                return Verdict::Unavailable;
            }
            if get_error(self.pl) {
                return Verdict::Unavailable;
            }
            Verdict::Permit
        }
    }
}

impl Drop for Engine {
    // shutdown(): release the embedded engine.
    fn drop(&mut self) {
        if !self.pl.is_null() {
            unsafe {
                pl_destroy(self.pl);
            }
            self.pl = ptr::null_mut();
        }
        self.ready = false;
    }
}

const HEX_DIGITS: &[u8; 16] = b"0123456789abcdef";

// Writes one lowercase hex atom. The output contains only hex digits and the
// surrounding single quotes, so it is safe in the fixed trusted query even
// when the input contains quotes, escapes or NUL bytes.
fn push_hex_atom(out: &mut String, text: &str) {
    out.push('\'');
    for byte in text.as_bytes() {
        out.push(HEX_DIGITS[(byte >> 4) as usize] as char);
        out.push(HEX_DIGITS[(byte & 0x0f) as usize] as char);
    }
    out.push('\'');
}

// Keeps the c_void import used on all toolchains that warn on unused imports.
#[allow(dead_code)]
fn _assert_pointer_width(_: *const c_void) {}
