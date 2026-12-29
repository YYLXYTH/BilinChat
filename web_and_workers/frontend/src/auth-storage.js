export const PRIMARY_AUTH_KEY = 'tonechat.token';
export const LEGACY_AUTH_KEY = 'cfchat.token';
export const REMEMBER_LOGIN_KEY = 'tonechat.remember';
export const AUTH_INVALID_EVENT = 'tonechat:auth-invalid';
export const LEGACY_AUTH_INVALID_EVENT = 'cfchat:auth-invalid';

const AUTH_INVALID_EVENTS = [AUTH_INVALID_EVENT, LEGACY_AUTH_INVALID_EVENT];

function canUseLocalStorage() {
  return typeof localStorage !== 'undefined';
}

function canUseSessionStorage() {
  return typeof sessionStorage !== 'undefined';
}

export function getRememberLogin() {
  if (!canUseLocalStorage()) {
    return true;
  }

  try {
    return localStorage.getItem(REMEMBER_LOGIN_KEY) !== '0';
  } catch {
    return true;
  }
}

export function setRememberLogin(remember) {
  if (!canUseLocalStorage()) {
    return;
  }

  try {
    localStorage.setItem(REMEMBER_LOGIN_KEY, remember ? '1' : '0');
  } catch {
    // ignore storage failures (quota, privacy mode, ...)
  }
}

function readTokenFrom(storage) {
  if (!storage) {
    return '';
  }

  try {
    const primaryToken = storage.getItem(PRIMARY_AUTH_KEY) || '';
    if (primaryToken) {
      return primaryToken;
    }

    const legacyToken = storage.getItem(LEGACY_AUTH_KEY) || '';
    if (!legacyToken) {
      return '';
    }

    storage.setItem(PRIMARY_AUTH_KEY, legacyToken);
    storage.removeItem(LEGACY_AUTH_KEY);
    return legacyToken;
  } catch {
    return '';
  }
}

function writeTokenTo(storage, token) {
  if (!storage) {
    return;
  }

  try {
    storage.setItem(PRIMARY_AUTH_KEY, token);
    storage.removeItem(LEGACY_AUTH_KEY);
  } catch {
    // ignore storage failures
  }
}

function clearTokensFrom(storage) {
  if (!storage) {
    return;
  }

  try {
    storage.removeItem(PRIMARY_AUTH_KEY);
    storage.removeItem(LEGACY_AUTH_KEY);
  } catch {
    // ignore storage failures
  }
}

export function getStoredToken() {
  // Persistent (remember me) tokens win; session-only tokens live in
  // sessionStorage and disappear when the browser is closed.
  const persistent = canUseLocalStorage() ? readTokenFrom(localStorage) : '';
  if (persistent) {
    return persistent;
  }
  return canUseSessionStorage() ? readTokenFrom(sessionStorage) : '';
}

export function setStoredToken(token, remember = true) {
  const cleanToken = String(token || '').trim();
  if (!cleanToken) {
    clearStoredToken();
    return;
  }

  const local = canUseLocalStorage() ? localStorage : null;
  const session = canUseSessionStorage() ? sessionStorage : null;

  if (remember) {
    // Persistent login: only localStorage keeps a copy.
    clearTokensFrom(session);
    if (local) {
      writeTokenTo(local, cleanToken);
    } else {
      writeTokenTo(session, cleanToken);
    }
    return;
  }

  // Session-only login: keep the token out of localStorage so closing the
  // browser drops it, and remove any persistent copies.
  clearTokensFrom(local);
  writeTokenTo(session, cleanToken);
}

export function clearStoredToken() {
  if (canUseLocalStorage()) {
    clearTokensFrom(localStorage);
  }
  if (canUseSessionStorage()) {
    clearTokensFrom(sessionStorage);
  }
}

export function dispatchAuthInvalid(message) {
  if (typeof window === 'undefined') {
    return;
  }

  for (const eventName of AUTH_INVALID_EVENTS) {
    window.dispatchEvent(
      new CustomEvent(eventName, {
        detail: { message }
      })
    );
  }
}

export function addAuthInvalidListener(handler) {
  if (typeof window === 'undefined') {
    return () => {};
  }

  let pending = false;
  const listener = (event) => {
    if (pending) {
      return;
    }

    pending = true;
    queueMicrotask(() => {
      pending = false;
    });
    handler(event);
  };

  for (const eventName of AUTH_INVALID_EVENTS) {
    window.addEventListener(eventName, listener);
  }

  return () => {
    for (const eventName of AUTH_INVALID_EVENTS) {
      window.removeEventListener(eventName, listener);
    }
  };
}
