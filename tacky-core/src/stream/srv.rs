//! Finding the server from the domain: RFC 6120 §3.2.1 and XEP-0368.
//!
//! A domain's XMPP host is usually not the domain itself -- `example.com`
//! is a web server, `xmpp.example.com` speaks XMPP -- and DNS SRV records
//! are how the domain says so. Two names are asked:
//!
//! * `_xmpps-client._tcp.<domain>` (XEP-0368): TLS from the first byte,
//!   conventionally on 5223;
//! * `_xmpp-client._tcp.<domain>` (RFC 6120): TCP, upgraded by STARTTLS,
//!   conventionally on 5222.
//!
//! XEP-0368 §3 says to treat the two answers as one set, so they are
//! merged before ordering: lower priority first, and within a priority the
//! weighted shuffle of RFC 2782 §"Weight", so a domain that spreads load
//! across hosts gets it spread. The connection then dials the targets in that
//! order until one answers.
//!
//! When there are no records, or the lookup fails, the fallback of RFC 6120
//! §3.2.1 step 3 applies: the domain itself on 5222 with STARTTLS -- which is
//! what every client did before there was a lookup. The lookup is made to
//! fail *fast* rather than well: a stub-resolver timeout of a few hundred
//! milliseconds and one attempt, because where the system resolver's
//! configuration is not readable (a chroot, a sandbox) an account must
//! fall back to its domain at once rather than hang behind a resolver that
//! will never answer.
//!
//! Android has no `/etc/resolv.conf` either, so until 2026-10-17 every
//! lookup there fell back, and a domain whose server is elsewhere
//! (`narayana.im`, served from `xmpp.narayana.im`) refused the connection.
//! There the query goes to the system's own resolver instead, through the
//! NDK's DNS API (`android_res_nquery`, `<android/multinetwork.h>`, API
//! 29; the app's floor is 30), which is netd's: the network's servers, its
//! Private DNS and its cache, as every other app's lookups are, each of the
//! two queries given 2 s (`android::TIMEOUT`) rather than [`LOOKUP_TIMEOUT`].
//!
//! A host that knows its server names it with a host and port and never
//! gets here; that is also the way round a broken or lying SRV set.
//!
//! One thing is not fallen back from: an `_xmpp-client` answer whose only
//! target is `.`. RFC 2782 defines that as "the service is decidedly not
//! available at this domain", and RFC 6120 says a client MUST abort on it,
//! so [`candidates`] answers an empty list (unless `_xmpps-client` names a
//! target of its own) and the connection reports the domain as offering no
//! service instead of knocking on a port the domain said is closed. The
//! same `.` under `_xmpps-client` is XEP-0368's way of saying "no direct
//! TLS here" and withdraws only that: judged per name, it contributes
//! nothing and the rest of the rules apply.

use std::collections::hash_map::RandomState;
use std::hash::{BuildHasher, Hasher};
use std::time::Duration;

use super::transport::Candidate;

/// The most targets a domain's SRV records are dialled at: the first 16 in
/// the order of RFC 2782 (priority, then the weighted shuffle), the rest
/// dropped. An answer may carry some 2,000 records over TCP, and each
/// target is up to two connect steps (about 20 s at the default step), so
/// a spoofed or hostile set held the connect for hours, one target after
/// another. Real deployments publish a handful (a primary and a backup or
/// two, under each of the two names); 16 keeps every one of them, a
/// whole best priority group of any real size included, and bounds the
/// walk to some five minutes at its worst (N3 of the alpha7 core audit).
pub const MAX_SRV_CANDIDATES: usize = 16;

/// One SRV record, as either query answered it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SrvRecord {
    /// Lower is tried first.
    pub priority: u16,
    /// Within a priority, the share of first tries this target gets.
    pub weight: u16,
    /// The port on the target.
    pub port: u16,
    /// The host to dial; `.` means the service is not offered.
    pub target: String,
    /// From `_xmpps-client` (TLS from the first byte) rather than
    /// `_xmpp-client` (STARTTLS).
    pub direct_tls: bool,
}

/// How long one query may take. Short on purpose: see the module
/// documentation for why a lookup that cannot succeed must fail quickly.
pub const LOOKUP_TIMEOUT: Duration = Duration::from_millis(500);

/// The default STARTTLS port, and the fallback endpoint's.
pub const DEFAULT_PORT: u16 = 5222;

/// What to dial when the domain publishes nothing usable.
pub fn fallback(domain: &str) -> Candidate {
    Candidate::StartTls {
        host: domain.to_owned(),
        port: DEFAULT_PORT,
    }
}

/// The two SRV names for a domain: the direct-TLS one first, because that
/// is the order XEP-0368 lists them and the one a reader expects.
pub fn names(domain: &str) -> [(String, bool); 2] {
    [
        (format!("_xmpps-client._tcp.{domain}."), true),
        (format!("_xmpp-client._tcp.{domain}."), false),
    ]
}

/// Order records as RFC 2782 says: by priority, then a weighted shuffle
/// within each priority. `random` answers a number in `0..=bound`; it is a
/// parameter so the order is testable, and so production can use the
/// standard library's entropy without another dependency.
pub fn order(mut records: Vec<SrvRecord>, random: &mut impl FnMut(u32) -> u32) -> Vec<SrvRecord> {
    records.sort_by_key(|r| r.priority);
    let mut out = Vec::with_capacity(records.len());
    let mut rest = records.into_iter().peekable();
    while let Some(first) = rest.next() {
        let priority = first.priority;
        let mut group = vec![first];
        while let Some(r) = rest.next_if(|r| r.priority == priority) {
            group.push(r);
        }
        // RFC 2782: zero-weight records go to the front of the group before
        // the selection, so they get a small chance rather than none.
        group.sort_by_key(|r| r.weight != 0);
        while !group.is_empty() {
            let total: u32 = group.iter().map(|r| u32::from(r.weight)).sum();
            let pick = random(total);
            let mut running = 0u32;
            let idx = group
                .iter()
                .position(|r| {
                    running += u32::from(r.weight);
                    running >= pick
                })
                .unwrap_or(0);
            out.push(group.remove(idx));
        }
    }
    out
}

