#include "../App/ShotForecast.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#define CHECK(x,m) do{if(!(x)){fprintf(stderr,"FAIL forecast %d: %s\n",__LINE__,m);exit(1);}}while(0)
int main(void){
    SBPoint p[32];SFForecast m;SFEstimate e;
    for(int fps=30;fps<=240;fps*=2){
        int n=fps==30?8:fps==60?12:24;
        for(int i=0;i<n;i++)p[i]=(SBPoint){i,i/(double)fps,180+i*40.0/fps,300-i*100.0/fps,2,4,4,0,1};
        CHECK(sf_fit(p,n,640,480,&m),"fit independent of FPS");
        CHECK(sf_at(&m,p[n-1].time,&e)&&e.point.x==p[n-1].x&&e.point.y==p[n-1].y,"exact position at handoff");
        double lastx=p[n-1].x,lasty=p[n-1].y,uncertainty=0;int predicted=0;
        for(int i=1;i<200;i++){
            double time=p[n-1].time+i*0.01;
            if(!sf_at(&m,time,&e))break;
            CHECK(e.point.y<lasty&&e.point.x>lastx,"no downward flip or reversed heading");
            CHECK(e.uncertainty>=uncertainty,"uncertainty grows without observations");
            CHECK(fabs((e.point.x-p[n-1].x)*100+(e.point.y-p[n-1].y)*40)<1e-5,"no artificial curvature");
            lastx=e.point.x;lasty=e.point.y;uncertainty=e.uncertainty;predicted++;
        }
        CHECK(predicted>3&&predicted<=120,"bounded useful horizon, never extended indefinitely");
        CHECK(!sf_at(&m,p[n-1].time+2,&e),"no long-range fabricated flight");
    }
    for(int i=0;i<8;i++)p[i]=(SBPoint){i,i/30.0,100+i*2,220-i*3,2,4,4,0,1};
    CHECK(sf_fit(p,8,640,480,&m),"basic model");
    SBPoint candidates[3];double t=p[7].time+0.05;CHECK(sf_at(&m,t,&e),"short estimate");
    candidates[0]=e.point;
    CHECK(sf_match(&m,t,candidates,1)==-1,"predicted coordinates cannot be reused as image candidates");
    candidates[0].x+=50;candidates[0].frame=10;candidates[1]=e.point;candidates[1].frame=10;
    CHECK(sf_match(&m,t,candidates,2)==1,"reject distant distraction");
    candidates[0]=candidates[1];candidates[0].x+=0.1;
    CHECK(sf_match(&m,t,candidates,2)==-1,"ambiguous candidates are not reacquired");
    SBPoint recovered[3];
    for(int i=0;i<3;i++){CHECK(sf_at(&m,p[7].time+0.05+i/30.0,&e),"candidate within bounded gap");recovered[i]=e.point;recovered[i].frame=10+i;}
    SFForecast stable=m;
    CHECK(sf_reanchor(&m,recovered,3),"three actual consistent moving observations permit reanchor");
    SBPoint zigzag[3];
    for(int i=0;i<3;i++){
        CHECK(sf_at(&stable,p[7].time+0.2+i/30.0,&e),"zigzag test is inside the time limit");
        zigzag[i]=e.point;zigzag[i].frame=20+i;zigzag[i].x+=i==1?4:-4;
    }
    CHECK(!sf_reanchor(&stable,zigzag,3),"spatially close zigzag objects cannot reset uncertainty");
    for(int i=0;i<12;i++){
        double t=i/60.0,integral=0.25*(1-exp(-t/0.25));
        p[i]=(SBPoint){i,t,180+50*integral,300-250*integral,2,4,4,0,1};
    }
    CHECK(sf_fit(p,12,640,480,&m),"fit perspective-like slowing without a false linear-residual rejection");
    double future=p[11].time+0.1,integral=0.25*(1-exp(-future/0.25));
    CHECK(sf_at(&m,future,&e)&&hypot(e.point.x-(180+50*integral),e.point.y-(300-250*integral))<1,"causal holdout on a damped curve");
    SFEstimate original=e;
    for(int i=0;i<12;i++){double x=p[i].x;p[i].x=p[i].y;p[i].y=640-x;}
    CHECK(sf_fit(p,12,480,640,&m)&&sf_at(&m,future,&e),"rotated coordinates fit");
    CHECK(hypot(e.point.x-original.point.y,e.point.y-(640-original.point.x))<0.001,"rotation cannot turn a forecast into a fall");
    for(int i=0;i<12;i++){
        double t=i/30.0,u=t/(1+4*t);
        p[i]=(SBPoint){i,t,900+100*u,800-900*u,2,4,4,0,1};
    }
    CHECK(sf_fit(p,12,1920,1080,&m),"rapid perspective deceleration fits a rational model");
    future=p[11].time+.5;double u=future/(1+4*future);
    CHECK(sf_at(&m,future,&e)&&hypot(e.point.x-(900+100*u),e.point.y-(800-900*u))<5,
          "half-second held-out perspective forecast remains close to the actual trajectory");
    m.horizon=.2;
    CHECK(!sf_at(&m,p[11].time+.3,&e)&&sf_search_at(&m,p[11].time+.3,&e),"search continues after the visible forecast limit");
    CHECK(!sf_search_at(&m,p[11].time+2,&e),"search has its own finite limit");
    for(int i=0;i<8;i++)p[i]=(SBPoint){i*3,i*.1,200+i,300-i,2,4,4,0,1};
    CHECK(sf_fit(p,8,640,480,&m),"sparse image detections do not require five points in 0.32 seconds");
    for(int i=0;i<18;i++)p[i]=(SBPoint){i,i/240.0,240-i*7,190-i*3,4,8,8,0,1};
    CHECK(sf_fit(p,18,320,240,&m)&&sf_at(&m,p[17].time+1.0/240,&e),"dense 240fps image evidence supports a short observed time span");
    for(int i=0;i<8;i++)p[i].x=100,p[i].y=100;
    CHECK(!sf_fit(p,8,640,480,&m),"stationary dots do not seed a trajectory");
    p[3].time=p[2].time;CHECK(!sf_fit(p,8,640,480,&m),"duplicate time rejected");
    CHECK(!sf_fit(NULL,0,640,480,&m),"no observations no forecast");
    puts("PASS: continuous handoff, no sudden fall/bend, 30-240fps, uncertainty termination, candidate ambiguity and reanchor");return 0;
}
