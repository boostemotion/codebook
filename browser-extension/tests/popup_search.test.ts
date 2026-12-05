// @vitest-environment happy-dom
// Regression coverage for focus and stale responses while filtering credentials.

import { beforeEach, describe, expect, it, vi } from "vitest";

type RuntimeMessage = {
  type: string;
  query?: string;
};

const candidates = [
  {
    id: "github",
    title: "GitHub",
    username: "octocat",
    url: "https://example.com/login",
    favorite: false,
    exactOrigin: true,
    hasTotp: false,
  },
  {
    id: "gitlab",
    title: "GitLab",
    username: "octocat",
    url: "https://example.com/login",
    favorite: false,
    exactOrigin: true,
    hasTotp: false,
  },
  {
    id: "mail",
    title: "Mail",
    username: "octocat",
    url: "https://example.com/login",
    favorite: false,
    exactOrigin: true,
    hasTotp: false,
  },
];

const snapshot = {
  configured: true,
  unlocked: true,
  account: {
    serverUrl: "https://sync.example.com",
    accountId: "account",
    deviceId: "device",
    deviceName: "Browser",
  },
  settings: { autoLockMinutes: 10, showFieldButton: false },
  fastUnlock: { enabled: false },
  itemCount: candidates.length,
};

describe("popup search", () => {
  beforeEach(() => {
    vi.resetModules();
    document.body.innerHTML = '<main id="app"></main>';

    const sendMessage = vi.fn(async (request: RuntimeMessage) => {
      if (request.type === "getState" || request.type === "refreshVault") {
        return { ok: true, data: snapshot };
      }
      if (request.type === "listCredentials") {
        const query = (request.query ?? "").toLocaleLowerCase();
        const local = candidates.filter((candidate) =>
          (query.length === 0 && candidate.exactOrigin) ||
          (query.length > 0 &&
            [candidate.title, candidate.username, candidate.url].some((value) =>
              value.toLocaleLowerCase().includes(query),
            )),
        );
        await new Promise((resolve) => {
          setTimeout(resolve, query.length === 1 ? 80 : 5);
        });
        return {
          ok: true,
          data: local,
        };
      }
      return { ok: true, data: null };
    });

    Object.defineProperty(globalThis, "chrome", {
      configurable: true,
      value: {
        runtime: {
          sendMessage,
          openOptionsPage: vi.fn(),
        },
        tabs: {
          query: vi.fn(async () => [
            { url: "https://example.com/login?next=%2Fsettings" },
          ]),
        },
      },
    });
  });

  it('does not mix other sites into an unfiltered current-site list', async () => {
    await import('../src/popup/popup.js');
    await vi.waitFor(() => {
      expect(document.querySelector('.search-field input')).not.toBeNull();
    });

    expect(document.querySelectorAll('.credential-row')).toHaveLength(3);
    expect(document.querySelector('.result-label')).toBeNull();
  });

  it("keeps search focus and ignores stale results while typing", async () => {
    await import("../src/popup/popup.js");
    await vi.waitFor(() => {
      expect(document.querySelector(".search-field input")).not.toBeNull();
    });

    const input = document.querySelector<HTMLInputElement>(
      ".search-field input",
    );
    if (!input) {
      throw new Error("Search input was not rendered.");
    }

    input.focus();
    input.value = "g";
    input.dispatchEvent(new Event("input", { bubbles: true }));
    input.value = "github";
    input.dispatchEvent(new Event("input", { bubbles: true }));

    await new Promise((resolve) => setTimeout(resolve, 120));

    expect(document.querySelector('.result-label')).toBeNull();
    expect(document.activeElement).toBe(input);
    expect(input.value).toBe("github");
    expect(input.selectionStart).toBe(6);
    expect(
      [...document.querySelectorAll(".credential-row strong")].map(
        (element) => element.textContent,
      ),
    ).toEqual(["GitHub"]);
  });
});
