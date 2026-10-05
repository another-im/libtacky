//! Namespace-keyed plugin dispatch.
//!
//! Plugins claim XML namespaces and run in fixed stages. The stages exist to
//! make §4.13 structural: carbon/MAM unwrapping *must* happen before OMEMO
//! decryption, and with priorities alone that is a convention nobody notices
//! breaking — the decryptor just silently receives a wrapper it cannot handle.

use minidom::Element;

/// When a plugin runs. Ordering between stages is fixed and not configurable.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub enum Stage {
    /// Strip wrappers: carbons, MAM results, `<forwarded/>`.
    Unwrap,
    /// Decrypt the unwrapped stanza: OMEMO, OpenPGP.
    Decrypt,
    /// Everything else.
    Handle,
}

/// The three stages in run order.
pub const STAGES: [Stage; 3] = [Stage::Unwrap, Stage::Decrypt, Stage::Handle];

/// What a plugin claims.
#[derive(Debug, Clone)]
pub struct Registration {
    /// For diagnostics.
    pub name: String,
    /// When it runs.
    pub stage: Stage,
    /// Namespaces of direct children it claims. Empty means every stanza.
    pub namespaces: Vec<String>,
}

/// What a plugin did with a stanza.
#[derive(Debug)]
pub enum Outcome {
    /// Not mine, or handled without changing it.
    Continue,
    /// Replaced. Later stages, and later plugins in this stage, see the new one.
    Replace(Element),
    /// Handled; stop dispatch and hand the stanza on.
    Consumed,
    /// Handled; stop dispatch and hand nothing on.
    Drop,
}

/// What dispatch concluded.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Disposition {
    /// Nobody claimed it, or a plugin consumed it: the stanza goes on to
    /// the host, which stores what it stores. (Named for the policy the
    /// session applied itself until 2026-09-29.)
    Store,
    /// A plugin dropped it.
    Drop,
}

/// What a plugin may do besides inspect the stanza.
///
/// Until 2026-09-29 this also carried the write group the stanza's row
/// went into, so a plugin's state (an OMEMO ratchet advance) committed with
/// the message it decrypted (§4.12). The store is the host's now; a plugin
/// that keeps state hands it to the host through the stanzas it sends or
/// replaces.
#[derive(Debug)]
pub struct Cx<'a> {
    /// Stanzas to send, e.g. a key-transport message during a session heal.
    pub send: &'a mut Vec<Element>,
}

/// A namespace-keyed handler.
pub trait Plugin: Send {
    /// What this plugin claims. Read once at registration.
    fn registration(&self) -> Registration;
    /// Handle one stanza.
    fn on_stanza(&mut self, cx: &mut Cx<'_>, stanza: &Element) -> Outcome;
}

/// Registered plugins, kept in stage order.
#[derive(Default)]
pub struct Registry {
    plugins: Vec<(Registration, Box<dyn Plugin>)>,
}

impl core::fmt::Debug for Registry {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.debug_list()
            .entries(self.plugins.iter().map(|(r, _)| (&r.name, r.stage)))
            .finish()
    }
}

/// Does this stanza have a direct child in one of `namespaces`?
fn claims(namespaces: &[String], stanza: &Element) -> bool {
    namespaces.is_empty()
        || stanza
            .children()
            .any(|c| namespaces.iter().any(|ns| *ns == c.ns()))
}

impl Registry {
    /// Add a plugin.
    pub fn add(&mut self, plugin: Box<dyn Plugin>) {
        let reg = plugin.registration();
        self.plugins.push((reg, plugin));
        // Stable sort: registration order breaks ties within a stage, but stage
        // order always wins.
        self.plugins.sort_by_key(|(r, _)| r.stage);
    }

    /// Run a stanza through every stage.
    ///
    /// Matching is re-evaluated against the *current* stanza at each step, which
    /// is what lets a `<body>`-matching handler see a body that only existed
    /// after decryption replaced the stanza.
    pub fn dispatch(&mut self, cx: &mut Cx<'_>, stanza: Element) -> (Element, Disposition) {
        let mut current = stanza;
        for stage in STAGES {
            for (reg, plugin) in self.plugins.iter_mut() {
                if reg.stage != stage || !claims(&reg.namespaces, &current) {
                    continue;
                }
                match plugin.on_stanza(cx, &current) {
                    Outcome::Continue => {}
                    Outcome::Replace(next) => current = next,
                    Outcome::Consumed => return (current, Disposition::Store),
                    Outcome::Drop => return (current, Disposition::Drop),
                }
            }
        }
        (current, Disposition::Store)
    }
}
