import unittest
import re
from pathlib import Path

from sea_arena import audit_native_surface

ROOT=Path(__file__).resolve().parents[2]


class SeaNativeSurfaceAuditTests(unittest.TestCase):
    def test_accepts_promoted_mixed_hull_native_squad(self):
        failures,measurements=audit_native_surface(
            '[SEA][NativeSurface] owner=native ships=14 attack=0 defend=14 route=0\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 gather=2300,4400\n'
            '[SEA][NativeWaveFocus] team=4 body=0 focus=8455,2232 radius=2600\n'
            '[SEA][Target] unit=22 def=armroy target=41 range=700 standoff=0.80\n'
            '[SEA][Escort] armaas follows flagship=41 persistent=1 escort=101\n'
            '[SEA][Escort] armaas follows flagship=41 persistent=1 escort=102\n'
            '[SEA][Escort] armaas follows flagship=41 persistent=1 escort=103\n'
            '[SEA][Escort] armaas follows flagship=41 persistent=1 escort=104\n'
            '[SEA][Escort] armaas follows flagship=41 persistent=1 escort=105\n'
            '[SEA][NativeSurfaceTask] fight=1 units=8 mixed=1 defs=armroy,armpship\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 release=metal parity ships=14/5 '
            'metal=12000 required=10500 enemy=10000 urgent=0 power=14/150 reserve=6 staged=31\n'
            '[SEA][NativeSurface] owner=native ships=14 attack=12 defend=2 route=0')
        self.assertEqual(failures,[])
        self.assertEqual(measurements,{'owner_samples':[(14,0,14,0),(14,12,2,0)],
                                       'mixed_native_tasks':1,'gathers':1,
                                       'releases':[('metal parity',14,5,12000,10500,10000,0)],
                                       'focuses':[(4,0,8455,2232,2600)],
                                       'targets':[(22,'armroy',41,700,0.8)],
                                       'recalls':[]})

    def test_rejects_script_route_capture(self):
        failures,_=audit_native_surface(
            '[SEA][NativeSurface] route-owner violation unit=22 def=armroy\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 gather=2300,4400\n'
            '[SEA][NativeSurface] owner=native ships=6 attack=0 defend=4 route=2')
        self.assertTrue(any('CRouteTask' in failure for failure in failures))
        self.assertTrue(any('reported 2' in failure for failure in failures))
        self.assertTrue(any('promoted' in failure for failure in failures))
        self.assertTrue(any('No native metal wave released' in failure for failure in failures))
        self.assertTrue(any('SET_TARGET' in failure for failure in failures))

    def test_rejects_tiny_metal_underflow_release(self):
        failures,_=audit_native_surface(
            '[SEA][NativeSurface] owner=native ships=4 attack=4 defend=0 route=0\n'
            '[SEA][NativeSurfaceTask] fight=1 units=2 mixed=1 defs=armroy,armpship\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 gather=2300,4400\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 release=metal parity ships=2/5 '
            'metal=900 required=1000 enemy=952 urgent=0 power=2/150 reserve=0 staged=30')
        self.assertTrue(any('below minimum' in failure for failure in failures))
        self.assertTrue(any('below 1000' in failure for failure in failures))

    def test_rejects_retrickle_after_a_recalled_failed_wave(self):
        failures,_=audit_native_surface(
            '[SEA][NativeSurface] owner=native ships=8 attack=8 defend=0 route=0\n'
            '[SEA][NativeSurfaceTask] fight=5 units=8 mixed=1 defs=armroy,armpship\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 gather=2300,4400\n'
            '[SEA][NativeWave] team=4 body=0 wave=1 release=home defense ships=8/3 '
            'metal=12000 required=1000 enemy=1000 urgent=1000 power=300\n'
            '[SEA][Target] unit=22 def=armroy target=41 range=700 standoff=0.80\n'
            '[SEA][NativeWave] team=4 body=0 recall wave=1 reason=casualties '
            'committed=8 healthy=3 live=4 repairing=1 next=10\n'
            '[SEA][NativeWave] team=4 body=0 wave=2 release=home defense ships=3/3 '
            'metal=4000 required=1000 enemy=1000 urgent=1000 power=120\n')
        self.assertTrue(any('learned failure floor 10' in failure for failure in failures))

    def test_tactical_shared_placement_preserves_non_build_tasks(self):
        helper=(ROOT/'data/script/src/helpers/construction/sea_constructor_helpers.as').read_text()
        native=(ROOT/'src/circuit/module/BuilderManager.cpp').read_text()
        guard='if (int(kind)>=int(Task::BuildType::REPAIR)) return selected;'
        self.assertIn(guard,helper)
        self.assertLess(helper.index(guard),helper.index('SeaLayout::Place(u,original.buildDef,kind,anchor)'))
        self.assertIn('if (ti.ref.target == nullptr) {\n\t\t\t\treturn nullptr;\n\t\t\t}',native)

    def test_native_surface_standoff_uses_set_target_during_gather_and_attack(self):
        unit=(ROOT/'src/circuit/unit/CircuitUnit.cpp').read_text()
        defend=(ROOT/'src/circuit/task/fighter/DefendTask.cpp').read_text()
        behaviour=(ROOT/'data/config/experimental_balanced/behaviour.json').read_text()
        legion=(ROOT/'data/config/experimental_balanced/behaviour_leg.json').read_text()
        self.assertIn('circuitDef->GetStandoff() <= 0.f',unit)
        self.assertIn('[SEA][Target] unit=%i',unit)
        self.assertGreater(unit.index('CmdSetTarget(enemy);'),
                           unit.index('bool CCircuitUnit::KeepWeaponRange'))
        self.assertIn('A gathering standoff hull keeps its finite rally task',defend)
        self.assertIn('unit->CmdMoveTo(pos, UNIT_COMMAND_OPTION_RIGHT_MOUSE_KEY',defend)
        squad=(ROOT/'src/circuit/task/fighter/SquadTask.cpp').read_text()
        unit_header=(ROOT/'src/circuit/unit/CircuitUnit.h').read_text()
        self.assertIn('unit->DriveNavalStandoff(GetTarget(), timeout,',squad)
        self.assertIn('bool DriveNavalStandoff(CEnemyInfo* fallback, int timeout,',unit_header)
        self.assertIn('highest-metal eligible unit',squad)
        self.assertIn('STOP clearing its persistent SET_TARGET list',unit)
        for hull in ('armdecade','armpship','armroy','armcrus','armmship','armbats','armepoch',
                     'corpship','corroy','corcrus','cormship','corbats','corblackhy'):
            match=re.search(r'^\s*"'+hull+r'"\s*:\s*\{(.*?)^\s*\},',behaviour,re.M|re.S)
            self.assertIsNotNone(match,hull)
            block=match.group(1)
            self.assertIn('"standoff": 0.80',block,hull)
        for hull in ('legnavyfrigate','legnavydestro','legnavyartyship'):
            match=re.search(r'^\s*"'+hull+r'"\s*:\s*\{(.*?)^\s*\},',legion,re.M|re.S)
            self.assertIsNotNone(match,hull)
            block=match.group(1)
            self.assertIn('"standoff": 0.80',block,hull)

    def test_native_surface_release_is_recalled_and_escalated_after_losses(self):
        waves=(ROOT/'data/script/src/systems/sea/sea_native_waves.as').read_text()
        profile=(ROOT/'data/script/experimental_balanced/main.as').read_text()
        math=(ROOT/'data/script/src/helpers/math/sea_math.as').read_text()
        self.assertIn('dictionary waves, battles, enemyMetal, urgentMetal, generation, failureFloor;',waves)
        self.assertIn('SeaMath::NativeSurfaceWavePowerReady(wave.ownPower,requiredPower)',waves)
        self.assertIn('SeaMath::NativeSurfaceBattleRebuild(ready,battle.committedShips',waves)
        self.assertIn('aiMilitaryMgr.TransferUnit(unit,gather.gather)',waves)
        self.assertIn('SeaMath::NativeSurfaceOffensiveMinimum(\n            contactMinimum,FailureFloor(wave.body))',waves)
        self.assertIn('NativeSurfaceFailureFloor',math)
        self.assertIn('NativeSurfaceWaveMinPower = 150.0f',profile)
        self.assertIn('NativeSurfaceWaveMinShips = 5',profile)
        self.assertIn('NativeSurfaceWaveMaximumShips = 30',profile)
        self.assertIn('NativeSurfaceFailureMaximumShips = 16',profile)
        self.assertIn('NativeSurfaceStagingHold(',waves)
        self.assertIn('ReleaseGather(wave.gather,wave.readyIds)',waves)
        self.assertNotIn('SetGatherPower(wave.gather,0.0f)',waves)
        self.assertIn('active !is null && active.ids.length()>0',waves)

    def test_balanced_submarine_response_has_no_stale_threshold_override(self):
        profile=(ROOT/'data/script/experimental_balanced/main.as').read_text()
        self.assertEqual(profile.count('AssaultSubResponseMinimum = 3'),1)
        self.assertNotIn('AssaultSubResponseMinimum = 10',profile)
        self.assertIn('AssaultSubResponseRatio = 2.0f',profile)

    def test_flagship_escorts_use_persistent_guard_tasks(self):
        operations=(ROOT/'data/script/src/systems/sea/sea_operations.as').read_text()
        protection=(ROOT/'data/script/src/systems/sea/sea_protection.as').read_text()
        guard=(ROOT/'src/circuit/task/fighter/GuardTask.cpp').read_text()
        task=(ROOT/'data/script/src/task.as').read_text()
        self.assertIn('TaskF::PersistentGuard(vip)',operations)
        self.assertIn('PersistentFlagshipEscorts()',operations)
        self.assertIn('persistentEscortVips',operations)
        self.assertIn('TaskF::PersistentGuard(vip)',protection)
        self.assertIn('class AirEscort',protection)
        self.assertIn('for (uint i=0;i<airEscorts.length();++i)',protection)
        self.assertIn('if (FlagshipAA(def)) continue;',operations)
        self.assertIn('SFightTask PersistentGuard',task)
        self.assertIn('if (persistent) {',guard)
        self.assertIn('[SEA][PersistentGuard] unit=%i vip=%i persistent=1',guard)
        persistent_block=guard[guard.index('if (persistent) {'):guard.index('CEnemyInfo* target = nullptr')]
        self.assertNotIn('unit->Attack',persistent_block)
        self.assertIn('persistent=1',operations)

    def test_tidal_admission_is_sequential_and_counts_started_projects(self):
        economy=(ROOT/'data/script/src/systems/sea/sea_economy.as').read_text()
        build=(ROOT/'data/script/src/roles/sea/sea_build.as').read_text()
        helper=(ROOT/'data/script/src/helpers/construction/sea_constructor_helpers.as').read_text()
        objectives=(ROOT/'data/script/src/roles/sea/sea.as').read_text()
        profile=(ROOT/'data/script/experimental_balanced/main.as').read_text()
        self.assertIn('int InFlight(CCircuitDef@ d)',economy)
        self.assertIn('if (SeaEconomy::InFlight(d)>=parallelLimit) return null;',build)
        self.assertIn('TidalParallelProjects = 1',profile)
        self.assertIn('ConverterParallelProjects = 1',profile)
        self.assertIn('SeaEconomy::FundedEnergySoon(30.0f)<SeaEconomy::HomeEnergyTarget()',build)
        self.assertIn('SeaEconomy::InFlight(tidal)>=AiMax(1,Global::RoleSettings::Sea::TidalParallelProjects)',helper)
        self.assertIn('SeaEconomy::InFlight(tidal)>=AiMax(1,Global::RoleSettings::Sea::TidalParallelProjects)',objectives)


if __name__=='__main__':
    unittest.main()
