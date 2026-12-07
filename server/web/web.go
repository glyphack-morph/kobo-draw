// Package web holds the live page served by the hub.
package web

import "embed"

// FS holds the page files.
//
//go:embed *.html *.js *.css
var FS embed.FS
