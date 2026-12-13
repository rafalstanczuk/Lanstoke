# keys/

Public keys this machine's installer uses. Git ignores everything here except this file: the files
name your machines and accounts, so they stay on the machine.

You copy the public files between machines by hand; the installers make the keys and do the rest:

- `keys/peers/<client>.pub`: a CLIENT's public key. `client/install.sh` writes its own here. Copy it
  into the SERVER's `keys/peers/`: `server/install.sh` there adds it only after a `y` typed there.
  (Or paste the line it prints to `server/install.sh add-peer <client>`.)
- `keys/servers/<server>.pub`: the SERVER's SSH host key, as `<type> <key> <account>@<server>`.
  `server/install.sh` writes it on the SERVER. Copy it into each CLIENT's `keys/servers/`:
  `client/install.sh` pins that key, and asks before replacing a pin it already holds (a reinstalled
  SERVER). Without the file, `client/install.sh` asks you to confirm the fingerprint the SERVER
  printed, and then writes the file itself.

A private key never belongs here: it stays in `~/.ssh`. A private fork whose `.gitignore` admits
`keys/**/*.pub` can carry these files by git instead: the CLIENT installer then commits its key,
you push, and `server/install.sh update` on the SERVER pulls it and asks.
