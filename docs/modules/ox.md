### OpenPGP in a chat

`ox` is OpenPGP for XMPP (XEP-0373 and XEP-0374), what Gajim's OpenPGP
plugin and Profanity's `/ox` speak. It is off until you turn it on for an
account:

- `setting set -acc A -key openpgp_enabled -value 1` turns it on, at once.
  Off, its methods answer `{TACKY MODULE_OFF ox}` and the account's key is
  taken off the server.
- `ox set_enabled -jid J -value 1` writes one chat under OpenPGP. The first
  time it makes the account's key. `ox chat_state` says whether a message
  would go and, if not, why. A chat set to OpenPGP never goes in the clear or
  under OMEMO: a message that cannot be encrypted fails. `message resend`
  with `plaintext` 1 is refused there, so offer no "send unencrypted" for a
  row whose `encryption` is `openpgp`; the way out is `ox set_enabled` 0.
  Only a change to an earlier OMEMO message goes as that message did.
- `ox trust_list` and `ox trust` show and decide a contact's keys. As with
  OMEMO, all are used until you trust one.

Edits, reactions, retractions, receipts and read markers go inside the
encryption too, or not at all. The server still sees that something was
sent, to whom and when, and:

- beside an encrypted retraction, the id of the message it takes back, so that
  the server's archive drops it (setting `retract_hint` 0 leaves it out);
- that the user is typing, and the signals that set up a call.

One key serves all of the user's devices. A device the user verified gets it
by itself, whether OpenPGP is turned on there before or after: `ox status`
says `unpublished` for a moment, then `ready`. For any other:

- `ox backup` answers a 24-character code and stores the key on the server
  encrypted with it. Show the code once; the library keeps no copy.
- `ox restore -code` brings the key to a new device. Messages it read before
  that show as ones it cannot read, and open in place once the key is there;
  nothing has to be fetched again. A device that made a key of its own keeps
  it (error `OTHER_KEY`), and still opens the old messages with the backup's.
  The code is what makes a key the user's own: tell them never to type one
  that somebody else gave them.
- An account backup (`backup export`) leaves the key out: that code is its
  backup.
- `ox ensure -new 1` makes another key when the old one is lost. Say first
  that older messages stay unreadable: on this device, and on every device
  that later takes the key from it, since a backup and the copy for the
  user's verified devices carry the new key alone. Only a device that still
  has the earlier key reads what was sealed to it (the same for Delta Chat
  mail).
- `ox ensure -new 1` is not for a key that was stolen: where this device has
  the account's key, or gets it from another verified one, it answers that key
  and makes none.
- OpenPGP turned off with one of these still under way, it is answered with an
  error.

In the browser build a panic of the OpenPGP library would end the worker with
every account in it; elsewhere it is an error of that one call. No message or
key is known to cause one. A host that restarts its worker is safe either way.

Tell the user what OpenPGP lacks beside OMEMO: whoever gets the secret key
reads every earlier message. Rooms are not covered.
