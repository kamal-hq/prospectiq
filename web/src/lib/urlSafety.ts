/**
 * Validate untrusted external URLs (scraped websites, social links, CI run URLs)
 * before rendering `<a href>` or calling `window.open()` to block `javascript:`,
 * `data:`, `vbscript:`, and other dangerous URI schemes.
 */
export function safeExternalUrl(
  raw: string | null | undefined,
  options?: { httpsOnly?: boolean; allowedHosts?: readonly string[] },
): string | null {
  if (!raw || typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed || trimmed.length > 2048) return null;

  try {
    const parsed = new URL(trimmed);
    const allowedProtocols = options?.httpsOnly ? ["https:"] : ["https:", "http:"];
    if (!allowedProtocols.includes(parsed.protocol)) {
      return null;
    }
    if (!parsed.hostname) {
      return null;
    }
    if (options?.allowedHosts && options.allowedHosts.length > 0) {
      const host = parsed.hostname.toLowerCase();
      const matched = options.allowedHosts.some(
        (allowed) => host === allowed || host.endsWith(`.${allowed}`),
      );
      if (!matched) {
        return null;
      }
    }
    return parsed.toString();
  } catch {
    return null;
  }
}
