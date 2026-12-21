// Synchronous host adapter, minimal Rust + embedded Trealla control (R3).
//
// Reads at most 1 MiB of the host event, validates UTF-8 and strict JSON,
// spawns the sibling private MCP service, and turns the reply into the
// documented hook output. Every failure path prints LATCHGUARD: authorization
// unavailable. and exits 2. A deadline of eight seconds covers spawn, handshake
// and call; timed-out children are killed and reaped.

#![allow(dead_code)]

#[path = "core.rs"]
mod core;
#[path = "protocol.rs"]
mod protocol;

use std::ffi::c_void;
use std::io::Write;
use std::os::unix::io::AsRawFd;
use std::process::{ChildStdin, ChildStdout, Command, Stdio};
use std::time::{Duration, Instant};

use core::JsonValue;
use protocol::Verdict;

const CONSULT_TIMEOUT: Duration = Duration::from_secs(8);

#[repr(C)]
struct PollFd {
    fd: i32,
    events: i16,
    revents: i16,
}

extern "C" {
    fn poll(fds: *mut PollFd, nfds: u64, timeout: i32) -> i32;
    fn read(fd: i32, buf: *mut c_void, count: usize) -> isize;
    fn write(fd: i32, buf: *const c_void, count: usize) -> isize;
}

const POLLIN: i16 = 0x1;
const POLLOUT: i16 = 0x4;
const POLLERR: i16 = 0x8;
const POLLHUP: i16 = 0x10;
const POLLNVAL: i16 = 0x20;
const EINTR: i32 = 4;
const EAGAIN: i32 = 11;

struct Event {
    hook_event_name: String,
    tool_name: String,
    has_command: bool,
    command: JsonValue,
}

fn parse_event(bytes: &[u8]) -> Option<Event> {
    let root = core::json_parse(bytes)?;
    if !matches!(root, JsonValue::Object(_)) {
        return None;
    }
    let hook_event_name = root
        .get("hook_event_name")
        .and_then(JsonValue::as_str)?
        .to_string();
    let tool_name = root.get("tool_name").and_then(JsonValue::as_str)?.to_string();
    let tool_input = root.get("tool_input")?;
    if !matches!(tool_input, JsonValue::Object(_)) {
        return None;
    }
    let (has_command, command) = match tool_input.get("command") {
        Some(value) => (true, value.clone()),
        None => (false, JsonValue::Null),
    };
    Some(Event {
        hook_event_name,
        tool_name,
        has_command,
        command,
    })
}

// Remaining time until the shared deadline, in milliseconds, rounded up.
fn remaining_ms(deadline: Instant) -> Option<i32> {
    let now = Instant::now();
    if now >= deadline {
        return None;
    }
    let remaining = deadline.duration_since(now);
    let nanos = remaining.as_nanos();
    let mut ms = (nanos + 999_999) / 1_000_000;
    if ms > i32::MAX as u128 {
        ms = i32::MAX as u128;
    }
    if ms < 1 {
        ms = 1;
    }
    Some(ms as i32)
}

// Waits until `fd` is ready for `events`, bounded by the deadline.
fn wait_fd(fd: i32, events: i16, deadline: Instant) -> Option<i16> {
    loop {
        let ms = remaining_ms(deadline)?;
        let mut descriptor = PollFd {
            fd,
            events,
            revents: 0,
        };
        let result = unsafe { poll(&mut descriptor, 1, ms) };
        if result < 0 {
            let errno = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
            if errno == EINTR {
                continue;
            }
            return None;
        }
        if result == 0 {
            return None;
        }
        return Some(descriptor.revents);
    }
}

// Writes all bytes to a pipe, polling for space. Chunks stay at or below
// PIPE_BUF so a reported writable pipe accepts each chunk without blocking.
fn write_all_deadline(fd: i32, data: &[u8], deadline: Instant) -> bool {
    if data.is_empty() {
        return true;
    }
    let mut offset = 0usize;
    while offset < data.len() {
        let revents = match wait_fd(fd, POLLOUT, deadline) {
            Some(r) => r,
            None => return false,
        };
        if revents & (POLLERR | POLLHUP | POLLNVAL) != 0 {
            return false;
        }
        let chunk = (data.len() - offset).min(4096);
        let written = unsafe {
            write(
                fd,
                data[offset..].as_ptr() as *const c_void,
                chunk,
            )
        };
        if written < 0 {
            let errno = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
            if errno == EINTR || errno == EAGAIN {
                continue;
            }
            return false;
        }
        if written == 0 {
            return false;
        }
        offset += written as usize;
    }
    true
}

fn send_line(fd: i32, message: &str, deadline: Instant) -> bool {
    let mut data = Vec::with_capacity(message.len() + 1);
    data.extend_from_slice(message.as_bytes());
    data.push(b'\n');
    write_all_deadline(fd, &data, deadline)
}