/// The endpoints to try for `domain`, in order, given a way to look SRV
/// records up. `lookup` takes a name and answers its records or why not;
/// an error or an empty answer for a name simply contributes nothing.
///
/// * Usable records (a real target and a port other than 0) from either
///   name: their targets, each as a [`Candidate::DirectTls`] or
///   [`Candidate::StartTls`] according to which name answered it.
/// * None, and `_xmpp-client` answered `.` alone: an empty list -- the
///   domain offers no service.
/// * None otherwise (no records, both lookups failing, `.` under
///   `_xmpps-client` alone, records on port 0): the fallback, the domain
///   itself on 5222 with STARTTLS.
///
/// At most [`MAX_SRV_CANDIDATES`] of them, the first in order.
pub fn candidates(
    domain: &str,
    lookup: &mut impl FnMut(&str) -> Result<Vec<SrvRecord>, String>,
    random: &mut impl FnMut(u32) -> u32,
) -> Vec<Candidate> {
    ranked(domain, lookup, random).into_iter().map(|(_, c)| c).collect()
}

/// [`candidates`] with each one's SRV priority (the fallback's 0), in the
/// same order: what XEP-0495 Happy Eyeballs groups by, a priority's
/// targets raced together before the next priority is tried.
pub fn ranked(
    domain: &str,
    lookup: &mut impl FnMut(&str) -> Result<Vec<SrvRecord>, String>,
    random: &mut impl FnMut(u32) -> u32,
) -> Vec<(u16, Candidate)> {
    let mut records = Vec::new();
    let mut no_service = false;
    for (name, direct_tls) in names(domain) {
        if let Ok(mut found) = lookup(&name) {
            // A "." is judged per name: under _xmpp-client the domain
            // offers no XMPP, under _xmpps-client only no direct TLS.
            let dot = !found.is_empty() && found.iter().all(|r| r.target == ".");
            if dot && !direct_tls {
                no_service = true;
            }
            for r in &mut found {
                r.direct_tls = direct_tls;
            }
            records.extend(found.into_iter().filter(|r| r.target != "." && r.port != 0));
        }
    }
    if records.is_empty() {
        return if no_service { Vec::new() } else { vec![(0, fallback(domain))] };
    }
    order(records, random)
        .into_iter()
        .take(MAX_SRV_CANDIDATES)
        .map(|r| {
            let host = r.target.trim_end_matches('.').to_owned();
            let c = if r.direct_tls {
                Candidate::DirectTls { host, port: r.port }
            } else {
                Candidate::StartTls { host, port: r.port }
            };
            (r.priority, c)
        })
        .collect()
}

/// Consecutive candidates of one priority together, in order: the groups
/// XEP-0495 races one at a time.
pub fn groups(ranked: Vec<(u16, Candidate)>) -> Vec<Vec<Candidate>> {
    let mut out: Vec<Vec<Candidate>> = Vec::new();
    let mut last = None;
    for (p, c) in ranked {
        match out.last_mut() {
            Some(g) if last == Some(p) => g.push(c),
            _ => out.push(vec![c]),
        }
        last = Some(p);
    }
    out
}

/// A way to look SRV records up in place of the system's resolver: a test's
/// scripted answer for a domain that has none. Not a host's business.
#[doc(hidden)]
#[derive(Clone)]
pub struct SrvLookup(pub std::sync::Arc<dyn Fn(&str) -> Result<Vec<SrvRecord>, String> + Send + Sync>);

impl std::fmt::Debug for SrvLookup {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SrvLookup")
    }
}

/// [`resolve`] with `lookup` in place of the system's resolver.
#[doc(hidden)]
pub fn resolve_with(domain: &str, lookup: &SrvLookup) -> Vec<Candidate> {
    resolve_with_ranked(domain, lookup).into_iter().map(|(_, c)| c).collect()
}

/// [`resolve_ranked`] with `lookup` in place of the system's resolver.
#[doc(hidden)]
pub fn resolve_with_ranked(domain: &str, lookup: &SrvLookup) -> Vec<(u16, Candidate)> {
    let mut rng = random_below;
    ranked(domain, &mut |name| (lookup.0)(name), &mut rng)
}

/// Look the domain up with the system's resolver and answer what to dial;
/// see the module documentation for the fallbacks. Never blocks for longer
/// than the two queries' [`LOOKUP_TIMEOUT`]s (on Android, their
/// `android::TIMEOUT`s).
pub fn resolve(domain: &str) -> Vec<Candidate> {
    resolve_ranked(domain).into_iter().map(|(_, c)| c).collect()
}

/// [`resolve`] with each candidate's SRV priority ([`ranked`]).
pub fn resolve_ranked(domain: &str) -> Vec<(u16, Candidate)> {
    #[cfg(target_os = "android")]
    if android::available() {
        let mut rng = random_below;
        return ranked(domain, &mut android::lookup, &mut rng);
    }
    resolve_from(domain, system_conf())
}

