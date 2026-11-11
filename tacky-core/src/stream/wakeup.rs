//! The I/O thread's wakeup and its wait, per platform.
//!
//! The connection's I/O thread (`stream::conn`) parks until the socket has bytes, the
//! host pokes it, or a timeout passes. Two things make that up: a
//! [`Wakeup`] any thread can [`signal`](Wakeup::signal) and the blocked thread
//! [`drain`](Wakeup::drain)s once awake, and a [`wait`] over the socket and the
//! wakeup together. Both are one blocking primitive per platform, chosen so
//! the wait is a single system call with no thread of its own:
//!
//! - **Linux and Android**: an `eventfd(2)` and `poll(2)`. The counter never
//!   overflows in practice and a full one means a wakeup is already pending.
//! - **Every other Unix** (macOS, iOS, the BSDs): a non-blocking pipe and
//!   `poll(2)`. There is no `eventfd` there; one byte per signal goes into
//!   the pipe, and once its buffer is full the write fails with `EAGAIN`,
//!   which is the same "a wakeup is already pending" the counter gives. The
//!   drain reads the pipe dry.
//! - **Windows**: a connected loopback TCP pair -- the sending end is written
//!   one byte per signal, the receiving end is polled beside the socket with
//!   `WSAPoll` and read dry on wake. Windows has no `eventfd`, its events are
//!   not sockets, and `WSAPoll` waits on sockets only, so the wakeup has to be
//!   one. This is what every cross-platform reactor does there (mio, libuv).
//!
//! Only the shape is shared: a `Handle` is the socket's raw descriptor on
//! either side, `wait` returns `(socket readable or hung up, wakeup fired)`,
//! and a signal before the wait is never lost -- the descriptor stays readable
//! until drained.

use std::time::Duration;

#[cfg(unix)]
pub use unix::{Wakeup, handle, wait, wait_rw};
#[cfg(windows)]
pub use windows::{Wakeup, handle, wait, wait_rw};

/// A `poll` timeout in milliseconds: `None` blocks, and a huge one is clamped
/// rather than wrapped.
fn timeout_ms(timeout: Option<Duration>) -> i32 {
    match timeout {
        Some(d) => d.as_millis().min(i32::MAX as u128) as i32,
        None => -1,
    }
}

#[cfg(unix)]
mod unix {
    use std::io;
    use std::net::TcpStream;
    use std::os::fd::{AsRawFd, FromRawFd, OwnedFd, RawFd};
    use std::time::Duration;

    use crate::stream::error::Error;

    /// The raw descriptor `wait` takes.
    pub type Handle = RawFd;

    /// The socket's descriptor, for [`wait`].
    pub fn handle(tcp: &TcpStream) -> Handle {
        tcp.as_raw_fd()
    }

    /// A wakeup the transport thread waits on beside its socket: an eventfd
    /// where there is one, a pipe everywhere else. The read end is what
    /// `wait` polls; on an eventfd the two ends are the same descriptor.
    #[derive(Debug)]
    pub struct Wakeup {
        read: OwnedFd,
        write: Option<OwnedFd>,
    }

    impl Wakeup {
        /// An eventfd on Linux and Android, a pipe everywhere else: `eventfd`
        /// is the pipe where there is no eventfd, chosen when compiling.
        pub fn new() -> Result<Self, Error> {
            Self::eventfd()
        }

        #[cfg(any(target_os = "linux", target_os = "android"))]
        fn eventfd() -> Result<Self, Error> {
            // SAFETY: plain syscall; the descriptor is owned immediately.
            let fd = unsafe { libc::eventfd(0, libc::EFD_CLOEXEC | libc::EFD_NONBLOCK) };
            if fd < 0 {
                return Err(Error::io(format!("eventfd: {}", io::Error::last_os_error())));
            }
            // SAFETY: `fd` is a fresh, valid descriptor we own.
            Ok(Self { read: unsafe { OwnedFd::from_raw_fd(fd) }, write: None })
        }

        /// No eventfd here: the pipe.
        #[cfg(not(any(target_os = "linux", target_os = "android")))]
        fn eventfd() -> Result<Self, Error> {
            Self::pipe()
        }

