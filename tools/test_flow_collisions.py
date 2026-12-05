#!/usr/bin/env python3
"""Tests for tools/flow_collisions.py, and the check of this repository.

    python3 -m unittest discover -s tools              # every test
    python3 tools/test_flow_collisions.py              # the same
    python3 tools/test_flow_collisions.py RepositoryTest   # only the repository check

RepositoryTest fails while a message box of this repository can show the wrong
step in the CHX 350 UI; its message is the tool's report.  The other tests build
small trees and check one rule of the tool each.  What the parser and the step
list do was compared with the UI's own parse.ts and stepsOf() on the repository
and on a tree with every case below (DWC 500db62e, 2026-12-05).
"""

from __future__ import annotations

import contextlib
import io
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import flow_collisions as fc  # noqa: E402

REPO = Path(__file__).resolve().parent.parent


def flow(title: str, body: str, page: str = "start", order: int = 10) -> str:
    """A flow macro: front matter, then body."""
    return f"; ---\n; title: {title}\n; page: {page}\n; order: {order}\n; ---\n" + textwrap.dedent(body)


class Fixture:
    """A temporary tree with macros/, sys/ and filaments/."""

    def __init__(self, files: dict[str, str]):
        self.dir = tempfile.TemporaryDirectory()
        self.root = Path(self.dir.name)
        for name, text in {"macros/.keep": "", "sys/.keep": "", **files}.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(text if text.startswith(";") else textwrap.dedent(text), encoding="utf-8")

    def report(self) -> fc.Report:
        return fc.analyse(self.root)

    def close(self) -> None:
        self.dir.cleanup()


class FixtureTest(unittest.TestCase):
    def tree(self, files: dict[str, str]) -> Fixture:
        fixture = Fixture(files)
        self.addCleanup(fixture.close)
        return fixture

    def findings(self, files: dict[str, str]) -> tuple[list[str], list[str]]:
        report = self.tree(files).report()
        return report.errors, report.notes

    def assertClean(self, files: dict[str, str]) -> None:
        errors, notes = self.findings(files)
        self.assertEqual((errors, notes), ([], []))


class RepositoryTest(unittest.TestCase):
    def test_every_box_finds_its_own_step(self):
        report = fc.analyse(REPO)
        self.assertEqual(report.errors, [], "\n".join(["", *report.errors, report.summary]))


class TitleTest(FixtureTest):
    def test_same_title_in_two_files(self):
        errors, _ = self.findings({
            "macros/a": ';;\nM291 R"Heizen" P"" S1\n',
            "macros/b": ';;\nM291 R"Heizen" P"" S1\n',
        })
        self.assertEqual(len(errors), 1)
        self.assertIn("documented in several files", errors[0])

    def test_only_the_mode_tells_them_apart(self):
        errors, notes = self.findings({
            "macros/a": ';;\nM291 R"Heizen" P"" S1\n',
            "macros/b": ';;\nM291 R"Heizen" P"" S3\n',
        })
        self.assertEqual(errors, [])
        self.assertIn("only the S mode", notes[0])

    def test_no_s_is_mode_1_and_an_expression_overlaps_every_mode(self):
        errors, _ = self.findings({
            "macros/a": ';;\nM291 R"Heizen" P""\n',
            "macros/b": ';;\nM291 R"Heizen" P"" S1\n',
            "macros/c": ';;\nM291 R"Kalt" P"" S{var.mode}\n',
            "macros/d": ';;\nM291 R"Kalt" P"" S4\n',
        })
        self.assertEqual(len(errors), 2)

    def test_twice_in_one_file_whatever_the_modes(self):
        errors, _ = self.findings({"macros/a": ';;\nM291 R"Heizen" P"" S1\n;;\nM291 R"Heizen" P"" S3\n'})
        self.assertIn("documented twice in one file", errors[0])

    def test_plain_prompt_with_the_title_of_a_step(self):
        errors, _ = self.findings({
            "macros/a": ';;\nM291 R"Heizen" P"" S2\n',
            "sys/start.g": 'M291 R"Heizen" P"plain" S2\n',
        })
        self.assertIn("a plain M291 shows", errors[0])

    def test_two_plain_prompts_share_a_title(self):
        self.assertClean({
            "macros/a": 'M291 R"Heizen" P"" S2\n',
            "sys/start.g": 'M291 R"Heizen" P"" S2\n',
        })

    def test_prompts_outside_the_index_are_boxes_too(self):
        errors, notes = self.findings({
            "macros/a": ';;\nM291 R"Heizen" P"" S2\n',
            "filaments/PLA/config-override.g": ';; no step here\nM291 R"Heizen" P"" S2\n',
            "sys/overrides/machine-override": 'M291 R"Heizen" P"" S2\n',
        })
        self.assertEqual(len(errors), 1)
        self.assertIn("filaments/PLA/config-override.g:2", errors[0])
        self.assertIn("sys/overrides/machine-override:1", errors[0])
        self.assertEqual(len(notes), 1)
        self.assertIn("does not index this file", notes[0])

    def test_deploy_tree_reads_the_same(self):
        errors, _ = self.findings({
            "macros/a": ';;\n  N2 M291 R"Heizen" P"a;b" S2 *12345\n',
            "macros/b": 'N1 M291 R"Heizen" P"" S2 ; comment "R""x"""\n',
        })
        self.assertIn("a plain M291 shows", errors[0])


