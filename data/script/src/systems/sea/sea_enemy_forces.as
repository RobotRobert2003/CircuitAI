// SEA enemy fleets: armed enemy naval contacts grouped by owning player (when
// in LOS; radar-only contacts join the nearest fleet) and by position, with
// each fleet's effective threat counting nearby enemy fleets that could join.
// Rebuilt once per census from the sea-force snapshot. Policy data only; no
// orders, no unit handles kept. Allies share LOS, so allied AIs build nearly
// the same fleets; a fleet's key is its lowest unit ID, which every ally sees
// identically while that unit lives.
//
// Cost: O(E * F) per census (E armed contacts, F fleets, both small) plus an
// O(F^2) support pass (SeaMath::SupportedThreats).
namespace SeaEnemyForces {
    class Fleet {
        int key=-1, owner=-1, body=-1, seen=-1;   // seen: frame of the last sighting
        bool visible=true;                        // false: remembered, out of sight
        float metal=0, threat=0, x=0, z=0;
        array<int> ids;
        array<AIFloat3> positions;
    }
    array<Fleet@> fleets;
    int builtFrame=-1;
    bool Armed(const CCircuitDef@ e) {
        return e !is null && e.GetBuildSpeed()<=0 && !e.IsAbleToFly()
            && (e.HasSurfToLand() || e.HasSubToLand() || e.HasSurfToWater() || e.HasSubToWater());
    }
    void Add(Fleet@ f,int id,const AIFloat3 &in p,float cost) {
        const float n=float(f.ids.length());
        f.x=(f.x*n+p.x)/(n+1); f.z=(f.z*n+p.z)/(n+1);
        f.ids.insertLast(id); f.positions.insertLast(p); f.metal+=cost;
        if (f.key<0 || id<f.key) f.key=id;
    }
    // owner<0 matches any fleet (radar contacts of unknown owner).
    Fleet@ Near(int owner,int body,const AIFloat3 &in p) {
        const float radius=Global::RoleSettings::Sea::EnemyForceRadius;
        Fleet@ best=null; float bestDistance=radius*radius;
        for (uint i=0;i<fleets.length();++i) {
            Fleet@ f=fleets[i];
            if (f.body!=body || (owner>=0 && f.owner!=owner)) continue;
            const float dx=f.x-p.x, dz=f.z-p.z, d=dx*dx+dz*dz;
            if (d<=bestDistance) { bestDistance=d; @best=f; }
        }
        return best;
    }
    void Build(int contacts) {
        if (builtFrame==ai.frame) return;
        builtFrame=ai.frame;
        array<Fleet@> previous=fleets;
        fleets.resize(0);
        // Two passes: identified owners first, so radar-only contacts join the
        // fleet they sit in rather than seeding a separate "unknown" fleet.
        for (int pass=0;pass<2;++pass) {
            for (int c=0;c<contacts;++c) {
                const int flags=aiBattle.GetSeaForceFlags(c);
                if ((flags&(1|128))!=0) continue;
                const int defId=aiBattle.GetSeaForceDefId(c);
                if (!Armed(defId>=0 ? ai.GetCircuitDef(defId) : null)) continue;
                const int owner=Global::RoleSettings::Sea::PerPlayerTargets ? aiBattle.GetSeaForceTeam(c) : -1;
                if ((pass==0)!=(owner>=0)) continue;
                const int body=aiBattle.GetSeaForceBody(c);
                const AIFloat3 p=aiBattle.GetSeaForcePos(c);
                Fleet@ f=Near(owner,body,p);
                if (f is null) { @f=Fleet(); f.owner=owner; f.body=body; fleets.insertLast(f); }
                Add(f,aiBattle.GetSeaForceId(c),p,aiBattle.GetSeaForceCost(c));
            }
        }
        for (uint i=0;i<fleets.length();++i) fleets[i].seen=ai.frame;
        // Remembered fleets: a fleet out of sight still threatens and still
        // supports its neighbours. Kept at its last position and metal until
        // any of its hulls is seen again (then the visible fleet replaces it)
        // or SquadEnemyMemorySeconds pass. Never fire authority.
        // O(R * V * members) for R remembered and V visible fleets.
        const int memory=Global::RoleSettings::Sea::SquadEnemyMemorySeconds*SECOND;
        for (uint i=0;i<previous.length();++i) {
            Fleet@ old=previous[i];
            if (ai.frame-old.seen>memory) continue;
            bool resighted=false;
            for (uint j=0;j<old.ids.length() && !resighted;++j)
                for (uint v=0;v<fleets.length() && !resighted;++v)
                    if (fleets[v].visible && fleets[v].ids.find(old.ids[j])>=0) resighted=true;
            if (resighted) continue;
            old.visible=false;
            fleets.insertLast(old);
        }
        // Deterministic order for every ally: by key.
        for (uint a=1;a<fleets.length();++a) for (uint b=a;b>0 && fleets[b].key<fleets[b-1].key;--b) {
            Fleet@ t=fleets[b]; @fleets[b]=fleets[b-1]; @fleets[b-1]=t;
        }
        array<float> metal, x, z; array<int> body;
        for (uint i=0;i<fleets.length();++i) {
            metal.insertLast(fleets[i].metal); x.insertLast(fleets[i].x); z.insertLast(fleets[i].z); body.insertLast(fleets[i].body);
        }
        array<float>@ threat=SeaMath::SupportedThreats(metal,x,z,body,Global::RoleSettings::Sea::EnemySupportRadius);
        for (uint i=0;i<fleets.length();++i) fleets[i].threat=threat[i];
    }
    Fleet@ ByKey(int key) {
        for (uint i=0;i<fleets.length();++i) if (fleets[i].key==key) return fleets[i];
        return null;
    }
    // Drop a remembered fleet that was not where it was last seen.
    void Forget(int key) {
        for (uint i=0;i<fleets.length();++i)
            if (fleets[i].key==key && !fleets[i].visible) { fleets.removeAt(i); return; }
    }
    // A fleet's key is its lowest unit ID, so it changes when that hull dies.
    // Follow an attacked fleet by any hull it still holds. O(F * members * ids).
    int Follow(const array<int> &in ids) {
        for (uint i=0;i<fleets.length();++i)
            for (uint j=0;j<fleets[i].ids.length();++j)
                if (ids.find(fleets[i].ids[j])>=0) return fleets[i].key;
        return -1;
    }
    // The fleet member nearest a point: the squad's shared target. -1 if gone
    // or only remembered (a remembered position is never fire authority).
    int NearestMember(int key,const AIFloat3 &in from) {
        Fleet@ f=ByKey(key);
        if (f is null || !f.visible) return -1;
        int best=-1; float bestDistance=1e30f;
        for (uint i=0;i<f.ids.length();++i) {
            const float d=MapHelpers::SqDist(f.positions[i],from);
            if (d<bestDistance) { bestDistance=d; best=f.ids[i]; }
        }
        return best;
    }
}
