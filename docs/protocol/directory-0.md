# People directory listing (`https://ns.another.im/directory/0`)

> **Removed in 1.4.0.** libtacky lists and unlists only by XEP-0077
> registration with the directory (below); it neither sends `<listing/>`
> or `<unlist/>` nor reads this feature. A directory without
> `jabber:iq:register` gets nothing: `search listing` and `search unlist`
> answer `-onerror`. The section "Listing by this namespace" describes the
> iqs as 1.1.0-beta1 to 1.3.10 sent them.

| | |
|---|---|
| **Namespace** | `https://ns.another.im/directory/0` (disco feature; `<listing/>` and `<unlist/>` iq payloads) |
| **Status** | Removed in 1.4.0: superseded by XEP-0077 registration with the directory (below), the only way libtacky lists since. Client side (`search listing`, `search unlist`). features.md: 🔵 MOSTLY, under XEP-0055 and XEP-0077 |
| **Since** | libtacky v1.1.0-beta1 (the service left libtacky in 1.3.0) |
| **Code** | `tacky/xmpp/modules/search.tcl` |
| **Depends on** | XEP-0030, XEP-0055 (the search), XEP-0077 (the listing since 1.4.0), XEP-0004 |

A people directory finds an address by a person's name, phone number or
personal code; the search is plain XEP-0055 (`search fields`, `search
search`). Listing oneself is the other half: an account lists itself,
replaces its entry and removes it, with one iq each. The service, its
search form, ad-hoc commands, registry import, limits and errors are
specified with its code in the server repository, anotherim-server's
`directory/` (`directory/docs/directory-0.md`), the single source of truth
for the protocol.

Since 1.4.0 the listing is XEP-0077 addressed to the directory, as one
registers with a gateway: any client with a "register with a service"
screen can list a user, and no namespace of ours is needed. This
document's `<listing/>` and `<unlist/>` are no longer sent.

## Discovery

`search listing` and `search unlist` ask the service's disco#info (once a
session) and register with it (XEP-0077) when it has `jabber:iq:register`;
a directory without it, or one that does not answer the disco#info, gets
nothing and the call reaches `-onerror` with why. They never send anything
to the account's own server or a JID with a localpart or resource, where
XEP-0077's `<remove/>` would cancel the account: those are refused at
once. A host offers listing only for a service whose disco#info (`search
services`) names `jabber:iq:register`. Other directories (ejabberd's vjud,
Prosody's mod_vjud) do not.

## Listing by XEP-0077

The form, as a get answers it (with `<registered/>` and the current values
once listed; a field the directory takes from its registry only is left
out of the form):

```xml
<iq type='result' from='people.example.org' id='g1'>
  <query xmlns='jabber:iq:register'>
    <registered/>
    <instructions>What others may find you by. A field left empty is not listed.</instructions>
    <x xmlns='jabber:x:data' type='form'>
      <field var='FORM_TYPE' type='hidden'><value>jabber:iq:register</value></field>
      <field var='name' type='text-single' label='Name'><value>Riho Moisaar</value></field>
      <field var='phone' type='text-single' label='Phone number'><value>+37251234567</value></field>
      <field var='code' type='text-single' label='Personal code'/>
    </x>
  </query>
</iq>
```

`search listing -service J ?-name? ?-phone? ?-code?` submits the form
without asking for it first, with only the fields whose value is not empty
after trimming:

```xml
<iq type='set' to='people.example.org' id='l1'>
  <query xmlns='jabber:iq:register'>
    <x xmlns='jabber:x:data' type='submit'>
      <field var='FORM_TYPE' type='hidden'><value>jabber:iq:register</value></field>
      <field var='name'><value>Riho Moisaar</value></field>
      <field var='code'><value>38001011234</value></field>
    </x>
  </query>
</iq>
```

`search unlist -service J`:

```xml
<iq type='set' to='people.example.org' id='u1'>
  <query xmlns='jabber:iq:register'><remove/></query>
</iq>
```

A submit replaces the entry whole; both are answered by an empty result.
A value the directory does not take is `not-acceptable`, the other
refusals (`forbidden`, `conflict`, `not-allowed`, `resource-constraint`)
are the directory's (anotherim-server's `directory/docs/directory-0.md`).

## Listing by this namespace (removed in 1.4.0)

As 1.3.10 sent it, to a directory advertising
`https://ns.another.im/directory/0`:

```xml
<iq type='set' to='people.example.org' id='l1'>
  <listing xmlns='https://ns.another.im/directory/0'>
    <name>Riho Moisaar</name>
    <phone>+372 5123 4567</phone>
    <code>38001011234</code>
  </listing>
</iq>
```

Only the children whose value was not empty after trimming. A listing
replaced the last one whole. The answer was an empty result.

```xml
<iq type='set' to='people.example.org' id='u1'>
  <unlist xmlns='https://ns.another.im/directory/0'/>
</iq>
```

Answered by an empty result. Both calls answer the host `{}`; a refusal
reaches `-onerror` with the service's `<text/>` (`search.tcl:OnListed`).
