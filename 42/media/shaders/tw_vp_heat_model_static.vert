#version 330 compatibility
layout(location=0) in vec4 vertex;
layout(location=4) in vec2 uv;
uniform mat4 Model;
uniform mat4 ViewProjection;
// Viewpoint's terrain lift of this record, as tw_vp_heat_model.vert.
uniform vec4 Lift;
uniform vec2 LiftAt;
uniform float FeetY;
out vec2 texCoords;
void main() {
    vec4 world=Model*vec4(vertex.xyz,1.0);
    // Upright models follow the terrain under each foot, tapering to the body's lift at knee height.
    float slopeWeight=Lift.w>1.5 ? 1.0-smoothstep(0.0,0.5,world.y-FeetY) : 1.0-Lift.w;
    world.y+=Lift.x+slopeWeight*dot(Lift.yz,world.xz-LiftAt);
    gl_Position=ViewProjection*world;
    texCoords=uv;
}
