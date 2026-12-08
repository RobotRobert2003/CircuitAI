// Mirror of team coordination events to a local LuaUI widget.
#include "../../define.as"
#include "../../helpers/common/generic_helpers.as"

/******************************************************************************

WIDGET LINK

D-300. BAR's user-widget sandbox (BAR PRs #9547/#9658/#9660) stopped every
ai.CallUI message from reaching a user widget: RecvSkirmishAIMessage is an
engine callin the widget handler does not forward, and the getfenv(0) hook the
widget used (D-113) now lands in its own table. Widget -> AI still works.

So AI -> widget is now a state file the native side writes a short while after
changes (CWidgetState, src/circuit/util/WidgetState.h):
    <writeDir>/LuaUI/Config/BARb/state/team<N>.txt
and the host's widget polls it. It is eventually consistent (about 0.5-3 s of
wall time plus the widget's poll), local only like CallUI was, and never
reaches gadgets, other AIs or other players.

Every published line keeps the old wire form
"barb|<topic>|<senderTeamId>|<senderAllyTeamId>|<payload>", so the widget feeds
it to the same handler. Topics are split by how the widget uses them:
    state (latest value per key, rewritten only when it changes)
        roster      key "roster" (self) and "roster.<team>" (allies we relay)
        aggression  key "aggression"
        layout      key "layout": the planned base for the overlay, whole
                    (no 3000-byte chunks), only while the widget holds a lease
        seastats    key "seastats": SEA army/fleet metal, currently observed
                    enemy naval metal, own/enemy submarine counts and per-squad
                    release gates (body, state, reason, rally and values)
    events (bounded ring of the latest 64, with increasing ids)
        role (command replies), orphan, donation, ferry, spam, seaassist, draw
Lanes ("barbtheatre", lanes.as) are deliberately NOT mirrored: their payload is
large and recalculated often. They still use ai.CallUI and stay unavailable
under the sandbox (KI-617).
D-345: SEA lanes (sea_lanes.as) ARE published, as the state key "sealanes":
one compact line per factory, rebuilt only when a lane is recomputed.

tools/widgets/gui_barb_team_link.lua is the widget that displays them.

******************************************************************************/
namespace WidgetLink {
    bool Enabled = true;
    const string Prefix = "barb|";
    // Wall-clock coalescing of file writes (CWidgetState): write once changes
    // have been quiet for QuietMs, or MaxDelayMs after the first unwritten one.
    int QuietMs = 500;
    int MaxDelayMs = 3000;
    bool timingSent = false;

    string Line(const string &in topic, const string &in payload)
    {
        return Prefix + topic + "|" + ai.teamId + "|" + ai.allyTeamId + "|" + payload;
    }
    void Timing()
    {
        if (timingSent) return;
        timingSent = true;
        ai.SetWidgetStateTiming(QuietMs, MaxDelayMs);
    }
    void SetState(const string &in key, const string &in line)
    {
        if (!Enabled) return;
        Timing();
        ai.SetWidgetState(key, line);
    }

    void Send(const string &in topic, const string &in payload)
    {
        if (!Enabled) return;
        Timing();
        const string line = Line(topic, payload);
        if (topic == "roster") {
            // "self|roster|1|<team>|..." or "ally|roster|1|<team>|..."
            if (payload.findFirst("ally|") == 0) {
                array<string>@ f = payload.split("|");
                if (f.length() > 3) ai.SetWidgetState("roster." + f[3], line);
            } else {
                ai.SetWidgetState("roster", line);
            }
        } else if (topic == "aggression") {
            ai.SetWidgetState("aggression", line);
        } else {
            ai.PushWidgetEvent(line);
        }
    }
    // Local observation only: one feed for every role using native layouts.
    // Stop all serialization when hidden; renew the lease from the UI so a
    // removed widget cannot leave a permanent background polling workload.
    bool layoutOverlay = false;
    int layoutUntil = -1, layoutFrame = -1;
    int LayoutPassiveSeconds = 15;
    string layoutLast;
    void SetLayoutOverlay(bool on, bool refresh = true)
    {
        const bool starting = on && !layoutOverlay;
        layoutOverlay = on;
        layoutUntil = ai.frame + 45 * SECOND;
        if (!on) { layoutLast = ""; layoutFrame = -1; return; }
        if (starting) { layoutLast = ""; layoutFrame = -1; }
        LayoutTick(starting || refresh);
    }
    void LayoutTick(bool force = false)
    {
        if (layoutOverlay && ai.frame > layoutUntil) {
            layoutOverlay=false; layoutLast=""; layoutFrame=-1;
        }
        // BAR can reject SendSkirmishAIMessage while local AIs and the widget
        // are still healthy. Keep one bounded passive layout snapshot in the
        // state store so blueprints do not remain forever at "awaiting plans".
        const int period=layoutOverlay ? 4 : LayoutPassiveSeconds;
        if (!force && layoutFrame >= 0 && ai.frame - layoutFrame < period * SECOND) return;
        layoutFrame = ai.frame;
        // FRONT switches layout placement off again after planning its eco pad; its registry slots still
        // stand, so FRONT always lists them.
        const bool front = Global::AISettings::Role == AiRole::FRONT;
        string snapshot = (front || aiTerrainMgr.IsLayoutEnabled()) ? aiTerrainMgr.DescribeLayout() : "";
        // FRONT places most of its eco ladder, converters, porc and tactical sites as plain build
        // jobs without a registry slot; list those queued sites too (state i) so the tab shows
        // everything FRONT is trying to take (owner 2026-12-05).
        if (front) snapshot += aiTerrainMgr.DescribeBuildIntents(200);
        if (!force && snapshot == layoutLast) return;
        layoutLast = snapshot;
        // The native store skips an unchanged value, so a forced refresh of the
        // same plan costs no file write.
        SetState("layout", Line("layout", snapshot.length() == 0 ? "none" : snapshot));
    }