// Reads one newline-terminated line, bounded by `limit` bytes excluding the
// newline. Exactly `limit` bytes plus newline is accepted.
fn read_line_deadline(fd: i32, deadline: Instant, limit: usize) -> Option<Vec<u8>> {
    let mut buffer: Vec<u8> = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        let revents = wait_fd(fd, POLLIN, deadline)?;
        if revents & POLLNVAL != 0 || revents & POLLERR != 0 {
            return None;
        }
        if revents & (POLLIN | POLLHUP) == 0 {
            return None;
        }
        let available = limit + 1 - buffer.len();
        let want = available.min(chunk.len());
        let n = unsafe { read(fd, chunk.as_mut_ptr() as *mut c_void, want) };
        if n < 0 {
            let errno = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
            if errno == EINTR || errno == EAGAIN {
                continue;
            }
            return None;
        }
        if n == 0 {
            return None;
        }
        buffer.extend_from_slice(&chunk[..n as usize]);
        if let Some(index) = buffer.iter().position(|&b| b == b'\n') {
            if index > limit {
                return None;
            }
            return Some(buffer[..index].to_vec());
        }
        if buffer.len() > limit {
            return None;
        }
    }
}

fn consult_io(
    write_fd: i32,
    read_fd: i32,
    event: &Event,
    deadline: Instant,
) -> Verdict {
    // 1. initialize
    let initialize = protocol::initialize_request(0, "latchguard-rust-trealla");
    if !send_line(write_fd, &initialize, deadline) {
        return Verdict::Unavailable;
    }
    let line = match read_line_deadline(read_fd, deadline, protocol::MAX_RESPONSE_LINE) {
        Some(line) => line,
        None => return Verdict::Unavailable,
    };
    let init_result = match protocol::parse_response(&line, 0) {
        Some(result) => result,
        None => return Verdict::Unavailable,
    };
    if !protocol::validate_initialize(&init_result) {
        return Verdict::Unavailable;
    }

    // 2. notifications/initialized
    if !send_line(write_fd, &protocol::initialized_notification(), deadline) {
        return Verdict::Unavailable;
    }

    // 3. tools/call authorize
    let call = protocol::call_request(
        1,
        &event.tool_name,
        event.has_command,
        &event.command,
    );
    if !send_line(write_fd, &call, deadline) {
        return Verdict::Unavailable;
    }
    let reply_line = match read_line_deadline(read_fd, deadline, protocol::MAX_RESPONSE_LINE) {
        Some(line) => line,
        None => return Verdict::Unavailable,
    };
    let result = match protocol::parse_response(&reply_line, 1) {
        Some(result) => result,
        None => return Verdict::Unavailable,
    };
    protocol::interpret_call_result(&result)
}

fn consult_with(service_path: &str, event: &Event) -> Verdict {
    let mut child = match Command::new(service_path)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
    {
        Ok(child) => child,
        Err(_) => return Verdict::Unavailable,
    };
    let stdin = child.stdin.take();
    let stdout = child.stdout.take();
    let verdict = match (stdin, stdout) {
        (Some(stdin), Some(stdout)) => {
            let deadline = Instant::now() + CONSULT_TIMEOUT;
            hold_and_consult(stdin, stdout, event, deadline)
        }
        _ => Verdict::Unavailable,
    };
    let _ = child.kill();
    let _ = child.wait();
    verdict
}

// Keeps both pipe handles alive for the whole exchange and drops them before
// returning to the caller, which then kills and reaps the child.
fn hold_and_consult(
    stdin: ChildStdin,
    stdout: ChildStdout,
    event: &Event,
    deadline: Instant,
) -> Verdict {
    consult_io(stdin.as_raw_fd(), stdout.as_raw_fd(), event, deadline)
}

fn write_stdout(bytes: &[u8]) -> bool {
    let stdout = std::io::stdout();
    let mut lock = stdout.lock();
    lock.write_all(bytes).is_ok() && lock.flush().is_ok()
}

fn write_stderr(bytes: &[u8]) -> bool {
    let stderr = std::io::stderr();
    let mut lock = stderr.lock();
    lock.write_all(bytes).is_ok() && lock.flush().is_ok()
}

fn fail_unavailable() -> ! {
    let _ = write_stderr(format!("{}\n", core::UNAVAILABLE).as_bytes());
    std::process::exit(2);
}

fn main() {
    let raw = match core::read_event_bytes() {
        Some(raw) => raw,
        None => fail_unavailable(),
    };
    let event = match parse_event(&raw) {
        Some(event) => event,
        None => fail_unavailable(),
    };
    if event.hook_event_name != "PreToolUse" {
        fail_unavailable();
    }
    let executable = match core::executable_path() {
        Some(path) => path,
        None => fail_unavailable(),
    };
    let service_path = format!("{}/latchguard-mcp", core::path_dirname(&executable));
    let verdict = consult_with(&service_path, &event);
    match verdict {
        Verdict::Permit => {
            if write_stdout(b"{}\n") {
                std::process::exit(0);
            }
            fail_unavailable();
        }
        Verdict::Deny(reason) => {
            let message = format!("{}\n", reason);
            if !write_stderr(message.as_bytes()) {
                fail_unavailable();
            }
            std::process::exit(2);
        }
        Verdict::Unavailable => fail_unavailable(),
    }
}
