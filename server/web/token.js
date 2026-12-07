// The local token that every /api call and the WebSocket need. It arrives
// once in the address as #t=<token>, is kept in localStorage and removed
// from the address bar. Without one the page asks for it.

const KEY = "kobodraw.token";

// Kept here too, so a browser that refuses localStorage still works for
// this tab.
let current = "";

function load() {
  try {
    return localStorage.getItem(KEY) || "";
  } catch {
    return current;
  }
}

function save(token) {
  current = token;
  try {
    localStorage.setItem(KEY, token);
  } catch {
    // The token then lives only as long as this tab.
  }
}

// readToken takes a token from the address when there is one, removes it
// from the address bar and returns the saved token.
export function readToken() {
  const match = location.hash.match(/(?:^#|&)t=([0-9a-fA-F]+)/);
  if (match) {
    save(match[1].toLowerCase());
    history.replaceState(null, "", location.pathname + location.search);
  }
  current = load() || current;
  return current;
}

function forgetToken() {
  current = "";
  try {
    localStorage.removeItem(KEY);
  } catch {
    // Nothing was saved.
  }
}

// TokenError says the hub refused the token.
export class TokenError extends Error {}

// api fetches a hub path with the token. A 401 answer throws TokenError.
export async function api(path, options = {}) {
  const headers = { ...(options.headers || {}), Authorization: `Bearer ${current}` };
  const resp = await fetch(path, { ...options, headers });
  if (resp.status === 401) throw new TokenError("the hub refused the key");
  return resp;
}

// download fetches a hub path with the token and saves it as a file. The
// name comes from the hub's Content-Disposition, else from fallback.
export async function download(path, fallback) {
  const resp = await api(path);
  if (!resp.ok) throw new Error(`${resp.status} ${resp.statusText}`);
  const disposition = resp.headers.get("Content-Disposition") || "";
  const named = disposition.match(/filename="([^"]+)"/);
  const url = URL.createObjectURL(await resp.blob());
  const a = document.createElement("a");
  a.href = url;
  a.download = named ? named[1] : fallback;
  document.body.append(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

// replaceToken drops the saved token and asks for a new one. reason says
// why.
export function replaceToken(reason) {
  forgetToken();
  return askToken(reason);
}

// askToken shows a box asking for the token and resolves once one is
// saved. reason says why it is asked again, when it is.
export function askToken(reason) {
  document.getElementById("token-box")?.remove();
  const box = document.createElement("form");
  box.id = "token-box";
  const title = document.createElement("p");
  title.className = "title";
  title.textContent = "This page needs the hub's key";
  const help = document.createElement("p");
  help.textContent = "Run kobodraw-hub token in a terminal and paste what it prints. The Hammerspoon chooser's Open live page opens this page with the key already filled in.";
  const why = document.createElement("p");
  why.className = "why";
  why.textContent = reason || "";
  const input = document.createElement("input");
  input.type = "password";
  input.autocomplete = "off";
  input.placeholder = "64 letters and digits";
  const button = document.createElement("button");
  button.type = "submit";
  button.textContent = "Use this key";
  box.append(title, help, why, input, button);
  document.body.append(box);
  input.focus();
  return new Promise((resolve) => {
    box.onsubmit = (e) => {
      e.preventDefault();
      const token = input.value.trim().toLowerCase();
      if (!/^[0-9a-f]{64}$/.test(token)) {
        why.textContent = "A key is 64 letters and digits.";
        return;
      }
      save(token);
      box.remove();
      resolve(token);
    };
  });
}
