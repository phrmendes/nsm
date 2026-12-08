package main

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"os"
	"path/filepath"
	"testing"
)

type archiveEntry struct {
	name string
	kind byte
	link string
	body string
}

func archive(t *testing.T, entries []archiveEntry) *bytes.Reader {
	t.Helper()
	var data bytes.Buffer
	zipped := gzip.NewWriter(&data)
	writer := tar.NewWriter(zipped)
	for _, entry := range entries {
		header := &tar.Header{Name: entry.name, Typeflag: entry.kind, Linkname: entry.link, Mode: 0o755, Size: int64(len(entry.body))}
		if err := writer.WriteHeader(header); err != nil {
			t.Fatal(err)
		}
		if _, err := writer.Write([]byte(entry.body)); err != nil {
			t.Fatal(err)
		}
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := zipped.Close(); err != nil {
		t.Fatal(err)
	}
	return bytes.NewReader(data.Bytes())
}

func TestExtractRejectsChainedSymlinkEscape(t *testing.T) {
	parent := t.TempDir()
	folder := filepath.Join(parent, "bundle")
	outside := filepath.Join(parent, "outside")
	if err := os.MkdirAll(outside, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(folder, 0o755); err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(outside, "sentinel")
	if err := os.WriteFile(file, []byte("keep"), 0o600); err != nil {
		t.Fatal(err)
	}
	entries := []archiveEntry{
		{name: "a", kind: tar.TypeSymlink, link: "."},
		{name: "b", kind: tar.TypeDir},
		{name: "a/b/escape", kind: tar.TypeSymlink, link: "../../outside"},
		{name: "a/b/escape/sentinel", kind: tar.TypeReg, body: "changed"},
	}
	if err := extract(archive(t, entries), folder); err == nil {
		t.Error("expected an error for a symlink that escapes the bundle")
	}
	content, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if string(content) != "keep" {
		t.Errorf("outside file changed to %q", content)
	}
}

func TestExtractBundle(t *testing.T) {
	folder := t.TempDir()
	entries := []archiveEntry{
		{name: "bin", kind: tar.TypeDir},
		{name: "bin/nu", kind: tar.TypeReg, body: "executable"},
		{name: "share/nsm/cli/main.nu", kind: tar.TypeReg, body: "script"},
	}
	if err := extract(archive(t, entries), folder); err != nil {
		t.Fatal(err)
	}
	content, err := os.ReadFile(filepath.Join(folder, "share/nsm/cli/main.nu"))
	if err != nil || string(content) != "script" {
		t.Fatalf("script = %q, error = %v", content, err)
	}
}
