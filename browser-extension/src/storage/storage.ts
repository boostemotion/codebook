import {
  type WrappedAccountState,
  type SessionState,
} from "../shared/protocol.js";
import {
  DEFAULT_SETTINGS,
  type ExtensionSettings,
  type StoredState,
} from "../shared/state.js";

const LOCAL_STATE_KEY = "cipherbook.extension.state";
const SESSION_KEY = "cipherbook.extension.session";

export async function loadStoredState(): Promise<StoredState> {
  const result = await chrome.storage.local.get(LOCAL_STATE_KEY);
  const stored = result[LOCAL_STATE_KEY];
  if (stored === null || typeof stored !== "object") {
    return { settings: { ...DEFAULT_SETTINGS } };
  }
  const raw = stored as Partial<StoredState>;
  return {
    account: isWrappedAccount(raw.account) ? raw.account : undefined,
    settings: normalizeSettings(raw.settings),
  };
}

export async function saveAccountState(
  account: WrappedAccountState,
): Promise<void> {
  const state = await loadStoredState();
  await chrome.storage.local.set({
    [LOCAL_STATE_KEY]: { ...state, account },
  });
}

export async function clearAccountState(): Promise<void> {
  const state = await loadStoredState();
  await chrome.storage.local.set({
    [LOCAL_STATE_KEY]: { settings: state.settings },
  });
  await clearSession();
}

export async function saveSettings(
  patch: Partial<ExtensionSettings>,
): Promise<ExtensionSettings> {
  const state = await loadStoredState();
  const settings = normalizeSettings({ ...state.settings, ...patch });
  await chrome.storage.local.set({
    [LOCAL_STATE_KEY]: { ...state, settings },
  });
  return settings;
}

export async function loadSession(): Promise<SessionState | null> {
  const result = await chrome.storage.session.get(SESSION_KEY);
  const value = result[SESSION_KEY];
  if (!isSessionState(value)) {
    return null;
  }
  if (Date.parse(value.expiresAt) <= Date.now()) {
    await clearSession();
    return null;
  }
  return value;
}

export async function saveSession(session: SessionState): Promise<void> {
  await chrome.storage.session.set({ [SESSION_KEY]: session });
}

export async function clearSession(): Promise<void> {
  await chrome.storage.session.remove(SESSION_KEY);
}

export async function configureSessionStorage(): Promise<void> {
  await chrome.storage.session.setAccessLevel({
    accessLevel: "TRUSTED_CONTEXTS",
  });
}

function normalizeSettings(value: unknown): ExtensionSettings {
  const raw =
    value !== null && typeof value === "object"
      ? (value as Partial<ExtensionSettings>)
      : {};
  return {
    autoLockMinutes:
      Number.isInteger(raw.autoLockMinutes) &&
      (raw.autoLockMinutes ?? 0) >= 1 &&
      (raw.autoLockMinutes ?? 0) <= 60
        ? (raw.autoLockMinutes as number)
        : DEFAULT_SETTINGS.autoLockMinutes,
    showFieldButton:
      typeof raw.showFieldButton === "boolean"
        ? raw.showFieldButton
        : DEFAULT_SETTINGS.showFieldButton,
  };
}

function isWrappedAccount(value: unknown): value is WrappedAccountState {
  return (
    value !== null &&
    typeof value === "object" &&
    (value as WrappedAccountState).version === 1 &&
    typeof (value as WrappedAccountState).serverUrl === "string" &&
    typeof (value as WrappedAccountState).accountId === "string" &&
    typeof (value as WrappedAccountState).deviceId === "string"
  );
}

function isSessionState(value: unknown): value is SessionState {
  return (
    value !== null &&
    typeof value === "object" &&
    typeof (value as SessionState).deviceToken === "string" &&
    typeof (value as SessionState).syncDek === "string" &&
    typeof (value as SessionState).expiresAt === "string" &&
    (value as SessionState).vault !== null &&
    typeof (value as SessionState).vault === "object"
  );
}
