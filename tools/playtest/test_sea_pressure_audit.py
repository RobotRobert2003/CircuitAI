import unittest

from sea_arena import audit_pressure


SPEC={'minimum_step':500,'maximum_step':800}


class SeaPressureAuditTests(unittest.TestCase):
    def test_accepts_bounded_step_with_live_fleet(self):
        failures,measurements=audit_pressure(
            '[f=000120] [SEA][Squad] team=4 body=0 pressure outmatched step '
            'state=attack joined=6 ships=18/18 live=18 repair=2 '
            'pressure=1 pressureDistance=650 pressurePoint=3000,4400\n'
            '[f=000600] [SEA][SquadPressure] team=4 body=0 resume ships=17/18 hold=15',
            SPEC)
        self.assertEqual(failures,[])
        self.assertEqual(measurements,{'pressure_steps':[650],'resumes':1})

    def test_rejects_full_fallback_and_invalid_step(self):
        failures,_=audit_pressure(
            '[f=000120] [SEA][Squad] team=4 body=0 pressure outmatched step '
            'joined=0 ships=0/18 live=0 repair=0 '
            'pressure=1 pressureDistance=1200 pressurePoint=2000,4400\n'
            '[f=000210] [SEA][Squad] team=4 body=0 fallback outmatched',
            SPEC)
        self.assertTrue(any('cleared' in failure for failure in failures))
        self.assertTrue(any('exceeds' in failure for failure in failures))
        self.assertTrue(any('fallback' in failure for failure in failures))

    def test_rejects_missing_step(self):
        failures,_=audit_pressure('[SEA][SquadPressure] resume ships=18/18 hold=15',SPEC)
        self.assertIn('No bounded pressure step was observed',failures)


if __name__=='__main__':
    unittest.main()
