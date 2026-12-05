import {
  MAX_JSON_BYTES,
  MAX_REVISION_BYTES,
  type ClaimPairingResult,
  type KeyEnvelope,
  type ServerInfo,
  type VaultHead,
  requireString,
} from "../shared/protocol.js";
import { CipherbookError } from "../shared/errors.js";
import { sha256Hex } from "../shared/bytes.js";
import { normalizeServerUrl } from "../shared/url.js";

interface DownloadRevision {
  bytes: Uint8Array;
  revision: number;
  hash: string;
  parentHash: string;
}

export class VpsClient {
  readonly baseUrl: URL;

  constructor(
    serverUrl: string,
    private readonly requestTimeoutMs = 30_000,
  ) {
    this.baseUrl = normalizeServerUrl(serverUrl);
  }

  async getServerInfo(): Promise<ServerInfo> {
    const response = await this.request("/v1/server-info");
    const json = await readJson(response);
    return {
      name: requireString(json.name, "name"),
      version: requireString(json.version, "version"),
      protocolVersion: requireInteger(json.protocolVersion, "protocolVersion"),
      maxBlobBytes: requireInteger(json.maxBlobBytes, "maxBlobBytes"),
    };
  }

  async claimPairing(
    pairingCode: string,
    deviceName: string,
  ): Promise<ClaimPairingResult> {
    const response = await this.request("/v1/pairings/claim", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({
        code: pairingCode.trim(),
        deviceName: deviceName.trim(),
        capabilities: ["vault:read"],
      }),
    });
    const json = await readJson(response);
    const device = requireObject(json.device, "device");
    return {
      accountId: requireString(json.accountId, "accountId"),
      device: {
        id: requireString(device.id, "device.id"),
        name: requireString(device.name, "device.name"),
        status: device.status === "revoked" ? "revoked" : "active",
        capabilities: Array.isArray(device.capabilities)
          ? device.capabilities.filter(
              (value): value is string => typeof value === "string",
            )
          : undefined,
        createdAt: requireString(device.createdAt, "device.createdAt"),
        lastSeenAt: requireString(device.lastSeenAt, "device.lastSeenAt"),
      },
      deviceToken: requireString(json.deviceToken, "deviceToken"),
    };
  }

  async getKeyEnvelope(deviceToken: string): Promise<KeyEnvelope> {
    const response = await this.request("/v1/account/key-envelope", {
      deviceToken,
    });
    const json = await readJson(response);
    return {
      algorithm: "argon2id",
      memoryKiB: requireInteger(json.memoryKiB, "memoryKiB"),
      iterations: requireInteger(json.iterations, "iterations"),
      parallelism: requireInteger(json.parallelism, "parallelism"),
      salt: requireString(json.salt, "salt"),
      wrappedSyncDek: requireString(json.wrappedSyncDek, "wrappedSyncDek"),
      keyGeneration: requireInteger(json.keyGeneration, "keyGeneration"),
      envelopeRevision: requireInteger(
        json.envelopeRevision ?? 1,
        "envelopeRevision",
      ),
    };
  }

  async getHead(deviceToken: string): Promise<VaultHead> {
    const response = await this.request("/v1/vault/head", { deviceToken });
    const json = await readJson(response);
    return {
      revision: requireNonNegativeInteger(json.revision, "revision"),
      hash: typeof json.hash === "string" ? json.hash : "",
      updatedAt:
        typeof json.updatedAt === "string" ? json.updatedAt : undefined,
    };
  }

  async downloadRevision(
    deviceToken: string,
    head: VaultHead,
  ): Promise<DownloadRevision> {
    if (head.revision <= 0) {
      throw new Error("空密码库没有可下载的 revision。");
    }
    const response = await this.request(
      `/v1/vault/revisions/${head.revision}`,
      { deviceToken, maxBytes: MAX_REVISION_BYTES },
    );
    const bytes = new Uint8Array(await response.arrayBuffer());
    if (bytes.length === 0 || bytes.length > MAX_REVISION_BYTES) {
      throw new Error("VPS revision 大小无效。");
    }
    const actualHash = await sha256Hex(bytes);
    const responseHash = response.headers.get("x-cipherbook-blob-hash") ?? "";
    const responseRevision = Number.parseInt(
      response.headers.get("x-cipherbook-revision") ?? "",
      10,
    );
    const parentHash =
      response.headers.get("x-cipherbook-parent-hash") ?? "";
    if (
      responseRevision !== head.revision ||
      actualHash !== responseHash ||
      actualHash !== head.hash
    ) {
      throw new Error("VPS revision hash 校验失败。");
    }
    return {
      bytes,
      revision: responseRevision,
      hash: actualHash,
      parentHash,
    };
  }

  private async request(
    path: string,
    options: {
      method?: string;
      deviceToken?: string;
      headers?: Record<string, string>;
      body?: BodyInit;
      maxBytes?: number;
    } = {},
  ): Promise<Response> {
    const url = new URL(path, this.baseUrl);
    const controller = new AbortController();
    const timeout = setTimeout(() => controller.abort(), this.requestTimeoutMs);
    try {
      const headers = new Headers(options.headers);
      headers.set("Accept", "*/*");
      if (options.deviceToken) {
        headers.set("Authorization", `Bearer ${options.deviceToken}`);
      }
      const response = await fetch(url, {
        method: options.method ?? "GET",
        headers,
        body: options.body ?? null,
        cache: "no-store",
        credentials: "omit",
        redirect: "error",
        signal: controller.signal,
      });
      if (!response.ok) {
        throw await responseError(response);
      }
      const length = Number(response.headers.get("content-length") ?? "0");
      const maxBytes = options.maxBytes ?? MAX_JSON_BYTES;
      if (Number.isFinite(length) && length > maxBytes) {
        throw new CipherbookError(
          "response_too_large",
          "VPS 响应超过允许大小。",
          response.status,
        );
      }
      return response;
    } catch (error) {
      if (error instanceof DOMException && error.name === "AbortError") {
        throw new CipherbookError("timeout", "连接 VPS 超时。");
      }
      if (error instanceof CipherbookError) {
        throw error;
      }
      throw new CipherbookError(
        "network_error",
        `无法连接 VPS：${this.baseUrl.href}。${networkErrorHint(error)}`,
      );
    } finally {
      clearTimeout(timeout);
    }
  }
}

