import { base64ToBytes, bytesToBase64 } from "./bytes.js";

export const PROTOCOL_VERSION = 1;
export const MAX_JSON_BYTES = 1024 * 1024;
export const MAX_REVISION_BYTES = 16 * 1024 * 1024;
export const XCHACHA_NONCE_LENGTH = 24;
export const POLY1305_MAC_LENGTH = 16;

export interface KdfConfig {
  algorithm: "argon2id";
  memoryKiB: number;
  iterations: number;
  parallelism: number;
  salt: Uint8Array;
}

export interface CipherPayload {
  nonce: Uint8Array;
  cipherText: Uint8Array;
  mac: Uint8Array;
}

export interface ApiCipherPayload {
  nonce: string;
  cipherText: string;
  mac: string;
}

export interface KeyEnvelope {
  algorithm: "argon2id";
  memoryKiB: number;
  iterations: number;
  parallelism: number;
  salt: string;
  wrappedSyncDek: string;
  keyGeneration: number;
  envelopeRevision: number;
}

export interface ServerInfo {
  name: string;
  version: string;
  protocolVersion: number;
  maxBlobBytes: number;
}

export interface DeviceInfo {
  id: string;
  name: string;
  status: "active" | "revoked";
  capabilities?: string[];
  createdAt: string;
  lastSeenAt: string;
  revokedAt?: string;
}

export interface ClaimPairingResult {
  accountId: string;
  device: DeviceInfo;
  deviceToken: string;
}

export interface VaultHead {
  revision: number;
  hash: string;
  updatedAt?: string;
}

export function assertHeadTransition(previous: VaultHead, next: VaultHead): void {
  if (
    next.revision < previous.revision ||
    (next.revision === previous.revision && next.hash !== previous.hash)
  ) {
    throw new Error("VPS 返回了回退或被改写的密码库版本，已停止同步。");
  }
}

export interface RemoteVaultDocument {
  version: 1;
  algorithm: "xchacha20-poly1305";
  accountId: string;
  keyGeneration: number;
  revision: number;
  parentHash: string;
  payload: ApiCipherPayload;
  createdAt: string;
}

export interface VaultCategory {
  id: string;
  name: string;
  createdAt: string;
  updatedAt: string;
  sortIndex: number;
}

export interface VaultItem {
  id: string;
  title: string;
  username: string;
  password: string;
  url: string;
  notes: string;
  tags: string[];
  totpSecret: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt: string | null;
  kind: "login" | "secureNote";
  folder: string;
  favorite: boolean;
}

export interface VaultData {
  items: VaultItem[];
  updatedAt: string;
  categories: VaultCategory[];
}

export interface WrappedAccountState {
  version: 1;
  serverUrl: string;
  accountId: string;
  deviceId: string;
  deviceName: string;
  deviceCapabilities: string[];
  keyEnvelope: KeyEnvelope;
  wrappedDeviceToken: ApiCipherPayload;
  fastUnlock?: FastUnlockState;
}

export interface FastUnlockState {
  credentialId: string;
  rpId: string;
  prfSalt: string;
  wrappedDeviceToken: ApiCipherPayload;
  wrappedSyncDek: ApiCipherPayload;
  keyGeneration: number;
  createdAt: string;
}

export interface SessionState {
  serverUrl: string;
  accountId: string;
  deviceId: string;
  deviceToken: string;
  syncDek: string;
  keyGeneration: number;
  unlockedAt: string;
  expiresAt: string;
  vault: VaultData;
  head: VaultHead;
}

export interface CredentialSummary {
  id: string;
  title: string;
  username: string;
  url: string;
  favorite: boolean;
  exactOrigin: boolean;
  hasTotp: boolean;
}

export interface FillCredential {
  id: string;
  username: string;
  password: string;
  totp: string | null;
}

export function keyEnvelopeKdf(envelope: KeyEnvelope): KdfConfig {
  validateKeyEnvelope(envelope);
  return {
    algorithm: "argon2id",
    memoryKiB: envelope.memoryKiB,
    iterations: envelope.iterations,
    parallelism: envelope.parallelism,
    salt: base64ToBytes(envelope.salt),
  };
}

