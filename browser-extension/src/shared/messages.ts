import type {
  AppSnapshot,
  ExtensionSettings,
  PairingInput,
  UnlockResult,
} from "./state.js";
import type { CredentialSummary, FillCredential } from "./protocol.js";

export type RuntimeRequest =
  | { type: "getState" }
  | { type: "pair"; input: PairingInput }
  | { type: "unlockPassword"; password: string }
  | { type: "unlockFastKey"; prfOutput: string; credentialId: string }
  | { type: "lock" }
  | { type: "listCredentials"; origin: string; query?: string }
  | { type: "requestFill"; itemId: string; allowMismatchedOrigin?: boolean }
  | { type: "ensureContentScript" }
  | { type: "getFastUnlockSetup" }
  | {
      type: "saveFastUnlock";
      credentialId: string;
      rpId: string;
      prfSalt: string;
      prfOutput: string;
    }
  | { type: "removeFastUnlock" }
  | { type: "forgetPairing" }
  | { type: "saveSettings"; settings: Partial<ExtensionSettings> }
  | { type: "openUnlockPage"; mode: "password" | "passkey" }
  | { type: "refreshVault" };

export type RuntimeResponse<T = unknown> =
  | { ok: true; data: T }
  | { ok: false; code: string; message: string };

export interface PageCredentialCandidate {
  summary: CredentialSummary;
}

export type ContentMessage =
  | { type: "cipherbook:showCandidates" }
  | { type: "cipherbook:fill"; credential: FillCredential };

export interface ContentResponse {
  ok: boolean;
  message?: string;
}

export type SnapshotResponse = AppSnapshot;
export type UnlockResponse = UnlockResult;
