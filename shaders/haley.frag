#include <flutter/runtime_effect.glsl>
uniform vec2 resolution;
uniform float clockTime;
uniform vec3 tint;
uniform vec3 bands;
uniform float detail;
uniform float activity;
out vec4 fragColor;

float line(float d, float width) {
    return 1.0 / (1.0 + d*d/(width*width));
}

void main() {
    vec2 p = (FlutterFragCoord().xy / resolution - .5) * 2.;
    float r = length(p);
    float t = clockTime;
    float radius = .579 + .017*sin(t) + .06*bands.x;
    float d = r-radius;
    float z = sqrt(max(0., 1. - r*r/(radius*radius)));
    vec3 n = vec3(p/radius, z);
    float lit = max(0., dot(n,vec3(-.45,-.62,.64)));
    float edge = 1.-z;
    float inside = 1.-smoothstep(-.006,.006,d);
    vec3 glass = tint*(.055+.23*lit*lit+.52*edge*edge)+vec3(.02,.025,.07);
    glass += vec3(.85,.97,1.)*pow(min(1.,lit),32.)*.77;
    vec3 light = glass*inside + tint*(.64*line(d,.008)+.21*line(d,.083));
    float angle = atan(p.y,p.x+.00001);
    float wave = .69 + .007*sin(3.*angle+t)*activity
        + bands.y*.06*sin(angle*12.-t*3.)+bands.z*.027*sin(31.*angle+t);
    light += tint*line(r-wave,.005)*(.44+bands.y);
    float a = .32*sin(.46*t)+.35;
    vec2 q = mat2(cos(a),sin(a),-sin(a),cos(a))*p;
    float orbit = length(q*vec2(1.,2.1+.35*cos(t)))-.83;
    light += tint*line(orbit,.008)*(.9-.72*inside*step(0.,q.y));
    if (detail > .5) {
        float cell = floor((angle+3.142)*32.);
        float seed = fract(sin(cell*93.7)*183.1);
        float dust = length(vec2(fract((angle+3.142)*32.)-.5,
            (r-.73-.16*seed-.04*sin(t+cell))*32.));
        light += mix(tint,vec3(1.),.45)*line(dust,.105)*(.6+.4*sin(cell+t));
        light += tint*line(r-wave-.05,.003)*(.09+.32*bands.y);
        light += tint*.012*inside*(1.+cos(240.*p.y-3.*t));
    }
    // Light scattered through the glass behind the crescent.
    light += tint*.23*exp(-34.*(r-.249)*(r-.249))*inside;
    light *= 1.-smoothstep(.93,1.,r);
    fragColor = vec4(min(light,vec3(1.)),max(inside,min(1.,max(light.r,max(light.g,light.b))*1.6)));
}