/// The SRV records of a DNS answer as it came off the wire (what Android's
/// resolver hands back): records of other types (a CNAME on the way) are
/// passed over, and an answer with none, NXDOMAIN among them, is an empty
/// list, which [`candidates`] falls back from. Which name was asked, and so
/// `direct_tls`, is [`candidates`]' to set.
#[cfg(any(target_os = "android", test))]
fn srv_answer(wire: &[u8]) -> Result<Vec<SrvRecord>, String> {
    use hickory_resolver::proto::op::Message;
    let message = Message::from_vec(wire).map_err(|e| e.to_string())?;
    Ok(srv_records(&message.answers))
}

/// The SRV records among `answers` (a CNAME on the way passed over), the
/// target as the system resolver will look it up: an IDN target stays
/// punycode. `direct_tls` is [`candidates`]' to set.
fn srv_records(answers: &[hickory_resolver::proto::rr::Record]) -> Vec<SrvRecord> {
    use hickory_resolver::proto::rr::RData;
    answers
        .iter()
        .filter_map(|record| match &record.data {
            RData::SRV(srv) => Some(SrvRecord {
                priority: srv.priority,
                weight: srv.weight,
                port: srv.port,
                target: srv.target.to_ascii(),
                direct_tls: false,
            }),
            _ => None,
        })
        .collect()
}

/// Android's resolver, reached through libandroid's DNS API, looked up at
/// run time: libandroid is in every app process, and naming it at link
/// time would be one more library for every embedder to add.
#[cfg(target_os = "android")]
mod android {
    use std::ffi::{CString, c_char, c_int, c_void};
    use std::sync::OnceLock;
    use std::time::{Duration, Instant};

    use super::SrvRecord;

    /// How long one query may take. Longer than [`super::LOOKUP_TIMEOUT`]:
    /// this resolver is known to be there, and a mobile network's first
    /// query of a name can take a second or more.
    pub const TIMEOUT: Duration = Duration::from_secs(2);

    /// `NETWORK_UNSPECIFIED`: the default network, as getaddrinfo uses.
    const NETWORK_UNSPECIFIED: u64 = 0;
    const NS_C_IN: c_int = 1;
    const NS_T_SRV: c_int = 33;

    type NQuery = unsafe extern "C" fn(u64, *const c_char, c_int, c_int, u32) -> c_int;
    type NResult = unsafe extern "C" fn(c_int, *mut c_int, *mut u8, usize) -> c_int;
    type Cancel = unsafe extern "C" fn(c_int);

    struct Api {
        query: NQuery,
        result: NResult,
        cancel: Cancel,
    }

    fn api() -> Option<&'static Api> {
        static API: OnceLock<Option<Api>> = OnceLock::new();
        API.get_or_init(|| {
            // SAFETY: dlopen and dlsym with NUL-terminated names; a symbol
            // found is the NDK function of the signature declared above.
            unsafe {
                let lib = libc::dlopen(c"libandroid.so".as_ptr(), libc::RTLD_NOW);
                if lib.is_null() {
                    return None;
                }
                let sym = |name: &std::ffi::CStr| -> *mut c_void { libc::dlsym(lib, name.as_ptr()) };
                let (q, r, c) = (sym(c"android_res_nquery"), sym(c"android_res_nresult"), sym(c"android_res_cancel"));
                if q.is_null() || r.is_null() || c.is_null() {
                    return None;
                }
                Some(Api {
                    query: std::mem::transmute::<*mut c_void, NQuery>(q),
                    result: std::mem::transmute::<*mut c_void, NResult>(r),
                    cancel: std::mem::transmute::<*mut c_void, Cancel>(c),
                })
            }
        })
        .as_ref()
    }

    /// Whether the API is there (API 29 and up).
    pub fn available() -> bool {
        api().is_some()
    }

    /// One SRV query. An answer with no SRV records (NXDOMAIN among them)
    /// is an empty list, which [`super::candidates`] falls back from.
    pub fn lookup(name: &str) -> Result<Vec<SrvRecord>, String> {
        let api = api().ok_or("no android_res_nquery")?;
        let cname = CString::new(name).map_err(|e| e.to_string())?;
        // SAFETY: a NUL-terminated name; the fd it answers is ours until
        // android_res_nresult or android_res_cancel closes it.
        let fd = unsafe { (api.query)(NETWORK_UNSPECIFIED, cname.as_ptr(), NS_C_IN, NS_T_SRV, 0) };
        if fd < 0 {
            return Err(format!("android_res_nquery: {}", std::io::Error::from_raw_os_error(-fd)));
        }
        let mut pfd = libc::pollfd { fd, events: libc::POLLIN, revents: 0 };
        // A signal restarts the wait for what is left of it, not for all of it.
        let deadline = Instant::now() + TIMEOUT;
        let ready = loop {
            let left = deadline.saturating_duration_since(Instant::now());
            // SAFETY: one pollfd, ours.
            let n = unsafe { libc::poll(&mut pfd, 1, left.as_millis() as c_int) };
            if n < 0 && std::io::Error::last_os_error().kind() == std::io::ErrorKind::Interrupted {
                continue;
            }
            break n;
        };
        if ready <= 0 {
            // SAFETY: the query's fd, not yet answered; this closes it.
            unsafe { (api.cancel)(fd) };
            return Err("android_res_nquery: no answer".to_owned());
        }
        let mut rcode: c_int = 0;
        let mut buf = vec![0u8; 8192];
        // SAFETY: the answered fd, which this closes, and a buffer of the length given.
        let n = unsafe { (api.result)(fd, &mut rcode, buf.as_mut_ptr(), buf.len()) };
        if n < 0 {
            return Err(format!("android_res_nresult: {}", std::io::Error::from_raw_os_error(-n)));
        }
        buf.truncate(n as usize);
        super::srv_answer(&buf)
    }
}

