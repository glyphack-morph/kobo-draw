package hub

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"log"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"unicode"
	"unicode/utf8"

	"kobodraw/internal/excalidraw"
	"kobodraw/internal/note"
	"kobodraw/internal/store"
)

// A file name base is at most maxNameRunes characters, and at most
// maxBaseBytes bytes so that it fits in a file name with the longest
// extension, .excalidraw.md.
const (
	maxNameRunes = 100
	maxBaseBytes = store.MaxName - len(".excalidraw.md")
)

// fitBase cuts base, between characters, so that it leaves room for room
// more bytes.
func fitBase(base string, room int) string {
	return strings.TrimRight(store.CutBytes(base, maxBaseBytes-room), " .")
}

// SafeName turns a note name into a file name base that works on macOS,
// Windows and cloud drives. Empty results become "Untitled".
func SafeName(name string) string {
	var b strings.Builder
	for _, r := range name {
		switch {
		case unicode.IsSpace(r):
			b.WriteRune(' ')
		case strings.ContainsRune(`/\:*?"<>|`, r), unicode.IsControl(r):
			b.WriteRune('-')
		default:
			b.WriteRune(r)
		}
	}
	s := strings.Trim(b.String(), " .")
	if utf8.RuneCountInString(s) > maxNameRunes {
		s = strings.TrimRight(string([]rune(s)[:maxNameRunes]), " .")
	}
	if s = fitBase(s, 0); s == "" {
		return "Untitled"
	}
	return s
}

// namer gives each note a unique export file name base. The first note to
// claim a name gets it plain; later notes with the same name get their id
// appended. Names are compared without case because macOS file systems
// usually ignore case. The exporter moves a note to another of its names
// (see variants) with Claim when a file that is not the note's holds one.
type namer struct {
	byID  map[string]string
	owner map[string]string
	// given holds, by note id, the safe name of a note whose file the
	// owner renamed on the Mac: the file keeps the owner's name, its base,
	// until the note gets another name (see follow).
	given map[string]string
}

func newNamer() *namer {
	return &namer{byID: map[string]string{}, owner: map[string]string{}, given: map[string]string{}}
}

// Assign returns the file name base for the note and the base it had before,
// which is empty when the note had none or the base did not change. While
// the note's name stays the same it keeps whichever of its names it has.
func (nm *namer) Assign(id, name string) (base, previous string) {
	safe := SafeName(name)
	old, had := nm.byID[id]
	if had && (nm.given[id] == safe || slices.Contains(variants(safe, id), old)) {
		return old, ""
	}
	delete(nm.given, id)
	base = safe
	if nm.takenByOther(id, safe) {
		base = withID(safe, id)
	}
	nm.Claim(id, base)
	return base, old
}

// Claim makes base the note's file name base and frees the one it had.
func (nm *namer) Claim(id, base string) {
	if old, ok := nm.byID[id]; ok && nm.owner[strings.ToLower(old)] == id {
		delete(nm.owner, strings.ToLower(old))
	}
	nm.byID[id] = base
	nm.owner[strings.ToLower(base)] = id
}

// Drop frees the note's name: the note has no file of its own any more.
func (nm *namer) Drop(id string) {
	if old, ok := nm.byID[id]; ok && nm.owner[strings.ToLower(old)] == id {
		delete(nm.owner, strings.ToLower(old))
	}
	delete(nm.byID, id)
	delete(nm.given, id)
}

// Give makes base, the name the owner gave the file of the note called
// safe, its file name base.
func (nm *namer) Give(id, safe, base string) {
	nm.Claim(id, base)
	nm.given[id] = safe
}

// takenByOther reports whether another note holds base.
func (nm *namer) takenByOther(id, base string) bool {
	owner, taken := nm.owner[strings.ToLower(base)]
	return taken && owner != id
}

// withID is base followed by the note id in brackets, base cut so that
// the whole fits.
func withID(base, id string) string {
	return withSuffix(base, " ("+id+")")
}

// withSuffix is base, cut so that the whole fits, followed by suffix.
func withSuffix(base, suffix string) string {
	return fitBase(base, len(suffix)) + suffix
}

// variants returns the file name bases a note may be written under, in
// order: its name, its name with its id, then that followed by 2 to 9.
func variants(safe, id string) []string {
	out := []string{safe, withID(safe, id)}
	for i := 2; i <= 9; i++ {
		out = append(out, withSuffix(safe, fmt.Sprintf(" (%s) %d", id, i)))
	}
	return out
}