        /// The portable form. Also what the tests below exercise on Linux, so
        /// the path a Mac and a phone take is run here and not only there --
        /// which is all a Linux or Android build has it for.
        #[cfg(any(test, not(any(target_os = "linux", target_os = "android"))))]
        pub fn pipe() -> Result<Self, Error> {
            let mut fds: [libc::c_int; 2] = [-1, -1];
            // SAFETY: `fds` is a valid two-element array for pipe(2).
            if unsafe { libc::pipe(fds.as_mut_ptr()) } < 0 {
                return Err(Error::io(format!("pipe: {}", io::Error::last_os_error())));
            }
            // SAFETY: both are fresh, valid descriptors we own.
            let (read, write) = unsafe { (OwnedFd::from_raw_fd(fds[0]), OwnedFd::from_raw_fd(fds[1])) };
            for fd in [&read, &write] {
                // SAFETY: fcntl on descriptors we own; the flags are plain ints.
                unsafe {
                    let fl = libc::fcntl(fd.as_raw_fd(), libc::F_GETFL);
                    if fl < 0 || libc::fcntl(fd.as_raw_fd(), libc::F_SETFL, fl | libc::O_NONBLOCK) < 0 {
                        return Err(Error::io(format!("pipe O_NONBLOCK: {}", io::Error::last_os_error())));
                    }
                    let fd_ = libc::fcntl(fd.as_raw_fd(), libc::F_GETFD);
                    if fd_ < 0 || libc::fcntl(fd.as_raw_fd(), libc::F_SETFD, fd_ | libc::FD_CLOEXEC) < 0 {
                        return Err(Error::io(format!("pipe FD_CLOEXEC: {}", io::Error::last_os_error())));
                    }
                }
            }
            Ok(Self { read, write: Some(write) })
        }

        /// Wake the thread waiting on this wakeup, or the next wait if none is

        /// waiting yet; a wakeup already pending absorbs this one.

        pub fn signal(&self) {
            match &self.write {
                None => {
                    let one: u64 = 1;
                    // SAFETY: writing 8 bytes from a valid u64 to our own eventfd. A
                    // full counter (EAGAIN) means a wakeup is already pending.
                    let _ = unsafe {
                        libc::write(
                            self.read.as_raw_fd(),
                            (&one as *const u64).cast(),
                            core::mem::size_of::<u64>(),
                        )
                    };
                }
                Some(w) => {
                    let one: u8 = 1;
                    // SAFETY: one byte from a valid u8 into our own pipe. A full
                    // pipe (EAGAIN) means a wakeup is already pending.
                    let _ = unsafe { libc::write(w.as_raw_fd(), (&one as *const u8).cast(), 1) };
                }
            }
        }

        /// Clear the pending wakeups, once the woken thread has looked at its

        /// queues.

        pub fn drain(&self) {
            match &self.write {
                None => {
                    let mut v: u64 = 0;
                    // SAFETY: reading 8 bytes into a valid u64 from our own eventfd.
                    let _ = unsafe {
                        libc::read(
                            self.read.as_raw_fd(),
                            (&mut v as *mut u64).cast(),
                            core::mem::size_of::<u64>(),
                        )
                    };
                }
                Some(_) => {
                    let mut buf = [0u8; 256];
                    loop {
                        // SAFETY: reading into a valid buffer from our own
                        // non-blocking pipe; EAGAIN ends the loop.
                        let n = unsafe { libc::read(self.read.as_raw_fd(), buf.as_mut_ptr().cast(), buf.len()) };
                        if n < buf.len() as isize {
                            break;
                        }
                    }
                }
            }
        }

        /// The descriptor `wait` polls.
        pub fn handle(&self) -> Handle {
            self.read.as_raw_fd()
        }
    }

    /// Block until the socket is readable (or hung up), the wakeup fires, or
    /// `timeout` passes. Returns `(socket, wakeup)`. A poll a signal
    /// interrupts is made again with what is left of `timeout`: with the
    /// whole of it, a thread signalled more often than that never timed out.
    pub fn wait(sock: Handle, wake: Handle, timeout: Option<Duration>) -> io::Result<(bool, bool)> {
        wait_rw(sock, wake, timeout, true, false).map(|(r, _, w)| (r, w))
    }

