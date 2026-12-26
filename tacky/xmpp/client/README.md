# client

The installation, which has the accounts, and the client of one account, which has all its modules.

| file | |
|---|---|
| `installation.tcl` | what a host starts (package `tacky::xmpp::client`, type `tacky_type`): the accounts, what they share, the way of a request to its module |
| `client.tcl` | the client of one account (`tacky_client`): its modules, the way of every stanza that comes in, the locked phone's smaller client |
| `connection.tcl` | the connection as the client sees it, over the session in ../session |
| `iq.tcl` | requests and their answers |
| `ask.tcl` | how the core asks what it may not name: a module of another network or of an optional encryption enrols for a question (who carries this chat, must it be sealed), and the table of questions says what silence and a failed answer mean |
| `serverclock.tcl` | our server's clock against ours |
| `privacy.tcl` | the account's privacy choices, one value on all its devices |
| `certificates.tcl` (certtrust) | what the user answered about a certificate that does not verify |
| `http.tcl` | the HTTP requests a host asks for |
| `httptransfer.tcl` (transfer) | how the bytes of every HTTP transfer move: by us, or by the host |
| `library.tcl` | what this library is: its version and what it was built with |
| `debugtap.tcl` | the stream as it goes by, for a debugger |

| XEP | |
|---|---|
| 0202 Entity Time | `serverclock.tcl` |
| 0280 Message Carbons | `client.tcl` |
