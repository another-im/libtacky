# notify

What makes the device ring, and what does not.

| file | |
|---|---|
| `notify.tcl` | which message deserves a notice, once |
| `push.tcl` | waking a sleeping app through the server |
| `mute.tcl` (chatsync) | each chat's mute, on all devices alike |
| `lockedinbox.tcl` (callinbox) | while the phone is locked: messages kept sealed until it is opened, and who wrote |

| XEP | |
|---|---|
| 0357 Push Notifications | `push.tcl` |
| 0492 Chat Notification Settings | `notify.tcl`, with `../rooms/bookmarks.tcl` |
