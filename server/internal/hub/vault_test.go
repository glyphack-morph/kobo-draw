package hub

import (
	"os"
	"path/filepath"
	"testing"
)

func TestVaultFindsLinksLikeObsidian(t *testing.T) {
	base := t.TempDir()
	root := filepath.Join(base, "vault")
	exportDir := filepath.Join(root, "Drawings", "Kobo")
	files := []string{
		"attachments/Pasted Image 1.png", "Drawings/Kobo/kobodraw-files/abc.png", "Drawings/Kobo/abc.png",
		"Drawings/Kobo/next.png", "Deep/a/same.png", "same.png", ".trash/hidden.png",
	}
	for _, f := range append(files, "../secret.png", "../outside/pic.png") {
		p := filepath.Join(root, f)
		os.MkdirAll(filepath.Dir(p), 0o755)
		os.WriteFile(p, []byte("x"), 0o644)
	}
	os.Mkdir(filepath.Join(root, ".obsidian"), 0o755)
	os.Symlink(filepath.Join(base, "secret.png"), filepath.Join(root, "link.png"))
	os.Symlink(filepath.Join(base, "outside"), filepath.Join(root, "linked"))

	v := openVault(exportDir)
	if v.root != root {
		t.Fatalf("vault root %s, want %s", v.root, root)
	}
	for link, want := range map[string]string{
		"Pasted Image 1.png":                   "attachments/Pasted Image 1.png",
		"pasted image 1.PNG":                   "attachments/Pasted Image 1.png",
		"attachments/Pasted Image 1.png":       "attachments/Pasted Image 1.png",
		"../../attachments/Pasted Image 1.png": "attachments/Pasted Image 1.png",
		"abc.png":                              "Drawings/Kobo/kobodraw-files/abc.png",
		"next.png":                             "Drawings/Kobo/next.png",
		"Kobo/next.png":                        "Drawings/Kobo/next.png",
		"same.png":                             "same.png",
		"hidden.png":                           "",
		"link.png":                             "",
		"linked/pic.png":                       "",
		"../../../secret.png":                  "",
	} {
		got, err := v.find(link, exportDir)
		if want == "" {
			if err == nil {
				t.Errorf("%q found %s", link, got)
			}
			continue
		}
		if err != nil || got != filepath.Join(root, want) {
			t.Errorf("%q: %s %v, want %s", link, got, err, want)
		}
	}
	if openVault(base).root != base {
		t.Error("a folder outside a vault is not its own root")
	}
}