// exporter writes notes into the export folder as .excalidraw files holding
// the stored document, or as .excalidraw.md files in the Obsidian Excalidraw
// plugin format.
//
// It never writes over a file that is not the note's: a .excalidraw file
// must hold the note's kobodraw.id, a .excalidraw.md file its kobodraw-id
// property. When another file holds the name, the note goes to the next of
// its names (see variants). An Obsidian file of the note's is read first and
// only the hub's properties and the Excalidraw Data are replaced; see
// note.Obsidian.
//
// Pictures go into the .excalidraw file as data URLs. For Obsidian they are
// written as image files into the picturesDir subfolder, named by their
// file id, and linked from the Embedded Files section; Obsidian finds a
// wikilink by its unique file name wherever the folder sits in the vault.
// Picture files the hub wrote that nothing links any more are deleted at
// start (see CleanPictures).
type exporter struct {
	dir      string
	obsidian bool
	// dailyLink gives a new Obsidian file a link to its daily note.
	dailyLink bool
	files     *fileStore
	mu        sync.Mutex
	names     *namer
	// written holds, by note id, what the hub knows of the note's own
	// export file; see readback.go.
	written map[string]*written
	// seen holds the stamp a changed export file had at the last look,
	// by note id, until it stays the same for one more look.
	seen map[string]stamp
	// missing counts the looks in a row an export file was not there, by
	// note id; see deletions.go.
	missing map[string]int
	// stateDir keeps written on disk, one file per note, so it outlasts
	// a restart. Empty keeps it in memory only.
	stateDir string
	// pictures lists the picture files the hub wrote; Obsidian only.
	pictures *pictureManifest
	// warned holds what was last logged about each file the hub passed
	// over, so it is logged once.
	warned map[string]string
	// books holds the ids of the book canvases the exporter knows
	// (bookcanvas.go); allPages makes them show every page of the book.
	books    map[string]bool
	allPages bool
	// ownNotes holds, by note id, the canvas of each book's own note the
	// exporter wrote (see adopts).
	ownNotes map[string]string
	// behind holds the canvases not written since a change of their
	// notes, as their file was to be read first (see ExportBook).
	behind map[string]bool
	// words are the words of the handwriting, nil when none is read.
	words *words
	// folder is the export folder when a file the hub knows was last seen in
	// it (see folderThere).
	folder os.FileInfo
	// remade says the export folder was gone from its vault when the hub
	// started, with all its files (see loadState).
	remade bool
}

// picturesDir is the subfolder of the export folder that holds the image
// files of Obsidian exports.
const picturesDir = "kobodraw-files"

// errUpToDate says Export did not write the note's file, since it already
// holds everything the note holds.
var errUpToDate = errors.New("the export file is up to date")

// errUnread says Export did not write the note's file, since the file
// changed after the hub last wrote or read it, or while it was writing.
// The hub reads the file first.
var errUnread = errors.New("the export file changed since the hub last wrote or read it")

func newExporter(dir string, obsidian bool, files *fileStore) (*exporter, error) {
	_, err := os.Stat(dir)
	remade := errors.Is(err, fs.ErrNotExist) && inVault(dir)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, fmt.Errorf("create export dir: %w", err)
	}
	e := &exporter{dir: dir, remade: remade, obsidian: obsidian, dailyLink: true, files: files, names: newNamer(), written: map[string]*written{},
		seen: map[string]stamp{}, missing: map[string]int{}, warned: map[string]string{}, books: map[string]bool{},
		ownNotes: map[string]string{}, behind: map[string]bool{}}
	if obsidian {
		e.pictures = loadManifest(filepath.Join(dir, picturesDir))
	}
	return e, nil
}

// Reserve assigns file names to existing notes, oldest first, so names stay
// stable across restarts. The notes of a book have no file of their own; the
// canvas of each book gets its name after the other notes' (see
// bookcanvas.go).
//
// It needs no more of the notes than store.Heads gives.
func (e *exporter) Reserve(notes []*note.Note) {
	oldestFirst(notes)
	e.mu.Lock()
	defer e.mu.Unlock()
	books := map[string][]*note.Note{}
	var order []string
	e.giveNames()
	for _, n := range notes {
		id := bookFile(n)
		switch {
		case id == "":
			e.names.Assign(n.ID(), n.Name())
		case books[id] == nil:
			order = append(order, id)
			fallthrough
		default:
			books[id] = append(books[id], n)
		}
	}
	for _, id := range order {
		e.books[id] = true
		e.names.Assign(id, bookName(books[id]))
	}
}

