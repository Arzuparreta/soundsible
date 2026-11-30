"""A fake peer a test publishes must not reach the tests that run after it on the same engine.

For a minute after a device's last playback state, Core offers that session to
the account's other devices ("Resume playback?"). DevicesUiTest's fake laptop
therefore opened that offer in whichever test came next on its fixture engine
(OfflineRemovalTest, when the duration-planned shard put it right after).
`/__fixture/forget-device` is how the test removes its peer.
"""
import os
from pathlib import Path
import subprocess
import sys
import time

import requests

from fixture_ports import late_bound_port


def test_a_forgotten_peer_is_no_longer_offered_to_the_next_test(tmp_path):
    root = Path(__file__).resolve().parents[1]
    port = late_bound_port()
    origin = f"http://127.0.0.1:{port}"
    with (tmp_path / "fixture.log").open("w") as log:
        process = subprocess.Popen(
            [sys.executable, str(root / "scripts/android_fixture.py"), "--root", str(tmp_path / "engine"),
             "--port", str(port), "--run-id", "isolation-test"],
            cwd=root, env={**os.environ, "PYTHONPATH": str(root)}, stdout=log, stderr=log)
        try:
            # Engine start-up, not behaviour: scripts/android.py allows the same fixture 240 s.
            deadline = time.monotonic() + 180
            while True:
                assert process.poll() is None, (tmp_path / "fixture.log").read_text()
                try:
                    if requests.get(origin + "/__fixture/ready/isolation-test", timeout=1).status_code == 200:
                        break
                except requests.RequestException:
                    pass
                assert time.monotonic() < deadline, (tmp_path / "fixture.log").read_text()
                time.sleep(.2)
            member = requests.Session()
            assert member.post(origin + "/api/auth/login", json={"username": "member", "password": "android-test"},
                               timeout=10).status_code == 200
            peer = {"device_id": "peer-laptop", "device_name": "Remote test laptop", "device_type": "desktop"}
            assert member.post(origin + "/api/devices/register", json=peer, timeout=10).status_code == 200
            published = member.put(origin + "/api/playback/state", json={
                **peer, "instance_id": "peer-instance", "seq": 1, "track_id": "member-track",
                "position_sec": 12, "is_playing": True}, timeout=10)
            assert published.status_code == 200, published.text

            def offered():
                answer = member.get(origin + "/api/playback/state?exclude_device=phone", timeout=10)
                return answer.json().get("device_id") if answer.status_code == 200 else None

            assert offered() == "peer-laptop"
            refused = requests.post(origin + "/__fixture/forget-device", json={"device_id": "peer-laptop"}, timeout=5)
            assert refused.status_code == 403
            forgotten = requests.post(origin + "/__fixture/forget-device", headers={"X-Android-Fixture": "isolated"},
                                      json={"account": "member", "device_id": "peer-laptop"}, timeout=5)
            assert forgotten.status_code == 200
            assert offered() is None
            assert all(row.get("device_id") != "peer-laptop"
                       for row in member.get(origin + "/api/devices", timeout=10).json()["devices"])
        finally:
            process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
