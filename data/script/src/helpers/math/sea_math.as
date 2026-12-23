// Deterministic SEA admission and handover decisions, independent of engine state.
namespace SeaMath {
    bool CheckpointSpaced(float progress,float previous,float minimum,float spacing) {
        if (progress<minimum || progress<ZeroValue || progress>One || spacing<=ZeroValue) return false;
        return previous<minimum || progress-previous+1.0e-6f>=spacing;
    }
    int CheckpointBehind(const array<float>& in checkpoints,float fleetProgress) {
        if (fleetProgress<ZeroValue || fleetProgress>One) return -1;
        int selected=-1;
        float best=-1.0f;
        for (uint i=0;i<checkpoints.length();++i) {
            const float progress=checkpoints[i];
            if (progress<ZeroValue || progress>fleetProgress || progress<=best) continue;
            best=progress; selected=int(i);
        }
        return selected;
    }
    bool NavalEndpointValid(float x,float z,float width,float height,float waterDepth,
        int body,int expectedBody,float margin) {
        return body>=0 && body==expectedBody && width>margin*2.0f && height>margin*2.0f
            && x>margin && z>margin && x<width-margin && z<height-margin
            && waterDepth<-8.0f;
    }
    bool T1SubmarineStreamReady(bool enabled, bool t2Finished, int completedFusions, int requiredFusions) {
        return enabled && t2Finished && completedFusions>=requiredFusions;
    }
    bool T1SubmarineHomeDefenseNeed(bool urgentThreat,int own,int pending,int maximum) {
        return maximum>0 && urgentThreat && AiMax(0,own)+AiMax(0,pending)<maximum;
    }
    bool ExpansionEscortCandidate(bool hull,bool finished,bool waveMember,bool waveActive) {
        return hull && finished && !waveMember && !waveActive;
    }
    int ExpansionEscortShortfall(bool productionOpen,int demanded,int available,int pending) {
        return productionOpen ? AiMax(0,demanded-AiMax(0,available)-AiMax(0,pending)) : 0;
    }
    bool HoldCommittedSubmarineTarget(int elapsedFrames,int seconds,int previous,int selected,
        bool previousUrgent,bool selectedUrgent) {
        return seconds>0 && previous>=0 && selected!=previous && elapsedFrames>=0
            && elapsedFrames<seconds*SECOND
            && (!selectedUrgent || previousUrgent);
    }
    bool TidalReclaimFits(float energyIncome,float energyPull,float tidalOutput,
        float pendingOutput,float margin,float metal,float storage,float refund,float pendingRefund) {
        return energyIncome>=0 && energyPull>=0 && tidalOutput>0 && margin>=1
            && pendingOutput>=0 && metal>=0 && storage>0 && refund>0 && pendingRefund>=0
            && energyIncome-tidalOutput-pendingOutput>=energyPull*margin
            && metal+refund+pendingRefund<=storage;
    }
    bool EconomyFootprintsOverlap(float across,float along,float halfAcross,float halfAlong,
        float otherAcross,float otherAlong) {
        return across>=0 && along>=0 && halfAcross>0 && halfAlong>0 && otherAcross>0 && otherAlong>0
            && across<halfAcross+otherAcross && along<halfAlong+otherAlong;
    }
    bool EconomyPadFallbackReady(int mainFailed,int mainRequired,int compactFailed,
        int compactRequired,bool geometryReserved) {
        return !geometryReserved && mainRequired>0 && compactRequired>0
            && mainFailed>=mainRequired && compactFailed>=compactRequired;
    }
    bool GantryHoverTurn(int signatureCount,int hoverCount,int hoverPerSignature) {
        return hoverPerSignature>0 && signatureCount>=0 && hoverCount>=0
            && hoverCount<(signatureCount+1)*hoverPerSignature;
    }
    int AssaultSubResponseTarget(bool enabled,int enemySubmarines,int minimum,float ratio) {
        if (!enabled || minimum<=0 || ratio<=0 || enemySubmarines<=0) return 0;
        const float target=float(enemySubmarines)*ratio;
        const int whole=int(target);
        return AiMax(minimum,float(whole)<target ? whole+1 : whole);
    }
    int RecoveryLaneSide(float fleetDistance,float targetDistance,float passedMargin) {
        if (fleetDistance<0 || targetDistance<0 || passedMargin<0) return 2;
        if (targetDistance-fleetDistance>passedMargin) return 1;
        if (fleetDistance-targetDistance>passedMargin) return -1;
        return 0;
    }
    int AssaultSubResponseAllowed(int target,int initial,int completedFrontline,int surfacePerSub) {
        if (target<=0) return 0;
        const int baseline=AiMax(0,initial);
        if (surfacePerSub<=0) return target;
        const int earned=AiMax(0,completedFrontline)/surfacePerSub;
        return AiMin(target,baseline+earned);
    }
    int SubmarineBattleRearTarget(int fastSubs,int fastPerGroup) {
        return fastPerGroup>0 ? AiMax(0,fastSubs)/fastPerGroup : 0;
    }
    int ConnectedCohesionCount(const array<AIFloat3>& in positions,float radius) {
        const uint count=positions.length();
        if (count==0 || radius<=0) return 0;
        array<bool> included(count,false);
        array<uint> queue;
        queue.reserve(count);
        int largest=0;
        const float radiusSquared=radius*radius;
        for (uint start=0;start<count;++start) {
            if (included[start]) continue;
            included[start]=true; queue.resize(0); queue.insertLast(start);
            int component=0;
            for (uint cursor=0;cursor<queue.length();++cursor) {
                const uint current=queue[cursor]; ++component;
                for (uint other=0;other<count;++other) {
                    if (included[other]
                        || MapHelpers::SqDist(positions[current],positions[other])>radiusSquared) continue;
                    included[other]=true; queue.insertLast(other);
                }
            }
            largest=AiMax(largest,component);
        }
        return largest;
    }
    int SquadWaveMinimum(bool attacking, int minimum, int nextWave) {
        return attacking || nextWave<minimum ? minimum : nextWave;
    }
    int SquadNextWaveShips(int gathered, int growth) {
        return gathered>0 && growth>0 ? gathered+growth : 0;
    }
    // Owner 2026-12-14: growth 0 means a fixed minimum, not "the last wave's size again"
    // (PR #93 ratchet held 30-90 ships at the rally for waves of 97-162).
    int FleetWaveMinimum(int previousWave,int initial,int growth) {
        return previousWave>0 && growth>0 ? previousWave+growth : AiMax(1,initial);
    }
    int FleetWaveRequirement(int previousWave,int initial,int growth,int available) {
        const int required=FleetWaveMinimum(previousWave,initial,growth);
        const int ready=AiMax(AiMax(1,initial),AiMax(0,available));
        return required<ready ? required : ready;
    }
    int TierTwoWaveMinimum(bool tierTwoActive,int previousWave,int initial,int growth) {
        if (!tierTwoActive || initial<=0) return 0;
        return previousWave>0 && growth>0 ? previousWave+growth : initial;
    }
    // Owner 2026-12-14: a wave launches only while the last enemy fleet that engaged ours on
    // this water body is at most `share` (0.9) of our living ships' and subs' metal there.
    // share<=0 turns the rule off.
    bool FleetStrengthAllowsAttack(float lastEnemyFleet,float ownFleet,float share) {
        // NaN-safe: anything that is not a real positive enemy metal never holds a wave.
        if (share<=0.0f || !(lastEnemyFleet>0.0f) || !(lastEnemyFleet<1.0e9f)) return true;
        return ownFleet>0.0f && lastEnemyFleet<=ownFleet*share;
    }
    int TierTwoWaveRequirement(bool tierTwoActive,int previousWave,int initial,int growth,int available) {
        const int required=TierTwoWaveMinimum(tierTwoActive,previousWave,initial,growth);
        const int ready=AiMax(0,available);
        if (required<=0 || ready<=0) return 0;
        return required<ready ? required : ready;
    }
    bool MissileShipProductionReady(int completedFrontlineT2,int minimum) {
        return minimum<=0 || completedFrontlineT2>=minimum;
    }
    bool FleetHealthFallback(bool active,float average,float enter,float resume) {
        if (enter<=0.0f || resume<enter) return false;
        return active ? average<resume : average<enter;
    }
    bool FleetHealthLocalMember(float distanceSquared,float radius) {
        return radius>0.0f && distanceSquared<=radius*radius;
    }
    bool LegionFrigateHoverCovered(int frigates,int scouts,int destroyers,int scoutsPerFrigate) {
        return frigates<=0 || destroyers>0
            || scoutsPerFrigate>0 && scouts>=frigates*scoutsPerFrigate;
    }
    float NavalAirResponseCost(float threat,float ignoredDroneCost) {
        return AiMax(0.0f,threat-AiMax(0.0f,ignoredDroneCost));
    }
    bool SquadMusterReady(int ownShips,int allyShips,int minimum) {
        return minimum>0 && ownShips>0 && ownShips+allyShips>=minimum;
    }
    bool SquadShipReady(bool retreating,float health,float repairThreshold) {
        return !retreating && health>=repairThreshold;
    }
    bool SquadWaveReady(bool attacking,int ownShips,int allyShips,int minimum) {
        // A running fleet has one member set: any ready arrivals join that
        // fleet on the next census instead of creating another five-ship wave.
        return attacking
            ? minimum>0 && ownShips>0
            : SquadMusterReady(ownShips,allyShips,minimum);
    }
    int SquadAssistShips(int readyShips,float share) {
        if (readyShips<=0 || share<=0) return 0;
        const float bounded=share>1 ? 1.0f : share;
        const float wanted=float(readyShips)*bounded;
        int rounded=int(wanted);
        if (float(rounded)<wanted) ++rounded;
        return rounded<readyShips ? rounded : readyShips;
    }
    bool SquadLegReady(int arrivedShips,int fleetShips,float share) {
        return fleetShips>0 && arrivedShips>0 && share>0
            && float(arrivedShips)>=float(fleetShips)*share;
    }
    bool AlliedFight(int ownBody, int allyBody, float ownX, float ownZ,
        float allyX, float allyZ, float radius) {
        if (ownBody<0 || ownBody!=allyBody || radius<=0
            || ownX<0 || ownZ<0 || allyX<0 || allyZ<0) return false;
        const float dx=ownX-allyX, dz=ownZ-allyZ;
        return dx*dx+dz*dz<=radius*radius;
    }
    bool SquadRebuild(int ships, int committed, int minimum, float lossShare) {
        return ships<minimum || (lossShare>0 && committed>0
            && float(ships)<=float(committed)*(1.0f-lossShare));
    }
    bool NativeSurfaceBattleRebuild(int ships,int committed,float lossShare) {
        // A launch minimum is not a permanent full-health fleet requirement.
        return SquadRebuild(ships,committed,1,lossShare);
    }
    bool NativeSurfaceCasualtyRecall(int destroyed,int committed,float lossShare) {
        return destroyed>0 && committed>0 && lossShare>0
            && float(destroyed)>=float(committed)*lossShare;
    }
    bool ActiveFleetRegroup(float ownMetal,float enemyMetal,float disadvantageRatio) {
        return ownMetal>0 && disadvantageRatio>=1.0f
            && enemyMetal>ownMetal*disadvantageRatio;
    }
    bool ActiveFleetAttackPermission(float ownMetal,float enemyMetal,bool enemyInRange) {
        return ownMetal>0 && (enemyInRange || enemyMetal<=ownMetal);
    }
    bool DefendAttackReady(float ownMetal,float enemyMetal,float advantageRatio) {
        return ownMetal>0 && enemyMetal>0 && advantageRatio>0
            && ownMetal>=enemyMetal*advantageRatio;
    }
    float RememberedEnemyMetal(float local,float remembered) {
        return AiMax(0.0f,AiMax(local,remembered));
    }
    bool TechSaveHold(bool saving, bool contested, float screenMetal,
        float requiredScreenMetal, int ask, int trickle) {
        if (!saving || (contested && screenMetal<requiredScreenMetal)) return false;
        if (trickle<=0) return true;
        return ask%trickle!=0;
    }
    bool NativeSurfaceRetryActive(int frame,int expires) {
        return expires>frame;
    }
    float NativeSurfaceRetryRequirement(float normal,float failed,float ratio,bool active,bool urgent) {
        if (!active || urgent || ratio<1.0f) return normal;
        const float raised=failed*ratio;
        return raised>normal ? raised : normal;
    }
    // 0: no project, 1: energy, 2: conversion. Energy recovery wins ties.
    int EconomyProject(bool advanced, bool energyDeficit, bool metalDeficit,
        bool energyReady, int fusions, int converters, bool recoveryOnly) {
        if (energyDeficit) return 1;
        if (metalDeficit) return energyReady ? 2 : (advanced && !recoveryOnly ? 1 : 0);
        if (!advanced || recoveryOnly) return 0;
        return !energyReady || converters>=fusions ? 1 : 2;
    }
    // 0 unknown, 1 contested, 2 favorable, 3 provisionally controlled.
    int ControlState(float enemy,float friendly,int quiet,int requiredQuiet,
        int surveyed,int shores,float fraction,float minimumFleet) {
        if (enemy>0) return friendly>=enemy*1.5f ? 2 : 1;
        if (friendly<minimumFleet || quiet<requiredQuiet || shores<=0
            || float(surveyed)<float(shores)*fraction) return 0;
        return 3;
    }
    float TechConversionRedirect(float bank,float reserve,float queued,float income,float usage,float cost,float horizon,float capacity) {
        if (horizon<=0 || capacity<=0) return 0;
        const float need=usage-income+(cost+reserve+queued-bank)/horizon;
        return need<=0 ? 0 : need<capacity ? need : capacity;
    }
    int WorkerGroup(int expansion,int energy,int conversion) {
        if (expansion<=energy && expansion<=conversion) return 0;
        return energy<=conversion ? 1 : 2;
    }
    // Owner 2026-12-16: the first `first` T1 construction ships expand, then one energy and one
    // conversion ship, then expansion up to `wanted`, then the even split again. first=wanted=1
    // is exactly WorkerGroup (tests/sea_math_tests.as).
    int ExpansionWorkerGroup(int expansion,int energy,int conversion,int first,int wanted) {
        if (first<1) first=1;
        if (wanted<first) wanted=first;
        if (expansion<first) return 0;
        if (energy==0) return 1;
        if (conversion==0) return 2;
        if (expansion<wanted) return 0;
        return WorkerGroup(expansion-wanted+1,energy,conversion);
    }
    // Owner 2026-12-16: a point is on our half of the water while its distance to the nearest
    // allied start is at most `share` of (that distance + distance to the nearest enemy start).
    bool OnOurHalf(float allyDistanceSquared,float enemyDistanceSquared,float share) {
        if (!(allyDistanceSquared>=0.0f) || !(enemyDistanceSquared>=0.0f) || !(share>0.0f)) return false;
        const float ally=sqrt(allyDistanceSquared), enemy=sqrt(enemyDistanceSquared);
        return ally+enemy>0.0f && ally<=(ally+enemy)*share;
    }
    int TechSupportCount(float buildTime,float seconds,float workerPower,float turretPower,int minimum) {
        if (seconds<=0 || turretPower<=0) return minimum;
        const float missing=buildTime/seconds-workerPower;
        int needed=missing>0 ? int(missing/turretPower) : 0;
        if (missing>float(needed)*turretPower) ++needed;
        return needed>minimum ? needed : minimum;
    }
    bool TechSupportFirst(int complete,int pending,int wanted,bool slotAvailable,bool canBuild) {
        return canBuild && slotAvailable && complete>=0 && pending>=0 && wanted>complete
            && complete+pending<wanted;
    }

