//! When to make, send and start using our own media key: the rules of
//! matrix-js-sdk's `RTCEncryptionManager` (src/matrixrtc/
//! RTCEncryptionManager.ts, `rolloutOutboundKey`), as pure functions of the
//! time and the call's membership. The caller executes the [`Action`]s: it
//! makes 32 random bytes for a new key and sets them in the cryptor
//! ([`crate::e2ee::Cryptor::set_key`]), sends a key over Olm to the member
//! devices named, and switches the cryptor to an index
//! ([`crate::e2ee::Cryptor::use_key`]).
//!
//! - The first key is index 0, used at once and sent to every member.
//! - A member who joined gets the current key when it is younger than the
//!   grace period (10 s); otherwise a new key is made and sent to everyone.
//! - A member who left makes a new key at once, sent to everyone who
//!   remains.
//! - A new key is used only after the use delay (5 s by default; Element
//!   Call sets 1 s), so its recipients have it; membership changes meanwhile
//!   wait for that, as the js-sdk's rollouts queue -- except a leave of one
//!   who was sent the waiting key: that key is never used, and a new one is
//!   made and sent at once to who remains, so a leaver keeps access for one
//!   use delay, not two.
//! - Indices count up modulo 256.
//! - With a participant limit, from that many members on (ourselves
//!   included) nothing rotates: joiners get the current key.
//!
//! One difference from the js-sdk: when the last other member leaves, the
//! js-sdk makes a key it never uses (nobody is there to send it to); here
//! the rotation waits for the next joiner, who then gets a fresh key in any
//! case, so no former member's key ever reaches a later one.
//!
//! Members are opaque strings, one per device membership: the caller names
//! a device so that a rejoin is a new name (the js-sdk compares user, device
//! and the membership's `created_ts`).

use std::collections::VecDeque;

use crate::record::{Value, record};

/// The policy's parameters.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Params {
    /// How long a key is young enough to give a joiner, ms (10 000).
    pub grace_ms: i64,
    /// How long after sending a new key we start using it, ms (5 000).
    pub use_delay_ms: i64,
    /// From this many members on (ourselves included) no key rotates; 0: no
    /// limit.
    pub participant_limit: usize,
}

impl Default for Params {
    fn default() -> Self {
        Params { grace_ms: 10_000, use_delay_ms: 5_000, participant_limit: 0 }
    }
}

/// What the caller does next.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    /// Make a new key (32 random bytes) and set it as ours at `index`.
    NewKey {
        /// Its index.
        index: u8,
    },
    /// Send our key at `index` to these members.
    Send {
        /// The key's index.
        index: u8,
        /// The members, as the caller named them.
        to: Vec<String>,
    },
    /// Encrypt with our key at `index` from now on.
    Use {
        /// The key's index.
        index: u8,
    },
}

impl Action {
    /// The action as a record ([`crate::record`]): `{type new_key index N}`,
    /// `{type send index N to {M ...}}` or `{type use index N}`.
    pub fn to_record(&self) -> Value {
        match self {
            Action::NewKey { index } => record("new_key", vec![("index", Value::Int(i64::from(*index)))]),
            Action::Send { index, to } => record(
                "send",
                vec![
                    ("index", Value::Int(i64::from(*index))),
                    ("to", Value::List(to.iter().map(|m| Value::str(m.clone())).collect())),
                ],
            ),
            Action::Use { index } => record("use", vec![("index", Value::Int(i64::from(*index)))]),
        }
    }
}

/// Our key's state.
#[derive(Debug, Clone)]
pub struct Policy {
    params: Params,
    /// The current key: index and when it was made.
    current: Option<(u8, i64)>,
    shared_with: Vec<String>,
    /// A new key waiting for its use delay: index and when to use it.
    pending_use: Option<(u8, i64)>,
    /// A membership that came while a key waited.
    queued: Option<Vec<String>>,
    /// The last member left: rotate for the next joiner whatever the age.
    must_rotate: bool,
    actions: VecDeque<Action>,
}

impl Policy {
    /// A policy that has made no key.
    pub fn new(params: Params) -> Self {
        Policy {
            params,
            current: None,
            shared_with: Vec::new(),
            pending_use: None,
            queued: None,
            must_rotate: false,
            actions: VecDeque::new(),
        }
    }

