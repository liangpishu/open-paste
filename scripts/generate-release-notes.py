#!/usr/bin/env python3
"""Generate GitHub Release notes for OpenPaste from CHANGELOG.md (with git log fallback)."""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

VERSION_RE = re.compile(r"\b(v\d+\.\d+\.\d+)\b")


def run_git(*args: str, cwd: Path) -> str:
    result = subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        check=False,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        return ""
    return result.stdout.strip()


def resolve_repo_slug(cwd: Path, explicit: str | None) -> str:
    if explicit:
        return explicit
    env_repo = os.environ.get("GITHUB_REPOSITORY", "").strip()
    if env_repo:
        return env_repo
    remote = run_git("remote", "get-url", "origin", cwd=cwd)
    match = re.search(r"github\.com[:/]([^/]+/[^/.]+?)(?:\.git)?$", remote)
    return match.group(1) if match else ""


def resolve_prev_tag(cwd: Path, tag: str) -> str | None:
    raw = run_git("tag", "--list", "v*", "--sort=v:refname", cwd=cwd)
    tags = [line.strip() for line in raw.splitlines() if line.strip()]
    if not tags:
        return None
    if tag in tags:
        idx = tags.index(tag)
        return tags[idx - 1] if idx > 0 else None
    return tags[-1]


def parse_changelog_sections(changelog_path: Path) -> list[tuple[str | None, str]]:
    """Return ordered list of (version_tag_or_None, cleaned_markdown_block) for each `### ` entry."""
    if not changelog_path.is_file():
        return []

    lines = changelog_path.read_text(encoding="utf-8").splitlines()
    sections: list[tuple[str | None, list[str]]] = []
    current_tag: str | None = None
    current_lines: list[str] | None = None

    for line in lines:
        if line.startswith("## 待跟进") or line.startswith("## TODO"):
            break
        if line.startswith("### "):
            if current_lines is not None:
                sections.append((current_tag, current_lines))
            match = VERSION_RE.search(line)
            current_tag = match.group(1) if match else None
            current_lines = [line]
        elif line.startswith("## "):
            # Date section boundary (e.g. `## 2026-12-22`) — close current entry without capturing date header
            if current_lines is not None:
                sections.append((current_tag, current_lines))
                current_lines = None
                current_tag = None
        elif current_lines is not None:
            current_lines.append(line)

    if current_lines is not None:
        sections.append((current_tag, current_lines))

    cleaned: list[tuple[str | None, str]] = []
    for sec_tag, sec_lines in sections:
        # Trim leading/trailing blank lines and horizontal rule separators (`---`)
        body = list(sec_lines)
        while body and body[-1].strip() in ("", "---"):
            body.pop()
        if body:
            cleaned.append((sec_tag, "\n".join(body)))
    return cleaned


def extract_changelog_for_tag(
    changelog_path: Path,
    tag: str,
    prev_tag: str | None,
) -> str:
    sections = parse_changelog_sections(changelog_path)
    start_idx = next((i for i, (sec_tag, _) in enumerate(sections) if sec_tag == tag), None)
    if start_idx is None:
        return ""

    if prev_tag is None:
        selected = [sections[start_idx]]
    else:
        stop_idx = next(
            (i for i in range(start_idx + 1, len(sections)) if sections[i][0] == prev_tag),
            None,
        )
        if stop_idx is not None:
            selected = sections[start_idx:stop_idx]
        else:
            selected = [sections[start_idx]]

    return "\n\n".join(block for _, block in selected).strip()


def build_git_log_fallback(cwd: Path, tag: str, prev_tag: str | None) -> str:
    rev_range = f"{prev_tag}..{tag}" if prev_tag else tag
    log = run_git("log", rev_range, "--no-merges", "--pretty=format:- %s (%h)", cwd=cwd)
    if not log:
        log = run_git("log", "-n", "10", "--no-merges", "--pretty=format:- %s (%h)", cwd=cwd)
    return log or "- 常规维护与稳定性改进。"


def render_release_notes(
    *,
    tag: str,
    prev_tag: str | None,
    repo_slug: str,
    changes_md: str,
    fixed_cert: bool,
) -> str:
    if fixed_cert:
        sign_note = (
            "> 签名说明：本 Release 使用固定自签名证书签名（未经过 Apple 公证）。"
            "首次打开放行并授权辅助功能后，后续直接下载新版本覆盖升级将自动保留辅助功能权限。"
        )
    else:
        sign_note = (
            "> 说明：本 Release 为 Ad-hoc 签名包，如需在覆盖升级时自动保留权限，"
            "建议使用固定证书打包（详见 README）。"
        )

    parts = [
        "## 本次更新",
        "",
        changes_md,
    ]

    if prev_tag and repo_slug:
        parts.extend([
            "",
            f"**完整代码变更**：https://github.com/{repo_slug}/compare/{prev_tag}...{tag}",
        ])

    parts.extend([
        "",
        "---",
        "",
        "<details>",
        "<summary>安装步骤与签名说明（macOS Universal：Apple Silicon + Intel）</summary>",
        "",
        "1. 下载下方 `.dmg` 文件并双击打开；",
        "2. 将 **OpenPaste.app** 拖入 **Applications（应用程序）** 文件夹；",
        "3. **首次打开放行（未公证开源版）**：如 macOS 提示「无法验证开发者 / 已损坏」，在终端执行以下命令去掉下载隔离标记即可正常打开：",
        "   ```bash",
        "   xattr -cr /Applications/OpenPaste.app",
        "   ```",
        "4. **启用回车 / 双击自动粘贴**：在 **系统设置 → 隐私与安全性 → 辅助功能（设备控制和数据访问）** 中勾选 `OpenPaste`。",
        "",
        sign_note,
        "",
        "</details>",
        "",
    ])
    return "\n".join(parts)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate OpenPaste GitHub Release notes.")
    parser.add_argument("--tag", required=True, help="Release tag, e.g. v1.2.6")
    parser.add_argument("--changelog", default="CHANGELOG.md", help="Path to CHANGELOG.md")
    parser.add_argument("--repo", default=None, help="GitHub repository slug (owner/repo)")
    parser.add_argument(
        "--fixed-cert",
        choices=("true", "false"),
        default="false",
        help="Whether this release is signed with a persistent self-signed certificate",
    )
    parser.add_argument("--output", default=None, help="Write markdown output to file path")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    changelog_path = Path(args.changelog)
    if not changelog_path.is_absolute():
        changelog_path = repo_root / changelog_path

    prev_tag = resolve_prev_tag(repo_root, args.tag)
    repo_slug = resolve_repo_slug(repo_root, args.repo)
    changes_md = extract_changelog_for_tag(changelog_path, args.tag, prev_tag)
    if not changes_md:
        changes_md = build_git_log_fallback(repo_root, args.tag, prev_tag)

    markdown = render_release_notes(
        tag=args.tag,
        prev_tag=prev_tag,
        repo_slug=repo_slug,
        changes_md=changes_md,
        fixed_cert=(args.fixed_cert == "true"),
    )

    if args.output:
        Path(args.output).write_text(markdown, encoding="utf-8")
    else:
        sys.stdout.write(markdown)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
