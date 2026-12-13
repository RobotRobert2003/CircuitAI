// Pure economy decisions shared by TECH policy and its actual-VM tests.
namespace TechEconomyMath {
    bool AirLabFunded(float income, float bank, float cost, float threshold, bool committed) {
        return committed || (cost > 0.f && (income >= threshold || bank >= cost));
    }

    // Completed local geothermal substitutes for bootstrap generators in both
    // chain progress and final project admission. Partial equivalents round down.
    int EnergyEquivalentCount(int completed,float geothermal,float output) {
        return completed + (output>0.f && geothermal>0.f ? int(geothermal/output) : 0);
    }
    // Owner 2026-12-04 (Bismuth Valley, TECH team 8 Legion): an Advanced Fusion Reactor costs more
    // metal (10,500) than TECH's whole metal storage (6,500 at 20 min), so "reserve + cost in the bank"
    // was never true and a floating energy bank sent the AFUS seat to converters with metal at 95%
    // for 2.5 min. A metal bank at 90% of storage can grow no further: it funds the next reactor.
    bool MetalBankFull(float metalBank,float metalStorage) {
        return metalStorage>0.f && metalBank>=metalStorage*.9f;
    }
    // Owner 2026-12-12 (Scylla, TECH team 8 nuke rush): "funded" = half the reactor's metal in the
    // bank and the lowest metal income of the last few seconds enough to gather the other half within
    // fundSeconds (9,700 AFUS: bank 4,850 and at least 41 metal/s for 2 min). The old test (reserve +
    // the whole cost in the bank) needed more metal than TECH could store, so a floating energy bank
    // kept the AFUS seat on converters. Energy terms unchanged.
    bool FundedGrowthReactor(float metalBank,float metalCost,float metalIncomeMin,float fundShare,float fundSeconds,
            float energyBank,float energyStorage,float energyIncome,float energyCost,
            float seconds,bool stalled) {
        if(stalled || metalCost<=0.f || fundSeconds<=0.f) return false;
        const float need=metalCost*fundShare;
        const float rest=metalBank>=metalCost ? 0.f : metalCost-metalBank;
        return metalBank>=need && metalIncomeMin*fundSeconds>=rest
            && energyStorage>0.f && energyBank>=energyStorage*.5f
            && energyIncome>0.f && seconds>0.f && energyBank+energyIncome*seconds>=energyCost;
    }
    float GrowthPowerTarget(float income, float bank, float reserve, float seconds, float powerPerMetal) {
        const float excess=bank>reserve ? bank-reserve : 0.f;
        return (income + excess/(seconds>1.f ? seconds : 1.f))*powerPerMetal;
    }
    bool OffshoreConversionAllowed(bool full, bool stalled, bool metalFull, float income, float pull, float reserve) {
        return full && !stalled && !metalFull && income - pull >= reserve;
    }
    bool WindReclaimAllowed(bool completedAfus) { return completedAfus; }
    bool FlakAssistAllowed(bool mobile, int tier, bool flak, bool dedicatedWorker) {
        return !mobile || tier != 2 || !flak || dedicatedWorker;
    }
    // Finishing a reactor is urgent during a stall. With a healthy energy bank,
    // idle builders must first reach conversion and bounded capacity admission.
    bool ReactorAssistFirst(bool energyBankFloats, bool energyStalling) {
        return energyStalling || !energyBankFloats;
    }
    // D-429: demand is separate from the layout's parallel-project budget.
    // Constant work, no cache. Bank pressure never removes the income ceiling.
    float CapacityTarget(float income, float basePerMetal, float maximumPerMetal,
        float energyIncome, float energyBank, float bankSeconds,
        float projectWork, float projectEnergy) {
        if (income <= 0 || basePerMetal <= 0 || maximumPerMetal <= 0) return 0;
        float target = income * basePerMetal;
        if (projectWork > 0 && projectEnergy > 0 && bankSeconds > 0) {
            const float supply = energyIncome + energyBank / bankSeconds;
            const float supported = supply * projectWork / projectEnergy;
            if (supported > target) target = supported;
        }
        const float ceiling = income * maximumPerMetal;
        return target < ceiling ? target : ceiling;
    }
    bool CapacityNeeded(float target, float standing, float arriving, bool draining) {
        return !draining && target > 0 && standing + arriving < target;
    }
    // D-527: require a complete observation window; startup samples cannot prove surplus.
    bool SustainedMetalSurplus(bool full, uint samples, uint requiredSamples,
        float first, float current, float minimumRise) {
        return full || (requiredSamples >= 2 && samples >= requiredSamples
            && minimumRise > 0.f && current - first >= minimumRise);
    }
    bool MexesBlockReactor(bool pending, bool dedicatedRush, bool energyShort, bool metalSurplus,
        float metalIncome, float minimumMetal, float energyIncome, float minimumEnergy) {
        return pending && (dedicatedRush || !energyShort || !metalSurplus
            || metalIncome < minimumMetal || energyIncome < minimumEnergy);
    }
    bool FusionSuperseded(bool afusComplete, bool dedicatedRush, int fusionPending) {
        return afusComplete && !dedicatedRush && fusionPending == 0;
    }
    bool KeepConstruction(bool live, bool construction, bool hasTarget, float progress) {
        return live && construction && (!hasTarget || progress < 1.0f);
    }

