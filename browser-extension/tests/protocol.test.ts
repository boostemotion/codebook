import { describe, expect, it } from "vitest";
import { assertHeadTransition } from "../src/shared/protocol.js";

describe("vault head transitions", () => {
  it("allows a newer revision or the exact same head", () => {
    expect(() =>
      assertHeadTransition(
        { revision: 7, hash: "abc" },
        { revision: 8, hash: "def" },
      ),
    ).not.toThrow();
    expect(() =>
      assertHeadTransition(
        { revision: 7, hash: "abc" },
        { revision: 7, hash: "abc" },
      ),
    ).not.toThrow();
  });

  it("rejects rollback and same-revision rewrites", () => {
    expect(() =>
      assertHeadTransition(
        { revision: 7, hash: "abc" },
        { revision: 6, hash: "abc" },
      ),
    ).toThrow("回退");
    expect(() =>
      assertHeadTransition(
        { revision: 7, hash: "abc" },
        { revision: 7, hash: "def" },
      ),
    ).toThrow("改写");
  });
});
