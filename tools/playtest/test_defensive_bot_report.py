import unittest
from defensive_bot_report import analyze

class BotReportTests(unittest.TestCase):
    def trace(self):
        return '[DefensiveGroups] opened comm-42 squad=1 members=6\n'+'\n'.join(f'[RangedArena] frame=100 finished id={i} team=1 unit=armpw\n'
            f'[RangedArena] frame=200 given id={i} from=1 to=0 unit=armpw\n'
            f'[DefensiveGroups] comm-42 bot gift joined id={i}\n'
            f'[RangedArena] frame=300 shot id={i}\n'
            f'[RangedArena] frame=300 damage id=42 team=2 amount=9 attacker={i}' for i in range(1,9))+'\n[RangedArena] frame=400 death id=42 team=2 unit=corcom'
    def test_complete_batch(self):self.assertTrue(analyze(self.trace())['passed'])
    def test_message_without_transfer_is_not_proof(self):
        text='\n'.join(l for l in self.trace().splitlines() if 'given id=8 ' not in l)
        self.assertFalse(analyze(text)['passed'])
    def test_partial_recipient_admission_fails(self):
        self.assertFalse(analyze(self.trace().replace('bot gift joined id=8','ignored id=8'))['passed'])
    def test_extra_batch_fails(self):
        self.assertFalse(analyze(self.trace()+'\n[RangedArena] given id=9 from=1 to=0 unit=armpw')['passed'])
    def test_firing_at_escorts_is_not_commander_damage(self):
        self.assertFalse(analyze(self.trace().replace('damage id=42','damage id=43'))['passed'])
