import unittest
from defensive_report import analyze, production, opening_order, guard


class DefensiveReportTest(unittest.TestCase):
    def test_exit_fire_is_part_of_the_pass_but_entry_majority_is_separate(self):
        rows = [row for row in self.fixture() if ' shot ' not in row]
        rows += [f'[RangedArena] frame=80 shot id={i}' for i in range(6)]
        result=analyze('\n'.join(rows))
        self.assertTrue(result['passed'])
        self.assertTrue(result['passes'][0]['majority_fired'])
        self.assertFalse(result['passes'][0]['majority_before_peel'])

    def test_guard_needs_continuous_safe_engine_observations(self):
        rows = ['[DefensiveGroups] brush-0 guarding artillery=2']
        rows += [f'[RangedArena] frame={f} heavy_guard units=12 in_range=0' for f in range(6600, 9030, 30)]
        self.assertTrue(guard('\n'.join(rows))['passed'])
        self.assertFalse(guard('\n'.join(rows[:-50]))['passed'])
        self.assertFalse(guard('\n'.join(rows).replace('in_range=0', 'in_range=1', 1))['passed'])
        self.assertFalse(guard('\n'.join(rows), return_after=580)['passed'])
        rows += [f'[RangedArena] frame={f} heavy_guard units=12 in_range=0' for f in range(17400, 19230, 30)]
        self.assertTrue(guard('\n'.join(rows), return_after=580)['passed'])

    def test_opening_checks_completion_not_queueing_and_preserves_constructors(self):
        cfg = dict(defensive_opening=dict(unit='armlatnk', count=2, heavy='armbull'), constructor_minimum={'armcv': 1})
        rows = ['[RangedArena] frame=10 finished id=1 team=0 unit=armcv',
                '[RangedArena] frame=20 finished id=2 team=0 unit=armlatnk',
                '[RangedArena] frame=30 finished id=3 team=0 unit=armlatnk',
                '[f=000030] [DefensiveGroups] brush-0 factory=99 builds armbull']
        self.assertTrue(opening_order('\n'.join(rows), cfg)['passed'])
        self.assertFalse(opening_order('\n'.join(rows).replace('[f=000030]', '[f=000025]'), cfg)['passed'])
        self.assertFalse(opening_order('\n'.join(rows[1:]), cfg)['passed'])

    def fixture(self):
        rows = [f'[DefensiveGroups] member squad=1 id={i} unit=armstump' for i in range(10)]
        rows += ['DEFENSE: squad=1 phase=4->1 minhp=1.000 frame=30']
        rows += [f'[RangedArena] frame=40 shot id={i}' for i in range(6)]
        rows += ['DEFENSE: squad=1 phase=2->3 minhp=0.700 frame=60',
                 'DEFENSE: squad=1 phase=3->4 minhp=0.600 frame=90']
        return rows

    def test_peel_losses_count_and_reinforcements_do_not_dilute_them(self):
        rows = self.fixture()
        rows += [f'[DefensiveGroups] member squad=1 id={i} unit=armstump' for i in range(10, 30)]
        rows += [f'[RangedArena] frame=75 death id={i}' for i in range(3)]
        result = analyze('\n'.join(rows))
        self.assertFalse(result['passed'])
        self.assertEqual(result['passes'][0]['loss_fraction'], .3)

    def test_native_fired_census_alone_cannot_pass(self):
        rows = [r for r in self.fixture() if ' shot ' not in r]
        self.assertFalse(analyze('\n'.join(rows))['passed'])
        self.assertTrue(analyze('\n'.join(self.fixture()))['passed'])

    def test_utility_losses_count_but_do_not_inflate_the_firing_majority(self):
        rows=self.fixture()
        rows=[f'[DefensiveGroups] member squad=1 id={i} unit=armjam' for i in range(10,15)]+rows
        rows += [f'[RangedArena] frame=75 death id={i}' for i in range(10,14)]
        result=analyze('\n'.join(rows))
        self.assertTrue(result['passes'][0]['majority_fired'])
        self.assertEqual(result['passes'][0]['losses'],4)
        self.assertEqual(result['passes'][0]['loss_fraction'],4/15)
        self.assertFalse(result['passed'])

    def test_production_requires_distinct_completed_units(self):
        line = '[DefensiveGroups] member squad=1 id=7 unit=armlatnk'
        self.assertFalse(production(line+'\n'+line, {'armlatnk': 2})['passed'])
        self.assertTrue(production(line+'\n'+line.replace('id=7', 'id=8'), {'armlatnk': 2})['passed'])

    def test_unfinished_peel_cannot_conceal_excess_losses(self):
        rows = [r for r in self.fixture() if '3->4' not in r]
        rows += [f'[RangedArena] frame=75 death id={i}' for i in range(3)]
        result = analyze('\n'.join(rows))
        self.assertIn('pass exceeded 20% starting-cohort losses', result['failures'])
        self.assertEqual(result['incomplete_passes'][0]['loss_fraction'], .3)


if __name__ == '__main__':
    unittest.main()
