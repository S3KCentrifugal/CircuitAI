"""Does the lolcannon's crater check work on kills that leave no debris? (owner 2026-12-31)

Carrot Mountains v2.0. Team 1 (SMRTBARb) builds, with its own advanced constructor
aircraft on real vents: the three factions' advanced geothermals, two Ramparts, two
Cerberuses. Team 0 (SMRTBARb) is given a Ragnarok; cameras show the sites for 13 s
and go; then the gun is powered and kills them out of sight.
A living energy storage has its ring dented one point at a time out of sight: it
must not be marked before it dies ('storage' in the result).
Later a new plant goes up on one dead site and is scouted: a target again.
--mode after: the gun stands while the sites are scouted; before: it is built once
the sites are dark again. Truth (deaths, debris, ground) is the observer's
(widgets/lolcannon_geokill_fixture.lua, a full-view spectator); the AI's is its TIER lines.
Stage here, launch with BAR/scripts/headless-slot.ps1, then --analyse-only.
"""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
MAP = 'Carrot Mountains v2.0'
GUN_START, FOE_START = (9657, 270), (11991, 11816)
# constructor -> (plant when it starts west of its vent, plant when east); the widget places them (vents move every game)
PLANTS = {'armaca': ('armageo', 'armageo'), 'coraca': ('corageo', 'corbhmth'), 'legaca': ('legageo', 'legrampart')}


def patch(path, old, new):
    s = path.read_text(encoding='utf-8')
    assert s.count(old) == 1, (path, old, s.count(old))
    path.write_text(s.replace(old, new), encoding='utf-8', newline='\n')


