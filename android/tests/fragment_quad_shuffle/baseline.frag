#version 450
layout(location=0) in vec4 varyingColor;
layout(location=0) out vec4 color;
void main(){color=vec4(varyingColor.r,0,0,1);}
