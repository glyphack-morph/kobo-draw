// Package web holds the live page served by the hub.
package web

import "embed"

// FS holds the page files, with Excalidraw and React in the folder
// excalidraw, which server/excalidraw/build.sh makes.
//
//go:embed *.html *.js *.css excalidraw
var FS embed.FS
