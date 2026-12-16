#version 330 compatibility
layout(location = 0) in vec2 aCorner;
void main() {
    vec2 p = aCorner * 2.0;
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