function networkErrorHint(error: unknown): string {
  if (error instanceof TypeError) {
    return "浏览器网络请求被拒绝，可能是主机权限、证书、代理或网络策略导致。";
  }
  return error instanceof Error && error.message
    ? `底层错误：${error.message}`
    : "浏览器未返回底层错误。";
}

async function readJson(response: Response): Promise<Record<string, unknown>> {
  const text = await response.text();
  if (new TextEncoder().encode(text).length > MAX_JSON_BYTES) {
    throw new CipherbookError("response_too_large", "VPS JSON 响应过大。");
  }
  try {
    return requireObject(JSON.parse(text), "response");
  } catch {
    throw new CipherbookError("invalid_response", "VPS 返回无效 JSON。");
  }
}

async function responseError(response: Response): Promise<CipherbookError> {
  let code = `http_${response.status}`;
  let message = `VPS 请求失败（${response.status}）。`;
  try {
    const json = requireObject(await response.json(), "error");
    if (typeof json.code === "string" && json.code.length > 0) {
      code = json.code;
    }
    if (typeof json.message === "string" && json.message.length > 0) {
      message = json.message;
    }
  } catch {
    // Keep the stable fallback.
  }
  return new CipherbookError(code, message, response.status);
}

function requireObject(
  value: unknown,
  field: string,
): Record<string, unknown> {
  if (value === null || typeof value !== "object" || Array.isArray(value)) {
    throw new CipherbookError("invalid_response", `VPS 响应缺少 ${field}。`);
  }
  return value as Record<string, unknown>;
}

function requireInteger(value: unknown, field: string): number {
  if (typeof value !== "number" || !Number.isInteger(value)) {
    throw new CipherbookError("invalid_response", `VPS 字段 ${field} 无效。`);
  }
  return value;
}

function requireNonNegativeInteger(value: unknown, field: string): number {
  const result = requireInteger(value, field);
  if (result < 0) {
    throw new CipherbookError("invalid_response", `VPS 字段 ${field} 无效。`);
  }
  return result;
}
