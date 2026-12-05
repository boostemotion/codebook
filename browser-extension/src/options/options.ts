import { registerPasskey } from "../auth/webauthn.js";
import type { RuntimeRequest, RuntimeResponse } from "../shared/messages.js";
import type { AppSnapshot, UnlockResult } from "../shared/state.js";
import { serverOriginPattern } from "../shared/url.js";

const ALL_SITES = [
  "https://*/*",
  "http://localhost/*",
  "http://127.0.0.1/*",
];

const app = requiredElement("app");
let snapshot: AppSnapshot | null = null;
let notice = "";
let noticeIsError = false;

void render();

async function render(): Promise<void> {
  snapshot = await request<AppSnapshot>({ type: "getState" });
  paint();
}

function paint(): void {
  if (!snapshot) {
    const loading = element("p", "options-loading", "正在读取扩展状态…");
    app.replaceChildren(loading);
    return;
  }

  const header = buildHeader();
  const sections = snapshot.configured
    ? [
        buildConnectionSection(),
        buildPreferencesSection(),
        buildFastUnlockSection(),
      ]
    : [buildSetupSection()];
  const fragment = document.createDocumentFragment();
  fragment.append(header, ...sections);
  if (notice) {
    fragment.append(
      element(
        "p",
        `notice ${noticeIsError ? "is-error" : "is-success"}`,
        notice,
      ),
    );
  }
  app.replaceChildren(fragment);
}

function buildHeader(): HTMLElement {
  const header = element("header", "options-header");
  const identity = element("div", "options-identity");
  const mark = element("div", "options-brand-mark");
  mark.innerHTML = brandMark();
  const copy = element("div");
  copy.append(
    element("h1", "", "浏览器自动填充"),
    element(
      "p",
      "",
      "直接连接你的 Cipherbook VPS。密码在扩展内解密，网站只收到你主动选择的登录项。",
    ),
  );
  identity.append(mark, copy);
  const state = element(
    "span",
    `state-chip ${snapshot?.unlocked ? "is-ready" : ""}`.trim(),
    snapshot?.unlocked ? "已解锁" : snapshot?.configured ? "已锁定" : "未配对",
  );
  header.append(identity, state);
  return header;
}

function buildSetupSection(): HTMLElement {
  const section = baseSection("连接", "配对浏览器");
  const body = section.querySelector(".section-body") as HTMLElement;
  body.append(
    element(
      "p",
      "",
      "先在已解锁的 Cipherbook 中生成一次性配对码，再填写这里的 VPS 地址和主密码。",
    ),
  );

  const form = element("form", "setup-form");
  const serverInput = createField(
    form,
    "VPS 地址",
    "url",
    "https://sync.example.com 或 https://sync.example.com:8443",
    "server-url",
  );
  const codeInput = createField(
    form,
    "配对码",
    "text",
    "ABCD-EFGH-JKLM-NPQR",
    "pairing-code",
  );
  codeInput.autocomplete = "one-time-code";
  const masterInput = createField(
    form,
    "同步主密码",
    "password",
    "只在本机用于解开 VPS 密钥信封",
    "master-password",
  );
  masterInput.autocomplete = "current-password";

  const actions = element("div", "form-actions");
  const submit = button("配对这台浏览器", "primary-action", undefined, "submit");
  actions.append(submit);
  form.append(actions);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    clearNotice();
    const serverUrl = serverInput.value.trim();
    const pairingCode = codeInput.value.trim();
    const masterPassword = masterInput.value;
    if (!serverUrl || !pairingCode || !masterPassword) {
      showNotice("请填写 VPS 地址、配对码和同步主密码。", true);
      return;
    }
    setBusy(form, true, submit, "正在配对…");
    try {
      const granted = await chrome.permissions.request({
        origins: [serverOriginPattern(serverUrl)],
      });
      if (!granted) {
        throw new Error("需要允许扩展访问该 VPS 地址才能配对。");
      }
      snapshot = await request<AppSnapshot>({
        type: "pair",
        input: {
          serverUrl,
          pairingCode,
          password: masterPassword,
          deviceName: browserDeviceName(),
        },
      });
      masterInput.value = "";
      showNotice("配对完成。扩展现在只拥有读取密码库的权限。", false);
      paint();
    } catch (error) {
      setBusy(form, false, submit, "配对这台浏览器");
      showNotice(messageOf(error), true);
    }
  });

  body.append(form);
  return section;
}

