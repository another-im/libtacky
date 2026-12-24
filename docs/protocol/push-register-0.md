# Public push registration (`https://ns.another.im/push/register/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/push/register/0` (a XEP-0050 command node and a disco#info feature) |
| **Status** | Implemented (the client side: `push set_public_target`; the App Server is apushd) |
| **Since** | v1.2.17 |
| **Code** | `tacky/xmpp/modules/push.tcl` (`set_public_target`, `OnPublicRegistered`) |
| **Disco feature** | `https://ns.another.im/push/register/0` on the App Server (push.another.im) |
| **Depends on** | XEP-0357 (§5 `secret` in publish-options), XEP-0050, XEP-0004 |

## 1. Purpose

An account on a server that is not ours (ejabberd's mod_push, Prosody's
mod_cloud_notify) can push through a public App Server of ours, as
Conversations' accounts push through p2.siacs.eu. The account's server
forwards publishes to it over s2s. A secret, handed out by this command and
carried in the enable's publish-options, binds the registration to the
account's domain, so nobody else's server can push to the token.

## 2. Version history

- v1.2.17: first version.
- v1.5.0: the apush fields at an account server with a mod_apush (§4).

## 3. Wire format

The command, one stage, at the App Server:

```xml
<iq type='set' to='push.another.im' id='r1'>
  <command xmlns='http://jabber.org/protocol/commands'
           node='https://ns.another.im/push/register/0' action='execute'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE' type='hidden'><value>https://ns.another.im/push/register/0</value></field>
      <field var='push-module'><value>webpush</value></field>
      <field var='node'><value>TOKEN</value></field>
      <field var='tag'><value>TAG</value></field>
    </x>
  </command>
</iq>
```

- `push-module` (required): the App Server's module the token is for.
- `node` (required): the device's token or subscription, the enable's node.
- `tag` (optional): 0 to 64 of `A-Za-z0-9-_`; libtacky leaves the field out
  when it is empty.

The answer: `status='completed'` and a result form of the same FORM_TYPE
with `secret`. Then the enable, at the account's own server:

```xml
<enable xmlns='urn:xmpp:push:0' jid='push.another.im' node='TOKEN'>
  <x xmlns='jabber:x:data' type='submit'>
    <field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>
    <field var='pushModule'><value>webpush</value></field>
    <field var='secret'><value>SECRET</value></field>
    <field var='apushTag'><value>TAG</value></field>
  </x>
</enable>
```

## 4. Processing

- libtacky sends exactly these fields, `apushTag` only with a tag: never
  the mute lists (`apushMuted`, `apushMentionsOnly`), the envelope key or any
  other `apush*` field. The account's server forwards the whole form to the
  App Server (XEP-0357 §5), and both are someone else's.
- Except at an account server whose disco#info names
  `https://ns.another.im/push/apush/0`: a mod_apush there (anotherim-server's
  `prosody/mod_apush`) keeps every `apush*` field but `apushTag` to itself,
  decides each push as our own servers do and seals its summary to the
  device's key, which apushd passes through. There the enable also carries
  what the host gave `set_public_target -options` (`apushEncryptionPublicKey`,
  `apushCalls`, `apushRead`) and, unless `-muteLists 0`, the mute lists,
  sent again when they change. On each fresh session the enable waits for
  that disco#info answer; without the feature it is the three fields above.
  When no answer comes it goes with those three, the account is asked once
  more, and it goes again with the rest on a yes.
- At an account server that names `tigase:push:filter:muted:0` instead
  (Prosody's mod_cloud_notify_filters) the enable carries, beside the form,
  the chats muted without an end as that filter's `<muted/>`, unless
  `-muteLists 0`. It is for the account's server alone, never the App Server.
- The target is kept and enabled again with the stored secret on every fresh
  session. Declaring it again on a fresh session runs the command again (a
  rotated key heals); a refusal then keeps the declared target and its
  secret. Within one session, a resumed one included, declaring it again
  once it was registered sends no command; other `-options` or `-muteLists`
  are enabled with the secret it has (since 1.5.0).
- A refusal of the command is an error to the host, its condition named
  (`resource-constraint` past the App Server's rate, `forbidden` for a
  denied domain), and `push <Refused>` with `-step register` (since 1.5.0).
- The secret is blanked in logs, traces and the XML console.
- Turning push off is XEP-0357's `<disable/>` (`push remove_target`).

## 5. Security and privacy

The App Server learns the account's domain, the opaque tag, the token and
when something arrived; libtacky gives it nothing else. With a mod_apush at
the account's server it also gets a sealed summary only the device opens;
that server learns the envelope key, the calls and read choices and the
mute lists, as our own servers do; one with the tigase filters learns the
muted chats. `-muteLists 0` tells neither. The account's server
learns the token and that it uses the App Server. Nothing is contacted until
the host declares the target (the user turns push on).