    /// [`wait`] with the socket's interest chosen: readable when `read`,
    /// writable when `write` (a WebSocket's frames the socket would not
    /// take yet, `net::ws`). Returns `(readable or hung up, writable or
    /// hung up, wakeup)`; a hang-up or an error counts as both, so the
    /// caller's read or write meets it.
    pub fn wait_rw(sock: Handle, wake: Handle, timeout: Option<Duration>, read: bool, write: bool) -> io::Result<(bool, bool, bool)> {
        let deadline = timeout.map(|t| std::time::Instant::now() + t);
        let mut events = 0;
        if read {
            events |= libc::POLLIN;
        }
        if write {
            events |= libc::POLLOUT;
        }
        let mut fds = [
            libc::pollfd {
                fd: sock,
                events,
                revents: 0,
            },
            libc::pollfd {
                fd: wake,
                events: libc::POLLIN,
                revents: 0,
            },
        ];
        loop {
            let left = deadline.map(|d| d.saturating_duration_since(std::time::Instant::now()));
            let ms: libc::c_int = super::timeout_ms(left);
            // SAFETY: `fds` is a valid array of two pollfd for the call's duration.
            let n = unsafe { libc::poll(fds.as_mut_ptr(), 2, ms) };
            if n < 0 {
                let e = io::Error::last_os_error();
                if e.kind() == io::ErrorKind::Interrupted {
                    continue;
                }
                return Err(e);
            }
            break;
        }
        let bad = libc::POLLHUP | libc::POLLERR;
        Ok((
            fds[0].revents & (libc::POLLIN | bad) != 0,
            fds[0].revents & (libc::POLLOUT | bad) != 0,
            fds[1].revents & libc::POLLIN != 0,
        ))
    }
}

#[cfg(windows)]
mod windows {
    use std::io::{self, Read, Write};
    use std::net::{Ipv4Addr, TcpListener, TcpStream};
    use std::os::windows::io::{AsRawSocket, RawSocket};
    use std::time::Duration;

    use windows_sys::Win32::Networking::WinSock::{
        POLLERR, POLLHUP, POLLIN, POLLOUT, SOCKET_ERROR, WSAGetLastError, WSAPOLLFD, WSAPoll,
    };

    use crate::stream::error::Error;

    /// The raw socket `wait` takes.
    pub type Handle = RawSocket;

    /// The socket's handle, for [`wait`].
    pub fn handle(tcp: &TcpStream) -> Handle {
        tcp.as_raw_socket()
    }

    /// A wakeup the transport thread waits on beside its socket: a loopback
    /// TCP pair. `tx` is written from any thread, `rx` is what the transport
    /// thread polls and drains.
    #[derive(Debug)]
    pub struct Wakeup {
        tx: TcpStream,
        rx: TcpStream,
    }

    impl Wakeup {
        pub fn new() -> Result<Self, Error> {
            Self::pair().map_err(|e| Error::io(format!("loopback wakeup: {e}")))
        }

        fn pair() -> io::Result<Self> {
            // Bind, connect to ourselves, accept, and let the listener go: the
            // port is open for the few microseconds between bind and accept.
            // Anything else on the machine could connect in that window, so
            // the accepted peer is checked against the end we connected from
            // and a stranger is refused rather than made our wakeup.
            let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
            let tx = TcpStream::connect(listener.local_addr()?)?;
            let (rx, peer) = listener.accept()?;
            drop(listener);
            if peer != tx.local_addr()? {
                return Err(io::Error::new(
                    io::ErrorKind::ConnectionRefused,
                    "a foreign connection reached the wakeup listener",
                ));
            }
            // Non-blocking on both ends: a signal must never park the host's
            // thread on a full buffer, and a drain must stop at the last byte.
            // No Nagle on the writer, or a lone byte can sit for 200ms.
            tx.set_nonblocking(true)?;
            rx.set_nonblocking(true)?;
            tx.set_nodelay(true)?;
            Ok(Self { tx, rx })
        }

        /// Wake the thread waiting on this wakeup, or the next wait if none is

        /// waiting yet; a wakeup already pending absorbs this one.

        pub fn signal(&self) {
            // One byte; `WouldBlock` means the buffer is full of earlier
            // signals none of which has been drained yet, so a wakeup is
            // already pending. Any other failure is the pair being torn down.
            let _ = (&self.tx).write(&[1]);
        }

        /// Clear the pending wakeups, once the woken thread has looked at its

        /// queues.

        pub fn drain(&self) {
            let mut buf = [0u8; 64];
            // Read until the non-blocking socket says there is nothing left. A
            // closed pair (0) or an error ends it as well.
            while matches!((&self.rx).read(&mut buf), Ok(n) if n > 0) {}
        }

