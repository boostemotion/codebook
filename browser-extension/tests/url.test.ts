import { describe, expect, it } from "vitest";
import {
  isFillableOrigin,
  itemMatchesOrigin,
  normalizeServerUrl,
  serverOriginPattern,
  topLevelOrigin,
} from "../src/shared/url.js";

describe("server URL validation", () => {
  it("accepts HTTPS endpoints and loopback development HTTP", () => {
    expect(normalizeServerUrl("https://sync.example.com:8443").origin).toBe(
      "https://sync.example.com:8443",
    );
    expect(normalizeServerUrl("http://localhost:8787").origin).toBe(
      "http://localhost:8787",
    );
    expect(normalizeServerUrl("http://127.0.0.1:8787").origin).toBe(
      "http://127.0.0.1:8787",
    );
    expect(serverOriginPattern("https://sync.example.com:8443")).toBe(
      "https://sync.example.com/*",
    );
  });

  it("rejects public HTTP, credentials, and subpaths", () => {
    expect(() => normalizeServerUrl("http://sync.example.com")).toThrow();
    expect(() =>
      normalizeServerUrl("https://user:pass@sync.example.com"),
    ).toThrow();
    expect(() =>
      normalizeServerUrl("https://sync.example.com/cipherbook"),
    ).toThrow();
  });
});

describe("origin matching", () => {
  it("requires a real hostname boundary", () => {
    expect(
      itemMatchesOrigin("https://example.com/login", "https://example.com"),
    ).toBe(true);
    expect(itemMatchesOrigin("https://login.example.com", "https://example.com"))
      .toBe(false);
    expect(itemMatchesOrigin("https://example.com:8443", "https://example.com"))
      .toBe(false);
  });

  it("keeps separately hosted control panels isolated", () => {
    const xuiOrigin = "https://xui.example.net:8443";
    const secondPanelOrigin = "https://sgxui.example.net";

    expect(
      itemMatchesOrigin(
        "https://xui.example.net:8443/my_panel_x9/",
        xuiOrigin,
      ),
    ).toBe(true);
    expect(
      itemMatchesOrigin(
        "https://xui.example.net:8443/my_panel_x9/",
        secondPanelOrigin,
      ),
    ).toBe(false);
    expect(
      itemMatchesOrigin(
        "https://sgxui.example.net/80ab17f40505/",
        xuiOrigin,
      ),
    ).toBe(false);
    expect(
      itemMatchesOrigin(
        "https://sgxui.example.net/80ab17f40505/",
        secondPanelOrigin,
      ),
    ).toBe(true);
  });

  it("only exposes fill candidates on HTTPS or loopback HTTP", () => {
    expect(isFillableOrigin("https://example.com")).toBe(true);
    expect(isFillableOrigin("http://localhost:3000")).toBe(true);
    expect(isFillableOrigin("http://127.0.0.1:8787")).toBe(true);
    expect(isFillableOrigin("http://example.com")).toBe(false);
    expect(isFillableOrigin(topLevelOrigin("about:blank") ?? "")).toBe(false);
  });
});
