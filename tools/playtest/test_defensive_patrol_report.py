import unittest
from defensive_patrol_report import analyze

class PatrolReportTests(unittest.TestCase):
    def trace(self,end=19500):
        return ('DEFENSE: intercept patrol squad=1 target=42 frame=1500\n'
                '[RangedArena] frame=6000 unit id=7 unit=armstump x=1000 z=1000\n'
                '[RangedArena] frame=6500 unit id=7 unit=armstump x=1200 z=1000\n'
                f':F:{end}:L::[DefensiveGroups] released comm-42\n')
    def test_full_interval_and_movement(self):self.assertTrue(analyze(self.trace())['passed'])
    def test_early_release_fails(self):self.assertFalse(analyze(self.trace(19000))['passed'])
    def test_access_reset_requires_a_new_full_interval(self):
        text=self.trace().replace(':F:19500:', 'DEFENSE: intercept patrol squad=1 target=42 frame=12000\n:F:19500:')
        self.assertFalse(analyze(text)['passed'])
    def test_approach_alone_is_not_patrolling(self):
        self.assertFalse(analyze(self.trace().replace('frame=6000','frame=1600').replace('frame=6500','frame=1700'))['passed'])