// oldestFirst sorts notes by creation time, then id: the order in which
// they claim their file names.
func oldestFirst(notes []*note.Note) {
	slices.SortFunc(notes, func(a, b *note.Note) int {
		if c := cmp.Compare(a.Kobodraw.Created, b.Kobodraw.Created); c != 0 {
			return c
		}
		return cmp.Compare(a.ID(), b.ID())
	})
}

// ReplacePlainFiles moves notes from .excalidraw files to the Obsidian
// format, oldest first like Reserve: every note that has a .excalidraw
// file of its own under one of its names (see variants) gets its Obsidian
// file, written by Export as for any change, and then those .excalidraw
// files are removed.
//
// No file is removed or written over before the hub has read it as it
// is. take reads a file into the note and returns the note then, false
// when it could not; with keep the file becomes the note's own file. It
// gets every .excalidraw file of the note the hub did not write or read
// as it is now (one under another of the note's names, say), which stays
// when it cannot be read, and the note's Obsidian file when Export finds
// it is not as the hub wrote or read it (an Obsidian file from before the
// folder was plain, edited meanwhile).
//
// A .excalidraw file also stays when the Obsidian file cannot be written
// or does not link every picture the hub stores for the note, since the
// .excalidraw file holds them, and when it changes meanwhile. Notes
// without such a file are left alone: an export the user deleted does not
// come back until the note changes. Obsidian only; call it once after
// Reserve.
func (e *exporter) ReplacePlainFiles(notes []*note.Note, take func(c fileChange, keep bool) (*note.Note, bool)) {
	if !e.obsidian {
		return
	}
	oldestFirst(notes)
	for _, n := range notes {
		if bookFile(n) != "" {
			continue
		}
		var plain []look
		for _, p := range e.plainFiles(n) {
			if !e.knowsFile(n.ID(), p) {
				m, ok := take(fileChange{id: n.ID(), path: p.path, st: p.stamp}, false)
				if !ok {
					log.Printf("export: kept %s: the hub could not read it", p.path)
					continue
				}
				n = m
			}
			plain = append(plain, p)
		}
		if len(plain) == 0 {
			continue
		}
		path, err := e.Export(n)
		if errors.Is(err, errUnread) {
			if c, ok := e.unreadFile(n.ID()); ok {
				if m, ok := take(c, true); ok {
					n = m
					path, err = e.Export(n)
				}
			}
		}
		if err != nil && !errors.Is(err, errUpToDate) {
			log.Printf("export: kept the .excalidraw file of %s: %v", n.ID(), err)
			continue
		}
		if !e.linksPictures(n, path) {
			log.Printf("export: kept the .excalidraw files of %s: %s does not link all of the note's pictures", n.ID(), path)
			continue
		}
		var removed []string
		for _, p := range plain {
			if p.unchanged() != nil {
				log.Printf("export: kept %s: it changed while %s was written", p.path, path)
				continue
			}
			if err := os.Remove(p.path); err != nil {
				log.Printf("export: remove %s: %v", p.path, err)
				continue
			}
			removed = append(removed, p.path)
		}
		if len(removed) > 0 {
			log.Printf("export: %s replaces %s", path, strings.Join(removed, ", "))
		}
	}
}

// linksPictures reports whether the Obsidian file at path has an Embedded
// Files line for every picture of the note the hub stores. The file
// itself is asked, so a file a run before wrote, and found up to date
// now, counts the same as one written now.
func (e *exporter) linksPictures(n *note.Note, path string) bool {
	b, err := readRegular(path, maxExportFile)
	if err != nil {
		return false
	}
	f, err := excalidraw.ParseObsidian(b)
	if err != nil {
		return false
	}
	for _, id := range n.FileIDs() {
		if _, ok := f.Embedded(id); !ok && e.files.has(n.ID(), id) {
			return false
		}
	}
	return true
}

// knowsFile reports whether the file is as the hub last wrote or read it
// for the note.
func (e *exporter) knowsFile(id string, l look) bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.knows(id, l.path, l.stamp)
}

