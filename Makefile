NVIM ?= nvim

.PHONY: test test-lua test-go test-integration build fmt vet

## すべてのテスト
test: test-lua test-go test-integration

## Lua のテスト（headless nvim、依存なし）
test-lua:
	$(NVIM) --headless --clean -l tests/run.lua

## Go の単体テスト（nvim を使わない）
test-go:
	cd mcp && go test ./...

## Go の結合テスト（headless nvim を起動する。//go:build integration のファイル）
test-integration:
	cd mcp && go test -tags integration ./...

## MCP サーバーのビルド（bin/read-with-ai-mcp）
build:
	cd mcp && go build -o ../bin/read-with-ai-mcp ./cmd/read-with-ai-mcp

fmt:
	cd mcp && gofmt -w .

vet:
	cd mcp && go vet ./... && go vet -tags integration ./...
