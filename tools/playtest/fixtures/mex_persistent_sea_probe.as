namespace MexPersistentSeaProbe {
    bool reported=false;
    void Tick() {
        if (reported || ai.frame<5*MINUTE) return;
        reported=true;
        int naval=0, owned=0, samples=0;
        for (int i=0;i<ai.GetMetalSpotCount();++i) {
            const AIFloat3 p=ai.GetMetalSpot(i);
            if ((aiEconomyMgr.MexTheatre(p)&2)==0) continue;
            ++naval;
            const int owner=aiEconomyMgr.MexSpotOwner(p);
            const int rule=aiEconomyMgr.MexSpotRule(p);
            if (owner==ai.teamId && rule==2) {
                ++owned;
                if (samples<8) {
                    AiLog("[MexPersistentSeaProbe] spot x="+int(p.x)+" z="+int(p.z)
                        +" owner="+owner+" rule="+rule);
                    ++samples;
                }
            }
        }
        AiLog("[MexPersistentSeaProbe] PASS team="+ai.teamId+" naval="+naval+" owned="+owned+" samples="+samples);
    }
}
