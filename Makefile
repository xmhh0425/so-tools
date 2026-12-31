SHELL := /bin/bash
.DEFAULT_GOAL := help

PYTHON ?= python3
NODE ?= node
CONFIGURATION ?= Release
BROWSER ?=

.PHONY: help check syntax build install status uninstall test-install build-app build-wifi test test-shell test-app test-wifi test-wifi-js test-wifi-native test-integration

help:
	@printf '%s\n' \
	  'make check             语法检查、构建 So Tools 和扩展、运行本地测试' \
	  'make build             生成 .build/dist/So Tools.app 和 extension/' \
	  'make install           安装或升级应用和扩展，迁移旧配置并注册登录启动项' \
	  'make status            查看安装、目标资料和本机消息注册状态' \
	  'make uninstall         停用本机消息注册与登录启动项，保留应用和配置' \
	  'make test              运行 Shell、Swift、扩展和 Native Messaging 测试' \
	  'make test-shell        运行配置修复、旧配置迁移和状态栏测试' \
	  'make test-app          运行 So Tools Swift 行为测试' \
	  'make test-install      使用临时目录验证安装、升级、回滚和停用' \
	  'make test-wifi         验证扩展规则和 So Tools 本机消息通道' \
	  'make test-integration  使用隔离的 Chrome 资料运行浏览器联动测试' \
	  '覆盖变量：PYTHON、NODE、CONFIGURATION、BROWSER（浏览器可执行文件）'

check: syntax test build

syntax:
	@for script in fix-settings.sh statusline/*.sh; do bash -n "$$script" || exit; done
	@for script in chrome-wifi-guard/extension/*.js; do "$(NODE)" --check "$$script" || exit; done
	@"$(PYTHON)" -c 'import ast, json; from pathlib import Path; roots = [Path("tests"), Path("chrome-wifi-guard"), Path("SoTools/SoTools/Assets.xcassets")]; files = [p for root in roots for p in root.rglob("*") if not {".build", "__pycache__"}.intersection(p.parts)]; [ast.parse(p.read_text(), filename=str(p)) for p in files if p.suffix == ".py"]; [json.loads(p.read_text()) for p in files if p.suffix == ".json"]; print("Shell / JavaScript / Python / JSON 语法检查通过")'
	@plutil -lint SoTools/SoTools/Info.plist SoTools/SoTools.xcodeproj/project.pbxproj

build:
	"$(PYTHON)" chrome-wifi-guard/manage.py build --configuration "$(CONFIGURATION)"

build-app build-wifi: build

install: build

install status uninstall:
	"$(PYTHON)" chrome-wifi-guard/manage.py "$@"

test: test-shell test-app test-wifi test-install

test-shell: build
	"$(PYTHON)" -m unittest discover -s tests -p 'test_*.py' -v

test-app:
	@mkdir -p .build/tests
	@set -e; for test in SoTools/SoToolsTests/*Behavior.swift; do \
	  name=$$(basename "$$test" .swift); \
	  printf 'Swift: %s\n' "$$name"; \
	  xcrun swiftc -swift-version 5 -parse-as-library \
	    SoTools/SoTools/Interface/PanelFocusAutoCloser.swift SoTools/SoTools/Network/NetworkPolicy.swift \
	    SoTools/SoTools/ClaudeCode/SettingsManager.swift SoTools/SoTools/ClaudeCode/SettingsWatcher.swift SoTools/SoTools/ClaudeCode/SettingsStore.swift \
	    "$$test" -o ".build/tests/$$name"; \
	  ".build/tests/$$name"; \
	done

test-install: build
	@mkdir -p .build/tests
	xcrun swiftc -swift-version 5 -parse-as-library \
	  SoTools/SoTools/Installation/*.swift SoTools/SoTools/Network/NetworkPolicy.swift \
	  SoTools/SoTools/ClaudeCode/SettingsManager.swift SoTools/SoTools/ClaudeCode/SettingsWatcher.swift \
	  SoTools/SoToolsTests/InstallationTests.swift -o .build/tests/InstallationTests
	.build/tests/InstallationTests

test-wifi: test-wifi-js test-wifi-native

test-wifi-js:
	"$(NODE)" --test chrome-wifi-guard/tests/guard.test.mjs

test-wifi-native: build
	"$(PYTHON)" -m unittest discover -s chrome-wifi-guard/tests -p 'test_*.py' -v

test-integration: build
	"$(PYTHON)" chrome-wifi-guard/tests/integration.py $(if $(BROWSER),--browser "$(BROWSER)")
