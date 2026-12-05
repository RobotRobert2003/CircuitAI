"""Replay buffered log batches: polling must not forgive late milestones."""
import argparse
import contextlib
import io
import json
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import playtest
import run_sea


class DeadlineTests(unittest.TestCase):
    def test_api_checker_uses_matching_registration_source(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            source = root / "registrations"
            scripts = root / "scripts"
            source.mkdir()
            scripts.mkdir()
            (source / "Registration.cpp").write_text(
                'engine->RegisterGlobalProperty("CExample aiExample", 0);\n'
                'engine->RegisterObjectMethod("CExample", "void PinnedMethod()", 0, 0);\n')
            (scripts / "main.as").write_text("aiExample.PinnedMethod();\n")
            dll = root / "SkirmishAI.dll"
            dll.write_bytes(b"void PinnedMethod()")
            command = [sys.executable, str(playtest.REPO / "tools/knowledge/check_script_api.py"),
                       "--registration-source", str(source), "--scripts", str(scripts), "--dll", str(dll)]
            self.assertEqual(subprocess.run(command, capture_output=True, text=True).returncode, 0)
            dll.write_bytes(b"wrong declaration")
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("MISSING IN DLL", result.stdout)
            command[command.index("--registration-source") + 1] = str(root / "missing")
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Registration source directory not found", result.stdout)

    def test_invalid_directory_fails_before_staging(self):
        for directory in ("", " ", str(playtest.REPO), str(playtest.REPO.parent)):
            with self.subTest(directory=directory), patch.object(playtest.shutil, "copy2") as copy:
                with self.assertRaises(SystemExit):
                    playtest.stage(argparse.Namespace(dir=directory))
                copy.assert_not_called()

    def test_missing_exact_map_fails_before_team_selection(self):
        args = argparse.Namespace(game="BAR test", map="Tundra Continents v1.1")
        with patch.object(playtest, "read_prod_script", return_value=({}, {})), \
                patch.object(playtest, "map_archive_present", return_value=False), \
                patch.object(playtest, "map_spots") as spots, \
                contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SystemExit):
                playtest.write_script(args, Path("unused"))
            spots.assert_not_called()

    def test_team_handicaps_preserve_default_and_support_equal_bonuses(self):
        spots = [(100, 100, "SEA"), (1000, 1000, "SEA")]
        teams = [(0, 0, "test", "armada"), (1, 1, "prod", "cortex")]
        for bonus, bonus_all, expected in ((None, None, [0, 0, 0]),
                                           ("50", None, [0, 50, 0]),
                                           (None, 50, [0, 50, 50])):
            with self.subTest(bonus=bonus, bonus_all=bonus_all), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                args = argparse.Namespace(game="BAR test", map="fixture", map_file=None,
                    modoption=None, ai_option=None, bonus=bonus, bonus_all=bonus_all, role="SEA", side="armada")
                with patch.object(playtest, "read_prod_script", return_value=({}, {})), \
                     patch.object(playtest, "map_archive_present", return_value=True), \
                     patch.object(playtest, "map_spots", return_value=spots), \
                     patch.object(playtest, "choose_teams", return_value=teams), \
                     contextlib.redirect_stdout(io.StringIO()):
                    playtest.write_script(args, root)
                self.assertEqual([int(value) for value in re.findall(
                    r"Handicap=(\d+);", (root / "script.txt").read_text())], expected)

    def test_sea_comparison_forwards_opponent_version_and_equal_bonus(self):
        with tempfile.TemporaryDirectory() as directory:
            argv = ["run_sea.py", "--dll", "candidate.dll", "--others", "none", "--enemies", "prod",
                    "--ally-spots", "1,2", "--enemy-spots", "3",
                    "--prod-ai", "RR04", "--prod-version", "unstable", "--bonus-all", "50",
                    "--engine", "recoil_2026.09.03",
                    "--opponent-ai-option", "profile=experimental_HundredBonus"]
            with patch.object(sys, "argv", argv), \
                 patch.object(run_sea.storage, "allocate", return_value=Path(directory)), \
                 patch.object(run_sea.subprocess, "run", side_effect=RuntimeError("captured")) as stage, \
                 contextlib.redirect_stdout(io.StringIO()):
                with self.assertRaisesRegex(RuntimeError, "captured"):
                    run_sea.main()
            command = stage.call_args.args[0]
            self.assertEqual(command[command.index("--prod-ai") + 1], "RR04")
            self.assertEqual(command[command.index("--prod-version") + 1], "unstable")
            self.assertEqual(command[command.index("--others") + 1], "none")
            self.assertEqual(command[command.index("--enemies") + 1], "prod")
            self.assertEqual(command[command.index("--ally-spots") + 1], "1,2")
            self.assertEqual(command[command.index("--enemy-spots") + 1], "3")
            self.assertEqual(command[command.index("--bonus-all") + 1], "50")
            self.assertNotIn("--bonus", command)
            self.assertEqual(command[command.index("--engine") + 1], "recoil_2026.09.03")
            self.assertEqual(command[command.index("--opponent-ai-option") + 1], "profile=experimental_HundredBonus")

    def test_pinned_opponent_options_are_separate_and_default_is_preserved(self):
        spots = [(100, 100, "SEA"), (1000, 1000, "SEA")]
        teams = [(0, 0, "test", "armada"), (1, 1, "prod", "cortex")]
        for opponent_options, expected in ((None, "experimental_balanced"),
                                           (["profile=experimental_HundredBonus"], "experimental_HundredBonus")):
            with self.subTest(opponent_options=opponent_options), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                args = argparse.Namespace(game="BAR test", map="fixture", map_file=None,
                    modoption=None, ai_option=["profile=experimental_balanced", "random_seed=42"],
                    opponent_dll="rr04.dll", opponent_ai_option=opponent_options,
                    bonus=None, bonus_all=50, role="SEA", side="armada")
                with patch.object(playtest, "read_prod_script", return_value=({}, {})), \
                     patch.object(playtest, "map_archive_present", return_value=True), \
                     patch.object(playtest, "map_spots", return_value=spots), \
                     patch.object(playtest, "choose_teams", return_value=teams), \
                     contextlib.redirect_stdout(io.StringIO()):
                    playtest.write_script(args, root)
                script = (root / "script.txt").read_text()
                options = re.findall(r"\[OPTIONS\] \{ ([^}]+) \}", script)
                self.assertEqual(len(options), 2)
                self.assertIn("profile=experimental_balanced;", options[0])
                self.assertIn("profile=" + expected + ";", options[1])
                if opponent_options is not None:
                    self.assertNotIn("random_seed", options[1])
                self.assertEqual(re.findall(r"Handicap=(\d+);", script), ["0", "50", "50"])

    def test_sea_comparison_keeps_installed_opponents_off_the_allied_side(self):
        spots = [(100, 100, "SEA"), (200, 200, "SEA"),
                 (900, 900, "SEA"), (1000, 1000, "SEA")]
        args = argparse.Namespace(ally_spots=None, roles="SEA", role="SEA",
                                  side="armada", others="none", enemies="prod")
        self.assertEqual(playtest.choose_teams(args, spots),
                         [(0, 0, "test", "armada"), (2, 1, "prod", "armada"),
                          (3, 1, "prod", "cortex")])
        args.enemy_spots = "3"
        self.assertEqual(playtest.choose_teams(args, spots),
                         [(0, 0, "test", "armada"), (2, 1, "prod", "armada")])
        for invalid in ("1", "3,3", "5", "bad"):
            args.enemy_spots = invalid
            with self.subTest(invalid=invalid), self.assertRaises(SystemExit):
                playtest.choose_teams(args, spots)
        args.ally_spots = "3,4"
        args.enemy_spots = "1"
        self.assertEqual(playtest.choose_teams(args, spots),
                         [(2, 0, "test", "armada"), (0, 1, "prod", "armada")])
        args.roles = "FRONT"
        spots[0] = (100, 100, "TECH")
        with self.assertRaises(SystemExit):
            playtest.choose_teams(args, spots)
        args.isolated = True
        with self.assertRaises(SystemExit):
            playtest.choose_teams(args, spots)

    def test_zero_frame_exit_fails_without_waiting(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "infolog.txt").write_text("engine setup failed\n")
            checks = root / "checks.json"
            checks.write_text('{"expect": []}')
            args = argparse.Namespace(dir=directory, checks=str(checks), role="TECH",
                minutes=3, wall_minutes=1, keep_going=True, no_stop=True,
                poll=0, print_report=False, timeline_lines=10)
            with patch.object(playtest, "engine_alive", return_value=False), \
                    patch.object(playtest.time, "sleep") as sleep, \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(playtest.watch(args), 1)
                sleep.assert_not_called()
            self.assertIn("engine exited before the game started",
                (root / "report.md").read_text(encoding="utf-8"))

    def judge(self, event_frame, deadline=20, prefix=""):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            # Both lines arrive in one read, after the simulation has finished.
            (root / "infolog.txt").write_text(
                prefix + f"[f={event_frame:07d}] fusion finished\n[f=0041400] end\n")
            checks = root / "checks.json"
            checks.write_text(json.dumps({"expect": [{"key": "fusion",
                "pattern": "fusion finished", "scope": "any", "by_minute": deadline}]}))
            args = argparse.Namespace(dir=directory, checks=str(checks), role="AIR",
                minutes=23, wall_minutes=1, keep_going=True, no_stop=True,
                poll=0, print_report=False, timeline_lines=10)
            with patch.object(playtest, "engine_alive", return_value=False), contextlib.redirect_stdout(io.StringIO()):
                result = playtest.watch(args)
            return result, (root / "report.md").read_text(encoding="utf-8")

    def test_buffered_late_event_fails_deadline(self):
        result, report = self.judge(36075)
        self.assertEqual(result, 1)
        self.assertIn("not seen by 20.0 min", report)

    def test_event_exactly_at_deadline_passes(self):
        self.assertEqual(self.judge(36000)[0], 0)

    def test_early_event_in_batch_after_deadline_passes(self):
        self.assertEqual(self.judge(33643)[0], 0)

    def test_event_without_deadline_passes(self):
        self.assertEqual(self.judge(36075, None)[0], 0)

    def test_delayed_timely_record_uses_its_own_frame(self):
        self.assertEqual(self.judge(33643, prefix="[f=0041400] newer record\n")[0], 0)

    def test_event_after_missed_predecessor_fails_without_crashing(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            info = root / "infolog.txt"
            info.write_text("[f=0036001] progress\n")
            checks = root / "checks.json"
            checks.write_text(json.dumps({"expect": [
                {"key": "first", "pattern": "first event", "scope": "any", "by_minute": 20},
                {"key": "second", "pattern": "second event", "scope": "any", "after_key": "first"}]}))
            args = argparse.Namespace(dir=directory, checks=str(checks), role="AIR",
                minutes=23, wall_minutes=1, keep_going=True, no_stop=True,
                poll=0, print_report=False, timeline_lines=10)
            def next_batch(_):
                with info.open("a") as stream:
                    stream.write("[f=0041400] second event\n")
            with patch.object(playtest, "engine_alive", return_value=True), \
                    patch.object(playtest.time, "sleep", side_effect=next_batch), \
                    contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(playtest.watch(args), 1)
            self.assertIn("came before 'first'", (root / "report.md").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
