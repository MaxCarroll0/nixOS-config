// Native store collection under nix's own GC protocol: the global lock, the temp-root socket, validity in its database.

use crate::{remove, store, sys};
use regex::bytes::Regex;
use rusqlite::{Connection, ErrorCode, OpenFlags, TransactionBehavior};
use std::collections::{HashMap, HashSet};
use std::ffi::CString;
use std::hash::{Hash, Hasher};
use std::io::{Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::{Duration, Instant};

const LOGICAL: &str = "/nix/store/";
const SCHEMA: &str = "10";
const READERS: usize = 16;
const HASH_PART: usize = 32;
const NAME_LENGTH: usize = 52;
const NIX32: &[u8; 32] = b"0123456789abcdfghijklmnpqrsvwxyz";

const RECORD: usize = 40;
const KERNEL_ROOTS: [&str; 3] = [
    "/proc/sys/kernel/modprobe",
    "/proc/sys/kernel/fbsplash",
    "/proc/sys/kernel/poweroff_cmd",
];

type Key = [u8; HASH_PART];

pub struct Layout {
    pub store: String,
    pub state: String,
    pub links_index: Option<String>,
}

impl Layout {
    pub fn system() -> Layout {
        let state =
            std::env::var("LEDGER_STATE_DIR").unwrap_or_else(|_| "/var/lib/disk-ledger".into());
        Layout {
            store: "/nix/store".into(),
            state: "/nix/var/nix".into(),
            links_index: Some(format!("{state}/links.idx")),
        }
    }
}

#[derive(Default, Clone)]
pub struct Abandoned {
    pub names: Vec<String>,
    pub freed: u64,
    pub occupied: u64,
}

#[derive(Default)]
pub struct LinkScan {
    pub entries: Vec<(u64, [u8; 32])>,
    pub strays: Vec<(String, u64)>,
    pub complete: bool,
    pub invalid: Abandoned,
    pub seconds: f64,
}

pub fn scan_invalid(store: &str, state: &str) -> Abandoned {
    static MEASURED: OnceLock<Mutex<Abandoned>> = OnceLock::new();
    let Some(dir) = sys::open_dir(store) else {
        return Abandoned::default();
    };
    let mut names: Vec<String> = Vec::new();
    let complete = sys::read_names(dir, |name, _| {
        names.push(String::from_utf8_lossy(name).into_owned())
    });
    sys::close(dir);
    let Ok(db) = Connection::open_with_flags(
        format!("{state}/db/db.sqlite"),
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    ) else {
        return Abandoned::default();
    };
    let valid: rusqlite::Result<HashSet<String>> = db
        .prepare("select path from ValidPaths")
        .and_then(|mut statement| {
            statement
                .query_map([], |row| row.get::<_, String>(0))?
                .collect()
        });
    let (true, Ok(valid)) = (complete, valid) else {
        return Abandoned::default();
    };
    let Ok(rooted) = temp_roots(state) else {
        return Abandoned::default();
    };
    let rooted: HashSet<Key> = rooted.into_iter().collect();
    let mut found = Vec::new();
    for name in &names {
        let logical = format!("{LOGICAL}{name}");
        if name.ends_with(".lock") || valid.contains(&logical) {
            continue;
        }
        if !is_temp_dir(name) && key(&logical).is_none_or(|hash| rooted.contains(&hash)) {
            continue;
        }
        let physical = format!("{store}/{name}");
        if lock_abandoned(&physical, name).is_none() {
            continue;
        }
        found.push(name.clone());
    }
    found.sort_unstable();
    let mut measured = locked(MEASURED.get_or_init(Default::default));
    if measured.names != found {
        *measured = measure_together(store, found);
    }
    measured.clone()
}

fn is_temp_dir(name: &str) -> bool {
    name.starts_with("tmp-")
}

fn lock_abandoned(physical: &str, name: &str) -> Option<Option<std::fs::File>> {
    let (target, kind) = if is_temp_dir(name) {
        (physical.to_string(), libc::O_DIRECTORY)
    } else {
        (format!("{physical}.lock"), 0)
    };
    let file = match std::fs::File::options()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | kind)
        .open(target)
    {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Some(None),
        Err(_) => return None,
    };
    (unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0)
        .then_some(Some(file))
}

fn measure_together(store: &str, names: Vec<String>) -> Abandoned {
    let mut links: HashMap<(u64, u64), (u64, u64, u64)> = HashMap::new();
    let mut found = Abandoned::default();
    let mut stack: Vec<std::path::PathBuf> = names
        .iter()
        .map(|name| std::path::Path::new(store).join(name))
        .collect();
    while let Some(path) = stack.pop() {
        use std::os::unix::fs::MetadataExt;
        let Ok(info) = std::fs::symlink_metadata(&path) else {
            continue;
        };
        let bytes = info.blocks() * 512;
        if info.is_dir() || info.nlink() == 1 {
            found.occupied += bytes;
            found.freed += bytes;
        } else {
            let seen = links
                .entry((info.dev(), info.ino()))
                .or_insert((0, info.nlink(), bytes));
            seen.0 += 1;
        }
        if info.is_dir() {
            stack.extend(
                std::fs::read_dir(&path)
                    .into_iter()
                    .flatten()
                    .flatten()
                    .map(|entry| entry.path()),
            );
        }
    }
    for (inside, all, bytes) in links.into_values() {
        found.occupied += bytes;
        if all <= inside + 1 {
            found.freed += bytes;
        }
    }
    found.names = names;
    found
}

pub fn scan_links(path: &str) -> LinkScan {
    let mut scan = LinkScan::default();
    let Some(dir) = sys::open_dir(path) else {
        return scan;
    };
    scan.complete = sys::read_names(dir, |name, ino| match decode(name) {
        Some(hash) => scan.entries.push((ino, hash)),
        None => scan
            .strays
            .push((String::from_utf8_lossy(name).into_owned(), ino)),
    });
    sys::close(dir);
    scan.entries.sort_unstable_by_key(|entry| entry.0);
    scan
}

