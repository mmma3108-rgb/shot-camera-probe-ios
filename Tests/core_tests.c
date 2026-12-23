#include "../App/ShotCore.h"
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define W 320
#define H 240
#define CHECK(x,msg) do{if(!(x)){fprintf(stderr,"FAIL line %d: %s\n",__LINE__,msg);exit(1);}}while(0)
static unsigned char image[W*H];
static void blank(void){memset(image,40,sizeof(image));}
static void circle(double x,double y,double r,int value){
    for(int j=(int)(y-r-1);j<=y+r+1;j++)for(int i=(int)(x-r-1);i<=x+r+1;i++)
        if(i>=0&&i<W&&j>=0&&j<H&&hypot(i-x,j-y)<=r)image[j*W+i]=(unsigned char)value;
}
static void ellipse(double x,double y,double rx,double ry,int value){
    for(int j=(int)(y-ry-1);j<=y+ry+1;j++)for(int i=(int)(x-rx-1);i<=x+rx+1;i++)
        if(i>=0&&i<W&&j>=0&&j<H&&((i-x)*(i-x)/(rx*rx)+(j-y)*(j-y)/(ry*ry))<=1)image[j*W+i]=(unsigned char)value;
}
static void rectangle(int x0,int y0,int x1,int y1,int value){for(int y=y0;y<y1;y++)for(int x=x0;x<x1;x++)image[y*W+x]=(unsigned char)value;}
int main(void){
    for(int hint=2;hint<=20;hint+=6){
        blank();circle(160,190,4,230);SBTracker *t=sb_create(W,H,162,189,hint,1);CHECK(t,"allocate core");
        sb_process(t,image,0,0);SBState s=sb_state(t);
        CHECK(s.initialized&&hypot(s.seed_x-160,s.seed_y-190)<1,"auto seed corrects center across radius hints");
        CHECK(s.seed_radius>3&&s.seed_radius<5,"auto seed estimates visible radius");sb_destroy(t);
    }
    SBTracker *t=sb_create(W,H,160,190,4,1);CHECK(t,"allocate core");
    for(int i=0;i<12;i++){blank();circle(160,190,4,230);sb_process(t,image,i/240.0,i);}
    CHECK(sb_path(t,NULL,0)==0,"stationary image is not a flight");
    for(int i=12;i<30;i++){blank();circle(160+(i-11)*3,190-(i-11)*7,4,230);sb_process(t,image,i/240.0,i);}
    CHECK(sb_path(t,NULL,0)==18,"retain every actual visible circle");
    for(int i=30;i<90;i++){blank();sb_process(t,image,i/240.0,i);}
    CHECK(sb_state(t).phase==SB_LOST,"end when evidence is absent");
    CHECK(sb_path(t,NULL,0)==18,"missing frames never create points");
    blank();circle(230,50,4,230);sb_process(t,image,90/240.0,90);
    CHECK(sb_path(t,NULL,0)==18,"a terminated track does not jump to a new object");sb_destroy(t);

    t=sb_create(W,H,160,190,4,1);
    for(int i=0;i<3;i++){blank();circle(160,190,4,230);rectangle(55,85,105,200,170);sb_process(t,image,i/120.0,i);}
    for(int i=3;i<11;i++){
        blank();int k=i-2;rectangle(75,85,125,200,170);
        for(int step=0;step<26;step++)circle(124+step,150+step,1,220);
        circle(149,175,5,210);
        ellipse(160+k*3,190-k*8,2.5,14-k*0.5,120);
        sb_process(t,image,i/120.0,i);
    }
    int n=sb_path(t,NULL,0);CHECK(n>=5,"find elongated low-brightness ball alongside body and shaft");
    SBPoint points[128];CHECK(sb_path(t,points,128)==n,"export selected path");
    for(int i=0;i<n;i++){CHECK(points[i].x>160,"never select the head attached to the shaft");CHECK(points[i].major>points[i].minor*2,"retain the elongated image footprint");}
    sb_destroy(t);

    t=sb_create(W,H,160,190,4,1);blank();circle(160,190,4,230);sb_process(t,image,0,0);
    for(int i=1;i<7;i++){blank();circle(160+i*10,190-i*10,4,230);circle(160-i*10,190-i*10,4,230);sb_process(t,image,i/120.0,i);}
    CHECK(sb_path(t,NULL,0)==-1,"abstain when two different paths have indistinguishable support");sb_destroy(t);

    t=sb_create(W,H,160,190,4,1);blank();circle(160,190,4,230);sb_process(t,image,0,0);
    for(int i=1;i<20;i++){int delta=i%2?15:-15;memset(image,40+delta,sizeof(image));circle(160,190,4,230+delta);sb_process(t,image,i/120.0,i);}
    CHECK(sb_path(t,NULL,0)==0&&sb_state(t).phase<SB_LOST,"uniform exposure change is not a shot");sb_destroy(t);
    t=sb_create(W,H,160,190,4,1);blank();sb_process(t,image,0,0);
    for(int i=1;i<100;i++)sb_process(t,image,i/30.0,i);
    CHECK(sb_state(t).phase==SB_SEED_FAILED,"blank origin yields an explicit setup failure");sb_destroy(t);
    CHECK(sb_create(-1,H,0,0,4,1)==NULL,"reject invalid dimensions");
    t=sb_create(W,H,160,190,4,0);blank();sb_process(t,image,0,0);
    CHECK(sb_state(t).phase==SB_SEED_FAILED,"manual selection is checked on the selected frame");
    circle(160,190,4,230);sb_process(t,image,1,1);
    CHECK(!sb_state(t).initialized,"a passing object cannot initialize a previously invalid manual seed");sb_destroy(t);
    // Manual seeds retain their coordinates in low contrast, including a dark shadow.
    for(int polarity=-1;polarity<=1;polarity+=2){
        t=sb_create(W,H,160,190,4,0);blank();circle(160,190,4,40+polarity*4);sb_process(t,image,0,0);
        CHECK(sb_state(t).initialized,"manual low-contrast seed is accepted without auto relocation");
        CHECK(sb_state(t).seed_x==160&&sb_state(t).seed_radius==4,"manual geometry is preserved exactly");
        for(int i=1;i<=15;i++){blank();circle(160+i*3,190-i*7,4,i<7?40+polarity*4:130);sb_process(t,image,i/120.0,i);}
        CHECK(sb_path(t,NULL,0)>=12,"manual shadow ball can move and brighten");sb_destroy(t);
    }
    // Once a distant ball vanishes, nearby flickering dots must not extend it sideways.
    const double ys[]={210,170,140,118,102,90,81,74,68,63,59};
    t=sb_create(W,H,160,210,10,0);blank();circle(160,210,10,230);sb_process(t,image,0,0);
    for(int i=1;i<=18;i++){
        blank();
        if(i<=10)circle(160,ys[i],fmax(1.3,7-i*0.7),230);
        else circle(165+(i%2)*3,57-(i-11),1.3,230);
        sb_process(t,image,i/60.0,i);
    }
    n=sb_path(t,NULL,0);CHECK(n>=6,"retain the shrinking distant ball before loss");sb_path(t,points,128);
    for(int i=0;i<n;i++)CHECK(points[i].frame<=10,"do not follow sideways distant distractors below the original-radius threshold");
    sb_destroy(t);
    // Initial direction is not a fixed target line; a sideways launch and gradual curve are valid.
    t=sb_create(W,H,40,210,4,0);blank();circle(40,210,4,230);sb_process(t,image,0,0);
    for(int i=1;i<=18;i++){blank();circle(40+i*10,210-i*5+i*i*0.08,3,230);sb_process(t,image,i/120.0,i);}
    CHECK(sb_path(t,NULL,0)>=15,"retain an oblique launch with gradual curvature");sb_destroy(t);

    t=sb_create(W,H,160,210,3,0);blank();circle(160,210,3,230);sb_process(t,image,0,0);
    for(int i=1;i<=10;i++){
        blank();if(i<=4)circle(160,210-i*10,2,230);
        else{circle(160+(i-4)*3,210-i*10,2,230);circle(160-(i-4)*3,210-i*10,2,230);}
        sb_process(t,image,i/120.0,i);
    }
    CHECK(sb_ambiguous(t),"identify equally supported tails after a common flight");
    n=sb_path(t,NULL,0);CHECK(n>=2&&n<=4,"preserve the common observed prefix while withholding ambiguous tails");sb_destroy(t);
    t=sb_create(W,H,160,190,4,0);blank();circle(160,190,4,230);sb_process(t,image,0,0);
    sb_recovery_reset(t);blank();sb_recovery_candidates(t,image,0.1,1,0,0,0,points,128);
    circle(172,155,3,230);n=sb_recovery_candidates(t,image,0.12,2,172,155,12,points,128);
    int found=0;for(int i=0;i<n;i++)found|=hypot(points[i].x-172,points[i].y-155)<1;
    CHECK(found,"recovery exports local candidates backed by actual image pixels");sb_destroy(t);
    t=sb_create(W,H,160,190,4,0);memset(image,160,sizeof(image));circle(160,190,4,230);sb_process(t,image,0,0);
    sb_recovery_reset(t);memset(image,160,sizeof(image));sb_recovery_candidates(t,image,0.1,1,0,0,0,points,128);
    circle(172,155,3,80);n=sb_recovery_candidates(t,image,0.12,2,172,155,12,points,128);found=0;
    for(int i=0;i<n;i++)found|=hypot(points[i].x-172,points[i].y-155)<1;
    CHECK(found,"forecast-gated recovery can inspect a dark ball against a brighter sky");sb_destroy(t);
    // A faint one-pixel target must be offered to the temporal confirmation stage.
    t=sb_create(W,H,160,190,4,0);blank();circle(160,190,4,230);sb_process(t,image,0,0);
    sb_recovery_reset(t);blank();SBPoint tiny[48];
    sb_recovery_candidates(t,image,1,30,220,60,12,tiny,48);
    image[60*W+220]=48;
    int tiny_count=sb_recovery_candidates(t,image,1.033,31,220,60,12,tiny,48),near=0;
    for(int i=0;i<tiny_count;i++)near|=hypot(tiny[i].x-220,tiny[i].y-60)<1;
    CHECK(near,"faint one-pixel image evidence is retained for bounded recovery");
    CHECK(sb_recovery_candidates(t,image,1.066,32,220,60,12,tiny,48)==0,"an identical image cannot count as another confirmation");
    sb_destroy(t);
    t=sb_create(W,H,160,190,4,0);blank();circle(160,190,4,230);rectangle(215,60,225,63,230);sb_process(t,image,0,0);
    sb_recovery_reset(t);sb_recovery_candidates(t,image,1,30,225,62,16,tiny,48);
    blank();rectangle(219,60,229,63,230);
    CHECK(sb_recovery_candidates(t,image,1.033,31,225,62,16,tiny,48)==0,"a shifted pre-existing bright edge is not new ball evidence");
    sb_destroy(t);
    puts("PASS: native seed fitting, evidence-only tracking, elongated ball/club separation, ambiguity, exposure, setup failure");
    puts("PASS: manual shadow geometry, shrinking-ball direction gate, oblique curved launch, ambiguous tail prefix");
    return 0;
}
