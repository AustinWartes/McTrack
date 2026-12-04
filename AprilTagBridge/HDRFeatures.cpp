#include "HDRFeatures.h"
#include <opencv2/core.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/features2d.hpp>
#include <memory>
#include <algorithm>
#include <cmath>
struct Features { std::vector<cv::KeyPoint> points; cv::Mat descriptors; };
void *mc_hdr_features(const uint8_t *rgba,int32_t w,int32_t h) {
 try { auto f=std::make_unique<Features>(); cv::Mat gray; cv::cvtColor(cv::Mat(h,w,CV_8UC4,const_cast<uint8_t*>(rgba)),gray,cv::COLOR_RGBA2GRAY); cv::SIFT::create(2200)->detectAndCompute(gray,cv::noArray(),f->points,f->descriptors); return f.release(); } catch (...) { return nullptr; }
}
void mc_hdr_free(void *f) { delete static_cast<Features*>(f); }
int32_t mc_hdr_matches(void *a,void *b,MCHDRMatch *out,int32_t capacity) {
 try { auto &x=*static_cast<Features*>(a), &y=*static_cast<Features*>(b); if(x.descriptors.empty()||y.descriptors.rows<2) return 0; std::vector<std::vector<cv::DMatch>> m; cv::BFMatcher().knnMatch(x.descriptors,y.descriptors,m,2); int n=0; for(auto &p:m) if(p.size()==2 && p[0].distance<.7f*p[1].distance && n<capacity) { auto u=x.points[p[0].queryIdx].pt,v=y.points[p[0].trainIdx].pt; out[n++]={u.x,u.y,v.x,v.y}; } return n; } catch (...) {return 0;}
}
int32_t mc_hdr_remap(const uint8_t *rgba,int32_t w,int32_t h,const float *depth,int32_t dw,int32_t dh,const float *t,const float *k,const float *kk,uint8_t *out,uint8_t *valid) {
 try { cv::Mat d,inv(h,w,CV_32F); cv::resize(cv::Mat(dh,dw,CV_32F,const_cast<float*>(depth)),d,cv::Size(w,h)); for(int y=0;y<h;y++) for(int x=0;x<w;x++){float v=d.at<float>(y,x);inv.at<float>(y,x)=v>.2f?1.f/std::max(v,.2f):0.f;} cv::GaussianBlur(inv,inv,cv::Size(97,97),12,12,cv::BORDER_REFLECT); cv::Mat u(h,w,CV_32F),v(h,w,CV_32F); for(int y=0;y<h;y++) for(int x=0;x<w;x++){float a=(x-k[6])/k[0],b=(k[7]-y)/k[4],di=inv.at<float>(y,x);float qx=t[0]*a+t[4]*b-t[8]+t[12]*di,qy=t[1]*a+t[5]*b-t[9]+t[13]*di,qz=t[2]*a+t[6]*b-t[10]+t[14]*di;float px=kk[0]*qx/-qz+kk[6],py=kk[7]-kk[4]*qy/-qz;u.at<float>(y,x)=px;v.at<float>(y,x)=py;valid[y*w+x]=qz<-.01f&&px>=0&&px<w-1&&py>=0&&py<h-1;} cv::Mat dst(h,w,CV_8UC4,out);cv::remap(cv::Mat(h,w,CV_8UC4,const_cast<uint8_t*>(rgba)),dst,u,v,cv::INTER_LINEAR);return 1;}catch(...){return 0;}
}