pub fn publish(file: &str, entries: &[(u64, [u8; 32])]) -> std::io::Result<()> {
    static PUBLISHED: OnceLock<Mutex<HashMap<String, u64>>> = OnceLock::new();
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    entries.hash(&mut hasher);
    let digest = hasher.finish();
    let mut published = PUBLISHED
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    if published.get(file) == Some(&digest) && std::path::Path::new(file).exists() {
        return Ok(());
    }
    let mut bytes = Vec::with_capacity(entries.len() * RECORD);
    for (ino, hash) in entries {
        bytes.extend_from_slice(&ino.to_le_bytes());
        bytes.extend_from_slice(hash);
    }
    let partial = format!("{file}.partial");
    std::fs::write(&partial, bytes)?;
    std::fs::rename(&partial, file)?;
    published.insert(file.to_string(), digest);
    Ok(())
}

pub fn link_name(hash: &[u8; 32]) -> String {
    encode(hash).to_string_lossy().into_owned()
}

pub fn idle() {
    if let Ok(mut held) = COLLECTOR.try_lock() {
        if let Some(collector) = held.as_mut() {
            collector.index = Index::default();
            collector.processes = Processes::default();
        }
    }
}

#[derive(Default, Debug)]
pub struct Report {
    pub deleted: u64,
    pub entries: u64,
    pub links: u64,
    pub waited: f64,
    pub roots: f64,
    pub rescanned: bool,
    pub database: f64,
    pub warming: f64,
    pub unlinking: f64,
    pub linking: f64,
    pub indexing: f64,
    pub invalid: u64,
}

impl Report {
    pub fn milliseconds(&self) -> serde_json::Value {
        let round = |seconds: f64| (seconds * 1e4).round() / 10.0;
        serde_json::json!({"lock": round(self.waited), "roots": round(self.roots), "rescanned": self.rescanned, "database": round(self.database), "prefetch": round(self.warming), "unlink": round(self.unlinking), "index": round(self.indexing), "links": round(self.linking), "invalid": self.invalid})
    }
}

#[derive(Default)]
struct Shared {
    temp: HashSet<String>,
    flight: HashSet<String>,
}

struct Client {
    stream: UnixStream,
    buffer: Vec<u8>,
    held: Option<String>,
}

#[derive(Default)]
struct Index {
    entries: Vec<(u64, [u8; 32])>,
    origin: Option<(i64, i64, u64)>,
}

struct Opens {
    fd: i32,
}

impl Drop for Opens {
    fn drop(&mut self) {
        sys::close(self.fd);
    }
}

#[derive(Default)]
struct Processes {
    roots: HashSet<Key>,
    seen: HashMap<i32, (u64, u64)>,
    opens: Option<Opens>,
    valid: bool,
}

struct Collector {
    store: String,
    state: String,
    links_index: Option<String>,
    db: Connection,
    index: Index,
    processes: Processes,
}

static COLLECTOR: Mutex<Option<Collector>> = Mutex::new(None);

fn locked<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

fn failure(what: &str) -> String {
    format!("{what}: {}", std::io::Error::last_os_error())
}

fn key(path: &str) -> Option<Key> {
    hash_part(path)?.as_bytes().try_into().ok()
}

fn mention(bytes: &[u8], roots: &mut HashSet<Key>) {
    static MENTION: OnceLock<Regex> = OnceLock::new();
    let pattern = MENTION.get_or_init(|| Regex::new(r"/nix/store/[0-9a-z]{32}").unwrap());
    for found in pattern.find_iter(bytes) {
        if let Ok(hash) = found.as_bytes()[LOGICAL.len()..].try_into() {
            roots.insert(hash);
        }
    }
}

fn target(link: &str) -> Option<Vec<u8>> {
    std::fs::read_link(link)
        .ok()
        .map(|found| found.as_os_str().as_bytes().to_vec())
}

fn identity(pid: i32) -> Option<(u64, u64)> {
    let exe = target(&format!("/proc/{pid}/exe"))?;
    let stat = std::fs::read(format!("/proc/{pid}/stat")).ok()?;
    let after = stat.iter().rposition(|byte| *byte == b')')?;
    let started = String::from_utf8_lossy(&stat[after + 1..])
        .split_ascii_whitespace()
        .nth(19)?
        .parse()
        .ok()?;
    let mut hasher = std::hash::DefaultHasher::new();
    exe.hash(&mut hasher);
    target(&format!("/proc/{pid}/cwd")).hash(&mut hasher);
    Some((started, hasher.finish()))
}

fn scan_process(pid: i32, roots: &mut HashSet<Key>) {
    for name in ["exe", "cwd"] {
        if let Some(found) = target(&format!("/proc/{pid}/{name}")) {
            mention(&found, roots);
        }
    }
    if let Ok(fds) = std::fs::read_dir(format!("/proc/{pid}/fd")) {
        for fd in fds.flatten() {
            if let Ok(found) = std::fs::read_link(fd.path()) {
                mention(found.as_os_str().as_bytes(), roots);
            }
        }
    }
    for name in ["maps", "environ"] {
        if let Ok(text) = std::fs::read(format!("/proc/{pid}/{name}")) {
            mention(&text, roots);
        }
    }
}

fn processes() -> Vec<i32> {
    let Ok(entries) = std::fs::read_dir("/proc") else {
        return Vec::new();
    };
    entries
        .flatten()
        .filter_map(|entry| entry.file_name().to_str()?.parse().ok())
        .collect()
}

impl Opens {
    fn arm(store: &str) -> Option<Opens> {
        let fd = sys::fanotify(sys::FAN_NONBLOCK).ok()?;
        let opens = Opens { fd };
        sys::fanotify_mark(
            fd,
            sys::FAN_MARK_ADD | sys::FAN_MARK_MOUNT,
            sys::FAN_OPEN | sys::FAN_OPEN_EXEC,
            libc::AT_FDCWD,
            Some(store),
        )
        .ok()?;
        Some(opens)
    }

