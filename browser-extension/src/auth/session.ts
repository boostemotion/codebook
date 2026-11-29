import {
  base64ToBytes,
  bytesToBase64,
  encodeUtf8,
  sha256,
  zeroBytes,
} from "../shared/bytes.js";
import {
  deviceTokenAad,
  decryptSecret,
  encryptSecret,
  fastUnlockSyncDekAad,
  fastUnlockTokenAad,
  openEnvelope,
} from "../crypto/crypto.js";
import type {
  FastUnlockState,
  KeyEnvelope,
  SessionState,
  VaultHead,
  WrappedAccountState,
} from "../shared/protocol.js";
import { parseApiCipherPayload } from "../shared/protocol.js";
import type { ExtensionSettings } from "../shared/state.js";
import { loadStoredState, saveAccountState, saveSession } from "../storage/storage.js";
import { VpsClient } from "../api/vps-client.js";

interface CreateSessionInput {
  account: WrappedAccountState;
  deviceToken: string;
  syncDek: Uint8Array;
  keyGeneration: number;
  settings: ExtensionSettings;
}

export async function createSessionFromPassword(
  masterKeyText: string,
): Promise<SessionState> {
  const state = await loadStoredState();
  const account = state.account;
  if (!account) {
    throw new Error("尚未配对 VPS。");
  }
  const opened = await openEnvelope(masterKeyText, account.keyEnvelope);
  try {
    const deviceTokenBytes = await decryptSecret(
      parseApiCipherPayload(account.wrappedDeviceToken),
      opened.syncKek,
      deviceTokenAad(account.serverUrl, account.accountId, account.deviceId),
    );
    const deviceToken = new TextDecoder().decode(deviceTokenBytes);
    zeroBytes(deviceTokenBytes);
    return await buildAndSaveSession({
      account,
      deviceToken,
      syncDek: opened.syncDek,
      keyGeneration: opened.keyGeneration,
      settings: state.settings,
    });
  } finally {
    zeroBytes(opened.syncKek);
    zeroBytes(opened.syncDek);
  }
}

export async function createSessionFromFastUnlock(
  prfOutput: Uint8Array,
  credentialId: string,
): Promise<SessionState> {
  const state = await loadStoredState();
  const account = state.account;
  const fastUnlock = account?.fastUnlock;
  if (!account || !fastUnlock) {
    throw new Error("尚未启用快速解锁。");
  }
  if (fastUnlock.credentialId !== credentialId) {
    throw new Error("Passkey 与当前浏览器设备不匹配。");
  }
  const key = await passkeyWrapKey(prfOutput);
  try {
    const tokenBytes = await decryptSecret(
      parseApiCipherPayload(fastUnlock.wrappedDeviceToken),
      key,
      fastUnlockTokenAad(
        account.serverUrl,
        account.accountId,
        account.deviceId,
        credentialId,
      ),
    );
    const syncDek = await decryptSecret(
      parseApiCipherPayload(fastUnlock.wrappedSyncDek),
      key,
      fastUnlockSyncDekAad(
        account.serverUrl,
        account.accountId,
        account.deviceId,
        credentialId,
        fastUnlock.keyGeneration,
      ),
    );
    const deviceToken = new TextDecoder().decode(tokenBytes);
    zeroBytes(tokenBytes);
    try {
      return await buildAndSaveSession({
        account,
        deviceToken,
        syncDek,
        keyGeneration: fastUnlock.keyGeneration,
        settings: state.settings,
      });
    } finally {
      zeroBytes(syncDek);
    }
  } finally {
    zeroBytes(key);
  }
}

export async function saveFastUnlock(
  session: SessionState,
  credentialId: string,
  rpId: string,
  prfSalt: string,
  prfOutput: Uint8Array,
): Promise<void> {
  const state = await loadStoredState();
  const account = state.account;
  if (!account) {
    throw new Error("尚未配对 VPS。");
  }
  if (
    session.accountId !== account.accountId ||
    session.deviceId !== account.deviceId
  ) {
    throw new Error("当前会话与浏览器设备不匹配。");
  }
  const key = await passkeyWrapKey(prfOutput);
  try {
    const fastUnlock: FastUnlockState = {
      credentialId,
      rpId,
      prfSalt,
      wrappedDeviceToken: await encryptSecret(
        encodeUtf8(session.deviceToken),
        key,
        fastUnlockTokenAad(
          account.serverUrl,
          account.accountId,
          account.deviceId,
          credentialId,
        ),
      ),
      wrappedSyncDek: await encryptSecret(
        base64ToBytes(session.syncDek),
        key,
        fastUnlockSyncDekAad(
          account.serverUrl,
          account.accountId,
          account.deviceId,
          credentialId,
          session.keyGeneration,
        ),
      ),
      keyGeneration: session.keyGeneration,
      createdAt: new Date().toISOString(),
    };
    await saveAccountState({ ...account, fastUnlock });
  } finally {
    zeroBytes(key);
  }
}

export async function removeFastUnlock(): Promise<void> {
  const state = await loadStoredState();
  if (!state.account) {
    return;
  }
  const { fastUnlock: _, ...account } = state.account;
  await saveAccountState(account);
}

export async function passkeyWrapKey(
  prfOutput: Uint8Array,
): Promise<Uint8Array> {
  if (prfOutput.length < 16 || prfOutput.length > 64) {
    throw new Error("Passkey PRF 输出长度无效。");
  }
  return sha256(
    new Uint8Array([
      ...encodeUtf8("cipherbook:browser-extension-passkey-wrap:v1"),
      ...prfOutput,
    ]),
  );
}

async function buildAndSaveSession(
  input: CreateSessionInput,
): Promise<SessionState> {
  const client = new VpsClient(input.account.serverUrl);
  const serverInfo = await client.getServerInfo();
  if (serverInfo.protocolVersion !== 1) {
    throw new Error("VPS 同步协议版本不兼容。");
  }
  const envelope = await client.getKeyEnvelope(input.deviceToken);
  if (envelope.keyGeneration !== input.keyGeneration) {
    throw new Error("VPS 密钥代次已变化，请重新配对。");
  }
  const head = await client.getHead(input.deviceToken);
  const vault =
    head.revision === 0
      ? {
          items: [],
          updatedAt: new Date().toISOString(),
          categories: [],
        }
      : await downloadVault(client, input, head);
  const expiresAt = new Date(
    Date.now() + input.settings.autoLockMinutes * 60_000,
  ).toISOString();
  const session: SessionState = {
    serverUrl: input.account.serverUrl,
    accountId: input.account.accountId,
    deviceId: input.account.deviceId,
    deviceToken: input.deviceToken,
    syncDek: bytesToBase64(input.syncDek),
    keyGeneration: input.keyGeneration,
    unlockedAt: new Date().toISOString(),
    expiresAt,
    vault,
    head,
  };
  await saveSession(session);
  return session;
}

async function downloadVault(
  client: VpsClient,
  input: CreateSessionInput,
  head: VaultHead,
) {
  const { decryptVaultRevision } = await import("../crypto/crypto.js");
  const revision = await client.downloadRevision(input.deviceToken, head);
  return decryptVaultRevision(
    revision.bytes,
    input.account.accountId,
    head.revision,
    input.keyGeneration,
    input.syncDek,
  );
}

export function latestEnvelopeOrThrow(
  state: WrappedAccountState,
): KeyEnvelope {
  return state.keyEnvelope;
}