    bool ReplacementReady(int count,float readyMetal,float enemyMetal,int minimum,float ratio) {
        return count>=minimum && readyMetal>=enemyMetal*ratio;
    }
    bool MatchesFactoryReservation(int taskReservation, int factoryReservation, int gantryReservation) {
        // An absent ID (-1) is never ownership, even if both owners are absent.
        return taskReservation>=0 && (taskReservation==factoryReservation || taskReservation==gantryReservation);
    }
    // Pure admission helpers; live projects include travelling workers and frames.
    bool SupportProjectAvailable(int projects, int maximumProjects, bool yardHasProject) {
        return maximumProjects>0 && projects<maximumProjects && !yardHasProject;
    }
    bool AmphibiousIntercept(int flags, float metalCost, float distanceSquared,
        float minimumMetalCost, float radius) {
        const int amphibiousContact=256;
        const int disallowedContact=1|128; // allied or stale: never emergency authority
        return (flags&amphibiousContact)!=0 && (flags&disallowedContact)==0
            && metalCost>=minimumMetalCost && radius>0 && distanceSquared<=radius*radius;
    }
    bool GuardableLand(int cells, int interiorCells, int minimumCells, int minimumInteriorCells) {
        return cells>=minimumCells && interiorCells>=minimumInteriorCells;
    }
    bool RetainScoutTravel(bool ownsLiveRoute, bool withinDeadline, bool safeOrigin,
        bool safeDestination, bool movementComplete) {
        return ownsLiveRoute && withinDeadline && safeOrigin && safeDestination && !movementComplete;
    }
    int NavalRangeSlot(bool targetSubmarine,bool ownSubmarine,bool subWeapon,bool surfaceGun) {
        return targetSubmarine || ownSubmarine || (subWeapon && !surfaceGun) ? 2 : 1;
    }
    const int ScoutExcludedContactFlags = 1|2|16|128; // allied, submerged, unknown, stale
    bool ScoutRaidTarget(int contactFlags, bool identified, bool armed,
        float scoutRange, float enemyRange, float rangeMargin) {
        return identified && (contactFlags&ScoutExcludedContactFlags)==0
            && (!armed || scoutRange>enemyRange+rangeMargin);
    }
    bool ScoutRaidExpired(int elapsedFrames, int assemblyFrames, int maximumFrames,
        int members, int ready, int minimum, bool attacking) {
        return members<minimum || elapsedFrames>maximumFrames
            || (!attacking && ready<minimum && elapsedFrames>assemblyFrames);
    }
    const int SubmarineNoTarget = 0;
    const int SubmarineStructureTarget = 1;
    const int SubmarineFactoryTarget = 2;
    const int SubmarineShipTarget = 3;
    const int SubmarineAntiSubmarineTarget = 4;
    const int SubmarineFlagshipTarget = 5;
    int SubmarineTargetRank(bool flagship, bool stationary, bool unknownContact, bool factory, bool antiSubmarine=false) {
        if (flagship) return SubmarineFlagshipTarget;
        if (!stationary && antiSubmarine) return SubmarineAntiSubmarineTarget;
        if (!stationary || unknownContact) return SubmarineShipTarget;
        return factory ? SubmarineFactoryTarget : SubmarineStructureTarget;
    }
    // Deadline aging prevents perpetual beach revisits from starving the sea
    // interior. Callers pass frames for both age and interval. Pure O(1).
    const float UnseenSurveyBonus = 4.0f;
    float SurveyPriority(int priority, bool unseen, int age, int interval, float distance, float travelScale) {
        const float overdue=float(age)/float(interval>0 ? interval : 1);
        return float(priority)+(unseen ? UnseenSurveyBonus : overdue)-distance/(travelScale>0 ? travelScale : 1.0f);
    }
    float CompositionDeficit(int completedAndPending, float ratio) {
        return ratio>0 ? -float(completedAndPending)/ratio : -1e30f;
    }
    int AAProductionTarget(int opening, int frigates, int destroyers, int perShip, int maximum) {
        if (maximum<=0) return 0;
        const int base=AiMax(0,AiMin(opening,maximum));
        if (base==maximum || perShip<=0 || frigates<perShip || destroyers<=0) return base;
        return AiMin(maximum,base+AiMin(frigates/perShip,destroyers));
    }
    bool FrigateBeforeDestroyer(int frigates,int destroyers,int perDestroyer) {
        if (frigates<0 || destroyers<0 || perDestroyer<=0) return false;
        return frigates<perDestroyer*(destroyers+1);
    }
    bool SeaplaneBranch(int roll, float chance) {
        if (roll<0 || roll>=1000 || chance<=0.0f) return false;
        return roll<int(AiMin(1.0f,chance)*1000.0f);
    }
    bool PreT2SubmarineBaseline(bool advanced, bool t2Finished, int surfaceShips, int minimum) {
        return advanced || t2Finished || minimum<=0 || surfaceShips>=minimum;
    }
    // Named policy/geometry constants preserve the original arithmetic and types.
    // Zero/One are integer identities; ZeroValue/UnitValue are float identities.
    const int FirstAdvancedShipyardMinimumBank = 100;
    const float UnseenShoreScore = 200000.0f;
    const float ZeroValue = 0.0f;
    const float UnseenWaterScore = 100000.0f;
    const float ScoutTravelPenalty = 2.0f;
    const int One = 1;
    const float HalfArc = .5f;
    const int MinimumClosingSpeed = 1;
    const int AvailableReservationState = 0;
    const int Zero = 0;
    const float ConversionStorageTolerance = .025f;
    const float MinimumConversionStorageFraction = .60f;
    const float MinimumConversionCapacityFraction = 1.0f;
    const int CapitalEnergyMinimumMetalBank = 100;
    const int CapitalEnergyMinimumEnergyBank = 500;
    const int StaticProducerContactMask = 32;
    const float StaticProducerObjectiveScore = 6000.0f;
    const int MetalExtractorContactMask = 64;
    const float MetalExtractorObjectiveScore = 3500.0f;
    const float BuilderObjectiveScore = 3000.0f;
    const int StaticContactMask = 8;
    const float StaticObjectiveScore = 1800.0f;
    const float OtherObjectiveScore = 1200.0f;
    const float UrgentObjectiveBonus = 12000.0f;
    const float RetainedObjectiveMultiplier = 1.35f;
    const float ObjectiveMetalWeight = .25f;
    const float UnitValue = 1.0f;
    const float ObjectiveDistanceScale = 1600.0f;
    const int EngagementRangeMargin = 128;
    const float SignificantHealthLossFraction = .015f;
    const float DamagedHullHealthFraction = .8f;
    const float DisadvantageThreshold = .85f;
    const int StalledPursuitSeconds = 6;
    const int MinimumPursuitProgress = 16;
    const float RetreatHealthFraction = .55f;
    const float OverwhelmingAdvantageThreshold = 1.8f;
    const float CapacityBankFraction = .2f;
    const float SafeExpansionDistanceSquaredRatio = .36f;
    const int FortificationFundingSeconds = 10;
    const int FortificationMetalReserve = 50;
    const int ExhaustedReservationState = 4;
    const int MinimumRecoveryFleetMetal = 1500;
    const int FormationSideCount = 2;
    const float AntiAirRangeSpacingFraction = .55f;
    const float ObjectiveMovementThreshold = 192.0f;
    const float WeaponApproachFraction = .88f;
    const float SightApproachFraction = .8f;
    const float AdditionalTurretDemandFraction = .5f;

