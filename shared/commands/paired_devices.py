"""Revoke a pairing credential through the station Commands channel."""

from shared import commands
from shared.identity import paired_devices
from shared.identity.user_context import require_user_id
from shared.refs import Ref


def _revoke(ref: Ref, _args: commands.Args) -> dict:
    record, changed = paired_devices.revoke_device(require_user_id(), ref.id)
    if record is None:
        raise commands.CommandError("Paired device not found", 404, "paired_device_not_found")
    return commands.result("done" if changed else "unchanged")


commands.register("revoke_paired_device", "paired_device", _revoke)
