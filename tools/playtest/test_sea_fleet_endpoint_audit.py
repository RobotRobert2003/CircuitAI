import unittest

from sea_arena import audit_fleet_endpoint


class SeaFleetEndpointAuditTests(unittest.TestCase):
    def test_accepts_mixed_hulls_with_one_endpoint_and_different_fire_range(self):
        failures,measurements=audit_fleet_endpoint(
            '[t=00:01:00][f=0001800] Skirmish AI <test>: :::AI LOG:S:4:T:4:F:1800:L::'
            '[SEA][Fleet] armroy n=8 target=10 goal=4000,4400 fleetGoal=4000,4400 inRange=1\n'
            '[t=00:01:00][f=0001800] Skirmish AI <test>: :::AI LOG:S:4:T:4:F:1800:L::'
            '[SEA][Fleet] armpship n=6 target=11 goal=4000,4400 fleetGoal=4000,4400 inRange=0')
        self.assertEqual(failures,[])
        self.assertEqual(measurements,{'mixed_endpoint_frames':1,'range_specific_fire_frames':1})

    def test_rejects_hull_specific_destination(self):
        failures,_=audit_fleet_endpoint(
            '[f=0001800] :::AI LOG:S:4:T:4:F:1800:L::'
            '[SEA][Fleet] armroy n=8 target=10 goal=4100,4400 fleetGoal=4000,4400 inRange=1\n'
            '[f=0001800] :::AI LOG:S:4:T:4:F:1800:L::'
            '[SEA][Fleet] armpship n=6 target=11 goal=4000,4400 fleetGoal=4000,4400 inRange=0')
        self.assertTrue(any('differs' in failure for failure in failures))


if __name__=='__main__':
    unittest.main()