    float TechStartupBank(float income, float seconds, float legacyReserve, bool first) {
        if (!first) return legacyReserve;
        const float buffer=income*seconds>FirstAdvancedShipyardMinimumBank ? income*seconds : FirstAdvancedShipyardMinimumBank;
        return legacyReserve<buffer ? legacyReserve : buffer;
    }
    float ScoutScore(bool shore, bool unseen, int age, float distance) {
        // Unseen shores before open-water sweeping; travel breaks equal-age ties.
        return (shore && unseen ? UnseenShoreScore : ZeroValue)+(unseen ? UnseenWaterScore : float(age))-distance*ScoutTravelPenalty;
    }
    float AntiSubAngle(int slot,int count,float arc) {
        return count<=One ? ZeroValue : -arc*HalfArc+arc*float(slot)/float(count-One);
    }
    // Engine usage includes metal-maker consumption. Subtract that measured
    // consumption once, then subtract COMPLETE + COMMITTED capacity once.
    // Potential builder pull is not expenditure and must not suppress growth.
    float ConversionGap(float income, float usage, float converted, float capacity, float reserve) {
        const float spending=usage>converted ? usage-converted : Zero;
        const float gap=income-spending-capacity-reserve;
        return gap>Zero ? gap : Zero;
    }
    bool ConversionReady(bool metalMap, float bank, float storage, float level,
        float income, float minimum, float gap, float draw, int pending, int maximum) {
        const float threshold=level-ConversionStorageTolerance>MinimumConversionStorageFraction ? level-ConversionStorageTolerance : MinimumConversionStorageFraction;
        return !metalMap && storage>Zero && bank>=storage*threshold && income>=minimum
            && draw>Zero && gap>=draw*MinimumConversionCapacityFraction && pending<maximum;
    }
    int EconomyPatchColumns(int count,bool tidal,bool narrow) {
        if (count<=1) return 1;
        if (tidal && !narrow) return 6;
        int columns=1;
        while (columns*columns<count) ++columns;
        return columns;
    }
    bool CapitalEnergyReady(float metalIncome, float energyIncome, float metalBank, float energyBank,
        float metalCost, float energyCost, float horizon, float share, float minimumMetalIncome, float minimumEnergyIncome) {
        return metalCost>Zero && energyCost>Zero && horizon>Zero && share>Zero && share<=One
            && metalIncome>=minimumMetalIncome && energyIncome>=minimumEnergyIncome && metalBank>=CapitalEnergyMinimumMetalBank && energyBank>=CapitalEnergyMinimumEnergyBank
            && metalBank+metalIncome*horizon*share>=metalCost && energyBank+energyIncome*horizon*share>=energyCost;
    }
    // D-231: decisions consume observations, never issue orders. Unit tests
    // cover bait, range closure, stalled growth and local reinforcement bounds.
    float ObjectiveScore(int flags, bool builder, float cost, float distance, bool urgent, bool retained) {
        float value=(flags&StaticProducerContactMask)!=Zero ? StaticProducerObjectiveScore : (flags&MetalExtractorContactMask)!=Zero ? MetalExtractorObjectiveScore : builder ? BuilderObjectiveScore : (flags&StaticContactMask)!=Zero ? StaticObjectiveScore : OtherObjectiveScore;
        if (urgent) value+=UrgentObjectiveBonus;
        if (retained) value*=RetainedObjectiveMultiplier;
        return (value+cost*ObjectiveMetalWeight)/(UnitValue+distance/ObjectiveDistanceScale);
    }
    // D-301: the fleet fights the armed fleet in front of it before it dives
    // a distant yard (6000 vs 1200 base value otherwise sent it past the
    // enemy navy). Pure O(1); multiplier <= 1 disables.
    float EngagedObjectiveScore(float score, bool engaged, float multiplier) {
        return engaged && multiplier>One ? score*multiplier : score;
    }
    // D-301: battleships follow the cruiser core; at most one per `per`
    // cruisers after `after`, capped. Pure O(1).
    int CapitalTarget(int cruisers, int after, int per, int maximum) {
        if (cruisers<after || per<=Zero || maximum<=Zero) return Zero;
        const int wanted=One+(cruisers-after)/per;
        return wanted<maximum ? wanted : maximum;
    }
    bool AdjacentSeaLane(int own,int candidate,int count,int adjacent=1) {
        if (own<Zero || candidate<Zero || own>=count || candidate>=count
            || adjacent<Zero) return false;
        const int distance=own>=candidate ? own-candidate : candidate-own;
        return distance<=adjacent;
    }
    float LaneObjectiveScore(float score,int laneDistance,float ownLaneMultiplier) {
        return laneDistance==0 && ownLaneMultiplier>One ? score*ownLaneMultiplier : score;
    }
    float OpponentObjectiveScore(float score,int targetTeam,int opponentTeam,float multiplier) {
        if (targetTeam<0 || opponentTeam<0 || targetTeam==opponentTeam || multiplier<=0.0f) return score;
        return score*multiplier;
    }
    bool JointLaneAttack(float donorPower,float donorEnemy,float recipientPower,float recipientEnemy,
        float donorShare,float reserveRatio,float attackRatio) {
        if (donorPower<=0.0f || donorShare<=0.0f || donorShare>1.0f
            || recipientEnemy<=0.0f || reserveRatio<=0.0f || attackRatio<=0.0f) return false;
        const float donated=donorPower*donorShare;
        const bool reserve=(donorEnemy<=0.0f) || donorPower-donated>=donorEnemy*reserveRatio;
        return reserve && recipientPower+donated>=recipientEnemy*attackRatio;
    }
    float CompactPadHalfAcross(float nanoWidth,float fusionWidth,float clearance) {
        return AiMax(0.0f,AiMax(nanoWidth,fusionWidth)*0.5f+AiMax(0.0f,clearance));
    }
    float CompactPadHalfAlong(float nanoDepth,float fusionDepth,float gap,float clearance) {
        return AiMax(0.0f,nanoDepth*0.5f+AiMax(0.0f,fusionDepth+gap)*0.5f+AiMax(0.0f,clearance));
    }
    float CompactPadFusionOffset(float nanoDepth,float fusionDepth,float gap) {
        return AiMax(0.0f,nanoDepth*0.5f+fusionDepth*0.5f+AiMax(0.0f,gap));
    }
    float CompactPadCentreBack(float fusionDepth,float gap) {
        return AiMax(0.0f,fusionDepth+gap)*0.5f;
    }
    bool RetireT1Combat(int completedT2,int threshold) {
        return threshold>Zero && completedT2>=threshold;
    }
    bool HarborDefenseThreat(bool fleetNearHome,bool defenseAssigned,
        float targetDistanceSquared,float homeRadius) {
        return (fleetNearHome || defenseAssigned) && homeRadius>Zero
            && targetDistanceSquared<=homeRadius*homeRadius;
    }
    bool FlagshipCapitalReady(int cruisers,int battleships,int completedFusions,
        int cruisersRequired,int battleshipsRequired,int fusionsRequired) {
        return (cruisers>=cruisersRequired && battleships>=battleshipsRequired)
            || (completedFusions>=fusionsRequired && fusionsRequired>0);
    }
    bool FlagshipReady(float fleetMetal,int cruisers,int battleships,int completedFusions,int flagships,
        int maximum,int cruisersRequired,int battleshipsRequired,int fusionsRequired,float minimumFleet,
        bool holdingWater,bool subsSafe) {
        return maximum>0 && fleetMetal>=minimumFleet
            && FlagshipCapitalReady(cruisers,battleships,completedFusions,
                cruisersRequired,battleshipsRequired,fusionsRequired)
            && flagships<maximum
            && holdingWater && subsSafe;
    }
    bool FlagshipCycleReady(int existing,int phaseQueued,int phaseAtLastFlagship,
        int cycleUnits,int cycles) {
        if (existing<=Zero) return true;
        if (phaseAtLastFlagship<Zero || cycleUnits<=Zero || cycles<=Zero) return false;
        return phaseQueued-phaseAtLastFlagship>=cycleUnits*cycles;
    }
    bool CapitalSubSafe(float enemySubMetal,float antiSubMetal,
        float legacyMaximum,float coverRatio) {
        if (enemySubMetal<legacyMaximum) return true;
        return enemySubMetal>=0 && antiSubMetal>=0 && coverRatio>0
            && antiSubMetal>=enemySubMetal*coverRatio;
    }
    bool CapitalPacketReady(bool tierTwo,int cruisers,int battleships,
        int cruisersRequired,int battleshipsRequired) {
        return !tierTwo || cruisers>=cruisersRequired && battleships>=battleshipsRequired;
    }
    // Owner 2026-12-13: a T2 packet's core is its cruisers plus either a
    // battleship or, before the battleship phase, a missile ship.
    bool FleetPacketCoreReady(bool tierTwo,int cruisers,int battleships,int missiles,
        int cruisersRequired,int battleshipsRequired,int missilesRequired) {
        if (!tierTwo) return true;
        if (cruisers<cruisersRequired) return false;
        return battleships>=battleshipsRequired
            || missilesRequired>0 && missiles>=missilesRequired;
    }
    // Owner 2026-12-13 SEA fleet plan (doc/sea-production.md). Battleships
    // start once the cruiser count passed in (callers pass missiles 0),
    // built and queued, reaches phaseShips (3, owner 2026-12-14).
    bool FleetPhaseTwo(int cruisers,int missiles,int phaseShips) {
        return phaseShips>0 && cruisers+missiles>=phaseShips;
    }
    // The long-range submarine share the T2 balanced composition gave
    // (doc/sea-production.md): a long-range sub is due while
    // subs/subRatio <= cruisers/cruiserRatio, ties to the sub as before.
    bool LongRangeSubDue(int subs,int cruisers,float subRatio,float cruiserRatio) {
        return subRatio>0 && cruiserRatio>0
            && float(AiMax(0,subs))*cruiserRatio<=float(AiMax(0,cruisers))*subRatio;
    }
    const int FleetCruiser = 0, FleetMissile = 1, FleetBattleship = 2;
    // The next fleet hull: the one whose next unit leaves it least over its
    // weight ((count+1)/weight, lowest wins). Ties prefer cruiser, then
    // battleship, then missile ship, so a 3:1 capital cycle runs C C C B
    // before its next missile ship. A weight of 0 or a clear allowed bit (1 cruiser, 2 missile
    // ship, 4 battleship) drops the hull. -1 when no hull is left. O(1).
    int FleetPlanPick(int cruisers,int missiles,int battleships,
        int cruiserWeight,int missileWeight,int battleshipWeight,int allowed) {
        int best=-1; float score=0;
        for (int i=0;i<3;++i) {
            const int hull=i==0 ? FleetCruiser : i==1 ? FleetBattleship : FleetMissile;
            if ((allowed&(1<<hull))==0) continue;
            const int weight=hull==FleetCruiser ? cruiserWeight
                : hull==FleetMissile ? missileWeight : battleshipWeight;
            if (weight<=0) continue;
            const int count=hull==FleetCruiser ? cruisers
                : hull==FleetMissile ? missiles : battleships;
            const float next=float(AiMax(0,count)+1)/float(weight);
            if (best<0 || next<score) { best=hull; score=next; }
        }
        return best;
    }
    bool Engagement(float distance, float enemyRange, float healthLoss) {
        return distance<=enemyRange+EngagementRangeMargin || healthLoss>SignificantHealthLossFraction;
    }
    bool PursuitBad(float gap, float ownSpeed, float enemySpeed, float health,
        float advantage, float seconds, float progress, float healthLoss, float maximumClosingSeconds, float outOfLeash) {
        if (outOfLeash>Zero) return true;
        // Being in range is insufficient when the local exchange is already
        // losing. Preserve damaged, outnumbered hulls even if they can fire.
        if (health<DamagedHullHealthFraction && advantage<DisadvantageThreshold && healthLoss>SignificantHealthLossFraction) return true;
        if (gap<=Zero) return false; // already able to deal damage
        if (seconds>=StalledPursuitSeconds && progress<MinimumPursuitProgress && healthLoss>SignificantHealthLossFraction) return true;
        const float closing=ownSpeed-enemySpeed;
        return health<RetreatHealthFraction || (advantage<OverwhelmingAdvantageThreshold && (closing<=MinimumClosingSpeed || gap/closing>maximumClosingSeconds));
    }
    float GrowthUsage(float usage, float redirect) { return usage>redirect ? usage-redirect : Zero; }
    float LocalWorkPower(float power, bool expansion, bool sameTier, bool home, bool protectedTask) {
        return !expansion && sameTier && home && !protectedTask ? power : Zero;
    }
    bool JoinCohort(float distanceSquared, float radius, int count, int maximum, bool released, bool settled) {
        return radius>Zero && count<maximum && distanceSquared<=radius*radius && (!released || settled);
    }
    int AssistPriority(bool noProduct, bool workerProduct, bool urgent) {
        return noProduct ? -One : workerProduct || urgent ? One : Zero;
    }
    bool CommanderHandoff(bool advancedShipyardComplete,int completedInRange,int required) {
        return advancedShipyardComplete && required>Zero && completedInRange>=required;
    }
    bool CapacityPressure(float income,float usage,float bank,float storage,bool bankPressure) {
        // RECEIVED is deliberately absent: bank/income already include gifts.
        return storage>Zero && bank>=Zero && ((income>usage && bank>=storage*CapacityBankFraction) || bankPressure);
    }
    bool HarborAdmission(bool noYards,bool forward,bool visible) {
        return noYards || (forward && visible);
    }
    bool ExpansionNeedsEscort(float ownDistanceSquared,float enemyDistanceSquared) {
        return ownDistanceSquared>enemyDistanceSquared*SafeExpansionDistanceSquaredRatio; // beyond the safe homeward part of the sea
    }
    bool ExpansionThreatSafe(float threat,float maximum) {
        return threat>=Zero && maximum>=Zero && threat<=maximum; // NaN fails closed
    }
    float RecoveryDangerRadius(float clearance,float underwaterRange) {
        const float safeClearance=clearance>Zero ? clearance : Zero;
        const float safeRange=underwaterRange>Zero ? underwaterRange : Zero;
        const float weaponClearance=safeRange>Zero ? safeRange+128.0f : Zero;
        return safeClearance>weaponClearance ? safeClearance : weaponClearance;
    }
    bool RecoveryContactDanger(bool identified,bool submerged,bool antiSub) {
        return antiSub || (!identified && submerged);
    }
    bool ExpansionFortFunded(float metal,float metalIncome,float energy,float energyIncome,float metalCost,float energyCost) {
        return metalCost>Zero && energyCost>=Zero && metalIncome>Zero && energyIncome>Zero
            && metal+metalIncome*FortificationFundingSeconds>=metalCost+FortificationMetalReserve && energy+energyIncome*FortificationFundingSeconds>=energyCost;
    }
    bool ReplanInvasionSlot(int state, bool footprintClear, bool exitClear) {
        // Missing/exhausted slots have no live frame. Claimed or started slots
        // remain owned by their task even if the buildability probe says no.
        return state<Zero || state==ExhaustedReservationState || (state==AvailableReservationState && (!footprintClear || !exitClear));
    }
    bool SeaSecured(int body, float coverage, int enemies, int quietAge, int requiredQuiet) {
        return body>=Zero && coverage>=UnitValue && enemies==Zero && requiredQuiet>=Zero && quietAge>=requiredQuiet;
    }
    bool InvasionFactoryReady(bool secured, bool protectedSite, bool predecessor, bool windowReady,
        float metalIncome, float energyIncome, float minimumMetalIncome, float minimumEnergyIncome) {
        return secured && protectedSite && predecessor && windowReady && metalIncome>=minimumMetalIncome && energyIncome>=minimumEnergyIncome;
    }
    bool RecoveryLowMetal(bool wasLow,float metal,float storage,float low,float resume) {
        return storage>Zero && metal<storage*(wasLow ? resume : low);
    }
    bool RecoveryResurrectAllowed(bool lowMetal) { return !lowMetal; }
    int RecoveryCount(float income,float fleet,float perIncome,float perFleet) {
        if (fleet<MinimumRecoveryFleetMetal || perIncome<=Zero || perFleet<=Zero) return Zero;
        const int economy=int(income/perIncome), navy=int(fleet/perFleet);
        return One+(economy<navy ? economy : navy);
    }
    bool SeaplaneNext(bool enabled, bool advancedShipyardFinished, int platforms, int queued) {
        return enabled && advancedShipyardFinished && platforms==Zero && queued==Zero;
    }
    bool SeaplaneEconomyReady(bool windowReady, float metalIncome, float energyIncome,
        float availableMetal, float availableEnergy, float metalCost, float energyCost,
        float minimumMetalIncome, float minimumEnergyIncome, float metalReserve, float energyReserve) {
        return windowReady && metalCost>=Zero && energyCost>=Zero && minimumMetalIncome>=Zero && minimumEnergyIncome>=Zero && metalReserve>=Zero && energyReserve>=Zero
            && metalIncome>=minimumMetalIncome && energyIncome>=minimumEnergyIncome && availableMetal>=metalCost+metalReserve && availableEnergy>=energyCost+energyReserve;
    }
    // Centre-out columns keep existing members' slots when reinforcements
    // arrive. Fixed columns avoid a sqrt(N) grid reshuffle at every birth/death.
    int SpreadIndex(int index) { return index==Zero ? Zero : (index%FormationSideCount==One ? (index+One)/FormationSideCount : -index/FormationSideCount); }
    int AAColumn(int slot,int columns) { return SpreadIndex(slot%(columns>Zero ? columns : One)); }
    int AARow(int slot,int columns) { return slot/(columns>Zero ? columns : One); }
    float AASpacing(float configured,float shortestRange) {
        const float overlap=shortestRange*AntiAirRangeSpacingFraction;
        return configured<overlap ? configured : overlap;
    }
    float InterceptLead(float distance,float shipSpeed,float weaponRange,float maximum) {
        if (distance<=weaponRange || shipSpeed<=Zero || maximum<=Zero) return Zero;
        const float seconds=(distance-weaponRange)/shipSpeed;
        return seconds<maximum ? seconds : maximum;
    }
    float RememberThreat(float previous, float observed, int age, int lifetime) {
        return observed>Zero ? observed : age<lifetime ? previous : ZeroValue;
    }
    bool ReleaseFleet(int count, int ageFrames, int desired, int waitFrames) {
        return count>Zero && (count>=desired || ageFrames>=waitFrames);
    }
    // D-341: a cohort that can shoot hovers stands against them when its local
    // surface power is at least `ratio` times the local enemy (hovers included).
    // No armed hover present means no hover decision to make.
    bool HoverSuperior(bool canHitHovers, float ownPower, float enemyPower, float hoverPower, float ratio) {
        return canHitHovers && hoverPower>Zero && ratio>Zero && ownPower>=enemyPower*ratio;
    }
    float HoverObjectiveScore(float score,bool hover,float multiplier) {
        return hover && multiplier>One ? score*multiplier : score;
    }
    bool NeedsScreen(float enemySubmarineMetal, float readyCover, float ratio) {
        return enemySubmarineMetal>Zero && readyCover<enemySubmarineMetal*ratio;
    }
    bool NewObjective(int oldTarget, int target, float movedDistanceSquared, int age, int expiry) {
        return oldTarget!=target || movedDistanceSquared>ObjectiveMovementThreshold*ObjectiveMovementThreshold || age>=expiry;
    }
    float ApproachRange(float weaponRange, float sightRange, bool remembered) {
        const float firing = weaponRange*WeaponApproachFraction;
        // A remembered structure is a search position, not fire authority.
        // Stop inside our own sight disc so low-LOS ships can reacquire it.
        const float visual = sightRange*SightApproachFraction;
        return remembered && visual<firing ? visual : firing;
    }
    bool ForwardFootprint(float along, float halfDepth, float frontier, float margin) {
        return halfDepth>=Zero && margin>=Zero && along-halfDepth>=frontier+margin;
    }

