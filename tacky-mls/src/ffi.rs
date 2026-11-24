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

fn services() -> &'static Mutex<(u64, HashMap<u64, crate::ds::Service>)> {
    static SERVICES: OnceLock<Mutex<(u64, HashMap<u64, crate::ds::Service>)>> = OnceLock::new();
    SERVICES.get_or_init(|| Mutex::new((0, HashMap::new())))
}

/// The service's operations, `service_*` (crate::ds::Service, the MUX
/// component as Delivery Service), over services kept under their own
/// numbers.
fn dispatch_service(op: &str, args: &[&[u8]]) -> Result<Vec<Vec<u8>>, Error> {
    let mut held = services().lock().map_err(|_| Error("the services' lock is poisoned".into()))?;
    let dec = |n: u64| n.to_string().into_bytes();
    if op == "service_peek" {
        let p = crate::ds::Service::peek(arg(args, 0)?)?;
        let index = p.from.index().map(|i| dec(u64::from(i))).unwrap_or_default();
        return Ok(vec![p.group, dec(p.epoch), p.content.as_bytes().to_vec(), p.from.word().as_bytes().to_vec(), index]);
    }
    if op == "service_new" || op == "service_restore" {
        let service = if op == "service_new" { crate::ds::Service::new(arg(args, 0)?)? } else { crate::ds::Service::restore(arg(args, 0)?)? };
        held.0 += 1;
        let id = held.0;
        held.1.insert(id, service);
        return Ok(vec![dec(id)]);
    }
    let service = held.1.get_mut(&number(arg(args, 0)?)?).ok_or_else(|| Error("no such service".into()))?;
    Ok(match op {
        "service_free" => {
            let id = number(arg(args, 0)?)?;
            held.1.remove(&id);
            vec![]
        }
        "service_signature_key" => vec![service.signature_key()],
        "service_track" => {
            let tree = args.get(2).copied().filter(|t| !t.is_empty());
            let (group, epoch) = service.track(arg(args, 1)?, tree)?;
            vec![group, dec(epoch)]
        }
        "service_epoch" => vec![dec(service.epoch(arg(args, 1)?)?)],
        "service_leaves" => service
            .leaves(arg(args, 1)?)?
            .into_iter()
            .flat_map(|(index, identity, key)| [dec(u64::from(index)), identity, key])
            .collect(),
        "service_check" => match service.check(arg(args, 1)?)? {
            crate::ds::Verdict::Commit { epoch, external, removed, added } => {
                let mut out = vec![b"commit".to_vec(), dec(epoch), vec![if external { b'1' } else { b'0' }]];
                out.push(removed.iter().map(|l| l.to_string()).collect::<Vec<_>>().join(" ").into_bytes());
                out.extend(added);
                out
            }
            crate::ds::Verdict::Proposal => vec![b"proposal".to_vec()],
        },
        "service_remove" => {
            let leaf = u32::try_from(number(arg(args, 2)?)?).map_err(|_| Error("not a leaf".into()))?;
            let index = match args.get(3) { Some(a) => u32::try_from(number(a)?).map_err(|_| Error("not an index".into()))?, None => 0 };
            let proposal = service.remove(arg(args, 1)?, leaf, index)?;
            service.check(&proposal)?;
            vec![proposal]
        }
        "service_secret" => vec![service.secret()?],
        "service_external_sender" => vec![service.external_sender_bytes()?],
        "service_create" => {
            // service_create S GROUPINFO ?TREE? ?GROUP?: GROUP the id it must name
            let tree = args.get(2).copied().filter(|t| !t.is_empty());
            let expected = args.get(3).copied().filter(|t| !t.is_empty());
            let (group, epoch, leaves) = service.create_for(arg(args, 1)?, tree, expected)?;
            vec![group, dec(epoch), dec(leaves as u64)]
        }
        "service_has" => vec![vec![if service.has(arg(args, 1)?) { b'1' } else { b'0' }]],
        "service_stage" => match service.stage(arg(args, 1)?)? {
            crate::ds::Staged::Commit { epoch, external, committer, committer_identity, removed, added, members, proposals, path_credential } => {
                // commit EPOCH EXTERNAL COMMITTER_LEAF COMMITTER "REMOVED" MEMBERS
                //   PATH_CREDENTIAL N (KIND FROM INDEX BYREF LEAF CREDENTIAL)*N (IDENTITY REF LAST)...
                let mut out = vec![
                    b"commit".to_vec(),
                    dec(epoch),
                    vec![if external { b'1' } else { b'0' }],
                    committer.map(|l| dec(u64::from(l))).unwrap_or_default(),
                    committer_identity,
                    removed.iter().map(|l| l.to_string()).collect::<Vec<_>>().join(" ").into_bytes(),
                    dec(members as u64),
                    path_credential.unwrap_or_default(),
                    dec(proposals.len() as u64),
                ];
                for p in proposals {
                    out.push(p.kind.into_bytes());
                    out.push(p.from.word().as_bytes().to_vec());
                    out.push(p.from.index().map(|i| dec(u64::from(i))).unwrap_or_default());
                    out.push(vec![if p.by_reference { b'1' } else { b'0' }]);
                    out.push(p.leaf.map(|l| dec(u64::from(l))).unwrap_or_default());
                    out.push(p.credential.unwrap_or_default());
                }
                for a in added {
                    out.push(a.identity);
                    out.push(a.key_package_ref.unwrap_or_default());
                    out.push(vec![if a.last_resort { b'1' } else { b'0' }]);
                }
                out
            }
            crate::ds::Staged::Proposal { kind, from, leaf, credential } => vec![
                b"proposal".to_vec(),
                kind.into_bytes(),
                from.word().as_bytes().to_vec(),
                from.index().map(|i| dec(u64::from(i))).unwrap_or_default(),
                leaf.map(|l| dec(u64::from(l))).unwrap_or_default(),
                credential.unwrap_or_default(),
            ],
        },
        "service_accept" => {
            let info = args.get(2).copied().filter(|t| !t.is_empty());
            let tree = args.get(3).copied().filter(|t| !t.is_empty());
            let signer = args.get(4).copied().filter(|t| !t.is_empty());
            vec![dec(service.accept_signed(arg(args, 1)?, info, tree, signer)?)]
        }
        "service_discard" => {
            service.discard(arg(args, 1)?)?;
            vec![]
        }
        "service_hold_remove" => {
            let leaf = u32::try_from(number(arg(args, 2)?)?).map_err(|_| Error("not a leaf".into()))?;
            vec![service.hold_remove(arg(args, 1)?, leaf)?]
        }
        "service_group_info" => {
            let (info, tree, inline) = service.group_info(arg(args, 1)?)?;
            vec![info, tree, vec![if inline { b'1' } else { b'0' }]]
        }
        "service_held" => service
            .held(arg(args, 1)?)?
            .into_iter()
            .flat_map(|(kind, from, leaf)| {
                [
                    kind.into_bytes(),
                    from.word().as_bytes().to_vec(),
                    from.index().map(|i| dec(u64::from(i))).unwrap_or_default(),
                    leaf.map(|l| dec(u64::from(l))).unwrap_or_default(),
                ]
            })
            .collect(),
        "service_save" => vec![service.save(arg(args, 1)?)?],
        "service_load" => {
            let (group, epoch) = service.load(arg(args, 1)?)?;
            vec![group, dec(epoch)]
        }
        "service_forget" => {
            service.forget(arg(args, 1)?);
            vec![]
        }
        _ => return Err(Error(format!("no such operation: {op}"))),
    })
}

