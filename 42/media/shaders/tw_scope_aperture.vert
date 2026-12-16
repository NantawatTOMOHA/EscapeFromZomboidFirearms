#version 330 compatibility
layout(location = 0) in vec2 aDiskVertex;
uniform vec4 Disk;
uniform vec2 AxisY;
void main() {
    gl_Position = vec4(Disk.xy + Disk.zw * aDiskVertex.x + AxisY * aDiskVertex.y, 0.0, 1.0);
}
