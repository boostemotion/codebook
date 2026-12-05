import { base64ToBytes } from "../shared/bytes.js";
import type {
  ContentMessage,
  RuntimeRequest,
  RuntimeResponse,
} from "../shared/messages.js";
import type {
  CredentialSummary,
  FillCredential,
  SessionState,
} from "../shared/protocol.js";
import type { AppSnapshot } from "../shared/state.js";
import { errorCode, errorMessage } from "../shared/errors.js";
import { generateTotp } from "../crypto/totp.js";
import {
  clearAccountState,
  clearSession,
  configureSessionStorage,
  loadSession,
  loadStoredState,
  saveSettings,
  saveSession,
} from "../storage/storage.js";
import {
  createSessionFromFastUnlock,
  createSessionFromPassword,
  removeFastUnlock,
  saveFastUnlock,
} from "../auth/session.js";
import { pairBrowserDevice } from "../auth/pair.js";
import {
  isFillableOrigin,
  itemMatchesOrigin,
  topLevelOrigin,
  usesExtensionWebAuthnOrigin,
} from "../shared/url.js";
import { VpsClient } from "../api/vps-client.js";
import { decryptVaultRevision } from "../crypto/crypto.js";
import { assertHeadTransition } from "../shared/protocol.js";

const LOCK_ALARM = "cipherbook-lock";
const CONTENT_SCRIPT_ID = "cipherbook-field-suggestions";

void configureSessionStorage().catch(() => undefined);
void ensureContentRegistration().catch(() => undefined);

chrome.runtime.onInstalled.addListener(() => {
  void configureSessionStorage().catch(() => undefined);
  void ensureContentRegistration().catch(() => undefined);
});

chrome.runtime.onStartup.addListener(() => {
  void clearSession().catch(() => undefined);
  void ensureContentRegistration().catch(() => undefined);
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === LOCK_ALARM) {
    void lockSession();
  }
});

chrome.runtime.onMessage.addListener(
  (
    message: RuntimeRequest,
    sender: chrome.runtime.MessageSender,
    sendResponse: (response: RuntimeResponse) => void,
  ) => {
    void handleRequest(message, sender)
      .then((data) => sendResponse({ ok: true, data }))
      .catch((error: unknown) =>
        sendResponse({
          ok: false,
          code: errorCode(error),
          message: errorMessage(error),
        }),
      );
    return true;
  },
);

