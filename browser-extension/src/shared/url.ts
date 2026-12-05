export function normalizeServerUrl(value: string): URL {
  let url: URL;
  try {
    url = new URL(value.trim());
  } catch {
    throw new Error("VPS 地址格式无效。");
  }
  if (url.username || url.password || url.search || url.hash) {
    throw new Error("VPS 地址不能包含账号、查询参数或片段。");
  }
  if (url.pathname !== "/" && url.pathname !== "") {
    throw new Error("VPS 地址暂不支持子路径。");
  }
  if (
    url.protocol !== "https:" &&
    !(
      url.protocol === "http:" &&
      (url.hostname === "localhost" ||
        url.hostname === "127.0.0.1" ||
        url.hostname === "::1")
    )
  ) {
    throw new Error("VPS 必须使用 HTTPS；本地开发仅允许 localhost。");
  }
  url.pathname = "/";
  return url;
}

export function serverOriginPattern(serverUrl: string): string {
  const url = normalizeServerUrl(serverUrl);
  // Chrome match patterns cannot contain ports. Granting the host also covers
  // VPS deployments such as https://sync.example.com:8443.
  return `${url.protocol}//${url.hostname}/*`;
}

export function topLevelOrigin(value: string): string | null {
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" && url.protocol !== "http:") {
      return null;
    }
    return url.origin;
  } catch {
    return null;
  }
}

export function isFillableOrigin(origin: string): boolean {
  try {
    const url = new URL(origin);
    if (url.protocol === "https:") {
      return true;
    }
    return (
      url.protocol === "http:" &&
      (url.hostname === "localhost" ||
        url.hostname === "127.0.0.1" ||
        url.hostname === "[::1]")
    );
  } catch {
    return false;
  }
}

export function itemMatchesOrigin(itemUrl: string, origin: string): boolean {
  const item = parseWebsite(itemUrl);
  const page = parseWebsite(origin);
  if (!item || !page) {
    return false;
  }
  return (
    item.hostname === page.hostname &&
    (item.port === page.port || item.port === "") &&
    (item.protocol === page.protocol || item.protocol === "http:")
  );
}

interface Website {
  protocol: string;
  hostname: string;
  port: string;
}

function parseWebsite(value: string): Website | null {
  const trimmed = value.trim();
  if (!trimmed) {
    return null;
  }
  for (const candidate of websiteCandidates(trimmed)) {
    try {
      const url = new URL(candidate);
      if (url.protocol !== "https:" && url.protocol !== "http:") {
        continue;
      }
      const hostname = url.hostname.toLowerCase().replace(/\.$/, "");
      if (!hostname) {
        continue;
      }
      return {
        protocol: url.protocol,
        hostname: hostname.startsWith("www.") ? hostname.slice(4) : hostname,
        port: normalizedPort(url, originalPort(trimmed)),
      };
    } catch {
      // Try the next supported input form.
    }
  }
  return null;
}

function websiteCandidates(value: string): string[] {
  const candidates = [value];
  if (/^[a-z][a-z\d+.-]*:\/\//i.test(value)) {
    return candidates;
  }
  if (/^(localhost|127\.0\.0\.1|\[::1\])(?::|\/|$)/i.test(value)) {
    candidates.push(`http://${value}`);
    candidates.push(`https://${value}`);
    return candidates;
  }
  candidates.push(`https://${value}`);
  candidates.push(`http://${value}`);
  return candidates;
}

function originalPort(value: string): string | null {
  const match = value.match(/^[a-z][a-z\d+.-]*:\/\/(?:\[[^\]]+\]|[^/?#:]+):(\d+)(?:[/?#]|$)/i);
  return match?.[1] ?? null;
}

function normalizedPort(url: URL, explicit: string | null): string {
  return explicit ?? (url.protocol === "https:" ? "443" : "");
}

export function usesExtensionWebAuthnOrigin(
  storedRpId: string | undefined,
  extensionUrl: string,
): boolean {
  if (!storedRpId) {
    return false;
  }
  try {
    return storedRpId === new URL(extensionUrl).hostname;
  } catch {
    return false;
  }
}
