namespace TacticalMath {
    const int ProductDefault = 0;
    const int ProductConstructor = 1;
    const int ProductFastAssault = 2;

    int ConstructorTarget(int combatUnits, int openingCombat, int openingConstructors,
        int combatPerConstructor, int maximumConstructors) {
        if (maximumConstructors<=0) return 0;
        const int base=openingConstructors<maximumConstructors
            ? openingConstructors : maximumConstructors;
        if (combatPerConstructor<=0 || combatUnits<=openingCombat) return base;
        const int earned=(combatUnits-openingCombat)/combatPerConstructor;
        const int target=base+earned;
        return target<maximumConstructors ? target : maximumConstructors;
    }

    int ProductionStep(int constructors,int fastAssault,int combatUnits,
        int openingCombat,int openingConstructors,int combatPerConstructor,
        int maximumConstructors) {
        if (constructors<=0) return ProductConstructor;
        if (fastAssault<openingCombat) return ProductFastAssault;
        const int calculated=ConstructorTarget(combatUnits,openingCombat,openingConstructors,
            combatPerConstructor,maximumConstructors);
        const int target=calculated<maximumConstructors ? calculated : maximumConstructors;
        return constructors<target ? ProductConstructor : ProductDefault;
    }

    bool StartT2VehiclePlant(float metalIncome,float requiredMetalIncome,
        int standingPlants,int unfinishedPlants,bool queued) {
        return metalIncome>=requiredMetalIncome && standingPlants<=0
            && unfinishedPlants<=0 && !queued;
    }

    int T2VehicleConstructorNeed(int standing,int pending,int target) {
        const int wanted=target>0 ? target : 0;
        const int projected=standing+pending;
        return projected<wanted ? wanted-projected : 0;
    }

    bool StartLandGantry(float metalIncome,float energyIncome,
        float requiredMetalIncome,float requiredEnergyIncome,
        int t2Constructors,int requiredT2Constructors,
        int advancedFusions,int requiredAdvancedFusions,
        int standingGantries,int unfinishedGantries) {
        return metalIncome>=requiredMetalIncome
            && energyIncome>=requiredEnergyIncome
            && t2Constructors>=requiredT2Constructors
            && advancedFusions>=requiredAdvancedFusions
            && standingGantries<=0 && unfinishedGantries<=0;
    }

    int AmphibiousWaveSize(float metalIncome,int minimum,int maximum,
        float metalIncomePerExtraUnit) {
        const int lower=minimum>0 ? minimum : 1;
        const int upper=maximum>=lower ? maximum : lower;
        const int extra=metalIncomePerExtraUnit>0.0f
            ? int(metalIncome/metalIncomePerExtraUnit) : 0;
        const int size=lower+extra;
        return size>upper ? upper : size;
    }

    bool T3HoverBatchTurn(int batchIndex,int signatureEvery) {
        if(signatureEvery<=1) return false;
        return batchIndex%signatureEvery!=signatureEvery-1;
    }

    int T3BatchSize(int batchIndex,int signatureEvery,int hoverGroupSize) {
        if(T3HoverBatchTurn(batchIndex,signatureEvery))
            return hoverGroupSize>0 ? hoverGroupSize : 1;
        return 1;
    }
}
