// All the live page takes from npm. The hub serves it, so the page, which
// holds the hub's key, runs no code from the internet.
window.EXCALIDRAW_ASSET_PATH = new URL(".", import.meta.url).href; // its fonts
export { default as React } from "react";
export { createRoot } from "react-dom/client";
export { Excalidraw, CaptureUpdateAction } from "@excalidraw/excalidraw";
