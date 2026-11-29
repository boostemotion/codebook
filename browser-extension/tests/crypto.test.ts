import { describe, expect, it } from "vitest";
import {
  decryptVaultRevision,
  decryptSecret,
  encryptSecret,
  keyEnvelopeAad,
  openEnvelope,
  vaultDocumentAad,
} from "../src/crypto/crypto.js";
import {
  base64ToBytes,
  bytesToBase64,
  decodeUtf8,
  encodeUtf8,
  fromHex,
  toHex,
} from "../src/shared/bytes.js";
import {
  parseApiCipherPayload,
  type KeyEnvelope,
  type RemoteVaultDocument,
} from "../src/shared/protocol.js";
import wireVector from "../../test/fixtures/remote_sync_wire_vector.json";

describe("secret encryption", () => {
  it("round-trips XChaCha20-Poly1305 with the bound AAD", async () => {
    const key = new Uint8Array(32).fill(7);
    const plaintext = encodeUtf8("device-token-for-tests");
    const payload = await encryptSecret(
      plaintext,
      key,
      "cipherbook:test:v1",
    );

    await expect(
      decryptSecret(
        parseApiCipherPayload(payload),
        key,
        "cipherbook:test:v1",
      ),
    ).resolves.toEqual(plaintext);
    await expect(
      decryptSecret(
        parseApiCipherPayload(payload),
        key,
        "cipherbook:test:v2",
      ),
    ).rejects.toThrow();
  });

  it("binds key envelope fields in protocol order", () => {
    const envelope: KeyEnvelope = {
      algorithm: "argon2id",
      memoryKiB: 65536,
      iterations: 3,
      parallelism: 1,
      salt: "c2FsdA==",
      wrappedSyncDek: "d3JhcHBlZA==",
      keyGeneration: 1,
      envelopeRevision: 1,
    };
    expect(keyEnvelopeAad(envelope)).toBe(
      "38:cipherbook:remote-sync-key-envelope:v1|8:argon2id|5:65536|1:3|1:1|8:c2FsdA==|1:1|1:1",
    );
  });

  it("opens the shared Dart and browser wire-format vector", async () => {
    const wrappedSyncDek = {
      nonce: bytesToBase64(fromHex(
        wireVector.keyEnvelope.wrappedSyncDek.nonceHex,
      )),
      cipherText: bytesToBase64(fromHex(
        wireVector.keyEnvelope.wrappedSyncDek.cipherTextHex,
      )),
      mac: bytesToBase64(fromHex(
        wireVector.keyEnvelope.wrappedSyncDek.macHex,
      )),
    };
    const envelope: KeyEnvelope = {
      algorithm: "argon2id",
      memoryKiB: wireVector.keyEnvelope.memoryKiB,
      iterations: wireVector.keyEnvelope.iterations,
      parallelism: wireVector.keyEnvelope.parallelism,
      salt: bytesToBase64(fromHex(wireVector.kdf.saltHex)),
      wrappedSyncDek: bytesToBase64(
        encodeUtf8(JSON.stringify(wrappedSyncDek)),
      ),
      keyGeneration: wireVector.keyEnvelope.keyGeneration,
      envelopeRevision: wireVector.keyEnvelope.envelopeRevision,
    };

    const opened = await openEnvelope(wireVector.kdf.password, envelope);
    expect(toHex(opened.syncKek)).toBe(wireVector.kdf.derivedKekHex);
    expect(toHex(opened.syncDek)).toBe(wireVector.syncDekHex);

    const document: RemoteVaultDocument = {
      version: 1,
      algorithm: "xchacha20-poly1305",
      accountId: wireVector.vaultDocument.accountId,
      keyGeneration: wireVector.vaultDocument.keyGeneration,
      revision: wireVector.vaultDocument.revision,
      parentHash: wireVector.vaultDocument.parentHash,
      payload: {
        nonce: bytesToBase64(fromHex(
          wireVector.vaultDocument.payload.nonceHex,
        )),
        cipherText: bytesToBase64(fromHex(
          wireVector.vaultDocument.payload.cipherTextHex,
        )),
        mac: bytesToBase64(fromHex(
          wireVector.vaultDocument.payload.macHex,
        )),
      },
      createdAt: wireVector.vaultDocument.createdAt,
    };
    const plaintext = await decryptSecret(
      parseApiCipherPayload(document.payload),
      opened.syncDek,
      vaultDocumentAad(document),
    );
    expect(decodeUtf8(plaintext)).toBe(wireVector.vaultPlaintextJson);

    const vault = await decryptVaultRevision(
      encodeUtf8(JSON.stringify(document)),
      document.accountId,
      document.revision,
      document.keyGeneration,
      opened.syncDek,
    );
    expect(vault.items.map((item) => item.title)).toEqual([
      "Cross-language",
    ]);

    // Keep the import used so the fixture's base64 conversion is covered.
    expect(base64ToBytes(envelope.salt)).toHaveLength(16);
  });
});
