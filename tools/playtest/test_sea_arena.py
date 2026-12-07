import argparse
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import sea_arena
from sea_arena import scenario_label, frozen_actor_condition, audit_transit, apply_start_boxes


class ScenarioLabelTests(unittest.TestCase):
    def test_bonus_all_reaches_stage_without_changing_default(self):
        for bonus in (None, 50):
            with self.subTest(bonus=bonus), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                definition = root / 'case.json'
                definition.write_text('{"name":"fixture"}')
                args = argparse.Namespace(case='fixture', control=False, seed=1, dll='test.dll',
                    data='data', side='armada', speed=20, minutes=1, profile='experimental_balanced',
                    bonus_all=bonus)
                with patch.object(sea_arena.storage, 'resolve_definition', return_value=definition), \
                     patch.object(sea_arena.storage, 'allocate', return_value=root), \
                     patch.object(sea_arena.subprocess, 'run', side_effect=RuntimeError('captured')) as stage:
                    with self.assertRaisesRegex(RuntimeError, 'captured'):
                        sea_arena.prepare(args)
                command = stage.call_args.args[0]
                option = '--bonus' if bonus is None else '--bonus-all'
                self.assertEqual(command[command.index(option) + 1], '0' if bonus is None else '50')
                self.assertNotIn('--bonus-all' if bonus is None else '--bonus', command)

    def test_boxes_keep_team_assignment_and_spectator_section(self):
        text='[ALLYTEAM0] { NumAllies=0; }\n[ALLYTEAM1] { NumAllies=0; }\n[ALLYTEAM2] { NumAllies=0; }'
        result=apply_start_boxes(text,[[0,0,1,.5],[0,.5,1,1]])
        self.assertIn('StartRectBottom=0.5;', result)
        self.assertIn('[ALLYTEAM1] { NumAllies=0; StartRectLeft=0; StartRectTop=0.5;', result)
        self.assertTrue(result.endswith('[ALLYTEAM2] { NumAllies=0; }'))

    def test_invalid_or_missing_box_section_fails(self):
        with self.assertRaises(ValueError): apply_start_boxes('',[[0,0,1,1]])
        with self.assertRaises(ValueError): apply_start_boxes('[ALLYTEAM0] {}',[[1,0,0,1]])

    def test_transit_ignores_non_state_boat_messages(self):
        case={'groups':[{'team':0,'unit':'armroy','count':1}],
              'native_transit':{'unit':'armroy','points':[[10,20]]}}
        text=(' [SeaArena] frame=3000 boat id=2 unit=armroy x=10 z=20 health=100 maxhealth=100 queue=0\n'
              ' [SeaArena] frame=3001 boat id=2 unit=armroy x=10 z=20 health=100\n')
        self.assertEqual(audit_transit(text,case),[])
    def test_repair_fixture_freezes_production_not_static_assistance(self):
        self.assertEqual(frozen_actor_condition('factory',True), 'SeaEconomy::SupportedFactory(u.circuitDef)')
        self.assertIn('ConstructorDef', frozen_actor_condition('builder',True))
        self.assertEqual(frozen_actor_condition('factory',False), 'ai.frame>=0')
    def test_existing_short_categories_are_unchanged(self):
        self.assertEqual(scenario_label('surface-line'), 'surface-line-cand')

    def test_long_related_cases_do_not_collapse(self):
        names = [scenario_label('legion-submarine-'+end, control)
                 for end in ('supported', 'unsupported') for control in (True, False)]
        self.assertEqual(len(set(names)), 4)
        self.assertTrue(all(len(name)<=24 for name in names))


if __name__ == '__main__':
    unittest.main()
