namespace TacticalMath {
    const int ProductDefault = 0;
    const int ProductConstructor = 1;
    const int ProductFastAssault = 2;

    bool BoatPathRoll(int draw,float chance) {
        const float bounded=chance<0.0f ? 0.0f : chance>1.0f ? 1.0f : chance;
        return draw>=0 && draw<1000 && draw<int(bounded*1000.0f);
    }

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

    bool StartLandGantry(bool economicGate,int standingGantries,int unfinishedGantries) {
        return economicGate && standingGantries<=0 && unfinishedGantries<=0;
    }

    bool RetireBoatT2Lab(bool boatPath,int completedConstructors,int target,
        bool alreadyRetired) {
        return boatPath && !alreadyRetired && target>0
            && completedConstructors>=target;
    }

    bool T3SignatureDue(int hovers,int signatures,int hoversPerSignature) {
        const int ratio=hoversPerSignature>0 ? hoversPerSignature : 1;
        const int committedSignatures=signatures>0 ? signatures : 0;
        const int inBlock=hovers-committedSignatures*ratio;
        return inBlock>=ratio;
    }

    int T3HoverBatchSize(int hovers,int signatures,int hoversPerSignature,
        int minimum,int maximum,int randomValue) {
        const int ratio=hoversPerSignature>0 ? hoversPerSignature : 1;
        const int committedSignatures=signatures>0 ? signatures : 0;
        const int inBlock=hovers-committedSignatures*ratio;
        const int remaining=inBlock<0 ? ratio : ratio-inBlock;
        const int lower=minimum>0 ? minimum : 1;
        const int upper=maximum>=lower ? maximum : lower;
        const int selected=randomValue<lower ? lower
            : randomValue>upper ? upper : randomValue;
        if(remaining<=0) return 0;
        return selected<remaining ? selected : remaining;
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