// plainFiles returns the .excalidraw files of the note under its names.
func (e *exporter) plainFiles(n *note.Note) []look {
	e.mu.Lock()
	defer e.mu.Unlock()
	var out []look
	for _, base := range variants(SafeName(n.Name()), n.ID()) {
		if l := e.inspectAs(filepath.Join(e.dir, base+".excalidraw"), n.ID(), false); l.state == fileOurs {
			out = append(out, l)
		}
	}
	return out
}

func (e *exporter) ext() string {
	if e.obsidian {
		return ".excalidraw.md"
	}
	return ".excalidraw"
}

func (e *exporter) path(base string) string {
	return filepath.Join(e.dir, base+e.ext())
}

// within returns path as seen from the export folder; false when it is not
// in there.
func (e *exporter) within(path string) (string, bool) {
	rel, err := filepath.Rel(e.dir, path)
	return rel, err == nil && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator))
}

// base is the opposite of path. It holds the folder of a file the owner
// moved into one inside the export folder.
func (e *exporter) base(path string) string {
	rel, _ := e.within(path)
	return strings.TrimSuffix(rel, e.ext())
}

// render returns the content of the export file: the note's own file
// bytes, or the Obsidian file merged into prev, the note's file already
// there (nil for a new one). A note with pictures gets them as data URLs, or
// as image files next to the Obsidian file.
func (e *exporter) render(n *note.Note, prev *excalidraw.ObsidianFile) ([]byte, error) {
	if e.obsidian {
		return n.Obsidian(prev, note.ObsidianOptions{Files: e.embedded(n, prev), DailyLink: e.dailyLink, Erased: e.erased(n, prev)})
	}
	if len(n.FileIDs()) == 0 {
		return n.Encode()
	}
	return n.EncodeWithFiles(e.files.documentFiles(n))
}

// erased returns the elements the previous Obsidian file shows that the
// note deleted since, marked deleted, in the file's ids. The plugin merges
// a changed file into a drawing it has open: it takes out what the file
// marks deleted but keeps what the file just lacks, and saves that back.
// Read back, the marks change nothing (see fileEdits); the next write
// leaves them out once the file has them.
func (e *exporter) erased(n *note.Note, prev *excalidraw.ObsidianFile) []excalidraw.Element {
	if prev == nil || len(n.Kobodraw.Deleted) == 0 {
		return nil
	}
	ids := noteIDs(n, e.written[n.ID()].els())
	held := make(map[string]bool, len(n.Elements))
	for _, el := range n.Elements {
		held[el.ID] = true
	}
	deletedAt := func(shown string) int64 {
		id := cmp.Or(ids[shown], shown)
		if held[id] {
			return 0
		}
		return n.Kobodraw.Deleted[id]
	}
	var out []excalidraw.Element
	for _, el := range shownIn(prev, func(id string) bool { return deletedAt(id) != 0 }) {
		if at := deletedAt(el.ID); at >= el.Updated {
			el.IsDeleted, el.Version, el.Updated = true, el.Version+1, at
			out = append(out, el)
		}
	}
	return out
}

// shownIn returns the elements the file prev shows, of a type a note can
// hold, whose id want says yes to. The rest is most of the file and is not
// read in full.
func shownIn(prev *excalidraw.ObsidianFile, want func(id string) bool) []excalidraw.Element {
	b, err := prev.Scene()
	if err != nil {
		return nil
	}
	scene, err := excalidraw.ParseScene(b)
	if err != nil {
		return nil
	}
	var out []excalidraw.Element
	for _, raw := range scene.Elements {
		var head struct {
			ID        string          `json:"id"`
			Type      excalidraw.Kind `json:"type"`
			IsDeleted bool            `json:"isDeleted"`
		}
		var el excalidraw.Element
		if json.Unmarshal(raw, &head) != nil || head.IsDeleted || !head.Type.Known() || !want(head.ID) || json.Unmarshal(raw, &el) != nil {
			continue
		}
		out = append(out, el)
	}
	return out
}

