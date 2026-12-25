// Package registry discovers running Neovims registered by the Lua plugin.
package registry

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
)

// Entry describes one Neovim as published by the plugin.
type Entry struct {
	Socket    string
	PID       int
	CWD       string
	UpdatedAt float64
}

// DefaultDir returns the servers directory under Neovim's state directory.
func DefaultDir() (string, error) {
	state := os.Getenv("XDG_STATE_HOME")
	if state == "" {
		home, err := os.UserHomeDir()
		if err != nil {
			return "", fmt.Errorf("finding home directory: %w", err)
		}
		state = filepath.Join(home, ".local", "state")
	}
	return filepath.Join(state, "nvim", "explore-with-ai", "servers"), nil
}

// Candidates returns live Neovims at or above cwd, newest first,
// breaking timestamp ties by descending PID.
func Candidates(dir, cwd string) ([]Entry, error) {
	return candidates(dir, cwd, func(pid int) error { return syscall.Kill(pid, 0) })
}

func resolveDir(dir string) (string, error) {
	if !filepath.IsAbs(dir) {
		wd, err := os.Getwd()
		if err != nil {
			return "", fmt.Errorf("getting working directory: %w", err)
		}
		// Keep ".." intact until symlinks in preceding components are resolved.
		dir = wd + string(filepath.Separator) + dir
	}
	return filepath.EvalSymlinks(dir)
}

func candidates(dir, cwd string, probe func(int) error) ([]Entry, error) {
	current, err := resolveDir(cwd)
	if err != nil {
		return nil, fmt.Errorf("resolving current directory: %w", err)
	}
	files, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, fmt.Errorf("reading servers directory: %w", err)
	}

	var matches []Entry
	for _, file := range files {
		if !strings.HasSuffix(file.Name(), ".json") {
			continue
		}
		path := filepath.Join(dir, file.Name())
		entry, err := readEntry(path)
		if err != nil {
			slog.Debug("Skipping registry file", "path", path, "error", err)
			continue
		}
		if err := probe(entry.PID); err != nil && err != syscall.EPERM {
			continue
		}
		if contains(entry.CWD, current) {
			matches = append(matches, entry)
		}
	}
	slices.SortFunc(matches, func(a, b Entry) int {
		return cmp.Or(cmp.Compare(b.UpdatedAt, a.UpdatedAt), cmp.Compare(b.PID, a.PID))
	})
	return matches, nil
}

func contains(dir, current string) bool {
	base, err := os.Stat(dir)
	if err != nil || !base.IsDir() {
		return false
	}
	// Symlink resolution can leave different spellings on case-insensitive volumes.
	for {
		info, err := os.Stat(current)
		if err == nil && os.SameFile(base, info) {
			return true
		}
		parent := filepath.Dir(current)
		if parent == current {
			return false
		}
		current = parent
	}
}

func readEntry(path string) (Entry, error) {
	info, err := os.Stat(path)
	if err != nil {
		return Entry{}, fmt.Errorf("checking entry: %w", err)
	}
	if !info.Mode().IsRegular() {
		return Entry{}, errors.New("registry entry is not a regular file")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return Entry{}, fmt.Errorf("reading entry: %w", err)
	}
	// Decode directly into pid_t range so a large PID cannot wrap to -1 in kill.
	var raw struct {
		Socket    string   `json:"socket"`
		PID       int32    `json:"pid"`
		CWD       string   `json:"cwd"`
		UpdatedAt *float64 `json:"updated_at"`
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		return Entry{}, fmt.Errorf("decoding entry: %w", err)
	}
	if raw.Socket == "" || raw.PID <= 0 || !filepath.IsAbs(raw.CWD) || raw.UpdatedAt == nil {
		return Entry{}, errors.New("missing or invalid registry fields")
	}
	return Entry{Socket: raw.Socket, PID: int(raw.PID), CWD: raw.CWD, UpdatedAt: *raw.UpdatedAt}, nil
}
