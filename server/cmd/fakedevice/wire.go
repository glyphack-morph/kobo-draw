package main

import (
	"kobodraw/internal/excalidraw"
	"kobodraw/internal/protocol"
)

// Wire forms of element messages that carry only the device owned fields,
// as a tablet may send them. The hub completes the rest.
type beginWire struct {
	Note string           `json:"note"`
	El   excalidraw.Owned `json:"el"`
}

type addWire struct {
	beginWire
	After *string `json:"after,omitempty"`
}

func (beginWire) Kind() string { return "begin" }
func (addWire) Kind() string   { return "add" }

// wire returns the message to send for m: element messages are trimmed to
// device owned fields; everything else is sent as is.
func wire(m protocol.Message) protocol.Message {
	switch v := m.(type) {
	case protocol.Begin:
		return beginWire{Note: v.Note, El: excalidraw.Owned{El: v.El}}
	case protocol.Add:
		return addWire{beginWire{Note: v.Note, El: excalidraw.Owned{El: v.El}}, v.After}
	}
	return m
}
