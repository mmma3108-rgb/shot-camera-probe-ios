#include "ShotCore.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define SB_BEAMS 8
#define SB_CANDIDATES 48
#define SB_NODES 24000
#define SB_PI 3.14159265358979323846
typedef struct { SBPoint p; double penalty, energy, contrast, selection; } Candidate;
typedef struct { SBPoint point; int previous; } Node;
typedef struct {
    int node, previous, count, misses, departure;
    double cost, rank, first_dx, first_dy;
} Beam;
typedef struct { Beam beam; int candidate; } Proposal;
struct SBTracker {
    int w, h, n, auto_seed, terminal, have_previous, frame;
    uint8_t *reference, *previous, *mask, *body_raw, *body, *background_high, *background_low, *scratch;
    int *queue;
    Node *nodes;
    int node_count, beam_count;
    SBPoint last_candidates[SB_CANDIDATES];
    Beam beams[SB_BEAMS], best, runner;
    int have_best, have_runner, loss_frame, unique_after_loss, stable_count;
    double initial_time, previous_time, last_unique_time, loss_time;
    double hint_x, hint_y, hint_radius, seed_mean, seed_energy, seed_polarity, diagonal;
    double up_x,up_y;
    uint8_t *recovery_previous;
    double recovery_clock;
    SBState state;
};
static double lo(double a, double b) { return a < b ? a : b; }
static double hi(double a, double b) { return a > b ? a : b; }
static double clip(double x, double a, double b) { return hi(a, lo(b, x)); }
static int clampi(int x, int a, int b) { return x < a ? a : x > b ? b : x; }
static double disk(const uint8_t *g, int w, int h, double x, double y, double radius) {
    int r = (int)hi(1, round(radius)), cx = (int)round(x), cy = (int)round(y), count = 0;
    double sum = 0;
    for (int dy = -r; dy <= r; dy++) for (int dx = -r; dx <= r; dx++) {
        int px = cx + dx, py = cy + dy;
        if (dx*dx + dy*dy <= r*r && px >= 0 && px < w && py >= 0 && py < h) { sum += g[py*w+px]; count++; }
    }
    return sum / hi(1, count);
}
static double ring(const uint8_t *g, int w, int h, double x, double y, double radius) {
    double sum = 0;
    for (int i = 0; i < 24; i++) {
        double a = i * SB_PI / 12;
        int px = clampi((int)round(x + cos(a)*radius), 0, w-1);
        int py = clampi((int)round(y + sin(a)*radius), 0, h-1);
        sum += g[py*w+px];
    }
    return sum / 24;
}
static int compare_double(const void *a, const void *b) { double d=*(const double*)a-*(const double*)b; return (d>0)-(d<0); }
static int compare_candidate(const void *a, const void *b) {
    const Candidate *x=a,*y=b;double d=x->selection-y->selection;
    if(d!=0)return (d>0)-(d<0);d=x->p.y-y->p.y;if(d!=0)return (d>0)-(d<0);d=x->p.x-y->p.x;return (d>0)-(d<0);
}
static int compare_proposal(const void *a, const void *b) {
    const Proposal *x=a,*y=b;double d=x->beam.rank-y->beam.rank;
    if(d!=0)return (d>0)-(d<0);if(x->candidate!=y->candidate)return (x->candidate>y->candidate)-(x->candidate<y->candidate);
    return (x->beam.node>y->beam.node)-(x->beam.node<y->beam.node);
}

int sb_locate_seed(const uint8_t *g, int w, int h, double x, double y, double hint, SBPoint *out) {
    if (!g || !out || w < 8 || h < 8 || !isfinite(x) || !isfinite(y) || !isfinite(hint) || x<0 || x>=w || y<0 || y>=h || hint<=0 || hint>hi(w,h)) return 0;
    int reach=(int)clip(hi(14, hint*2),14,48);
    int x0=clampi((int)x-reach,0,w-1), x1=clampi((int)x+reach,0,w-1);
    int y0=clampi((int)y-reach,0,h-1), y1=clampi((int)y+reach,0,h-1);
    if(x0>=x1 || y0>=y1) return 0;
    int rw=x1-x0+1, rh=y1-y0+1, n=rw*rh, histogram[256]={0};
    int *queue=malloc((size_t)n*sizeof(int)); uint8_t *mask=malloc((size_t)n);
    if(!queue || !mask) { free(queue); free(mask); return 0; }
    int peak=0;
    for(int j=y0;j<=y1;j++) for(int i=x0;i<=x1;i++) {
        int value=g[j*w+i]; histogram[value]++;
        if(hypot(i-x,j-y)<=hi(8,lo(25,hint*1.25))) peak=(int)hi(peak,value);
    }
    int median=0, total=0;
    for(;median<255;median++) { total+=histogram[median]; if(total>=n/2)break; }
    double best=-1; SBPoint chosen={0};
    for(int pass=0;pass<2;pass++) {
        double threshold=median+hi(4,(peak-median)*(pass==0?0.40:0.65));
        for(int j=0;j<rh;j++) for(int i=0;i<rw;i++) mask[j*rw+i]=g[(j+y0)*w+i+x0]>=threshold;
        for(int start=0;start<n;start++) if(mask[start]) {
            int head=0, count=1, minx=rw,maxx=0,miny=rh,maxy=0; double sx=0,sy=0;
            queue[0]=start; mask[start]=0;
            while(head<count) {
                int p=queue[head++], px=p%rw, py=p/rw; sx+=px;sy+=py;
                minx=clampi(minx,0,px);maxx=clampi(maxx,px,rw);miny=clampi(miny,0,py);maxy=clampi(maxy,py,rh);
                for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                    int nx=px+dx,ny=py+dy;
                    if(nx>=0&&nx<rw&&ny>=0&&ny<rh&&mask[ny*rw+nx]){mask[ny*rw+nx]=0;queue[count++]=ny*rw+nx;}
                }
            }
            double bw=maxx-minx+1,bh=maxy-miny+1,r=sqrt(count/SB_PI);
            if(count<4 || r<1.1 || r>lo(30,hi(12,hint*2)) || hi(bw/bh,bh/bw)>2.1 || count/(bw*bh)<0.4)continue;
            double cx=x0+sx/count,cy=y0+sy/count,d=hypot(cx-x,cy-y);
            if(d>hi(10,lo(28,hint*1.4)))continue;
            double inner=disk(g,w,h,cx,cy,r*0.6), contrast=inner-ring(g,w,h,cx,cy,hi(3,r*2.1));
            double score=contrast/(1+0.18*d)*lo(1,r/2);
            if(contrast>=5 && score>best) {best=score;chosen=(SBPoint){0,0,cx,cy,r,r*2,r*2,0,contrast};}
        }
    }
    free(queue);free(mask);
    if(best<0)return 0;
    *out=chosen;return 1;
}

