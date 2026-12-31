# Linux here has gtk3/webkit2gtk-4.1 but not webkitgtk-6.0, so Go builds on Linux need the gtk3 tag.
tags := if os() == "linux" { "-tags gtk3" } else { "" }
bindflags := if os() == "linux" { "-f '-tags gtk3'" } else { "" }

default:
    @just --list

# install the wails3 CLI and the frontend dependencies
setup:
    go install {{tags}} github.com/wailsapp/wails/v3/cmd/wails3@v3.0.0
    yarn --cwd frontend install

# regenerate frontend/bindings after changing logservice.go
bindings:
    wails3 generate bindings {{bindflags}} -ts -i

# build the frontend into frontend/dist (embedded by the Go binary)
frontend: bindings
    yarn --cwd frontend build

# the version shown in the title bar: the git tag, else the short commit, else "dev"
version := `git describe --tags --always --dirty 2>/dev/null || echo dev`

# build bin/logcrawler
build: frontend
    go build {{tags}} -ldflags "-X main.version={{version}}" -o bin/logcrawler .

# build bin/logcrawler.exe for Windows; works from Linux because Wails on Windows needs no cgo
build-windows: frontend
    CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -ldflags "-H windowsgui -X main.version={{version}}" -o bin/logcrawler.exe .

# live dev: Vite hot reload for the frontend, Go rebuild and restart on .go changes
dev:
    {{ if os() == "linux" { "EXTRA_TAGS=gtk3 " } else { "" } }}wails3 dev -config ./build/config.yml -port 9245

# build and run, optionally opening a log: just run testdata/raw/x.log
run *args: build
    ./bin/logcrawler {{args}}

# Go tests, the Svelte type check, and the frontend unit tests
test: bindings
    go test ./internal/...
    yarn --cwd frontend run check
    yarn --cwd frontend run test

# regenerate testdata/fixtures from testdata/raw through the redaction tool; READ THEM before committing
fixtures:
    go run ./cmd/redact -o testdata/fixtures testdata/raw/*.log

# eslint and a prettier check
lint:
    yarn --cwd frontend run lint
    yarn --cwd frontend run format:check
    gofmt -l internal cmd *.go

# format the frontend
fmt:
    yarn --cwd frontend run format
    gofmt -w internal cmd *.go

vet:
    go vet {{tags}} ./...

# CI entry point for any provider: run recipes (default: the whole check and build) with the CI
# environment. Caches live in $CI_CACHE, outside the workspace, so fresh checkouts reuse downloads.
ci *steps="check-deps ci-setup lint test build build-windows vet":
    #!/usr/bin/env bash
    set -euo pipefail
    cache=${CI_CACHE:-$HOME/.cache/logcrawler}
    export CGO_ENABLED=1
    export GOFLAGS=-buildvcs=false
    export GOCACHE="$cache/go-build"
    export GOPATH="$cache/go"
    export PATH="$GOPATH/bin:$PATH"
    "{{just_executable()}}" {{steps}}

# fail with a clear message if a system package for the Linux cgo build is missing
check-deps:
    #!/usr/bin/env bash
    set -euo pipefail
    command -v gcc >/dev/null || { echo "gcc missing: apt install build-essential"; exit 1; }
    command -v pkg-config >/dev/null || { echo "pkg-config missing: apt install pkg-config"; exit 1; }
    pkg-config --exists gtk+-3.0 || { echo "gtk3 headers missing: apt install libgtk-3-dev"; exit 1; }
    pkg-config --exists webkit2gtk-4.1 || { echo "webkit2gtk headers missing: apt install libwebkit2gtk-4.1-dev"; exit 1; }

# setup with retries (downloads time out now and then); yarn.lock must not change
ci-setup:
    #!/usr/bin/env bash
    set -euo pipefail
    for attempt in 1 2 3; do
        if "{{just_executable()}}" setup; then
            git diff --exit-code -- frontend/yarn.lock
            exit 0
        fi
        echo "setup failed (attempt $attempt of 3)"
        sleep 15
    done
    exit 1

# copy the built binaries into dist/ under their release names
dist:
    rm -rf dist
    mkdir dist
    cp bin/logcrawler dist/logcrawler-linux-x64
    cp bin/logcrawler.exe dist/logcrawler-windows-x64.exe

# attach dist/ to the GitHub release for a tag (needs GH_TOKEN)
release tag: dist
    ci/github-release.sh "{{tag}}" dist/logcrawler-linux-x64 dist/logcrawler-windows-x64.exe
