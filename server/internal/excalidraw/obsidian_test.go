package excalidraw

import (
	"errors"
	"strings"
	"testing"
)

// ownedProps are the properties a page in these tests owns.
var ownedProps = []Property{
	{Key: "created", Values: []string{"2026-12-08T09:14"}},
	{Key: "updated", Values: []string{"2026-12-08T10:02"}},
	{Key: "source", Values: []string{"kobo-draw"}},
	{Key: IDKey, Values: []string{"20261208-091400-k7x2"}},
}

func testPage() ObsidianPage {
	return ObsidianPage{Props: ownedProps, Scene: []byte("{\n\t\"type\": \"excalidraw\"\n}"),
		Texts: []TextBlock{{ID: "abcdefgh", Text: "from the tablet"}}}
}

// pluginSaved is a file as the plugin writes it after the user edited it in
// Obsidian: Obsidian rewrote the properties, the user added a property,
// tags and a back of the note with a card, the plugin's newer notice and
// Element Links, a compressed Drawing and a tail after it.
const pluginSaved = `---
excalidraw-plugin: parsed
tags:
  - excalidraw
  - reading
created: 2026-12-08T09:14
aliases: [Morning sketch]
summary: |
  two lines
  of summary
# a comment
updated: 2026-12-08T09:30
kobodraw-id: "20261208-091400-k7x2"
---
==⚠  Switch to EXCALIDRAW VIEW in the MORE OPTIONS menu of this document. ⚠== You can decompress Drawing data with the command palette: 'Decompress current Excalidraw file'. For more info check in plugin settings under 'Saving'

My own words about [[2026-12-08]].

## A heading of mine
- a list
# Drawing ideas, not the data

#
%%
# Excalidraw Data

## Text Elements
old text ^abcdefgh

## Element Links
abcdefgh: [[Somewhere]]

%%
## Drawing
` + "```compressed-json\nN4KAkARALgngDgUwgLgAQQQDwMYEMA2AlgCYBOuA7hADTgQBuCpAzoQPYB2KqATLZMzYBXUtiRoIACyhQ4zZAHoFAc0JRJQgEYA6bGwC2CgF7N6hbEcK4OCtptbErHALRY8RMpWdx8Q1TdIEfARcZgRmBShcZQUebTiARho6IIR9BA4oZm4AbXAwUDBIEggAMwArAFkAZgARAHkAJVqAbQQBgC0AXQhGRx8a2odUhgEhEVVlDp6+snHRiamZ2fnFpbX1jc2t7Z29g8OjhYgAZkXQvfbYEgQJ4HPkVFkwAA==\n```\n%%\nZotero tail line\n"

func TestParseObsidianKeepsWhatThePluginWrote(t *testing.T) {
	f, err := ParseObsidian([]byte(pluginSaved))
	if err != nil {
		t.Fatal(err)
	}
	if f.NoteID() != "20261208-091400-k7x2" {
		t.Errorf("note id %q", f.NoteID())
	}
	if !strings.HasPrefix(f.Body(), "==⚠") || !strings.HasSuffix(f.Body(), "# Drawing ideas, not the data\n\n#\n") {
		t.Errorf("back of the note %q", f.Body())
	}
	if !f.commented || f.tail != "\nZotero tail line\n" {
		t.Errorf("commented %v tail %q", f.commented, f.tail)
	}
	got := string(ObsidianMarkdown(testPage(), f))
	want := `---
excalidraw-plugin: parsed
tags:
  - excalidraw
  - reading
created: 2026-12-08T09:14
aliases: [Morning sketch]
summary: |
  two lines
  of summary
# a comment
updated: 2026-12-08T10:02
kobodraw-id: 20261208-091400-k7x2
source: kobo-draw
---
` + f.Body() + `%%
# Excalidraw Data

## Text Elements
from the tablet ^abcdefgh

## Drawing
` + "```json\n{\n\t\"type\": \"excalidraw\"\n}\n```\n%%\nZotero tail line\n"
	if got != want {
		t.Errorf("merged file:\n%s\nwant:\n%s", got, want)
	}
	again, err := ParseObsidian([]byte(got))
	if err != nil {
		t.Fatal(err)
	}
	if string(ObsidianMarkdown(testPage(), again)) != got {
		t.Error("writing the merged file again changes it")
	}
}