SBTracker *sb_create(int w,int h,double x,double y,double radius,int auto_seed) {
    if(w<8||h<8||w>4096||h>4096||!isfinite(x)||!isfinite(y)||!isfinite(radius)||radius<=0||radius>lo(w,h)*0.25||x<0||x>=w||y<0||y>=h)return NULL;
    SBTracker *t=calloc(1,sizeof(*t));if(!t)return NULL;
    t->w=w;t->h=h;t->n=w*h;t->hint_x=x;t->hint_y=y;t->hint_radius=radius;t->auto_seed=auto_seed;
    t->diagonal=hypot(w,h);t->loss_frame=-1;t->state.departure_frame=-1;t->initial_time=-1;t->previous_time=-1;t->up_y=-1;
    t->reference=malloc(t->n);t->previous=malloc(t->n);t->mask=malloc(t->n);t->body_raw=malloc(t->n);t->body=malloc(t->n);t->background_high=malloc(t->n);t->background_low=malloc(t->n);t->scratch=malloc(t->n);
    t->queue=malloc((size_t)t->n*sizeof(int));t->nodes=malloc(SB_NODES*sizeof(Node));
    if(!t->reference||!t->previous||!t->mask||!t->body_raw||!t->body||!t->background_high||!t->background_low||!t->scratch||!t->queue||!t->nodes){sb_destroy(t);return NULL;}
    return t;
}
void sb_destroy(SBTracker *t){if(!t)return;free(t->reference);free(t->previous);free(t->mask);free(t->body_raw);free(t->body);free(t->background_high);free(t->background_low);free(t->scratch);free(t->queue);free(t->nodes);free(t->recovery_previous);free(t);}
void sb_set_up(SBTracker *t,double x,double y){if(t&&isfinite(x)&&isfinite(y)&&hypot(x,y)>0){double d=hypot(x,y);t->up_x=x/d;t->up_y=y/d;}}
SBState sb_state(const SBTracker *t){SBState invalid={0};invalid.phase=SB_INVALID;invalid.departure_frame=-1;return t?t->state:invalid;}
static int stop(SBTracker *t,int phase){t->terminal=1;t->state.phase=phase;return phase;}
static void set_background(SBTracker *t,const uint8_t *g){
    memcpy(t->reference,g,t->n);
    // A two-pixel background envelope suppresses compression noise and tiny camera translations.
    for(int y=0;y<t->h;y++)for(int x=0;x<t->w;x++){
        int low=255,high=0;
        for(int dx=-2;dx<=2;dx++){int value=g[y*t->w+clampi(x+dx,0,t->w-1)];low=clampi(low,0,value);high=clampi(high,value,255);}
        t->mask[y*t->w+x]=(uint8_t)high;t->body_raw[y*t->w+x]=(uint8_t)low;
    }
    for(int y=0;y<t->h;y++)for(int x=0;x<t->w;x++){
        int low=255,high=0;
        for(int dy=-2;dy<=2;dy++){int p=clampi(y+dy,0,t->h-1)*t->w+x;low=clampi(low,0,t->body_raw[p]);high=clampi(high,t->mask[p],255);}
        t->background_high[y*t->w+x]=(uint8_t)high;t->background_low[y*t->w+x]=(uint8_t)low;
    }
}
static double foreground_delta(const SBTracker *t,const uint8_t *g,int s,double offset){
    double bright=g[s]-t->background_high[s]-offset;
    return t->seed_polarity<0?hi(bright,t->background_low[s]-g[s]+offset):bright;
}

