# Verified VPS relay

[Back to guides](README.md)

Some datacenter addresses are classified by YouTube as automated traffic. In
that topology Soundsible can keep the Station Engine on a VPS while resolving
and transferring YouTube media through a trusted Linux computer on the user's
Tailscale network.

This is an advanced deployment role. It is not a public proxy, a hosted
Soundsible service, or a way to expose a home network to the internet.

## Supported topology

```text
browser -> Station Engine on VPS -> Tailscale -> Soundsible relay on home PC -> YouTube
```

The resolved Googlevideo URL and its bytes always use the same egress. Cached
preview audio stays on the VPS and no longer needs the relay.

Verified v1 requirements:

- Linux and systemd on the relay and Station machines.
- Tailscale connected on both machines (signed into the same tailnet, with **key expiry disabled** on both machines in the Tailscale admin console so the VPS does not log out after 180 days).
- A JavaScript runtime (`node` or `deno`) on `PATH` on the VPS so `yt-dlp` can solve YouTube's JS challenge and select audio-only streams instead of degrading to larger muxed 360p video streams.
- The relay is bound only to its Tailscale IPv4.
- The Station's Tailscale IPv4 is the relay's only allowed client.

## Install

1. **Connect both machines to Tailscale and disable key expiry**

   Run `tailscale status` on both the VPS and the home PC to confirm both appear in the same tailnet and note their `100.x.y.z` IPv4 addresses. In the [Tailscale Machines console](https://login.tailscale.com/admin/machines), open the menu on both machines and select **Disable key expiry**. Without this, Tailscale logs out headless servers every 180 days and the relay stops working silently.

2. **Install the relay on the home PC**

   From the home PC's Soundsible checkout:

```bash
sudo python3 run.py --relay install --station 100.x.y.z
python3 run.py --relay status
```

Replace `100.x.y.z` with the VPS Tailscale IPv4. If the VPS ever gets a new Tailscale IP (for example after re-authenticating Tailscale), re-run the installer with `--force` and the new IP:

```bash
sudo python3 run.py --relay install --station 100.new.vps.ip --force
```

The installer creates and enables `soundsible-relay.service`. It waits for `tailscaled.service` and for a usable tailnet address instead of failing repeatedly during boot.

The installer inspects the machine before it writes anything, so it cannot take
something another project already owns:

- **The port is busy.** It refuses to install and names the process holding it.
  Pass `--port` to pick a free one. A port held by an already-running relay on
  the same port is a reinstall, not a clash, and proceeds normally.
- **`/etc/systemd/system/soundsible-relay.service` already exists and differs**
  — for instance because you edited it by hand. It stops rather than overwrite
  your file; re-run with `--force` once you have reviewed it. An identical unit
  is left alone, so repeat installs are idempotent.

The command prints the value to configure on the VPS:

```bash
SOUNDSIBLE_YT_PROXY=http://100.a.b.c:8888
```

Add it to the Station's
[systemd service](INSTALL.md#run-it-as-a-systemd-service) on the VPS, and make
the Station wait for `tailscaled.service`. Open a drop-in with
`sudo systemctl edit soundsible` and add:

```ini
[Unit]
Wants=tailscaled.service
After=tailscaled.service

[Service]
Environment=SOUNDSIBLE_YT_PROXY=http://100.a.b.c:8888
```

Then restart the Station:

```bash
sudo systemctl restart soundsible.service
```

Do not put the relay behind a public reverse proxy or open its port in the
internet firewall.

## Verify

Run the verifier on the VPS, where the relay sees the expected Station IP (use the Station's virtualenv Python if Soundsible is installed in a venv, e.g. `/root/soundsible/venv/bin/python`):

```bash
python3 run.py --relay verify --proxy http://100.a.b.c:8888
```

The verifier checks relay health, resolves multiple videos, fetches the first
256 KiB through the same egress, and exercises concurrent streams. A
machine-readable report is available with `--json`; repeat `--video-id` to use
known-good local choices.

Operational targets:

- all valid probes complete;
- resolution p95 at or below 3.5 seconds;
- first 256 KiB after resolution at or below 1 second;
- four concurrent streams without transport failures.

Use the local playback report for real listening data:

```bash
python3 scripts/playback_report.py \
  ~/.local/share/soundsible/users/USER_ID/telemetry/play-timing.jsonl
```

## Security contract

The relay enforces all of these in code:

- Tailscale IPv4 binding and Station allow-list;
- ports 80/443 only;
- YouTube, Googlevideo, ytimg and required Google API host suffixes only;
- no IP-literal destinations;
- no loopback, private, link-local, reserved or multicast DNS answers;
- no logging of signed URLs, cookies or query parameters.

`GET /healthz` is visible only to an allowed Station and returns bounded
operational counters. It contains no credentials.

## Troubleshooting and rollback

Check both ends separately:

```bash
# On both machines: confirm Tailscale is logged in (not NeedsLogin / key expired)
tailscale status

# On the home PC:
systemctl status soundsible-relay.service
journalctl -u soundsible-relay.service -n 100 --no-pager

# On the VPS:
tailscale ping 100.a.b.c
curl -s http://100.a.b.c:8888/healthz
python3 run.py --relay verify --proxy http://100.a.b.c:8888
```

Common causes:

- **Tailscale `NeedsLogin` / key expired on the VPS:** Run `sudo tailscale up` on the VPS, complete login in the same tailnet, disable key expiry in the Tailscale console, and if the VPS received a new `100.x.y.z` IP, re-run `sudo python3 run.py --relay install --station <new-vps-ip> --force` on the home PC.
- **Slow stream resolution or muxed 360p fallback:** Confirm `node --version` or `deno --version` succeeds on the VPS. Soundsible automatically passes installed JS runtimes (`deno`, `node`, `bun`, `quickjs`) to `yt-dlp` so it can resolve audio-only streams quickly.

If an upgrade fails, restore the previous relay service or remove
`SOUNDSIBLE_YT_PROXY` and restart the Station. Direct datacenter extraction may
remain bot-blocked, but local files and already cached previews continue to
play.