class ComputedTitleTest(FixtureTest):
    def test_literal_parts_that_spell_a_step(self):
        errors, notes = self.findings({
            "macros/a": ';;\nM291 R"Material: PLA" P"" S5\n',
            "macros/b": 'M291 R{"Material: " ^ param.S} P"" S5\n',
            "macros/c": 'M291 R{"Material: " ^ param.S} P"" S4\n',
        })
        self.assertEqual(len(errors), 1)
        self.assertIn('can read "Material: PLA"', errors[0])
        self.assertIn("macros/b:1", errors[0])
        self.assertEqual(len(notes), 1)

    def test_literal_parts_that_cannot(self):
        self.assertClean({
            "macros/a": ';;\nM291 R"Material wählen" P"" S5\n',
            "macros/b": 'M291 R{"Material: " ^ param.S} P"" S5\n',
        })

    def test_a_title_without_literal_is_counted(self):
        report = self.tree({
            "macros/a": ';;\nM291 R"Heizen" P"" S5\n',
            "macros/b": 'M291 R{var.title} P"" S5\nM291 R{"" ^ var.title} P"" S5\n',
        }).report()
        self.assertEqual(report.errors, [])
        self.assertIn("2 with a computed title, 2 of them not checkable", report.summary)

    def test_patterns(self):
        cases = {
            '{"Material: " ^ param.S}': ["Material: PLA", "Material: "],
            '{(var.a ? "Tür " : "Door ") ^ var.n ^ " offen"}': ["Tür links offen", "Door 2 offen"],
            '{var.a ? "A" : var.b ? "B" : "C"}': ["A", "B", "C"],
            '{"Say ""hi"" " ^ var.x}': ['Say "hi" now'],
            '{"a^b?c:d" ^ var.x}': ["a^b?c:d!"],
        }
        for expression, matches in cases.items():
            pattern = fc.title_pattern(expression)
            for text in matches:
                self.assertTrue(pattern.fullmatch(text), (expression, text))
        self.assertIsNone(fc.title_pattern('{var.a ? "A" : var.b}'))
        self.assertFalse(fc.title_pattern('{var.a ? "A" : "B"}').fullmatch("AB"))


class LostBlockTest(FixtureTest):
    def lost(self, body: str) -> list[str]:
        errors, _ = self.findings({"macros/a": body})
        return errors

    def test_attached_through_blanks_comments_and_indentation(self):
        self.assertEqual(self.lost(';; text\n\n; comment\n  ;; more\n\n  M291 R"A" P"" S2\n'), [])
        self.assertEqual(self.lost('if true\n  ;; text\n  M291 R"A" P"" S2\n'), [])

    def test_code_line_in_between(self):
        errors = self.lost(';; text\nG4 S1\nM291 R"A" P"" S2\n')
        self.assertIn("macros/a:1: the ;; block stands above a code line that is no M291", errors[0])

    def test_no_literal_title(self):
        for prompt in ('M291 R{"A" ^ var.x} P"" S2', 'M291 P"" S2', 'M291 R"  " P"" S2'):
            errors = self.lost(f";; text\n{prompt}\n")
            self.assertIn("macros/a:2: this M291 has a ;; block but no literal title", errors[0], prompt)

    def test_end_of_file(self):
        self.assertIn("macros/a:2: the ;; block has no M291 below it", self.lost('M291 R"A" P"" S2\n;; text\n')[0])


