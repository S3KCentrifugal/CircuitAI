// Owner 2026-12-29: the shared terrain-aware commander retreat goal. Each case
// is a shape seen in the 12 Scylla deaths the kernel was written for.
#include "control/kernel/CommanderRetreatPlan.h"
#include <cassert>
#include <iostream>
using namespace circuit::commander;
namespace {
retreat::Grid Open(int w,int h) { retreat::Grid g; g.w=w; g.h=h; g.cost.assign(size_t(w*h),1.f); return g; }
void Wall(retreat::Grid& g,int x0,int x1,int z) { for(int x=x0;x<=x1;++x) g.cost[size_t(z*g.w+x)]=0.f; }
// No leg of the route touches a closed sector.
bool Walkable(const retreat::Grid& g,Point from,const std::vector<Point>& route) {
    for(const auto& to:route) {
        for(int i=0;i<=200;++i) { const int c=g.Index(from+(to-from)*(i/200.f)); if(c<0 || g.cost[size_t(c)]<=0) return false; }
        from=to;
    }
    return true;
}
}
int main() {
    retreat::Weights w;
    const Point here{2000,2000},home{2000,3800}; // home is down the map
    // Open ground, an enemy up the map: straight home, clear of the gun.
    {
        const auto g=Open(64,64);
        const std::vector<retreat::Gun> guns{{{2000,1700},{},400,1}};
        const auto p=retreat::Choose(g,here,home,guns,{},37,w);
        assert(p.found && p.goal.z>here.z+w.minWalk*.9f && p.gap>0);
        assert(Length(p.goal-home)<Length(here-home));
        assert(p.route.size()==1 && Length(p.route.back()-p.goal)<1.f);
    }
    // A cliff behind the commander whose only near gap is beside the enemy: the
    // straight heading home is no walk at all; the plan goes round the far end.
    {
        auto g=Open(64,64); Wall(g,20,63,33); // open only at x<20 sectors (1280)
        const std::vector<retreat::Gun> guns{{{2500,1900},{},420,1}};
        const auto p=retreat::Choose(g,here,home,guns,{},37,w);
        assert(p.found && Walkable(g,g.Centre(g.Index(here)),p.route));
        for(const auto& c:p.route) assert(c.x<=2100); // never east past the gun
        assert(retreat::Cover(guns,p.goal,0,w)<=.5f && p.gap>0);
    }
    // Allies decide between two equal ways.
    {
        const auto g=Open(64,64); const Point side{2000,2000};
        const std::vector<retreat::Gun> guns{{{2000,1650},{},400,1}};
        const std::vector<retreat::Ally> allies(6,retreat::Ally{{1500,2350},1.f});
        const auto p=retreat::Choose(g,side,{2000,2100},guns,allies,37,w);
        assert(p.found && p.goal.x<side.x && p.allies>=6);
    }
    // Rule 7: a column marching west across the way home. Where it stands now is
    // clear of the short route; where it will be is not.
    {
        const auto g=Open(64,64);
        std::vector<retreat::Gun> guns; for(int i=0;i<6;++i) guns.push_back({{2900.f+i*40,2500},{-90,0},300,1});
        auto still=guns; for(auto& e:still) e.velocity={};
        const auto moving=retreat::Choose(g,here,home,guns,{},37,w);
        const auto standing=retreat::Choose(g,here,home,still,{},37,w);
        assert(standing.found && moving.found);
        assert(moving.goal.x<=standing.goal.x && moving.gap>0);
        assert(retreat::Gap(guns,moving.goal,moving.walk/37,w)>0);
    }
    // Nothing near: a short step back, not a walk all the way home (Dec 29 test
    // games: 1500 elmos and a minute away from the front per fallback).
    {
        const auto p=retreat::Choose(Open(64,64),here,home,{},{},37,w);
        assert(p.found && p.walk>=w.minWalk && p.walk<=w.homeMax+150);
        auto far=w; far.homeMax=1e9f;
        assert(retreat::Choose(Open(64,64),here,home,{},{},37,far).walk>=p.walk);
        // Guns still push it on: the end point is clear of a reach that covers the short step.
        const auto pushed=retreat::Choose(Open(64,64),here,home,{{{here.x,here.z},{},900,1}},{},37,w);
        assert(pushed.found && pushed.gap>0 && pushed.walk>800);
    }
    // Every spot covered: no goal, the caller keeps its own rule.
    assert(!retreat::Choose(Open(64,64),here,home,{{{2000,2000},{},6000,1}},{},37,w).found);
    // Boxed in, off the window, empty window, size mismatch.
    {
        auto g=Open(64,64); for(int x=28;x<=34;++x) { Wall(g,x,x,28); Wall(g,x,x,34); Wall(g,28,28,x); Wall(g,34,34,x); }
        assert(!retreat::Choose(g,here,home,{},{},37,w).found);
        assert(!retreat::Choose(Open(4,4),here,home,{},{},37,w).found);
        assert(!retreat::Choose({},here,home,{},{},37,w).found);
        auto bad=Open(8,8); bad.cost.pop_back(); assert(!retreat::Choose(bad,{100,100},home,{},{},37,w).found);
    }
    // Standing on a sector the area map calls closed still finds a way out.
    { auto g=Open(64,64); g.cost[size_t(g.Index(here))]=0; assert(retreat::Choose(g,here,home,{},{},37,w).found); }
    // Projection is bounded by `lead`; the skirt fades to nothing.
    {
        const retreat::Gun gun{{0,0},{100,0},100,1};
        assert(std::abs(retreat::At(gun,99,w).x-300)<.01f);
        assert(retreat::Cover({gun},{99,0},0,w)==1 && retreat::Cover({gun},{100+w.skirt,0},0,w)==0);
        const float half=retreat::Cover({gun},{100+w.skirt*.5f,0},0,w); assert(half>.2f && half<.3f);
    }
    // Pursuit: a moving gun near or on its way in; a tower or one walking off is none.
    {
        const Point at{0,0};
        const std::vector<retreat::Gun> in{{{900,0},{-100,0},350,1}},off{{{900,0},{100,0},350,1}},tower{{{500,0},{},350,1}};
        assert(!retreat::Closing(in,at,3,w) && retreat::Closing(in,at,6,w) && !retreat::Closing(off,at,6,w));
        assert(retreat::Pursued(off,at,600,3,w) && !retreat::Pursued(off,at,400,3,w) && !retreat::Pursued(tower,at,400,9,w));
    }
    // Pressure: guns with slack less allies near.
    {
        const std::vector<retreat::Gun> guns(5,retreat::Gun{{500,0},{},350,1});
        const std::vector<retreat::Ally> allies{{{100,0},1},{{900,0},1}};
        assert(retreat::Pressure(guns,allies,{0,0},200,700)==4 && retreat::Pressure(guns,allies,{0,0},100,700)==-1);
    }
    std::cout<<"commander_retreat_plan_test ok\n";
}
