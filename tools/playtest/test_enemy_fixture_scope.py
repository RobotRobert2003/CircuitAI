"""Enemy routing must not rewrite a separately declared allied hold seat."""
import unittest
from ranged_arena import enemy_fixture_scope


class EnemyFixtureScopeTests(unittest.TestCase):
    def test_donor_keeps_its_declared_hold_scope(self):
        source = '''if (ai.teamId==1 && u.circuitDef.IsMobile()) { enemy(); }
if((ai.teamId==0 || ai.teamId==1) && u.circuitDef.IsMobile()) { allied(); }'''
        result = enemy_fixture_scope(source, '(ai.teamId==2)')
        self.assertIn('if ((ai.teamId==2) && u.circuitDef.IsMobile()) { enemy(); }', result)
        self.assertIn('if((ai.teamId==0 || ai.teamId==1) && u.circuitDef.IsMobile()) { allied(); }', result)

    def test_commander_exclusion_and_multiple_enemy_teams_survive(self):
        source='if (ai.teamId==1 && u.circuitDef.IsMobile() && !u.circuitDef.IsRoleAny(Unit::Role::COMM.mask)) { enemy(); }'
        result=enemy_fixture_scope(source,'(ai.teamId==1 || ai.teamId==2)')
        self.assertIn('ai.teamId==1 || ai.teamId==2', result)
        self.assertIn('&& !u.circuitDef.IsRoleAny(Unit::Role::COMM.mask)', result)

    def test_missing_route_is_not_silently_accepted(self):
        with self.assertRaises(ValueError):enemy_fixture_scope('allied();','(ai.teamId==2)')


if __name__=='__main__':unittest.main()