func TestObsidianNewFile(t *testing.T) {
	p := testPage()
	p.Props = append([]Property{{Key: "book", Values: []string{"[[Dune]]"}},
		{Key: "author", Values: []string{"[[Frank Herbert]]"}, List: true}}, p.Props...)
	p.Links = []string{"[[2026-12-08]]", "[[Dune]]"}
	got := string(ObsidianMarkdown(p, nil))
	want := `---
excalidraw-plugin: parsed
tags:
  - excalidraw
book: "[[Dune]]"
author:
  - "[[Frank Herbert]]"
created: 2026-12-08T09:14
updated: 2026-12-08T10:02
source: kobo-draw
kobodraw-id: 20261208-091400-k7x2
---
==⚠  Switch to EXCALIDRAW VIEW in the MORE OPTIONS menu of this document. ⚠==

[[2026-12-08]]
[[Dune]]

# Excalidraw Data

## Text Elements
from the tablet ^abcdefgh

%%
## Drawing
` + "```json\n{\n\t\"type\": \"excalidraw\"\n}\n```\n%%"
	if got != want {
		t.Errorf("new file:\n%s\nwant:\n%s", got, want)
	}
	f, err := ParseObsidian([]byte(got))
	if err != nil {
		t.Fatal(err)
	}
	if f.commented || f.tail != "" || !strings.HasSuffix(f.Body(), "[[2026-12-08]]\n[[Dune]]\n\n") {
		t.Errorf("parsed back: commented %v tail %q body %q", f.commented, f.tail, f.Body())
	}
	p.Links = nil
	if again := string(ObsidianMarkdown(p, f)); again != got {
		t.Errorf("an unchanged note changes its file:\n%s", again)
	}
}

func TestObsidianFrontMatterMerge(t *testing.T) {
	in := "---\n\ntags: [excalidraw, mine]\ncreated: 2001-01-01T00:00\ncreated: 2002-01-01T00:00\nsource:\n  - somewhere\n- else\nmine: x\n\n---\n" +
		"text\n# Excalidraw Data\n## Drawing\n```json\n{}\n```\n%%"
	f, err := ParseObsidian([]byte(in))
	if err != nil {
		t.Fatal(err)
	}
	got := string(ObsidianMarkdown(testPage(), f))
	front := "---\nexcalidraw-plugin: parsed\n\ntags: [excalidraw, mine]\ncreated: 2026-12-08T09:14\nsource: kobo-draw\nmine: x\n" +
		"updated: 2026-12-08T10:02\nkobodraw-id: 20261208-091400-k7x2\n\n---\ntext\n# Excalidraw Data\n"
	if !strings.HasPrefix(got, front) {
		t.Errorf("merged front matter:\n%s\nwant it to start with:\n%s", got, front)
	}
}

func TestParseObsidianBackOfNoteVariants(t *testing.T) {
	drawing := "## Drawing\n```json\n{}\n```\n%%"
	cases := []struct {
		name, rest, body string
		commented        bool
	}{
		{"plain", "notice\n\ntext\n\n# Excalidraw Data\n## Text Elements\n%%\n" + drawing, "notice\n\ntext\n\n", false},
		{"commented", "text\n%%\n# Excalidraw Data\n" + drawing, "text\n", true},
		{"card", "## Card\nback\n#\n\n%%\n# Excalidraw Data\n" + drawing, "## Card\nback\n#\n\n", true},
		{"card without its line end", "back#\n%%\n# Excalidraw Data\n" + drawing, "back\n#\n", true},
		{"comment glued to text, kept as the plugin keeps it", "back%%\n# Excalidraw Data\n" + drawing, "back%%\n", false},
		{"comment and heading glued to text", "back%%\n\n%%\n# Excalidraw Data\n" + drawing, "back%%\n\n", true},
		{"heading glued without comment", "back# Excalidraw Data\n" + drawing, "back\n", false},
		{"no back of the note", "# Excalidraw Data\n" + drawing, "", false},
	}
	for _, c := range cases {
		f, err := ParseObsidian([]byte("---\nkobodraw-id: n1\n---\n" + c.rest))
		if err != nil {
			t.Errorf("%s: %v", c.name, err)
			continue
		}
		if f.Body() != c.body || f.commented != c.commented {
			t.Errorf("%s: body %q commented %v, want %q %v", c.name, f.Body(), f.commented, c.body, c.commented)
		}
	}
}

