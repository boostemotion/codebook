import type {
  ContentMessage,
  RuntimeRequest,
  RuntimeResponse,
} from "../shared/messages.js";
import type {
  CredentialSummary,
  FillCredential,
} from "../shared/protocol.js";

declare global {
  interface Window {
    __cipherbookContentLoaded?: boolean;
  }
}

if (!window.__cipherbookContentLoaded) {
  window.__cipherbookContentLoaded = true;
  installContentScript();
}

function installContentScript(): void {
  const host = document.createElement("div");
  host.id = "cipherbook-field-host";
  host.style.setProperty("all", "initial", "important");
  host.style.setProperty("position", "fixed", "important");
  host.style.setProperty("z-index", "2147483647", "important");
  const shadow = host.attachShadow({ mode: "closed" });
  const style = document.createElement("style");
  style.textContent = CONTENT_CSS;
  const trigger = document.createElement("button");
  trigger.className = "field-trigger";
  trigger.type = "button";
  trigger.setAttribute("aria-label", "使用 Cipherbook 填充");
  trigger.innerHTML = cipherbookMark();
  const panel = document.createElement("section");
  panel.className = "field-panel";
  panel.hidden = true;
  panel.setAttribute("aria-label", "Cipherbook 登录项");
  shadow.append(style, trigger, panel);
  document.documentElement.append(host);

  let activePasswordField: HTMLInputElement | null = null;
  let hideTimer = 0;
  let fieldObserver: MutationObserver | null = null;

  const hideTrigger = () => {
    trigger.classList.remove("is-visible");
    panel.hidden = true;
    fieldObserver?.disconnect();
    fieldObserver = null;
  };
  const hideAfterDelay = () => {
    window.clearTimeout(hideTimer);
    hideTimer = window.setTimeout(hideTrigger, 180);
  };
  const showTrigger = (field: HTMLInputElement) => {
    if (!isPageAllowed()) {
      return;
    }
    window.clearTimeout(hideTimer);
    activePasswordField = field;
    if (!fieldObserver) {
      fieldObserver = new MutationObserver(() => {
        if (activePasswordField && !activePasswordField.isConnected) {
          hideTrigger();
        }
      });
      fieldObserver.observe(document.documentElement, {
        childList: true,
        subtree: true,
      });
    }
    positionTrigger(field, trigger);
    trigger.classList.add("is-visible");
  };
  const openPanel = async () => {
    if (!activePasswordField) {
      return;
    }
    positionPanel(activePasswordField, panel);
    panel.hidden = false;
    panel.replaceChildren(createLoadingMessage());
    try {
      const response = await sendRuntime<
        CredentialSummary[]
      >({
        type: "listCredentials",
        origin: location.origin,
      });
      if (response === null) {
        return;
      }
      renderCandidates(panel, response, (credential) =>
        void fillCredential(credential.id),
      );
    } catch (error) {
      renderMessage(
        panel,
        error instanceof Error ? error.message : "无法读取密码条目。",
      );
    }
  };
  const fillCredential = async (itemId: string) => {
    try {
      await sendRuntime<FillCredential>({ type: "requestFill", itemId });
      panel.hidden = true;
    } catch (error) {
      renderMessage(
        panel,
        error instanceof Error ? error.message : "填充失败，请重试。",
      );
    }
  };

  trigger.addEventListener("mousedown", (event) => event.preventDefault());
  trigger.addEventListener("click", () => void openPanel());
  trigger.addEventListener("mouseenter", () => window.clearTimeout(hideTimer));
  trigger.addEventListener("mouseleave", hideAfterDelay);
  panel.addEventListener("mouseenter", () => window.clearTimeout(hideTimer));
  panel.addEventListener("mouseleave", hideAfterDelay);

  document.addEventListener(
    "focusin",
    (event) => {
      const field = asPasswordField(event.target);
      if (field) {
        showTrigger(field);
      }
    },
    true,
  );
  document.addEventListener(
    "focusout",
    (event) => {
      if (asPasswordField(event.target)) {
        hideAfterDelay();
      }
    },
    true,
  );
  window.addEventListener("resize", () => hideTrigger(), { passive: true });
  window.addEventListener("scroll", () => hideTrigger(), {
    passive: true,
    capture: true,
  });

  chrome.runtime.onMessage.addListener(
    (message: ContentMessage, _sender, sendResponse) => {
      if (message.type !== "cipherbook:fill") {
        return false;
      }
      try {
        fillPageFields(message.credential);
        sendResponse({ ok: true });
      } catch (error) {
        sendResponse({
          ok: false,
          message:
            error instanceof Error ? error.message : "页面字段填充失败。",
        });
      }
      return false;
    },
  );
}

async function sendRuntime<T>(request: RuntimeRequest): Promise<T | null> {
  const response = (await chrome.runtime.sendMessage(
    request,
  )) as RuntimeResponse<T>;
  if (!response.ok) {
    throw new Error(response.message);
  }
  return response.data;
}

