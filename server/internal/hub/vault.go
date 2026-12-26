package hub

import (
	"bytes"
	"cmp"
	"context"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"kobodraw/internal/excalidraw"
)

// picture returns the bytes of a picture of the export file: the data URL
// in its files map, or the file its Embedded Files line links in the
// vault (see vault.find). URL and LaTeX lines link no file.
func (f *exportFile) picture(fileID string) ([]byte, error) {
	if u, ok := f.scene.DataURL(fileID); ok {
		return decodeDataURL(u)
	}
	v, ok := f.md.Embedded(fileID)
	if !ok {
		return nil, errors.New("the file holds no data or link for it")
	}
	link, ok := excalidraw.EmbeddedPath(v)
	if !ok {
		return nil, fmt.Errorf("%q links no picture file", v)
	}
	from, err := filepath.Abs(filepath.Dir(f.path))
	if err != nil {
		return nil, err
	}
	if f.vault == nil {
		f.vault = openVault(from)
	}
	path, err := f.vault.find(link, from)
	if err != nil {
		return nil, err
	}
	return readRegular(path, maxMacPicture)
}

// decodeDataURL returns the bytes of a base64 data URL.
func decodeDataURL(u string) ([]byte, error) {
	head, payload, ok := strings.Cut(u, ",")
	if !ok || !strings.HasSuffix(head, ";base64") || base64.StdEncoding.DecodedLen(len(payload)) > maxMacPicture {
		return nil, errors.New("not a base64 data URL of at most 64 MB")
	}
	return base64.StdEncoding.DecodeString(payload)
}

// readRegular reads a regular file, not a link, of at most limit bytes.
func readRegular(path string, limit int64) ([]byte, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, fmt.Errorf("%s is not a regular file", path)
	}
	if info.Size() > limit {
		return nil, fmt.Errorf("%s is larger than %d MB", path, limit>>20)
	}
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return io.ReadAll(io.LimitReader(f, limit))
}

// vault is the folder an export file's links are found in: the Obsidian
// vault the export folder is in, the nearest folder at or above it that
// holds a .obsidian folder, or the export folder itself when there is
// none. Only regular files inside it are read.
type vault struct {
	// from is the export folder.
	from, root, real string
	// names lists the files of the vault by lower case name, shortest
	// path first; made when first needed.
	names map[string][]string
}

func openVault(exportDir string) *vault {
	dir, _ := filepath.Abs(exportDir)
	root := dir
	for d := dir; ; d = filepath.Dir(d) {
		if info, err := os.Stat(filepath.Join(d, ".obsidian")); err == nil && info.IsDir() {
			root = d
			break
		}
		if filepath.Dir(d) == d {
			break
		}
	}
	real, err := filepath.EvalSymlinks(root)
	if err != nil {
		real = root
	}
	return &vault{from: dir, root: root, real: real}
}

// find returns the file a link names, the way Obsidian resolves it: a
// path starting with ./ or ../ from the folder of the linking file; any
// other path from the vault root, then from that folder; a bare name in
// the export folder's kobodraw-files, then next to the linking file; then
// any file in the vault whose path ends with the link (hidden folders left
// out).
func (v *vault) find(link, from string) (string, error) {
	rel := filepath.FromSlash(link)
	var tries []string
	switch {
	case strings.HasPrefix(link, "./"), strings.HasPrefix(link, "../"):
		tries = []string{filepath.Join(from, rel)}
	case strings.Contains(link, "/"):
		tries = append([]string{filepath.Join(v.root, rel), filepath.Join(from, rel)}, v.ending(rel)...)
	default:
		tries = append([]string{filepath.Join(from, picturesDir, rel), filepath.Join(from, rel)}, v.ending(rel)...)
	}
	for _, p := range tries {
		if v.holds(p) {
			return p, nil
		}
	}
	return "", fmt.Errorf("no file %q in %s", link, v.root)
}

// holds reports whether path is a regular file inside the vault, also
// after following the links in its folders.
func (v *vault) holds(path string) bool {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() {
		return false
	}
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		return false
	}
	rel, err := filepath.Rel(v.real, real)
	return err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// ending returns the files of the vault whose path ends with rel,
// ignoring case, shortest path first.
func (v *vault) ending(rel string) []string {
	if v.names == nil {
		v.names = map[string][]string{}
		filepath.WalkDir(v.root, func(p string, d fs.DirEntry, err error) error {
			switch {
			case err != nil:
			case d.IsDir() && p != v.root && strings.HasPrefix(d.Name(), "."):
				return filepath.SkipDir
			case d.Type().IsRegular():
				k := strings.ToLower(d.Name())
				v.names[k] = append(v.names[k], p)
			}
			return nil
		})
		for _, paths := range v.names {
			slices.SortFunc(paths, func(a, b string) int {
				return cmp.Or(cmp.Compare(strings.Count(a, string(filepath.Separator)), strings.Count(b, string(filepath.Separator))), cmp.Compare(a, b))
			})
		}
	}
	var out []string
	suffix := strings.ToLower(string(filepath.Separator) + rel)
	for _, p := range v.names[strings.ToLower(filepath.Base(rel))] {
		if strings.HasSuffix(strings.ToLower(p), suffix) {
			out = append(out, p)
		}
	}
	return out
}

// linking are the files of a vault that can link a picture: notes and
// drawings, Obsidian canvases, and plain drawings.
var linking = map[string]bool{".md": true, ".canvas": true, ".excalidraw": true}

// dropLinked takes every file name out of pictures that a file of the
// vault holds, as in [[NAME]] or a path, folders linked into the vault
// included and hidden ones (the trash) left out. A clip's own copy of the
// picture (clipPicture) is another file. The files in known, paths in the
// export folder, are not read. It fails when it cannot read all of the
// vault.
func (v *vault) dropLinked(ctx context.Context, pictures, known map[string]bool) error {
	export, err := filepath.EvalSymlinks(v.from)
	if err != nil {
		return err
	}
	walked := map[string]bool{}
	var walk func(dir string) error
	walk = func(dir string) error {
		// The folder a link leads to, which WalkDir does not follow.
		dir, err := filepath.EvalSymlinks(dir)
		if err != nil || walked[dir] {
			return err
		}
		walked[dir] = true
		return filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
			if err = cmp.Or(err, ctx.Err()); err != nil {
				return err
			}
			if d.IsDir() {
				if p != dir && strings.HasPrefix(d.Name(), ".") {
					return filepath.SkipDir
				}
				return nil
			}
			info, err := os.Stat(p)
			if errors.Is(err, fs.ErrNotExist) {
				return nil // deleted meanwhile, or a link to nothing
			}
			if err != nil {
				return err
			}
			if info.IsDir() {
				return walk(p)
			}
			if !linking[strings.ToLower(filepath.Ext(p))] {
				return nil
			}
			if rel, err := filepath.Rel(export, p); err == nil && known[rel] {
				return nil
			}
			b, err := os.ReadFile(p)
			if err != nil {
				return err
			}
			for name := range pictures {
				if bytes.Count(b, []byte(name)) > bytes.Count(b, []byte(clipPicture+name)) {
					delete(pictures, name)
				}
			}
			return nil
		})
	}
	return walk(v.root)
}
