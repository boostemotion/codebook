import { xchacha20poly1305 } from "@noble/ciphers/chacha.js";
import { argon2id } from "hash-wasm";
import {
  base64ToBytes,
  bytesToBase64,
  concatBytes,
  decodeUtf8,
  encodeUtf8,
  randomBytes,
  zeroBytes,
} from "../shared/bytes.js";
import {
  type ApiCipherPayload,
  type CipherPayload,
  type KeyEnvelope,
  type RemoteVaultDocument,
  type VaultData,
  keyEnvelopeKdf,
  parseApiCipherPayload,
  validateVaultData,
} from "../shared/protocol.js";

export interface OpenedEnvelope {
  syncKek: Uint8Array;
  syncDek: Uint8Array;
  keyGeneration: number;
}

export async function deriveKey(
  password: string,
  envelope: KeyEnvelope,
): Promise<Uint8Array> {
  const kdf = keyEnvelopeKdf(envelope);
  const result = await argon2id({
    password: encodeUtf8(password),
    salt: kdf.salt,
    iterations: kdf.iterations,
    parallelism: kdf.parallelism,
    memorySize: kdf.memoryKiB,
    hashLength: 32,
    outputType: "binary",
  });
  return result;
}

export async function openEnvelope(
  password: string,
  envelope: KeyEnvelope,
): Promise<OpenedEnvelope> {
  const syncKek = await deriveKey(password, envelope);
  try {
    const wrappedBytes = base64ToBytes(envelope.wrappedSyncDek);
    const wrappedJson = JSON.parse(decodeUtf8(wrappedBytes)) as unknown;
    const payload = parseApiCipherPayload(wrappedJson);
    const syncDek = await decryptSecret(
      payload,
      syncKek,
      keyEnvelopeAad(envelope),
    );
    if (syncDek.length !== 32) {
      zeroBytes(syncDek);
      throw new Error("同步密钥长度无效。");
    }
    return {
      syncKek,
      syncDek,
      keyGeneration: envelope.keyGeneration,
    };
  } catch (error) {
    zeroBytes(syncKek);
    throw error;
  }
}

export async function encryptSecret(
  plaintext: Uint8Array,
  key: Uint8Array,
  aad: string,
): Promise<ApiCipherPayload> {
  require32ByteKey(key);
  const nonce = randomBytes(24);
  const cipher = xchacha20poly1305(key, nonce, encodeUtf8(aad));
  const encrypted = cipher.encrypt(plaintext);
  const cipherText = encrypted.slice(0, -16);
  const mac = encrypted.slice(-16);
  return {
    nonce: bytesToBase64(nonce),
    cipherText: bytesToBase64(cipherText),
    mac: bytesToBase64(mac),
  };
}

export async function decryptSecret(
  payload: CipherPayload,
  key: Uint8Array,
  aad: string,
): Promise<Uint8Array> {
  require32ByteKey(key);
  const cipher = xchacha20poly1305(key, payload.nonce, encodeUtf8(aad));
  return cipher.decrypt(concatBytes(payload.cipherText, payload.mac));
}

export async function decryptVaultRevision(
  bytes: Uint8Array,
  accountId: string,
  expectedRevision: number,
  keyGeneration: number,
  syncDek: Uint8Array,
): Promise<VaultData> {
  let document: RemoteVaultDocument;
  try {
    document = JSON.parse(decodeUtf8(bytes)) as RemoteVaultDocument;
  } catch {
    throw new Error("VPS revision 不是有效 JSON。");
  }
  if (
    document.version !== 1 ||
    document.algorithm !== "xchacha20-poly1305" ||
    document.accountId !== accountId ||
    document.revision !== expectedRevision ||
    document.keyGeneration !== keyGeneration
  ) {
    throw new Error("VPS revision 元数据不匹配。");
  }
  const payload = parseApiCipherPayload(document.payload);
  const plaintext = await decryptSecret(
    payload,
    syncDek,
    vaultDocumentAad(document),
  );
  try {
    return validateVaultData(JSON.parse(decodeUtf8(plaintext)) as unknown);
  } finally {
    zeroBytes(plaintext);
  }
}

export function keyEnvelopeAad(envelope: KeyEnvelope): string {
  return aad([
    "cipherbook:remote-sync-key-envelope:v1",
    envelope.algorithm,
    `${envelope.memoryKiB}`,
    `${envelope.iterations}`,
    `${envelope.parallelism}`,
    envelope.salt,
    `${envelope.keyGeneration}`,
    `${envelope.envelopeRevision}`,
  ]);
}

export function vaultDocumentAad(document: RemoteVaultDocument): string {
  return aad([
    "cipherbook:remote-sync-vault:v1",
    document.accountId,
    `${document.keyGeneration}`,
    `${document.revision}`,
    document.parentHash,
  ]);
}

export function deviceTokenAad(
  serverUrl: string,
  accountId: string,
  deviceId: string,
): string {
  return aad([
    "cipherbook:browser-extension-device-token:v1",
    serverUrl,
    accountId,
    deviceId,
  ]);
}

export function fastUnlockTokenAad(
  serverUrl: string,
  accountId: string,
  deviceId: string,
  credentialId: string,
): string {
  return aad([
    "cipherbook:browser-extension-passkey-token:v1",
    serverUrl,
    accountId,
    deviceId,
    credentialId,
  ]);
}

export function fastUnlockSyncDekAad(
  serverUrl: string,
  accountId: string,
  deviceId: string,
  credentialId: string,
  keyGeneration: number,
): string {
  return aad([
    "cipherbook:browser-extension-passkey-sync-dek:v1",
    serverUrl,
    accountId,
    deviceId,
    credentialId,
    `${keyGeneration}`,
  ]);
}

export function aad(fields: string[]): string {
  return fields
    .map((field) => `${encodeUtf8(field).length}:${field}`)
    .join("|");
}

function require32ByteKey(key: Uint8Array): void {
  if (key.length !== 32) {
    throw new Error("加密密钥长度无效。");
  }
}