function renderCandidates(
  panel: HTMLElement,
  candidates: CredentialSummary[],
  onSelect: (candidate: CredentialSummary) => void,
): void {
  panel.replaceChildren();
  const header = document.createElement("div");
  header.className = "panel-header";
  const title = document.createElement("strong");
  title.textContent = "填充登录";
  const count = document.createElement("span");
  count.textContent = `${candidates.length}`;
  header.append(title, count);
  panel.append(header);

  if (candidates.length === 0) {
    const empty = document.createElement("p");
    empty.className = "panel-empty";
    empty.textContent = "没有匹配当前网站的登录项。";
    panel.append(empty);
    return;
  }

  const list = document.createElement("div");
  list.className = "panel-list";
  for (const candidate of candidates) {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "candidate";
    button.addEventListener("click", () => onSelect(candidate));
    const mark = document.createElement("span");
    mark.className = "candidate-mark";
    mark.textContent = candidate.title.slice(0, 1).toLocaleUpperCase();
    const copy = document.createElement("span");
    copy.className = "candidate-copy";
    const label = document.createElement("strong");
    label.textContent = candidate.title;
    const meta = document.createElement("span");
    meta.textContent = candidate.username || safeHost(candidate.url);
    copy.append(label, meta);
    const flags = document.createElement("span");
    flags.className = "candidate-flags";
    if (candidate.hasTotp) {
      flags.textContent = "TOTP";
    } else if (candidate.favorite) {
      flags.textContent = "收藏";
    }
    button.append(mark, copy, flags);
    list.append(button);
  }
  panel.append(list);
  const footer = document.createElement("p");
  footer.className = "panel-footer";
  footer.textContent = "只填充，不提交表单";
  panel.append(footer);
}

function renderMessage(panel: HTMLElement, message: string): void {
  panel.replaceChildren(createLoadingMessage(message));
}

function createLoadingMessage(message = "正在读取密码库…"): HTMLElement {
  const element = document.createElement("p");
  element.className = "panel-empty";
  element.textContent = message;
  return element;
}

function fillPageFields(credential: FillCredential): void {
  const passwordFields = [...document.querySelectorAll<HTMLInputElement>(
    'input[type="password"]:not([disabled]):not([readonly])',
  )].filter(isVisible);
  if (passwordFields.length === 0) {
    throw new Error("没有找到可填充的密码框。");
  }
  const focusedPassword = passwordFields.find(
    (field) => field === document.activeElement,
  );
  const passwordField = focusedPassword ?? passwordFields[0];
  if (!passwordField) {
    throw new Error("没有找到可填充的密码框。");
  }
  const usernameField = findUsernameField(passwordField);
  if (usernameField && credential.username) {
    setInputValue(usernameField, credential.username);
  }
  setInputValue(passwordField, credential.password);
  if (credential.totp) {
    const totpField = findTotpField(passwordField);
    if (totpField) {
      setInputValue(totpField, credential.totp);
    }
  }
}

function findUsernameField(passwordField: HTMLInputElement): HTMLInputElement | null {
  const form = passwordField.form;
  const candidates = [
    ...(form ?? document).querySelectorAll<HTMLInputElement>(
      'input[autocomplete="username"], input[autocomplete="email"], input[type="email"], input[type="text"]',
    ),
  ].filter(isVisible);
  const beforePassword = candidates.filter(
    (field) =>
      Boolean(
        passwordField.compareDocumentPosition(field) &
          Node.DOCUMENT_POSITION_PRECEDING,
      ),
  );
  return beforePassword.at(-1) ?? candidates[0] ?? null;
}

function findTotpField(passwordField: HTMLInputElement): HTMLInputElement | null {
  const scope = passwordField.form ?? document;
  const candidates = [
    ...scope.querySelectorAll<HTMLInputElement>(
      'input[autocomplete="one-time-code"], input[inputmode="numeric"], input[name*="otp" i], input[name*="code" i], input[id*="otp" i]',
    ),
  ].filter(isVisible);
  return candidates[0] ?? null;
}

function setInputValue(field: HTMLInputElement, value: string): void {
  const descriptor = Object.getOwnPropertyDescriptor(
    HTMLInputElement.prototype,
    "value",
  );
  descriptor?.set?.call(field, value);
  field.dispatchEvent(new InputEvent("input", {
    bubbles: true,
    inputType: "insertText",
    data: value,
  }));
  field.dispatchEvent(new Event("change", { bubbles: true }));
}

function asPasswordField(value: EventTarget | null): HTMLInputElement | null {
  return value instanceof HTMLInputElement &&
    value.type === "password" &&
    !value.disabled &&
    !value.readOnly &&
    isVisible(value)
    ? value
    : null;
}

function isVisible(field: HTMLElement): boolean {
  const rect = field.getBoundingClientRect();
  const style = getComputedStyle(field);
  return (
    rect.width > 8 &&
    rect.height > 8 &&
    style.visibility !== "hidden" &&
    style.display !== "none" &&
    Number(style.opacity) > 0
  );
}

function isPageAllowed(): boolean {
  return (
    location.protocol === "https:" ||
    (location.protocol === "http:" &&
      (location.hostname === "localhost" ||
        location.hostname === "127.0.0.1" ||
        location.hostname === "[::1]"))
  );
}

