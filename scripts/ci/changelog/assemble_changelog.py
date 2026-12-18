#!/usr/bin/env python3
"""Assemble changelog fragments into the ACS CHANGELOG.md and its release notes.

An alpha (27.1.0-A.4) replaces the single alpha section; a GA (27.1.0) replaces
it with the final section and records the fragments it used in released.yml,
so later releases skip them even before they are removed from the components.
"""
from __future__ import annotations

import argparse
import copy
import re
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple

import yaml

TYPES = ["added", "changed", "deprecated", "removed", "fixed", "security"]
AUDIENCES = ["public", "internal"]
REQUIRED_FIELDS = ["type", "title", "issues", "audience"]

# Same rule as the [publish] guard in master_release.yml.
GA_VERSION = re.compile(r"^[0-9]+(\.[0-9]+){2,3}$")
ISSUE_KEY = re.compile(r"^([A-Z][A-Z0-9]+)-([0-9]+)$")
FRONT_MATTER = re.compile(r"\A---[ \t]*\n(.*?)\n---[ \t]*(?:\n(.*))?\Z", re.DOTALL)
SECTION_HEADER = re.compile(r"^## \[([^\]]+)\]", re.MULTILINE)

DEFAULT_HEADER = (
    "# Changelog\n\n"
    "All notable changes to the Alfresco Content Services repository are documented in this file.\n"
    "The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).\n"
)

RELEASED_HEADER = ("# Fragments published by each GA release. Later releases skip them,"
                   " even before they are removed from the component repositories.\n")

Released = Dict[str, Dict[str, List[str]]]


class FragmentError(ValueError):
    pass


@dataclass
class Fragment:
    source: str
    path: str
    type: str
    title: str
    issues: List[str]
    audience: str
    breaking: bool = False
    body: str = ""


@dataclass
class Result:
    changelog: str
    release_notes: Optional[str]
    released: Released = field(default_factory=dict)


def is_ga(version: str) -> bool:
    return bool(GA_VERSION.match(version))


def github_anchor(heading: str) -> str:
    """The id GitHub gives a Markdown heading."""
    return re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")


def parse_fragment(source: str, path: str, text: str) -> Fragment:
    match = FRONT_MATTER.match(text)
    if not match:
        raise FragmentError(f"{source}/{path}: no front matter between '---' lines")
    try:
        meta = yaml.safe_load(match.group(1)) or {}
    except yaml.YAMLError as e:
        raise FragmentError(f"{source}/{path}: front matter is not valid YAML: {e}") from e
    if not isinstance(meta, dict):
        raise FragmentError(f"{source}/{path}: front matter must be a mapping")

    missing = [name for name in REQUIRED_FIELDS if not meta.get(name)]
    if missing:
        raise FragmentError(f"{source}/{path}: missing {', '.join(missing)}")
    if meta["type"] not in TYPES:
        raise FragmentError(f"{source}/{path}: type '{meta['type']}' is not one of {', '.join(TYPES)}")
    if meta["audience"] not in AUDIENCES:
        raise FragmentError(f"{source}/{path}: audience '{meta['audience']}' is not one of {', '.join(AUDIENCES)}")
    issues = meta["issues"]
    if not isinstance(issues, list) or not all(isinstance(i, str) and ISSUE_KEY.match(i) for i in issues):
        raise FragmentError(f"{source}/{path}: issues must be a list of Jira keys, e.g. [ACS-12345]")

    breaking = meta.get("breaking", False)
    if not isinstance(breaking, bool):
        raise FragmentError(f"{source}/{path}: breaking must be true or false")
    body = (match.group(2) or "").strip()
    if breaking and not body:
        raise FragmentError(f"{source}/{path}: a breaking change needs a body that explains the migration")

    return Fragment(source=source, path=path, type=meta["type"], title=str(meta["title"]).strip(),
                    issues=issues, audience=meta["audience"], breaking=breaking, body=body)


def _issue_sort_key(key: str) -> Tuple[str, int]:
    project, number = ISSUE_KEY.match(key).groups()
    return project, int(number)


def _entry_sort_key(fragment: Fragment):
    return (not fragment.breaking, _issue_sort_key(fragment.issues[0]), fragment.title)


def _details_heading(fragment: Fragment) -> str:
    return f"{', '.join(fragment.issues)}: {fragment.title}"


def _render_entry(version: str, fragment: Fragment) -> str:
    prefix = "**BREAKING:** " if fragment.breaking else ""
    if fragment.body:
        anchor = github_anchor(_details_heading(fragment))
        keys = ", ".join(f"[{key}](release-notes/{version}.md#{anchor})" for key in fragment.issues)
    else:
        keys = ", ".join(fragment.issues)
    return f"- {prefix}{fragment.title} ({keys})"


def _by_type(fragments: List[Fragment]) -> List[Tuple[str, List[Fragment]]]:
    groups = []
    for type_name in TYPES:
        matching = sorted((f for f in fragments if f.type == type_name), key=_entry_sort_key)
        if matching:
            groups.append((type_name, matching))
    return groups


def _section_heading(version: str, date: str) -> str:
    return f"[{version}] - {date}"


