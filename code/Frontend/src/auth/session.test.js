import { afterEach, describe, expect, it, vi } from "vitest";
import { clearSession, getSession, getToken, isAdmin, setSession, subscribe } from "./session";

const KEY = "vcc.session";

// A JWT-shaped string with the given expiry (seconds since 1970). Not signed:
// the client only reads the expiry to avoid restoring a finished session.
const b64 = (obj) => btoa(JSON.stringify(obj)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const jwt = (exp) => `${b64({ alg: "HS256" })}.${b64({ sub: "1", exp })}.signature`;
const inSeconds = (s) => Math.floor(Date.now() / 1000) + s;

// What the page does on a refresh: load the module again, with the same sessionStorage.
const reload = async () => {
  vi.resetModules();
  return import("./session");
};

describe("session", () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("starts empty", () => {
    expect(getSession()).toBeNull();
    expect(getToken()).toBeNull();
    expect(isAdmin()).toBe(false);
  });

  it("keeps the session in sessionStorage for this tab, never in localStorage or cookies", () => {
    setSession({ token: "jwt-123", email: "a@example.com", id: 1, role: "admin" });
    expect(getToken()).toBe("jwt-123");
    expect(isAdmin()).toBe(true);
    expect(sessionStorage.getItem(KEY)).toContain("jwt-123");
    expect(JSON.stringify({ ...localStorage })).not.toContain("jwt-123");
    expect(document.cookie).not.toContain("jwt-123");
  });

  it("survives a page refresh", async () => {
    setSession({ token: jwt(inSeconds(3600)), email: "a@example.com", id: 1, role: "admin" });
    const fresh = await reload();
    expect(fresh.getSession()).toMatchObject({ email: "a@example.com", id: 1, role: "admin" });
    expect(fresh.isAdmin()).toBe(true);
  });

  it("does not survive logging out", async () => {
    setSession({ token: jwt(inSeconds(3600)), email: "a@example.com", id: 1, role: "admin" });
    clearSession();
    expect(sessionStorage.getItem(KEY)).toBeNull();
    expect((await reload()).getSession()).toBeNull();
  });

  it("does not restore a token that has already expired", async () => {
    setSession({ token: jwt(inSeconds(-60)), email: "a@example.com", id: 1, role: "admin" });
    const fresh = await reload();
    expect(fresh.getSession()).toBeNull();
    expect(sessionStorage.getItem(KEY)).toBeNull();
  });

  it("restores a token whose expiry can't be read (the server decides)", async () => {
    setSession({ token: "not-a-jwt", email: "a@example.com", id: 1, role: "requester" });
    expect((await reload()).getToken()).toBe("not-a-jwt");
  });

  it("ignores stored data that is corrupt or the wrong shape", async () => {
    for (const bad of ["{not json", "null", "42", '"text"']) {
      sessionStorage.setItem(KEY, bad);
      expect((await reload()).getSession()).toBeNull();
    }
  });

  it("still works for this page if storage is blocked", async () => {
    vi.spyOn(Storage.prototype, "setItem").mockImplementation(() => {
      throw new Error("blocked");
    });
    setSession({ token: "jwt-123", email: "a@example.com", id: 1, role: "admin" });
    expect(getToken()).toBe("jwt-123");
    clearSession();
    expect(getSession()).toBeNull();
  });

  it("is not admin for other roles", () => {
    for (const role of ["requester", "script viewer", "script editor", "", undefined]) {
      setSession({ token: "t", role });
      expect(isAdmin()).toBe(false);
    }
  });

  it("notifies subscribers on change and stops after unsubscribe", () => {
    const listener = vi.fn();
    const unsubscribe = subscribe(listener);
    setSession({ token: "t", role: "requester" });
    clearSession();
    expect(listener).toHaveBeenCalledTimes(2);
    expect(getSession()).toBeNull();

    unsubscribe();
    setSession({ token: "t" });
    expect(listener).toHaveBeenCalledTimes(2);
  });
});
