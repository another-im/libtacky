### The OpenPGP key

`ox` keeps the account's one OpenPGP key (XEP-0373). It is made on first
need, its public half is in the account's PEP for anyone to read, and the
secret half stays on the user's devices:

- `ox status` says whether the key is here, published, or only on another
  device.
- `ox ensure` makes and publishes it when the account has none. It never
  makes a second key: if another device has one, verify that device or use
  the backup code.
- `ox backup` answers a 24-character code and stores the key on the server
  encrypted with it. Show the code once; the library keeps no copy.
- `ox restore -code` brings the key to a new device.
