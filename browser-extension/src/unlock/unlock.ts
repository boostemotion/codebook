import { assertPasskeyPrf } from "../auth/webauthn.js";
import type { RuntimeRequest, RuntimeResponse } from "../shared/messages.js";
import type { AppSnapshot, UnlockResult } from "../shared/state.js";

const app = requiredElement("app");
const mode = new URLSearchParams(location.search).get("mode") === "passkey"
  ? "passkey"
  : "password";
let snapshot: AppSnapshot | null = null;
let notice = "";
let noticeIsError = false;

void load();

async function load(): Promise<void> {
  snapshot = await request<AppSnapshot>({ type: "getState" });
  paint();
}

function paint(): void {
  if (!snapshot) {
    app.replaceChildren(element("p", "unlock-note", "正在读取扩展状态…"));
    return;
  }

  const card = element("section", "unlock-card");
  const head = element("header", "unlock-head");
  const mark = element("div", "unlock-mark");
  mark.innerHTML = lockMark();
  const heading = element("div");
  heading.append(
    element("h1", "", mode === "passkey" ? "快速解锁" : "解锁 Cipherbook"),
    element(
      "p",
      "",
      snapshot.account?.deviceName ?? "Cipherbook 浏览器扩展",
    ),
  );
  head.append(mark, heading);
  card.append(head);

  if (snapshot.unlocked) {
    card.append(
      element("p", "unlock-note", "当前会话已经解锁，可以关闭此页。"),
      closeAction(),
    );
    app.replaceChildren(card);
    return;
  }

  if (mode === "passkey") {
    paintPasskey(card);
  } else {
    paintPassword(card);
  }
  if (notice) {
    card.append(
      element(
        "p",
        `unlock-note ${noticeIsError ? "is-error" : ""}`.trim(),
        notice,
      ),
    );
  }
  app.replaceChildren(card);
}

function passkeySupportMessage(): string | null {
  if (!window.isSecureContext) {
    return "系统指纹验证只能在 Chrome 扩展页面或 HTTPS 页面中使用。请重新打开扩展后点“使用 Windows Hello / 指纹”。";
  }
  if (!("PublicKeyCredential" in window) || !navigator.credentials) {
    return "当前浏览器不支持 Passkey 快速解锁，请使用主密码。";
  }
  return null;
}

function paintPasskey(card: HTMLElement): void {
  if (!snapshot?.fastUnlock.enabled) {
    card.append(
      element(
        "p",
        "unlock-note",
        "这台浏览器还没有启用快速解锁。请回到设置页输入主密码后开启。",
      ),
      closeAction(),
    );
    return;
  }
  const intro = element(
    "p",
    "unlock-note",
    "使用 Windows Hello 或设备指纹验证。验证结果只用于解开本机缓存。",
  );
  const supportMessage = passkeySupportMessage();
  if (supportMessage) {
    card.append(element("p", "unlock-note is-error", supportMessage), closeAction());
    return;
  }
  const unlock = button("开始系统验证", "primary-action", async () => {
    unlock.disabled = true;
    unlock.textContent = "等待系统验证…";
    try {
      const assertion = await assertPasskeyPrf(
        snapshot?.fastUnlock.credentialId ?? "",
        snapshot?.fastUnlock.rpId ?? "",
        snapshot?.fastUnlock.prfSalt ?? "",
      );
      await request<UnlockResult>({
        type: "unlockFastKey",
        credentialId: assertion.credentialId,
        prfOutput: assertion.prfOutput,
      });
      notice = "快速解锁成功，可以关闭此页。";
      noticeIsError = false;
      await load();
    } catch (error) {
      notice = messageOf(error);
      noticeIsError = true;
      paint();
    }
  });
  card.append(intro, unlock, closeAction());
}

function paintPassword(card: HTMLElement): void {
  const form = element("form", "unlock-form");
  const label = element("label", "field-label", "主密码");
  const input = document.createElement("input");
  input.type = "password";
  input.autocomplete = "current-password";
  input.placeholder = "输入主密码";
  input.required = true;
  const submit = button("解锁", "primary-action", undefined, "submit");
  form.append(label, input, submit);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!input.value) {
      return;
    }
    submit.disabled = true;
    submit.textContent = "正在解锁…";
    try {
      await request<UnlockResult>({
        type: "unlockPassword",
        password: input.value,
      });
      input.value = "";
      notice = "解锁成功，可以关闭此页。";
      noticeIsError = false;
      await load();
    } catch (error) {
      notice = messageOf(error);
      noticeIsError = true;
      submit.disabled = false;
      submit.textContent = "解锁";
      showInlineNotice();
    }
  });
  card.append(form, closeAction());
}

function closeAction(): HTMLButtonElement {
  return button("关闭此页", "secondary-action", () => {
    void chrome.tabs.getCurrent((tab) => {
      if (tab?.id !== undefined) {
        void chrome.tabs.remove(tab.id);
      } else {
        window.close();
      }
    });
  });
}

function button(
  label: string,
  className: string,
  onClick?: () => void,
  type: "button" | "submit" = "button",
): HTMLButtonElement {
  const value = document.createElement("button");
  value.type = type;
  value.className = className;
  value.textContent = label;
  if (onClick) {
    value.addEventListener("click", onClick);
  }
  return value;
}

function element<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  className = "",
  text = "",
): HTMLElementTagNameMap[K] {
  const value = document.createElement(tag);
  if (className) {
    value.className = className;
  }
  if (text) {
    value.textContent = text;
  }
  return value;
}

function requiredElement<T extends HTMLElement>(id: string): T {
  const value = document.getElementById(id);
  if (!value) {
    throw new Error(`Missing #${id}`);
  }
  return value as T;
}

async function request<T = unknown>(message: RuntimeRequest): Promise<T> {
  const response = (await chrome.runtime.sendMessage(
    message,
  )) as RuntimeResponse<T>;
  if (!response.ok) {
    throw new Error(response.message);
  }
  return response.data;
}

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : "操作失败，请重试。";
}

function showInlineNotice(): void {
  app.querySelector(".unlock-feedback")?.remove();
  const card = app.querySelector(".unlock-card");
  card?.append(
    element(
      "p",
      `unlock-note unlock-feedback ${noticeIsError ? "is-error" : ""}`.trim(),
      notice,
    ),
  );
}

function lockMark(): string {
  return `
    <svg viewBox="0 0 32 32" aria-hidden="true">
      <rect x="7" y="14" width="18" height="13" rx="4"/>
      <path d="M11 14v-3.2a5 5 0 0 1 10 0V14"/>
      <path d="M16 19v3.5"/>
    </svg>
  `;
}