export function validateKeyEnvelope(envelope: KeyEnvelope): void {
  if (envelope.algorithm !== "argon2id") {
    throw new Error("不支持的同步 KDF。");
  }
  if (
    !Number.isInteger(envelope.memoryKiB) ||
    envelope.memoryKiB < 16 * 1024 ||
    envelope.memoryKiB > 128 * 1024
  ) {
    throw new Error("同步 KDF 内存参数无效。");
  }
  if (
    !Number.isInteger(envelope.iterations) ||
    envelope.iterations < 1 ||
    envelope.iterations > 10
  ) {
    throw new Error("同步 KDF 迭代参数无效。");
  }
  if (
    !Number.isInteger(envelope.parallelism) ||
    envelope.parallelism < 1 ||
    envelope.parallelism > 8
  ) {
    throw new Error("同步 KDF 并行参数无效。");
  }
  if (base64ToBytes(envelope.salt).length !== 16) {
    throw new Error("同步 KDF 盐长度无效。");
  }
  const wrapped = base64ToBytes(envelope.wrappedSyncDek);
  if (wrapped.length < 1 || wrapped.length > 4096) {
    throw new Error("同步密钥信封长度无效。");
  }
  if (
    !Number.isInteger(envelope.keyGeneration) ||
    envelope.keyGeneration < 1 ||
    !Number.isInteger(envelope.envelopeRevision) ||
    envelope.envelopeRevision < 1
  ) {
    throw new Error("同步密钥信封版本无效。");
  }
}

export function parseApiCipherPayload(value: unknown): CipherPayload {
  if (value === null || typeof value !== "object") {
    throw new Error("密文格式无效。");
  }
  const raw = value as Record<string, unknown>;
  const nonce = base64ToBytes(requireString(raw.nonce, "nonce"));
  const cipherText = base64ToBytes(requireString(raw.cipherText, "cipherText"));
  const mac = base64ToBytes(requireString(raw.mac, "mac"));
  if (
    nonce.length !== XCHACHA_NONCE_LENGTH ||
    mac.length !== POLY1305_MAC_LENGTH ||
    cipherText.length === 0
  ) {
    throw new Error("密文参数无效。");
  }
  return { nonce, cipherText, mac };
}

export function encodeApiCipherPayload(
  payload: CipherPayload,
): ApiCipherPayload {
  return {
    nonce: bytesToBase64(payload.nonce),
    cipherText: bytesToBase64(payload.cipherText),
    mac: bytesToBase64(payload.mac),
  };
}

export function validateVaultItem(value: unknown): VaultItem {
  if (value === null || typeof value !== "object") {
    throw new Error("密码条目格式无效。");
  }
  const raw = value as Record<string, unknown>;
  const tags = Array.isArray(raw.tags)
    ? raw.tags.filter((tag): tag is string => typeof tag === "string")
    : [];
  const kind = raw.kind === "secureNote" ? "secureNote" : "login";
  return {
    id: requireString(raw.id, "item.id"),
    title: optionalString(raw.title),
    username: optionalString(raw.username),
    password: optionalString(raw.password),
    url: optionalString(raw.url),
    notes: optionalString(raw.notes),
    tags,
    totpSecret:
      typeof raw.totpSecret === "string" && raw.totpSecret.length > 0
        ? raw.totpSecret
        : null,
    createdAt: requireString(raw.createdAt, "item.createdAt"),
    updatedAt: requireString(raw.updatedAt, "item.updatedAt"),
    deletedAt:
      typeof raw.deletedAt === "string" && raw.deletedAt.length > 0
        ? raw.deletedAt
        : null,
    kind,
    folder: optionalString(raw.folder),
    favorite: raw.favorite === true,
  };
}

export function validateVaultData(value: unknown): VaultData {
  if (value === null || typeof value !== "object") {
    throw new Error("密码库格式无效。");
  }
  const raw = value as Record<string, unknown>;
  if (!Array.isArray(raw.items) || raw.items.length > 10000) {
    throw new Error("密码库条目数量无效。");
  }
  const items = raw.items.map(validateVaultItem);
  const categories = Array.isArray(raw.categories)
    ? raw.categories
        .filter(
          (category): category is Record<string, unknown> =>
            category !== null && typeof category === "object",
        )
        .map((category) => ({
          id: requireString(category.id, "category.id"),
          name: optionalString(category.name),
          createdAt: requireString(category.createdAt, "category.createdAt"),
          updatedAt: requireString(category.updatedAt, "category.updatedAt"),
          sortIndex:
            typeof category.sortIndex === "number" ? category.sortIndex : 0,
        }))
    : [];
  return {
    items,
    updatedAt:
      typeof raw.updatedAt === "string"
        ? raw.updatedAt
        : new Date().toISOString(),
    categories,
  };
}

export function requireString(value: unknown, field: string): string {
  if (typeof value !== "string" || value.length === 0) {
    throw new Error(`缺少字段：${field}`);
  }
  return value;
}

export function optionalString(value: unknown): string {
  return typeof value === "string" ? value : "";
}
