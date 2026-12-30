export const PRIMARY_AUTH_KEY = 'bilinchat.token';
export const REMEMBER_LOGIN_KEY = 'bilinchat.remember';
export const AUTH_INVALID_EVENT = 'bilinchat:auth-invalid';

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
    return storage.getItem(PRIMARY_AUTH_KEY) || '';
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

  window.dispatchEvent(
    new CustomEvent(AUTH_INVALID_EVENT, {
      detail: { message }
    })
  );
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

  window.addEventListener(AUTH_INVALID_EVENT, listener);

  return () => {
    window.removeEventListener(AUTH_INVALID_EVENT, listener);
  };
}
