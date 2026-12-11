# Residential relay for a VPS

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

Requirements:

- Linux and systemd on the relay and Station machines.
- Tailscale connected on both machines (signed into the same tailnet, with **key expiry disabled** on both machines in the Tailscale admin console so the VPS does not log out after 180 days).
- A JavaScript runtime (`node` or `deno`) on `PATH` on the VPS so `yt-dlp` can solve YouTube's JS challenge and select audio-only streams instead of degrading to larger muxed 360p video streams.
- The relay is bound only to its Tailscale IPv4.
- The Station's Tailscale IPv4 is the relay's only allowed client.

## Install

1. **Connect both machines to Tailscale and disable key expiry**

   Run `tailscale status` on both the VPS and the home PC to confirm both appear in the same tailnet and note their `100.x.y.z` IPv4 addresses. In the [Tailscale Machines console](https://login.tailscale.com/admin/machines), open the menu on both machines and select **Disable key expiry**. Without this, Tailscale logs out headless servers every 180 days and the relay stops working silently.

2. **Install the relay on the home PC**

   The Linux package runs on Python 3.11 or newer. It includes the restricted
   relay and its systemd units. Install a current GitHub CLI with
   `gh attestation verify` support to verify the package and future updates.

```bash
repo=Arzuparreta/soundsible
tag=$(curl -fsS "https://api.github.com/repos/$repo/releases/latest" |
  python3 -c 'import json, sys; print(json.load(sys.stdin)["tag_name"])')
asset=soundsible-relay-linux.pyz
curl -fLO "https://github.com/$repo/releases/download/$tag/$asset"
curl -fLO "https://github.com/$repo/releases/download/$tag/$asset.sigstore.jsonl"
gh attestation verify "$asset" --bundle "$asset.sigstore.jsonl" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/release.yml" \
  --source-ref "refs/tags/$tag" --deny-self-hosted-runners &&
  sudo python3 -I "$asset" install --station 100.x.y.z
```

Replace `100.x.y.z` with the VPS Tailscale IPv4. Repeat `--station` to admit
more Stations, or set a different listen port with `--port`. The installer
enables `soundsible-managed-relay.service` once the socket has bound. It
installs the relay under `/opt/soundsible-managed-relay/` and keeps settings in
`/etc/soundsible-relay/relay.json`. To change the Station addresses or port
later, edit `stations` or `port` in that file and restart the service.

An existing source installation uses `soundsible-relay.service`. To migrate
on the same port, stop the source service before installing the package. Verify
the package from the VPS, then disable the source service. If verification fails,
stop and disable the packaged service and start the source service again.

```bash
sudo systemctl stop soundsible-relay.service
# Install the package and verify it from the VPS before disabling the source unit.
sudo systemctl disable soundsible-relay.service
```

For a source installation from a Soundsible checkout, run
`sudo python3 run.py --relay install --station 100.x.y.z`. That service uses
the checkout. To change its Station address, review the existing unit and
rerun the source installer with the new address and `--force`.

The installer prints the value to configure on the VPS:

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

Run the availability probe on the VPS, using the Station's Python environment.
It checks `/healthz` and then resolves and reads a 256 KiB range from YouTube.
One working video is enough. Repeat `--video-id` to choose your own probes.

```bash
venv/bin/python run.py --relay probe --proxy http://100.a.b.c:8888
```

For timing and concurrent transfer measurements, run the benchmark on the
VPS with the same Python environment.

```bash
venv/bin/python run.py --relay verify --proxy http://100.a.b.c:8888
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

## Automatic updates

The package installs an update timer that you can enable after configuring a
probe on the Station. Each run looks for a newer stable release and verifies
the package against the Soundsible release workflow and the exact tag. The
Station must successfully transfer media before and after the relay restarts.
A failed candidate start or post-update probe restores the confirmed package.
The confirmed version is also the one loaded after a reboot during a trial.

On the VPS, choose an unprivileged account that can run the probe using a
Soundsible installation with `yt-dlp`, `requests` and an available JS runtime.
For example, give that account a dedicated SSH key from the home PC and wrap
the probe in a forced command in the VPS account's `authorized_keys`:

```text
restrict,command="/srv/soundsible/venv/bin/python /srv/soundsible/run.py --relay probe --proxy http://100.a.b.c:8888" ssh-ed25519 YOUR_PROBE_PUBLIC_KEY
```

On the home PC, give the corresponding local account the private key and
the VPS host key. Add `probe_user` and `probe_command` to
`/etc/soundsible-relay/relay.json`, using your own local account, SSH key path
and VPS tailnet address:

```json
{
  "stations": ["100.x.y.z"],
  "port": 8888,
  "probe_user": "relay-check",
  "probe_command": ["/usr/bin/ssh", "-T", "-o", "BatchMode=yes",
                    "-o", "IdentitiesOnly=yes", "-o", "StrictHostKeyChecking=yes",
                    "-i", "/home/relay-check/.ssh/soundsible_probe",
                    "relay-check@100.x.y.z"]
}
```

The updater runs this argument list as `probe_user`, without a shell on the
home PC. You can use any command that runs the Station-side probe and returns
its exit status. Test the command as that account before enabling the timer.

```bash
sudo systemctl enable --now soundsible-managed-relay-update.timer
sudo systemctl start soundsible-managed-relay-update.service
journalctl -u soundsible-managed-relay-update.service -n 50 --no-pager
```

The timer checks daily. If the current relay fails the initial probe, the
updater leaves it running and will try again at the next check. A candidate
that fails after activation is skipped on subsequent checks. If you have fixed
the reason for the failure, remove `/opt/soundsible-managed-relay/rejected` and
start the update service again. The timer updates the relay runtime. The
installed launcher, updater and systemd units stay at their bootstrap version.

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
systemctl status soundsible-managed-relay.service
journalctl -u soundsible-managed-relay.service -n 100 --no-pager

# On the VPS:
tailscale ping 100.a.b.c
curl -s http://100.a.b.c:8888/healthz
python3 run.py --relay verify --proxy http://100.a.b.c:8888
```

Common causes:

- **Tailscale `NeedsLogin` / key expired on the VPS:** Run `sudo tailscale up`
  on the VPS and complete login in the same tailnet. If it receives a new
  Tailscale IP, update the relay's `stations` and the SSH probe destination
  if you enabled updates. Restart the managed service after changing settings.
- **Slow stream resolution or muxed 360p fallback:** Confirm `node --version` or `deno --version` succeeds on the VPS. Soundsible automatically passes installed JS runtimes (`deno`, `node`, `bun`, `quickjs`) to `yt-dlp` so it can resolve audio-only streams quickly.

If an upgrade fails, restore the previous relay service or remove
`SOUNDSIBLE_YT_PROXY` and restart the Station. Direct datacenter extraction may
remain bot-blocked, but local files and already cached previews continue to
play.