    fn drain(&self, roots: &mut HashSet<Key>, executed: &mut Vec<i32>) -> bool {
        let own = std::process::id() as i32;
        let mut complete = true;
        let mut buffer = vec![0u8; 1 << 16];
        while let Some(count) = sys::read_nonblocking(self.fd, &mut buffer) {
            let mut offset = 0;
            while offset + sys::EVENT_SIZE <= count {
                let length = sys::u32_at(&buffer, offset) as usize;
                if length < sys::EVENT_SIZE {
                    break;
                }
                let mask = sys::u64_at(&buffer, offset + 8);
                let (fd, pid) = (
                    sys::i32_at(&buffer, offset + 16),
                    sys::i32_at(&buffer, offset + 20),
                );
                if mask & sys::FAN_Q_OVERFLOW != 0 {
                    complete = false;
                }
                if fd >= 0 {
                    if pid != own {
                        if let Some(found) = target(&format!("/proc/self/fd/{fd}")) {
                            mention(&found, roots);
                        }
                        if mask & sys::FAN_OPEN_EXEC != 0 {
                            executed.push(pid);
                        }
                    }
                    sys::close(fd);
                }
                offset += length;
            }
        }
        complete
    }
}

impl Processes {
    fn kernel(&mut self) {
        for file in KERNEL_ROOTS {
            if let Ok(text) = std::fs::read(file) {
                mention(&text, &mut self.roots);
            }
        }
    }

    fn full(&mut self) {
        self.roots.clear();
        self.seen.clear();
        for pid in processes() {
            if let Some(found) = identity(pid) {
                scan_process(pid, &mut self.roots);
                self.seen.insert(pid, found);
            }
        }
        self.kernel();
    }

    fn changed(&mut self, executed: &[i32]) {
        let mut alive = HashSet::new();
        for pid in processes() {
            let Some(found) = identity(pid) else { continue };
            alive.insert(pid);
            if self.seen.get(&pid) != Some(&found) || executed.contains(&pid) {
                scan_process(pid, &mut self.roots);
                self.seen.insert(pid, found);
            }
        }
        self.seen.retain(|pid, _| alive.contains(pid));
        self.kernel();
    }

    fn watch(&mut self) -> Vec<i32> {
        let mut executed = Vec::new();
        if let Some(opens) = &self.opens {
            if !opens.drain(&mut self.roots, &mut executed) {
                self.valid = false;
            }
        }
        executed
    }

    fn refresh(&mut self, store: &str) -> bool {
        let executed = self.watch();
        if self.valid {
            self.changed(&executed);
            return false;
        }
        if self.opens.is_none() {
            self.opens = Opens::arm(store);
        }
        self.full();
        self.valid = self.opens.is_some();
        true
    }
}

fn hash_part(path: &str) -> Option<&str> {
    let name = path.strip_prefix(LOGICAL)?;
    let name = name.split('/').next()?;
    (name.len() > HASH_PART && name.is_char_boundary(HASH_PART)).then(|| &name[..HASH_PART])
}

fn decode(name: &[u8]) -> Option<[u8; 32]> {
    if name.len() != NAME_LENGTH {
        return None;
    }
    let mut hash = [0u8; 32];
    for (place, byte) in name.iter().rev().enumerate() {
        let digit = NIX32.iter().position(|other| other == byte)? as u16;
        let (index, shift) = (place * 5 / 8, place * 5 % 8);
        hash[index] |= (digit << shift) as u8;
        let carry = (digit >> (8 - shift)) as u8;
        if index + 1 < hash.len() {
            hash[index + 1] |= carry;
        } else if carry != 0 {
            return None;
        }
    }
    Some(hash)
}

fn encode(hash: &[u8; 32]) -> CString {
    let mut name = vec![0u8; NAME_LENGTH];
    for place in 0..NAME_LENGTH {
        let (index, shift) = (place * 5 / 8, place * 5 % 8);
        let low = (hash[index] as u16) >> shift;
        let high = if index + 1 < hash.len() {
            (hash[index + 1] as u16) << (8 - shift)
        } else {
            0
        };
        name[NAME_LENGTH - place - 1] = NIX32[((low | high) & 0x1f) as usize];
    }
    CString::new(name).unwrap_or_default()
}

fn stamp(path: &str) -> Option<(i64, i64, u64)> {
    let name = sys::cstr(path);
    let mut info: libc::stat = unsafe { std::mem::zeroed() };
    (unsafe { libc::stat(name.as_ptr(), &mut info) } == 0).then_some((
        info.st_mtime,
        info.st_mtime_nsec,
        info.st_size as u64,
    ))
}

impl Index {
    fn load(&mut self, links: &str, published: Option<&str>) {
        self.origin = None;
        if let Some(file) = published {
            let before = stamp(file);
            if let Ok(bytes) = std::fs::read(file) {
                if bytes.len() % RECORD == 0 {
                    self.entries = bytes
                        .chunks_exact(RECORD)
                        .filter_map(|record| {
                            Some((
                                u64::from_le_bytes(record[..8].try_into().ok()?),
                                record[8..].try_into().ok()?,
                            ))
                        })
                        .collect();
                    self.origin = before;
                    return;
                }
            }
        }
        let before = stamp(links);
        let scan = scan_links(links);
        self.entries = scan.entries;
        if scan.complete {
            self.origin = before;
        }
    }

    fn name(&self, ino: u64) -> Option<CString> {
        let found = self
            .entries
            .binary_search_by_key(&ino, |entry| entry.0)
            .ok()?;
        Some(encode(&self.entries[found].1))
    }
}