function positionTrigger(field: HTMLInputElement, trigger: HTMLElement): void {
  const rect = field.getBoundingClientRect();
  trigger.style.setProperty("top", `${Math.max(4, rect.top + rect.height / 2 - 18)}px`, "important");
  trigger.style.setProperty("left", `${Math.max(4, rect.right - 42)}px`, "important");
}

function positionPanel(field: HTMLInputElement, panel: HTMLElement): void {
  const rect = field.getBoundingClientRect();
  const width = Math.min(336, window.innerWidth - 24);
  const left = Math.min(
    Math.max(12, rect.left),
    Math.max(12, window.innerWidth - width - 12),
  );
  const preferredTop = rect.bottom + 8;
  const top =
    preferredTop + 380 < window.innerHeight
      ? preferredTop
      : Math.max(12, rect.top - 380);
  panel.style.setProperty("width", `${width}px`, "important");
  panel.style.setProperty("left", `${left}px`, "important");
  panel.style.setProperty("top", `${top}px`, "important");
}

function safeHost(value: string): string {
  try {
    return new URL(value).host;
  } catch {
    return "未设置网址";
  }
}

function cipherbookMark(): string {
  return `
    <svg viewBox="0 0 24 24" aria-hidden="true">
      <path d="M7 4.5h8.5A3.5 3.5 0 0 1 19 8v11.5H9A3 3 0 0 1 6 16.5v-11a1 1 0 0 1 1-1Z"/>
      <path d="M9 9h6M9 12.5h6"/>
      <circle cx="18" cy="6" r="2.2"/>
    </svg>
  `;
}

const CONTENT_CSS = `
  :host { all: initial; }
  * { box-sizing: border-box; }
  .field-trigger {
    position: fixed;
    width: 36px;
    height: 36px;
    border: 1px solid #62574f;
    border-radius: 11px;
    background: #292522;
    color: #f4eee7;
    display: grid;
    place-items: center;
    opacity: 0;
    pointer-events: none;
    transform: translateY(3px);
    transition: opacity 120ms ease-out, transform 120ms ease-out,
      background 120ms ease-out;
    box-shadow: 0 10px 28px rgb(0 0 0 / 28%);
    cursor: pointer;
  }
  .field-trigger.is-visible {
    opacity: 1;
    pointer-events: auto;
    transform: translateY(0);
  }
  .field-trigger:hover, .field-trigger:focus-visible {
    background: #3a2a1d;
    border-color: #faa251;
    outline: none;
  }
  .field-trigger svg {
    width: 20px;
    height: 20px;
    fill: none;
    stroke: currentColor;
    stroke-width: 1.7;
    stroke-linecap: round;
    stroke-linejoin: round;
  }
  .field-trigger svg circle { fill: #faa251; stroke: none; }
  .field-panel {
    position: fixed;
    max-height: 372px;
    overflow: auto;
    border: 1px solid #453e38;
    border-radius: 16px;
    background: #161310;
    color: #f4eee7;
    box-shadow: 0 20px 64px rgb(0 0 0 / 46%);
    font-family: "Segoe UI Variable", "Microsoft YaHei UI", "Microsoft YaHei",
      sans-serif;
    font-size: 13px;
    line-height: 1.4;
    padding: 10px;
  }
  .field-panel[hidden] { display: none; }
  .panel-header {
    display: flex;
    align-items: center;
    justify-content: space-between;
    padding: 4px 6px 10px;
    color: #b8aea3;
    font-size: 12px;
  }
  .panel-header strong {
    color: #f4eee7;
    font-size: 13px;
    font-weight: 650;
  }
  .panel-list { display: grid; gap: 2px; }
  .candidate {
    width: 100%;
    border: 0;
    border-left: 2px solid transparent;
    border-radius: 10px;
    background: transparent;
    color: inherit;
    display: grid;
    grid-template-columns: 34px minmax(0, 1fr) auto;
    align-items: center;
    gap: 10px;
    padding: 9px 10px 9px 8px;
    text-align: left;
    cursor: pointer;
    font: inherit;
  }
  .candidate:hover, .candidate:focus-visible {
    background: #292522;
    border-left-color: #faa251;
    outline: none;
  }
  .candidate-mark {
    width: 34px;
    height: 34px;
    border: 1px solid #453e38;
    border-radius: 10px;
    display: grid;
    place-items: center;
    background: #302b27;
    color: #faa251;
    font-weight: 700;
  }
  .candidate-copy { min-width: 0; display: grid; gap: 2px; }
  .candidate-copy strong {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    font-weight: 620;
  }
  .candidate-copy span {
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: #b8aea3;
    font-size: 12px;
  }
  .candidate-flags { color: #d9a441; font-size: 10px; font-weight: 650; }
  .panel-empty {
    margin: 0;
    padding: 24px 12px;
    color: #b8aea3;
    text-align: center;
  }
  .panel-footer {
    margin: 8px 6px 2px;
    padding-top: 9px;
    border-top: 1px solid #292522;
    color: #8f847a;
    font-size: 11px;
  }
  @media (prefers-reduced-motion: reduce) {
    .field-trigger { transition: none; }
  }
`;
