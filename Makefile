NVIM ?= nvim

.PHONY: test test-lua test-go build fmt vet

## すべてのテスト
test: test-lua test-go

## Lua のテスト（headless nvim、依存なし）
test-lua:
	$(NVIM) --headless --clean -l tests/run.lua

## Go のテスト（単体 + headless nvim を使う結合テスト）
test-go:
	cd mcp && go test ./...

## MCP サーバーのビルド（bin/read-with-ai-mcp）
build:
	cd mcp && go build -o ../bin/read-with-ai-mcp ./cmd/read-with-ai-mcp

fmt:
	cd mcp && gofmt -w .

vet:
	cd mcp && go vet ./...
