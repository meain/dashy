# Using the phone remote over Tailscale

The phone remote talks to a server inside Dashy over a plain WebSocket on a private network. Tailscale makes that private network reachable from anywhere, so the phone can control the Mac away from home without any change to Dashy. This is the supported way to use it off your home Wi-Fi today. The protocol is in [remote-protocol.md](remote-protocol.md); an iroh transport (no Tailscale account) is a separate piece of work.

## What Tailscale gives you

- **A private address for each device.** Every device on your tailnet gets a `100.x.y.z` address (the CGNAT range `100.64.0.0/10`) and a MagicDNS name such as `macbook.tailnet-name.ts.net`. They stay the same when you change networks.
- **NAT traversal.** Tailscale connects the devices directly when it can and through its own relays when it can't, so no port is opened on your router.
- **Encryption.** The traffic between your devices is WireGuard, so the token and the agent output that Dashy sends over `ws://` are not readable on the network between them.
- **An account.** You need a Tailscale account, and the Tailscale app on both the Mac and the phone. Nothing else runs on a server of yours.

## How it maps onto Dashy

- Dashy listens on one TCP port (default 7878) on all interfaces. Tailscale's interface is one of them, so no extra setup is needed on the Mac. "iroh only" in Settings → Remote binds it to 127.0.0.1 instead, which turns Tailscale (and LAN) access off; leave it off to use Tailscale.
- The server only accepts peers on private networks: RFC 1918, loopback, link-local, and the Tailscale ranges (`100.64.0.0/10` and Tailscale's `fd7a:115c:a1e0::/48` IPv6 range, which falls inside the ULA range). Tailscale traffic passes that check. Public addresses are always refused.
- Settings → Remote lists every address the Mac has and puts the Tailscale one first. The pairing QR uses the first address, so when Tailscale is running the QR already points at the `100.x` address.
- The web client's browser check accepts `*.ts.net` names, so opening `http://macbook.tailnet-name.ts.net:7878` on a phone browser works too.
- The Android app shows a warning on its Settings and Pair screens when the host is not private or Tailscale. A `100.x` host shows no warning.

## Setup

1. Install Tailscale on the Mac and on the phone and sign in to the same account (the same tailnet).
2. On the Mac, check it is connected: `tailscale ip -4` prints the `100.x` address. Without the CLI, the Tailscale menu bar item shows it.
3. In Dashy, open Settings → Remote and turn on "Let paired phones connect". The first address listed should start with `100.`.
4. Click "Pair a phone" and scan the QR with the Dashy app on the phone (or type the address and code). Pair once; the phone remembers the Mac.
5. Turn Wi-Fi off on the phone and open the app. It should show "Connected" over mobile data.

Changing the address later (for example moving from the LAN address to the Tailscale one) means pairing again from Settings → Remote, since the app stores one address per Mac.

## Limits

- **The Mac has to be awake and running Dashy.** Tailscale can't wake a sleeping Mac. Closing the lid sleeps it. Settings → General → "Keep the Mac awake while an agent is working" only covers idle sleep.
- **Tailscale has to be running on both devices.** If the phone's VPN is turned off, or the Mac's Tailscale is signed out (keys expire unless disabled in the admin console), the app shows "Mac unreachable".
- **Push when the app is closed is a separate feature.** The "Stay connected in background" service keeps a connection while the app is closed, but a fully stopped app gets no alert. A notification path through ntfy is planned, not built.
- **The macOS firewall.** If it is on, allow incoming connections for Dashy the first time it asks. A prompt left unanswered looks like a hang from the phone.
- **Tailscale access rules.** A tailnet allows all devices to reach each other by default. To restrict it, add an ACL that lets only the phone reach the Mac on `tcp:7878`.

## Security

- The pairing code is single use, expires in five minutes and is burned after five wrong tries. The phone then holds a token; Dashy keeps only its hash. Anyone on your tailnet who can reach the port can attempt to pair while a code is active, so keep the tailnet to your own devices.
- Revoking a phone in Settings → Remote closes its connection and rejects any commands it had already queued.
- A paired phone can approve permissions and send prompts, which runs commands on the Mac. Treat the phone and the token like an SSH key.
- Every approve, deny, send, start and file edit from a phone is written to `remote-audit.log` with the device name.

## Troubleshooting

| Symptom | Likely cause |
|---|---|
| The phone connects at home but not on mobile data | The phone's Tailscale is off, or the Mac is asleep, or the app is still paired to the LAN address (pair again). |
| "Mac unreachable" with Tailscale on | Dashy isn't running, Remote is off in Settings, or the Mac's firewall prompt is waiting. |
| Settings → Remote shows no `100.` address | Tailscale isn't running on the Mac. Start it and reopen the page. |
| Connects, then every command fails with "Not authenticated" | The phone was revoked or its token was cleared. Pair again. |
| The browser page loads but pairing fails | The code expired or was used. Click "Pair a phone" for a new one. |

## Not verified

The Tailscale path follows from how the server checks addresses and was covered by the unit tests for the address ranges, but it has not been run end to end over a real tailnet.