async function handleRequest(
  request: RuntimeRequest,
  sender: chrome.runtime.MessageSender,
): Promise<unknown> {
  switch (request.type) {
    case "getState":
      return getSnapshot();
    case "pair": {
      await pairBrowserDevice(request.input);
      const session = await createSessionFromPassword(request.input.password);
      await scheduleLock(session.expiresAt);
      return getSnapshot();
    }
    case "unlockPassword": {
      const session = await createSessionFromPassword(request.password);
      await scheduleLock(session.expiresAt);
      return { unlocked: true, expiresAt: session.expiresAt };
    }
    case "unlockFastKey": {
      const session = await createSessionFromFastUnlock(
        base64ToBytes(request.prfOutput),
        request.credentialId,
      );
      await scheduleLock(session.expiresAt);
      return { unlocked: true, expiresAt: session.expiresAt };
    }
    case "lock":
      await lockSession();
      return { unlocked: false };
    case "listCredentials": {
      const session = await requireSession();
      const origin = topLevelOrigin(
        sender.tab?.url ?? request.origin,
      );
      if (!origin || !isFillableOrigin(origin)) {
        throw new Error("当前标签页不是可填充的网页。");
      }
      return listCredentialSummaries(session, origin, request.query ?? "");
    }
    case "requestFill": {
      const session = await requireSession();
      const tab = await resolveTargetTab(sender);
      const origin = topLevelOrigin(tab.url ?? "");
      if (!tab.id || !origin || !isFillableOrigin(origin)) {
        throw new Error("当前标签页不是可填充的网页。");
      }
      const item = session.vault.items.find(
        (candidate) =>
          candidate.id === request.itemId &&
          candidate.kind === "login" &&
          candidate.deletedAt === null,
      );
      if (!item) {
        throw new Error("密码条目不存在或已删除。");
      }
      if (!request.allowMismatchedOrigin && !itemMatchesOrigin(item.url, origin)) {
        throw new Error("当前网站与密码条目地址不匹配。");
      }
      const credential: FillCredential = {
        id: item.id,
        username: item.username,
        password: item.password,
        totp: item.totpSecret
          ? await generateTotp(item.totpSecret)
          : null,
      };
      const response = await sendContentMessage(tab.id, {
        type: "cipherbook:fill",
        credential,
      } satisfies ContentMessage);
      if (!response?.ok) {
        throw new Error(
          response?.message || "页面填充脚本不可用，请刷新网页后重试。",
        );
      }
      return credential;
    }
    case "ensureContentScript": {
      const tab = await resolveTargetTab(sender);
      const origin = topLevelOrigin(tab.url ?? "");
      if (!tab.id || !origin || !isFillableOrigin(origin)) {
        throw new Error("当前页面不支持填充。");
      }
      await injectContentScript(tab.id);
      return true;
    }
    case "getFastUnlockSetup": {
      const state = await loadStoredState();
      const session = await requireSession();
      if (!state.account) {
        throw new Error("尚未配对 VPS。");
      }
      if (state.account.fastUnlock?.rpId &&
          !usesExtensionWebAuthnOrigin(
            state.account.fastUnlock.rpId,
            chrome.runtime.getURL(""),
          )) {
        await removeFastUnlock();
      }
      return {
        serverUrl: session.serverUrl,
        accountId: session.accountId,
        credentialId: state.account.fastUnlock?.credentialId,
        rpId: extensionWebAuthnRpId(),
        prfSalt: state.account.fastUnlock?.prfSalt,
      };
    }
    case "saveFastUnlock": {
      const session = await requireSession();
      await saveFastUnlock(
        session,
        request.credentialId,
        request.rpId,
        request.prfSalt,
        base64ToBytes(request.prfOutput),
      );
      return getSnapshot();
    }
    case "removeFastUnlock":
      await removeFastUnlock();
      return getSnapshot();
    case "forgetPairing":
      await lockSession();
      await clearAccountState();
      return getSnapshot();
    case "saveSettings": {
      const settings = await saveSettings(request.settings);
      const session = await loadSession();
      if (session) {
        await rescheduleLock(session, settings.autoLockMinutes);
      }
      await ensureContentRegistration();
      return getSnapshot();
    }
    case "openUnlockPage":
      await chrome.tabs.create({
        url: chrome.runtime.getURL(
          `unlock.html?mode=${encodeURIComponent(request.mode)}`,
        ),
      });
      return true;
    case "refreshVault": {
      const session = await requireSession();
      try {
        const updated = await refreshSession(session);
        return getSnapshot(updated);
      } catch (error) {
        if (
          errorCode(error) === "invalid_device_token" ||
          (error instanceof Error && error.message.includes("HTTP 401"))
        ) {
          await lockSession();
        }
        throw error;
      }
    }
    default:
      throw new Error("未知扩展请求。");
  }
}

async function getSnapshot(sessionOverride?: SessionState): Promise<AppSnapshot> {
  const state = await loadStoredState();
  const session = sessionOverride ?? (await loadSession());
  const account = state.account;
  return {
    configured: account !== undefined,
    unlocked: session !== null,
    account: account
      ? {
          serverUrl: account.serverUrl,
          accountId: account.accountId,
          deviceId: account.deviceId,
          deviceName: account.deviceName,
        }
      : undefined,
    settings: state.settings,
    fastUnlock: {
      enabled: account?.fastUnlock !== undefined &&
        usesExtensionWebAuthnOrigin(
          account.fastUnlock.rpId,
          chrome.runtime.getURL(""),
        ),
      credentialId: account?.fastUnlock?.credentialId,
      rpId: account?.fastUnlock?.rpId,
      prfSalt: account?.fastUnlock?.prfSalt,
    },
    expiresAt: session?.expiresAt,
    itemCount: session?.vault.items.filter((item) => item.deletedAt === null)
      .length,
  };
}

async function requireSession(): Promise<SessionState> {
  const session = await loadSession();
  if (!session) {
    throw new Error("Cipherbook 已锁定。");
  }
  return session;
}

async function resolveTargetTab(
  sender: chrome.runtime.MessageSender,
): Promise<chrome.tabs.Tab> {
  if (sender.tab?.id) {
    return sender.tab;
  }
  const [tab] = await chrome.tabs.query({
    active: true,
    currentWindow: true,
  });
  if (!tab) {
    throw new Error("没有可用标签页。");
  }
  const origin = topLevelOrigin(tab.url ?? "");
  if (!origin || !isFillableOrigin(origin)) {
    throw new Error("当前页面不支持填充。");
  }
  return tab;
}

function extensionWebAuthnRpId(): string {
  return new URL(chrome.runtime.getURL('')).hostname;
}

