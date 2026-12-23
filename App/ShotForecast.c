#include "ShotForecast.h"
#include <math.h>
#include <string.h>
static double mx(double a,double b){return a>b?a:b;}
static double mn(double a,double b){return a<b?a:b;}
static double bound(double x,double a,double b){return mx(a,mn(b,x));}
int sf_fit(const SBPoint *p,int count,int width,int height,SFForecast *m){
    if(!m)return 0;memset(m,0,sizeof(*m));
    if(!p||count<5||width<8||height<8)return 0;
    for(int i=0;i<count;i++)if(p[i].frame<0||!isfinite(p[i].x)||!isfinite(p[i].y)||!isfinite(p[i].time)||
        p[i].x<0||p[i].x>=width||p[i].y<0||p[i].y>=height||!isfinite(p[i].minor)||p[i].minor<=0||
        !isfinite(p[i].radius)||p[i].radius<=0||!isfinite(p[i].major)||p[i].major<p[i].minor||
        (i>0&&(p[i].time<=p[i-1].time||p[i].frame<=p[i-1].frame)))return 0;
    SBPoint last=p[count-1];int start=count-1;
    while(start>0&&count-start<24&&last.time-p[start-1].time<=0.32)start--;
    if(count-start<5||last.time-p[start].time<0.045)return 0;
    double sx=0,sy=0,den=0,weight=1;
    for(int i=count-2;i>=start;i--){
        double dt=p[i].time-last.time;
        if(p[i+1].time-p[i].time>0.12)return 0;
        sx+=weight*dt*(p[i].x-last.x);sy+=weight*dt*(p[i].y-last.y);den+=weight*dt*dt;weight*=0.75;
    }
    if(den<1e-10)return 0;
    double span=last.time-p[count-3].time;
    if(span<1e-5)return 0;
    double vx=0.75*(last.x-p[count-3].x)/span+0.25*sx/den;
    double vy=0.75*(last.y-p[count-3].y)/span+0.25*sy/den;
    double speed=hypot(vx,vy),footprint=mx(1.2,last.minor*0.3);
    if(!isfinite(speed)||speed<2||hypot(last.x-p[start].x,last.y-p[start].y)<mx(3,footprint*2))return 0;
    double totalx=last.x-p[start].x,totaly=last.y-p[start].y;
    if((vx*totalx+vy*totaly)/(speed*hypot(totalx,totaly))<0.9)return 0;
    double residual=0;
    for(int i=start;i<count-1;i++){
        double dt=p[i].time-last.time,dx=p[i+1].x-p[i].x,dy=p[i+1].y-p[i].y,d=hypot(dx,dy);
        if(d>footprint*2&&(dx*vx+dy*vy)/(d*speed)<0.8)return 0;
        residual+=pow(p[i].x-last.x-vx*dt,2)+pow(p[i].y-last.y-vy*dt,2);
    }
    double noise=mx(footprint,sqrt(residual/(count-start-1))*0.5);
    double limit=bound(hypot(width,height)*0.012,8,24);
    if(noise>limit*0.45)return 0;
    double early=hypot(p[start+2].x-p[start].x,p[start+2].y-p[start].y)/(p[start+2].time-p[start].time);
    double recent=hypot(last.x-p[count-3].x,last.y-p[count-3].y)/span,tau=3;
    if(early>0&&recent/early<0.95)tau=bound(-(last.time-p[start].time)*0.65/log(mx(0.05,recent/early)),0.12,1.5);
    m->valid=1;m->width=width;m->height=height;m->origin=last;
    m->vx=vx;m->vy=vy;m->tau=tau;m->noise=noise;m->horizon=0.4;m->limit=limit;
    return 1;
}
int sf_at(const SFForecast *m,double time,SFEstimate *r){
    if(!r)return 0;memset(r,0,sizeof(*r));r->reason=1;
    if(!m||!m->valid||!isfinite(time))return 0;
    double h=time-m->origin.time;if(h<0||h>m->horizon){r->reason=2;return 0;}
    double integral=-m->tau*expm1(-h/m->tau),speed=hypot(m->vx,m->vy);
    r->uncertainty=m->noise*(1+h/0.12)+speed*0.6*h*h;
    if(r->uncertainty>m->limit||speed*integral>hypot(m->width,m->height)*0.08){r->reason=3;return 0;}
    r->point=m->origin;r->point.frame=-1;r->point.time=time;r->point.x+=m->vx*integral;r->point.y+=m->vy*integral;
    if(r->point.x<1||r->point.y<1||r->point.x>=m->width-1||r->point.y>=m->height-1){r->reason=4;return 0;}
    r->reason=0;return 1;
}
int sf_match(const SFForecast *m,double time,const SBPoint *p,int count){
    SFEstimate e;if(!p||count<1||!sf_at(m,time,&e))return -1;
    double best=1e9,second=1e9;int index=-1;
    for(int i=0;i<count;i++){
        if(p[i].frame<0||!isfinite(p[i].time)||fabs(p[i].time-time)>1e-5||!isfinite(p[i].x)||!isfinite(p[i].y)||!isfinite(p[i].minor)||!isfinite(p[i].major)||p[i].minor<=0||p[i].major<p[i].minor||
            p[i].minor>mx(4,m->origin.minor*1.8)||p[i].major>mx(10,m->origin.major*1.7))continue;
        double error=hypot(p[i].x-e.point.x,p[i].y-e.point.y);
        double dx=p[i].x-m->origin.x,dy=p[i].y-m->origin.y;
        if(error>e.uncertainty||(dx*m->vx+dy*m->vy)<0)continue;
        double score=error/mx(1,e.uncertainty)+0.1*fabs(log(p[i].minor/mx(1,m->origin.minor)));
        if(score<best){second=best;best=score;index=i;}else if(score<second)second=score;
    }
    return second-best<0.2?-1:index;
}
int sf_reanchor(SFForecast *m,const SBPoint *p,int n){
    if(!m||!m->valid||!p||n<3)return 0;
    double dt=p[n-1].time-p[0].time,dx=p[n-1].x-p[0].x,dy=p[n-1].y-p[0].y;
    if(dt<0.007||dt>0.16||hypot(dx,dy)<mx(2,p[n-1].minor*0.5))return 0;
    double vx=dx/dt,vy=dy/dt,speed=hypot(vx,vy),old=hypot(m->vx,m->vy);
    if(old<=0||(vx*m->vx+vy*m->vy)/(speed*old)<0.85)return 0;
    for(int i=0;i<n;i++){
        if(i>0&&(p[i].time<=p[i-1].time||p[i].frame<=p[i-1].frame))return 0;
        if(sf_match(m,p[i].time,p+i,1)!=0)return 0;
    }
    double elapsed=p[n-1].time-m->origin.time,decay=exp(-elapsed/m->tau);
    m->vx=vx*0.7+m->vx*decay*0.3;m->vy=vy*0.7+m->vy*decay*0.3;
    m->origin=p[n-1];m->noise=mx(1.2,m->origin.minor*0.3);
    return 1;
}
