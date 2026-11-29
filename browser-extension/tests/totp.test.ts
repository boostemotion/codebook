import { describe, expect, it } from "vitest";
import { generateTotp } from "../src/crypto/totp.js";

describe("TOTP", () => {
  it("matches the RFC 6238 SHA-1 vector", async () => {
    const secret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
    await expect(
      generateTotp(
        `otpauth://totp/Test?secret=${secret}&digits=8&period=30&algorithm=SHA1`,
        59_000,
      ),
    ).resolves.toBe("94287082");
  });

  it("rejects invalid base32", async () => {
    await expect(generateTotp("not-valid-!")).rejects.toThrow("Base32");
  });
});
