"""Run the real unit monitor widget in Lua 5.1 with a stub team link hub.

Input: one "groups" payload whose battlegroup line is asserted byte for byte by
tests/squad_record_test.cpp. Run: python3 tests/unit_monitor_widget_test.py
"""
from pathlib import Path
import unittest
from lupa.lua51 import LuaRuntime

ROOT = Path(__file__).resolve().parents[1]
BRUSH = 'S,12,Brush Guard,brush_guard,brush,pulling_back,none,1,0,0x1a,77,100,200,900,800,1500,0,-0.26,300,450,95,1:2:3,;'
ESCORT = 'S,3,bot artillery escort 1,t2_rocket_escort,escort,gathering,none,0,0,-,-1,-1,-1,-1,-1,0,0,0.00,0,0,0,9,20:21;'
PROBE = 'S,14,Probe,lane_caution,battle,advance,advance,1,0,0x2b,-1,5,5,50,50,90,0,0.00,0,0,8,30,;'
COHORT = 'C,5,advance,travel,10,10,50,0,-1,0,0,0,100,50,1.00,-1,40:41,-1,0,0;'
OWN_ROUTE = 'T,0x1a,route,-1,100,200,50,1:2:3,attacking,task_destination,-1,moving,holding,0;'
OTHER_ROUTE = 'T,0x3c,route,-1,7,7,50,50:51,attacking,task_destination,-1,moving,holding,0;'

STUBS = '''
widget={}; WG={}; GL={LINES=1,LEQUAL=2,SRC_ALPHA=3,ONE=4,ONE_MINUS_SRC_ALPHA=5}
texts={}; actions={}; vertices=0; selected={}
UnitDefs={[1]={name="u",humanName="Unit"}}
gl=setmetatable({BeginEnd=function(_,fn) fn() end,Vertex=function() vertices=vertices+1 end},{__index=function() return function() end end})
local clock=0
Spring=setmetatable({
  GetViewGeometry=function() return 1920,1080 end, GetGameFrame=function() return 330 end,
  GetTimer=function() clock=clock+10; return clock end, DiffTimers=function(a,b) return a-b end,
  GetSelectedUnits=function() return selected end, GetUnitTeam=function() return 8 end,
  GetUnitDefID=function() return 1 end, GetUnitPosition=function(id) return id*10,0,id*10 end,
  GetUnitHealth=function() return 50,100 end, GetUnitRadius=function() return 20 end,
  GetGroundHeight=function() return 0 end, WorldToScreenCoords=function() return 10,10,0 end,
  IsUnitVisible=function() return true end, SelectUnitArray=function(ids) chosen=ids end,
},{__index=function() return function() end end})
local P={hoverKey=nil}
function P.px(n) return n end
function P.text(_,s) texts[#texts+1]=s end
function P.textWidth(_,s,size) return #s*size*.5 end
function P.fitText(_,s) return s end
function P.register(_,_,_,_,id,action) actions[id]=action end
function P.chip(x,_,_,label,id,action) texts[#texts+1]=label; actions[id]=action; return x+30 end
function P.labelButton(_,_,_,_,_,_,id,action) actions[id]=action end
for _,k in ipairs{"inside","roundRect","outlineRect","icon","stateLayer","divider","iconButton"} do P[k]=function() end end
function P.Fonts() return 1,1 end
function P.SetConfig() end
P.IsOpen=function() return true end
WG.barb={version=1,MayCommand=function() return true end,
  Teams=function() return {{id=8,name="AI",hosted=true,color={1,1,1,1},role="FRONT"}} end,
  Value=function() return nil end, Lease=function() return true end, Release=function() end,
  Send=function() return true end, OnMessage=function(_,fn) deliver=fn end,
  NewPanel=function(def) panelDef=def; P.SetOpen=function(v) def.onOpen(v) end; P.open=true; return P end}
function draw() texts={}; actions={}; panelDef.draw(P,0,344,680,0); return table.concat(texts,"\\n") end
'''


class UnitMonitorWidgetTest(unittest.TestCase):
    def setUp(self):
        self.lua = LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(STUBS)
        source = (ROOT / 'tools/widgets/gui_barb_unit_monitor.lua').read_text(encoding='utf-8')
        self.lua.execute(source)
        self.g = self.lua.globals()
        self.lua.execute('widget:Update(); panelDef.onOpen(true); widget:Update()')

    def show(self, *records):
        self.g.deliver(8, 'barb|groups|8|1|2;300;' + ''.join(records), 'groups')
        return self.g.draw().split('\n')

    def click(self, action):
        self.assertIsNotNone(self.g.actions[action], action)
        self.g.actions[action]()
        return self.g.draw().split('\n')

    def test_named_rows_replace_their_own_route_row(self):
        shown = self.show(BRUSH, ESCORT, COHORT, OWN_ROUTE, OTHER_ROUTE)
        for label in ('Brush Guard', 'Bot artillery escort 1', 'pulling back', 'gathering', 'Cohort 5'):
            self.assertIn(label, shown)
        self.assertEqual(shown.count('Task · route'), 1)
        self.assertIn('Named 2', shown)
        self.assertIn('Tasks 1', shown)
        self.assertLess(shown.index('Brush Guard'), shown.index('Cohort 5'))

    def test_probe_only_under_named(self):
        shown = self.show(BRUSH, PROBE)
        self.assertNotIn('Probe', shown)
        self.assertIn('All 1', shown)
        self.assertIn('Named 2', shown)
        self.assertIn('Probe', self.click('filter:named'))

    def test_same_name_gets_the_log_id(self):
        shown = self.show(BRUSH, BRUSH.replace('S,12,', 'S,15,').replace('0x1a', '0x9'))
        self.assertIn('Brush Guard #12', shown)
        self.assertIn('Brush Guard #15', shown)

    def test_details_map_and_selection(self):
        self.show(BRUSH, OWN_ROUTE)
        shown = self.click('row:S12')
        for value in ('pulling back', '1:35', '1500', 'killed 300, lost 450', '#77', '900, 800', 'squad=12', 'brush_guard',
                      'Battlegroup: sweeps an enemy push off our side'):
            self.assertIn(value, shown)
        self.g.actions['selectunits']()
        self.assertEqual(list(self.g.chosen.values()), [1, 2, 3])
        self.lua.execute('vertices=0; widget:DrawWorld()')
        self.assertEqual(self.g.vertices, 3 * 2 + 2)   # a spoke per member and the line to the goal

    def test_selected_unit_card_names_its_battlegroup(self):
        self.lua.execute('selected={2}; widget:SelectionChanged()')
        shown = self.show(BRUSH, OWN_ROUTE)
        self.assertEqual(shown.count('Brush Guard'), 2)   # the card's chip and the list row

    def test_older_ai_without_named_records(self):
        shown = self.show(COHORT, OWN_ROUTE)
        self.assertIn('Task · route', shown)
        self.assertIn('Named 0', shown)


if __name__ == '__main__':
    unittest.main()