fn number(bytes: &[u8]) -> Result<u64, Error> {
    std::str::from_utf8(bytes).ok().and_then(|s| s.parse().ok()).ok_or_else(|| Error("not a handle".into()))
}

fn arg<'a>(args: &'a [&'a [u8]], i: usize) -> Result<&'a [u8], Error> {
    args.get(i).copied().ok_or_else(|| Error("too few arguments".into()))
}

/// `N KEYPACKAGE*N LEAF...` from the third argument on.
fn packages_and_leaves(args: &[&[u8]]) -> Result<(Vec<Vec<u8>>, Vec<u32>), Error> {
    let n = usize::try_from(number(arg(args, 2)?)?).map_err(|_| Error("not a count".into()))?;
    let packages: Vec<Vec<u8>> = args.iter().skip(3).take(n).map(|a| a.to_vec()).collect();
    if packages.len() != n {
        return Err(Error("too few arguments".into()));
    }
    let mut leaves = Vec::new();
    for a in args.iter().skip(3 + n) {
        leaves.push(u32::try_from(number(a)?).map_err(|_| Error("not a leaf".into()))?);
    }
    Ok((packages, leaves))
}

fn dispatch(op: &str, args: &[&[u8]]) -> Result<Vec<Vec<u8>>, Error> {
    if op.starts_with("service_") {
        return dispatch_service(op, args);
    }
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
        "external_sender" => return Ok(vec![crate::ds::external_sender(arg(args, 0)?, arg(args, 1)?)?]),
        "inspect_group_info" => {
            // inspect_group_info GROUPINFO ?TREE? -> GROUP EPOCH SIGNER N SENDER*N (LEAF IDENTITY KEY)...
            let tree = args.get(1).copied().filter(|t| !t.is_empty());
            let view = crate::ds::inspect_group_info(arg(args, 0)?, tree)?;
            let mut out = vec![view.group_id, dec(view.epoch), dec(u64::from(view.signer)), dec(view.external_senders.len() as u64)];
            out.extend(view.external_senders);
            out.extend(view.leaves.into_iter().flat_map(|(index, identity, key)| [dec(u64::from(index)), identity, key]));
            return Ok(out);
        }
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
            let (packages, leaves) = packages_and_leaves(args)?;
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
        "welcome_members" => device
            .welcome_members(arg(args, 1)?, arg(args, 2)?)?
            .into_iter()
            .flat_map(|(index, identity, key)| [dec(u64::from(index)), identity, key])
            .collect(),
        "join" => vec![device.join(arg(args, 1)?, arg(args, 2)?)?],
        "encrypt" => vec![device.encrypt(arg(args, 1)?, arg(args, 2)?)?],
        "process" => match device.process(arg(args, 1)?)? {
            Processed::Application { sender, plaintext } => vec![b"application".to_vec(), sender, plaintext],
            Processed::Commit { epoch, active, committer, external } => {
                vec![b"commit".to_vec(), dec(epoch), flag(active), committer, flag(external)]
            }
            Processed::Proposal { kind, from, leaf } => vec![
                b"proposal".to_vec(),
                kind.into_bytes(),
                from.into_bytes(),
                leaf.map(|l| dec(u64::from(l))).unwrap_or_default(),
            ],
        },
        // The service's groups (https://ns.another.im/mls/1, crate::ds).
        "create_ds" => {
            // create_ds H GROUP (SENDER_IDENTITY SENDER_KEY)...
            let rest = &args[2.min(args.len())..];
            if rest.len() % 2 != 0 {
                return Err(Error("external senders come in pairs".into()));
            }
            let senders: Vec<(Vec<u8>, Vec<u8>)> = rest.chunks(2).map(|c| (c[0].to_vec(), c[1].to_vec())).collect();
            device.create_ds(arg(args, 1)?, &senders)?;
            vec![]
        }
        "create_ds_raw" => {
            // create_ds_raw H GROUP EXTERNAL_SENDER...
            let senders: Vec<Vec<u8>> = args.iter().skip(2).map(|a| a.to_vec()).collect();
            device.create_ds_raw(arg(args, 1)?, &senders)?;
            vec![]
        }
        "key_package_ds" => vec![device.key_package_ds()?],
        "external_senders" => device.external_senders(arg(args, 1)?)?,
        "group_info" => vec![device.group_info(arg(args, 1)?, args.get(2).is_none_or(|a| *a != b"0"))?],
        "ratchet_tree" => vec![device.ratchet_tree(arg(args, 1)?)?],
        "join_external" => {
            // join_external H GROUPINFO GROUP ?TREE? ?SELFREMOVE...?
            let tree = args.get(3).copied().filter(|t| !t.is_empty());
            let removes: Vec<Vec<u8>> = args.iter().skip(4).map(|a| a.to_vec()).collect();
            vec![device.join_external_with(arg(args, 1)?, tree, arg(args, 2)?, &removes)?]
        }
        "join_ds" => vec![device.join_ds(arg(args, 1)?, arg(args, 2)?)?],
        "self_remove" => vec![device.self_remove(arg(args, 1)?)?],
        "process_ds" => match device.process_ds(arg(args, 1)?, args.get(2).copied().unwrap_or_default())? {
            // process_ds H MESSAGE ?STAMPED-JID?: as process, a service's group's rules.
            Processed::Application { sender, plaintext } => vec![b"application".to_vec(), sender, plaintext],
            Processed::Commit { epoch, active, committer, external } => {
                vec![b"commit".to_vec(), dec(epoch), flag(active), committer, flag(external)]
            }
            Processed::Proposal { kind, from, leaf } => vec![
                b"proposal".to_vec(),
                kind.into_bytes(),
                from.into_bytes(),
                leaf.map(|l| dec(u64::from(l))).unwrap_or_default(),
            ],
        },
        "commit_pending" => {
            let (commit, welcome) = device.commit_pending(arg(args, 1)?)?;
            vec![commit, welcome.unwrap_or_default()]
        }
        "commit_ds" => {
            // commit_ds H GROUP N KEYPACKAGE*N LEAF... -> COMMIT WELCOME GROUPINFO
            let (packages, leaves) = packages_and_leaves(args)?;
            let (commit, welcome, info) = device.commit_ds(arg(args, 1)?, &packages, &leaves)?;
            vec![commit, welcome.unwrap_or_default(), info]
        }
        "commit_hostile" => {
            // commit_hostile H GROUP gce|psk|swap:IDENTITY -> COMMIT GROUPINFO (tests only)
            let what = std::str::from_utf8(arg(args, 2)?).map_err(|_| Error("not UTF-8".into()))?;
            let (commit, info) = device.commit_hostile(arg(args, 1)?, what)?;
            vec![commit, info]
        }
        "discard_keeping" => {
            device.discard_keeping(arg(args, 1)?, args.get(2).is_some_and(|a| *a == b"1"))?;
            vec![]
        }
        "epoch_authenticator" => vec![device.epoch_authenticator(arg(args, 1)?)?],
        "pending_proposals" => vec![dec(device.pending_proposals(arg(args, 1)?)? as u64)],
        "export_secret" => {
            // export_secret H GROUP LABEL CONTEXT LENGTH
            let label = std::str::from_utf8(arg(args, 2)?).map_err(|_| Error("the label is not UTF-8".into()))?;
            let length = usize::try_from(number(arg(args, 4)?)?).map_err(|_| Error("not a length".into()))?;
            vec![device.export_secret(arg(args, 1)?, label, arg(args, 3)?, length)?]
        }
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