function listCredentialSummaries(
  session: SessionState,
  origin: string,
  query: string,
): CredentialSummary[] {
  const normalizedQuery = query.trim().toLocaleLowerCase();
  return session.vault.items
    .filter(
      (item) =>
        item.kind === "login" &&
        item.deletedAt === null &&
        ((normalizedQuery.length === 0 && itemMatchesOrigin(item.url, origin)) ||
          (normalizedQuery.length > 0 &&
            (itemMatchesOrigin(item.url, origin) ||
              [item.title, item.username, item.url].some((value) =>
                value.toLocaleLowerCase().includes(normalizedQuery),
              )))),
    )
    .sort((left, right) => {
      const leftExact = itemMatchesOrigin(left.url, origin);
      const rightExact = itemMatchesOrigin(right.url, origin);
      if (leftExact !== rightExact) {
        return leftExact ? -1 : 1;
      }
      if (left.favorite !== right.favorite) {
        return left.favorite ? -1 : 1;
      }
      return left.title.localeCompare(right.title, "zh-CN");
    })
    .map((item) => ({
      id: item.id,
      title: item.title,
      username: item.username,
      url: item.url,
      favorite: item.favorite,
      exactOrigin: itemMatchesOrigin(item.url, origin),
      hasTotp: item.totpSecret !== null,
    }));
}

async function refreshSession(session: SessionState): Promise<SessionState> {
  const client = new VpsClient(session.serverUrl);
  const head = await client.getHead(session.deviceToken);
  assertHeadTransition(session.head, head);
  if (
    head.revision === session.head.revision &&
    head.hash === session.head.hash
  ) {
    return session;
  }
  const vault =
    head.revision === 0
      ? {
          items: [],
          updatedAt: new Date().toISOString(),
          categories: [],
        }
      : await (async () => {
          const revision = await client.downloadRevision(
            session.deviceToken,
            head,
          );
          return decryptVaultRevision(
            revision.bytes,
            session.accountId,
            head.revision,
            session.keyGeneration,
            base64ToBytes(session.syncDek),
          );
        })();
  const updated: SessionState = { ...session, head, vault };
  await saveSession(updated);
  return updated;
}

async function lockSession(): Promise<void> {
  await clearSession();
  await chrome.alarms.clear(LOCK_ALARM);
  void chrome.runtime.sendMessage({ type: "cipherbook:locked" }).catch(() => {
    // No open extension page is a normal state.
  });
}

async function scheduleLock(expiresAt: string): Promise<void> {
  await chrome.alarms.clear(LOCK_ALARM);
  const when = Math.max(Date.now() + 1_000, Date.parse(expiresAt));
  await chrome.alarms.create(LOCK_ALARM, { when });
}

async function rescheduleLock(
  session: SessionState,
  autoLockMinutes: number,
): Promise<void> {
  const expiresAt = new Date(
    Date.parse(session.unlockedAt) + autoLockMinutes * 60_000,
  ).toISOString();
  if (Date.parse(expiresAt) <= Date.now()) {
    await lockSession();
    return;
  }
  await saveSession({ ...session, expiresAt });
  await scheduleLock(expiresAt);
}

async function injectContentScript(tabId: number): Promise<void> {
  try {
    await chrome.scripting.executeScript({
      target: { tabId },
      files: ["content.js"],
    });
  } catch {
    throw new Error("无法在当前网页显示填充按钮，请检查站点权限。");
  }
}

async function ensureContentRegistration(): Promise<void> {
  const state = await loadStoredState();
  const patterns = ["https://*/*", "http://localhost/*", "http://127.0.0.1/*"];
  const hasPermission = await chrome.permissions.contains({
    origins: patterns,
  });
  const existing = await chrome.scripting.getRegisteredContentScripts({
    ids: [CONTENT_SCRIPT_ID],
  });
  if (!hasPermission || !state.settings.showFieldButton) {
    if (existing.length > 0) {
      await chrome.scripting.unregisterContentScripts({
        ids: [CONTENT_SCRIPT_ID],
      });
    }
    return;
  }
  if (existing.length === 0) {
    await chrome.scripting.registerContentScripts([
      {
        id: CONTENT_SCRIPT_ID,
        js: ["content.js"],
        matches: patterns,
        runAt: "document_idle",
        persistAcrossSessions: true,
      },
    ]);
  }
}

async function sendContentMessage(
  tabId: number,
  message: ContentMessage,
): Promise<{ ok?: boolean; message?: string } | undefined> {
  let firstError: unknown;
  try {
    return (await chrome.tabs.sendMessage(tabId, message)) as
      | { ok?: boolean; message?: string }
      | undefined;
  } catch (error) {
    firstError = error;
  }
  await injectContentScript(tabId);
  try {
    return (await chrome.tabs.sendMessage(tabId, message)) as
      | { ok?: boolean; message?: string }
      | undefined;
  } catch (error) {
    throw new Error(
      errorMessage(error) ||
        errorMessage(firstError) ||
        "页面填充脚本不可用，请刷新网页后重试。",
    );
  }
}
