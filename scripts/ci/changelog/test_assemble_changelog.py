import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

import yaml

sys.path.insert(0, str(Path(__file__).resolve().parent))

from assemble_changelog import (  # noqa: E402
    Fragment,
    FragmentError,
    assemble,
    github_anchor,
    is_ga,
    parse_fragment,
    run,
)

COMMUNITY = "alfresco-community-repo"

EXISTING = textwrap.dedent("""\
    # Changelog

    Intro text.

    ## [27.1.0-A.3] - 2026-12-09

    _Preview of 27.1.0. Replaced by the final section when 27.1.0 is released._

    ### Fixed

    - Old alpha entry (ACS-1)

    ## [26.3.0] - 2026-11-27

    ### Added

    - Shipped in 26.3.0 (ACS-2)
    """)


def fragment(path="changelog.d/ACS-10-x.md", type="fixed", title="A fix", issues=None,
             audience="public", breaking=False, body=""):
    return Fragment(source=COMMUNITY, path=path, type=type, title=title,
                    issues=issues or ["ACS-10"], audience=audience, breaking=breaking, body=body)


class VersionTest(unittest.TestCase):
    def test_ga_versions(self):
        for version in ["26.3.0", "26.2.6", "23.1.0.1"]:
            self.assertTrue(is_ga(version), version)

    def test_alpha_versions(self):
        for version in ["27.1.0-A.4", "23.8.0-A7", "27.1.0-SNAPSHOT"]:
            self.assertFalse(is_ga(version), version)


class AnchorTest(unittest.TestCase):
    def test_matches_github_heading_ids(self):
        self.assertEqual("acs-12674-noderesourceequals-now-compares-primaryassocqname",
                         github_anchor("ACS-12674: `NodeResource.equals()` now compares `primaryAssocQName`"))
        self.assertEqual("2710-a4---2026-12-13", github_anchor("[27.1.0-A.4] - 2026-12-13"))


class ParseFragmentTest(unittest.TestCase):
    def test_parses_front_matter_and_body(self):
        text = textwrap.dedent("""\
            ---
            type: fixed
            title: Folder listings return the correct `totalItems`
            issues: [ACS-13428]
            audience: public
            breaking: false
            ---
            Body line one.

            Body line two.
            """)
        parsed = parse_fragment(COMMUNITY, "changelog.d/ACS-13428-x.md", text)
        self.assertEqual("fixed", parsed.type)
        self.assertEqual("Folder listings return the correct `totalItems`", parsed.title)
        self.assertEqual(["ACS-13428"], parsed.issues)
        self.assertEqual("public", parsed.audience)
        self.assertFalse(parsed.breaking)
        self.assertEqual("Body line one.\n\nBody line two.", parsed.body)

    def test_breaking_defaults_to_false(self):
        text = "---\ntype: added\ntitle: T\nissues: [ACS-1]\naudience: internal\n---\n"
        self.assertFalse(parse_fragment(COMMUNITY, "changelog.d/ACS-1-t.md", text).breaking)

    def test_rejects_invalid_fragments(self):
        invalid = {
            "no front matter": "just text",
            "missing title": "---\ntype: added\nissues: [ACS-1]\naudience: public\n---\n",
            "unknown type": "---\ntype: improved\ntitle: T\nissues: [ACS-1]\naudience: public\n---\n",
            "unknown audience": "---\ntype: added\ntitle: T\nissues: [ACS-1]\naudience: all\n---\n",
            "bad issue key": "---\ntype: added\ntitle: T\nissues: [acs1]\naudience: public\n---\n",
            "breaking without body": "---\ntype: removed\ntitle: T\nissues: [ACS-1]\naudience: public\nbreaking: true\n---\n",
        }
        for name, text in invalid.items():
            with self.subTest(name), self.assertRaises(FragmentError):
                parse_fragment(COMMUNITY, "changelog.d/ACS-1-t.md", text)


