namespace SeaDebug {
    bool supported=false, enabled=false;
    int until=-1, published=-1, session=0;
    class Candidate {
        int id=-1, group=-1, owner=-1, frame=-1;
        string kind="unit", reason="not evaluated", metrics="", members="";
        AIFloat3 position;
        float metal=0, power=0;
    }
    class Decision {
        string key, source, reason="not evaluated", metrics="";
        int frame=-1, target=-1;
        AIFloat3 position;
        array<int> members;
        array<Candidate@> candidates;
        uint candidateCount=0;
    }
    dictionary decisions;
    string Number(float value) { return formatFloat(value,"e",0,9); }
    string Ids(const array<int>& in ids) {
        string text="";
        for (uint i=0;i<ids.length();++i) text+=ids[i]+",";
        return text;
    }
    bool Active() {
        return enabled && ai.frame<=until && Global::AISettings::Role==AiRole::SEA;
    }
    void Set(bool on) {
        if (!supported || Global::AISettings::Role!=AiRole::SEA) {
            WidgetLink::SetState("seadebug",WidgetLink::Line("seadebug","unsupported"));
            return;
        }
        if (on && !enabled) { ++session; decisions.deleteAll(); published=-1; }
        enabled=on; until=on ? ai.frame+45*SECOND : -1;
        aiMilitaryMgr.SetSeaDebug(on,45*SECOND);
        if (!on) {
            decisions.deleteAll(); published=-1;
            WidgetLink::SetState("seadebug","");
        }
    }
    Decision@ Begin(const string& in key,const string& in source,
        const AIFloat3& in point,const array<int>& in members) {
        if (!Active()) return null;
        Decision@ value;
        if (!decisions.get(key,@value) || value is null) {
            @value=Decision(); value.key=key; decisions.set(key,@value);
        }
        value.frame=ai.frame; value.source=source; value.position=point;
        value.members=members; value.candidateCount=0;
        value.metrics=""; value.reason="evaluating"; value.target=-1;
        return value;
    }
    Decision@ Get(const string& in key) {
        if (!Active()) return null;
        Decision@ value; decisions.get(key,@value); return value;
    }
    Candidate@ Add(Decision@ value,int id,int owner,const AIFloat3& in position,
        float metal,const string& in kind="unit") {
        if (value is null) return null;
        Candidate@ row;
        if (value.candidateCount<value.candidates.length()) @row=value.candidates[value.candidateCount];
        else { @row=Candidate(); value.candidates.insertLast(row); }
        ++value.candidateCount;
        row.id=id; row.owner=owner; row.position=position; row.metal=metal;
        row.frame=ai.frame; row.kind=kind; row.reason="eligible; not selected";
        row.group=-1; row.power=0; row.metrics=""; row.members="";
        return row;
    }
    void Reject(Candidate@ row,const string& in reason) {
        if (row !is null) row.reason=reason;
    }
    void Outcome(const string& in key,const string& in reason) {
        Decision@ value=Get(key);
        if (value !is null) value.reason=reason;
    }
    void Remove(const string& in key) { decisions.delete(key); }
    string Encode() {
        string text="1|"+session+"|"+ai.frame+"~";
        dictionary liveCohorts;
        for (uint i=0;i<SeaOperations::groups.length();++i)
            liveCohorts.set(SeaOperations::groups[i].key,true);
        array<string>@ keys=decisions.getKeys(); keys.sortAsc();
        for (uint i=0;i<keys.length();++i) {
            Decision@ value;
            if (!decisions.get(keys[i],@value) || value is null) continue;
            if (value.source=="SEA cohort" && !liveCohorts.exists(value.key)) {
                decisions.delete(keys[i]); continue;
            }
            if (value.source=="native wave admission" && !SeaNativeWaves::waves.exists(""+int(parseInt(value.key.substr(5))))) {
                decisions.delete(keys[i]); continue;
            }
            const bool terminal=value.source=="released native wave"
                && !SeaNativeWaves::battles.exists(""+int(parseInt(value.key.substr(7))));
            if (terminal && value.reason.findFirst("recalled")!=0) {
                decisions.delete(keys[i]); continue;
            }
            if (value.members.length()>0 && !terminal) {
                bool live=false;
                for (uint member=0;member<value.members.length();++member) {
                    CCircuitUnit@ unit=ai.GetTeamUnit(value.members[member]);
                    if (unit is null) continue;
                    if (value.source=="recovery submarine" && SeaRecovery::Protected(unit)) continue;
                    if (value.source=="anti-nuke protection" && !SeaProtection::index.exists(""+unit.id)) continue;
                    if (value.source=="AA escort" && !SeaProtection::airIndex.exists(""+unit.id)) continue;
                    if (value.source=="scout patrol" && (!SeaPatrol::boatIndex.exists(""+unit.id) || !SeaPatrol::Available(unit))) continue;
                    if (value.source=="damaged ship repair hold"
                        && (unit.task is null || unit.task.GetType()!=int(Task::Type::RETREAT))
                        && unit.GetHealthPercent()>=Global::RoleSettings::Sea::ForwardRepairHealth) continue;
                    live=true; break;
                }
                if (!live) { decisions.delete(keys[i]); continue; }
            }
            text+="F|"+value.key+"|"+value.source+"|"+value.frame+"|"+value.reason
                +"|"+Number(value.position.x)+"|"+Number(value.position.z)+"|"+value.target
                +"|"+Ids(value.members)+"|"+value.metrics+"~";
            for (uint c=0;c<value.candidateCount;++c) {
                Candidate@ row=value.candidates[c];
                text+="C|"+value.key+"|"+row.kind+"|"+row.id+"|"+row.group+"|"+row.owner
                    +"|"+row.frame+"|"+row.reason+"|"+Number(row.position.x)+"|"+Number(row.position.z)
                    +"|"+Number(row.metal)+"|"+Number(row.power)+"|"+row.metrics+"|"+row.members+"~";
            }
            if (terminal) decisions.delete(keys[i]);
        }
        return text+aiMilitaryMgr.DescribeSeaDebug();
    }
    void Tick() {
        if (!enabled) return;
        if (!Active()) {
            enabled=false; until=-1; decisions.deleteAll();
            aiMilitaryMgr.SetSeaDebug(false,0);
            WidgetLink::SetState("seadebug","");
            return;
        }
        if (published>=0 && ai.frame-published<2*SECOND) return;
        published=ai.frame;
        WidgetLink::SetState("seadebug",WidgetLink::Line("seadebug",Encode()));
    }
}
