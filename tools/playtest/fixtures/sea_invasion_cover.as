namespace SeaInvasionCoverProbe {
    bool checked=false;
    void Tick() {
        if (checked || ai.teamId!=0 || ai.frame<20*SECOND) return;
        checked=true;
        CCircuitUnit@ ship=null;
        int native=0, eligible=0;
        for (uint i=0;i<SeaCombat::owned.length();++i) {
            CCircuitUnit@ u=ai.GetTeamUnit(SeaCombat::owned[i]);
            if (u is null || u.circuitDef.GetName()!="armroy") continue;
            if (SeaOperations::NativeSurfaceUnit(u)) {
                ++native;
                if (ship is null) @ship=u;
            }
            if (SeaOperations::Eligible(u)) ++eligible;
        }
        bool covered=false;
        if (ship !is null) {
            const AIFloat3 p=ship.GetPos(ai.frame);
            const int previous=SeaInvasion::body;
            SeaInvasion::body=aiBattle.WaterBody(p,false);
            covered=SeaInvasion::Protected(p);
            SeaInvasion::body=previous;
        }
        AiLog("[InvasionCoverProbe] native="+native+" scriptedEligible="+eligible
            +" covered="+(covered ? 1 : 0));
    }
}