        /// The socket `wait` polls.
        pub fn handle(&self) -> Handle {
            self.rx.as_raw_socket()
        }
    }

    /// Block until the socket is readable (or hung up), the wakeup fires, or
    /// `timeout` passes. Returns `(socket, wakeup)`.
    ///
    /// `WSAPoll` is `poll(2)` for sockets: the same array, the same flags
    /// (`POLLIN` there is `POLLRDNORM | POLLRDBAND`), and only the readiness
    /// flags may be asked for -- `POLLERR` and `POLLHUP` come back unasked.
    pub fn wait(sock: Handle, wake: Handle, timeout: Option<Duration>) -> io::Result<(bool, bool)> {
        wait_rw(sock, wake, timeout, true, false).map(|(r, _, w)| (r, w))
    }

    /// [`wait`] with the socket's interest chosen, as the Unix one.
    pub fn wait_rw(sock: Handle, wake: Handle, timeout: Option<Duration>, read: bool, write: bool) -> io::Result<(bool, bool, bool)> {
        let mut events = 0;
        if read {
            events |= POLLIN;
        }
        if write {
            events |= POLLOUT;
        }
        // `RawSocket` is `u64`; a `SOCKET` is `usize`. Both are the handle the
        // kernel gave, so this is a re-spelling, not a conversion.
        let mut fds = [
            WSAPOLLFD {
                fd: sock as usize,
                events,
                revents: 0,
            },
            WSAPOLLFD {
                fd: wake as usize,
                events: POLLIN,
                revents: 0,
            },
        ];
        let ms = super::timeout_ms(timeout);
        // SAFETY: `fds` is a valid array of two WSAPOLLFD for the call's
        // duration, and `2` is its length. WSAGetLastError reads a thread-local
        // and is always safe to call.
        let n = unsafe { WSAPoll(fds.as_mut_ptr(), 2, ms) };
        if n == SOCKET_ERROR {
            return Err(io::Error::from_raw_os_error(unsafe { WSAGetLastError() }));
        }
        let bad = POLLHUP | POLLERR;
        Ok((
            fds[0].revents & (POLLIN | bad) != 0,
            fds[0].revents & (POLLOUT | bad) != 0,
            fds[1].revents & POLLIN != 0,
        ))
    }
}

#[cfg(test)]
mod tests {
    use std::net::{Ipv4Addr, TcpListener, TcpStream};
    use std::sync::Arc;
    use std::thread;
    use std::time::{Duration, Instant};

    use super::{Wakeup, handle, wait};

    // The pipe form, which macOS and iOS take, exercised where the tests run.
    #[cfg(unix)]
    mod pipe {
        use std::sync::Arc;
        use std::thread;
        use std::time::{Duration, Instant};

        use super::super::{Wakeup, handle, wait};
        use super::socket_pair;

