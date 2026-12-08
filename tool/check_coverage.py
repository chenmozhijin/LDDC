#!/usr/bin/env python3
"""检查 LCOV 行、分支和改动行覆盖率，缺失生产文件不能静默通过。"""

from __future__ import annotations

import argparse
import ast
import fnmatch
import json
import posixpath
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path


GENERATED_PATTERNS = (
    "*.g.dart",
    "*.freezed.dart",
    "*/l10n/app_localizations*.dart",
)


@dataclass
class CoverageFile:
    lines: dict[int, int] = field(default_factory=dict)
    branches: dict[tuple[int, str, str], int] = field(default_factory=dict)


def normalize_path(value: str) -> str:
    return posixpath.normpath(value.replace("\\", "/").removeprefix("./"))


def is_generated(path: str) -> bool:
    return any(fnmatch.fnmatch(path, pattern) for pattern in GENERATED_PATTERNS)


def qualify_source(source: str, prefix: str) -> str | None:
    normalized = normalize_path(source)
    normalized_prefix = normalize_path(prefix).strip("./")
    is_absolute = re.match(r"^[A-Za-z]:/|^/", normalized) is not None
    if is_absolute:
        if normalized_prefix:
            # Dart VM 会把被测 package 依赖的其他 package 也写进同一 LCOV。
            # 只有绝对路径最后一次出现当前 scope 目录时才归入本 scope；使用
            # rfind 可避免应用目录 `lddc` 误命中仓库上层同名目录。
            haystack = f"/{normalized}"
            marker = f"/{normalized_prefix}/"
            marker_index = haystack.casefold().rfind(marker.casefold())
            if marker_index < 0:
                return None
            normalized = haystack[marker_index + 1 :]
        else:
            marker_index = normalized.rfind("/lib/")
            if marker_index >= 0:
                normalized = normalized[marker_index + 1 :]
    elif normalized_prefix:
        if normalized.startswith(f"{normalized_prefix}/"):
            pass
        elif normalized.startswith("lib/"):
            normalized = f"{normalized_prefix}/{normalized}"
        else:
            # 已带其他 workspace package 前缀的相对路径同样属于依赖源码。
            return None
    return normalize_path(normalized)


def parse_input_spec(value: str) -> tuple[Path, str]:
    if "=" not in value:
        return Path(value), ""
    path, prefix = value.rsplit("=", 1)
    return Path(path), prefix


def find_missing_sources(
    coverage: dict[str, CoverageFile], source_specs: list[str]
) -> list[str]:
    missing: list[str] = []
    for raw_spec in source_specs:
        root, prefix = parse_input_spec(raw_spec)
        if not root.is_dir():
            missing.append(f"<source-root-not-found:{root}>")
            continue
        for path in root.rglob("*.dart"):
            relative = normalize_path(str(path.relative_to(root)))
            qualified = normalize_path(f"{prefix}/{relative}") if prefix else relative
            if is_generated(qualified) or path.name.endswith(("_web.dart", "_stub.dart")):
                continue
            if qualified not in coverage and source_has_executable_code(path):
                missing.append(qualified)
    return sorted(missing)


def source_has_executable_code(path: Path) -> bool:
    source = path.read_text(encoding="utf-8")
    source_without_directives = re.sub(
        r"(?ms)^\s*(?:import|export|part)\b.*?;",
        "",
        source,
    )
    # 纯 barrel、类型声明和常量文件不会产生 VM 行覆盖记录。只要求含控制流、
    # 返回、异常或表达式函数体的文件进入 LCOV，避免把不可执行行算作漏测。
    return bool(
        re.search(
            r"(?:=>|\b(?:return|throw|if|for|while|switch|try|await|yield)\b)",
            source_without_directives,
        )
    )


def parse_lcov(path: Path, prefix: str) -> dict[str, CoverageFile]:
    files: dict[str, CoverageFile] = {}
    current: CoverageFile | None = None
    for raw_line in path.read_text(encoding="utf-8").splitlines():
        if raw_line.startswith("SF:"):
            source = qualify_source(raw_line[3:], prefix)
            current = (
                None
                if source is None or is_generated(source)
                else files.setdefault(source, CoverageFile())
            )
        elif current is not None and raw_line.startswith("DA:"):
            line, hits, *_ = raw_line[3:].split(",")
            line_number = int(line)
            current.lines[line_number] = max(current.lines.get(line_number, 0), int(hits))
        elif current is not None and raw_line.startswith("BRDA:"):
            line, block, branch, hits = raw_line[5:].split(",")
            key = (int(line), block, branch)
            parsed_hits = 0 if hits == "-" else int(hits)
            current.branches[key] = max(current.branches.get(key, 0), parsed_hits)
    return files


def merge_coverage(target: dict[str, CoverageFile], source: dict[str, CoverageFile]) -> None:
    for path, incoming in source.items():
        merged = target.setdefault(path, CoverageFile())
        for line, hits in incoming.lines.items():
            merged.lines[line] = max(merged.lines.get(line, 0), hits)
        for branch, hits in incoming.branches.items():
            merged.branches[branch] = max(merged.branches.get(branch, 0), hits)


