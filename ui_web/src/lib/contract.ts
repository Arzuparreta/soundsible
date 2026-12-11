/**
 * The engine contract this bundle speaks, and whether the engine serves it
 * (docs/internal/platform/CONTRACT.md#the-session-handshake).
 *
 * The bundle reads the v1 channels (under the v1 prefix) when the engine's handshake
 * lists major 1, and the unprefixed major-0 routes otherwise: the Android app
 * carries its own copy of this bundle, which can be newer than the station it
 * talks to.
 */
import { request } from './http';
import { randomId } from './randomId';
import type { CommandRequest, CommandResult, CommandVerb } from './generated/commandsContract';
import type { SessionResponse } from './generated/sessionContract';

/** The contract major this bundle is built for. */
export const CONTRACT_MAJOR = 1;

/** Sent on the handshake and on v1 channel requests only: an engine older than
 * the handshake does not list the header for a cross-origin request. */
export const contractHeaders: Record<string, string> = { 'X-Soundsible-Contract': String(CONTRACT_MAJOR) };

let handshake: Promise<SessionResponse | null> | undefined;
/** The settled answer of `servesContract`, so a caller after the first need not wait. */
let served: boolean | undefined;
let asked = 0;

/** The engine's handshake, read once per account. Null when the engine has none
 * (older than contract v1) or did not answer. */
export function readHandshake(): Promise<SessionResponse | null> {
  if (!handshake) {
    const ask = ++asked;
    handshake = request<SessionResponse>('/api/session', { headers: contractHeaders, cache: 'no-store' })
      .catch(() => null)
      .then(session => {
        if (ask === asked) served = session?.contract?.served?.includes(CONTRACT_MAJOR) ?? false;
        return session;
      });
  }
  return handshake;
}

/** Whether the engine serves this bundle's major: a boolean once the handshake
 * has answered, a promise of one before. */
export function servesContract(): boolean | Promise<boolean> {
  return served ?? readHandshake().then(() => served ?? false);
}

/** Ask again: another account or another engine. */
export function forgetHandshake(): void {
  asked += 1;
  handshake = undefined;
  served = undefined;
}

/** Send a command for a Ref supplied by a v1 station. */
export function sendStationCommand(verb: CommandVerb, body: CommandRequest): Promise<CommandResult> {
  return request<CommandResult>(`/api/v1/commands/${verb}`, {
    method: 'POST',
    headers: { ...contractHeaders, 'Idempotency-Key': randomId() },
    body,
    timeoutMs: 30000,
  });
}
