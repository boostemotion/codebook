import type {
  RuntimeRequest,
  RuntimeResponse,
} from "../shared/messages.js";
import type {
  AppSnapshot,
  UnlockResult,
} from "../shared/state.js";
import type {
  CredentialSummary,
  FillCredential,
} from "../shared/protocol.js";
import { topLevelOrigin } from "../shared/url.js";

const app = requiredElement("app");
let snapshot: AppSnapshot | null = null;
let activeOrigin = "";
let query = "";
let candidates: CredentialSummary[] = [];
let notice = "";
let candidateList: HTMLElement | null = null;
let vaultContent: HTMLElement | null = null;
let searchGeneration = 0;

void render(true);

async function render(refreshVault = false): Promise<void> {
  snapshot = await request<AppSnapshot>({ type: "getState" });
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  activeOrigin = topLevelOrigin(tabs[0]?.url ?? "") ?? "";
  if (refreshVault && snapshot.unlocked && snapshot.configured) {
    try {
      snapshot = await request<AppSnapshot>({ type: "refreshVault" });
      notice = "";
    } catch (error) {
      notice = messageOf(error);
    }
  }
  if (snapshot.unlocked && snapshot.configured && activeOrigin) {
    try {
      candidates = await request<CredentialSummary[]>({
        type: "listCredentials",
        origin: activeOrigin,
        query: "",
      });
    } catch (error) {
      candidates = [];
      notice = messageOf(error);
      snapshot = await request<AppSnapshot>({ type: "getState" });
    }
  }
  paint();
}

function paint(): void {
  searchGeneration += 1;
  candidateList = null;
  vaultContent = null;
  if (!snapshot) {
    app.replaceChildren(loadingShell());
    return;
  }
  if (!snapshot.configured) {
    paintSetup();
    return;
  }
  if (!snapshot.unlocked) {
    paintLocked();
    return;
  }
  paintVault();
}

function paintSetup(): void {
  const shell = baseShell("尚未连接 VPS", "未配置");
  const intro = element("section", "setup-intro");
  const mark = element("div", "setup-mark");
  mark.innerHTML = lockMark();
  const copy = element("div", "setup-copy");
  const title = element("h2", "", "先连接你的 VPS");
  const body = element(
    "p",
    "",
    "配对后会直接读取 VPS 上的加密密码库，不需要 Cipherbook 桌面端保持运行。",
  );
  copy.append(title, body);
  intro.append(mark, copy);
  const action = button("打开设置并配对", "primary-action", () => {
    void chrome.runtime.openOptionsPage();
  });
  shell.content.append(intro, action);
  app.replaceChildren(shell.root);
}

function paintLocked(): void {
  const shell = baseShell(snapshot?.account?.deviceName ?? "Cipherbook", "已锁定");
  const form = element("form", "unlock-form");
  const label = element("label", "field-label", "主密码");
  const input = document.createElement("input");
  input.type = "password";
  input.autocomplete = "current-password";
  input.placeholder = "输入主密码";
  input.required = true;
  const submit = button("解锁密码库", "primary-action", undefined, "submit");
  form.append(label, input, submit);
  form.addEventListener("submit", async (event) => {
    event.preventDefault();
    if (!input.value) {
      return;
    }
    setBusy(form, submit, true, "正在解锁…");
    try {
      await request<UnlockResult>({
        type: "unlockPassword",
        password: input.value,
      });
      input.value = "";
      notice = "";
      await render(true);
    } catch (error) {
      notice = messageOf(error);
      setBusy(form, submit, false, "解锁密码库");
      paintNotice(shell.content);
    }
  });
  shell.content.append(form);
  if (snapshot?.fastUnlock.enabled) {
    const fast = button("使用 Windows Hello / 指纹", "secondary-action", () => {
      void openPasskeyUnlock();
    });
    fast.title = "使用系统验证解锁";
    shell.content.append(fast);
  }
  paintNotice(shell.content);
  app.replaceChildren(shell.root);
}

function paintVault(): void {
  const shell = baseShell("Cipherbook", `${snapshot?.itemCount ?? 0} 个账号`);
  vaultContent = shell.content;
  const search = element("label", "search-field");
  search.innerHTML = searchMark();
  const input = document.createElement("input");
  input.type = "search";
  input.placeholder = "搜索网站、账号或标题";
  input.value = query;
  input.autocomplete = "off";
  input.addEventListener("input", () => {
    query = input.value;
    void refreshCandidates();
  });
  search.append(input);
  shell.content.append(search);

  if (!activeOrigin) {
    shell.content.append(
      messageBlock("当前页面不支持自动填充。打开普通网站后可搜索登录项。"),
    );
  }

  const list = element("div", "credential-list");
  candidateList = list;
  paintCandidates();
  shell.content.append(list);
  paintNotice(shell.content);

  shell.footer.replaceChildren(
    textButton("设置", () => void chrome.runtime.openOptionsPage()),
    textButton("锁定", async () => {
      await request({ type: "lock" });
      await render(true);
    }),
  );
  app.replaceChildren(shell.root);
}

