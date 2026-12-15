void test_hover_opening_and_constructor_ladder() {
    Check(TacticalMath::ProductionStep(0,0,0,5,3,3,10)==TacticalMath::ProductConstructor);
    Check(TacticalMath::ProductionStep(1,0,0,5,3,3,10)==TacticalMath::ProductFastAssault);
    Check(TacticalMath::ProductionStep(1,4,4,5,3,3,10)==TacticalMath::ProductFastAssault);
    Check(TacticalMath::ProductionStep(1,5,5,5,3,3,10)==TacticalMath::ProductConstructor);
    Check(TacticalMath::ProductionStep(2,5,5,5,3,3,10)==TacticalMath::ProductConstructor);
    Check(TacticalMath::ProductionStep(3,5,5,5,3,3,10)==TacticalMath::ProductDefault);
    Check(TacticalMath::ProductionStep(3,5,7,5,3,3,10)==TacticalMath::ProductDefault);
    Check(TacticalMath::ProductionStep(3,5,8,5,3,3,10)==TacticalMath::ProductConstructor);
    Check(TacticalMath::ProductionStep(4,5,10,5,3,3,10)==TacticalMath::ProductDefault);
    Check(TacticalMath::ProductionStep(10,5,100,5,3,3,10)==TacticalMath::ProductDefault);

    Check(TacticalMath::StartT2VehiclePlant(24.9f,25.0f,0,0,false)==false);
    Check(TacticalMath::StartT2VehiclePlant(25.0f,25.0f,0,0,false));
    Check(TacticalMath::StartT2VehiclePlant(50.0f,25.0f,1,0,false)==false);
    Check(TacticalMath::StartT2VehiclePlant(50.0f,25.0f,0,1,false)==false);
    Check(TacticalMath::StartT2VehiclePlant(50.0f,25.0f,0,0,true)==false);
    Check(TacticalMath::T2VehicleConstructorNeed(0,0,3)==3);
    Check(TacticalMath::T2VehicleConstructorNeed(1,1,3)==1);
    Check(TacticalMath::T2VehicleConstructorNeed(3,0,3)==0);

    Check(TacticalMath::StartLandGantry(true,0,0));
    Check(!TacticalMath::StartLandGantry(false,0,0));
    Check(!TacticalMath::StartLandGantry(true,1,0));
    Check(!TacticalMath::StartLandGantry(true,0,1));
    Check(TacticalMath::AmphibiousWaveSize(0.0f,5,10,25.0f)==5);
    Check(TacticalMath::AmphibiousWaveSize(50.0f,5,10,25.0f)==7);
    Check(TacticalMath::AmphibiousWaveSize(125.0f,5,10,25.0f)==10);
    Check(TacticalMath::AmphibiousWaveSize(500.0f,5,10,25.0f)==10);
    Check(TacticalMath::T3HoverBatchTurn(0,2));
    Check(!TacticalMath::T3HoverBatchTurn(1,2));
    Check(TacticalMath::T3HoverBatchTurn(2,2));
    Check(TacticalMath::T3BatchSize(0,2,10)==10);
    Check(TacticalMath::T3BatchSize(1,2,10)==1);
}