    /// The call's members other than ourselves changed (or were first read)
    /// at `now_ms`: every live member device, the whole list each time.
    pub fn membership(&mut self, now_ms: i64, members: &[&str]) {
        let mut list: Vec<String> = Vec::new();
        for m in members {
            if !m.is_empty() && !list.iter().any(|x| x == m) {
                list.push((*m).to_string());
            }
        }
        if self.pending_use.is_some() {
            let suppressed =
                self.params.participant_limit > 0 && list.len().saturating_add(1) >= self.params.participant_limit;
            if suppressed || self.shared_with.iter().all(|m| list.contains(m)) {
                self.queued = Some(list);
                return;
            }
            // Someone who has the waiting key left: it is stale before it
            // was ever used. The next index takes its place now.
            self.pending_use = None;
            self.queued = None;
        }
        self.rollout(now_ms, list);
    }

    /// The clock: the pending key is used once its delay is up, and a
    /// membership that waited for it is taken then.
    pub fn tick(&mut self, now_ms: i64) {
        if let Some((index, at)) = self.pending_use
            && now_ms >= at
        {
            self.pending_use = None;
            self.actions.push_back(Action::Use { index });
            if let Some(list) = self.queued.take() {
                self.rollout(now_ms, list);
            }
        }
    }

    /// The next action, oldest first.
    pub fn next_action(&mut self) -> Option<Action> {
        self.actions.pop_front()
    }

    /// The index our frames go out under (or will, once used); `None`
    /// before the first membership.
    pub fn current_index(&self) -> Option<u8> {
        self.current.map(|(i, _)| i)
    }

    fn rotate(&mut self, now_ms: i64) -> u8 {
        let index = self.current.map_or(0, |(i, _)| i.wrapping_add(1));
        self.current = Some((index, now_ms));
        self.shared_with.clear();
        self.must_rotate = false;
        self.actions.push_back(Action::NewKey { index });
        index
    }

    fn rollout(&mut self, now_ms: i64, members: Vec<String>) {
        if self.current.is_none() {
            self.current = Some((0, now_ms));
            self.actions.push_back(Action::NewKey { index: 0 });
            self.actions.push_back(Action::Use { index: 0 });
        }
        let left = self.shared_with.iter().any(|m| !members.contains(m));
        let joined: Vec<String> = members.iter().filter(|m| !self.shared_with.contains(m)).cloned().collect();
        let suppressed =
            self.params.participant_limit > 0 && members.len().saturating_add(1) >= self.params.participant_limit;
        let (index, created) = self.current.unwrap_or((0, now_ms));
        let (to, changed) = if suppressed {
            (joined, false)
        } else if left && members.is_empty() {
            self.shared_with.clear();
            self.must_rotate = true;
            (Vec::new(), false)
        } else if left || (!joined.is_empty() && (self.must_rotate || now_ms - created >= self.params.grace_ms)) {
            (members, true)
        } else {
            (joined, false)
        };
        if to.is_empty() {
            return;
        }
        let index = if changed { self.rotate(now_ms) } else { index };
        self.actions.push_back(Action::Send { index, to: to.clone() });
        self.shared_with.extend(to);
        if changed {
            self.pending_use = Some((index, now_ms.saturating_add(self.params.use_delay_ms)));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn drain(p: &mut Policy) -> Vec<Action> {
        std::iter::from_fn(|| p.next_action()).collect()
    }

    fn send(index: u8, to: &[&str]) -> Action {
        Action::Send { index, to: to.iter().map(|s| s.to_string()).collect() }
    }

    #[test]
    fn first_key_is_used_at_once_and_sent_to_all() {
        let mut p = Policy::new(Params::default());
        assert_eq!(p.current_index(), None);
        p.membership(1000, &["bob|B|1", "carol|C|1", "bob|B|1", ""]);
        assert_eq!(
            drain(&mut p),
            [Action::NewKey { index: 0 }, Action::Use { index: 0 }, send(0, &["bob|B|1", "carol|C|1"])]
        );
        assert_eq!(p.current_index(), Some(0));
        // Nothing changed: nothing to do.
        p.membership(2000, &["carol|C|1", "bob|B|1"]);
        assert_eq!(drain(&mut p), []);
    }

    #[test]
    fn alone_first_then_a_joiner() {
        let mut p = Policy::new(Params::default());
        p.membership(0, &[]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 0 }, Action::Use { index: 0 }]);
        p.membership(3000, &["bob"]);
        assert_eq!(drain(&mut p), [send(0, &["bob"])]);
    }

    #[test]
    fn joiner_within_grace_gets_the_current_key() {
        let mut p = Policy::new(Params::default());
        p.membership(0, &["bob"]);
        drain(&mut p);
        p.membership(9_999, &["bob", "carol"]);
        assert_eq!(drain(&mut p), [send(0, &["carol"])]);
    }