    bool SingleProjectAvailable(int queued, int unfinished) {
        return queued == 0 && unfinished == 0;
    }
    bool StructureAssistAllowed(bool mobile) { return !mobile; }
    int ConstructorOpeningTarget(int opening, int retained, int requests) {
        return requests > 0 && retained > opening ? retained : opening;
    }
    // Physical units include nanoframes; pending contains only unstarted tasks.
    bool WorkforceNeeded(int physical, int pending, int target) {
        return target > 0 && physical + pending < target;
    }
    // Do not let the retained-pool cap block requested deliveries. Only one
    // additional physical frame is admitted at a time; requests bound orders.
    int ConstructorUnitLimit(int retained, int physical, int requests) {
        const int base = physical > retained ? physical : retained;
        return base + (requests > 0 ? 1 : 0);
    }

    int FastAssistTarget(float metalIncome, float incomeScale, bool rushActive, int maximum) {
        const float income = metalIncome * incomeScale;
        int wanted = income < 100.0f ? 5 * int(income / 45.0f) : 5 * int(income / 20.0f);
        // D-070's opening budget precedes D-119's absolute workforce ceiling.
        if (rushActive && wanted > 2) wanted = 2;
        if (wanted > maximum) wanted = maximum;
        return wanted;
    }
}

namespace EcoPlanner {
    // A low-income exception can restore funded lost capacity, never expand it.
    bool ReplacementFunded(int losses, int pending, float bank, float cost) {
        return losses > pending && cost > 0.0f && bank >= cost * float(pending + 1);
    }
    enum ConversionReason { READY, PENDING, CAPACITY, METAL_FULL, UNAVAILABLE, UNBUILDABLE, INCOME, PLACEMENT, NO_OPTION }
    ConversionReason DecideConversion(bool metalFull, bool defined, int pending, int parallel,
        bool supplied, bool available, bool buildable, bool income, bool placementRejected) {
        if (metalFull) return METAL_FULL;
        if (!defined) return UNAVAILABLE;
        if (pending > 0 && pending >= parallel) return PENDING;
        if (parallel <= 0) return UNAVAILABLE;
        if (!supplied) return pending > 0 ? PENDING : CAPACITY;
        if (!available) return pending > 0 ? PENDING : UNAVAILABLE;
        if (!buildable) return pending > 0 ? PENDING : UNBUILDABLE;
        if (!income) return pending > 0 ? PENDING : INCOME;
        if (placementRejected) return pending > 0 ? PENDING : PLACEMENT;
        return READY;
    }
}
