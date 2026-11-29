import {
  base64ToBytes,
  bytesToBase64,
  concatBytes,
  encodeUtf8,
} from "../shared/bytes.js";

const BASE32_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

export async function generateTotp(
  secretValue: string,
  now = Date.now(),
): Promise<string> {
  const config = parseTotpSecret(secretValue);
  const counter = Math.floor(now / 1000 / config.period);
  const counterBytes = new Uint8Array(8);
  let remaining = BigInt(counter);
  for (let index = 7; index >= 0; index -= 1) {
    counterBytes[index] = Number(remaining & 0xffn);
    remaining >>= 8n;
  }
  const key = await crypto.subtle.importKey(
    "raw",
    config.secret.buffer.slice(
      config.secret.byteOffset,
      config.secret.byteOffset + config.secret.byteLength,
    ) as ArrayBuffer,
    { name: "HMAC", hash: config.algorithm },
    false,
    ["sign"],
  );
  const signature = new Uint8Array(
    await crypto.subtle.sign("HMAC", key, counterBytes),
  );
  const offset = (signature[signature.length - 1] ?? 0) & 0x0f;
  const binary =
    (((signature[offset] ?? 0) & 0x7f) << 24) |
    (((signature[offset + 1] ?? 0) & 0xff) << 16) |
    (((signature[offset + 2] ?? 0) & 0xff) << 8) |
    ((signature[offset + 3] ?? 0) & 0xff);
  return String(binary % 10 ** config.digits).padStart(config.digits, "0");
}

interface TotpConfig {
  secret: Uint8Array;
  digits: number;
  period: number;
  algorithm: "SHA-1" | "SHA-256" | "SHA-512";
}

function parseTotpSecret(value: string): TotpConfig {
  const trimmed = value.trim();
  if (trimmed.toLowerCase().startsWith("otpauth://")) {
    const url = new URL(trimmed);
    if (url.hostname.toLowerCase() !== "totp") {
      throw new Error("仅支持 TOTP 验证码。");
    }
    const secret = url.searchParams.get("secret");
    if (!secret) {
      throw new Error("TOTP 缺少密钥。");
    }
    return {
      secret: decodeBase32(secret),
      digits: clampInt(url.searchParams.get("digits"), 6, 6, 8),
      period: clampInt(url.searchParams.get("period"), 30, 15, 120),
      algorithm: parseAlgorithm(url.searchParams.get("algorithm")),
    };
  }
  return {
    secret: decodeBase32(trimmed),
    digits: 6,
    period: 30,
    algorithm: "SHA-1",
  };
}

function parseAlgorithm(value: string | null): TotpConfig["algorithm"] {
  switch ((value ?? "SHA1").replaceAll("-", "").toUpperCase()) {
    case "SHA1":
      return "SHA-1";
    case "SHA256":
      return "SHA-256";
    case "SHA512":
      return "SHA-512";
    default:
      throw new Error("不支持的 TOTP 算法。");
  }
}

function clampInt(
  value: string | null,
  fallback: number,
  minimum: number,
  maximum: number,
): number {
  const parsed = value === null ? fallback : Number.parseInt(value, 10);
  if (!Number.isInteger(parsed) || parsed < minimum || parsed > maximum) {
    throw new Error("TOTP 参数无效。");
  }
  return parsed;
}

function decodeBase32(value: string): Uint8Array {
  const normalized = value
    .toUpperCase()
    .replace(/[\s=-]+/gu, "")
    .replaceAll("0", "O")
    .replaceAll("1", "I");
  let bits = 0;
  let accumulator = 0;
  const output: number[] = [];
  for (const character of normalized) {
    const index = BASE32_ALPHABET.indexOf(character);
    if (index < 0) {
      throw new Error("TOTP 密钥不是有效 Base32。");
    }
    accumulator = (accumulator << 5) | index;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      output.push((accumulator >> bits) & 0xff);
    }
  }
  if (output.length === 0) {
    throw new Error("TOTP 密钥为空。");
  }
  return new Uint8Array(output);
}

// Keep these imports reachable for future otpauth migration helpers without
// emitting an additional bundle entry.
void concatBytes;
void encodeUtf8;
void bytesToBase64;
void base64ToBytes;