def prepare(a):
    d = a.dir.resolve()
    d.mkdir(parents=True, exist_ok=True)
    starts = d/'fixture-starts.as'
    starts.write_text(''.join(f'StartSpot(AIFloat3({x},0,{z}), AiRole::TECH, false),\n' for x, z in (GUN_START, FOE_START)))
    widget = d/'lolcannon_geokill_fixture.lua'
    src = (HERE/'widgets/lolcannon_geokill_fixture.lua').read_text()
    assert src.count('local MODE = "after"') == 1
    widget.write_text(src.replace('local MODE = "after"', f'local MODE = "{a.mode}"'))
    subprocess.run([sys.executable, str(HERE/'playtest.py'), 'stage', '--dir', str(d), '--dll', str(a.dll), '--data', str(ROOT/'data'),
        '--engine', a.engine, '--map', MAP, '--map-file', str(starts), '--role', 'TECH', '--roles', 'TECH', '--side', 'armada',
        '--others', 'none', '--bonus', '50', '--modoption', 'experimentalextraunits=1', '--modoption', 'experimentallegionfaction=1',
        '--modoption', 'allowunitcontrolwidgets=1', '--modoption', 'allowuserwidgets=1', '--modoption', 'deathmode=neverend',
        '--modoption', 'startmetal=10000', '--modoption', 'startenergy=10000', '--modoption', 'startmetalstorage=20000',
        '--modoption', 'startenergystorage=20000', '--modoption', 'multiplier_buildpower=5', '--speed', '10', '--minutes', str(a.minutes), '--headless',
        '--ai-option', 'profile=experimental_balanced', '--extra-widget', str(widget)], check=True)
    src = d/'AI/Skirmish/BARbTest/test/script/src'
    patch(src/'setup.as', 'Global::AISettings::Role = derivedRole;', 'derivedRole = AiRole::TECH; Global::AISettings::Role = derivedRole; // geo-kill fixture')
    patch(src/'roles/tech/tech.as', 'void Tech_EconomyUpdate()\n\t{', 'void Tech_EconomyUpdate()\n\t{\n        if (ai.teamId >= 0) return; // geo-kill fixture\n')
    table = ''.join(f'    if (n == "{con}") return west ? "{w}" : "{e}";\n' for con, (w, e) in PLANTS.items())
    path = src/'manager/builder.as'
    s = path.read_text(encoding='utf-8')
    pos = s.index('{', s.index('IUnitTask@ AiMakeTask(CCircuitUnit@ u)')) + 1
    s = s[:pos] + '\n        if (ai.teamId >= 0) return GeoKillFixture::Task(u); // geo-kill fixture\n' + s[pos:]
    s += '''
namespace GeoKillFixture {
array<int> seen; array<string> plants;
string PlantOf(const string& in n, bool west) {
''' + table + '''    return "";
}
// team 1's advanced construction aircraft build their nearest listed vent, then go; every other builder waits
IUnitTask@ Task(CCircuitUnit@ u) {
    if (u is null) return null;
    const string n = u.circuitDef.GetName();
    if (ai.teamId != 1 || PlantOf(n, true).length() == 0) return aiBuilderMgr.Enqueue(TaskB::Wait(3*SECOND));
    const AIFloat3 from = u.GetPos(ai.frame);
    int spot = -1; float best = 1e20f;
    for (int i = 0; i < ai.GetGeoSpotCount(); ++i) {
        const float q = MapHelpers::SqDist(from, ai.GetGeoSpot(i));
        if (q < best) { best = q; spot = i; }
    }
    if (seen.find(u.id) < 0) {
        seen.insertLast(u.id);
        plants.insertLast(PlantOf(n, spot >= 0 && from.x < ai.GetGeoSpot(spot).x));
        GenericHelpers::LogUtil("[GeoKill] " + n + " " + u.id + " at " + int(from.x) + "," + int(from.z) + " takes vent " + spot + " of " + ai.GetGeoSpotCount()
            + (spot < 0 ? "" : " at " + int(ai.GetGeoSpot(spot).x) + "," + int(ai.GetGeoSpot(spot).z)), 1);
    }
    if (spot < 0) return aiBuilderMgr.Enqueue(TaskB::Wait(3*SECOND));
    CCircuitDef@ def = ai.GetCircuitDef(plants[seen.find(u.id)]);
    const int state = aiEconomyMgr.GeoFortifyState(u, def, spot, 1e9f);
    if (state == ForwardGeo::BUILT) { u.SelfDestruct(true); return aiBuilderMgr.Enqueue(TaskB::Wait(30*SECOND)); }
    IUnitTask@ t = aiEconomyMgr.EnqueueFortifiedGeo(u, def, spot, 1e9f);
    if (t is null) {
        if (state == ForwardGeo::BUILT + 3 || state == ForwardGeo::BUILT + 6) return aiBuilderMgr.Enqueue(TaskB::Wait(2*SECOND)); // busy, or its one allowed (corageo limit 1) is up: another builds it
        GenericHelpers::LogUtil("[GeoKill] " + n + " " + u.id + " waits: vent " + spot + " " + def.GetName() + " state " + state, 1);
        return aiBuilderMgr.Enqueue(TaskB::Wait(2*SECOND));
    }
    return t;
}
}
'''
    path.write_text(s, encoding='utf-8', newline='\n')
    (d/'geokill-fixture.json').write_text(json.dumps({'mode': a.mode, 'dll': str(a.dll), 'plants': PLANTS}, indent=2))