class StepListTest(FixtureTest):
    def test_order_calls_and_via(self):
        fixture = self.tree({
            "macros/a": flow("Flow A", '''\
                ;;
                M291 R"One" P"" S2
                M98 P"0:/sys/meltingplot/h.g"
                M98 P"/macros/b" C0
                ;;
                M291 R"Four" P"" S2
                M98 P"meltingplot/h.g"
                M98 P"meltingplot/missing.g"
                M98 P{"0:/sys/" ^ var.x}
                '''),
            "macros/b": flow("Flow B", ';;\nM291 R"Three" P"" S3\n'),
            "sys/meltingplot/h.g": ';;\nM291 R"Two" P"" S4\nM98 P"0:/macros/a"\n',
        })
        files = fc.read_tree(fixture.root)
        entries, reached = fc.step_list(files, "macros/a")
        self.assertEqual([(e.step.title, e.path, e.via) for e in entries], [
            ("One", "macros/a", []),
            ("Two", "sys/meltingplot/h.g", []),
            ("Three", "macros/b", ["macros/b"]),
            ("Four", "macros/a", []),
        ])
        self.assertEqual(reached, {"macros/a", "macros/b", "sys/meltingplot/h.g"})

    def test_calls_are_followed_ten_deep(self):
        files = {"macros/a": flow("Flow A", 'M98 P"0:/sys/meltingplot/d1.g"\n')}
        for i in range(1, 12):
            files[f"sys/meltingplot/d{i}.g"] = f';;\nM291 R"Deep {i}" P"" S1\nM98 P"0:/sys/meltingplot/d{i + 1}.g"\n'
        fixture = self.tree(files)
        entries, _ = fc.step_list(fc.read_tree(fixture.root), "macros/a")
        self.assertEqual(entries[-1].step.title, "Deep 9")

    def test_a_file_called_twice(self):
        errors, notes = self.findings({
            "macros/a": flow("Flow A", 'M98 P"0:/sys/meltingplot/door.g" S"left"\n'
                                       'M98 P"0:/sys/meltingplot/door.g" S"right"\n'),
            "macros/b": flow("Flow B", 'M98 P"0:/macros/a"\n', order=20),
            "sys/meltingplot/door.g": ';;\nM291 R"Tür öffnen" P"" S2\n',
        })
        self.assertEqual(errors, [])
        self.assertEqual(len(notes), 1)
        self.assertIn('called at 2 places by flows "Flow A", "Flow B"', notes[0])

    def test_a_helper_without_steps_called_twice(self):
        self.assertClean({
            "macros/a": flow("Flow A", 'M98 P"0:/sys/meltingplot/h.g"\nM98 P"0:/sys/meltingplot/h.g"\n'),
            "sys/meltingplot/h.g": 'M291 R"Plain" P"" S2\n',
        })


class FlowTest(FixtureTest):
    def test_two_tiles_with_one_title(self):
        errors, _ = self.findings({
            "macros/a": flow("Heizen", ""),
            "macros/b": flow("Heizen", "", page="service"),
        })
        self.assertIn('flow title "Heizen"', errors[0])

    def test_one_order_on_one_page(self):
        errors, notes = self.findings({
            "macros/a": flow("A", ""),
            "macros/b": flow("B", ""),
        })
        self.assertEqual(errors, [])
        self.assertIn('page "start", order 10', notes[0])


class CommandLineTest(FixtureTest):
    def test_exit_codes(self):
        fixture = self.tree({"macros/a": flow("A", ""), "macros/b": flow("B", "")})
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(fc.main([str(fixture.root)]), 0)
            self.assertEqual(fc.main([str(fixture.root), "--strict"]), 1)
            self.assertEqual(fc.main([str(fixture.root / "macros")]), 2)


if __name__ == "__main__":
    unittest.main()
