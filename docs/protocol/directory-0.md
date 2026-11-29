# People directory listing (`https://ns.another.im/directory/0`)

| | |
|---|---|
| **Namespace** | `https://ns.another.im/directory/0` (disco feature; `<listing/>` and `<unlist/>` iq payloads) |
| **Status** | Implemented, client side (`search listing`, `search unlist`). features.md: 🔵 MOSTLY, under XEP-0055 |
| **Since** | libtacky v1.1.0-beta1 (the service left libtacky in 1.3.0) |
| **Code** | `tacky/xmpp/modules/search.tcl` |
| **Depends on** | XEP-0030, XEP-0055 (the search) |

A people directory finds an address by a person's name, phone number or
personal code; the search is plain XEP-0055 (`search fields`, `search
search`). This namespace is the listing half: an account lists itself,
replaces its entry and removes it, with one iq each. The service, its
search form, ad-hoc commands, registry import, limits and errors are
specified with its code in the server repository, anotherim-server's
`directory/` (`directory/docs/directory-0.md`), the single source of truth
for the protocol.

## Discovery

A client knows it may list itself on a service whose disco#info has the
feature `https://ns.another.im/directory/0`. `search listing` does not
check the feature itself, so a host offers it only for a service whose
disco#info (`search services`) names it. Other directories (ejabberd's
vjud, Prosody's mod_vjud) do not advertise it.

## Listing

```xml
<iq type='set' to='people.example.org' id='l1'>
  <listing xmlns='https://ns.another.im/directory/0'>
    <name>Riho Moisaar</name>
    <phone>+372 5123 4567</phone>
    <code>38001011234</code>
  </listing>
</iq>
```

`search listing -service J ?-name? ?-phone? ?-code?` sends only the
children whose value is not empty after trimming (`search.tcl:listing`). A
listing replaces the last one whole. The answer is an empty result.

## Unlisting

```xml
<iq type='set' to='people.example.org' id='u1'>
  <unlist xmlns='https://ns.another.im/directory/0'/>
</iq>
```

`search unlist -service J` (`search.tcl:unlist`); answered by an empty
result. Both answer the host `{}`; a refusal reaches `-onerror` with the
service's `<text/>` (`search.tcl:OnListed`).