fn drop_orphan(dir: i32, name: &CString) -> (u64, u64) {
    let mut info: libc::stat = unsafe { std::mem::zeroed() };
    let orphan = unsafe { libc::fstatat(dir, name.as_ptr(), &mut info, libc::AT_SYMLINK_NOFOLLOW) }
        == 0
        && info.st_nlink == 1;
    if orphan && unsafe { libc::unlinkat(dir, name.as_ptr(), 0) } == 0 {
        (1, info.st_blocks as u64 * 512)
    } else {
        (0, 0)
    }
}

fn temp_roots(state: &str) -> Result<Vec<Key>, String> {
    let directory = format!("{state}/temproots");
    let entries = match std::fs::read_dir(&directory) {
        Ok(entries) => entries,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(error) => return Err(format!("{directory}: {error}")),
    };
    let mut found = Vec::new();
    for entry in entries {
        let entry = entry.map_err(|error| format!("{directory}: {error}"))?;
        if entry.file_name().as_encoded_bytes().first() == Some(&b'.') {
            continue;
        }
        let mut file = match std::fs::File::options()
            .read(true)
            .write(true)
            .open(entry.path())
        {
            Ok(file) => file,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => continue,
            Err(error) => return Err(format!("{}: {error}", entry.path().display())),
        };
        if unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0 {
            continue;
        }
        let mut contents = Vec::new();
        file.read_to_end(&mut contents)
            .map_err(|error| format!("{}: {error}", entry.path().display()))?;
        for path in contents.split(|byte| *byte == 0) {
            found.extend(key(&String::from_utf8_lossy(path)));
        }
    }
    Ok(found)
}

fn writable(store: &str) -> Result<(), String> {
    let path = sys::cstr(store);
    let mut info: libc::statvfs = unsafe { std::mem::zeroed() };
    if unsafe { libc::statvfs(path.as_ptr(), &mut info) } != 0 {
        return Err(failure(store));
    }
    if info.f_flag & libc::ST_RDONLY == 0 {
        return Ok(());
    }
    if unsafe { libc::unshare(libc::CLONE_NEWNS) } != 0 {
        return Err(failure("unshare"));
    }
    if unsafe {
        libc::mount(
            std::ptr::null(),
            path.as_ptr(),
            c"none".as_ptr(),
            libc::MS_REMOUNT | libc::MS_BIND,
            std::ptr::null(),
        )
    } != 0
    {
        return Err(failure("remount"));
    }
    Ok(())
}

fn refuse(path: &str, references: &HashMap<String, Vec<String>>, refused: &mut HashSet<String>) {
    let mut stack = vec![path.to_string()];
    while let Some(path) = stack.pop() {
        if let Some(below) = references.get(&path) {
            stack.extend(
                below
                    .iter()
                    .filter(|other| !refused.contains(*other))
                    .cloned(),
            );
        }
        refused.insert(path);
    }
}

fn answer(client: &mut Client, shared: &Mutex<Shared>) -> bool {
    while let Some(end) = client.buffer.iter().position(|byte| *byte == b'\n') {
        let line: Vec<u8> = client.buffer.drain(..=end).collect();
        let text = String::from_utf8_lossy(&line[..end]).into_owned();
        if let Some(hash) = hash_part(&text) {
            let mut state = locked(shared);
            state.temp.insert(hash.to_string());
            if state.flight.contains(hash) {
                client.held = Some(hash.to_string());
                return true;
            }
        }
        if client.stream.write_all(b"1").is_err() {
            return false;
        }
    }
    true
}

fn serve(listener: &UnixListener, wake: i32, shared: &Mutex<Shared>, stop: &AtomicBool) {
    let mut clients: Vec<Client> = Vec::new();
    loop {
        let mut fds = vec![
            libc::pollfd {
                fd: wake,
                events: libc::POLLIN,
                revents: 0,
            },
            libc::pollfd {
                fd: listener.as_raw_fd(),
                events: libc::POLLIN,
                revents: 0,
            },
        ];
        fds.extend(clients.iter().map(|client| libc::pollfd {
            fd: client.stream.as_raw_fd(),
            events: if client.held.is_some() {
                0
            } else {
                libc::POLLIN
            },
            revents: 0,
        }));
        if unsafe { libc::poll(fds.as_mut_ptr(), fds.len() as libc::nfds_t, -1) } < 0 {
            if std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            return;
        }
        let mut closed: Vec<usize> = Vec::new();
        if fds[0].revents != 0 {
            let mut drained = [0u8; 64];
            unsafe {
                libc::read(
                    wake,
                    drained.as_mut_ptr() as *mut libc::c_void,
                    drained.len(),
                )
            };
            if stop.load(Ordering::SeqCst) {
                return;
            }
            for (place, client) in clients.iter_mut().enumerate() {
                let Some(hash) = client.held.clone() else {
                    continue;
                };
                if locked(shared).flight.contains(&hash) {
                    continue;
                }
                client.held = None;
                if client.stream.write_all(b"1").is_err() || !answer(client, shared) {
                    closed.push(place);
                }
            }
        }
        for (place, client) in clients.iter_mut().enumerate() {
            let events = fds[place + 2].revents;
            if events == 0 || closed.contains(&place) {
                continue;
            }
            if client.held.is_some() {
                if events & (libc::POLLHUP | libc::POLLERR) != 0 {
                    closed.push(place);
                }
                continue;
            }
            let mut chunk = [0u8; 4096];
            match client.stream.read(&mut chunk) {
                Ok(count) if count > 0 => {
                    client.buffer.extend_from_slice(&chunk[..count]);
                    if !answer(client, shared) {
                        closed.push(place);
                    }
                }
                _ => closed.push(place),
            }
        }
        closed.sort_unstable();
        for place in closed.into_iter().rev() {
            clients.swap_remove(place);
        }
        if fds[1].revents != 0 {
            while let Ok((stream, _)) = listener.accept() {
                if stream.set_nonblocking(false).is_ok() {
                    clients.push(Client {
                        stream,
                        buffer: Vec::new(),
                        held: None,
                    });
                }
            }
        }
    }
}

