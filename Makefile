SHELL := /bin/bash
.DEFAULT_GOAL := help

PYTHON ?= python3
NODE ?= node
CONFIGURATION ?= Debug
BROWSER ?=

.PHONY: help check syntax build build-app build-wifi test test-shell test-app test-wifi test-wifi-js test-wifi-native test-integration

help:
	@printf '%s\n' \
	  'make check             语法检查、全部本地测试及两个 macOS 应用构建' \
	  'make build             构建 So Tools 和 Chrome WiFi Guard' \
	  'make test              运行 Shell、Swift、扩展和 Native Messaging 测试' \
	  'make test-shell        运行配置修复、旧配置迁移和状态栏测试' \
	  'make test-app          运行 So Tools Swift 行为测试' \
	  'make test-wifi         构建并测试 Chrome WiFi Guard' \
	  'make test-integration  使用隔离的 Chrome 资料运行浏览器联动测试' \
	  '覆盖变量：PYTHON、NODE、CONFIGURATION、BROWSER（浏览器可执行文件）'

check: syntax test build

syntax:
	@for script in fix-settings.sh statusline/*.sh; do bash -n "$$script" || exit; done
	@for script in chrome-wifi-guard/extension/*.js; do "$(NODE)" --check "$$script" || exit; done
	@"$(PYTHON)" -c 'import ast, json; from pathlib import Path; roots = [Path("tests"), Path("chrome-wifi-guard"), Path("SoTools/SoTools/Assets.xcassets")]; files = [p for root in roots for p in root.rglob("*") if not {".build", "__pycache__"}.intersection(p.parts)]; [ast.parse(p.read_text(), filename=str(p)) for p in files if p.suffix == ".py"]; [json.loads(p.read_text()) for p in files if p.suffix == ".json"]; print("Shell / JavaScript / Python / JSON 语法检查通过")'
	@plutil -lint SoTools/SoTools/Info.plist SoTools/SoTools.xcodeproj/project.pbxproj chrome-wifi-guard/native/Info.plist

build: build-app build-wifi

build-app:
	xcodebuild -quiet -project SoTools/SoTools.xcodeproj -scheme SoTools \
	  -configuration "$(CONFIGURATION)" -destination 'generic/platform=macOS' \
	  -derivedDataPath .build/SoTools CODE_SIGNING_ALLOWED=NO build

build-wifi:
	"$(PYTHON)" chrome-wifi-guard/manage.py build

test: test-shell test-app test-wifi

test-shell: build-app
	"$(PYTHON)" -m unittest discover -s tests -p 'test_*.py' -v

test-app:
	@mkdir -p .build/tests
	@set -e; for test in SoTools/SoToolsTests/*Behavior.swift; do \
	  name=$$(basename "$$test" .swift); \
	  printf 'Swift: %s\n' "$$name"; \
	  xcrun swiftc -swift-version 5 -parse-as-library \
	    SoTools/SoTools/Interface/PanelFocusAutoCloser.swift \
	    SoTools/SoTools/ClaudeCode/SettingsManager.swift SoTools/SoTools/ClaudeCode/SettingsWatcher.swift SoTools/SoTools/ClaudeCode/SettingsStore.swift \
	    "$$test" -o ".build/tests/$$name"; \
	  ".build/tests/$$name"; \
	done

test-wifi: test-wifi-js test-wifi-native

test-wifi-js:
	"$(NODE)" --test chrome-wifi-guard/tests/guard.test.mjs

test-wifi-native: build-wifi
	"$(PYTHON)" -m unittest discover -s chrome-wifi-guard/tests -p 'test_*.py' -v

test-integration: build-wifi
	"$(PYTHON)" chrome-wifi-guard/tests/integration.py $(if $(BROWSER),--browser "$(BROWSER)")
