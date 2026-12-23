#include "ShotForecast.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>
static double mx(double a,double b){return a>b?a:b;}
static double mn(double a,double b){return a<b?a:b;}
static double bound(double x,double a,double b){return mx(a,mn(b,x));}
static double clock_u(SFTrend t,double h){
    if(t.rate<1e-8)return h;
    return t.kind?h/(1+t.rate*h):-expm1(-t.rate*h)/t.rate;
}
static void offset(SFTrend t,double h,double *x,double *y){
    double u=clock_u(t,h);*x=t.vx*u+t.ax*u*u;*y=t.vy*u+t.ay*u*u;
}
static void velocity(SFTrend t,double h,double *x,double *y){
    double u=clock_u(t,h),d=t.kind?1/pow(1+t.rate*h,2):exp(-t.rate*h);
    *x=(t.vx+2*t.ax*u)*d;*y=(t.vy+2*t.ay*u)*d;
}
static int rank_trend(const void *a,const void *b){double d=((const SFTrend*)a)->score-((const SFTrend*)b)->score;return d<0?-1:d>0;}
int sf_fit(const SBPoint *p,int count,int width,int height,SFForecast *m){
    if(!m)return 0;memset(m,0,sizeof(*m));
    if(!p||count<5||width<8||height<8)return 0;
    for(int i=0;i<count;i++)if(p[i].frame<0||!isfinite(p[i].x)||!isfinite(p[i].y)||!isfinite(p[i].time)||
        p[i].x<0||p[i].x>=width||p[i].y<0||p[i].y>=height||!isfinite(p[i].minor)||p[i].minor<=0||
        !isfinite(p[i].radius)||p[i].radius<=0||!isfinite(p[i].major)||p[i].major<p[i].minor||
        (i>0&&(p[i].time<=p[i-1].time||p[i].frame<=p[i-1].frame)))return 0;
    SBPoint last=p[count-1];double foot=mx(1,last.minor*.25),windows[]={.18,.32,.5,.8};
    SFTrend candidates[544];int used=0;
    for(int window=0;window<4;window++){
        int start=count-1;while(start>0&&count-start<48&&last.time-p[start-1].time<=windows[window]+1e-8)start--;
        double span=last.time-p[start].time;
        double minimum_span=count-start>=10?.045:.075;
        if(count-start<5||span<minimum_span||hypot(last.x-p[start].x,last.y-p[start].y)<mx(3,foot*2))continue;
        int gap=0;for(int i=start;i<count-1;i++)gap|=p[i+1].time-p[i].time>.20;
        if(gap)continue;
        for(int kind=0;kind<2;kind++)for(int step=0;step<(kind?25:9);step++){
            const double rates[]={0,.25,.5,1,2,3,4,6,8};double rate=kind?step*.90/(24*span):rates[step];
            for(int curved=0;curved<2;curved++){
                if(curved&&(count-start<7||span<.16))continue;
                SFTrend t={kind,rate,0,0,0,0,0};double a=0,b=0,c=1e-9,dx=0,dy=0,ex=0,ey=0,weights=0;
                for(int i=start;i<count-1;i++){
                    double h=p[i].time-last.time,u=clock_u(t,h),wt=exp(h/mx(.08,span*.5));
                    double x=p[i].x-last.x,y=p[i].y-last.y;
                    a+=wt*u*u;b+=wt*u*u*u;c+=wt*pow(u,4);dx+=wt*u*x;dy+=wt*u*y;ex+=wt*u*u*x;ey+=wt*u*u*y;weights+=wt;
                }
                if(a<1e-10)continue;t.vx=dx/a;t.vy=dy/a;
                if(curved&&a*c-b*b>1e-12){
                    t.vx=(dx*c-ex*b)/(a*c-b*b);t.vy=(dy*c-ey*b)/(a*c-b*b);
                    t.ax=(ex*a-dx*b)/(a*c-b*b);t.ay=(ey*a-dy*b)/(a*c-b*b);
                    double v2=t.vx*t.vx+t.vy*t.vy,along=(t.ax*t.vx+t.ay*t.vy)/mx(1,v2);
                    t.ax-=t.vx*along;t.ay-=t.vy*along;
                    double acc=hypot(t.ax,t.ay),cap=sqrt(v2)*.6;
                    if(acc>cap){t.ax*=cap/acc;t.ay*=cap/acc;}
                    t.vx=(dx-t.ax*b)/a;t.vy=(dy-t.ay*b)/a;
                }
                double speed=hypot(t.vx,t.vy),nx=last.x-p[start].x,ny=last.y-p[start].y;
                if(speed<2||(t.vx*nx+t.vy*ny)<.8*speed*hypot(nx,ny))continue;
                double residual=0;
                for(int i=start;i<count-1;i++){
                    double h=p[i].time-last.time,x,y;offset(t,h,&x,&y);
                    residual+=exp(h/mx(.08,span*.5))*(pow(x-(p[i].x-last.x),2)+pow(y-(p[i].y-last.y),2));
                }
                double rms=sqrt(residual/mx(1e-8,weights));if(rms>mx(5,foot*2))continue;
                t.score=rms+.18*foot/mx(.1,span)+.08*foot*rate+.25*foot*hypot(t.ax,t.ay)/speed;
                if(used<544)candidates[used++]=t;
            }
        }
    }
    if(!used)return 0;qsort(candidates,used,sizeof(SFTrend),rank_trend);
    // Near-best explanations of the observed past determine forward disagreement.
    SFTrend best=candidates[0];double allowance=mx(.35,best.score*.15);
    m->trends[m->trend_count++]=best;
    for(int i=1;i<used&&m->trend_count<16;i++)if(candidates[i].score<=best.score+allowance){
        double c,d;offset(candidates[i],.8,&c,&d);
        int duplicate=0;for(int j=0;j<m->trend_count;j++){double x,y;offset(m->trends[j],.8,&x,&y);duplicate|=hypot(x-c,y-d)<.5;}
        if(!duplicate)m->trends[m->trend_count++]=candidates[i];
    }
    m->valid=1;m->width=width;m->height=height;m->origin=last;m->vx=best.vx;m->vy=best.vy;
    m->tau=best.rate>0?1/best.rate:1000;m->noise=mx(foot,best.score*.65);
    m->horizon=1.2;m->limit=bound(hypot(width,height)*.022,12,48);return 1;
}
static int estimate_at(const SFForecast *m,double time,SFEstimate *r,int search){
    if(!r)return 0;memset(r,0,sizeof(*r));r->reason=1;
    if(!m||!m->valid||!isfinite(time)||m->trend_count<1)return 0;
    double h=time-m->origin.time;if(h<0||h>(search?1.8:m->horizon)+1e-8){r->reason=2;return 0;}
    SFTrend best=m->trends[0];double x,y,vx,vy;offset(best,h,&x,&y);velocity(best,h,&vx,&vy);
    double initial=hypot(best.vx,best.vy),speed=hypot(vx,vy),travel=hypot(x,y);
    if(!isfinite(travel)||speed>initial*1.35||(vx*best.vx+vy*best.vy)<initial*speed*.5){r->reason=5;return 0;}
    double spread=0;
    for(int i=1;i<m->trend_count;i++){double a,b;offset(m->trends[i],h,&a,&b);spread=mx(spread,hypot(a-x,b-y));}
    r->uncertainty=m->noise*(1+h/.5)+spread+travel*.08;
    double budget=search?mn(88,m->limit*1.8):m->limit;
    if(r->uncertainty>budget||travel>hypot(m->width,m->height)*(search?.25:.18)){r->reason=3;return 0;}
    r->point=m->origin;r->point.frame=-1;r->point.time=time;r->point.x+=x;r->point.y+=y;
    if(r->point.x<1||r->point.y<1||r->point.x>=m->width-1||r->point.y>=m->height-1){r->reason=4;return 0;}
    r->reason=0;return 1;
}
int sf_at(const SFForecast *m,double time,SFEstimate *r){return estimate_at(m,time,r,0);}
int sf_search_at(const SFForecast *m,double time,SFEstimate *r){return estimate_at(m,time,r,1);}
int sf_match(const SFForecast *m,double time,const SBPoint *p,int count){
    SFEstimate e;if(!p||count<1||!sf_search_at(m,time,&e))return -1;
    double best=1e9,second=1e9;int index=-1;
    for(int i=0;i<count;i++){
        if(p[i].frame<0||!isfinite(p[i].time)||fabs(p[i].time-time)>1e-5||!isfinite(p[i].x)||!isfinite(p[i].y)||!isfinite(p[i].minor)||!isfinite(p[i].major)||
            !isfinite(p[i].radius)||p[i].radius<=0||p[i].minor<=0||p[i].major<p[i].minor||
            p[i].minor>mx(6,m->origin.minor*1.8)||p[i].major>mx(10,m->origin.major*1.7))continue;
        double error=hypot(p[i].x-e.point.x,p[i].y-e.point.y),dx=p[i].x-m->origin.x,dy=p[i].y-m->origin.y;
        if(error>mx(3,e.uncertainty)||(dx*m->vx+dy*m->vy)<-mx(1,m->origin.minor*.6*hypot(m->vx,m->vy)))continue;
        double score=error/mx(1,e.uncertainty)+.06*fabs(log(p[i].minor/mx(1,m->origin.minor)));
        if(score<best){second=best;best=score;index=i;}else if(score<second)second=score;
    }
    return second-best<.15?-1:index;
}
int sf_reanchor(SFForecast *m,const SBPoint *p,int n){
    if(!m||!m->valid||!p||n<3)return 0;
    double dt=p[n-1].time-p[0].time,dx=p[n-1].x-p[0].x,dy=p[n-1].y-p[0].y;
    if(dt<.012||dt>.8)return 0;
    double vx=dx/dt,vy=dy/dt,speed=hypot(vx,vy),elapsed=p[n-1].time-m->origin.time,ox,oy;
    velocity(m->trends[0],elapsed,&ox,&oy);double old=hypot(ox,oy),noise=mx(.8,p[n-1].minor*.25),residual=0;
    int slow=hypot(dx,dy)<=noise*2;
    if(slow&&(n<5||dt<.16))return 0;
    if(hypot(dx,dy)<mx(.75,p[n-1].minor*.15)&&
       !(n>=6&&dt>=.16&&hypot(p[n-1].x-m->origin.x,p[n-1].y-m->origin.y)<mx(3,m->origin.minor*2)))return 0;
    if(old<=0||(!slow&&(vx*ox+vy*oy)<.8*speed*old)||speed>old*2+noise*2/dt||speed<mx(0,old*.15-noise/dt))return 0;
    for(int i=0;i<n;i++){
        if(i>0&&(p[i].time<=p[i-1].time||p[i].frame<=p[i-1].frame))return 0;
        if(sf_match(m,p[i].time,p+i,1)!=0)return 0;
        SFEstimate e;sf_search_at(m,p[i].time,&e);residual+=pow(p[i].x-e.point.x,2)+pow(p[i].y-e.point.y,2);
        double phase=(p[i].time-p[0].time)/dt,lateral=hypot(p[i].x-p[0].x-dx*phase,p[i].y-p[0].y-dy*phase);
        if(lateral>mx(2,noise*1.6))return 0;
        if(i>0){double sx=p[i].x-p[i-1].x,sy=p[i].y-p[i-1].y,step=p[i].time-p[i-1].time;
            if(hypot(sx,sy)>old*step*2+noise*2||(sx*vx+sy*vy)<-noise*speed)return 0;}
    }
    for(int i=0;i<m->trend_count;i++){
        SFTrend *t=m->trends+i;double d=t->kind?1/pow(1+t->rate*elapsed,2):exp(-t->rate*elapsed),a,b;
        velocity(*t,elapsed,&a,&b);t->vx=a*.3+vx*.7;t->vy=b*.3+vy*.7;t->ax*=d*d;t->ay*=d*d;
        if(t->kind)t->rate/=1+t->rate*elapsed;
    }
    m->vx=m->trends[0].vx;m->vy=m->trends[0].vy;m->origin=p[n-1];m->noise=mx(mx(1,m->origin.minor*.25),sqrt(residual/n)*.25);return 1;
}
