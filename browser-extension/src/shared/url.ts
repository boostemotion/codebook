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
  const itemOrigin = topLevelOrigin(itemUrl);
  return itemOrigin !== null && itemOrigin === origin;
}