class AssembleTest(unittest.TestCase):
    def test_alpha_on_a_new_changelog(self):
        result = assemble("27.1.0-A.4", "2026-12-13",
                          [fragment(issues=["ACS-13428"], title="Listing fix", body="Details.")], "", {})

        self.assertTrue(result.changelog.startswith("# Changelog\n"))
        self.assertIn("## [27.1.0-A.4] - 2026-12-13\n\n"
                      "_Preview of 27.1.0. Replaced by the final section when 27.1.0 is released._\n\n"
                      "### Fixed\n\n"
                      "- Listing fix ([ACS-13428](release-notes/27.1.0-A.4.md#acs-13428-listing-fix))\n",
                      result.changelog)
        self.assertIn("# 27.1.0-A.4 release notes", result.release_notes)
        self.assertIn("[CHANGELOG](../CHANGELOG.md#2710-a4---2026-12-13)", result.release_notes)
        self.assertIn("## Fixed\n\n### ACS-13428: Listing fix\n\nDetails.\n", result.release_notes)
        self.assertEqual({}, result.released)

    def test_alpha_replaces_the_previous_alpha_and_keeps_ga_sections(self):
        result = assemble("27.1.0-A.4", "2026-12-13", [fragment(title="New entry")], EXISTING, {})

        self.assertNotIn("27.1.0-A.3", result.changelog)
        self.assertNotIn("Old alpha entry", result.changelog)
        self.assertIn("Intro text.", result.changelog)
        self.assertIn("- New entry (ACS-10)", result.changelog)
        self.assertIn("## [26.3.0] - 2026-11-27\n\n### Added\n\n- Shipped in 26.3.0 (ACS-2)\n", result.changelog)
        self.assertLess(result.changelog.index("[27.1.0-A.4]"), result.changelog.index("[26.3.0]"))

    def test_ga_replaces_the_alpha_section_and_records_used_fragments(self):
        public = fragment(path="changelog.d/ACS-10-x.md")
        internal = fragment(path="changelog.d/ACS-11-y.md", issues=["ACS-11"], audience="internal")
        released = {"26.3.0": {COMMUNITY: ["changelog.d/ACS-2-z.md"]}}

        result = assemble("27.1.0", "2027-01-20", [public, internal], EXISTING, released)

        self.assertNotIn("27.1.0-A.", result.changelog)
        self.assertNotIn("_Preview of", result.changelog)
        self.assertIn("## [27.1.0] - 2027-01-20\n\n### Fixed\n\n- A fix (ACS-10)\n", result.changelog)
        self.assertNotIn("ACS-11", result.changelog)
        self.assertEqual({"26.3.0": {COMMUNITY: ["changelog.d/ACS-2-z.md"]},
                          "27.1.0": {COMMUNITY: ["changelog.d/ACS-10-x.md", "changelog.d/ACS-11-y.md"]}},
                         result.released)

    def test_ga_without_an_alpha_section_goes_above_the_previous_ga(self):
        existing = EXISTING.replace(EXISTING[EXISTING.index("## [27.1.0-A.3]"):EXISTING.index("## [26.3.0]")], "")

        result = assemble("26.3.1", "2027-02-01", [fragment()], existing, {})

        self.assertLess(result.changelog.index("[26.3.1]"), result.changelog.index("[26.3.0]"))
        self.assertIn("Intro text.", result.changelog)

    def test_skips_released_and_internal_fragments(self):
        fragments = [fragment(path="changelog.d/ACS-2-z.md", issues=["ACS-2"], title="Already shipped"),
                     fragment(path="changelog.d/ACS-3-i.md", issues=["ACS-3"], title="Internal", audience="internal"),
                     fragment(path="changelog.d/ACS-4-n.md", issues=["ACS-4"], title="New")]
        released = {"26.3.0": {COMMUNITY: ["changelog.d/ACS-2-z.md"]}}

        result = assemble("27.1.0-A.4", "2026-12-13", fragments, "", released)

        self.assertNotIn("Already shipped", result.changelog)
        self.assertNotIn("Internal", result.changelog)
        self.assertIn("- New (ACS-4)", result.changelog)

    def test_orders_types_then_breaking_then_issue_key(self):
        fragments = [fragment(type="security", issues=["ACS-1"], title="Sec"),
                     fragment(type="fixed", issues=["ACS-9"], title="Fix nine"),
                     fragment(type="fixed", issues=["ACS-5"], title="Fix five"),
                     fragment(type="added", issues=["ACS-7"], title="Add"),
                     fragment(type="fixed", issues=["ACS-8"], title="Fix breaking", breaking=True, body="Migrate.")]

        changelog = assemble("27.1.0-A.4", "2026-12-13", fragments, "", {}).changelog

        order = [changelog.index(text) for text in
                 ["### Added", "### Fixed", "**BREAKING:** Fix breaking", "Fix five", "Fix nine", "### Security"]]
        self.assertEqual(sorted(order), order)

    def test_entry_without_body_has_plain_keys_and_no_release_notes(self):
        result = assemble("27.1.0-A.4", "2026-12-13", [fragment(issues=["ACS-10", "MNT-20"])], "", {})

        self.assertIn("- A fix (ACS-10, MNT-20)\n", result.changelog)
        self.assertIsNone(result.release_notes)

    def test_release_without_changes(self):
        result = assemble("27.1.0-A.4", "2026-12-13", [], "", {})

        self.assertIn("## [27.1.0-A.4] - 2026-12-13\n\n"
                      "_Preview of 27.1.0. Replaced by the final section when 27.1.0 is released._\n\n"
                      "_No notable changes._\n", result.changelog)


class RunTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.changelog_dir = root / "changelog"
        notes = self.changelog_dir / "release-notes"
        notes.mkdir(parents=True)
        (self.changelog_dir / "CHANGELOG.md").write_text(EXISTING)
        (self.changelog_dir / "released.yml").write_text(yaml.safe_dump({"26.3.0": {COMMUNITY: ["changelog.d/ACS-2-z.md"]}}))
        (notes / "27.1.0-A.3.md").write_text("old alpha notes")
        (notes / "26.3.0.md").write_text("ga notes")
        self.fragments = root / "community" / "changelog.d"
        self.fragments.mkdir(parents=True)
        (self.fragments / "README.md").write_text("# not a fragment")
        (self.fragments / "ACS-10-x.md").write_text(
            "---\ntype: fixed\ntitle: A fix\nissues: [ACS-10]\naudience: public\n---\nDetails.\n")
        (self.fragments / "ACS-2-z.md").write_text(
            "---\ntype: added\ntitle: Shipped\nissues: [ACS-2]\naudience: public\n---\n")

    def tearDown(self):
        self.tmp.cleanup()

    def test_alpha_writes_its_notes_and_removes_the_previous_alpha_notes(self):
        run("27.1.0-A.4", "2026-12-13", self.changelog_dir, {COMMUNITY: self.fragments})

        notes = self.changelog_dir / "release-notes"
        self.assertEqual(["26.3.0.md", "27.1.0-A.4.md"], sorted(p.name for p in notes.iterdir()))
        changelog = (self.changelog_dir / "CHANGELOG.md").read_text()
        self.assertIn("- A fix ([ACS-10](release-notes/27.1.0-A.4.md#acs-10-a-fix))", changelog)
        self.assertNotIn("- Shipped (ACS-2)", changelog)
        self.assertEqual({"26.3.0": {COMMUNITY: ["changelog.d/ACS-2-z.md"]}},
                         yaml.safe_load((self.changelog_dir / "released.yml").read_text()))

    def test_ga_removes_alpha_notes_and_records_released_fragments(self):
        run("27.1.0", "2027-01-20", self.changelog_dir, {COMMUNITY: self.fragments})

        notes = self.changelog_dir / "release-notes"
        self.assertEqual(["26.3.0.md", "27.1.0.md"], sorted(p.name for p in notes.iterdir()))
        released_text = (self.changelog_dir / "released.yml").read_text()
        self.assertTrue(released_text.startswith("# "), "released.yml keeps its explanatory comment")
        self.assertEqual({COMMUNITY: ["changelog.d/ACS-10-x.md"]}, yaml.safe_load(released_text)["27.1.0"])


if __name__ == "__main__":
    unittest.main()