// Export writes the note file and, when the name changed, removes the file
// written under the note's previous name if it is still the note's. An
// Obsidian file moving to a new name takes its back of the note and other
// properties along. The file is made from n alone, the note the record of
// the write describes. It returns the written path. A file that already
// holds everything the note holds is not written again (see upToDate);
// Export then returns its path with errUpToDate. A note's file that changed
// since the hub last wrote or read it, or that changes while Export writes,
// is left as it is, to be read first: Export then returns errUnread.
func (e *exporter) Export(n *note.Note) (string, error) {
	e.mu.Lock()
	defer e.mu.Unlock()
	id := n.ID()
	if _, unread := e.unread(id); unread {
		return "", errUnread
	}
	n.Words = e.words.in(n)
	e.keepGiven(id)
	before, had := e.names.byID[id]
	want, previous := e.names.Assign(id, n.Name())
	path, err := e.write(n, want, previous)
	if path == "" && had {
		// Nothing was written: keep the name the note's file has, so the
		// next try still finds the file of its previous name.
		e.names.Claim(id, before)
	}
	return path, err
}

// write places and writes the note's file; see Export.
func (e *exporter) write(n *note.Note, want, previous string) (string, error) {
	id := n.ID()
	base, target, err := e.place(id, SafeName(n.Name()), want)
	if err != nil {
		return "", err
	}
	e.names.Claim(id, base)
	path := e.path(base)
	if previous == "" && e.upToDate(n, path) {
		return path, errUpToDate
	}
	prev := target.parsed
	var old *look
	if previous != "" && previous != base && !sameFile(e.path(previous), path) {
		l := e.inspect(e.path(previous), id)
		switch {
		case l.state != fileOurs:
		case !e.knows(id, l.path, l.stamp):
			if msg := "unread"; e.warned[l.path] != msg {
				e.warned[l.path] = msg
				log.Printf("export: kept %s: the hub has not read it as it is", l.path)
			}
		case !e.obsidian:
			old = &l
		case prev == nil:
			prev, old = l.parsed, &l
		default:
			log.Printf("export: kept %s: the note's file %s exists too", e.path(previous), e.path(base))
		}
	}
	data, err := e.render(n, prev)
	if err != nil {
		return "", err
	}
	if err := store.WriteFileIf(path, data, target.unchanged); err != nil {
		return "", err
	}
	e.wrote(n, path, n.FileIDs(), nil)
	if old == nil {
		return path, nil
	}
	if old.unchanged() != nil {
		log.Printf("export: kept %s: it changed while the note was written to %s", old.path, path)
		return path, nil
	}
	if err := os.Remove(old.path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return path, fmt.Errorf("remove old export: %w", err)
	}
	return path, nil
}

// place picks the file the note is written to among its names: the first
// whose file is the note's, or else the first that is free. Names another
// note holds and files that are not the note's are passed over. It returns
// the base and what the exporter saw of the file there: missing, or the
// note's (for Obsidian parsed). The note's file must be as the hub last
// wrote or read it. One that is not, changed since or never read (a file
// from before the folder changed format, or one put back from a backup),
// is errUnread: it becomes the note's own file, which the hub reads
// before it writes the note there.
func (e *exporter) place(id, safe, want string) (string, look, error) {
	names := []string{want}
	for _, v := range variants(safe, id) {
		if v != want {
			names = append(names, v)
		}
	}
	free := ""
	for _, base := range names {
		if e.names.takenByOther(id, base) {
			continue
		}
		l := e.inspect(e.path(base), id)
		switch l.state {
		case fileOurs:
			delete(e.warned, l.path)
			if !e.knows(id, l.path, l.stamp) {
				if w := e.written[id]; w == nil || w.Path != l.path {
					e.keep(id, &written{Path: l.path})
				}
				return "", look{}, errUnread
			}
			return base, l, nil
		case fileMissing:
			if free == "" {
				free = base
			}
		default:
			if e.warned[l.path] != l.why.Error() {
				e.warned[l.path] = l.why.Error()
				log.Printf("export: leaving %s as it is: %v", l.path, l.why)
			}
		}
	}
	if free == "" {
		return "", look{}, fmt.Errorf("no free file name for %q: other files hold all of its names", safe)
	}
	return free, look{path: e.path(free), state: fileMissing}, nil
}

// sameFile reports whether two paths name the same existing file, as
// two names that differ only in case do on macOS.
func sameFile(a, b string) bool {
	ia, err := os.Lstat(a)
	if err != nil {
		return false
	}
	ib, err := os.Lstat(b)
	return err == nil && os.SameFile(ia, ib)
}

// fileState says whose a file in the export folder is.
type fileState int

const (
	fileMissing fileState = iota
	fileOurs
	fileOther
)

// stamp is the size and modification time of a file.
type stamp struct {
	size int64
	mod  int64
}

