#!/usr/bin/env python3
"""Tests for tools/macro_depth.py, and the check of this repository.

    python3 -m unittest discover -s tools          # every test
    python3 tools/test_macro_depth.py              # the same
    python3 tools/test_macro_depth.py RepositoryTest   # only the repository check

RepositoryTest fails while a macro chain of this repository can nest deeper than
RRF allows (MaxStackDepth 10, minus macro_depth.DEFAULT_HEADROOM), or recurses
without a bound; its message is the tool's report with every chain.  The other
tests build small trees and check one rule of the tool each.
"""

from __future__ import annotations

import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import macro_depth as md  # noqa: E402

REPO = Path(__file__).resolve().parent.parent

REGENERATE = '''\
echo >{"0:/filaments/" ^ param.S ^ "/config.g"} "; auto-generated"
echo >>{"0:/filaments/" ^ param.S ^ "/config.g"} "M98 P""0:/filaments/" ^ param.S ^ "/config-override.g"""
echo >>{"0:/filaments/" ^ param.S ^ "/config.g"} "M98 P""0:/sys/meltingplot/filament-profile/apply-nozzle-file.g"" S""" ^ param.S ^ """"
echo >>{"0:/filaments/" ^ param.S ^ "/config.g"} "M98 P""0:/sys/meltingplot/filament/on-config.g"""
echo >{"0:/filaments/" ^ param.S ^ "/load.g"} "; auto-generated"
echo >>{"0:/filaments/" ^ param.S ^ "/load.g"} "M98 P""0:/sys/meltingplot/filament/on-load.g"" F""" ^ param.S ^ """"
echo >{"0:/filaments/" ^ param.S ^ "/unload.g"} "; auto-generated"
echo >>{"0:/filaments/" ^ param.S ^ "/unload.g"} "M98 P""0:/sys/meltingplot/filament/on-unload.g"" F""" ^ param.S ^ """"
'''


class Fixture:
    """A temporary tree with sys/, macros/ and the generator of the profile layout."""

    def __init__(self, files: dict[str, str]):
        self.dir = tempfile.TemporaryDirectory()
        self.root = Path(self.dir.name)
        base = {"sys/meltingplot/filament-profile/regenerate.g": REGENERATE, "macros/.keep": ""}
        for name, text in {**base, **files}.items():
            path = self.root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(textwrap.dedent(text), encoding="utf-8")

    def analyse(self, **kwargs) -> md.Report:
        kwargs.setdefault("exclusions", ())
        return md.analyse(self.root, **kwargs)

    def depth(self, entry: str, **kwargs) -> int:
        return len(self.chain(entry, **kwargs))

    def chain(self, entry: str, **kwargs) -> md.Chain:
        for name, _, chain, _ in self.analyse(**kwargs).results:
            if name == entry:
                return chain
        raise KeyError(entry)

    def close(self) -> None:
        self.dir.cleanup()


def names(chain: md.Chain) -> list[str]:
    return [c[0] for c in chain]


class FixtureTest(unittest.TestCase):
    def tree(self, files: dict[str, str]) -> Fixture:
        fixture = Fixture(files)
        self.addCleanup(fixture.close)
        return fixture


class RepositoryTest(unittest.TestCase):
    def test_macro_nesting_fits_rrf_stack(self):
        report = md.analyse(REPO)
        if report.failed:
            self.fail("macro chains too deep for RRF (python3 tools/macro_depth.py -v, or "
                      "--entry <name> for one entry point):\n\n" + md.render(report))