fn open(layout: &Layout) -> Result<Collector, String> {
    let schema = std::fs::read_to_string(format!("{}/db/schema", layout.state))
        .map_err(|error| format!("schema: {error}"))?;
    if schema.trim() != SCHEMA {
        return Err(format!("nix schema {} is not {SCHEMA}", schema.trim()));
    }
    for name in ["keep-outputs", "keep-derivations"] {
        if store::nix_setting("/etc/nix/nix.conf", name)
            .map(|value| value == "true")
            .unwrap_or(name == "keep-derivations")
        {
            return Err(format!("{name} is set"));
        }
    }
    let wrap = |error: rusqlite::Error| format!("nix database: {error}");
    let db = Connection::open_with_flags(
        format!("{}/db/db.sqlite", layout.state),
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(wrap)?;
    db.busy_timeout(Duration::from_secs(60)).map_err(wrap)?;
    db.pragma_update(None, "foreign_keys", 1).map_err(wrap)?;
    if db
        .query_row("pragma foreign_keys", [], |row| row.get::<_, i64>(0))
        .map_err(wrap)?
        != 1
    {
        return Err("foreign keys are not enforced".into());
    }
    if db
        .query_row("pragma journal_mode", [], |row| row.get::<_, String>(0))
        .map_err(wrap)?
        != "wal"
    {
        return Err("nix database is not in wal mode".into());
    }
    db.pragma_update(None, "synchronous", "normal")
        .map_err(wrap)?;
    db.query_row("pragma wal_autocheckpoint = 40000", [], |_| Ok(()))
        .map_err(wrap)?;
    Ok(Collector {
        store: layout.store.clone(),
        state: layout.state.clone(),
        links_index: layout.links_index.clone(),
        db,
        index: Index::default(),
        processes: Processes::default(),
    })
}

impl Collector {
    fn invalidate<'a>(
        &mut self,
        flight: &[&'a String],
        references: &HashMap<String, Vec<String>>,
        refused: &mut HashSet<String>,
        causes: &mut Vec<(String, &'static str)>,
    ) -> rusqlite::Result<Vec<&'a String>> {
        let transaction = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut gone = Vec::new();
        {
            let mut statement =
                transaction.prepare_cached("delete from ValidPaths where path = ?")?;
            for path in flight {
                if refused.contains(*path) {
                    continue;
                }
                match statement.execute([path.as_str()]) {
                    Ok(1) => gone.push(*path),
                    Ok(_) => {
                        causes.push(((*path).clone(), "already invalid"));
                        refused.insert((*path).clone());
                    }
                    Err(rusqlite::Error::SqliteFailure(error, _))
                        if error.code == ErrorCode::ConstraintViolation =>
                    {
                        causes.push(((*path).clone(), "referenced by a live path"));
                        refuse(path, references, refused)
                    }
                    Err(error) => return Err(error),
                }
            }
        }
        transaction.commit()?;
        Ok(gone)
    }

    fn drop_linked(&mut self, dir: i32, mut linked: Vec<u64>) -> (u64, u64) {
        if self.index.origin.is_none() {
            let path = format!("{}/.links", self.store);
            let published = self
                .links_index
                .clone()
                .filter(|file| std::path::Path::new(file).exists());
            self.index.load(&path, published.as_deref());
            if self.index.origin.is_none() {
                self.index.origin = Some((0, 0, 0));
            }
        }
        linked.sort_unstable();
        linked.dedup();
        linked
            .into_iter()
            .filter_map(|ino| self.index.name(ino))
            .map(|name| drop_orphan(dir, &name))
            .fold((0, 0), |(links, bytes), (link, freed)| (links + link, bytes + freed))
    }
}

#[derive(Default, Debug)]
pub struct Outcome {
    pub deleted: u64,
    pub entries: u64,
    pub links: u64,
    pub released: u64,
    pub refused: HashSet<String>,
    pub causes: Vec<(String, &'static str)>,
    pub strays: Vec<(String, i32)>,
    pub error: Option<String>,
    pub database: f64,
    pub unlinking: f64,
}

pub struct Session {
    guard: MutexGuard<'static, Option<Collector>>,
    live: HashMap<Key, Vec<String>>,
    shared: std::sync::Arc<Mutex<Shared>>,
    stop: std::sync::Arc<AtomicBool>,
    wake: [i32; 2],
    links: i32,
    server: Option<std::thread::JoinHandle<()>>,
    _lock: std::fs::File,
    pub report: Report,
}

impl Drop for Session {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        unsafe { libc::write(self.wake[1], b"x".as_ptr() as *const libc::c_void, 1) };
        if let Some(server) = self.server.take() {
            let _ = server.join();
        }
        sys::close(self.wake[0]);
        sys::close(self.wake[1]);
        if self.links >= 0 {
            sys::close(self.links);
        }
        if let Some(collector) = self.guard.as_mut() {
            collector.index = Index::default();
        }
    }
}

impl Session {
    pub fn open(layout: &Layout, orphans: &[String], invalid: &[String]) -> Result<Session, String> {
        let mut guard = locked(&COLLECTOR);
        if !guard.as_ref().is_some_and(|collector| {
            collector.store == layout.store && collector.state == layout.state
        }) {
            *guard = Some(open(layout)?);
        }
        let (store, state) = match guard.as_ref() {
            Some(collector) => (collector.store.clone(), collector.state.clone()),
            None => return Err("no collector".into()),
        };
        let mut report = Report::default();
        let clock = Instant::now();
        let lock = std::fs::File::options()
            .read(true)
            .write(true)
            .create(true)
            .mode(0o600)
            .open(format!("{state}/gc.lock"))
            .map_err(|error| format!("gc.lock: {error}"))?;
        if unsafe { libc::flock(lock.as_raw_fd(), libc::LOCK_EX) } != 0 {
            return Err(failure("gc.lock"));
        }
        report.waited = clock.elapsed().as_secs_f64();
        let directory = format!("{state}/gc-socket");
        let wrap = |error: std::io::Error| format!("{directory}: {error}");
        std::fs::create_dir_all(&directory).map_err(wrap)?;
        let anchor = std::fs::File::open(&directory).map_err(wrap)?;
        let socket = format!("/proc/self/fd/{}/socket", anchor.as_raw_fd());
        let _ = std::fs::remove_file(&socket);
        let listener = UnixListener::bind(&socket).map_err(wrap)?;
        std::fs::set_permissions(&socket, std::fs::Permissions::from_mode(0o666)).map_err(wrap)?;
        listener.set_nonblocking(true).map_err(wrap)?;
        let mut wake = [0i32; 2];
        if unsafe { libc::pipe2(wake.as_mut_ptr(), libc::O_CLOEXEC | libc::O_NONBLOCK) } != 0 {
            return Err(failure("pipe"));
        }
        let shared = std::sync::Arc::new(Mutex::new(Shared::default()));
        let stop = std::sync::Arc::new(AtomicBool::new(false));
        let server = {
            let (shared, stop, read) = (shared.clone(), stop.clone(), wake[0]);
            std::thread::spawn(move || serve(&listener, read, &shared, &stop))
        };
        let mut session = Session {
            guard,
            live: HashMap::new(),
            shared,
            stop,
            wake,
            links: -1,
            server: Some(server),
            _lock: lock,
            report,
        };
        let clock = Instant::now();
        session.live = store::directory_roots(&state)
            .into_iter()
            .filter_map(|(path, links)| Some((key(&path)?, links)))
            .collect();
        for root in temp_roots(&state)? {
            session.live.entry(root).or_default().push(String::new());
        }
        let collector = session.collector();
        collector.processes.valid = false;
        session.report.rescanned = collector.processes.refresh(&store);
        session.report.roots = clock.elapsed().as_secs_f64();
        writable(&store)?;
        session.links = sys::open_dir(&format!("{store}/.links")).unwrap_or(-1);
        for name in orphans.iter().filter(|name| !name.contains('/')) {
            if let (Ok(name), true) = (CString::new(name.as_bytes()), session.links >= 0) {
                session.report.links += drop_orphan(session.links, &name).0;
            }
        }
        for name in invalid {
            if session.drop_invalid(name) {
                session.report.invalid += 1;
            }
        }
        Ok(session)
    }

    fn drop_invalid(&mut self, name: &str) -> bool {
        let logical = format!("{LOGICAL}{name}");
        let temp = locked(&self.shared).temp.clone();
        if name.contains('/') || name.ends_with(".lock") {
            return false;
        }
        if !is_temp_dir(name) && self.cause(&logical, &temp).is_some() {
            return false;
        }
        let links = self.links;
        let collector = self.collector();
        let physical = format!("{}/{name}", collector.store);
        let Some(_lock) = lock_abandoned(&physical, name) else {
            return false;
        };
        if sys::lstat(&physical).is_none()
            || collector
                .db
                .query_row(
                    "select count(*) from ValidPaths where path = ?",
                    [&logical],
                    |row| row.get::<_, i64>(0),
                )
                .map_or(true, |count| count != 0)
        {
            return false;
        }
        let mut removed = remove::Outcome::default();
        let mut linked: Vec<u64> = Vec::new();
        remove::remove_tree_linked(&physical, &mut removed, &mut Some(&mut linked));
        if links >= 0 && !linked.is_empty() {
            self.report.links += self.collector().drop_linked(links, linked).0;
        }
        self.report.entries += removed.removed as u64;
        removed.failed.is_empty()
    }

    pub fn unroot(&mut self, links: &[String]) {
        self.live.retain(|_, held| {
            held.retain(|link| !links.contains(link));
            !held.is_empty()
        });
    }

    fn collector(&mut self) -> &mut Collector {
        self.guard.as_mut().expect("session holds a collector")
    }

    fn cause(&self, path: &str, temp: &HashSet<String>) -> Option<&'static str> {
        let Some(hash) = key(path) else {
            return Some("not a store path");
        };
        let processes = &self
            .guard
            .as_ref()
            .expect("session holds a collector")
            .processes;
        if self.live.contains_key(&hash) {
            Some("gc root")
        } else if processes.roots.contains(&hash) {
            Some("held by a process")
        } else if hash_part(path).is_some_and(|text| temp.contains(text)) {
            Some("temp root of a nix client")
        } else {
            None
        }
    }

    pub fn delete(
        &mut self,
        ordered: &[String],
        references: &HashMap<String, Vec<String>>,
    ) -> Outcome {
        let mut outcome = Outcome::default();
        let collector = self.collector();
        let store = collector.store.clone();
        let executed = collector.processes.watch();
        if collector.processes.valid {
            for pid in executed {
                scan_process(pid, &mut collector.processes.roots);
            }
        } else {
            collector.processes.refresh(&store);
        }
        let shared = self.shared.clone();
        let flight: Vec<&String> = {
            let mut state = locked(&shared);
            let mut flight = Vec::new();
            for path in ordered {
                if outcome.refused.contains(path) {
                    continue;
                }
                match self.cause(path, &state.temp) {
                    None => flight.push(path),
                    Some(cause) => {
                        outcome.causes.push((path.clone(), cause));
                        refuse(path, references, &mut outcome.refused);
                    }
                }
            }
            state.flight = flight
                .iter()
                .filter_map(|path| hash_part(path))
                .map(str::to_string)
                .collect();
            flight
        };
        let flight: Vec<&String> = flight
            .into_iter()
            .filter(|path| !outcome.refused.contains(*path))
            .collect();
        let clock = Instant::now();
        let collector = self.collector();
        let gone = collector.invalidate(
            &flight,
            references,
            &mut outcome.refused,
            &mut outcome.causes,
        );
        outcome.database = clock.elapsed().as_secs_f64();
        let clock = Instant::now();
        let physical = |path: &str| format!("{store}/{}", &path[LOGICAL.len()..]);
        let mut linked: Vec<u64> = Vec::new();
        if let Ok(gone) = &gone {
            if gone.len() > 1 {
                remove::prefetch(gone.iter().map(|path| physical(path)).collect(), READERS);
            }
            for path in gone {
                let mut removed = remove::Outcome::default();
                remove::remove_tree_linked(&physical(path), &mut removed, &mut Some(&mut linked));
                outcome.entries += removed.removed as u64;
                outcome.released += removed.released;
                if let Some((_, code)) = removed.failed.first() {
                    outcome.strays.push((path.to_string(), *code));
                }
                outcome.deleted += 1;
            }
        }
        locked(&self.shared).flight.clear();
        unsafe { libc::write(self.wake[1], b"x".as_ptr() as *const libc::c_void, 1) };
        if let Err(error) = gone {
            outcome.error = Some(format!("nix database: {error}"));
            outcome.refused.extend(ordered.iter().cloned());
        }
        if self.links >= 0 && !linked.is_empty() {
            let links = self.links;
            let (dropped, released) = self.collector().drop_linked(links, linked);
            outcome.links = dropped;
            outcome.released += released;
        }
        outcome.unlinking = clock.elapsed().as_secs_f64();
        self.report.deleted += outcome.deleted;
        self.report.entries += outcome.entries;
        self.report.links += outcome.links;
        self.report.database += outcome.database;
        self.report.unlinking += outcome.unlinking;
        outcome
    }
}

