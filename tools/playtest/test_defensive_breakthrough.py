import unittest
from defensive_breakthrough import analyze


class BreakthroughEvidenceTests(unittest.TestCase):
    def fixture(self, commander=True, adjacent=2, early_losses=0):
        cfg=dict(starts=[[1000,1000],[7200,1000]],require_enemy_commander_kill=True,
                 adjacent_economy=dict(centre=[7376,1904],radius=350,minimum_kills=2))
        lines=[f'[DefensiveGroups] member squad=1 id={unit} unit=armstump' for unit in range(10)]
        if early_losses:
            lines+=['DEFENSE: squad=1 phase=4->1 minhp=1 frame=10']
            lines += [f'[RangedArena] frame=20 death id={unit} team=0 unit=armstump' for unit in range(early_losses)]
            lines+=['DEFENSE: squad=1 phase=1->3 minhp=.6 frame=25',
                    'DEFENSE: squad=1 phase=3->4 minhp=.6 frame=30']
        lines+=['DEFENSE: breakthrough squad=1 own=1800 defenders=1000 ratio=1.80 members=10 frame=100',
                '[RangedArena] frame=110 death id=100 team=1 unit=corllt',
                '[RangedArena] frame=120 death id=101 team=1 unit=corsolar']
        if commander:lines+=['[RangedArena] frame=125 death id=102 team=1 unit=armcom']
        for unit in range(adjacent):
            lines += [f'[RangedArena] frame=10 spawn id={200+unit} team=1 unit=corsolar x=7376 z=1904',
                      f'[RangedArena] frame=150 death id={200+unit} team=1 unit=corsolar']
        for frame,x in ((105,2000),(160,7500)):
            lines += [f'[RangedArena] frame={frame} unit id={unit} unit=armstump x={x} z=1000'
                      for unit in range(early_losses,10)]
        lines+=['[BattleSquads] squad 1 chain: reached the end of its lane',
                '[BattleSquads] squad 1 chain: attacks corridor 3 next']
        return '\n'.join(lines),cfg

    def test_actual_commander_and_adjacent_economy_deaths_are_required(self):
        self.assertTrue(analyze(*self.fixture())['passed'])
        self.assertIn('visible enemy commander not killed after conversion',analyze(*self.fixture(commander=False))['failures'])
        self.assertIn('adjacent backline economy not cleared',analyze(*self.fixture(adjacent=1))['failures'])

    def test_whole_run_casualty_scope_cannot_hide_excess_brush_losses(self):
        result=analyze(*self.fixture(early_losses=3))
        self.assertIn('pre-conversion Brush pass exceeded20% starting-cohort losses',result['failures'])
        self.assertEqual(result['pre_conversion_pass_losses'],[.3])

    def test_post_conversion_losses_are_separate_from_brush_pass_budget(self):
        text,cfg=self.fixture()
        text+='\n'+'\n'.join(f'[RangedArena] frame=170 death id={unit} team=0 unit=armstump' for unit in range(8))
        self.assertTrue(analyze(text,cfg)['passed'])


if __name__=='__main__':unittest.main()