def _render_section(version: str, date: str, fragments: List[Fragment]) -> str:
    blocks = [f"## {_section_heading(version, date)}"]
    if not is_ga(version):
        final = version.split("-")[0]
        blocks.append(f"_Preview of {final}. Replaced by the final section when {final} is released._")
    groups = _by_type(fragments)
    if not groups:
        blocks.append("_No notable changes._")
    for type_name, entries in groups:
        blocks.append(f"### {type_name.capitalize()}")
        blocks.append("\n".join(_render_entry(version, f) for f in entries))
    return "\n\n".join(blocks) + "\n"


def _render_release_notes(version: str, date: str, fragments: List[Fragment]) -> Optional[str]:
    detailed = [f for f in fragments if f.body]
    if not detailed:
        return None
    anchor = github_anchor(_section_heading(version, date))
    blocks = [f"# {version} release notes",
              f"Released {date}. Summary: [CHANGELOG](../CHANGELOG.md#{anchor})"]
    for type_name, entries in _by_type(detailed):
        blocks.append(f"## {type_name.capitalize()}")
        for fragment in entries:
            blocks.append(f"### {_details_heading(fragment)}")
            blocks.append(fragment.body)
    return "\n\n".join(blocks) + "\n"


def _split_changelog(changelog: str) -> Tuple[str, List[Tuple[str, str]]]:
    """Return the text before the first release section, and (version, text) for each section."""
    starts = [m.start() for m in SECTION_HEADER.finditer(changelog)]
    if not starts:
        return changelog, []
    header = changelog[:starts[0]]
    sections = []
    for start, end in zip(starts, starts[1:] + [len(changelog)]):
        text = changelog[start:end]
        sections.append((SECTION_HEADER.match(text).group(1), text))
    return header, sections


def assemble(version: str, date: str, fragments: List[Fragment], changelog: str, released: Released) -> Result:
    already_released = {(source, path)
                        for by_source in released.values()
                        for source, paths in by_source.items()
                        for path in paths}
    candidates = [f for f in fragments if (f.source, f.path) not in already_released]
    published = [f for f in candidates if f.audience == "public"]

    header, sections = _split_changelog(changelog)
    if not header.strip():
        header = DEFAULT_HEADER
    # Drops the alpha section and any earlier run for this version, so reruns are safe.
    kept = [text for section_version, text in sections if is_ga(section_version) and section_version != version]
    parts = [header.strip("\n") + "\n", _render_section(version, date, published)]
    parts += [text.strip("\n") + "\n" for text in kept]

    new_released = copy.deepcopy(released)
    if is_ga(version):
        used: Dict[str, List[str]] = {}
        for fragment in candidates:
            used.setdefault(fragment.source, []).append(fragment.path)
        new_released[version] = {source: sorted(paths) for source, paths in sorted(used.items())}

    return Result(changelog="\n".join(parts),
                  release_notes=_render_release_notes(version, date, published),
                  released=new_released)


def read_fragments(source: str, directory: Path) -> List[Fragment]:
    return [parse_fragment(source, f"{directory.name}/{path.name}", path.read_text(encoding="utf-8"))
            for path in sorted(directory.glob("*.md"))
            if path.name != "README.md"]


def run(version: str, date: str, changelog_dir: Path, sources: Dict[str, Path]) -> None:
    changelog_file = changelog_dir / "CHANGELOG.md"
    released_file = changelog_dir / "released.yml"
    notes_dir = changelog_dir / "release-notes"

    fragments = [f for source, directory in sources.items() for f in read_fragments(source, directory)]
    changelog = changelog_file.read_text(encoding="utf-8") if changelog_file.exists() else ""
    released = (yaml.safe_load(released_file.read_text(encoding="utf-8")) if released_file.exists() else None) or {}

    result = assemble(version, date, fragments, changelog, released)

    changelog_dir.mkdir(parents=True, exist_ok=True)
    changelog_file.write_text(result.changelog, encoding="utf-8")
    if notes_dir.exists():
        for notes in notes_dir.glob("*.md"):
            if not is_ga(notes.stem) or notes.stem == version:
                notes.unlink()
    if result.release_notes:
        notes_dir.mkdir(parents=True, exist_ok=True)
        (notes_dir / f"{version}.md").write_text(result.release_notes, encoding="utf-8")
    if result.released != released:
        released_file.write_text(RELEASED_HEADER + yaml.safe_dump(result.released, sort_keys=False), encoding="utf-8")

    print(f"{version}: {len(fragments)} fragment(s) read from {', '.join(sources)}; changelog written to {changelog_file}")


def _parse_source(value: str) -> Tuple[str, Path]:
    name, sep, directory = value.partition("=")
    if not sep or not name or not directory:
        raise argparse.ArgumentTypeError(f"expected NAME=DIR, got '{value}'")
    return name, Path(directory)


def main(argv: Optional[List[str]] = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--version", required=True, help="ACS release version, e.g. 27.1.0-A.4 or 27.1.0")
    parser.add_argument("--date", required=True, help="Release date, YYYY-MM-DD")
    parser.add_argument("--changelog-dir", required=True, type=Path,
                        help="Directory holding CHANGELOG.md, released.yml and release-notes/")
    parser.add_argument("--source", required=True, action="append", type=_parse_source,
                        help="NAME=DIR: a repository name and its changelog.d directory; repeatable")
    args = parser.parse_args(argv)
    try:
        run(args.version, args.date, args.changelog_dir, dict(args.source))
    except FragmentError as e:
        parser.exit(1, f"ERROR: {e}\n")


if __name__ == "__main__":
    main()