        #[test]
        fn a_signal_before_the_wait_is_not_lost() {
            let (sock, _peer) = socket_pair();
            let w = Wakeup::pipe().unwrap();
            w.signal();
            let (readable, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_secs(5))).unwrap();
            assert!(!readable && woke);
            w.drain();
            let t0 = Instant::now();
            let (readable, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_millis(50))).unwrap();
            assert!(!readable && !woke);
            assert!(t0.elapsed() >= Duration::from_millis(40));
        }

        #[test]
        fn many_signals_fill_the_pipe_and_one_drain_empties_it() {
            let (sock, _peer) = socket_pair();
            let w = Wakeup::pipe().unwrap();
            // More than a pipe buffer holds: the surplus writes fail with
            // EAGAIN and are rightly dropped, a wakeup being already pending.
            for _ in 0..100_000 {
                w.signal();
            }
            let (_, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_secs(5))).unwrap();
            assert!(woke);
            w.drain();
            let (_, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_millis(20))).unwrap();
            assert!(!woke, "the drain read the pipe dry");
        }

        #[test]
        fn a_signal_from_another_thread_ends_the_wait() {
            let (sock, _peer) = socket_pair();
            let w = Arc::new(Wakeup::pipe().unwrap());
            let w2 = w.clone();
            let t = thread::spawn(move || {
                thread::sleep(Duration::from_millis(50));
                w2.signal();
            });
            let t0 = Instant::now();
            let (readable, woke) = wait(handle(&sock), w.handle(), None).unwrap();
            t.join().unwrap();
            assert!(!readable && woke);
            assert!(t0.elapsed() < Duration::from_secs(5));
        }
    }

    /// A connected loopback pair to stand in for the transport's socket.
    pub(super) fn socket_pair() -> (TcpStream, TcpStream) {
        let l = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).unwrap();
        let a = TcpStream::connect(l.local_addr().unwrap()).unwrap();
        let (b, _) = l.accept().unwrap();
        (a, b)
    }

    #[test]
    fn a_signal_before_the_wait_is_not_lost() {
        let (sock, _peer) = socket_pair();
        let w = Wakeup::new().unwrap();
        w.signal();
        let (readable, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_secs(5))).unwrap();
        assert!(!readable);
        assert!(woke);
        w.drain();
        // Drained: the next wait times out.
        let t0 = Instant::now();
        let (readable, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_millis(50))).unwrap();
        assert!(!readable && !woke);
        assert!(t0.elapsed() >= Duration::from_millis(40));
    }

    #[test]
    fn a_signal_from_another_thread_ends_the_wait() {
        let (sock, _peer) = socket_pair();
        let w = Arc::new(Wakeup::new().unwrap());
        let w2 = w.clone();
        let t = thread::spawn(move || {
            thread::sleep(Duration::from_millis(50));
            w2.signal();
        });
        let t0 = Instant::now();
        let (readable, woke) = wait(handle(&sock), w.handle(), None).unwrap();
        t.join().unwrap();
        assert!(!readable);
        assert!(woke);
        assert!(t0.elapsed() < Duration::from_secs(5));
    }

    #[test]
    fn many_signals_collapse_into_one_wake_and_drain() {
        let (sock, _peer) = socket_pair();
        let w = Wakeup::new().unwrap();
        for _ in 0..10_000 {
            w.signal();
        }
        let (_, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_secs(5))).unwrap();
        assert!(woke);
        w.drain();
        let (_, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_millis(20))).unwrap();
        assert!(!woke);
    }

    /// A signal delivered to the waiting thread (a profiler's, a debugger's,
    /// a host's SIGCHLD) interrupts `poll` with EINTR; that is neither a wake
    /// nor an error, and the wait carries on until the real wakeup.
    #[cfg(unix)]
    #[test]
    fn an_interrupted_wait_keeps_waiting_for_the_wakeup() {
        use std::os::unix::thread::JoinHandleExt;

        extern "C" fn nothing(_: libc::c_int) {}
        // SAFETY: installing a handler that does nothing, without SA_RESTART
        // so the poll really returns EINTR; no other test sends SIGUSR2.
        unsafe {
            let mut sa: libc::sigaction = core::mem::zeroed();
            sa.sa_sigaction = nothing as extern "C" fn(libc::c_int) as usize;
            libc::sigemptyset(&mut sa.sa_mask);
            sa.sa_flags = 0;
            assert_eq!(libc::sigaction(libc::SIGUSR2, &sa, core::ptr::null_mut()), 0);
        }
        let (sock, _peer) = socket_pair();
        let w = Arc::new(Wakeup::new().unwrap());
        let w2 = w.clone();
        let raw = handle(&sock);
        let waiter = thread::spawn(move || wait(raw, w2.handle(), None));
        let tid = waiter.as_pthread_t();
        for _ in 0..5 {
            thread::sleep(Duration::from_millis(20));
            // SAFETY: the waiter cannot exit before `w.signal()` below.
            unsafe { libc::pthread_kill(tid, libc::SIGUSR2) };
        }
        assert!(!waiter.is_finished(), "an interrupted poll ended the wait");
        w.signal();
        let (readable, woke) = waiter.join().unwrap().unwrap();
        assert!(!readable && woke);
        drop(sock);
    }

    /// And a wait with a timeout still ends at it under signals that come
    /// more often: each interrupted poll was made again with the whole
    /// timeout, so a thread signalled every 20 ms never stopped waiting.
    #[cfg(unix)]
    #[test]
    fn an_interrupted_wait_still_ends_at_its_timeout() {
        use std::os::unix::thread::JoinHandleExt;

        extern "C" fn nothing(_: libc::c_int) {}
        // SAFETY: as in the test above, the same handler.
        unsafe {
            let mut sa: libc::sigaction = core::mem::zeroed();
            sa.sa_sigaction = nothing as extern "C" fn(libc::c_int) as usize;
            libc::sigemptyset(&mut sa.sa_mask);
            sa.sa_flags = 0;
            assert_eq!(libc::sigaction(libc::SIGUSR2, &sa, core::ptr::null_mut()), 0);
        }
        let (sock, _peer) = socket_pair();
        let w = Arc::new(Wakeup::new().unwrap());
        let w2 = w.clone();
        let raw = handle(&sock);
        let waiter = thread::spawn(move || wait(raw, w2.handle(), Some(Duration::from_millis(300))));
        let tid = waiter.as_pthread_t();
        let t0 = std::time::Instant::now();
        while !waiter.is_finished() && t0.elapsed() < Duration::from_secs(5) {
            thread::sleep(Duration::from_millis(20));
            if !waiter.is_finished() {
                // SAFETY: a thread that has not finished is still there to
                // take the signal, which the handler above absorbs.
                unsafe { libc::pthread_kill(tid, libc::SIGUSR2) };
            }
        }
        assert!(waiter.is_finished(), "a wait under signals outlived its timeout by seconds");
        let (readable, woke) = waiter.join().unwrap().unwrap();
        assert!(!readable && !woke);
    }

    #[test]
    fn socket_bytes_and_a_hangup_are_readable() {
        use std::io::Write;
        let (sock, mut peer) = socket_pair();
        let w = Wakeup::new().unwrap();
        peer.write_all(b"x").unwrap();
        let (readable, woke) = wait(handle(&sock), w.handle(), Some(Duration::from_secs(5))).unwrap();
        assert!(readable && !woke);
        drop(peer);
        let (readable, _) = wait(handle(&sock), w.handle(), Some(Duration::from_secs(5))).unwrap();
        assert!(readable);
    }

    /// At a descriptor limit of one -- below what the process already has
    /// open -- neither form of the wakeup can be made, and a wait on two
    /// descriptors is refused (poll(2)'s EINVAL): each says so rather than
    /// handing back a descriptor that is not there or a wait that never
    /// waited. Run in a child (the limit is process-wide); ignored when run
    /// directly.
    #[cfg(unix)]
    #[test]
    #[ignore = "run by at_a_descriptor_limit_of_one_every_call_reports_its_error"]
    fn child_at_a_descriptor_limit_of_one() {
        let (sock, _peer) = socket_pair();
        let w = Wakeup::new().unwrap();
        let mut old = libc::rlimit { rlim_cur: 0, rlim_max: 0 };
        // SAFETY: plain syscalls on structs we own.
        unsafe {
            assert_eq!(libc::getrlimit(libc::RLIMIT_NOFILE, &mut old), 0);
            let lim = libc::rlimit { rlim_cur: 1, rlim_max: old.rlim_max };
            assert_eq!(libc::setrlimit(libc::RLIMIT_NOFILE, &lim), 0);
        }
        let pipe = Wakeup::pipe().err().map(|e| e.to_string());
        let new = Wakeup::new().err().map(|e| e.to_string());
        let waited = wait(handle(&sock), w.handle(), Some(Duration::from_millis(10)));
        // The limit back before asserting, so a failure can still be reported
        // and the process can write what it has to on the way out.
        // SAFETY: as above.
        unsafe { assert_eq!(libc::setrlimit(libc::RLIMIT_NOFILE, &old), 0) };
        let pipe = pipe.expect("pipe(2) past the limit");
        assert!(pipe.starts_with("io: pipe: ") && pipe.contains("Too many open files"), "{pipe}");
        let new = new.expect("the wakeup past the limit");
        assert!(new.contains("Too many open files"), "{new}");
        let err = waited.expect_err("poll(2) on more descriptors than the limit");
        assert_eq!(err.raw_os_error(), Some(libc::EINVAL), "{err}");
    }

    #[cfg(unix)]
    #[test]
    fn at_a_descriptor_limit_of_one_every_call_reports_its_error() {
        // The test's path in this harness: the crate's name is not in it.
        let name = format!("{}::child_at_a_descriptor_limit_of_one", module_path!().split_once("::").unwrap().1);
        let out = std::process::Command::new(std::env::current_exe().unwrap())
            .args(["--exact", &name, "--ignored", "--test-threads=1"])
            .output()
            .unwrap();
        let said = String::from_utf8_lossy(&out.stdout);
        assert!(out.status.success(), "the child's assertion failed: {said}");
        // A name that matches nothing runs nothing, and passes.
        assert!(said.contains("1 passed"), "the child ran no test: {said}");
    }
}
