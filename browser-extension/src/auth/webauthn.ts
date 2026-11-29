import {
  bytesToBase64,
  base64ToBytes,
  randomBytes,
  sha256,
  encodeUtf8,
} from "../shared/bytes.js";

interface PrfExtensionInput {
  prf?: {
    eval?: {
      first: Uint8Array;
    };
    enabled?: boolean;
    results?: {
      first?: ArrayBuffer;
    };
  };
}

interface PrfClientExtensionOutput {
  prf?: {
    enabled?: boolean;
    results?: {
      first?: ArrayBuffer;
    };
  };
}

export interface RegisteredPasskey {
  credentialId: string;
  prfSalt: string;
  prfOutput: string;
}

export interface PasskeyAssertion {
  credentialId: string;
  prfOutput: string;
}

export async function registerPasskey(
  accountId: string,
  rpId: string,
): Promise<RegisteredPasskey> {
  const prfSalt = randomBytes(32);
  const challenge = randomBytes(32);
  const userId = await sha256(encodeUtf8(accountId));
  const publicKey = {
    challenge: toArrayBuffer(challenge),
    rp: { id: rpId, name: "Cipherbook" },
    user: {
      id: toArrayBuffer(userId),
      name: accountId,
      displayName: "Cipherbook VPS",
    },
    pubKeyCredParams: [
      { type: "public-key", alg: -7 },
      { type: "public-key", alg: -257 },
    ],
    authenticatorSelection: {
      authenticatorAttachment: "platform",
      residentKey: "preferred",
      userVerification: "required",
    },
    timeout: 60_000,
    attestation: "none",
    extensions: {
      prf: {
        eval: {
          first: toArrayBuffer(prfSalt),
        },
      },
    },
  } satisfies PublicKeyCredentialCreationOptions & PrfExtensionInput;

  const credential = (await navigator.credentials.create({
    publicKey,
  })) as PublicKeyCredential | null;
  if (!credential) {
    throw new Error("Passkey 注册已取消。");
  }
  const credentialId = toBase64Url(new Uint8Array(credential.rawId));
  const extensionResult =
    credential.getClientExtensionResults() as PrfClientExtensionOutput;
  let output = extensionResult.prf?.results?.first;
  if (!output && extensionResult.prf?.enabled) {
    output = await assertPrf(credentialId, rpId, prfSalt);
  }
  if (!output || output.byteLength < 16) {
    throw new Error(
      "当前验证器不支持 PRF，无法安全启用指纹快速解锁。仍可使用主密码解锁。",
    );
  }
  return {
    credentialId,
    prfSalt: bytesToBase64(prfSalt),
    prfOutput: bytesToBase64(new Uint8Array(output)),
  };
}

export async function assertPasskeyPrf(
  credentialId: string,
  rpId: string,
  prfSaltBase64: string,
): Promise<PasskeyAssertion> {
  const output = await assertPrf(
    credentialId,
    rpId,
    base64ToBytes(prfSaltBase64),
  );
  return {
    credentialId,
    prfOutput: bytesToBase64(new Uint8Array(output)),
  };
}

async function assertPrf(
  credentialId: string,
  rpId: string,
  prfSalt: Uint8Array,
): Promise<ArrayBuffer> {
  const publicKey = {
    challenge: toArrayBuffer(randomBytes(32)),
    rpId,
    allowCredentials: [
      {
        type: "public-key",
        id: toArrayBuffer(fromBase64Url(credentialId)),
        transports: ["internal"],
      },
    ],
    userVerification: "required",
    timeout: 60_000,
    extensions: {
      prf: {
        eval: {
          first: toArrayBuffer(prfSalt),
        },
      },
    },
  } satisfies PublicKeyCredentialRequestOptions & PrfExtensionInput;
  const credential = (await navigator.credentials.get({
    publicKey,
  })) as PublicKeyCredential | null;
  if (!credential) {
    throw new Error("Passkey 验证已取消。");
  }
  const extensionResult =
    credential.getClientExtensionResults() as PrfClientExtensionOutput;
  const output = extensionResult.prf?.results?.first;
  if (!output || output.byteLength < 16) {
    throw new Error("当前设备没有返回 Passkey PRF 密钥。");
  }
  return output;
}

function toBase64Url(value: Uint8Array): string {
  return bytesToBase64(value)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/=+$/u, "");
}

function fromBase64Url(value: string): Uint8Array {
  const normalized = value.replaceAll("-", "+").replaceAll("_", "/");
  return base64ToBytes(
    normalized.padEnd(Math.ceil(normalized.length / 4) * 4, "="),
  );
}

function toArrayBuffer(value: Uint8Array): ArrayBuffer {
  const copy = new Uint8Array(value.byteLength);
  copy.set(value);
  return copy.buffer;
}