/// The resolver's configuration and options, as the machine's is read.
type ResolverConf = (hickory_resolver::config::ResolverConfig, hickory_resolver::config::ResolverOpts);

/// The machine's resolver configuration: hickory's own reading of it on
/// Linux, the BSDs and Windows (resolv.conf, the registry), and
/// /etc/resolv.conf read here on Android and Apple, where hickory would ask
/// over JNI and SystemConfiguration (see Cargo.toml). An error is a machine
/// without a readable configuration, which [`resolve_from`] falls back from.
fn system_conf() -> Result<ResolverConf, String> {
    #[cfg(any(target_os = "android", target_vendor = "apple"))]
    {
        let data = std::fs::read("/etc/resolv.conf").map_err(|e| e.to_string())?;
        resolv_conf(&data)
    }
    #[cfg(not(any(target_os = "android", target_vendor = "apple")))]
    {
        hickory_resolver::system_conf::read_system_conf().map_err(|e| e.to_string())
    }
}

/// A resolv.conf as hickory 0.24 read it on every Unix: its name servers
/// (UDP and TCP on port 53 each, a negative answer not trusted, so the
/// next server is asked), its domain, its search list (`--` skipped) and
/// its ndots, timeout, attempts and edns0; a file that does not parse, or
/// names no server, is an error.
#[cfg(any(target_os = "android", target_vendor = "apple", test))]
fn resolv_conf(data: &[u8]) -> Result<ResolverConf, String> {
    use hickory_resolver::config::{ConnectionConfig, NameServerConfig, ResolverConfig, ResolverOpts};
    use hickory_resolver::proto::rr::Name;
    use std::str::FromStr;
    let parsed = resolv_conf::Config::parse(data).map_err(|e| format!("Error parsing resolv.conf: {e}"))?;
    // A host name the resolv_conf crate takes for a domain may not be one
    // ("matt.schulte's computer"): no domain then rather than an error.
    let domain = parsed.get_system_domain().and_then(|d| Name::from_str(&d).ok());
    let servers: Vec<NameServerConfig> = parsed
        .nameservers
        .iter()
        .map(|ip| NameServerConfig::new(ip.into(), false, vec![ConnectionConfig::udp(), ConnectionConfig::tcp()]))
        .collect();
    if servers.is_empty() {
        return Err("no nameservers found in resolv.conf".to_owned());
    }
    let search = parsed
        .get_last_search_or_domain()
        .filter(|d| *d != "--")
        .map(|d| Name::from_str_relaxed(d).map_err(|e| format!("Error parsing resolv.conf: {e}")))
        .collect::<Result<Vec<_>, _>>()?;
    let mut opts = ResolverOpts::default();
    opts.ndots = parsed.ndots as usize;
    opts.timeout = Duration::from_secs(u64::from(parsed.timeout));
    opts.attempts = parsed.attempts as usize;
    opts.edns0 = parsed.edns0;
    Ok((ResolverConfig::from_parts(domain, search, servers), opts))
}

/// [`resolve`] with the resolver configuration `conf` in place of the
/// machine's: what a test points at a name server of its own, or hands the
/// error a machine without a readable configuration gets.
///
/// hickory's resolver is async (since 0.25): it runs here on a
/// current-thread runtime of its own, built for this domain's two queries
/// and dropped with them, which is what 0.24's synchronous resolver did
/// inside. The lookups and the resolver's background tasks are on that one
/// runtime, so `block_on` drives both.
fn resolve_from(domain: &str, conf: Result<ResolverConf, String>) -> Vec<(u16, Candidate)> {
    let mut rng = random_below;
    let (runtime, resolver) = match system_resolver(conf) {
        Ok(r) => r,
        // No readable resolver configuration (Android, a chroot, a sandbox):
        // the fallback, at once.
        Err(_) => return vec![(0, fallback(domain))],
    };
    let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
        let answer = runtime.block_on(resolver.srv_lookup(name)).map_err(|e| e.to_string())?;
        Ok(srv_records(answer.answers()))
    };
    ranked(domain, &mut lookup, &mut rng)
}

/// The machine's stub resolver (`conf`, its configuration as read), with
/// this module's timeout and a single attempt in place of the
/// configuration's own, and the runtime it runs on.
fn system_resolver(conf: Result<ResolverConf, String>) -> Result<(tokio::runtime::Runtime, TokioResolver), String> {
    use hickory_resolver::net::runtime::TokioRuntimeProvider;
    let (config, mut opts) = conf?;
    opts.timeout = LOOKUP_TIMEOUT;
    opts.attempts = 1;
    let runtime = tokio::runtime::Builder::new_current_thread().enable_all().build().map_err(|e| e.to_string())?;
    // The provider and the resolver's pool are made inside the runtime, as
    // they would be in an async caller.
    let _inside = runtime.enter();
    let resolver = hickory_resolver::Resolver::builder_with_config(config, TokioRuntimeProvider::default())
        .with_options(opts)
        .build()
        .map_err(|e| e.to_string())?;
    drop(_inside);
    Ok((runtime, resolver))
}

/// hickory's resolver over tokio.
type TokioResolver = hickory_resolver::TokioResolver;

