#version 450
layout(location=0) out vec4 varyingColor;
void main(){vec2 p=vec2(gl_VertexIndex==1?3.0:-1.0,gl_VertexIndex==2?3.0:-1.0);gl_Position=vec4(p,0.5,1.0);varyingColor=vec4(1e10*p.x+2.3467e9*p.y+0.13579,0,0,1);}