    bool RearFootprint(float along, float halfDepth, float margin) {
        return halfDepth>=Zero && margin>=Zero && along+halfDepth<=-margin;
    }
    float ProductionShare(float basePower, float totalBasePower) {
        if (basePower<=Zero || totalBasePower<basePower) return Zero;
        return basePower/totalBasePower;
    }
    bool SupportNeeded(float target, float existing, float factoryPower, float constructionTurretPower, int maximumCount) {
        return constructionTurretPower>Zero && maximumCount>Zero && existing<factoryPower+float(maximumCount)*constructionTurretPower
            && target>=existing+constructionTurretPower*AdditionalTurretDemandFraction;
    }
    float Deficit(float target, float live, float pending) {
        const float value=target-live-pending;
        return value>Zero ? value : Zero;
    }
    // Coverage delivered per construction second, with saturation so one
    // enormous hull is not selected for a tiny missing escort.
    float CounterScore(float deficit, float coverage, float seconds, bool capable) {
        if (!capable || deficit<=Zero || coverage<=Zero || seconds<=Zero) return Zero;
        return (deficit<coverage ? deficit : coverage)/seconds;
    }
    bool RetryBerth(bool active, bool unitAlive, int reservationState) {
        return active && !unitAlive && reservationState==AvailableReservationState;
    }
    bool RestartStability(int since, bool changedSite) { return since<Zero || changedSite; }
    int Missing(int goal, int live, int pending, int batch) {
        const int room = goal - live - pending;
        return room <= Zero || batch <= Zero ? Zero : (room < batch ? room : batch);
    }
    bool TechReady(float metalIncome, float energyIncome, float metalBank, float energyBank,
        float minimumMetalIncome, float minimumEnergyIncome, float metalReserve, float metalPackageCost, float energyPackageCost,
        float horizon, float share) {
        if (metalIncome < minimumMetalIncome || energyIncome < minimumEnergyIncome || metalBank < metalReserve || energyBank < Zero
            || horizon <= Zero || share <= Zero || share > One) return false;
        return metalBank + metalIncome * horizon * share >= metalPackageCost
            && energyBank + energyIncome * horizon * share >= energyPackageCost;
    }
    bool LateTechReady(int frame,int minute,int yardCount,bool holdingWater,
        float metalIncome,float energyIncome,float minimumMetalIncome,
        float minimumEnergyIncome) {
        return minute>0 && frame>=minute*60*SECOND && yardCount==0 && holdingWater
            && metalIncome>=minimumMetalIncome && energyIncome>=minimumEnergyIncome;
    }
    bool RetireReady(bool replacementComplete, bool exited, bool safe,
        bool tierPreserved, bool currentProduct, float storageRoom, float reclaimMetal) {
        return replacementComplete && exited && safe && tierPreserved
            && !currentProduct && storageRoom >= reclaimMetal;
    }