def percentage(hit: int, total: int) -> float:
    return 100.0 if total == 0 else hit * 100.0 / total


def parse_diff(path: Path) -> dict[str, dict[int, str]]:
    diff_text = path.read_text(encoding="utf-8")
    changed: dict[str, dict[int, str]] = {}
    current_path: str | None = None
    next_line: int | None = None
    old_remaining = 0
    new_remaining = 0
    file_count = 0
    has_old_path = False
    has_new_path = False
    has_hunk = False
    has_metadata = False
    in_binary_patch = False
    hunk_pattern = re.compile(
        r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"
    )

    def finish_hunk() -> None:
        if old_remaining != 0 or new_remaining != 0:
            raise ValueError("改动 diff 的 hunk 行数与头部不一致")

    def finish_file() -> None:
        finish_hunk()
        if not (has_old_path and has_new_path) and not has_metadata:
            raise ValueError("改动 diff 的文件段缺少有效路径或文件元数据")
        if has_old_path != has_new_path:
            raise ValueError("改动 diff 的旧路径和新路径不完整")
        if has_old_path and not has_hunk and not has_metadata:
            raise ValueError("改动 diff 的文件路径后没有内容 hunk")

    for raw_line in diff_text.splitlines():
        if raw_line.startswith("diff --git "):
            if file_count:
                finish_file()
            file_count += 1
            current_path = None
            next_line = None
            old_remaining = 0
            new_remaining = 0
            has_old_path = False
            has_new_path = False
            has_hunk = False
            has_metadata = False
            in_binary_patch = False
            continue

        if file_count == 0:
            if raw_line.strip():
                raise ValueError("改动 diff 不含 git 文件段")
            continue

        if raw_line.startswith(("--- ", "+++ ")):
            finish_hunk()
            if raw_line.startswith("--- "):
                if has_old_path or has_new_path:
                    raise ValueError("改动 diff 的旧路径重复或顺序错误")
                has_old_path = True
            else:
                if not has_old_path or has_new_path:
                    raise ValueError("改动 diff 的新路径重复或顺序错误")
                has_new_path = True
                candidate = raw_line[4:].strip()
                if candidate.startswith('"'):
                    try:
                        candidate = ast.literal_eval(candidate)
                    except (SyntaxError, ValueError) as error:
                        raise ValueError("改动 diff 的新路径转义无效") from error
                current_path = (
                    None
                    if candidate == "/dev/null"
                    else normalize_path(candidate.removeprefix("b/"))
                )
            next_line = None
            continue

        match = hunk_pattern.match(raw_line)
        if match:
            finish_hunk()
            if not (has_old_path and has_new_path):
                raise ValueError("改动 diff 的 hunk 前缺少完整文件路径")
            next_line = int(match.group(3))
            old_remaining = int(match.group(2) or 1)
            new_remaining = int(match.group(4) or 1)
            has_hunk = True
            in_binary_patch = False
            continue

        if raw_line.startswith("\\ No newline at end of file"):
            if next_line is None:
                raise ValueError("改动 diff 的换行标记不属于 hunk")
            continue

        if raw_line.startswith("Binary files ") or raw_line == "GIT binary patch":
            finish_hunk()
            has_metadata = True
            in_binary_patch = raw_line == "GIT binary patch"
            next_line = None
            continue

        if raw_line.startswith(
            (
                "index ",
                "old mode ",
                "new mode ",
                "new file mode ",
                "deleted file mode ",
                "similarity index ",
                "dissimilarity index ",
                "rename from ",
                "rename to ",
                "copy from ",
                "copy to ",
                "literal ",
                "delta ",
            )
        ):
            has_metadata = True
            continue

        if in_binary_patch:
            continue

        if raw_line.startswith("+") and not raw_line.startswith("+++"):
            if next_line is None or new_remaining <= 0:
                raise ValueError("改动 diff 的新增行不属于有效 hunk")
            if current_path is not None:
                changed.setdefault(current_path, {})[next_line] = raw_line[1:]
            next_line += 1
            new_remaining -= 1
        elif raw_line.startswith("-") and not raw_line.startswith("---"):
            if next_line is None or old_remaining <= 0:
                raise ValueError("改动 diff 的删除行不属于有效 hunk")
            old_remaining -= 1
        elif raw_line.startswith(" "):
            if next_line is None or old_remaining <= 0 or new_remaining <= 0:
                raise ValueError("改动 diff 的上下文行不属于有效 hunk")
            next_line += 1
            old_remaining -= 1
            new_remaining -= 1
        elif raw_line.strip():
            raise ValueError(f"改动 diff 包含无法识别的行: {raw_line[:80]}")

    if file_count:
        finish_file()
    elif diff_text.strip():
        raise ValueError("改动 diff 不含 git 文件段")
    return changed


