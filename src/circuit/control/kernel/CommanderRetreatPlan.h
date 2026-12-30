#pragma once
// Owner 2026-12-29 (Scylla: 12 early commander deaths): one terrain-aware goal
// for every commander retreat. Before, five retreat owners each took one of
// eight straight headings; on a cliff map the engine's real walk then led back
// past the enemy, and the owners replaced each other's goals every second.
//
// The planner prices the real walk: a bounded Dijkstra over the terrain sectors
// round the commander, each step made dearer by the enemy guns that will cover
// it WHEN THE COMMANDER GETS THERE. Guns move at their observed velocity, so a
// route across the front of an advancing column costs what it will cost, not
// what it looks like now. The end point is cheap to walk to, closer to home,
// among allies and outside every known gun.
//
// Pure geometry: no engine calls, no state. The caller owns observation,
// passability and cadence. O(C log C + C*G) for C sectors inside `search`
// (<=3,300 at 64 elmos and 1,800) and G guns (local observation, tens), run at
// most once a second and only while a commander retreats. Regression:
// commander_retreat_plan_test.
#include "control/kernel/CommanderCombat.h"
#include <functional>
#include <queue>

namespace circuit::commander::retreat {
struct Gun { Point pos,velocity; float range=0,weight=1; };   // range: reach to the commander's edge
struct Ally { Point pos; float weight=1; };                    // armed ally; a turret weighs more
struct Weights {
    float home=1.5f;        // per elmo nearer home, counted for the first homeMax only
    float homeMax=450;      // beyond it home is no reason to walk on: only guns and allies are
    float ally=60;          // per ally within allyRadius of the end point, at most allyMax
    float allyRadius=450,allyMax=10;
    float danger=2;         // extra cost of a step per gun covering it
    float search=1800;      // sectors farther than this are not considered
    float minWalk=350;      // a shorter walk is no retreat
    float clearance=250;    // wanted gap between the end point and the nearest reach
    float clearanceWeight=1.5f;
    float lead=3;           // seconds of enemy movement projected ahead, at most
    float settle=3;         // the end point stays clear this long after arrival
    float skirt=200;        // elmos outside a reach that still cost a share of `danger`
};
// Window of terrain sectors. cost: <=0 impassable, else a walking multiplier.
struct Grid {
    float cell=64; int x0=0,z0=0,w=0,h=0; std::vector<float> cost;
    bool In(int x,int z) const { return x>=0 && z>=0 && x<w && z<h; }
    bool Open(int x,int z) const { return In(x,z) && cost[z*w+x]>0; }
    Point Centre(int i) const { return {(x0+i%w+.5f)*cell,(z0+i/w+.5f)*cell}; }
    int Index(Point p) const {
        const int x=int(std::floor(p.x/cell))-x0,z=int(std::floor(p.z/cell))-z0;
        return In(x,z)?z*w+x:-1;
    }
};
struct Plan {
    bool found=false;
    Point goal;
    std::vector<Point> route;   // corners to walk, the goal last
    float walk=0;               // elmos along the route
    float danger=0;             // gun-elmos: guns covering each step x its length
    float allies=0,gap=0;
};
inline Point At(const Gun& g,float seconds,const Weights& w) {
    return g.pos+g.velocity*std::clamp(seconds,0.f,std::max(0.f,w.lead));
}
// Guns covering p after `seconds`; a skirt outside the reach counts in part.
inline float Cover(const std::vector<Gun>& guns,Point p,float seconds,const Weights& w) {
    float sum=0;
    for(const auto& g:guns) {
        const float gap=Length(p-At(g,seconds,w))-g.range;
        if(gap<=0) sum+=g.weight;
        else if(gap<w.skirt) sum+=g.weight*.5f*(1.f-gap/w.skirt);
    }
    return sum;
}
// Smallest gap between p and any reach from arrival until `settle` later.
inline float Gap(const std::vector<Gun>& guns,Point p,float arrival,const Weights& w) {
    float gap=1e9f;
    for(const auto& g:guns) {
        const Point a=At(g,arrival,w),b=a+g.velocity*std::max(0.f,w.settle);
        const Point d=b-a; const float square=Dot(d,d);
        const float t=square>0?std::clamp(Dot(p-a,d)/square,0.f,1.f):0.f;
        gap=std::min(gap,Length(p-(a+d*t))-g.range);
    }
    return gap;
}
inline Plan Choose(const Grid& grid,Point here,Point home,const std::vector<Gun>& guns,
        const std::vector<Ally>& allies,float speed,const Weights& w) {
    Plan plan;
    const int total=grid.w*grid.h;
    if(total<=0 || int(grid.cost.size())!=total) return plan;
    int start=grid.Index(here);
    if(start<0) return plan;
    if(grid.cost[start]<=0) {
        // Standing on a sector the area map calls closed: enter at the nearest open one.
        int best=-1; float bestD=1e30f; const int sx=start%grid.w,sz=start/grid.w;
        for(int dz=-2;dz<=2;++dz) for(int dx=-2;dx<=2;++dx) if(grid.Open(sx+dx,sz+dz)) {
            const int i=(sz+dz)*grid.w+sx+dx; const float d=Length(grid.Centre(i)-here);
            if(d<bestD) { bestD=d; best=i; }
        }
        if(best<0) return plan;
        start=best;
    }
    speed=std::max(1.f,speed);
    std::vector<float> cost(total,1e30f),walk(total,0),danger(total,0); std::vector<int> prev(total,-1);
    std::vector<char> done(total,0);
    using Node=std::pair<float,int>;
    std::priority_queue<Node,std::vector<Node>,std::greater<Node>> open;
    cost[start]=0; open.push({0,start});
    const float homeHere=Length(here-home);
    float bestScore=1e30f; int best=-1;
    while(!open.empty()) {
        const auto [c,i]=open.top(); open.pop();
        if(done[i]) continue;
        done[i]=1;
        const Point p=grid.Centre(i);
        if(walk[i]>=w.minWalk) {
            const float gap=Gap(guns,p,walk[i]/speed,w);
            if(gap>0) {
                float support=0;
                for(const auto& a:allies) if(Length(a.pos-p)<w.allyRadius) support+=a.weight;
                const float score=c-w.ally*std::min(support,w.allyMax)-w.home*std::min(homeHere-Length(p-home),w.homeMax)
                    +std::max(0.f,w.clearance-gap)*w.clearanceWeight;
                if(score<bestScore) { bestScore=score; best=i; plan.allies=support; plan.gap=gap; }
            }
        }
        const int x=i%grid.w,z=i/grid.w;
        for(int dz=-1;dz<=1;++dz) for(int dx=-1;dx<=1;++dx) {
            if((!dx && !dz) || !grid.Open(x+dx,z+dz)) continue;
            // No corner cutting past a cliff.
            if(dx && dz && (!grid.Open(x+dx,z) || !grid.Open(x,z+dz))) continue;
            const int n=(z+dz)*grid.w+x+dx;
            if(done[n]) continue;
            const Point q=grid.Centre(n);
            if(Length(q-here)>w.search) continue;
            const float length=grid.cell*(dx && dz?1.41421356f:1.f);
            const float cover=Cover(guns,q,(walk[i]+length)/speed,w);
            const float next=c+length*(grid.cost[n]+w.danger*cover);
            if(next<cost[n]) {
                cost[n]=next; walk[n]=walk[i]+length; danger[n]=danger[i]+length*cover; prev[n]=i; open.push({next,n});
            }
        }
    }
    if(best<0) return plan;
    plan.found=true; plan.goal=grid.Centre(best); plan.walk=walk[best]; plan.danger=danger[best];
    // The engine walks the shortest way between two orders, guns or not: give
    // it the corners. A leg is straightened only where it is open all the way
    // and no more covered than the steps it replaces.
    std::vector<int> cells;
    for(int i=best;i>=0;i=prev[i]) cells.push_back(i);
    std::reverse(cells.begin(),cells.end());
    size_t from=0;
    while(from+1<cells.size()) {
        size_t to=from+1;
        for(size_t k=from+2;k<cells.size();++k) {
            const Point a=grid.Centre(cells[from]),b=grid.Centre(cells[k]);
            const float length=Length(b-a); const int n=std::max(1,int(std::ceil(length/(grid.cell*.5f))));
            float covered=0; bool clear=true; int last=cells[from];
            for(int s=1;s<=n && clear;++s) {
                const Point p=a+(b-a)*(float(s)/n); const int i=grid.Index(p);
                if(i<0 || grid.cost[i]<=0) { clear=false; break; }
                const int lx=last%grid.w,lz=last/grid.w,ix=i%grid.w,iz=i/grid.w;
                if(lx!=ix && lz!=iz && (!grid.Open(lx,iz) || !grid.Open(ix,lz))) { clear=false; break; }
                last=i; covered+=length/n*Cover(guns,p,(walk[cells[from]]+length*float(s)/n)/speed,w);
            }
            if(clear && covered<=danger[cells[k]]-danger[cells[from]]+grid.cell*.5f) to=k;
            else if(!clear && k>to+12) break;
        }
        plan.route.push_back(grid.Centre(cells[to])); from=to;
    }
    if(plan.route.empty()) plan.route.push_back(plan.goal);
    return plan;
}
// Will a moving gun reach p within `seconds` at its present course?
inline bool Closing(const std::vector<Gun>& guns,Point p,float seconds,Weights w) {
    w.settle=seconds;
    for(const auto& g:guns) if(Length(g.velocity)>5.f && Gap({g},p,0,w)<=0) return true;
    return false;
}
// Is a moving gun still after a commander at `here`: within `slack` of reaching it, or closing?
inline bool Pursued(const std::vector<Gun>& guns,Point here,float slack,float seconds,const Weights& w) {
    for(const auto& g:guns) if(Length(g.velocity)>5.f && Length(g.pos-here)-g.range<slack) return true;
    return Closing(guns,here,seconds,w);
}
// Local odds: guns that reach the commander within `slack`, less armed allies near it.
inline float Pressure(const std::vector<Gun>& guns,const std::vector<Ally>& allies,Point here,float slack,float allyRadius) {
    float sum=0;
    for(const auto& g:guns) if(Length(g.pos-here)<g.range+slack) sum+=g.weight;
    for(const auto& a:allies) if(Length(a.pos-here)<allyRadius) sum-=1;
    return sum;
}
}