class ParsingTest(FixtureTest):
    def test_m98_paths_comments_line_numbers_and_strings(self):
        t = self.tree({
            "macros/top": '''\
                N1 M98 P"0:/sys/a.g" *1234          ; absolute, numbered, with a CRC
                ; M98 P"0:/sys/commented.g"
                echo "M98 P""0:/sys/in-a-string.g"""
                M98 P"b.g"                          ; relative paths are under sys/
                ''',
            "sys/a.g": 'M98 P"0:/sys/meltingplot/leaf.g"\n',
            "sys/b.g": "",
            "sys/meltingplot/leaf.g": "",
        })
        self.assertEqual(names(t.chain("macros/top")),
                         ["macros/top", "sys/a.g", "sys/meltingplot/leaf.g"])
        report = t.analyse()
        called = {e.target for e in report_nodes(t)["macros/top"].edges}
        self.assertEqual(called, {"sys/a.g", "sys/b.g"})

    def test_homing_files(self):
        t = self.tree({
            "macros/all": "G28\n", "macros/z": "G28 Z\n", "macros/xy": "G28 X Y\n",
            "macros/every": "G28 X Y Z U\n",
            "sys/homeall.g": "", "sys/homex.g": "", "sys/homey.g": "", "sys/homez.g": "",
            "sys/homeu.g": "",
        })
        nodes = report_nodes(t)
        self.assertEqual(targets(nodes["macros/all"]), ["sys/homeall.g"])
        self.assertEqual(targets(nodes["macros/z"]), ["sys/homez.g"])
        self.assertEqual(targets(nodes["macros/xy"]), ["sys/homex.g", "sys/homey.g"])
        self.assertEqual(targets(nodes["macros/every"]), ["sys/homeall.g"])

    def test_tool_changes(self):
        t = self.tree({
            "macros/select": "T0\n", "macros/deselect": "T-1\n", "macros/quiet": "T R1 P0\n",
            "macros/expression": "T{var.tool}\n", "macros/report": "T\n",
            "macros/post-only": "T0 P4\n",
            "sys/tfree0.g": "", "sys/tpre0.g": "", "sys/tpost0.g": "",
        })
        nodes = report_nodes(t)
        every = ["sys/tfree0.g", "sys/tpre0.g", "sys/tpost0.g"]
        self.assertEqual(targets(nodes["macros/select"]), every)
        self.assertEqual(targets(nodes["macros/expression"]), every)
        self.assertEqual(targets(nodes["macros/deselect"]), ["sys/tfree0.g"])
        self.assertEqual(targets(nodes["macros/quiet"]), [])
        self.assertEqual(targets(nodes["macros/report"]), [])
        self.assertEqual(targets(nodes["macros/post-only"]), ["sys/tpost0.g"])

    def test_frames_without_a_file(self):
        t = self.tree({
            "macros/blocking": 'M291 P"x" S2\n', "macros/input": 'M291 P"x" S4 K{"a","b"}\n',
            "macros/computed": 'M291 P"x" S{var.mode}\n', "macros/plain": 'M291 P"x" S1 T3600\n',
            "macros/default": 'M291 P"x"\n', "macros/push": "M120\n",
        })
        for entry in ("macros/blocking", "macros/input", "macros/computed", "macros/push"):
            self.assertEqual(t.depth(entry), 2, entry)
        for entry in ("macros/plain", "macros/default"):
            self.assertEqual(t.depth(entry), 1, entry)

    def test_filament_codes_reach_every_profile_layout(self):
        t = self.tree({
            "macros/config": "M703\n", "macros/unload-only": "M702 P0\n",
            "macros/load": 'M701 S"PLA"\n',
            "filaments/PLA/config.g": 'M98 P"0:/sys/meltingplot/x.g"\n',
            "filaments/PLA/load.g": "",
            "sys/meltingplot/x.g": "",
        })
        nodes = report_nodes(t)
        self.assertEqual(targets(nodes["macros/config"]),
                         ["filaments/*/config.g", "<regenerate.g layout>/config.g",
                          "<pre-3.7 layout>/config.g"])
        self.assertEqual(targets(nodes["macros/unload-only"]), [])
        self.assertIn("<pre-3.7 layout>/load.g", targets(nodes["macros/load"]))
        self.assertEqual(targets(nodes["<regenerate.g layout>/config.g"]),
                         ["filaments/*/config-override.g",
                          "sys/meltingplot/filament-profile/apply-nozzle-file.g",
                          "sys/meltingplot/filament/on-config.g"])

    def test_profile_layout_parser_follows_regenerate(self):
        t = self.tree({"sys/meltingplot/filament-profile/regenerate.g": "; nothing written\n"})
        kinds = {f.kind for f in t.analyse().findings if f.error}
        self.assertIn("layout", kinds)