    #[test]
    fn joiner_after_grace_rotates_after_the_use_delay() {
        let mut p = Policy::new(Params::default());
        p.membership(0, &["bob"]);
        drain(&mut p);
        p.membership(10_000, &["bob", "carol"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 1 }, send(1, &["bob", "carol"])]);
        p.tick(14_999);
        assert_eq!(drain(&mut p), []);
        p.tick(15_000);
        assert_eq!(drain(&mut p), [Action::Use { index: 1 }]);
        p.tick(20_000);
        assert_eq!(drain(&mut p), []);
    }

    #[test]
    fn leaver_rotates_at_once_and_changes_wait_for_the_delay() {
        let mut p = Policy::new(Params { use_delay_ms: 1000, ..Params::default() });
        p.membership(0, &["bob", "carol"]);
        drain(&mut p);
        p.membership(500, &["carol"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 1 }, send(1, &["carol"])]);
        // Dave joins while key 1 waits: taken once it is used.
        p.membership(800, &["carol", "dave"]);
        assert_eq!(drain(&mut p), []);
        p.tick(1500);
        // Key 1 is 1 s old, within grace: dave gets it.
        assert_eq!(drain(&mut p), [Action::Use { index: 1 }, send(1, &["dave"])]);
        // A rejoin under a new name is a leave and a join.
        p.membership(2000, &["carol", "dave|2"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 2 }, send(2, &["carol", "dave|2"])]);
    }

    #[test]
    fn a_leave_during_the_use_delay_skips_the_waiting_key() {
        let mut p = Policy::new(Params::default());
        p.membership(0, &["bob", "carol"]);
        drain(&mut p);
        p.membership(10_000, &["bob", "carol", "dave"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 1 }, send(1, &["bob", "carol", "dave"])]);
        // Dave leaves while key 1 waits: key 1, which he has, is never
        // used; key 2 goes to the others at once and is used one delay on.
        p.membership(11_000, &["bob", "carol"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 2 }, send(2, &["bob", "carol"])]);
        p.tick(15_000);
        assert_eq!(drain(&mut p), []);
        p.tick(16_000);
        assert_eq!(drain(&mut p), [Action::Use { index: 2 }]);
        // The last one with the waiting key leaving: nobody to send to, the
        // waiting key dropped, the next joiner gets a fresh key.
        p.membership(22_000, &["bob", "carol", "erin"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 3 }, send(3, &["bob", "carol", "erin"])]);
        p.membership(22_500, &[]);
        assert_eq!(drain(&mut p), []);
        p.tick(30_000);
        assert_eq!(drain(&mut p), []);
        p.membership(31_000, &["frank"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 4 }, send(4, &["frank"])]);
    }

    #[test]
    fn indices_wrap() {
        let mut p = Policy::new(Params { use_delay_ms: 0, ..Params::default() });
        let mut t = 0;
        p.membership(t, &["a", "b"]);
        for i in 1..=300u32 {
            t += 1;
            let who = if i % 2 == 0 { ["a", "b"] } else { ["a", "c"] };
            p.membership(t, &who);
            p.tick(t);
        }
        // 300 rotations after index 0.
        assert_eq!(p.current_index(), Some((300 % 256) as u8));
    }

    #[test]
    fn last_leaver_rotates_for_the_next_joiner() {
        let mut p = Policy::new(Params::default());
        p.membership(0, &["bob"]);
        drain(&mut p);
        p.membership(1000, &[]);
        assert_eq!(drain(&mut p), []);
        // Within the grace period, the joiner still gets a fresh key.
        p.membership(2000, &["carol"]);
        assert_eq!(drain(&mut p), [Action::NewKey { index: 1 }, send(1, &["carol"])]);
        p.tick(7000);
        assert_eq!(drain(&mut p), [Action::Use { index: 1 }]);
    }

    #[test]
    fn participant_limit_suppresses_rotation() {
        let mut p = Policy::new(Params { participant_limit: 3, ..Params::default() });
        p.membership(0, &["a"]);
        drain(&mut p);
        // Three with us: suppressed; the joiner gets the current key even late.
        p.membership(60_000, &["a", "b"]);
        assert_eq!(drain(&mut p), [send(0, &["b"])]);
        // A leave while suppressed rotates nothing and sends nothing.
        p.membership(61_000, &["b", "c"]);
        assert_eq!(drain(&mut p), [send(0, &["c"])]);
    }

    #[test]
    fn records() {
        assert_eq!(
            Action::Send { index: 3, to: vec!["x".into()] }.to_record(),
            record("send", vec![("index", Value::Int(3)), ("to", Value::List(vec![Value::str("x")]))])
        );
        assert_eq!(Action::NewKey { index: 1 }.to_record().get("type").and_then(Value::as_str), Some("new_key"));
        assert_eq!(Action::Use { index: 1 }.to_record().get("type").and_then(Value::as_str), Some("use"));
    }
}