def analyse(d):
    t = (d/'infolog.txt').read_text(errors='replace')
    out = {}
    for tag, uid, name, x, z, f in re.findall(r'\[GeoKill\] BUILT (\S+) unit=(\d+) def=(\w+) x=(\d+) z=(\d+) frame=(\d+)', t):
        u = re.escape(uid)
        died = re.search(rf'DIED {tag} unit={u} .*frame=(\d+) by=(\w+)', t)
        death = int(died.group(1)) if died else None
        targeted = [(int(a), int(b)) for a, b in re.findall(rf'TIER: team=0 frame=(\d+) armvulc\(\d+\): tier (\d+) {name}\({u}\)', t)]
        marks = [(int(a), b) for a, b in re.findall(rf'(?:TIER: team|CRATER: allyteam)=0 frame=(\d+) (?:armvulc\S+ )?{name}\({u}\) at \S+ (likely killed with it|likely killed|gone from the ro\w+|gone from the records|struck off)', t)]
        # frames the gun's order stayed on the dead image: from the death (or a later pick) to its next pick
        picks = [(int(a), b) for a, b in re.findall(r'TIER: team=0 frame=(\d+) armvulc\(\d+\): tier \d+ \w+\((\d+)\)', t)]
        holds = [int(h) for h in re.findall(r'TIER: team=0 frame=(\d+) \S+ no roster target in range', t)]
        waste = 0
        end = int((re.findall(r'\[GeoKill\] cameras up again frame=(\d+)', t) or [0])[0]) or int(re.findall(r'\[f=(\d+)\]', t)[-1])
        for i, (a, b) in enumerate(picks):
            stop = picks[i+1][0] if i + 1 < len(picks) else end
            stop = min([stop] + [h for h in holds if h > a])   # it held fire
            if b == uid and death is not None:
                waste += max(0, stop - max(a, death))
        out[tag] = {'def': name, 'unit': int(uid), 'died': death, 'by': died.group(2) if died else None,
            'debris': re.findall(rf'DEBRIS-REAL {tag} (\w+)', t), 'marks': marks,
            'mark_delay_s': round((marks[0][0] - death)/30, 1) if marks and death else None,
            'false_mark': bool(marks and (death is None or marks[0][0] < death)),
            'targeted': targeted, 'seconds_on_dead_image': round(waste/30, 1),
            'ground': re.findall(rf'SINK {tag} (.*)', t),
            'partial': re.findall(rf'{name}\({u}\) at \S+ out of sight: (\d of 8)', t)}
    st = re.search(r'\[GeoKill\] STORE unit=(\d+)', t)
    store = None
    if st:
        u = st.group(1)
        died = re.search(r'STORE-DIED frame=(\d+) by=(\w+)', t)
        marks = [int(a) for a in re.findall(rf'CRATER: allyteam=0 frame=(\d+) corestor\({u}\) at \S+ (?:likely killed|gone from the records)', t)]
        store = {'unit': int(u), 'died': int(died.group(1)) if died else None, 'marks': marks,
            'false_mark': bool(marks and (not died or marks[0] < int(died.group(1)))),
            'dents': re.findall(r'STORE-DENT (.*)', t),
            'lines': re.findall(rf'CRATER: allyteam=0 frame=(\d+ corestor\({u}\).*)', t),
            'targeted': [int(a) for a in re.findall(rf'TIER: team=0 frame=(\d+) armvulc\(\d+\): tier \d+ corestor\({u}\)', t)]}
    return {'storage': store, 'watching': sorted(set(re.findall(r'allyteam=0 frame=(\d+) watching (\w+)\(', t))), 'sites': out,
            'holds': [int(x) for x in re.findall(r'TIER: team=0 frame=(\d+) \S+ no roster target in range', t)],
            'errors': re.findall(r'.*(?:: ERR\s+:|SCRIPT CRASH|Lib exception).*', t)[:5]}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--dir', type=Path, required=True)
    p.add_argument('--dll', type=Path)
    p.add_argument('--mode', choices=('after', 'before'), default='after')
    p.add_argument('--minutes', type=int, default=19)
    p.add_argument('--engine', default='recoil_2026.09.03')
    p.add_argument('--analyse-only', action='store_true')
    a = p.parse_args()
    if a.analyse_only:
        r = analyse(a.dir.resolve())
        (a.dir/'geokill-result.json').write_text(json.dumps(r, indent=2))
        print(json.dumps(r, indent=1))
    else:
        prepare(a)


if __name__ == '__main__':
    main()