class ExpressionTest(FixtureTest):
    def test_unresolved_expression_is_an_error(self):
        t = self.tree({"macros/top": "M98 P{var.somewhere}\n"})
        report = t.analyse()
        self.assertTrue(any(f.kind == "expression" and f.error for f in report.findings))

    def test_profile_file_expression_resolves(self):
        t = self.tree({
            "macros/top": 'M98 P{"0:/filaments/" ^ var.filament ^ "/temps.g"}\n',
            "filaments/PLA/temps.g": "",
        })
        self.assertEqual(names(t.chain("macros/top")), ["macros/top", "filaments/*/temps.g"])
        self.assertFalse([f for f in t.analyse().findings if f.error])

    def test_listed_expression_resolves(self):
        # apply-nozzle-file.g's P{var.nozzle} is in EXPRESSION_TARGETS: nozzle-<key>.g
        t = self.tree({
            "macros/top": 'M98 P"0:/sys/meltingplot/filament-profile/apply-nozzle-file.g"\n',
            "sys/meltingplot/filament-profile/apply-nozzle-file.g": "M98 P{var.nozzle}\n",
            "filaments/PLA/nozzle-2.85-0.40.g": "",
        })
        self.assertEqual(names(t.chain("macros/top"))[-1], "filaments/*/nozzle-2.85-0.40.g")
        self.assertFalse([f for f in t.analyse().findings if f.kind == "expression"])


class DepthTest(FixtureTest):
    def chain_of(self, n: int) -> dict[str, str]:
        files = {"macros/top": 'M98 P"0:/sys/f1.g"\n'}
        for i in range(1, n):
            files[f"sys/f{i}.g"] = f'M98 P"0:/sys/f{i + 1}.g"\n'
        files[f"sys/f{n}.g"] = ""
        return files

    def test_ten_frames_fit_eleven_do_not(self):
        fits = self.tree(self.chain_of(9))                     # macros/top + 9 = 10 frames
        self.assertFalse([f for f in fits.analyse().findings if f.kind == "depth"])
        over = self.tree(self.chain_of(10))                    # 11 frames
        report = over.analyse()
        depth = [f for f in report.findings if f.kind == "depth" and f.text.startswith("macros/top")]
        self.assertEqual(len(depth), 1)
        text = md.render(report, verbose=True)
        self.assertIn("11  sys/f10.g", text)
        self.assertIn("<-- over the limit", text)
        self.assertIn(("sys/f9.g", "sys/f10.g", 1), report.refused)

    def test_headroom_lowers_the_limit(self):
        t = self.tree(self.chain_of(9))
        self.assertTrue([f for f in t.analyse(headroom=1).findings if f.kind == "depth"])

    def test_blocking_prompt_counts_at_the_bottom(self):
        files = self.chain_of(9)
        files["sys/f9.g"] = 'M291 P"close the doors" S2\n'
        t = self.tree(files)
        self.assertEqual(t.depth("macros/top"), 11)

    def test_worst_branch_counts(self):
        t = self.tree({
            "macros/top": """\
                if move.axes[2].homed
                  M98 P"0:/sys/short.g"
                else
                  M98 P"0:/sys/long.g"
                """,
            "sys/short.g": "", "sys/long.g": 'M98 P"0:/sys/leaf.g"\n', "sys/leaf.g": "",
        })
        self.assertEqual(names(t.chain("macros/top")), ["macros/top", "sys/long.g", "sys/leaf.g"])


class StandaloneTest(FixtureTest):
    FILES = {
        "macros/calibrate": """\
            var standalone = exists(param.C) ? (param.C != 0) : true
            var placeHead = var.standalone && state.status != "paused"
            if var.standalone && !var.silent
              M98 P"0:/sys/prompt.g"
            if var.placeHead && !move.axes[0].homed
              G28
            M98 P"0:/sys/always.g"
            """,
        "macros/load": 'M98 P"0:/macros/calibrate" C0\n',
        "macros/load-standalone": 'M98 P"0:/macros/calibrate"\n',
        "sys/prompt.g": "", "sys/always.g": "", "sys/homeall.g": 'M98 P"0:/sys/deep.g"\n',
        "sys/deep.g": "",
    }

    def test_c0_skips_the_standalone_branches(self):
        t = self.tree(self.FILES)
        self.assertEqual(t.depth("macros/load"), 3)                  # load, calibrate, always
        self.assertEqual(t.depth("macros/load-standalone"), 4)       # ..., homeall, deep

    def test_reassigned_switch_is_not_trusted(self):
        files = dict(self.FILES)
        files["macros/calibrate"] += "set var.placeHead = true\n"
        t = self.tree(files)
        self.assertEqual(t.depth("macros/load"), 4)


