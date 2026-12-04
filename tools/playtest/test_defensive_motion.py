import unittest
from defensive_motion import analyze


class DefensiveMotionTest(unittest.TestCase):
    def test_observed_motion_excludes_unowned_and_incoming_units(self):
        text = '\n'.join([
            'member squad=1 id=10 unit=armstump',
            'DEFENSE: squad=1 phase=4->1 minhp=1 frame=0',
            'DEFENSE: squad=1 phase=2->3 minhp=.8 frame=100',
            'member squad=1 id=11 unit=armstump',
            'frame=160 defensive_motion id=10 speed=60 max=75 command=10 fire=3 preferred=-1 commander=0 inrange=0',
            'frame=160 defensive_motion id=11 speed=0 max=75 command=20 fire=0 preferred=-1 commander=0 inrange=0',
            'frame=160 defensive_motion id=12 speed=0 max=75 command=20 fire=0 preferred=-1 commander=0 inrange=0'])
        result = analyze(text)
        self.assertEqual(result['phases']['peel']['samples'], 1)
        self.assertEqual(result['phases']['peel']['median_fraction_of_slowest_max'], .8)
        self.assertEqual(result['phases']['peel']['move_fraction'], 1)

    def test_out_of_range_commander_preference_is_reported(self):
        result = analyze('member squad=1 id=10 unit=armstump\nframe=160 defensive_priority id=10 target=20 inrange=0')
        self.assertEqual(result['outside_range'], [dict(frame=160, unit=10, target=20)])

    def test_existing_preference_can_leave_range_between_decisions(self):
        result = analyze('member squad=1 id=10 unit=armstump\nframe=150 defensive_priority id=10 target=20 inrange=1\nframe=160 defensive_motion id=10 speed=60 max=75 command=10 fire=3 preferred=20 commander=1 inrange=0')
        self.assertEqual(result['outside_range'], [])
        self.assertEqual(len(result['out_of_range_observations']), 1)

    def test_no_samples_are_not_fabricated_as_full_speed(self):
        self.assertIsNone(analyze('')['phases']['peel']['median_speed'])
