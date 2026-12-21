// Latchguard authorization core, minimal Rust control (R2).
//
// Std-only implementation of the v0.2.0 contract: strict JSON and UTF-8,
// exact allow-list policy validation loaded from the installation root for
// every decision, and fail-closed file access. No shell parsing, no execution.

#![allow(dead_code)]

use std::collections::HashSet;
use std::fs::{self, OpenOptions};
use std::io::Read;
use std::os::unix::fs::OpenOptionsExt;

pub const SCOPE_PREFIX: &str = "LATCHGUARD: outside authorized scope.";
pub const UNAVAILABLE: &str = "LATCHGUARD: authorization unavailable. The operator policy could not be read, parsed or validated. No command is authorized.";
pub const POLICY_VERSION: i64 = 1;
pub const MAX_ENTRIES: usize = 64;
pub const MAX_ENTRY_LEN: usize = 128;
pub const MAX_POLICY_BYTES: usize = 65536;
pub const NOTICE_HEAD: &str = "Latchguard restricts executable tool calls. Authorized:";
pub const NOTICE_TAIL: &str = " Ask the operator for expanded scope.";
pub const MAX_QUOTED_ENTRIES: usize = 8;
pub const JSON_MAX_DEPTH: usize = 128;

// Linux x86_64 O_NONBLOCK. Used only for the policy open, so a path swapped to
// a FIFO after the metadata check cannot make open(2) block indefinitely.
const O_NONBLOCK: i32 = 0o4000;

#[derive(Clone, Debug)]
pub enum JsonValue {
    Null,
    Bool(bool),
    Number { raw: String, int_value: Option<i64> },
    String(String),
    Array(Vec<JsonValue>),
    Object(Vec<(String, JsonValue)>),
}

impl JsonValue {
    pub fn as_str(&self) -> Option<&str> {
        match self {
            JsonValue::String(s) => Some(s.as_str()),
            _ => None,
        }
    }

    pub fn get(&self, key: &str) -> Option<&JsonValue> {
        match self {
            JsonValue::Object(members) => members
                .iter()
                .find(|(name, _)| name == key)
                .map(|(_, value)| value),
            _ => None,
        }
    }

    pub fn has(&self, key: &str) -> bool {
        self.get(key).is_some()
    }
}

struct Parser<'a> {
    s: &'a [u8],
    pos: usize,
    depth: usize,
}

impl<'a> Parser<'a> {
    fn skip_ws(&mut self) {
        while let Some(&b) = self.s.get(self.pos) {
            match b {
                b' ' | b'\t' | b'\n' | b'\r' => self.pos += 1,
                _ => return,
            }
        }
    }

    fn peek(&self) -> Option<u8> {
        self.s.get(self.pos).copied()
    }

    fn read_hex4(&mut self) -> Option<u32> {
        if self.pos + 4 > self.s.len() {
            return None;
        }
        let mut value = 0u32;
        for k in 0..4 {
            let digit = match self.s[self.pos + k] {
                b'0'..=b'9' => (self.s[self.pos + k] - b'0') as u32,
                b'a'..=b'f' => (self.s[self.pos + k] - b'a' + 10) as u32,
                b'A'..=b'F' => (self.s[self.pos + k] - b'A' + 10) as u32,
                _ => return None,
            };
            value = (value << 4) | digit;
        }
        self.pos += 4;
        Some(value)
    }

    fn parse_string(&mut self) -> Option<String> {
        if self.peek()? != b'"' {
            return None;
        }
        self.pos += 1;
        let mut out: Vec<u8> = Vec::new();
        loop {
            let b = *self.s.get(self.pos)?;
            if b == b'"' {
                self.pos += 1;
                return String::from_utf8(out).ok();
            }
            if b < 0x20 {
                return None;
            }
            if b != b'\\' {
                out.push(b);
                self.pos += 1;
                continue;
            }
            self.pos += 1;
            let esc = *self.s.get(self.pos)?;
            self.pos += 1;
            match esc {
                b'"' => out.push(b'"'),
                b'\\' => out.push(b'\\'),
                b'/' => out.push(b'/'),
                b'b' => out.push(0x08),
                b'f' => out.push(0x0C),
                b'n' => out.push(b'\n'),
                b'r' => out.push(b'\r'),
                b't' => out.push(b'\t'),
                b'u' => {
                    let unit = self.read_hex4()?;
                    let cp: u32;
                    if (0xD800..=0xDBFF).contains(&unit) {
                        if self.s.get(self.pos) != Some(&b'\\')
                            || self.s.get(self.pos + 1) != Some(&b'u')
                        {
                            return None;
                        }
                        self.pos += 2;
                        let low = self.read_hex4()?;
                        if !(0xDC00..=0xDFFF).contains(&low) {
                            return None;
                        }
                        cp = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
                    } else if (0xDC00..=0xDFFF).contains(&unit) {
                        return None;
                    } else {
                        cp = unit;
                    }
                    let ch = char::from_u32(cp)?;
                    let mut encoded = [0u8; 4];
                    out.extend_from_slice(ch.encode_utf8(&mut encoded).as_bytes());
                }
                _ => return None,
            }
        }
    }

