// Edit copy: loads one note document from the hub into a normal,
// editable Excalidraw. Nothing is sent back to the hub or the tablet.
import React from "react";
import { createRoot } from "react-dom/client";
import { Excalidraw } from "@excalidraw/excalidraw";
import { readToken, replaceToken, askToken, api, TokenError } from "./token.js";

const id = new URLSearchParams(location.search).get("note");

// fetchNote reads the note with the saved token, asking for a token when
// there is none or the hub refuses it.
async function fetchNote() {
  if (!readToken()) await askToken();
  try {
    return await (await api(`/api/notes/${encodeURIComponent(id)}`)).json();
  } catch (err) {
    if (!(err instanceof TokenError)) throw err;
    await replaceToken("The hub refused the saved key.");
    return fetchNote();
  }
}

async function loadScene() {
  if (!id) return null;
  const scene = await fetchNote();
  const name = scene.appState?.name || id;
  document.getElementById("title").textContent = `Edit copy of ${name}`;
  document.title = `${name} (edit copy)`;
  return { elements: scene.elements, appState: scene.appState, files: scene.files, scrollToContent: true };
}

window.EXCALIDRAW_EXPORT_SOURCE = "kobo-draw-hub";
createRoot(document.getElementById("excalidraw")).render(
  React.createElement(Excalidraw, {
    initialData: loadScene(),
    excalidrawAPI: (api) => {
      window.api = api;
    },
  }),
);