def looks_executable(content: str) -> bool:
    stripped = content.strip()
    if not stripped:
        return False
    ignored_prefixes = (
        "//",
        "///",
        "/*",
        "*",
        "*/",
        "import ",
        "export ",
        "part ",
        "library ",
        "@",
    )
    return not stripped.startswith(ignored_prefixes) and stripped not in {"{", "}", "};"}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--input", action="append", required=True, help="LCOV路径[=仓库前缀]")
    parser.add_argument("--minimum-line", type=float)
    parser.add_argument("--minimum-branch", type=float)
    parser.add_argument("--threshold-config", type=Path)
    parser.add_argument("--scope")
    parser.add_argument(
        "--require-source-root",
        action="append",
        default=[],
        help="要求进入 LCOV 的源码目录[=仓库前缀]",
    )
    parser.add_argument("--diff", type=Path)
    parser.add_argument("--minimum-changed-line", type=float, default=80.0)
    args = parser.parse_args()

    minimum_line = args.minimum_line
    minimum_branch = args.minimum_branch
    minimum_changed_line = args.minimum_changed_line
    if args.threshold_config is not None:
        thresholds = json.loads(args.threshold_config.read_text(encoding="utf-8"))
        minimum_changed_line = float(thresholds["changedLines"])
        if args.scope is not None:
            scope = thresholds["scopes"].get(args.scope)
            if scope is None:
                parser.error(f"threshold config 不包含 scope={args.scope}")
            minimum_line = float(scope["minimumLine"])
            minimum_branch = float(scope["minimumBranch"])

    coverage: dict[str, CoverageFile] = {}
    failures: list[str] = []
    for raw_spec in args.input:
        path, prefix = parse_input_spec(raw_spec)
        if not path.is_file():
            failures.append(f"覆盖率文件不存在: {path}")
            continue
        merge_coverage(coverage, parse_lcov(path, prefix))

    line_total = sum(len(item.lines) for item in coverage.values())
    line_hit = sum(sum(hits > 0 for hits in item.lines.values()) for item in coverage.values())
    branch_total = sum(len(item.branches) for item in coverage.values())
    branch_hit = sum(sum(hits > 0 for hits in item.branches.values()) for item in coverage.values())
    line_rate = percentage(line_hit, line_total)
    branch_rate = percentage(branch_hit, branch_total)
    print(f"line coverage: {line_hit}/{line_total} ({line_rate:.2f}%)")
    print(f"branch coverage: {branch_hit}/{branch_total} ({branch_rate:.2f}%)")

    if line_total == 0:
        failures.append("LCOV 没有行覆盖数据")
    if minimum_line is not None and line_rate < minimum_line:
        failures.append(f"行覆盖率 {line_rate:.2f}% 低于 {minimum_line:.2f}%")
    if minimum_branch is not None:
        if branch_total == 0:
            failures.append("要求分支门槛但 LCOV 没有 BRDA 数据")
        elif branch_rate < minimum_branch:
            failures.append(f"分支覆盖率 {branch_rate:.2f}% 低于 {minimum_branch:.2f}%")

    missing_sources = find_missing_sources(coverage, args.require_source_root)
    if missing_sources:
        preview = ", ".join(missing_sources[:20])
        suffix = "" if len(missing_sources) <= 20 else f" 等 {len(missing_sources)} 个文件"
        failures.append(f"生产源码没有进入 LCOV: {preview}{suffix}")

    if args.diff is not None:
        if not args.diff.is_file():
            failures.append(f"改动覆盖率输入不存在: {args.diff}")
        else:
            try:
                changed = parse_diff(args.diff)
            except (UnicodeDecodeError, ValueError) as error:
                failures.append(f"改动覆盖率 diff 格式无效: {error}")
            else:
                changed_total = 0
                changed_hit = 0
                missing_files: list[str] = []
                for source_path, lines in changed.items():
                    if not source_path.endswith(".dart") or "/lib/" not in f"/{source_path}":
                        continue
                    if is_generated(source_path):
                        continue
                    item = coverage.get(source_path)
                    if item is None:
                        # 平台条件实现可能不会加载到本次运行的 VM。
                        if source_path.endswith(("_web.dart", "_stub.dart")):
                            continue
                        source_file = Path(source_path)
                        # 常量和纯类型声明没有 VM 计数。
                        if any(looks_executable(content) for content in lines.values()) and (
                            not source_file.is_file() or source_has_executable_code(source_file)
                        ):
                            missing_files.append(source_path)
                        continue
                    for line_number in lines:
                        if line_number not in item.lines:
                            continue
                        changed_total += 1
                        changed_hit += item.lines[line_number] > 0
                changed_rate = percentage(changed_hit, changed_total)
                print(
                    f"changed line coverage: {changed_hit}/{changed_total} "
                    f"({changed_rate:.2f}%)"
                )
                if missing_files:
                    failures.append(
                        "改动的生产文件完全没有覆盖记录: "
                        + ", ".join(sorted(missing_files))
                    )
                if changed_total > 0 and changed_rate < minimum_changed_line:
                    failures.append(
                        f"改动行覆盖率 {changed_rate:.2f}% "
                        f"低于 {minimum_changed_line:.2f}%"
                    )

    if failures:
        for failure in failures:
            print(f"ERROR: {failure}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