function paintCandidates(): void {
  const list = candidateList;
  if (!list) {
    return;
  }
  list.replaceChildren();
  if (candidates.length === 0) {
    const empty = element("div", "empty-state");
    const title = element("strong", "", "当前网站没有匹配项");
    const body = element(
      "p",
      "",
      "确认密码条目的网址与当前网站一致，或在设置中检查同步状态。",
    );
    empty.append(title, body);
    list.append(empty);
  } else {
    const exact = candidates.filter((candidate) => candidate.exactOrigin);
    const other = candidates.filter((candidate) => !candidate.exactOrigin);
    if (exact.length > 0 && other.length > 0) {
      list.append(resultSection('当前网站', exact));
      if (query.trim()) {
        list.append(resultSection('搜索结果', other));
      }
    } else if (exact.length > 0) {
      for (const candidate of exact) list.append(candidateRow(candidate));
    } else {
      list.append(messageBlock('其他网站的登录项', 'result-label'));
      for (const candidate of other) list.append(candidateRow(candidate));
    }
  }
}

function resultSection(
  label: string,
  items: CredentialSummary[],
): HTMLElement {
  const section = element('section', 'result-section');
  section.append(messageBlock(label, 'result-label'));
  for (const candidate of items) section.append(candidateRow(candidate));
  return section;
}

function candidateRow(candidate: CredentialSummary): HTMLElement {
  const row = document.createElement("button");
  row.type = "button";
  row.className = `credential-row${candidate.exactOrigin ? " is-exact" : ""}`;
  const mark = element(
    "span",
    "credential-mark",
    candidate.title.slice(0, 1).toLocaleUpperCase(),
  );
  const copy = element("span", "credential-copy");
  const title = element("strong", "", candidate.title);
  const meta = element(
    "span",
    "",
    candidate.username || safeHost(candidate.url),
  );
  copy.append(title, meta);
  const flags = element("span", "credential-flags");
  flags.textContent = candidate.hasTotp
    ? "TOTP"
    : candidate.favorite
      ? "收藏"
      : "填充";
  row.append(mark, copy, flags);
  row.addEventListener("click", async () => {
    row.classList.add("is-filling");
    try {
      await request<FillCredential>({
        type: "requestFill",
        itemId: candidate.id,
        allowMismatchedOrigin: !candidate.exactOrigin,
      });
      notice = candidate.exactOrigin
        ? "已填充，不会自动提交表单。"
        : "网址不同，已按你的选择填充。";
    } catch (error) {
      notice = messageOf(error);
    }
    paint();
  });
  return row;
}

async function refreshCandidates(): Promise<void> {
  const requestGeneration = ++searchGeneration;
  if (!snapshot?.unlocked || !activeOrigin) {
    candidates = [];
    notice = "";
    paintCandidates();
    if (vaultContent) {
      paintNotice(vaultContent);
    }
    return;
  }
  try {
    const updated = await request<CredentialSummary[]>({
      type: "listCredentials",
      origin: activeOrigin,
      query,
    });
    if (requestGeneration !== searchGeneration) {
      return;
    }
    candidates = updated;
    notice = "";
  } catch (error) {
    if (requestGeneration !== searchGeneration) {
      return;
    }
    candidates = [];
    notice = messageOf(error);
  }
  paintCandidates();
  if (vaultContent) {
    paintNotice(vaultContent);
  }
}

async function openPasskeyUnlock(): Promise<void> {
  await request({
    type: "openUnlockPage",
    mode: "passkey",
  });
  window.close();
}

function baseShell(status: string, meta: string): {
  root: HTMLElement;
  content: HTMLElement;
  footer: HTMLElement;
} {
  const root = element("div", "popup-shell");
  const header = element("header", "popup-header");
  const brand = element("div", "brand");
  brand.innerHTML = brandMark();
  const brandCopy = element("div", "brand-copy");
  brandCopy.append(
    element("strong", "", "Cipherbook"),
    element("span", "", status),
  );
  header.append(brand, brandCopy);
  header.append(element("span", "header-state", meta));
  const content = element("div", "popup-content");
  const footer = element("footer", "popup-footer");
  root.append(header, content, footer);
  return { root, content, footer };
}

function paintNotice(parent: HTMLElement): void {
  const existing = parent.querySelector(".notice");
  existing?.remove();
  if (!notice) {
    return;
  }
  parent.append(messageBlock(notice, "notice"));
}

function messageBlock(message: string, className = ""): HTMLElement {
  const block = element("p", `message-block ${className}`.trim(), message);
  return block;
}

function loadingShell(): HTMLElement {
  const root = element("div", "loading-shell");
  root.innerHTML = brandMark();
  root.append(element("p", "", "正在读取 Cipherbook…"));
  return root;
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

function textButton(label: string, onClick: () => void): HTMLButtonElement {
  const value = button(label, "text-button", onClick);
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

function setBusy(
  form: HTMLElement,
  buttonElement: HTMLButtonElement,
  busy: boolean,
  label: string,
): void {
  form.toggleAttribute("aria-busy", busy);
  buttonElement.disabled = busy;
  buttonElement.textContent = label;
}

function safeHost(value: string): string {
  try {
    return new URL(value).host;
  } catch {
    return "未设置网址";
  }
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

function lockMark(): string {
  return `
    <svg viewBox="0 0 32 32" aria-hidden="true">
      <rect x="7" y="14" width="18" height="13" rx="4"/>
      <path d="M11 14v-3.2a5 5 0 0 1 10 0V14"/>
      <path d="M16 19v3.5"/>
    </svg>
  `;
}

function searchMark(): string {
  return `
    <svg viewBox="0 0 20 20" aria-hidden="true">
      <circle cx="8.5" cy="8.5" r="4.8"/>
      <path d="m12.2 12.2 4 4"/>
    </svg>
  `;
}