static int extract(SBTracker *t,const uint8_t *g,double previous_offset,double reference_offset,
                   int x0,int y0,int x1,int y1,Candidate *output) {
    int rw=x1-x0+1,rh=y1-y0+1,n=rw*rh,w=t->w;
    double threshold=clip(t->state.seed_contrast*0.07,(!t->auto_seed&&t->state.seed_contrast<5)?2.5:4,11), body_threshold=clip(t->state.seed_contrast*0.12,12,25);
    memset(t->body,0,n);
    for(int y=0;y<rh;y++)for(int x=0;x<rw;x++){
        int p=y*rw+x,s=(y+y0)*w+x+x0;
        double d=foreground_delta(t,g,s,reference_offset);
        t->mask[p]=d>=threshold;
        t->body_raw[p]=d>=body_threshold || g[s]-t->background_low[s]-reference_offset<=-body_threshold;
    }
    // Connect thin shafts to larger moving regions using both positive and negative differences.
    for(int y=1;y<rh-1;y++)for(int x=1;x<rw-1;x++)if(t->body_raw[y*rw+x])
        for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++)t->body[(y+dy)*rw+x+dx]=1;
    double r=t->state.seed_radius, seed_area=SB_PI*r*r;
    for(int start=0;start<n;start++)if(t->body[start]==1){
        int head=0,count=1,minx=rw,maxx=0,miny=rh,maxy=0;t->queue[0]=start;t->body[start]=3;
        while(head<count){
            int p=t->queue[head++],x=p%rw,y=p/rw;
            minx=clampi(minx,0,x);maxx=clampi(maxx,x,rw);miny=clampi(miny,0,y);maxy=clampi(maxy,y,rh);
            for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                int nx=x+dx,ny=y+dy;if(nx>=0&&nx<rw&&ny>=0&&ny<rh&&t->body[ny*rw+nx]==1){t->body[ny*rw+nx]=3;t->queue[count++]=ny*rw+nx;}
            }
        }
        int large=count>hi(140,seed_area*7) && hi(maxx-minx,maxy-miny)>r*10 && lo(maxx-minx,maxy-miny)>r*3;
        for(int i=0;i<count;i++)t->body[t->queue[i]]=large?2:0;
    }
    // Dense motion masses give conservative body regions; thin shafts cannot stretch these boxes.
    memset(t->scratch,0,n);
    for(int y=2;y<rh-2;y++)for(int x=2;x<rw-2;x++)if(t->body_raw[y*rw+x]){
        int occupied=0;for(int dy=-2;dy<=2;dy++)for(int dx=-2;dx<=2;dx++)occupied+=t->body_raw[(y+dy)*rw+x+dx]!=0;
        t->scratch[y*rw+x]=occupied>=17;
    }
    for(int start=0;start<n;start++)if(t->scratch[start]){
        int head=0,amount=1,minx=rw,maxx=0,miny=rh,maxy=0;t->queue[0]=start;t->scratch[start]=0;
        while(head<amount){int p=t->queue[head++],x=p%rw,y=p/rw;
            minx=clampi(minx,0,x);maxx=clampi(maxx,x,rw);miny=clampi(miny,0,y);maxy=clampi(maxy,y,rh);
            for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                int nx=x+dx,ny=y+dy;if(nx>=0&&nx<rw&&ny>=0&&ny<rh&&t->scratch[ny*rw+nx]){t->scratch[ny*rw+nx]=0;t->queue[amount++]=ny*rw+nx;}
            }
        }
        if(amount>hi(300,seed_area*3)&&maxy-miny>r*12&&maxx-minx>r*5){
            int margin=(int)ceil(r*2);
            for(int y=clampi(miny-margin,0,rh-1);y<=clampi(maxy+margin,0,rh-1);y++)
                memset(t->body+y*rw+clampi(minx-margin,0,rw-1),2,(size_t)(clampi(maxx+margin,0,rw-1)-clampi(minx-margin,0,rw-1)+1));
        }
    }
    Candidate buffer[SB_CANDIDATES*2];int used=0;
    for(int start=0;start<n;start++)if(t->mask[start]){
        int head=0,count=1,linked=0;double sx=0,sy=0,sxx=0,syy=0,sxy=0,energy=0,motion=0;
        t->queue[0]=start;t->mask[start]=0;
        while(head<count){
            int p=t->queue[head++],x=p%rw,y=p/rw,s=(y+y0)*w+x+x0;
            sx+=x;sy+=y;sxx+=x*x;syy+=y*y;sxy+=x*y;
            energy+=hi(0,foreground_delta(t,g,s,reference_offset));
            motion+=fabs(g[s]-t->previous[s]-previous_offset);
            linked+=t->body[p]==2;
            for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                int nx=x+dx,ny=y+dy;if(nx>=0&&nx<rw&&ny>=0&&ny<rh&&t->mask[ny*rw+nx]){t->mask[ny*rw+nx]=0;t->queue[count++]=ny*rw+nx;}
            }
        }
        if(count<2||count>hi(300,seed_area*30)||motion/count<1.4)continue;
        double mx=sx/count,my=sy/count,a=sxx/count-mx*mx,b=syy/count-my*my,c=sxy/count-mx*my;
        double disc=sqrt(hi(0,(a-b)*(a-b)+4*c*c));
        double major=4*sqrt(hi(0,(a+b+disc)*0.5))+1,minor=4*sqrt(hi(0,(a+b-disc)*0.5))+1;
        double angle=0.5*atan2(2*c,a-b), cx=x0+mx,cy=y0+my;
        if(minor>hi(4,r*3.2)||major>lo(t->diagonal*0.40,hi(80,r*100)))continue;
        if(linked>count*0.2){t->state.body_rejected++;continue;}
        // A ball leaving shadow can become much brighter than the manually selected origin.
        double er=energy/(t->state.seed_contrast<5?hi(t->seed_energy,seed_area*24):hi(1,t->seed_energy));
        if(er>5.0)continue;
        double penalty=hi(0,log(hi(1,minor/(r*2))))*2.5+hi(0,log(hi(1,er/1.8)))+0.08*hi(0,log(hi(1,r*2/minor)))-0.16*lo(2,log(hi(1,major/minor)));
        double proximity=1e9;
        for(int k=0;k<t->beam_count;k++){
            Beam beam=t->beams[k];SBPoint last=t->nodes[beam.node].point;double ex=last.x,ey=last.y,scale=hi(r*8,t->diagonal*0.35);
            if(beam.count>=2){SBPoint prev=t->nodes[beam.previous].point;double vx=last.x-prev.x,vy=last.y-prev.y;
                double factor=(t->previous_time-last.time)/hi(0.001,last.time-prev.time);
                ex+=vx*factor*0.75;ey+=vy*factor*0.75;
                scale=hi(beam.count>=3?hi(2,last.minor*0.5+last.major*0.03)*2:r*8,hypot(vx,vy)*factor*0.8);
            }
            proximity=lo(proximity,hypot(cx-ex,cy-ey)/hi(8,scale));
        }
        double selection=penalty+(t->beam_count?lo(12,proximity*proximity)*0.7:hypot(cx-t->state.seed_x,cy-t->state.seed_y)/t->diagonal*0.4);
        Candidate candidate={{t->frame,0,cx,cy,minor*0.5,major,minor,angle,1/(1+hi(0,penalty))},penalty,energy,energy/count,selection};
        buffer[used++]=candidate;
        if(used==SB_CANDIDATES*2){qsort(buffer,used,sizeof(Candidate),compare_candidate);used=SB_CANDIDATES;}
    }
    qsort(buffer,used,sizeof(Candidate),compare_candidate);used=clampi(used,0,SB_CANDIDATES);
    memcpy(output,buffer,used*sizeof(Candidate));return used;
}