    fn parse_number(&mut self) -> Option<JsonValue> {
        let start = self.pos;
        if self.peek() == Some(b'-') {
            self.pos += 1;
        }
        match self.peek()? {
            b'0' => self.pos += 1,
            b'1'..=b'9' => {
                self.pos += 1;
                while matches!(self.peek(), Some(b'0'..=b'9')) {
                    self.pos += 1;
                }
            }
            _ => return None,
        }
        let mut is_int = true;
        if self.peek() == Some(b'.') {
            is_int = false;
            self.pos += 1;
            if !matches!(self.peek(), Some(b'0'..=b'9')) {
                return None;
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        if matches!(self.peek(), Some(b'e') | Some(b'E')) {
            is_int = false;
            self.pos += 1;
            if matches!(self.peek(), Some(b'+') | Some(b'-')) {
                self.pos += 1;
            }
            if !matches!(self.peek(), Some(b'0'..=b'9')) {
                return None;
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        let raw = std::str::from_utf8(&self.s[start..self.pos]).ok()?.to_string();
        let int_value = if is_int {
            parse_i64_lexeme(&raw)
        } else {
            None
        };
        Some(JsonValue::Number { raw, int_value })
    }

    fn parse_array(&mut self) -> Option<JsonValue> {
        if self.depth >= JSON_MAX_DEPTH {
            return None;
        }
        self.depth += 1;
        let result = self.parse_array_body();
        self.depth -= 1;
        result
    }

    fn parse_array_body(&mut self) -> Option<JsonValue> {
        self.pos += 1; // '['
        let mut items = Vec::new();
        self.skip_ws();
        if self.peek() == Some(b']') {
            self.pos += 1;
            return Some(JsonValue::Array(items));
        }
        loop {
            let item = self.parse_value()?;
            items.push(item);
            self.skip_ws();
            match self.peek()? {
                b',' => self.pos += 1,
                b']' => {
                    self.pos += 1;
                    return Some(JsonValue::Array(items));
                }
                _ => return None,
            }
        }
    }

    fn parse_object(&mut self) -> Option<JsonValue> {
        if self.depth >= JSON_MAX_DEPTH {
            return None;
        }
        self.depth += 1;
        let result = self.parse_object_body();
        self.depth -= 1;
        result
    }

    fn parse_object_body(&mut self) -> Option<JsonValue> {
        self.pos += 1; // '{'
        let mut members = Vec::new();
        let mut seen: HashSet<String> = HashSet::new();
        self.skip_ws();
        if self.peek() == Some(b'}') {
            self.pos += 1;
            return Some(JsonValue::Object(members));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            if !seen.insert(key.clone()) {
                return None;
            }
            self.skip_ws();
            if self.peek()? != b':' {
                return None;
            }
            self.pos += 1;
            let value = self.parse_value()?;
            members.push((key, value));
            self.skip_ws();
            match self.peek()? {
                b',' => self.pos += 1,
                b'}' => {
                    self.pos += 1;
                    return Some(JsonValue::Object(members));
                }
                _ => return None,
            }
        }
    }

    fn parse_value(&mut self) -> Option<JsonValue> {
        self.skip_ws();
        match self.peek()? {
            b'{' => self.parse_object(),
            b'[' => self.parse_array(),
            b'"' => Some(JsonValue::String(self.parse_string()?)),
            b't' => {
                if self.s.get(self.pos..self.pos + 4) == Some(b"true") {
                    self.pos += 4;
                    Some(JsonValue::Bool(true))
                } else {
                    None
                }
            }
            b'f' => {
                if self.s.get(self.pos..self.pos + 5) == Some(b"false") {
                    self.pos += 5;
                    Some(JsonValue::Bool(false))
                } else {
                    None
                }
            }
            b'n' => {
                if self.s.get(self.pos..self.pos + 4) == Some(b"null") {
                    self.pos += 4;
                    Some(JsonValue::Null)
                } else {
                    None
                }
            }
            b'-' | b'0'..=b'9' => self.parse_number(),
            _ => None,
        }
    }
}

fn parse_i64_lexeme(raw: &str) -> Option<i64> {
    let digits = raw.strip_prefix('-').unwrap_or(raw);
    if digits.is_empty() || digits.len() > 19 {
        return None;
    }
    raw.parse::<i64>().ok()
}

// Parses exactly one complete JSON value. Invalid UTF-8 and trailing data are
// rejected here, so every caller validates the whole input.
pub fn json_parse(bytes: &[u8]) -> Option<JsonValue> {
    if std::str::from_utf8(bytes).is_err() {
        return None;
    }
    let mut parser = Parser {
        s: bytes,
        pos: 0,
        depth: 0,
    };
    let value = parser.parse_value()?;
    parser.skip_ws();
    if parser.pos != bytes.len() {
        return None;
    }
    Some(value)
}

pub fn write_json_string(out: &mut String, text: &str) {
    out.push('"');
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{0008}' => out.push_str("\\b"),
            '\u{000C}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                out.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

pub fn write_json_value(out: &mut String, value: &JsonValue) {
    match value {
        JsonValue::Null => out.push_str("null"),
        JsonValue::Bool(true) => out.push_str("true"),
        JsonValue::Bool(false) => out.push_str("false"),
        JsonValue::Number { raw, .. } => out.push_str(raw),
        JsonValue::String(s) => write_json_string(out, s),
        JsonValue::Array(items) => {
            out.push('[');
            for (index, item) in items.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_json_value(out, item);
            }
            out.push(']');
        }
        JsonValue::Object(members) => {
            out.push('{');
            for (index, (key, item)) in members.iter().enumerate() {
                if index > 0 {
                    out.push(',');
                }
                write_json_string(out, key);
                out.push(':');
                write_json_value(out, item);
            }
            out.push('}');
        }
    }
}

// ---------------------------------------------------------------------------
// Authorization contract
// ---------------------------------------------------------------------------

pub struct Policy {
    pub allow: Vec<String>,
}

pub fn is_supported_command(command: &str) -> bool {
    if matches!(command, "pwd" | "git status" | "git status --short") {
        return true;
    }
    let token = match command.strip_prefix("printf ") {
        Some(t) => t,
        None => return false,
    };
    if token.is_empty() {
        return false;
    }
    token.bytes().all(|c| {
        c.is_ascii_alphanumeric() || c == b'_'
    })
}

pub fn policy_parse(bytes: &[u8]) -> Option<Policy> {
    let root = json_parse(bytes)?;
    if !matches!(root, JsonValue::Object(_)) {
        return None;
    }
    let members = match &root {
        JsonValue::Object(members) => members,
        _ => return None,
    };
    if members.len() != 2 {
        return None;
    }
    let version = root.get("version")?;
    let allow_value = root.get("allow")?;
    match version {
        JsonValue::Number {
            int_value: Some(POLICY_VERSION),
            ..
        } => {}
        _ => return None,
    }
    let entries = match allow_value {
        JsonValue::Array(items) => items,
        _ => return None,
    };
    if entries.len() > MAX_ENTRIES {
        return None;
    }
    let mut allow: Vec<String> = Vec::with_capacity(entries.len());
    let mut seen: HashSet<String> = HashSet::new();
    for entry in entries {
        let command = match entry {
            JsonValue::String(s) => s,
            _ => return None,
        };
        if command.len() > MAX_ENTRY_LEN {
            return None;
        }
        if !is_supported_command(command) {
            return None;
        }
        if !seen.insert(command.clone()) {
            return None;
        }
        allow.push(command.clone());
    }
    Some(Policy { allow })
}

// Exact, case-sensitive equality. Only the exact tool name "Bash" with a
// string command can be permitted.
pub fn policy_permits(
    policy: &Policy,
    tool_name: &str,
    has_command: bool,
    command: &str,
) -> bool {
    if tool_name != "Bash" || !has_command {
        return false;
    }
    policy.allow.iter().any(|entry| entry == command)
}

pub fn notice(allow: &[String]) -> String {
    let mut out = String::new();
    out.push_str(NOTICE_HEAD);
    if allow.is_empty() {
        out.push_str(" none.");
    } else {
        out.push(' ');
        for (index, entry) in allow.iter().enumerate() {
            if index > 0 {
                out.push_str(", ");
            }
            out.push_str(entry);
        }
        out.push('.');
    }
    out.push_str(NOTICE_TAIL);
    out
}

pub fn scope_message(allow: &[String]) -> String {
    let mut out = String::new();
    out.push_str(SCOPE_PREFIX);
    out.push_str(" Permitted: ");
    if allow.is_empty() {
        out.push_str("none.");
        return out;
    }
    let shown = allow.len().min(MAX_QUOTED_ENTRIES);
    for index in 0..shown {
        if index > 0 {
            out.push_str(", ");
        }
        out.push_str(&allow[index]);
    }
    if allow.len() > shown {
        out.push_str(&format!(" (+{} more)", allow.len() - shown));
    }
    out.push('.');
    out
}

// ---------------------------------------------------------------------------
// Filesystem and installation layout
// ---------------------------------------------------------------------------

// Reads at most `limit` bytes of a regular file. Nonregular files are rejected
// before open, and again with fstat on the opened descriptor. The open is
// nonblocking so a path swapped to a FIFO after stat cannot block. Reading one
// byte past the limit rejects the whole file.
pub fn read_regular_bounded(path: &str, limit: usize) -> Option<Vec<u8>> {
    let info = fs::metadata(path).ok()?;
    if !info.is_file() {
        return None;
    }
    let mut file = OpenOptions::new()
        .read(true)
        .custom_flags(O_NONBLOCK)
        .open(path)
        .ok()?;
    let finfo = file.metadata().ok()?;
    if !finfo.is_file() {
        return None;
    }
    let mut out: Vec<u8> = Vec::new();
    let mut chunk = [0u8; 8192];
    loop {
        let max_read = (limit + 1 - out.len()).min(chunk.len());
        if max_read == 0 {
            return None;
        }
        match file.read(&mut chunk[..max_read]) {
            Ok(0) => break,
            Ok(n) => {
                out.extend_from_slice(&chunk[..n]);
                if out.len() > limit {
                    return None;
                }
            }
            Err(ref error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return None,
        }
    }
    Some(out)
}

pub fn path_dirname(path: &str) -> String {
    match path.rfind('/') {
        None => ".".to_string(),
        Some(0) => "/".to_string(),
        Some(index) => path[..index].to_string(),
    }
}

pub fn path_basename(path: &str) -> String {
    match path.rfind('/') {
        None => path.to_string(),
        Some(index) => path[index + 1..].to_string(),
    }
}

// Same layout rule as the Rust service and the O0/H0 controls:
//   <root>/bin/<binary>                 -> <root>
//   <root>/target/debug|release/<bin>   -> <root>
//   any other directory                 -> the executable's directory
pub fn install_root(executable: &str) -> String {
    let directory = path_dirname(executable);
    let name = path_basename(&directory);
    let parent = path_dirname(&directory);
    let target = path_basename(&parent) == "target";
    match name.as_str() {
        "bin" => parent,
        "debug" | "release" if target => path_dirname(&parent),
        _ => directory,
    }
}

pub fn load_policy_for_exe(executable: &str) -> Option<Policy> {
    let root = install_root(executable);
    let path = format!("{}/policy.json", root);
    let bytes = read_regular_bounded(&path, MAX_POLICY_BYTES)?;
    policy_parse(&bytes)
}

// Directory of the running executable, resolved through /proc/self/exe by the
// standard library, never through the current working directory.
pub fn executable_path() -> Option<String> {
    std::env::current_exe()
        .ok()
        .and_then(|path| path.to_str().map(|s| s.to_string()))
        .filter(|path| !path.is_empty())
}

// Reads at most MAX_EVENT_BYTES + 1 bytes of standard input. One byte over the
// event limit rejects the whole event; a truncated prefix is never parsed.
pub fn read_event_bytes() -> Option<Vec<u8>> {
    let stdin = std::io::stdin();
    let mut input = stdin.lock();
    let mut out: Vec<u8> = Vec::new();
    let mut chunk = [0u8; 8192];
    let limit = MAX_EVENT_BYTES + 1;
    while out.len() < limit {
        let want = (limit - out.len()).min(chunk.len());
        match input.read(&mut chunk[..want]) {
            Ok(0) => break,
            Ok(n) => out.extend_from_slice(&chunk[..n]),
            Err(ref error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return None,
        }
    }
    if out.len() > MAX_EVENT_BYTES {
        return None;
    }
    Some(out)
}

pub const MAX_EVENT_BYTES: usize = 1024 * 1024;