/// A number in `0..=bound` from the standard library's per-process random
/// hasher seed. Load spreading needs no more than that.
fn random_below(bound: u32) -> u32 {
    if bound == 0 {
        return 0;
    }
    let mut h = RandomState::new().build_hasher();
    h.write_u32(bound);
    // The modulo bias over a u64 is immaterial at this size.
    (h.finish() % (u64::from(bound) + 1)) as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, Mutex};

    fn rec(priority: u16, weight: u16, port: u16, target: &str) -> SrvRecord {
        SrvRecord {
            priority,
            weight,
            port,
            target: target.to_owned(),
            direct_tls: false,
        }
    }

    /// The endpoints as the driver's log names them.
    fn targets(eps: &[Candidate]) -> Vec<String> {
        eps.iter().map(ToString::to_string).collect()
    }

    fn rtargets(eps: &[(u16, Candidate)]) -> Vec<String> {
        eps.iter().map(|(_, c)| c.to_string()).collect()
    }

    /// XEP-0495: the ranked candidates keep their priorities, and the
    /// groups are the runs of one priority, in order.
    #[test]
    fn ranked_candidates_group_by_priority() {
        let recs = vec![rec(10, 0, 5222, "b.example."), rec(0, 5, 5222, "a1.example."), rec(0, 5, 5223, "a2.example."), rec(20, 0, 5222, "c.example.")];
        let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
            if name.starts_with("_xmpps") { Ok(vec![rec(0, 1, 5223, "d.example.")]) } else { Ok(recs.clone()) }
        };
        let mut rng = |_| 0;
        let r = ranked("example", &mut lookup, &mut rng);
        assert_eq!(r.iter().map(|(p, _)| *p).collect::<Vec<_>>(), [0, 0, 0, 10, 20]);
        let g = groups(r);
        assert_eq!(g.iter().map(Vec::len).collect::<Vec<_>>(), [3, 1, 1]);
        assert!(g[0].iter().any(|c| c.to_string() == "direct-tls d.example:5223"), "{g:?}");
        assert_eq!(targets(&g[1]), ["starttls b.example:5222"]);
        assert!(groups(Vec::new()).is_empty());
    }

    /// Priority decides first, whatever the weights; within a priority the
    /// weighted pick follows the random number handed in, so a fixed
    /// sequence gives a fixed order.
    #[test]
    fn ordering_is_by_priority_then_weighted_within_it() {
        let records = vec![
            rec(20, 100, 5222, "backup."),
            rec(10, 10, 5222, "light."),
            rec(10, 30, 5222, "heavy."),
            rec(10, 0, 5222, "never."),
            rec(5, 1, 5223, "first."),
        ];
        // Draws: priority 5 has one record (total 1, draw 0 picks it);
        // priority 10 totals 40 with `never.` (0) in front: a draw of 40
        // walks past 0 and 10 to `heavy.`, then out of the remaining 10 a
        // draw of 1 lands on `light.`, leaving `never.`; priority 20 is one.
        let mut draws = vec![0u32, 40, 1, 0, 0].into_iter();
        let mut random = |bound: u32| {
            let d = draws.next().unwrap();
            assert!(d <= bound, "the draw must lie within the group's total");
            d
        };
        let ordered = order(records, &mut random);
        let names: Vec<&str> = ordered.iter().map(|r| r.target.as_str()).collect();
        assert_eq!(names, ["first.", "heavy.", "light.", "never.", "backup."]);

        // A draw of 0 always takes the front of the group: a zero-weight
        // record gets its small chance, as RFC 2782 wants.
        let mut zero = |_bound: u32| 0;
        let ordered = order(vec![rec(1, 50, 1, "a."), rec(1, 0, 1, "z.")], &mut zero);
        assert_eq!(ordered.first().map(|r| r.target.as_str()), Some("z."));
    }

    /// A set of hundreds of records (a spoofed answer, a hostile zone) is
    /// dialled at its first MAX_SRV_CANDIDATES only, in order: the best
    /// priorities are what is kept.
    #[test]
    fn a_huge_record_set_is_cut_to_the_first_candidates_in_order() {
        let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
            if name.starts_with("_xmpps") {
                return Ok(Vec::new());
            }
            Ok((0..2000u16).rev().map(|i| rec(i, 0, 5222, &format!("t{i}.example.com."))).collect())
        };
        let mut zero = |_bound: u32| 0;
        let eps = candidates("example.com", &mut lookup, &mut zero);
        assert_eq!(eps.len(), MAX_SRV_CANDIDATES);
        let want: Vec<String> = (0..MAX_SRV_CANDIDATES).map(|i| format!("starttls t{i}.example.com:5222")).collect();
        assert_eq!(targets(&eps), want);
    }

    /// The two names are one set: a direct-TLS record at a better priority
    /// is tried before a STARTTLS one, and each target keeps the kind of
    /// the name that answered it, port included.
    #[test]
    fn both_names_merge_into_one_ordered_set() {
        let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
            if name == "_xmpps-client._tcp.example.com." {
                return Ok(vec![rec(5, 0, 5223, "tls.example.com.")]);
            }
            assert_eq!(name, "_xmpp-client._tcp.example.com.", "only the two names are asked");
            Ok(vec![rec(10, 0, 5222, "xmpp.example.com."), rec(1, 0, 15222, "fast.example.com.")])
        };
        let mut zero = |_bound: u32| 0;
        let eps = candidates("example.com", &mut lookup, &mut zero);
        assert_eq!(
            targets(&eps),
            [
                "starttls fast.example.com:15222",
                "direct-tls tls.example.com:5223",
                "starttls xmpp.example.com:5222",
            ]
        );
    }

    /// A resolver that fails -- no configuration, a timeout, a refusal --
    /// yields the domain on 5222 with STARTTLS, as does one that answers
    /// nothing. That is what keeps an Android account connecting.
    #[test]
    fn a_failing_or_empty_lookup_falls_back_to_the_domain() {
        let mut failing = |_name: &str| -> Result<Vec<SrvRecord>, String> { Err("no /etc/resolv.conf".to_owned()) };
        let mut zero = |_bound: u32| 0;
        assert_eq!(
            targets(&candidates("example.com", &mut failing, &mut zero)),
            ["starttls example.com:5222"]
        );
        let mut empty = |_name: &str| -> Result<Vec<SrvRecord>, String> { Ok(Vec::new()) };
        assert_eq!(
            targets(&candidates("example.com", &mut empty, &mut zero)),
            ["starttls example.com:5222"]
        );
        // One name failing does not hide the other's answer.
        let mut half = |name: &str| -> Result<Vec<SrvRecord>, String> {
            if name.starts_with("_xmpps-") {
                Err("timed out".to_owned())
            } else {
                Ok(vec![rec(0, 0, 5222, "xmpp.example.com.")])
            }
        };
        assert_eq!(
            targets(&candidates("example.com", &mut half, &mut zero)),
            ["starttls xmpp.example.com:5222"]
        );
    }

    /// RFC 2782's `.` target: the domain says there is no service, and the
    /// answer is nothing to dial rather than a knock on 5222.
    #[test]
    fn a_dot_target_means_no_service() {
        let mut refused = |_name: &str| -> Result<Vec<SrvRecord>, String> { Ok(vec![rec(0, 0, 0, ".")]) };
        let mut zero = |_bound: u32| 0;
        assert!(candidates("example.com", &mut refused, &mut zero).is_empty());
        // Beside a real record it is merely skipped.
        let mut mixed = |name: &str| -> Result<Vec<SrvRecord>, String> {
            Ok(if name.starts_with("_xmpps-") {
                vec![rec(0, 0, 0, ".")]
            } else {
                vec![rec(0, 0, 5222, "xmpp.example.com.")]
            })
        };
        assert_eq!(
            targets(&candidates("example.com", &mut mixed, &mut zero)),
            ["starttls xmpp.example.com:5222"]
        );
    }

    /// XEP-0368's own convention: `_xmpps-client` "." says only "no direct
    /// TLS here". Beside an `_xmpp-client` that answers nothing (or fails)
    /// that is no verdict on the domain, which falls back to itself on
    /// 5222 as RFC 6120 §3.2.1 says; it was judged over the merged set and
    /// aborted the dial. A "." under `_xmpp-client` with no usable direct
    /// TLS record still aborts, and with one the direct TLS target is dialled.
    #[test]
    fn a_dot_under_xmpps_alone_still_falls_back_to_the_domain() {
        let mut zero = |_bound: u32| 0;
        for other in [Ok(Vec::new()), Err("NXDOMAIN".to_owned())] {
            let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
                if name.starts_with("_xmpps-") { Ok(vec![rec(0, 0, 0, ".")]) } else { other.clone() }
            };
            assert_eq!(targets(&candidates("example.com", &mut lookup, &mut zero)), ["starttls example.com:5222"]);
        }
        let mut starttls_dot = |name: &str| -> Result<Vec<SrvRecord>, String> {
            Ok(if name.starts_with("_xmpps-") { Vec::new() } else { vec![rec(0, 0, 0, ".")] })
        };
        assert!(candidates("example.com", &mut starttls_dot, &mut zero).is_empty());
        let mut direct_only = |name: &str| -> Result<Vec<SrvRecord>, String> {
            Ok(if name.starts_with("_xmpps-") { vec![rec(0, 0, 5223, "tls.example.com.")] } else { vec![rec(0, 0, 0, ".")] })
        };
        assert_eq!(targets(&candidates("example.com", &mut direct_only, &mut zero)), ["direct-tls tls.example.com:5223"]);
    }

    /// Android's path takes the resolver's answer as it came off the wire:
    /// the SRV records in it, a CNAME on the way passed over, an IDN target
    /// left in punycode, NXDOMAIN nothing, a truncated packet an error; and
    /// what the `_xmpps-client` query answered still dials direct TLS,
    /// since [`candidates`] marks the records by the name asked.
    #[test]
    fn a_wire_answer_gives_its_srv_records_and_the_name_asked_decides_the_kind() {
        use hickory_resolver::proto::op::{Message, MessageType, OpCode, ResponseCode};
        use hickory_resolver::proto::rr::rdata::{CNAME, SRV};
        use hickory_resolver::proto::rr::{Name, RData, Record};
        let wire = |owner: &str, srv: &[(u16, u16, u16, &str)]| {
            let mut m = Message::new(0, MessageType::Response, OpCode::Query);
            let owner = Name::from_ascii(owner).unwrap();
            let alias = CNAME(Name::from_ascii("alias.example.test.").unwrap());
            m.add_answer(Record::from_rdata(owner.clone(), 60, RData::CNAME(alias)));
            for (p, w, port, target) in srv {
                let srv = SRV::new(*p, *w, *port, Name::from_ascii(target).unwrap());
                m.add_answer(Record::from_rdata(owner.clone(), 60, RData::SRV(srv)));
            }
            if srv.is_empty() {
                m.metadata.response_code = ResponseCode::NXDomain;
            }
            m.to_vec().unwrap()
        };
        let tls = wire("_xmpps-client._tcp.example.test.", &[(0, 0, 5223, "xn--bcher-kva.example.test.")]);
        let tcp = wire("_xmpp-client._tcp.example.test.", &[(5, 0, 5222, "xmpp.example.test.")]);
        let none = wire("_xmpp-client._tcp.example.test.", &[]);
        assert_eq!(srv_answer(&tls).unwrap(), vec![rec(0, 0, 5223, "xn--bcher-kva.example.test.")]);
        assert_eq!(srv_answer(&none).unwrap(), Vec::new());
        assert!(srv_answer(&tls[..tls.len() - 3]).is_err());
        let mut lookup = |name: &str| srv_answer(if name.starts_with("_xmpps-") { &tls } else { &tcp });
        let mut first = |_| 0;
        assert_eq!(
            targets(&candidates("example.test", &mut lookup, &mut first)),
            ["direct-tls xn--bcher-kva.example.test:5223", "starttls xmpp.example.test:5222"]
        );
        let mut lookup = |_: &str| srv_answer(&none);
        assert_eq!(targets(&candidates("example.test", &mut lookup, &mut first)), ["starttls example.test:5222"]);
    }

    /// A record with a real target and port 0 names no port to dial, and is
    /// passed over; a target in punycode stays in punycode, which is what
    /// the system resolver looks up (`to_utf8` made it Unicode).
    #[test]
    fn a_port_zero_record_is_skipped_and_a_punycode_target_stays_ascii() {
        let mut zero = |_bound: u32| 0;
        let mut lookup = |name: &str| -> Result<Vec<SrvRecord>, String> {
            Ok(if name.starts_with("_xmpps-") { Vec::new() } else { vec![rec(0, 0, 0, "real.example.com."), rec(5, 0, 5222, "xmpp.example.com.")] })
        };
        assert_eq!(targets(&candidates("example.com", &mut lookup, &mut zero)), ["starttls xmpp.example.com:5222"]);
        let mut only_zero = |name: &str| -> Result<Vec<SrvRecord>, String> {
            Ok(if name.starts_with("_xmpps-") { Vec::new() } else { vec![rec(0, 0, 0, "real.example.com.")] })
        };
        assert_eq!(targets(&candidates("example.com", &mut only_zero, &mut zero)), ["starttls example.com:5222"]);
        let (port, _) = name_server(vec![("_xmpp-client._tcp.idn.test.", 0, 0, 5222, "xn--bcher-kva.idn.test.")]);
        assert_eq!(rtargets(&resolve_from("idn.test", Ok(resolver_at(port)))), ["starttls xn--bcher-kva.idn.test:5222"]);
    }

    /// The production draw stays inside the bound `order` asks for, a zero
    /// bound (a group of zero-weight records) always answers 0, and with it
    /// every record of a group comes out exactly once.
    #[test]
    fn the_system_draw_lies_within_its_bound_and_orders_every_record() {
        assert_eq!(random_below(0), 0);
        for bound in [1u32, 2, 7, 100, u32::MAX] {
            for _ in 0..50 {
                assert!(random_below(bound) <= bound);
            }
        }
        let records = vec![
            rec(10, 5, 1, "a."),
            rec(10, 0, 1, "b."),
            rec(10, 60, 1, "c."),
            rec(20, 0, 1, "d."),
            rec(20, 0, 1, "e."),
        ];
        for _ in 0..20 {
            let ordered = order(records.clone(), &mut random_below);
            let mut first: Vec<&str> = ordered[..3].iter().map(|r| r.target.as_str()).collect();
            first.sort_unstable();
            assert_eq!(first, ["a.", "b.", "c."], "priority 10 comes first, all of it");
            let mut rest: Vec<&str> = ordered[3..].iter().map(|r| r.target.as_str()).collect();
            rest.sort_unstable();
            assert_eq!(rest, ["d.", "e."]);
        }
    }

    /// The real entry point never hangs: without a resolver it answers the
    /// fallback, and with one it is bounded by the two timeouts. Either way
    /// an unresolvable domain comes back as itself.
    #[test]
    fn resolve_answers_within_the_timeouts() {
        let started = std::time::Instant::now();
        let eps = resolve("invalid");
        assert!(!eps.is_empty());
        let took = started.elapsed();
        assert!(took < Duration::from_secs(10), "the lookup took {took:?}");
        // Whatever DNS said, `invalid` has no SRV records (RFC 6761), so
        // the fallback is what comes back.
        assert_eq!(targets(&eps), ["starttls invalid:5222"]);
    }

    /// A test's scripted lookup stands in for the resolver, and a debug
    /// print names it rather than trying to print the closure.
    #[test]
    fn a_scripted_lookup_prints_as_its_name_and_answers_for_the_domain() {
        let lookup = SrvLookup(std::sync::Arc::new(|name: &str| {
            Ok(if name.starts_with("_xmpps-") { vec![rec(0, 0, 5223, "tls.example.test.")] } else { Vec::new() })
        }));
        assert_eq!(format!("{lookup:?}"), "SrvLookup");
        assert_eq!(targets(&resolve_with("example.test", &lookup)), ["direct-tls tls.example.test:5223"]);
    }

    /// A machine whose resolver configuration cannot be read (Android has no
    /// /etc/resolv.conf) gets the domain on 5222 at once, without a query.
    #[test]
    fn an_unreadable_resolver_configuration_falls_back_at_once() {
        let started = std::time::Instant::now();
        let none = Err("no /etc/resolv.conf".to_owned());
        assert_eq!(rtargets(&resolve_from("example.test", none)), ["starttls example.test:5222"]);
        assert!(started.elapsed() < LOOKUP_TIMEOUT, "nothing was asked");
    }

    /// Android's and Apple's resolv.conf, read as hickory 0.24 read it: the
    /// servers over UDP and TCP on 53 with a negative answer not trusted,
    /// the domain, the search list without `--`, and the options; one that
    /// names no server, or does not parse, is an error, and so the fallback.
    #[test]
    fn a_resolv_conf_is_read_as_hickory_read_it_on_every_unix() {
        let (config, opts) = resolv_conf(
            b"domain example.test\nnameserver 192.0.2.1\nnameserver 2001:db8::1\nsearch -- lan corp.test\noptions ndots:2 timeout:3 attempts:4 edns0\n",
        )
        .unwrap();
        let ips: Vec<String> = config.name_servers().iter().map(|s| s.ip.to_string()).collect();
        assert_eq!(ips, ["192.0.2.1", "2001:db8::1"]);
        for s in config.name_servers() {
            assert!(!s.trust_negative_responses);
            let ports: Vec<(String, u16)> = s.connections.iter().map(|c| (format!("{:?}", c.protocol.to_protocol()), c.port)).collect();
            assert_eq!(ports, [("Udp".to_owned(), 53), ("Tcp".to_owned(), 53)]);
        }
        assert_eq!(config.domain().map(ToString::to_string).as_deref(), Some("example.test"));
        let search: Vec<String> = config.search().iter().map(ToString::to_string).collect();
        assert_eq!(search, ["lan", "corp.test"]);
        assert_eq!((opts.ndots, opts.timeout, opts.attempts, opts.edns0), (2, Duration::from_secs(3), 4, true));
        assert!(resolv_conf(b"search example.test\n").is_err(), "no server");
        assert!(resolv_conf(b"nameserver not-an-address\n").is_err(), "does not parse");
        let started = std::time::Instant::now();
        assert_eq!(rtargets(&resolve_from("example.test", resolv_conf(b""))), ["starttls example.test:5222"]);
        assert!(started.elapsed() < LOOKUP_TIMEOUT, "nothing was asked");
    }

    /// A name server on loopback that answers SRV queries from `records`
    /// (owner name, then priority, weight, port and target), NXDOMAIN for
    /// any other name; every name asked is kept.
    fn name_server(records: Vec<(&'static str, u16, u16, u16, &'static str)>) -> (u16, Arc<Mutex<Vec<String>>>) {
        use hickory_resolver::proto::op::{Message, ResponseCode};
        use hickory_resolver::proto::rr::rdata::SRV;
        use hickory_resolver::proto::rr::{Name, RData, Record};

        let sock = std::net::UdpSocket::bind("127.0.0.1:0").unwrap();
        let port = sock.local_addr().unwrap().port();
        let asked = Arc::new(Mutex::new(Vec::new()));
        let seen = asked.clone();
        std::thread::spawn(move || {
            let mut buf = [0u8; 1500];
            while let Ok((n, from)) = sock.recv_from(&mut buf) {
                let query = Message::from_vec(&buf[..n]).unwrap();
                let mut answer = Message::response(query.metadata.id, query.metadata.op_code);
                answer.metadata.recursion_desired = true;
                answer.metadata.recursion_available = true;
                for q in &query.queries {
                    let name = q.name().to_ascii();
                    seen.lock().unwrap().push(name.clone());
                    for (owner, priority, weight, port, target) in records.iter().filter(|r| r.0 == name) {
                        let srv = SRV::new(*priority, *weight, *port, Name::from_ascii(target).unwrap());
                        answer.add_answer(Record::from_rdata(Name::from_ascii(owner).unwrap(), 60, RData::SRV(srv)));
                    }
                    answer.add_query(q.clone());
                }
                if answer.answers.is_empty() {
                    answer.metadata.response_code = ResponseCode::NXDomain;
                }
                sock.send_to(&answer.to_vec().unwrap(), from).unwrap();
            }
        });
        (port, asked)
    }

    /// A resolver that asks the name server on loopback `port` and nothing
    /// else.
    fn resolver_at(port: u16) -> ResolverConf {
        use hickory_resolver::config::{ConnectionConfig, NameServerConfig, ResolverConfig, ResolverOpts};
        let mut udp = ConnectionConfig::udp();
        udp.port = port;
        let mut tcp = ConnectionConfig::tcp();
        tcp.port = port;
        let server = NameServerConfig::new(std::net::IpAddr::from([127, 0, 0, 1]), true, vec![udp, tcp]);
        (ResolverConfig::from_parts(None, Vec::new(), vec![server]), ResolverOpts::default())
    }

    /// The real resolver path against a name server of the test's own: both
    /// names are asked, every answer becomes a record with the priority,
    /// weight, port and target DNS gave it, the name that answered decides
    /// the kind, and a name with nothing (NXDOMAIN) contributes nothing --
    /// a domain with nothing under either name falls back to itself.
    #[test]
    fn the_resolver_turns_what_both_names_answer_into_ordered_endpoints() {
        let (port, asked) = name_server(vec![
            ("_xmpps-client._tcp.example.test.", 5, 0, 5223, "tls.example.test."),
            ("_xmpp-client._tcp.example.test.", 10, 0, 5222, "xmpp.example.test."),
            ("_xmpp-client._tcp.example.test.", 1, 0, 15222, "fast.example.test."),
            ("_xmpp-client._tcp.half.test.", 0, 0, 5222, "xmpp.half.test."),
        ]);
        assert_eq!(
            rtargets(&resolve_from("example.test", Ok(resolver_at(port)))),
            ["starttls fast.example.test:15222", "direct-tls tls.example.test:5223", "starttls xmpp.example.test:5222"]
        );
        let mut names = asked.lock().unwrap().clone();
        names.sort();
        names.dedup();
        assert_eq!(names, ["_xmpp-client._tcp.example.test.", "_xmpps-client._tcp.example.test."]);
        assert_eq!(rtargets(&resolve_from("half.test", Ok(resolver_at(port)))), ["starttls xmpp.half.test:5222"]);
        assert_eq!(rtargets(&resolve_from("nothing.test", Ok(resolver_at(port)))), ["starttls nothing.test:5222"]);
    }
}