    // Unit monitor (tools/widgets/gui_barb_unit_monitor.lua): this AI's groups
    // (battle groups, cohorts, fighter tasks) and one focused unit's memberships, as the
    // state keys "groups" and "unitinfo". Diagnostics only, and only while the
    // widget renews its lease, like the layout overlay: a closed or removed
    // widget stops every serialization within MonitorLeaseSeconds.
    // D-508: records carry activities and factors as codes; "monitorcodes"
    // holds their names (native ActionWhy.h), published once per lease.
    // Cost per refresh: native DescribeGroups, O(lines + cohorts + tasks + members).
    int MonitorSeconds = 2;           // refresh period while leased
    int MonitorSeaPassiveSeconds = 5; // SEA fleet view survives rejected local widget->AI commands
    int MonitorLeaseSeconds = 45;     // a lease not renewed for this long ends
    int MonitorMinTaskMembers = 2;    // fighter tasks with fewer members are not listed as groups
    bool monitor = false;
    int monitorUntil = -1, monitorFrame = -1, monitorUnit = -1;
    void SetMonitor(bool on)
    {
        const bool starting = on && !monitor;
        monitor = on;
        monitorUntil = ai.frame + MonitorLeaseSeconds * SECOND;
        if (!on) {
            monitorUnit = -1; monitorFrame = -1;
            SetState("groups", ""); SetState("unitinfo", "");
            return;
        }
        // D-508: the activity and factor names the records carry as codes,
        // once per lease (the native store skips an unchanged value).
        if (starting) SetState("monitorcodes", Line("monitorcodes", aiMilitaryMgr.DescribeMonitorCodes()));
        MonitorTick(starting);
    }
    void SetMonitorUnit(int unitId)
    {
        monitorUnit = unitId;
        if (!monitor) SetMonitor(true);
        MonitorTick(true);
    }
    void MonitorTick(bool force = false)
    {
        if (monitor && ai.frame > monitorUntil) SetMonitor(false);
        // BAR can reject SendSkirmishAIMessage for a locally running AI after a
        // host/spectator ownership transition. SEA publishes one coarse local
        // task snapshot without a lease so the unit monitor still works; the
        // 5-second cadence bounds this fallback to one bounded group scan.
        const bool passiveSea=!monitor && Global::AISettings::Role==AiRole::SEA;
        if (!monitor && !passiveSea) return;
        const int period=monitor ? MonitorSeconds : MonitorSeaPassiveSeconds;
        if (!force && monitorFrame >= 0 && ai.frame-monitorFrame<period*SECOND) return;
        monitorFrame = ai.frame;
        // The native store skips an unchanged value, so a quiet army writes nothing.
        if (passiveSea) SetState("monitorcodes", Line("monitorcodes", aiMilitaryMgr.DescribeMonitorCodes()));
        string groups=aiMilitaryMgr.DescribeGroups(MonitorMinTaskMembers);
        if (SeaCombat::Active()) groups+="N,"+int(SeaCombat::enemySeenMetal)+";";
        SetState("groups", Line("groups", groups));
        if (monitor) SetState("unitinfo", monitorUnit < 0 ? ""
            : Line("unitinfo", aiMilitaryMgr.DescribeUnitGroups(monitorUnit)));
    }
}