    // SEA squads mirror native CDefendTask/CAttackTask (DefendTask.cpp,
    // AttackTask.cpp, SquadTask.cpp). Power is behaviour.json `power`, the
    // unit the native squads sum; threat is the strongest reachable enemy
    // group's influence. Ratios below are metal, from observed contacts.
    // Native promotion: gathered power reaches max(quota, threat * scale).
    // enemyMetal is this body's known armed naval metal; a squad must also
    // match it in metal (the native reachable-group threat is often unknown
    // for ships, leaving only the quota). enemyMetal <= 0 skips that gate.
    bool SquadPromote(float gathered, float minimumPower, float threat, float scale,
        float gatheredMetal, float enemyMetal, float metalShare) {
        if (gathered <= 0) return false;
        const float bar = scale > 0 ? threat * scale : 0.0f;
        if (gathered < (bar > minimumPower ? bar : minimumPower)) return false;
        const float share=metalShare>0 ? metalShare : 1.0f;
        const float worth=enemyMetal * (scale > 0 ? scale : 1.0f) * share;
        return enemyMetal <= 0 || gatheredMetal >= worth;
    }
    // Pressure below quota or the local metal ratio. Pressure owns a bounded
    // tactical step; it is no longer a destructive fleet abort.
    bool SquadUnderPressure(float power, float minimumPower, float ownMetal, float enemyMetal, float ratio) {
        if (power <= 0 || power < minimumPower) return true;
        return ratio > 0 && enemyMetal > 0 && ownMetal < enemyMetal * ratio;
    }
    float SquadPressureBack(float leadProgress,float laneLength,float step,float minimum,float maximum) {
        if (leadProgress<=0 || laneLength<=0) return 0;
        float distance=laneLength*(step>0.0f ? step : 0.0f);
        if (distance<minimum) distance=minimum;
        if (distance>maximum) distance=maximum;
        const float target=leadProgress-distance/laneLength;
        return target>0 ? target : 0;
    }
    bool SquadPressureResume(bool outmatched,int heldSeconds,int minimumSeconds,
        int arrivedShips,int joinedShips,int requiredShare) {
        if (outmatched || heldSeconds<minimumSeconds || joinedShips<=0) return false;
        const int required=requiredShare>0 ? (joinedShips*requiredShare+99)/100 : joinedShips;
        return arrivedShips>=required;
    }
    // Native IsMustRegroup spread: max(SQUARE_SIZE*8 per unit, highest range).
    float SquadSpreadRadius(int ships, float range) {
        const float spread = 64.0f * float(ships > 1 ? ships : 1);
        return spread > range ? spread : range;
    }
    bool SquadRegroupDone(bool compact,bool pointSafe,int elapsedSeconds,int maximumSeconds) {
        return compact || !pointSafe || maximumSeconds>0 && elapsedSeconds>=maximumSeconds;
    }
    bool SquadHoldReissue(bool outside,int code,bool routeMoving) {
        return outside && (code==-14 || code==-16) && !routeMoving;
    }
    // Keep the current lead unless another member is clearly stronger, so a
    // lone forward cohort cannot pull the squad and leads do not flip.
    bool SquadKeepLead(bool currentAlive, float currentPower, float bestPower, float switchRatio) {
        return currentAlive && bestPower <= currentPower * (switchRatio > 1 ? switchRatio : 1.0f);
    }
    bool SurfaceSquadHull(bool submarine, bool fireline, bool siege, bool escort, bool scout,
        bool surfaceLand, bool surfaceWater, bool submarineWater) {
        return !submarine && !fireline && !siege && !escort && !scout
            && (surfaceLand || surfaceWater || submarineWater);
    }
    bool NativeSurfaceHull(bool enabled,bool submarine,bool fireline,bool escort,bool scout,
        bool surfaceLand,bool surfaceWater,bool submarineWater) {
        return enabled && !submarine && !fireline && !escort && !scout
            && (surfaceLand || surfaceWater || submarineWater);
    }
    bool NativeSurfaceWaveReady(int readyShips,float ownMetal,float enemyMetal,
        int minimumShips,float ratio) {
        return readyShips>=minimumShips && minimumShips>0 && ownMetal>=0
            && enemyMetal>=0 && ratio>0 && ownMetal>=enemyMetal*ratio;
    }
    bool NativeSurfaceWavePowerReady(float ownPower,float minimumPower) {
        return ownPower>=0 && minimumPower>=0 && ownPower>=minimumPower;
    }
    int NativeSurfaceWaveReleaseSize(int readyShips,int maximum) {
        if (readyShips<=0 || maximum<=0) return 0;
        return readyShips<maximum ? readyShips : maximum;
    }
    int FleetPacketGatherRequired(int assignedShips,float requiredShare) {
        if(assignedShips<=0) return 0;
        const float share=AiMax(0.0f,AiMin(1.0f,requiredShare));
        return AiMax(1,int(ceil(float(assignedShips)*share)));
    }
    bool FleetPacketGatherReady(int arrivedShips,int assignedShips,float requiredShare) {
        return assignedShips>0
            && arrivedShips>=FleetPacketGatherRequired(assignedShips,requiredShare);
    }
    bool FleetPacketMetalReady(float readyMetal,float expectedMetal,float requiredShare) {
        if(expectedMetal<=0.0f) return false;
        const float share=AiMax(0.0f,AiMin(1.0f,requiredShare));
        return readyMetal>=expectedMetal*share;
    }
    bool FleetLaneTargetAllowed(int laneDistance,float lateralSquared,float corridor,
        bool jointHelp,float helpSquared,float helpRadius) {
        if (laneDistance==0) {
            const float width=AiMax(0.0f,corridor);
            return lateralSquared<=width*width;
        }
        const float radius=AiMax(0.0f,helpRadius);
        return laneDistance==1 && jointHelp && helpSquared<=radius*radius;
    }
    int FlagshipSupportStep(int flagships,int jammers,int antiNukes,int aa,
        int aaPerFlagship,int maximumAA) {
        if (flagships<=0) return -1;
        if (jammers<1+flagships) return 0;
        if (antiNukes<1+flagships) return 1;
        const int wanted=AiMin(AiMax(0,maximumAA),AiMax(0,aaPerFlagship)*flagships);
        return aa<wanted ? 2 : -1;
    }
    int NativeSurfaceStagingHold(float ownMetal,float requiredMetal,
        float ownPower,float requiredPower,int minimumSeconds,int maximumSeconds) {
        const int minimum=minimumSeconds>0 ? minimumSeconds : 0;
        const int maximum=maximumSeconds>minimum ? maximumSeconds : minimum;
        const bool strongMargin=ownMetal>=requiredMetal*1.15f
            && (requiredPower<=0 || ownPower>=requiredPower*1.10f);
        return strongMargin ? minimum : maximum;
    }
    int NativeSurfaceFailureFloor(int previous,int committed,int growth,int maximum) {
        if (maximum<=0) return 0;
        const int floor=previous>0 ? (previous<maximum ? previous : maximum) : 0;
        if (committed<=0 || growth<=0) return floor;
        const int raised=committed+growth<maximum ? committed+growth : maximum;
        return raised>floor ? raised : floor;
    }
    int NativeSurfaceOffensiveMinimum(int contactMinimum,int failureFloor) {
        const int normal=contactMinimum>1 ? contactMinimum : 1;
        return failureFloor>normal ? failureFloor : normal;
    }
    int NativeSurfaceWaveMinimum(int readyShips,int normalMinimum,float enemyMetal,
        float smallContact,int smallMinimum,bool urgent,int urgentMinimum) {
        if (urgent) return urgentMinimum>1 ? urgentMinimum : 1;
        const int small=smallMinimum>1 ? smallMinimum : 1;
        const int normal=normalMinimum>1 ? normalMinimum : 1;
        return enemyMetal>=0 && enemyMetal<=smallContact
            ? small : normal;
    }
    bool NativeSurfaceWaveTimeout(int heldSeconds,int timeout,int readyShips,int minimum,
        float enemyMetal) {
        return enemyMetal<=0 && timeout>0 && heldSeconds>=timeout
            && readyShips>=(minimum>1 ? minimum : 1);
    }
    bool NavalEnemyCombatHull(bool fleetAA,bool surfaceLand,bool surfaceWater,bool submarineLand,bool submarineWater) {
        return !fleetAA && (surfaceLand || surfaceWater || submarineLand || submarineWater);
    }
    int AssignedSector(int rank,int seats,int sectors) {
        if (sectors<=0) return -1;
        const int safeRank=rank<0 ? 0 : rank;
        const int safeSeats=seats>0 ? seats : 1;
        // Allied and enemy start rows are sorted on the same lateral axis.
        // Keep each SEA seat on its closest side instead of crossing the map.
        const int selected=int(float(safeRank%safeSeats)*float(sectors)/float(safeSeats));
        return selected<sectors ? selected : sectors-1;
    }
    int ClosestLateralSeat(const array<int>& in teams,const array<float>& in sides,
        float target,int fallback) {
        if (teams.length()!=sides.length() || teams.length()==0) return fallback;
        int selected=teams[0]; float distance=abs(sides[0]-target);
        for (uint i=1;i<teams.length();++i) {
            const float candidate=abs(sides[i]-target);
            if (candidate<distance || (candidate==distance && teams[i]<selected)) {
                selected=teams[i]; distance=candidate;
            }
        }
        return selected;
    }
    bool NavalCorridorSeatsDistinct(int corridors,int seats) {
        return seats<=0 || corridors>=seats;
    }
    int SquadStage(bool crossedMidline, bool fallingBack) {
        return !fallingBack && crossedMidline ? 1 : 0; // 0 rear, 1 midline
    }
    float AdvanceSquadStage(float current,float leadProgress,int heldSeconds,int minimumSeconds,
        float step,float holdback,float maximum) {
        if (heldSeconds<minimumSeconds) return current;
        const float allowed=leadProgress-holdback;
        if (allowed<=current || current>=maximum) return current;
        const float next=current+step;
        if (allowed<next) return current;
        const float capped=next<maximum ? next : maximum;
        return capped;
    }
    float RegressSquadStage(float current,float fallbackStep,float minimum) {
        const float regressed=current-fallbackStep;
        return regressed>minimum ? regressed : minimum;
    }

