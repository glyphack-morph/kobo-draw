package excalidraw

import (
	"errors"
	"strings"
	"unicode/utf16"
)

// lzAlphabet is the base64 alphabet of LZ-String's compressToBase64; "="
// pads the end.
const lzAlphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="

// maxLZUnits is the most UTF-16 code units DecompressFromBase64 returns.
const maxLZUnits = 64 << 20

var errLZ = errors.New("compressed-json is not valid LZ-String data")

// DecompressFromBase64 undoes LZ-String's compressToBase64, which the
// Obsidian Excalidraw plugin uses for its compressed-json Drawing section.
// Line ends are dropped first: the plugin splits the string into lines.
// It is a port of _decompress in lz-string 1.5.0, with each dictionary
// entry kept as a span of the output, since every entry is a part of it.
func DecompressFromBase64(s string) (string, error) {
	s = strings.NewReplacer("\n", "", "\r", "").Replace(s)
	if s == "" {
		return "", errLZ
	}
	in := make([]int, len(s))
	for i := 0; i < len(s); i++ {
		v := strings.IndexByte(lzAlphabet, s[i])
		if v < 0 {
			return "", errLZ
		}
		in[i] = v
	}
	const reset = 32
	val, position, index := in[0], reset, 1
	bits := func(n int) int {
		out := 0
		for power := 0; power < n; power++ {
			if val&position > 0 {
				out |= 1 << power
			}
			position >>= 1
			if position == 0 {
				position, val = reset, 0
				if index < len(in) {
					val = in[index]
				}
				index++
			}
		}
		return out
	}
	type span struct{ start, n int }
	// Entries 0, 1 and 2 are the codes for an 8 bit char, a 16 bit
	// char and the end.
	dict := make([]span, 3, 1024)
	var out []uint16
	switch bits(2) {
	case 0:
		out = append(out, uint16(bits(8)))
	case 1:
		out = append(out, uint16(bits(16)))
	case 2:
		return "", nil
	default:
		return "", errLZ
	}
	dict = append(dict, span{0, 1})
	w := span{0, 1}
	enlargeIn, numBits := 4, 3
	for {
		if index > len(in) {
			return "", errLZ
		}
		code := bits(numBits)
		var entry []uint16
		switch code {
		case 0, 1:
			width := 8 << code
			entry = []uint16{uint16(bits(width))}
			dict = append(dict, span{len(out), 1})
			code = len(dict) - 1
			enlargeIn--
		case 2:
			return string(utf16.Decode(out)), nil
		}
		if enlargeIn == 0 {
			enlargeIn = 1 << numBits
			numBits++
		}
		switch {
		case entry != nil:
		case code < len(dict):
			e := dict[code]
			entry = out[e.start : e.start+e.n]
		case code == len(dict):
			entry = append(append([]uint16{}, out[w.start:w.start+w.n]...), out[w.start])
		default:
			return "", errLZ
		}
		if len(out)+len(entry) > maxLZUnits {
			return "", errors.New("compressed-json is too large")
		}
		start := len(out)
		out = append(out, entry...)
		// w followed by the first unit of entry is a part of the output.
		dict = append(dict, span{w.start, w.n + 1})
		enlargeIn--
		w = span{start, len(entry)}
		if enlargeIn == 0 {
			enlargeIn = 1 << numBits
			numBits++
		}
	}
}