pub fn plan(
    layout: &Layout,
    paths: &[String],
) -> Result<(Vec<String>, HashMap<String, Vec<String>>), String> {
    let wrap = |error: rusqlite::Error| format!("nix database: {error}");
    let db = Connection::open_with_flags(
        format!("{}/db/db.sqlite", layout.state),
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )
    .map_err(wrap)?;
    let mut above: HashMap<&str, usize> = paths.iter().map(|path| (path.as_str(), 0)).collect();
    let mut references: HashMap<String, Vec<String>> = HashMap::new();
    let mut statement = db.prepare("select r.path from Refs join ValidPaths v on v.id = Refs.referrer join ValidPaths r on r.id = Refs.reference where v.path = ? and r.path != v.path").map_err(wrap)?;
    for path in above.keys().copied().collect::<Vec<&str>>() {
        let below: Vec<String> = statement
            .query_map([path], |row| row.get::<_, String>(0))
            .map_err(wrap)?
            .flatten()
            .filter(|other| above.contains_key(other.as_str()))
            .collect();
        for other in &below {
            if let Some(count) = above.get_mut(other.as_str()) {
                *count += 1;
            }
        }
        references.insert(path.to_string(), below);
    }
    let mut ready: Vec<&str> = above
        .iter()
        .filter(|(_, count)| **count == 0)
        .map(|(path, _)| *path)
        .collect();
    ready.sort_unstable();
    let mut ordered = Vec::with_capacity(above.len());
    while let Some(path) = ready.pop() {
        ordered.push(path.to_string());
        for other in &references[path] {
            if let Some((known, count)) = above
                .get_key_value(other.as_str())
                .map(|(known, count)| (*known, *count))
            {
                above.insert(known, count - 1);
                if count == 1 {
                    ready.push(known);
                }
            }
        }
    }
    Ok((ordered, references))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn link_names_round_trip() {
        let empty = b"0mdqa9w1p6cmli6976v4wi0sw9r4p5prkj7lzfd1877wk11c9c73";
        let hash = decode(empty).unwrap();
        assert_eq!(hash[..4], [0xe3, 0xb0, 0xc4, 0x42]);
        assert_eq!(hash[28..], [0x78, 0x52, 0xb8, 0x55]);
        assert_eq!(encode(&hash).as_bytes(), empty);
        assert!(decode(b"short").is_none());
        assert!(decode(&[b'e'; NAME_LENGTH]).is_none());
        assert!(decode(&[b'z'; NAME_LENGTH]).is_none());
    }

    #[test]
    fn hash_parts() {
        assert_eq!(
            hash_part("/nix/store/0x92zw6ryvg0qn3vmhv1z2kki66yl2az-unit.service/bin/x"),
            Some("0x92zw6ryvg0qn3vmhv1z2kki66yl2az")
        );
        assert_eq!(hash_part("/nix/store/short"), None);
        assert_eq!(
            hash_part("/elsewhere/0x92zw6ryvg0qn3vmhv1z2kki66yl2az-unit"),
            None
        );
    }

    #[test]
    fn refusal_covers_references() {
        let references: HashMap<String, Vec<String>> = [
            ("a", vec!["b"]),
            ("b", vec!["c"]),
            ("c", vec![]),
            ("d", vec![]),
        ]
        .into_iter()
        .map(|(path, below)| {
            (
                path.to_string(),
                below.into_iter().map(str::to_string).collect(),
            )
        })
        .collect();
        let mut refused = HashSet::new();
        refuse("a", &references, &mut refused);
        assert_eq!(
            refused,
            ["a", "b", "c"].into_iter().map(str::to_string).collect()
        );
    }

    fn nix_store(root: &str, args: &[&str]) -> std::process::Output {
        std::process::Command::new("nix-store")
            .arg("--store")
            .arg(root)
            .args(args)
            .output()
            .expect("nix-store runs")
    }

    #[test]
    #[ignore]
    fn temp_root_registered_mid_session_is_refused() {
        let base = std::env::temp_dir().join(format!("ledger-gc-{}", std::process::id()));
        let root = base.join("root").to_string_lossy().into_owned();
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).unwrap();
        let add = |name: &str, body: &str| {
            let file = base.join(name);
            std::fs::write(&file, body).unwrap();
            let output = nix_store(&root, &["--add", file.to_str().unwrap()]);
            assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
            String::from_utf8(output.stdout).unwrap().trim().to_string()
        };
        let rooted = add("rooted", "one");
        let free = add("free", "two");
        let layout = Layout {
            store: format!("{root}/nix/store"),
            state: format!("{root}/nix/var/nix"),
            links_index: None,
        };
        let _ = std::fs::remove_dir_all(format!("{root}/nix/var/nix/temproots"));
        let mut session = Session::open(&layout, &[], &[]).unwrap();
        let client = nix_store(&root, &["--add", base.join("rooted").to_str().unwrap()]);
        assert!(client.status.success(), "{}", String::from_utf8_lossy(&client.stderr));
        let outcome = session.delete(&[rooted.clone(), free.clone()], &HashMap::new());
        drop(session);
        assert_eq!(outcome.error, None);
        assert_eq!(outcome.causes, vec![(rooted.clone(), "temp root of a nix client")]);
        assert!(outcome.refused.contains(&rooted) && !outcome.refused.contains(&free));
        assert!(std::path::Path::new(&format!("{root}{rooted}")).exists());
        assert!(!std::path::Path::new(&format!("{root}{free}")).exists());
        let valid = nix_store(&root, &["--check-validity", &free]);
        assert!(!valid.status.success());
        let kept = nix_store(&root, &["--check-validity", &rooted]);
        assert!(kept.status.success());
        let _ = std::process::Command::new("chmod").args(["-R", "u+w"]).arg(&base).status();
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    fn links_shared_only_among_leftovers_are_freed() {
        let base = std::env::temp_dir().join(format!("ledger-measure-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        for dir in ["a", "b", "kept", ".links"] {
            std::fs::create_dir_all(base.join(dir)).unwrap();
        }
        for (name, others) in [("inside", ["b", ".links"].as_slice()), ("shared", &["kept", ".links"])] {
            std::fs::write(base.join("a").join(name), "x".repeat(8192)).unwrap();
            for other in others {
                std::fs::hard_link(base.join("a").join(name), base.join(other).join(name)).unwrap();
            }
        }
        let found = measure_together(base.to_str().unwrap(), vec!["a".into(), "b".into()]);
        let shared = sys::lstat(base.join("a/shared").to_str().unwrap()).unwrap().blocks;
        assert!(shared >= 8192);
        assert_eq!(found.occupied - found.freed, shared);
        let _ = std::fs::remove_dir_all(&base);
    }

    #[test]
    #[ignore]
    fn invalid_paths_are_found_and_dropped_unless_held_or_valid() {
        let base = std::env::temp_dir().join(format!("ledger-invalid-{}", std::process::id()));
        let root = base.join("root").to_string_lossy().into_owned();
        let _ = std::fs::remove_dir_all(&base);
        std::fs::create_dir_all(&base).unwrap();
        let add = |name: &str| {
            let file = base.join(name);
            std::fs::write(&file, name.repeat(4096)).unwrap();
            let output = nix_store(&root, &["--add", file.to_str().unwrap()]);
            assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
            String::from_utf8(output.stdout).unwrap().trim().to_string()
        };
        let (stray, stale, locked) = (add("stray"), add("stale"), add("locked"));
        let (rooted, valid) = (add("rooted"), add("valid"));
        let store = format!("{root}/nix/store");
        let state = format!("{root}/nix/var/nix");
        let db = Connection::open(format!("{state}/db/db.sqlite")).unwrap();
        for path in [&stray, &stale, &locked, &rooted] {
            db.execute("delete from ValidPaths where path = ?", [path]).unwrap();
        }
        drop(db);
        let hold = |path: String| {
            let file = std::fs::File::open(path).unwrap();
            assert_eq!(unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX) }, 0);
            file
        };
        for path in [&stale, &locked] {
            std::fs::write(format!("{root}{path}.lock"), "").unwrap();
        }
        let _ = std::fs::remove_dir_all(format!("{state}/temproots"));
        std::fs::create_dir_all(format!("{state}/temproots")).unwrap();
        std::fs::write(format!("{state}/temproots/1"), format!("{rooted}\0")).unwrap();
        std::fs::write(format!("{state}/temproots/2"), format!("{stray}\0")).unwrap();
        for dir in ["tmp-1-1", "tmp-2-2"] {
            std::fs::create_dir_all(format!("{store}/{dir}")).unwrap();
            std::fs::write(format!("{store}/{dir}/x"), "x".repeat(8192)).unwrap();
        }
        let _held = [
            hold(format!("{root}{locked}.lock")),
            hold(format!("{state}/temproots/1")),
            hold(format!("{store}/tmp-1-1")),
        ];
        let name = |path: &str| path.strip_prefix(LOGICAL).unwrap().to_string();
        let found = scan_invalid(&store, &state);
        let names: HashSet<String> = found.names.iter().cloned().collect();
        assert_eq!(names, HashSet::from([name(&stray), name(&stale), "tmp-2-2".to_string()]));
        assert!(found.freed >= 3 * 4096);
        assert_eq!(found.freed, found.occupied);
        let layout = Layout { store: store.clone(), state, links_index: None };
        let asked: Vec<String> = [&stray, &stale, &locked, &rooted, &valid]
            .into_iter()
            .map(|path| name(path))
            .chain(["tmp-1-1".to_string(), "tmp-2-2".to_string()])
            .collect();
        let session = Session::open(&layout, &[], &asked).unwrap();
        assert_eq!(session.report.invalid, 3);
        drop(session);
        for gone in [format!("{root}{stray}"), format!("{root}{stale}"), format!("{store}/tmp-2-2")] {
            assert!(!std::path::Path::new(&gone).exists(), "{gone}");
        }
        for path in [&locked, &rooted, &valid] {
            assert!(std::path::Path::new(&format!("{root}{path}")).exists(), "{path}");
        }
        assert!(std::path::Path::new(&format!("{store}/tmp-1-1")).exists());
        let _ = std::process::Command::new("chmod").args(["-R", "u+w"]).arg(&base).status();
        let _ = std::fs::remove_dir_all(&base);
    }
}