func TestParseObsidianRefusesWhatItCannotMerge(t *testing.T) {
	cases := map[string]error{
		"no front matter\n# Excalidraw Data\n## Drawing\n```json\n{}\n```\n%%":    ErrNoFrontMatter,
		"---\nkobodraw-id: n1\n# Excalidraw Data\n## Drawing\n```json\n{}\n```\n": ErrNoFrontMatter,
		"---\nkobodraw-id: n1\n---\nonly my text\n":                               ErrNoData,
		"---\nkobodraw-id: n1\n---\ntext\n# Excalidraw Data\n## Text Elements\n":  ErrNoDrawing,
		"---\r\nkobodraw-id: n1\r\n---\r\n# Excalidraw Data\r\n":                  ErrLineEnds,
	}
	for in, want := range cases {
		if _, err := ParseObsidian([]byte(in)); !errors.Is(err, want) {
			t.Errorf("%q: error %v, want %v", in, err, want)
		}
	}
}

func TestParseObsidianIDs(t *testing.T) {
	legacy := "---\n\nexcalidraw-plugin: parsed\ntags: [excalidraw]\n\n---\nnotice\n\n\n# Excalidraw Data\n\n## Text Elements\n%%\n" +
		"## Drawing\n```json\n{\"type\":\"excalidraw\",\"kobodraw\":{\"id\":\"old-1\"}}\n```\n%%"
	cases := map[string]string{
		legacy: "old-1",
		"---\nkobodraw-id: 'it''s'\n---\n# Excalidraw Data\n## Drawing\n```json\n{\"kobodraw\":{\"id\":\"x\"}}\n```\n": "it's",
		"---\nkobodraw-id: plain # comment\n---\n# Excalidraw Data\n## Drawing\n```json\n{}\n```\n":                    "plain",
		"---\ntitle: x\n---\n# Excalidraw Data\n## Drawing\n```compressed-json\nAAAA\n```\n":                           "",
	}
	for in, want := range cases {
		f, err := ParseObsidian([]byte(in))
		if err != nil {
			t.Errorf("%q: %v", in, err)
			continue
		}
		if f.NoteID() != want {
			t.Errorf("%q: id %q, want %q", in, f.NoteID(), want)
		}
	}
}

func TestYAMLScalarAndWikiLink(t *testing.T) {
	scalars := map[string]string{
		"kobo-draw":            "kobo-draw",
		"2026-12-08T09:14":     "2026-12-08T09:14",
		"20261109-143012-k7x2": "20261109-143012-k7x2",
		"12345":                `"12345"`,
		"1e5":                  `"1e5"`,
		"yes":                  `"yes"`,
		"[[Dune]]":             `"[[Dune]]"`,
		"a: b":                 `"a: b"`,
		"x #y":                 `"x #y"`,
		"":                     `""`,
		"quote \" & <b>":       `"quote \" & <b>"`,
		"line\nbreak":          `"line\nbreak"`,
	}
	for in, want := range scalars {
		if got := yamlScalar(in); got != want {
			t.Errorf("yamlScalar(%q) = %s, want %s", in, got, want)
		}
	}
	links := map[string]string{
		"Dune":                     "[[Dune]]",
		"Dune: Messiah":            "[[Dune Messiah]]",
		"  a [b] | c#d^e\nf  ":     "[[a b c d e f]]",
		"Ünïcödé ✏️":               "[[Ünïcödé ✏️]]",
		"[]|#":                     "",
		`what? "who" <x> a/b\c *d`: "[[what who x a b c d]]",
	}
	for in, want := range links {
		if got := WikiLink(in); got != want {
			t.Errorf("WikiLink(%q) = %q, want %q", in, got, want)
		}
	}
}
