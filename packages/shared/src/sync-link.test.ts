import { describe, expect, it } from "vitest";

import { parseSyncDeepLink, stripPairingUsernameFromSshRemote } from "./sync-link";

describe("sync deep link", () => {
  it("reads remote, branch, name, host key, and Iroh ticket", () => {
    // As the desktop writes it: every value percent-encoded.
    const link =
      "type2://sync?remote=ssh%3A%2F%2Fpair-token%40192.168.1.10%3A9418%2Fnotes" +
      "&branch=main&name=Computer%20(mac.local)" +
      "&irohTicket=iroh-ticket%2Fwith%2Bsymbols%3D&hostKeySha256=SHA256%3Aabc123";
    expect(parseSyncDeepLink(link)).toEqual({
      remote: "ssh://pair-token@192.168.1.10:9418/notes",
      branch: "main",
      name: "Computer (mac.local)",
      hostKeySha256: "SHA256:abc123",
      irohTicket: "iroh-ticket/with+symbols=",
    });
  });

  it("reads a link with only a remote", () => {
    expect(parseSyncDeepLink("type2://sync?remote=ssh%3A%2F%2Fuser%40host%2Frepo.git")).toEqual({
      remote: "ssh://user@host/repo.git",
      branch: undefined,
      name: undefined,
      hostKeySha256: undefined,
      irohTicket: undefined,
    });
  });

  it("accepts URLSearchParams-style + for spaces (old desktop builds)", () => {
    const parsed = parseSyncDeepLink(
      "type2://sync?remote=git%3A%2F%2F10.0.0.2%2Fnotes&name=Computer+%28mac%29"
    );
    expect(parsed).toEqual({
      remote: "git://10.0.0.2/notes",
      branch: undefined,
      name: "Computer (mac)",
      hostKeySha256: undefined,
      irohTicket: undefined,
    });
  });

  it("rejects other schemes, hosts, and missing remotes", () => {
    expect(parseSyncDeepLink("https://example.com?remote=x")).toBeNull();
    expect(parseSyncDeepLink("type2://other?remote=x")).toBeNull();
    expect(parseSyncDeepLink("type2://sync?branch=main")).toBeNull();
  });

  it("tolerates malformed percent-encoding without throwing", () => {
    expect(parseSyncDeepLink("type2://sync?remote=%E0%A4%A")).toBeNull();
  });

  it("strips only local-sync pairing usernames from ssh remotes", () => {
    expect(
      stripPairingUsernameFromSshRemote("ssh://pair-abc123@192.168.1.10:9418/My%20Notes")
    ).toBe("ssh://192.168.1.10:9418/My%20Notes");
    expect(stripPairingUsernameFromSshRemote("ssh://git@github.com/acme/notes.git")).toBe(
      "ssh://git@github.com/acme/notes.git"
    );
    expect(stripPairingUsernameFromSshRemote("https://example.com/notes.git")).toBe(
      "https://example.com/notes.git"
    );
  });
});
