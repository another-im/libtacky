# tacky/xmpp/directory: `tacky::xmpp::directory`, the people directory

A server-side XEP-0114 component (over `tacky::xmpp::component`) that finds
a person's address by name, phone number or personal code. People list
themselves (opt-in); an admin may import a registry. It runs as a program
of `dist/tackyd`: `tackyd directory run ...`. directory.tcl's header is the
package's command contract; this file is the wire and the operations.

## Files

| file | holds |
|---|---|
| directory.tcl | the package, its contract, the program (`main`: run and import) and the log |
| store.tcl | the SQLite file: open, phone normalisation, search, listing, unlist, the CSV import |
| service.tcl | the component side: disco, the XEP-0055 search, the listing iq, the ad-hoc commands, who may search, the rate limits and the counts |
| ../../programs/directory.tcl | what `tackyd directory` runs |

## On the wire

The service is `people.<domain>`. disco#info: identity `directory`/`user`
named "People" (`-name`), features `jabber:iq:search`, `jabber:x:data`,
`https://ns.another.im/directory/0` and `http://jabber.org/protocol/commands`.
The namespace's first name, `urn:tacky:directory:0` (libtacky 1.2.x), is
advertised too and its `<listing/>` and `<unlist/>` are taken alike, until
those hosts are gone.

Search (XEP-0055). `<query xmlns='jabber:iq:search'/>` in an iq get
answers the form: FORM_TYPE `jabber:iq:search`, fields `name`, `phone`
and `code` (text-single), and the legacy `first`/`last`/`nick`/`email`.
A submitted form:

    <iq type='set' to='people.example.com' id='s1'>
      <query xmlns='jabber:iq:search'>
        <x xmlns='jabber:x:data' type='submit'>
          <field var='FORM_TYPE'><value>jabber:iq:search</value></field>
          <field var='name'><value>riho</value></field>
          <field var='phone'><value>+372 5123 4567</value></field>
          <field var='code'><value>38001011234</value></field>
        </x>
      </query>
    </iq>

- `name`: each word of the query starts a word of the listed name, case
  aside (`riho`, `Moi`, `riho moi` all find "Riho Moisaar"). The legacy
  fields and elements are searched as a name. The query's longest word
  must have at least 2 letters (`-min-name`), else the answer is
  `not-acceptable`: one letter would page through the directory.
- `phone`: exact after normalisation: digits only, a leading `+` (or
  `00`) kept as international; a number with neither is taken in the
  service's country code (`-country-code`), one trunk `0` dropped, so
  `+372 5123 4567`, `37251234567` and `5123 4567` (with 372) are one entry.
- `code`: exact.
- Every field given must hold. All fields empty answers no rows (never a
  dump). At most 30 rows, sorted by name.

The answer is a result form whose reported fields are `jid` (jid-single)
and `name`, one `<item/>` per row; phone and code are never in a result.
A legacy search (no data form) is answered with legacy `<item jid=''>`
elements carrying `<nick/>`.

Who may search, and how often. By default only a user of the server's
own domain may search (`-local-only 1`); anyone else is answered
`forbidden`. A phone or personal-code search is an oracle over a small,
structured space (a national number range, a birth date and a serial), so
searches are bounded per minute three ways: 30 per searcher's bare JID
(`-rate`), 90 per searcher's domain (`-domain-rate`) and 300 in all
(`-global-rate`); beyond any of them the answer is `resource-constraint`,
and a refused search counts against nothing. A listing (iq or the `list`
command) is charged to the same three bounds, since its `conflict` answer
says whether a code is taken. `-domain-rate 0` and
`-global-rate 0` lift those two bounds. A server with many users raises
`-domain-rate` (its own users share one domain) and `-global-rate`;
`-local-only 0` opens the directory to every federated server, whose
domains are then bounded by `-domain-rate` alone.

Listing, by the person themself:

    <iq type='set' to='people.example.com' id='l1'>
      <listing xmlns='https://ns.another.im/directory/0'>
        <name>Riho Moisaar</name>
        <phone>+37251234567</phone>
        <code>38001011234</code>
      </listing>
    </iq>

    <iq type='set' to='people.example.com' id='u1'>
      <unlist xmlns='https://ns.another.im/directory/0'/>
    </iq>

The identity is the `from` the server stamps: only a local user of the
server's domain (the component's domain minus its first label) may list,
and only themself (a `jid` attribute naming anyone else is `forbidden`).
An element left out or empty is not listed; a listing replaces the last.
Both answer an empty result. Refusals: `bad-request` (nothing to list, a
phone that is no number, a name over 200 characters, a code with spaces
or over 64), `conflict` (another JID holds the personal code: the first
keeps it; or the registry gave the phone number to another JID),
`not-allowed` (a registry field changed, a registry entry unlisted, or a
phone or code of one's own where the service takes them from the
registry only). Unlisting what is not listed is no error.

A self-listed phone number or personal code is a claim nobody checked:
the service does not verify that the number or the code is the person's.
A search by phone can find whoever typed that number, and a free code is
whoever's lists it first, until a registry import gives it to its JID. A
phone or code the registry gave is refused to everyone else, and the
import takes a registry phone from every row that listed it as its own.
A deployment with a registry can take both from the import only:
`-self-phone 0` and `-self-code 0` refuse a phone or code in a listing
(`not-allowed`) unless it is the one the registry gave that person, and
the `list` command then asks for neither.

The same two operations as XEP-0050 commands on the service: `list` (one
stage: a form with `name`, `phone` and `code`, prefilled with the current
entry; `phone` or `code` left out under `-self-phone 0` or `-self-code
0`) and `unlist`, offered to local users only.

## The store

One SQLite file (`-db`, default `people.db`), WAL mode, one table:

    people(jid PRIMARY KEY, name, name_folded, phone_normalised, code UNIQUE,
           provisioned, phone_provisioned, listed_at)

The data is kept unencrypted at rest: names, normalised phone numbers and
personal codes in plain SQLite. Protect the file as the server's own data.
Nothing of a query is logged: the log says that a search answered N rows,
and `status` counts searches, rate refusals, listings and unlistings.

## The registry import

    tackyd directory import FILE.csv|- ?-db people.db? ?-country-code 372?

The CSV is `jid,name,phone,code` (RFC 4180 quoting; a first line starting
`jid` is a header). Rows are written in one transaction as *provisioned*:
the person cannot change or remove their name and code, nor a phone the
registry gave; with no phone in the registry they can add their own
(unless `-self-phone 0`). A code a self-listed JID held goes to the
registry's JID, and a phone the registry gives is taken from every row
that listed it as its own. Any bad line (not
four fields, no bare JID, a bad phone or code, a code twice, a code
another provisioned row holds) fails the whole import, every bad line
named, nothing written. The import may run while the service serves the
same file.

## Running

    tackyd directory run -domain people.example.com -secret S \
        ?-host 127.0.0.1? ?-port 5347? ?-db people.db? ?-country-code 372? \
        ?-rate 30? ?-domain-rate 90? ?-global-rate 300? ?-local-only 1? \
        ?-min-name 2? ?-self-phone 1? ?-self-code 1? ?-name People? \
        ?-log info?

The environment gives the same: `DIRECTORY_DOMAIN`, `COMPONENT_SECRET`,
`DIRECTORY_HOST`, `DIRECTORY_PORT`, `DIRECTORY_DB`,
`DIRECTORY_COUNTRY_CODE`, `DIRECTORY_LOCAL_ONLY`, `DIRECTORY_SELF_PHONE`,
`DIRECTORY_SELF_CODE`. The server declares the component on its
component listener with that secret and lists it in its disco#items.
