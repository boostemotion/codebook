import { VpsClient } from "../api/vps-client.js";
import {
  deviceTokenAad,
  encryptSecret,
  openEnvelope,
} from "../crypto/crypto.js";
import { encodeUtf8, zeroBytes } from "../shared/bytes.js";
import type { WrappedAccountState } from "../shared/protocol.js";
import type { PairingInput } from "../shared/state.js";
import { normalizeServerUrl } from "../shared/url.js";
import { saveAccountState } from "../storage/storage.js";

export async function pairBrowserDevice(
  input: PairingInput,
): Promise<WrappedAccountState> {
  const serverUrl = normalizeServerUrl(input.serverUrl).toString();
  const deviceName = input.deviceName?.trim() || "Chrome Extension";
  const client = new VpsClient(serverUrl);
  const info = await client.getServerInfo();
  if (info.protocolVersion !== 1) {
    throw new Error("VPS 同步协议版本不兼容。");
  }
  const claim = await client.claimPairing(input.pairingCode, deviceName);
  if (claim.device.status !== "active") {
    throw new Error("配对新设备未处于可用状态。");
  }
  const capabilities = claim.device.capabilities ?? [];
  if (!capabilities.includes("vault:read")) {
    throw new Error("VPS 未授予浏览器只读权限。请更新服务端后重试。");
  }
  const envelope = await client.getKeyEnvelope(claim.deviceToken);
  const opened = await openEnvelope(input.password, envelope);
  try {
    const wrappedDeviceToken = await encryptSecret(
      encodeUtf8(claim.deviceToken),
      opened.syncKek,
      deviceTokenAad(serverUrl, claim.accountId, claim.device.id),
    );
    const account: WrappedAccountState = {
      version: 1,
      serverUrl,
      accountId: claim.accountId,
      deviceId: claim.device.id,
      deviceName: claim.device.name,
      deviceCapabilities: capabilities,
      keyEnvelope: envelope,
      wrappedDeviceToken,
    };
    await saveAccountState(account);
    return account;
  } finally {
    zeroBytes(opened.syncKek);
    zeroBytes(opened.syncDek);
  }
}