function buildConnectionSection(): HTMLElement {
  const section = baseSection("连接", "VPS 与浏览器设备");
  const body = section.querySelector(".section-body") as HTMLElement;
  const ledger = element("div", "info-ledger");
  ledger.append(
    infoRow("VPS", snapshot?.account?.serverUrl ?? ""),
    infoRow("设备", snapshot?.account?.deviceName ?? "Chrome Extension"),
    infoRow("权限", "只读：下载并解密密码库"),
  );
  if (snapshot?.itemCount !== undefined) {
    ledger.append(infoRow("条目", `${snapshot.itemCount} 个可用登录项`));
  }
  body.append(ledger);

  if (!snapshot?.unlocked) {
    const form = element("form", "unlock-form");
    const input = createField(
      form,
      "主密码",
      "password",
      "输入同步主密码",
      "unlock-password",
    );
    input.autocomplete = "current-password";
    const unlock = button("解锁", "primary-action", undefined, "submit");
    const actions = element("div", "form-actions");
    actions.append(unlock);
    form.append(actions);
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      if (!input.value) {
        return;
      }
      clearNotice();
      setBusy(form, true, unlock, "正在解锁…");
      try {
        await request<UnlockResult>({
          type: "unlockPassword",
          password: input.value,
        });
        input.value = "";
        await render();
      } catch (error) {
        setBusy(form, false, unlock, "解锁");
        showNotice(messageOf(error), true);
      }
    });
    body.append(form);
  }

  const actions = element("div", "button-row");
  actions.append(
    textAction("立即同步", async () => {
      clearNotice();
      try {
        snapshot = await request<AppSnapshot>({ type: "refreshVault" });
        showNotice("密码库已更新。", false);
        paint();
      } catch (error) {
        showNotice(messageOf(error), true);
      }
    }, !snapshot?.unlocked),
    textAction("锁定", async () => {
      clearNotice();
      await request({ type: "lock" });
      await render();
    }, !snapshot?.unlocked),
    textAction("移除本机配对", async () => {
      if (!window.confirm("移除后需要重新配对才能使用扩展。VPS 上的设备记录仍需在应用中撤销。")) {
        return;
      }
      await request({ type: "forgetPairing" });
      clearNotice();
      await render();
    }, false, "danger-action"),
  );
  body.append(actions);
  return section;
}

function buildPreferencesSection(): HTMLElement {
  const section = baseSection("偏好", "填写与锁定");
  const body = section.querySelector(".section-body") as HTMLElement;

  const autoLock = element("div", "setting-row");
  const autoLockCopy = element("div", "setting-copy");
  autoLockCopy.append(
    element("strong", "", "自动锁定"),
    element("span", "", "闲置一段时间后清除浏览器内的解密会话。"),
  );
  const select = document.createElement("select");
  for (const minutes of [1, 2, 5, 10, 15, 30, 60]) {
    const option = document.createElement("option");
    option.value = `${minutes}`;
    option.textContent = `${minutes} 分钟`;
    option.selected = snapshot?.settings.autoLockMinutes === minutes;
    select.append(option);
  }
  select.addEventListener("change", async () => {
    clearNotice();
    snapshot = await request<AppSnapshot>({
      type: "saveSettings",
      settings: { autoLockMinutes: Number(select.value) },
    });
    showNotice("自动锁定时间已保存。", false);
    paint();
  });
  autoLock.append(autoLockCopy, select);

  const fieldButton = element("div", "setting-row");
  const fieldCopy = element("div", "setting-copy");
  fieldCopy.append(
    element("strong", "", "在网页密码框旁显示 Cipherbook"),
    element("span", "", "需要允许扩展读取 HTTPS 网站中的登录表单。关闭后会移除该权限。"),
  );
  const toggle = button(
    "",
    "switch",
    async () => {
      clearNotice();
      const enable = !(snapshot?.settings.showFieldButton ?? false);
      try {
        if (enable) {
          const granted = await chrome.permissions.request({ origins: ALL_SITES });
          if (!granted) {
            throw new Error("未授予网站访问权限，密码框旁的入口保持关闭。");
          }
        } else {
          await chrome.permissions.remove({ origins: ALL_SITES });
          const serverUrl = snapshot?.account?.serverUrl;
          if (serverUrl) {
            await ensureServerPermission(serverUrl);
          }
        }
        snapshot = await request<AppSnapshot>({
          type: "saveSettings",
          settings: { showFieldButton: enable },
        });
        showNotice(enable ? "网页密码框入口已开启。" : "网页密码框入口已关闭。", false);
        paint();
      } catch (error) {
        showNotice(messageOf(error), true);
      }
    },
  );
  toggle.setAttribute("role", "switch");
  toggle.setAttribute(
    "aria-checked",
    snapshot?.settings.showFieldButton ? "true" : "false",
  );
  toggle.setAttribute("aria-label", "在网页密码框旁显示 Cipherbook");
  fieldButton.append(fieldCopy, toggle);
  body.append(autoLock, fieldButton);
  return section;
}