class ExclusionTest(FixtureTest):
    FILES = {
        "macros/top": 'M98 P"0:/sys/outer.g"\n',
        "macros/direct": 'M98 P"0:/sys/inner.g"\n',
        "sys/outer.g": 'M98 P"0:/sys/inner.g"\n',
        "sys/inner.g": 'M98 P"0:/sys/deep.g"\n',
        "sys/deep.g": "",
    }

    def test_exclusion_applies_only_in_its_context(self):
        t = self.tree(self.FILES)
        ex = (md.Exclusion("sys/inner.g", "sys/deep.g", "proof", parent="sys/outer.g"),)
        self.assertEqual(t.depth("macros/top", exclusions=ex), 3)
        self.assertEqual(t.depth("macros/direct", exclusions=ex), 3)   # direct still reaches deep
        self.assertEqual(t.depth("macros/top", exclusions=()), 4)

    def test_unused_exclusion_is_reported(self):
        t = self.tree(self.FILES)
        ex = (md.Exclusion("sys/gone.g", "sys/deep.g", "proof"),)
        report = t.analyse(exclusions=ex)
        self.assertTrue(any(f.kind == "exclusion" and f.error for f in report.findings))


class RecursionTest(FixtureTest):
    def test_runaway_recursion_is_an_error(self):
        t = self.tree({
            "macros/top": 'M98 P"0:/sys/a.g"\n',
            "sys/a.g": 'M98 P"0:/sys/b.g"\n',
            "sys/b.g": 'M98 P"0:/sys/a.g"\n',
        })
        report = t.analyse()
        loops = [f for f in report.findings if f.kind == "cycle"]
        self.assertEqual(len(loops), 1)
        self.assertTrue(loops[0].error)
        self.assertIn("sys/a.g -> sys/b.g", loops[0].text)
        self.assertEqual(t.depth("macros/top"), 5)       # top, a, b, a, b - then cut

    def test_loop_stopped_by_a_proven_flag_is_a_note(self):
        t = self.tree({
            "macros/top": 'M98 P"0:/sys/config.g"\n',
            "sys/config.g": 'M98 P"0:/sys/on-config.g"\nM98 P"0:/sys/nozzle.g"\n',
            "sys/on-config.g": 'M98 P"0:/sys/load.g"\n',
            "sys/load.g": 'M98 P"0:/sys/config.g"\n',
            "sys/nozzle.g": "",
        })
        flag = (md.Exclusion("sys/on-config.g", "sys/load.g", "flag cleared before the call",
                             ancestor="sys/on-config.g"),)
        report = t.analyse(exclusions=flag)
        loops = [f for f in report.findings if f.kind == "cycle"]
        self.assertEqual(len(loops), 1)
        self.assertFalse(loops[0].error)
        # config.g runs a second time inside itself, and its nozzle call counts there
        self.assertEqual(names(t.chain("macros/top", exclusions=flag)),
                         ["macros/top", "sys/config.g", "sys/on-config.g", "sys/load.g",
                          "sys/config.g", "sys/on-config.g"])


