// The login session. It is kept in sessionStorage, so a page refresh keeps you
// logged in, while closing the tab (or the browser) ends it. It is never put in
// localStorage, which would outlive the tab. The JWT is readable by any script
// running on the page, so this app must not load third-party scripts.
//
// The role is only used to decide what UI to show; the backend checks every
// request itself.
import { useSyncExternalStore } from "react";

const STORAGE_KEY = "vcc.session";

// A JWT's expiry in milliseconds, or null if it can't be read. Only used to
// avoid restoring a session that has already ended; the server decides for real.
const tokenExpiry = (token) => {
  try {
    const payload = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    const exp = JSON.parse(atob(payload)).exp;
    return typeof exp === "number" ? exp * 1000 : null;
  } catch {
    return null;
  }
};

const loadSession = () => {
  try {
    const stored = JSON.parse(sessionStorage.getItem(STORAGE_KEY));
    if (!stored || typeof stored !== "object") return null;
    const expiry = stored.token ? tokenExpiry(stored.token) : null;
    if (expiry !== null && expiry <= Date.now()) {
      sessionStorage.removeItem(STORAGE_KEY);
      return null;
    }
    return stored;
  } catch {
    return null; // nothing stored, corrupt, or storage unavailable
  }
};

const saveSession = (value) => {
  try {
    if (value) sessionStorage.setItem(STORAGE_KEY, JSON.stringify(value));
    else sessionStorage.removeItem(STORAGE_KEY);
  } catch {
    // Storage blocked or full: stay logged in for this page load only.
  }
};

let session = loadSession(); // { token, email, id, role }
const listeners = new Set();

export const getSession = () => session;

export const getToken = () => session?.token ?? null;

export const isAdmin = () => session?.role === "admin";

export const setSession = (next) => {
  session = next;
  saveSession(next);
  listeners.forEach((l) => l());
};

export const clearSession = () => setSession(null);

export const subscribe = (listener) => {
  listeners.add(listener);
  return () => listeners.delete(listener);
};

// handles use session
export const useSession = () => useSyncExternalStore(subscribe, getSession);