function buildFastUnlockSection(): HTMLElement {
  const section = baseSection("快速解锁", "Windows Hello / Touch ID");
  const body = section.querySelector(".section-body") as HTMLElement;
  const state = element("div", "passkey-state");
  const copy = element("div");
  copy.append(
    element(
      "strong",
      "",
      snapshot?.fastUnlock.enabled
        ? "本机快速解锁已启用"
        : snapshot?.fastUnlock.rpId
          ? "旧快速解锁需要重新绑定"
          : "使用主密码解锁",
    ),
    element(
      "span",
      "",
      snapshot?.fastUnlock.rpId && !snapshot.fastUnlock.enabled
        ? "旧版本记录与当前扩展来源不匹配。请重新启用一次，主密码无需上传。"
        : "验证只解开本机缓存的设备令牌和同步密钥，不上传指纹或主密码。",
    ),
  );
  state.append(copy);
  body.append(state);

  const actions = element("div", "button-row");
  if (snapshot?.fastUnlock.enabled) {
    actions.append(
      textAction("关闭快速解锁", async () => {
        clearNotice();
        try {
          snapshot = await request<AppSnapshot>({ type: "removeFastUnlock" });
          showNotice("本机快速解锁缓存已删除。", false);
          paint();
        } catch (error) {
          showNotice(messageOf(error), true);
        }
      }, false, "danger-action"),
    );
  } else {
    actions.append(
      textAction("启用 Windows Hello / 指纹", async () => {
        clearNotice();
        if (!snapshot?.unlocked || !snapshot.account) {
          showNotice("请先输入主密码解锁。", true);
          return;
        }
        try {
          await ensureServerPermission(snapshot.account.serverUrl);
          const setup = await request<{ rpId: string }>({
            type: "getFastUnlockSetup",
          });
          const passkey = await registerPasskey(
            snapshot.account.accountId,
            setup.rpId,
          );
          snapshot = await request<AppSnapshot>({
            type: "saveFastUnlock",
            credentialId: passkey.credentialId,
            rpId: setup.rpId,
            prfSalt: passkey.prfSalt,
            prfOutput: passkey.prfOutput,
          });
          showNotice("快速解锁已启用。下次点击扩展即可使用系统验证。", false);
          paint();
        } catch (error) {
          showNotice(messageOf(error), true);
        }
      }, !snapshot?.unlocked),
    );
  }
  body.append(actions);
  return section;
}

function baseSection(label: string, title: string): HTMLElement {
  const section = element("section", "options-section");
  section.append(
    element("div", "section-label", label),
  );
  const body = element("div", "section-body");
  body.append(element("h2", "", title));
  section.append(body);
  return section;
}

function infoRow(label: string, value: string): HTMLElement {
  const row = element("div", "info-row");
  row.append(element("span", "", label), element("span", "", value));
  return row;
}

function createField(
  form: HTMLElement,
  labelText: string,
  type: "text" | "url" | "password",
  placeholder: string,
  id: string,
): HTMLInputElement {
  const field = element("label", "form-field");
  const label = element("span", "field-label", labelText);
  const input = document.createElement("input");
  input.type = type;
  input.placeholder = placeholder;
  input.id = id;
  input.required = true;
  field.append(label, input);
  form.append(field);
  return input;
}

function textAction(
  label: string,
  action: () => void | Promise<void>,
  disabled = false,
  className = "secondary-action",
): HTMLButtonElement {
  const value = button(label, className, () => void action());
  value.disabled = disabled;
  return value;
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
  if (label) {
    value.textContent = label;
  }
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

async function ensureServerPermission(serverUrl: string): Promise<void> {
  const origins = [serverOriginPattern(serverUrl)];
  if (await chrome.permissions.contains({ origins })) {
    return;
  }
  const granted = await chrome.permissions.request({ origins });
  if (!granted) {
    throw new Error("需要允许扩展访问 VPS 才能使用系统验证。");
  }
}

function setBusy(
  form: HTMLElement,
  busy: boolean,
  action: HTMLButtonElement,
  label: string,
): void {
  form.toggleAttribute("aria-busy", busy);
  action.disabled = busy;
  action.textContent = label;
}

function showNotice(message: string, isError: boolean): void {
  notice = message;
  noticeIsError = isError;
  app.querySelector(".notice")?.remove();
  app.append(
    element(
      "p",
      `notice ${isError ? "is-error" : "is-success"}`,
      message,
    ),
  );
}

function clearNotice(): void {
  notice = "";
  noticeIsError = false;
  app.querySelector(".notice")?.remove();
}

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : "操作失败，请重试。";
}

function browserDeviceName(): string {
  const browser = navigator.userAgent.includes("Edg/")
    ? "Edge"
    : navigator.userAgent.includes("Chrome/")
      ? "Chrome"
      : "Chromium";
  return `Cipherbook ${browser} Extension`;
}

function brandMark(): string {
  return `
    <svg viewBox="0 0 28 28" aria-hidden="true">
      <path d="M8 4.8h9.7A4.3 4.3 0 0 1 22 9.1v14.1H10.8A4.8 4.8 0 0 1 6 18.4V6.8a2 2 0 0 1 2-2Z"/>
      <path d="M10.7 10.6h7M10.7 14.5h7"/>
      <circle cx="21" cy="6.2" r="2.5"/>
    </svg>
  `;
}