class LabOverflowTest(FixtureTest):
    """The chain of 2026-12-02 (lab journal, DCS 3.7.1-rc.1+mp.4), cut down to its calls."""

    FILES = {
        "macros/meltingplot/maintenance/change-filament": "M703\n",
        "filaments/Meltingplot PA6 CF HT/config.g": """\
            M98 P"0:/filaments/Meltingplot PA6 CF HT/config-override.g"
            M98 P"0:/sys/meltingplot/filament-profile/apply-nozzle-file.g" S"Meltingplot PA6 CF HT"
            M98 P"0:/sys/meltingplot/filament/on-config.g"
            """,
        "filaments/Meltingplot PA6 CF HT/config-override.g": "",
        "sys/meltingplot/filament/on-config.g": """\
            if state.currentTool >= 0 && global.filament_load_pending[state.currentTool]
              set global.filament_load_pending[state.currentTool] = false
              M98 P"0:/sys/meltingplot/filament/load-procedure.g"
            """,
        "sys/meltingplot/filament/load-procedure.g": "if move.axes[2].homed == false\n  G28 Z\n",
        "sys/homez.g": 'if move.axes[2].homed == false\n  M98 P"0:/sys/meltingplot/z-axis/align-motors.g"\n',
        "sys/meltingplot/z-axis/align-motors.g":
            'M98 P"0:/sys/meltingplot/ce-declaration/reload-operating-mode.g"\n',
        "sys/meltingplot/ce-declaration/reload-operating-mode.g":
            'M98 P"0:/sys/meltingplot/ce-declaration/operating-mode/automatic.g"\n',
        "sys/meltingplot/ce-declaration/operating-mode/automatic.g":
            "if state.currentTool != -1\n  M703\n",
        "sys/meltingplot/filament-profile/apply-nozzle-file.g":
            'M98 P"0:/sys/meltingplot/filament-profile/find-calibration-file.g" S{param.S} F"nozzle"\n',
        "sys/meltingplot/filament-profile/find-calibration-file.g":
            'M98 P"0:/sys/meltingplot/lib/format-number.g" F1 D2 W0\n',
        "sys/meltingplot/lib/format-number.g": "",
    }

    def test_the_refused_frame_is_named(self):
        t = self.tree(self.FILES)
        flag = (md.Exclusion("sys/meltingplot/filament/on-config.g",
                             "sys/meltingplot/filament/load-procedure.g", "load flag",
                             ancestor="sys/meltingplot/filament/on-config.g"),)
        report = t.analyse(exclusions=flag)
        key = ("sys/meltingplot/filament-profile/apply-nozzle-file.g",
               "sys/meltingplot/filament-profile/find-calibration-file.g", 1)
        self.assertIn(key, report.refused)
        chain = report.refused[key]["macros/meltingplot/maintenance/change-filament"]
        self.assertEqual(names(chain), [
            "macros/meltingplot/maintenance/change-filament",
            "filaments/*/config.g",
            "sys/meltingplot/filament/on-config.g",
            "sys/meltingplot/filament/load-procedure.g",
            "sys/homez.g",
            "sys/meltingplot/z-axis/align-motors.g",
            "sys/meltingplot/ce-declaration/reload-operating-mode.g",
            "sys/meltingplot/ce-declaration/operating-mode/automatic.g",
            "filaments/*/config.g",
            "sys/meltingplot/filament-profile/apply-nozzle-file.g",
            "sys/meltingplot/filament-profile/find-calibration-file.g",   # frame 11
        ])
        self.assertTrue(report.failed)

    def test_dropping_automatic_m703_fixes_it(self):
        t = self.tree(self.FILES)
        report = t.analyse(drop=("automatic.g=config.g",))
        self.assertFalse([f for f in report.findings if f.kind in ("depth", "refused")])

    def test_homing_without_the_mode_reload_fixes_it(self):
        # the fix of 2026-12-03: automatic.g keeps its M703, align-motors.g no longer
        # reloads the operating mode, so no homing reaches it
        t = self.tree(self.FILES)
        report = t.analyse(drop=("align-motors.g=reload-operating-mode.g",))
        self.assertFalse([f for f in report.findings if f.kind in ("depth", "refused")])


def report_nodes(t: Fixture) -> dict[str, md.Node]:
    tree = md.Tree(t.root)
    tree.build_layouts()
    for name, _ in tree.entries():
        tree.node(name)
    for node in list(tree.nodes.values()):
        for edge in node.edges:
            tree.node(edge.target)
    return tree.nodes


def targets(node: md.Node) -> list[str]:
    return [e.target for e in node.edges]


if __name__ == "__main__":
    unittest.main()
