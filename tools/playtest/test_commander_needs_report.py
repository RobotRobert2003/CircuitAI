import unittest
from commander_needs_report import analyze

class CommanderNeedsTests(unittest.TestCase):
    def trace(self):
        return (':F:100:L::[DefensiveGroups] opened brush-0 squad=1 members=20\n'
            ':F:200:L::[CommanderGroup] recruit seat=3 def=armseer\n'
            ':F:250:L::[CommanderGroup] recruit seat=4 def=armjam\n'
            ':F:300:L::[DefensiveGroups] brush-0 factory=7 builds armlatnk\n'
            '[CommanderNeeds] radar=11 jammer=12 radar_owned=true jammer_owned=true radar_squad=-1 jammer_squad=-1\n')
    def test_support_precedes_combat_and_retains_ownership(self):self.assertTrue(analyze(self.trace())['passed'])
    def test_late_jammer_fails(self):self.assertFalse(analyze(self.trace().replace(':F:250:',':F:350:'))['passed'])
    def test_brush_taking_support_fails(self):
        self.assertFalse(analyze(self.trace()+'[DefensiveGroups] member squad=1 id=11 unit=armseer')['passed'])
    def test_already_served_needs_do_not_prove_takeover_priority(self):
        self.assertFalse(analyze(self.trace().replace(':F:200:',':F:50:'))['passed'])