static double alignment(const SBPoint *p,double dx,double dy){
    double distance=hypot(dx,dy);return distance>0?fabs((cos(p->angle)*dx+sin(p->angle)*dy)/distance):1;
}
static double local_change(SBTracker *t,const uint8_t *g,double x,double y,double r,double offset){
    int x0=clampi((int)(x-r*3),0,t->w-1),x1=clampi((int)(x+r*3),0,t->w-1);
    int y0=clampi((int)(y-r*3),0,t->h-1),y1=clampi((int)(y+r*3),0,t->h-1);
    double total=0;int count=0;
    for(int j=y0;j<=y1;j++)for(int i=x0;i<=x1;i++){int p=j*t->w+i;total+=fabs(g[p]-t->previous[p]-offset);count++;}
    return total/hi(1,count);
}
static double rank_beam(Beam b){return b.cost/hi(1,b.count)-lo(30,b.count)*0.16+b.misses*0.65;}
typedef struct { double vx,vy,x,y,length; } Motion;
static Motion recent_motion(const SBTracker *t,Beam beam){
    SBPoint last=t->nodes[beam.node].point,anchor=last;
    double sw=0,st=0,sx=0,sy=0,stt=0,stx=0,sty=0,weight=1;
    int node=beam.node;
    // Weighted time regression, not a noisy angle between just two one-pixel displacements.
    for(int i=0;i<5&&node>=0;i++){
        SBPoint p=t->nodes[node].point;double dt=p.time-last.time;
        sw+=weight;st+=weight*dt;sx+=weight*p.x;sy+=weight*p.y;
        stt+=weight*dt*dt;stx+=weight*dt*p.x;sty+=weight*dt*p.y;
        anchor=p;node=t->nodes[node].previous;weight*=0.7;
    }
    double denom=sw*stt-st*st;
    Motion m={0,0,anchor.x,anchor.y,hypot(last.x-anchor.x,last.y-anchor.y)};
    if(denom>1e-12){m.vx=(sw*stx-st*sx)/denom;m.vy=(sw*sty-st*sy)/denom;}
    return m;
}
static int continuous_motion(Motion m,SBPoint last,SBPoint p,double *cost){
    double speed=hypot(m.vx,m.vy),gap=p.time-last.time;
    if(speed<=0||gap<=0)return 0;
    double ux=m.vx/speed,uy=m.vy/speed,dx=p.x-last.x,dy=p.y-last.y,d=hypot(dx,dy);
    // Uncertainty follows the RECENT footprint, never the ball's original near-camera radius.
    double noise=hi(0.85,lo(last.minor,p.minor)*0.22+lo(last.major,p.major)*0.025);
    double expected=speed*gap,along=dx*ux+dy*uy,lateral=fabs(dx*uy-dy*ux);
    double cone=tan(22*SB_PI/180);
    if(along < -noise*0.6 || lateral>noise*1.5+hi(0,along)*cone)return 0;
    if(d>expected*1.65+noise*2 || d<hi(0.7,expected*0.13-noise))return 0;
    double ax=p.x-m.x,ay=p.y-m.y,ad=hypot(ax,ay);
    double allowance=22*SB_PI/180+atan2(noise*1.5,hi(1,m.length));
    if(ad>noise*2 && (ax*ux+ay*uy)/ad<cos(allowance))return 0;
    *cost+=lateral/hi(1,expected+noise)*1.1+fabs(d-expected)/hi(1,expected+noise)*0.25;
    return 1;
}
static int same_path(const SBTracker *t,Beam a,Beam b){
    int an=a.node,bn=b.node,overlap=0;
    while(an>=0&&bn>=0){SBPoint x=t->nodes[an].point,y=t->nodes[bn].point;
        // Adjacent fragments inside the same recent footprint are not distinct objects.
        if(x.frame==y.frame){if(hypot(x.x-y.x,x.y-y.y)>hi(1.5,hi(x.minor,y.minor)*1.2))return 0;overlap++;an=t->nodes[an].previous;bn=t->nodes[bn].previous;}
        else if(x.frame>y.frame)an=t->nodes[an].previous;else bn=t->nodes[bn].previous;
    }
    return overlap>0;
}
static void remember(SBTracker *t,Beam beam){
    if(beam.count<2)return;
    if(!t->have_best||beam.rank<t->best.rank-0.03||(fabs(beam.rank-t->best.rank)<0.2&&beam.count>t->best.count)){
        if(t->have_best&&!same_path(t,beam,t->best)){t->runner=t->best;t->have_runner=1;}
        t->best=beam;t->have_best=1;t->state.departure_frame=beam.departure;
    }else if(!same_path(t,beam,t->best)&&(!t->have_runner||beam.rank<t->runner.rank)){
        t->runner=beam;t->have_runner=1;
    }
}
int sb_process(SBTracker *t,const uint8_t *g,double time,int frame){
    if(!t||!g||!isfinite(time))return SB_INVALID;
    t->state.candidates=0;t->state.body_rejected=0;t->state.duplicate=0;
    if(t->terminal)return t->state.phase;
    if(t->previous_time>=0&&time<=t->previous_time)return SB_INVALID;
    double dt=t->previous_time<0?1.0/120:time-t->previous_time;
    if(t->previous_time>=0&&dt>0.15)return stop(t,SB_SOURCE_GAP);
    t->previous_time=time;t->frame=frame;
    if(t->initial_time<0)t->initial_time=time;
    if(!t->state.initialized){
        SBPoint found={0};int good;
        if(t->auto_seed)good=sb_locate_seed(g,t->w,t->h,t->hint_x,t->hint_y,t->hint_radius,&found);
        else{found.x=t->hint_x;found.y=t->hint_y;found.radius=t->hint_radius;good=1;}
        if(good){
            double r=found.radius,inner=disk(g,t->w,t->h,found.x,found.y,r*0.6),contrast=inner-ring(g,t->w,t->h,found.x,found.y,hi(3,r*2.1));
            if(t->auto_seed?contrast>=5:fabs(contrast)>=1.5){
                t->state.initialized=1;t->state.seed_x=found.x;t->state.seed_y=found.y;t->state.seed_radius=r;t->state.seed_contrast=fabs(contrast);
                t->seed_mean=inner;t->seed_energy=hi(2,fabs(contrast))*SB_PI*r*r;t->seed_polarity=contrast>=0?1:-1;
                set_background(t,g);memcpy(t->previous,g,t->n);t->last_unique_time=time;t->have_previous=1;t->stable_count=1;
                t->state.phase=SB_WAITING;return SB_WAITING;
            }
        }
        // A manual circle belongs to this exact frame. Do not initialize it later on a passing shoe/club.
        if(!t->auto_seed||time-t->initial_time>3)return stop(t,SB_SEED_FAILED);
        t->state.phase=SB_SETUP;return SB_SETUP;
    }
    // Robust uniform-exposure compensation. UI/status changes do not dominate the sampled median.
    double differences[4096],refs[4096],motion=0;int samples=0,stride=clampi(t->w/35,12,96);
    for(int y=0;y<t->h;y+=stride)for(int x=0;x<t->w;x+=stride){
        int i=y*t->w+x;
        if(samples<4096){differences[samples]=g[i]-t->previous[i];refs[samples]=g[i]-t->reference[i];samples++;}
    }
    qsort(differences,samples,sizeof(double),compare_double);qsort(refs,samples,sizeof(double),compare_double);
    double offset=differences[samples/2],reference_offset=refs[samples/2];int widespread=0;
    for(int i=0;i<samples;i++){motion+=fabs(differences[i]-offset);widespread+=fabs(differences[i]-offset)>26;}
    if(widespread>samples*0.42)return stop(t,SB_SCENE_MOVED);
    double r=t->state.seed_radius,sx=t->state.seed_x,sy=t->state.seed_y;
    double local=local_change(t,g,sx,sy,r,offset);
    for(int i=0;i<t->beam_count;i++){SBPoint p=t->nodes[t->beams[i].node].point;local=hi(local,local_change(t,g,p.x,p.y,hi(2,p.radius),offset));}
    if(motion/hi(1,samples)<0.12&&local<0.12){
        if(t->have_best&&time-t->nodes[t->best.node].point.time>hi(0.18,dt*4.2))return stop(t,SB_LOST);
        if(t->loss_frame>=0&&!t->have_best&&time-t->loss_time>0.20)return stop(t,SB_NO_DEPARTURE);
        t->state.duplicate=1;t->state.phase=SB_DUPLICATE;return SB_DUPLICATE;
    }
    double inner=disk(g,t->w,t->h,sx,sy,r*0.6),contrast=inner-ring(g,t->w,t->h,sx,sy,hi(3,r*2.1));
    int at_origin=contrast*t->seed_polarity>=hi(t->auto_seed?4:0.6,t->state.seed_contrast*0.38)&&fabs(inner-t->seed_mean-reference_offset)<hi(35,t->state.seed_contrast*0.7);
    if(at_origin&&!t->have_best){
        t->beam_count=0;t->loss_frame=-1;t->unique_after_loss=0;t->stable_count++;
        set_background(t,g);memcpy(t->previous,g,t->n);t->last_unique_time=time;t->state.phase=SB_WAITING;return SB_WAITING;
    }
    if(t->loss_frame<0){t->loss_frame=frame;t->loss_time=time;}
    t->unique_after_loss++;
    double active_dt=hi(dt,time-t->last_unique_time);
    double reach=lo(t->diagonal*0.48,hi(r*16,t->diagonal*10*active_dt));
    double minx=sx-reach,maxx=sx+reach,miny=sy-reach,maxy=sy+reach;
    for(int i=0;i<t->beam_count;i++){
        SBPoint p=t->nodes[t->beams[i].node].point;double range=hi(r*8,reach*0.6);
        minx=lo(minx,p.x-range);maxx=hi(maxx,p.x+range);miny=lo(miny,p.y-range);maxy=hi(maxy,p.y+range);
    }
    int x0=clampi((int)floor(minx),0,t->w-1),x1=clampi((int)ceil(maxx),0,t->w-1);
    int y0=clampi((int)floor(miny),0,t->h-1),y1=clampi((int)ceil(maxy),0,t->h-1);
    Candidate candidates[SB_CANDIDATES];int count=extract(t,g,offset,reference_offset,x0,y0,x1,y1,candidates);
    t->state.candidates=count;
    for(int i=0;i<count;i++){candidates[i].p.time=time;t->last_candidates[i]=candidates[i].p;}
    Proposal proposals[SB_BEAMS*(SB_CANDIDATES+1)+SB_CANDIDATES];int proposals_count=0;
    if(t->unique_after_loss<=3 && time-t->loss_time<=0.16){
        for(int i=0;i<count;i++){
            SBPoint p=candidates[i].p;double dx=p.x-sx,dy=p.y-sy,dist=hypot(dx,dy);
            if(dist<r*1.5||dist>reach)continue;
            // Rear-view shots leave the ground into the upper/forward image, after metadata rotation.
            if(dx*t->up_x+dy*t->up_y < -r*1.5)continue;
            if(candidates[i].energy<t->seed_energy*0.03)continue;
            double align=alignment(&p,dx,dy);
            if(p.major/p.minor>1.8 && align<0.78)continue;
            double score=candidates[i].penalty+(p.major/p.minor>1.8?(1-align)*2:0)+dist/t->diagonal*0.15;
            score+=0.35*hi(0,log(hi(1,r*1.2/p.minor)));
            Beam b={-1,-1,1,0,t->loss_frame,score,0,dx,dy};b.rank=rank_beam(b);
            proposals[proposals_count++]=(Proposal){b,i};
        }
    }
    for(int b=0;b<t->beam_count;b++){
        Beam old=t->beams[b];SBPoint last=t->nodes[old.node].point;
        Motion recent=recent_motion(t,old);
        double gap=time-last.time;
        if(gap>hi(0.10,dt*3.2)){remember(t,old);continue;}
        for(int i=0;i<count;i++){
            SBPoint p=candidates[i].p;double dx=p.x-last.x,dy=p.y-last.y,d=hypot(dx,dy);
            if(d<0.7||d>hi(reach,r*10)||p.minor>hi(4,last.minor*1.9))continue;
            if(old.count>=3&&p.major>hi(last.major*1.7,p.minor*2.5))continue;
            if(hypot(p.x-sx,p.y-sy)+r*2<hypot(last.x-sx,last.y-sy))continue;
            double score=candidates[i].penalty,align=alignment(&p,dx,dy);
            if(p.major/p.minor>1.8){if(align<0.75)continue;score+=(1-align)*2;}
            if(old.count>=3){
                if(!continuous_motion(recent,last,p,&score))continue;
            }else if(old.count>=2){
                SBPoint prev=t->nodes[old.previous].point;double px=last.x-prev.x,py=last.y-prev.y,pd=hypot(px,py);
                double cosine=(dx*px+dy*py)/hi(0.001,d*pd);
                if(cosine<0.72)continue;
                double factor=gap/hi(0.001,last.time-prev.time);
                if(old.count>=3 && d>hi(r*4,pd*factor*1.55))continue;
                double error=hypot(dx-px*factor,dy-py*factor);
                if(error>hi(r*7,pd*1.8))continue;
                score+=(1-clip(cosine,-1,1))*1.4+error/hi(r*8,pd*2)*0.25;
            }else{
                double cosine=(dx*old.first_dx+dy*old.first_dy)/hi(0.001,d*hypot(old.first_dx,old.first_dy));
                if(d>r && cosine<0.5)continue;
                score+=(1-clip(cosine,-1,1))*0.6;
            }
            Beam next=old;next.previous=old.node;next.count++;next.misses=0;next.cost+=score;next.rank=rank_beam(next);
            proposals[proposals_count++]=(Proposal){next,i};
        }
        if(old.misses<2){old.misses++;old.cost+=0.3;old.rank=rank_beam(old);proposals[proposals_count++]=(Proposal){old,-1};}
        else remember(t,old);
    }
    qsort(proposals,proposals_count,sizeof(Proposal),compare_proposal);
    // A club can move one frame before the actual ball. Keep two fresh launch hypotheses
    // during the short departure window instead of filling all slots with earlier clutter.
    if(t->unique_after_loss>1&&t->unique_after_loss<=3){
        int fresh=0;
        for(int i=0;i<proposals_count&&fresh<2;i++)if(proposals[i].candidate>=0&&proposals[i].beam.count==1){
            int continuation=0;
            for(int j=0;j<proposals_count;j++)if(proposals[j].candidate==proposals[i].candidate&&proposals[j].beam.count>1){continuation=1;break;}
            if(continuation)continue;
            Proposal p=proposals[i];memmove(proposals+fresh+1,proposals+fresh,(size_t)(i-fresh)*sizeof(Proposal));proposals[fresh++]=p;
        }
    }
    int selected=0;
    for(int i=0;i<proposals_count&&selected<SB_BEAMS;i++){
        Proposal p=proposals[i];int duplicate=0;
        for(int k=0;k<selected;k++){
            Beam other=t->beams[k];
            if(p.candidate>=0&&other.node>=0){SBPoint q=t->nodes[other.node].point;
                if(q.frame==frame&&hypot(q.x-candidates[p.candidate].p.x,q.y-candidates[p.candidate].p.y)<hi(0.6,lo(q.minor,candidates[p.candidate].p.minor)*0.2))duplicate=1;
            }
        }
        if(duplicate)continue;
        if(p.candidate>=0){
            if(t->node_count>=SB_NODES)return stop(t,SB_LOST);
            Node node={candidates[p.candidate].p,p.beam.node};
            if(p.beam.count>1)node.previous=p.beam.previous;
            p.beam.node=t->node_count;t->nodes[t->node_count++]=node;
        }
        t->beams[selected++]=p.beam;
        if(p.beam.count>=2&&p.beam.misses==0)remember(t,p.beam);
    }
    t->beam_count=selected;
    memcpy(t->previous,g,t->n);t->last_unique_time=time;
    if(!selected&&time-t->loss_time>0.14)return stop(t,t->have_best?SB_LOST:SB_NO_DEPARTURE);
    if(t->have_best&&time-t->nodes[t->best.node].point.time>hi(0.18,dt*4.2))return stop(t,SB_LOST);
    t->state.phase=t->have_best?SB_FLIGHT:SB_PENDING;return t->state.phase;
}
int sb_ambiguous(const SBTracker *t){
    return t&&t->have_best&&t->have_runner&&!same_path(t,t->best,t->runner)&&fabs(t->best.rank-t->runner.rank)<0.12;
}
int sb_path(const SBTracker *t,SBPoint *out,int capacity){
    if(!t||!t->have_best||t->best.count<2)return 0;
    int node=t->best.node,count=t->best.count;
    if(sb_ambiguous(t)){
        int other=t->runner.node;
        while(node>=0&&other>=0&&node!=other){
            int a=t->nodes[node].point.frame,b=t->nodes[other].point.frame;
            if(a>=b)node=t->nodes[node].previous;
            if(b>=a)other=t->nodes[other].previous;
        }
        if(node<0||other<0)return -1;
        count=0;for(int n=node;n>=0;n=t->nodes[n].previous)count++;
        if(count<2)return -1;
    }
    if(!out||capacity<count)return count;
    for(int i=count-1;i>=0;i--){if(node<0)return 0;out[i]=t->nodes[node].point;node=t->nodes[node].previous;}
    return count;
}
int sb_candidates(const SBTracker *t,SBPoint *out,int capacity){
    if(!t)return 0;int n=t->state.candidates;if(!out||capacity<n)return n;
    memcpy(out,t->last_candidates,n*sizeof(SBPoint));return n;
}
void sb_recovery_reset(SBTracker *t){if(t){t->have_previous=0;if(!t->recovery_previous)t->recovery_previous=malloc(t->n);}}
static int tiny_recovery(SBTracker *t,const uint8_t *g,double previous_offset,double reference_offset,
                         int x0,int y0,int x1,int y1,double cx,double cy,SBPoint *out,int used,int capacity,double time){
    int rw=x1-x0+1,rh=y1-y0+1,n=rw*rh;
    memset(t->mask,0,n);
    // A distant ball may be one or two pixels across. Use current local contrast and
    // source change, rather than the original near-camera brightness/size threshold.
    for(int y=0;y<rh;y++)for(int x=0;x<rw;x++){
        int xx=x+x0,yy=y+y0,s=yy*t->w+xx;double ring=0;
        for(int k=0;k<8;k++){const int dx[]={-3,0,3,-3,3,-3,0,3},dy[]={-3,-3,-3,0,0,3,3,3};
            ring+=g[clampi(yy+dy[k],0,t->h-1)*t->w+clampi(xx+dx[k],0,t->w-1)];}
        double contrast=fabs(g[s]-ring/8),change=fabs(g[s]-t->reference[s]-reference_offset);
        t->mask[y*rw+x]=contrast>=3&&change>=2;
    }
    Candidate found[SB_CANDIDATES*2];int amount=0;
    for(int start=0;start<n;start++)if(t->mask[start]){
        int head=0,count=1;double sx=0,sy=0,sxx=0,syy=0,sxy=0,motion=0,weight=0,peak=0;t->queue[0]=start;t->mask[start]=0;
        while(head<count){
            int p=t->queue[head++],x=p%rw,y=p/rw,s=(y+y0)*t->w+x+x0;
            double w=fabs(g[s]-t->reference[s]-reference_offset);
            sx+=x*w;sy+=y*w;sxx+=x*x*w;syy+=y*y*w;sxy+=x*y*w;weight+=w;peak=hi(peak,w);
            motion+=fabs(g[s]-t->previous[s]-previous_offset);
            for(int dy=-1;dy<=1;dy++)for(int dx=-1;dx<=1;dx++){
                int xx=x+dx,yy=y+dy;if(xx>=0&&xx<rw&&yy>=0&&yy<rh&&t->mask[yy*rw+xx]){t->mask[yy*rw+xx]=0;t->queue[count++]=yy*rw+xx;}
            }
        }
        if(count>60||weight<=0||motion/count<(count==1?1.5:.35)||(count==1&&peak<5))continue;
        double x=sx/weight,y=sy/weight,a=sxx/weight-x*x,b=syy/weight-y*y,c=sxy/weight-x*y;
        double disc=sqrt(hi(0,(a-b)*(a-b)+4*c*c)),major=4*sqrt(hi(0,(a+b+disc)*.5))+1,minor=4*sqrt(hi(0,(a+b-disc)*.5))+1;
        if(minor>7||major>14)continue;
        SBPoint point={t->frame,time,x+x0,y+y0,minor*.5,major,minor,.5*atan2(2*c,a-b),.7};
        int duplicate=0;for(int i=0;i<used;i++)duplicate|=hypot(out[i].x-point.x,out[i].y-point.y)<=hi(2,out[i].major*.5+1);
        if(duplicate)continue;
        Candidate candidate={point,0,0,0,hypot(point.x-cx,point.y-cy)};found[amount++]=candidate;
        if(amount==SB_CANDIDATES*2){qsort(found,amount,sizeof(Candidate),compare_candidate);amount=SB_CANDIDATES;}
    }
    qsort(found,amount,sizeof(Candidate),compare_candidate);
    for(int i=0;i<amount&&used<capacity;i++)out[used++]=found[i].p;
    return used;
}
int sb_recovery_candidates(SBTracker *t,const uint8_t *g,double time,int frame,double x,double y,double radius,SBPoint *out,int capacity){
    if(!t||!g||!t->state.initialized||!isfinite(time)||!isfinite(x)||!isfinite(y)||!isfinite(radius)||capacity<0)return -1;
    if(!t->have_previous){memcpy(t->previous,g,t->n);if(t->recovery_previous)memcpy(t->recovery_previous,g,t->n);t->recovery_clock=time;t->have_previous=1;return 0;}
    if(memcmp(t->previous,g,t->n)==0)return 0; // Older comparison images cannot turn a duplicate into new evidence.
    double differences[4096],reference_differences[4096];int n=0,stride=clampi(t->w/35,12,96);
    for(int j=0;j<t->h;j+=stride)for(int i=0;i<t->w;i+=stride)if(n<4096){
        int s=j*t->w+i;differences[n]=g[s]-t->previous[s];reference_differences[n++]=g[s]-t->reference[s];
    }
    qsort(differences,n,sizeof(double),compare_double);qsort(reference_differences,n,sizeof(double),compare_double);
    double offset=differences[n/2],reference_offset=reference_differences[n/2];int widespread=0;
    for(int i=0;i<n;i++)widespread+=fabs(differences[i]-offset)>26;
    if(widespread>n*0.42){memcpy(t->previous,g,t->n);return -1;}
    int count=0;
    if(radius>0&&out&&capacity>0){
        uint8_t *latest=t->previous;
        if(t->recovery_previous){
            t->previous=t->recovery_previous;n=0;
            for(int j=0;j<t->h;j+=stride)for(int i=0;i<t->w;i+=stride)if(n<4096){int s=j*t->w+i;differences[n++]=g[s]-t->previous[s];}
            qsort(differences,n,sizeof(double),compare_double);offset=differences[n/2];
        }
        radius=clip(radius,3,96);t->frame=frame;t->previous_time=time;
        Candidate candidates[SB_CANDIDATES];
        // In a tightly forecast-gated ROI, a ball may change from brighter to darker
        // than the background (for example a yellow ball entering a bright sky).
        double polarity=t->seed_polarity;int beams=t->beam_count;t->seed_polarity=-1;t->beam_count=0;
        count=extract(t,g,offset,reference_offset,clampi((int)floor(x-radius),0,t->w-1),clampi((int)floor(y-radius),0,t->h-1),
                      clampi((int)ceil(x+radius),0,t->w-1),clampi((int)ceil(y+radius),0,t->h-1),candidates);
        // Recovery ranks only current pixels in the predicted ROI, never a finalized future path.
        t->seed_polarity=polarity;t->beam_count=beams;
        count=clampi(count,0,capacity);
        for(int i=0;i<count;i++){out[i]=candidates[i].p;out[i].time=time;}
        count=tiny_recovery(t,g,offset,reference_offset,clampi((int)floor(x-radius),0,t->w-1),clampi((int)floor(y-radius),0,t->h-1),
                            clampi((int)ceil(x+radius),0,t->w-1),clampi((int)ceil(y+radius),0,t->h-1),x,y,out,count,capacity,time);
        // A moving edge of a flag/light can satisfy the motion cone. Require new
        // foreground contrast beyond nearby PRE-SHOT pixels, not motion alone.
        int retained=0;
        for(int i=0;i<count;i++){
            int px=(int)round(out[i].x),py=(int)round(out[i].y),r=clampi((int)ceil(out[i].minor*.4),1,4);
            double old_low=255,old_high=0,now_low=255,now_high=0;
            for(int yy=clampi(py-r-6,0,t->h-1);yy<=clampi(py+r+6,0,t->h-1);yy++)
                for(int xx=clampi(px-r-6,0,t->w-1);xx<=clampi(px+r+6,0,t->w-1);xx++){
                    int value=t->reference[yy*t->w+xx];old_low=lo(old_low,value);old_high=hi(old_high,value);
                }
            for(int yy=clampi(py-r,0,t->h-1);yy<=clampi(py+r,0,t->h-1);yy++)
                for(int xx=clampi(px-r,0,t->w-1);xx<=clampi(px+r,0,t->w-1);xx++){
                    double value=g[yy*t->w+xx]-reference_offset;now_low=lo(now_low,value);now_high=hi(now_high,value);
                }
            if(now_high-old_high>=3||old_low-now_low>=3)out[retained++]=out[i];
        }
        count=retained;
        t->previous=latest;
    }
    if(t->recovery_previous&&time-t->recovery_clock>=.10){memcpy(t->recovery_previous,g,t->n);t->recovery_clock=time;}
    memcpy(t->previous,g,t->n);return count;
}