    // SEA joint fleet. An enemy fleet's effective threat counts every other
    // enemy fleet on the same water body within `radius` of it, since those
    // can join the fight: a weak fleet beside a strong one is not easy.
    // O(G^2) over enemy fleet groups G (a handful per body).
    array<float>@ SupportedThreats(const array<float> &in metal, const array<float> &in x,
        const array<float> &in z, const array<int> &in body, float radius) {
        array<float> threat(metal.length());
        for (uint i = 0; i < metal.length(); ++i) {
            float sum = metal[i];
            for (uint j = 0; j < metal.length(); ++j) {
                if (j == i || body[j] != body[i]) continue;
                const float dx = x[j] - x[i], dz = z[j] - z[i];
                if (dx * dx + dz * dz <= radius * radius) sum += metal[j];
            }
            threat[i] = sum;
        }
        return threat;
    }
    // One pass of the joint assignment: easiest enemy fleet first (least metal
    // still needed after squads already attacking it), then the more valuable,
    // then the lower index. Each fleet takes the fewest allied squads (largest
    // first, then lower index) whose metal reaches need * margin and whose
    // power reaches the quota (not needed when attackers already engage it).
    // Stops at the first fleet nobody left can beat: later fleets need more.
    array<int>@ JointAssignPass(const array<float> &in partMetal, const array<float> &in partPower,
        const array<float> &in need, const array<float> &in committed, const array<float> &in value,
        float minPower, float margin, int maxAssignments) {
        array<int> result(partMetal.length());
        for (uint i = 0; i < result.length(); ++i) result[i] = -1;
        array<int> order;
        for (uint g = 0; g < need.length(); ++g) if (need[g] > 0) order.insertLast(int(g));
        for (uint a = 1; a < order.length(); ++a) for (uint b = a; b > 0; --b) {
            const int p = order[b - 1], q = order[b];
            const bool swap = need[q] < need[p] || (need[q] == need[p] && (value[q] > value[p] || (value[q] == value[p] && q < p)));
            if (!swap) break;
            order[b - 1] = q; order[b] = p;
        }
        array<int> parts;
        for (uint i = 0; i < partMetal.length(); ++i) if (partMetal[i] > 0) parts.insertLast(int(i));
        for (uint a = 1; a < parts.length(); ++a) for (uint b = a; b > 0; --b) {
            const int p = parts[b - 1], q = parts[b];
            if (!(partMetal[q] > partMetal[p] || (partMetal[q] == partMetal[p] && q < p))) break;
            parts[b - 1] = q; parts[b] = p;
        }
        int assignments = 0;
        for (uint o = 0; o < order.length() && assignments < maxAssignments; ++o) {
            const int g = order[o];
            const float bar = need[g] * margin;
            float metal = 0, power = 0;
            array<int> taken;
            for (uint k = 0; k < parts.length(); ++k) {
                if (result[parts[k]] >= 0) continue;
                taken.insertLast(parts[k]); metal += partMetal[parts[k]]; power += partPower[parts[k]];
                if (metal >= bar && (committed[g] > 0 || power >= minPower)) break;
            }
            if (metal < bar || (committed[g] <= 0 && power < minPower)) break;
            for (uint k = 0; k < taken.length(); ++k) result[taken[k]] = g;
            ++assignments;
        }
        return result;
    }
    // Joint plan: each participant's enemy fleet index, or -1 to hold. A split
    // (two or more fleets attacked at once) is used only when every part
    // clears its bar by splitMargin; otherwise one fleet at the plain bar.
    array<int>@ JointAssign(const array<float> &in partMetal, const array<float> &in partPower,
        const array<float> &in threat, const array<float> &in committed, const array<float> &in value,
        float scale, float minPower, float splitMargin, bool allowSplit) {
        array<float> need(threat.length());
        for (uint g = 0; g < threat.length(); ++g) need[g] = threat[g] * scale - committed[g];
        if (allowSplit) {
            array<int>@ split = JointAssignPass(partMetal, partPower, need, committed, value, minPower, splitMargin, 1000);
            array<int> used;
            for (uint i = 0; i < split.length(); ++i)
                if (split[i] >= 0 && used.find(split[i]) < 0) used.insertLast(split[i]);
            if (used.length() >= 2) return split;
        }
        return JointAssignPass(partMetal, partPower, need, committed, value, minPower, 1.0f, 1);
    }

}
