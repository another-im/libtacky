# examples/component: a minimal XEP-0114 component

`echo.tcl` is the shortest useful `tacky::xmpp::component` host: it connects,
registers one disco identity, one two-stage ad-hoc command ("greet": a form
asking a name, then a note greeting it), and echoes every message it
receives back to its sender with the roles swapped (to <-> from). It is
here to be read; tacky/xmpp/services/component/README.md is the contract for every
call it makes. No test runs it; check it loads instead (below).

## Running it against a rig

From a checkout whose `make` has been done, start one rig from the
repository root (host command, not the build container; `tests/servers/`'s
own README and ROBOTS.md's "Working here efficiently" have the rest of
their options):

```sh
PROSODY_MODULES_CACHE=/tmp/prosody-modules-cache \
    tests/servers/with_prosody.sh tests/servers/in_image.sh tclsh9.0 examples/component/echo.tcl
```

or against ejabberd the same way with `with_ejabberd.sh`. `in_image.sh`
runs it in the build image on the host's network with the rig's
environment, from which `echo.tcl` takes its secret, address and port
(`XMPP_COMPONENT_SECRET`, `XMPP_CONNECT_HOST`, `XMPP_COMPONENT_PORT`;
`component.example.local` at `127.0.0.1:5347` by default); `-domain
-secret -host -port` override them. The rig tears itself down when
`echo.tcl` exits (Ctrl-C stops both).

Once it is up, any XMPP account on the rig's domain can:

- send `component.example.local` a disco#info to see `automation`/`bot`;
- run its "greet" command (`tacky adhoc execute -jid component.example.local
  -node greet ...`, tacky/xmpp/client's ad-hoc client, or any ad-hoc-capable client)
  and get "Hello, NAME!" back;
- send it a message and get the same body back, from the component.

## Checking it loads

No test runs the example, but `-check` builds the handle against whatever
host and port are given (nothing needs to answer) and exits without
dialling, so a load error (a bad `package require`, a typo in a registration
call) shows up without a live server:

```sh
docker/run.sh tclsh9.0 examples/component/echo.tcl -check
```
