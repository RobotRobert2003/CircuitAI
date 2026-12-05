import unittest
from defensive_motion import analyze


class DefensiveMotionTest(unittest.TestCase):
    def test_source_selection_uses_engine_reach_at_send_not_late_activation(self):
        result=analyze('\n'.join([
            'member squad=1 id=10 unit=armstump',
            'frame=100 defensive_reach id=10 target=20 inrange=1',
            'DEFENSE: preferred squad=1 id=10 target=20 action=select frame=110',
            'frame=120 defensive_reach id=10 target=20 inrange=0',
            'frame=125 defensive_priority id=10 target=20 inrange=0']))
        self.assertEqual(len(result['outside_range']),1)
        self.assertEqual(result['source_selection_samples'],1)
        self.assertEqual(result['source_selection_outside_range'],[])
        self.assertEqual(result['source_selection_unknown_range'],[])

    def test_source_selection_before_actual_range_entry_is_a_failure(self):
        result=analyze('\n'.join([
            'frame=100 defensive_reach id=10 target=20 inrange=0',
            'DEFENSE: preferred squad=1 id=10 target=20 action=select frame=110',
            'frame=111 defensive_reach id=10 target=20 inrange=1']))
        self.assertEqual(result['source_selection_outside_range'],[dict(frame=110,unit=10,target=20)])

    def test_source_selection_with_no_prior_engine_evidence_is_unknown(self):
        result=analyze('DEFENSE: preferred squad=1 id=10 target=20 action=select frame=110')
        self.assertEqual(result['source_selection_unknown_range'],[dict(frame=110,unit=10,target=20)])

    def test_safe_cohesion_wait_is_distinct_from_stopping_under_fire(self):
        prefix='member squad=1 id=10 unit=armstump\nDEFENSE: squad=1 phase=4->1 frame=0\nDEFENSE: squad=1 phase=1->2 frame=1\n'
        def row(frame,speed,command,exposed):
            return f'frame={frame} defensive_motion id=10 speed={speed} max=54 command={command} fire=2 preferred=-1 commander=0 inrange=0 exposed={exposed}'
        result=analyze(prefix+row(15,54,10,1)+'\n'+row(30,0,-1,0))
        self.assertEqual(result['phases']['sweep']['move_fraction'],.5)
        self.assertEqual(result['exposure']['move_fraction'],1)
        result=analyze(prefix+row(15,54,10,1)+'\n'+row(30,0,-1,1))
        self.assertEqual(result['exposure']['move_fraction'],.5)
        self.assertEqual(result['exposure']['median_fraction_of_slowest_max'],.5)

    def test_short_sweep_includes_initial_braking_and_subsequent_progress(self):
        lines=[f'member squad=1 id={u} unit=armstump' for u in range(3)]
        lines+=['DEFENSE: squad=1 phase=4->1 frame=0','DEFENSE: squad=1 phase=1->2 frame=100']
        for frame,x,speed in ((105,100,0),(120,127,54),(135,154,54)):
            for unit in range(3):
                lines += [f'frame={frame} defensive_motion id={unit} speed={speed} max=54 command=10 fire=3 preferred=-1 commander=0 inrange=0',
                          f'frame={frame} unit id={unit} unit=armstump x={x} z={unit*20}']
        lines+=['DEFENSE: squad=1 phase=2->3 frame=145']
        sweep=analyze('\n'.join(lines))['phases']['sweep']
        self.assertEqual(sweep['samples'],9)
        self.assertEqual(sweep['centroid_samples'],2)
        self.assertEqual(sweep['median_centroid_speed'],54)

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

    def test_released_army_returns_to_ordinary_control(self):
        result=analyze('\n'.join([
            'member squad=1 id=10 unit=armstump',
            'frame=100 defensive_priority id=10 target=20 inrange=0',
            'SQUAD: release squad=1 label=Commander Intercept frame=110',
            'frame=120 defensive_priority id=10 target=20 inrange=0']))
        self.assertEqual(result['outside_range'],[dict(frame=100,unit=10,target=20)])

    def test_a_previous_route_cannot_remove_a_new_owner(self):
        result=analyze('\n'.join([
            'member squad=1 id=10 unit=armstump',
            'SQUAD: taken squad=1 unit=10 by another route frame=100',
            'frame=110 defensive_priority id=10 target=20 inrange=0',
            'member squad=2 id=10 unit=armstump',
            'SQUAD: taken squad=1 unit=10 by another route frame=120',
            'frame=130 defensive_priority id=10 target=20 inrange=0']))
        self.assertEqual(result['outside_range'],[dict(frame=130,unit=10,target=20)])

    def test_fast_hulls_do_not_substitute_for_formation_progress(self):
        lines=[f'member squad=1 id={u} unit=armstump' for u in range(3)]
        lines+=['DEFENSE: squad=1 phase=4->1 frame=0','DEFENSE: squad=1 phase=1->2 frame=1']
        for frame,x in ((90,100),(120,140)):
            for unit in range(3):
                lines += [f'frame={frame} defensive_motion id={unit} speed=54 max=54 command=10 fire=3 preferred=-1 commander=0 inrange=0',
                          f'frame={frame} unit id={unit} unit=armstump x={x} z={unit*20}']
        sweep=analyze('\n'.join(lines))['phases']['sweep']
        self.assertEqual(sweep['median_speed'],54)
        self.assertEqual(sweep['median_centroid_speed'],40)
        self.assertAlmostEqual(sweep['median_centroid_fraction_of_slowest'],40/54)

    def test_incoming_reserve_cannot_teleport_the_formation_centre(self):
        lines=[f'member squad=1 id={u} unit=armstump' for u in range(3)]
        lines+=['DEFENSE: squad=1 phase=4->1 frame=0','DEFENSE: squad=1 phase=1->2 frame=1']
        for frame,x in ((90,100),(120,154)):
            if frame==120:lines+=['member squad=1 id=9 unit=armstump']
            for unit in range(3):
                lines += [f'frame={frame} defensive_motion id={unit} speed=54 max=54 command=10 fire=3 preferred=-1 commander=0 inrange=0',
                          f'frame={frame} unit id={unit} unit=armstump x={x} z={unit*20}']
            if frame==120:lines+=['frame=120 unit id=9 unit=armstump x=9999 z=9999']
        self.assertEqual(analyze('\n'.join(lines))['phases']['sweep']['median_centroid_speed'],54)