func stampOf(info fs.FileInfo) stamp {
	return stamp{size: info.Size(), mod: info.ModTime().UnixNano()}
}

// statFile returns the stamp of a regular file; false when there is none.
func statFile(path string) (stamp, bool) {
	info, err := os.Lstat(path)
	if err != nil || !info.Mode().IsRegular() {
		return stamp{}, false
	}
	return stampOf(info), true
}

// look is what the exporter saw of a file in the export folder.
type look struct {
	path  string
	state fileState
	// stamp is the file's stamp before it was read, zero when missing.
	stamp stamp
	// parsed is the note's Obsidian file, nil otherwise.
	parsed *excalidraw.ObsidianFile
	// why says why a file is not the note's; unsure that it may be, but
	// cannot be read as one.
	why    error
	unsure bool
}

// unchanged returns errUnread when the file is not as the exporter saw
// it: changed, or there now while it was missing.
func (l look) unchanged() error {
	st, ok := statFile(l.path)
	if ok != (l.state != fileMissing) || st != l.stamp {
		return errUnread
	}
	return nil
}

// inspect tells whether the file at path, in the exporter's format, is
// missing, the note's own or not; see inspectAs.
func (e *exporter) inspect(path, id string) look {
	return e.inspectAs(path, id, e.obsidian)
}

// inspectAs tells whether the file at path is missing, the note's own or
// not, reading it as an Obsidian file or as a .excalidraw file. A note's
// Obsidian file comes back parsed. A file that cannot be read or parsed
// safely counts as not the note's, so it is never written over; why says
// why. A file handed over to a book's canvas is the canvas's (adopts).
func (e *exporter) inspectAs(path, id string, obsidian bool) look {
	l := look{path: path, state: fileOther}
	info, err := os.Lstat(path)
	if errors.Is(err, fs.ErrNotExist) {
		l.state = fileMissing
		return l
	}
	if err != nil {
		l.why = err
		return l
	}
	if !info.Mode().IsRegular() {
		l.why = errors.New("not a regular file")
		return l
	}
	l.stamp = stampOf(info)
	ours := e.ours(id, path)
	if !obsidian && ours && e.written[id].stamp() == l.stamp {
		l.state = fileOurs
		return l
	}
	b, err := os.ReadFile(path)
	if err != nil {
		l.why = err
		return l
	}
	other := ""
	var f *excalidraw.ObsidianFile
	if obsidian {
		if f, err = excalidraw.ParseObsidian(b); errors.Is(err, excalidraw.ErrNoFrontMatter) {
			l.why = errors.New("it is not a kobo-draw note file")
			return l
		} else if err != nil {
			l.why, l.unsure = fmt.Errorf("it cannot be merged safely: %w", err), true
			return l
		}
		other = f.NoteID()
	} else if scene, err := excalidraw.ParseScene(b); err == nil {
		other = scene.NoteID()
		// An app other than the hub drops the kobodraw block when it
		// saves the file the hub wrote for the note.
		if other == "" && ours {
			other = id
		}
	} else {
		l.unsure = true
	}
	switch {
	case other == id || (other != "" && e.adopts(id, other, path)):
		l.state, l.parsed = fileOurs, f
	case other == "":
		l.why = errors.New("it is not a kobo-draw note file")
	default:
		l.why = fmt.Errorf("it is the file of note %s", other)
	}
	return l
}

// embedded returns the Embedded Files lines of the note's pictures. A
// picture prev, the note's file already there, links to a file of the
// user's (pasted in Obsidian, say) keeps that line as it is. For the
// others it writes the image file of the stored picture into the
// pictures folder. A picture whose image file cannot be written is left
// out.
func (e *exporter) embedded(n *note.Note, prev *excalidraw.ObsidianFile) []excalidraw.EmbeddedFile {
	var out []excalidraw.EmbeddedFile
	for _, id := range n.FileIDs() {
		if v, ok := prev.Embedded(id); ok && !hubLink(v, id) {
			out = append(out, excalidraw.EmbeddedFile{ID: id, Raw: v})
			continue
		}
		name, err := e.writePicture(n.ID(), id)
		if err != nil {
			if !errors.Is(err, fs.ErrNotExist) {
				log.Printf("export picture %s of %s: %v", id, n.ID(), err)
			}
			continue
		}
		out = append(out, excalidraw.EmbeddedFile{ID: id, Link: name})
	}
	return out
}
