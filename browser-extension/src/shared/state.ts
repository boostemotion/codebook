import type { KeyEnvelope, WrappedAccountState } from "./protocol.js";

export interface ExtensionSettings {
  autoLockMinutes: number;
  showFieldButton: boolean;
}

export interface PairingInput {
  serverUrl: string;
  pairingCode: string;
  password: string;
  deviceName?: string;
}

export interface UnlockResult {
  unlocked: boolean;
  expiresAt?: string;
}

export interface AppSnapshot {
  configured: boolean;
  unlocked: boolean;
  account?: {
    serverUrl: string;
    accountId: string;
    deviceId: string;
    deviceName: string;
  };
  settings: ExtensionSettings;
  fastUnlock: {
    enabled: boolean;
    credentialId?: string;
    rpId?: string;
    prfSalt?: string;
  };
  expiresAt?: string;
  itemCount?: number;
  error?: string;
}

export interface StoredState {
  account?: WrappedAccountState;
  keyEnvelope?: KeyEnvelope;
  settings: ExtensionSettings;
}

export const DEFAULT_SETTINGS: ExtensionSettings = {
  autoLockMinutes: 10,
  showFieldButton: false,
};
