//! The C ABI: one call, by name, over devices kept here under a number.
//!
//! A caller's binding passes its words through, so an operation added to
//! [`crate::Device`] needs a line in `dispatch` and nothing in C. Arguments and results are byte
//! strings; a result is written as items of a 4-byte big-endian length and
//! that many bytes.

use std::collections::HashMap;
use std::ffi::{CStr, c_char, c_int};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::{Mutex, OnceLock};

use crate::{Device, Error, Processed};

/// A byte string of the caller's.
#[repr(C)]
#[derive(Debug, Clone, Copy)]
pub struct TackyMlsBytes {
    /// The bytes, `len` of them; may be null when `len` is 0.
    pub ptr: *const u8,
    /// How many.
    pub len: usize,
}

fn devices() -> &'static Mutex<(u64, HashMap<u64, Device>)> {
    static DEVICES: OnceLock<Mutex<(u64, HashMap<u64, Device>)>> = OnceLock::new();
    DEVICES.get_or_init(|| Mutex::new((0, HashMap::new())))
}

fn number(bytes: &[u8]) -> Result<u64, Error> {
    std::str::from_utf8(bytes).ok().and_then(|s| s.parse().ok()).ok_or_else(|| Error("not a handle".into()))
}

fn arg<'a>(args: &'a [&'a [u8]], i: usize) -> Result<&'a [u8], Error> {
    args.get(i).copied().ok_or_else(|| Error("too few arguments".into()))
}

fn dispatch(op: &str, args: &[&[u8]]) -> Result<Vec<Vec<u8>>, Error> {
    let mut held = devices().lock().map_err(|_| Error("the devices' lock is poisoned".into()))?;
    let dec = |n: u64| n.to_string().into_bytes();
    let flag = |b: bool| vec![if b { b'1' } else { b'0' }];
    match op {
        "new" | "load" => {
            let device = if op == "new" { Device::new(arg(args, 0)?)? } else { Device::load(arg(args, 0)?)? };
            held.0 += 1;
            let id = held.0;
            held.1.insert(id, device);
            return Ok(vec![dec(id)]);
        }
        "free" => {
            held.1.remove(&number(arg(args, 0)?)?);
            return Ok(vec![]);
        }
        "set_identity" => {
            let id = number(arg(args, 0)?)?;
            let identity = arg(args, 1)?;
            held.1.get_mut(&id).ok_or_else(|| Error("no such device".into()))?.set_identity(identity);
            return Ok(vec![]);
        }
        "key_package_identity" => {
            let (identity, key) = Device::key_package_identity(arg(args, 0)?)?;
            return Ok(vec![identity, key]);
        }
        "key_package_ref" => return Ok(vec![Device::key_package_ref(arg(args, 0)?)?]),
        "welcome_refs" => return Device::welcome_refs(arg(args, 0)?),
        "peek" => {
            let (group, epoch, handshake) = Device::peek(arg(args, 0)?)?;
            return Ok(vec![group, dec(epoch), flag(handshake)]);
        }
        _ => {}
    }
    let device = held.1.get(&number(arg(args, 0)?)?).ok_or_else(|| Error("no such device".into()))?;
    Ok(match op {
        "save" => vec![device.save()?],
        "identity" => vec![device.identity().to_vec()],
        "signature_key" => vec![device.signature_key()],
        "key_package" => {
            let (package, reference) = device.key_package_with(args.get(1).is_some_and(|a| *a == b"1"))?;
            vec![package, reference]
        }
        "forget_key_package" => {
            device.forget_key_package(arg(args, 1)?)?;
            vec![]
        }
        "create" => {
            device.create(arg(args, 1)?)?;
            vec![]
        }
        "has" => vec![flag(device.has(arg(args, 1)?))],
        "epoch" => vec![dec(device.epoch(arg(args, 1)?)?)],
        "leaves" => device
            .leaves(arg(args, 1)?)?
            .into_iter()
            .flat_map(|(index, identity, key)| [dec(u64::from(index)), identity, key])
            .collect(),
        "own_leaf" => vec![dec(u64::from(device.own_leaf(arg(args, 1)?)?))],
        "commit" => {
            // commit H GROUP N KEYPACKAGE*N LEAF...
            let n = number(arg(args, 2)?)? as usize;
            let packages: Vec<Vec<u8>> = args.iter().skip(3).take(n).map(|a| a.to_vec()).collect();
            if packages.len() != n {
                return Err(Error("too few arguments".into()));
            }
            let mut leaves = Vec::new();
            for a in args.iter().skip(3 + n) {
                leaves.push(u32::try_from(number(a)?).map_err(|_| Error("not a leaf".into()))?);
            }
            let (commit, welcome) = device.commit(arg(args, 1)?, &packages, &leaves)?;
            vec![commit, welcome.unwrap_or_default()]
        }
        "delete" => {
            device.delete(arg(args, 1)?)?;
            vec![]
        }
        "members" => device.members(arg(args, 1)?)?.into_iter().flat_map(|(identity, key)| [identity, key]).collect(),
        "add" => {
            let packages: Vec<Vec<u8>> = args.iter().skip(2).map(|a| a.to_vec()).collect();
            let (commit, welcome) = device.add(arg(args, 1)?, &packages)?;
            vec![commit, welcome]
        }
        "remove" => {
            let identities: Vec<Vec<u8>> = args.iter().skip(2).map(|a| a.to_vec()).collect();
            vec![device.remove(arg(args, 1)?, &identities)?]
        }
        "merge" => vec![dec(device.merge(arg(args, 1)?)?)],
        "discard" => {
            device.discard(arg(args, 1)?)?;
            vec![]
        }
        "welcome_sender" => {
            let (identity, key, epoch) = device.welcome_sender(arg(args, 1)?, arg(args, 2)?)?;
            vec![identity, key, dec(epoch)]
        }
        "join" => vec![device.join(arg(args, 1)?, arg(args, 2)?)?],
        "encrypt" => vec![device.encrypt(arg(args, 1)?, arg(args, 2)?)?],
        "process" => match device.process(arg(args, 1)?)? {
            Processed::Application { sender, plaintext } => vec![b"application".to_vec(), sender, plaintext],
            Processed::Commit { epoch, active, committer } => vec![b"commit".to_vec(), dec(epoch), flag(active), committer],
            Processed::Proposal => vec![b"proposal".to_vec()],
        },
        _ => return Err(Error(format!("no such operation: {op}"))),
    })
}

fn pack(items: &[Vec<u8>]) -> Vec<u8> {
    let mut out = Vec::with_capacity(items.iter().map(|i| i.len() + 4).sum());
    for item in items {
        out.extend_from_slice(&(item.len() as u32).to_be_bytes());
        out.extend_from_slice(item);
    }
    out
}

/// Do the operation `op` with `argc` arguments. 0 and the result's items in
/// `*out`, or 1 and one item, the reason, for an operation that failed, or
/// 2 for a call that could not be read. `*out` is freed with
/// [`tacky_mls_free`].
///
/// # Safety
/// `op` is a NUL-terminated string; `argv` points at `argc` byte strings,
/// each readable for its length; `out` and `out_len` are writable.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mls_call(op: *const c_char, argv: *const TackyMlsBytes, argc: usize, out: *mut *mut u8, out_len: *mut usize) -> c_int {
    if op.is_null() || out.is_null() || out_len.is_null() || (argv.is_null() && argc != 0) {
        return 2;
    }
    // SAFETY: the caller states `op` is NUL-terminated and `argv` holds `argc` readable byte strings.
    let (name, args) = unsafe {
        let Ok(name) = CStr::from_ptr(op).to_str() else { return 2 };
        let raw: &[TackyMlsBytes] = if argc == 0 { &[] } else { std::slice::from_raw_parts(argv, argc) };
        let args: Vec<&[u8]> = raw.iter().map(|b| if b.len == 0 || b.ptr.is_null() { &[][..] } else { std::slice::from_raw_parts(b.ptr, b.len) }).collect();
        (name, args)
    };
    let (code, items) = match catch_unwind(AssertUnwindSafe(|| dispatch(name, &args))) {
        Ok(Ok(items)) => (0, items),
        Ok(Err(e)) => (1, vec![e.0.into_bytes()]),
        Err(_) => (1, vec![b"tacky-mls panicked".to_vec()]),
    };
    let packed = pack(&items).into_boxed_slice();
    // SAFETY: the caller states `out` and `out_len` are writable.
    unsafe {
        *out_len = packed.len();
        *out = Box::into_raw(packed) as *mut u8;
    }
    code
}

/// Free what [`tacky_mls_call`] wrote to `*out`.
///
/// # Safety
/// `ptr` and `len` are a result of [`tacky_mls_call`], freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn tacky_mls_free(ptr: *mut u8, len: usize) {
    if ptr.is_null() {
        return;
    }
    // SAFETY: the caller states these are tacky_mls_call's, which made them from a boxed slice of this length.
    drop(unsafe { Box::from_raw(std::ptr::slice_from_raw_parts_mut(ptr, len)) });
}
