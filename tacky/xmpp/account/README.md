# account

Signing up and signing in, invitations, and what the account's server is.

| file | |
|---|---|
| `account.tcl` | the accounts: add, enable, sign in, password, OAuth, links between devices |
| `register.tcl` | making an account on a server, and removing it |
| `invite.tcl` | the commands by which a server makes an invitation |
| `serverinfo.tcl` | what the server offers and whether it is down, for a "server info" screen; the XML console |

| XEP | |
|---|---|
| 0077 In-Band Registration, 0445 Pre-Authenticated Registration | `register.tcl` |
| 0147 XMPP URIs, 0493 OAuth Client Login | `account.tcl` |
| 0401 Account Invitations | `invite.tcl` |
| 0455 Service Outage Status | `serverinfo.tcl` |
