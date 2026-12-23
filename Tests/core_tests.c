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
    puts("PASS: native seed fitting, evidence-only tracking, elongated ball/club separation, ambiguity, exposure, setup failure");
    return 0;
}
